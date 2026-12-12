import Foundation

/// 活动步整份档案（2026-12-02 用户对尺 Muse 亲定
/// 规格）：一步＝一次工具调用，记账整份留存——归属
/// 会话、工具名、标题、内容句、参数全文、输出（截
/// 断标注）、起止时间、状态、退出码。呈现层（活动
/// 页/聊天实时活动条）只读本模型渲染：行上三件＝
/// 标题＋内容句＋左下小时间，点开详情看整份档案。
/// 旧「N 条命令 · 首条」砍字口径（ToolCards.
/// commandSummary）只留在聊天已落定工具卡面，活动
/// 呈现这条线不走它（本文件即活动专用路径）。

// MARK: - 状态

public enum ActivityStepStatus: String, Codable, Equatable, Sendable {
    case running
    case succeeded
    case unconfirmed
    case failed
}

// MARK: - 条目（记账层）

public struct ActivityStepRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    /// 归属会话（Hermes 会话 id）；直播期未落定可为空串
    public let sessionID: String
    /// 父会话 id（子会话的步带；主会话的步为 nil）
    public let parentSessionID: String?
    /// 真实工具名（已穿透 tool_call 间接层，与 ToolCard 同口径）
    public let toolName: String
    /// 人话标题（工具动作＋对象）
    public let title: String
    /// 内容句（一句话说清这步干了什么：动作＋对象＋结果）
    public let contentLine: String
    /// 参数全文（JSON 原文；直播 events 通道无参数时 nil）
    public let arguments: String?
    /// 返回输出（已剥包裹；超上限截断、outputTruncated 标注）
    public let output: String?
    public let outputTruncated: Bool
    /// epoch 秒（取不到为 nil，呈现层省时间行）
    public let startedAt: Double?
    public let endedAt: Double?
    public private(set) var status: ActivityStepStatus
    /// 终端类退出码（结果 JSON 自带 exit_code 才有，其余 nil）
    public let exitCode: Int?

    public func withUnconfirmedResult(_ uncertain: Bool) -> Self {
        var copy = self
        if uncertain { copy.status = .unconfirmed }
        return copy
    }

    public func displayed(afterRunStopped stopped: Bool) -> Self {
        var copy = self
        if stopped && status == .running { copy.status = .unconfirmed }
        return copy
    }

    public init(
        id: String, sessionID: String, parentSessionID: String?,
        toolName: String, title: String, contentLine: String,
        arguments: String?, output: String?, outputTruncated: Bool,
        startedAt: Double?, endedAt: Double?,
        status: ActivityStepStatus, exitCode: Int?
    ) {
        self.id = id
        self.sessionID = sessionID
        self.parentSessionID = parentSessionID
        self.toolName = toolName
        self.title = title
        self.contentLine = contentLine
        self.arguments = arguments
        self.output = output
        self.outputTruncated = outputTruncated
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.status = status
        self.exitCode = exitCode
    }

    /// 步长（起止俱全才有）
    public var duration: Double? {
        guard let startedAt, let endedAt else { return nil }
        return max(0, endedAt - startedAt)
    }

    /// 详情页命令拆条：参数里的 command/code 拆分
    /// （非命令步或无参数时为空数组）
    public var commandSegments: [String] {
        guard let arguments,
              let dict = ToolArguments.dictionary(from: arguments),
              let command = ToolArguments.string(dict, "command")
                ?? ToolArguments.string(dict, "code")
        else { return [] }
        return ActivityCommandSegments.split(command)
    }

    /// 所属分组下标（0＝MAIN；子会话按开始序 1…，编
    /// 号口径在 ActivityGrouping）
    public var isSubagentStep: Bool { parentSessionID != nil }
}

/// 输出留存上限：单步约 32KB（按 UTF-8 字节计）。
/// 超出截断并标注——完整原文在服务端会话记录里，
/// 详情页据标注如实告知，不假装全量。
public enum ActivityOutputCap {
    public static let byteLimit = 32 * 1024

    public static func cap(
        _ text: String
    ) -> (text: String, truncated: Bool) {
        let utf8 = text.utf8
        guard utf8.count > byteLimit else { return (text, false) }
        let sliced = String(
            decoding: utf8.prefix(byteLimit), as: UTF8.self
        )
        return (sliced, true)
    }
}

// MARK: - 复合命令拆条（详情页用）

