import Foundation

/// 反馈工单状态同步（2026-12-02 反馈闭环最小版）：
/// 本机留底（FeedbackHistoryStore）是唯一真源，本
/// 文件只负责「拉服务端状态 → 纯函数对账 → 落盘」。
/// 服务端契约（主线定死）：GET <反馈端点>/feedback/
/// status?id=<工单号> → `{id, status, updated_at}`，
/// status ∈ received|fixed|closed；查无此单 404。
/// 404/离线/解码失败一律按「未知」处理：留底状态不
/// 变、页面以 lastStatus 兜底显示（出生值 received
/// ＝已收到），绝不报错、绝不把单标成异常。
///
/// 2026-12-02 幂等补强：同一端点另认
/// ?client_id=<客户端提交 id>（Worker 以提交 id 建
/// 幂等键）——未确认送达的留底先按 client id 做送
/// 达对账换回真工单号，再走上面的状态刷新；提交
/// 当下的判定表在 FeedbackDeliveryReconcile。
enum FeedbackStatusSync {

    /// 一次状态推进（供横幅呈现）：只收推进到
    /// fixed/closed 的变化，received 恒定不报
    struct Change: Equatable, Sendable {
        let ticketID: String
        let newStatus: FeedbackTicketStatus
    }

    struct Outcome: Equatable, Sendable {
        let entries: [FeedbackHistoryEntry]
        let changes: [Change]
    }

    /// 待刷新名单：未关闭（received/fixed）的工单号；
    /// closed 是终态、不再问服务端。未确认送达的条目
    /// ticketID 还是本机占位号、不在此列——它们走
    /// 客户端提交 id 的送达对账（resolveDeliveries）
    static func refreshableIDs(
        from entries: [FeedbackHistoryEntry]
    ) -> [String] {
        entries
            .filter { $0.submissionState == .confirmed && !$0.lastStatus.isClosed }
            .map(\.ticketID)
    }

    /// 待送达对账名单：还没确认送达、且留有客户端
    /// 提交 id 的条目（pending 是提交当下没走完的残
    /// 留、unconfirmed 是对账无果的——都靠 client id
    /// 向服务端问一次「到底收到没有」）
    static func unconfirmedClientIDs(
        from entries: [FeedbackHistoryEntry]
    ) -> [String] {
        entries.compactMap { entry in
            entry.submissionState == .confirmed ? nil : entry.clientSubmissionID
        }
    }

    /// 送达对账（纯函数）：resolutions 是按客户端提交
    /// id 查到的服务端工单（查无/失败的 id 不入字典＝
    /// 保持未确认原状）。命中 → 条目换真工单号、转
    /// confirmed，并把该工单的当前状态回填 fetched，
    /// 交既有 apply 一并推进（状态若已 fixed/closed，
    /// 未读标记与 change 走原口径、不另起一套）
    static func resolveDeliveries(
        entries: [FeedbackHistoryEntry],
        resolutions: [String: FeedbackDeliveryResolution]
    ) -> (entries: [FeedbackHistoryEntry], fetched: [String: FeedbackTicketStatus]) {
        var fetched: [String: FeedbackTicketStatus] = [:]
        let resolved = entries.map { entry -> FeedbackHistoryEntry in
            guard entry.submissionState != .confirmed,
                  let clientID = entry.clientSubmissionID,
                  let resolution = resolutions[clientID]
            else { return entry }
            var next = entry
            next.ticketID = resolution.ticketID
            next.submissionState = .confirmed
            fetched[resolution.ticketID] = resolution.status
            return next
        }
        return (resolved, fetched)
    }

    /// 纯对账：fetched 只含成功拿到的状态（404/失败
    /// 的单不入字典＝保持留底原状）。状态与留底相同
    /// → 条目逐字不变、不产生 change、不置未读标记
    /// （「状态未变不重复落通知」的钉点在此）。
    static func apply(
        entries: [FeedbackHistoryEntry],
        fetched: [String: FeedbackTicketStatus]
    ) -> Outcome {
        var changes: [Change] = []
        let updated = entries.map { entry -> FeedbackHistoryEntry in
            guard !entry.lastStatus.isClosed,
                  let remote = fetched[entry.ticketID],
                  remote != entry.lastStatus
            else { return entry }
            var next = entry
            next.lastStatus = remote
            if remote == .fixed || remote == .closed {
                next.hasUnseenStatusChange = true
                changes.append(
                    Change(ticketID: entry.ticketID, newStatus: remote)
                )
            }
            return next
        }
        return Outcome(entries: updated, changes: changes)
    }

    /// 用户已确认状态变化（点掉横幅）：只清未读标记，
    /// 状态本身保留
    static func acknowledge(
        entries: [FeedbackHistoryEntry]
    ) -> [FeedbackHistoryEntry] {
        entries.map { entry in
            guard entry.hasUnseenStatusChange else { return entry }
            var next = entry
            next.hasUnseenStatusChange = false
            return next
        }
    }
}

/// 按客户端提交 id 查到的服务端工单（送达对账的命
/// 中结果）：真工单号＋其当前状态
struct FeedbackDeliveryResolution: Equatable, Sendable {
    let ticketID: String
    let status: FeedbackTicketStatus
}

