import Foundation

/// Hermes v0.23.0 原生工具结构化卡片解析器：
/// 1) `todo` 工具 → 对话内实时/落定任务进度清单（TodoChecklistCard）
/// 2) `clarify` 工具 → 对话内结构化澄清提问卡（ClarifyPromptCard，点击选项直接回复）

public struct TodoChecklistItem: Equatable, Sendable, Identifiable {
    public enum Status: String, Equatable, Sendable {
        case completed
        case inProgress
        case pending
        case cancelled
    }

    public let id: String
    public let content: String
    public let status: Status

    public init(id: String, content: String, status: Status) {
        self.id = id
        self.content = content
        self.status = status
    }
}

public enum TodoChecklistParser {
    /// 判断是否为 Hermes `todo` 工具调用并解析任务条目列表
    public static func parse(from card: ToolCard) -> [TodoChecklistItem]? {
        let short = ToolCardClassifier.shortName(forToolName: card.toolName).lowercased()
        guard short == "todo" || short == "todo_write" || short == "todowrite" else {
            return nil
        }
        // 优先解析 arguments JSON（包含最新提交的 todos 列表），次选 result JSON
        for raw in [card.arguments, card.result].compactMap({ $0 }) {
            if let items = extractItems(fromJSONString: raw), !items.isEmpty {
                return items
            }
        }
        return nil
    }

    private static func extractItems(fromJSONString raw: String) -> [TodoChecklistItem]? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data)
        else { return nil }
        let rawList: [[String: Any]]?
        if let dict = obj as? [String: Any] {
            rawList = (dict["todos"] as? [[String: Any]])
                ?? (dict["items"] as? [[String: Any]])
                ?? (dict["tasks"] as? [[String: Any]])
        } else if let arr = obj as? [[String: Any]] {
            rawList = arr
        } else {
            rawList = nil
        }
        guard let list = rawList else { return nil }
        var result: [TodoChecklistItem] = []
        for (idx, item) in list.enumerated() {
            let text = (item["content"] as? String)
                ?? (item["title"] as? String)
                ?? (item["text"] as? String)
                ?? ""
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let id = (item["id"] as? String) ?? "todo-\(idx)"
            let rawStatus = ((item["status"] as? String) ?? "pending").lowercased()
            let status: TodoChecklistItem.Status
            switch rawStatus {
            case "completed", "done", "finished":
                status = .completed
            case "in_progress", "inprogress", "running", "active":
                status = .inProgress
            case "cancelled", "canceled", "skipped":
                status = .cancelled
            default:
                status = .pending
            }
            result.append(TodoChecklistItem(id: id, content: trimmed, status: status))
        }
        return result
    }
}

public struct ClarifyPromptCard: Equatable, Sendable {
    public let question: String
    public let choices: [String]
    public let allowFreeform: Bool

    public init(question: String, choices: [String], allowFreeform: Bool = true) {
        self.question = question
        self.choices = choices
        self.allowFreeform = allowFreeform
    }
}

public enum ClarifyPromptParser {
    /// 判断是否为 Hermes `clarify` 工具调用并解析问题与选项
    public static func parse(from card: ToolCard) -> ClarifyPromptCard? {
        let short = ToolCardClassifier.shortName(forToolName: card.toolName).lowercased()
        guard short == "clarify" || short == "ask_user" else {
            return nil
        }
        for raw in [card.arguments, card.result].compactMap({ $0 }) {
            guard let data = raw.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            let question = ((dict["question"] as? String)
                ?? (dict["prompt"] as? String)
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { continue }
            var choices: [String] = []
            if let strChoices = dict["choices"] as? [String] {
                choices = strChoices
            } else if let strOptions = dict["options"] as? [String] {
                choices = strOptions
            } else if let objChoices = dict["choices"] as? [[String: Any]] {
                choices = objChoices.compactMap { ($0["label"] as? String) ?? ($0["text"] as? String) }
            }
            let cleanedChoices = choices
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let allowFreeform = (dict["allow_freeform"] as? Bool) ?? true
            return ClarifyPromptCard(
                question: question,
                choices: cleanedChoices,
                allowFreeform: allowFreeform
            )
        }
        return nil
    }
}

// MARK: - 分身委派任务卡（Hermes `delegate_task` → 让用户亲眼看到 AI 开分身干活）

public struct SubagentTaskSummary: Equatable, Sendable, Identifiable {
    public let id: String
    public let goal: String
    public let toolsets: [String]
    public let profile: String?
    public let resultState: SubagentDelegationCard.State?

