import Foundation

/// 分段地基（治本一期第 5 条，2026-12-11）。
///
/// 语义抄 bighelp 的事件定段纪律（topic-bighelp.md §1），
/// 不抄它的 legacy 方言与无幂等：
/// - `message.start` 开 turn；
/// - `message.delta` 累计进同一打开文本段（稳定行身份）；
/// - `message.interim` 封段（全文替换本段，不是增量）；
/// - `message.complete` 只终结当前段，不结束 turn；
/// - turn 结束只看 `session.info.running == false`。
///
/// 消息段与 activity（推理/工具）共用单调 `sourceOrder`，
/// 投影按 sourceOrder 合并排序：相邻 activity 合成一个
/// run 行，任何消息段打断该组；只隔静默工具/空文本/隐藏
/// 推理的相邻文本段合并为一泡（workedSinceWords 口径，
/// topic-bubble-stream.md）。
///
/// 历史映射决策（同批落定，不悬空）：旧
/// 旧历史映射与未接线渲染投影整删，历史改走本文件
/// `SegmentReducer(history:)` 重写产出同一 segment 模型；
/// 直播消费方（二期单一 RowBuilder）与历史共用
/// `SegmentProjection`。一期发送仍走 runs，本 reducer 是
/// canonical 事件的地基，不改现行直播链行为。
public enum SegmentEvent: Equatable, Sendable {
    case messageStart(turnID: String?)
    case messageDelta(String)
    /// 全文封段：替换打开段文本并封口，标 explicit interim。
    case messageInterim(String)
    /// 段终结：可选全文替换打开段；不结束 turn。
    case messageComplete(String?)
    case reasoningDelta(String)
    /// 推理快照：替换本步推理并封口（不进正文）。
    case reasoningAvailable(String)
    case toolStart(
        id: String, name: String, title: String?,
        summary: String?, silent: Bool
    )
    case toolComplete(id: String, failed: Bool, summary: String?)
    case sessionInfo(running: Bool)
}

public enum SegmentKind: String, Equatable, Sendable {
    case text
    case reasoning
    case tool

    public var isActivity: Bool { self != .text }
}

public enum SegmentStatus: String, Equatable, Sendable {
    case open
    case sealed
    case failed
}

public struct Segment: Equatable, Sendable, Identifiable {
    public let id: String
    /// 消息与 activity 共用的单调序（投影唯一排序键）。
    public let sourceOrder: Int
    public var kind: SegmentKind
    public var status: SegmentStatus
    public var text: String
    public var toolID: String?
    public var toolName: String?
    public var toolTitle: String?
    public var toolSummary: String?
    /// 静默工具：不打断文本合并、不成 activity 行。
    public var silent: Bool
    /// 服务端 interim 事件明示的过程话。
    public var explicitInterim: Bool
    /// 本段以 message.complete 终结且其后尚无新工作；
    /// interim 推断永不降级此段。新工作到达即清此标。
    public var endsTurn: Bool
    public var startedAt: TimeInterval
    public var endedAt: TimeInterval?

    public init(
        id: String, sourceOrder: Int, kind: SegmentKind,
        status: SegmentStatus = .open, text: String = "",
        toolID: String? = nil, toolName: String? = nil,
        toolTitle: String? = nil, toolSummary: String? = nil,
        silent: Bool = false, explicitInterim: Bool = false,
        endsTurn: Bool = false,
        startedAt: TimeInterval, endedAt: TimeInterval? = nil
    ) {
        self.id = id
        self.sourceOrder = sourceOrder
        self.kind = kind
        self.status = status
        self.text = text
        self.toolID = toolID
        self.toolName = toolName
        self.toolTitle = toolTitle
        self.toolSummary = toolSummary
        self.silent = silent
        self.explicitInterim = explicitInterim
        self.endsTurn = endsTurn
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    public var isOpen: Bool { status == .open }
    public var isVisibleActivity: Bool {
        kind.isActivity && !silent
            && !(kind == .reasoning
                && text.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).isEmpty)
    }
}

