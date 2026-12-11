import Foundation
import OneDayCore

/// 动态/点子原生客户端（治本一期第 7 条）：只走
/// 服务端原生面（/api/plugins/oneday/feed/*、/api/plugins/oneday/ideas*），工作区
/// 文件回落路整删——服务端未开通时如实报
/// bridgeMissing，不拿旧文件冒充现值。探活以
/// /api/plugins/oneday/feed/status 为准（404=插件未装，隐藏入口不崩）并按服务器缓存。目标只认
/// kanban 板（GoalsStore），不在本客户端范围内。
/// 鉴权：纯 cookie（与 ws-ticket 同口径）。不带
/// Authorization: Bearer——服务端见 bearer 只验
/// bearer 不回落 cookie，钥匙串旧 AT / 网关 apiKey
/// 冒充 bearer 会让刚登录的新鲜 cookie 也被判
/// invalid_or_expired_session（2026-12-12 实锤）。
final class NativeFeedIdeasClient: OneDayBridgeClientProtocol, @unchecked Sendable {
    private let hermes: HermesClient
    private let lock = NSLock()
    private enum ContentAPI { case feed, structuredIdeas }
    private var capabilityCache: [String: (api: ContentAPI, checked: Date)] = [:]

    init(hermes: HermesClient = HermesClient()) {
        self.hermes = hermes
    }

    private func contentAPI(config: ServerConfig) async throws -> ContentAPI {
        let key = config.canonicalAddress
        if let cached = lock.withLock({ capabilityCache[key] }), Date().timeIntervalSince(cached.checked) < 30 {
            return cached.api
        }
        let api: ContentAPI
        do {
            let status: NativeFeedStatus = try await hermes.getJSON(
                config: config, path: "/api/plugins/oneday/feed/status",
                endpoint: L10n.string("动态状态")
            )
            api = status.manualIdeaCapture ? .structuredIdeas : .feed
        } catch let error as HermesError where Self.isRouteMissing(error) {
            // 未开通不缓存：插件装上后下一次读即恢复。
            // 404/405 认两种形态（裸 unexpectedStatus 与
            // 带 code 的 serverError），只认一种会把带码
            // 404 落成失败态、入口误关（sweep-b 2.2）。
            throw OneDayBridgeError.bridgeMissing
        } catch {
            throw mapError(error)
        }
        lock.withLock { capabilityCache[key] = (api, Date()) }
        return api
    }

    /// 路由不存在判定：404/405 两种错误形态都认
    private static func isRouteMissing(_ error: HermesError) -> Bool {
        switch error {
        case .unexpectedStatus(_, let status),
             .serverError(_, let status, _):
            return status == 404 || status == 405
        default:
            return false
        }
    }

    private func mapError(_ error: Error) -> OneDayBridgeError {
        if let bridge = error as? OneDayBridgeError { return bridge }
        if let hermesError = error as? HermesError {
            switch hermesError {
            case .apiKeyRejected, .sessionExpired:
                return .unauthorized
            default:
                // 裸/带码 401 同样是登录失效，不许落
                // .failed 泛文案吞因（实测 401 体为
                // {error:unauthenticated,detail:Unauthorized}）
                if hermesError.isHTTPUnauthorized {
                    return .unauthorized
                }
                return .failed(hermesError.userMessage)
            }
        }
        return .failed(error.localizedDescription)
    }

