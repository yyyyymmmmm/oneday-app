import Foundation
import OneDayCore

/// 动态/点子原生客户端（治本一期第 7 条）：只走
/// 服务端原生面（/api/plugins/oneday/feed/*、/api/plugins/oneday/ideas*），工作区
/// 文件回落路整删——服务端未开通时如实报
/// bridgeMissing，不拿旧文件冒充现值。探活以
/// /api/plugins/oneday/feed/status 为准（404=插件未装，隐藏入口不崩）并按服务器缓存。目标只认
/// kanban 板（GoalsStore），不在本客户端范围内。
/// 鉴权：密码会话 AT 作 Bearer（新服），无会话时
/// cookie 仍随 URLSession 共享存储同行。
final class NativeFeedIdeasClient: OneDayBridgeClientProtocol, @unchecked Sendable {
    private let hermes: HermesClient
    private let lock = NSLock()
    private enum ContentAPI { case feed, structuredIdeas }
    private var capabilityCache: [String: (api: ContentAPI, checked: Date)] = [:]

    init(hermes: HermesClient = HermesClient()) {
        self.hermes = hermes
    }

    private var bearer: String? {
        if let session = KeychainStore.readPasswordSession(),
           !session.accessToken.isEmpty {
            return session.accessToken
        }
        let key = KeychainStore.read(account: CredentialKey.apiKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (key?.isEmpty == false) ? key : nil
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
                endpoint: L10n.string("动态状态"), bearer: bearer
            )
            api = status.manualIdeaCapture ? .structuredIdeas : .feed
        } catch HermesError.unexpectedStatus(_, let code) where code == 404 || code == 405 {
            // 未开通不缓存：插件装上后下一次读即恢复。
            throw OneDayBridgeError.bridgeMissing
        } catch {
            throw mapError(error)
        }
        lock.withLock { capabilityCache[key] = (api, Date()) }
        return api
    }

    private func mapError(_ error: Error) -> OneDayBridgeError {
        if let bridge = error as? OneDayBridgeError { return bridge }
        if let hermesError = error as? HermesError {
            switch hermesError {
            case .apiKeyRejected, .sessionExpired:
                return .unauthorized
            default:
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
                bearer: bearer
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
                endpoint: L10n.string("动态状态"), bearer: bearer
            )
            return status.bridgeFeedGeneration
        }
    }

    func feedBrief(config: ServerConfig) async throws -> BridgeBriefDoc {
        try await native(config) {
            let brief: NativeFeedBrief = try await hermes.getJSON(
                config: config, path: "/api/plugins/oneday/feed/brief",
                endpoint: L10n.string("动态提示词"), bearer: bearer
            )
            return brief.bridgeDoc()
        }
    }

    func generateFeed(config: ServerConfig) async throws {
        try await native(config) {
            try await hermes.sendJSON(
                config: config, path: "/api/plugins/oneday/feed/regenerate",
                method: "POST", endpoint: L10n.string("生成动态"),
                bearer: bearer
            )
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
                    body: ["text": .string(text)], bearer: bearer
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
                bearer: bearer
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
                body: ["loved": .bool(liked)], bearer: bearer
            )
            return try await fetchUnit(config: config, unitID: unitID)
        }
    }

    private func fetchUnit(
        config: ServerConfig, unitID: Int
    ) async throws -> BridgeFeedPost {
        let unit: NativeFeedUnit = try await hermes.getJSON(
            config: config, path: "/api/plugins/oneday/feed/units/\(unitID)",
            endpoint: L10n.string("动态详情"), bearer: bearer
        )
        return unit.bridgePost
    }

    func sendFeedDiscussSignal(
        config: ServerConfig, id: String, note: String?
    ) async throws {
        // 原生面由 discuss/love 端点记账；旧口味文件
        // 账随工作区回落路一并退役，本口无操作。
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
                    body: [:], bearer: bearer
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
                bearer: bearer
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
                endpoint: L10n.string("动态理由"), bearer: bearer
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
            bearer: bearer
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
                bearer: bearer
            )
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
                body: fields, bearer: bearer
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
                                      method: "DELETE", endpoint: L10n.string("删除点子"), bearer: bearer)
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
                                          method: "POST", endpoint: L10n.string("忽略点子"), bearer: bearer)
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
                endpoint: L10n.string("更新点子"), body: fields, bearer: bearer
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
                endpoint: L10n.string("动态状态"), bearer: bearer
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
                    body: [:], bearer: bearer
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
