import Foundation
import OneDayCore

/// 动态与点子数据客户端的协议面，供原生 Hermes
/// 适配器及测试替身实现。目标只认 kanban 板
/// （GoalsStore 直连看板插件），不在本协议范围内；
/// 工作区文件回落路已于治本一期整删。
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
    /// 讨论信号：原生面由 discuss/love 端点记账，
    /// 本口保留为无操作兼容面
    func sendFeedDiscussSignal(
        config: ServerConfig, id: String, note: String?
    ) async throws
    /// 原生动态讨论：服务端建会话派 run；非原生帖
    /// 回 nil，调用方走本地引用线程。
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
    /// 原生点子运行：服务端建会话派 run；非原生
    /// 点子回 nil。
    func runIdea(
        config: ServerConfig, id: String
    ) async throws -> NativeDispatchReceipt?

    // MARK: - 交付

    func delivery(
        config: ServerConfig, id: String
    ) async throws -> BridgeDelivery
}

/// 默认实现：未接讨论信号的客户端（如测试假客户端）静默不记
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
