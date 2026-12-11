import Foundation

// MARK: - 三方版本兼容协商门（第五批 #9）

/// App ↔ 网关 ↔ Hermes 版本兼容协商结果
public enum VersionCompatibilityStatus: Equatable, Sendable {
    case compatible
    case upgradeRecommended(message: String)
    case incompatible(message: String)

    public var isBlocked: Bool {
        if case .incompatible = self { return true }
        return false
    }
}

/// 语义化版本比较与三方兼容门（纯函数，不依赖网络）
public enum VersionCompatibilityGate {

    public struct Handshake: Equatable, Sendable {
        public let appVersion: String
        public let minAppVersion: String?
        public let recommendedAppVersion: String?
        public let gatewayVersion: String?
        public let hermesVersion: String?

        public init(
            appVersion: String,
            minAppVersion: String? = nil,
            recommendedAppVersion: String? = nil,
            gatewayVersion: String? = nil,
            hermesVersion: String? = nil
        ) {
            self.appVersion = appVersion
            self.minAppVersion = minAppVersion
            self.recommendedAppVersion = recommendedAppVersion
            self.gatewayVersion = gatewayVersion
            self.hermesVersion = hermesVersion
        }
    }

    /// 按点分数字比较两个版本号（如 0.50.126 vs 0.50.125）
    public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let b = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        return .orderedSame
    }

    /// 评估当前 App 与服务端最低/推荐兼容线是否匹配（三态门禁：正常 / 软提示 / 强阻断）
    public static func evaluate(_ handshake: Handshake) -> VersionCompatibilityStatus {
        if let minApp = handshake.minAppVersion,
           !minApp.isEmpty,
           compare(handshake.appVersion, minApp) == .orderedAscending {
            return .incompatible(
                message: "当前客户端版本（\(handshake.appVersion)）过低，服务器要求至少升级到 \(minApp) 后才能正常使用。"
            )
        }
        if let recommended = handshake.recommendedAppVersion,
           !recommended.isEmpty,
           compare(handshake.appVersion, recommended) == .orderedAscending {
            return .upgradeRecommended(
                message: "发现推荐更新（\(recommended)），当前版本（\(handshake.appVersion)）仍可继续使用，建议尽快升级。"
            )
        }
        return .compatible
    }
}
