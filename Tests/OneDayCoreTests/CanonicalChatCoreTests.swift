import XCTest
@testable import OneDayCore

final class CanonicalChatCoreTests: XCTestCase {
    func testSubmitWireHasNoBusyModeAndCarriesSubmissionID() {
        let p = CanonicalWire.params(.submit, sessionID: "s1",
            submissionID: "cm-1", text: "hi",
            attachments: [CanonicalAttachment(path: "/tmp/a.png", mime: "image/png")])
        XCTAssertEqual(p["submission_id"] as? String, "cm-1")
        XCTAssertNil(p["busy_mode"])
        XCTAssertEqual((p["attachments"] as? [[String: Any]])?.first?["path"] as? String, "/tmp/a.png")
        XCTAssertEqual(CanonicalWire.defaultBusyMode, .steer)
        XCTAssertEqual(CanonicalWire.verb(forBusy: .queue), .submit)
        XCTAssertEqual(CanonicalWire.verb(forBusy: .steer), .steer)
        XCTAssertEqual(CanonicalWire.verb(forBusy: .interrupt), .interrupt)
    }
    func testAdmissionThreeWayPresentation() {
        let bound = CanonicalAdmission.parse(["admission_id": "a1", "status": "started",
                                              "user_row_id": "42", "execution_generation": 3])!
        XCTAssertEqual(bound.presentation, .bound(userRowID: "42"))
        XCTAssertEqual(bound.generation, 3)
        let unknown = CanonicalAdmission.parse(["status": "unknown"])!
        XCTAssertEqual(unknown.presentation, .unknownUnconfirmed)
        let queued = CanonicalAdmission.parse(["status": "queued", "queue_held": true])!
        XCTAssertEqual(queued.presentation, .acceptedUnbound)
        XCTAssertTrue(queued.queueHeld)
    }
    func testFailureMappingProvenVsUnknown() {
        XCTAssertTrue(CanonicalFailure.provesNotAccepted(code: "queue_full"))
        XCTAssertTrue(CanonicalFailure.provesNotAccepted(code: "stale_generation"))
        XCTAssertFalse(CanonicalFailure.provesNotAccepted(code: nil))
        XCTAssertFalse(CanonicalFailure.provesNotAccepted(code: "weird"))
        XCTAssertEqual(CanonicalFailure.kind(code: "admission_conflict"), .sendConflict)
        XCTAssertEqual(CanonicalFailure.kind(code: nil), .unknown)
        XCTAssertEqual(
            CanonicalFailure.kind(code: "session_read_only"),
            .sessionReadOnly)
        XCTAssertTrue(
            CanonicalFailure.provesNotAccepted(
                code: "session_read_only"))
    }
    func testStopEpochParkExtendOnly() {
        var c = CanonicalStopController()
        let before = c.epoch
        c.beginStop(shown: "hello")
        XCTAssertTrue(c.isLateFrame(epoch: before))
        XCTAssertTrue(c.queueParked)
        XCTAssertEqual(c.extendPartial("hel"), "hello")       // never shrink
        XCTAssertEqual(c.extendPartial("hello world"), "hello world")
        XCTAssertFalse(c.admits(epoch: c.epoch))               // parked
        c.resume()
        XCTAssertTrue(c.admits(epoch: c.epoch))
    }
    func testQueueCardOps() {
        let q = [CanonicalQueueEntry(id: "1", text: "a"),
                 CanonicalQueueEntry(id: "2", text: "b")]
        XCTAssertEqual(CanonicalQueue.sendNow(q, id: "2").map(\.id), ["2", "1"])
        XCTAssertEqual(CanonicalQueue.withdraw(q, id: "1").map(\.id), ["2"])
        XCTAssertEqual(CanonicalQueue.edit(q, id: "1", text: "z").first?.text, "z")
    }
    func testRowBuilderLiveEqualsHistory() {
        var r = SegmentReducer()
        r.apply(.messageStart(turnID: "t1"), now: 0)
        r.apply(.messageDelta("first"), now: 1)
        r.apply(.toolStart(id: "x", name: "search", title: nil, summary: nil, silent: false), now: 2)
        r.apply(.toolComplete(id: "x", failed: false, summary: nil), now: 3)
        r.apply(.messageDelta("second"), now: 4)
        r.apply(.sessionInfo(running: false), now: 5)
        let live = CanonicalRowBuilder.rows(live: r)
        let history = CanonicalRowBuilder.rows(history: [
            SegmentHistoryRow(id: "h1", kind: .text, text: "first", at: 1),
            SegmentHistoryRow(id: "h2", kind: .tool, toolID: "x", toolName: "search", at: 2),
            SegmentHistoryRow(id: "h3", kind: .text, text: "second", at: 3),
        ], turnID: "t1")
        XCTAssertEqual(live.count, history.count)
        XCTAssertEqual(live.count, 3)
    }
    func testStreamPolicy() {
        XCTAssertEqual(CanonicalStreamPolicy.applyIntervalMs(pendingChars: 10), 50)
        XCTAssertEqual(CanonicalStreamPolicy.applyIntervalMs(pendingChars: 1000), 90)
        XCTAssertEqual(CanonicalStreamPolicy.applyIntervalMs(pendingChars: 9000), 150)
        XCTAssertFalse(CanonicalStreamPolicy.shouldApplyLayout(dragging: true, decelerating: false, msSinceLayout: 999))
        XCTAssertTrue(CanonicalStreamPolicy.shouldApplyLayout(dragging: false, decelerating: false, msSinceLayout: 50))
        let w = CanonicalStreamPolicy.window(Array(0..<500))
        XCTAssertEqual(w.tail.count, 160); XCTAssertEqual(w.hiddenOlder, 340)
        XCTAssertEqual(CanonicalStreamPolicy.changedIDs(old: ["a": "1", "b": "2"], new: ["a": "1", "b": "3"]),
                       ["b"])
        XCTAssertFalse(CanonicalStreamPolicy.shouldFollow(distanceFromBottom: 0, userScrolledUp: true))
    }

