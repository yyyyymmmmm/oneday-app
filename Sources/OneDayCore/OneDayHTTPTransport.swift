import Foundation
import os

/// 跨平台统一网络传输底座（iOS OneDayApp 使用）：
/// - 统一 HTTP/2 连接池与共享 Cookie 存储，杜绝各业务 Client / View 各自创建孤立 `URLSession`；
/// - 基于 `OSAllocatedUnfairLock` 实现 Swift 6 严格并发安全的状态与回调管理；
/// - 内置 `OneDayTelemetry` 性能区间打点与通道可达性回执。
public final class OneDayHTTPTransport: Sendable {
    public static let shared = OneDayHTTPTransport()

    /// 统一短请求会话（标准 API 共用同一连接池与共享
    /// Cookie；等连通性但有 resource 总时限封顶，离线
    /// 不许无限拖住各 Store 的加载态）
    public let standardSession: URLSession
    /// 统一不等待会话（调用方明确要求不等待连通性时
    /// 用；与 standardSession 同超时档、只差
    /// waitsForConnectivity=false，桥基座不得拿等待型
    /// 会话冒充不等待）
    public let immediateSession: URLSession
    /// 统一长连接/流式会话（SSE 与流式生成专用，600s 空闲超时，不等待连通）
    public let streamSession: URLSession
    /// 统一静态资源会话（品牌图标、远端头像等外链资源，带系统缓存与短超时）
    public let assetSession: URLSession

    private let callbackState = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    private let authRejectedState = OSAllocatedUnfairLock<(@Sendable (_ endpoint: String) -> Void)?>(initialState: nil)
    private let diagnosticState = OSAllocatedUnfairLock<(@Sendable (_ line: String) -> Void)?>(initialState: nil)
    private static let logger = Logger(
        subsystem: "site.didichou.oneday",
        category: "network"
    )

    public var onTransportSuccess: (@Sendable () -> Void)? {
        get { callbackState.withLock { $0 } }
        set { callbackState.withLock { $0 = newValue } }
    }

    /// 全局网关鉴权失效拦截回调（大厂统一 Auth Circuit Breaker）：
    /// 任一 Bearer 网关通道（聊天流 / Run 提交 / 能力发现 / 审批等）确认收到
    /// Hermes 自身鉴权拒绝（非上游模型商错误）时触发，由 AppState 统一熔断登出。
    public var onGatewayAuthRejected: (@Sendable (_ endpoint: String) -> Void)? {
        get { authRejectedState.withLock { $0 } }
        set { authRejectedState.withLock { $0 = newValue } }
    }

    /// 端到端网络诊断回执（System 5: Observability）：非 2xx 与传输失败自动带 `rid=<X-Request-ID>` 上送诊断日志。
    public var onNetworkDiagnostic: (@Sendable (_ line: String) -> Void)? {
        get { diagnosticState.withLock { $0 } }
        set { diagnosticState.withLock { $0 = newValue } }
    }

    public func notifyGatewayAuthRejected(endpoint: String) {
        Self.logger.warning("Gateway auth rejected on endpoint=\(endpoint, privacy: .public)")
        authRejectedState.withLock { $0 }?(endpoint)
    }

    private init() {
        standardSession = Self.makeSession(
            timeout: 30, waitsForConnectivity: true,
            resourceTimeout: 45
        )
        immediateSession = Self.makeSession(
            timeout: 30, waitsForConnectivity: false,
            resourceTimeout: 45
        )
        streamSession = Self.makeSession(timeout: 600, waitsForConnectivity: false)
        let assetConfig = URLSessionConfiguration.default
        assetConfig.timeoutIntervalForRequest = 12
        assetConfig.timeoutIntervalForResource = 20
        assetConfig.requestCachePolicy = .returnCacheDataElseLoad
        assetConfig.waitsForConnectivity = false
        assetSession = URLSession(configuration: assetConfig)
    }

