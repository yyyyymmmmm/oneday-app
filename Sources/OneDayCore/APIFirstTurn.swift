import Foundation

/// API 边首轮事件（2026-12-12 主线续用治本）：只读存量
/// 会话吃 session_read_only 时，用户本条消息改走已鉴权
/// HTTP API 边同 id 发首轮（App 经插件代理 cookie 鉴权，
/// 网关钥匙只在服务端），服务端先绑 api binding 再
/// admit，之后 canonical 同 id 继续——不新开会话、不截
/// 断上下文。SSE 帧形态为网关 chat/stream 原生事件
/// （run.started / assistant.delta / assistant.completed
/// / run.completed|failed / error / done），本文件只做
/// 纯解析，呈现与账本在 App 层。
public enum APIFirstTurnEvent: Sendable, Equatable {
    case delta(String)
    case commentary(String)
    case toolProgress(name: String)
    case completed(content: String, replayed: Bool)
    case failed(message: String)
    case done
    case ignored
}

public enum APIFirstTurnSSE {
    /// 单帧解析：event 名 + data JSON。未知事件 ignored，
    /// 不冒充终局；error 事件带上游状态与原文摘要。
    public static func parse(
        event: String, data: String
    ) -> APIFirstTurnEvent {
        let payload = (try? JSONSerialization.jsonObject(
            with: Data(data.utf8))) as? [String: Any] ?? [:]
        switch event {
        case "assistant.delta":
            let delta = payload["delta"] as? String ?? ""
            return delta.isEmpty ? .ignored : .delta(delta)
        case "assistant.commentary":
            let text = payload["text"] as? String ?? ""
            return text.isEmpty ? .ignored : .commentary(text)
        case "tool.started", "tool.completed", "tool.failed",
             "tool.progress":
            let name = payload["tool_name"] as? String ?? ""
            return name.isEmpty ? .ignored : .toolProgress(name: name)
        case "assistant.completed":
            return .completed(
                content: payload["content"] as? String ?? "",
                replayed: payload["replayed"] as? Bool ?? false)
        case "run.failed", "run.cancelled":
            let message = payload["error"] as? String
                ?? payload["message"] as? String
                ?? "服务端这一轮没能完成"
            return .failed(message: message)
        case "error":
            if let message = payload["message"] as? String,
               !message.isEmpty {
                return .failed(message: message)
            }
            let upstream = payload["upstream"] as? String ?? ""
            let status = payload["status"] as? Int
            let detail = upstream.isEmpty
                ? "API 边首轮失败" : upstream
            return .failed(message: status.map {
                "API 边首轮失败（HTTP \($0)）：\(detail)"
            } ?? detail)
        case "done":
            return .done
        default:
            return .ignored
        }
    }
}

/// 主线误切存量改绑判定（2026-12-12）：345 把主线误切
/// local-* canonical 新会话，原 oneday-main-*（有历史、
/// 本可续写）还躺在服务端。启动/登录对账：现任绑定是
/// local-* 且服务端恰有一条 oneday-main-* 有历史者，
/// 改绑回原主线；多候选不乱绑（明说待裁）；零候选不
/// 动现任。纯判定，落账在 App 层同拍完成。
public enum MainlineRebindDirective: Sendable, Equatable {
    case notMisrouted
    case noCandidate
    case rebind(sessionID: String, messageCount: Int)
    case ambiguous(candidateCount: Int)

    public static func directive(
        currentSessionID: String?,
        candidates: [(id: String, messageCount: Int?)],
        excludedIDs: Set<String> = []
    ) -> MainlineRebindDirective {
        guard let currentSessionID,
              currentSessionID.hasPrefix("local-")
        else { return .notMisrouted }
        let pool = candidates.filter {
            $0.id.hasPrefix("oneday-main-")
                && $0.id != currentSessionID
                && !excludedIDs.contains($0.id)
                && ($0.messageCount ?? 0) > 0
        }
        switch pool.count {
        case 0: return .noCandidate
        case 1:
            return .rebind(
                sessionID: pool[0].id,
                messageCount: pool[0].messageCount ?? 0)
        default:
            return .ambiguous(candidateCount: pool.count)
        }
    }
}
