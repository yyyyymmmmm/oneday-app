import Foundation

// MARK: - Dashboard 工具集

/// GET /api/tools/toolsets 返回按当前档案配置的工具集。每一行标明适用平台，
/// enabled 已由服务端按该平台或独立开关（如语音转写）计算。
public struct ToolsetRow: Decodable, Equatable, Identifiable, Sendable {
    public let name: String
    public let label: String
    public let description: String
    public let platform: String?
    public let platformLabel: String?
    public let enabled: Bool
    public let configured: Bool
    public let tools: [String]

    public var id: String { name }

    public var displayLabel: String {
        label.isEmpty ? name : label
    }

    enum CodingKeys: String, CodingKey {
        case name, label, description, platform, enabled, configured, tools
        case platformLabel = "platform_label"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .name, in: container, debugDescription: "Empty toolset name"
            )
        }
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? ""
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        platform = try container.decodeIfPresent(String.self, forKey: .platform)
        platformLabel = try container.decodeIfPresent(String.self, forKey: .platformLabel)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        configured = try container.decodeIfPresent(Bool.self, forKey: .configured) ?? false
        tools = try container.decodeIfPresent([String].self, forKey: .tools) ?? []
    }

    public init(
        name: String, label: String = "", description: String = "",
        enabled: Bool, configured: Bool = false, tools: [String] = [],
        platform: String? = nil, platformLabel: String? = nil
    ) {
        self.name = name
        self.label = label
        self.description = description
        self.platform = platform
        self.platformLabel = platformLabel
        self.enabled = enabled
        self.configured = configured
        self.tools = tools
    }
}

/// Dashboard 直接返回数组。缺少清单或开关状态时解码失败，避免误报空清单或全部关闭。
public struct ToolsetsListResponse: Decodable, Equatable, Sendable {
    public let data: [ToolsetRow]

    public func row(named name: String) -> ToolsetRow? {
        data.first { $0.name == name }
    }

    public init(from decoder: Decoder) throws {
        let rows = try [ToolsetRow](from: decoder)
        guard Set(rows.map(\.name)).count == rows.count else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "Duplicate toolset name"
            ))
        }
        data = rows
    }

    public init(data: [ToolsetRow]) {
        self.data = data
    }
}

// MARK: - PUT /api/tools/toolsets/{name}

/// 服务端可能在启用时启动额外安装任务。最终启用状态仍以重新读取的工具集为准。
public struct ToolsetToggleReceipt: Decodable, Equatable, Sendable {
    public let ok: Bool
    public let name: String
    public let platform: String?
    public let enabled: Bool
    public let postSetupStarted: String?

    enum CodingKeys: String, CodingKey {
        case ok, name, platform, enabled
        case postSetupStarted = "post_setup_started"
    }

    public init(
        ok: Bool, name: String, platform: String? = nil,
        enabled: Bool, postSetupStarted: String? = nil
    ) {
        self.ok = ok
        self.name = name
        self.platform = platform
        self.enabled = enabled
        self.postSetupStarted = postSetupStarted
    }
}

/// Dashboard 对未知工具集返回 400，客户端需重新读取列表核实。
public enum ToolsetToggleDirective: Sendable, Equatable {
    case done
    case unknownToolset
    case invalidRequest
    case unauthorized
    case forbidden
    case failed

    public static func directive(status: Int) -> ToolsetToggleDirective {
        switch status {
        case 200...299: return .done
        case 400: return .unknownToolset
        case 401: return .unauthorized
        case 403: return .forbidden
        case 422: return .invalidRequest
        default: return .failed
        }
    }
}

// MARK: - 工具集详情

/// 只解码环境变量名称、输入提示和是否已设置。
public struct ToolsetEnvVar: Decodable, Equatable, Sendable {
    public let key: String
    public let prompt: String
    public let url: String?
    public let isSet: Bool

    enum CodingKeys: String, CodingKey {
        case key, prompt, url
        case isSet = "is_set"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decodeIfPresent(
            String.self, forKey: .key
        ) ?? ""
        prompt = try container.decodeIfPresent(
            String.self, forKey: .prompt
        ) ?? ""
        url = try container.decodeIfPresent(
            String.self, forKey: .url
        )
        isSet = try container.decodeIfPresent(
            Bool.self, forKey: .isSet
        ) ?? false
    }

    public init(
        key: String, prompt: String = "", url: String? = nil,
        isSet: Bool
    ) {
        self.key = key
        self.prompt = prompt
        self.url = url
        self.isSet = isSet
    }
}

