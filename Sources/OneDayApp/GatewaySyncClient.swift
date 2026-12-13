import CoreFoundation
import Foundation
import os
import OneDayCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// WS canonical 连接层（一期同步 + 二期发送动词）：
/// /api/ws canonical authority 长连接。握手（每 socket 必发
/// client.hello 单往返声明能力并拿水位回放）、
/// sessions.changed 驱动名单同步、直播帧推进水位、
/// 断线 full-jitter 重连梯（0.3s 基、15s 封顶）。
/// 纯判定全在 OneDayCore.GatewaySyncCore，本类只管 socket。
@MainActor
@Observable
final class GatewaySyncClient {
    /// socket 活着（可收 sessions.changed 等广播）。
    private(set) var isConnected = false
    /// gateway.ready 帧到即 publish 就绪开放提交
    /// （hello 帧先行发出保首请求序，不等 hello
    /// 应答全套，GatewayHelloPolicy）。
    private(set) var isReady = false
    /// hello 重试耗尽的降级标记：socket 与就绪
    /// 保持，回放转快照对账，不关连接。
    private(set) var helloDegraded = false
    private(set) var sessionAuthority = false
    private(set) var sendUnsupported = false
    /// 最近一次断线/降级原因（界面常驻呈现用，
    /// 不许只写不读）。
    private(set) var lastError: String?
    /// 当前/最近一条连接的实例 ID（每次拨号新铸，
    /// 进 hello 帧与日志；关闭记录按它对账）。
    private(set) var currentConnectionInstanceID: String?
    /// 关闭/重连记录簿（最近 20 条）：closeCode＋
    /// 触发点，风暴定位的第一证据，不许只写日志
    /// 不留内存账。
    private(set) var connectionRecordBook = GatewayConnectionRecordBook()
    var lastCloseRecord: GatewayConnectionRecord? {
        connectionRecordBook.lastClose
    }
    private static let log = Logger(
        subsystem: "site.didichou.oneday", category: "gateway-sync")

    private func recordConnection(_ record: GatewayConnectionRecord) {
        if connectionRecordBook.append(record) {
            Self.log.info("\(record.logLine, privacy: .public)")
        }
    }

    private func recordReconnect(trigger: GatewayConnectionTrigger) {
        recordConnection(GatewayConnectionRecord(
            kind: .reconnect,
            instanceID: currentConnectionInstanceID ?? "none",
            closeCode: nil, trigger: trigger))
    }

    /// 统一关闭口：先记账（实例 ID＋closeCode＋触发
    /// 点）再 cancel。全仓 socket cancel 只许走这里，
    /// 不许裸 cancel 把死因吞掉。
    private func closeSocket(
        _ task: URLSessionWebSocketTask, instanceID: String?,
        trigger: GatewayConnectionTrigger
    ) {
        recordConnection(GatewayConnectionRecord(
            kind: .close, instanceID: instanceID ?? "none",
            closeCode: task.closeCode == .invalid
                ? nil : task.closeCode.rawValue,
            trigger: trigger))
        task.cancel(with: .goingAway, reason: nil)
    }

    private func closeCurrentSocket(trigger: GatewayConnectionTrigger) {
        guard let socket else { return }
        closeSocket(
            socket, instanceID: currentConnectionInstanceID,
            trigger: trigger)
    }

    /// 连接信号多播出口（整层替换第二层，照 HQ
    /// Broadcast）：旧 onX 单赋值回调族整删，消费端
    /// 自订过滤。canonical 事件另走 canonicalBroadcast。
    enum Signal: Sendable {
        case sessionsChanged(GatewaySessionsChangedGate.Verdict)
        case snapshotNeeded(String)
        case ready
        case cronRefresh(CronRefreshSignal)
        case serverRequest(String, GatewayOpenRequest)
        case promptEvent(CanonicalLiveEvent)
        case promptSnapshot(String, CanonicalSessionSnapshot)
        case openRequests(String, [GatewayOpenRequest], Int?)
        case discardTicket
    }
    enum CronRefreshSignal: Sendable, Equatable { case gatewayReady, changed }
    let signals = GatewayBroadcast<Signal>()
    let canonicalBroadcast = GatewayBroadcast<CanonicalLiveEvent>()
    /// 连接核 actor：seq 投递前设防离主线程串行判定。
    let connectionCore = GatewayConnectionCore()
    /// Test-only scripted canonical RPC responder. Production
    /// never sets it; when set, awaitConnectionReady/rpcOutcome use it
    /// instead of a socket so pump/approval tests exercise
    /// the real canonical verb layer without a server.
    var rpcResponderOverride:
        (@MainActor (String, [String: Any]) async -> RPCOutcome)?

    /// 测试注入镜像生产 socket 泵序：串行 await 同一
    /// handleFrame（旧版 spawn 无序 Task，seq 门下
    /// 1600 帧乱序停车、回放读空——382 定向红根因）。
    /// 注入后让拍给信号多播消费端落账再返回。
    func ingestFrameForTesting(_ root: [String: Any]) async {
        guard let data = try? JSONSerialization.data(
            withJSONObject: root) else { return }
        await handleFrame(data)
        await Task.yield()
        await Task.yield()
    }

    struct AttachedSession: Equatable {
        var storedID: String
        var runtimeID: String
        var generation: Int?
        var running: Bool
        var queueHeld: Bool
        var supportsQueueHold = false
        var pending: [CanonicalPendingAdmission] = []
        var lastSequence: Int?
        // Keep only the surface classification. The rest of info can include a private system prompt.
        var isLocalChat = false
        var hasActivitySnapshot = false
        var defaultModel: String?
        func redirectTarget(_ id: String?, run: RunLedgerEntry?) -> RunLedgerEntry? {
            BusySendPolicy.redirectTarget(
                target: id, session: storedID, generation: generation, running: running,
                queueHeld: queueHeld, pending: pending, run: run)
        }
        func pendingAdmission(
            admissionID: String?, submissionID: String?
        ) -> CanonicalPendingAdmission? {
            if let admissionID,
               let hit = pending.first(
                   where: { $0.admissionID == admissionID }) {
                return hit
            }
            guard let submissionID else { return nil }
            return pending.first { $0.submissionID == submissionID }
        }
    }
    private var attached: [String: AttachedSession] = [:]
    /// runtime 绑定缓存常驻（保活直发之2，照 HQ）：
    /// 绑过一次的 stored→runtime 映射跨断连保留，
    /// 重连后 submit 直接写帧、resume 异步补订阅，
    /// 不再每轮 resume 挡首投。只在 stop（切号/登出）
    /// 与服务端明确 not_found 时摘除。
    private var runtimeBindings: [String: AttachedSession] = [:]
    private func rememberBinding(_ session: AttachedSession) {
        attached[session.storedID] = session
        runtimeBindings[session.storedID] = session
    }
    @ObservationIgnored private var openingSessions: [String: (UUID, Task<AttachOutcome, Never>)] = [:]

    private func discardSessionBindings() {
        for (_, task) in openingSessions.values { task.cancel() }
        openingSessions.removeAll()
        attached.removeAll()
    }
    private static func hasActivitySnapshot(_ response: [String: Any], _ snapshot: CanonicalSessionSnapshot) -> Bool {
        response["running"] is Bool && response["queue_held"] is Bool &&
            (response["pending"] as? [Any])?.count == snapshot.pending.count
    }
    @ObservationIgnored private var eventBuffer: ArraySlice<CanonicalLiveEvent> = []
    @ObservationIgnored private var pendingBookSave: Task<Void, Never>?

    private var loopTask: Task<Void, Never>?
    let vaultPrompts = HermesVaultPrompts()
    private var socket: URLSessionWebSocketTask? {
        didSet {
            if oldValue !== socket { vaultPrompts.reset() }
        }
    }

    /// A response belongs exclusively to the issuing socket. No RPC retry, logs or outbox.
    var canSubmitVaultSecret: Bool {
        guard let socket, isReady, sessionAuthority else { return false }
        return (socket.currentRequest ?? socket.originalRequest)?.url?.scheme?.lowercased() == "wss"
    }

    func answerVault(_ prompt: HermesVaultRequest, storedID: String, token: UUID, value: String) async -> Bool {
        guard let socket, isReady, sessionAuthority, value.isEmpty || canSubmitVaultSecret,
              vaultPrompts.isCurrent(token: token, request: prompt, storedID: storedID),
              let session = await refreshSnapshot(storedSessionID: storedID), self.socket === socket,
              prompt.sessionID == session.runtimeID || prompt.sessionID == storedID,
              vaultPrompts.isCurrent(token: token, request: prompt, storedID: storedID),
              let data = try? JSONSerialization.data(withJSONObject: [
                  "jsonrpc": "2.0", "id": prompt.id, "result": ["value": value]
              ]),
              vaultPrompts.take(prompt, storedID: storedID, submitting: value.isEmpty ? nil : token)
        else { return false }
        let sent: Bool
        do {
            try await socket.send(.string(String(decoding: data, as: UTF8.self)))
            sent = self.socket === socket && isReady && sessionAuthority
                && attached[storedID]?.runtimeID == session.runtimeID
        } catch { sent = false }
        if !value.isEmpty {
            vaultPrompts.completeSubmission(token: token, storedID: storedID, sent: sent)
        }
        return sent
    }

    private func restoreVaultPrompts(_ result: [String: Any], session: AttachedSession, prior: Set<UUID> = []) {
        guard let frames = result["open_requests"] as? [[String: Any]] else { return }
        let open = frames.compactMap(HermesVaultRequest.init(frame:)).filter {
            $0.sessionID == session.storedID || $0.sessionID == session.runtimeID
        }
        vaultPrompts.reconcile(prior: prior, with: open, storedID: session.storedID)
        for frame in frames {
            guard let request = HermesVaultRequest(frame: frame),
                  request.sessionID == session.runtimeID || request.sessionID == session.storedID else { continue }
            vaultPrompts.offer(request, storedID: session.storedID)
        }
    }
    private var book = GatewayWatermarkBook()
    func replayEpoch(for sessionID: String) -> String { book.marks[sessionID]?.epoch ?? "" }
    private var gate = GatewaySessionsChangedGate()
    private var bookKey: String?
    // Persist outstanding history repairs per server/account independently of live watermarks.
    private var snapshotTickets: [String: UUID] = [:]
    private var snapshotMarks: [String: GatewayWatermark] = [:]
    private var snapshotPlans: [String: GatewayRecoveryPlan] = [:]

    func snapshotTicket(for sessionID: String) -> UUID? { snapshotTickets[sessionID] }

    func requestSnapshot(_ sessionID: String, mark: GatewayWatermark? = nil,
                         plan: GatewayRecoveryPlan? = nil) {
        guard !sessionID.isEmpty else { return }
        snapshotTickets[sessionID] = UUID()
        snapshotMarks[sessionID] = mark
        snapshotPlans[sessionID] = plan
        if let bookKey { UserDefaults.standard.set(Array(snapshotTickets.keys), forKey: bookKey + ".repairs") }
        signals.yield(.snapshotNeeded(sessionID))
    }

