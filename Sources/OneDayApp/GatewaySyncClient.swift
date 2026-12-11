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
    private(set) var isReady = false
    private(set) var sessionAuthority = false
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

    private var loopTask: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var book = GatewayWatermarkBook()
    private var gate = GatewaySessionsChangedGate()
    private var bookKey: String?
    private var nextID = 1
    /// 等回帧的请求：id → 续体（hello / events.since）。
    private var pending: [Int: CheckedContinuation<GatewayRPCResultBox, Never>] = [:]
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
        ticket: @escaping () async throws -> String
    ) {
        let key = "gatewayWatermarks.\(config.canonicalAddress)"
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
        isReady = false
        attached = [:]
        failAllPending()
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
                self.isReady = false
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
        if loopTask == nil || !isReady {
            // 旧循环可能卡在退避睡眠：停掉重起，立即重挂
            let savedConfig = config
            let savedTicket = ticket
            stop()
            start(config: savedConfig, ticket: savedTicket)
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
                lastError = error.localizedDescription
            }
            isReady = false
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
        // /api/status 的 gateway stopped 是误导信号（零期结论）
        let readyData = try await receiveData(task)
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
            try await task.send(.data(frame))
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
        // 先起等待任务再发帧；回帧抢先由 earlyResults 暂存
        let helloTask = Task { await awaitResult(id: helloID) }
        if let helloFrame {
            try await task.send(.data(helloFrame))
        }

        // 接收泵与 hello 等待并发：泵处理直播帧并分发回帧
        let pump = Task { [weak self] in
            await self?.receivePump(task)
        }
        defer { pump.cancel() }

        if let box = await awaitWithTimeout(helloTask, seconds: 10),
           let result = box.dict,
           let hello = GatewayHelloResult.parse(result: result) {
            await applyHello(hello, task: task)
        }
        isReady = true
        lastError = nil
        onReady?()
        await pump.value
        throw URLError(.networkConnectionLost)
    }

    private func receivePump(_ task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let data = try await receiveData(task)
                handleFrame(data)
            } catch {
                return
            }
        }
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
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.requestSubscribers[key] = nil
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
                    && event.admissionID == admissionID {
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
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    self?.eventSubscribers[key] = nil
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
        let resultTask = Task { await awaitResult(id: id) }
        if let frame = GatewayHandshake.requestFrame(
            id: id,
            method: "session.events.since",
            params: GatewayHandshake.eventsSinceParams(
                sessionID: sessionID,
                lastSequence: mark?.seq ?? 0,
                epoch: mark?.epoch ?? ""
            )
        ) {
            try? await task.send(.data(frame))
        }
        guard let box = await awaitWithTimeout(resultTask, seconds: 10),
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
        let resultTask = Task { await awaitResult(id: id) }
        guard let frame = GatewayHandshake.requestFrame(
            id: id, method: method, params: params) else { return .unknown }
        do { try await socket.send(.data(frame)) } catch { return .unknown }
        guard let box = await awaitWithTimeout(resultTask, seconds: timeout)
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
    @discardableResult
    func attach(storedSessionID: String) async -> AttachedSession? {
        if let hit = attached[storedSessionID],
           isReady || rpcResponderOverride != nil { return hit }
        return await refreshSnapshot(storedSessionID: storedSessionID)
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

    /// session.steer 回执 status：queued/redirected/rejected；
    /// nil＝未知（不许冒充未注入诱导重发）。
    func steer(storedSessionID: String, text: String,
               generation: Int?) async -> String? {
        guard let session = await attach(storedSessionID: storedSessionID),
              let gen = generation ?? session.generation,
              let r = await rpcResult(.steer, params: CanonicalWire.params(
                .steer, sessionID: session.runtimeID,
                text: text, generation: gen))
        else { return nil }
        return r["status"] as? String
    }

    func interrupt(storedSessionID: String, generation: Int?,
                   holdQueue: Bool = true) async -> Bool {
        guard let session = await attach(storedSessionID: storedSessionID),
              let gen = generation ?? session.generation
        else { return false }
        return await rpcResult(.interrupt, params: CanonicalWire.params(
            .interrupt, sessionID: session.runtimeID,
            generation: gen, holdQueue: holdQueue)) != nil
    }

    func cancelQueued(storedSessionID: String, admissionID: String) async -> Bool {
        guard let session = await attach(storedSessionID: storedSessionID)
        else { return false }
        return await rpcResult(.cancel, params: CanonicalWire.params(
            .cancel, sessionID: session.runtimeID,
            admissionID: admissionID)) != nil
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

    // MARK: - 工具

    private func claimID() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    private func awaitResult(id: Int) async -> GatewayRPCResultBox {
        if let early = earlyResults.removeValue(forKey: id) {
            return early
        }
        return await withCheckedContinuation { cont in
            if let early = earlyResults.removeValue(forKey: id) {
                cont.resume(returning: early)
            } else {
                pending[id] = cont
            }
        }
    }

    private func failAllPending() {
        let all = pending
        pending = [:]
        earlyResults = [:]
        for cont in all.values {
            cont.resume(returning: GatewayRPCResultBox(dict: nil, refusal: nil))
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

    /// 有界等待回帧：超时返回 nil（降级继续，不卡死连接层）。
    private func awaitWithTimeout(
        _ task: Task<GatewayRPCResultBox, Never>,
        seconds: Double
    ) async -> GatewayRPCResultBox? {
        await withTaskGroup(of: GatewayRPCResultBox?.self) { group in
            group.addTask { await task.value }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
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