/// provider 一行：细调第一层（选服务商）。env_vars 是该
/// 服务商的密钥状态清单；is_active 与面板 active_provider
/// 互为印证，回读判定以 active_provider 为准
public struct ToolsetProvider: Decodable, Equatable, Identifiable, Sendable {
    public let name: String
    public let badge: String
    public let tag: String
    public let envVars: [ToolsetEnvVar]
    public let requiresNousAuth: Bool
    public let isActive: Bool
    public let status: String

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name, badge, tag, status
        case envVars = "env_vars"
        case requiresNousAuth = "requires_nous_auth"
        case isActive = "is_active"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(
            String.self, forKey: .name
        ) ?? ""
        badge = try container.decodeIfPresent(
            String.self, forKey: .badge
        ) ?? ""
        tag = try container.decodeIfPresent(
            String.self, forKey: .tag
        ) ?? ""
        envVars = try container.decodeIfPresent(
            [ToolsetEnvVar].self, forKey: .envVars
        ) ?? []
        requiresNousAuth = try container.decodeIfPresent(
            Bool.self, forKey: .requiresNousAuth
        ) ?? false
        isActive = try container.decodeIfPresent(
            Bool.self, forKey: .isActive
        ) ?? false
        status = try container.decodeIfPresent(
            String.self, forKey: .status
        ) ?? ""
    }

    public init(
        name: String, badge: String = "", tag: String = "",
        envVars: [ToolsetEnvVar] = [], requiresNousAuth: Bool = false,
        isActive: Bool = false, status: String = ""
    ) {
        self.name = name
        self.badge = badge
        self.tag = tag
        self.envVars = envVars
        self.requiresNousAuth = requiresNousAuth
        self.isActive = isActive
        self.status = status
    }
}

/// 工具集的服务商列表与当前使用的服务商。
public struct ToolsetConfigPanel: Decodable, Equatable, Sendable {
    public let name: String
    public let hasCategory: Bool
    public let providers: [ToolsetProvider]
    public let activeProvider: String?

    public func provider(named name: String) -> ToolsetProvider? {
        providers.first { $0.name == name }
    }

    enum CodingKeys: String, CodingKey {
        case name, providers
        case hasCategory = "has_category"
        case activeProvider = "active_provider"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(
            String.self, forKey: .name
        ) ?? ""
        hasCategory = try container.decodeIfPresent(
            Bool.self, forKey: .hasCategory
        ) ?? false
        providers = try container.decodeIfPresent(
            [ToolsetProvider].self, forKey: .providers
        ) ?? []
        activeProvider = try container.decodeIfPresent(
            String.self, forKey: .activeProvider
        )
    }

    public init(
        name: String, hasCategory: Bool = false,
        providers: [ToolsetProvider], activeProvider: String? = nil
    ) {
        self.name = name
        self.hasCategory = hasCategory
        self.providers = providers
        self.activeProvider = activeProvider
    }
}

/// 模型目录里的一行（仅 image_gen/video_gen 等有目录
/// 集）：strengths 服务端或字符串或数组、price 或字符
/// 串或数字——宽容收口为展示字符串，不因形态漂移解码
/// 失败
public struct ToolsetModelOption: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let display: String
    public let speed: String
    public let strengths: String
    public let price: String

    public var displayName: String {
        display.isEmpty ? id : display
    }

    enum CodingKeys: String, CodingKey {
        case id, display, speed, strengths, price
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(
            String.self, forKey: .id
        ) ?? ""
        display = try container.decodeIfPresent(
            String.self, forKey: .display
        ) ?? ""
        speed = try container.decodeIfPresent(
            String.self, forKey: .speed
        ) ?? ""
        if let text = try? container.decodeIfPresent(
            String.self, forKey: .strengths
        ) ?? nil {
            strengths = text
        } else if let list = try? container.decodeIfPresent(
            [String].self, forKey: .strengths
        ) ?? nil {
            strengths = list.joined(separator: "、")
        } else {
            strengths = ""
        }
        if let text = try? container.decodeIfPresent(
            String.self, forKey: .price
        ) ?? nil {
            price = text
        } else if let number = try? container.decodeIfPresent(
            Double.self, forKey: .price
        ) ?? nil {
            price = String(number)
        } else {
            price = ""
        }
    }

    public init(
        id: String, display: String = "", speed: String = "",
        strengths: String = "", price: String = ""
    ) {
        self.id = id
        self.display = display
        self.speed = speed
        self.strengths = strengths
        self.price = price
    }
}

/// GET /api/tools/toolsets/{name}/models 回包：has_models
/// 为 false 的集没有模型细调，详情页不显模型段（不造
/// 空段冒充可调）
public struct ToolsetModelCatalog: Decodable, Equatable, Sendable {
    public let name: String
    public let hasModels: Bool
    public let provider: String?
    public let models: [ToolsetModelOption]
    public let current: String?
    public let defaultModel: String?