    /// 会话工厂：request 超时是空闲计时、resource 超时
    /// 才是总时限——只设前者时 waitsForConnectivity
    /// 等待期与慢滴响应都不封顶，加载态可无限转圈。
    /// resourceTimeout 缺省按 2×timeout 派生（上传/
    /// 下载这类长任务有进度推进、总时限给足两倍）；
    /// 流式长连接（timeout≥600）不封总时限，只靠空闲
    /// 超时与上层活性检测收口。
    public static func makeSession(
        timeout: TimeInterval,
        waitsForConnectivity: Bool = false,
        resourceTimeout: TimeInterval? = nil,
        delegate: URLSessionDelegate? = nil
    ) -> URLSession {
        let configuration = URLSessionConfiguration.default
        // Authenticated requests use the account-scoped app caches. Foundation URLCache is process-wide.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        configuration.httpCookieAcceptPolicy = .always
        configuration.timeoutIntervalForRequest = timeout
        if let resourceTimeout {
            configuration.timeoutIntervalForResource = resourceTimeout
        } else if timeout < 600 {
            configuration.timeoutIntervalForResource = timeout * 2
        }
        configuration.waitsForConnectivity = waitsForConnectivity
        if let delegate {
            return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        }
        return URLSession(configuration: configuration)
    }

    /// 统一 HTTP 执行入口：自动注入 X-Request-ID 链路追踪、记录性能区间、
    /// 输出结构化 OSLog 错误诊断并在非 `/health` 响应时触发通道可达回调。
    public func performHTTP(
        _ request: URLRequest,
        using customSession: URLSession? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let activeSession = customSession ?? standardSession
        var tracedRequest = request
        let requestID: String
        if let existing = tracedRequest.value(forHTTPHeaderField: "X-Request-ID"),
           !existing.isEmpty {
            requestID = existing
        } else {
            requestID = UUID().uuidString.lowercased()
            tracedRequest.setValue(requestID, forHTTPHeaderField: "X-Request-ID")
        }
        let method = tracedRequest.httpMethod ?? "GET"
        let path = tracedRequest.url?.path ?? "/"
        let startedAt = ContinuousClock.now
        let span = OneDayTelemetry.beginNetworkSpan(method: method, path: path)

        do {
            let (data, response) = try await activeSession.data(for: tracedRequest)
            guard let http = response as? HTTPURLResponse else {
                OneDayTelemetry.endNetworkSpanFailed(span, errorDescription: "NonHTTPResponse")
                OneDayTelemetry.recordNetworkSample(
                    requestID: requestID, method: method, path: path,
                    statusCode: nil, durationMs: 0, errorDescription: "NonHTTPResponse"
                )
                let diag = "HTTP non-response method=\(method) path=\(path) rid=\(requestID)"
                Self.logger.error("\(diag, privacy: .public)")
                diagnosticState.withLock { $0 }?(diag)
                throw URLError(.badServerResponse)
            }
            let elapsed = startedAt.duration(to: .now)
            let durationMs = Int(elapsed.components.seconds * 1000)
                + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
            OneDayTelemetry.endNetworkSpan(span, statusCode: http.statusCode, durationMs: durationMs)
            OneDayTelemetry.recordNetworkSample(
                requestID: requestID, method: method, path: path,
                statusCode: http.statusCode, durationMs: durationMs
            )
            if !(200...299).contains(http.statusCode) {
                let diag = "HTTP \(http.statusCode) \(method) \(path) \(durationMs)ms rid=\(requestID)"
                Self.logger.notice("\(diag, privacy: .public)")
                if !(http.statusCode == 404 && path == "/api/hermes/update/receipt") {
                    diagnosticState.withLock { $0 }?(diag)
                }
            }
            if path != "/health" {
                onTransportSuccess?()
            }
            return (data, http)
        } catch {
            let elapsed = startedAt.duration(to: .now)
            let durationMs = Int(elapsed.components.seconds * 1000)
                + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
            OneDayTelemetry.endNetworkSpanFailed(span, errorDescription: String(describing: type(of: error)))
            OneDayTelemetry.recordNetworkSample(
                requestID: requestID, method: method, path: path,
                statusCode: nil, durationMs: durationMs,
                errorDescription: String(describing: type(of: error))
            )
            let diag = "HTTP failed \(method) \(path) err=\(error.localizedDescription) rid=\(requestID)"
            Self.logger.error("\(diag, privacy: .public)")
            diagnosticState.withLock { $0 }?(diag)
            throw error
        }
    }