    func testSubmitWireExplicitAttachmentsAPITextAndModel() {
        let empty = CanonicalWire.params(
            .submit, sessionID: "s", submissionID: "cm",
            text: "hi", attachments: [], queued: true,
            apiText: "ctx\n\nhi", model: "m", provider: "p")
        // NAS v1.0.0 rejects explicit [] with 4001; omit the key.
        XCTAssertNil(empty["attachments"])
        XCTAssertEqual(empty["queued"] as? Bool, true)
        XCTAssertEqual(empty["api_text"] as? String, "ctx\n\nhi")
        let override = empty["model_override"] as? [String: Any]
        XCTAssertEqual(override?["model"] as? String, "m")
        XCTAssertEqual(override?["provider"] as? String, "p")
        let withFile = CanonicalWire.params(
            .submit, sessionID: "s", submissionID: "cm2",
            text: "hi",
            attachments: [CanonicalAttachment(path: "/tmp/a.bin")])
        let attachment = (withFile["attachments"] as? [[String: Any]])?.first
        XCTAssertEqual(
            attachment?["mime"] as? String,
            "application/octet-stream")
    }

    func testCanonicalEventParserFrames() {
        func parse(
            _ type: String, _ payload: [String: Any]
        ) -> CanonicalLiveEvent? {
            CanonicalEventParser.parse([
                "method": "event",
                "params": [
                    "type": type, "session_id": "s", "seq": 7,
                    "admission_id": "a1",
                    "execution_generation": 2,
                    "payload": payload,
                ],
            ])
        }
        let delta = parse("message.delta", ["text": "hi"])
        XCTAssertEqual(delta?.admissionID, "a1")
        XCTAssertEqual(delta?.generation, 2)
        XCTAssertEqual(delta?.segment, .messageDelta("hi"))
        XCTAssertEqual(
            parse("message.delta", ["text": NSNull()])?
                .envelope?.event,
            .interimBoundary)
        XCTAssertEqual(
            parse("message.interim", [
                "text": "draft", "already_streamed": true,
            ])?.envelope?.event,
            .interimBoundary)
        let complete = parse("message.complete", [
            "text": "done", "status": "complete",
            "persisted_turn": ["user_row_id": 42],
        ])
        XCTAssertEqual(complete?.userRowID, "42")
        XCTAssertTrue(complete?.isTerminal == true)
        XCTAssertEqual(
            parse("tool.start", [
                "tool_id": "t", "name": "terminal",
                "preview": "ls",
            ])?.envelope?.event,
            .toolStarted(id: "t", name: "terminal", preview: "ls"))
        XCTAssertEqual(
            parse("tool.complete", [
                "tool_id": "t", "name": "terminal",
                "summary": "boom", "error": true,
            ])?.envelope?.event,
            .toolCompleted(
                id: "t", name: "terminal", preview: "boom",
                failed: true))
        let idle = parse("session.info", ["running": false])
        XCTAssertEqual(idle?.running, false)
        XCTAssertTrue(idle?.isTerminal == true)
        XCTAssertEqual(
            parse("error", ["message": "bad"])?.envelope?.event,
            .terminal(kind: .failed, output: "bad"))
    }