/// 提交当下的对账判定（2026-12-02 幂等，纯函数）：
/// 一次提交尝试的结果只有三类——服务端给了回执
/// （2xx，可能带工单号）、明确拒绝（4xx，服务端什
/// 么都没建）、结果未知（超时/断网/5xx，回执可能
/// 在半路丢了、工单可能已经建成）。未知时按客户端
/// 提交 id 查一次：查到已收 → 转正；其余一律落
/// 「未确认送达」保留同 id 重发，绝不报死
enum FeedbackDeliveryReconcile {
    enum Attempt: Equatable, Sendable {
        case responded(ticketID: String?)
        case rejected(reason: String)
        case unknown
    }

    enum Lookup: Equatable, Sendable {
        case found(ticketID: String)
        case notFound
        case failed
    }

    enum Decision: Equatable, Sendable {
        case confirmed(ticketID: String)
        case removeAndFallback(reason: String)
        case unconfirmed
    }

    static func decide(attempt: Attempt, lookup: Lookup) -> Decision {
        switch attempt {
        case .responded(let ticketID):
            if let ticketID, !ticketID.isEmpty {
                return .confirmed(ticketID: ticketID)
            }
            // 2xx 却没给工单号：以按 id 对账的结果为准
            if case .found(let foundID) = lookup {
                return .confirmed(ticketID: foundID)
            }
            return .unconfirmed
        case .rejected(let reason):
            return .removeAndFallback(reason: reason)
        case .unknown:
            if case .found(let foundID) = lookup {
                return .confirmed(ticketID: foundID)
            }
            return .unconfirmed
        }
    }
}

/// 状态端点客户端：只读 GET，无鉴权（工单号本身即
/// 凭据，与提交端点同源同配置）
enum FeedbackStatusClient {
    private struct StatusResponse: Decodable {
        let id: String?
        let status: String?
        let updated_at: String?
    }

    /// 按客户端提交 id 查送达（Worker 契约：GET
    /// feedback/status?client_id=<id> → 同 ?id= 的
    /// {id,status,updated_at} 形）。三态分明：命中、
    /// 404 查无（服务端明确没收到）、其余失败（未知）
    /// ——提交当下的判定要区分「没收到」与「没查成」
    enum ClientLookup: Equatable, Sendable {
        case found(FeedbackDeliveryResolution)
        case notFound
        case failed
    }

    static func fetchByClientID(
        clientSubmissionID: String,
        baseURL: URL,
        session: URLSession = .shared
    ) async -> ClientLookup {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("feedback/status"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientSubmissionID)
        ]
        guard let url = components?.url else { return .failed }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("OneDay-iOS", forHTTPHeaderField: "X-OneDay-Client")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed }
            if http.statusCode == 404 { return .notFound }
            guard http.statusCode == 200,
                  let decoded = try? JSONDecoder().decode(
                      StatusResponse.self, from: data
                  ),
                  let ticketID = decoded.id, !ticketID.isEmpty,
                  let raw = decoded.status,
                  let status = FeedbackTicketStatus(rawValue: raw)
            else { return .failed }
            return .found(
                FeedbackDeliveryResolution(ticketID: ticketID, status: status)
            )
        } catch {
            return .failed
        }
    }

    /// 拉单张工单状态；404 及其它任何失败回 nil
    /// （未知），由 FeedbackStatusSync 兜底
    static func fetchStatus(
        ticketID: String,
        baseURL: URL,
        session: URLSession = .shared
    ) async -> FeedbackTicketStatus? {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("feedback/status"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "id", value: ticketID)
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue("OneDay-iOS", forHTTPHeaderField: "X-OneDay-Client")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  let decoded = try? JSONDecoder().decode(
                      StatusResponse.self, from: data
                  ),
                  let raw = decoded.status
            else { return nil }
            return FeedbackTicketStatus(rawValue: raw)
        } catch {
            return nil
        }
    }
}

/// 编排：读留底 → 逐单拉状态 → 对账 → 有变才落盘。
/// 端点未配置（endpointURL 为 nil）时原样返回、不
/// 发请求
@MainActor
enum FeedbackStatusService {
    static func refresh(
        entries: [FeedbackHistoryEntry]
    ) async -> FeedbackStatusSync.Outcome {
        guard let baseURL = FeedbackEndpointConfig.endpointURL else {
            return FeedbackStatusSync.Outcome(entries: entries, changes: [])
        }
        // 先送达对账：未确认的条目按客户端提交 id 问
        // 服务端「收到没有」——超时那张单就是这样从
        // 「查不到」变回在册的（2026-12-02 幂等）
        var working = entries
        var fetched: [String: FeedbackTicketStatus] = [:]
        let clientIDs = FeedbackStatusSync.unconfirmedClientIDs(from: entries)
        if !clientIDs.isEmpty {
            var resolutions: [String: FeedbackDeliveryResolution] = [:]
            for clientID in clientIDs {
                if case .found(let resolution) =
                    await FeedbackStatusClient.fetchByClientID(
                        clientSubmissionID: clientID, baseURL: baseURL
                    ) {
                    resolutions[clientID] = resolution
                }
            }
            if !resolutions.isEmpty {
                let resolved = FeedbackStatusSync.resolveDeliveries(
                    entries: working, resolutions: resolutions
                )
                working = resolved.entries
                fetched = resolved.fetched
            }
        }
        let ids = FeedbackStatusSync.refreshableIDs(from: working)
        for id in ids where fetched[id] == nil {
            if let status = await FeedbackStatusClient.fetchStatus(
                ticketID: id, baseURL: baseURL
            ) {
                fetched[id] = status
            }
        }
        let outcome = FeedbackStatusSync.apply(
            entries: working, fetched: fetched
        )
        if outcome.entries != entries {
            FeedbackHistoryStore.save(outcome.entries)
        }
        return outcome
    }
}
