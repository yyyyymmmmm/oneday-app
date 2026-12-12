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

    public init(id: String, goal: String, toolsets: [String] = [], profile: String? = nil) {
        self.id = id
        self.goal = goal
        self.toolsets = toolsets
        self.profile = profile
    }
}

public struct SubagentDelegationCard: Equatable, Sendable {
    public let tasks: [SubagentTaskSummary]
    public let state: ToolCardPresentation.State
    public let output: String?

    public init(
        tasks: [SubagentTaskSummary],
        state: ToolCardPresentation.State,
        output: String?
    ) {
        self.tasks = tasks
        self.state = state
        self.output = output
    }
}

public enum SubagentDelegationParser {
    public static func parse(
        from card: ToolCard, turnFinal: Bool = false
    ) -> SubagentDelegationCard? {
        let short = ToolCardClassifier.shortName(forToolName: card.toolName).lowercased()
        guard short == "delegate_task" || short == "delegate" || short == "subagent" else {
            return nil
        }
        var tasks: [SubagentTaskSummary] = []
        if let rawArgs = card.arguments,
           let data = rawArgs.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let batch = dict["tasks"] as? [[String: Any]], !batch.isEmpty {
                for (idx, item) in batch.enumerated() {
                    let goal = ((item["goal"] as? String)
                        ?? (item["task"] as? String)
                        ?? (item["prompt"] as? String)
                        ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !goal.isEmpty else { continue }
                    let toolsets = (item["toolsets"] as? [String]) ?? []
                    let profile = item["profile"] as? String
                    tasks.append(SubagentTaskSummary(
                        id: "sub-\(idx)",
                        goal: goal,
                        toolsets: toolsets,
                        profile: profile
                    ))
                }
            } else if let goal = ((dict["goal"] as? String)
                ?? (dict["task"] as? String)
                ?? (dict["prompt"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !goal.isEmpty {
                let toolsets = (dict["toolsets"] as? [String]) ?? []
                let profile = dict["profile"] as? String
                tasks.append(SubagentTaskSummary(
                    id: "sub-0",
                    goal: goal,
                    toolsets: toolsets,
                    profile: profile
                ))
            }
        }
        if tasks.isEmpty {
            let fallbackGoal = card.summary.isEmpty ? "并行执行子分身任务" : card.summary
            tasks.append(SubagentTaskSummary(id: "sub-0", goal: fallbackGoal))
        }
        let cleanedOutput: String? = {
            guard let res = card.result, !ToolResultUnwrap.isMeaningless(res) else { return nil }
            return res
        }()
        return SubagentDelegationCard(
            tasks: tasks,
            state: ToolCardPresentation.state(
                of: card, turnFinal: turnFinal
            ),
            output: cleanedOutput
        )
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

    public init(
        title: String,
        detail: String,
        state: ToolCardPresentation.State,
        needsTakeover: Bool = true, browserVerificationOnly: Bool = false
    ) {
        self.title = title
        self.detail = detail
        self.state = state
        self.needsTakeover = needsTakeover
        self.browserVerificationOnly = browserVerificationOnly
    }
}

public enum CloudComputerActionParser {
    /// 自动浏览工具：永不铺成接管卡（归活动胶囊）
    public static let passiveBrowseShortNames: Set<String> = [
        "browser_navigate", "browser_back", "browser_forward",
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

        // browser_exec can run in a headless tab independent of the active Box.
        // Never treat page text or a login field as permission to show another desktop.
        if short == "browser_exec" {
            guard let result = card.result, requiresBrowserVerification(result) else { return nil }
            return CloudComputerActionCard(
                title: "", detail: "", state: ToolCardPresentation.state(of: card, turnFinal: turnFinal),
                needsTakeover: false, browserVerificationOnly: true
            )
        }

        if passiveBrowseShortNames.contains(short) {
            // 被动浏览里若工具结果明确卡在登录/人机，仍出单卡
            guard requiresHumanTakeover(card) else { return nil }
            return makeCard(
                from: card, needsTakeover: true,
                turnFinal: turnFinal
            )
        }

        if explicitTakeoverShortNames.contains(short) {
            return makeCard(
                from: card, needsTakeover: true,
                turnFinal: turnFinal
            )
        }

        if short == "computer_act" || short == "computer_use" {
            guard requiresHumanTakeover(card) else { return nil }
            return makeCard(
                from: card, needsTakeover: true,
                turnFinal: turnFinal
            )
        }

        return nil
    }

    static func requiresBrowserVerification(_ output: String) -> Bool {
        let text = output.lowercased()
        return (text.contains("安全验证") && (text.contains("请完成") || text.contains("请先完成")))
            || text.contains("请完成人机验证")
            || text.contains("verify you are human")
            || text.contains("captcha_required")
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

    /// 文案／结果是否表明必须人工接手（登录、验证码、人机、lease）
    public static func requiresHumanTakeover(_ card: ToolCard) -> Bool {
        let blob = [
            card.title, card.summary, card.result ?? "", card.toolName,
        ]
            .joined(separator: "\n")
            .lowercased()

        let needles = [
            "human_has_control", "human has control", "took over",
            "take over", "takeover", "hand back", "hand_back",
            "captcha", "recaptcha", "hcaptcha", "cloudflare",
            "login", "log in", "sign in", "sign-in", "password",
            "verification", "verify you", "2fa", "mfa", "otp",
            "challenge", "consent",
            "登录", "登入", "验证码", "人机", "接管", "交还给",
            "密码", "身份验证", "安全验证", "滑动验证", "请你完成",
            "需要你", "需要您", "请在浏览器", "请手动",
        ]
        return needles.contains { blob.contains($0) }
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
        return CloudComputerActionCard(
            title: card.title,
            detail: detail,
            state: ToolCardPresentation.state(
                of: card, turnFinal: turnFinal
            ),
            needsTakeover: needsTakeover
        )
    }
}