public struct SegmentTurn: Equatable, Sendable, Identifiable {
    public let id: String
    public var segments: [Segment] = []
    /// session.info.running 的最近值；complete 不改它。
    public var isRunning: Bool = false
    /// running=false 已到：整 turn 落定。
    public var isSettled: Bool = false

    public init(id: String) { self.id = id }

    public var textSegments: [Segment] {
        segments.filter { $0.kind == .text }
    }
}

/// 历史行输入（App 层从历史消息组装，Core 只认值快照）。
/// 输入序即 sourceOrder，不在此重排。
public struct SegmentHistoryRow: Equatable, Sendable {
    public var id: String
    public var kind: SegmentKind
    public var text: String
    public var toolID: String?
    public var toolName: String?
    public var toolTitle: String?
    public var toolSummary: String?
    public var silent: Bool
    public var failed: Bool
    public var at: TimeInterval

    public init(
        id: String, kind: SegmentKind, text: String = "",
        toolID: String? = nil, toolName: String? = nil,
        toolTitle: String? = nil, toolSummary: String? = nil,
        silent: Bool = false, failed: Bool = false,
        at: TimeInterval
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.toolID = toolID
        self.toolName = toolName
        self.toolTitle = toolTitle
        self.toolSummary = toolSummary
        self.silent = silent
        self.failed = failed
        self.at = at
    }
}

public struct SegmentReducer: Equatable, Sendable {
    public private(set) var turns: [SegmentTurn] = []
    private var nextSourceOrder = 0
    private var serial = 0

    public init() {}

    /// 历史重写入口（替代已删的 OrderedTurnParts
    /// init(history:)）：整段历史是一个已落定 turn，
    /// 最后文本段标 endsTurn，其余文本按位置推断 interim。
    public init(history rows: [SegmentHistoryRow], turnID: String) {
        var turn = SegmentTurn(id: turnID)
        turn.isSettled = true
        for row in rows {
            if row.kind == .text,
               row.text.trimmingCharacters(
                   in: .whitespacesAndNewlines
               ).isEmpty {
                continue
            }
            turn.segments.append(Segment(
                id: row.id, sourceOrder: nextSourceOrder,
                kind: row.kind,
                status: row.failed ? .failed : .sealed,
                text: row.text, toolID: row.toolID,
                toolName: row.toolName, toolTitle: row.toolTitle,
                toolSummary: row.toolSummary, silent: row.silent,
                startedAt: row.at, endedAt: row.at
            ))
            nextSourceOrder += 1
        }
        if let lastText = turn.segments.lastIndex(
            where: { $0.kind == .text }
        ) {
            turn.segments[lastText].endsTurn = true
        }
        if !turn.segments.isEmpty { turns = [turn] }
        serial = nextSourceOrder
    }

    public var currentTurn: SegmentTurn? { turns.last }
    public var isRunning: Bool { turns.last?.isRunning ?? false }

    private mutating func makeID(_ kind: SegmentKind) -> String {
        serial += 1
        return "seg-\(kind.rawValue)-\(serial)"
    }

    private mutating func ensureTurn() -> Int {
        if turns.isEmpty || turns[turns.count - 1].isSettled {
            serial += 1
            turns.append(SegmentTurn(id: "turn-\(serial)"))
        }
        return turns.count - 1
    }

    private mutating func appendSegment(
        _ segment: Segment, turnIndex: Int
    ) {
        turns[turnIndex].segments.append(segment)
        nextSourceOrder += 1
    }

    /// 新工作（工具/新文本段）到达：先前 complete 段
    /// 不再是 turn 终段，endsTurn 标清除，interim 推断
    /// 重新按位置判。
    private mutating func clearEndsTurn(turnIndex: Int) {
        for index in turns[turnIndex].segments.indices {
            turns[turnIndex].segments[index].endsTurn = false
        }
    }

    private mutating func sealOpen(
        kinds: Set<SegmentKind>, turnIndex: Int, now: TimeInterval
    ) {
        for index in turns[turnIndex].segments.indices
        where turns[turnIndex].segments[index].isOpen
            && kinds.contains(turns[turnIndex].segments[index].kind) {
            turns[turnIndex].segments[index].status = .sealed
            if turns[turnIndex].segments[index].endedAt == nil {
                turns[turnIndex].segments[index].endedAt = now
            }
        }
        // 空打开文本段不留尸：封口即移除。
        turns[turnIndex].segments.removeAll {
            $0.kind == .text && $0.status == .sealed
                && $0.text.isEmpty && !$0.explicitInterim
        }
    }

