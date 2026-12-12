import Foundation

// MARK: - JSONValue（配置/动态字段的通用载体）

/// /api/config 全量配置、记忆 provider 配置值等动态 JSON 的载体：
/// 服务端字段随版本增减，写回时必须原样保留不认识的字段，
/// 不能用强类型模型解一遍再编回去（会丢字段）。
public enum JSONValue: Codable, Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else {
            self = .null
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        numberValue.flatMap { Int(exactly: $0) }
    }

    /// 展示用字符串：数字去掉无意义的小数尾，对象/数组不展开
    public var displayString: String {
        switch self {
        case .string(let value): return value
        case .number(let value):
            return value == value.rounded()
                ? String(Int64(value))
                : String(value)
        case .bool(let value): return value ? "true" : "false"
        case .object: return "{…}"
        case .array(let values): return "[\(values.count) 项]"
        case .null: return ""
        }
    }
}

// MARK: - GET /api/memory（记忆状态，需会话）

/// 实测样本（2026-11-08）：{"active": "", "providers": [{"name": "byterover",
/// "description": "…", "available": false, "configured": true,
/// "status": "unavailable", "setup": {…}}],
/// "builtin_files": {"memory": 0, "user": 0}}
/// active 为空串＝没有外部 provider 接管，内置记忆当值。
public struct MemoryStatus: Decodable, Sendable {
    public let active: String?
    public let providers: [MemoryProvider]
    public let builtinFiles: [String: Double]

    public struct MemoryProvider: Decodable, Sendable, Identifiable {
        public let name: String
        public let description: String?
        public let available: Bool?
        public let configured: Bool?
        public let status: String?

        public var id: String { name }
    }

    enum CodingKeys: String, CodingKey {
        case active
        case providers
        case builtinFiles = "builtin_files"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        active = try container.decodeIfPresent(String.self, forKey: .active)
        providers = try container.decodeIfPresent(
            [MemoryProvider].self, forKey: .providers
        ) ?? []
        builtinFiles = try container.decodeIfPresent(
            [String: Double].self, forKey: .builtinFiles
        ) ?? [:]
    }
}

// MARK: - GET /api/memory/providers/{name}/config（provider 配置表单）

/// 实测样本：{"name": "byterover", "label": "ByteRover",
/// "fields": [{"key": "…", "label": "…", "kind": "string",
/// "description": "…", "placeholder": "", "required": false,
/// "value": "", "is_set": false, "options": [], "url": "…"}]}
/// 写回走 PUT 同路径，body {"values": {key: value}}。
public struct MemoryProviderConfig: Decodable, Sendable {
    public let name: String?
    public let label: String?
    public let fields: [Field]

    enum CodingKeys: String, CodingKey {
        case name, label, fields
    }

    public struct Field: Decodable, Sendable, Identifiable {
        public let key: String
        public let label: String?
        public let kind: String?
        public let description: String?
        public let placeholder: String?
        public let required: Bool?
        public let value: JSONValue?
        public let isSet: Bool?
        public let options: [String]?

        public var id: String { key }

        enum CodingKeys: String, CodingKey {
            case key, label, kind, description, placeholder, required, value, options
            case isSet = "is_set"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        fields = try container.decodeIfPresent([Field].self, forKey: .fields) ?? []
    }
}

// MARK: - GET /api/skills（技能列表，需会话）

/// 实测样本：裸数组 [{"name": "…", "description": "…",
/// "category": "…", "locked": false, "enabled": true,
/// "usage": 0, "provenance": "builtin"}]
public struct SkillItem: Decodable, Sendable, Identifiable {
    public let name: String
    public let description: String?
    public let category: String?
    public let locked: Bool?
    public let enabled: Bool?
    public let usage: Double?
    public let provenance: String?

    public var id: String { name }
    public var isEnabled: Bool { enabled ?? true }

    private enum CodingKeys: String, CodingKey {
        case name, description, category, locked, enabled, usage, provenance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try? c.decodeIfPresent(String.self, forKey: .description)
        category = try? c.decodeIfPresent(String.self, forKey: .category)
        if let b = try? c.decodeIfPresent(Bool.self, forKey: .locked) {
            locked = b
        } else if let n = try? c.decodeIfPresent(Int.self, forKey: .locked) {
            locked = n != 0
        } else {
            locked = nil
        }
        if let b = try? c.decodeIfPresent(Bool.self, forKey: .enabled) {
            enabled = b
        } else if let n = try? c.decodeIfPresent(Int.self, forKey: .enabled) {
            enabled = n != 0
        } else {
            enabled = nil
        }
        if let d = try? c.decodeIfPresent(Double.self, forKey: .usage) {
            usage = d
        } else if let i = try? c.decodeIfPresent(Int.self, forKey: .usage) {
            usage = Double(i)
        } else {
            usage = nil
        }
        provenance = try? c.decodeIfPresent(String.self, forKey: .provenance)
    }

    public init(
        name: String, description: String? = nil, category: String? = nil,
        locked: Bool? = nil, enabled: Bool? = nil, usage: Double? = nil,
        provenance: String? = nil
    ) {
        self.name = name
        self.description = description
        self.category = category
        self.locked = locked
        self.enabled = enabled
        self.usage = usage
        self.provenance = provenance
    }
}

// MARK: - GET /api/skills/content?name=（技能内容）

/// 实测样本：{"name": "…", "content": "…", "path": "…"}
public struct SkillContent: Decodable, Sendable {
    public let name: String?
    public let content: String
    public let path: String?
}

// MARK: - /api/cron/jobs（定时任务，需会话）

/// 列表为裸数组。字段口径对官方桌面端类型定义（apps/desktop
/// 的 CronJob 接口）：enabled 必备，schedule 是对象（另有
/// schedule_display 现成展示串），last/next_run_at 是 ISO 串。
/// 创建走 POST（schedule 传字符串），更新走 PUT {"updates": {…}}。
public struct CronJob: Decodable, Sendable, Identifiable {
    public let id: String
    public let name: String?
    public let prompt: String?
    public let script: String?
    public let scheduleDisplay: String?
    public let scheduleRaw: JSONValue?
    public let enabled: Bool
    public let state: String?
    public let deliver: String?
    public let model: String?
    public let provider: String?
    public let lastRunAt: String?
    public let nextRunAt: String?
    public let lastError: String?
    /// 系统任务标记（服务端 2.8.0 起下发）：true = OneDay
    /// 轮回/记忆/目标提炼等内部任务，用户面隐藏
    public let isSystem: Bool?

    enum CodingKeys: String, CodingKey {
        case id, name, prompt, script, enabled, paused, state, deliver, model, provider
        case scheduleDisplay = "schedule_display"
        case scheduleRaw = "schedule"
        case lastRunAt = "last_run_at"
        case nextRunAt = "next_run_at"
        case lastError = "last_error"
        case isSystem = "is_system"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
        script = try container.decodeIfPresent(String.self, forKey: .script)
        scheduleDisplay = try container.decodeIfPresent(String.self, forKey: .scheduleDisplay)
        scheduleRaw = try container.decodeIfPresent(JSONValue.self, forKey: .scheduleRaw)
        // enabled 缺失时用 paused 反推（旧形态兼容），再缺默认启用
        if let value = try container.decodeIfPresent(Bool.self, forKey: .enabled) {
            enabled = value
        } else if let paused = try container.decodeIfPresent(Bool.self, forKey: .paused) {
            enabled = !paused
        } else {
            enabled = true
        }
        state = try container.decodeIfPresent(String.self, forKey: .state)
        deliver = try container.decodeIfPresent(String.self, forKey: .deliver)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        provider = try container.decodeIfPresent(String.self, forKey: .provider)
        lastRunAt = try container.decodeIfPresent(String.self, forKey: .lastRunAt)
        nextRunAt = try container.decodeIfPresent(String.self, forKey: .nextRunAt)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError)
        isSystem = try container.decodeIfPresent(Bool.self, forKey: .isSystem)
    }

    public var isManagedContentSchedule: Bool {
        if script == "feed_ideas_tick.py" { return true }
        switch name?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "有天 每日动态", "有天 每日点子", "有天 动态点子原生 tick",
             "Hodie 每日动态", "Hodie 每日点子", "Hodie 动态点子原生 tick",
             "OneDay 每日动态", "OneDay 每日点子", "OneDay 动态点子原生 tick",
             "每日早报（平替旧动态页）", "每日点子生成":
            return true
        default:
            return false
        }
    }

    /// 计划展示串：优先服务端 schedule_display，其次从
    /// schedule 对象/字符串里取可读字段，都没有给占位。
    public var scheduleText: String {
        if let scheduleDisplay, !scheduleDisplay.isEmpty {
            return scheduleDisplay
        }
        switch scheduleRaw {
        case .string(let value):
            return value
        case .object(let object):
            for key in ["expression", "expr", "cron", "display", "summary"] {
                if let value = object[key]?.stringValue, !value.isEmpty {
                    return value
                }
            }
            return "自定义计划"
        default:
            return "—"
        }
    }

    /// 标题：name 缺失时用 prompt 首行，再缺用 id 前缀
    public var title: String {
        if let name, !name.isEmpty { return name }
        if let prompt, !prompt.isEmpty {
            return String(prompt.split(separator: "\n").first ?? "")
        }
        return "任务 \(id.prefix(8))"
    }
}

// MARK: - /api/cron/blueprints（定时任务蓝图，§388 H6）
//
// 部署实查（v0.23.0 web_routers/cron.py:929＋cron/blueprint_
// catalog.py blueprint_catalog_entry）：GET 返回
// {"blueprints":[条目]}，条目＝表单模式＋现成命令/深链/计划
// 人话；POST /api/cron/blueprints/instantiate {blueprint,
// values} 按 fields 填空建任务，校验失败 422 字段级报错。
// 蓝图是服务端单源（内置目录＋插件蓝图），App 只拉取渲染、
// 不落本地副本。

/// 蓝图的一个填空槽：type ∈ time/enum/text/weekdays（服务端
/// _SLOT_TYPES 闭集）；default 是任意 JSON 值（多为字符串）
public struct CronBlueprintField: Decodable, Sendable, Identifiable {
    public let name: String
    public let type: String
    public let label: String
    public let defaultValue: JSONValue?
    public let options: [String]
    public let optional: Bool
    /// false＝options 只是建议（如 deliver 槽，真实可选集随
    /// 网关配置变，服务端下游再校验）
    public let strict: Bool
    public let help: String

    public var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, type, label, options, optional, strict, help
        case defaultValue = "default"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? "text"
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? name
        defaultValue = try container.decodeIfPresent(JSONValue.self, forKey: .defaultValue)
        options = try container.decodeIfPresent([String].self, forKey: .options) ?? []
        optional = try container.decodeIfPresent(Bool.self, forKey: .optional) ?? false
        strict = try container.decodeIfPresent(Bool.self, forKey: .strict) ?? true
        help = try container.decodeIfPresent(String.self, forKey: .help) ?? ""
    }

    public init(
        name: String, type: String, label: String,
        defaultValue: JSONValue? = nil, options: [String] = [],
        optional: Bool = false, strict: Bool = true, help: String = ""
    ) {
        self.name = name
        self.type = type
        self.label = label
        self.defaultValue = defaultValue
        self.options = options
        self.optional = optional
        self.strict = strict
        self.help = help
    }

    /// 表单初始文本：默认值按 JSON 形态摊平（字符串原样、
    /// 数字/布尔转字面），无默认给空串
    public var defaultText: String {
        switch defaultValue {
        case .string(let value): return value
        case .number(let value):
            return value == value.rounded()
                ? String(Int(value)) : String(value)
        case .bool(let value): return value ? "true" : "false"
        default: return ""
        }
    }

    public var isTime: Bool { type == "time" }
    public var isEnum: Bool { type == "enum" }
    public var isWeekdays: Bool { type == "weekdays" }
}

