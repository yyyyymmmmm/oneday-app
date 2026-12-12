import Foundation

/// Dashboard 配置中可选的产品能力。聊天授权和实时协议以 WS 握手为准。
public struct CapabilitiesResponse: Decodable, Sendable {
    public let features: [String: JSONValue]
    public let versionGate: VersionGateInfo?
    private let fileSendTop: Bool?
    private let fileMaxBytesTop: Int?

    public struct VersionGateInfo: Decodable, Equatable, Sendable {
        public let minAppVersion: String?
        public let recommendedAppVersion: String?
        public let hermesVersion: String?

        enum CodingKeys: String, CodingKey {
            case minAppVersion = "min_app_version"
            case recommendedAppVersion = "recommended_app_version"
            case hermesVersion = "hermes_version"
        }
    }

    enum CodingKeys: String, CodingKey {
        case features
        case versionGate = "version_gate"
        case fileSendTop = "file_send"
        case fileMaxBytesTop = "file_max_bytes"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        features = try container.decodeIfPresent([String: JSONValue].self, forKey: .features) ?? [:]
        versionGate = try? container.decode(VersionGateInfo.self, forKey: .versionGate)
        fileSendTop = try? container.decode(Bool.self, forKey: .fileSendTop)
        fileMaxBytesTop = try? container.decode(Int.self, forKey: .fileMaxBytesTop)
    }

    /// 布尔旗标取值（字符串／对象型旗标回 nil）
    public func featureFlag(_ key: String) -> Bool? {
        if case .bool(let value)? = features[key] { return value }
        return nil
    }

    public var optionsCardSupported: Bool? {
        featureFlag("options_card")
    }

    /// AI 自反应能力位（部署包 1.8.0，CAPABILITIES
    /// #19，DESIGN §432）：features.self_reactions
    /// 布尔旗标；缺失回 nil（未广告），判定归
    /// CapabilityNegotiation
    public var selfReactionsSupported: Bool? {
        featureFlag("self_reactions")
    }

    /// 凭据库能力位（sj-07）：features.credential_vault
    public var credentialVaultSupported: Bool? {
        featureFlag("credential_vault")
    }

    /// 文件发送能力位（2026-12-06 三段接线）：顶层
    /// file_send 优先、features.file_send 兜底（忙时
    /// 三选同款双口径）；缺席＝旧服，未广告不报错
    public var fileSendSupported: Bool? {
        if let top = fileSendTop { return top }
        return featureFlag("file_send")
    }

    /// 文件上限字节（顶层 file_max_bytes 优先、
    /// features.file_max_bytes 兜底；缺席＝未广告。
    /// 超限 413 由服务端报，接收侧只作展示参考）
    public var fileMaxBytes: Int? {
        if let top = fileMaxBytesTop { return top }
        return features["file_max_bytes"]?.intValue
    }

    /// 客户端门：只有明确广告 file_send == false
    /// 才退化为文字链接卡片；未知（nil，演示态／
    /// 未取回）按支持处理——乐观卡面，下载失败有
    /// 声重试，不因「还没问过服务端」先降级
    public var supportsFileSend: Bool {
        fileSendSupported != false
    }

}

// MARK: - 实时审批事件与本机审批历史

public struct ExecApprovalRecord: Codable, Sendable, Identifiable, Equatable {
    public let requestID: String
    public let sessionKey: String?
    public let runID: String?
    public let sessionID: String?
    public let source: String?
    /// 有活等待者才可裁决（无等待者的投影只看不批）
    public let answerable: Bool
    public let command: String
    public let description: String
    public let patternKeys: [String]
    public let choices: [String]
    public let status: String
    public let choice: String?
    public let createdAt: Double?
    public let expiresAt: Double?
    public let decidedAt: Double?
    public let statusCause: String?