    @discardableResult
    func snapshotPersisted(_ sessionID: String, ticket: UUID) -> Bool {
        guard snapshotTickets[sessionID] == ticket else { return false }
        snapshotTickets[sessionID] = nil
        let recovery = snapshotPlans.removeValue(forKey: sessionID)
        if let mark = snapshotMarks.removeValue(forKey: sessionID) {
            book.record(sessionID: sessionID, seq: mark.seq, epoch: mark.epoch)
            saveBook()
        }
        if let bookKey { UserDefaults.standard.set(Array(snapshotTickets.keys), forKey: bookKey + ".repairs") }
        guard let socket, isReady, sessionAuthority else { return true }
        Task { @MainActor [weak self] in
            guard let self, self.socket === socket else { return }
            let tail = await self.eventsSince(sessionID: sessionID, task: socket)
            guard self.socket === socket, self.snapshotTickets[sessionID] == nil else { return }
            // Keep the attempt count across asynchronous history writes.
            var plan = recovery ?? GatewayRecoveryPlan()
            plan.snapshotFinished(ok: true)
            plan.tailFinished(tail)
            await self.driveRecovery(plan: &plan, sessionID: sessionID, firstDecision: tail, task: socket)
        }
        return true
    }
    private var nextID = 1
    /// 等回帧的请求：id → 续体（hello / events.since）。
    private var pending: [Int: CheckedContinuation<GatewayRPCResultBox?, Never>] = [:]
    /// 回帧先于续体登记到达时的暂存（id → result，nil=error 帧）
    private var earlyResults: [Int: GatewayRPCResultBox] = [:]
    private var backgroundGraceTask: Task<Void, Never>?
    // 重连治本状态（抄 HQ GatewayConnection）：
    // attempt 阶梯档、everReady、stableOpen 起点、
    // 拨号代次/起点、backgroundClosed/networkUp
    // mayDial 闸、publish 等待者、退避唤醒续体。
    private var attempt = 0
    private var everReady = false
    private var socketOpenedAt: Date?
    private var dialStartedAt: Date?
    private var dialEpoch = 0
    private var lastDialFailedAt: Date?
    private var lastCallerDialAt: Date?
    /// 路径重连防抖门（15 秒至多一次，窗内合并
    /// 尾触发）与尾触发任务。
    private var pathRedialGate = GatewayPathRedialGate()
    private var pathRedialTask: Task<Void, Never>?
    /// 尾触发已合并排期：窗末前循环停泊，lost
    /// 唤醒的循环不许按 minRedial/退避在窗内
    /// 自行重拨（门只挡触发入口挡不住循环）。
    private var pathRedialDeferred = false
    /// 入站判死计数（静默 45 秒 + 连 miss 3 次才
    /// 判死；入站帧/pong 清零）。
    private var liveness = GatewayLivenessTracker()
    private var foregroundGate = GatewayBackgroundPolicy.ReturnGate()
    private(set) var resumingAfterPause = false
    private(set) var retryNoticeDue = false
    @ObservationIgnored private var retryNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var healthCheck: Task<Void, Never>?
    private var backgroundClosed = false
    private(set) var networkUp = true
    /// Deadline of the current backoff. A manual wake or path change invalidates it.
    private(set) var nextRetryAt: Date?
    private var lastInboundAt: Date?
    private var readyWaiters:
        [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var loopWakeContinuation:
        CheckedContinuation<Void, Never>?
    private var loopWakeToken: UUID?
    private var helloTask: Task<Void, Never>?
    #if canImport(UIKit)
    private var backgroundLease: UUID?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #endif

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String ?? "0"
    }

    // MARK: - 生命周期

    /// 连上后启动（单连接复用防风暴）：同账号循环已
    /// 在跑（就绪/拨号中/退避中）一律复用，绝不
    /// stop/start 硬重启——2026-12-12 回前台 9 次铸
    /// 票 8 条 WS 的风暴源就是各触发点各起一条。
    /// 退避中想提前拨走 awaitConnectionReady 的 callerWantsSocket
    /// （5 秒节流，抄 HQ），不在 start 里乱踢。
    func start(
        config: ServerConfig,
        accountID: String,
        ticket: @escaping () async throws -> String
    ) {
        // 水位按实例+账号隔离：同服切号不许共用
        // hello 水位（旧号 seq 会让新号回放误判截断）
        let key = "gatewayWatermarks.\(config.canonicalAddress)"
            + ".\(accountID)"
        if loopTask != nil, bookKey == key { return }
        stop()
        bookKey = key
        loadBook()
        for sessionID in UserDefaults.standard.stringArray(forKey: key + ".repairs") ?? [] {
            snapshotTickets[sessionID] = UUID()
        }
        loopTask = Task { [weak self] in
            await self?.runLoop(config: config, ticket: ticket)
        }
    }

    func stop() {
        if pendingBookSave != nil { saveBook() }
        dialEpoch += 1
        loopTask?.cancel()
        loopTask = nil
        backgroundGraceTask?.cancel()
        backgroundGraceTask = nil
        helloTask?.cancel()
        helloTask = nil
        endBackgroundTask()
        closeCurrentSocket(trigger: .explicitStop)
        socket = nil
        isConnected = false
        isReady = false
        helloDegraded = false
        sessionAuthority = false
        sendUnsupported = false
        lastError = nil
        lastDialFailedAt = nil
        lastCallerDialAt = nil
        pathRedialTask?.cancel()
        pathRedialTask = nil
        pathRedialDeferred = false
        pathRedialGate.reset()
        liveness = GatewayLivenessTracker()
        foregroundGate = .init()
        resumingAfterPause = false
        clearRetryNotice()
        healthCheck?.cancel()
        healthCheck = nil
        signals.yield(.discardTicket)
        attempt = 0
        everReady = false
        socketOpenedAt = nil
        dialStartedAt = nil
        backgroundClosed = false
        discardSessionBindings()
        runtimeBindings.removeAll()
        // 切号/切实例隔离：上一实例的事件缓冲不许
        // 带进新连接——存量 id 同形（oneday-main-*）
        // 时旧帧会被回放进新账号的轮次
        eventBuffer = []
        bookKey = nil
        book = GatewayWatermarkBook()
        gate = GatewaySessionsChangedGate()
        snapshotTickets = [:]
        snapshotMarks = [:]
        snapshotPlans = [:]
        earlyResults = [:]
        failAllPending()
        finishAllStreams()
        wakeReadyWaiters(false)
        wakeLoop()
    }