/// 一张蓝图（模板）：服务端表单模式原样建模，未知键忽略
public struct CronBlueprint: Decodable, Sendable, Identifiable {
    public let key: String
    public let title: String
    public let description: String
    public let category: String
    public let tags: [String]
    public let fields: [CronBlueprintField]
    /// "builtin" / "plugin"
    public let source: String?
    public let plugin: String?
    /// 计划模板原文（如 "{minute} {hour} * * *"），仅展示参考
    public let schedule: String?
    /// 计划人话（如 "daily at 08:00"，服务端按默认值生成）
    public let scheduleHuman: String?
    public let command: String?
    public let appUrl: String?

    public var id: String { key }

    private enum CodingKeys: String, CodingKey {
        case key, title, description, category, tags, fields
        case source, plugin, schedule, scheduleHuman, command, appUrl
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? key
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        category = try container.decodeIfPresent(String.self, forKey: .category) ?? ""
        tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        fields = try container.decodeIfPresent([CronBlueprintField].self, forKey: .fields) ?? []
        source = try container.decodeIfPresent(String.self, forKey: .source)
        plugin = try container.decodeIfPresent(String.self, forKey: .plugin)
        schedule = try container.decodeIfPresent(String.self, forKey: .schedule)
        scheduleHuman = try container.decodeIfPresent(String.self, forKey: .scheduleHuman)
        command = try container.decodeIfPresent(String.self, forKey: .command)
        appUrl = try container.decodeIfPresent(String.self, forKey: .appUrl)
    }

    public init(
        key: String, title: String, description: String = "",
        category: String = "", tags: [String] = [],
        fields: [CronBlueprintField] = [], source: String? = nil,
        plugin: String? = nil, schedule: String? = nil,
        scheduleHuman: String? = nil, command: String? = nil,
        appUrl: String? = nil
    ) {
        self.key = key
        self.title = title
        self.description = description
        self.category = category
        self.tags = tags
        self.fields = fields
        self.source = source
        self.plugin = plugin
        self.schedule = schedule
        self.scheduleHuman = scheduleHuman
        self.command = command
        self.appUrl = appUrl
    }
}

public struct CronBlueprintsResponse: Decodable, Sendable {
    public let blueprints: [CronBlueprint]

    private enum CodingKeys: String, CodingKey { case blueprints }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        blueprints = try container.decodeIfPresent(
            [CronBlueprint].self, forKey: .blueprints
        ) ?? []
    }
}

/// 蓝图填空组装（纯函数，钉测把守）：文本值按槽定义收敛为
/// instantiate 的 values——必填槽空值即整单不成立（返回
/// nil）；可选槽空值不带；其余原样带字符串（服务端 fill
/// 链对 time/enum/weekdays/text 均按字符串校验）
public enum CronBlueprintFill {
    public static func values(
        fields: [CronBlueprintField], texts: [String: String]
    ) -> [String: JSONValue]? {
        var result: [String: JSONValue] = [:]
        for field in fields {
            let raw = (texts[field.name] ?? field.defaultText)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty {
                if field.optional { continue }
                return nil
            }
            result[field.name] = .string(raw)
        }
        return result
    }
}

// MARK: - /api/cron/delivery-targets（投递目标，§388 H6）
//
// 部署实查（web_routers/cron.py:754＋cron/scheduler_delivery
// .py:527）：GET 返回 {"targets":[…]}，local 打头，其后是
// 已接网关平台；平台没设主频道时 home_target_set=false 仍
// 列出，UI 须如实标注而不是藏掉。

public struct CronDeliveryTarget: Decodable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let homeTargetSet: Bool
    public let homeEnvVar: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case homeTargetSet = "home_target_set"
        case homeEnvVar = "home_env_var"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        homeTargetSet = try container.decodeIfPresent(
            Bool.self, forKey: .homeTargetSet
        ) ?? false
        homeEnvVar = try container.decodeIfPresent(String.self, forKey: .homeEnvVar)
    }

    public init(id: String, name: String, homeTargetSet: Bool, homeEnvVar: String? = nil) {
        self.id = id
        self.name = name
        self.homeTargetSet = homeTargetSet
        self.homeEnvVar = homeEnvVar
    }

    /// 行尾标注：没设主频道时点明（选了也投不到主频道）
    public var availabilityNote: String? {
        homeTargetSet ? nil : "未设主频道"
    }
}

public struct CronDeliveryTargetsResponse: Decodable, Sendable {
    public let targets: [CronDeliveryTarget]

    private enum CodingKeys: String, CodingKey { case targets }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        targets = try container.decodeIfPresent(
            [CronDeliveryTarget].self, forKey: .targets
        ) ?? []
    }
}

// MARK: - /api/sessions（服务端会话，需会话）

/// 实测样本：{"sessions": [{"id": "…", "source": "dashboard",
/// "session_key": "…", "display_name": null, "model": "…",
/// "started_at": 1762…, "ended_at": null, "end_reason": null,
/// "message_count": 7, "tool_call_count": 0, "input_tokens": 0,
/// "output_tokens": 0, …}], "total": 3, "limit": 3, "offset": 0}
/// started_at/ended_at 是 epoch 数值（秒或毫秒，解码后按量级归一）。
/// 定时任务运行记录（/api/cron/jobs/{id}/runs 的 {"runs": […]}）
/// 与本结构同构（官方口径 runs 即 sessions），共用此模型。
/// 0.18.0（A 期专题二）：列表行本就带 title/title_source/
/// archived/pinned（2026-11-09 晚带登录态实拉样本坐实：
/// 28 条中 26 条 llm 标题、2 条 title 为 null 即 Qwen 会
/// 话标题升级失败者）——0.6.1 前客户端只解码 display_
/// name（渠道身份列、API 会话恒 null）从未声明 title，
/// 「接口无 title」系客户端口径误判、就此更正。
public struct ServerSession: Sendable, Identifiable {
    public let id: String
    public let source: String?
    public let sessionKey: String?
    public let displayName: String?
    /// 服务端会话标题本体（state.db sessions.title）：
    /// Hermes 两段式自动标题（derived 占位→llm 升级）与
    /// 手动改名的落点，来源看 titleSource
    public let serverTitle: String?
    /// 标题来源：user（手动）/llm（AI 生成）/derived
    /// （占位）；缺失或标题为空时为 nil 或其他值
    public let titleSource: String?
    /// 服务端归档位（PATCH {archived} 的落点，0.18.0
    /// 起归档走服务端本体、本地归档集合只剩迁移输入）
    public let isArchived: Bool?
    /// 服务端置顶位（PATCH {pinned} 的落点）
    public let isPinned: Bool?
    public let model: String?
    public let profile: String?
    public let startedAt: Double?
    public let endedAt: Double?
    public let endReason: String?
    public let messageCount: Int?
    public let toolCallCount: Int?
    public let inputTokens: Double?
    public let outputTokens: Double?
    /// 会话行当前的 mutation 修订号（0.27.0）：Dash-
    /// board 面的会话写（PATCH 改名/归档等）走围栏
    /// 协议——请求须带 expected_revision 等于此值，
    /// 无围栏必 409 client_upgrade_required（本包生
    /// 产实证）；网关面投影可能不带此字段，故可选。
    /// **不许带默认值**：0.50.30 CI 实证——本条与下
    /// 条代次原带 `= nil` 时，合成解码对带默认值的属
    /// 性不取值（JSON 有键仍解出 nil，全仓首个断言
    /// 解码值的单测才照出）；直构点须显式传 nil
    public let runtimeRevision: Int?
    /// 会话行当前的 mutation 代次（0.50.30）：围栏
    /// DELETE 须三参数齐发（request_id＋expected_
    /// revision＋expected_generation，见 DESIGN
    /// §204.6）——详情 GET 回行带 runtime_generation、
    /// 列表投影不带，故同为可选、不带默认值（同上）
    public let runtimeGeneration: Int?
    /// 父会话 id（子会话/分身会话回指主会话，活动分
    /// 组 SUBAGENT 编号的数据源，2026-12-02）：主会
    /// 话为 nil；服务端 state.db sessions 本体字段，
    /// 列表投影带不带以服务端为准，缺失即 nil 不编造
    public let parentSessionID: String?
    /// 服务端最近活动描述（活动卡总结段的兜底数据
    /// 源，2026-12-02）：缺失即 nil
    public let lastActivityDescription: String?
    /// 会话工作目录（CLI 会话以 cwd 为题的来源）：
    /// 仅作溯源，呈现层不拿它充标题（见 Activity-
    /// RunTitle）
    public let sessionCwd: String?

    enum CodingKeys: String, CodingKey {
        case id, source, model, profile
        case sessionKey = "session_key"
        case displayName = "display_name"
        case serverTitle = "title"
        case titleSource = "title_source"
        case isArchived = "archived"
        case isPinned = "pinned"
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case endReason = "end_reason"
        case messageCount = "message_count"
        case toolCallCount = "tool_call_count"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case runtimeRevision = "runtime_revision"
        case runtimeGeneration = "runtime_generation"
        case parentSessionID = "parent_session_id"
        case lastActivityDescription = "last_activity_description"
        case sessionCwd = "cwd"
    }

    /// 开始时间（epoch 量级归一：>1e11 视为毫秒）
    public var startedDate: Date? {
        guard let startedAt else { return nil }
        return Date(timeIntervalSince1970: startedAt > 1e11 ? startedAt / 1000 : startedAt)
    }

    public var endedDate: Date? {
        guard let endedAt else { return nil }
        return Date(timeIntervalSince1970: endedAt > 1e11 ? endedAt / 1000 : endedAt)
    }

    /// 是否活跃：没有结束时间即仍在进行
    public var isActive: Bool { endedAt == nil }
}

