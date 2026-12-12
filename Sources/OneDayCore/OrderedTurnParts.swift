import Foundation

extension CardFence {
    /// Hold only the unfinished suffix of a card. In particular a line that
    /// merely starts with the card language is an ordinary code block.
    public static func withoutPendingFence(in text: String) -> String {
        let marker = "```oneday-card"
        guard text.contains("`") else { return text }
        if !text.contains(marker) {
            let tail = text.suffix(marker.count).split(separator: "\n", omittingEmptySubsequences: false)
                .last?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !tail.isEmpty, marker.hasPrefix(tail) else { return text }
        }
        var pending: String.Index?
        var inCode = false
        var start = text.startIndex
        while start < text.endIndex {
            let end = text[start...].firstIndex(of: "\n") ?? text.endIndex
            let line = text[start..<end].trimmingCharacters(in: .whitespaces)
            if pending != nil {
                if line == "```" { pending = nil }
            } else if inCode {
                if line == "```" { inCode = false }
            } else if line == marker || (end == text.endIndex && !line.isEmpty && marker.hasPrefix(line)) {
                pending = start
            } else if line.hasPrefix("```") {
                inCode = true
            }
            if end == text.endIndex { break }
            start = text.index(after: end)
        }
        guard let pending else { return text }
        return String(text[..<pending])
    }

    /// A card-only reply can finish a step that already published prose.
    /// Preserve that prose, but never expose partially received JSON or
    /// duplicate the same card when the terminal payload revises its data.
    static func missingBody(before incoming: String, observed: String) -> String? {
        guard incoming.contains("```oneday-card") else { return nil }
        let final = extract(from: incoming)
        guard !final.cards.isEmpty, final.strippedText.isEmpty else { return nil }
        let visible = withoutPendingFence(in: observed)
        let previous = extract(from: visible)
        if previous.cards.isEmpty { return previous.strippedText.isEmpty ? nil : previous.strippedText }
        let ids = Set(final.cards.map(\.id))
        let missing = previous.cards.filter { !ids.contains($0.id) }
        if missing.count == previous.cards.count { return visible }
        var content = [previous.strippedText]
        for card in missing {
            if let data = try? JSONSerialization.jsonObject(with: Data(card.dataJSON.utf8)) as? [String: Any],
               let fence = makeText(id: card.id, kind: card.kind, title: card.title, data: data) {
                content.append(fence)
            }
        }
        let body = content.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return body.isEmpty ? nil : body
    }
}

/// 一轮助手回复的有序部件（2026-12-05 架构重构）。
///
/// 照 ChatBox `contentParts` / LibreChat parts / Open WebUI
/// display items：一轮只有一个部件数组，直播事件只追加
/// 部件或更新部件状态，渲染器只走本数组的投影。活动行
/// 不再是独立实体——它由末个运行部件派生；终条落定即
/// 无活动行，机制上消灭「终条气泡下挂正在回复」。
///
/// 持久化仍用既有 ChatEntry（不迁库）。直播/落定/历史
/// 组装统一经 ChatRowBuilder（内核 3 期）。
public enum TurnPartKind: String, Equatable, Sendable {
    /// 旁白文本（工具前的中间文本；直播期未定性的文本
    /// 先以此入列，落定时最后一个文本晋升 final）。
    /// 322：正文段永不进过程折叠——旁白与终条同为
    /// 正文气泡，折叠只收思考／工具
    case narration
    case thinking
    case tool
    /// 终条文本（落定后定性；直播期不提前定性）
    case final
    /// 交互卡（要用户看/点的工具卡，恒在过程折叠外）
    case interactive
    /// 文件（服务端文件引用卡，与 text/image 同级
    /// 下发；恒在过程折叠外，下载状态另由下载器记）
    case file

    public var isText: Bool { self == .narration || self == .final }
    /// 322：旁白不再是过程件——正文段永不进折叠，
    /// 只思考／工具进过程折叠
    public var isProcess: Bool {
        self == .thinking || self == .tool
    }
}

public enum TurnPartStatus: String, Equatable, Sendable {
    case running
    case completed
    case failed
}