    /// 发送等连接（抄 HQ waitPublished）：续体挂起等
    /// publish，上限默认 60 秒，连接一恢复即唤醒在
    /// 同一次调用里发出——删旧 8 秒轮询干等→停泊→
    /// 固定 15 秒钟主路径。已知必死（后台已关/路径
    /// 不可达）立即返回 false 不干等。
    func awaitConnectionReady(seconds: Double = 60) async -> Bool {
        if sendUnsupported { return false }
        if rpcResponderOverride != nil { return true }
        if isReady { return true }
        if backgroundClosed || !networkUp
            || sendUnsupported { return false }
        callerWantsSocket()
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                if isReady {
                    cont.resume(returning: true)
                    return
                }
                if backgroundClosed || !networkUp
                    || sendUnsupported
                    || Task.isCancelled {
                    cont.resume(returning: false)
                    return
                }
                readyWaiters[id] = cont
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(seconds))
                    await self?.expireReadyWaiter(id)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.expireReadyWaiter(id)
            }
        }
    }

    /// 打字预热（保活直发补充）：输入框有字即确保
    /// 连接活着、会话绑好，恢复成本在打字阶段付，
    /// 点发送只写帧。幂等单飞：已就绪且已绑零动作；
    /// 未就绪踢快拨，就绪后 attachOutcome 单飞 resume。
    func prewarm(storedSessionID: String?) {
        guard loopTask != nil, !sendUnsupported else { return }
        if isReady {
            if let storedSessionID, attached[storedSessionID] == nil {
                Task { [weak self] in
                    _ = await self?.attachOutcome(
                        storedSessionID: storedSessionID)
                }
            }
            return
        }
        callerWantsSocket()
        guard let storedSessionID else { return }
        Task { [weak self] in
            guard let self, await self.awaitConnectionReady(seconds: 30)
            else { return }
            _ = await self.attachOutcome(
                storedSessionID: storedSessionID)
        }
    }

    private func expireReadyWaiter(_ id: UUID) {
        readyWaiters.removeValue(forKey: id)?
            .resume(returning: isReady)
    }

    private func wakeReadyWaiters(_ value: Bool) {
        let waiters = readyWaiters
        readyWaiters = [:]
        for cont in waiters.values {
            cont.resume(returning: value)
        }
    }

    /// ready 帧到即 publish 就绪（七件之3）：authority
    /// 双真即开放提交，不等 hello 应答全套。调用方
    /// connectOnce 先把 hello 帧发上 socket 再调本
    /// 函数，首请求序不破、提交不抢跑 hello。
    /// authority 缺失仍不开放（sendUnsupported）。
    @discardableResult
    func acceptReady(_ ready: GatewayReadyFrame) -> Bool {
        sessionAuthority = ready.sessionAuthority && ready.resumedHandshake
        sendUnsupported = !sessionAuthority
        if !sessionAuthority {
            isConnected = false
            isReady = false
            lastError = "服务器未启用新版会话协议，消息已保留待发"
            wakeReadyWaiters(false)
            return false
        }
        publishReady()
        return true
    }

    private func publishReady() {
        guard sessionAuthority else { return }
        if socketOpenedAt == nil { socketOpenedAt = Date() }
        everReady = true
        resumingAfterPause = false
        lastDialFailedAt = nil
        clearRetryNotice()
        sendUnsupported = false
        helloDegraded = false
        isReady = true
        lastError = nil
        wakeReadyWaiters(true)
        let seedBook = book
        Task { await connectionCore.seed(book: seedBook) }
        for id in Array(snapshotTickets.keys) { signals.yield(.snapshotNeeded(id)) }
        signals.yield(.ready)
        signals.yield(.cronRefresh(.gatewayReady))
    }

    /// 有调用方在等 socket（抄 HQ callerWantsSocket）：
    /// 退避中提前拨，快拨下限 200ms（保活直发之5），
    /// 单连接复用防风暴，不再固定 5 秒节流垫高恢复。
    private func callerWantsSocket() {
        guard loopTask != nil, !isReady,
              !backgroundClosed, networkUp else { return }
        if socket != nil { return }
        let now = Date()
        if let last = lastCallerDialAt,
           now.timeIntervalSince(last) < GatewayReconnectLadder.minRedialSeconds { return }
        lastCallerDialAt = now
        recordReconnect(trigger: .callerWantsSocket)
        wakeLoop()
    }

    /// 立即重拨（抄 HQ reconnectNow）：打断退避睡眠；
    /// forced 且曾就绪过则阶梯清零。拨号在途复用
    /// 同一记（单连接），冻结超 40 秒的拨号丢弃重拨
    /// （后台挂起残局，抄 HQ frozenDial）。
    func reconnectNow(
        forced: Bool,
        trigger: GatewayConnectionTrigger = .reconnectNow
    ) {
        // Only AppState can start a loop with the active account. Network
        // callbacks may wake a parked loop but cannot revive a signed-out one.
        guard loopTask != nil else { return }
        pathRedialTask?.cancel()
        pathRedialTask = nil
        pathRedialDeferred = false
        if forced, everReady { attempt = 0 }
        guard !backgroundClosed, networkUp else { return }
        if isReady, isConnected { return }
        if socket != nil || dialStartedAt != nil {
            if let started = dialStartedAt,
               Date().timeIntervalSince(started) > 40 {
                recordReconnect(trigger: trigger)
                abandonDial(trigger: .frozenDial)
            }
            return
        }
        recordReconnect(trigger: trigger)
        wakeLoop()
    }

    /// 放弃在途拨号（路径全换/冻结拨号）：代次 +1
    /// 使迟到的票据/帧作废，cancel socket 解开泵，
    /// 唤醒循环立即重拨，不等票据超时。
    private func abandonDial(trigger: GatewayConnectionTrigger) {
        if pendingBookSave != nil { saveBook() }
        dialEpoch += 1
        dialStartedAt = nil
        socketOpenedAt = nil
        discardSessionBindings()
        helloTask?.cancel()
        helloTask = nil
        healthCheck?.cancel()
        healthCheck = nil
        signals.yield(.discardTicket)
        closeCurrentSocket(trigger: trigger)
        socket = nil
        isConnected = false
        isReady = false
        helloDegraded = false
        liveness = GatewayLivenessTracker()
        sessionAuthority = false
        failAllPending()
        finishAllStreams()
        wakeLoop()
    }

    /// 路径重连防抖申请（七件之2）：15 秒至多一次，
    /// 窗内触发合并成窗末一次尾触发，不丢弃——
    /// lost 后 restored 被窗挡住时尾触发唤醒停泊
    /// 循环，不许死等下一次外部事件。
    private func admitPathRedial() -> Bool {
        if pathRedialGate.admit(now: Date()) { return true }
        schedulePathRedial()
        return false
    }

    private func schedulePathRedial() {
        guard let fireAt = pathRedialGate.nextAdmissibleAt
        else { return }
        pathRedialDeferred = true
        nextRetryAt = nil
        guard pathRedialTask == nil else { return }
        pathRedialTask = Task { [weak self] in
            let delay = max(0, fireAt.timeIntervalSinceNow)
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.fireDeferredPathRedial()
        }
    }

    /// 窗末尾触发：到点重估状态——已健康就绪只
    /// verify 不杀连接，在途拨号/半死 socket 换拨，
    /// 停泊循环唤醒重拨。网络又断/已停则作废
    /// （下一次 restored 重新申请）。
    private func fireDeferredPathRedial() {
        pathRedialTask = nil
        pathRedialDeferred = false
        guard loopTask != nil, networkUp, !backgroundClosed
        else { return }
        guard pathRedialGate.admit(now: Date()) else {
            schedulePathRedial()
            return
        }
        if isReady, isConnected, let socket {
            verifyConnection(
                socket,
                timeout: GatewayLivenessTracker.pongTimeoutSeconds)
        } else if socket != nil || dialStartedAt != nil {
            if everReady { attempt = 0 }
            abandonDial(trigger: .pathDeferredRedial)
        } else {
            reconnectNow(forced: true, trigger: .pathDeferredRedial)
        }
    }

    /// 网络路径四分类处置（抄 HQ）：lost 关 socket
    /// 停拨并唤醒等待者立即失败；restored/replaced/
    /// verify 无 socket 三类重连触发一律过 15 秒
    /// 防抖门（窗内合并尾触发）；verify 有 socket
    /// ping 验活、活着保留连接、单 miss 不判死。
    func handlePathChange(_ change: GatewayPathChange) {
        switch change {
        case .none:
            return
        case .lost:
            clearRetryNotice()
            networkUp = false
            lastError = "与服务器的连接已断开，正在重连"
            pathRedialTask?.cancel()
            pathRedialTask = nil
            pathRedialDeferred = false
            abandonDial(trigger: .pathLost)
            wakeReadyWaiters(false)
        case .restored:
            networkUp = true
            guard admitPathRedial() else { return }
            reconnectNow(forced: true, trigger: .pathRestored)
        case .replaced:
            networkUp = true
            guard admitPathRedial() else { return }
            // 保活直发之1：健康常驻连接不许因路径变化
            // 主动关（轮次间 code1000/1001 自关根源）；
            // 先 ping 验活，判死门（静默45+连miss3）
            // 定案才关。无健康 socket 才换拨。
            if isReady, isConnected, let socket {
                verifyConnection(
                    socket,
                    timeout: GatewayLivenessTracker.pongTimeoutSeconds)
                return
            }
            if everReady { attempt = 0 }
            abandonDial(trigger: .pathReplaced)
        case .verify:
            networkUp = true
            guard let socket, isConnected else {
                if admitPathRedial() {
                    reconnectNow(forced: true, trigger: .pathVerify)
                }
                return
            }
            verifyConnection(
                socket,
                timeout: GatewayLivenessTracker.pongTimeoutSeconds)
        }
    }

    /// 真实断线只起一个提示计时器。重试次数和退避截止时间的变化不重置它。
    private func scheduleRetryNotice() {
        guard !foregroundGate.backgrounded, networkUp, !isReady, !retryNoticeDue, retryNoticeTask == nil else { return }
        retryNoticeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(GatewayBackgroundPolicy.retryBannerDelay)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.retryNoticeTask = nil
            self.retryNoticeDue = !self.isReady && self.networkUp && !self.foregroundGate.backgrounded
        }
    }

    private func clearRetryNotice() {
        retryNoticeTask?.cancel()
        retryNoticeTask = nil
        retryNoticeDue = false
    }

    func enterBackground() {
        guard loopTask != nil, !foregroundGate.backgrounded else { return }
        if pendingBookSave != nil { saveBook() }
        foregroundGate.enterBackground()
        clearRetryNotice()
        healthCheck?.cancel()
        healthCheck = nil
        #if canImport(UIKit)
        let lease = UUID()
        backgroundLease = lease
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "gateway-grace") { [weak self] in
            Task { @MainActor [weak self] in
                guard self?.backgroundLease == lease else { return }
                self?.pauseForBackground()
            }
        }
        if backgroundTaskID == .invalid { pauseForBackground(); return }
        #endif
        backgroundGraceTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(GatewayBackgroundPolicy.graceSeconds)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.pauseForBackground()
        }
    }

    /// 正常休眠不计为失败。提前到期和正常到期共用同一次收尾。
    func pauseForBackground() {
        guard !backgroundClosed, foregroundGate.backgrounded else { return }
        backgroundClosed = true
        backgroundGraceTask?.cancel()
        backgroundGraceTask = nil
        lastDialFailedAt = nil
        lastError = nil
        attempt = 0
        abandonDial(trigger: .backgroundPause)
        // Retire idle pooled connections only after the grace window, as in HQ.
        // flush leaves credentials, cookies, and in-flight requests intact.
        OneDayHTTPTransport.shared.immediateSession.flush {}
        OneDayHTTPTransport.shared.standardSession.flush {}
        wakeReadyWaiters(false)
        endBackgroundTask()
    }

    /// willEnterForeground 先唤醒，scenePhase.active 仅作兜底。
    func enterForeground() {
        guard loopTask != nil, foregroundGate.takeReturn() else { return }
        backgroundGraceTask?.cancel()
        backgroundGraceTask = nil
        endBackgroundTask()
        resumingAfterPause = backgroundClosed
        backgroundClosed = false
        if !isConnected || !isReady {
            reconnectNow(forced: true, trigger: .enterForeground)
            if lastError != nil { scheduleRetryNotice() }
        } else if let socket {
            verifyConnection(socket, timeout: 5)
        }
    }

    private func probe(_ task: URLSessionWebSocketTask, timeout: Double) async -> Bool {
        let before = lastInboundAt
        let pong = await Self.ping(task, timeout: timeout)
        return GatewayBackgroundPolicy.connectionIsAlive(pong: pong, before: before, after: lastInboundAt)
    }

    /// 探活结果入账（七件之1）：pong/入站帧清零
    /// miss 并刷新静默时钟；miss 只计数，静默满
    /// 45 秒且连 miss 3 次才返回判死。单 miss
    /// 判死旧口径整删（verify/回前台/心跳同门）。
    private func noteProbeResult(alive: Bool) -> Bool {
        if alive {
            liveness.notePong()
            lastInboundAt = Date()
            return false
        }
        let silence = lastInboundAt.map {
            Date().timeIntervalSince($0)
        } ?? 0
        return liveness.noteMiss(silenceSeconds: silence)
    }

    private func verifyConnection(_ task: URLSessionWebSocketTask, timeout: Double) {
        guard healthCheck == nil, !foregroundGate.backgrounded else { return }
        healthCheck = Task { [weak self] in
            guard let self else { return }
            let alive = await self.probe(task, timeout: timeout)
            guard !Task.isCancelled, self.socket === task else { return }
            self.healthCheck = nil
            guard self.noteProbeResult(alive: alive) else { return }
            self.lastError = "与服务器的连接已断开，正在重连"
            self.closeSocket(
                task, instanceID: self.currentConnectionInstanceID,
                trigger: .verifyFailed)
        }
    }

    private func endBackgroundTask() {
        #if canImport(UIKit)
        backgroundLease = nil
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
        #endif
    }

    // MARK: - 连接循环

    /// mayDial 闸（抄 HQ）：后台已关/路径不可达时
    /// 循环停泊等唤醒，不拨号、不爬梯、不烧票据。
    private var mayDial: Bool {
        !backgroundClosed && networkUp && !pathRedialDeferred
    }

    private func runLoop(
        config: ServerConfig,
        ticket: @escaping () async throws -> String
    ) async {
        while !Task.isCancelled {
            if !mayDial {
                await parkLoop()
                continue
            }
            // minRedial 地板：上次拨号失败后至少隔
            // 1 秒（与退避重叠计，唤醒也不许击穿）
            if let failed = lastDialFailedAt {
                let wait = GatewayReconnectLadder
                    .minRedialSeconds
                    - Date().timeIntervalSince(failed)
                if wait > 0 {
                    await sleepLoop(seconds: wait)
                    continue
                }
            }
            dialStartedAt = Date()
            let epoch = dialEpoch
            do {
                try await connectOnce(
                    config: config, ticket: ticket, epoch: epoch)
            } catch {
                if Task.isCancelled { break }
                // 主动休眠、换网或废弃握手使旧代失效。不能记为失败或令新连接等待退避。
                guard epoch == dialEpoch else { continue }
                // 泵退出已写明人话原因时不覆盖成系统英文
                if lastError == nil
                    || (error as? URLError)?.code
                        != .networkConnectionLost {
                    lastError = error.localizedDescription
                }
            }
            guard !Task.isCancelled, epoch == dialEpoch else { continue }
            resumingAfterPause = false
            healthCheck?.cancel()
            healthCheck = nil
            // stableOpen 重置（抄 HQ）：开满 5 秒断开
            // 阶梯清零；接上即死继续爬梯。旧口径
            // attempt 永不重置整删。
            let openedSeconds = socketOpenedAt.map {
                Date().timeIntervalSince($0)
            }
            let delayAttempt = (openedSeconds ?? 0)
                >= GatewayReconnectLadder.stableOpenSeconds
                ? 0 : attempt
            attempt = GatewayReconnectLadder.nextAttempt(
                attempt: attempt, openedSeconds: openedSeconds)
            lastDialFailedAt = Date()
            dialStartedAt = nil
            socketOpenedAt = nil
            isConnected = false
            isReady = false
            helloDegraded = false
            liveness = GatewayLivenessTracker()
            sessionAuthority = false
            socket = nil
            discardSessionBindings()
            helloTask?.cancel()
            helloTask = nil
            failAllPending()
            finishAllStreams()
            if Task.isCancelled { break }
            if !mayDial { continue }
            scheduleRetryNotice()
            if sendUnsupported {
                // A new ticket won't add authority support. Keep the error
                // visible while allowing manual reconnect or an upgrade.
                await sleepLoop(seconds: 60)
                continue
            }
            let delay = GatewayReconnectLadder.delay(
                attempt: delayAttempt,
                random01: Double.random(in: 0...1)
            )
            if delay > 0 {
                recordReconnect(trigger: .runLoopBackoff)
                await sleepLoop(seconds: delay)
            }
        }
    }

    /// 退避/停泊睡眠：可被 reconnectNow/路径恢复/
    /// 回前台打断（抄 HQ retryTask 可取消），不再
    /// Task.sleep 睡满为止。
    private func sleepLoop(seconds: Double) async {
        let token = UUID()
        let earliest = lastDialFailedAt?.addingTimeInterval(GatewayReconnectLadder.minRedialSeconds)
        nextRetryAt = max(earliest ?? .distantPast, Date().addingTimeInterval(seconds))
        await withCheckedContinuation { cont in
            loopWakeToken = token
            loopWakeContinuation = cont
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                await self?.fireLoopWake(token: token)
            }
        }
    }

    private func parkLoop() async {
        nextRetryAt = nil
        let token = UUID()
        await withCheckedContinuation { cont in
            loopWakeToken = token
            loopWakeContinuation = cont
        }
    }

    private func fireLoopWake(token: UUID) {
        guard loopWakeToken == token else { return }
        wakeLoop()
    }

    private func wakeLoop() {
        nextRetryAt = nil
        loopWakeToken = nil
        let cont = loopWakeContinuation
        loopWakeContinuation = nil
        cont?.resume()
    }

    private func connectOnce(
        config: ServerConfig,
        ticket: () async throws -> String,
        epoch: Int
    ) async throws {
        let wsTicket = try await ticket()
        guard epoch == dialEpoch, mayDial else {
            throw URLError(.cancelled)
        }
        guard var comps = URLComponents(
            url: config.endpoint("/api/ws"),
            resolvingAgainstBaseURL: false
        ) else { throw URLError(.badURL) }
        if comps.scheme == "https" { comps.scheme = "wss" }
        if comps.scheme == "http" { comps.scheme = "ws" }
        guard let url = comps.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        // canonical 方言 + 一次性票据子协议（零期真实例实证形态）
        request.setValue(
            "hermes-gateway-v1, hermes-gateway-ticket.\(wsTicket)",
            forHTTPHeaderField: "Sec-WebSocket-Protocol"
        )
        let task = URLSession.shared.webSocketTask(with: request)
        // 每次拨号铸新实例 ID：hello 帧、日志、关闭
        // 记录三处同 ID，风暴按 ID 计数定位。
        let instanceID = GatewayHandshake.newConnectionInstanceID()
        currentConnectionInstanceID = instanceID
        socket = task
        task.resume()
        defer {
            self.closeSocket(
                task, instanceID: instanceID, trigger: .connectEnded)
        }

        // 首帧 gateway.ready：判 authority 只认它。
        // 首帧等待有界（10 秒）：超时 cancel socket、
        // 写人话原因后抛错进重连梯
        let readyData: Data
        do {
            readyData = try await receiveData(
                task, timeout: 10, instanceID: instanceID)
        } catch {
            if socket === task {
                lastError = "与服务器的连接建立超时，正在重连"
            }
            closeSocket(
                task, instanceID: instanceID, trigger: .readyTimeout)
            throw URLError(.networkConnectionLost)
        }
        guard epoch == dialEpoch else {
            throw URLError(.cancelled)
        }
        guard let ready = GatewayReadyFrame.parse(readyData) else {
            throw URLError(.cannotParseResponse)
        }
        // authority 缺失不发 hello、不 publish（旧
        // sendUnsupported 降级保留）；双真才走就绪门。
        guard ready.sessionAuthority, ready.resumedHandshake else {
            acceptReady(ready)
            return
        }
        socketOpenedAt = Date()
        lastInboundAt = Date()
        liveness = GatewayLivenessTracker()
        // client.hello must be the first request. It already contains the
        // client capabilities and the per-session replay cursors.
        let helloID = claimID()
        guard let helloFrame = GatewayHandshake.requestFrame(
            id: helloID,
            method: "client.hello",
            params: GatewayHandshake.helloParams(
                appVersion: Self.appVersion,
                book: book,
                replayEpoch: ready.replayEpoch,
                connectionInstanceID: instanceID
            )
        ) else { throw URLError(.cannotParseResponse) }
        // 接收泵先起：处理直播帧并分发回帧；泵退出
        // 即唤醒全部等待者，hello 等待不死锁。
        let pump = Task { [weak self] in
            await self?.receivePump(task, instanceID: instanceID)
        }
        defer { pump.cancel() }
        let heartbeat = Task { [weak self] in
            await self?.heartbeatLoop(task, instanceID: instanceID)
        }
        defer { heartbeat.cancel() }
        isConnected = true
        Self.log.info(
            "gateway.hello instance=\(instanceID, privacy: .public)")
        // 保活直发之3（照 HQ）：ready 同栈 publish，
        // hello fire-and-forget 异步发+收，replay 不挡
        // 首投；hello 失败只同 socket 重试/降级，
        // 绝不杀连接。旧口径（hello 帧上 socket 才
        // publish）整删。
        acceptReady(ready)
        helloTask = Task { [weak self] in
            await self?.runHello(
                firstID: helloID, firstFrame: helloFrame,
                ready: ready,
                task: task, epoch: epoch,
                instanceID: instanceID)
        }
        await pump.value
        throw URLError(.networkConnectionLost)
    }

    /// hello 应答异步收口（七件之3）：成功恢复
    /// open_requests 元数据并 applyHello 回放；
    /// 超时/拒绝/不可解析在同 socket 上按
    /// GatewayHelloPolicy 重试，耗尽置 helloDegraded
    /// 并把 hello 游标会话转快照对账——全程不关
    /// 连接、不撤就绪。socket 已换代/任务取消即停，
    /// 不污染新连接的降级标记。
    private func runHello(
        firstID: Int, firstFrame: String,
        ready: GatewayReadyFrame,
        task: URLSessionWebSocketTask, epoch: Int,
        instanceID: String
    ) async {
        var attempt = 1
        var helloID = firstID
        do {
            try await task.send(.string(firstFrame))
        } catch {
            if socket === task { helloDegraded = true }
            return
        }
        guard socket === task, epoch == dialEpoch,
              !Task.isCancelled else { return }
        while true {
            let box = await awaitResult(
                id: helloID,
                timeout: GatewayHelloPolicy.resultTimeoutSeconds)
            guard !Task.isCancelled, socket === task,
                  epoch == dialEpoch else { return }
            if let result = box?.dict,
               let hello = GatewayHelloResult.parse(result: result) {
                helloDegraded = false
                // Hermes 把可重放请求放在 hello 顶层。这里仅恢复成功会话的元数据，
                // 答复前重新读取权威快照，绝不将历史气泡当成一张新请求。
                let liveIDs = Set(hello.windows.filter { $0.error == nil }.map(\.sessionID))
                if let frames = result["open_requests"] as? [[String: Any]] {
                    for request in frames.compactMap(HermesVaultRequest.init(frame:)) where liveIDs.contains(request.sessionID) {
                        vaultPrompts.offer(request, storedID: request.sessionID)
                    }
                }
                await applyHello(hello, task: task)
                return
            }
            guard GatewayHelloPolicy.shouldRetry(
                afterAttempt: attempt) else {
                helloDegraded = true
                for sessionID in book.helloWatermarks.keys {
                    requestSnapshot(sessionID)
                }
                return
            }
            try? await Task.sleep(for: .seconds(
                GatewayHelloPolicy.retryDelaySeconds(
                    afterAttempt: attempt)))
            guard !Task.isCancelled, socket === task,
                  epoch == dialEpoch else { return }
            attempt += 1
            helloID = claimID()
            guard let frame = GatewayHandshake.requestFrame(
                id: helloID,
                method: "client.hello",
                params: GatewayHandshake.helloParams(
                    appVersion: Self.appVersion,
                    book: book,
                    replayEpoch: ready.replayEpoch,
                    connectionInstanceID: instanceID)
            ) else {
                helloDegraded = true
                return
            }
            do {
                try await task.send(.string(frame))
            } catch {
                // 发送失败是 socket 本体故障：泵退出与
                // 判死门收口进重连梯，这里不杀连接。
                if socket === task { helloDegraded = true }
                return
            }
        }
    }

    private func receivePump(
        _ task: URLSessionWebSocketTask, instanceID: String
    ) async {
        while !Task.isCancelled {
            do {
                let data = try await receiveData(task)
                guard socket === task, !Task.isCancelled else { return }
                await handleFrame(data)
            } catch {
                break
            }
        }
        // 对端 close/传输断开先记账：closeCode 原样
        // 落簿（本地已记根因时只回填 code 不覆盖）。
        recordConnection(GatewayConnectionRecord(
            kind: .close, instanceID: instanceID,
            closeCode: task.closeCode == .invalid
                ? nil : task.closeCode.rawValue,
            trigger: .peerOrTransportClose))
        // close（哪怕 code=1000）也算断：立即唤醒全部
        // 等待者（hello/RPC 秒级判失败，不等超时）、
        // 关发送门、写明原因供界面呈现；runLoop 随即
        // 进重连梯。旧泵退出不许清新连接的旗。
        guard socket === task else { return }
        isConnected = false
        isReady = false
        helloDegraded = false
        if !Task.isCancelled {
            lastError = "与服务器的连接已断开，正在重连"
        }
        failAllPending()
        finishAllStreams()
    }

    /// 心跳环（七件之1，照 HQ 放宽）：有入站流量
    /// 免 ping；流式生成中（attached running）静默
    /// 5 秒 ping、空闲静默 15 秒 ping，pong 上限
    /// 7 秒。判死统一过 GatewayLivenessTracker：
    /// 入站静默满 45 秒且连 miss 3 次才 cancel
    /// socket 触发 pump 退出进重连梯；单 miss 不
    /// 判死，后续入站帧/pong 清零计数。旧口径
    /// （空闲 20 秒 ping 单 miss 判死、流式本地
    /// misses 与 verify 各算各的）整删。
    private func heartbeatLoop(
        _ task: URLSessionWebSocketTask, instanceID: String
    ) async {
        while !Task.isCancelled, socket === task {
            // 精确到期定时（照 HQ）：睡到 ping 到期点，
            // 删固定 5s 轮询环（720 次/小时唤醒）。
            let streamingNow = attached.values.contains { $0.running }
            let delay = GatewayLivenessTracker.nextPingDelay(
                silenceSeconds: Date().timeIntervalSince(
                    lastInboundAt ?? Date()),
                streaming: streamingNow)
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, socket === task else { return }
            let streaming = attached.values.contains { $0.running }
            let silence = Date().timeIntervalSince(
                lastInboundAt ?? Date())
            guard GatewayLivenessTracker.shouldPing(
                silenceSeconds: silence, streaming: streaming)
            else { continue }
            let alive = await probe(
                task,
                timeout: GatewayLivenessTracker.pongTimeoutSeconds)
            guard !Task.isCancelled, socket === task
            else { return }
            guard noteProbeResult(alive: alive) else { continue }
            lastError = "与服务器的连接已断开，正在重连"
            closeSocket(
                task, instanceID: instanceID,
                trigger: streaming
                    ? .heartbeatStreamingDead
                    : .heartbeatIdleDead)
            return
        }
    }

    /// 单次 ping（有界）：pong 回调与超时竞速，
    /// once 盒保证续体只 resume 一次
    nonisolated static func ping(
        _ task: URLSessionWebSocketTask, timeout: Double
    ) async -> Bool {
        (try? await withCheckedThrowingContinuation { continuation in
            let once = GatewayResumeOnceBox(continuation)
            task.sendPing { error in
                once.resume(returning: error == nil)
            }
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                once.resume(returning: false)
            }
        }) ?? false
    }

    private func finishAllStreams() {
        canonicalBroadcast.finishAll()
        Task { await connectionCore.socketClosed() }
    }

    private func handleFrame(
        _ data: Data, recordWatermark: Bool = true,
        replayed: Bool = false
    ) async {
        // 任一入站帧到达清零判死 miss 计数（七件之1）
        lastInboundAt = Date()
        liveness.noteInboundFrame()
        guard let root = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any] else { return }
        if root["method"] as? String == "event",
           let params = root["params"] as? [String: Any],
           params["type"] as? String == "cron.changed" {
            signals.yield(.cronRefresh(.changed))
            return
        }
        if let changed = GatewaySessionsChanged.parse(root: root) {
            let verdict = gate.admit(changed)
            if verdict != .duplicate {
                signals.yield(.sessionsChanged(verdict))
            }
        }
        if let method = root["method"] as? String, HermesVaultRequest.methods.contains(method) {
            guard root["jsonrpc"] as? String == "2.0", let prompt = HermesVaultRequest(frame: root),
                  socket != nil else { return }
            let session = attached.values.first {
                $0.runtimeID == prompt.sessionID || $0.storedID == prompt.sessionID
            }
            vaultPrompts.offer(prompt, storedID: session?.storedID ?? prompt.sessionID)
            return
        }
        if root["method"] as? String == "event", let params = root["params"] as? [String: Any],
           params["type"] as? String == "request.cancel", let sid = params["session_id"] as? String,
           let payload = params["payload"] as? [String: Any],
           let method = payload["method"] as? String, HermesVaultRequest.methods.contains(method),
           let id = payload["id"] as? String {
            vaultPrompts.withdraw(id: id, method: method, sessionID: sid)
        }
        if var event = CanonicalEventParser.parse(root) {
            // runtime id -> stored id for consumers keyed by ledger
            let hit = attached.values.first { $0.runtimeID == event.sessionID }
            if let hit { event.sessionID = hit.storedID }
            if event.type == "session.replay_gap" {
                // Subscriber overflow ends just this session's stream. The
                // socket remains healthy, so waiting for a reconnect will
                // never wake the affected admission. Force the next receipt
                // to resume this session and request a durable history read.
                vaultPrompts.invalidate(storedID: event.sessionID)
                openingSessions.removeValue(forKey: event.sessionID)?.1.cancel()
                attached[event.sessionID] = nil
                canonicalBroadcast.yield(event)
                requestSnapshot(event.sessionID)
                return
            }
            // seq 投递前设防（照 HQ ReplayBook）：重复帧
            // 不投、回放期停车、跳号停车补帧。旧先投后
            // 记水位整删——水位账只作持久层回写。
            if !replayed {
                let verdict = await connectionCore.live(
                    sessionID: event.sessionID, seq: event.seq,
                    data: data)
                switch verdict {
                case .deliver:
                    break
                case .duplicate, .parked:
                    return
                case .gapParked:
                    Task { @MainActor [weak self] in
                        await self?.repairGap(
                            sessionID: event.sessionID)
                    }
                    return
                case .overBudget:
                    closeCurrentSocket(trigger: .replayOverBudget)
                    return
                }
            }
            if event.type.hasPrefix("approval.") || event.type.hasPrefix("clarify.") || event.type == "request.cancel" {
                signals.yield(.promptEvent(event))
            }
            eventBuffer.append(event)
            if eventBuffer.count > 1000 {
                eventBuffer.removeFirst(eventBuffer.count - 1000)
                // Drop references to expired frames in batches, without shifting 1,000 events per token.
                if eventBuffer.startIndex >= 256 { eventBuffer = ArraySlice(Array(eventBuffer)) }
            }
            canonicalBroadcast.yield(event)
            if recordWatermark,
               let live = GatewaySessionEvent.parseLiveFrame(root: root, data: data) {
                book.record(
                    sessionID: live.sessionID,
                    seq: live.seq,
                    epoch: live.epoch
                )
                switch live.type {
                case "message.delta", "reasoning.delta", "tool.progress": scheduleBookSave()
                default: saveBook()
                }
            }
            return
        }
        if let request = GatewayOpenRequest.parse(root) {
            let stored = attached.values.first(
                where: { $0.runtimeID == request.sessionID })?.storedID
                ?? request.sessionID
            signals.yield(.serverRequest(stored, request))
            return
        }
        // RPC 回帧：按 id 交续体（error 帧交 refusal）
        guard let id = (root["id"] as? NSNumber)?.intValue
        else { return }
        let result: GatewayRPCResultBox
        if let error = root["error"] as? [String: Any] {
            result = GatewayRPCResultBox(
                dict: nil, refusal: CanonicalRPCRefusal.parse(error))
        } else {
            result = GatewayRPCResultBox(
                dict: root["result"] as? [String: Any], refusal: nil)
        }
        if let cont = pending.removeValue(forKey: id) {
            cont.resume(returning: result)
        } else {
            earlyResults[id] = result
        }
    }

    /// Replay this admission's sequenced events before subscribing to live
    /// updates. A disconnect between the attach and subscription must end
    /// the stream immediately so the consumer can query prompt.receipt.
    func canonicalEvents(
        storedSessionID: String, admissionID: String
    ) -> AsyncStream<CanonicalLiveEvent> {
        AsyncStream { continuation in
            guard !storedSessionID.isEmpty, !admissionID.isEmpty else {
                continuation.finish()
                return
            }
            let replay = eventBuffer.filter {
                $0.sessionID == storedSessionID && $0.admissionID == admissionID
                    && CanonicalReplayPolicy.shouldReplay($0)
            }.sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }
            for event in replay { continuation.yield(event) }
            guard attached[storedSessionID] != nil,
                  (isReady && socket != nil) || rpcResponderOverride != nil else {
                continuation.finish()
                return
            }
            // Broadcast 多播订阅（照 HQ）：过滤在入队前，
            // 断连 finishAll 收口，旧 eventSubscribers
            // 字典+streamFinishers 两套整删。
            let upstream = canonicalBroadcast.subscribe {
                $0.sessionID == storedSessionID
            }
            let forward = Task {
                for await event in upstream {
                    if event.type == "session.replay_gap" { break }
                    guard CanonicalEventGuard.admits(
                        event, admissionID: admissionID) else { continue }
                    continuation.yield(event)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in forward.cancel() }
        }
    }

    // MARK: - hello 回放与恢复三段夹逼

    /// hello 回放并行补帧（抄 HQ）：每批 2 个会话
    /// 并行、总期限 10 秒，超时剩余窗发快照信号
    /// 交历史对账；全程异步，不挡发送（publish 已
    /// 先行）。旧串行逐窗补帧整删。
    private func applyHello(
        _ hello: GatewayHelloResult,
        task: URLSessionWebSocketTask
    ) async {
        guard !Task.isCancelled, socket === task else { return }
        if let requests = hello.openRequests {
            for window in hello.windows where window.error == nil {
                restoreOpenRequests(requests, for: window.sessionID, through: window.latestSeq)
            }
        }
        // 回放期间直播帧停车（照 HQ park）：回放完
        // 去重释放，不与回放帧乱序投递。
        for window in hello.windows {
            await connectionCore.park(window.sessionID)
        }
        let deadline = Date().addingTimeInterval(10)
        var index = 0
        while index < hello.windows.count {
            if Task.isCancelled || socket !== task { return }
            if Date() >= deadline {
                for window in hello.windows[index...] {
                    await releaseParked(window.sessionID)
                    requestSnapshot(window.sessionID)
                }
                break
            }
            let batch = Array(
                hello.windows[index..<min(
                    index + 2, hello.windows.count)])
            let jobs = batch.map { window in
                Task { [weak self] in
                    guard let self else { return }
                    var plan = GatewayRecoveryPlan()
                    let decision = GatewayReplayEvaluator
                        .evaluate(
                            window: window,
                            watermark: self.book
                                .marks[window.sessionID])
                    plan.replayFinished(decision)
                    await self.driveRecovery(
                        plan: &plan,
                        sessionID: window.sessionID,
                        firstDecision: decision,
                        task: task)
                }
            }
            for job in jobs { await job.value }
            for window in batch {
                await releaseParked(window.sessionID)
            }
            index += batch.count
        }
        saveBook()
    }

    /// ①补帧判定 →（gap/truncated）②快照重读信号 →
    /// ③尾部 events.since 收口。快照本体走既有历史对账，
    /// 本层只发信号并以服务端 latest 重置水位。
    private func driveRecovery(
        plan: inout GatewayRecoveryPlan,
        sessionID: String,
        firstDecision: GatewayReplayDecision,
        task: URLSessionWebSocketTask
    ) async {
        var decision = firstDecision
        while true {
            guard !Task.isCancelled, socket === task else { return }
            // 补帧与实时同入口：正文/任务 ID 交聊天页
            // 应用成功后才记序号（先生核验①）。旧形态
            // 只推进水位丢正文，靠历史重读时好时坏。
            if case .applied(let events, _) = decision {
                for event in events {
                    // 与直播同门去重（照 HQ accept）：旧
                    // appliedSeqs 本地集整删。
                    guard await connectionCore.acceptReplayed(
                        sessionID: event.sessionID, seq: event.seq)
                    else { continue }
                    if let frame = event.frameData {
                        await handleFrame(
                            frame, recordWatermark: false,
                            replayed: true)
                    }
                    book.record(sessionID: event.sessionID,
                                seq: event.seq, epoch: event.epoch)
                }
                saveBook()
            }
            switch plan.stage {
            case .replaySince:
                // 整轮重走：从当前水位再补一帧
                decision = await eventsSince(sessionID: sessionID, task: task)
                plan.replayFinished(decision)
            case .activateSnapshot:
                // Continue with the tail only once the owning history store confirms its write.
                var mark: GatewayWatermark?
                if case .snapshotRequired(let reset, let epoch) = decision {
                    mark = GatewayWatermark(seq: reset, epoch: epoch)
                } else if case .gapRepair(_, let first) = decision {
                    mark = GatewayWatermark(seq: max(0, first - 1), epoch: book.marks[sessionID]?.epoch ?? "")
                }
                requestSnapshot(sessionID, mark: mark, plan: plan)
                return
            case .tailSince:
                if case .applied(_, let newMark) = decision {
                    let epoch = book.marks[sessionID]?.epoch ?? ""
                    book.record(sessionID: sessionID, seq: newMark, epoch: epoch)
                }
                if case .dropCursor = decision {
                    book.drop(sessionID: sessionID)
                }
                let tail = await eventsSince(sessionID: sessionID, task: task)
                plan.tailFinished(tail)
                decision = tail
            case .done, .failed:
                if case .dropCursor = decision {
                    book.drop(sessionID: sessionID)
                }
                return
            }
        }
    }

    /// 释放停车帧：去重后同入口重投（replayed 路径
    /// 不再二次判定，游标已在 release 时推进）。
    private func releaseParked(_ sessionID: String) async {
        for frame in await connectionCore.release(sessionID) {
            await handleFrame(
                frame.data, recordWatermark: true, replayed: true)
        }
    }

    /// 直播跳号补帧（照 HQ gap repair）：停车已在
    /// seq 门完成，这里 events.since 补齐后释放；
    /// 补不齐走快照信号，不许跳号帧先投。
    private func repairGap(sessionID: String) async {
        guard let task = socket, isReady else {
            await releaseParked(sessionID)
            return
        }
        var plan = GatewayRecoveryPlan()
        let decision = await eventsSince(
            sessionID: sessionID, task: task)
        plan.replayFinished(decision)
        await driveRecovery(
            plan: &plan, sessionID: sessionID,
            firstDecision: decision, task: task)
        await releaseParked(sessionID)
    }

    private func eventsSince(
        sessionID: String,
        task: URLSessionWebSocketTask
    ) async -> GatewayReplayDecision {
        let mark = book.marks[sessionID]
        let id = claimID()
        if let frame = GatewayHandshake.requestFrame(
            id: id,
            method: "session.events.since",
            params: GatewayHandshake.eventsSinceParams(
                sessionID: sessionID,
                lastSequence: mark?.seq ?? 0,
                epoch: mark?.epoch ?? ""
            )
        ) {
            try? await task.send(.string(frame))
        }
        guard let box = await awaitResult(id: id, timeout: 10), socket === task, !Task.isCancelled,
              let result = box.dict else {
            return .keepCursor(reason: "events-since-no-reply")
        }
        if let requests = result["open_requests"] as? [[String: Any]] {
            if let session = attached[sessionID] ?? attached.values.first(where: { $0.runtimeID == sessionID }) {
                restoreVaultPrompts(result, session: session)
            }
            restoreOpenRequests(requests.compactMap(GatewayOpenRequest.parse), for: sessionID,
                                through: (result["latest_seq"] as? NSNumber)?.intValue)
        }
        let events = (result["events"] as? [[String: Any]] ?? [])
            .compactMap(GatewaySessionEvent.parse)
        let window = GatewayReplayWindow(
            sessionID: sessionID,
            events: events,
            latestSeq: (result["latest_seq"] as? NSNumber)?.intValue ?? 0,
            epoch: result["replay_epoch"] as? String
                ?? (result["epoch"] as? String ?? ""),
            truncated: result["truncated"] as? Bool ?? false,
            snapshotRequired: result["snapshot_required"] as? Bool ?? false
        )
        return GatewayReplayEvaluator.evaluate(
            window: window,
            watermark: mark
        )
    }

    // MARK: - canonical RPC（二期发送/忙时/未知态/停止/附件）

    private func restoreOpenRequests(_ requests: [GatewayOpenRequest], for sessionID: String, through seq: Int?) {
        let session = attached[sessionID] ?? attached.values.first { $0.runtimeID == sessionID }
        let stored = session?.storedID ?? sessionID
        let matching = requests.filter { $0.sessionID == stored || $0.sessionID == session?.runtimeID }
        signals.yield(.openRequests(stored, matching, seq))
    }

    enum RPCOutcome {
        case result([String: Any])
        case refused(CanonicalRPCRefusal)
        case unknown
    }

    private func matchesSession(_ result: [String: Any], storedID: String) -> Bool {
        if let id = result["stored_session_id"] as? String, id != storedID { return false }
        if let runtime = result["session_id"] as? String,
           attached.values.contains(where: { $0.runtimeID == runtime && $0.storedID != storedID }) {
            return false
        }
        return true
    }

    /// A refusal and an unconfirmed write have different retry semantics.
    func rpcOutcome(
        method: String, params: [String: Any], timeout: Double = 30,
        beforeWrite: (@MainActor () -> Bool)? = nil
    ) async -> RPCOutcome {
        guard !sendUnsupported else { return .unknown }
        if let rpcResponderOverride {
            guard beforeWrite?() != false else { return .unknown }
            return await rpcResponderOverride(method, params)
        }
        guard let socket, isReady, sessionAuthority else { return .unknown }
        let id = claimID()
        guard let frame = GatewayHandshake.requestFrame(
            id: id, method: method, params: params) else { return .unknown }
        guard beforeWrite?() != false else { return .unknown }
        do { try await socket.send(.string(frame)) } catch { return .unknown }
        guard self.socket === socket, isReady,
              let box = await awaitResult(id: id, timeout: timeout),
              self.socket === socket, isReady else { return .unknown }
        if let refusal = box.refusal { return .refused(refusal) }
        guard let dict = box.dict else { return .unknown }
        return .result(dict)
    }

    private func rpcResult(_ verb: CanonicalVerb, params: [String: Any],
                           timeout: Double = 15) async -> [String: Any]? {
        if case .result(let dict) = await rpcOutcome(
            method: verb.rawValue, params: params, timeout: timeout) {
            return dict
        }
        return nil
    }

    /// 订阅会话（submit 的前置：未订阅服务端拒 permission_denied）。
    /// session.resume 以 stored id 寻址，回 snapshot 带 runtime
    /// id / execution_generation / running / queue_held。
    enum AttachOutcome: Sendable {
        case attached(AttachedSession)
        case refused(CanonicalRPCRefusal)
        case unknown
    }

    /// attach 三分：明确拒绝（存量会话已不存在等）
    /// 与传输未知分开——拒绝要明确报错，未知停泊
    /// 重试；旧口径两者都 nil 静默 .accepted，存量
    /// 会话 resume 失败即无限卡住无文案。
    func attachOutcome(
        storedSessionID: String
    ) async -> AttachOutcome {
        if let hit = attached[storedSessionID],
           isReady || rpcResponderOverride != nil {
            return .attached(hit)
        }
        guard isReady || rpcResponderOverride != nil
        else { return .unknown }
        // Opening the chat and pressing Send can race. Share the initial resume, scoped to this
        // connection and stored session. An explicit recovery snapshot still requests fresh data.
        let owner = dialEpoch
        let connection = socket
        if let (_, flight) = openingSessions[storedSessionID] {
            let result = await flight.value
            guard owner == dialEpoch, socket === connection, !flight.isCancelled else { return .unknown }
            return result
        }
        let id = UUID()
        let flight = Task<AttachOutcome, Never> { [weak self] in
            guard let self, !Task.isCancelled, self.dialEpoch == owner, self.socket === connection else {
                return .unknown
            }
            return await self.refreshSnapshotOutcome(storedSessionID: storedSessionID)
        }
        openingSessions[storedSessionID] = (id, flight)
        let result = await flight.value
        if openingSessions[storedSessionID]?.0 == id { openingSessions[storedSessionID] = nil }
        guard owner == dialEpoch, socket === connection, !flight.isCancelled else { return .unknown }
        return result
    }

    /// 只有明确缺失的空主聊允许重建。网络未知、鉴权失败、已有消息均不换会话。
    func attachMainDraft(
        storedID: String, requestID: String,
        stillEmpty: () -> Bool
    ) async -> AttachOutcome {
        let first = await attachOutcome(storedSessionID: storedID)
        guard case .refused(let reason) = first,
              ["4007", "not_found", "session_not_found"].contains(reason.code),
              storedID.hasPrefix("local-"), !Task.isCancelled, stillEmpty() else { return first }
        // 与首次创建共用幂等键，不按标题搜索，避免认领同名旁聊。
        guard let created = await createCanonicalSession(
            title: nil, model: nil, provider: nil, requestID: requestID
        ) else { return first }
        guard !Task.isCancelled, stillEmpty(), !created.running, created.pending.isEmpty,
              !created.queueHeld else { return .unknown }
        return .attached(created)
    }

    @discardableResult
    func attach(storedSessionID: String) async -> AttachedSession? {
        if case .attached(let session) = await attachOutcome(
            storedSessionID: storedSessionID) {
            return session
        }
        return nil
    }

    /// Force a session.resume snapshot read (pending admissions,
    /// queue-held, generation) and refresh the attach cache.
    /// Recovery paths use this so a queued/held turn killed with
    /// the app is re-bound from the server snapshot, not guessed.
    @discardableResult
    func refreshSnapshot(
        storedSessionID: String
    ) async -> AttachedSession? {
        if case .attached(let session) = await refreshSnapshotOutcome(storedSessionID: storedSessionID) {
            return session
        }
        return nil
    }

    /// Preserve an explicit not_found separately from transport failure. A cached
    /// attachment can still report running after the admission has settled.
    func refreshSnapshotOutcome(storedSessionID: String) async -> AttachOutcome {
        guard isReady || rpcResponderOverride != nil else { return .unknown }
        let owner = dialEpoch
        let connection = socket
        let prior = vaultPrompts.tokens(storedID: storedSessionID)
        let outcome = await rpcOutcome(
            method: "session.resume",
            params: ["session_id": storedSessionID,
                     "omit_messages": true])
        guard owner == dialEpoch, socket === connection, !Task.isCancelled else { return .unknown }
        if case .refused(let refusal) = outcome { return .refused(refusal) }
        guard case .result(let r) = outcome,
              matchesSession(r, storedID: storedSessionID) else { return .unknown }
        let snapshot = CanonicalSessionSnapshot.parse(r)
        let session = AttachedSession(
            storedID: storedSessionID,
            runtimeID: snapshot.runtimeID ?? storedSessionID,
            generation: snapshot.generation,
            running: snapshot.running,
            queueHeld: snapshot.queueHeld,
            supportsQueueHold: r["queue_held"] is Bool,
            pending: snapshot.pending,
            lastSequence: snapshot.lastSequence,
            isLocalChat: Self.isLocalChatSnapshot(r),
            hasActivitySnapshot: Self.hasActivitySnapshot(r, snapshot),
            defaultModel: Self.confirmedModel(r))
        rememberBinding(session)
        restoreVaultPrompts(r, session: session, prior: prior)
        signals.yield(.promptSnapshot(storedSessionID, snapshot))
        return .attached(session)
    }

    func attachedSession(storedSessionID: String) -> AttachedSession? {
        attached[storedSessionID]
    }

    func sessionDefaultModel(storedSessionID: String) -> String? {
        attached[storedSessionID]?.defaultModel
    }

    private static func confirmedModel(_ result: [String: Any]) -> String? {
        guard let info = result["info"] as? [String: Any],
              let value = (info["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value != "hermes-agent" else { return nil }
        return value
    }

    private static func isLocalChatSnapshot(_ result: [String: Any]) -> Bool {
        guard let info = result["info"] as? [String: Any],
              let source = info["source"] as? String else { return false }
        // A mounted transcript has no launch policy. A local storage label by itself
        // also covers CLI, ACP and other surfaces that are not this app's chat.
        let launch = info["launch_request"] as? [String: Any]
        return source == "gui" || (source == "local" && launch?["source"] as? String == "gui")
    }

    /// Inspect only an existing chat. Background work can attach other sessions, so
    /// the no-argument form must never pick a winner from multiple subscriptions.
    func hodieChatTools() async -> Set<String>? {
        guard attached.count == 1, let id = attached.keys.first else { return nil }
        let tools = await hodieChatTools(storedSessionID: id)
        return attached.count == 1 && attached[id] != nil ? tools : nil
    }

    func hodieChatTools(storedSessionID: String?) async -> Set<String>? {
        guard !Task.isCancelled, let id = storedSessionID,
              let session = attached[id], session.isLocalChat,
              !session.runtimeID.isEmpty else { return nil }
        let owner = dialEpoch
        let connection = socket
        // tools.show resolves the session's effective toolsets in its owning process,
        // before lazy tool search. It neither resumes a chat nor reads its messages.
        guard case .result(let result) = await rpcOutcome(
            method: "tools.show", params: ["session_id": session.runtimeID], timeout: 5),
              !Task.isCancelled, owner == dialEpoch, socket === connection,
              attached[id] == session,
              let sections = result["sections"] as? [[String: Any]],
              let total = Self.inventoryCount(result["total"]) else { return nil }
        var count = 0
        var names = Set<String>()
        for section in sections {
            guard let group = section["name"] as? String, !group.isEmpty,
                  let rows = section["tools"] as? [[String: Any]] else { return nil }
            for row in rows {
                guard let name = row["name"] as? String, !name.isEmpty else { return nil }
                count += 1
                if group == "oneday", name.hasPrefix("oneday_") { names.insert(name) }
            }
        }
        // Empty means confirmed absent. Nil means there was no trustworthy answer.
        return total == count ? names : nil
    }

    /// Profile-level plugin evidence only. The gateway can be ready before the
    /// first chat is opened, or while an older chat retains its frozen toolsets.
    func hodieGatewayPluginReady(version: String) async -> Bool? {
        guard !Task.isCancelled, !version.isEmpty else { return nil }
        let owner = dialEpoch
        let connection = socket
        guard case .result(let result) = await rpcOutcome(
            method: "plugins.list", params: [:], timeout: 5),
              !Task.isCancelled, owner == dialEpoch, socket === connection,
              let plugins = result["plugins"] as? [[String: Any]],
              let toolsets = result["toolsets"] as? [[String: Any]] else { return nil }
        guard plugins.allSatisfy({ $0["key"] is String && $0["name"] is String }),
              toolsets.allSatisfy({ $0["key"] is String }) else { return nil }
        let matches = plugins.filter { $0["key"] as? String == "oneday" || $0["name"] as? String == "oneday" }
        guard matches.count == 1, let plugin = matches.first else { return false }
        guard let key = plugin["key"] as? String, let name = plugin["name"] as? String,
              let loadedVersion = plugin["version"] as? String,
              let enabled = plugin["enabled"] as? NSNumber, CFGetTypeID(enabled) == CFBooleanGetTypeID(),
              let error = plugin["error"] as? String,
              let count = Self.inventoryCount(plugin["tools"]) else { return nil }
        guard key == "oneday", name == "oneday", loadedVersion == version,
              enabled.boolValue, error.isEmpty, count > 0 else { return false }
        let groups = toolsets.filter { $0["key"] as? String == "oneday" }
        guard groups.count == 1, let group = groups.first else { return false }
        guard let platforms = group["default_platforms"] as? [String] else { return nil }
        // Local GUI sessions use the CLI profile selection in Hermes' session policy.
        return platforms.isEmpty || platforms.contains("cli")
    }

    private static func inventoryCount(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let count = value as? Int, count >= 0 else { return nil }
        return count
    }

    /// canonical 建会话（session.create，服务端铸 local- id
    /// 并订阅）：存量 api_server/import 落行无 binding，
    /// 上游只挂只读历史、prompt.submit 必拒
    /// session_read_only（2026-12-12 真机+探针实锤）——
    /// 可写会话只能由此口新建，不许再 import 落行冒充。
    func createCanonicalSession(
        title: String?, model: String?, provider: String?, requestID: String, hidden: Bool = false
    ) async -> AttachedSession? {
        guard isReady || rpcResponderOverride != nil else { return nil }
        guard !requestID.isEmpty else { return nil }
        var params: [String: Any] = ["source": "gui", "request_id": requestID]
        // Hermes resolves a title to an existing conversation before creating one.
        // A hidden worker must never acquire a user's chat by its display title.
        // Match HQ for new interactive chats. A previously bound session keeps its own policy.
        if !hidden, model?.isEmpty != false, provider?.isEmpty != false {
            params["follow_profile_config"] = true
        }
        if hidden { params["hidden"] = true }
        else if let title, !title.isEmpty { params["title"] = title }
        if let model, !model.isEmpty { params["model"] = model }
        if let provider, !provider.isEmpty {
            params["provider"] = provider
        }
        let owner = dialEpoch
        let connection = socket
        guard case .result(let r) = await rpcOutcome(
            method: "session.create", params: params),
              owner == dialEpoch, socket === connection
        else { return nil }
        let snapshot = CanonicalSessionSnapshot.parse(r)
        guard let storedID = snapshot.storedID ?? snapshot.runtimeID,
              !storedID.isEmpty, matchesSession(r, storedID: storedID)
        else { return nil }
        let session = AttachedSession(
            storedID: storedID,
            runtimeID: snapshot.runtimeID ?? storedID,
            generation: snapshot.generation,
            running: snapshot.running,
            queueHeld: snapshot.queueHeld,
            supportsQueueHold: r["queue_held"] is Bool,
            pending: snapshot.pending,
            lastSequence: snapshot.lastSequence,
            isLocalChat: Self.isLocalChatSnapshot(r),
            hasActivitySnapshot: Self.hasActivitySnapshot(r, snapshot),
            defaultModel: Self.confirmedModel(r))
        rememberBinding(session)
        restoreVaultPrompts(r, session: session)
        return session
    }

    private func admission(
        _ reply: [String: Any], for session: AttachedSession
    ) -> CanonicalAdmission? {
        if let ref = reply["ref"] as? [String: Any] {
            guard let id = ref["session_id"] as? String,
                  id == session.storedID || id == session.runtimeID else { return nil }
        }
        guard let admission = CanonicalAdmission.parse(reply),
              let id = admission.admissionID, !id.isEmpty else { return nil }
        return admission
    }

    enum SubmitOutcome {
        case admission(CanonicalAdmission)
        case refused(CanonicalRPCRefusal)
        case unknown
    }

    func submit(
        storedSessionID: String, submissionID: String, text: String,
        apiText: String? = nil, model: String? = nil,
        provider: String? = nil, queued: Bool = false,
        attachments: [CanonicalAttachment] = [],
        beforeWrite: (@MainActor () -> Bool)? = nil
    ) async -> SubmitOutcome {
        // 保活直发之2/3：绑过零 resume——绑定缓存命中
        // 直接写帧，resume 异步补订阅不挡首投；只有
        // 从未绑过才串行 attach。直发被明确拒绝
        // （未订阅/会话回收，证明未受理）才 resume 后
        // 同 submission_id 重投一次，幂等兜底不双投。
        if let cached = runtimeBindings[storedSessionID],
           isReady || rpcResponderOverride != nil {
            let resumeTask: Task<AttachOutcome, Never>? =
                attached[storedSessionID] == nil
                ? Task { [weak self] in
                    await self?.attachOutcome(
                        storedSessionID: storedSessionID)
                        ?? .unknown
                  }
                : nil
            let first = await submitFrame(
                session: cached, storedSessionID: storedSessionID,
                submissionID: submissionID, text: text,
                apiText: apiText, model: model,
                provider: provider, queued: queued,
                attachments: attachments,
                beforeWrite: beforeWrite)
            if case .refused(let refusal) = first,
               ["permission_denied", "4007", "4001",
                "session_not_found", "not_found"]
                .contains(refusal.code) {
                let resumed: AttachedSession?
                if let resumeTask {
                    if case .attached(let s) = await resumeTask.value {
                        resumed = s
                    } else { resumed = nil }
                } else {
                    resumed = await attach(
                        storedSessionID: storedSessionID)
                }
                guard let resumed else { return first }
                return await submitFrame(
                    session: resumed,
                    storedSessionID: storedSessionID,
                    submissionID: submissionID, text: text,
                    apiText: apiText, model: model,
                    provider: provider, queued: queued,
                    attachments: attachments,
                    beforeWrite: beforeWrite)
            }
            return first
        }
        guard let session = await attach(storedSessionID: storedSessionID)
        else { return .unknown }
        return await submitFrame(
            session: session, storedSessionID: storedSessionID,
            submissionID: submissionID, text: text,
            apiText: apiText, model: model,
            provider: provider, queued: queued,
            attachments: attachments,
            beforeWrite: beforeWrite)
    }

    private func submitFrame(
        session: AttachedSession, storedSessionID: String,
        submissionID: String, text: String,
        apiText: String?, model: String?,
        provider: String?, queued: Bool,
        attachments: [CanonicalAttachment],
        beforeWrite: (@MainActor () -> Bool)?
    ) async -> SubmitOutcome {
        let params = CanonicalWire.params(
            .submit, sessionID: session.runtimeID,
            submissionID: submissionID, text: text,
            attachments: attachments, queued: queued,
            apiText: apiText, model: model, provider: provider)
        switch await rpcOutcome(method: CanonicalVerb.submit.rawValue,
                                params: params, beforeWrite: beforeWrite) {
        case .result(let r):
            if r["voice_stopped"] as? Bool == true {
                return .refused(CanonicalRPCRefusal(
                    code: "invalid_submission", message: "voice stopped"))
            }
            guard let admission = admission(r, for: session),
                  admission.submissionID == nil || admission.submissionID == submissionID
            else { return .unknown }
            if let generation = admission.generation {
                attached[storedSessionID]?.generation = generation
                runtimeBindings[storedSessionID]?.generation = generation
            }
            return .admission(admission)
        case .refused(let refusal):
            // 会话已被回收：摘订阅与绑定缓存，同键重投时重挂
            if ["4007", "4001", "session_not_found", "not_found"].contains(refusal.code) {
                vaultPrompts.invalidate(storedID: storedSessionID)
                attached[storedSessionID] = nil
                runtimeBindings[storedSessionID] = nil
            }
            return .refused(refusal)
        case .unknown:
            return .unknown
        }
    }

    func receipt(storedSessionID: String, admissionID: String, timeout: Double = 15)
        async -> CanonicalAdmission? {
        if case .admission(let receipt) = await receiptOutcome(
            storedSessionID: storedSessionID, admissionID: admissionID, timeout: timeout
        ) { return receipt }
        return nil
    }

    func receiptOutcome(storedSessionID: String, admissionID: String, timeout: Double)
        async -> SubmitOutcome {
        // receipt 第二证据（七件之4）：attach 明确拒绝
        // （会话已不存在）原样透传拒绝，不许塌成 unknown
        // 把「服务端无此轮」的证据吞掉——对账摘残账靠它
        // 与快照 absentIdle 双证定案；传输未知才 unknown
        let session: AttachedSession
        switch await attachOutcome(storedSessionID: storedSessionID) {
        case .attached(let attached): session = attached
        case .refused(let refusal): return .refused(refusal)
        case .unknown: return .unknown
        }
        var params = CanonicalWire.params(
            .receipt, sessionID: session.runtimeID,
            admissionID: admissionID)
        params["include_result"] = true
        let reply = await rpcOutcome(method: CanonicalVerb.receipt.rawValue, params: params, timeout: timeout)
        if case .refused(let refusal) = reply { return .refused(refusal) }
        guard case .result(let r) = reply,
              let receipt = admission(r, for: session),
              receipt.admissionID == admissionID
        else { return .unknown }
        return .admission(receipt)
    }

    func resolveUnknown(storedSessionID: String, admissionID: String,
                        generation: Int?) async -> CanonicalAdmission? {
        guard let session = await attach(storedSessionID: storedSessionID),
              let gen = generation ?? session.generation,
              let r = await rpcResult(.resolveUnknown, params: CanonicalWire.params(
                .resolveUnknown, sessionID: session.runtimeID,
                admissionID: admissionID, generation: gen)),
              let receipt = admission(r, for: session), receipt.admissionID == admissionID
        else { return nil }
        return receipt
    }

    enum SteerOutcome: Equatable {
        case absorbed
        case pendingStep
        case nextTurn
        case voiceStopped
        case notAbsorbed
        case unknown
    }

    /// session.redirect 仅在明确未投递时才允许切换到 session.steer。
    /// 后者可在 agent 尚未创建时把文字绑定到同一代次的下一步。
    func steer(
        session: AttachedSession, text: String, target: RunLedgerEntry,
        currentTarget: @MainActor () -> RunLedgerEntry?
    ) async -> SteerOutcome {
        guard let generation = target.executionGeneration ?? session.generation,
              !Task.isCancelled
        else { return .notAbsorbed }
        let epoch = dialEpoch
        let connection = socket
        for verb in [CanonicalVerb.redirect, .steer] {
            if verb == .steer {
                // 明确未投递才换路；换路前 resume 快照 latch
                // 同代同 admission 仍在跑且未被停——目标已
                // 换轮/代次已变/已停时不许 steer 误吸别轮
                // （382 BusySend 红：直兜底丢了这道身份门；
                // 快照只在罕见兜底路付，不拖 redirect 直发）
                guard epoch == dialEpoch, socket === connection, !Task.isCancelled,
                      let current = currentTarget(),
                      current.userEntryID == target.userEntryID,
                      let fresh = await refreshSnapshot(
                          storedSessionID: session.storedID),
                      fresh.running, fresh.generation == generation,
                      fresh.pending.contains(where: {
                          $0.admissionID == target.runID
                              && $0.status == .started && !$0.steering
                      }),
                      !current.stopRequested
                else { return .notAbsorbed }
            }
            let result = await rpcOutcome(
                method: verb.rawValue,
                params: CanonicalWire.params(
                    verb, sessionID: session.runtimeID, text: text, generation: generation),
                timeout: 20)
            switch result {
            case .result(let response):
                if response["voice_stopped"] as? Bool == true { return .voiceStopped }
                guard response["execution_generation"] as? Int == generation,
                      response["text"] as? String == text else { return .unknown }
                switch response["status"] as? String {
                case "redirected": return .absorbed
                case "queued": return verb == .steer ? .pendingStep : .nextTurn
                case "rejected":
                    // 普通 rejected 可能是 agent 收到后确认超时，不能换路再发。
                    guard response["delivered"] as? Bool == false else { return .unknown }
                    if verb == .redirect { continue }
                    return .notAbsorbed
                default: return .unknown
                }
            case .refused(let refusal):
                return refusal.provesNotAccepted || ["unsupported_control", "execution_not_ready"].contains(refusal.code)
                    ? .notAbsorbed : .unknown
            case .unknown:
                return .unknown
            }
        }
        return .notAbsorbed
    }

    /// 停止整换（HQ sendInterrupt）：直发 interrupt 不前置
    /// 快照门，错误码原样回分类；无 runtime 才 resume 一次，
    /// resume 不在跑＝终局已到。Bool 化回执整删于停止路。
    enum InterruptOutcome: Equatable {
        case accepted
        case absentIdle
        case refused(code: String)
        case transportUnknown
    }
    func interruptOutcome(storedSessionID: String, generation: Int?,
                          admissionID: String?, holdQueue: Bool = true) async -> InterruptOutcome {
        var session = attached[storedSessionID]
        if session == nil {
            // HQ: runtimeSessionId==nil 才 resume；不在跑即 settle
            guard let resumed = await refreshSnapshot(storedSessionID: storedSessionID) else {
                return .transportUnknown
            }
            if !resumed.running { return .absentIdle }
            session = resumed
        }
        guard let session, let gen = session.generation ?? generation else {
            return .transportUnknown
        }
        if let admissionID, !session.pending.isEmpty,
           session.pendingAdmission(admissionID: admissionID, submissionID: nil) == nil,
           session.pending.contains(where: { $0.status == .started }) {
            // 快照里是别轮在跑：不误停别轮（canonical 身份守卫保留）
            return .refused(code: "4007")
        }
        switch await rpcOutcome(method: CanonicalVerb.interrupt.rawValue, params: CanonicalWire.params(
            .interrupt, sessionID: session.runtimeID, generation: gen,
            holdQueue: session.supportsQueueHold && holdQueue ? true : nil)) {
        case .result: return .accepted
        case .refused(let refusal): return .refused(code: refusal.code)
        case .unknown: return .transportUnknown
        }
    }

    /// A refresh may already describe the next turn. Never borrow its generation.
    func interrupt(storedSessionID: String, generation: Int?,
                   admissionID: String?, holdQueue: Bool = true) async -> Bool {
        guard let admissionID, !admissionID.isEmpty,
              let fresh = await refreshSnapshot(storedSessionID: storedSessionID),
              fresh.running, let gen = fresh.generation else { return false }
        let target = fresh.pending.first { $0.admissionID == admissionID }
        if let target {
            guard target.status == .started, !target.steering,
                  target.generation == nil || target.generation == gen else { return false }
        } else if fresh.pending.contains(where: { $0.status == .started }) || generation == nil {
            return false
        }
        guard generation == nil || generation == gen else { return false }
        let result = await rpcResult(.interrupt, params: CanonicalWire.params(
            .interrupt, sessionID: fresh.runtimeID, generation: gen,
            holdQueue: fresh.supportsQueueHold && holdQueue ? true : nil))
        return result != nil
    }

    /// 取消排队：只认终局 cancelled。真服对已开跑的
    /// admission 回 status=started（不取消），旧口径
    /// 只看 RPC 有回执即 true，撤回会假删本地条目
    /// 而服务端照跑（2026-12-12 实测）
    func cancelQueued(storedSessionID: String, admissionID: String) async -> Bool {
        guard let session = await attach(storedSessionID: storedSessionID),
              let r = await rpcResult(.cancel, params: CanonicalWire.params(
                .cancel, sessionID: session.runtimeID,
                admissionID: admissionID))
        else { return false }
        guard let admission = admission(r, for: session), admission.admissionID == admissionID
        else { return false }
        return admission.status == .cancelled
            || admission.outcome == "cancelled"
    }

    func resumeQueue(storedSessionID: String) async -> Bool {
        guard let session = await refreshSnapshot(storedSessionID: storedSessionID) else { return false }
        // Another device or an accepted submit may already have released it.
        // 服务端无 queue_held 字段＝不支持 hold，队列
        // 无从被 hold——视为已放行（382 红：旧口径回
        // false 把无 hold 形态误报未恢复）；已 hold 后
        // 复查丢字段仍走下方歧义口径不放行。
        guard session.supportsQueueHold else { return true }
        guard session.queueHeld else { return true }
        if let receipt = await rpcResult(.resumeQueue, params: CanonicalWire.params(
            .resumeQueue, sessionID: session.runtimeID)),
           receipt["queue_held"] as? Bool != true,
           (receipt["session_id"] as? String ?? session.runtimeID) == session.runtimeID,
           !["failed", "error", "rejected"].contains(receipt["status"] as? String ?? "") { return true }
        guard let checked = await refreshSnapshot(storedSessionID: storedSessionID) else { return false }
        return checked.supportsQueueHold && !checked.queueHeld
    }

    /// A canonical approval/clarification receipt must name the prompt.
    private func promptOutcome(_ outcome: RPCOutcome, id: String) -> RPCOutcome {
        guard case .result(let result) = outcome else { return outcome }
        guard result["prompt_id"] as? String == id,
              let status = result["status"] as? String, ["resolved", "already_resolved"].contains(status)
        else { return .unknown }
        return outcome
    }

    func approveOutcome(storedSessionID: String, generation: Int?,
                        promptID: String, choice: String, serverRequestID: String? = nil,
                        isCurrent: @MainActor () -> Bool = { true })
        async -> RPCOutcome {
        let owner = dialEpoch
        guard isCurrent(), let session = await attach(storedSessionID: storedSessionID),
              owner == dialEpoch, isCurrent() else { return .unknown }
        if let serverRequestID {
            // A JSON-RPC reply has no receipt. Only the withdrawal / a fresh snapshot
            // can establish that the request went away, never who chose what.
            let reply: [String: Any] = [
                "jsonrpc": "2.0", "id": serverRequestID, "result": ["choice": choice],
            ]
            guard let socket, isReady, let data = try? JSONSerialization.data(withJSONObject: reply)
            else { return .unknown }
            do { try await socket.send(.string(String(decoding: data, as: UTF8.self))) }
            catch { return .unknown }
            guard owner == dialEpoch, self.socket === socket else { return .unknown }
            if isCurrent() { _ = await refreshSnapshot(storedSessionID: storedSessionID) }
            return .unknown
        }
        guard let gen = generation ?? session.generation else { return .unknown }
        var params = CanonicalWire.params(
            .submit, sessionID: session.runtimeID, generation: gen)
        params["prompt_id"] = promptID
        params["choice"] = choice
        return promptOutcome(await rpcOutcome(method: "approval.respond", params: params), id: promptID)
    }

    func approve(storedSessionID: String, generation: Int?,
                 promptID: String, choice: String) async -> Bool {
        await approveOutcome(
            storedSessionID: storedSessionID, generation: generation,
            promptID: promptID, choice: choice).isResult
    }

    func clarifyOutcome(storedSessionID: String, generation: Int?,
                        promptID: String, answer: String, serverRequestID: String? = nil,
                        isCurrent: @MainActor () -> Bool = { true }) async -> RPCOutcome {
        let owner = dialEpoch
        guard isCurrent(), let session = await attach(storedSessionID: storedSessionID),
              owner == dialEpoch, isCurrent() else { return .unknown }
        if let serverRequestID {
            let params: [String: Any] = [
                "request_id": serverRequestID, "question_id": promptID,
                "answer": answer.isEmpty ? NSNull() as Any : answer,
            ]
            let outcome = await rpcOutcome(method: "clarify.lock", params: params)
            guard case .result(let result) = outcome else { return outcome }
            guard let status = result["status"] as? String, ["ok", "expired"].contains(status) else { return .unknown }
            return outcome
        }
        guard let gen = generation ?? session.generation else { return .unknown }
        var params = CanonicalWire.params(
            .submit, sessionID: session.runtimeID, generation: gen)
        params["prompt_id"] = promptID
        params["answer"] = answer
        return promptOutcome(await rpcOutcome(method: "clarify.respond", params: params), id: promptID)
    }

    func clarifyRespond(storedSessionID: String, generation: Int?, promptID: String, answer: String) async -> Bool {
        await clarifyOutcome(storedSessionID: storedSessionID, generation: generation,
                             promptID: promptID, answer: answer).isResult
    }

    /// 附件暂存结果。未知即保留记录，禁止另开通道重发。
    enum AttachmentStageOutcome<Value> {
        case staged(Value)
        case refused(code: String)
        case unknown
    }

    /// 结构化附件：图片字节经 image.attach_bytes 上传，
    /// submit 只带 attachments[{path,mime}]。
    func attachImageBytes(storedSessionID: String, base64: String)
        async -> AttachmentStageOutcome<CanonicalAttachment> {
        guard let session = await attach(storedSessionID: storedSessionID)
        else { return .unknown }
        var params = CanonicalWire.params(
            .imageAttachBytes, sessionID: session.runtimeID)
        params["content_base64"] = base64
        switch await rpcOutcome(
            method: CanonicalVerb.imageAttachBytes.rawValue,
            params: params) {
        case .result(let r):
            guard let path = r["path"] as? String
            else { return .unknown }
            return .staged(CanonicalAttachment(
                path: path,
                mime: r["mime"] as? String ?? "image/jpeg"))
        case .refused(let refusal):
            return .refused(code: refusal.code)
        case .unknown:
            return .unknown
        }
    }

    /// 非图片文件暂存：官方 file.attach 把已上传文件
    /// 暂存进会话工作区并回 @file: 引用，submit 的
    /// api_text 带引用才被展开。结构化 attachments
    /// 只认图片暂存路径——文件直带必吃 4001
    /// invalid_params（2026-12-12 NAS v1.0.2 实测：
    /// 相对/绝对路径、text/plain/octet-stream 全拒；
    /// file.attach+api_text 引用实测读到原文）。
    func attachFile(storedSessionID: String, path: String)
        async -> AttachmentStageOutcome<String> {
        guard let session = await attach(storedSessionID: storedSessionID)
        else { return .unknown }
        var params = CanonicalWire.params(
            .fileAttach, sessionID: session.runtimeID)
        params["path"] = path
        switch await rpcOutcome(
            method: CanonicalVerb.fileAttach.rawValue,
            params: params) {
        case .result(let r):
            guard r["attached"] as? Bool == true,
                  let ref = r["ref_text"] as? String,
                  !ref.isEmpty
            else { return .unknown }
            return .staged(ref)
        case .refused(let refusal):
            return .refused(code: refusal.code)
        case .unknown:
            return .unknown
        }
    }

    // MARK: - 工具

    private func claimID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    /// 有界等待回帧：回帧、超时、断线（failAllPending）
    /// 三路任一先到即返回，后两路传 nil。超时由独立
    /// 任务摘续体唤醒——旧实现用任务组竞速，组作用域
    /// 要等全部子任务结束，取消又唤不醒 checked
    /// continuation，socket 一死即三方互等死锁、
    /// 界面无限转圈（2026-12-12 真机故障）。
    private func awaitResult(
        id: Int, timeout: Double
    ) async -> GatewayRPCResultBox? {
        if let early = earlyResults.removeValue(forKey: id) {
            return early
        }
        return await withCheckedContinuation { cont in
            if let early = earlyResults.removeValue(forKey: id) {
                cont.resume(returning: early)
            } else {
                pending[id] = cont
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    await self?.expirePending(id: id)
                }
            }
        }
    }

    private func expirePending(id: Int) {
        pending.removeValue(forKey: id)?.resume(returning: nil)
    }

    private func failAllPending() {
        let all = pending
        pending = [:]
        earlyResults = [:]
        for cont in all.values {
            cont.resume(returning: nil)
        }
    }

    private func receiveData(
        _ task: URLSessionWebSocketTask
    ) async throws -> Data {
        switch try await task.receive() {
        case .data(let data):
            return data
        case .string(let text):
            return Data(text.utf8)
        @unknown default:
            return Data()
        }
    }

    /// 有界收一帧（首帧 ready 用）：超时先判失败再
    /// cancel socket 解开底层 receive，once 盒保证
    /// 续体只 resume 一次（不用任务组竞速——组作用
    /// 域等全部子任务是旧死锁形态）
    private func receiveData(
        _ task: URLSessionWebSocketTask, timeout: Double,
        instanceID: String? = nil
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let once = GatewayResumeOnceBox(continuation)
            Task { [weak self] in
                guard let self else {
                    once.resume(throwing: URLError(.cancelled))
                    return
                }
                do {
                    once.resume(
                        returning: try await self.receiveData(task)
                    )
                } catch {
                    once.resume(throwing: error)
                }
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                // 只在超时赢下竞速时 cancel：帧已先到
                // 时误 cancel 会杀掉健康连接
                if once.resume(throwing: URLError(.timedOut)) {
                    if let self {
                        await self.closeSocket(
                            task, instanceID: instanceID,
                            trigger: .receiveTimeout)
                    } else {
                        task.cancel(with: .goingAway, reason: nil)
                    }
                }
            }
        }
    }

    private func loadBook() {
        guard let bookKey,
              let data = UserDefaults.standard.data(forKey: bookKey),
              let decoded = try? JSONDecoder().decode(
                  GatewayWatermarkBook.self, from: data
              )
        else {
            book = GatewayWatermarkBook()
            return
        }
        book = decoded
    }

    // Reconnect reads the in-memory cursor immediately. Coalesce only the disk checkpoint.
    private func scheduleBookSave() {
        guard bookKey != nil, pendingBookSave == nil else { return }
        pendingBookSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.saveBook()
        }
    }

    private func saveBook() {
        pendingBookSave?.cancel()
        pendingBookSave = nil
        guard let bookKey,
              let data = try? JSONEncoder().encode(book)
        else { return }
        UserDefaults.standard.set(data, forKey: bookKey)
    }
}

