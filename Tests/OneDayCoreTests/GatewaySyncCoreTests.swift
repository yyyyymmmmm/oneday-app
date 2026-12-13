import XCTest
@testable import OneDayCore

/// 一期第 3/4/6 条纯逻辑钉测：握手帧、水位账、
/// 补帧/gap repair/truncated 三场景、sessions.changed
/// 去重、恢复三段夹逼、staged 宽限、重连梯。
/// 帧形对零期真实例实抓（phase0-ready.md）与
/// 2026-12-11 NAS 直连复验一致。
final class GatewaySyncCoreTests: XCTestCase {
    func testHelloRestoresOnlySupportedRequestsWithTheirSessionAndOuterID() throws {
        let hello = try XCTUnwrap(GatewayHelloResult.parse(result: [
            "capabilities_result": [:], "open_requests": [
                ["id": "srq-1", "method": "approval", "params": [
                    "session_id": "s", "request_id": "tool", "choices": ["deny"],
                ]],
                ["id": "srq-2", "method": "secret", "params": ["session_id": "s"]],
            ],
        ]))
        XCTAssertEqual(hello.openRequestIDs, ["srq-1", "srq-2"])
        XCTAssertEqual(hello.openRequests?.count, 1)
        let supported = try XCTUnwrap(hello.openRequests?.first)
        XCTAssertEqual(supported.sessionID, "s")
        guard case .approval(let approval) = supported.prompts.first else { return XCTFail() }
        XCTAssertEqual(approval.requestID, "tool")
        XCTAssertEqual(approval.serverRequestID, "srq-1")
    }

    private func event(
        _ seq: Int, session: String = "s1", epoch: String = "e1"
    ) -> GatewaySessionEvent {
        GatewaySessionEvent(
            type: "message.delta", sessionID: session,
            seq: seq, epoch: epoch
        )
    }

    // MARK: - 重连梯

    func testReconnectLadderCeilings() {
        XCTAssertEqual(GatewayReconnectLadder.ceiling(attempt: 0), 0.3, accuracy: 0.001)
        XCTAssertEqual(GatewayReconnectLadder.ceiling(attempt: 1), 0.6, accuracy: 0.001)
        XCTAssertEqual(GatewayReconnectLadder.ceiling(attempt: 5), 9.6, accuracy: 0.001)
        XCTAssertEqual(GatewayReconnectLadder.ceiling(attempt: 6), 15, accuracy: 0.001)
        XCTAssertEqual(GatewayReconnectLadder.ceiling(attempt: 99), 15, accuracy: 0.001)
    }

    func testReconnectLadderFullJitter() {
        XCTAssertEqual(
            GatewayReconnectLadder.delay(attempt: 0, random01: 0), 0)
        XCTAssertEqual(
            GatewayReconnectLadder.delay(attempt: 0, random01: 1), 0.3,
            accuracy: 0.001)
        XCTAssertEqual(
            GatewayReconnectLadder.delay(attempt: 3, random01: 0.5), 1.2,
            accuracy: 0.001)
        // 越界随机数钳制
        XCTAssertEqual(
            GatewayReconnectLadder.delay(attempt: 0, random01: 2), 0.3,
            accuracy: 0.001)
    }

    // MARK: - 重连治本（2026-12-12，抄 HQ）

    func testStableOpenResetsLadder() {
        // 开满 5 秒断开阶梯清零（旧 attempt 永不重置）
        XCTAssertEqual(
            GatewayReconnectLadder.nextAttempt(
                attempt: 7, openedSeconds: 5), 0)
        XCTAssertEqual(
            GatewayReconnectLadder.nextAttempt(
                attempt: 7, openedSeconds: 3600), 0)
        // 接上即死继续爬梯
        XCTAssertEqual(
            GatewayReconnectLadder.nextAttempt(
                attempt: 7, openedSeconds: 4.9), 8)
        XCTAssertEqual(
            GatewayReconnectLadder.nextAttempt(
                attempt: 0, openedSeconds: nil), 1)
        XCTAssertEqual(
            GatewayReconnectLadder.stableOpenSeconds, 5)
        XCTAssertEqual(
            GatewayReconnectLadder.minRedialSeconds, 0.2)
    }

