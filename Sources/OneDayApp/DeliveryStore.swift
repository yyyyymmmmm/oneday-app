import Foundation
import OneDayCore

/// 登记交付的元数据与快照缓存（§146，规格 §7.2）：
/// 登记 meta 是登记时签发的快照、按 id 不可变，
/// 进程内永久缓存——同一 id 只取一次数；查无此
/// 号（404）同理落账（随机号不可能事后被签发）。
/// 网络/未连接类失败不落账，下次渲染重查，不把
/// 一次抖动钉成「查无」。status 的桥侧读时复核
/// 语义在本进程生命周期内以首次取数为准（进程
/// 重启即全量复核），属规格 §7.2 允许 App 决定
/// 的刷新口径。
/// 快照字节（thumb/cover）：命中直回；404（无
/// 此档）/410（文件已删）记 miss 不再重试（快照
/// 不可变、重试无新结果）；其余失败回 nil 不记
/// miss，下次可再试。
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
    @ObservationIgnored private var imageBytes: [String: Data] = [:]
    @ObservationIgnored private var imageMisses: Set<String> = []
    @ObservationIgnored private var imageInFlight: Set<String> = []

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
            metaResults[delivery.id] = .loaded(delivery)
            metaFailureCounts.removeValue(forKey: delivery.id)
        }
        metaRevision &+= 1
    }

    /// 同步 peek（§329 行高合成用）：某档快照字节
    /// 是否已在进程缓存——只读不取数、不触发网络；
    /// 合成器据此判交付文件卡的封面形态（字节在
    /// 缓存＝视图 .task 同步命中、封面必达）
    func hasCachedImage(
        id: String, variant: DeliveryImageVariant
    ) -> Bool {
        imageBytes["\(id)/\(variant.rawValue)"] != nil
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
        metaInFlight.insert(id)
        defer { metaInFlight.remove(id) }
        do {
            let meta = try await client.delivery(config: config, id: id)
            metaResults[id] = .loaded(meta)
            metaFailureCounts.removeValue(forKey: id)
            metaRevision &+= 1
        } catch HermesError.unexpectedStatus(_, 404) {
            metaResults[id] = .notFound
            metaFailureCounts.removeValue(forKey: id)
            metaRevision &+= 1
        } catch let error as OneDayBridgeError where error == .recordGone {
            metaResults[id] = .notFound
            metaFailureCounts.removeValue(forKey: id)
            metaRevision &+= 1
        } catch let error as OneDayBridgeError {
            recordFailure(id: id, message: Self.failureMessage(for: error))
        } catch let error as HermesError {
            recordFailure(id: id, message: error.userMessage)
        } catch {
            recordFailure(id: id, message: L10n.string("网络请求失败"))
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

    private static func failureMessage(for error: OneDayBridgeError) -> String {
        switch error {
        case .noKey:
            return L10n.string("还没登录，请到服务器页输入密码")
        case .unauthorized:
            return L10n.string("登录已失效，请到服务器页重新输入密码")
        case .bridgeMissing:
            return L10n.string("服务端未开通交付接口")
        case .recordGone:
            return L10n.string("登记号不存在")
        case .failed(let message):
            return message
        }
    }

    /// 快照字节：key＝登记号＋档位；并发同键只发
    /// 一趟，在飞期间后到者回 nil（视图 task 会随
    /// 状态变化重入，完成方落账后自然补上）
    func image(
        id: String, variant: DeliveryImageVariant,
        client: DeliveryResourceClient, appState: AppState
    ) async -> Data? {
        let key = "\(id)/\(variant.rawValue)"
        if let hit = imageBytes[key] { return hit }
        if imageMisses.contains(key) { return nil }
        guard !imageInFlight.contains(key),
              let config = appState.config
        else { return nil }
        imageInFlight.insert(key)
        defer { imageInFlight.remove(key) }
        do {
            let data = try await client.snapshot(
                config: config, id: id, variant: variant
            )
            imageBytes[key] = data
            return data
        } catch let error as HermesError
            where error.isMissingSnapshot {
            imageMisses.insert(key)
            return nil
        } catch {
            return nil
        }
    }

    /// 原文件/原图字节（GET /deliveries/{id}/content）：
    /// 快照缺失或需要原文件时优先走桥鉴权通道获取
    func content(
        id: String, client: DeliveryResourceClient, appState: AppState
    ) async -> Data? {
        let key = "\(id)/content"
        if let hit = imageBytes[key] { return hit }
        if imageMisses.contains(key) { return nil }
        guard !imageInFlight.contains(key),
              let config = appState.config
        else { return nil }
        imageInFlight.insert(key)
        defer { imageInFlight.remove(key) }
        do {
            let path: String?
            if case .loaded(let meta) = metaResults[id] { path = meta.path } else { path = nil }
            let data = try await client.content(config: config, id: id, path: path)
            imageBytes[key] = data
            return data
        } catch let error as HermesError
            where error.isMissingSnapshot {
            imageMisses.insert(key)
            return nil
        } catch {
            return nil
        }
    }
}

private extension HermesError {
    /// 登记快照分型：404＝无此档快照、410＝文件
    /// 已删——都是「这档没有、别再试」的终局信号
    var isMissingSnapshot: Bool {
        guard case .unexpectedStatus(_, let status) = self
        else { return false }
        return status == 404 || status == 410
    }
}


protocol DeliveryMetadataReading: Sendable {
    func delivery(config: ServerConfig, id: String) async throws -> BridgeDelivery
}

/// Three delivery_id shapes, three resolution routes:
/// legacy registry dlv_ ids (bridge deliveries endpoint),
/// plugin file-catalog SHA-256 ids (catalog ticket
/// endpoint — oneday_deliver_file registers under the
/// SHA, so a file fence carrying it must resolve here,
/// not fall to recordGone and expose the bare SHA), and
/// absolute workspace paths (official files listing).
@MainActor
struct DeliveryResourceClient: DeliveryMetadataReading {
    let appState: AppState

    /// delivery_id 形态 → 解析路线（纯判定，钉测
    /// 三形态）：dlv_ 走旧登记端点、64hex SHA 走
    /// catalog 票据口、绝对路径走官方文件列表，
    /// 其余形态查无此号
    enum Route: Equatable {
        case legacyRegistry
        case catalogTicket
        case workspacePath
        case gone
    }

    nonisolated static func route(for id: String) -> Route {
        if BridgeDelivery.isValidID(id) { return .legacyRegistry }
        if BridgeDelivery.isCatalogSHAID(id) { return .catalogTicket }
        if id.hasPrefix("/") { return .workspacePath }
        return .gone
    }

    func delivery(config: ServerConfig, id: String) async throws -> BridgeDelivery {
        switch Self.route(for: id) {
        case .legacyRegistry:
            let data = try await legacy(config: config, id: id)
            let metadata = try JSONDecoder().decode(BridgeDelivery.self, from: data)
            guard metadata.id == id else { throw HermesError.decodingFailed(endpoint: "交付内容") }
            return metadata
        case .catalogTicket:
            let part = try await catalogTicket(config: config, id: id)
            return BridgeDelivery(catalogPart: part)
        case .gone:
            throw OneDayBridgeError.recordGone
        case .workspacePath:
            break
        }
        let parent = (id as NSString).deletingLastPathComponent
        let listing = try await appState.performAdmin { client, active in
            guard active == config else { throw CancellationError() }
            return try await client.files(config: config, path: parent)
        }
        guard let item = listing.entries.first(where: { $0.path == id && !$0.isDirectory }) else {
            throw OneDayBridgeError.recordGone
        }
        return BridgeDelivery(id: id, status: .ok, name: item.name, path: item.path, size: item.size ?? 0,
                              mime: item.mimeType, kind: item.mediaKind == .image ? "image" : "file",
                              cover: .init(thumb: false, cover: false))
    }

    func snapshot(config: ServerConfig, id: String, variant: DeliveryImageVariant) async throws -> Data {
        // Catalog deliveries have no snapshot档: report
        // missing so image rendering falls back to the
        // ticket content bytes instead of probing the
        // legacy registry with a SHA it never issued.
        guard !BridgeDelivery.isCatalogSHAID(id) else {
            throw HermesError.unexpectedStatus(endpoint: "交付内容", status: 404)
        }
        return try await legacy(config: config, id: id, suffix: "/" + variant.rawValue)
    }

    func content(config: ServerConfig, id: String, path: String?) async throws -> Data {
        if BridgeDelivery.isCatalogSHAID(id) {
            // Ticket download口: renew the ticket, then
            // fetch its first-party ticket URL. The ticket
            // itself is the credential (same口径 as
            // FileDownloadStore's background download).
            let part = try await catalogTicket(config: config, id: id)
            guard part.isFirstPartyTicketURL,
                  let url = part.resolvedDownloadURL(using: config)
            else {
                throw HermesError.unexpectedStatus(endpoint: "交付内容", status: 404)
            }
            let (data, http) = try await OneDayNetworkTransport.shared
                .performHTTPWithRetry(URLRequest(url: url))
            guard (200...299).contains(http.statusCode) else {
                throw HermesError.fromHTTPResponse(
                    endpoint: "交付内容", status: http.statusCode, data: data)
            }
            return data
        }
        if BridgeDelivery.isValidID(id) {
            do { return try await legacy(config: config, id: id, suffix: "/content") }
            catch HermesError.unexpectedStatus(_, 404) { }
        }
        guard let path = path ?? (id.hasPrefix("/") ? id : nil), path.hasPrefix("/") else {
            throw HermesError.unexpectedStatus(endpoint: "交付内容", status: 404)
        }
        return try await appState.performAdmin { client, active in
            guard active == config else { throw CancellationError() }
            return try await client.fileData(config: active, path: path)
        }
    }

    /// Catalog ticket for a SHA id. A catalog 404 (file
    /// hidden/never registered) is recordGone — terminal,
    /// same口径 as a legacy registry 404 — not a retryable
    /// failure. A ticket naming a different file is a
    /// decoding-class mismatch, never rendered.
    private func catalogTicket(config: ServerConfig, id: String) async throws -> FilePart {
        do {
            let part = try await appState.performAdmin { client, active in
                guard active == config else { throw CancellationError() }
                return try await client.fileCatalogTicket(config: config, fileID: id)
            }
            guard part.fileID == id, part.isCatalogFile, !part.fileName.isEmpty else {
                throw HermesError.decodingFailed(endpoint: "交付内容")
            }
            return part
        } catch let error as HermesError where Self.isNotFound(error) {
            throw OneDayBridgeError.recordGone
        }
    }

    nonisolated static func isNotFound(_ error: HermesError) -> Bool {
        switch error {
        case .unexpectedStatus(_, 404), .serverError(_, 404, _):
            return true
        default:
            return false
        }
    }

    private func legacy(config: ServerConfig, id: String, suffix: String = "") async throws -> Data {
        guard BridgeDelivery.isValidID(id), !appState.isDemo else {
            throw HermesError.unexpectedStatus(endpoint: "交付内容", status: 404)
        }
        return try await appState.performGateway { _, active, key in
            guard active == config else { throw CancellationError() }
            return try await Self.readLegacy(config: active, key: key, id: id, suffix: suffix) { request in
                try await OneDayNetworkTransport.shared.performHTTPWithRetry(request)
            }
        }
    }

    /// 旧交付三路回落（鉴权横扫 S1）：dashboard 面见
    /// Bearer 只验 Bearer、不回落 cookie，旧 AT/网关钥
    /// 打 `/api/oneday-bridge/*` 会吃 401 且新鲜 cookie
    /// 被连带判死——故 401 不许终局，须同路改纯 cookie
    /// 再试、仍不通才落网关面 Bearer。桥 sidecar 在位
    /// 时首路 Bearer 照旧直通，不回归；无钥（纯密码
    /// 会话）只走纯 cookie 一路，不再以 noKey 挡路。
    /// 403/5xx/传输失败仍终局，不拿回落掩盖真故障。
    nonisolated static func readLegacy(config: ServerConfig, key: String, id: String, suffix: String,
                          send: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) async throws -> Data {
        guard BridgeDelivery.isValidID(id), ["", "/thumb", "/cover", "/content"].contains(suffix) else {
            throw HermesError.unexpectedStatus(endpoint: "交付内容", status: 404)
        }
        let resource = "/deliveries/" + id + suffix
        let dashboard = config.endpoint("/api/oneday-bridge" + resource)
        var attempts: [(url: URL, bearer: Bool)] = []
        if !key.isEmpty { attempts.append((dashboard, true)) }
        attempts.append((dashboard, false))
        if !key.isEmpty {
            attempts.append((config.gatewayEndpoint("/v1/oneday" + resource), true))
        }
        for (index, attempt) in attempts.enumerated() {
            let url = attempt.url
            var request = URLRequest(url: url)
            if attempt.bearer {
                request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            }
            let (data, http) = try await send(request)
            // 纯原生部署下网关面 /v1/oneday/* 落
            // dashboard SPA 回落：200+HTML 登录/壳页
            // 不是交付数据（2026-12-12 NAS 实测）。
            // 当 404 处理走回落/终局，不许把 HTML
            // 当元数据解码失败或当文件内容交付
            let isHTMLShell = (200...299).contains(http.statusCode)
                && Self.looksLikeHTMLShell(data: data, http: http)
            if (200...299).contains(http.statusCode), !isHTMLShell {
                return data
            }
            let status = isHTMLShell ? 404 : http.statusCode
            let canFallBack = index < attempts.count - 1
                && (status == 401 || status == 404)
            if canFallBack { continue }
            // 末路 404 保持 unexpectedStatus 分型：
            // 上层靠它判「查无此号」落账，不许被错误码
            // 提取改写成 serverError 漏过终局判定
            if status == 404 {
                throw HermesError.unexpectedStatus(endpoint: "交付内容", status: 404)
            }
            throw HermesError.fromHTTPResponse(endpoint: "交付内容", status: http.statusCode, data: data)
        }
        throw HermesError.unexpectedStatus(endpoint: "交付内容", status: 404)
    }

    nonisolated static func looksLikeHTMLShell(
        data: Data, http: HTTPURLResponse
    ) -> Bool {
        if let type = http.value(forHTTPHeaderField: "Content-Type"),
           type.lowercased().contains("text/html") {
            return true
        }
        let head = String(
            decoding: data.prefix(256), as: UTF8.self
        ).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return head.hasPrefix("<!doctype html") || head.hasPrefix("<html")
    }
}