    private func native<T>(
        _ config: ServerConfig,
        _ body: () async throws -> T
    ) async throws -> T {
        _ = try await contentAPI(config: config)
        do {
            return try await body()
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - 动态

    func feedPosts(config: ServerConfig) async throws -> [BridgeFeedPost] {
        try await native(config) {
            let response: NativeFeedUnitsResponse = try await hermes.getJSON(
                config: config, path: "/api/plugins/oneday/feed/units",
                endpoint: L10n.string("动态列表"),
                query: [URLQueryItem(name: "limit", value: "50")],
            )
            return response.units.map(\.bridgePost)
        }
    }

    func feedGeneration(
        config: ServerConfig
    ) async throws -> BridgeFeedGeneration {
        try await native(config) {
            let status: NativeFeedStatus = try await hermes.getJSON(
                config: config, path: "/api/plugins/oneday/feed/status",
                endpoint: L10n.string("动态状态")
            )
            return status.bridgeFeedGeneration
        }
    }

    func feedBrief(config: ServerConfig) async throws -> BridgeBriefDoc {
        try await native(config) {
            let brief: NativeFeedBrief = try await hermes.getJSON(
                config: config, path: "/api/plugins/oneday/feed/brief",
                endpoint: L10n.string("动态提示词")
            )
            return brief.bridgeDoc()
        }
    }

    /// regenerate 只在插件里记账（queued_cron），不触发
    /// 生成——真生成是官方 cron 任务 oneday-feed-daily。
    /// 记账后必须走官方 trigger 口立即跑，否则点了生成
    /// 要等次日定时、界面看似没反应（2026-12-12 实锤）。
    private func triggerFeedGeneration(config: ServerConfig) async throws {
        let jobs = try await hermes.cronJobs(config: config)
        guard let job = jobs.first(where: { $0.name == "oneday-feed-daily" }) else {
            throw OneDayBridgeError.failed(
                L10n.string("服务器未开通动态生成任务。")
            )
        }
        try await hermes.triggerCronJob(config: config, id: job.id)
    }

    func generateFeed(config: ServerConfig) async throws {
        try await native(config) {
            try await hermes.sendJSON(
                config: config, path: "/api/plugins/oneday/feed/regenerate",
                method: "POST", endpoint: L10n.string("生成动态"),
            )
            try await triggerFeedGeneration(config: config)
        }
    }

    func saveFeedText(
        config: ServerConfig, text: String
    ) async throws -> BridgeBriefDoc {
        try await native(config) {
            let receipt: NativeFeedBriefSaveResponse =
                try await hermes.sendJSONDecoding(
                    config: config, path: "/api/plugins/oneday/feed/brief",
                    method: "PUT", endpoint: L10n.string("保存动态提示词"),
                    body: ["text": .string(text)]
                )
            return receipt.brief?.bridgeDoc()
                ?? BridgeBriefDoc(brief: text, interest: text, text: text)
        }
    }

    func markFeedPostRead(
        config: ServerConfig, id: String
    ) async throws -> BridgeFeedPost {
        guard let unitID = NativeFeedIdeasID.feedID(id) else {
            throw OneDayBridgeError.recordGone
        }
        return try await native(config) {
            try await hermes.sendJSON(
                config: config, path: "/api/plugins/oneday/feed/units/\(unitID)/seen",
                method: "POST", endpoint: L10n.string("动态已读"),
            )
            return try await fetchUnit(config: config, unitID: unitID)
        }
    }

    func setFeedPostLiked(
        config: ServerConfig, id: String, liked: Bool
    ) async throws -> BridgeFeedPost {
        guard let unitID = NativeFeedIdeasID.feedID(id) else {
            throw OneDayBridgeError.recordGone
        }
        return try await native(config) {
            try await hermes.sendJSON(
                config: config, path: "/api/plugins/oneday/feed/units/\(unitID)/love",
                method: "POST", endpoint: L10n.string("动态喜欢"),
                body: ["loved": .bool(liked)]
            )
            return try await fetchUnit(config: config, unitID: unitID)
        }
    }

    private func fetchUnit(
        config: ServerConfig, unitID: Int
    ) async throws -> BridgeFeedPost {
        let unit: NativeFeedUnit = try await hermes.getJSON(
            config: config, path: "/api/plugins/oneday/feed/units/\(unitID)",
            endpoint: L10n.string("动态详情")
        )
        return unit.bridgePost
    }

    func discussFeedPost(
        config: ServerConfig, id: String
    ) async throws -> NativeDispatchReceipt? {
        guard let unitID = NativeFeedIdeasID.feedID(id) else { return nil }
        _ = try await contentAPI(config: config)
        do {
            let receipt: NativeDispatchReceipt =
                try await hermes.sendJSONDecoding(
                    config: config,
                    path: "/api/plugins/oneday/feed/units/\(unitID)/discuss",
                    method: "POST", endpoint: L10n.string("讨论动态"),
                    body: [:]
                )
            return receipt
        } catch {
            throw mapError(error)
        }
    }

    func deleteFeedPost(config: ServerConfig, id: String) async throws {
        guard let unitID = NativeFeedIdeasID.feedID(id) else {
            throw OneDayBridgeError.failed(
                L10n.string("这台服务器还不支持删除动态。")
            )
        }
        _ = try await contentAPI(config: config)
        do {
            try await hermes.sendJSON(
                config: config, path: "/api/plugins/oneday/feed/units/\(unitID)",
                method: "DELETE", endpoint: L10n.string("删除动态"),
            )
        } catch {
            throw mapError(error)
        }
    }

    func feedPostWhy(
        config: ServerConfig, post: BridgeFeedPost
    ) async throws -> BridgeFeedPost? {
        guard let unitID = NativeFeedIdeasID.feedID(post.id) else { return nil }
        _ = try await contentAPI(config: config)
        do {
            let why: NativeFeedWhyResponse = try await hermes.getJSON(
                config: config, path: "/api/plugins/oneday/feed/units/\(unitID)/why",
                endpoint: L10n.string("动态理由")
            )
            return post.withWhy(
                why.why, links: why.sources.compactMap(\.bridgeLink)
            )
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - 点子

    func ideas(config: ServerConfig) async throws -> [BridgeIdea] {
        let api = try await contentAPI(config: config)
        do {
            let records = try await fetchIdeas(
                config: config,
                includeArchive: api == .structuredIdeas
            )
            return records.map(\.bridgeIdea)
        } catch {
            throw mapError(error)
        }
    }

    private func fetchIdeas(config: ServerConfig, includeArchive: Bool) async throws -> [NativeIdea] {
        let response: NativeIdeasResponse = try await hermes.getJSON(
            config: config, path: "/api/plugins/oneday/ideas", endpoint: L10n.string("点子列表"),
            query: [URLQueryItem(name: "include_done", value: "true"),
                    URLQueryItem(name: "include_archive", value: includeArchive ? "true" : "false")],
        )
        return response.ideas
    }

    private func ideaID(_ id: String, api: ContentAPI, config: ServerConfig) async throws -> Int? {
        if let number = NativeFeedIdeasID.ideaID(id) { return number }
        guard api == .structuredIdeas else { return nil }
        // Existing sheets/cache entries may still hold a pre-migration workspace ID.
        let records = try await fetchIdeas(config: config, includeArchive: true)
        guard let record = records.first(where: { $0.legacyID == id }) else { throw OneDayBridgeError.recordGone }
        return record.id
    }

    func generateIdeas(config: ServerConfig) async throws {
        try await native(config) {
            try await hermes.sendJSON(
                config: config, path: "/api/plugins/oneday/feed/regenerate",
                method: "POST", endpoint: L10n.string("生成点子"),
            )
            try await triggerFeedGeneration(config: config)
        }
    }

    func createIdea(
        config: ServerConfig, request body: BridgeIdeaCreateRequest
    ) async throws -> BridgeIdea {
        guard try await contentAPI(config: config) == .structuredIdeas else {
            throw OneDayBridgeError.failed(
                L10n.string("请更新服务器后新建点子。")
            )
        }
        var fields: [String: JSONValue] = [
            "request_id": .string((body.requestID ?? UUID()).uuidString),
            "title": .string(body.title), "body": .string(body.detail ?? "")
        ]
        if let category = body.category { fields["category"] = .string(category) }
        if let goal = body.goalId { fields["goal_id"] = .string(goal) }
        do {
            let record: NativeIdea = try await hermes.sendJSONDecoding(
                config: config, path: "/api/plugins/oneday/ideas", method: "POST", endpoint: L10n.string("新建点子"),
                body: fields
            )
            return record.bridgeIdea
        } catch { throw mapError(error) }
    }

    func deleteIdea(config: ServerConfig, id: String) async throws {
        let api = try await contentAPI(config: config)
        do {
            guard let number = try await ideaID(id, api: api, config: config) else {
                throw OneDayBridgeError.recordGone
            }
            guard api == .structuredIdeas else {
                throw OneDayBridgeError.failed(L10n.string("请更新服务器后删除这条点子。"))
            }
            try await hermes.sendJSON(config: config, path: "/api/plugins/oneday/ideas/\(number)",
                                      method: "DELETE", endpoint: L10n.string("删除点子"))
        } catch { throw mapError(error) }
    }

    func patchIdea(
        config: ServerConfig, id: String, request body: BridgeIdeaPatchRequest
    ) async throws -> BridgeIdea {
        let api = try await contentAPI(config: config)
        do {
            guard let number = try await ideaID(id, api: api, config: config) else {
                throw OneDayBridgeError.recordGone
            }
            if api != .structuredIdeas {
                guard api == .feed, body.status == .dismissed, body.taskId == nil, body.resultGoalID == nil else {
                    throw OneDayBridgeError.failed(L10n.string("请更新服务器后修改这条点子。"))
                }
                try await hermes.sendJSON(config: config, path: "/api/plugins/oneday/ideas/\(number)/dismiss",
                                          method: "POST", endpoint: L10n.string("忽略点子"))
                let records = try await fetchIdeas(config: config, includeArchive: false)
                guard let record = records.first(where: { $0.id == number }) else { throw OneDayBridgeError.recordGone }
                return record.bridgeIdea
            }
            var fields: [String: JSONValue] = [:]
            if let status = body.status {
                switch status {
                case .adopted: fields["status"] = .string("built")
                case .pending: fields["status"] = .string("active")
                default: fields["status"] = .string(status.rawValue)
                }
            }
            if let task = body.taskId { fields["task_id"] = .string(task) }
            if let goal = body.resultGoalID { fields["result_goal_id"] = .string(goal) }
            if let board = body.resultBoard { fields["result_board"] = .string(board) }
            if let reason = body.dismissReason { fields["dismiss_reason"] = .string(reason) }
            let result: NativeIdea = try await hermes.sendJSONDecoding(
                config: config, path: "/api/plugins/oneday/ideas/\(number)", method: "PATCH",
                endpoint: L10n.string("更新点子"), body: fields
            )
            return result.bridgeIdea
        } catch { throw mapError(error) }
    }

    func generationInfo(
        config: ServerConfig
    ) async throws -> BridgeGenerationInfo {
        try await native(config) {
            let status: NativeFeedStatus = try await hermes.getJSON(
                config: config, path: "/api/plugins/oneday/feed/status",
                endpoint: L10n.string("动态状态")
            )
            return status.generationInfo
        }
    }

    func runIdea(
        config: ServerConfig, id: String
    ) async throws -> NativeDispatchReceipt? {
        let api = try await contentAPI(config: config)
        do {
            guard let ideaID = try await ideaID(id, api: api, config: config) else { return nil }
            let receipt: NativeDispatchReceipt =
                try await hermes.sendJSONDecoding(
                    config: config, path: "/api/plugins/oneday/ideas/\(ideaID)/run",
                    method: "POST", endpoint: L10n.string("运行点子"),
                    body: [:]
                )
            return receipt
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - 交付

    func delivery(
        config: ServerConfig, id: String
    ) async throws -> BridgeDelivery {
        throw OneDayBridgeError.recordGone
    }
}
