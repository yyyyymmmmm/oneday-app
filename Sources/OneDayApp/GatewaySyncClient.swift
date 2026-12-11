import Foundation
import OneDayCore
import SwiftUI

/// WS canonical 连接层（一期同步 + 二期发送动词）：
/// /api/ws canonical authority 长连接。握手（每 socket 必发
/// client.capabilities + client.hello 单往返拿水位回放）、
/// sessions.changed 驱动名单同步、直播帧推进水位、
/// 断线 full-jitter 重连梯（0.3s 基、15s 封顶）。
/// 纯判定全在 OneDayCore.GatewaySyncCore，本类只管 socket。
@MainActor
@Observable
final class GatewaySyncClient {
    /// socket 活着（可收 sessions.changed 等广播）。
    private(set) var isConnected = false
    /// canonical 可发：hello 成功且服务端 session
    /// authority 为真才置位。发送门（waitReady /
    /// rpcOutcome / attach）只认这一旗；旧后端降级
    /// 只收同步时 isConnected=true 而本旗保持 false，
    /// 发送走离线停泊，不冲进 attach 吃 unknown。
    private(set) var isReady = false
    private(set) var sessionAuthority = false
    /// 最近一次断线/降级原因（界面常驻呈现用，
    /// 不许只写不读）。
    private(set) var lastError: String?

    /// sessions.changed 去重后的同步信号（名单重拉）。
    var onSessionsChanged: ((GatewaySessionsChangedGate.Verdict) -> Void)?
    /// 回放窗判定为需快照/补帧的会话（历史重读收口）。
    var onSnapshotNeeded: ((String) -> Void)?
    /// hello 完成（staged drain / 回前台重读的就绪信号）。
    var onReady: (() -> Void)?
    /// canonical 直播事件（message/tool/session.info 等原始帧字典）。
    var onCanonicalEvent: (([String: Any]) -> Void)?
    /// approval/clarify server request（method, storedSessionID, params）。
    var onServerRequest: ((String, String, [String: Any]) -> Void)?
    /// Test-only scripted canonical RPC responder. Production
    /// never sets it; when set, waitReady/rpcOutcome use it
    /// instead of a socket so pump/approval tests exercise
    /// the real canonical verb layer without a server.
    var rpcResponderOverride:
        (@MainActor (String, [String: Any]) async -> RPCOutcome)?

    struct CanonicalServerRequest: @unchecked Sendable {
        var method: String
        var params: [String: Any]
    }

    func ingestFrameForTesting(_ root: [String: Any]) {
        guard let data = try? JSONSerialization.data(
            withJSONObject: root) else { return }
        handleFrame(data)
    }

    struct AttachedSession: Equatable {
        var storedID: String
        var runtimeID: String
        var generation: Int?
        var running: Bool
        var queueHeld: Bool
        var pending: [CanonicalPendingAdmission] = []
        var lastSequence: Int?
    }
    private var attached: [String: AttachedSession] = [:]
    private var eventBuffer: [CanonicalLiveEvent] = []
    private var eventSubscribers: [UUID: (CanonicalLiveEvent) -> Void] = [:]
    private var requestSubscribers: [UUID: (String, String, [String: Any]) -> Void] = [:]
    /// 事件流收口口：socket 断开/stop 时 finish 全部
    /// 订阅流，消费者（前台 follow/后台哨兵）随即醒来
    /// 走 receipt 对账，不许在死流上无限等帧
    private var streamFinishers: [UUID: () -> Void] = [:]

