import Foundation

/// 统一表示 Dashboard、本地服务与模型服务商的连接状态。
public enum ServiceHealth: Equatable, Sendable {
    /// 还没探完（首帧未回）
    case checking
    /// 本次检查成功、一切正常
    case up
    /// 通了但功能打折（模块降级／接口通但没返回目录）
    case degraded
    /// 本次检查失败／服务不可用
    case down
    /// 服务面不存在（管理面 404）
    case absent
    /// 登录信息未配置（客户端根本没发请求，不算异常）
    case notConfigured
    /// 读不到、下不了结论（网络不可达等）
    case unknown
    /// 只有缓存里的上次成功值，不是现况
    case stale

    /// 状态词表单一出处：三面（设置页/连接器页/模型
    /// 设置页）呈现的状态词只许出自这里
    public func label(
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        switch self {
        case .checking:
            return L10n.string("读取中", locale: locale)
        case .up:
            return L10n.string("正常", locale: locale)
        case .degraded:
            return L10n.string("降级运行", locale: locale)
        case .down:
            return L10n.string("异常", locale: locale)
        case .absent:
            return L10n.string("未检测到", locale: locale)
        case .notConfigured:
            return L10n.string("未配置", locale: locale)
        case .unknown:
            return L10n.string("暂时读不到", locale: locale)
        case .stale:
            return L10n.string("上次读到", locale: locale)
        }
    }
}

// MARK: - 本地服务探测 → 统一词表

extension ServiceHealth {
    /// LocalServiceProbeState 四档 1:1 入表：本地服务
    /// 探测没有降级/缺面/缓存形态，对应档恒不出现
    public static func from(
        local state: LocalServiceProbeState
    ) -> ServiceHealth {
        switch state {
        case .loading: return .checking
        case .up: return .up
        case .down: return .down
        case .notConfigured: return .notConfigured
        }
    }
}

// MARK: - Dashboard 连接检查

extension ServiceHealth {
    /// 只有 Dashboard 可达性检查成功才报告在线。
    public static func from(health: HealthResponse) -> ServiceHealth {
        health.isOK ? .up : .down
    }
}

// MARK: - 提供商探针结局 → 统一词表

extension ProviderConnectionOutcome {
    /// 提供商直连探针（存前验钥）保持独立客户端，但
    /// 其结局的状态词并入本表：连通拿到目录 → up；
    /// 接口通了但没返回目录 → degraded（通了、功能
    /// 打折，与伴生模块降级同档）；没连上 → down
    public var serviceHealth: ServiceHealth {
        switch self {
        case .connected: return .up
        case .connectedNoCatalog: return .degraded
        case .failed: return .down
        }
    }
}