/// 复合命令拆条：按换行与 ; ／ && ／ || 切分（引号
/// 与转义内的分隔符不切），详情页逐条列——行上的
/// 「N 条命令」从此有点开看全的去处。单个 | 是管
/// 道、2>&1 里的 & 是重定向，都不是分隔符。
public enum ActivityCommandSegments {
    public static func split(_ command: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        let chars = Array(command)
        var index = 0

        func flush() {
            let trimmed = current.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            if !trimmed.isEmpty { segments.append(trimmed) }
            current = ""
        }

        while index < chars.count {
            let ch = chars[index]
            if escaped {
                current.append(ch)
                escaped = false
                index += 1
                continue
            }
            if ch == "\\", !inSingle {
                escaped = true
                current.append(ch)
                index += 1
                continue
            }
            if ch == "'", !inDouble {
                inSingle.toggle()
                current.append(ch)
                index += 1
                continue
            }
            if ch == "\"", !inSingle {
                inDouble.toggle()
                current.append(ch)
                index += 1
                continue
            }
            if !inSingle, !inDouble {
                if ch == "\n" || ch == ";" {
                    flush()
                    index += 1
                    continue
                }
                if ch == "&" || ch == "|" {
                    if index + 1 < chars.count,
                       chars[index + 1] == ch {
                        flush()
                        index += 2
                        continue
                    }
                }
            }
            current.append(ch)
            index += 1
        }
        flush()
        return segments
    }
}

// MARK: - 内容句生成器（活动呈现专用）

/// 内容句生成（纯函数）：按工具名分派模板，只写参
/// 数与结果里真有的字段——对象取不到就省、计数取
/// 不到就不写，绝不编造。内容行是「一句人话描述
/// 这步干了什么」，不是命令原文（原文在详情页的
/// 参数全文里）。失败尾统一在模板外拼（终端类自
/// 带，含退出码）。
public enum ActivityContentLine {
    public static func make(
        toolName: String, arguments: String,
        rawResult: String?, resultFailed: Bool,
        exitCode: Int?,
        previewHint: String? = nil,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        let short = ToolCardClassifier.shortName(
            forToolName: toolName
        ).lowercased()
        let dict = ToolArguments.dictionary(from: arguments)
        let terminalFamily = short == "terminal"
            || short == "execute_code" || short == "shell"
        var base: String
        switch short {
        case "terminal", "execute_code", "shell":
            base = terminalLine(
                dict: dict, hasResult: rawResult != nil,
                resultFailed: resultFailed, exitCode: exitCode,
                previewHint: previewHint
            )
        case "read_file", "files_read", "file_preview":
            let name = fileName(in: dict)
            base = name != nil ? "读取了〈\(name!)〉" : "读取了文件"
        case "write_file", "files_write", "patch":
            let name = fileName(in: dict)
            base = name != nil ? "修改了〈\(name!)〉" : "修改了文件"
            if let counts = patchCounts(in: dict),
               counts.added + counts.removed > 0 {
                base += "（＋\(counts.added)/−\(counts.removed) 行）"
            }
        case "search_files":
            let pattern = ToolArguments.string(dict, "pattern")
                ?? ToolArguments.string(dict, "query")
            base = pattern != nil
                ? "搜索了「\(pattern!)」" : "搜索了文件内容"
            if let count = resultCount(in: rawResult) {
                base += "，找到 \(count) 条"
            }
        case "web_search":
            let query = ToolArguments.string(dict, "query")
            base = query != nil
                ? "搜索了「\(query!)」" : "进行了联网搜索"
            if let count = resultCount(in: rawResult) {
                base += "，找到 \(count) 条"
            }
        case "skills_list":
            base = "查看了技能列表"
        case "skill_view", "skill_manage":
            let name = ToolArguments.string(dict, "name")
                ?? ToolArguments.string(
                    ToolArguments.firstOperation(dict), "name"
                )
            base = name != nil ? "调用了技能〈\(name!)〉" : "调用了技能"
        case "delegate_task", "delegate", "subagent":
            base = delegateLine(dict: dict)
        case "browser_navigate":
            if let url = ToolArguments.string(dict, "url") {
                let host = URL(string: url)?.host ?? url
                base = "打开了〈\(host)〉"
            } else {
                base = "打开了网页"
            }
        case "vision_analyze":
            let image = ToolArguments.string(dict, "image_url")
                ?? ToolArguments.string(dict, "image")
            let name = image.map {
                ($0 as NSString).lastPathComponent
            }
            base = (name != nil && !name!.isEmpty)
                ? "分析了图片〈\(name!)〉" : "分析了图片"
        case "memory":
            base = memoryLine(dict: dict)
        case "todo":
            base = "更新了任务清单"
        case "clarify":
            base = "向你确认了一个问题"
        case "device_location":
            // 客户端工具（模型现调本机数据）：结果
            // 带 label 时直说读到了哪里，取不到只说
            // 读了位置，不编地名
            if let label = resultString(
                in: rawResult, key: "label"
            ) {
                base = "读取了你的位置（\(label)）"
            } else {
                base = "读取了你的位置"
            }
        case "device_calendar":
            let days = (dict?["days_ahead"] as? NSNumber)?
                .intValue ?? 4
            base = "读取了你今起 \(days) 天的日历"
            if let count = resultArrayCount(
                in: rawResult, key: "events"
            ) {
                base += "，共 \(count) 条日程"
            }
        case "device_reminders":
            base = "读取了你的提醒事项"
            if let count = resultArrayCount(
                in: rawResult, key: "items"
            ) {
                base += "，共 \(count) 条"
            }
        default:
            if short.hasPrefix("skill") {
                let name = ToolArguments.string(dict, "name")
                base = name != nil
                    ? "调用了技能〈\(name!)〉" : "调用了技能"
            } else {
                base = genericLine(
                    toolName: toolName, dict: dict, locale: locale
                )
            }
        }
        if resultFailed, !terminalFamily {
            base += "，失败"
        }
        return base
    }

