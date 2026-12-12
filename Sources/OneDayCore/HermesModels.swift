import Foundation

// MARK: - Dashboard 连接检查

/// 客户端确认 /api/status 返回有效状态后生成的可达性结果。
/// 消息平台进程状态和聊天 WebSocket 的握手状态分别判断。
public struct HealthResponse: Decodable, Sendable, Equatable {
    public let status: String
    public let platform: String?
    public let version: String?

    public init(status: String, platform: String?, version: String?) {
        self.status = status
        self.platform = platform
        self.version = version
    }

    public var isOK: Bool { status == "ok" }
}

// MARK: - Dashboard 状态（GET /api/status）

/// Dashboard 的部分字段依部署方式而异，缺少消息平台状态不代表聊天连接断开。
public struct ServerStatus: Decodable, Sendable {
    public let version: String?
    public let releaseDate: String?
    public let configVersion: Int?
    public let gatewayRunning: Bool?
    public let gatewayState: String?
    public let platforms: [String: PlatformState]
    // 连接自检扩键（DESIGN §357；33/36 共用一次扩好）：
    // 配置最新版号／可自更新旗／总体判定／组件状态／
    // 磁盘与内存压力（advisory，官方口径不入 overall）
    public let latestConfigVersion: Int?
    public let canUpdateHermes: Bool?
    public let overall: String?
    public let components: Components?
    public let disk: PressureInfo?
    public let memory: PressureInfo?

    public struct PlatformState: Decodable, Sendable {
        public let state: String?
        public let errorMessage: String?

        enum CodingKeys: String, CodingKey {
            case state
            case errorMessage = "error_message"
        }
    }

    /// 组件状态（官方 web_routers/status.py
    /// `_component_health` 形态：状态枚举＋计数，不带
    /// 正文/路径）
    public struct Components: Decodable, Sendable {
        public let gateway: ComponentState?
        public let dashboard: DashboardComponent?
        public let storage: ComponentState?
        public let platforms: PlatformsComponent?
    }

    public struct ComponentState: Decodable, Sendable {
        public let status: String?
        public let state: String?
        /// storage 损坏时为 "corrupt"（消费方认的唯一
        /// 原因枚举）；其余组件一般缺省
        public let reason: String?
    }

    public struct DashboardComponent: Decodable, Sendable {
        public let status: String?
        public let recentUnhandledErrors: Int?
        public let selftest: String?

        enum CodingKeys: String, CodingKey {
            case status, selftest
            case recentUnhandledErrors = "recent_unhandled_errors"
        }
    }

    public struct PlatformsComponent: Decodable, Sendable {
        public let status: String?
        public let configured: Int?
        public let connected: Int?
    }

    /// 压力信息（gateway disk_status/memory_status 形
    /// 态：pressure 枚举＋粗粒度数值，读不到回 unknown）
    public struct PressureInfo: Decodable, Sendable {
        public let pressure: String?
        public let usedPercent: Double?
        public let freeMB: Double?
        /// 磁盘总量（disk.total_mb，0.23.5 实测有值）
        public let totalMB: Double?
        /// 内存总量/可用（memory.system_total_mb /
        /// system_available_mb，0.23.5 实测：memory 段
        /// 不带 used_percent，百分比由此二值派生）
        public let systemTotalMB: Double?
        public let systemAvailableMB: Double?

        enum CodingKeys: String, CodingKey {
            case pressure
            case usedPercent = "used_percent"
            case freeMB = "free_mb"
            case totalMB = "total_mb"
            case systemTotalMB = "system_total_mb"
            case systemAvailableMB = "system_available_mb"
        }

        /// 已用百分比：服务端直给优先；内存段缺失时
        /// 由总量/可用派生；都拿不到为 nil（如实未知）
        public var resolvedUsedPercent: Double? {
            if let usedPercent { return usedPercent }
            guard let systemTotalMB, systemTotalMB > 0,
                  let systemAvailableMB else { return nil }
            return (systemTotalMB - systemAvailableMB) / systemTotalMB * 100
        }
    }

    enum CodingKeys: String, CodingKey {
        case version
        case releaseDate = "release_date"
        case configVersion = "config_version"
        case gatewayRunning = "gateway_running"
        case gatewayState = "gateway_state"
        case platforms = "gateway_platforms"
        case latestConfigVersion = "latest_config_version"
        case canUpdateHermes = "can_update_hermes"
        case overall, components, disk, memory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
        configVersion = try container.decodeIfPresent(Int.self, forKey: .configVersion)
        gatewayRunning = try container.decodeIfPresent(Bool.self, forKey: .gatewayRunning)
        gatewayState = try container.decodeIfPresent(String.self, forKey: .gatewayState)
        platforms = try container.decodeIfPresent(
            [String: PlatformState].self, forKey: .platforms
        ) ?? [:]
        latestConfigVersion = try container.decodeIfPresent(
            Int.self, forKey: .latestConfigVersion
        )
        canUpdateHermes = try container.decodeIfPresent(
            Bool.self, forKey: .canUpdateHermes
        )
        overall = try container.decodeIfPresent(String.self, forKey: .overall)
        components = try container.decodeIfPresent(
            Components.self, forKey: .components
        )
        disk = try container.decodeIfPresent(
            PressureInfo.self, forKey: .disk
        )
        memory = try container.decodeIfPresent(
            PressureInfo.self, forKey: .memory
        )
    }
}

// MARK: - GET /api/config（Dashboard 配置，需登录会话）

/// 实测样本（节选）：{"model": "anthropic/claude-opus-4.6",
/// "providers": {}, "toolsets": ["hermes-cli"], ...}
/// 总览页只取摘要：当前模型、已配提供商名、工具集；全量配置
/// 管理是里程碑 2 的事，此处不建模其余字段。
public struct ServerConfigSummary: Decodable, Sendable {
    public let model: String?
    public let providerNames: [String]
    public let toolsets: [String]

    private struct EmptyObject: Decodable {}

    enum CodingKeys: String, CodingKey {
        case model
        case providers
        case toolsets
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        let providers = try container.decodeIfPresent(
            [String: EmptyObject].self, forKey: .providers
        ) ?? [:]
        providerNames = providers.keys.sorted()
        toolsets = try container.decodeIfPresent([String].self, forKey: .toolsets) ?? []
    }
}

/// 本地上下文中的文本条目。提交时只发送本轮文本，附件单独交给 CanonicalWire。
public struct ChatMessage: Sendable, Equatable {
    public let role: String
    public let content: String

    public init(role: String, content: String) {
        self.role = role
        self.content = content
    }
}
