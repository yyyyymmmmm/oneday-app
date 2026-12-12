import Foundation

/// 单一 RowBuilder（聊天内核 3 期）：直播、落定、历史
/// 三路只许经本构建器组装行——直播喂 OrderedTurnParts
/// 部件，落定/历史把条目先映射成同一部件模型再喂入，
/// 组装决定（过程行锚点、步序、秒数、步数、并泡、展开
/// 键）只此一处。旧三套组装整删。
///
/// 口径出处：HQ 一 turn 一消息、parts 到达序、直播历史
/// 同一 builder；workedSinceWords 并泡（只隔思考/静默
/// 工具的相邻正文并一泡，真实工具打断）。仅在有终答
/// 和实际工具时收起明确的过渡语。思考秒数只认思考
/// 部件区间和、无部件不编秒（整轮墙钟不冒充思考时长，
/// 有工具步时「工作了」才用整轮实测）。
public struct ChatProcessStep: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case thought
        case progress
    }

    public let id: String
    public let kind: Kind
    public let text: String
    public let detail: String?
    public let at: TimeInterval
    public let toolName: String?
    public let failed: Bool

    public init(
        id: String, kind: Kind, text: String, detail: String?,
        at: TimeInterval, toolName: String? = nil, failed: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.detail = detail
        self.at = at
        self.toolName = toolName
        self.failed = failed
    }
}

/// 过程行单派生：一本账出步、秒、标题、展开键。
public struct ChatProcessSummary: Equatable, Sendable {
    public let key: String
    public let steps: [ChatProcessStep]
    /// 标题秒数：有工具步＝整轮实测；纯思考＝思考区间和；
    /// 皆无＝nil（标题回落「已思考」，不编数）。
    public let seconds: Double?
    public let stepCount: Int
    public let failedCount: Int
    public let oneLine: ReasoningPresentation.OneLine

    public init(
        key: String, steps: [ChatProcessStep], seconds: Double?,
        stepCount: Int, failedCount: Int,
        oneLine: ReasoningPresentation.OneLine
    ) {
        self.key = key
        self.steps = steps
        self.seconds = seconds
        self.stepCount = stepCount
        self.failedCount = failedCount
        self.oneLine = oneLine
    }
}

public enum ChatRowDescriptor: Equatable, Sendable {
    /// 思考/工具过程折叠行（落定与直播终条前同形）。
    case process(ChatProcessSummary)
    /// 直播等待行：与过程行同键同步骤单派生，终条
    /// 到达即由过程行接替（展开账不换键）。
    case activity(ChatProcessSummary)
    /// 正文泡：workedSinceWords 并泡后 ids 可多于一。
    case text(partIDs: [String], text: String, isFinal: Bool)
    case file(partID: String)

    public var processSummary: ChatProcessSummary? {
        switch self {
        case .process(let summary), .activity(let summary):
            return summary
        case .text, .file:
            return nil
        }
    }
}

public enum ChatRowBuilder {
    public enum Phase: Equatable, Sendable {
        case live
        case settled
    }

    /// HQ 静默工具：不入步、不打断并泡。
    public static func isSilentTool(_ name: String?) -> Bool {
        switch name {
        case "react_to_message", "react", "todo", "todo_list": return true
        default: return false
        }
    }

    /// No prefix matching. A result, qualifier, question, link, or second sentence
    /// must stay in the conversation even if it begins with a progress phrase.
    private static let progressPhrases: Set<String> = [
        "我先查一下", "我查一下", "我先看一下", "我看一下", "我先检查一下",
        "我先确认一下", "我先核实一下", "我先搜索一下", "我先试一下",
        "我再查一下", "我再确认一下", "正在查询", "正在检查", "正在搜索",
        "let me check", "let me take a look", "checking now", "looking into it"
    ]