    /// 正文增量（offset 为服务端段内已流字符数）：
    /// 重放/缓冲回放与半截回填叠加时，按 offset 剪
    /// 掉与打开段已显示文本的重叠部分，全重叠直接
    /// 丢弃——旧口径无条件拼接，重连即正文翻倍
    public mutating func applyDelta(
        _ delta: String, offset: Int?, now: TimeInterval
    ) {
        guard !delta.isEmpty else { return }
        let turnIndex = ensureTurn()
        turns[turnIndex].isRunning = true
        if let index = turns[turnIndex].segments.lastIndex(
            where: { $0.kind == .text && $0.isOpen }
        ), !turns[turnIndex].segments[(index + 1)...]
            .contains(where: { $0.isVisibleActivity }) {
            var text = delta
            if let offset {
                let overlap = turns[turnIndex].segments[index]
                    .text.count - offset
                if overlap >= text.count { return }
                if overlap > 0 {
                    text = String(text.dropFirst(overlap))
                }
            }
            turns[turnIndex].segments[index].text += text
            return
        }
        sealOpen(kinds: [.text, .reasoning],
                 turnIndex: turnIndex, now: now)
        clearEndsTurn(turnIndex: turnIndex)
        appendSegment(Segment(
            id: makeID(.text), sourceOrder: nextSourceOrder,
            kind: .text, text: delta, startedAt: now
        ), turnIndex: turnIndex)
    }