/// 有序部件数组中的一件。id 整轮恒定，视图行键取它。
public struct TurnPart: Equatable, Sendable, Identifiable {
    public let id: String
    public var kind: TurnPartKind
    public var status: TurnPartStatus
    /// 思考原文 / 旁白 / 终条全文（文本类部件专用）
    public var text: String
    /// 标记仅用于计时的增量。收到公开快照后才允许展示或保存该部件。
    public fileprivate(set) var awaitingReasoningPreview = false
    /// 已实测但没有公开正文的历史区间，与空白加载占位分开。
    fileprivate var restoredTimingOnly = false
    /// 工具卡 id（tool/interactive 专用）
    public var toolID: String?
    /// 工具名（英文原名，详情与落定重建用）
    public var toolName: String?
    /// 卡面标题（中文人话名）
    public var toolTitle: String?
    /// 参数摘要（已净化，不露原始命令）
    public var toolSummary: String?
    /// 工具卡载荷（直播交互卡与历史工具卡共用）
    public var toolCard: ToolCard?
    /// 文件引用载荷（file 部件专用）
    public var file: FilePart?
    /// 历史来源条目 id（UUID 字符串；直播部件为 nil）
    public var sourceID: String?
    /// 服务端行 id（历史钉桩；摘要锚与回补对账用）
    public var serverRowID: Int?
    /// 文本段序号（文本部件专用，段身份对账用）
    public var segmentIndex: Int?
    /// Server offsets include UTF-16 units trimmed from the displayed prefix.
    fileprivate var wireUTF16End: Int?
    public var startedAt: TimeInterval
    public var endedAt: TimeInterval?

    public init(
        id: String,
        kind: TurnPartKind,
        status: TurnPartStatus,
        text: String = "",
        toolID: String? = nil,
        toolName: String? = nil,
        toolTitle: String? = nil,
        toolSummary: String? = nil,
        toolCard: ToolCard? = nil,
        file: FilePart? = nil,
        sourceID: String? = nil,
        serverRowID: Int? = nil,
        segmentIndex: Int? = nil,
        startedAt: TimeInterval,
        endedAt: TimeInterval? = nil
    ) {
        self.id = id
        self.kind = kind
        self.status = status
        self.text = text
        self.toolID = toolID
        self.toolName = toolName
        self.toolTitle = toolTitle
        self.toolSummary = toolSummary
        self.toolCard = toolCard
        self.file = file
        self.sourceID = sourceID
        self.serverRowID = serverRowID
        self.segmentIndex = segmentIndex
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    public var isOpen: Bool { status == .running }
    public var toolFailed: Bool { status == .failed }

    public func elapsedSeconds(now: TimeInterval) -> Double {
        max(0, (endedAt ?? now) - startedAt)
    }
}

/// 活动状态（派生，不是实体）：渲染投影据此决定是否
/// 成行、成什么行。`replying` 不生成独立尾行——文本
/// 部件本身就是尾元素。
public enum TurnActivity: Equatable, Sendable {
    case none
    /// 轮外相位（等待发送/同步等，文案由 App 提供）
    case phase
    /// 思考中：标题为最新思考段尾巴
    case thinking(title: String?)
    /// 工具执行中（部件 id，人话短语由 App 派生）
    case tool(partID: String)
    /// 正文在流（不生成独立活动行）
    case replying

    /// 是否生成独立活动行：replying/none 不成行
    public var rendersAsRow: Bool {
        switch self {
        case .none, .replying: return false
        case .phase, .thinking, .tool: return true
        }
    }
}

/// 断线恢复/续屏回填的一项（最小事实，开闭由模型维护）。
public enum OrderedTurnRestoreItem: Equatable, Sendable {
    case thinking(String, seconds: Double? = nil)
    case tool(ToolCard, interactive: Bool)
    case text(segmentIndex: Int, text: String)
    case file(FilePart)

    /// 只恢复真实计时的公开思考，未知耗时留空。
    fileprivate var measuredSeconds: TimeInterval? {
        guard case let .thinking(_, seconds?) = self,
              seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }
}

public struct OrderedTurnParts: Equatable, Sendable {
    public private(set) var parts: [TurnPart] = []
    public private(set) var isSettled = false
    private var serial = 0
    private var restoredThinkingID: String?
    public init() {}

