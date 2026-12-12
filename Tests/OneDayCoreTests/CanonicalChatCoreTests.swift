import XCTest
@testable import OneDayCore

final class CanonicalChatCoreTests: XCTestCase {
    func testLiveSteerEchoIsNotAssistantTextAndQuotedFramesRemainVisible() {
        func parse(_ type: String, _ payload: [String: Any]) -> CanonicalLiveEvent? {
            CanonicalEventParser.parse(["method": "event", "params": [
                "type": type, "session_id": "runtime", "payload": payload
            ]])
        }
        for part in ["[OUT-OF-", "BAND USER MESSAGE", "？说话", "[/OUT-OF-BAND USER MESSAGE]"] {
            XCTAssertEqual(parse("message.delta", ["display_kind": "steer", "text": part])?.envelope?.event,
                           .other(name: "message.delta"))
            XCTAssertEqual(parse("message.delta", ["role": "assistant", "text": part])?.envelope?.event,
                           .contentDelta(part))
        }
        XCTAssertEqual(parse("message.interim", ["role": "user", "text": "补充"])?.envelope?.event,
                       .other(name: "message.interim"))
        XCTAssertNil(parse("message.complete", ["display_kind": "steer", "text": "补充"])?.completeText)
        XCTAssertEqual(parse("message.delta", ["display_metadata": ["model_only": true], "text": "内部输入"])?.envelope?.event,
                       .other(name: "message.delta"))
        XCTAssertNil(parse("message.complete", ["display_kind": "process_complete", "text": "进程输出"])?.completeText)
        XCTAssertNil(CanonicalAdmission.parse(["status": "terminal", "result": [
            "display_metadata": ["model_only": true], "final_response": "内部输出"
        ]])?.resultText)
    }

    func testNegativeTerminalSignalsWinOverGenericComplete() throws {
        let cases: [([String: Any], RunStatusKind)] = [
            (["status": "failed"], .failed), (["status": "interrupted"], .interrupted),
            (["partial": true], .failed), (["completed": false], .failed),
            (["outcome": "partial"], .failed), (["cancelled": true, "partial": true], .cancelled),
            (["outcome": "canceled"], .cancelled), (["status": "completed"], .completed),
        ]
        for (fields, expected) in cases {
            let payload = fields.merging(["status": "completed"]) { value, _ in value }
            let admission = try XCTUnwrap(CanonicalAdmission.parse(payload))
            XCTAssertEqual(admission.terminalKind(), expected)
            let event = try XCTUnwrap(CanonicalEventParser.parse(["method": "event", "params": [
                "type": "message.complete", "session_id": "sid", "payload": payload,
            ]]))
            guard case .terminal(let kind, _) = event.envelope?.event else { return XCTFail() }
            XCTAssertEqual(kind, expected)
        }
        let hidden = try XCTUnwrap(CanonicalAdmission.parse(["status": "terminal", "result": [
            "phase": "analysis", "final_response": "hidden", "completed": false, "error": "hidden",
        ]]))
        XCTAssertEqual(hidden.terminalKind(), .failed)
        XCTAssertNil(hidden.resultText)
        XCTAssertNil(hidden.errorText)
    }

    func testHiddenToolsNeverProvideReasoningOrPlainText() throws {
        for type in ["tool.start", "tool.progress", "tool.complete"] {
            let event = try XCTUnwrap(CanonicalEventParser.parse(["method": "event", "params": [
                "type": type, "session_id": "s", "payload": ["phase": "analysis",
                    "name": "_thinking", "delta": "private", "preview": "private", "summary": "private"],
            ]]))
            guard case .other = event.envelope?.event else { return XCTFail(type) }
        }
    }

