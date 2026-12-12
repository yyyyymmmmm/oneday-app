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
    /// 受理证据帧（2026-12-12 362 复查）：run/
    /// message 已起或 reasoning 已到＝服务端已
    /// 受理在跑，即清「发送中」，不等首字——旧
    /// 口径解析为 .ignored 丢弃，模型思考多久
    /// 发送中挂多久。reasoning 为真时调用方另
    /// 置思考起点。
    case accepted(reasoning: Bool)
    case delta(String)
    case commentary(String)
    case toolProgress(name: String)
    case completed(content: String, replayed: Bool)
    case failed(message: String)
    /// run 已执行并终局失败（与受理前/传输未知分家：
    /// 只有本形态许落失败面，见 APIFirstTurnReconcile）
    case runFailed(message: String)
    case done
    case ignored

    /// 终局帧即收流（2026-12-12 363 忙碌卡死）：
    /// completed/runFailed/failed/done 到达即本轮
    /// 命运已定，消费方必须当场结束流消费——旧口
    /// 径只记终文、继续等 HTTP EOF，代理/半开连接
    /// 不送 EOF 时单泵被上一轮占死，后续消息永不
    /// 投递、停止键永不收。EOF 只作无终局帧时的
    /// 兜底，不再是收口前提。
    public var endsStream: Bool {
        switch self {
        case .completed, .runFailed, .failed, .done:
            return true
        case .accepted, .delta, .commentary,
             .toolProgress, .ignored:
            return false
        }
    }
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
        case "run.started", "message.started",
             "assistant.started":
            return .accepted(reasoning: false)
        case "assistant.reasoning", "reasoning.delta",
             "reasoning.available", "thinking.delta":
            return .accepted(reasoning: true)
        case "assistant.delta":
            let delta = payload["delta"] as? String ?? ""
            return delta.isEmpty ? .ignored : .delta(delta)
        case "assistant.commentary":
            let text = payload["text"] as? String ?? ""
            return text.isEmpty ? .ignored : .commentary(text)
        case "tool.started", "tool.completed", "tool.failed",
             "tool.progress":
            let name = payload["tool_name"] as? String ?? ""
            return name.isEmpty ? .accepted(reasoning: false) : .toolProgress(name: name)
        case "assistant.completed":
            return .completed(
                content: payload["content"] as? String ?? "",
                replayed: payload["replayed"] as? Bool ?? false)
        case "run.failed", "run.cancelled":
            let message = payload["error"] as? String
                ?? payload["message"] as? String
                ?? "服务端这一轮没能完成"
            return .runFailed(message: message)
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
        case "done", "run.completed":
            // run.completed 与 done 同为终局收流帧：
            // 旧口径未解析 run.completed（落 ignored），
            // 只发 run.completed 不发 done 的上游形态
            // 会让消费方等 EOF 等到天荒地老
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

/// 改绑后呈现/回补判定（2026-12-12 紧急排查）：
/// 354 改绑成功、服务端回复落库，先生仍报不行——
/// 病根在呈现侧三处口径：①回补置位拿服务端条数
/// 与本地条目数比大小，本地含 local-* 时代工具/
/// 待发条目，本地 ≥ 服务端时永不回补原主线历史；
/// ②线程绑定对齐以主线线程在 @Query 最近 200 条
/// 内为条件，账本已改、线程仍旧时发送走账本 id
/// （服务端落库）、尾对账/回补读线程旧 id（回复
/// 不呈现），且改绑只跑一轮、错过永不自愈；③尾
/// 对账水位取全线程最大行号，混排（local-* 时代
/// 大行号＋原主线旧行）时旧行被水位挡在尾页外。
/// 本判定单点收口：改绑/对齐即无条件欠一轮全量
/// 回补（分页拉尽、指纹幂等），尾对账在回补未齐
/// 时不带水位拉最新页。
public enum MainlineRebindPresentation {
    /// 改绑/认领后是否欠历史回补：服务端有历史即
    /// 欠，与本地条目数无关（两边口径不同、不可比）
    public static func historyBackfillOwed(
        serverMessageCount: Int
    ) -> Bool {
        serverMessageCount > 0
    }

    /// 线程绑定是否须向账本钦定 id 对齐：账本 id
    /// 已知且与线程绑定不等即对齐（无条件、不看
    /// 线程是否在最近名单内——取线程走按 id 直查）
    public static func bindingAlignmentOwed(
        ledgerSessionID: String?,
        threadSessionID: String?
    ) -> Bool {
        guard let ledgerSessionID, !ledgerSessionID.isEmpty
        else { return false }
        return threadSessionID != ledgerSessionID
    }

    /// 本会话历史是否还没被一轮全量回补验证过：
    /// 已验证标记与现任会话不等即欠一轮——覆盖
    /// 354 已改绑但回补被条数门挡掉的存量（账本
    /// 与线程都已对齐、只剩历史没补，靠此自愈；
    /// 验证过后不再每启全拉）
    public static func historyVerificationOwed(
        verifiedSessionID: String?,
        currentSessionID: String?
    ) -> Bool {
        guard let currentSessionID, !currentSessionID.isEmpty
        else { return false }
        return verifiedSessionID != currentSessionID
    }