    /// 终端类：「在〈cwd〉运行了〈命令要旨〉，已完成
    /// /失败（退出码 N）」；cwd 取不到省前段，要旨取
    /// 不到（直播无参数）以 preview 兜底、再取不到只
    /// 说「运行了命令」。进行中（无结果）不加状态尾。
    private static func terminalLine(
        dict: [String: Any]?, hasResult: Bool,
        resultFailed: Bool, exitCode: Int?,
        previewHint: String?
    ) -> String {
        let command = ToolArguments.string(dict, "command")
            ?? ToolArguments.string(dict, "code") ?? ""
        var gist = ActivityCommandSegments.split(command).first
        if gist == nil || gist!.isEmpty,
           let previewHint, !previewHint.isEmpty {
            gist = ActivityCommandSegments.split(previewHint).first
                ?? previewHint
        }
        let cwd = ToolArguments.string(dict, "workdir")
            ?? ToolArguments.string(dict, "cwd")
        let isDirectoryNavigation = command.range(
            of: #"^\s*(cd\s+[^;&|]+|pwd)\s*$"#,
            options: .regularExpression
        ) != nil
        var sentence: String
        if isDirectoryNavigation, let cwd, !cwd.isEmpty {
            sentence = command.trimmingCharacters(in: .whitespacesAndNewlines) == "pwd"
                ? "确认了工作目录〈\(cwd)〉"
                : "切换到工作目录〈\(cwd)〉"
        } else if let gist, !gist.isEmpty {
            sentence = "运行了〈\(ToolArguments.truncate(gist, limit: 60))〉"
        } else {
            sentence = "运行了命令"
        }
        if hasResult {
            if resultFailed {
                sentence += "，未成功"
                if let exitCode, exitCode != 0 {
                    sentence += "（退出码 \(exitCode)）"
                }
            } else {
                sentence += "，已完成"
            }
        }
        return sentence
    }

    /// 委派类：单任务「派分身去做〈任务名〉」；多任
    /// 务「派了 N 个分身，第一个去做〈任务名〉」；任
    /// 务名取不到只说派出了分身
    private static func delegateLine(
        dict: [String: Any]?
    ) -> String {
        var goals: [String] = []
        if let batch = dict?["tasks"] as? [[String: Any]] {
            for item in batch {
                if let goal = ToolArguments.string(item, "goal")
                    ?? ToolArguments.string(item, "task")
                    ?? ToolArguments.string(item, "prompt") {
                    goals.append(goal)
                }
            }
        }
        if goals.isEmpty,
           let goal = ToolArguments.string(dict, "goal")
            ?? ToolArguments.string(dict, "task")
            ?? ToolArguments.string(dict, "prompt") {
            goals.append(goal)
        }
        guard let first = goals.first else { return "派出了分身" }
        let gist = ToolArguments.truncate(first, limit: 40)
        if goals.count > 1 {
            return "派了 \(goals.count) 个分身，第一个去做〈\(gist)〉"
        }
        return "派分身去做〈\(gist)〉"
    }

