import Foundation
import OneDayCore

/// 密码权威凭据模型（产品口径，大厂标准）
///
/// 用户只认「面板密码」：
/// - 密码对 → Dashboard 会话成立：聊天走 WS 票据、产品面走
///   插件/dashboard 鉴权；不再静默 reveal 网关钥匙。
/// - 密码错 / 失效 → 一切停，只提示重新输入密码。
///
/// 网关 Bearer 钥匙只属「密钥登录」用户自备，不是产品概念。
/// 对「有密码」的用户，任何文案禁止出现「密钥 / API Key / 对话通道密钥」。
enum PasswordAuthority {
    /// 当前连接是否以密码为权威（相对「仅密钥直登」）
    static func isPasswordMode(hasSavedPassword: Bool) -> Bool {
        hasSavedPassword
    }

    /// 用户可见故障文案：密码模式下永不提密钥。
    static func userFacingIssue(
        hasSavedPassword: Bool,
        kind: IssueKind
    ) -> String {
        if hasSavedPassword {
            switch kind {
            case .missingTicket, .syncFailed, .ticketRejected:
                return "登录已失效，请到服务器页重新输入密码。"
            case .adminSessionExpired:
                return "登录已失效，请到服务器页重新输入密码。"
            case .adminTransient:
                return "服务器暂时不可用，请稍后再试。必要时重新输入密码。"
            }
        }
        switch kind {
        case .missingTicket:
            return "还没登录。请到服务器页输入面板账号与密码。"
        case .syncFailed, .ticketRejected:
            return "登录凭证不可用。请到服务器页输入面板密码。"
        case .adminSessionExpired:
            return "登录已失效。请到服务器页用密码重新验证。"
        case .adminTransient:
            return "管理接口暂时不可用，请稍后再试。"
        }
    }

    enum IssueKind {
        /// 本地没有可用的登录态（无 Dashboard 会话、无自备钥匙）
        case missingTicket
        /// 有密码但静默换票失败
        case syncFailed
        /// 网关明确拒绝当前票
        case ticketRejected
        case adminSessionExpired
        case adminTransient
    }

    /// 服务器页状态短标签（密码模式）
    static func statusLabel(
        hasSavedPassword: Bool,
        hasGatewayTicket: Bool,
        hasIssue: Bool,
        retestFailed: Bool,
        hasRetested: Bool,
        isConfigured: Bool
    ) -> String {
        if hasIssue { return "需重新登录" }
        if hasSavedPassword {
            if !hasGatewayTicket { return "需重新登录" }
            if retestFailed { return "测试未通过" }
            if hasRetested { return "已登录" }
            return isConfigured ? "已登录" : "未连接"
        }
        if !hasGatewayTicket { return "未登录" }
        if retestFailed { return "测试未通过" }
        if hasRetested { return "连接正常" }
        return isConfigured ? "已连接" : "未连接"
    }

    static func connectedSubtitle(hasSavedPassword: Bool, healthy: Bool) -> String {
        if hasSavedPassword {
            return healthy
                ? "已用密码登录，对话与管理自动可用"
                : "点「测试连接」会用已存密码自动修复；仍失败再重输密码"
        }
        return healthy
            ? "连接正常"
            : "点「测试连接」检查，或输入面板密码登录"
    }

    static func sessionAccountLabel(
        hasSavedPassword: Bool,
        username: String,
        healthy: Bool,
        hasGatewayTicket: Bool
    ) -> String {
        if healthy {
            return username.isEmpty ? "已登录" : "已登录 · \(username)"
        }
        if hasSavedPassword, !hasGatewayTicket {
            return username.isEmpty
                ? "需重新登录"
                : "已记住账号 \(username) · 需重新登录"
        }
        return username.isEmpty ? "连接异常" : "\(username) · 连接异常"
    }

    /// 发送/重发失败时的短提示（密码模式永不提密钥）
    static func sendBlockedNotice(hasSavedPassword: Bool) -> String {
        userFacingIssue(hasSavedPassword: hasSavedPassword, kind: .missingTicket)
    }

    static func autoRecoveredNotice(hasSavedPassword: Bool) -> String {
        hasSavedPassword
            ? "登录已自动恢复，正在重发消息"
            : "连接已恢复，正在重发消息"
    }
}