    public mutating func apply(
        _ event: SegmentEvent, now: TimeInterval
    ) {
        switch event {
        case .messageStart(let turnID):
            // 已有未落定 turn 时重复 start 不重开（重放幂等）；
            // 上一 turn 已落定才开新 turn。
            if let last = turns.last, !last.isSettled {
                turns[turns.count - 1].isRunning = true
                return
            }
            serial += 1
            var turn = SegmentTurn(id: turnID ?? "turn-\(serial)")
            turn.isRunning = true
            turns.append(turn)

        case .messageDelta(let delta):
            applyDelta(delta, offset: nil, now: now)

        case .messageInterim(let fullText):
            let visible = fullText.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            guard !visible.isEmpty else { return }
            let turnIndex = ensureTurn()
            turns[turnIndex].isRunning = true
            if let index = turns[turnIndex].segments.lastIndex(
                where: { $0.kind == .text && $0.isOpen }
            ) {
                // 全文替换本段后封口，绝不当增量拼接。
                turns[turnIndex].segments[index].text = fullText
                turns[turnIndex].segments[index].explicitInterim = true
                turns[turnIndex].segments[index].status = .sealed
                turns[turnIndex].segments[index].endedAt = now
            } else {
                appendSegment(Segment(
                    id: makeID(.text), sourceOrder: nextSourceOrder,
                    kind: .text, status: .sealed, text: fullText,
                    explicitInterim: true,
                    startedAt: now, endedAt: now
                ), turnIndex: turnIndex)
            }

        case .messageComplete(let fullText):
            // 已落定 turn 的 complete 重放不新开重复轮：
            // 全文与末段相同即幂等丢弃
            if let last = turns.last, last.isSettled,
               let fullText,
               last.segments.last(where: { $0.kind == .text })?
                   .text == fullText {
                return
            }
            let turnIndex = ensureTurn()
            if let index = turns[turnIndex].segments.lastIndex(
                where: { $0.kind == .text && $0.isOpen }
            ) {
                if let fullText,
                   !fullText.trimmingCharacters(
                       in: .whitespacesAndNewlines
                   ).isEmpty {
                    turns[turnIndex].segments[index].text = fullText
                }
                turns[turnIndex].segments[index].status = .sealed
                turns[turnIndex].segments[index].endedAt = now
                turns[turnIndex].segments[index].endsTurn = true
            } else if let fullText,
                      !fullText.trimmingCharacters(
                          in: .whitespacesAndNewlines
                      ).isEmpty {
                appendSegment(Segment(
                    id: makeID(.text), sourceOrder: nextSourceOrder,
                    kind: .text, status: .sealed, text: fullText,
                    endsTurn: true, startedAt: now, endedAt: now
                ), turnIndex: turnIndex)
            }
            sealOpen(kinds: [.reasoning],
                     turnIndex: turnIndex, now: now)
            // complete 只终结段：isRunning/isSettled 不动，
            // turn 结束等 session.info.running=false。

        case .reasoningDelta(let delta):
            guard !delta.isEmpty else { return }
            let turnIndex = ensureTurn()
            turns[turnIndex].isRunning = true
            if let index = turns[turnIndex].segments.lastIndex(
                where: { $0.kind == .reasoning && $0.isOpen }
            ), index == turns[turnIndex].segments.count - 1 {
                turns[turnIndex].segments[index].text += delta
                return
            }
            appendSegment(Segment(
                id: makeID(.reasoning), sourceOrder: nextSourceOrder,
                kind: .reasoning, text: delta, startedAt: now
            ), turnIndex: turnIndex)

        case .reasoningAvailable(let snapshot):
            let visible = snapshot.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            guard !visible.isEmpty else { return }
            let turnIndex = ensureTurn()
            if let index = turns[turnIndex].segments.lastIndex(
                where: { $0.kind == .reasoning && $0.isOpen }
            ) {
                turns[turnIndex].segments[index].text = snapshot
                turns[turnIndex].segments[index].status = .sealed
                turns[turnIndex].segments[index].endedAt = now
            } else {
                appendSegment(Segment(
                    id: makeID(.reasoning),
                    sourceOrder: nextSourceOrder,
                    kind: .reasoning, status: .sealed,
                    text: snapshot, startedAt: now, endedAt: now
                ), turnIndex: turnIndex)
            }

        case .toolStart(let id, let name, let title,
                        let summary, let silent):
            let turnIndex = ensureTurn()
            turns[turnIndex].isRunning = true
            if let index = turns[turnIndex].segments.firstIndex(
                where: { $0.kind == .tool && $0.toolID == id }
            ) {
                // 同 tool_id 重放 upsert 原位，不新起段。
                turns[turnIndex].segments[index].toolName = name
                if let title {
                    turns[turnIndex].segments[index].toolTitle = title
                }
                if let summary {
                    turns[turnIndex].segments[index].toolSummary = summary
                }
                return
            }
            sealOpen(kinds: [.text, .reasoning],
                     turnIndex: turnIndex, now: now)
            clearEndsTurn(turnIndex: turnIndex)
            appendSegment(Segment(
                id: makeID(.tool), sourceOrder: nextSourceOrder,
                kind: .tool, toolID: id, toolName: name,
                toolTitle: title, toolSummary: summary,
                silent: silent, startedAt: now
            ), turnIndex: turnIndex)

        case .toolComplete(let id, let failed, let summary):
            guard !turns.isEmpty else { return }
            let turnIndex = turns.count - 1
            guard let index = turns[turnIndex].segments.firstIndex(
                where: { $0.kind == .tool && $0.toolID == id }
            ) else { return }
            turns[turnIndex].segments[index].status =
                failed ? .failed : .sealed
            turns[turnIndex].segments[index].endedAt = now
            if let summary {
                turns[turnIndex].segments[index].toolSummary = summary
            }

        case .sessionInfo(let running):
            guard !turns.isEmpty else {
                if running { _ = ensureTurn() }
                return
            }
            let turnIndex = turns.count - 1
            // 真服每轮 start 前先发一帧无 admission 的
            // session.info running=false：未跑过的空
            // turn 不许被它误落定（下一轮 start 会被
            // 当新轮、半截段被封尸）
            if !running, !turns[turnIndex].isRunning,
               turns[turnIndex].segments.isEmpty {
                return
            }
            turns[turnIndex].isRunning = running
            if !running {
                sealOpen(kinds: [.text, .reasoning, .tool],
                         turnIndex: turnIndex, now: now)
                if let lastText = turns[turnIndex].segments
                    .lastIndex(where: { $0.kind == .text }) {
                    turns[turnIndex].segments[lastText].endsTurn = true
                }
                turns[turnIndex].isSettled = true
            }
        }
    }
}