    public init(parts: [TurnPart], isSettled: Bool) {
        self.parts = parts
        self.isSettled = isSettled
        serial = parts.count
    }

    public var isEmpty: Bool { parts.isEmpty }

    /// 结构指纹：部件数＋已闭合部件 id 集＋落定位。
    /// 文本增长不进指纹——视图据此判断「只是长字」。
    public var structureToken: String {
        var token = "\(parts.count)\(isSettled ? "S" : "L")"
        for part in parts where !part.isOpen {
            token += "|\(part.id):\(part.kind.rawValue)"
            if part.toolFailed { token += "!" }
        }
        return token
    }

    // MARK: - 文本段视图（原装配器口径，改读部件）

    private var textParts: [TurnPart] {
        parts.filter { $0.kind.isText }
    }

    /// 已封存文本段全文（completed 文本部件，按序）
    public var sealedTextSegments: [String] {
        textParts
            .filter { $0.status != .running && !$0.text.isEmpty }
            .map(\.text)
    }

    /// 当前打开文本段全文（running 文本部件至多一件）
    public var currentText: String {
        textParts.last(where: { $0.status == .running })?.text ?? ""
    }

    public var hasCurrentText: Bool { !currentText.isEmpty }

    /// 全部文本段全文（事件序）
    public var fullTextSegments: [String] {
        textParts.map(\.text).filter { !$0.isEmpty }
    }