/// RPC result 字典的 Sendable 盒（MainActor 内传递用）。
struct GatewayRPCResultBox: @unchecked Sendable {
    let dict: [String: Any]?
    var refusal: CanonicalRPCRefusal? = nil
}

extension GatewaySyncClient.RPCOutcome {
    var isResult: Bool {
        if case .result = self { return true }
        return false
    }
}

/// continuation 一次性 resume 盒：回调/超时两路竞速
/// 先到者赢、后到者丢弃（重复 resume 是致命错误）
private final class GatewayResumeOnceBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    @discardableResult
    func resume(returning value: Value) -> Bool {
        guard let continuation = take() else { return false }
        continuation.resume(returning: value)
        return true
    }

    @discardableResult
    func resume(throwing error: Error) -> Bool {
        guard let continuation = take() else { return false }
        continuation.resume(throwing: error)
        return true
    }

    private func take() -> CheckedContinuation<Value, Error>? {
        lock.lock()
        defer { lock.unlock() }
        let taken = continuation
        continuation = nil
        return taken
    }
}

/// One foreground reader owns one receipt check at a time. New activity
/// defers the next check without creating a timer for every streamed token.
@MainActor
final class ForegroundReceiptWatch {
    private let silence: Duration
    private var nextCheck = ContinuousClock.now
    private var wake: Task<Void, Never>?
    private(set) var finished = false