    public static func foldedProgressIDs(
        parts: [TurnPart], phase: Phase,
        visibility: ChatProcessVisibility, keepingTextIDs: Set<String> = []
    ) -> Set<String> {
        guard phase == .settled, visibility.showToolProgress,
              let final = parts.lastIndex(where: { $0.kind.isText }),
              parts[final].kind == .final, parts[final].status == .completed,
              parts[final].text.contains(where: { !$0.isWhitespace })
        else { return [] }
        var result = Set<String>()
        var precedesTool = false
        for part in parts[..<final].reversed() {
            switch part.kind {
            case .thinking: continue
            case .tool: precedesTool = !isSilentTool(part.toolName) && part.status == .completed
            case .narration:
                defer { precedesTool = false }
                guard precedesTool, part.status == .completed,
                      !keepingTextIDs.contains(part.id), part.text.utf8.count <= 80 else { continue }
                var phrase = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
                while let last = phrase.last, "。.…".contains(last) { phrase.removeLast() }
                if progressPhrases.contains(phrase.lowercased()) { result.insert(part.id) }
            case .file, .interactive, .final: precedesTool = false
            }
        }
        return result
    }

    /// 展开账唯一键：等待行、直播过程行、落定行同键，
    /// 展开态只记 ChatRowStateLedger 一本账。
    public static func processKey(token: String) -> String {
        "thinking-\(token)"
    }

    /// 思考秒数单派生：思考部件区间和；无已闭合思考
    /// 部件回 nil。历史部件以 reasoningSeconds 记区间。
    public static func thinkingSeconds(parts: [TurnPart]) -> Double? {
        var total = 0.0
        var seen = false
        for part in parts where part.kind == .thinking {
            if let endedAt = part.endedAt, endedAt >= part.startedAt {
                total += endedAt - part.startedAt
                seen = true
            }
        }
        return seen ? total : nil
    }

    /// 过程步单派生：思考/真实工具按到达序。正常静默
    /// 工具不入步，失败必须显示。空思考只在直播占位
    /// （保行位）或带秒数时保留标题，详情不重复标题。
    public static func processSteps(
        parts: [TurnPart], phase: Phase,
        visibility: ChatProcessVisibility = .init(),
        foldedIDs: Set<String> = []
    ) -> [ChatProcessStep] {
        parts.compactMap { part in
            switch part.kind {
            case .thinking:
                guard visibility.showReasoning else { return nil }
                let text = part.awaitingReasoningPreview ? "" : part.text.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if text.isEmpty {
                    guard phase == .live || part.endedAt != nil else { return nil }
                    return ChatProcessStep(
                        id: part.id, kind: .thought, text: "",
                        detail: nil, at: part.startedAt
                    )
                }
                return ChatProcessStep(
                    id: part.id, kind: .thought, text: text,
                    detail: nil, at: part.startedAt
                )
            case .tool:
                guard part.toolFailed || (!isSilentTool(part.toolName) && visibility.showToolProgress)
                else { return nil }
                let detail: String?
                if part.toolFailed {
                    detail = part.toolSummary.map { "\($0) · 未成功" }
                        ?? "未成功"
                } else {
                    detail = part.toolSummary
                }
                return ChatProcessStep(
                    id: part.id, kind: .progress,
                    text: part.toolTitle ?? part.toolName ?? "工具",
                    detail: detail, at: part.startedAt,
                    toolName: part.toolName, failed: part.toolFailed
                )
            case .narration where foldedIDs.contains(part.id):
                return ChatProcessStep(
                    id: part.id, kind: .progress, text: part.text,
                    detail: nil, at: part.startedAt
                )
            case .narration, .final, .interactive, .file:
                return nil
            }
        }
    }

    public static func processSummary(
        parts: [TurnPart], token: String, phase: Phase,
        turnSeconds: Double? = nil,
        visibility: ChatProcessVisibility = .init(),
        foldedIDs: Set<String> = []
    ) -> ChatProcessSummary? {
        let steps = processSteps(parts: parts, phase: phase, visibility: visibility, foldedIDs: foldedIDs)
        guard !steps.isEmpty else { return nil }
        let progress = steps.filter { $0.kind == .progress && !foldedIDs.contains($0.id) }
        let seconds = progress.isEmpty
            ? thinkingSeconds(parts: parts) : turnSeconds
        var seenTitles: [String] = []
        for step in progress where !seenTitles.contains(step.text) {
            seenTitles.append(step.text)
        }
        let oneLine = ReasoningPresentation.oneLine(
            seconds: seconds,
            stepCount: progress.count,
            failedCount: progress.filter(\.failed).count,
            pastSummary: seenTitles.prefix(2).joined(separator: "、")
        )
        return ChatProcessSummary(
            key: processKey(token: token), steps: steps,
            seconds: seconds, stepCount: progress.count,
            failedCount: progress.filter(\.failed).count,
            oneLine: oneLine
        )
    }