    /// 只保留可展示的增量与快照，未公开的增量不写入历史。
    public var reasoningPreview: String? {
        let previews = parts.compactMap { part -> String? in
            guard part.kind == .thinking, !part.awaitingReasoningPreview else { return nil }
            let text = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        return previews.isEmpty ? nil : previews.joined(separator: "\n\n")
    }

    public var mergedFullText: String {
        fullTextSegments.joined(separator: "\n\n")
    }

    public var toolCards: [ToolCard] {
        parts.compactMap { part in
            guard part.kind == .tool || part.kind == .interactive
            else { return nil }
            return part.toolCard
        }
    }

    /// 本轮文件部件（直播与落定共用，恒在过程折叠外）
    public var fileParts: [FilePart] {
        parts.compactMap { part in
            guard part.kind == .file else { return nil }
            return part.file
        }
    }

    /// 文件到达：引用已齐（id＋名＋大小＋下载地址），
    /// 部件即落定 completed；下载状态不进部件、由
    /// FileDownloadStore 按 file_id 另记。同 file_id
    /// 重放不重起。文件是内容不是打断——不封正文、
    /// 不关思考，照到达序入列。
    @discardableResult
    public mutating func appendFile(
        _ file: FilePart, now: TimeInterval
    ) -> String {
        if let existing = parts.first(where: {
            $0.kind == .file && $0.file?.fileID == file.fileID
        }) {
            return existing.id
        }
        let id = makeID(.file)
        parts.append(TurnPart(
            id: id, kind: .file, status: .completed,
            file: file, startedAt: now, endedAt: now
        ))
        return id
    }

    // MARK: - 直播事件（只追加/更新部件）

    public mutating func reset() {
        parts = []
        isSettled = false
        serial = 0
        restoredThinkingID = nil
    }

    private mutating func makeID(_ kind: TurnPartKind) -> String {
        serial += 1
        return "\(kind.rawValue)-\(serial)"
    }

    private mutating func closeParts(
        kinds: Set<TurnPartKind>, now: TimeInterval
    ) {
        for index in parts.indices
        where parts[index].status == .running
            && kinds.contains(parts[index].kind) {
            parts[index].status = .completed
            if parts[index].endedAt == nil {
                parts[index].endedAt = now
            }
        }
    }

    /// 思考增量：末尾是运行中思考部件就并入，否则新起。
    /// 思考与正文互不打断（正文部件不因思考插队关闭）。
    @discardableResult
    public mutating func appendThinking(
        _ delta: String, now: TimeInterval, awaitingPreview: Bool = false
    ) -> String {
        // 已恢复的末步直到收到新增量才继续计时。文件不打断当前步骤。
        if let index = parts.lastIndex(where: { $0.kind != .file }),
           parts[index].kind == .thinking,
           parts[index].awaitingReasoningPreview == awaitingPreview {
            if parts[index].id == restoredThinkingID, !delta.isEmpty {
                let previous = parts[index]
                let measured = previous.endedAt.map { $0 - previous.startedAt } ?? 0
                parts[index].startedAt = now - measured
                parts[index].endedAt = nil
                parts[index].status = .running
                restoredThinkingID = nil
            }
            if parts[index].isOpen {
                if !delta.isEmpty { parts[index].text += delta }
                return parts[index].id
            }
        }
        closeParts(kinds: [.thinking], now: now)
        let id = makeID(.thinking)
        parts.append(TurnPart(
            id: id, kind: .thinking, status: .running,
            text: delta, startedAt: now
        ))
        parts[parts.count - 1].awaitingReasoningPreview = awaitingPreview
        return id
    }

    /// 正文增量：只并入紧邻的运行中文本部件；思考或
    /// 工具部件之后到来的正文必须新起 narration。
    ///
    /// Hermes 契约（agent/stream_delivery.py `_fire_stream_delta`）：
    /// 服务端把整轮当一条连续消息，工具轮后首个增量前
    /// 置 "\n\n" 段落分隔。客户端在工具边界已分泡，新段
    /// 首部换行必须剥掉——否则新泡顶部空两行，且与
    /// run.completed 的 output（不带该前缀）对不上。
    @discardableResult
    public mutating func appendTextDelta(
        _ delta: String, now: TimeInterval,
        phase: TurnPartKind? = nil, offset: Int? = nil
    ) -> String? {
        if let index = parts.lastIndex(where: {
            $0.kind.isText && $0.status == .running
        }), (phase == nil || parts[index].kind == phase), !parts[(index + 1)...].contains(where: {
            $0.kind.isProcess
        }) {
            // Hermes TurnSegments counts UTF-16 code units (including leading
            // newlines). A Swift Character may cover several units.
            var text = delta
            if let offset, offset >= 0, offset <= Int.max - delta.utf16.count {
                let received = parts[index].wireUTF16End ?? parts[index].text.utf16.count
                let overlap = received - offset
                guard overlap < delta.utf16.count else { return parts[index].id }
                if overlap > 0 {
                    let suffix = delta.utf16.dropFirst(overlap)
                    // A malformed overlap must never leave an orphan low surrogate.
                    if let unit = suffix.first, (0xDC00...0xDFFF).contains(unit) {
                        return parts[index].id
                    }
                    text = String(decoding: suffix, as: UTF16.self)
                }
                parts[index].wireUTF16End = offset + delta.utf16.count
            } else {
                parts[index].wireUTF16End = nil
            }
            if parts[index].text.isEmpty {
                parts[index].text = Self.trimLeadingNewlines(text)
            } else if !text.isEmpty {
                parts[index].text += text
            }
            return parts[index].id
        }
        let trimmed = Self.trimLeadingNewlines(delta)
        guard !trimmed.isEmpty else { return nil }
        let id = openTextSegment(index: textParts.count, now: now, initialText: trimmed)
        if phase == .final { parts[parts.count - 1].kind = .final }
        if let offset, offset >= 0, offset <= Int.max - delta.utf16.count {
            parts[parts.count - 1].wireUTF16End = offset + delta.utf16.count
        }
        return id
    }

    // MARK: - Hermes 事件语义（2026-12-06 按 0.23.5 源码校准）

    /// 当前步起点：最后一个工具/交互卡之后。Hermes 一
    /// 步＝一次模型调用（正文 → 思考快照 → 工具），步
    /// 边界就是工具边界。
    private var currentStepStart: Int {
        let lastTool = parts.lastIndex(where: {
            $0.kind == .tool || $0.kind == .interactive
        }) ?? -1
        return lastTool + 1
    }

    /// `message.interim`（already_streamed=false）：服务端
    /// 判定增量只流出了半截/没流出，于是把本步旁白**全文**
    /// 重发（stream_delivery.py `_emit_interim_assistant_message`
    /// → `_interim_content_fully_streamed` 不等即重发）。语义是
    /// 「替换本步正文」，绝不是增量——旧实现当增量拼接，
    /// 得到「半句＋整句」的重复。
    public mutating func applyInterim(
        _ text: String, now: TimeInterval
    ) {
        let visible = Self.trimLeadingNewlines(text)
        guard !visible.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty else { return }
        if parts.last?.kind == .final && parts.last?.isOpen == true {
            // A completed commentary item can arrive while an answer is open.
            let index = parts.count - 1
            let id = makeID(.narration)
            parts.insert(TurnPart(id: id, kind: .narration, status: .completed,
                                  text: visible, segmentIndex: parts[index].segmentIndex,
                                  startedAt: now, endedAt: now), at: index)
            parts[index + 1].segmentIndex = textParts.count - 1
            return
        }
        replaceStepText(with: visible, now: now)
        sealCurrentText(now: now)
    }

    /// `reasoning.available`：本步思考的**快照**（≤500 字），
    /// 在本步正文流完、工具开始前才到（turn_response_intake.py
    /// `_relay_thinking`）。语义：替换本步思考，并排在本步
    /// 正文之前——旧实现按增量追加到数组尾，思考跑到正
    /// 文下面、落定再跳回上面。只保存服务端公开的快照。
    public mutating func applyStepReasoning(
        _ text: String, now: TimeInterval
    ) {
        let snapshot = text.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !snapshot.isEmpty else { return }
        let start = currentStepStart
        restoredThinkingID = nil
        let fragments = parts[start...].indices.filter { parts[$0].kind == .thinking }
        if let index = fragments.first {
            // 快照覆盖整步。恢复的预览和续传增量可能分开，保留原行和
            // 各段实测时长，不能把断线或等待快照的时间也算进去。
            var measured: TimeInterval?
            for fragment in fragments {
                let part = parts[fragment]
                if let end = part.isOpen ? now : part.endedAt {
                    measured = (measured ?? 0) + max(0, end - part.startedAt)
                }
            }
            parts[index].text = snapshot
            parts[index].awaitingReasoningPreview = false
            parts[index].status = .completed
            let startedAt = parts[index].startedAt
            parts[index].endedAt = measured.map { startedAt + $0 }
            for fragment in fragments.dropFirst().reversed() {
                parts.remove(at: fragment)
            }
            return
        }
        // A snapshot without a preceding delta has no measured start time.
        parts.insert(TurnPart(
            id: makeID(.thinking), kind: .thinking,
            status: .completed, text: snapshot,
            startedAt: now, endedAt: nil
        ), at: start)
    }

    /// `run.completed.output`＝最后一步的 final_response（不
    /// 是整轮累积，也不带工具后的 "\n\n" 前缀）。语义：替换
    /// 最后一步的正文；最后一步没有正文时追加终条。旧实现
    /// 拿它和整轮累积对账，对不上就新开一段＝末段重复。
    public mutating func applyFinalOutput(
        _ output: String, now: TimeInterval
    ) {
        var visible = Self.trimLeadingNewlines(output)
        guard !visible.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty else { return }
        // Most completions are the final step. Only remove a repeated
        // transcript at an actual segment boundary, never a shared word.
        let sealed = sealedTextSegments
        if !sealed.isEmpty {
            let prefix = sealed.joined(separator: "\n\n")
            if visible == prefix || (currentText.isEmpty && visible == sealed.last) { return }
            if visible.hasPrefix(prefix + "\n\n") {
                visible.removeFirst(prefix.count + 2)
                guard !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            }
        }
        // A boundary may seal the last card before message.complete arrives.
        // A replay of the very same IDs updates that card in place.
        if currentText.isEmpty, visible.contains("```oneday-card"),
           let last = parts.lastIndex(where: { $0.kind.isText }),
           parts[last].text.contains("```oneday-card") {
            let incoming = CardFence.extract(from: visible)
            let previous = CardFence.extract(from: parts[last].text)
            if !incoming.cards.isEmpty, incoming.strippedText.isEmpty,
               incoming.cards.map(\.id) == previous.cards.map(\.id) {
                let body = previous.strippedText
                parts[last].text = body.isEmpty ? visible : body + "\n\n" + visible
                return
            }
        }
        replaceStepText(with: visible, now: now)
    }

    /// 本步正文整体替换（322：只换终条）：替换本步
    /// 最后一个文本部件的文字（行键不变、气泡原位
    /// 改字），早段文本一律不动、不删除——直播期
    /// 用户已看到的早段正文落定后仍在原位成泡，
    /// 不许被整段换掉或收进折叠；本步无文本则新
    /// 起一段。
    private mutating func replaceStepText(
        with text: String, now: TimeInterval
    ) {
        let start = currentStepStart
        let stepTextIndices = parts.indices.filter {
            $0 >= start && parts[$0].kind.isText
        }
        guard let keep = stepTextIndices.last, parts[keep].isOpen else {
            openTextSegment(
                index: textParts.count, now: now, initialText: text
            )
            return
        }
        let observed = parts[keep].text
        if let body = CardFence.missingBody(before: text, observed: observed) {
            parts[keep].text = body + "\n\n" + text
        } else {
            // A delayed snapshot may contain fewer characters than the
            // actual deltas. A real correction still replaces this one step.
            let prior = CardFence.withoutPendingFence(in: observed)
            parts[keep].text = prior.hasPrefix(text) ? prior : text
        }
        if parts[keep].status == .running {
            parts[keep].endedAt = nil
        }
    }

    /// 只剥首部换行（不剥空格：缩进代码块首行的空格是
    /// 内容）。
    static func trimLeadingNewlines(_ text: String) -> String {
        String(text.drop(while: { $0 == "\n" || $0 == "\r" }))
    }

    /// 正文段开始（恢复/续屏/发布口用）：同段幂等，
    /// 被思考插队后回到同段重开原部件。
    @discardableResult
    public mutating func openTextSegment(
        index: Int, now: TimeInterval, initialText: String = ""
    ) -> String {
        if let existing = parts.lastIndex(where: {
            $0.kind.isText && $0.segmentIndex == index
        }) {
            if parts[existing].status != .running {
                closeParts(kinds: [.thinking], now: now)
                _ = sealCurrentText(now: now)
                parts[existing].status = .running
                parts[existing].endedAt = nil
            }
            if !initialText.isEmpty {
                parts[existing].text += initialText
            }
            return parts[existing].id
        }
        closeParts(kinds: [.thinking], now: now)
        // 切段即封前段：运行中文本部件恒至多一件
        _ = sealCurrentText(now: now)
        let id = makeID(.narration)
        parts.append(TurnPart(
            id: id, kind: .narration, status: .running,
            text: initialText, segmentIndex: index,
            startedAt: now
        ))
        return id
    }

    /// 段边界封存：关闭运行中文本部件并返回其全文；
    /// 空段不存在（移除空文本部件，返回 nil）。
    @discardableResult
    public mutating func sealCurrentText(
        now: TimeInterval
    ) -> String? {
        guard let index = parts.lastIndex(where: {
            $0.kind.isText && $0.status == .running
        }) else { return nil }
        let text = parts[index].text
        if text.isEmpty {
            parts.remove(at: index)
            return nil
        }
        parts[index].status = .completed
        if parts[index].endedAt == nil {
            parts[index].endedAt = now
        }
        return text
    }

    /// Some Hermes bridges send start and completion on different sequence
    /// numbers without a tool ID. Match only a synthetic open call of this turn.
    public func openAnonymousToolID(named name: String) -> String? {
        parts.last {
            ($0.kind == .tool || $0.kind == .interactive) && $0.isOpen
                && $0.toolID?.hasPrefix("live-anonymous-") == true
                && (name.isEmpty || name == "tool_call" || $0.toolName == name)
        }?.toolID
    }

    /// 工具开始：先封思考与正文，再追加 tool/interactive
    /// 部件。同 id 重放不重起。返回部件 id。
    @discardableResult
    public mutating func appendTool(
        card: ToolCard, interactive: Bool, now: TimeInterval
    ) -> String {
        if let existing = parts.first(where: {
            ($0.kind == .tool || $0.kind == .interactive)
                && $0.toolID == card.id
        }) {
            return existing.id
        }
        closeParts(kinds: [.thinking], now: now)
        _ = sealCurrentText(now: now)
        let kind: TurnPartKind = interactive ? .interactive : .tool
        let id = makeID(kind)
        parts.append(TurnPart(
            id: id, kind: kind,
            status: card.result == nil
                ? .running
                : (card.resultFailed ? .failed : .completed),
            toolID: card.id, toolName: card.toolName,
            toolTitle: card.title, toolSummary: card.summary,
            toolCard: card, startedAt: now,
            endedAt: card.result == nil ? nil : now
        ))
        return id
    }

    /// 工具更新/完成：只改那一件，位置不动。完成时若
    /// 升级为交互卡，kind 同步转 interactive（仍原位）。
    public mutating func updateTool(
        card: ToolCard, interactive: Bool, now: TimeInterval
    ) {
        guard let index = parts.firstIndex(where: {
            ($0.kind == .tool || $0.kind == .interactive)
                && $0.toolID == card.id
        }) else {
            // 未知工具完成事件忽略，不凭空起部件
            return
        }
        parts[index].toolCard = card
        parts[index].toolName = card.toolName
        parts[index].toolTitle = card.title
        parts[index].toolSummary = card.summary
        if interactive { parts[index].kind = .interactive }
        if card.result != nil {
            parts[index].status = card.resultFailed
                ? .failed : .completed
            if parts[index].endedAt == nil {
                parts[index].endedAt = now
            }
        }
    }

    /// 落定：全部运行部件定格，最后一个文本晋升 final、
    /// 其余文本定格 narration，活动自此恒为 none。
    public mutating func settle(now: TimeInterval) {
        for index in parts.indices where parts[index].status == .running {
            parts[index].status = .completed
            if parts[index].endedAt == nil {
                parts[index].endedAt = now
            }
        }
        // 空文本部件、空思考占位（发送即立的「思考中」
        // 部件，服务端始终没发思考时）不入落定呈现
        parts.removeAll {
            ($0.kind.isText || ($0.kind == .thinking && !$0.restoredTimingOnly)) && $0.text.isEmpty
        }
        if let lastText = parts.lastIndex(where: { $0.kind.isText }) {
            for index in parts.indices where parts[index].kind.isText {
                parts[index].kind = index == lastText
                    ? .final : .narration
            }
        }
        isSettled = true
    }

    /// 终态/落定前收尾（不晋升终条的定格，如断线半截）。
    public mutating func closeAll(now: TimeInterval) {
        for index in parts.indices where parts[index].status == .running {
            parts[index].status = .completed
            if parts[index].endedAt == nil {
                parts[index].endedAt = now
            }
        }
    }

    // MARK: - 快照对账（原装配器算法，改操作文本部件）

    /// 累积快照应用：快照须逐段含住已封存段（段间
    /// 分隔容忍 ""/"\n"/"\n\n"），含住才以剩余部分替
    /// 换当前段；对不上返回 false 且一字不动——绝不
    /// 整段重造累积条目（重复气泡病根，见沿革）。
    @discardableResult
    public mutating func applyCumulativeSnapshot(
        _ snapshot: String, now: TimeInterval
    ) -> Bool {
        guard !snapshot.isEmpty else { return false }
        let sealed = sealedTextSegments
        var rest = snapshot[...]
        for (index, segment) in sealed.enumerated() {
            if !rest.hasPrefix(segment), index > 0 {
                rest = Self.consumeSeparator(rest)
            }
            guard rest.hasPrefix(segment) else { return false }
            rest = rest.dropFirst(segment.count)
        }
        if !sealed.isEmpty,
           currentText.isEmpty || !rest.hasPrefix(currentText) {
            rest = Self.consumeSeparator(rest)
        }
        let remainder = String(rest)
        if let index = parts.lastIndex(where: {
            $0.kind.isText && $0.status == .running
        }) {
            parts[index].text = remainder
            if remainder.isEmpty {
                parts.remove(at: index)
            }
        } else if !remainder.isEmpty {
            openTextSegment(
                index: textParts.count, now: now,
                initialText: remainder
            )
        }
        return true
    }

    /// 终态 output＝最后一步的 final_response（Hermes
    /// `_execute_run` → `result["final_response"]`）：不做整轮
    /// 累积对账，直接替换最后一步正文（见 applyFinalOutput）。
    /// 旧实现先当累积快照对账、对不上再新开一段——工具后
    /// 段首 "\n\n" 一差就对不上，末段就此重复一遍。
    public mutating func applyTerminalOutput(
        _ output: String, now: TimeInterval
    ) {
        applyFinalOutput(output, now: now)
    }

    private static func consumeSeparator(
        _ text: Substring
    ) -> Substring {
        if text.hasPrefix("\n\n") { return text.dropFirst(2) }
        if text.hasPrefix("\n") { return text.dropFirst(1) }
        return text
    }

    // MARK: - 恢复回填

    /// 按事件序整轮重建（断线恢复/续屏）：开闭边界由
    /// 各 append 自行维护，最后文本段保持打开。
    public mutating func restore(
        _ items: [OrderedTurnRestoreItem], now: TimeInterval
    ) {
        reset()
        // 恢复时间轴只包含已测区间。各部件仍按存盘顺序排列。
        var cursor = now - items.compactMap(\.measuredSeconds).reduce(0, +)
        for item in items {
            switch item {
            case .thinking(let text, _):
                let seconds = item.measuredSeconds
                let timingOnly = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                guard !timingOnly || seconds != nil else { continue }
                let id = makeID(.thinking)
                var part = TurnPart(
                    id: id, kind: .thinking, status: .completed, text: timingOnly ? "" : text,
                    startedAt: cursor, endedAt: seconds.map { cursor + $0 }
                )
                part.restoredTimingOnly = timingOnly
                parts.append(part)
                cursor += seconds ?? 0
                restoredThinkingID = id
            case .tool(let card, let interactive):
                appendTool(card: card, interactive: interactive, now: cursor)
            case .text(let index, let text):
                openTextSegment(index: index, now: cursor, initialText: text)
            case .file(let file):
                appendFile(file, now: cursor)
            }
        }
    }

    /// 文本段恢复（半截落盘后重进）：封存段 completed、
    /// 打开段 running，其余部件（思考/工具）原位保留——
    /// 文本部件按段号对位替换，不动其他部件序。
    public mutating func restoreTextSegments(
        sealed: [String], current: String, now: TimeInterval
    ) {
        let wanted = sealed.filter { !$0.isEmpty }
        // 移除既有文本部件，稍后按原文本部件位置回填；
        // 无既有文本时追加到尾（恢复轮常态）
        let firstTextIndex = parts.firstIndex { $0.kind.isText }
        parts.removeAll { $0.kind.isText }
        var rebuilt: [TurnPart] = []
        for (index, text) in wanted.enumerated() {
            rebuilt.append(TurnPart(
                id: makeID(.narration), kind: .narration,
                status: .completed, text: text,
                segmentIndex: index, startedAt: now, endedAt: now
            ))
        }
        if !current.isEmpty {
            rebuilt.append(TurnPart(
                id: makeID(.narration), kind: .narration,
                status: .running, text: current,
                segmentIndex: wanted.count, startedAt: now
            ))
        }
        if let firstTextIndex, firstTextIndex <= parts.count {
            parts.insert(contentsOf: rebuilt, at: firstTextIndex)
        } else {
            parts.append(contentsOf: rebuilt)
        }
    }

    // MARK: - 活动派生与渲染投影

    /// 活动派生（规格层级）：运行中工具优先（在干什么
    /// 比在想什么更实）；正文已上屏为 replying（不成
    /// 行）；思考期标题为最新思考段尾巴；再否则相位。
    /// settled 恒 none。
    public func activity(
        hasPublishedText: Bool = false
    ) -> TurnActivity {
        guard !isSettled else { return .none }
        if let tool = parts.last(where: {
            ($0.kind == .tool || $0.kind == .interactive)
                && $0.status == .running
        }) {
            return .tool(partID: tool.id)
        }
        if hasPublishedText { return .replying }
        for part in parts.reversed() where part.kind == .thinking {
            if part.awaitingReasoningPreview { return .thinking(title: nil) }
            let collapsed = part.text
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            if !collapsed.isEmpty {
                return .thinking(title: collapsed)
            }
        }
        if parts.contains(where: {
            $0.kind.isText && $0.status == .running
                && !$0.text.isEmpty
        }) {
            return .replying
        }
        return .phase
    }

}