    public var id: String { requestID }
    /// Local list and archive identity; Hermes still receives the original request ID.
    public var runRequestKey: String {
        let session = sessionID ?? ""
        let run = runID ?? ""
        return "\(session.utf8.count):\(session)\(run.utf8.count):\(run)\(requestID)"
    }
    public var isPending: Bool { status == "pending" }

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case sessionKey = "session_key"
        case runID = "run_id"
        case sessionID = "session_id"
        case source, answerable, command, description, choices, status
        case patternKeys = "pattern_keys"
        case choice
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case decidedAt = "decided_at"
        case statusCause = "status_cause"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try container.decode(String.self, forKey: .requestID)
        sessionKey = try container.decodeIfPresent(String.self, forKey: .sessionKey)
        runID = try container.decodeIfPresent(String.self, forKey: .runID)
        sessionID = try container.decodeIfPresent(String.self, forKey: .sessionID)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        answerable = try container.decodeIfPresent(Bool.self, forKey: .answerable) ?? false
        command = try container.decodeIfPresent(String.self, forKey: .command) ?? ""
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        patternKeys = try container.decodeIfPresent([String].self, forKey: .patternKeys) ?? []
        choices = try container.decodeIfPresent([String].self, forKey: .choices) ?? []
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        choice = try container.decodeIfPresent(String.self, forKey: .choice)
        createdAt = try container.decodeIfPresent(Double.self, forKey: .createdAt)
        expiresAt = try container.decodeIfPresent(Double.self, forKey: .expiresAt)
        decidedAt = try container.decodeIfPresent(Double.self, forKey: .decidedAt)
        statusCause = try container.decodeIfPresent(String.self, forKey: .statusCause)
    }

    public init(
        requestID: String,
        sessionKey: String? = nil,
        runID: String? = nil,
        sessionID: String? = nil,
        source: String? = nil,
        answerable: Bool = true,
        command: String = "",
        description: String = "",
        patternKeys: [String] = [],
        choices: [String] = [],
        status: String = "pending",
        choice: String? = nil,
        createdAt: Double? = nil,
        expiresAt: Double? = nil,
        decidedAt: Double? = nil,
        statusCause: String? = nil
    ) {
        self.requestID = requestID
        self.sessionKey = sessionKey
        self.runID = runID
        self.sessionID = sessionID
        self.source = source
        self.answerable = answerable
        self.command = command
        self.description = description
        self.patternKeys = patternKeys
        self.choices = choices
        self.status = status
        self.choice = choice
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.decidedAt = decidedAt
        self.statusCause = statusCause
    }
}

/// 执行批准裁决钮文案：choice 值是服务端契约
public enum ExecApprovalChoiceCopy {
    public static func title(for choice: String) -> String? {
        switch choice {
        case "once": return L10n.string("批准")
        case "session": return L10n.string("本次会话内总是允许")
        case "always": return L10n.string("总是允许")
        case "deny": return L10n.string("拒绝")
        default: return nil
        }
    }

    public static func decidedLabel(for record: ExecApprovalRecord) -> String {
        switch record.status {
        case "approved", "resolved":
            switch record.choice {
            case "deny": return L10n.string("已拒绝")
            case nil where record.status == "resolved": return L10n.string("已处理")
            case "session": return L10n.string("已批准 · 本次会话内总是允许")
            case "always": return L10n.string("已批准 · 总是允许")
            default: return L10n.string("已批准")
            }
        case "denied":
            return L10n.string("已拒绝")
        case "expired":
            return L10n.string("已过期")
        default:
            return record.status.isEmpty ? L10n.string("已决") : record.status
        }
    }
}

// MARK: - 自检结论模型（连接自检面，DESIGN §357）

/// 单项探活的失败分型（呈现层把 HermesError 映射到
/// 此，人话原因在此单源生成、Core 钉测把守）
public enum SelfCheckFailure: Equatable, Sendable {
    /// Dashboard 登录被拒
    case unauthorized
    /// 其余非 200 状态码
    case httpStatus(Int)
    /// 服务端带错误码的失败（如投影不可用）
    case serverCode(String)
    /// 传输层失败（连不上/超时）
    case unreachable
    /// 200 但回文解不开
    case decoding

    /// 人话原因（行内呈现）——密码权威：不对用户说「密钥」
    public var reasonText: String {
        switch self {
        case .unauthorized:
            return "登录凭证被服务器拒绝"
        case .httpStatus(let status):
            return "服务器回码 \(status)"
        case .serverCode(let code):
            return "服务端错误（\(code)）"
        case .unreachable:
            return "连不上服务器"
        case .decoding:
            return "服务器回文读不懂"
        }
    }
}

/// 一次探活的结局：拿到真值／失败（带分型）／没发
/// （编排层主动跳过）。结论只许来自 success 的真值——
/// 失败与没发都不许推成「正常」（僵尸禁令）
public enum SelfCheckFetch<Value> {
    case success(Value)
    case failure(SelfCheckFailure)
    case notAttempted
}

extension SelfCheckFetch: Sendable where Value: Sendable {}

/// 自检行状态：正常／异常来自实测；未开放＝服务器口
/// 径不开（非故障）；未探＝没拿到证据、不下结论
public enum SelfCheckRowStatus: String, Equatable, Sendable {
    case ok
    case warn
    case off
    case unprobed

    /// 一词结论（文字与状态点并行呈现，不只靠颜色）
    public var word: String {
        switch self {
        case .ok: return "正常"
        case .warn: return "异常"
        case .off: return "未开放"
        case .unprobed: return "未探"
        }
    }
}

public struct SelfCheckRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let status: SelfCheckRowStatus
    /// 实测值（如版本号、计数、百分比）；无值不占位
    public let value: String?
    /// 人话原因（异常给原因与下一步口径、未探给没探
    /// 的缘由）；正常行一般为空
    public let reason: String?

    public init(
        id: String, title: String, status: SelfCheckRowStatus,
        value: String? = nil, reason: String? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.value = value
        self.reason = reason
    }
}