    private static func memoryLine(
        dict: [String: Any]?
    ) -> String {
        let op = ToolArguments.firstOperation(dict)
        switch ToolArguments.string(op, "action") {
        case "add": return "写入了一条记忆"
        case "replace", "update": return "更新了一条记忆"
        case "remove", "delete": return "删除了一条记忆"
        case "search": return "查找了记忆"
        default: return "操作了记忆"
        }
    }

    /// 通用句：分类动作名＋主参数对象（url→域名、
    /// path→文件名、name/query 原样）；对象取不到只
    /// 留动作名。command 字段不进通用句（终端类已在
    /// 上面分派，杂牌命令工具宁缺毋滥）
    private static func genericLine(
        toolName: String, dict: [String: Any]?,
        locale: Locale
    ) -> String {
        let action = ToolCardClassifier.title(
            forToolName: toolName, arguments: "", locale: locale
        ) ?? ToolCardClassifier.fallbackTitle(
            forToolName: toolName, locale: locale
        )
        var object: String?
        if let url = ToolArguments.string(dict, "url") {
            object = URL(string: url)?.host ?? url
        } else if let path = ToolArguments.string(dict, "path")
            ?? ToolArguments.string(dict, "file_path")
            ?? ToolArguments.string(dict, "file") {
            let name = (path as NSString).lastPathComponent
            object = name.isEmpty ? path : name
        } else if let name = ToolArguments.string(dict, "name") {
            object = name
        } else if let query = ToolArguments.string(dict, "query") {
            object = query
        }
        guard let object, !object.isEmpty else { return action }
        return "\(action)〈\(ToolArguments.truncate(object, limit: 40))〉"
    }

    /// 文件对象名（path/file_path/file 三键序取，取文件名段）
    private static func fileName(
        in dict: [String: Any]?
    ) -> String? {
        guard let path = ToolArguments.string(dict, "path")
            ?? ToolArguments.string(dict, "file_path")
            ?? ToolArguments.string(dict, "file")
        else { return nil }
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? nil : name
    }

    /// 改动行数：patch 文本按 +/- 行计（排除 +++/---
    /// 头行）；replace 形态以 old/new_string 的行数
    /// 计。都取不到回 nil（调用方整段省略）
    private static func patchCounts(
        in dict: [String: Any]?
    ) -> (added: Int, removed: Int)? {
        if let patch = ToolArguments.string(dict, "patch") {
            var added = 0
            var removed = 0
            for line in patch.split(separator: "\n") {
                if line.hasPrefix("+"), !line.hasPrefix("+++") {
                    added += 1
                }
                if line.hasPrefix("-"), !line.hasPrefix("---") {
                    removed += 1
                }
            }
            return (added, removed)
        }
        if let old = ToolArguments.string(dict, "old_string"),
           let new = ToolArguments.string(dict, "new_string") {
            let removed = old.isEmpty ? 0
                : old.split(
                    separator: "\n", omittingEmptySubsequences: false
                ).count
            let added = new.isEmpty ? 0
                : new.split(
                    separator: "\n", omittingEmptySubsequences: false
                ).count
            return (added, removed)
        }
        return nil
    }

    /// 结果计数：total_count／matches／results 三形
    /// 序取，result 内层 JSON 递归一层；解不出回 nil
    private static func resultCount(
        in rawResult: String?
    ) -> Int? {
        guard let rawResult,
              let data = rawResult.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(
                  with: data
              )
        else { return nil }
        if let array = object as? [Any] { return array.count }
        guard let dict = object as? [String: Any] else {
            return nil
        }
        if let total = (dict["total_count"] as? NSNumber)?
            .intValue {
            return total
        }
        if let matches = dict["matches"] as? [Any] {
            return matches.count
        }
        if let results = dict["results"] as? [Any] {
            return results.count
        }
        if let inner = dict["result"] as? String {
            return resultCount(in: inner)
        }
        return nil
    }