extension ServerSession: Decodable {
    /// 自定义解码（删除 409 热修，报告 §2.2）：生产详
    /// 情回包的 archived/pinned 是 sqlite 原样数字
    /// （`"archived": 0`），合成解码对 Bool? 字段遇数
    /// 字直接抛错、整行解不出——删除/PATCH 取围栏的
    /// 详情 GET 因此恒失败并静默裸发。本解码只对这两
    /// 个字段放宽：Bool 与 0/1 数字都收；其余字段与
    /// 合成解码同口径。放在 extension 里保住成员初始
    /// 化器（直构点不受影响）。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        sessionKey = try container.decodeIfPresent(String.self, forKey: .sessionKey)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        serverTitle = try container.decodeIfPresent(String.self, forKey: .serverTitle)
        titleSource = try container.decodeIfPresent(String.self, forKey: .titleSource)
        isArchived = Self.flexibleBool(container, .isArchived)
        isPinned = Self.flexibleBool(container, .isPinned)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        profile = try container.decodeIfPresent(String.self, forKey: .profile)
        startedAt = try container.decodeIfPresent(Double.self, forKey: .startedAt)
        endedAt = try container.decodeIfPresent(Double.self, forKey: .endedAt)
        endReason = try container.decodeIfPresent(String.self, forKey: .endReason)
        messageCount = try container.decodeIfPresent(Int.self, forKey: .messageCount)
        toolCallCount = try container.decodeIfPresent(Int.self, forKey: .toolCallCount)
        inputTokens = try container.decodeIfPresent(Double.self, forKey: .inputTokens)
        outputTokens = try container.decodeIfPresent(Double.self, forKey: .outputTokens)
        runtimeRevision = try container.decodeIfPresent(Int.self, forKey: .runtimeRevision)
        runtimeGeneration = try container.decodeIfPresent(Int.self, forKey: .runtimeGeneration)
        parentSessionID = try container.decodeIfPresent(String.self, forKey: .parentSessionID)
        lastActivityDescription = try container.decodeIfPresent(String.self, forKey: .lastActivityDescription)
        sessionCwd = try container.decodeIfPresent(String.self, forKey: .sessionCwd)
    }

    /// Bool 或 0/1 数字都解；键缺失/为 null/异形回 nil
    private static func flexibleBool(
        _ container: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys
    ) -> Bool? {
        if let value = try? container.decodeIfPresent(Bool.self, forKey: key) {
            return value
        }
        if let value = try? container.decodeIfPresent(Double.self, forKey: key) {
            return value != 0
        }
        return nil
    }
}

extension ServerSession {
    /// 标题：display_name 优先，其次来源＋时间，最后 id 前缀
    public var title: String {
        if let displayName = SessionTitleSanitizer.projectedSummary(displayName), !displayName.isEmpty { return displayName }
        if let source, !source.isEmpty { return "\(source) 会话" }
        return "会话 \(id.prefix(8))"
    }
}

/// GET /api/sessions/{id}/mutation-snapshot 回包
/// （删除 409 热修，报告 §1.2/§2.4）：围栏身份的官
/// 方指定来源——小回包只有身份四件，没有详情 GET
/// 的 42KB 杂质（system_prompt 全文等）。exists 为
/// false＝会话已不在（删除目的已达成）。
/// request_id 不在此包内：由客户端每次尝试新铸。
public struct SessionMutationSnapshot: Decodable, Sendable {
    public let sessionID: String?
    public let exists: Bool?
    public let runtimeRevision: Int?
    public let runtimeGeneration: Int?

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case exists
        case runtimeRevision = "runtime_revision"
        case runtimeGeneration = "runtime_generation"
    }
}

/// 服务端错误码解析（删除 409 热修，报告 §2.3）：
/// Hermes 的拒删/拒改回包形如 {"detail":"revision_
/// conflict"} 或 {"detail":"client_upgrade_required:
/// this app is out of sync…"}——取 detail 冒号前的码
/// 本体。发送层此前把响应体整个丢弃，这类码到不了
/// 客户端逻辑，用户只剩一句裸「状态 409」。
public enum HermesServerErrorCode {
    public static func parse(_ body: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: body),
            let dict = object as? [String: Any],
            let detail = dict["detail"] as? String
        else { return nil }
        let code = detail
            .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard !code.isEmpty,
              code.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
        else { return nil }
        return code
    }
}

/// 删除一次尝试的收口分流（删除 409 热修，报告
/// §1.3）：纯函数、单测把守，客户端只许照此执行。
public enum SessionDeleteDirective: Sendable, Equatable {
    /// 目标已达成：2xx，或 404（已删/本就不存在，
    /// DELETE 幂等口径下视为成功）
    case done
    /// revision_conflict：身份已过期——重读 snapshot
    /// 拿最新值立即再试
    case retryWithFreshIdentity
    /// session_busy：turn 在跑/排队——短等后重读再试，
    /// 预算耗尽报 sessionBusy 人话，不许裸甩 409
    case retryAfterBusy
    /// 其余（身份类拒/服务器错/未知码）：如实上抛，
    /// 不许盲目重试、更不许降级裸发
    case fail

    public static func directive(status: Int, serverCode: String?) -> SessionDeleteDirective {
        if (200...299).contains(status) || status == 404 {
            return .done
        }
        guard status == 409 else { return .fail }
        switch serverCode {
        case "revision_conflict":
            return .retryWithFreshIdentity
        case "session_busy":
            return .retryAfterBusy
        default:
            return .fail
        }
    }
}

/// D3/D2 rewind 请求体（DESIGN §352，批 0 实测契约）：
/// `POST /api/sessions/{id}/rewind`——四字段缺一不可：
/// target 必须 Int 直发（服务端 validate_action 要求
/// `type is int and >0`，按 string 发必吃 400 invalid_
/// params）；expected_generation 在围栏集内、缺失必被
/// 端点层以「Invalid rewind payload」拒。专用 Encodable
/// 结构体直编——不走 JSONValue.number(Double)，避免整
/// 数被编成浮点字面量（契约测试以编码串钉死）
public struct RewindRequest: Encodable, Sendable, Equatable {
    public let requestID: String
    public let expectedRevision: Int
    public let expectedGeneration: Int
    public let targetMessageID: Int

    public init(
        requestID: String, expectedRevision: Int,
        expectedGeneration: Int, targetMessageID: Int
    ) {
        self.requestID = requestID
        self.expectedRevision = expectedRevision
        self.expectedGeneration = expectedGeneration
        self.targetMessageID = targetMessageID
    }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case expectedRevision = "expected_revision"
        case expectedGeneration = "expected_generation"
        case targetMessageID = "target_message_id"
    }
}

/// rewind 200 回执（批 0 真调用实测形态，2026-11-22）：
/// {ok, session_id, revision（新）, execution_generation
/// （新）, operation: "rewind", rewound_count, target_
/// message{…行全字段}, new_head_id, replacement_message
/// _id}。客户端不定状态于回执——成败以事后 transcript
/// 对账为真源（施工图 §一），本模型只作留痕/测试钉；
/// 行 id 在 JSON 里是整数，但解码口径与 SessionMessage
/// .id 同律走 Double 再 Int(exactly:) 收口，防服务端
/// 序列化形态漂移把整包打死
public struct RewindReceipt: Decodable, Sendable {
    public let ok: Bool?
    public let sessionID: String?
    public let revision: Int?
    public let executionGeneration: Int?
    public let operation: String?
    public let rewoundCount: Int?
    private let newHeadIDValue: Double?
    private let replacementMessageIDValue: Double?

    public var newHeadRowID: Int? {
        newHeadIDValue.flatMap { Int(exactly: $0) }
    }

    public var replacementMessageRowID: Int? {
        replacementMessageIDValue.flatMap { Int(exactly: $0) }
    }

    enum CodingKeys: String, CodingKey {
        case ok
        case sessionID = "session_id"
        case revision
        case executionGeneration = "execution_generation"
        case operation
        case rewoundCount = "rewound_count"
        case newHeadIDValue = "new_head_id"
        case replacementMessageIDValue = "replacement_message_id"
    }

    public init(
        ok: Bool? = nil, sessionID: String? = nil,
        revision: Int? = nil, executionGeneration: Int? = nil,
        operation: String? = nil, rewoundCount: Int? = nil,
        newHeadRowID: Int? = nil, replacementMessageRowID: Int? = nil
    ) {
        self.ok = ok
        self.sessionID = sessionID
        self.revision = revision
        self.executionGeneration = executionGeneration
        self.operation = operation
        self.rewoundCount = rewoundCount
        self.newHeadIDValue = newHeadRowID.map(Double.init)
        self.replacementMessageIDValue = replacementMessageRowID
            .map(Double.init)
    }
}

/// rewind 失败分类器（DESIGN §352，照 SessionDelete-
/// Directive 同构）：输入 (HTTP 状态, detail 码本体)，
/// 码字面以批 0 实测为准——target 指 assistant 行 →
/// 400 invalid_params；过期 generation → 409 stale_
/// generation；缺 generation 是端点层 400（客户端恒
/// 带、归 fail 不重试）
public enum RewindDirective: Sendable, Equatable {
    /// 2xx：截断已落，进提交步
    case done
    /// 409 围栏冲突（stale_generation/revision_
    /// conflict）：先对账（尾行已截断＝回执丢失的假
    /// 冲突、直接 done），未截断才以新围栏重试
    case reconcileConflict
    /// session_busy：短等（1.5s/3s，DELETE 先例档
    /// 位）后重读再试
    case retryAfterBusy
    /// 400 invalid_params：目标不合法（assistant 行/
    /// 未知 id/已回收行），不重试
    case failInvalidTarget
    /// 其余（鉴权/服务器错/未知码/端点层拒）：如实
    /// 上抛，不盲重试
    case fail

    public static func directive(
        status: Int, serverCode: String?
    ) -> RewindDirective {
        if (200...299).contains(status) {
            return .done
        }
        switch status {
        case 409:
            switch serverCode {
            case "stale_generation", "revision_conflict":
                return .reconcileConflict
            case "session_busy":
                return .retryAfterBusy
            default:
                return .fail
            }
        case 400:
            return serverCode == "invalid_params"
                ? .failInvalidTarget : .fail
        default:
            return .fail
        }
    }
}

public struct SessionsPage: Decodable, Sendable {
    public let sessions: [ServerSession]
    public let total: Int?

    public init(from decoder: Decoder) throws {
        // 兼容两种形态：{"sessions": [...]} 与裸数组
        if var container = try? decoder.unkeyedContainer() {
            var items: [ServerSession] = []
            while !container.isAtEnd {
                if let item = try? container.decode(ServerSession.self) {
                    items.append(item)
                }
            }
            sessions = items
            total = items.count
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 内核0期保数据闸：缺 sessions 字段是坏响应，
        // 不是空名单——抛错让调用方保留旧名单，绝不
        // 当「服务端已无会话」清本地数据
        sessions = try container.decode(
            [ServerSession].self, forKey: .sessions)
        total = try container.decodeIfPresent(Int.self, forKey: .total)
    }

    enum CodingKeys: String, CodingKey {
        case sessions, total
    }
}

/// 建会话回执（POST /api/sessions，0.7.0 主线钦定建线用）：
/// 回执形态以实查为准宽容——{"session": {...}} 包裹与裸
/// 会话对象两种都收，只取建成的会话本体
public struct CreatedSession: Decodable, Sendable {
    public let session: ServerSession

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let wrapped = try? container.decode(ServerSession.self, forKey: .session) {
            session = wrapped
            return
        }
        session = try ServerSession(from: decoder)
    }

    enum CodingKeys: String, CodingKey {
        case session
    }
}

/// 定时任务运行记录：{"runs": [SessionInfo]}（与会话同构）
public struct CronRunsResponse: Decodable, Sendable {
    public let runs: [ServerSession]

