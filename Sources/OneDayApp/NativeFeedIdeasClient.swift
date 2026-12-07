import Foundation
import OneDayCore

/// 动态/点子 composite client：新本体（原生
/// /api/feed/*、/api/ideas*）优先，旧工作区回落
/// NativeWorkspaceBridgeClient。探活以 /api/feed/status
/// 为准并按服务器缓存；目标/交付恒走工作区适配层。
/// 鉴权：密码会话 AT 作 Bearer（新服），无会话时
/// cookie 仍随 URLSession 共享存储同行。
final class NativeFeedIdeasClient: OneDayBridgeClientProtocol, @unchecked Sendable {
    private let hermes: HermesClient
    private let workspace: NativeWorkspaceBridgeClient
    private let lock = NSLock()
    private enum ContentAPI { case workspace, feed, structuredIdeas }
    private var capabilityCache: [String: (api: ContentAPI, checked: Date)] = [:]

    init(
        hermes: HermesClient = HermesClient(),
        workspace: NativeWorkspaceBridgeClient = NativeWorkspaceBridgeClient()
    ) {
        self.hermes = hermes
        self.workspace = workspace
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
                config: config, path: "/api/feed/status",
                endpoint: L10n.string("动态状态"), bearer: bearer
            )
            api = status.manualIdeaCapture ? .structuredIdeas : .feed
        } catch HermesError.unexpectedStatus(_, let code) where code == 404 || code == 405 {
            api = .workspace
        } catch {
            throw mapError(error)
        }
        lock.withLock { capabilityCache[key] = (api, Date()) }
        return api
    }

    private func isNative(config: ServerConfig) async throws -> Bool {
        try await contentAPI(config: config) != .workspace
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
        _ body: () async throws -> T,
        fallback: () async throws -> T
    ) async throws -> T {
        guard try await isNative(config: config) else {
            return try await fallback()
        }
        do {
            return try await body()
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - 动态

    func feedPosts(config: ServerConfig) async throws -> [BridgeFeedPost] {
        try await native(config, {
            let response: NativeFeedUnitsResponse = try await hermes.getJSON(
                config: config, path: "/api/feed/units",
                endpoint: L10n.string("动态列表"),
                query: [URLQueryItem(name: "limit", value: "50")],
                bearer: bearer
            )
            let nativePosts = response.units.map(\.bridgePost)
            let archivedPosts = (try? await workspace.feedPosts(config: config)) ?? []
            let nativeTitles = Set(nativePosts.map { $0.title.lowercased() })
            return nativePosts + archivedPosts.filter { !nativeTitles.contains($0.title.lowercased()) }
        }, fallback: { try await workspace.feedPosts(config: config) })
    }

    func feedGeneration(
        config: ServerConfig
    ) async throws -> BridgeFeedGeneration {
        try await native(config, {
            let status: NativeFeedStatus = try await hermes.getJSON(
                config: config, path: "/api/feed/status",
                endpoint: L10n.string("动态状态"), bearer: bearer
            )
            return status.bridgeFeedGeneration
        }, fallback: { try await workspace.feedGeneration(config: config) })
    }

    func feedBrief(config: ServerConfig) async throws -> BridgeBriefDoc {
        try await native(config, {
            let brief: NativeFeedBrief = try await hermes.getJSON(
                config: config, path: "/api/feed/brief",
                endpoint: L10n.string("动态提示词"), bearer: bearer
            )
            return brief.bridgeDoc()
        }, fallback: { try await workspace.feedBrief(config: config) })
    }

    func generateFeed(config: ServerConfig) async throws {
        try await native(config, {
            try await hermes.sendJSON(
                config: config, path: "/api/feed/regenerate",
                method: "POST", endpoint: L10n.string("生成动态"),
                bearer: bearer
            )
        }, fallback: { try await workspace.generateFeed(config: config) })
    }

    func saveFeedText(
        config: ServerConfig, text: String
    ) async throws -> BridgeBriefDoc {
        try await native(config, {
            let receipt: NativeFeedBriefSaveResponse =
                try await hermes.sendJSONDecoding(
                    config: config, path: "/api/feed/brief",
                    method: "PUT", endpoint: L10n.string("保存动态提示词"),
                    body: ["text": .string(text)], bearer: bearer
                )
            return receipt.brief?.bridgeDoc()
                ?? BridgeBriefDoc(brief: text, interest: text, text: text)
        }, fallback: {
            throw OneDayBridgeError.failed(L10n.string("未能确认服务器支持自动更新话题。请检查连接及服务器版本后重试。"))
        })
    }

    func markFeedPostRead(
        config: ServerConfig, id: String
    ) async throws -> BridgeFeedPost {
        guard let unitID = NativeFeedIdeasID.feedID(id) else {
            return try await workspace.markFeedPostRead(config: config, id: id)
        }
        return try await native(config, {
            try await hermes.sendJSON(
                config: config, path: "/api/feed/units/\(unitID)/seen",
                method: "POST", endpoint: L10n.string("动态已读"),
                bearer: bearer
            )
            return try await fetchUnit(config: config, unitID: unitID)
        }, fallback: {
            try await workspace.markFeedPostRead(config: config, id: id)
        })
    }

    func setFeedPostLiked(
        config: ServerConfig, id: String, liked: Bool
    ) async throws -> BridgeFeedPost {
        guard let unitID = NativeFeedIdeasID.feedID(id) else {
            return try await workspace.setFeedPostLiked(
                config: config, id: id, liked: liked
            )
        }
        return try await native(config, {
            try await hermes.sendJSON(
                config: config, path: "/api/feed/units/\(unitID)/love",
                method: "POST", endpoint: L10n.string("动态喜欢"),
                body: ["loved": .bool(liked)], bearer: bearer
            )
            return try await fetchUnit(config: config, unitID: unitID)
        }, fallback: {
            try await workspace.setFeedPostLiked(
                config: config, id: id, liked: liked
            )
        })
    }

    private func fetchUnit(
        config: ServerConfig, unitID: Int
    ) async throws -> BridgeFeedPost {
        let unit: NativeFeedUnit = try await hermes.getJSON(
            config: config, path: "/api/feed/units/\(unitID)",
            endpoint: L10n.string("动态详情"), bearer: bearer
        )
        return unit.bridgePost
    }

    func sendFeedDiscussSignal(
        config: ServerConfig, id: String, note: String?
    ) async throws {
        guard try await isNative(config: config) else {
            try await workspace.sendFeedDiscussSignal(
                config: config, id: id, note: note
            )
            return
        }
    }

    func discussFeedPost(
        config: ServerConfig, id: String
    ) async throws -> NativeDispatchReceipt? {
        guard let unitID = NativeFeedIdeasID.feedID(id),
              try await isNative(config: config) else { return nil }
        do {
            let receipt: NativeDispatchReceipt =
                try await hermes.sendJSONDecoding(
                    config: config,
                    path: "/api/feed/units/\(unitID)/discuss",
                    method: "POST", endpoint: L10n.string("讨论动态"),
                    body: [:], bearer: bearer
                )
            return receipt
        } catch {
            throw mapError(error)
        }
    }

    func deleteFeedPost(config: ServerConfig, id: String) async throws {
        guard let unitID = NativeFeedIdeasID.feedID(id),
              try await isNative(config: config) else {
            throw OneDayBridgeError.failed(
                L10n.string("这台服务器还不支持删除动态。")
            )
        }
        do {
            try await hermes.sendJSON(
                config: config, path: "/api/feed/units/\(unitID)",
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
        guard let unitID = NativeFeedIdeasID.feedID(post.id),
              try await isNative(config: config) else { return nil }
        do {
            let why: NativeFeedWhyResponse = try await hermes.getJSON(
                config: config, path: "/api/feed/units/\(unitID)/why",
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
        try await native(config, {
            let includeArchive = try await contentAPI(config: config) == .structuredIdeas
            let records = try await fetchIdeas(config: config, includeArchive: includeArchive)
            if includeArchive { return records.map(\.bridgeIdea) }
            let recordedIdeas = try await workspace.ideas(config: config)
            return records.map(\.bridgeIdea) + recordedIdeas
        }, fallback: { try await workspace.ideas(config: config) })
    }

    private func fetchIdeas(config: ServerConfig, includeArchive: Bool) async throws -> [NativeIdea] {
        let response: NativeIdeasResponse = try await hermes.getJSON(
            config: config, path: "/api/ideas", endpoint: L10n.string("点子列表"),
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
        try await native(config, {
            try await hermes.sendJSON(
                config: config, path: "/api/feed/regenerate",
                method: "POST", endpoint: L10n.string("生成点子"),
                bearer: bearer
            )
        }, fallback: { try await workspace.generateIdeas(config: config) })
    }

    func createIdea(
        config: ServerConfig, request body: BridgeIdeaCreateRequest
    ) async throws -> BridgeIdea {
        guard try await contentAPI(config: config) == .structuredIdeas else {
            return try await workspace.createIdea(config: config, request: body)
        }
        var fields: [String: JSONValue] = [
            "request_id": .string((body.requestID ?? UUID()).uuidString),
            "title": .string(body.title), "body": .string(body.detail ?? "")
        ]
        if let category = body.category { fields["category"] = .string(category) }
        if let goal = body.goalId { fields["goal_id"] = .string(goal) }
        do {
            let record: NativeIdea = try await hermes.sendJSONDecoding(
                config: config, path: "/api/ideas", method: "POST", endpoint: L10n.string("新建点子"),
                body: fields, bearer: bearer
            )
            return record.bridgeIdea
        } catch { throw mapError(error) }
    }

    func deleteIdea(config: ServerConfig, id: String) async throws {
        let api = try await contentAPI(config: config)
        do {
            guard let number = try await ideaID(id, api: api, config: config) else {
                return try await workspace.deleteIdea(config: config, id: id)
            }
            guard api == .structuredIdeas else {
                throw OneDayBridgeError.failed(L10n.string("请更新服务器后删除这条点子。"))
            }
            try await hermes.sendJSON(config: config, path: "/api/ideas/\(number)",
                                      method: "DELETE", endpoint: L10n.string("删除点子"), bearer: bearer)
        } catch { throw mapError(error) }
    }

    func patchIdea(
        config: ServerConfig, id: String, request body: BridgeIdeaPatchRequest
    ) async throws -> BridgeIdea {
        let api = try await contentAPI(config: config)
        do {
            guard let number = try await ideaID(id, api: api, config: config) else {
                return try await workspace.patchIdea(config: config, id: id, request: body)
            }
            if api != .structuredIdeas {
                guard api == .feed, body.status == .dismissed, body.taskId == nil, body.resultGoalID == nil else {
                    throw OneDayBridgeError.failed(L10n.string("请更新服务器后修改这条点子。"))
                }
                try await hermes.sendJSON(config: config, path: "/api/ideas/\(number)/dismiss",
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
                config: config, path: "/api/ideas/\(number)", method: "PATCH",
                endpoint: L10n.string("更新点子"), body: fields, bearer: bearer
            )
            return result.bridgeIdea
        } catch { throw mapError(error) }
    }

    func generationInfo(
        config: ServerConfig
    ) async throws -> BridgeGenerationInfo {
        try await native(config, {
            let status: NativeFeedStatus = try await hermes.getJSON(
                config: config, path: "/api/feed/status",
                endpoint: L10n.string("动态状态"), bearer: bearer
            )
            return status.generationInfo
        }, fallback: { try await workspace.generationInfo(config: config) })
    }

    func runIdea(
        config: ServerConfig, id: String
    ) async throws -> NativeDispatchReceipt? {
        let api = try await contentAPI(config: config)
        do {
            guard api != .workspace, let ideaID = try await ideaID(id, api: api, config: config) else { return nil }
            let receipt: NativeDispatchReceipt =
                try await hermes.sendJSONDecoding(
                    config: config, path: "/api/ideas/\(ideaID)/run",
                    method: "POST", endpoint: L10n.string("运行点子"),
                    body: [:], bearer: bearer
                )
            return receipt
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - 目标/交付（恒工作区适配层）

    func goals(config: ServerConfig) async throws -> [BridgeGoal] {
        try await workspace.goals(config: config)
    }
    func createGoal(
        config: ServerConfig, request body: BridgeGoalCreateRequest
    ) async throws -> BridgeGoal {
        try await workspace.createGoal(config: config, request: body)
    }
    func patchGoal(
        config: ServerConfig, id: String,
        request body: BridgeGoalPatchRequest
    ) async throws -> BridgeGoal {
        try await workspace.patchGoal(config: config, id: id, request: body)
    }
    func deleteGoal(config: ServerConfig, id: String) async throws {
        try await workspace.deleteGoal(config: config, id: id)
    }
    func patchGoalStatus(
        config: ServerConfig, id: String, status: GoalStatus
    ) async throws -> BridgeGoal {
        try await workspace.patchGoalStatus(
            config: config, id: id, status: status
        )
    }
    func goalEntries(
        config: ServerConfig, goalID: String
    ) async throws -> [BridgeGoalEntry] {
        try await workspace.goalEntries(config: config, goalID: goalID)
    }
    func createGoalEntry(
        config: ServerConfig, goalID: String,
        request body: BridgeGoalEntryCreateRequest
    ) async throws -> BridgeGoalEntry {
        try await workspace.createGoalEntry(
            config: config, goalID: goalID, request: body
        )
    }
    func deleteGoalEntry(
        config: ServerConfig, goalID: String, entryID: String
    ) async throws {
        try await workspace.deleteGoalEntry(
            config: config, goalID: goalID, entryID: entryID
        )
    }
    func goalBriefings(
        config: ServerConfig, goalID: String
    ) async throws -> [BridgeBriefing] {
        try await workspace.goalBriefings(config: config, goalID: goalID)
    }
    func markBriefingOpened(
        config: ServerConfig, goalID: String, briefingID: String
    ) async throws -> BridgeBriefing {
        try await workspace.markBriefingOpened(
            config: config, goalID: goalID, briefingID: briefingID
        )
    }
    func goalTasks(
        config: ServerConfig, goalID: String
    ) async throws -> [BridgeGoalTask] {
        try await workspace.goalTasks(config: config, goalID: goalID)
    }
    func ungroupedTasks(
        config: ServerConfig
    ) async throws -> BridgeUngroupedTasksResponse {
        try await workspace.ungroupedTasks(config: config)
    }
    func patchGoalCategory(
        config: ServerConfig, id: String, category: GoalCategory?
    ) async throws -> BridgeGoal {
        try await workspace.patchGoalCategory(
            config: config, id: id, category: category
        )
    }
    func delegateGoalTask(
        config: ServerConfig, goalID: String,
        request body: BridgeGoalDelegateRequest
    ) async throws -> BridgeGoalDelegateResponse {
        try await workspace.delegateGoalTask(
            config: config, goalID: goalID, request: body
        )
    }
    func setTaskGoal(
        config: ServerConfig, taskID: String,
        request body: BridgeTaskGoalWrite
    ) async throws -> BridgeTaskGoalAssignment {
        try await workspace.setTaskGoal(
            config: config, taskID: taskID, request: body
        )
    }
    func delivery(
        config: ServerConfig, id: String
    ) async throws -> BridgeDelivery {
        try await workspace.delivery(config: config, id: id)
    }
}
