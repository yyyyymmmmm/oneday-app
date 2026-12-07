import Foundation
import OneDayCore

/// 动态、点子与目标数据客户端的协议面，供原生 Hermes
/// 适配器及测试替身实现。其余桥面不在本协议范围内。
protocol OneDayBridgeClientProtocol: DeliveryMetadataReading {
    // MARK: - 动态

    func feedPosts(config: ServerConfig) async throws -> [BridgeFeedPost]
    func feedGeneration(
        config: ServerConfig
    ) async throws -> BridgeFeedGeneration
    func feedBrief(config: ServerConfig) async throws -> BridgeBriefDoc
    func generateFeed(config: ServerConfig) async throws
    func saveFeedText(
        config: ServerConfig, text: String
    ) async throws -> BridgeBriefDoc
    func markFeedPostRead(
        config: ServerConfig, id: String
    ) async throws -> BridgeFeedPost
    func setFeedPostLiked(
        config: ServerConfig, id: String, liked: Bool
    ) async throws -> BridgeFeedPost
    /// 讨论信号（C4）：老桥走 POST /feed/{id}/signal；
    /// 纯原生客户端改落工作区口味账 taste/signals.md
    func sendFeedDiscussSignal(
        config: ServerConfig, id: String, note: String?
    ) async throws
    /// 原生动态讨论：服务端建会话派 run；旧工作区回 nil，
    /// 调用方走本地引用线程。
    func discussFeedPost(
        config: ServerConfig, id: String
    ) async throws -> NativeDispatchReceipt?
    func deleteFeedPost(config: ServerConfig, id: String) async throws
    func feedPostWhy(
        config: ServerConfig, post: BridgeFeedPost
    ) async throws -> BridgeFeedPost?

    // MARK: - 点子

    func ideas(config: ServerConfig) async throws -> [BridgeIdea]
    func generateIdeas(config: ServerConfig) async throws
    func createIdea(
        config: ServerConfig, request body: BridgeIdeaCreateRequest
    ) async throws -> BridgeIdea
    func deleteIdea(config: ServerConfig, id: String) async throws
    func patchIdea(
        config: ServerConfig, id: String,
        request body: BridgeIdeaPatchRequest
    ) async throws -> BridgeIdea
    func generationInfo(
        config: ServerConfig
    ) async throws -> BridgeGenerationInfo
    /// 原生点子运行：服务端建会话派 run；旧工作区回 nil。
    func runIdea(
        config: ServerConfig, id: String
    ) async throws -> NativeDispatchReceipt?

    // MARK: - 目标

    func goals(config: ServerConfig) async throws -> [BridgeGoal]
    func createGoal(
        config: ServerConfig, request body: BridgeGoalCreateRequest
    ) async throws -> BridgeGoal
    func patchGoal(
        config: ServerConfig, id: String,
        request body: BridgeGoalPatchRequest
    ) async throws -> BridgeGoal
    func deleteGoal(config: ServerConfig, id: String) async throws
    func patchGoalStatus(
        config: ServerConfig, id: String, status: GoalStatus
    ) async throws -> BridgeGoal
    func goalEntries(
        config: ServerConfig, goalID: String
    ) async throws -> [BridgeGoalEntry]
    func createGoalEntry(
        config: ServerConfig, goalID: String,
        request body: BridgeGoalEntryCreateRequest
    ) async throws -> BridgeGoalEntry
    func deleteGoalEntry(
        config: ServerConfig, goalID: String, entryID: String
    ) async throws
    func goalBriefings(
        config: ServerConfig, goalID: String
    ) async throws -> [BridgeBriefing]
    func markBriefingOpened(
        config: ServerConfig, goalID: String, briefingID: String
    ) async throws -> BridgeBriefing
    func goalTasks(
        config: ServerConfig, goalID: String
    ) async throws -> [BridgeGoalTask]
    func ungroupedTasks(
        config: ServerConfig
    ) async throws -> BridgeUngroupedTasksResponse
    func patchGoalCategory(
        config: ServerConfig, id: String, category: GoalCategory?
    ) async throws -> BridgeGoal
    func delegateGoalTask(
        config: ServerConfig, goalID: String,
        request body: BridgeGoalDelegateRequest
    ) async throws -> BridgeGoalDelegateResponse
    func setTaskGoal(
        config: ServerConfig, taskID: String,
        request body: BridgeTaskGoalWrite
    ) async throws -> BridgeTaskGoalAssignment

    // MARK: - 交付

    func delivery(
        config: ServerConfig, id: String
    ) async throws -> BridgeDelivery
}

/// 默认实现：未接讨论信号的客户端（如测试假客户端）静默不记，
/// 真客户端各自覆写（老桥走接口、原生桥落口味账）
extension OneDayBridgeClientProtocol {
    func sendFeedDiscussSignal(
        config: ServerConfig, id: String, note: String?
    ) async throws {}

    func discussFeedPost(
        config: ServerConfig, id: String
    ) async throws -> NativeDispatchReceipt? { nil }

    func deleteFeedPost(
        config: ServerConfig, id: String
    ) async throws {
        throw OneDayBridgeError.failed(
            L10n.string("这台服务器还不支持删除动态。")
        )
    }

    func feedPostWhy(
        config: ServerConfig, post: BridgeFeedPost
    ) async throws -> BridgeFeedPost? { nil }

    func runIdea(
        config: ServerConfig, id: String
    ) async throws -> NativeDispatchReceipt? { nil }
}