    public init(from decoder: Decoder) throws {
        if var container = try? decoder.unkeyedContainer() {
            var items: [ServerSession] = []
            while !container.isAtEnd {
                if let item = try? container.decode(ServerSession.self) {
                    items.append(item)
                }
            }
            runs = items
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        runs = try container.decodeIfPresent([ServerSession].self, forKey: .runs) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case runs
    }
}

// MARK: - GET /api/sessions/{id}/messages（会话消息）

/// 一次工具调用（assistant 消息的 tool_calls 元素，0.8.0
/// P1 富内容）：生产实查形态 {"id": "call_…", "call_id":
/// 同值, "type": "function", "function": {"name": …,
/// "arguments": "JSON 字符串"}}——fixture 冻在
/// RichContentTests（会话 audit-browser-20261109 等）。
public struct SessionToolCall: Decodable, Sendable, Equatable {
    public let id: String
    public let name: String
    /// function.arguments 原文（JSON 字符串，可为空串）
    public let arguments: String

    private struct FunctionBody: Decodable {
        let name: String?
        let arguments: String?
    }

    enum CodingKeys: String, CodingKey {
        case id, callID = "call_id", function
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? container.decodeIfPresent(String.self, forKey: .callID)
            ?? ""
        let function = try container.decodeIfPresent(
            FunctionBody.self, forKey: .function
        )
        name = function?.name ?? ""
        arguments = function?.arguments ?? ""
    }

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// 服务端随消息下发的工具调用展示标签（tool_call_labels，
/// 0.8.0 实查：仅部分消息带）：{"<call_id>": [{"kind":
/// "mcp", "app": "Box", "action": "browser navigate",
/// "text": "Box · browser navigate", "name":
/// "mcp__box__browser_navigate", …}]}。只取 text/name 作
/// 未知工具的标题兜底，标题主口径仍是客户端中文映射。
public struct SessionToolCallLabel: Decodable, Sendable, Equatable {
    public let text: String?
    public let name: String?

    public init(text: String?, name: String?) {
        self.text = text
        self.name = name
    }
}

/// 消息反应一条（台账 187）：服务端 display_metadata
/// ["reactions"] 的元素与 PUT/DELETE /v1/reactions
/// 回执同形——{emoji, author, at, seen?}。author 只
/// 两值："user"（本机用户）与 "agent"（助手经工具路
/// 自点）；Tapback 语义由服务端强制（一人一条、异点
/// 替换、同点取消），客户端只镜像不裁决。seen 是助
/// 手感知公告的消费标记（服务端内部账），呈现不读
public struct MessageReaction: Codable, Sendable, Equatable {
    public let emoji: String
    public let author: String
    public let at: Double?
    public let seen: Bool?

    public init(
        emoji: String, author: String,
        at: Double? = nil, seen: Bool? = nil
    ) {
        self.emoji = emoji
        self.author = author
        self.at = at
        self.seen = seen
    }

    /// 本机用户的反应（author 分型单点，不许散写字面量比对）
    public var isOwn: Bool { author == "user" }

    /// 助手的反应（author 分型单点，同 isOwn 口径）
    public var isAgent: Bool { author == "agent" }
}

/// 反应口径收敛（台账 187）：动作面反应排的固定集与
/// 镜像组装只此一处——排内集是用户拍板的样板 8 个
/// （单排、无展开层）；乐观组装与服务端 Tapback 语
/// 义同构（自己的至多一条、异点替换、nil 即撤回）
public enum MessageReactions {
    public static let palette: [String] = [
        "👍", "❤️", "😂", "😮", "😢", "🙏", "🔥", "🎉",
    ]

    /// 自己的现反应（至多一个）
    public static func ownEmoji(
        in reactions: [MessageReaction]
    ) -> String? {
        reactions.first { $0.isOwn }?.emoji
    }

    /// 助手的现反应（至多一个，Tapback 语义服务端强制）
    public static func agentEmoji(
        in reactions: [MessageReaction]
    ) -> String? {
        reactions.first { $0.isAgent }?.emoji
    }

    /// 自己的全部反应段（§432 分工：pill 只承 own
    /// 段，agent 段走气泡角标，两面不合并）。
    /// 2026-11-27 聚合修正：同一 emoji 只保留一条
    /// （Material Design / iOS Messages 通行口径），
    /// 服务端若下发重复不再直接显示多枚
    public static func ownReactions(
        in reactions: [MessageReaction]
    ) -> [MessageReaction] {
        var seen: Set<String> = []
        return reactions.filter { reaction in
            guard reaction.isOwn else { return false }
            if seen.contains(reaction.emoji) {
                return false
            }
            seen.insert(reaction.emoji)
            return true
        }
    }

    /// 乐观镜像组装：以 emoji 替换自己的那条（nil＝
    /// 撤回），助手的那条原样保留、序不变
    public static func applying(
        own emoji: String?, to reactions: [MessageReaction],
        at: Double? = nil
    ) -> [MessageReaction] {
        var next = reactions.filter { !$0.isOwn }
        if let emoji {
            next.append(
                MessageReaction(emoji: emoji, author: "user", at: at)
            )
        }
        return next
    }
}

/// PUT/DELETE /v1/reactions/{session_id}/{row_id} 回执
/// （台账 187）：{row_id, reactions}——reactions 是该行
/// 写后的服务端全集，客户端以它覆写镜像自愈
public struct ReactionUpdate: Decodable, Sendable {
    public let rowID: Double
    public let reactions: [MessageReaction]

    enum CodingKeys: String, CodingKey {
        case rowID = "row_id"
        case reactions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rowID = try container.decodeIfPresent(Double.self, forKey: .rowID) ?? 0
        reactions = try container.decodeIfPresent(
            [MessageReaction].self, forKey: .reactions
        ) ?? []
    }

    public init(rowID: Double, reactions: [MessageReaction]) {
        self.rowID = rowID
        self.reactions = reactions
    }
}

/// 实测样本：{"session_id": "…", "profile": "default",
/// "messages": [{"id": 1, "role": "user", "content": "…",
/// "timestamp": 1762…, …}]}
/// 选择框载荷（总表 203／DESIGN §441）：服务端终态
/// attach 写在 assistant 行 display_metadata 的
/// options 键、两面投影同形下发——{v, options:
/// [{label, send_text}], at}。解码宽容：坏项逐项
/// 丢弃、全坏判空（SessionMessage 侧据此判 nil），
/// 一条坏载荷不许打死整页解码
public struct MessageOptions: Decodable, Sendable, Equatable {
    public let options: [MessageOption]
    public let v: Int?
    public let at: Double?

    public init(options: [MessageOption], v: Int? = nil, at: Double? = nil) {
        self.options = options
        self.v = v
        self.at = at
    }

    enum CodingKeys: String, CodingKey {
        case options, v, at
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try container.decodeIfPresent(
            [MessageOption].self, forKey: .options
        ) ?? []
        options = raw.filter { !$0.label.isEmpty }
        v = try container.decodeIfPresent(Int.self, forKey: .v)
        at = try container.decodeIfPresent(Double.self, forKey: .at)
    }
}

/// 选择框单项（§441）：label 是按钮上的人话，
/// sendText 是点选时实际发出的文本（服务端校验
/// 单源保证非空、缺省＝label；客户端解码同口径
/// 兜底）
public struct MessageOption: Decodable, Sendable, Equatable {
    public let label: String
    public let sendText: String

    public init(label: String, sendText: String) {
        self.label = label
        self.sendText = sendText
    }

    enum CodingKeys: String, CodingKey {
        case label
        case sendText = "send_text"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = (try container.decodeIfPresent(
            String.self, forKey: .label
        ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSend = (try container.decodeIfPresent(
            String.self, forKey: .sendText
        ) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        sendText = rawSend.isEmpty ? label : rawSend
    }
}

/// 凭据请求结构化块（0.51.2／服务端 2.17.2）：终
/// 态 attach 写在 assistant 行 display_metadata
/// 的 vault_request 键，消息投影以顶层同名对象下
/// 发——{v, type: "vault_request", request_id,
/// service, domain, reason, fields, status,
/// expires_at?, at?}。端上凭块同步渲染密码卡，
/// 不再靠模型手抄正文标记＋二次拉取
/// （标记只作旧存档兜底）。解码宽容与服务端形检
/// 同口径：type 不符／request_id 非 vreq_ 前缀／
/// service 空／fields 空或含空串／status 空，任
/// 一不过判坏块（SessionMessage 侧据此判 nil），
/// 一条坏载荷不许打死整页解码
public struct MessageVaultRequest: Decodable, Sendable, Equatable {
    public let requestID: String
    public let service: String
    public let domain: String
    public let reason: String
    public let fields: [String]
    public let status: String
    public let v: Int?
    public let expiresAt: Double?
    public let at: Double?

    public init(
        requestID: String, service: String, domain: String,
        reason: String, fields: [String], status: String,
        v: Int? = nil, expiresAt: Double? = nil,
        at: Double? = nil
    ) {
        self.requestID = requestID
        self.service = service
        self.domain = domain
        self.reason = reason
        self.fields = fields
        self.status = status
        self.v = v
        self.expiresAt = expiresAt
        self.at = at
    }

    enum CodingKeys: String, CodingKey {
        case type
        case requestID = "request_id"
        case service, domain, reason, fields, status
        case v
        case expiresAt = "expires_at"
        case at
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decodeIfPresent(
            String.self, forKey: .type
        ) ?? ""
        let requestID = try container.decodeIfPresent(
            String.self, forKey: .requestID
        ) ?? ""
        let service = (try container.decodeIfPresent(
            String.self, forKey: .service
        ) ?? "").trimmingCharacters(in: .whitespaces)
        let rawFields = try container.decodeIfPresent(
            [String].self, forKey: .fields
        ) ?? []
        let status = (try container.decodeIfPresent(
            String.self, forKey: .status
        ) ?? "").trimmingCharacters(in: .whitespaces)
        guard type == "vault_request",
              requestID.hasPrefix("vreq_"),
              !service.isEmpty,
              !rawFields.isEmpty,
              rawFields.allSatisfy({
                  !$0.trimmingCharacters(in: .whitespaces).isEmpty
              }),
              !status.isEmpty
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container,
                debugDescription: "vault_request block shape invalid"
            )
        }
        self.requestID = requestID
        self.service = service
        domain = try container.decodeIfPresent(
            String.self, forKey: .domain
        ) ?? ""
        reason = try container.decodeIfPresent(
            String.self, forKey: .reason
        ) ?? ""
        fields = rawFields
        self.status = status
        v = try container.decodeIfPresent(Int.self, forKey: .v)
        expiresAt = try container.decodeIfPresent(
            Double.self, forKey: .expiresAt
        )
        at = try container.decodeIfPresent(Double.self, forKey: .at)
    }
}

public struct SessionMessage: Decodable, Sendable, Identifiable {
    public let id: Double
    public let role: String
    public let content: String
    public let timestamp: Double?
    /// assistant 行的工具调用（0.8.0 起解码；此前只解四
    /// 字段、工具数据整段丢弃）
    public let toolCalls: [SessionToolCall]
    /// tool 行回联键（tool_call_id）与真实工具名
    /// （tool_name；经 tool_call 间接层的行也带真实名，
    /// 生产实查坐实——配对与分类都以它为准）
    public let toolCallID: String?
    public let toolName: String?
    /// 服务端展示标签（按 call id 索引，可缺）
    public let toolCallLabels: [String: [SessionToolCallLabel]]
    /// 思考全文（0.31.0 起解码；服务端 _message_
    /// response 的 safe_keys 本就含 reasoning 与
    /// reasoning_content，此前客户端未解。run 对账
    /// 落定时思考以此回填——直播 events 无思考流）
    public let reasoningContent: String?
    public let reasoning: String?
    /// 服务端展示分类（failed_turn＝失败边界行、
    /// hidden＝不呈现；0.31.0 起解码，run 落定提取
    /// 据此分型）
    public let displayKind: String?
    /// 消息反应全集（台账 187 起解码；网关与面板两
    /// 个 messages 投影面同形下发，缺键＝无反应）
    public let reactions: [MessageReaction]
    /// 选择框载荷（总表 203／§441）：仅 assistant
    /// 行可带；解码全坏或空项判 nil（见 Message-
    /// Options 宽容口径）
    public let options: MessageOptions?
    /// 凭据请求结构化块（0.51.2／2.17.2）：仅
    /// assistant 行可带；形检不过判 nil（见
    /// MessageVaultRequest 宽容口径）
    public let vaultRequest: MessageVaultRequest?
    /// 服务端直出交付附件（2.6.1+：消息投影内联，
    /// 缺键＝[] 兼容旧版服务端）
    public let attachments: [BridgeDelivery]
    /// 客户端 submission_id（服务端历史行若带
    /// submission_id/input_id/client_message_id 任一
    /// 键即解出；不带恒 nil，尾读认领降级顺序文本）
    public let submissionID: String?