    func testTicketTimeoutLadder() {
        XCTAssertEqual(
            GatewayReconnectLadder.ticketTimeoutSeconds(
                afterTimeouts: 0), 8)
        XCTAssertEqual(
            GatewayReconnectLadder.ticketTimeoutSeconds(
                afterTimeouts: 1), 15)
        XCTAssertEqual(
            GatewayReconnectLadder.ticketTimeoutSeconds(
                afterTimeouts: 9), 20)
    }

    func testPathChangeClassification() {
        XCTAssertEqual(
            GatewayPathChange.classify(
                wasSatisfied: nil, nowSatisfied: false,
                oldInterfaces: [], newInterfaces: []),
            .lost, "离线冷启动应等待网络恢复")
        XCTAssertEqual(
            GatewayPathChange.classify(
                wasSatisfied: nil, nowSatisfied: true,
                oldInterfaces: [], newInterfaces: ["wifi"]),
            .none, "首报只播种")
        XCTAssertEqual(
            GatewayPathChange.classify(
                wasSatisfied: true, nowSatisfied: false,
                oldInterfaces: ["wifi"], newInterfaces: []),
            .lost)
        XCTAssertEqual(
            GatewayPathChange.classify(
                wasSatisfied: false, nowSatisfied: true,
                oldInterfaces: [], newInterfaces: ["wifi"]),
            .restored)
        XCTAssertEqual(
            GatewayPathChange.classify(
                wasSatisfied: true, nowSatisfied: true,
                oldInterfaces: ["wifi"],
                newInterfaces: ["cellular"]),
            .replaced, "接口全换立即换拨")
        XCTAssertEqual(
            GatewayPathChange.classify(
                wasSatisfied: true, nowSatisfied: true,
                oldInterfaces: ["wifi"],
                newInterfaces: ["wifi", "other"]),
            .verify, "保留部分接口只验活")
        XCTAssertEqual(
            GatewayPathChange.classify(
                wasSatisfied: true, nowSatisfied: true,
                oldInterfaces: ["wifi"], newInterfaces: ["wifi"]),
            .none)
    }

    // MARK: - 七件之1-3 连接层（2026-12-13）

    func testLivenessDeathNeeds45sSilenceAndThreeMisses() {
        var tracker = GatewayLivenessTracker()
        XCTAssertEqual(GatewayLivenessTracker.silenceDeathSeconds, 45)
        XCTAssertEqual(GatewayLivenessTracker.maxConsecutiveMisses, 3)
        // 单 miss 不判死，哪怕静默已满 45 秒
        XCTAssertFalse(tracker.noteMiss(silenceSeconds: 60))
        XCTAssertEqual(tracker.consecutiveMisses, 1)
        // 连 miss 2 次仍不判死
        XCTAssertFalse(tracker.noteMiss(silenceSeconds: 60))
        // 后续入站帧清零计数
        tracker.noteInboundFrame()
        XCTAssertEqual(tracker.consecutiveMisses, 0)
        XCTAssertFalse(tracker.noteMiss(silenceSeconds: 60))
        XCTAssertFalse(tracker.noteMiss(silenceSeconds: 60))
        // 第 3 连 miss + 静默满 45 秒才判死
        XCTAssertTrue(tracker.noteMiss(silenceSeconds: 45))
        // pong 同样清零
        tracker.notePong()
        XCTAssertEqual(tracker.consecutiveMisses, 0)
        // 静默未满 45 秒，连 miss 3 次也不判死
        XCTAssertFalse(tracker.noteMiss(silenceSeconds: 44.9))
        XCTAssertFalse(tracker.noteMiss(silenceSeconds: 44.9))
        XCTAssertFalse(tracker.noteMiss(silenceSeconds: 44.9))
        XCTAssertFalse(tracker.isDead(silenceSeconds: 44.9))
        XCTAssertTrue(tracker.isDead(silenceSeconds: 45))
        // ping 节奏：流式静默 5 秒、空闲静默 15 秒
        XCTAssertFalse(GatewayLivenessTracker.shouldPing(
            silenceSeconds: 4.9, streaming: true))
        XCTAssertTrue(GatewayLivenessTracker.shouldPing(
            silenceSeconds: 5, streaming: true))
        XCTAssertFalse(GatewayLivenessTracker.shouldPing(
            silenceSeconds: 14.9, streaming: false))
        XCTAssertTrue(GatewayLivenessTracker.shouldPing(
            silenceSeconds: 15, streaming: false))
        XCTAssertEqual(GatewayLivenessTracker.pongTimeoutSeconds, 7)
    }

