import Foundation
import OneDayCore
import UIKit

/// 推送上送缝（可测口）：生产实现直调 HermesClient 的
/// 登记端点；钉测注入假实现验状态机，不许为测试改生产
/// 路径分叉
typealias PushUploadFunction = @Sendable (
    _ client: HermesClientProtocol,
    _ config: ServerConfig,
    _ body: PushTokenRegistrationBody
) async throws -> PushTokenRegisteredResponse

/// 系统回调转接盒（回调隔离铁律的落点）：UIApplication-
/// Delegate 的推送回调与通知中心点按回调都是 nonisolated
/// 系统域入口——只许把 Sendable 值（令牌 Data／错误描述
/// 串／已解析路由）交进本盒，不碰任何 actor 隔离状态；
/// 盒内处理器由 PushRegistrationStore 在 init 时认领，
/// 处理器内部再经 Task 跳回主隔离。点按路由若赶在认领
/// 前到达（冷启点按），先存盒内、认领时补交，不许丢。
final class PushRegistrationCenter: @unchecked Sendable {
    static let shared = PushRegistrationCenter()

    struct Tap: Sendable {
        let route: PushNotificationRoute
        let replyScope: String?
    }

    private let lock = NSLock()
    private var tokenHandler: (@Sendable (Data) -> Void)?
    private var failureHandler: (@Sendable (String) -> Void)?
    private var routeHandler: (@Sendable (Tap) -> Void)?
    private var bufferedRoute: Tap?

    static func attach(
        onToken: @escaping @Sendable (Data) -> Void,
        onFailure: @escaping @Sendable (String) -> Void,
        onRoute: @escaping @Sendable (Tap) -> Void
    ) {
        shared.attach(
            onToken: onToken, onFailure: onFailure, onRoute: onRoute
        )
    }

    private func attach(
        onToken: @escaping @Sendable (Data) -> Void,
        onFailure: @escaping @Sendable (String) -> Void,
        onRoute: @escaping @Sendable (Tap) -> Void
    ) {
        lock.lock()
        tokenHandler = onToken
        failureHandler = onFailure
        routeHandler = onRoute
        let buffered = bufferedRoute
        bufferedRoute = nil
        lock.unlock()
        if let buffered {
            onRoute(buffered)
        }
    }

    static func deliver(token: Data) {
        shared.lock.lock()
        let handler = shared.tokenHandler
        shared.lock.unlock()
        handler?(token)
    }

    static func deliver(failureDescription: String) {
        shared.lock.lock()
        let handler = shared.failureHandler
        shared.lock.unlock()
        handler?(failureDescription)
    }

    static func deliver(route: PushNotificationRoute, replyScope: String? = nil) {
        let tap = Tap(route: route, replyScope: replyScope)
        shared.lock.lock()
        if let handler = shared.routeHandler {
            shared.lock.unlock()
            handler(tap)
        } else {
            shared.bufferedRoute = tap
            shared.lock.unlock()
        }
    }
}

/// 弱盒：转接盒处理器捕获存储本体时经此转手（@Sendable
/// 闭包不直接捕获 @MainActor 类，与本仓弱盒先例同式）
private final class PushStoreWeakBox: @unchecked Sendable {
    weak var value: PushRegistrationStore?
}

/// APNs 回调承接（总表 138，DESIGN §397）：SwiftUI App
/// 无原生令牌回调口，经 UIApplicationDelegateAdaptor
/// 挂本委托——两回调均为 nonisolated，只把 Sendable 值
/// 交进转接盒，不在此碰任何状态（回调隔离铁律）
final class PushAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken
            deviceToken: Data
    ) {
        PushRegistrationCenter.deliver(token: deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError
            error: Error
    ) {
        PushRegistrationCenter.deliver(
            failureDescription: error.localizedDescription
        )
    }

    /// 后台下载唤醒（文件发送，2026-12-06）：系统在
    /// 后台会话事件到齐时唤醒 App，把放行回调交给
    /// FileDownloadStore，事件处理完它再调回调放行
    /// 系统挂起；回调只存不直接调（调早了系统会掐
    /// 断未完成的后台任务）
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == FileDownloadStore.backgroundIdentifier else { return }
        Task { @MainActor in
            FileDownloadStore.shared.handleBackgroundEvents(
                completionHandler: completionHandler
            )
        }
    }
}