    enum CodingKeys: String, CodingKey {
        case id, role, content, timestamp
        case displayContent = "display_content"
        case displayMetadata = "display_metadata"
        case modelOnly = "model_only"
        case apiContent = "api_content"
        case text
        case rowID = "row_id"
        case toolCalls = "tool_calls"
        case toolCallID = "tool_call_id"
        case toolName = "tool_name"
        case toolCallLabels = "tool_call_labels"
        case reasoningContent = "reasoning_content"
        case displayReasoning = "display_reasoning"
        case phase
        case reasoning
        case displayKind = "display_kind"
        case reactions
        case options
        case vaultRequest = "vault_request"
        case attachments
        case submissionID = "submission_id"
        case inputID = "input_id"
        case clientMessageID = "client_message_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 工具调用类消息的 content 可能为 null：整页解码不许被一条打死
        id = try container.decodeIfPresent(Double.self, forKey: .id)
            ?? (try? container.decode(Double.self, forKey: .rowID)) ?? 0
        let rawRole = try container.decodeIfPresent(String.self, forKey: .role) ?? "unknown"
        let phase = try? container.decode(String.self, forKey: .phase)
        let kind = try container.decodeIfPresent(String.self, forKey: .displayKind)
        let modelOnly = (try? container.decode(Bool.self, forKey: .modelOnly)) == true
        let metadata = (try? container.decode([String: JSONValue].self, forKey: .displayMetadata)) ?? [:]
        func text(_ key: CodingKeys) -> String? {
            guard container.contains(key), (try? container.decodeNil(forKey: key)) != true else { return nil }
            if let value = try? container.decode(String.self, forKey: key) { return value }
            // 分块载荷只提取文本。工具结果、推理和图像二进制不能拼进用户正文。
            let parts = (try? container.decode([JSONValue].self, forKey: key)) ?? []
            return parts.compactMap { chunk -> String? in
                if let value = chunk.stringValue { return value }
                guard let object = chunk.objectValue, let type = object["type"]?.stringValue,
                      ["text", "input_text", "output_text"].contains(type) else { return nil }
                return object["text"]?.stringValue
            }.joined(separator: "\n")
        }
        let projection = SessionHistoryImport.project(
            role: rawRole, kind: phase == "analysis" || modelOnly ? "hidden" : kind,
            content: text(.content) ?? text(.text) ?? "", displayContent: text(.displayContent),
            apiContent: kind == "steer" ? text(.apiContent) : nil, metadata: metadata
        )
        role = projection.role
        displayKind = projection.kind
        content = projection.text
        timestamp = try container.decodeIfPresent(Double.self, forKey: .timestamp)
        toolCalls = try container.decodeIfPresent(
            [SessionToolCall].self, forKey: .toolCalls
        ) ?? []
        toolCallID = try container.decodeIfPresent(String.self, forKey: .toolCallID)
        toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
        toolCallLabels = try container.decodeIfPresent(
            [String: [SessionToolCallLabel]].self, forKey: .toolCallLabels
        ) ?? [:]
        // An explicitly empty public projection must not fall through to raw reasoning.
        if displayKind == "hidden" || container.contains(.displayReasoning) {
            reasoningContent = displayKind == "hidden" ? nil
                : try? container.decode(String.self, forKey: .displayReasoning)
            reasoning = nil
        } else {
            reasoningContent = try? container.decode(String.self, forKey: .reasoningContent)
            reasoning = try? container.decode(String.self, forKey: .reasoning)
        }
        reactions = try container.decodeIfPresent(
            [MessageReaction].self, forKey: .reactions
        ) ?? []
        let rawOptions = (try? container.decodeIfPresent(
            MessageOptions.self, forKey: .options
        )) ?? nil
        options = (rawOptions?.options.isEmpty == false)
            ? rawOptions : nil
        vaultRequest = (try? container.decodeIfPresent(
            MessageVaultRequest.self, forKey: .vaultRequest
        )) ?? nil
        attachments = (try? container.decodeIfPresent(
            [BridgeDelivery].self, forKey: .attachments
        )) ?? []
        let sidPrimary: String? = (try? container.decodeIfPresent(
            String.self, forKey: .submissionID)) ?? nil
        let sidInput: String? = (try? container.decodeIfPresent(
            String.self, forKey: .inputID)) ?? nil
        let sidClient: String? = (try? container.decodeIfPresent(
            String.self, forKey: .clientMessageID)) ?? nil
        submissionID = sidPrimary ?? sidInput ?? sidClient
    }

    /// 测试与拼装用直构（解码路径外）
    public init(
        id: Double, role: String, content: String, timestamp: Double? = nil,
        toolCalls: [SessionToolCall] = [], toolCallID: String? = nil,
        toolName: String? = nil,
        toolCallLabels: [String: [SessionToolCallLabel]] = [:],
        reasoningContent: String? = nil, reasoning: String? = nil,
        displayKind: String? = nil,
        reactions: [MessageReaction] = [],
        options: MessageOptions? = nil,
        vaultRequest: MessageVaultRequest? = nil,
        attachments: [BridgeDelivery] = [],
        submissionID: String? = nil
    ) {
        self.id = id
        let projection = SessionHistoryImport.project(role: role, kind: displayKind, content: content)
        self.role = projection.role
        self.content = projection.text
        self.timestamp = timestamp
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.toolName = toolName
        self.toolCallLabels = toolCallLabels
        self.reasoningContent = reasoningContent
        self.reasoning = reasoning
        self.displayKind = projection.kind
        self.reactions = reactions
        self.options = options
        self.vaultRequest = vaultRequest
        self.attachments = attachments
        self.submissionID = submissionID
    }

    public var date: Date? {
        guard let timestamp else { return nil }
        return Date(timeIntervalSince1970: timestamp > 1e11 ? timestamp / 1000 : timestamp)
    }
}

public struct SessionMessagesResponse: Decodable, Sendable {
    public let messages: [SessionMessage]

    enum CodingKeys: String, CodingKey {
        case messages
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messages = try container.decodeIfPresent([SessionMessage].self, forKey: .messages) ?? []
    }
}

// MARK: - GET /api/env（密钥与环境变量，需会话）

/// 实测样本：顶层是 {KEY: 条目} 字典。条目 {"is_set": true,
/// "redacted_value": "sk-…1234" | null, "description": "…",
/// "url": "…" | null, "category": "provider", "is_password": true,
/// "advanced": false, …}。未设定的键也在列表里（is_set=false），
/// 这是服务端认得的全部变量目录，不是「已存密钥清单」。
public struct EnvVarEntry: Decodable, Sendable, Identifiable {
    public let key: String
    public let isSet: Bool
    public let redactedValue: String?
    public let description: String?
    public let url: String?
    public let category: String?
    public let isPassword: Bool?

    public var id: String { key }
}

/// /api/env 的解码结果：条目序列（已设定在前、同组按名排序），
/// 字典本身无序，展示顺序在此一次定死。
public struct EnvVars: Decodable, Sendable {
    public let entries: [EnvVarEntry]

    private struct RawEntry: Decodable {
        let isSet: Bool?
        let redactedValue: String?
        let description: String?
        let url: String?
        let category: String?
        let isPassword: Bool?

        enum CodingKeys: String, CodingKey {
            case redactedValue = "redacted_value"
            case description, url, category
            case isSet = "is_set"
            case isPassword = "is_password"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try [String: RawEntry](from: decoder)
        entries = raw.map { key, value in
            EnvVarEntry(
                key: key,
                isSet: value.isSet ?? false,
                redactedValue: value.redactedValue,
                description: value.description,
                url: value.url,
                category: value.category,
                isPassword: value.isPassword
            )
        }.sorted { lhs, rhs in
            if lhs.isSet != rhs.isSet { return lhs.isSet }
            return lhs.key < rhs.key
        }
    }
}

// MARK: - GET /api/analytics/usage（用量趋势，需会话）

/// 实测样本：{"daily": [{"day": "2026-11-08", "input_tokens": 0,
/// "output_tokens": 0, "cache_read_tokens": 0, "reasoning_tokens": 0,
/// "estimated_cost": 0.0, "actual_cost": 0.0, "sessions": 0,
/// "api_calls": 0}], "totals": {"total_input": 0, "total_output": 0,
/// "total_sessions": 0, "total_api_calls": 0,
/// "total_estimated_cost": 0.0, …}, "period_days": 7, …}
public struct UsageAnalytics: Decodable, Sendable {
    public let daily: [Day]
    public let totals: Totals

    public struct MonthlySummary: Decodable, Sendable {
        public let month: String
        public let timezone: String
        public let attribution: String?
        public let tokens: Double
        public let cost: Double?

        enum CodingKeys: String, CodingKey {
            case month, timezone, attribution
            case tokens = "total_tokens"
            case cost = "estimated_cost"
        }
    }

    public let monthlySummary: MonthlySummary?

    /// An old server or a local-day fallback lacks accounting timestamps.
    public func monthIncludesEstimates(_ date: Date = Date()) -> Bool {
        guard let summary = monthlySummary, summary.timezone == TimeZone.current.identifier,
              UsageAnalytics.dayKey(date).hasPrefix(summary.month + "-") else { return true }
        return summary.attribution != "recorded_at"
    }

    /// Hermes 的 days 查询为滚动窗口；月度展示按接口返回的公历日期桶归集。
    public func monthToDate(_ date: Date = Date()) -> (tokens: Double?, cost: Double?) {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
        guard let year = components.year, let month = components.month else { return (nil, nil) }
        let prefix = String(format: "%04d-%02d-", year, month)
        if let monthlySummary, monthlySummary.month + "-" == prefix,
           monthlySummary.timezone == TimeZone.current.identifier {
            return (monthlySummary.tokens, monthlySummary.cost)
        }
        let rows = daily.filter { $0.day.hasPrefix(prefix) }
        if rows.isEmpty {
            guard !daily.isEmpty || totals.totalSessions == 0 else { return (nil, nil) }
            return (0, 0)
        }
        let tokens = rows.contains { $0.inputTokens != nil || $0.outputTokens != nil }
            ? rows.reduce(0.0) { $0 + $1.tokens } : nil
        let costs = rows.compactMap(\.estimatedCost)
        return (tokens, costs.count == rows.count ? costs.reduce(0, +) : nil)
    }

