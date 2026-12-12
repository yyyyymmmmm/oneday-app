import Foundation

/// 已定位到原对话的回执由 ApprovalNotificationRouting 优先处理。
/// 这里处理其余通知，按记录标识定位中枢审批或具体监测变化。
/// 缺少标识时只打开对应列表，不按标题猜测。
public enum NotificationDestination: Equatable, Sendable {
    /// 枢纽审批段，并聚焦这条已决记录
    case approvalDecision(id: String)
    /// 枢纽审批段（无具体记录可聚焦）
    case approvalHome
    /// 原对话的锚定行（§165）：切到该线程并滚动定位＋
    /// 点亮——记录已在本机落锚时优先于枢纽落点
    case approvalAnchor(threadID: UUID, approvalKey: String)
    /// 原对话（§165）：锚会话有本地线程但条目还没物
    /// 化——只切线程、不定位，不许假定位
    case approvalThread(threadID: UUID)
    /// 监测详情页，并继续达具体变化（changeID 为 nil
    /// 时只达监测详情）
    case monitorChange(monitorID: String, changeID: String?)
    /// 枢纽监测段
    case monitorsHome
    /// 动态单帖（服务端账本 ref_id＝动态 unit id）
    case feedPost(id: String)
    /// 动态页（生成失败重试、点子空态等无单帖落点）
    case feedHome
    /// 会话（长任务完成/失败，ref_id＝server session id）
    case session(id: String)
    case none

    public static func resolve(
        _ notification: OverviewNotification
    ) -> NotificationDestination {
        if notification.isDecisionReceipt {
            if let refId = notification.refId, !refId.isEmpty {
                return .approvalDecision(id: refId)
            }
            return .approvalHome
        }
        // 服务端账本动作优先：open_feed 精确到帖，
        // retry_feed 回动态页看失败状态与重试入口。
        switch notification.actionKind {
        case "open_feed":
            if let refId = notification.refId, !refId.isEmpty {
                return .feedPost(id: refId)
            }
            return .feedHome
        case "retry_feed":
            return .feedHome
        case "open_session":
            if let refId = notification.refId, !refId.isEmpty {
                return .session(id: refId)
            }
            return .none
        default:
            break
        }
        switch notification.kind {
        case "feed_success", "idea_success":
            if let refId = notification.refId, !refId.isEmpty {
                return .feedPost(id: refId)
            }
            return .feedHome
        case "feed_failure", "idea_failure":
            return .feedHome
        case "task_completed", "run_completed", "run_failed":
            if let refId = notification.refId, !refId.isEmpty {
                return .session(id: refId)
            }
            return .none
        case "approval_pending":
            return .approvalHome
        default:
            break
        }
        if notification.isMonitorChange {
            if let refId = notification.refId, !refId.isEmpty {
                return .monitorChange(
                    monitorID: refId,
                    changeID: notification.changeId
                )
            }
            return .monitorsHome
        }
        return .none
    }

    /// 是否有落点（行面据此决定带不带去向箭头）
    public var hasDestination: Bool {
        self != .none
    }
}