    /// 结果对象里取字符串字段（客户端工具结果的
    /// label 等）：结果可能是内层 JSON 串（result
    /// 键包一层），递归一层；取不到回 nil 不编
    private static func resultString(
        in rawResult: String?, key: String
    ) -> String? {
        guard let rawResult,
              let data = rawResult.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(
                  with: data
              ),
              let dict = object as? [String: Any]
        else { return nil }
        if let value = dict[key] as? String, !value.isEmpty {
            return value
        }
        if let inner = dict["result"] as? String {
            return resultString(in: inner, key: key)
        }
        return nil
    }

    /// 结果对象里取数组字段计数（客户端工具结果
    /// 的 events/items）：同 resultString 的口径
    private static func resultArrayCount(
        in rawResult: String?, key: String
    ) -> Int? {
        guard let rawResult,
              let data = rawResult.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(
                  with: data
              ),
              let dict = object as? [String: Any]
        else { return nil }
        if let array = dict[key] as? [Any] {
            return array.count
        }
        if let inner = dict["result"] as? String {
            return resultArrayCount(in: inner, key: key)
        }
        return nil
    }
}

// MARK: - 条目工厂（记账落点）

/// 活动步组装：落定路由会话记录（transcript）重建
/// ——assistant 行的 tool_calls 与 tool 行按 call id
/// 配对，步的起时取 assistant 行时刻、止时取 tool
/// 行时刻，参数/结果全量入账；直播期由 ToolCard 直
/// 构（events 通道无参数全文，arguments 恒 nil，落
/// 定后以 transcript 重建补齐，与现行工具卡两期口
/// 径一致）。
public enum ActivityStepFactory {
    public static func records(
        from messages: [SessionMessage],
        sessionID: String, parentSessionID: String? = nil,
        locale: Locale = AppLocale.uiLocale
    ) -> [ActivityStepRecord] {
        let results = ToolTurnResults(messages)
        var records: [ActivityStepRecord] = []
        var seen = Set<String>()
        var recordIDs = Set<String>()
        var turn = 0
        for message in messages {
            if ToolTurnResults.startsTurn(message) {
                turn += 1
                seen.removeAll(keepingCapacity: true)
            }
            guard message.role == "assistant" else { continue }
            for (index, call) in message.toolCalls.enumerated() {
                let row = results[turn, call.id]
                let card = ToolCardBuilder.card(
                    for: call, index: index, in: message, row: row
                )
                guard seen.insert(card.id).inserted else { continue }
                var recordID = card.id
                if !recordIDs.insert(recordID).inserted {
                    recordID = "\(message.id)-\(index)-\(card.id)"
                    while !recordIDs.insert(recordID).inserted { recordID += "-" }
                }
                records.append(record(
                    from: card, sessionID: sessionID,
                    parentSessionID: parentSessionID,
                    startedAt: message.date?
                        .timeIntervalSince1970,
                    endedAt: row?.date?.timeIntervalSince1970,
                    rawResult: row?.content,
                    recordID: recordID, locale: locale
                ))
            }
        }
        return records
    }

    public static func record(
        from card: ToolCard, sessionID: String,
        parentSessionID: String? = nil,
        startedAt: Double? = nil, endedAt: Double? = nil,
        rawResult: String? = nil,
        recordID: String? = nil,
        locale: Locale = AppLocale.uiLocale
    ) -> ActivityStepRecord {
        let status: ActivityStepStatus
        switch ToolCardPresentation.state(of: card) {
        case .running: status = .running
        case .succeeded: status = .succeeded
        case .failed: status = .failed
        case .endedNoResult: status = .unconfirmed
        }
        let capped = card.result.map {
            ActivityOutputCap.cap($0)
        }
        let exit = exitCode(fromRawResult: rawResult)
        let content = ActivityContentLine.make(
            toolName: card.toolName,
            arguments: card.arguments ?? "",
            rawResult: rawResult ?? card.result,
            resultFailed: card.resultFailed,
            exitCode: exit,
            previewHint: card.summary.isEmpty ? nil : card.summary,
            locale: locale
        )
        return ActivityStepRecord(
            id: recordID ?? card.id, sessionID: sessionID,
            parentSessionID: parentSessionID,
            toolName: card.toolName,
            title: activityTitle(of: card),
            contentLine: content,
            arguments: card.arguments,
            output: capped?.text,
            outputTruncated: capped?.truncated ?? false,
            startedAt: startedAt, endedAt: endedAt,
            status: status, exitCode: exit
        )
    }