    func testPathRedialGateCoalescesWithin15Seconds() {
        var gate = GatewayPathRedialGate()
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(gate.nextAdmissibleAt)
        // 首个触发立即放行
        XCTAssertTrue(gate.admit(now: t0))
        XCTAssertEqual(
            gate.nextAdmissibleAt,
            t0.addingTimeInterval(15))
        // 窗内多次只合并、不重复放行
        XCTAssertFalse(gate.admit(now: t0.addingTimeInterval(1)))
        XCTAssertFalse(gate.admit(now: t0.addingTimeInterval(14.9)))
        // 窗末尾触发放行并重新记账
        XCTAssertTrue(gate.admit(now: t0.addingTimeInterval(15)))
        XCTAssertFalse(gate.admit(now: t0.addingTimeInterval(29.9)))
        XCTAssertTrue(gate.admit(now: t0.addingTimeInterval(30)))
        // reset 后立即可触发（stop/切号）
        gate.reset()
        XCTAssertNil(gate.nextAdmissibleAt)
        XCTAssertTrue(gate.admit(now: t0.addingTimeInterval(31)))
        XCTAssertEqual(GatewayPathRedialGate.windowSeconds, 15)
    }

    func testHelloPolicyRetriesBoundedWithoutKillingSocket() {
        XCTAssertEqual(GatewayHelloPolicy.resultTimeoutSeconds, 10)
        XCTAssertEqual(GatewayHelloPolicy.maxAttempts, 3)
        // 首发与第一次重试失败后还重试，第三次耗尽降级
        XCTAssertTrue(GatewayHelloPolicy.shouldRetry(afterAttempt: 1))
        XCTAssertTrue(GatewayHelloPolicy.shouldRetry(afterAttempt: 2))
        XCTAssertFalse(GatewayHelloPolicy.shouldRetry(afterAttempt: 3))
        XCTAssertFalse(GatewayHelloPolicy.shouldRetry(afterAttempt: 0))
        XCTAssertEqual(
            GatewayHelloPolicy.retryDelaySeconds(afterAttempt: 1), 2)
        XCTAssertEqual(
            GatewayHelloPolicy.retryDelaySeconds(afterAttempt: 2), 5)
    }

    func testHelloCursorBudgetRecentEight() {
        var book = GatewayWatermarkBook()
        for i in 0..<20 {
            book.record(sessionID: "s\(i)", seq: i, epoch: "e")
        }
        XCTAssertEqual(book.helloWatermarks.count, 8)
        XCTAssertNil(book.helloWatermarks["s0"])
        XCTAssertEqual(book.helloWatermarks["s19"], 19)
        XCTAssertEqual(book.marks.count, 20, "账本本体不截断")
    }

    // MARK: - 水位账

    func testWatermarkBookMonotonicAndEviction() {
        var book = GatewayWatermarkBook()
        book.record(sessionID: "s1", seq: 5, epoch: "e1")
        book.record(sessionID: "s1", seq: 3, epoch: "e1")
        XCTAssertEqual(book.marks["s1"]?.seq, 5, "同纪元只进不退")
        book.record(sessionID: "s1", seq: 1, epoch: "e2")
        XCTAssertEqual(book.marks["s1"]?.seq, 1, "新纪元重置")
        XCTAssertEqual(book.helloWatermarks["s1"], 1)
        XCTAssertEqual(book.helloEpochs["s1"], "e2")
        for i in 0..<300 {
            book.record(sessionID: "x\(i)", seq: i, epoch: "e")
        }
        XCTAssertEqual(book.marks.count, GatewayWatermarkBook.maxSessions)
        XCTAssertNil(book.marks["x0"], "最久未更新先淘汰")
    }

    // MARK: - 帧解析

    func testReadyFrameParse() throws {
        let json = """
        {"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready",
        "payload":{"session_authority":true,"resumed_handshake":true,
        "change_events":true,"heartbeat":true,"replay_epoch":"abc",
        "skin":{},"skin_etag":"x"}}}
        """
        let ready = try XCTUnwrap(
            GatewayReadyFrame.parse(Data(json.utf8)))
        XCTAssertTrue(ready.sessionAuthority)
        XCTAssertTrue(ready.resumedHandshake)
        XCTAssertEqual(ready.replayEpoch, "abc")
        XCTAssertNil(GatewayReadyFrame.parse(Data("{}".utf8)))
    }