    func testServerRequestAndRefusalParsing() {
        let approval = CanonicalEventParser.parseServerRequest([
            "method": "approval",
            "params": [
                "session_id": "s", "request_id": "r1",
                "command": "ls",
            ],
        ])
        XCTAssertEqual(approval?.method, "approval")
        XCTAssertEqual(approval?.sessionID, "s")
        let clarify = CanonicalEventParser.parseServerRequest([
            "method": "clarify",
            "params": [
                "session_id": "s",
                "questions": [["qid": "q1", "question": "?"]],
            ],
        ])
        XCTAssertEqual(clarify?.method, "clarify")
        let refusal = CanonicalRPCRefusal.parse([
            "code": -32000, "message": "busy",
            "data": ["code": "session_busy"],
        ])
        XCTAssertEqual(refusal.code, "session_busy")
        XCTAssertTrue(refusal.provesNotAccepted)
        XCTAssertFalse(CanonicalRPCRefusal(
            code: "weird", message: "x").provesNotAccepted)
    }

    func testReceiptTerminalResultAndCancelledOutcome() {
        let done = CanonicalAdmission.parse([
            "admission_id": "a1", "status": "terminal",
            "outcome": "completed", "sequence": 9,
            "result": ["final_response": "answer"],
        ])!
        XCTAssertEqual(done.sequence, 9)
        XCTAssertEqual(done.resultText, "answer")
        XCTAssertEqual(
            done.terminalHint(stopRequested: false)?.status,
            .completed)
        XCTAssertEqual(
            done.terminalHint(stopRequested: false)?.output,
            "answer")
        let failed = CanonicalAdmission.parse([
            "admission_id": "a2", "status": "terminal",
            "outcome": "failed",
            "result": ["error": "boom", "failed": true],
        ])!
        XCTAssertTrue(failed.resultFailed)
        XCTAssertEqual(
            failed.terminalHint(stopRequested: false)?.error,
            "boom")
        let cancelled = CanonicalAdmission.parse([
            "admission_id": "a3", "status": "terminal",
            "outcome": "cancelled",
        ])!
        XCTAssertEqual(cancelled.status, .cancelled)
        XCTAssertEqual(
            cancelled.terminalHint(stopRequested: true)?.status,
            .cancelled)
    }

    /// 无 seq 帧回放钉：无 seq 内容帧不回放（重订
    /// 阅重复 fold），带 seq 帧可回放靠游标去重
    func testReplayPolicySkipsSeqlessFrames() {
        func frame(seq: Int?) -> CanonicalLiveEvent {
            var params: [String: Any] = [
                "type": "message.delta", "session_id": "s",
                "admission_id": "a1",
                "payload": ["text": "x"],
            ]
            if let seq { params["seq"] = seq }
            return CanonicalEventParser.parse(
                ["method": "event", "params": params])!
        }
        XCTAssertFalse(
            CanonicalReplayPolicy.shouldReplay(frame(seq: nil)))
        XCTAssertTrue(
            CanonicalReplayPolicy.shouldReplay(frame(seq: 7)))
    }

    func testEventGuardCrossTurnAndSnapshotPending() {
        func event(_ type: String, admission: String?,
                   seq: Int) -> CanonicalLiveEvent {
            var params: [String: Any] = [
                "type": type, "session_id": "s", "seq": seq,
                "payload": ["text": "x", "running": false],
            ]
            if let admission { params["admission_id"] = admission }
            return CanonicalEventParser.parse(
                ["method": "event", "params": params])!
        }
        XCTAssertTrue(CanonicalEventGuard.admits(
            event("message.delta", admission: "a1", seq: 5),
            admissionID: "a1", cursor: 4))
        XCTAssertFalse(CanonicalEventGuard.admits(
            event("message.delta", admission: "a2", seq: 6),
            admissionID: "a1", cursor: 4))
        XCTAssertFalse(CanonicalEventGuard.admits(
            event("message.delta", admission: nil, seq: 6),
            admissionID: "a1", cursor: 4))
        XCTAssertTrue(CanonicalEventGuard.admits(
            event("session.info", admission: nil, seq: 6),
            admissionID: "a1", cursor: 4))
        XCTAssertFalse(CanonicalEventGuard.admits(
            event("message.delta", admission: "a1", seq: 4),
            admissionID: "a1", cursor: 4))
        let cancelled = CanonicalEventParser.parse([
            "method": "event",
            "params": ["type": "message.complete",
                       "session_id": "s", "seq": 9,
                       "admission_id": "a1",
                       "payload": ["text": "",
                                   "outcome": "cancelled"]],
        ])!
        XCTAssertEqual(cancelled.envelope?.event,
                       .terminal(kind: .cancelled, output: ""))
        let snapshot = CanonicalSessionSnapshot.parse([
            "session_id": "runtime", "stored_session_id": "stored",
            "execution_generation": 1, "running": false,
            "queue_held": true, "last_sequence": 15,
            "pending": [[
                "admission_id": "a9", "status": "queued",
                "input_id": "cm-9", "text": "later",
                "controls": ["steer", "replace"], "sequence": 16,
            ]],
        ])
        XCTAssertTrue(snapshot.queueHeld)
        XCTAssertEqual(snapshot.pending.count, 1)
        XCTAssertEqual(snapshot.pending(
            admissionID: nil, submissionID: "cm-9")?.admissionID,
            "a9")
        XCTAssertEqual(snapshot.pending.first?.controls,
                       ["steer", "replace"])
    }