    private var loopTask: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var book = GatewayWatermarkBook()
    private var gate = GatewaySessionsChangedGate()
    private var bookKey: String?
    private var nextID = 1
    /// 等回帧的请求：id → 续体（hello / events.since）。
    private var pending: [Int: CheckedContinuation<GatewayRPCResultBox?, Never>] = [:]
    /// 回帧先于续体登记到达时的暂存（id → result，nil=error 帧）
    private var earlyResults: [Int: GatewayRPCResultBox] = [:]
    private var backgroundGraceTask: Task<Void, Never>?
    private var lastConfig: ServerConfig?
    private var ticketProvider: (() async throws -> String)?

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String ?? "0"
    }

    // MARK: - 生命周期

    /// 连上后启动（幂等：同账号已在跑不重起）。
    func start(
        config: ServerConfig,
        accountID: String = "",
        ticket: @escaping () async throws -> String
    ) {
        // 水位按实例+账号隔离：同服切号不许共用
        // hello 水位（旧号 seq 会让新号回放误判截断）
        let key = "gatewayWatermarks.\(config.canonicalAddress)"
            + ".\(accountID)"
        lastConfig = config
        ticketProvider = ticket
        if loopTask != nil, bookKey == key { return }
        stop()
        lastConfig = config
        ticketProvider = ticket
        bookKey = key
        loadBook()
        loopTask = Task { [weak self] in
            await self?.runLoop(config: config, ticket: ticket)
        }
    }

    func stop() {
        loopTask?.cancel()
        loopTask = nil
        backgroundGraceTask?.cancel()
        backgroundGraceTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        isConnected = false
        isReady = false
        sessionAuthority = false
        attached = [:]
        // 切号/切实例隔离：上一实例的事件缓冲不许
        // 带进新连接——存量 id 同形（oneday-main-*）
        // 时旧帧会被回放进新账号的轮次
        eventBuffer = []
        earlyResults = [:]
        failAllPending()
        finishAllStreams()
    }

    /// 发送前等 WS 就绪（有界）：未就绪＝还没发出去，
    /// 调用方按离线停泊处置，不冒充未知态。
    func waitReady(seconds: Double = 8) async -> Bool {
        if rpcResponderOverride != nil { return true }
        let deadline = Date().addingTimeInterval(seconds)
        while !isReady, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return false }
        }
        return isReady
    }

    /// 切后台：调用方先 flush 落盘，本层 grace 内保连接，
    /// 超 25 秒仍在后台则断开（回前台重挂）。
    func enterBackground() {
        backgroundGraceTask?.cancel()
        backgroundGraceTask = Task { [weak self] in
            try? await Task.sleep(
                for: .seconds(GatewayBackgroundPolicy.graceSeconds)
            )
            guard !Task.isCancelled, let self else { return }
            if GatewayBackgroundPolicy.onGraceExpired(
                stillBackground: true
            ) == .disconnect {
                self.socket?.cancel(with: .goingAway, reason: nil)
                self.socket = nil
                self.isConnected = false
                self.isReady = false
                self.sessionAuthority = false
                self.failAllPending()
            }
        }
    }

    /// 回前台：取消 grace；连接已断则踢重连循环重挂，
    /// 历史重读由调用方走既有对账（历史为准）。
    func enterForeground() {
        backgroundGraceTask?.cancel()
        backgroundGraceTask = nil
        guard let config = lastConfig, let ticket = ticketProvider
        else { return }
        if loopTask == nil || !isConnected {
            // 旧循环可能卡在退避睡眠：停掉重起，立即重挂
            let savedConfig = config
            let savedTicket = ticket
            stop()
            start(config: savedConfig, ticket: savedTicket)
        } else if let socket {
            // 旗说连着可能是后台期间半开：回前台先
            // ping 探活，不回即 cancel 走 pump 收口重连，
            // 不等心跳环下一拍
            Task { [weak self] in
                let alive = await Self.ping(socket, timeout: 5)
                guard let self, !alive, self.socket === socket
                else { return }
                self.lastError = "与服务器的连接已断开，正在重连"
                socket.cancel(with: .goingAway, reason: nil)
            }
        }
    }

    // MARK: - 连接循环

    private func runLoop(
        config: ServerConfig,
        ticket: @escaping () async throws -> String
    ) async {
        var attempt = 0
        while !Task.isCancelled {
            do {
                try await connectOnce(config: config, ticket: ticket)
                attempt = 0
            } catch {
                if Task.isCancelled { break }
                // 泵退出已写明人话原因时不覆盖成系统英文
                if lastError == nil
                    || (error as? URLError)?.code
                        != .networkConnectionLost {
                    lastError = error.localizedDescription
                }
            }
            isConnected = false
            isReady = false
            sessionAuthority = false
            socket = nil
            attached = [:]
            failAllPending()
            if Task.isCancelled { break }
            let delay = GatewayReconnectLadder.delay(
                attempt: attempt,
                random01: Double.random(in: 0...1)
            )
            attempt += 1
            try? await Task.sleep(for: .seconds(delay))
        }
    }

    private func connectOnce(
        config: ServerConfig,
        ticket: () async throws -> String
    ) async throws {
        let wsTicket = try await ticket()
        guard var comps = URLComponents(
            url: config.endpoint("/api/ws"),
            resolvingAgainstBaseURL: false
        ) else { throw URLError(.badURL) }
        if comps.scheme == "https" { comps.scheme = "wss" }
        if comps.scheme == "http" { comps.scheme = "ws" }
        guard let url = comps.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        // canonical 方言 + 一次性票据子协议（零期真实例实证形态）
        request.setValue(
            "hermes-gateway-v1, hermes-gateway-ticket.\(wsTicket)",
            forHTTPHeaderField: "Sec-WebSocket-Protocol"
        )
        let task = URLSession.shared.webSocketTask(with: request)
        socket = task
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }

        // 首帧 gateway.ready：判 authority 只认它，
        // /api/status 的 gateway stopped 是误导信号（零期结论）。
        // 首帧等待有界（10 秒）：服务端接受连接却永不发
        // ready 时旧口径 connectOnce 永久挂起、pump 未起、
        // 双旗不置位、runLoop 不进重连梯——超时 cancel
        // socket、写人话原因后抛错进重连梯
        let readyData: Data
        do {
            readyData = try await receiveData(task, timeout: 10)
        } catch {
            if socket === task {
                lastError = "与服务器的连接建立超时，正在重连"
            }
            task.cancel(with: .goingAway, reason: nil)
            throw URLError(.networkConnectionLost)
        }
        guard let ready = GatewayReadyFrame.parse(readyData) else {
            throw URLError(.cannotParseResponse)
        }
        sessionAuthority = ready.sessionAuthority

        // 每 socket 必发两帧流水线连发：capabilities 先行
        // （不发 approval/clarify 被 fail-fast），hello 单
        // 往返拿能力+水位回放；hello 被拒（旧后端 -32601）
        // 时同 socket 已有 capabilities，不重拨、降级只收
        // sessions.changed。
        let capsID = claimID()
        let helloID = claimID()
        if let frame = GatewayHandshake.requestFrame(
            id: capsID,
            method: "client.capabilities",
            params: GatewayHandshake.capabilitiesParams(
                appVersion: Self.appVersion
            )
        ) {
            try await task.send(.string(frame))
        }
        let helloFrame = GatewayHandshake.requestFrame(
            id: helloID,
            method: "client.hello",
            params: GatewayHandshake.helloParams(
                appVersion: Self.appVersion,
                book: book,
                replayEpoch: ready.replayEpoch
            )
        )
        // 接收泵先起：处理直播帧并分发回帧；泵退出
        // 即唤醒全部等待者（见 receivePump），hello
        // 等待不再可能死锁。回帧抢先由 earlyResults
        // 暂存，故先发帧再等也安全。
        let pump = Task { [weak self] in
            await self?.receivePump(task)
        }
        defer { pump.cancel() }
        // 半开自愈：周期 ping＋pong 时限。NAT/代理/
        // 服务端假死时收帧永不报错也不来帧，isReady
        // 假活、RPC 逐个超时变 unknown——ping 不回即
        // cancel socket，走既有 pump 退出收口进重连梯
        let heartbeat = Task { [weak self] in
            await self?.heartbeatLoop(task)
        }
        defer { heartbeat.cancel() }
        isConnected = true
        if let helloFrame {
            try await task.send(.string(helloFrame))
        }

        let helloBox = await awaitResult(id: helloID, timeout: 10)
        var helloOK = false
        if let result = helloBox?.dict,
           let hello = GatewayHelloResult.parse(result: result) {
            await applyHello(hello, task: task)
            helloOK = true
        }
        if helloOK, sessionAuthority, isConnected {
            // canonical 可发：hello 成功 + authority
            isReady = true
            lastError = nil
            onReady?()
        } else if isConnected, !sessionAuthority {
            // 旧后端降级：socket 活着只收同步广播，
            // 发送门不开，原因常驻呈现（不假装就绪）
            isReady = false
            lastError = "服务器不支持新版发送协议，消息将排队等待"
        } else {
            // authority 在但 hello 失败/超时，或等待
            // 期间 socket 已死：抛错进重连梯，不许
            // 坐在半死连接上无限转圈
            throw URLError(.networkConnectionLost)
        }
        await pump.value
        throw URLError(.networkConnectionLost)
    }

    private func receivePump(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let data = try await receiveData(task)
                handleFrame(data)
            } catch {
                break
            }
        }
        // close（哪怕 code=1000）也算断：立即唤醒全部
        // 等待者（hello/RPC 秒级判失败，不等超时）、
        // 关发送门、写明原因供界面呈现；runLoop 随即
        // 进重连梯。旧泵退出不许清新连接的旗。
        guard socket === task else { return }
        isConnected = false
        isReady = false
        if !Task.isCancelled {
            lastError = "与服务器的连接已断开，正在重连"
        }
        failAllPending()
        finishAllStreams()
    }

    /// 心跳环：20 秒一 ping、10 秒无 pong 判半开，
    /// cancel socket 触发 pump 退出收口（关发送门、
    /// 写断线原因、finish 事件流、runLoop 进重连梯）
    private func heartbeatLoop(
        _ task: URLSessionWebSocketTask
    ) async {
        while !Task.isCancelled, socket === task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, socket === task else { return }
            let alive = await Self.ping(task, timeout: 10)
            guard !Task.isCancelled, socket === task else { return }
            if !alive {
                lastError = "与服务器的连接已断开，正在重连"
                task.cancel(with: .goingAway, reason: nil)
                return
            }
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
        let finishers = streamFinishers
        streamFinishers = [:]
        eventSubscribers = [:]
        requestSubscribers = [:]
        for finish in finishers.values { finish() }
    }

    private func handleFrame(_ data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any] else { return }
        if let changed = GatewaySessionsChanged.parse(data) {
            let verdict = gate.admit(changed)
            if verdict != .duplicate {
                onSessionsChanged?(verdict)
            }
        }
        if var event = CanonicalEventParser.parse(root) {
            // runtime id -> stored id for consumers keyed by ledger
            if let hit = attached.values.first(
                where: { $0.runtimeID == event.sessionID }) {
                event.sessionID = hit.storedID
            }
            eventBuffer.append(event)
            if eventBuffer.count > 1000 {
                eventBuffer.removeFirst(eventBuffer.count - 1000)
            }
            for handler in eventSubscribers.values { handler(event) }
            onCanonicalEvent?(root)
            if let live = GatewaySessionEvent.parseLiveFrame(data) {
                book.record(
                    sessionID: live.sessionID,
                    seq: live.seq,
                    epoch: live.epoch
                )
                saveBook()
            }
            return
        }
        if let request = CanonicalEventParser.parseServerRequest(root) {
            let stored = attached.values.first(
                where: { $0.runtimeID == request.sessionID })?.storedID
                ?? request.sessionID
            onServerRequest?(request.method, stored, request.params)
            for handler in requestSubscribers.values {
                handler(request.method, stored, request.params)
            }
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

    func canonicalServerRequests(
        storedSessionID: String
    ) -> AsyncStream<CanonicalServerRequest> {
        AsyncStream { continuation in
            let key = UUID()
            requestSubscribers[key] = { method, stored, params in
                if stored == storedSessionID {
                    continuation.yield(CanonicalServerRequest(method: method, params: params))
                }
            }
            streamFinishers[key] = { continuation.finish() }
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.requestSubscribers[key] = nil
                    self?.streamFinishers[key] = nil
                }
            }
        }
    }

    /// 直播事件流：先回放缓冲里同 admission 的帧（排队轮
    /// 在前轮驱动期到达的帧不丢），再接直播。无 admission
    /// 键的帧只走直播、不回放（防旧轮帧串入新轮）。
    func canonicalEvents(
        storedSessionID: String, admissionID: String?
    ) -> AsyncStream<CanonicalLiveEvent> {
        AsyncStream { continuation in
            let key = UUID()
            if let admissionID {
                for event in eventBuffer
                where event.sessionID == storedSessionID
                    && event.admissionID == admissionID
                    && CanonicalReplayPolicy.shouldReplay(event) {
                    continuation.yield(event)
                }
            }
            eventSubscribers[key] = { event in
                guard event.sessionID == storedSessionID else { return }
                // Cross-turn guard: another admission's frames and
                // admission-less content frames never enter this
                // turn's stream (session.info idle notices pass).
                if let admissionID,
                   !CanonicalEventGuard.admits(
                       event, admissionID: admissionID) {
                    return
                }
                continuation.yield(event)
            }
            streamFinishers[key] = { continuation.finish() }
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.eventSubscribers[key] = nil
                    self?.streamFinishers[key] = nil
                }
            }
        }
    }

    // MARK: - hello 回放与恢复三段夹逼

    private func applyHello(
        _ hello: GatewayHelloResult,
        task: URLSessionWebSocketTask
    ) async {
        for window in hello.windows {
            var plan = GatewayRecoveryPlan()
            let decision = GatewayReplayEvaluator.evaluate(
                window: window,
                watermark: book.marks[window.sessionID]
            )
            plan.replayFinished(decision)
            await driveRecovery(
                plan: &plan,
                sessionID: window.sessionID,
                firstDecision: decision,
                task: task
            )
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
            switch plan.stage {
            case .replaySince:
                // 整轮重走：从当前水位再补一帧
                decision = await eventsSince(sessionID: sessionID, task: task)
                plan.replayFinished(decision)
            case .activateSnapshot:
                if case .snapshotRequired(let reset, let epoch) = decision {
                    book.record(sessionID: sessionID, seq: reset, epoch: epoch)
                }
                onSnapshotNeeded?(sessionID)
                plan.snapshotFinished(ok: true)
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
        guard let box = await awaitResult(id: id, timeout: 10),
              let result = box.dict else {
            return .keepCursor(reason: "events-since-no-reply")
        }
        let events = (result["events"] as? [[String: Any]] ?? [])
            .compactMap { raw -> GatewaySessionEvent? in
                guard let type = raw["type"] as? String,
                      let sid = raw["session_id"] as? String,
                      let seq = (raw["seq"] as? NSNumber)?.intValue
                else { return nil }
                return GatewaySessionEvent(
                    type: type,
                    sessionID: sid,
                    seq: seq,
                    epoch: raw["replay_epoch"] as? String ?? ""
                )
            }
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

    enum RPCOutcome {
        case result([String: Any])
        case refused(CanonicalRPCRefusal)
        case unknown
    }

    /// 通用 canonical RPC：明确拒绝与未知态分开——拒绝才
    /// 证明未受理，超时/断线一律未知（同键重发/receipt 收口）。
    func rpcOutcome(
        method: String, params: [String: Any], timeout: Double = 30
    ) async -> RPCOutcome {
        if let rpcResponderOverride {
            return await rpcResponderOverride(method, params)
        }
        guard let socket, isReady else { return .unknown }
        let id = claimID()
        guard let frame = GatewayHandshake.requestFrame(
            id: id, method: method, params: params) else { return .unknown }
        do { try await socket.send(.string(frame)) } catch { return .unknown }
        guard let box = await awaitResult(id: id, timeout: timeout)
        else { return .unknown }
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
    enum AttachOutcome {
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
        let outcome = await rpcOutcome(
            method: "session.resume",
            params: ["session_id": storedSessionID,
                     "omit_messages": true])
        switch outcome {
        case .result(let r):
            let snapshot = CanonicalSessionSnapshot.parse(r)
            let session = AttachedSession(
                storedID: storedSessionID,
                runtimeID: snapshot.runtimeID ?? storedSessionID,
                generation: snapshot.generation,
                running: snapshot.running,
                queueHeld: snapshot.queueHeld,
                pending: snapshot.pending,
                lastSequence: snapshot.lastSequence)
            attached[storedSessionID] = session
            return .attached(session)
        case .refused(let refusal):
            return .refused(refusal)
        case .unknown:
            return .unknown
        }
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
        guard isReady || rpcResponderOverride != nil else { return nil }
        let outcome = await rpcOutcome(
            method: "session.resume",
            params: ["session_id": storedSessionID,
                     "omit_messages": true])
        guard case .result(let r) = outcome else { return nil }
        let snapshot = CanonicalSessionSnapshot.parse(r)
        let session = AttachedSession(
            storedID: storedSessionID,
            runtimeID: snapshot.runtimeID ?? storedSessionID,
            generation: snapshot.generation,
            running: snapshot.running,
            queueHeld: snapshot.queueHeld,
            pending: snapshot.pending,
            lastSequence: snapshot.lastSequence)
        attached[storedSessionID] = session
        return session
    }

    func attachedSession(storedSessionID: String) -> AttachedSession? {
        attached[storedSessionID]
    }

    /// canonical 建会话（session.create，服务端铸 local- id
    /// 并订阅）：存量 api_server/import 落行无 binding，
    /// 上游只挂只读历史、prompt.submit 必拒
    /// session_read_only（2026-12-12 真机+探针实锤）——
    /// 可写会话只能由此口新建，不许再 import 落行冒充。
    func createCanonicalSession(
        title: String?, model: String?, provider: String?
    ) async -> AttachedSession? {
        guard isReady || rpcResponderOverride != nil else { return nil }
        var params: [String: Any] = ["source": "gui"]
        if let title, !title.isEmpty { params["title"] = title }
        if let model, !model.isEmpty { params["model"] = model }
        if let provider, !provider.isEmpty {
            params["provider"] = provider
        }
        guard case .result(let r) = await rpcOutcome(
            method: "session.create", params: params)
        else { return nil }
        let snapshot = CanonicalSessionSnapshot.parse(r)
        guard let storedID = snapshot.storedID ?? snapshot.runtimeID
        else { return nil }
        let session = AttachedSession(
            storedID: storedID,
            runtimeID: snapshot.runtimeID ?? storedID,
            generation: snapshot.generation,
            running: snapshot.running,
            queueHeld: snapshot.queueHeld,
            pending: snapshot.pending,
            lastSequence: snapshot.lastSequence)
        attached[storedID] = session
        return session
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
        attachments: [CanonicalAttachment] = []
    ) async -> SubmitOutcome {
        guard let session = await attach(storedSessionID: storedSessionID)
        else { return .unknown }
        let params = CanonicalWire.params(
            .submit, sessionID: session.runtimeID,
            submissionID: submissionID, text: text,
            attachments: attachments, queued: queued,
            apiText: apiText, model: model, provider: provider)
        switch await rpcOutcome(method: CanonicalVerb.submit.rawValue,
                                params: params) {
        case .result(let r):
            if r["voice_stopped"] as? Bool == true {
                return .refused(CanonicalRPCRefusal(
                    code: "invalid_submission", message: "voice stopped"))
            }
            guard let admission = CanonicalAdmission.parse(r)
            else { return .unknown }
            if let generation = admission.generation {
                attached[storedSessionID]?.generation = generation
            }
            return .admission(admission)
        case .refused(let refusal):
            // 会话已被回收：摘订阅缓存，调用方同键重投时重挂
            if refusal.code == "4007" || refusal.code == "4001" {
                attached[storedSessionID] = nil
            }
            return .refused(refusal)
        case .unknown:
            return .unknown
        }
    }

    func receipt(storedSessionID: String, admissionID: String)
        async -> CanonicalAdmission? {
        guard let session = await attach(storedSessionID: storedSessionID)
        else { return nil }
        var params = CanonicalWire.params(
            .receipt, sessionID: session.runtimeID,
            admissionID: admissionID)
        params["include_result"] = true
        guard let r = await rpcResult(.receipt, params: params)
        else { return nil }
        return CanonicalAdmission.parse(r)
    }

    func resolveUnknown(storedSessionID: String, admissionID: String,
                        generation: Int?) async -> CanonicalAdmission? {
        guard let session = await attach(storedSessionID: storedSessionID),
              let gen = generation ?? session.generation,
              let r = await rpcResult(.resolveUnknown, params: CanonicalWire.params(
                .resolveUnknown, sessionID: session.runtimeID,
                admissionID: admissionID, generation: gen))
        else { return nil }
        return CanonicalAdmission.parse(r)
    }

    /// session.steer 结果三分：已吸收（queued/
    /// redirected）／证明未吸收（status=rejected、
    /// RPC 明确拒绝、或根本没发出去）／未知（传输
    /// 中断回执丢失，可能已吸收——不许冒充未注入
    /// 诱导换路重发，调用方停泊对账）。
    enum SteerOutcome: Equatable {
        case absorbed
        case notAbsorbed
        case unknown
    }

    func steer(storedSessionID: String, text: String,
               generation: Int?) async -> SteerOutcome {
        // 代次必须新鲜：attach 缓存的 generation 不随
        // 事件更新，旧代次 steer 必吃 stale_generation
        let fresh = await refreshSnapshot(
            storedSessionID: storedSessionID)
        var session = fresh
        if session == nil {
            session = await attach(storedSessionID: storedSessionID)
        }
        guard let session,
              let gen = fresh?.generation ?? generation
                ?? session.generation
        else { return .notAbsorbed }
        switch await rpcOutcome(
            method: CanonicalVerb.steer.rawValue,
            params: CanonicalWire.params(
                .steer, sessionID: session.runtimeID,
                text: text, generation: gen),
            timeout: 15
        ) {
        case .result(let r):
            switch r["status"] as? String {
            case "queued", "redirected":
                return .absorbed
            case "rejected":
                return .notAbsorbed
            default:
                return .unknown
            }
        case .refused:
            return .notAbsorbed
        case .unknown:
            return .unknown
        }
    }

    func interrupt(storedSessionID: String, generation: Int?,
                   holdQueue: Bool = true) async -> Bool {
        let fresh = await refreshSnapshot(
            storedSessionID: storedSessionID)
        var session = fresh
        if session == nil {
            session = await attach(storedSessionID: storedSessionID)
        }
        guard let session,
              let gen = fresh?.generation ?? generation
                ?? session.generation
        else { return false }
        return await rpcResult(.interrupt, params: CanonicalWire.params(
            .interrupt, sessionID: session.runtimeID,
            generation: gen, holdQueue: holdQueue)) != nil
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
        guard let admission = CanonicalAdmission.parse(r)
        else { return false }
        return admission.status == .cancelled
            || admission.outcome == "cancelled"
    }

    func resumeQueue(storedSessionID: String) async -> Bool {
        guard let session = await attach(storedSessionID: storedSessionID)
        else { return false }
        return await rpcResult(.resumeQueue, params: CanonicalWire.params(
            .resumeQueue, sessionID: session.runtimeID)) != nil
    }

    func approveOutcome(storedSessionID: String, generation: Int?,
                        promptID: String, choice: String)
        async -> RPCOutcome {
        guard let session = await attach(storedSessionID: storedSessionID),
              let gen = generation ?? session.generation
        else { return .unknown }
        var params = CanonicalWire.params(
            .submit, sessionID: session.runtimeID, generation: gen)
        params["prompt_id"] = promptID
        params["choice"] = choice
        return await rpcOutcome(method: "approval.respond", params: params)
    }

    func approve(storedSessionID: String, generation: Int?,
                 promptID: String, choice: String) async -> Bool {
        await approveOutcome(
            storedSessionID: storedSessionID, generation: generation,
            promptID: promptID, choice: choice).isResult
    }

    func clarifyRespond(storedSessionID: String, generation: Int?,
                        promptID: String, answer: String) async -> Bool {
        guard let session = await attach(storedSessionID: storedSessionID),
              let gen = generation ?? session.generation
        else { return false }
        var params = CanonicalWire.params(
            .submit, sessionID: session.runtimeID, generation: gen)
        params["prompt_id"] = promptID
        params["answer"] = answer
        return await rpcOutcome(method: "clarify.respond",
                                params: params).isResult
    }

    /// 结构化附件：图片字节经 image.attach_bytes 上传，
    /// submit 只带 attachments[{path,mime}]。
    func attachImageBytes(storedSessionID: String, base64: String)
        async -> CanonicalAttachment? {
        guard let session = await attach(storedSessionID: storedSessionID)
        else { return nil }
        var params = CanonicalWire.params(
            .imageAttachBytes, sessionID: session.runtimeID)
        params["content_base64"] = base64
        guard let r = await rpcResult(.imageAttachBytes, params: params),
              let path = r["path"] as? String else { return nil }
        return CanonicalAttachment(
            path: path, mime: r["mime"] as? String ?? "image/jpeg")
    }

    /// 非图片文件暂存：官方 file.attach 把已上传文件
    /// 暂存进会话工作区并回 @file: 引用，submit 的
    /// api_text 带引用才被展开。结构化 attachments
    /// 只认图片暂存路径——文件直带必吃 4001
    /// invalid_params（2026-12-12 NAS v1.0.2 实测：
    /// 相对/绝对路径、text/plain/octet-stream 全拒；
    /// file.attach+api_text 引用实测读到原文）。
    func attachFile(storedSessionID: String, path: String)
        async -> String? {
        guard let session = await attach(storedSessionID: storedSessionID)
        else { return nil }
        var params = CanonicalWire.params(
            .fileAttach, sessionID: session.runtimeID)
        params["path"] = path
        guard let r = await rpcResult(.fileAttach, params: params),
              r["attached"] as? Bool == true,
              let ref = r["ref_text"] as? String, !ref.isEmpty
        else { return nil }
        return ref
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
        _ task: URLSessionWebSocketTask, timeout: Double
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
            Task {
                try? await Task.sleep(for: .seconds(timeout))
                // 只在超时赢下竞速时 cancel：帧已先到
                // 时误 cancel 会杀掉健康连接
                if once.resume(throwing: URLError(.timedOut)) {
                    task.cancel(with: .goingAway, reason: nil)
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

    private func saveBook() {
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