    /// 标题＝分类动作名＋短对象（文件名/域名/技能
    /// 名，≤24 字）；终端类对象是命令要旨、已在内
    /// 容句里，标题不重复拼
    private static func activityTitle(
        of card: ToolCard
    ) -> String {
        let dict = ToolArguments.dictionary(
            from: card.arguments ?? ""
        )
        var object: String?
        switch card.category {
        case .file:
            if let path = ToolArguments.string(dict, "path")
                ?? ToolArguments.string(dict, "file_path")
                ?? ToolArguments.string(dict, "file") {
                let name = (path as NSString).lastPathComponent
                object = name.isEmpty ? nil : name
            }
        case .browser:
            if let url = ToolArguments.string(dict, "url") {
                object = URL(string: url)?.host ?? url
            }
        case .skill:
            object = ToolArguments.string(dict, "name")
                ?? ToolArguments.string(
                    ToolArguments.firstOperation(dict), "name"
                )
        default:
            object = nil
        }
        guard let object, !object.isEmpty,
              !card.title.contains(object)
        else { return card.title }
        return "\(card.title)〈\(ToolArguments.truncate(object, limit: 24))〉"
    }

    /// 退出码：结果 JSON 的 exit_code（内层 result
    /// 字符串递归一层）；无此字段回 nil
    static func exitCode(fromRawResult raw: String?) -> Int? {
        guard let raw,
              let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(
                  with: data
              ),
              let dict = object as? [String: Any]
        else { return nil }
        if let code = (dict["exit_code"] as? NSNumber)?
            .intValue {
            return code
        }
        if let inner = dict["result"] as? String {
            return exitCode(fromRawResult: inner)
        }
        return nil
    }
}

// MARK: - 分组（MAIN / SUBAGENT 编号）

/// 一组步（一个会话的步账）：MAIN 恒第一组，子会
/// 话按开始时刻升序编 SUBAGENT 01、02…
public struct ActivityStepGroup: Equatable, Sendable, Identifiable {
    public let label: String
    public let sessionID: String
    public let steps: [ActivityStepRecord]

    public var id: String { sessionID }

    public init(
        label: String, sessionID: String,
        steps: [ActivityStepRecord]
    ) {
        self.label = label
        self.sessionID = sessionID
        self.steps = steps
    }
}

public enum ActivityGrouping {
    /// 组名：0 → MAIN；n → SUBAGENT 0n（两位数）
    public static func label(forGroupIndex index: Int) -> String {
        if index <= 0 { return "MAIN" }
        return index < 10
            ? "SUBAGENT 0\(index)" : "SUBAGENT \(index)"
    }

    /// 分组组装：主会话步为 MAIN；子会话按 startedAt
    /// 升序（缺失排末尾、同刻保传入序）编号。子会话
    /// 即便暂无步也成组（组头在、步为空，呈现层如实
    /// 显空，不藏会话存在）
    public static func groups(
        mainSessionID: String,
        mainSteps: [ActivityStepRecord],
        children: [(
            sessionID: String, startedAt: Double?,
            steps: [ActivityStepRecord]
        )]
    ) -> [ActivityStepGroup] {
        var result = [ActivityStepGroup(
            label: label(forGroupIndex: 0),
            sessionID: mainSessionID, steps: mainSteps
        )]
        let ordered = children.enumerated().sorted { lhs, rhs in
            let l = lhs.element.startedAt ?? .infinity
            let r = rhs.element.startedAt ?? .infinity
            if l != r { return l < r }
            return lhs.offset < rhs.offset
        }
        for (position, entry) in ordered.enumerated() {
            result.append(ActivityStepGroup(
                label: label(forGroupIndex: position + 1),
                sessionID: entry.element.sessionID,
                steps: entry.element.steps
            ))
        }
        return result
    }
}

// MARK: - 任务头（标题与总结段）