    func testCanonicalPromptEventsKeepGenerationIdentityAndWithdrawal() throws {
        func frame(_ type: String, _ payload: [String: Any]) -> CanonicalLiveEvent? {
            CanonicalEventParser.parse(["method": "event", "params": [
                "session_id": "s", "admission_id": "run", "execution_generation": 7,
                "type": type, "seq": 51, "payload": payload,
            ]])
        }
        let approval = try XCTUnwrap(frame("approval.request", [
            "prompt_id": "approve", "command": "example", "choices": ["once", "deny"],
        ]))
        guard case .approvalRequest(let prompt) = approval.envelope?.event else { return XCTFail() }
        XCTAssertEqual(prompt.executionGeneration, 7)
        XCTAssertEqual(prompt.requestID, "approve")
        XCTAssertEqual(prompt.choices, ["once", "deny"])
        XCTAssertNil(prompt.serverRequestID)
        XCTAssertNil(frame("approval.request", ["prompt_id": "other", "execution_generation": 6]))
        XCTAssertEqual(frame("approval.settled", ["prompt_id": "approve"])?.envelope?.event,
                       .approvalResponded(requestID: "approve", choice: nil))
        let question = try XCTUnwrap(frame("clarify.request", [
            "prompt_id": "q", "question": "哪几个？", "choices": ["一", "二", "三", "四"], "multi_select": true,
        ]))
        guard case .clarifyRequest(let ask) = question.envelope?.event else { return XCTFail() }
        XCTAssertEqual(ask.answer(selected: ["四", "一"], text: " 其他 "), #"["一","四","其他"]"#)
        XCTAssertNil(ask.answer(selected: [], text: " "))
        XCTAssertEqual(frame("clarify.settled", ["prompt_id": "q"])?.settledPromptID, "q")
        XCTAssertNil(frame("clarify.settled", [:]))
        XCTAssertEqual(frame("request.cancel", ["method": "clarify", "id": "srq-1"])?.cancelledRequestMethod, "clarify")
        XCTAssertNil(frame("request.cancel", ["method": "sudo", "id": "srq-1"]))
    }

    func testMissingPromptSnapshotIsNotAnEmptyAuthoritativeList() throws {
        XCTAssertNil(CanonicalSessionSnapshot.parse([:]).prompts)
        XCTAssertNil(CanonicalSessionSnapshot.parse(["prompts": [["kind": "approval"]]]).prompts)
        XCTAssertEqual(CanonicalSessionSnapshot.parse(["prompts": []]).prompts, [])
        let snapshot = CanonicalSessionSnapshot.parse([
            "session_id": "s", "execution_generation": 3,
            "prompts": [["kind": "approval", "prompt_id": "a", "choices": ["deny"]]],
            "open_requests": [["id": "srq", "method": "clarify", "params": [
                "session_id": "s", "answers": ["q1": NSNull(), "q2": "done"],
                "questions": [["qid": "q1", "question": "1"], ["qid": "q2", "question": "2"],
                              ["qid": "q3", "question": "3"]],
            ]]],
        ])
        XCTAssertEqual(snapshot.prompts?.first?.generation, 3)
        let bare = try XCTUnwrap(snapshot.openRequests?.first)
        XCTAssertEqual(bare.prompts.count, 1)
        guard case .clarify(let question) = bare.prompts.first else { return XCTFail() }
        XCTAssertEqual(question.serverRequestID, "srq")
        XCTAssertEqual(question.requestID, "q3")
    }
    func testSubmitWireHasNoBusyModeAndCarriesSubmissionID() {
        let p = CanonicalWire.params(.submit, sessionID: "s1",
            submissionID: "cm-1", text: "hi",
            attachments: [CanonicalAttachment(path: "/tmp/a.png", mime: "image/png")])
        XCTAssertEqual(p["submission_id"] as? String, "cm-1")
        XCTAssertNil(p["busy_mode"])
        XCTAssertEqual((p["attachments"] as? [[String: Any]])?.first?["path"] as? String, "/tmp/a.png")
        XCTAssertEqual(BusyInputMode.allCases, [.steer, .queue])
        XCTAssertEqual(BusyInputMode.default, .steer)
        XCTAssertEqual(CanonicalVerb.submit.rawValue, "prompt.submit")
        XCTAssertEqual(CanonicalVerb.redirect.rawValue, "session.redirect")
        XCTAssertEqual(CanonicalVerb.interrupt.rawValue, "session.interrupt")
        XCTAssertNil(BusyInputMode(rawValue: "interrupt"))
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
    func testUnidentifiedOrContradictoryAdmissionsCannotBind() {
        XCTAssertNil(CanonicalAdmission.parse(["admission_id": "a"]))
        XCTAssertNil(CanonicalAdmission.parse([
            "status": "terminal", "user_row_id": 2, "result": ["persisted_turn": ["user_row_id": 1]],
        ]))
        XCTAssertNil(CanonicalAdmission.parse([
            "status": "terminal", "submission_id": "x", "result": ["persisted_turn": ["submission_id": "y"]],
        ]))
        XCTAssertNil(CanonicalEventParser.parse(["method": "event", "params": [
            "type": "reasoning.delta", "session_id": "s", "admission_id": "a",
            "payload": ["admission_id": "b", "text": "其他会话"],
        ]]))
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
        XCTAssertEqual(parse("thinking.delta", ["text": "等待服务商"])?.envelope?.event,
                       .other(name: "thinking.delta"))
        XCTAssertEqual(parse("reasoning.available", ["text": "摘要"])?.envelope?.event,
                       .reasoningAvailable("摘要"))
        for name in ["message.delta", "message.interim", "reasoning.delta", "reasoning.available"] {
            XCTAssertEqual(parse(name, ["text": "隐藏", "display_kind": "hidden"])?.envelope?.event,
                           .other(name: name))
            XCTAssertEqual(parse(name, ["text": "隐藏", "phase": "analysis"])?.envelope?.event,
                           .other(name: name))
        }
        let delta = parse("message.delta", ["text": "hi"])
        XCTAssertEqual(delta?.admissionID, "a1")
        XCTAssertEqual(delta?.generation, 2)
        XCTAssertEqual(delta?.envelope?.event, .contentDelta("hi"))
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
        XCTAssertEqual(snapshot.pendingAdmission(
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

/// 回执未知只核对历史，不把空闲当作未投递证明。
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
        // 服务端包装不计入用户正文。
        let decision = SteerUnknownReconcile.decision(
            messages: [steerRow("[steer] 先看日志再改", at: 5)],
            text: "先看日志再改",
            entryCreatedAt: created, targetBusy: true
        )
        XCTAssertEqual(decision, .absorbed)
    }

    func testWrappedSteerMustMatchExactlyOnce() {
        let matching = steerRow("[OUT-OF-BAND USER MESSAGE — intro]\n继续\n[/OUT-OF-BAND USER MESSAGE]", at: 2)
        func decision(_ rows: [SessionMessage]) -> SteerUnknownReconcile.Decision {
            SteerUnknownReconcile.decision(
                messages: rows, text: "继续", entryCreatedAt: created, targetBusy: false)
        }
        XCTAssertEqual(decision([matching]), .absorbed)
        XCTAssertEqual(decision([matching, matching]), .unconfirmed)
        XCTAssertEqual(decision([steerRow("先不要继续", at: 2)]), .unconfirmed)
        XCTAssertEqual(decision([steerRow("继续", at: -2)]), .unconfirmed)
    }

    func testOldIdenticalSteerRowDoesNotClaim() {
        // 同文旧插话（本条创建前 10 分钟）不许误认
        let decision = SteerUnknownReconcile.decision(
            messages: [steerRow("[steer] 继续", at: -600)],
            text: "继续",
            entryCreatedAt: created, targetBusy: false
        )
        XCTAssertEqual(decision, .unconfirmed)
    }

    func testNoRowAndTargetIdleDoesNotProveNonDelivery() {
        let decision = SteerUnknownReconcile.decision(
            messages: [],
            text: "先看日志再改",
            entryCreatedAt: created, targetBusy: false
        )
        XCTAssertEqual(decision, .unconfirmed)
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

    func testFetchFailureAfterTurnEndsRemainsUnconfirmed() {
        let decision = SteerUnknownReconcile.decision(
            messages: nil,
            text: "先看日志再改",
            entryCreatedAt: created, targetBusy: false
        )
        XCTAssertEqual(decision, .unconfirmed)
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
        XCTAssertEqual(decision, .unconfirmed)
    }
}