    public init(id: String, goal: String, toolsets: [String] = [], profile: String? = nil,
                resultState: SubagentDelegationCard.State? = nil) {
        self.id = id
        self.goal = goal
        self.toolsets = toolsets
        self.profile = profile
        self.resultState = resultState
    }
}

public struct SubagentDelegationCard: Equatable, Sendable {
    /// .dispatched 只记录后台委派已受理。父轮结束不代表子任务已结束。
    public enum State: Equatable, Sendable {
        case running, dispatched, succeeded, failed, endedNoResult

        public var label: String {
            switch self {
            case .running: return L10n.string("执行中")
            case .dispatched: return L10n.string("已派出")
            case .succeeded: return L10n.string("已完成")
            case .failed: return L10n.string("未完成")
            case .endedNoResult: return L10n.string("已结束，无结果")
            }
        }
    }

    public let tasks: [SubagentTaskSummary]
    public let state: State
    public let output: String?
    public let delegationID: String?
    public let dispatchedCount: Int?

    public var headerTitle: String {
        let count = dispatchedCount ?? tasks.count
        return count > 1 ? L10n.format("%@ 个分身", String(count)) : L10n.string("分身任务")
    }

    public init(
        tasks: [SubagentTaskSummary], state: State, output: String?,
        delegationID: String? = nil, dispatchedCount: Int? = nil
    ) {
        self.tasks = tasks
        self.state = state
        self.output = output
        self.delegationID = delegationID
        self.dispatchedCount = dispatchedCount
    }
}

public enum SubagentDelegationParser {
    public static func parse(
        from card: ToolCard, turnFinal: Bool = false
    ) -> SubagentDelegationCard? {
        let short = ToolCardClassifier.shortName(forToolName: card.toolName).lowercased()
        guard short == "delegate_task" || short == "delegate" || short == "subagent" else { return nil }
        let args = ToolArguments.dictionary(from: card.arguments ?? "") ?? [:]
        let result = ToolArguments.dictionary(from: card.result ?? "") ?? [:]
        // 查询与控制也使用 delegate_task。工具名本身无法证明启动了分身。
        for payload in [args, result] {
            if let action = ToolArguments.string(payload, "action") {
                let verb = action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard verb == "spawn" || verb == "continue" else { return nil }
            }
        }
        let status = ToolArguments.string(result, "status")?.lowercased()
        let dispatched = status == "dispatched" && !card.resultFailed
        let goals = result["goals"] as? [String] ?? []
        let ids = result["subagent_ids"] as? [Any] ?? []
        let refused = Set((result["refused"] as? [[String: Any]] ?? []).compactMap { $0["task_index"] as? Int })
        let results = result["results"] as? [[String: Any]] ?? []
        var joined: [Int: [String: Any]] = [:]
        for (position, row) in results.enumerated() {
            joined[row["task_index"] as? Int ?? position] = row
        }
        func goal(_ item: [String: Any]) -> String {
            (ToolArguments.string(item, "goal") ?? ToolArguments.string(item, "task")
             ?? ToolArguments.string(item, "prompt") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let inputs = args["tasks"] as? [[String: Any]] ?? (goal(args).isEmpty ? [] : [args])
        guard !inputs.isEmpty || dispatched || !results.isEmpty else { return nil }
        let count = dispatched ? result["count"] as? Int : nil
        let indexes = 0..<max(inputs.count, goals.count, ids.count, results.count)
        var tasks: [SubagentTaskSummary] = []
        var usedIDs = Set<String>()
        var reports: [String] = []
        for index in indexes {
            // Hermes 的 goals 含被拒绝项，subagent_ids 只按实际接收的孩子排列。
            if dispatched && refused.contains(index) { continue }
            let input = inputs.indices.contains(index) ? inputs[index] : [:]
            let label = goals.indices.contains(index) ? goals[index] : goal(input)
            let row = joined[index]
            let id = ids.indices.contains(tasks.count) ? ids[tasks.count] as? String : row?["subagent_id"] as? String
            let localID = "sub-\(index)"
            let stableID = id.flatMap { !$0.isEmpty && usedIDs.insert($0).inserted ? $0 : nil } ?? localID
            let taskName = label.isEmpty ? L10n.format("分身 %@", String(index + 1)) : label
            let state = dispatched || results.isEmpty ? nil : resultState(row)
            tasks.append(SubagentTaskSummary(
                id: stableID, goal: taskName, toolsets: input["toolsets"] as? [String] ?? [],
                profile: ToolArguments.string(input, "profile"), resultState: state
            ))
            if let summary = ToolArguments.string(row, "summary") ?? ToolArguments.string(row, "error") {
                reports.append(summary)
            }
        }
        if dispatched, let count, count <= 0 { return nil }
        if tasks.isEmpty || (dispatched && count != nil && count != tasks.count) {
            // 缺失索引时只能展示受理总数，不能猜是哪几个任务被接收。
            tasks = [SubagentTaskSummary(id: card.id, goal: L10n.string("分身任务"))]
        }

        let state: SubagentDelegationCard.State
        let output: String?
        if card.resultFailed {
            state = .failed
            output = nil
        } else if dispatched {
            state = .dispatched
            output = nil
        } else if !results.isEmpty {
            let states = tasks.compactMap(\.resultState)
            state = states.contains(.failed) ? .failed
                : (states.allSatisfy { $0 == .succeeded } ? .succeeded : .endedNoResult)
            output = reports.isEmpty ? nil : reports.joined(separator: "\n\n")
        } else if !result.isEmpty {
            state = resultState(result)
            output = ToolArguments.string(result, "summary")
        } else if let text = card.result, !ToolResultUnwrap.isMeaningless(text) {
            state = .succeeded
            output = text
        } else {
            state = card.result == nil && !turnFinal ? .running : .endedNoResult
            output = nil
        }
        return SubagentDelegationCard(
            tasks: tasks, state: state, output: output,
            delegationID: ToolArguments.string(result, "delegation_id"), dispatchedCount: count
        )
    }

    private static func resultState(_ result: [String: Any]?) -> SubagentDelegationCard.State {
        if ToolArguments.string(result, "error") != nil { return .failed }
        switch ToolArguments.string(result, "status")?.lowercased() {
        case "completed", "success", "succeeded": return .succeeded
        case "failed", "error", "timeout", "interrupted", "cancelled": return .failed
        default: return .endedNoResult
        }
    }
}

// MARK: - CLI 终端执行实时卡（Hermes `terminal` / `execute_code` / `process` / `shell`）

public struct TerminalExecutionCard: Equatable, Sendable {
    public let command: String
    public let kindLabel: String
    public let state: ToolCardPresentation.State
    public let output: String?

    public init(
        command: String,
        kindLabel: String,
        state: ToolCardPresentation.State,
        output: String?
    ) {
        self.command = command
        self.kindLabel = kindLabel
        self.state = state
        self.output = output
    }
}

public enum TerminalExecutionParser {
    public static func parse(
        from card: ToolCard, turnFinal: Bool = false
    ) -> TerminalExecutionCard? {
        let short = ToolCardClassifier.shortName(forToolName: card.toolName).lowercased()
        guard short == "terminal"
            || short == "execute_code"
            || short == "process"
            || short == "shell"
        else { return nil }

        var commandText = ""
        if let rawArgs = card.arguments,
           let data = rawArgs.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let cmd = dict["command"] as? String, !cmd.isEmpty {
                commandText = cmd
            } else if let code = dict["code"] as? String, !code.isEmpty {
                commandText = code
            } else if let action = dict["action"] as? String, !action.isEmpty {
                let sid = (dict["session_id"] as? String) ?? ""
                commandText = sid.isEmpty ? "process \(action)" : "process \(action) \(sid)"
            }
        }
        if commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            commandText = card.summary.isEmpty ? short : card.summary
        }

        let kindLabel: String = {
            switch short {
            case "execute_code": return "代码执行"
            case "process": return "后台进程"
            case "shell": return "云电脑终端"
            default: return "CLI 终端"
            }
        }()

        let cleanedOutput: String? = {
            guard let res = card.result, !ToolResultUnwrap.isMeaningless(res) else { return nil }
            return res
        }()

        return TerminalExecutionCard(
            command: commandText.trimmingCharacters(in: .whitespacesAndNewlines),
            kindLabel: kindLabel,
            state: ToolCardPresentation.state(
                of: card, turnFinal: turnFinal
            ),
            output: cleanedOutput
        )
    }
}

// MARK: - 云电脑操作实时卡（仅「真要人动手」才进时间线）

/// 大厂口径：导航 / 截图等自动浏览步骤只进页头活动胶囊；
/// 对话流只出现「需要你登录 / 过人机 / 打开画面接手」类单卡。
public struct CloudComputerActionCard: Equatable, Sendable {
    public let title: String
    public let detail: String
    public let state: ToolCardPresentation.State
    /// true＝标题区用「需要你完成」+ 通栏「接管」
    public let needsTakeover: Bool
    /// A browser verification result does not provide a session-bound desktop.
    public let browserVerificationOnly: Bool
    public let boxID: String?