    /// 统一外链静态资源拉取（用于品牌 Logo / 技能图标等，走独立 `assetSession`，不污染业务 Cookie）
    public func fetchAssetData(from url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        let (data, response) = try await assetSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http)
    }
}

// MARK: - 物理沙箱级服务器存储隔离（Scoped Storage）

/// 大厂多服务器 / 多工作区物理隔离底座：
/// 按规范化服务器地址的稳定 64 位 FNV-1a 哈希划分独立 Caches 与 ApplicationSupport 子目录，
/// 彻底消除不同服务器之间缩略图、聊天文件、文件库快照等磁盘缓存互相污染。
public final class ServerStorageScope: Sendable {
    public static let shared = ServerStorageScope()

    private static let defaultsKey = "oneday.activeServerStorageHash"
    private let hashLock: OSAllocatedUnfairLock<String>

    private init() {
        let initial = UserDefaults.standard.string(forKey: Self.defaultsKey) ?? "default"
        hashLock = OSAllocatedUnfairLock(initialState: initial.isEmpty ? "default" : initial)
    }

    /// 当前激活服务器的目录命名空间（如 `s_8f3a1c...`）
    public var activeHash: String {
        hashLock.withLock { $0 }
    }

    /// 切换激活服务器命名空间（连接落盘 / 启动恢复时调用）
    public func activate(baseURL: String) {
        activate(namespace: Self.serverHash(for: baseURL))
    }

    public func activate(namespace next: String) {
        hashLock.withLock { $0 = next }
        UserDefaults.standard.set(next, forKey: Self.defaultsKey)
    }

    /// 计算服务器规范化地址的稳定哈希（跨进程、跨版本恒定，不依赖 CryptoKit）
    public static func serverHash(for baseURL: String) -> String {
        let normalized = baseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        guard !normalized.isEmpty else { return "default" }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return "s_" + String(hash, radix: 16)
    }