    /// Both endpoints of the range are inclusive Hermes calendar-day labels.
    public func restricted(to range: ClosedRange<String>) -> Self {
        let rows = daily.filter { range.contains($0.day) }
        func sum<T: AdditiveArithmetic>(_ key: KeyPath<Day, T?>) -> T? {
            let values = rows.compactMap { $0[keyPath: key] }
            if rows.isEmpty && daily.isEmpty && totals.totalSessions != 0 { return nil }
            return values.count == rows.count ? values.reduce(.zero, +) : nil
        }
        return Self(daily: rows, totals: Totals(totalInput: sum(\.inputTokens),
            totalOutput: sum(\.outputTokens), totalSessions: sum(\.sessions),
            totalAPICalls: sum(\.apiCalls), totalEstimatedCost: sum(\.estimatedCost)))
    }

    private init(daily: [Day], totals: Totals) {
        monthlySummary = nil
        self.daily = daily
        self.totals = totals
    }

    public static func dayKey(_ date: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    public struct Day: Decodable, Sendable, Identifiable {
        public let day: String
        public let inputTokens: Double?
        public let outputTokens: Double?
        public let sessions: Int?
        public let apiCalls: Int?
        public let estimatedCost: Double?

        public var id: String { day }
        /// 当日 Token 口径：输入＋输出（缓存读单列不并入）
        public var tokens: Double { (inputTokens ?? 0) + (outputTokens ?? 0) }

        enum CodingKeys: String, CodingKey {
            case day, sessions
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case apiCalls = "api_calls"
            case estimatedCost = "estimated_cost"
        }
    }

    public struct Totals: Decodable, Sendable {
        public let totalInput: Double?
        public let totalOutput: Double?
        public let totalSessions: Int?
        public let totalAPICalls: Int?
        public let totalEstimatedCost: Double?

        public var tokens: Double { (totalInput ?? 0) + (totalOutput ?? 0) }

        public init(
            totalInput: Double?, totalOutput: Double?, totalSessions: Int?,
            totalAPICalls: Int?, totalEstimatedCost: Double?
        ) {
            self.totalInput = totalInput
            self.totalOutput = totalOutput
            self.totalSessions = totalSessions
            self.totalAPICalls = totalAPICalls
            self.totalEstimatedCost = totalEstimatedCost
        }

        enum CodingKeys: String, CodingKey {
            case totalInput = "total_input"
            case totalOutput = "total_output"
            case totalSessions = "total_sessions"
            case totalAPICalls = "total_api_calls"
            case totalEstimatedCost = "total_estimated_cost"
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            totalInput = try container.decodeIfPresent(Double.self, forKey: .totalInput)
            totalOutput = try container.decodeIfPresent(Double.self, forKey: .totalOutput)
            totalSessions = try container.decodeIfPresent(Int.self, forKey: .totalSessions)
            totalAPICalls = try container.decodeIfPresent(Int.self, forKey: .totalAPICalls)
            totalEstimatedCost = try container.decodeIfPresent(Double.self, forKey: .totalEstimatedCost)
        }
    }

    enum CodingKeys: String, CodingKey {
        case daily, totals
        case monthlySummary = "month_to_date"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        monthlySummary = try container.decodeIfPresent(MonthlySummary.self, forKey: .monthlySummary)
        daily = try container.decodeIfPresent([Day].self, forKey: .daily) ?? []
        if let decoded = try container.decodeIfPresent(Totals.self, forKey: .totals) {
            totals = decoded
        } else {
            totals = Totals(
                totalInput: nil, totalOutput: nil, totalSessions: nil,
                totalAPICalls: nil, totalEstimatedCost: nil
            )
        }
    }
}

// MARK: - GET /api/analytics/models（按模型用量，需会话）

/// 实测样本：{"models": [{"model": "deepseek-chat",
/// "provider": "custom", "input_tokens": 0, "output_tokens": 0,
/// "estimated_cost": 0.0, "sessions": 0, "api_calls": 0,
/// "last_used_at": 0, …}], "totals": {…}, "period_days": 7}
public struct ModelAnalytics: Decodable, Sendable {
    public let models: [ModelUsage]

    /// 供测试与调用方直接构造（自定义 init(from:) 会压掉合成的 memberwise init）
    public init(models: [ModelUsage]) {
        self.models = models
    }

    public struct ModelUsage: Decodable, Sendable, Identifiable {
        public let model: String
        public let provider: String?
        public let inputTokens: Double?
        public let outputTokens: Double?
        public let estimatedCost: Double?
        public let sessions: Int?
        public let apiCalls: Int?

        public var id: String { model }
        public var tokens: Double { (inputTokens ?? 0) + (outputTokens ?? 0) }

        enum CodingKeys: String, CodingKey {
            case model, provider, sessions
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case estimatedCost = "estimated_cost"
            case apiCalls = "api_calls"
        }
    }

    /// 按模型名去重合并：同名条目的 tokens/cost/sessions/apiCalls 求和，
    /// provider 取首个非空值（若多条 provider 不一致保留首个），
    /// 合并后按 tokens 降序排列
    public var deduplicated: [ModelUsage] {
        var dict: [String: ModelUsage] = [:]
        for m in models {
            if let existing = dict[m.model] {
                dict[m.model] = ModelUsage(
                    model: m.model,
                    provider: existing.provider ?? m.provider,
                    inputTokens: (existing.inputTokens ?? 0) + (m.inputTokens ?? 0),
                    outputTokens: (existing.outputTokens ?? 0) + (m.outputTokens ?? 0),
                    estimatedCost: (existing.estimatedCost ?? 0) + (m.estimatedCost ?? 0),
                    sessions: (existing.sessions ?? 0) + (m.sessions ?? 0),
                    apiCalls: (existing.apiCalls ?? 0) + (m.apiCalls ?? 0)
                )
            } else {
                dict[m.model] = m
            }
        }
        return dict.values.sorted { $0.tokens > $1.tokens }
    }

    enum CodingKeys: String, CodingKey {
        case models
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        models = try container.decodeIfPresent([ModelUsage].self, forKey: .models) ?? []
    }
}

// MARK: - GET /api/logs（日志，需会话）

/// 实测样本：{"file": "agent.log", "lines": ["…", "…"]}
/// 行是纯文本；级别/组件筛选由服务端 query 参数完成。
public struct LogsResponse: Decodable, Sendable {
    public let file: String?
    public let lines: [String]

    enum CodingKeys: String, CodingKey {
        case file, lines
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        file = try container.decodeIfPresent(String.self, forKey: .file)
        lines = try container.decodeIfPresent([String].self, forKey: .lines) ?? []
    }
}

// MARK: - /api/profiles（档案，需会话）

/// 实测样本：{"profiles": [{"name": "default", "path": "…",
/// "is_default": true, "model": "deepseek-chat", "provider": "custom",
/// "has_env": true, "skill_count": 39, "gateway_running": true,
/// "description": "", "display_name": ""}]}
/// 激活档案：GET /api/profiles/active → {"active": "default",
/// "current": "default"}；切换走 POST 同路径 {"name": "…"}。
public struct ProfileItem: Decodable, Sendable, Identifiable, Equatable {
    public let name: String
    public let path: String?
    public let isDefault: Bool?
    public let model: String?
    public let provider: String?
    public let skillCount: Int?
    public let gatewayRunning: Bool?
    public let displayName: String?
    public let description: String?
    public let descriptionAuto: Bool?

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, path, model, provider, description
        case isDefault = "is_default"
        case skillCount = "skill_count"
        case gatewayRunning = "gateway_running"
        case displayName = "display_name"
        case descriptionAuto = "description_auto"
    }

    /// 合并接缝修复：补公开成员构造器——合成成员 init
    /// 是 internal，App 侧（常驻分身 asProfileItem）跨
    /// 模块构造不到（同 AgentPluginCatalogEntry 先例）
    public init(
        name: String,
        path: String? = nil,
        isDefault: Bool? = nil,
        model: String? = nil,
        provider: String? = nil,
        skillCount: Int? = nil,
        gatewayRunning: Bool? = nil,
        displayName: String? = nil,
        description: String? = nil,
        descriptionAuto: Bool? = nil
    ) {
        self.name = name
        self.path = path
        self.isDefault = isDefault
        self.model = model
        self.provider = provider
        self.skillCount = skillCount
        self.gatewayRunning = gatewayRunning
        self.displayName = displayName
        self.description = description
        self.descriptionAuto = descriptionAuto
    }
}

/// POST /api/profiles/{name}/describe-auto 回执
public struct ProfileAutoDescribeResult: Decodable, Sendable {
    public let ok: Bool
    public let reason: String?
    public let description: String?
    public let descriptionAuto: Bool?

    enum CodingKeys: String, CodingKey {
        case ok, reason, description
        case descriptionAuto = "description_auto"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        descriptionAuto = try container.decodeIfPresent(Bool.self, forKey: .descriptionAuto)
    }
}

/// MCP OAuth 2.1 授权流快照（POST /api/mcp/servers/{name}/auth 与 GET /api/mcp/oauth/flows/{flow_id}）
public struct MCPOAuthFlowSnapshot: Decodable, Sendable, Equatable {
    public let flowID: String
    public let serverName: String
    public let status: String
    public let authorizationURL: String?
    public let error: String?
    public let tools: [String]?

    enum CodingKeys: String, CodingKey {
        case flowID = "flow_id"
        case serverName = "server_name"
        case status
        case authorizationURL = "authorization_url"
        case error
        case tools
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        flowID = try c.decodeIfPresent(String.self, forKey: .flowID) ?? ""
        serverName = try c.decodeIfPresent(String.self, forKey: .serverName) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? ""
        authorizationURL = try c.decodeIfPresent(String.self, forKey: .authorizationURL)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        // Hermes 后端 /api/mcp/oauth/flows/{id} 返回 tools 为 [{"name": ..., "description": ...}] 或 [String]
        if let stringTools = try? c.decodeIfPresent([String].self, forKey: .tools) {
            tools = stringTools
        } else if let rawTools = try? c.decodeIfPresent([JSONValue].self, forKey: .tools) {
            let names = rawTools.compactMap { item -> String? in
                switch item {
                case .string(let s): return s
                case .object(let obj): return obj["name"]?.stringValue
                default: return nil
                }
            }
            tools = names.isEmpty ? nil : names
        } else {
            tools = nil
        }
    }

    public init(
        flowID: String, serverName: String, status: String,
        authorizationURL: String? = nil, error: String? = nil,
        tools: [String]? = nil
    ) {
        self.flowID = flowID
        self.serverName = serverName
        self.status = status
        self.authorizationURL = authorizationURL
        self.error = error
        self.tools = tools
    }

    public var isTerminal: Bool {
        switch status.lowercased() {
        case "approved", "completed", "succeeded", "connected",
             "success", "authorized", "done", "ok", "active",
             "error", "failed", "cancelled", "canceled", "expired":
            return true
        default:
            return false
        }
    }