public struct SelfCheckGroup: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let rows: [SelfCheckRow]

    public init(id: String, title: String, rows: [SelfCheckRow]) {
        self.id = id
        self.title = title
        self.rows = rows
    }
}

public struct SelfCheckReport: Equatable, Sendable {
    public let groups: [SelfCheckGroup]
    public let checkedAt: Date

    public init(groups: [SelfCheckGroup], checkedAt: Date) {
        self.groups = groups
        self.checkedAt = checkedAt
    }

    public var rows: [SelfCheckRow] { groups.flatMap(\.rows) }

    public var warnCount: Int {
        rows.filter { $0.status == .warn }.count
    }

    /// 探到结论的行数（未探不算）
    public var probedCount: Int {
        rows.filter { $0.status != .unprobed }.count
    }

    /// 一词结论（设置行副题与页头共用）：有异常报数；
    /// 全探过且无异常报「正常」；一项都没探到报「未
    /// 检出」——不许把没探到说成正常
    public var overallWord: String {
        if warnCount > 0 { return "\(warnCount) 项异常" }
        if probedCount == 0 { return "未检出" }
        return "正常"
    }
}

/// 自检留痕（每台服务器最近一次）：只存时间＋一词结
/// 论＋异常数，原始回文不落盘（HealthSummaryStore 同式）
public struct SelfCheckSummary: Codable, Equatable, Sendable {
    public var date: Date
    public var serverBase: String
    public var word: String
    public var warnCount: Int

    public init(
        date: Date, serverBase: String, word: String, warnCount: Int
    ) {
        self.date = date
        self.serverBase = serverBase
        self.word = word
        self.warnCount = warnCount
    }
}

// MARK: - 自检结论合成（纯函数，逐项只认真值）

public enum SelfCheckReportBuilder {
    /// Dashboard 的公开状态与登录身份分别取证。消息平台可选，停用不表示聊天离线。
    public static func dashboard(
        status: SelfCheckFetch<ServerStatus>, credential: SelfCheckFetch<Void>, checkedAt: Date
    ) -> SelfCheckReport {
        let reachable: SelfCheckRow
        switch status {
        case .success(let server):
            reachable = SelfCheckRow(
                id: "reachable", title: "服务器可达", status: .ok,
                value: server.version.map { "Hermes \($0)" }
            )
        case .failure(let failure):
            reachable = SelfCheckRow(
                id: "reachable", title: "服务器可达", status: .warn, reason: failure.reasonText
            )
        case .notAttempted:
            reachable = SelfCheckRow(id: "reachable", title: "服务器可达", status: .unprobed)
        }
        let session: SelfCheckRow
        switch credential {
        case .success:
            session = SelfCheckRow(id: "credential", title: "Dashboard 登录", status: .ok)
        case .failure(let failure):
            session = SelfCheckRow(
                id: "credential", title: "Dashboard 登录", status: .warn, reason: failure.reasonText
            )
        case .notAttempted:
            session = SelfCheckRow(
                id: "credential", title: "Dashboard 登录", status: .unprobed, reason: "登录后可检查会话"
            )
        }
        var groups = [SelfCheckGroup(id: "connection", title: "连接", rows: [reachable, session])]
        if case .success(let server) = status, let components = server.components {
            let dashboard = componentRow(
                id: "componentDashboard", title: "面板服务", status: components.dashboard?.status,
                reason: (components.dashboard?.recentUnhandledErrors ?? 0) > 0 ? "近期有未处理错误" : nil
            )
            let storage = componentRow(
                id: "componentStorage", title: "存储", status: components.storage?.status,
                reason: components.storage?.reason == "corrupt" ? "存储损坏" : nil
            )
            groups.append(SelfCheckGroup(id: "service", title: "服务状态", rows: [dashboard, storage]))
        }
        return SelfCheckReport(groups: groups, checkedAt: checkedAt)
    }

    private static func componentRow(
        id: String, title: String, status: String?,
        value: String? = nil, reason: String? = nil
    ) -> SelfCheckRow {
        switch status {
        case "ok":
            return SelfCheckRow(
                id: id, title: title, status: .ok, value: value
            )
        case "degraded":
            return SelfCheckRow(
                id: id, title: title, status: .warn, value: value,
                reason: reason ?? "状态异常"
            )
        case nil:
            return SelfCheckRow(
                id: id, title: title, status: .unprobed,
                reason: "服务端未回报这一项"
            )
        default:
            return SelfCheckRow(
                id: id, title: title, status: .warn, value: value,
                reason: reason ?? "状态异常"
            )
        }
    }
}