/// Uses the system callback to confirm the current token before registering with the Dashboard.
@MainActor
@Observable
/// §416 新鲜度普查豁免：推送注册生命周期事件驱动，无读触发拉取（判定表见 DESIGN §416）
final class PushRegistrationStore {
    private(set) var phase: PushRegistrationPhase = .idle
    private(set) var permission: DevicePermissionState = .notDetermined
    private(set) var snapshot: PushRegistrationSnapshot?
    private(set) var receipt: PushTokenRegisteredResponse?
    private var pendingTap: PushRegistrationCenter.Tap?
    var pendingRoute: PushNotificationRoute? { pendingTap?.route }
    @ObservationIgnored private var boundRouteGeneration: UUID?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let registerAction: @MainActor () -> Void
    @ObservationIgnored private let environmentProvider:
        @Sendable () -> PushEnvironment?
    @ObservationIgnored private let upload: PushUploadFunction
    @ObservationIgnored private let remove: @Sendable (HermesClientProtocol, ServerConfig, UUID) async throws -> Void
    @ObservationIgnored private weak var appState: AppState?
    @ObservationIgnored private var connection: (
        client: HermesClientProtocol, config: ServerConfig
    )?
    @ObservationIgnored private var binding = UUID()
    @ObservationIgnored private var uploadBinding: UUID?
    @ObservationIgnored private var hasCurrentToken = false
    private static let installationKey = "push.registration.installation.v1"

    private var installation: UUID {
        if let stored = defaults.string(forKey: Self.installationKey), let id = UUID(uuidString: stored) {
            return id
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: Self.installationKey)
        return id
    }

    /// Capture the old ID for authenticated remote deletion. Immediate relogin gets a fresh ID.
    func detachForLogout() -> UUID? {
        let id = defaults.string(forKey: Self.installationKey).flatMap(UUID.init(uuidString:))
        defaults.removeObject(forKey: Self.installationKey)
        if id != nil { UIApplication.shared.unregisterForRemoteNotifications() }
        resetConnection()
        return id
    }

    func resetConnection() {
        binding = UUID()
        connection = nil
        receipt = nil
        hasCurrentToken = false
        phase = .idle
        pendingTap = nil
    }

    private static let snapshotKey = "push.registration.snapshot.v1"

    init(
        defaults: UserDefaults = .standard,
        registerAction: @escaping @MainActor () -> Void = {
            UIApplication.shared.registerForRemoteNotifications()
        },
        environmentProvider: @escaping @Sendable () -> PushEnvironment?
            = {
                if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
                   let data = try? Data(contentsOf: url) {
                    return PushProvisionReader.apsEnvironment(fromProvisionData: data)
                }
                // Store distributions omit embedded.mobileprovision. The signed build uses
                // the same explicit environment for its Info.plist and entitlement.
                switch Bundle.main.object(forInfoDictionaryKey: "OneDayAPNSEnvironment") as? String {
                case "development": return .sandbox
                case "production": return .production
                default: return nil
                }
            },
        remove: @escaping @Sendable (HermesClientProtocol, ServerConfig, UUID) async throws -> Void = {
            try await $0.removePushDevice(config: $1, installation: $2)
        },
        upload: @escaping PushUploadFunction = { client, config, body in
            try await client.registerPushToken(
                config: config, body: body
            )
        }
    ) {
        self.defaults = defaults
        self.registerAction = registerAction
        self.environmentProvider = environmentProvider
        self.upload = upload
        self.remove = remove
        if let data = defaults.data(forKey: Self.snapshotKey),
           let decoded = try? JSONDecoder().decode(
            PushRegistrationSnapshot.self, from: data
           ) {
            snapshot = decoded
        }
        // 回调认领：转接盒处理器经弱盒跳回主隔离
        let box = PushStoreWeakBox()
        box.value = self
        PushRegistrationCenter.attach(
            onToken: { data in
                Task { @MainActor in box.value?.recordToken(data) }
            },
            onFailure: { description in
                Task { @MainActor in
                    box.value?.recordFailure(description: description)
                }
            },
            onRoute: { tap in
                Task { @MainActor in
                    box.value?.handleRoute(tap.route, replyScope: tap.replyScope)
                }
            }
        )
    }