    /// 路1实测（2026-12-12 NAS）：未知 admission 状态
    /// 词不许冒充终局；tool.complete 失败标记
    /// is_error；空 thinking.delta 不触发思考呈现；
    /// delta offset/segment 必须透传给 fold 去重。
    func testRoute1AdmissionAndFrameShapes() {
        let weird = CanonicalAdmission.parse(
            ["admission_id": "a", "status": "brand_new_state"])!
        XCTAssertEqual(weird.status, .unknown)
        let terminal = CanonicalAdmission.parse(
            ["admission_id": "a", "status": "terminal",
             "outcome": "completed"])!
        XCTAssertEqual(terminal.status, .terminal)
        func parse(
            _ type: String, _ payload: [String: Any]
        ) -> CanonicalLiveEvent? {
            CanonicalEventParser.parse([
                "method": "event",
                "params": [
                    "type": type, "session_id": "s", "seq": 7,
                    "admission_id": "a1", "payload": payload,
                ],
            ])
        }
        let delta = parse("message.delta", [
            "text": "令", "offset": 3, "segment": 1,
        ])
        XCTAssertEqual(delta?.envelope?.deltaOffset, 3)
        XCTAssertEqual(delta?.envelope?.deltaSegment, 1)
        XCTAssertEqual(
            parse("thinking.delta", ["text": ""])?
                .envelope?.event,
            .other(name: "thinking.delta"))
        XCTAssertEqual(
            parse("tool.complete", [
                "tool_id": "t", "name": "terminal",
                "is_error": true, "result": "boom",
            ])?.envelope?.event,
            .toolCompleted(
                id: "t", name: "terminal", preview: "",
                failed: true))
    }

}

/// steer 未知停泊对账钉测（派活双跑批）：回执丢失后
/// 续投前 transcript 对账三分——已吸收认账、证明未
/// 吸收放行、判不清停泊；旧口径未知落排队 submit
/// 是同一句跑两遍的双跑口
final class SteerUnknownReconcileTests: XCTestCase {
    private let created = Date(timeIntervalSince1970: 1_700_000_000)

    private func steerRow(
        _ content: String, at offset: Double
    ) -> SessionMessage {
        SessionMessage(
            id: 1, role: "user", content: content,
            timestamp: created.timeIntervalSince1970 + offset,
            displayKind: "steer"
        )
    }

    func testAbsorbedSteerRowSettlesWithoutResend() {
        // 服务端标记包装正文：contains 认账，不求全等
        let decision = SteerUnknownReconcile.decision(
            messages: [steerRow("[steer] 先看日志再改", at: 5)],
            text: "先看日志再改",
            entryCreatedAt: created, targetBusy: true
        )
        XCTAssertEqual(decision, .absorbed)
    }

    func testOldIdenticalSteerRowDoesNotClaim() {
        // 同文旧插话（本条创建前 10 分钟）不许误认
        let decision = SteerUnknownReconcile.decision(
            messages: [steerRow("[steer] 继续", at: -600)],
            text: "继续",
            entryCreatedAt: created, targetBusy: false
        )
        XCTAssertEqual(decision, .notAbsorbed)
    }

    func testNoRowAndTargetIdleProvesNotAbsorbed() {
        let decision = SteerUnknownReconcile.decision(
            messages: [],
            text: "先看日志再改",
            entryCreatedAt: created, targetBusy: false
        )
        XCTAssertEqual(decision, .notAbsorbed)
    }

    func testNoRowWhileBusyParks() {
        // 目标轮仍忙、行未现：可能已吸收未 flush，
        // 停泊等下一轮对账，不许换路 submit
        let decision = SteerUnknownReconcile.decision(
            messages: [],
            text: "先看日志再改",
            entryCreatedAt: created, targetBusy: true
        )
        XCTAssertEqual(decision, .park)
    }

    func testFetchFailureParks() {
        let decision = SteerUnknownReconcile.decision(
            messages: nil,
            text: "先看日志再改",
            entryCreatedAt: created, targetBusy: false
        )
        XCTAssertEqual(decision, .park)
    }

    func testPlainUserRowIsNotSteerEvidence() {
        let plain = SessionMessage(
            id: 2, role: "user", content: "先看日志再改",
            timestamp: created.timeIntervalSince1970 + 5
        )
        let decision = SteerUnknownReconcile.decision(
            messages: [plain],
            text: "先看日志再改",
            entryCreatedAt: created, targetBusy: false
        )
        XCTAssertEqual(decision, .notAbsorbed)
    }
}