    /// 尾对账 after_row_id 水位：待修复（未钉桩/
    /// 待核验）或历史回补未齐时不带水位拉最新页
    /// ——混排线程的最大行号可能来自另一会话时代，
    /// 带水位会把原主线行与新回复挡在尾页外；回补
    /// 拉齐后水位才恢复增量语义
    public static func tailAfterRowID(
        pinnedRowIDs: [Int],
        hasPendingRepair: Bool,
        historyUnsynced: Bool
    ) -> Int? {
        if hasPendingRepair || historyUnsynced { return nil }
        return pinnedRowIDs.max()
    }
}

/// 首轮对账判定（2026-12-12 双份发送治本）：首轮
/// 与 canonical 是两条受理命名空间——首轮已在服务
/// 端跑/跑完时，本端流断/终文未达不等于失败；旧
/// 口径直接判 businessRejected 落失败面，用户重发
/// 或泵重投走 canonical（binding 已补）再跑一整轮，
/// 呈现即「回复成功＋服务器拒绝」双份（NAS 实证：
/// 06:05 首轮完成、06:06 同文第二轮落库）。定版：
/// 终文未达恒同 submission_id 回插件对账（完成回
/// 放终文、在跑 409 等待），对账耗尽只停泊待续、
/// 永不判业务拒绝；只有服务端明确终局（run.failed
/// 已执行失败、受理前明确拒绝）才落失败面。
public enum APIFirstTurnDisposition: Equatable, Sendable {
    case settled
    case retrySameKey
    case parkUnknown
    case terminalFailure
}

public enum APIFirstTurnReconcile {
    /// 未知态同键对账上限（每次间隔由 App 层定，
    /// 409 在跑等待不计入本上限）
    public static let maxUnknownRetries = 12

    public static func disposition(
        hasFinalContent: Bool,
        explicitRunFailure: Bool,
        preClaimRefusal: Bool,
        unknownAttempts: Int
    ) -> APIFirstTurnDisposition {
        if hasFinalContent { return .settled }
        if explicitRunFailure || preClaimRefusal {
            return .terminalFailure
        }
        return unknownAttempts >= maxUnknownRetries
            ? .parkUnknown : .retrySameKey
    }
}

/// 存量双份清理判定（2026-12-12）：同一线程内一条
/// 失败用户条目与一条已送达用户条目同文、且送达
/// 条目不早于失败条目——失败份是双投残留，删失败
/// 份留送达份；无送达同文者不动（真失败保留重发
/// 入口）。判重加围栏（先生亲审②）：附件指纹不同
/// 不判双份（同文不同附件是两条真消息）；两边都
/// 有提交 ID 且不同亦不判（已证两次提交）。纯判
/// 定，删除落账在 App 层。
public enum DuplicateSendCleanup {
    public struct Entry: Equatable, Sendable {
        public let id: String
        public let content: String
        public let isFailed: Bool
        public let isDelivered: Bool
        public let createdAt: Double
        public let submissionID: String?
        public let attachmentFingerprint: String
        public init(
            id: String, content: String, isFailed: Bool,
            isDelivered: Bool, createdAt: Double,
            submissionID: String? = nil,
            attachmentFingerprint: String = ""
        ) {
            self.id = id
            self.content = content
            self.isFailed = isFailed
            self.isDelivered = isDelivered
            self.createdAt = createdAt
            self.submissionID = submissionID
            self.attachmentFingerprint = attachmentFingerprint
        }
    }

    public static func failedIDsToRemove(
        entries: [Entry]
    ) -> [String] {
        entries.compactMap { entry in
            guard entry.isFailed else { return nil }
            let hasDeliveredTwin = entries.contains { twin in
                guard twin.id != entry.id, twin.isDelivered,
                      twin.content == entry.content,
                      twin.createdAt >= entry.createdAt,
                      twin.attachmentFingerprint
                          == entry.attachmentFingerprint
                else { return false }
                if let mine = entry.submissionID,
                   let theirs = twin.submissionID,
                   mine != theirs {
                    return false
                }
                return true
            }
            return hasDeliveredTwin ? entry.id : nil
        }
    }
}

/// 发件箱记账卫生清理范围（2026-12-12 先生亲审
/// ③）：工单/泵标记是全局账，housekeeping 只许清
/// 本会话条目——他会话条目不在本会话名单里≠已终
/// 局，切聊天不许误标他会话上传停止。纯判定，
/// 落账在 App 层。
public enum OutboxHousekeepingScope {
    /// 工单保留判定：他会话工单恒保留；本会话工单
    /// 只留仍在飞（live）者
    public static func keepsJob(
        entryID: UUID,
        threadEntryIDs: Set<UUID>,
        liveEntryIDs: Set<UUID>
    ) -> Bool {
        !threadEntryIDs.contains(entryID)
            || liveEntryIDs.contains(entryID)
    }

    /// 泵标记待摘集：本会话内已不在飞的标记；
    /// 他会话标记不在此集
    public static func stalePumpMarks(
        threadEntryIDs: Set<UUID>,
        pumpLiveIDs: Set<UUID>
    ) -> Set<UUID> {
        threadEntryIDs.subtracting(pumpLiveIDs)
    }
}
