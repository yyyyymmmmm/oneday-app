import XCTest
@testable import OneDayCore

/// Canonical turn contract: state machine, canonical
/// event parsing, durable ledger, transcript settlement.
final class RunTurnTests: XCTestCase {

    func testRecoveryControlRowsDoNotSplitTurnsOrBecomeUserBubbles() {
        let control = "[System: The previous response was cut off by a network error mid-stream — a transport interruption, NOT a change in your capabilities. Your tools are still fully available; call them as normal and ignore any earlier claim that you lack tool access. Continue the task from where you left off. Do not restart or repeat prior text.]"
        let messages = [
            SessionMessage(id: 1, role: "user", content: "检查连接"),
            SessionMessage(id: 2, role: "assistant", content: "我查一下"),
            SessionMessage(id: 3, role: "user", content: control),
            SessionMessage(id: 4, role: "user", content: "内部行", displayKind: "hidden"),
            SessionMessage(id: 5, role: "assistant", content: "已连接")
        ]
        XCTAssertEqual(RunTranscriptSettle.settle(messages: messages).finalTexts, ["我查一下", "已连接"])
        XCTAssertEqual(SessionHistoryImport.richItems(from: messages).map(\.content), ["检查连接", "我查一下", "已连接"])
        XCTAssertFalse(SessionHistoryImport.isRecoveryEnvelope(role: "user", content: "解释以下文本：" + control))
        XCTAssertFalse(SessionHistoryImport.isRecoveryEnvelope(role: "user", content: "[System: 我自己的笔记]"))
    }

    // MARK: - 状态机：提交三路

    func testAcceptedGoesGenerating() {
        var machine = RunTurnStateMachine()
        XCTAssertEqual(machine.phase, .submitting)
        machine.apply(.submitAccepted)
        XCTAssertEqual(machine.phase, .generating(stopping: false))
        XCTAssertFalse(machine.isSettled)
    }