    public init(
        title: String,
        detail: String,
        state: ToolCardPresentation.State,
        needsTakeover: Bool = true, browserVerificationOnly: Bool = false, boxID: String? = nil
    ) {
        self.title = title
        self.detail = detail
        self.state = state
        self.needsTakeover = needsTakeover
        self.browserVerificationOnly = browserVerificationOnly
        self.boxID = boxID
    }
}

public enum CloudComputerActionParser {
    /// 自动浏览默认只进活动记录。仅有明确的验证阻塞时才提示用户。
    public static let passiveBrowseShortNames: Set<String> = [
        "browser_exec", "browser_navigate", "browser_back", "browser_forward",
        "browser_reload", "browser_click", "browser_type",
        "browser_press", "browser_scroll", "browser_snapshot",
        "browser_get_content", "browser_read", "browser_tabs",
        "browser_vision", "browser_get_images", "browser_console",
        "screenshot", "computer_state",
    ]

    /// 明确「请人接手画面」的工具（例如打开电脑画面）
    public static let explicitTakeoverShortNames: Set<String> = [
        "box_view",
    ]

    public static func parse(
        from card: ToolCard, turnFinal: Bool = false
    ) -> CloudComputerActionCard? {
        let short = ToolCardClassifier.shortName(forToolName: card.toolName)
            .lowercased()

        // 短名相同不代表使用同一台电脑。独立浏览器的页面文本不能证明它在 Box 内。
        if passiveBrowseShortNames.contains(short), !card.toolName.lowercased().hasPrefix("mcp__box__") {
            guard let result = card.result, requiresBrowserVerification(result) else { return nil }
            return CloudComputerActionCard(
                title: "", detail: "", state: ToolCardPresentation.state(of: card, turnFinal: turnFinal),
                needsTakeover: false, browserVerificationOnly: true
            )
        }

        if explicitTakeoverShortNames.contains(short) {
            return makeCard(
                from: card, needsTakeover: true,
                turnFinal: turnFinal
            )
        }

        if passiveBrowseShortNames.contains(short) || short == "computer_act" || short == "computer_use" {
            guard requiresHumanTakeover(card) else { return nil }
            return makeCard(
                from: card, needsTakeover: true,
                turnFinal: turnFinal
            )
        }

        return nil
    }

