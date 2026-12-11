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
        failAllPending()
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
        if let changed = GatewaySessionsChanged.parse(data) {
            let verdict = gate.admit(changed)
            if verdict != .duplicate {
                onSessionsChanged?(verdict)
            }
            return
        }
        if let root = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any], root["method"] != nil || root["type"] != nil {
            onCanonicalEvent?(root)
        }
        if let event = GatewaySessionEvent.parseLiveFrame(data) {
            book.record(
                sessionID: event.sessionID,
                seq: event.seq,
                epoch: event.epoch
            )
            saveBook()
            return
        }
        // RPC 回帧：按 id 交续体（error 帧交 nil）
        guard let root = try? JSONSerialization.jsonObject(with: data)
            as? [String: Any],
              let id = (root["id"] as? NSNumber)?.intValue
        else { return }
        let result = GatewayRPCResultBox(dict: root["result"] as? [String: Any])
        if let cont = pending.removeValue(forKey: id) {
            cont.resume(returning: result)
        } else {
            earlyResults[id] = result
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

    /// 通用 canonical RPC：回帧 result 字典，超时/断线返回 nil
    /// （调用方按未知态处置：同 submission_id 重发或 receipt 查账，
    /// 不做文本对账）。error 帧同样返回 nil 并记 lastError。
    func rpc(_ verb: CanonicalVerb, params: [String: Any],
             timeout: Double = 15) async -> [String: Any]? {
        guard let socket, isReady else { return nil }
        let id = claimID()
        let resultTask = Task { await awaitResult(id: id) }
        guard let frame = GatewayHandshake.requestFrame(
            id: id, method: verb.rawValue, params: params) else { return nil }
        do { try await socket.send(.data(frame)) } catch { return nil }
        guard let box = await awaitWithTimeout(resultTask, seconds: timeout)
        else { return nil }
        return box.dict
    }

    func submit(sessionID: String, submissionID: String, text: String,
                attachments: [CanonicalAttachment] = []) async -> CanonicalAdmission? {
        guard let r = await rpc(.submit, params: CanonicalWire.params(
            .submit, sessionID: sessionID, submissionID: submissionID,
            text: text, attachments: attachments)) else { return nil }
        return CanonicalAdmission.parse(r)
    }
    func receipt(sessionID: String, admissionID: String) async -> CanonicalAdmission? {
        guard let r = await rpc(.receipt, params: CanonicalWire.params(
            .receipt, sessionID: sessionID, admissionID: admissionID)) else { return nil }
        return CanonicalAdmission.parse(r)
    }
    func resolveUnknown(sessionID: String, admissionID: String,
                        generation: Int?) async -> CanonicalAdmission? {
        guard let r = await rpc(.resolveUnknown, params: CanonicalWire.params(
            .resolveUnknown, sessionID: sessionID, admissionID: admissionID,
            generation: generation)) else { return nil }
        return CanonicalAdmission.parse(r)
    }
    func steer(sessionID: String, text: String, generation: Int?) async -> Bool {
        await rpc(.steer, params: CanonicalWire.params(
            .steer, sessionID: sessionID, text: text, generation: generation)) != nil
    }
    func interrupt(sessionID: String, generation: Int?,
                   holdQueue: Bool = true) async -> Bool {
        await rpc(.interrupt, params: CanonicalWire.params(
            .interrupt, sessionID: sessionID, generation: generation,
            holdQueue: holdQueue)) != nil
    }
    func cancelQueued(sessionID: String, admissionID: String) async -> Bool {
        await rpc(.cancel, params: CanonicalWire.params(
            .cancel, sessionID: sessionID, admissionID: admissionID)) != nil
    }
    func resumeQueue(sessionID: String) async -> Bool {
        await rpc(.resumeQueue, params: CanonicalWire.params(
            .resumeQueue, sessionID: sessionID)) != nil
    }
    /// 结构化附件：图片字节经 image.attach_bytes 上传，文件经
    /// file.attach，submit 只带 attachments[{path,mime}]。
    func attachImageBytes(sessionID: String, base64: String) async -> CanonicalAttachment? {
        var params = CanonicalWire.params(.imageAttachBytes, sessionID: sessionID)
        params["content_base64"] = base64
        guard let r = await rpc(.imageAttachBytes, params: params),
              let path = r["path"] as? String else { return nil }
        return CanonicalAttachment(path: path, mime: r["mime"] as? String)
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
            cont.resume(returning: GatewayRPCResultBox(dict: nil))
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
}