    /// 就绪报告（呈现单源在 Core，本类只喂现行状态）
    var readinessReport: PushReadinessReport {
        PushReadiness.report(
            permission: permission, phase: phase, snapshot: snapshot, receipt: receipt
        )
    }

    // MARK: 同步（RootView 三处与伴生探测同拍调用）

    /// Reconcile Dashboard registration with the current notification permission on launch and resume.
    func synchronize(appState: AppState) async {
        self.appState = appState
        guard !appState.isDemo, appState.phase == .connected, let config = appState.config else { return }
        let generation = appState.accountGeneration
        adoptConnection(client: appState.client, config: config)
        let state = await NotificationEngine.readSystemState()
        guard generation == appState.accountGeneration, config == appState.config else { return }
        await proceed(permission: state)
    }

    /// 授权现读后的推进（synchronize 的可测缝）：钉测
    /// 直喂权限态验状态机，生产路径只从 synchronize 进
    func proceed(permission state: DevicePermissionState) async {
        permission = state
        guard state == .granted else {
            if state == .denied || state == .restricted {
                hasCurrentToken = false
                if let id = defaults.string(forKey: Self.installationKey).flatMap(UUID.init(uuidString:)), let connection {
                    let scope = binding
                    do {
                        if let appState {
                            try await appState.performAdmin { client, config in
                                try await remove(client, config, id)
                            }
                        } else {
                            try await remove(connection.client, connection.config, id)
                        }
                        guard binding == scope, permission == state else { return }
                        receipt = nil
                        defaults.removeObject(forKey: Self.installationKey)
                        phase = .idle
                    } catch {
                        guard binding == scope, permission == state else { return }
                        phase = .failed(.network(error.localizedDescription))
                    }
                }
            }
            if phase == .registering { phase = .idle }
            return
        }
        if phase == .registered, hasCurrentToken { phase = .uploadPending }
        if shouldAttemptRegistration {
            phase = .registering
            registerAction()
        }
        if hasCurrentToken { await uploadIfPossible() }
    }

    func adoptConnection(client: HermesClientProtocol, config: ServerConfig) {
        if let connection, connection.config != config { resetConnection() }
        connection = (client, config)
    }

    /// 终局失败（无权益／环境不明）不许每次回前台重撞系
    /// 统回调——同错重报只是噪声；其余态照常重试
    private var shouldAttemptRegistration: Bool {
        switch phase {
        case .idle, .registering, .uploadPending:
            return true
        case .registered:
            return false
        case .failed(let failure):
            switch failure {
            case .noEntitlement, .environmentUnknown:
                return false
            case .serverNotReady, .serverRejected,
                 .unauthorizedByServer, .network, .system:
                return true
            }
        }
    }

    // MARK: 系统回调入口（经转接盒跳回主隔离后到达）

    /// 令牌到手：编码→读环境→落快照→上送。环境读不出
    /// ＝不许上送（拿猜的环境登记是给服务端埋错令牌）
    func recordToken(_ data: Data) {
        guard permission != .denied, permission != .restricted else { return }
        let hex = PushTokenHex.encode(data)
        guard !hex.isEmpty else { return }
        guard let environment = environmentProvider() else {
            phase = .failed(.environmentUnknown)
            return
        }
        let snap = PushRegistrationSnapshot(
            tokenHex: hex,
            environment: environment,
            appVersion: Self.appVersion,
            updatedAt: Date()
        )
        let changed = snap.tokenHex != snapshot?.tokenHex
            || snap.environment != snapshot?.environment
        hasCurrentToken = true
        snapshot = snap
        persistSnapshot()
        if phase == .registered, !changed {
            return
        }
        phase = .uploadPending
        Task { await uploadIfPossible() }
    }

    /// 系统登记失败：原文只进诊断，呈现走 Core 分型 label
    func recordFailure(description: String) {
        ChatDiagTrace.record("推送登记系统回调失败：\(description)")
        phase = .failed(
            PushFailureClassifier.classify(
                systemErrorDescription: description
            )
        )
    }

    // MARK: 点按落点