    static func requiresBrowserVerification(_ output: String) -> Bool {
        verificationSignal(output) == true
    }

    /// false 表示明确无需处理，不能再用旧摘要唤起接管。nil 表示未提供验证状态。
    private static func verificationSignal(_ output: String) -> Bool? {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("{"), text.contains("captcha_required"),
           let fields = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
           let flag = fields["captcha_required"] {
            return flag as? Bool == true
        }
        if text.range(of: #"\bcaptcha_required["']?\s*[:=]\s*["']?false\b"#, options: .regularExpression) != nil
            || text.range(of: #"(?:无需|无须|不必|不用|不需要|已(?:经)?(?:完成|通过|解除))再?(?:进行|完成)?(?:安全|人机|滑动)?验证|验证(?:已(?:经)?)?(?:完成|通过|成功|解除)"#, options: .regularExpression) != nil
            || text.range(of: #"\b(?:no (?:captcha|verification)|(?:no need to|do not|don't) verify|(?:captcha|verification|challenge) (?:is |was |has been )?(?:not required|not needed|completed|passed|successful|solved))\b"#, options: .regularExpression) != nil {
            return false
        }
        if text == "captcha_required" || text.contains("captcha challenge")
            || text.contains("verify you are human") || text.contains("verify that you are human")
            || text.range(of: #""(?:code|error|error_type)"\s*:\s*"captcha_required""#, options: .regularExpression) != nil
            || text.range(of: #"(?m)^(?:百度)?安全验证$|(?:请(?:先|手动)?|需要你|需要您)完成(?:安全|人机|滑动)验证"#, options: .regularExpression) != nil
            || (text.contains("安全验证") && text.contains("请完成验证后继续")) {
            return true
        }
        return nil
    }

    /// 是否为云电脑／浏览器系工具卡（合流去重用，含被动浏览）
    public static func isCloudComputerTool(_ card: ToolCard) -> Bool {
        let short = ToolCardClassifier.shortName(forToolName: card.toolName)
            .lowercased()
        if passiveBrowseShortNames.contains(short) { return true }
        if explicitTakeoverShortNames.contains(short) { return true }
        if short == "computer_act" || short == "computer_use" { return true }
        if short.hasPrefix("browser_") { return true }
        if short.hasPrefix("box_") { return true }
        return false
    }

    /// 仅用于 Box 和电脑工具。普通网页上的登录、密码、验证码字段不代表需要接管。
    public static func requiresHumanTakeover(_ card: ToolCard) -> Bool {
        for output in [card.result ?? "", card.summary] {
            if let signal = verificationSignal(output) { return signal }
            let text = output.lowercased()
            if ["human_has_control", "human has control", "please take over",
                "请接管", "请手动登录", "请登录后继续", "请先登录后继续"].contains(where: { text.contains($0) }) {
                return true
            }
        }
        return false
    }

    private static func makeCard(
        from card: ToolCard, needsTakeover: Bool,
        turnFinal: Bool = false
    ) -> CloudComputerActionCard {
        let detail: String = {
            if !card.summary.isEmpty { return card.summary }
            if let first = ToolCardPresentation.firstMeaningfulLine(of: card.result) {
                return first
            }
            return needsTakeover ? "需要你在云电脑上完成这一步" : "正在云电脑上执行操作"
        }()
        // 只接受工具结果里的结构化目标。页面标题、摘要和自然语言不证明桌面归属。
        let fields = card.result.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let boxID = (fields?["boxId"] as? String) ?? (fields?["box_id"] as? String)
        return CloudComputerActionCard(
            title: card.title,
            detail: detail,
            state: ToolCardPresentation.state(
                of: card, turnFinal: turnFinal
            ),
            needsTakeover: needsTakeover, boxID: boxID
        )
    }
}
