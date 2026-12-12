import Foundation
import OneDayCore

/// 缓存当前账号的附件描述和原文件。消息里已带的历史描述可以直接展示。
/// 查无此项不反复请求，网络错误保留重试入口。
@MainActor
@Observable
/// §416 新鲜度普查豁免：按文件逐项懒取元数据，非名单全量拉取（判定表见 DESIGN §416）
final class DeliveryStore {
    static let shared = DeliveryStore()

    enum MetaResult: Equatable {
        case loaded(BridgeDelivery)
        case notFound
        case failed(String)
    }

    private(set) var metaResults: [String: MetaResult] = [:]
    private(set) var metaRevision: Int = 0
    private(set) var metaFailureCounts: [String: Int] = [:]
    @ObservationIgnored private var metaInFlight: Set<String> = []
    @ObservationIgnored private var contentBytes: [String: Data] = [:]
    @ObservationIgnored private var contentInFlight: Set<String> = []
    @ObservationIgnored private var generation = UUID()

    func resetForAccountChange() {
        generation = UUID()
        metaResults.removeAll()
        metaFailureCounts.removeAll()
        metaInFlight.removeAll()
        contentBytes.removeAll()
        contentInFlight.removeAll()
        metaRevision &+= 1
    }

    func metaResult(for id: String) -> MetaResult? {
        metaResults[id]
    }

    func metaFailureCount(for id: String) -> Int {
        metaFailureCounts[id] ?? 0
    }

    /// 预灌服务端消息投影内联下发的交付元数据，避免回补后二次查询
    func ingest(_ deliveries: [BridgeDelivery]) {
        guard !deliveries.isEmpty else { return }
        for delivery in deliveries {
            if metaResults[delivery.id] != .loaded(delivery) {
                contentBytes.removeValue(forKey: delivery.id)
            }
            metaResults[delivery.id] = .loaded(delivery)
            metaFailureCounts.removeValue(forKey: delivery.id)
        }
        metaRevision &+= 1
    }

    func loadMeta(
        id: String, client: DeliveryMetadataReading, appState: AppState
    ) async {
        if case .loaded = metaResults[id] { return }
        if case .notFound = metaResults[id] { return }

        // 预算闸：失败计数 ≥5 停止重试
        if metaFailureCounts[id, default: 0] >= 5 { return }

        guard !metaInFlight.contains(id) else { return }
        guard let config = appState.config else {
            recordFailure(id: id, message: L10n.string("服务器未连接"))
            return
        }
        let token = generation
        let owner = appState.accountGeneration
        metaInFlight.insert(id)
        defer {
            if token == generation { metaInFlight.remove(id) }
        }
        let result: MetaResult
        do {
            let meta = try await client.delivery(config: config, id: id)
            guard meta.id == id else { throw HermesError.decodingFailed(endpoint: "交付内容") }
            result = .loaded(meta)
        } catch let error as HermesError {
            result = DeliveryResourceClient.isNotFound(error) ? .notFound : .failed(error.userMessage)
        } catch DeliveryResourceError.unavailable {
            result = .notFound
        } catch is CancellationError {
            return
        } catch {
            result = .failed(L10n.string("网络请求失败"))
        }
        guard token == generation, owner == appState.accountGeneration, appState.config == config else { return }
        // An inline attachment may have arrived while the lookup was in flight.
        if case .loaded = metaResults[id] { return }
        if case .failed(let message) = result {
            recordFailure(id: id, message: message)
        } else {
            metaResults[id] = result
            metaFailureCounts.removeValue(forKey: id)
            metaRevision &+= 1
        }
    }

    private func recordFailure(id: String, message: String) {
        metaFailureCounts[id, default: 0] += 1
        metaResults[id] = .failed(message)
        metaRevision &+= 1
    }

    func retryMeta(
        id: String, client: DeliveryMetadataReading, appState: AppState
    ) async {
        metaResults.removeValue(forKey: id)
        metaFailureCounts.removeValue(forKey: id)
        metaRevision &+= 1
        await loadMeta(id: id, client: client, appState: appState)
    }

    func content(
        id: String, client: DeliveryResourceClient, appState: AppState
    ) async -> Data? {
        guard client.appState === appState, client.isCurrent else { return nil }
        if let hit = contentBytes[id] { return hit }
        guard let config = appState.config, contentInFlight.insert(id).inserted else { return nil }
        let token = generation
        defer {
            if token == generation { contentInFlight.remove(id) }
        }
        let metadata: BridgeDelivery?
        if case .loaded(let meta) = metaResults[id] { metadata = meta } else { metadata = nil }
        guard let data = try? await client.content(config: config, id: id, metadata: metadata),
              token == generation, client.isCurrent, appState.config == config else { return nil }
        if case .loaded(let current) = metaResults[id], current != metadata { return nil }
        contentBytes[id] = data
        return data
    }
}