/// 投影行：渲染器只走它，不再自行排序/分组。
public enum SegmentRow: Equatable, Sendable, Identifiable {
    /// 一泡文本（静默间隔已合并时 text 为合并全文，
    /// segmentIDs 为被合并的段序）。
    case message(
        segmentIDs: [String], text: String, isInterim: Bool,
        sourceOrder: Int
    )
    /// 相邻 activity 合组（连续工具 run / 推理+工具）。
    case activityRun(segments: [Segment], sourceOrder: Int)

    public var id: String {
        switch self {
        case .message(let ids, _, _, _):
            return "msg-" + (ids.first ?? "empty")
        case .activityRun(let segments, _):
            return "run-" + (segments.first?.id ?? "empty")
        }
    }

    public var sourceOrder: Int {
        switch self {
        case .message(_, _, _, let order): return order
        case .activityRun(_, let order): return order
        }
    }
}

public enum SegmentProjection {
    /// interim 位置推断（bighelp ChatInterimReplies 口径）：
    /// explicit interim 恒弱化；其后还有可见工作且非最后
    /// 一条回复的文本段推断为 interim；endsTurn 段永不
    /// 降级。服务端不说过程话/答案，客户端只按位置判。
    public static func isInterim(
        _ segment: Segment, in turn: SegmentTurn
    ) -> Bool {
        guard segment.kind == .text else { return false }
        if segment.explicitInterim { return true }
        if segment.endsTurn { return false }
        let lastTextOrder = turn.segments
            .filter { $0.kind == .text }
            .map(\.sourceOrder).max()
        guard segment.sourceOrder != lastTextOrder else {
            return false
        }
        return turn.segments.contains {
            $0.sourceOrder > segment.sourceOrder
                && $0.isVisibleActivity
        }
    }

    public static func rows(
        for turn: SegmentTurn
    ) -> [SegmentRow] {
        let ordered = turn.segments
            .sorted { $0.sourceOrder < $1.sourceOrder }
        var rows: [SegmentRow] = []
        var activityBuffer: [Segment] = []
        // 待合并文本：只隔静默工具/空文本/隐藏推理时
        // 与下一文本段并泡（workedSinceWords）。
        var pendingText: (ids: [String], text: String,
                          interim: Bool, order: Int)?

        func flushActivity() {
            guard !activityBuffer.isEmpty else { return }
            rows.append(.activityRun(
                segments: activityBuffer,
                sourceOrder: activityBuffer[0].sourceOrder
            ))
            activityBuffer = []
        }
        func flushText() {
            guard let pending = pendingText else { return }
            rows.append(.message(
                segmentIDs: pending.ids, text: pending.text,
                isInterim: pending.interim,
                sourceOrder: pending.order
            ))
            pendingText = nil
        }

        for segment in ordered {
            if segment.kind == .text {
                let trimmed = segment.text.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if trimmed.isEmpty { continue }
                if activityBuffer.isEmpty, var pending = pendingText {
                    // 中间只有静默/隐藏件：并入上一泡。
                    pending.ids.append(segment.id)
                    pending.text += "\n\n" + segment.text
                    pending.interim = isInterim(segment, in: turn)
                    pendingText = pending
                } else {
                    flushText()
                    flushActivity()
                    pendingText = (
                        ids: [segment.id], text: segment.text,
                        interim: isInterim(segment, in: turn),
                        order: segment.sourceOrder
                    )
                }
            } else if segment.isVisibleActivity {
                flushText()
                activityBuffer.append(segment)
            }
            // 静默工具/隐藏推理：不成行、不打断合并。
        }
        flushText()
        flushActivity()
        return rows.sorted { $0.sourceOrder < $1.sourceOrder }
    }

    public static func rows(
        for reducer: SegmentReducer
    ) -> [SegmentRow] {
        reducer.turns.flatMap { rows(for: $0) }
            .sorted { $0.sourceOrder < $1.sourceOrder }
    }
}