    func testHelloResultParse() throws {
        let result: [String: Any] = [
            "capabilities_result": [
                "server_requests": ["approval", "clarify"],
                "canonical_clarify_batch": true,
                "device_bridge": true,
                "client_activity": true,
            ],
            "per_session_replay": [[
                "session_id": "s1",
                "events": [[
                    "type": "message.delta", "session_id": "s1",
                    "seq": 7, "replay_epoch": "e1", "payload": [:],
                ]],
                "latest_seq": 7, "replay_epoch": "e1",
                "truncated": false, "snapshot_required": false,
                "error": NSNull(),
            ]],
            "open_requests": [["id": "r1", "method": "clarify",
                               "params": [:]]],
        ]
        let hello = try XCTUnwrap(GatewayHelloResult.parse(result: result))
        XCTAssertEqual(hello.serverRequests.count, 2)
        XCTAssertTrue(hello.canonicalClarifyBatch)
        XCTAssertEqual(hello.windows.first?.events.first?.seq, 7)
        XCTAssertEqual(hello.openRequestIDs, ["r1"])
    }

    func testHandshakeFrames() throws {
        var book = GatewayWatermarkBook()
        book.record(sessionID: "s1", seq: 5, epoch: "e1")
        let caps = GatewayHandshake.capabilitiesParams(appVersion: "1.0.8")
        XCTAssertEqual(caps["server_requests"] as? Bool, true)
        let hello = GatewayHandshake.helloParams(
            appVersion: "1.0.8", book: book, replayEpoch: "r1")
        XCTAssertEqual(
            (hello["watermarks"] as? [String: Int])?["s1"], 5)
        XCTAssertEqual(
            (hello["session_epochs"] as? [String: String])?["s1"], "e1")
        XCTAssertNotNil(hello["capabilities"])
        let frame = try XCTUnwrap(GatewayHandshake.requestFrame(
            id: 2, method: "client.hello", params: hello))
        // 出帧必须是文本：官方 gateway 只收文本帧，
        // 二进制帧让服务端 receive_text 崩
        // KeyError:'text' 静默关连接（2026-12-12
        // 真机故障）。requestFrame 返回 String，
        // 调用方只能 send(.string(frame))。
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(frame.utf8)) as? [String: Any])
        XCTAssertEqual(obj["method"] as? String, "client.hello")
        XCTAssertEqual(obj["jsonrpc"] as? String, "2.0")
    }

    // MARK: - 补帧三场景

    func testReplayApplied() {
        let window = GatewayReplayWindow(
            sessionID: "s1",
            events: [event(7), event(6), event(6), event(5)],
            latestSeq: 7, epoch: "e1")
        let decision = GatewayReplayEvaluator.evaluate(
            window: window,
            watermark: GatewayWatermark(seq: 5, epoch: "e1"))
        XCTAssertEqual(
            decision,
            .applied(events: [event(6), event(7)], newWatermark: 7))
    }

    func testReplayGapRepair() {
        // 首帧跳号
        let window = GatewayReplayWindow(
            sessionID: "s1", events: [event(9), event(10)],
            latestSeq: 10, epoch: "e1")
        XCTAssertEqual(
            GatewayReplayEvaluator.evaluate(
                window: window,
                watermark: GatewayWatermark(seq: 5, epoch: "e1")),
            .gapRepair(fromSeq: 5, firstSeenSeq: 9))
        // 窗内跳号
        let inner = GatewayReplayWindow(
            sessionID: "s1", events: [event(6), event(8)],
            latestSeq: 8, epoch: "e1")
        XCTAssertEqual(
            GatewayReplayEvaluator.evaluate(
                window: inner,
                watermark: GatewayWatermark(seq: 5, epoch: "e1")),
            .gapRepair(fromSeq: 5, firstSeenSeq: 8))
    }

    func testReplayTruncatedSnapshot() {
        let window = GatewayReplayWindow(
            sessionID: "s1", events: [], latestSeq: 42,
            epoch: "e1", truncated: true, snapshotRequired: true)
        XCTAssertEqual(
            GatewayReplayEvaluator.evaluate(
                window: window,
                watermark: GatewayWatermark(seq: 5, epoch: "e1")),
            .snapshotRequired(resetWatermark: 42, epoch: "e1"))
        // epoch 变更同转快照
        let epochWindow = GatewayReplayWindow(
            sessionID: "s1", events: [event(6, epoch: "e2")],
            latestSeq: 6, epoch: "e2")
        XCTAssertEqual(
            GatewayReplayEvaluator.evaluate(
                window: epochWindow,
                watermark: GatewayWatermark(seq: 5, epoch: "e1")),
            .snapshotRequired(resetWatermark: 6, epoch: "e2"))
    }

    func testReplayRestartsLowSequenceAfterEpochChange() {
        let window = GatewayReplayWindow(sessionID: "s1", events: [], latestSeq: 2, epoch: "new")
        XCTAssertEqual(GatewayReplayEvaluator.evaluate(
            window: window, watermark: GatewayWatermark(seq: 199, epoch: "old")),
            .snapshotRequired(resetWatermark: 2, epoch: "new"))
        XCTAssertEqual(GatewayReplayEvaluator.evaluate(
            window: GatewayReplayWindow(sessionID: "s1", events: [], latestSeq: 2,
                                        epoch: "old", truncated: true, snapshotRequired: true),
            watermark: GatewayWatermark(seq: 199, epoch: "old")),
            .snapshotRequired(resetWatermark: 199, epoch: "old"))
    }

    func testReplayErrors() {
        let gone = GatewayReplayWindow(
            sessionID: "s1", error: "not_found")
        XCTAssertEqual(
            GatewayReplayEvaluator.evaluate(window: gone, watermark: nil),
            .dropCursor)
        let denied = GatewayReplayWindow(
            sessionID: "s1", error: "permission_denied")
        XCTAssertEqual(
            GatewayReplayEvaluator.evaluate(window: denied, watermark: nil),
            .keepCursor(reason: "permission_denied"))
    }

    // MARK: - sessions.changed

    func testSessionsChangedGateDedup() throws {
        let json = """
        {"jsonrpc":"2.0","method":"event","params":
        {"type":"sessions.changed","payload":{"broadcast_id":"b1",
        "changes":[{"profile":"default","seq":24,
        "session_ids":["s1"],"deleted_ids":[],"full_refresh":false}]}}}
        """
        let frame = try XCTUnwrap(
            GatewaySessionsChanged.parse(Data(json.utf8)))
        var gate = GatewaySessionsChangedGate()
        XCTAssertEqual(
            gate.admit(frame),
            .sync(sessionIDs: ["s1"], deletedIDs: [], fullRefresh: false))
        XCTAssertEqual(gate.admit(frame), .duplicate, "同 broadcast 去重")
        // seq 不前进的旧帧也去重
        var stale = frame
        stale.broadcastID = "b2"
        XCTAssertEqual(gate.admit(stale), .duplicate)
    }

    func testSessionsChangedLegacyEmptyIsFullRefresh() throws {
        let json = """
        {"jsonrpc":"2.0","method":"event","params":
        {"type":"sessions.changed","payload":{}}}
        """
        let frame = try XCTUnwrap(
            GatewaySessionsChanged.parse(Data(json.utf8)))
        XCTAssertTrue(frame.fullRefresh)
        var gate = GatewaySessionsChangedGate()
        XCTAssertEqual(
            gate.admit(frame),
            .sync(sessionIDs: [], deletedIDs: [], fullRefresh: true))
    }

    func testDecodedSessionsChangedMatchesDataParserAndIsNotALiveFrame() throws {
        let data = Data("""
        {"method":"event","params":{"type":"sessions.changed","payload":{
          "broadcast_id":"b2","changes":[{"profile":"default","seq":25,
          "session_ids":["s1","s2"],"deleted_ids":["s3"]}]}}}
        """.utf8)
        let root = try XCTUnwrap(gatewayJSONObject(data))
        let change = try XCTUnwrap(GatewaySessionsChanged.parse(root: root))
        XCTAssertEqual(change, GatewaySessionsChanged.parse(data))
        XCTAssertEqual(change.broadcastID, "b2")
        XCTAssertEqual(change.changes.first?.sessionIDs, ["s1", "s2"])
        XCTAssertEqual(change.changes.first?.deletedIDs, ["s3"])
        XCTAssertNil(GatewaySessionEvent.parseLiveFrame(root: root, data: data))
    }

    func testLiveFrameParse() throws {
        let json = """
        {"jsonrpc":"2.0","method":"event","params":
        {"type":"message.delta","session_id":"s1","seq":9,
        "replay_epoch":"e1","payload":{}}}
        """
        let event = try XCTUnwrap(
            GatewaySessionEvent.parseLiveFrame(Data(json.utf8)))
        XCTAssertEqual(event.seq, 9)
        XCTAssertEqual(event.sessionID, "s1")
    }

    func testDecodedLiveFrameKeepsOriginalBytesAndReadsEnvelopeOnlyFromRoot() throws {
        let data = Data("""
        {"jsonrpc":"2.0", "method": "event", "params": {
          "type":"message.delta", "session_id":"s1", "seq":9, "replay_epoch":"e1",
          "admission_id":"a1", "payload":{"text":"你好 🌏"}
        }}
        """.utf8)
        var root = try XCTUnwrap(gatewayJSONObject(data))
        let event = try XCTUnwrap(GatewaySessionEvent.parseLiveFrame(root: root, data: data))
        XCTAssertEqual(event, GatewaySessionEvent.parseLiveFrame(data))
        XCTAssertEqual(event.frameData, data)
        XCTAssertEqual(event.epoch, "e1")
        XCTAssertNil(GatewaySessionsChanged.parse(root: root))

        // 即使原始字节有效，也不能为无效信封再次解码或绕过校验。
        root["method"] = "request"
        XCTAssertNil(GatewaySessionEvent.parseLiveFrame(root: root, data: data))
    }

    func testInvalidInputsDoNotProduceFrames() {
        let invalid = Data("{".utf8)
        XCTAssertNil(GatewaySessionEvent.parseLiveFrame(invalid))
        XCTAssertNil(GatewaySessionsChanged.parse(invalid))
        XCTAssertNil(GatewaySessionsChanged.parse(root: [
            "method": "request", "params": ["type": "sessions.changed"]
        ]))
        XCTAssertNil(GatewaySessionEvent.parseLiveFrame(root: [
            "method": "event", "params": ["type": "message.delta", "session_id": "", "seq": 1]
        ], data: invalid))
    }

    // MARK: - 恢复三段夹逼

    func testRecoveryPlanClamp() {
        var plan = GatewayRecoveryPlan()
        XCTAssertEqual(plan.stage, .replaySince)
        plan.replayFinished(.gapRepair(fromSeq: 5, firstSeenSeq: 9))
        XCTAssertEqual(plan.stage, .activateSnapshot)
        plan.snapshotFinished(ok: true)
        XCTAssertEqual(plan.stage, .tailSince)
        plan.tailFinished(.applied(events: [], newWatermark: 10))
        XCTAssertEqual(plan.stage, .done)
    }

    func testRecoveryPlanBoundedRetry() {
        var plan = GatewayRecoveryPlan()
        for _ in 0..<GatewayRecoveryPlan.maxAttempts {
            plan.replayFinished(.applied(events: [], newWatermark: 1))
            plan.tailFinished(.gapRepair(fromSeq: 1, firstSeenSeq: 3))
        }
        XCTAssertEqual(plan.stage, .failed(reason: "gap-unclosed"))
    }

    // MARK: - 后台

    func testForegroundGateRequiresRealBackgroundAndConsumesBothSignalsOnce() {
        var gate = GatewayBackgroundPolicy.ReturnGate()
        XCTAssertFalse(gate.takeReturn())
        XCTAssertFalse(gate.takeReturn())
        for _ in 0..<3 {
            gate.enterBackground()
            gate.enterBackground()
            XCTAssertTrue(gate.takeReturn())
            XCTAssertFalse(gate.takeReturn())
        }
        XCTAssertEqual(GatewayBackgroundPolicy.retryBannerDelay, 4)
    }

    func testInboundFrameProvesLivenessEvenWhenPongTimedOut() {
        let start = Date(timeIntervalSince1970: 7)
        XCTAssertTrue(GatewayBackgroundPolicy.connectionIsAlive(pong: true, before: start, after: start))
        XCTAssertTrue(GatewayBackgroundPolicy.connectionIsAlive(pong: false, before: start, after: start.addingTimeInterval(1)))
        XCTAssertFalse(GatewayBackgroundPolicy.connectionIsAlive(pong: false, before: start, after: start))
        XCTAssertFalse(GatewayBackgroundPolicy.connectionIsAlive(pong: false, before: nil, after: nil))
    }

    func testBackgroundPolicy() {
        XCTAssertEqual(
            GatewayBackgroundPolicy.onEnterBackground(),
            .flushAndHoldConnection)
        XCTAssertEqual(
            GatewayBackgroundPolicy.onGraceExpired(stillBackground: true),
            .disconnect)
        XCTAssertNil(
            GatewayBackgroundPolicy.onGraceExpired(stillBackground: false))
        XCTAssertEqual(
            GatewayBackgroundPolicy.onEnterForeground(),
            .reconnectAndReread)
        XCTAssertEqual(GatewayBackgroundPolicy.graceSeconds, 25)
    }

    /// 先生核验①：补帧条目须带正文与任务 ID，
    /// 重组帧经直播解析器可得完整回复。
    func testReplayEventCarriesPayloadAndAdmission() throws {
        let raw: [String: Any] = [
            "type": "message.complete", "session_id": "s1",
            "seq": 7, "replay_epoch": "e1",
            "admission_id": "adm-1",
            "payload": ["text": "补回的正文", "status": "complete"],
        ]
        let event = try XCTUnwrap(GatewaySessionEvent.parse(raw))
        let frame = try XCTUnwrap(event.frameData)
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: frame)
                as? [String: Any])
        let live = try XCTUnwrap(CanonicalEventParser.parse(root))
        XCTAssertEqual(live.completeText, "补回的正文")
        XCTAssertEqual(live.admissionID, "adm-1")
        XCTAssertEqual(live.seq, 7)
    }

    // MARK: - 可观测性：hello 实例 ID＋关闭/重连记录

    /// hello 帧带每次连接唯一实例 ID：参数与帧内
    /// connection_instance_id 逐字一致；两次铸 ID 不重。
    func testHelloCarriesConnectionInstanceID() throws {
        let first = GatewayHandshake.newConnectionInstanceID()
        let second = GatewayHandshake.newConnectionInstanceID()
        XCTAssertFalse(first.isEmpty)
        XCTAssertNotEqual(first, second)
        let hello = GatewayHandshake.helloParams(
            appVersion: "1.0.8", book: GatewayWatermarkBook(),
            replayEpoch: "r1", connectionInstanceID: first)
        XCTAssertEqual(
            hello["connection_instance_id"] as? String, first)
        let frame = try XCTUnwrap(GatewayHandshake.requestFrame(
            id: 3, method: "client.hello", params: hello))
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(frame.utf8)) as? [String: Any])
        let params = try XCTUnwrap(obj["params"] as? [String: Any])
        XCTAssertEqual(
            params["connection_instance_id"] as? String, first)
        // 未传 ID 时不许塞空串污染帧。
        let bare = GatewayHandshake.helloParams(
            appVersion: "1.0.8", book: GatewayWatermarkBook(),
            replayEpoch: "")
        XCTAssertNil(bare["connection_instance_id"])
    }

    /// 关闭记录：closeCode＋触发点＋实例 ID 三件齐，
    /// 日志单行逐字可查。
    func testCloseRecordLogLine() {
        let record = GatewayConnectionRecord(
            kind: .close, instanceID: "inst-1", closeCode: 4001,
            trigger: .peerOrTransportClose,
            at: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(
            record.logLine,
            "gateway.close instance=inst-1 code=4001 "
                + "trigger=peerOrTransportClose")
        let local = GatewayConnectionRecord(
            kind: .close, instanceID: "inst-2", closeCode: nil,
            trigger: .heartbeatIdleDead)
        XCTAssertEqual(
            local.logLine,
            "gateway.close instance=inst-2 code=none "
                + "trigger=heartbeatIdleDead")
        let reconnect = GatewayConnectionRecord(
            kind: .reconnect, instanceID: "inst-2", closeCode: nil,
            trigger: .pathRestored)
        XCTAssertEqual(
            reconnect.logLine,
            "gateway.reconnect instance=inst-2 code=none "
                + "trigger=pathRestored")
    }

    /// 记录簿：同实例关闭只记首笔根因，后到 closeCode
    /// 回填不覆盖触发点；重连不去重；上限 20 条。
    func testConnectionRecordBookDedupesClosePerInstance() {
        var book = GatewayConnectionRecordBook()
        XCTAssertTrue(book.append(GatewayConnectionRecord(
            kind: .close, instanceID: "a", closeCode: nil,
            trigger: .heartbeatStreamingDead)))
        // 泵退出后到：带 code=1001，只回填不覆盖根因。
        XCTAssertTrue(book.append(GatewayConnectionRecord(
            kind: .close, instanceID: "a", closeCode: 1001,
            trigger: .peerOrTransportClose)))
        XCTAssertEqual(book.records.count, 1)
        XCTAssertEqual(book.lastClose?.closeCode, 1001)
        XCTAssertEqual(book.lastClose?.trigger, .heartbeatStreamingDead)
        // 收尾补刀（connectEnded）同实例不再记。
        XCTAssertFalse(book.append(GatewayConnectionRecord(
            kind: .close, instanceID: "a", closeCode: 1001,
            trigger: .connectEnded)))
        XCTAssertEqual(book.records.count, 1)
        // 另一实例关闭照记；重连记录不去重。
        XCTAssertTrue(book.append(GatewayConnectionRecord(
            kind: .close, instanceID: "b", closeCode: 1000,
            trigger: .explicitStop)))
        XCTAssertTrue(book.append(GatewayConnectionRecord(
            kind: .reconnect, instanceID: "b", closeCode: nil,
            trigger: .enterForeground)))
        XCTAssertTrue(book.append(GatewayConnectionRecord(
            kind: .reconnect, instanceID: "b", closeCode: nil,
            trigger: .enterForeground)))
        XCTAssertEqual(book.records.count, 4)
        // 上限：灌满后只留最近 cap 条。
        for i in 0..<30 {
            book.append(GatewayConnectionRecord(
                kind: .reconnect, instanceID: "x\(i)",
                closeCode: nil, trigger: .runLoopBackoff))
        }
        XCTAssertEqual(
            book.records.count, GatewayConnectionRecordBook.cap)
        XCTAssertEqual(book.records.last?.instanceID, "x29")
    }
}