enum DeliveryResourceError: Error {
    case unavailable
}

protocol DeliveryMetadataReading: Sendable {
    func delivery(config: ServerConfig, id: String) async throws -> BridgeDelivery
}

/// A new attachment is either a catalog SHA or an absolute workspace path.
/// An older opaque id alone is never a network address.
@MainActor
struct DeliveryResourceClient: DeliveryMetadataReading {
    let appState: AppState
    private let owner: UUID

    init(appState: AppState) {
        self.appState = appState
        owner = appState.accountGeneration
    }

    var isCurrent: Bool { owner == appState.accountGeneration }

    enum Route: Equatable {
        case catalogTicket
        case workspacePath
        case gone
    }

    nonisolated static func route(for id: String) -> Route {
        if BridgeDelivery.isCatalogSHAID(id) { return .catalogTicket }
        guard id.hasPrefix("/"), !id.contains("\\"), !id.contains("\0"),
              id.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return .gone }
        return .workspacePath
    }

    /// Only a stored attachment with its own valid path can resolve an opaque
    /// historical id. Catalog files always require a ticket, regardless of path.
    nonisolated static func workspacePath(for meta: BridgeDelivery) -> String? {
        guard meta.status != .gone, route(for: meta.path) == .workspacePath,
              meta.id == meta.path || BridgeDelivery.isValidID(meta.id) else { return nil }
        return meta.path
    }

    func delivery(config: ServerConfig, id: String) async throws -> BridgeDelivery {
        guard isCurrent, config == appState.config else { throw CancellationError() }
        switch Self.route(for: id) {
        case .catalogTicket:
            let part = try await catalogTicket(config: config, id: id)
            return BridgeDelivery(catalogPart: part)
        case .gone:
            throw DeliveryResourceError.unavailable
        case .workspacePath:
            break
        }
        let parent = (id as NSString).deletingLastPathComponent
        let listing = try await appState.performAdmin { client, active in
            guard active == config else { throw CancellationError() }
            return try await client.files(config: config, path: parent)
        }
        guard let item = listing.entries.first(where: { $0.path == id && !$0.isDirectory }) else {
            throw DeliveryResourceError.unavailable
        }
        return BridgeDelivery(id: id, status: .ok, name: item.name, path: item.path, size: item.size ?? 0,
                              mime: item.mimeType, kind: item.mediaKind == .image ? "image" : "file",
                              cover: .init(thumb: false, cover: false))
    }

    func content(config: ServerConfig, id: String, metadata: BridgeDelivery?) async throws -> Data {
        guard isCurrent, config == appState.config else { throw CancellationError() }
        if let metadata, metadata.id != id || metadata.status == .gone {
            throw DeliveryResourceError.unavailable
        }
        if BridgeDelivery.isCatalogSHAID(id) {
            let part = try await catalogTicket(config: config, id: id)
            guard isCurrent, part.isFirstPartyTicketURL,
                  let url = part.resolvedDownloadURL(using: config)
            else {
                throw HermesError.unexpectedStatus(endpoint: "交付内容", status: 404)
            }
            let (data, http) = try await OneDayNetworkTransport.shared
                .performHTTPWithRetry(URLRequest(url: url))
            guard isCurrent, appState.config == config else { throw CancellationError() }
            guard (200...299).contains(http.statusCode) else {
                throw HermesError.fromHTTPResponse(
                    endpoint: "交付内容", status: http.statusCode, data: data)
            }
            return data
        }
        let path: String
        if let metadata, let boundPath = Self.workspacePath(for: metadata) {
            path = boundPath
        } else if metadata == nil, Self.route(for: id) == .workspacePath {
            path = id
        } else {
            throw DeliveryResourceError.unavailable
        }
        return try await appState.performAdmin { client, active in
            guard active == config else { throw CancellationError() }
            return try await client.fileData(config: active, path: path)
        }
    }

    private func catalogTicket(config: ServerConfig, id: String) async throws -> FilePart {
        let part = try await appState.performAdmin { client, active in
            guard active == config else { throw CancellationError() }
            return try await client.fileCatalogTicket(config: active, fileID: id)
        }
        guard part.fileID == id, part.isCatalogFile, !part.fileName.isEmpty else {
            throw HermesError.decodingFailed(endpoint: "交付内容")
        }
        return part
    }

    nonisolated static func isNotFound(_ error: HermesError) -> Bool {
        switch error {
        case .unexpectedStatus(_, 404), .serverError(_, 404, _):
            return true
        default:
            return false
        }
    }
}