    /// 冷启动等对应账号的主界面挂载，应用锁解除时再试。推送登记的网络同步
    /// 可以更早或更晚完成，不能把它当作聊天路由已就绪的信号。
    func bindRoutes(appState: AppState, isLocked: Bool) {
        self.appState = appState
        boundRouteGeneration = appState.accountGeneration
        consumePendingReply(isLocked: isLocked)
    }

    func handleRoute(_ route: PushNotificationRoute, replyScope: String? = nil) {
        pendingTap = .init(route: route, replyScope: replyScope)
        if replyScope != nil {
            consumePendingReply(isLocked: AppLockStore.shared.isLocked)
        } else if let router = appState?.router {
            dispatch(route, to: router)
        }
    }

    private func consumePendingReply(isLocked: Bool) {
        guard let tap = pendingTap, let scope = tap.replyScope,
              let appState, boundRouteGeneration == appState.accountGeneration,
              appState.phase == .connected else { return }
        // 在主隔离真正交给路由时复核。系统回调、解锁与切号之间都可能换账号。
        guard !appState.isDemo, appState.chatAccountID != nil,
              scope == ServerStorageScope.shared.activeHash else {
            pendingTap = nil
            return
        }
        guard !isLocked else { return }
        pendingTap = nil
        dispatch(tap.route, to: appState.router)
    }

    /// 点按落点分发：审批→枢纽审批段并开枢纽；
    /// 会话→pendingChatSessionID 真打开该会话；
    /// 动态→动态格（单帖定位/失败回动态页）。
    /// 全部走既有 AppRouter 通道，不另建第二套。
    private func dispatch(_ route: PushNotificationRoute, to router: AppRouter) {
        switch route {
        case .approval:
            router.requestHubDestination(.approvalHome)
            router.mainTabSwitchRequest = .chat
            router.hubOpenRequested = true
        case .session(let sessionID):
            router.requestHubDestination(.session(id: sessionID))
        case .feedPost(let id):
            router.requestHubDestination(.feedPost(id: id))
        case .feedHome:
            router.requestHubDestination(.feedHome)
        case .messages:
            router.mainTabSwitchRequest = .chat
            router.messageHistoryRequested = true
        case .none:
            break
        }
    }

    // MARK: 上送

    private func uploadIfPossible() async {
        let scope = binding
        guard uploadBinding != scope, phase != .registered, hasCurrentToken, let snap = snapshot else { return }
        guard let connection else {
            phase = .uploadPending
            return
        }
        uploadBinding = scope
        let body = PushTokenRegistrationBody(
            installationID: installation, deviceToken: snap.tokenHex, environment: snap.environment,
            bundleID: Self.bundleID, appVersion: Self.appVersion
        )
        defer {
            if uploadBinding == scope { uploadBinding = nil }
            if scope == binding, hasCurrentToken, snap.tokenHex != snapshot?.tokenHex || snap.environment != snapshot?.environment {
                phase = .uploadPending
                Task { await uploadIfPossible() }
            }
        }
        do {
            let response: PushTokenRegisteredResponse
            if let appState {
                response = try await appState.performAdmin { client, config in
                    try await upload(client, config, body)
                }
            } else {
                response = try await upload(connection.client, connection.config, body)
            }
            guard scope == binding, hasCurrentToken else { return }
            receipt = response
            phase = response.registered ? .registered : .failed(.serverRejected)
        } catch {
            guard scope == binding, hasCurrentToken else { return }
            switch error as? HermesError {
            case .pushEndpointNotReady: phase = .failed(.serverNotReady)
            case .apiKeyRejected, .sessionExpired, .unexpectedStatus(_, 401), .unexpectedStatus(_, 403),
                 .serverError(_, 401, _), .serverError(_, 403, _):
                phase = .failed(.unauthorizedByServer)
            case .unexpectedStatus(_, 410), .serverError(_, 410, _):
                defaults.removeObject(forKey: Self.installationKey)
                phase = .uploadPending
            case .unexpectedStatus, .serverError: phase = .failed(.serverRejected)
            default: phase = .failed(.network(error.localizedDescription))
            }
        }
    }

    private func persistSnapshot() {
        guard let snapshot,
              let data = try? JSONEncoder().encode(snapshot)
        else { return }
        defaults.set(data, forKey: Self.snapshotKey)
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String ?? "0"
    }

    private static var bundleID: String {
        Bundle.main.bundleIdentifier ?? "site.didichou.oneday"
    }
}