    init(silence: Duration = .seconds(3)) {
        self.silence = silence
    }

    func noteActivity() {
        nextCheck = .now.advanced(by: silence)
    }

    func requestCheck() {
        nextCheck = .now
        wake?.cancel()
    }

    func finish() {
        finished = true
        wake?.cancel()
    }

    /// Nil means the subscription ended or its owner changed. A time limit
    /// only ends this watch, never the server-side turn.
    func poll(
        for budget: TimeInterval,
        isCurrent: () -> Bool,
        receipt: () async -> CanonicalAdmission?,
        onActive: (CanonicalAdmission) -> Void
    ) async -> CanonicalAdmission? {
        let deadline = ContinuousClock.now.advanced(by: .seconds(budget))
        while !Task.isCancelled, !finished, isCurrent(), ContinuousClock.now < deadline {
            if ContinuousClock.now < nextCheck {
                let until = min(deadline, nextCheck)
                let alarm = Task<Void, Never> {
                    try? await Task.sleep(until: until, clock: .continuous)
                }
                wake = alarm
                await withTaskCancellationHandler {
                    await alarm.value
                } onCancel: { alarm.cancel() }
                wake = nil
                continue
            }
            let admission = await receipt()
            guard !Task.isCancelled, !finished, isCurrent() else { return nil }
            // A missing reply or a nonterminal receipt must never spin.
            nextCheck = .now.advanced(by: silence)
            guard let admission else { continue }
            if admission.status.isTerminal || admission.status == .unknown { return admission }
            onActive(admission)
        }
        return nil
    }
}