final class GatewaySeqGateTests: XCTestCase {
    func testDuplicateFrameNotDelivered() {
        var gate = GatewaySeqGate()
        XCTAssertEqual(gate.live(sessionID: "s", seq: 5, data: Data()), .deliver)
        XCTAssertEqual(gate.live(sessionID: "s", seq: 5, data: Data()), .duplicate)
        XCTAssertEqual(gate.live(sessionID: "s", seq: 4, data: Data()), .duplicate)
        XCTAssertEqual(gate.live(sessionID: "s", seq: 6, data: Data()), .deliver)
    }

    func testGapParksAndReleaseDedupsInOrder() {
        var gate = GatewaySeqGate()
        XCTAssertEqual(gate.live(sessionID: "s", seq: 1, data: Data([1])), .deliver)
        XCTAssertEqual(gate.live(sessionID: "s", seq: 4, data: Data([4])), .gapParked)
        XCTAssertEqual(gate.live(sessionID: "s", seq: 3, data: Data([3])), .parked)
        XCTAssertTrue(gate.acceptReplayed(sessionID: "s", seq: 2))
        let released = gate.release("s")
        XCTAssertEqual(released.map(\.seq), [3, 4])
        XCTAssertEqual(gate.cursor(sessionID: "s"), 4)
        XCTAssertEqual(gate.live(sessionID: "s", seq: 4, data: Data()), .duplicate)
    }

    func testParkDuringReplayAndSocketClosedDropsParked() {
        var gate = GatewaySeqGate()
        gate.seed(sessionID: "s", seq: 10)
        gate.park("s")
        XCTAssertEqual(gate.live(sessionID: "s", seq: 11, data: Data()), .parked)
        gate.socketClosed()
        XCTAssertEqual(gate.release("s").count, 0)
        XCTAssertEqual(gate.cursor(sessionID: "s"), 10)
        XCTAssertEqual(gate.live(sessionID: "s", seq: 11, data: Data()), .deliver)
    }

    func testBroadcastMulticastFilter() async {
        let broadcast = GatewayBroadcast<Int>()
        let all = broadcast.subscribe()
        let even = broadcast.subscribe { $0 % 2 == 0 }
        broadcast.yield(1)
        broadcast.yield(2)
        var allIt = all.makeAsyncIterator()
        var evenIt = even.makeAsyncIterator()
        let a1 = await allIt.next()
        let a2 = await allIt.next()
        let e1 = await evenIt.next()
        XCTAssertEqual([a1, a2], [1, 2])
        XCTAssertEqual(e1, 2)
    }
}