    public var isSuccess: Bool {
        switch status.lowercased() {
        case "approved", "completed", "succeeded", "connected",
             "success", "authorized", "done", "ok", "active":
            return true
        default:
            return false
        }
    }
}

// MARK: - Agent Plugins 插件市场（Hermes v0.23.0 dashboard_ui.py）

public struct AgentPluginItem: Decodable, Sendable, Identifiable {
    public let name: String
    public let version: String?
    public let description: String?
    public let source: String?
    public let enabled: Bool
    public let updateAvailable: Bool
    public let category: String?

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, version, description, source, enabled, status, category
        case runtimeStatus = "runtime_status"
        case updateAvailable = "update_available"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        version = try c.decodeIfPresent(String.self, forKey: .version)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        updateAvailable = try c.decodeIfPresent(Bool.self, forKey: .updateAvailable) ?? false
        if let e = try c.decodeIfPresent(Bool.self, forKey: .enabled) {
            enabled = e
        } else {
            let st = try c.decodeIfPresent(String.self, forKey: .runtimeStatus)
                ?? c.decodeIfPresent(String.self, forKey: .status)
                ?? ""
            enabled = st.lowercased() == "enabled" || st.lowercased() == "active"
        }
    }

    public init(
        name: String, version: String? = nil, description: String? = nil,
        source: String? = nil, enabled: Bool = true,
        updateAvailable: Bool = false, category: String? = nil
    ) {
        self.name = name
        self.version = version
        self.description = description
        self.source = source
        self.enabled = enabled
        self.updateAvailable = updateAvailable
        self.category = category
    }
}

public struct AgentPluginsHubResponse: Decodable, Sendable {
    public let plugins: [AgentPluginItem]

    enum CodingKeys: String, CodingKey {
        case plugins
        case agentPlugins = "agent_plugins"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let list = try c.decodeIfPresent([AgentPluginItem].self, forKey: .plugins) {
            plugins = list.filter { !$0.name.isEmpty }
        } else if let list = try c.decodeIfPresent([AgentPluginItem].self, forKey: .agentPlugins) {
            plugins = list.filter { !$0.name.isEmpty }
        } else {
            plugins = []
        }
    }
}

public struct AgentPluginCatalogEntry: Decodable, Sendable, Identifiable {
    public let name: String
    public let title: String?
    public let description: String?
    public let identifier: String?
    public let category: String?
    public let installed: Bool

    public var id: String { name }

    /// 合并接缝修复：自定义 init(from:) 压掉了合成成员
    /// 构造器，App 侧精选目录的 .init(name:…) 构造无从
    /// 落地——补公开成员构造器（同 ModelAnalytics 先例）
    public init(
        name: String,
        title: String? = nil,
        description: String? = nil,
        identifier: String? = nil,
        category: String? = nil,
        installed: Bool
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.identifier = identifier
        self.category = category
        self.installed = installed
    }

    enum CodingKeys: String, CodingKey {
        case name, title, description, identifier, category, installed, repo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        identifier = try c.decodeIfPresent(String.self, forKey: .identifier)
            ?? c.decodeIfPresent(String.self, forKey: .repo)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed) ?? false
    }
}

public struct AgentPluginCatalogResponse: Decodable, Sendable {
    public let entries: [AgentPluginCatalogEntry]

    enum CodingKeys: String, CodingKey {
        case entries, plugins, catalog
    }

    public init(from decoder: Decoder) throws {
        if let arr = try? [AgentPluginCatalogEntry](from: decoder) {
            entries = arr.filter { !$0.name.isEmpty }
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list = try c.decodeIfPresent([AgentPluginCatalogEntry].self, forKey: .entries)
            ?? c.decodeIfPresent([AgentPluginCatalogEntry].self, forKey: .plugins)
            ?? c.decodeIfPresent([AgentPluginCatalogEntry].self, forKey: .catalog)
            ?? []
        entries = list.filter { !$0.name.isEmpty }
    }
}

public struct PluginAutoUpdateState: Decodable, Sendable {
    public let enabled: Bool

    enum CodingKeys: String, CodingKey { case enabled }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    }

    public init(enabled: Bool) { self.enabled = enabled }
}

public struct VoiceLiveStatus: Decodable, Sendable {
    public let mode: String?
    public let available: Bool

    enum CodingKeys: String, CodingKey { case mode, available, ready }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        available = try c.decodeIfPresent(Bool.self, forKey: .available)
            ?? c.decodeIfPresent(Bool.self, forKey: .ready)
            ?? false
    }
}

public struct ProfilesResponse: Decodable, Sendable {
    public let profiles: [ProfileItem]

    enum CodingKeys: String, CodingKey {
        case profiles
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try container.decodeIfPresent([ProfileItem].self, forKey: .profiles) ?? []
    }
}

public struct ActiveProfileResponse: Decodable, Sendable {
    public let active: String?
    public let current: String?

    public var name: String? { active ?? current }
}

// MARK: - GET /api/egress/status（出口状态，需会话）

/// 实测样本：{"text": "Egress proxy status\n\nEnabled: no\n…\n
/// Listening: no\nProcess: (stopped)\n…"}
/// 出口未启用是正常形态（本机部署即如此），不算异常；
/// 异常只认「已启用但没在听/进程停了」。
public struct EgressStatus: Decodable, Sendable {
    public let text: String

    public var isEnabled: Bool {
        text.contains("Enabled: yes")
    }

    public var isAbnormal: Bool {
        guard isEnabled else { return false }
        return text.contains("Listening: no") || text.contains("Process: (stopped)")
    }
}

// MARK: - POST /api/audio/transcribe（服务端录音转写回执）

public struct AudioTranscribeReceipt: Decodable, Sendable {
    public let ok: Bool
    public let transcript: String
    public let provider: String?

    enum CodingKeys: String, CodingKey { case ok, transcript, provider }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? true
        transcript = try c.decodeIfPresent(String.self, forKey: .transcript) ?? ""
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
    }
}

// MARK: - 自定义模型端点与凭据池（Hermes v0.23.0 config_env.py / ops.py）

public struct CustomModelEndpoint: Decodable, Identifiable, Sendable {
    public let discoverModels: Bool
    public let source: String?
    public let id: String
    public let name: String
    public let baseURL: String
    public let model: String
    public let models: [String]
    public let contextLength: Int?
    public let isCurrent: Bool
    public let hasAPIKey: Bool

    enum CodingKeys: String, CodingKey {
        case discoverModels = "discover_models"
        case id, name, model, models, source
        case baseURL = "base_url"
        case contextLength = "context_length"
        case isCurrent = "is_current"
        case hasAPIKey = "has_api_key"
        case apiKey = "api_key"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        discoverModels = try c.decodeIfPresent(Bool.self, forKey: .discoverModels) ?? true
        source = try c.decodeIfPresent(String.self, forKey: .source)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        contextLength = try c.decodeIfPresent(Int.self, forKey: .contextLength)
        isCurrent = try c.decodeIfPresent(Bool.self, forKey: .isCurrent) ?? false
        if let flag = try c.decodeIfPresent(Bool.self, forKey: .hasAPIKey) {
            hasAPIKey = flag
        } else if let key = try c.decodeIfPresent(String.self, forKey: .apiKey) {
            hasAPIKey = !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } else {
            hasAPIKey = false
        }
    }
}

public struct CustomEndpointsResponse: Decodable, Sendable {
    public let endpoints: [CustomModelEndpoint]
    public let currentProvider: String?
    public let currentModel: String?

    enum CodingKeys: String, CodingKey {
        case endpoints
        case currentProvider = "current_provider"
        case currentModel = "current_model"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        endpoints = try c.decodeIfPresent([CustomModelEndpoint].self, forKey: .endpoints) ?? []
        currentProvider = try c.decodeIfPresent(String.self, forKey: .currentProvider)
        currentModel = try c.decodeIfPresent(String.self, forKey: .currentModel)
    }
}

public struct CustomEndpointValidationResult: Decodable, Sendable {
    public let ok: Bool
    public let reachable: Bool
    public let message: String
    public let models: [String]
    public let resolvedBaseURL: String?

    enum CodingKeys: String, CodingKey {
        case ok, reachable, message, models
        case resolvedBaseURL = "resolved_base_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        reachable = try c.decodeIfPresent(Bool.self, forKey: .reachable) ?? false
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        resolvedBaseURL = try c.decodeIfPresent(String.self, forKey: .resolvedBaseURL)
    }
}

public struct CredentialPoolEntry: Decodable, Identifiable, Sendable {
    public let index: Int
    public let id: String
    public let label: String
    public let authType: String
    public let source: String
    public let priority: Int
    public let lastStatus: String?
    public let requestCount: Int
    public let tokenPreview: String
    public let hasRefresh: Bool

    enum CodingKeys: String, CodingKey {
        case index, id, label, source, priority
        case authType = "auth_type"
        case lastStatus = "last_status"
        case requestCount = "request_count"
        case tokenPreview = "token_preview"
        case hasRefresh = "has_refresh"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 1
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? String(index)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? "Key #\(index)"
        authType = try c.decodeIfPresent(String.self, forKey: .authType) ?? "api_key"
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? "manual"
        priority = try c.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        lastStatus = try c.decodeIfPresent(String.self, forKey: .lastStatus)
        requestCount = try c.decodeIfPresent(Int.self, forKey: .requestCount) ?? 0
        tokenPreview = try c.decodeIfPresent(String.self, forKey: .tokenPreview) ?? ""
        hasRefresh = try c.decodeIfPresent(Bool.self, forKey: .hasRefresh) ?? false
    }
}

public struct CredentialPoolProviderGroup: Decodable, Identifiable, Sendable {
    public var id: String { provider }
    public let provider: String
    public let entries: [CredentialPoolEntry]

    enum CodingKeys: String, CodingKey { case provider, entries }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decodeIfPresent(String.self, forKey: .provider) ?? ""
        entries = try c.decodeIfPresent([CredentialPoolEntry].self, forKey: .entries) ?? []
    }
}

public struct CredentialPoolResponse: Decodable, Sendable {
    public let providers: [CredentialPoolProviderGroup]

    enum CodingKeys: String, CodingKey { case providers }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = try c.decodeIfPresent([CredentialPoolProviderGroup].self, forKey: .providers) ?? []
    }
}

// MARK: - Bot Mode 多智能体房间协作与授权（Hermes v0.23.0 api_server_room_grants.py）

public struct RoomMemberInvitationReceipt: Decodable, Sendable {
    public let grant: String
    public let targetProfile: String
    public let expiresAt: Double
    public let statusExpiresAt: Double
    public let catalog: JSONValue?

    enum CodingKeys: String, CodingKey {
        case grant, catalog
        case targetProfile = "target_profile"
        case expiresAt = "expires_at"
        case statusExpiresAt = "status_expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        grant = try c.decodeIfPresent(String.self, forKey: .grant) ?? ""
        targetProfile = try c.decodeIfPresent(String.self, forKey: .targetProfile) ?? "default"
        expiresAt = try c.decodeIfPresent(Double.self, forKey: .expiresAt) ?? 0
        statusExpiresAt = try c.decodeIfPresent(Double.self, forKey: .statusExpiresAt) ?? 0
        catalog = try c.decodeIfPresent(JSONValue.self, forKey: .catalog)
    }
}