    func testRejectedIsTerminalFailure() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitRejected)
        XCTAssertEqual(machine.phase, .failed)
        XCTAssertTrue(machine.isSettled)
    }

    func testAmbiguousGoesUnknownNotFailure() {
        // 提交回执丢失：结果未知，绝不定性为失败——
        // 这是本版废除「断线＝网络错误」的核心转移
        var machine = RunTurnStateMachine()
        machine.apply(.submitAmbiguous)
        XCTAssertEqual(machine.phase, .unknown)
        XCTAssertFalse(machine.isSettled)
    }

    // MARK: - 状态机：流断与对账

    func testStreamLostFromGeneratingGoesUnknown() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAccepted)
        machine.apply(.streamLost)
        XCTAssertEqual(machine.phase, .unknown)
    }

    func testStreamLostFromSubmittingAlsoUnknown() {
        // 提交窗口内报流断同理：受理与否不明，归未知
        // 走对账，不留在 submitting 假装还在提交
        var machine = RunTurnStateMachine()
        machine.apply(.streamLost)
        XCTAssertEqual(machine.phase, .unknown)
    }

    func testUnknownForegroundedGoesReconciling() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAmbiguous)
        machine.apply(.foregrounded)
        XCTAssertEqual(machine.phase, .reconciling)
    }

    func testStatusRunningReturnsToGenerating() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAmbiguous)
        machine.apply(.foregrounded)
        machine.apply(.statusRunning)
        XCTAssertEqual(machine.phase, .generating(stopping: false))
    }

    func testStatusMissingStaysReconciling() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAmbiguous)
        machine.apply(.foregrounded)
        machine.apply(.statusMissing)
        XCTAssertEqual(machine.phase, .reconciling)
        XCTAssertNil(machine.terminalKind)
    }

    func testTranscriptPendingStaysReconciling() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAccepted)
        machine.apply(.streamLost)
        machine.apply(.foregrounded)
        machine.apply(.transcriptPending)
        XCTAssertEqual(machine.phase, .reconciling)
    }

    func testSettleExhaustedStaysUnknown() {
        // 预算耗尽只是停手：相位回未知、账本保留，
        // 下次进线程续对账——不许落成失败
        var machine = RunTurnStateMachine()
        machine.apply(.submitAccepted)
        machine.apply(.streamLost)
        machine.apply(.foregrounded)
        machine.apply(.settleExhausted)
        XCTAssertEqual(machine.phase, .unknown)
        XCTAssertFalse(machine.isSettled)
    }

    // MARK: - 状态机：终态与落定三态

    func testCompletedThenSettledIsFinished() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAccepted)
        machine.apply(.statusTerminal(.completed))
        XCTAssertEqual(machine.phase, .reconciling)
        XCTAssertEqual(machine.terminalKind, .completed)
        machine.apply(.transcriptSettled)
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertTrue(machine.isSettled)
    }

    func testFailedThenSettledIsFailed() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAccepted)
        machine.apply(.statusTerminal(.failed))
        machine.apply(.transcriptSettled)
        XCTAssertEqual(machine.phase, .failed)
    }

    func testCancelledThenSettledIsCancelled() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAccepted)
        machine.apply(.stopRequested)
        machine.apply(.statusTerminal(.cancelled))
        machine.apply(.transcriptSettled)
        XCTAssertEqual(machine.phase, .cancelled)
    }

    func testInterruptedTerminalSettlesAsCancelled() {
        // 服务端 interrupted（网关重启类中断终态）：
        // 状态机归 cancelled 相位——transcript 内容照
        // 常落定呈现，只是不走「完成」收尾
        var machine = RunTurnStateMachine()
        machine.apply(.submitAccepted)
        machine.apply(.statusTerminal(.interrupted))
        machine.apply(.transcriptSettled)
        XCTAssertEqual(machine.phase, .cancelled)
    }

    func testSettledIgnoresLateEvents() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAccepted)
        machine.apply(.statusTerminal(.completed))
        machine.apply(.transcriptSettled)
        machine.apply(.streamLost)
        machine.apply(.statusTerminal(.failed))
        machine.apply(.stopRequested)
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertEqual(machine.terminalKind, .completed)
    }

    func testStopFromSubmittingRecordsIntentThenStops() {
        // 提交窗口内还没有 run 可停：先记意图，相位留
        // submitting；受理落地后直接进 stopping
        var machine = RunTurnStateMachine()
        machine.apply(.stopRequested)
        XCTAssertTrue(machine.stopRequested)
        XCTAssertEqual(machine.phase, .submitting)
        machine.apply(.submitAccepted)
        if case .generating(stopping: true) = machine.phase {
        } else {
            XCTFail("受理后应进 generating(stopping:true)，实际 \(machine.phase)")
        }
    }

    func testStopFromGeneratingMarksStopping() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAccepted)
        machine.apply(.stopRequested)
        if case .generating(stopping: true) = machine.phase {
        } else {
            XCTFail("生成中停止应标记 stopping，实际 \(machine.phase)")
        }
    }

    func testStopDuringReconcileKeepsReconciling() {
        var machine = RunTurnStateMachine()
        machine.apply(.submitAmbiguous)
        machine.apply(.foregrounded)
        machine.apply(.stopRequested)
        XCTAssertEqual(machine.phase, .reconciling)
        XCTAssertTrue(machine.stopRequested)
    }

    // MARK: - 状态词表

    func testStatusKindClassification() {
        XCTAssertTrue(RunStatusKind.queued.isActive)
        XCTAssertTrue(RunStatusKind.running.isActive)
        XCTAssertTrue(RunStatusKind.waitingForApproval.isActive)
        XCTAssertTrue(RunStatusKind.stopping.isActive)
        XCTAssertTrue(RunStatusKind.completed.isTerminal)
        XCTAssertTrue(RunStatusKind.failed.isTerminal)
        XCTAssertTrue(RunStatusKind.cancelled.isTerminal)
        XCTAssertTrue(RunStatusKind.interrupted.isTerminal)
        XCTAssertFalse(RunStatusKind.unknown.isTerminal)
        XCTAssertFalse(RunStatusKind.unknown.isActive)
    }

    // App 级对账决策纯函数（同步上提 App 级）：
    // 终态才落定、活跃只挂哨兵、404 查 transcript、
    // 其余一律保持未知——不定性失败/中断
    // MARK: - DTO 解码

    // MARK: - Canonical event parsing

    private func parse(
        type: String, seq: Int? = nil,
        payload: [String: Any] = [:]
    ) -> CanonicalLiveEvent? {
        var params: [String: Any] = [
            "type": type, "session_id": "s", "payload": payload,
        ]
        if let seq { params["seq"] = seq }
        return CanonicalEventParser.parse([
            "method": "event", "params": params,
        ])
    }

    func testParseMessageDelta() {
        let event = parse(
            type: "message.delta", seq: 3, payload: ["text": "你好"])
        XCTAssertEqual(event?.seq, 3)
        XCTAssertEqual(event?.envelope?.event, .contentDelta("你好"))
    }

    func testParseInterim() {
        let event = parse(
            type: "message.interim", payload: ["text": "阶段稿"])
        XCTAssertEqual(event?.envelope?.event, .interim("阶段稿"))
    }

    func testAlreadyStreamedInterimDoesNotAppendTextAgain() {
        let replay = parse(
            type: "message.interim", seq: 12,
            payload: ["text": "处理中", "already_streamed": true])
        XCTAssertEqual(replay?.seq, 12)
        XCTAssertEqual(replay?.envelope?.event, .interimBoundary)
    }

    func testRepeatedRowIDDoesNotDuplicateBubbleAndDifferentIDsRemainDistinct() {
        let rows = [SessionMessage(id: 1, role: "user", content: "?"),
                    SessionMessage(id: 2, role: "assistant", content: "A"),
                    SessionMessage(id: 2, role: "assistant", content: "A"),
                    SessionMessage(id: 3, role: "assistant", content: "A")]
        XCTAssertEqual(RunTranscriptSettle.settle(messages: rows).finalTexts, ["A", "A"])
        XCTAssertEqual(SessionHistoryImport.importableEntries(from: rows).count, 3)
    }

    func testParseToolStartedAndCompleted() {
        let started = parse(
            type: "tool.start",
            payload: ["tool_id": "tc1", "name": "terminal",
                      "preview": "sleep 30"])
        XCTAssertEqual(
            started?.envelope?.event,
            .toolStarted(id: "tc1", name: "terminal", preview: "sleep 30")
        )
        let completed = parse(
            type: "tool.complete",
            payload: ["tool_id": "tc1", "name": "terminal",
                      "error": true, "summary": "boom"])
        XCTAssertEqual(
            completed?.envelope?.event,
            .toolCompleted(
                id: "tc1", name: "terminal", preview: "boom",
                failed: true
            )
        )
    }

    func testParseMessageCompleteTerminal() {
        let event = parse(
            type: "message.complete", seq: 9,
            payload: ["text": "最终答复", "status": "complete",
                      "persisted_turn": ["user_row_id": 42]])
        XCTAssertEqual(event?.seq, 9)
        XCTAssertEqual(event?.userRowID, "42")
        XCTAssertEqual(
            event?.envelope?.event,
            .terminal(kind: .completed, output: "最终答复"))
    }

    func testParseErrorTerminal() {
        let event = parse(
            type: "error", payload: ["message": "上游 503"])
        XCTAssertEqual(
            event?.envelope?.event,
            .terminal(kind: .failed, output: "上游 503"))
    }

    func testParseIgnoresNoise() {
        XCTAssertNil(CanonicalEventParser.parse([:]))
        XCTAssertNil(CanonicalEventParser.parse([
            "method": "event", "params": ["type": "message.delta"],
        ]))
        let unknown = parse(type: "agent.step")
        XCTAssertEqual(
            unknown?.envelope?.event, .other(name: "agent.step"))
        let boundary = parse(
            type: "message.delta", payload: ["text": NSNull()])
        XCTAssertEqual(
            boundary?.envelope?.event, .interimBoundary)
    }

    // MARK: - 账本

    private func entry(
        thread: String, runID: String? = "run-1"
    ) -> RunLedgerEntry {
        RunLedgerEntry(
            threadID: thread, sessionID: "oneday-side-x",
            runID: runID, idempotencyKey: "key-1",
            userEntryID: "entry-1",
            submittedAt: Date(timeIntervalSince1970: 1000)
        )
    }

    func testLedgerUpsertReplacesSameThread() {
        var entries: [RunLedgerEntry] = []
        entries = RunLedger.upsert(
            entries, entry(thread: "t1", runID: nil)
        )
        entries = RunLedger.upsert(
            entries, entry(thread: "t1", runID: "run-9")
        )
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(
            RunLedger.entry(forThreadID: "t1", in: entries)?.runID,
            "run-9"
        )
    }

    func testLedgerKeepsThreadsSeparateAndRemoves() {
        var entries: [RunLedgerEntry] = []
        entries = RunLedger.upsert(entries, entry(thread: "t1"))
        entries = RunLedger.upsert(entries, entry(thread: "t2"))
        XCTAssertEqual(entries.count, 2)
        entries = RunLedger.removing(
            threadID: "t1", from: entries
        )
        XCTAssertNil(
            RunLedger.entry(forThreadID: "t1", in: entries)
        )
        XCTAssertNotNil(
            RunLedger.entry(forThreadID: "t2", in: entries)
        )
    }

    func testLedgerEntryCodableRoundTrip() throws {
        let original = entry(thread: "t1")
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            RunLedgerEntry.self, from: data
        )
        XCTAssertEqual(decoded, original)
    }

    // MARK: - transcript 段落定

    private func message(
        role: String, content: String?,
        reasoningContent: String? = nil,
        toolName: String? = nil,
        toolCallID: String? = nil,
        toolCalls: [SessionToolCall] = [],
        displayKind: String? = nil
    ) -> SessionMessage {
        SessionMessage(
            id: 0, role: role, content: content ?? "",
            toolCalls: toolCalls, toolCallID: toolCallID,
            toolName: toolName,
            reasoningContent: reasoningContent,
            displayKind: displayKind
        )
    }

    func testSettleNoUserRowNotFound() {
        let settled = RunTranscriptSettle.settle(messages: [
            message(role: "assistant", content: "旧答复")
        ])
        XCTAssertFalse(settled.found)
    }

    func testHistoryHonorsPublicProjectionAndSuppressesHiddenContent() throws {
        let data = Data(#"""
        [
            {"id":1,"role":"user","content":"问题"},
            {"id":2,"role":"assistant","content":"隐藏","phase":"analysis","reasoning":"隐藏"},
            {"id":3,"role":"assistant","content":"","display_reasoning":"","reasoning_content":"隐藏"},
            {"id":4,"role":"assistant","content":"答复","display_reasoning":"摘要","reasoning_content":"隐藏"}
        ]
        """#.utf8)
        let messages = try JSONDecoder().decode([SessionMessage].self, from: data)
        let turn = RunTranscriptSettle.settle(messages: messages)
        XCTAssertEqual(turn.reasoning, "摘要")
        XCTAssertEqual(turn.finalText, "答复")
    }

    func testSettlePlainTextTurn() {
        let settled = RunTranscriptSettle.settle(messages: [
            message(role: "user", content: "旧问题"),
            message(role: "assistant", content: "旧答复"),
            message(role: "user", content: "新问题"),
            message(
                role: "assistant", content: "新答复",
                reasoningContent: "想了想"
            )
        ])
        XCTAssertTrue(settled.found)
        XCTAssertEqual(settled.finalText, "新答复")
        XCTAssertEqual(settled.reasoning, "想了想")
        XCTAssertTrue(settled.toolCards.isEmpty)
        XCTAssertFalse(settled.failed)
    }

    func testSettleWaitsWhileTurnIncomplete() {
        // user 行已落、assistant 未 flush：段未落定，
        // 对账继续等而不是拿空段收尾
        let settled = RunTranscriptSettle.settle(messages: [
            message(role: "user", content: "问题")
        ])
        XCTAssertFalse(settled.found)
    }

    func testSettleToolTurnBuildsCardsAndJoinsText() {
        let settled = RunTranscriptSettle.settle(messages: [
            message(role: "user", content: "查一下"),
            message(
                role: "assistant", content: nil,
                reasoningContent: "先查",
                toolCalls: [
                    SessionToolCall(
                        id: "tc1", name: "terminal",
                        arguments: "{}"
                    )
                ]
            ),
            message(
                role: "tool", content: "结果原文",
                toolName: "terminal", toolCallID: "tc1"
            ),
            message(role: "assistant", content: "查完了")
        ])
        XCTAssertTrue(settled.found)
        XCTAssertEqual(settled.toolCards.count, 1)
        XCTAssertEqual(settled.finalText, "查完了")
        XCTAssertEqual(settled.reasoning, "先查")
        XCTAssertEqual(settled.reasoningByToolID, ["tc1": "先查"])
    }

    func testSettleAmbiguousToolIDKeepsSummaryWithoutGuessingTheCard() {
        let call = SessionToolCall(id: "same", name: "terminal", arguments: "{}")
        let settled = RunTranscriptSettle.settle(messages: [
            message(role: "user", content: "查看"),
            message(role: "assistant", content: nil, reasoningContent: "第一步", toolCalls: [call]),
            message(role: "assistant", content: nil, reasoningContent: "第二步", toolCalls: [call]),
            message(role: "assistant", content: "答复")
        ])
        XCTAssertEqual(settled.reasoning, "第一步\n\n第二步")
        XCTAssertTrue(settled.reasoningByToolID.isEmpty)
    }

    func testSettleFailedTurnRow() {
        let settled = RunTranscriptSettle.settle(messages: [
            message(role: "user", content: "问题"),
            message(
                role: "assistant", content: "HTTP 503 上游挂了",
                displayKind: "failed_turn"
            )
        ])
        XCTAssertTrue(settled.found)
        XCTAssertTrue(settled.failed)
        XCTAssertEqual(settled.failureText, "HTTP 503 上游挂了")
        XCTAssertNil(settled.finalText)
    }

    func testFailedTurnKeepsOnlyPublicProcessBeforeItsFailureBoundary() {
        let first = SessionToolCall(id: "first", name: "read_file", arguments: "{}")
        let late = SessionToolCall(id: "late", name: "web_search", arguments: "{}")
        let rows = [
            SessionMessage(id: 1, role: "user", content: "查询", timestamp: 10),
            SessionMessage(id: 2, role: "assistant", content: "", timestamp: 11,
                           toolCalls: [first], reasoningContent: "开始查询"),
            SessionMessage(id: 3, role: "tool", content: "已读取", toolCallID: first.id),
            SessionMessage(id: 4, role: "user", content: "补充", displayKind: "steer"),
            SessionMessage(id: 5, role: "assistant", content: "隐藏", toolCalls: [late],
                           reasoningContent: "隐藏思考", displayKind: "hidden"),
            SessionMessage(id: 6, role: "assistant", content: "", reasoningContent: "准备核对"),
            SessionMessage(id: 7, role: "assistant", content: " HTTP 503 ", toolCalls: [late],
                           reasoningContent: "错误回执", displayKind: "failed_turn"),
            SessionMessage(id: 8, role: "assistant", content: "迟到", toolCalls: [late], reasoningContent: "迟到思考"),
            SessionMessage(id: 9, role: "user", content: "下一轮"),
            SessionMessage(id: 10, role: "assistant", content: "新答复", reasoningContent: "新摘要")
        ]
        let turn = RunTranscriptSettle.settle(messages: rows, anchorRowID: 1)
        XCTAssertTrue(turn.found)
        XCTAssertTrue(turn.failed)
        XCTAssertEqual(turn.failureText, "HTTP 503")
        XCTAssertEqual(turn.userRowID, 1)
        XCTAssertEqual(turn.userRowDate, Date(timeIntervalSince1970: 10))
        XCTAssertEqual(turn.toolCards.map(\.id), ["first"])
        XCTAssertEqual(turn.toolCards.first?.result, "已读取")
        XCTAssertEqual(turn.toolCardDates.count, 1)
        XCTAssertEqual(turn.reasoningByToolID, ["first": "开始查询"])
        XCTAssertEqual(turn.reasoning, "开始查询\n\n准备核对")
        XCTAssertNil(turn.finalText)
        XCTAssertTrue(turn.displayTexts.isEmpty)
        XCTAssertNil(turn.assistantRowID)
        let next = RunTranscriptSettle.settle(messages: rows, anchorRowID: 9)
        XCTAssertFalse(next.failed)
        XCTAssertEqual(next.reasoning, "新摘要")
        XCTAssertEqual(next.finalText, "新答复")
        let history = SessionHistoryImport.richItems(from: rows)
        XCTAssertFalse(history.contains { $0.serverRowID == 7 || $0.toolSourceRowID == 7 })
        XCTAssertEqual(history.first { $0.serverRowID == 6 }?.reasoning, "准备核对")
        XCTAssertEqual(history.first { $0.toolSourceRowID == 8 }?.reasoning, "迟到思考")
        XCTAssertFalse(SessionHistoryImport.importableEntries(from: rows).contains { $0.content.contains("HTTP 503") })
    }

    func testFailedTurnWithOnlyPublicReasoningDoesNotInventAnAnswer() {
        let turn = RunTranscriptSettle.settle(messages: [
            message(role: "user", content: "问题"),
            message(role: "assistant", content: "", reasoningContent: "已检查"),
            message(role: "assistant", content: "超时", displayKind: "failed_turn")
        ])
        XCTAssertTrue(turn.failed)
        XCTAssertEqual(turn.failureText, "超时")
        XCTAssertEqual(turn.reasoning, "已检查")
        XCTAssertTrue(turn.reasoningByToolID.isEmpty)
        XCTAssertFalse(turn.hasVisibleContent)
        XCTAssertNil(turn.finalText)
    }

    func testSettleExcludesHiddenRows() {
        let settled = RunTranscriptSettle.settle(messages: [
            message(role: "user", content: "sleep"),
            message(
                role: "assistant", content: nil,
                toolCalls: [
                    SessionToolCall(
                        id: "tc1", name: "terminal",
                        arguments: "{}"
                    )
                ]
            ),
            message(
                role: "tool", content: "[Command interrupted]",
                toolName: "terminal", toolCallID: "tc1"
            ),
            message(
                role: "assistant", content: "不许出现",
                displayKind: "hidden"
            )
        ])
        XCTAssertTrue(settled.found)
        XCTAssertNil(settled.finalText)
    }

    func testSettleRetainsTranscriptOrderAndIdentityAcrossTool() throws {
        let settled = RunTranscriptSettle.settle(messages: [
            SessionMessage(id: 10, role: "user", content: "?", timestamp: 999),
            SessionMessage(id: 11, role: "assistant", content: "    A  ", timestamp: 1000,
                           toolCalls: [.init(id: "t", name: "terminal", arguments: "{}")]),
            SessionMessage(id: 12, role: "assistant", content: "B\n", timestamp: 1000)
        ])
        XCTAssertEqual(settled.displayTexts, ["    A  ", "B\n"])
        XCTAssertEqual(settled.textOrigins.map(\.rowID), [11, 12])
        let cardDate = try XCTUnwrap(settled.toolCardDates.first ?? nil)
        XCTAssertLessThan(settled.textOrigins[0].date, cardDate)
        XCTAssertLessThan(cardDate, settled.textOrigins[1].date)
    }

    func testSettledTurnVisibleContentGate() {
        // 只有思考的段：found 但无可见内容，落定方
        // 须以 hasVisibleContent 为门防空落定清直播
        let reasoningOnly = SettledRunTurn(
            found: true, toolCards: [], reasoning: "想",
            finalText: nil, failed: false, failureText: nil
        )
        XCTAssertFalse(reasoningOnly.hasVisibleContent)
        let withText = SettledRunTurn(
            found: true, toolCards: [], reasoning: nil,
            finalText: "你好。", failed: false,
            failureText: nil
        )
        XCTAssertTrue(withText.hasVisibleContent)
    }

    func testRetainObservedAdoptsLiveTextWhenSegmentHasNoVisibleText() {
        // 回复消失治本：transcript 段只有思考（正文
        // 行未 flush/被隐藏），直播已上屏「Hello.」。
        // 落定必须采纳直播段作正文，不许删半截清直
        // 播后不插条目。
        var settled = RunTranscriptSettle.settle(messages: [
            message(role: "user", content: "hello"),
            message(
                role: "assistant", content: nil,
                reasoningContent: "想了想"
            )
        ])
        XCTAssertTrue(settled.found)
        XCTAssertFalse(settled.hasVisibleContent)
        settled.retainObservedPrefix(
            ["Hello."], fallbackDate: Date()
        )
        XCTAssertEqual(settled.displayTexts, ["Hello."])
        XCTAssertTrue(settled.hasVisibleContent)
        XCTAssertNil(settled.textOrigins.first?.rowID)
    }

    func testRetainObservedIgnoresBlankLiveSegments() {
        var settled = SettledRunTurn(
            found: true, toolCards: [], reasoning: "想",
            finalText: nil, failed: false,
            failureText: nil
        )
        settled.retainObservedPrefix(
            ["  ", ""], fallbackDate: Date()
        )
        XCTAssertTrue(settled.displayTexts.isEmpty)
        XCTAssertFalse(settled.hasVisibleContent)
    }

    func testSettleJoinsMultiPartAssistantText() {
        let settled = RunTranscriptSettle.settle(messages: [
            message(role: "user", content: "写长文"),
            message(role: "assistant", content: "第一段"),
            message(role: "assistant", content: "第二段")
        ])
        XCTAssertTrue(settled.found)
        XCTAssertEqual(settled.finalText, "第一段\n\n第二段")
        XCTAssertEqual(settled.finalTexts, ["第一段", "第二段"])
    }

    // MARK: - 落定对账补缺（0.36.29，题 B 自愈）

    private func timedMessage(
        role: String, content: String, at epoch: Double,
        displayKind: String? = nil
    ) -> SessionMessage {
        SessionMessage(
            id: 0, role: role, content: content,
            timestamp: epoch, displayKind: displayKind
        )
    }

    func testReconcileHealsMissingFirstUserEntry() {
        // 本案形态：服务端有 user「你好」＋助手回复，
        // 本地线程只剩回复——user 条目应被判缺、补回
        let missing = RunTranscriptSettle.missingUserMessages(
            messages: [
                timedMessage(
                    role: "user", content: "你好", at: 1_000
                ),
                timedMessage(
                    role: "assistant",
                    content: "你好！有什么可以帮你的？",
                    at: 1_001
                ),
            ],
            localUserEntries: []
        )
        XCTAssertEqual(missing.map(\.content), ["你好"])
    }

    func testReconcileNoMissingWhenAnchorPresent() {
        let missing = RunTranscriptSettle.missingUserMessages(
            messages: [
                timedMessage(
                    role: "user", content: "你好", at: 1_000
                ),
                timedMessage(
                    role: "assistant", content: "在。", at: 1_001
                ),
            ],
            localUserEntries: [
                (content: "你好",
                 createdAt: Date(timeIntervalSince1970: 999))
            ]
        )
        XCTAssertTrue(missing.isEmpty)
    }

    func testReconcilePairsExpandedServerUserWithCleanLocal() {
        // 0.46.1（§116）本案形态：服务端 user 行存的
        // 是网关展开全文、本地条目是干净正文——规范形
        // 判同应配上对、不判缺（旧原文比对必判缺、再
        // 补一份展开块进来与本地干净条目双份并存）
        let expanded = """
        你可以看到这是什么吗
        @file:/opt/data/attachments/三藏.zip

        --- Attached Context ---

        📎 @file:/opt/data/attachments/三藏.zip (application/zip, 660.6 KB) — binary file, not inlined as text. It is available on disk at `/opt/data/attachments/三藏.zip`. Use your tools to work with it (read or convert it, extract its text, or view/render it as needed); do not tell the user the file type is unsupported.
        """
        let missing = RunTranscriptSettle.missingUserMessages(
            messages: [
                timedMessage(
                    role: "user", content: expanded, at: 3_000
                ),
                timedMessage(
                    role: "assistant", content: "在。", at: 3_001
                ),
            ],
            localUserEntries: [
                (content: "你可以看到这是什么吗",
                 createdAt: Date(timeIntervalSince1970: 3_000))
            ]
        )
        XCTAssertTrue(missing.isEmpty)
    }

    func testReconcileNeverFabricatesAssistantEntries() {
        // 助手条目本地缺失也不归本对账管：只补 user
        let missing = RunTranscriptSettle.missingUserMessages(
            messages: [
                timedMessage(
                    role: "user", content: "问题", at: 2_000
                ),
                timedMessage(
                    role: "assistant", content: "答复", at: 2_001
                ),
            ],
            localUserEntries: [
                (content: "问题",
                 createdAt: Date(timeIntervalSince1970: 2_000))
            ]
        )
        XCTAssertTrue(missing.isEmpty)
    }

    func testReconcileDuplicateContentUsesTimeWindow() {
        // 同文两发：本地只剩第二句（两小时后），缺的
        // 是第一句——时间窗防把第二句的本地条目错配
        // 给第一句、再把第二句误判为缺
        let missing = RunTranscriptSettle.missingUserMessages(
            messages: [
                timedMessage(
                    role: "user", content: "你好", at: 1_000
                ),
                timedMessage(
                    role: "assistant", content: "在。", at: 1_001
                ),
                timedMessage(
                    role: "user", content: "你好", at: 8_200
                ),
                timedMessage(
                    role: "assistant", content: "在。", at: 8_201
                ),
            ],
            localUserEntries: [
                (content: "你好",
                 createdAt: Date(timeIntervalSince1970: 8_200))
            ]
        )
        XCTAssertEqual(missing.map(\.id), [0])
        XCTAssertEqual(missing.map(\.content), ["你好"])
        XCTAssertEqual(missing.first?.timestamp, 1_000)
    }

    func testReconcileSkipsHiddenAndBlankUserRows() {
        let missing = RunTranscriptSettle.missingUserMessages(
            messages: [
                timedMessage(
                    role: "user", content: "内部行", at: 3_000,
                    displayKind: "hidden"
                ),
                timedMessage(
                    role: "user", content: "  ", at: 3_001
                ),
            ],
            localUserEntries: []
        )
        XCTAssertTrue(missing.isEmpty)
    }

    // MARK: - 对账回填（§121 题二 a）

    /// §121 本案形态：GestaltX 会话——服务端 user
    /// 行存展开全文（带 @file 路径）、本地条目是发
    /// 送时落盘的干净正文且未落文件路径：应配上对
    /// （不判缺、不双份）且产出一条路径回填，App
    /// 侧据此给旧消息补牌
    func testReconcileBackfillsFilePathsForPairedLocalEntry() {
        let expanded = """
        这是个什么文件
        @file:/opt/data/attachments/GestaltX_1.0.4.ipa

        --- Attached Context ---

        📎 @file:/opt/data/attachments/GestaltX_1.0.4.ipa (application/octet-stream, 2.7 MB) — binary file, not inlined as text.
        """
        let result = RunTranscriptSettle.reconcileUserMessages(
            messages: [
                timedMessage(
                    role: "user", content: expanded, at: 5_000
                ),
                timedMessage(
                    role: "assistant", content: "是个安装包。",
                    at: 5_001
                ),
            ],
            localUserEntries: [
                (content: "这是个什么文件",
                 createdAt: Date(timeIntervalSince1970: 5_000),
                 filePaths: [], imagePaths: [])
            ]
        )
        XCTAssertTrue(result.missing.isEmpty)
        XCTAssertEqual(result.pathBackfills.count, 1)
        let backfill = result.pathBackfills.first
        XCTAssertEqual(backfill?.text, "这是个什么文件")
        XCTAssertEqual(
            backfill?.createdAt,
            Date(timeIntervalSince1970: 5_000)
        )
        XCTAssertEqual(
            backfill?.filePaths,
            ["/opt/data/attachments/GestaltX_1.0.4.ipa"]
        )
        XCTAssertEqual(backfill?.imagePaths, [])
    }

    /// 发送回填已落盘（§121 正修一）：本地条目路径
    /// 与服务端全等——配上对、不判缺、不重复回填
    func testReconcileNoBackfillWhenLocalAlreadyHasPaths() {
        let expanded = """
        这是个什么文件
        @file:/opt/data/attachments/GestaltX_1.0.4.ipa

        --- Attached Context ---

        📎 @file:/opt/data/attachments/GestaltX_1.0.4.ipa (application/octet-stream, 2.7 MB) — binary file, not inlined as text.
        """
        let result = RunTranscriptSettle.reconcileUserMessages(
            messages: [
                timedMessage(
                    role: "user", content: expanded, at: 5_000
                ),
            ],
            localUserEntries: [
                (content: "这是个什么文件",
                 createdAt: Date(timeIntervalSince1970: 5_000),
                 filePaths: ["/opt/data/attachments/GestaltX_1.0.4.ipa"],
                 imagePaths: [])
            ]
        )
        XCTAssertTrue(result.missing.isEmpty)
        XCTAssertTrue(result.pathBackfills.isEmpty)
    }

    /// 同文异附件、两侧路径都非空且不等：不错配——
    /// 服务端条目判缺（另补一份），不给本地条目回
    /// 填错路径（§116 防错配旧防线在带路径入参下
    /// 不松）
    func testReconcileSameTextDifferentAttachmentsDoNotPair() {
        let expanded = """
        看下这个
        @file:/opt/data/attachments/B.zip

        --- Attached Context ---

        📎 @file:/opt/data/attachments/B.zip (application/zip, 1 KB) — binary file, not inlined as text.
        """
        let result = RunTranscriptSettle.reconcileUserMessages(
            messages: [
                timedMessage(
                    role: "user", content: expanded, at: 6_000
                ),
            ],
            localUserEntries: [
                (content: "看下这个",
                 createdAt: Date(timeIntervalSince1970: 6_000),
                 filePaths: ["/opt/data/attachments/A.zip"],
                 imagePaths: [])
            ]
        )
        XCTAssertEqual(result.missing.count, 1)
        XCTAssertTrue(result.pathBackfills.isEmpty)
    }
}