    enum CodingKeys: String, CodingKey {
        case name, provider, models, current
        case hasModels = "has_models"
        case defaultModel = "default"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(
            String.self, forKey: .name
        ) ?? ""
        hasModels = try container.decodeIfPresent(
            Bool.self, forKey: .hasModels
        ) ?? false
        provider = try container.decodeIfPresent(
            String.self, forKey: .provider
        )
        models = try container.decodeIfPresent(
            [ToolsetModelOption].self, forKey: .models
        ) ?? []
        current = try container.decodeIfPresent(
            String.self, forKey: .current
        )
        defaultModel = try container.decodeIfPresent(
            String.self, forKey: .defaultModel
        )
    }

    public init(
        name: String, hasModels: Bool = false,
        provider: String? = nil, models: [ToolsetModelOption] = [],
        current: String? = nil, defaultModel: String? = nil
    ) {
        self.name = name
        self.hasModels = hasModels
        self.provider = provider
        self.models = models
        self.current = current
        self.defaultModel = defaultModel
    }
}

/// 终端后端健康状态（服务端原样三态＋未知原样保留）：
/// 呈现层按 kind 给人话，未知值不猜不拼
public enum TerminalBackendStatus: Sendable, Equatable {
    case ready
    case needsSetup
    case unavailable
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "ready": self = .ready
        case "needs_setup": self = .needsSetup
        case "unavailable": self = .unavailable
        default: self = .other(rawValue)
        }
    }

    /// 只有 ready 的后端允许被选中——选一个未就绪的后端
    /// 是假动作，呈现层据此置灰并给原因
    public var isSelectable: Bool {
        self == .ready
    }
}

/// 终端后端一行（GET /api/tools/terminal/backends）
public struct TerminalBackend: Decodable, Equatable, Identifiable, Sendable {
    public let name: String
    public let label: String
    public let description: String
    public let active: Bool
    public let status: TerminalBackendStatus
    public let detail: String

    public var id: String { name }

    public var displayLabel: String {
        label.isEmpty ? name : label
    }

    enum CodingKeys: String, CodingKey {
        case name, label, description, active, status, detail
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(
            String.self, forKey: .name
        ) ?? ""
        label = try container.decodeIfPresent(
            String.self, forKey: .label
        ) ?? ""
        description = try container.decodeIfPresent(
            String.self, forKey: .description
        ) ?? ""
        active = try container.decodeIfPresent(
            Bool.self, forKey: .active
        ) ?? false
        status = TerminalBackendStatus(
            rawValue: try container.decodeIfPresent(
                String.self, forKey: .status
            ) ?? ""
        )
        detail = try container.decodeIfPresent(
            String.self, forKey: .detail
        ) ?? ""
    }

    public init(
        name: String, label: String = "", description: String = "",
        active: Bool = false, status: TerminalBackendStatus,
        detail: String = ""
    ) {
        self.name = name
        self.label = label
        self.description = description
        self.active = active
        self.status = status
        self.detail = detail
    }
}

/// GET /api/tools/terminal/backends 回包：{active, backends}
public struct TerminalBackends: Decodable, Equatable, Sendable {
    public let active: String?
    public let backends: [TerminalBackend]

    public func backend(named name: String) -> TerminalBackend? {
        backends.first { $0.name == name }
    }

    enum CodingKeys: String, CodingKey {
        case active, backends
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        active = try container.decodeIfPresent(
            String.self, forKey: .active
        )
        backends = try container.decodeIfPresent(
            [TerminalBackend].self, forKey: .backends
        ) ?? []
    }

    public init(active: String? = nil, backends: [TerminalBackend]) {
        self.active = active
        self.backends = backends
    }
}

// MARK: - 写后回读判定

/// 更新后重新读取 Dashboard，按相同的工具集名称和状态确认。
public enum ToolsetReadback {
    public static func isToggleConfirmed(
        name: String, target: Bool, in refreshed: ToolsetsListResponse
    ) -> Bool {
        refreshed.row(named: name)?.enabled == target
    }

    public static func isProviderConfirmed(
        _ panel: ToolsetConfigPanel, provider: String
    ) -> Bool {
        panel.activeProvider == provider
    }

    public static func isModelConfirmed(
        _ catalog: ToolsetModelCatalog, model: String
    ) -> Bool {
        catalog.current == model
    }

    public static func isBackendConfirmed(
        _ backends: TerminalBackends, name: String
    ) -> Bool {
        backends.active == name
    }
}