    /// 整轮行组装唯一入口。过程行锚在终条正文前；
    /// 无终条时直播出等待行、落定过程行置于正文后
    /// （纯思考/纯工具轮思考行不消失）。
    public static func rows(
        parts: [TurnPart], token: String, phase: Phase,
        turnSeconds: Double? = nil,
        visibility: ChatProcessVisibility = .init(),
        keepingTextIDs: Set<String> = []
    ) -> [ChatRowDescriptor] {
        let folded = foldedProgressIDs(parts: parts, phase: phase, visibility: visibility,
                                       keepingTextIDs: keepingTextIDs)
        let summary = processSummary(
            parts: parts, token: token, phase: phase,
            turnSeconds: turnSeconds, visibility: visibility, foldedIDs: folded
        )
        // workedSinceWords 并泡：相邻正文只隔思考/静默
        // 工具时并一泡；真实工具/文件/交互卡打断。
        var body: [ChatRowDescriptor] = []
        var pendingText: (ids: [String], texts: [String], isFinal: Bool)?
        func flushText() {
            guard let pending = pendingText else { return }
            body.append(.text(
                partIDs: pending.ids,
                text: pending.texts.joined(separator: "\n\n"),
                isFinal: pending.isFinal
            ))
            pendingText = nil
        }
        for part in parts {
            switch part.kind {
            case .narration, .final:
                if folded.contains(part.id) { continue }
                let standalone = keepingTextIDs.contains(part.id)
                if standalone { flushText() }
                let text = part.text.trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
                if text.isEmpty, phase == .settled { continue }
                if var pending = pendingText {
                    pending.ids.append(part.id)
                    if !text.isEmpty { pending.texts.append(part.text) }
                    pending.isFinal = pending.isFinal || part.kind == .final
                    pendingText = pending
                } else {
                    pendingText = (
                        ids: [part.id],
                        texts: text.isEmpty ? [] : [part.text],
                        isFinal: part.kind == .final
                    )
                }
                if standalone { flushText() }
            case .thinking:
                continue
            case .tool where isSilentTool(part.toolName) && !part.toolFailed:
                continue
            case .tool, .interactive:
                flushText()
            case .file:
                flushText()
                body.append(.file(partID: part.id))
            }
        }
        flushText()
        guard let summary else { return body }
        // 终条＝最后一个 final 正文泡；直播无 final 时
        // 等待行置尾，落定无 final 时过程行置尾。
        if let finalIndex = body.lastIndex(where: {
            if case .text(_, _, let isFinal) = $0 { return isFinal }
            return false
        }) {
            body.insert(.process(summary), at: finalIndex)
        } else if phase == .live {
            body.append(.activity(summary))
        } else {
            body.append(.process(summary))
        }
        return body
    }
}

/// Hermes dashboard display preferences. Failed tools and interactive requests remain visible.
public struct ChatProcessVisibility: Sendable, Equatable {
    public var showReasoning: Bool
    public var showToolProgress: Bool

    public init(showReasoning: Bool = true, showToolProgress: Bool = true) {
        self.showReasoning = showReasoning
        self.showToolProgress = showToolProgress
    }

    public init(config: [String: JSONValue]) {
        let display = config["display"]?.objectValue
        let reason = display?["show_reasoning"]
        let progress = display?["tool_progress"]
        showReasoning = reason?.boolValue != false && reason?.numberValue != 0
            && reason?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "false"
        showToolProgress = progress?.boolValue != false
            && progress?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "off"
    }
}