/// 任务标题收口：服务端给的标题若是文件系统路径
/// （CLI 会话以 cwd 为题的实拍形态），不许充数上
/// 卡——回落用户本轮原话（截 40 字），再回落一句
/// 话摘要，最后回落「对话」。
public enum ActivityRunTitle {
    public static func isPathLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("/")
            || trimmed.hasPrefix("~/")
            || trimmed.hasPrefix("file://") {
            return true
        }
        if trimmed.contains(" ") || trimmed.contains("\n") {
            return false
        }
        guard trimmed.contains("/") else { return false }
        let segments = trimmed.split(separator: "/")
        let knownRoots: Set<String> = [
            "Users", "home", "opt", "var", "tmp", "Volumes",
            "usr", "etc", "private",
        ]
        if let first = segments.first,
           knownRoots.contains(String(first)) {
            return true
        }
        if segments.contains("build")
            || segments.contains("Sources")
            || segments.contains("src") {
            return true
        }
        if let last = segments.last,
           last.contains("."), !last.hasPrefix(".") {
            return true
        }
        return false
    }

    public static func displayTitle(
        rawTitle: String?, summary: String?,
        firstUserText: String?,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        if let rawTitle = SessionTitleSanitizer.projectedSummary(rawTitle) {
            let trimmed = rawTitle.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            if !trimmed.isEmpty, !isPathLike(trimmed) {
                return trimmed
            }
        }
        if let firstUserText = SessionTitleSanitizer.projectedSummary(firstUserText) {
            let trimmed = firstUserText.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            if !trimmed.isEmpty {
                return ToolArguments.truncate(trimmed, limit: 40)
            }
        }
        if let summary = SessionTitleSanitizer.projectedSummary(summary) {
            let trimmed = summary.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            if !trimmed.isEmpty {
                return ToolArguments.truncate(trimmed, limit: 40)
            }
        }
        return L10n.string("对话", locale: locale)
    }
}

/// 总结段收口：优先本轮最终助手回复（取首段、并
/// 行、整词截断 300 字）；取不到用服务端会话的
/// last_activity_description；再取不到回 nil——呈
/// 现层整段不显，不编造。
public enum ActivityRunSummary {
    public static func make(
        finalAssistantText: String?,
        lastActivityDescription: String?
    ) -> String? {
        if let finalAssistantText {
            let paragraph = firstParagraph(of: finalAssistantText)
            if let paragraph, !paragraph.isEmpty {
                return ToolArguments.truncate(
                    paragraph, limit: 300
                )
            }
        }
        if let lastActivityDescription = SessionTitleSanitizer.projectedSummary(lastActivityDescription) {
            let trimmed = lastActivityDescription
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ToolArguments.truncate(trimmed, limit: 300)
            }
        }
        return nil
    }

    /// 首段：连续非空行并成一行（段间空行截断）
    private static func firstParagraph(
        of text: String
    ) -> String? {
        var lines: [String] = []
        for rawLine in text.split(
            separator: "\n", omittingEmptySubsequences: false
        ) {
            let line = rawLine.trimmingCharacters(
                in: .whitespaces
            )
            if line.isEmpty {
                if !lines.isEmpty { break }
                continue
            }
            lines.append(line)
        }
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: " ")
    }
}

public enum ActivityStepPresentation {
    /// Directory changes are useful execution evidence but provide little user-facing progress.
    /// Keep them in the full step archive and reveal them through the existing "earlier steps" action.
    public static func isRoutineDirectoryChange(_ step: ActivityStepRecord) -> Bool {
        guard ["terminal", "shell"].contains(ToolCardClassifier.shortName(forToolName: step.toolName).lowercased()),
              let command = ToolArguments.string(ToolArguments.dictionary(from: step.arguments ?? ""), "command") else { return false }
        let value = command.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.range(of: #"^cd\s+[^;&|]+$"#, options: .regularExpression) != nil
            || value == "pwd"
    }

    public static func progressLine(_ steps: [ActivityStepRecord], running: Bool) -> String? {
        guard !steps.isEmpty else { return nil }
        let succeeded = steps.filter { $0.status == .succeeded }.count
        let failed = steps.filter { $0.status == .failed }.count
        let active = steps.filter { $0.status == .running }.count
        let unconfirmed = steps.filter { $0.status == .unconfirmed }.count
        if running {
            let suffix = active > 0 ? " · \(active) 项进行中" : ""
            return "已记录 \(steps.count) 步 · \(succeeded) 步成功\(suffix)"
        }
        var parts = ["\(succeeded) 步成功"]
        if failed > 0 { parts.append("\(failed) 步失败") }
        if unconfirmed > 0 { parts.append("\(unconfirmed) 步结果待确认") }
        return "已记录 \(steps.count) 步 · " + parts.joined(separator: " · ")
    }

    public static func isDuplicateTitle(_ subtitle: String?, title: String) -> Bool {
        guard let subtitle else { return false }
        let normalized = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        let titleKey = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        return !normalized.isEmpty && normalized == titleKey
    }
}