public struct RoomMemberCapabilitiesResponse: Decodable, Sendable {
    public let roomID: String
    public let memberID: String
    public let targetProfile: String
    public let authorityGatewayID: String?
    public let catalog: JSONValue?

    enum CodingKeys: String, CodingKey {
        case catalog
        case roomID = "room_id"
        case memberID = "member_id"
        case targetProfile = "target_profile"
        case authorityGatewayID = "authority_gateway_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roomID = try c.decodeIfPresent(String.self, forKey: .roomID) ?? ""
        memberID = try c.decodeIfPresent(String.self, forKey: .memberID) ?? ""
        targetProfile = try c.decodeIfPresent(String.self, forKey: .targetProfile) ?? "default"
        authorityGatewayID = try c.decodeIfPresent(String.self, forKey: .authorityGatewayID)
        catalog = try c.decodeIfPresent(JSONValue.self, forKey: .catalog)
    }
}

public struct RoomGrantRefreshReceipt: Decodable, Sendable {
    public let grant: String
    public let expiresAt: Double
    public let statusExpiresAt: Double

    enum CodingKeys: String, CodingKey {
        case grant
        case expiresAt = "expires_at"
        case statusExpiresAt = "status_expires_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        grant = try c.decodeIfPresent(String.self, forKey: .grant) ?? ""
        expiresAt = try c.decodeIfPresent(Double.self, forKey: .expiresAt) ?? 0
        statusExpiresAt = try c.decodeIfPresent(Double.self, forKey: .statusExpiresAt) ?? 0
    }
}

public struct RoomGrantRevokeReceipt: Decodable, Sendable {
    public let revoked: Bool

    enum CodingKeys: String, CodingKey { case revoked }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revoked = try c.decodeIfPresent(Bool.self, forKey: .revoked) ?? true
    }
}

// MARK: - Wave 8: Git & Worktree 评审工作台（Hermes v0.23.0 git.py）

public struct GitRepoStatus: Decodable, Sendable {
    public let isRepo: Bool
    public let branch: String
    public let ahead: Int
    public let behind: Int
    public let dirtyCount: Int
    public let stagedCount: Int
    public let rootPath: String

    enum CodingKeys: String, CodingKey {
        case branch, ahead, behind
        case isRepo = "is_repo"
        case isGitRepo = "isRepo"
        case dirtyCount = "dirty_count"
        case dirty = "dirty"
        case stagedCount = "staged_count"
        case rootPath = "root"
        case topLevel = "top_level"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isRepo = try c.decodeIfPresent(Bool.self, forKey: .isRepo)
            ?? c.decodeIfPresent(Bool.self, forKey: .isGitRepo)
            ?? true
        branch = try c.decodeIfPresent(String.self, forKey: .branch) ?? ""
        ahead = try c.decodeIfPresent(Int.self, forKey: .ahead) ?? 0
        behind = try c.decodeIfPresent(Int.self, forKey: .behind) ?? 0
        dirtyCount = try c.decodeIfPresent(Int.self, forKey: .dirtyCount)
            ?? ((c.decodeIfPresent(Bool.self, forKey: .dirty)) == true ? 1 : 0)
        stagedCount = try c.decodeIfPresent(Int.self, forKey: .stagedCount) ?? 0
        rootPath = try c.decodeIfPresent(String.self, forKey: .rootPath)
            ?? c.decodeIfPresent(String.self, forKey: .topLevel)
            ?? ""
    }
}

public struct GitWorktreeItem: Decodable, Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let branch: String
    public let head: String
    public let isMain: Bool

    enum CodingKeys: String, CodingKey {
        case path, branch, head
        case isMain = "is_main"
        case isMainCamel = "isMain"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        branch = try c.decodeIfPresent(String.self, forKey: .branch) ?? ""
        head = try c.decodeIfPresent(String.self, forKey: .head) ?? ""
        isMain = try c.decodeIfPresent(Bool.self, forKey: .isMain)
            ?? c.decodeIfPresent(Bool.self, forKey: .isMainCamel)
            ?? false
    }
}

public struct GitWorktreesResponse: Decodable, Sendable {
    public let worktrees: [GitWorktreeItem]
    enum CodingKeys: String, CodingKey { case worktrees }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        worktrees = try c.decodeIfPresent([GitWorktreeItem].self, forKey: .worktrees) ?? []
    }
}

public struct GitBranchItem: Decodable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let isCurrent: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case isCurrent = "current"
        case isCurrentSnake = "is_current"
    }

    public init(from decoder: Decoder) throws {
        if let raw = try? decoder.singleValueContainer().decode(String.self) {
            name = raw
            isCurrent = false
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        isCurrent = try c.decodeIfPresent(Bool.self, forKey: .isCurrent)
            ?? c.decodeIfPresent(Bool.self, forKey: .isCurrentSnake)
            ?? false
    }
}

public struct GitBranchesResponse: Decodable, Sendable {
    public let branches: [GitBranchItem]
    enum CodingKeys: String, CodingKey { case branches }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        branches = try c.decodeIfPresent([GitBranchItem].self, forKey: .branches) ?? []
    }
}

public struct GitReviewFileItem: Decodable, Identifiable, Sendable {
    public var id: String { "\(path)::\(staged)" }
    public let path: String
    public let status: String
    public let staged: Bool
    public let additions: Int
    public let deletions: Int

    enum CodingKeys: String, CodingKey {
        case path, file, status, staged, additions, deletions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decodeIfPresent(String.self, forKey: .path)
            ?? c.decodeIfPresent(String.self, forKey: .file)
            ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "M"
        staged = try c.decodeIfPresent(Bool.self, forKey: .staged) ?? false
        additions = try c.decodeIfPresent(Int.self, forKey: .additions) ?? 0
        deletions = try c.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
    }
}

public struct GitReviewListResponse: Decodable, Sendable {
    public let files: [GitReviewFileItem]
    enum CodingKeys: String, CodingKey { case files }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        files = try c.decodeIfPresent([GitReviewFileItem].self, forKey: .files) ?? []
    }
}

public struct GitDiffResponse: Decodable, Sendable {
    public let diff: String
    enum CodingKeys: String, CodingKey { case diff, patch, content }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        diff = try c.decodeIfPresent(String.self, forKey: .diff)
            ?? c.decodeIfPresent(String.self, forKey: .patch)
            ?? c.decodeIfPresent(String.self, forKey: .content)
            ?? ""
    }
}

// MARK: - Wave 8: 本地模型管理器（Hermes v0.23.0 local_models.py）

public struct LocalModelStagedItem: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let sizeBytes: Int64
    public let quant: String?
    public let isActive: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, quant
        case sizeBytes = "size_bytes"
        case size = "size"
        case isActive = "active"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes)
            ?? c.decodeIfPresent(Int64.self, forKey: .size)
            ?? 0
        quant = try c.decodeIfPresent(String.self, forKey: .quant)
        isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
    }
}

public struct LocalModelsStatusResponse: Decodable, Sendable {
    public let enabled: Bool
    public let runtimeInstalled: Bool
    public let runtimeBackend: String?
    public let serverRunning: Bool
    public let serverBaseURL: String?
    public let activeModelID: String?
    public let models: [LocalModelStagedItem]

    enum CodingKeys: String, CodingKey {
        case enabled, models
        case runtimeInstalled = "runtime_installed"
        case runtimeBackend = "runtime_backend"
        case serverRunning = "server_running"
        case serverBaseURL = "server_base_url"
        case activeModelID = "active_model_id"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        runtimeInstalled = try c.decodeIfPresent(Bool.self, forKey: .runtimeInstalled) ?? false
        runtimeBackend = try c.decodeIfPresent(String.self, forKey: .runtimeBackend)
        serverRunning = try c.decodeIfPresent(Bool.self, forKey: .serverRunning) ?? false
        serverBaseURL = try c.decodeIfPresent(String.self, forKey: .serverBaseURL)
        activeModelID = try c.decodeIfPresent(String.self, forKey: .activeModelID)
        models = try c.decodeIfPresent([LocalModelStagedItem].self, forKey: .models) ?? []
    }
}

public struct LocalModelsHardwareResponse: Decodable, Sendable {
    public let uma: Bool
    public let vramLabel: String
    public let ramTotalBytes: Int64
    public let ramAvailableBytes: Int64
    public let gpuName: String?
    public let gpuUtilPercent: Double?

    enum CodingKeys: String, CodingKey {
        case uma
        case vramLabel = "vram_label"
        case ramTotalBytes = "ram_total_bytes"
        case ramAvailableBytes = "ram_available_bytes"
        case gpuName = "gpu_name"
        case gpuUtilPercent = "gpu_util_percent"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uma = try c.decodeIfPresent(Bool.self, forKey: .uma) ?? false
        vramLabel = try c.decodeIfPresent(String.self, forKey: .vramLabel) ?? "—"
        ramTotalBytes = try c.decodeIfPresent(Int64.self, forKey: .ramTotalBytes) ?? 0
        ramAvailableBytes = try c.decodeIfPresent(Int64.self, forKey: .ramAvailableBytes) ?? 0
        gpuName = try c.decodeIfPresent(String.self, forKey: .gpuName)
        gpuUtilPercent = try c.decodeIfPresent(Double.self, forKey: .gpuUtilPercent)
    }
}

public struct LocalModelCatalogEntry: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let sizeLabel: String?
    public let fits: Bool
    public let installed: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, summary, description, fits, installed
        case sizeLabel = "size_label"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
            ?? c.decodeIfPresent(String.self, forKey: .description)
            ?? ""
        sizeLabel = try c.decodeIfPresent(String.self, forKey: .sizeLabel)
        fits = try c.decodeIfPresent(Bool.self, forKey: .fits) ?? true
        installed = try c.decodeIfPresent(Bool.self, forKey: .installed) ?? false
    }
}

public struct LocalModelsCatalogResponse: Decodable, Sendable {
    public let models: [LocalModelCatalogEntry]
    enum CodingKeys: String, CodingKey { case models, entries, catalog }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = try c.decodeIfPresent([LocalModelCatalogEntry].self, forKey: .models)
            ?? c.decodeIfPresent([LocalModelCatalogEntry].self, forKey: .entries)
            ?? c.decodeIfPresent([LocalModelCatalogEntry].self, forKey: .catalog)
            ?? []
    }
}

// MARK: - Wave 8: 消息平台连通性测试与运维 Checkpoints 清理

public struct MessagingPlatformTestResult: Decodable, Sendable {
    public let ok: Bool
    public let state: String
    public let message: String

    enum CodingKeys: String, CodingKey { case ok, state, message }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
    }
}

public struct OpsCheckpointsPruneReceipt: Decodable, Sendable {
    public let prunedCount: Int
    public let freedBytes: Int64
    public let message: String

    enum CodingKeys: String, CodingKey {
        case message
        case prunedCount = "pruned"
        case removedCount = "removed"
        case freedBytes = "freed_bytes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prunedCount = try c.decodeIfPresent(Int.self, forKey: .prunedCount)
            ?? c.decodeIfPresent(Int.self, forKey: .removedCount)
            ?? 0
        freedBytes = try c.decodeIfPresent(Int64.self, forKey: .freedBytes) ?? 0
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? "已完成清理"
    }
}