    /// 当前服务器专属 Caches 子目录：`Caches/Servers/<hash>/<subdirectory>`
    public func cachesDirectory(subdirectory: String) -> URL {
        let root = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        )[0]
        return root
            .appendingPathComponent("Servers", isDirectory: true)
            .appendingPathComponent(activeHash, isDirectory: true)
            .appendingPathComponent(subdirectory, isDirectory: true)
    }

    /// 当前服务器专属 ApplicationSupport 子目录：`ApplicationSupport/Servers/<hash>/<subdirectory>`
    public func applicationSupportDirectory(subdirectory: String) -> URL {
        let root = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        return root
            .appendingPathComponent("Servers", isDirectory: true)
            .appendingPathComponent(activeHash, isDirectory: true)
            .appendingPathComponent(subdirectory, isDirectory: true)
    }

    /// 清理指定服务器的全部磁盘缓存目录（切换或卸载旧服数据时调用）
    public func purgeCaches(forBaseURL baseURL: String) {
        let targetHash = Self.serverHash(for: baseURL)
        let root = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        )[0]
        let dir = root
            .appendingPathComponent("Servers", isDirectory: true)
            .appendingPathComponent(targetHash, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    /// 清理指定服务器的全部 ApplicationSupport 沙箱目录（切换或卸载旧服数据时调用）
    public func purgeApplicationSupport(forBaseURL baseURL: String) {
        let targetHash = Self.serverHash(for: baseURL)
        let root = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        let dir = root
            .appendingPathComponent("Servers", isDirectory: true)
            .appendingPathComponent(targetHash, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    /// 清理指定服务器的全部 ScopedUserDefaults 键值对（零串台保证）
    public func purgeDefaults(forBaseURL baseURL: String) {
        let targetHash = Self.serverHash(for: baseURL)
        let prefix = ScopedUserDefaults.scopePrefix(forHash: targetHash)
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
    }

    /// 清理历史遗留的全局未隔离共享缓存目录（切服时调用，防止旧版残留串数据）
    public func purgeLegacySharedCaches() {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        for name in ["FileThumbnails", "ChatFileCache", "LibraryListSnapshot-v1.json"] {
            let url = caches.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let legacyReportCards = appSupport.appendingPathComponent("ReportCards")
        if fm.fileExists(atPath: legacyReportCards.path) {
            try? fm.removeItem(atPath: legacyReportCards.path)
        }
    }
}

// MARK: - 按服务器命名空间隔离的 UserDefaults 底座（System 8: ScopedUserDefaults）

/// 大厂多租户 / 多服务器键值隔离底座：
/// 业务 Store 禁止直接写全局 `UserDefaults.standard`（设备级全局偏好除外），
/// 所有与服务器/工作区绑定的本地状态一律通过本门面存取，键名自动注入当前
/// `ServerStorageScope.shared.activeHash` 前缀，切服时可整棵按前缀原子清空。
public final class ScopedUserDefaults: Sendable {
    public static let shared = ScopedUserDefaults()

    private init() {}

    public static func scopePrefix(forHash hash: String) -> String {
        "oneday.scope.\(hash)."
    }

    public var currentPrefix: String {
        Self.scopePrefix(forHash: ServerStorageScope.shared.activeHash)
    }

    public func scopedKey(_ key: String) -> String {
        currentPrefix + key
    }

    public func data(forKey key: String) -> Data? {
        UserDefaults.standard.data(forKey: scopedKey(key))
    }

    public func set(_ value: Any?, forKey key: String) {
        UserDefaults.standard.set(value, forKey: scopedKey(key))
    }

    public func string(forKey key: String) -> String? {
        UserDefaults.standard.string(forKey: scopedKey(key))
    }

    public func stringArray(forKey key: String) -> [String]? {
        UserDefaults.standard.stringArray(forKey: scopedKey(key))
    }

    public func double(forKey key: String) -> Double {
        UserDefaults.standard.double(forKey: scopedKey(key))
    }

    public func bool(forKey key: String) -> Bool {
        UserDefaults.standard.bool(forKey: scopedKey(key))
    }

    public func dictionary(forKey key: String) -> [String: Any]? {
        UserDefaults.standard.dictionary(forKey: scopedKey(key))
    }

    public func removeObject(forKey key: String) {
        UserDefaults.standard.removeObject(forKey: scopedKey(key))
    }

    public func removeAll(withPrefix subPrefix: String) {
        let fullPrefix = currentPrefix + subPrefix
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(fullPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}

// MARK: - 统一 HTTP 幂等重试策略（System 1: Retry/Backoff Interceptor）

public enum OneDayRetryPolicy {
    public static func isIdempotent(_ request: URLRequest) -> Bool {
        let method = (request.httpMethod ?? "GET").uppercased()
        if method == "GET" || method == "HEAD" || method == "OPTIONS" {
            return true
        }
        if let idem = request.value(forHTTPHeaderField: "Idempotency-Key"), !idem.isEmpty {
            return true
        }
        if let xIdem = request.value(forHTTPHeaderField: "X-Idempotency-Key"), !xIdem.isEmpty {
            return true
        }
        return false
    }

    public static func isRetryableStatusCode(_ statusCode: Int) -> Bool {
        statusCode == 429 || statusCode == 502 || statusCode == 503 || statusCode == 504
    }

    public static func isRetryableError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet,
             .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return true
        default:
            return false
        }
    }

    public static func backoffDelay(attempt: Int, base: Double = 0.4, cap: Double = 4.0) -> Double {
        let exp = min(cap, base * pow(2.0, Double(max(0, attempt - 1))))
        let jitter = Double.random(in: 0.0...(exp * 0.25))
        return exp + jitter
    }
}

public extension OneDayHTTPTransport {
    /// 仅对幂等请求或携带 Idempotency-Key 的请求执行指数退避重试，避免非幂等写操作重复落库。
    func performHTTPWithRetry(
        _ request: URLRequest,
        maxRetries: Int = 2,
        using customSession: URLSession? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let allowedRetries = OneDayRetryPolicy.isIdempotent(request) ? max(0, maxRetries) : 0
        var attempt = 0
        while true {
            do {
                let (data, response) = try await performHTTP(request, using: customSession)
                if attempt < allowedRetries,
                   OneDayRetryPolicy.isRetryableStatusCode(response.statusCode) {
                    attempt += 1
                    let wait = OneDayRetryPolicy.backoffDelay(attempt: attempt)
                    try await Task.sleep(for: .seconds(wait))
                    continue
                }
                return (data, response)
            } catch {
                if attempt < allowedRetries,
                   OneDayRetryPolicy.isRetryableError(error) {
                    attempt += 1
                    let wait = OneDayRetryPolicy.backoffDelay(attempt: attempt)
                    try await Task.sleep(for: .seconds(wait))
                    continue
                }
                throw error
            }
        }
    }
}

// MARK: - 通用 SyncState<Value> 状态机与多租户清理契约（System 3 & System 8）

/// 统一缓存优先同步状态机：保留已有快照（`cached` / `updatedAt`），绝不因网络抖动清空已呈现内容。
public enum SyncState<Value: Sendable>: Sendable {
    case idle
    case loading(cached: Value?)
    case loaded(Value, updatedAt: Date, isStale: Bool)
    case failed(message: String, cached: Value?)

    public var value: Value? {
        switch self {
        case .idle: return nil
        case .loading(let cached): return cached
        case .loaded(let value, _, _): return value
        case .failed(_, let cached): return cached
        }
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}

/// 多服务器切换自动清理契约：所有持有服务器作用域状态的 Store 实现此协议并注册到清理表。
@MainActor
public protocol TenantResettable: AnyObject {
    func resetForServerSwitch()
}

// MARK: - 通用持久化幂等发件箱（System 4: DurableOutbox<Payload>）

public struct DurableOutboxItem<Payload: Codable & Sendable>: Codable, Sendable {
    public let id: String
    public let payload: Payload
    public let createdAt: TimeInterval
    public var attempts: Int

    public init(id: String, payload: Payload, createdAt: TimeInterval = Date().timeIntervalSince1970, attempts: Int = 0) {
        self.id = id
        self.payload = payload
        self.createdAt = createdAt
        self.attempts = attempts
    }
}

/// 跨业务通用的服务器隔离持久化发件箱：
/// 基于 `ScopedUserDefaults` + `OSAllocatedUnfairLock` 实现，支持幂等入箱、FIFO 出箱、容量封顶与切服自动清理。
public final class DurableOutbox<Payload: Codable & Sendable>: @unchecked Sendable {
    private let storageKey: String
    private let capacity: Int
    private let lock = OSAllocatedUnfairLock<Void>(initialState: ())

    public init(storageKey: String, capacity: Int = 200) {
        self.storageKey = storageKey
        self.capacity = max(1, capacity)
    }

    @discardableResult
    public func enqueue(id: String, payload: Payload) -> Bool {
        lock.withLock { _ in
            var items = loadAllUnlocked()
            guard !items.contains(where: { $0.id == id }) else { return false }
            items.append(DurableOutboxItem(id: id, payload: payload))
            if items.count > capacity {
                items.removeFirst(items.count - capacity)
            }
            saveAllUnlocked(items)
            return true
        }
    }

    public func pendingItems() -> [DurableOutboxItem<Payload>] {
        lock.withLock { _ in loadAllUnlocked() }
    }

    public func remove(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        lock.withLock { _ in
            saveAllUnlocked(loadAllUnlocked().filter { !ids.contains($0.id) })
        }
    }

    public func clear() {
        lock.withLock { _ in
            ScopedUserDefaults.shared.removeObject(forKey: storageKey)
        }
    }

    private func loadAllUnlocked() -> [DurableOutboxItem<Payload>] {
        guard let data = ScopedUserDefaults.shared.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([DurableOutboxItem<Payload>].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveAllUnlocked(_ items: [DurableOutboxItem<Payload>]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        ScopedUserDefaults.shared.set(data, forKey: storageKey)
    }
}
