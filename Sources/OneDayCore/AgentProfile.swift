import Foundation

/// 名称使用当前账号的服务端缓存，空名称回落到默认值。
public enum AgentDisplayName {
    public static func resolve(cachedName: String?) -> String {
        if let cachedName,
           !cachedName.trimmingCharacters(
               in: .whitespacesAndNewlines
           ).isEmpty {
            return cachedName
        }
        return L10n.string(AgentAvatarPreset.tiantian.displayName)
    }
}

/// 头像选择：预置（按目录 id）或相册自定义图。缓存
/// 副本与编辑器选择共用此值型（二值只记形态，图字
/// 节本体在 App 层文件/头像仓，不进本模型）。
public enum AgentAvatarSelection: Equatable, Sendable {
    case preset(id: String)
    case custom

    public static let `default` = AgentAvatarSelection.preset(id: AgentAvatarPreset.defaultID)
}

/// 天天是唯一内置形象。保留原服务端 ID，升级时不改写已有的照片或服务器记录。
public struct AgentAvatarPreset: Equatable, Sendable, Identifiable {
    public let id: String
    public let displayName: String
    public let assetName: String

    public static let tiantian = AgentAvatarPreset(
        id: "yiriban", displayName: "天天", assetName: "Tiantian"
    )
    public static let defaultID = tiantian.id
    public static let all = [tiantian]

    /// 旧配色、早期图标和未知预设都使用同一默认形象。
    public static func resolve(id _: String) -> AgentAvatarPreset {
        tiantian
    }
}

/// 分享名片的服务器域名提取：只出 host——剥 scheme/
/// userinfo/端口/路径/查询，名片红线（不带任何凭据
/// 与完整连接串）的执行点。输入是本机存的服务器地
/// 址串（可无 scheme），解析不出回 nil（名片只出名
/// 不出域名，不猜）。
public enum AgentServerHost {
    public static func extract(from baseURLString: String?) -> String? {
        guard let raw = baseURLString?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        let withScheme = raw.contains("://") ? raw : "https://" + raw
        guard let host = URLComponents(string: withScheme)?.host,
              !host.isEmpty
        else { return nil }
        return host
    }
}

/// 分享名片文本：名称＋域名一行（头像在名片图里）。
/// 只吃名与 host 两入参——结构上不可能漏出密钥/令
/// 牌（它们根本进不了这个函数）。
public enum AgentShareCardText {
    public static func make(name: String, host: String?) -> String {
        if let host, !host.isEmpty {
            return "\(name) · \(host)"
        }
        return name
    }
}
