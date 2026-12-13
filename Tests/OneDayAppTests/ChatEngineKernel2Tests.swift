import XCTest
@testable import OneDayApp
import OneDayCore

/// 内核2期钉测：引擎单驱槽、忙碌单源、旧泵/认领集零残留
@MainActor
final class ChatEngineKernel2Tests: XCTestCase {
    func testSendingUsesHistoryOnlyForNewOrPendingSessionSeeds() {
        let thread = ChatThread(title: "旁聊")
        thread.entries = [ChatEntry(role: "user", content: "前文")]
        let linked = "local-" + String(repeating: "a", count: 64)
        thread.seedSyncState = .serverHeld
        XCTAssertTrue(ChatView.sendSeedSnapshot(thread: thread, sessionID: linked).isEmpty)
        XCTAssertEqual(ChatView.sendSeedSnapshot(thread: thread, sessionID: nil).map(\.content), ["前文"])
        thread.seedSyncState = .pending
        XCTAssertEqual(ChatView.sendSeedSnapshot(thread: thread, sessionID: linked).map(\.content), ["前文"])
    }

    func testHistoricalCredentialReceiptsAreNeverResentOrSeeded() {
        let chat = ChatView()
        let receipt = ChatEntry(role: "user", content: "旧版自动回执")
        receipt.vaultReceiptService = "legacy"
        let visible = ChatEntry(role: "user", content: "用户原话")
        for state in ChatSendState.allCases {
            receipt.sendStateRaw = state.rawValue
            XCTAssertFalse(chat.isOutboxEntry(receipt))
            XCTAssertFalse(chat.canManuallyRetryOutboxEntry(receipt))
            XCTAssertEqual(ChatView.seedEntries(sorted: [receipt, visible]).map(\.content), ["用户原话"])
        }
        let context = chat.outgoingContext(
            history: [receipt, visible], text: "继续", quote: nil, sourceQuote: nil)
        XCTAssertEqual(context.map(\.content), ["用户原话", "继续"])
        XCTAssertEqual(receipt.vaultReceiptService, "legacy")
        XCTAssertEqual(receipt.content, "旧版自动回执")
        visible.sendStateRaw = ChatSendState.pending.rawValue
        XCTAssertTrue(chat.isOutboxEntry(visible))
    }

    func testDriveSlotSerialisesSameTurn() {
        let engine = ChatEngine()
        XCTAssertTrue(engine.beginDrive(entryID: "a"))
        XCTAssertFalse(engine.beginDrive(entryID: "a"))
        XCTAssertTrue(engine.beginDrive(entryID: "b"))
        engine.endDrive(entryID: "a")
        XCTAssertTrue(engine.beginDrive(entryID: "a"))
    }

    func testBusySingleSourceIsLedgerInFlight() {
        let threadID = UUID()
        XCTAssertFalse(ChatEngine.isBusy(threadID: threadID, ledger: []))
        let entry = RunLedgerEntry(
            threadID: threadID.uuidString,
            sessionID: "s1", runID: "r1",
            idempotencyKey: "k1",
            userEntryID: UUID().uuidString,
            submittedAt: Date())
        XCTAssertTrue(ChatEngine.isBusy(
            threadID: threadID, ledger: [entry]))
        XCTAssertFalse(ChatEngine.isBusy(
            threadID: UUID(), ledger: [entry]))
    }

    func testWaitingBeforeFirstEventOnlyTracksThisSessionsAdmittedHead() {
        let id = UUID()
        var entry = RunLedgerEntry(threadID: id.uuidString, sessionID: "s", runID: "a", idempotencyKey: "k",
                                   userEntryID: UUID().uuidString, submittedAt: Date())
        XCTAssertEqual(ChatEngine.awaitingResponse(threadID: id, entries: [entry])?.runID, "a")
        XCTAssertNil(ChatEngine.awaitingResponse(threadID: UUID(), entries: [entry]))
        entry.stopRequested = true
        XCTAssertNil(ChatEngine.awaitingResponse(threadID: id, entries: [entry]))
        entry.stopRequested = false
        entry.queueHeld = true
        XCTAssertNil(ChatEngine.awaitingResponse(threadID: id, entries: [entry]))
        entry.queueHeld = false
        entry.runID = nil
        XCTAssertNil(ChatEngine.awaitingResponse(threadID: id, entries: [entry]))
    }

    func testQueuedLocalHeadBehindAutomationRemainsConsumableAndWithdrawable() throws {
        let thread = UUID()
        let now = Date()
        var first = RunLedgerEntry(threadID: thread.uuidString, sessionID: "s", runID: "92", idempotencyKey: "first",
                                   userEntryID: UUID().uuidString, submittedAt: now)
        var second = RunLedgerEntry(threadID: thread.uuidString, sessionID: "s", runID: "93", idempotencyKey: "second",
                                    userEntryID: UUID().uuidString, submittedAt: now.addingTimeInterval(1))
        first.observeAdmission(.queued, for: "92")
        second.observeAdmission(.queued, for: "93")
        let data = try JSONEncoder().encode([second, first])
        let restored = try JSONDecoder().decode([RunLedgerEntry].self, from: data)
        var head = try XCTUnwrap(ChatEngine.awaitingResponse(threadID: thread, entries: restored))
        XCTAssertEqual(head.runID, "92")
        XCTAssertEqual(head.awaitingResponsePhase, .queued)
        XCTAssertEqual(head.awaitingResponseText, L10n.string("排队中"))
        XCTAssertEqual(ChatView.activityPhaseLabel(.queued), head.awaitingResponseText)
        XCTAssertTrue(SingleEntryDelivery.consumerMayDrive(runID: head.runID, queueHeld: head.queueHeld))
        XCTAssertTrue(head.canWithdrawQueuedInput(head: head))
        XCTAssertTrue(second.canWithdrawQueuedInput(head: head))
        head.queueHeld = true
        XCTAssertNil(ChatEngine.awaitingResponse(threadID: thread, entries: [head, second]))
        head.queueHeld = false
        head.observeAdmission(.started, for: "92")
        XCTAssertEqual(head.awaitingResponsePhase, .running)
        XCTAssertEqual(head.awaitingResponseText, L10n.string("处理中"))
        XCTAssertFalse(head.canWithdrawQueuedInput(head: head))
        XCTAssertEqual(second.admissionStatus, .queued)
        XCTAssertEqual(ChatEngine.awaitingResponse(threadID: thread, entries: [second])?.runID, "93")
    }

    func testLiveStartCannotBeUndoneByLateQueuedReceiptOrAnotherSession() throws {
        var entry = RunLedgerEntry(threadID: UUID().uuidString, sessionID: "s", runID: "92",
                                   idempotencyKey: "first", userEntryID: UUID().uuidString, submittedAt: Date())
        func event(_ type: String, session: String = "s", admission: String = "92") throws -> CanonicalLiveEvent {
            try XCTUnwrap(CanonicalEventParser.parse(["method": "event", "params": [
                "session_id": session, "admission_id": admission, "type": type, "seq": 1,
                "payload": ["running": true]
            ]]))
        }
        entry.observeAdmission(.queued, for: "92")
        let stale = entry
        entry.observeExecution(try event("message.start", admission: "91"))
        entry.observeExecution(try event("message.start", session: "side"))
        entry.observeExecution(try event("session.info"))
        entry.observeAdmission(.started, for: "93")
        entry.observeAdmission(.unknown, for: "92")
        XCTAssertEqual(entry.admissionStatus, .queued)
        entry.observeExecution(try event("message.start"))
        entry.observeAdmission(.queued, for: "92")
        XCTAssertEqual(entry.admissionStatus, .started)
        let ledger = RunLedgerStore(persisted: false)
        ledger.upsert(entry)
        ledger.upsert(stale)
        XCTAssertEqual(ledger.entries.first?.admissionStatus, .started)
        for type in ["reasoning.delta", "message.delta", "tool.start"] {
            var replay = stale
            replay.observeExecution(try event(type))
            XCTAssertEqual(replay.admissionStatus, .started, type)
        }
    }

    func testOlderLedgerWithoutAdmissionStatusStillRecoversFromReceipt() throws {
        let entry = RunLedgerEntry(threadID: UUID().uuidString, sessionID: "s", runID: "92",
                                   idempotencyKey: "first", userEntryID: UUID().uuidString, submittedAt: Date())
        let data = try JSONEncoder().encode(entry)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(raw["admissionStatus"])
        raw["admissionStatus"] = "future"
        let future = try JSONDecoder().decode(RunLedgerEntry.self, from: JSONSerialization.data(withJSONObject: raw))
        XCTAssertNil(future.admissionStatus)
        var restored = try JSONDecoder().decode(RunLedgerEntry.self, from: data)
        XCTAssertNil(restored.admissionStatus)
        XCTAssertFalse(restored.canWithdrawQueuedInput(head: restored))
        let receipt = try XCTUnwrap(CanonicalAdmission.parse(["status": "queued", "admission_id": "92"]))
        restored.observeAdmission(receipt.status, for: receipt.admissionID)
        XCTAssertEqual(restored.awaitingResponsePhase, .queued)
    }

    func testSendingWithPinnedRowReconcilesFailureWithoutResubmission() throws {
        XCTAssertTrue(ChatEngine.requiresRecordedTurnCheck(state: .sending, rowID: 773, failure: nil))
        XCTAssertTrue(ChatEngine.requiresRecordedTurnCheck(state: .pending, rowID: 773, failure: nil))
        XCTAssertTrue(ChatEngine.requiresRecordedTurnCheck(state: .failed, rowID: nil, failure: .sendConflict))
        XCTAssertFalse(ChatEngine.requiresRecordedTurnCheck(state: .failed, rowID: 773, failure: .runGeneric))
        XCTAssertFalse(ChatEngine.requiresRecordedTurnCheck(state: .sending, rowID: nil, failure: nil))
        let history = [
            SessionMessage(id: 771, role: "user", content: "看看", submissionID: "earlier"),
            SessionMessage(id: 772, role: "assistant", content: "上一轮"),
            SessionMessage(id: 773, role: "user", content: "看看", submissionID: "key99"),
            SessionMessage(id: 774, role: "assistant", content: "404", displayKind: "failed_turn"),
            SessionMessage(id: 775, role: "user", content: "看看", submissionID: "later"),
            SessionMessage(id: 776, role: "assistant", content: "下一轮")
        ]
        let match = try XCTUnwrap(ChatEngine.recordedTurn(in: history, submissionID: "key99", rowID: 773))
        XCTAssertEqual(match.rowID, 773)
        XCTAssertTrue(match.result.failed)
        XCTAssertEqual(match.result.failureText, "404")
        XCTAssertNil(match.result.finalText)
        XCTAssertTrue(ChatEngine.recordedTurn(in: history, submissionID: "key99", rowID: nil)?.result.failed == true)
        XCTAssertNil(ChatEngine.recordedTurn(in: history, submissionID: "unrelated", rowID: 773))
        XCTAssertNil(ChatEngine.recordedTurn(in: history, submissionID: "key99", rowID: 775))
        XCTAssertNil(ChatEngine.recordedTurn(in: history, submissionID: "unrelated", rowID: nil))
    }

    func testRecordedTurnRequiresUniqueProofAndDoesNotInventAnAnswer() throws {
        let history = [SessionMessage(id: 773, role: "user", content: "继续")]
        let pinned = try XCTUnwrap(ChatEngine.recordedTurn(in: history, submissionID: "k", rowID: 773))
        XCTAssertFalse(pinned.result.found)
        XCTAssertNil(ChatEngine.recordedTurn(in: history, submissionID: "k", rowID: nil))
        XCTAssertNil(ChatEngine.recordedTurn(in: [], submissionID: "k", rowID: 773))
        let ambiguous = [773, 775].map {
            SessionMessage(id: Double($0), role: "user", content: "继续", submissionID: "k")
        }
        XCTAssertNil(ChatEngine.recordedTurn(in: ambiguous, submissionID: "k", rowID: nil))
        let correction = SessionMessage(id: 773, role: "user", content: "继续", displayKind: "steer", submissionID: "k")
        XCTAssertNil(ChatEngine.recordedTurn(in: [correction], submissionID: "k", rowID: 773))
        let wrongFailure = SessionMessage(id: 774, role: "assistant", content: "404", displayKind: "failed_turn", submissionID: "other")
        XCTAssertNil(ChatEngine.recordedTurn(in: history + [wrongFailure], submissionID: "k", rowID: 773))
    }

    func testSingleRunCannotClaimTheLastAnswerOrFailureWithoutAnAnchor() throws {
        let thread = ChatThread(title: "主聊")
        let user = ChatEntry(role: "user", content: "继续")
        user.clientMessageID = "current"
        thread.entries = [user]
        let entry = RunLedgerEntry(threadID: thread.id.uuidString, sessionID: "s", runID: "92",
                                   idempotencyKey: "current", userEntryID: user.id.uuidString, submittedAt: Date())
        let previous = SessionMessage(id: 701, role: "user", content: "继续",
                                      timestamp: user.createdAt.timeIntervalSince1970)
        let answer = SessionMessage(id: 702, role: "assistant", content: "上次的回答")
        let failure = SessionMessage(id: 703, role: "assistant", content: "404", displayKind: "failed_turn")
        for history in [[previous, answer], [previous, failure]] {
            XCTAssertNil(AppState.recordedRunTurn(thread: thread, entry: entry, messages: history))
        }
        let current = SessionMessage(id: 704, role: "user", content: "继续", submissionID: "current")
        let partial = [previous, answer, current]
        XCTAssertNil(AppState.recordedRunTurn(thread: thread, entry: entry, messages: partial))
        let rows = partial + [SessionMessage(id: 705, role: "assistant", content: "本次的回答")]
        let turn = try XCTUnwrap(AppState.recordedRunTurn(thread: thread, entry: entry, messages: rows))
        XCTAssertEqual(turn.userRowID, 704)
        XCTAssertEqual(turn.finalText, "本次的回答")
    }

    func testRunAcceptsEitherVerifiedRowWithoutSubmissionIDButRejectsConflictingPins() {
        let thread = ChatThread(title: "旁聊")
        let user = ChatEntry(role: "user", content: "继续")
        thread.entries = [user]
        var entry = RunLedgerEntry(threadID: thread.id.uuidString, sessionID: "s", runID: "99",
                                   idempotencyKey: "key99", userEntryID: user.id.uuidString, submittedAt: Date())
        let rows = [
            SessionMessage(id: 773, role: "user", content: "继续"),
            SessionMessage(id: 774, role: "assistant", content: "404", displayKind: "failed_turn"),
            SessionMessage(id: 775, role: "user", content: "继续"),
            SessionMessage(id: 776, role: "assistant", content: "另一轮")
        ]
        entry.userRowID = "773"
        XCTAssertEqual(AppState.recordedRunTurn(thread: thread, entry: entry, messages: rows)?.failureText, "404")
        user.serverRowID = 775
        XCTAssertNil(AppState.recordedRunTurn(thread: thread, entry: entry, messages: rows))
        entry.userRowID = nil
        XCTAssertEqual(AppState.recordedRunTurn(thread: thread, entry: entry, messages: rows)?.finalText, "另一轮")
        user.clientMessageID = "different"
        XCTAssertNil(AppState.recordedRunTurn(thread: thread, entry: entry, messages: rows))
    }

    func testAcceptedWithoutRowRecoversOnlyUniquePendingInItsSession() throws {
        XCTAssertTrue(ChatEngine.requiresRecordedTurnCheck(state: .accepted, rowID: nil, failure: nil))
        XCTAssertTrue(ChatEngine.requiresRecordedTurnCheck(state: .failed, rowID: nil, failure: .sendConflict))
        let entry = RunLedgerEntry(threadID: UUID().uuidString, sessionID: "main", runID: nil,
                                   idempotencyKey: "key92", userEntryID: UUID().uuidString, submittedAt: Date())
        let queued = try XCTUnwrap(CanonicalPendingAdmission.parse([
            "admission_id": "92", "input_id": "key92", "status": "queued"
        ]))
        let automation = try XCTUnwrap(CanonicalPendingAdmission.parse([
            "admission_id": "91", "input_id": "other", "status": "started", "execution_generation": 3
        ]))
        var snapshot = GatewaySyncClient.AttachedSession(
            storedID: "main", runtimeID: "runtime", generation: 3,
            running: true, queueHeld: false, pending: [automation, queued])
        let bound = try XCTUnwrap(ChatEngine.recoveredAdmission(for: entry, snapshot: snapshot))
        XCTAssertEqual(bound.runID, "92")
        XCTAssertEqual(bound.admissionStatus, .queued)
        XCTAssertNil(bound.executionGeneration)
        XCTAssertNil(bound.userRowID)
        XCTAssertEqual(bound.idempotencyKey, entry.idempotencyKey)
        XCTAssertEqual(bound.userEntryID, entry.userEntryID)
        snapshot.storedID = "side"
        XCTAssertNil(ChatEngine.recoveredAdmission(for: entry, snapshot: snapshot))
        snapshot.storedID = "main"
        snapshot.pending.append(queued)
        XCTAssertNil(ChatEngine.recoveredAdmission(for: entry, snapshot: snapshot))
        snapshot.pending = [automation]
        XCTAssertNil(ChatEngine.recoveredAdmission(for: entry, snapshot: snapshot))
    }

    func testRecordedTurnStopsAtDelegationReceiptBeforeAnotherSubmission() throws {
        let history = [
            SessionMessage(id: 637, role: "user", content: "看看", submissionID: "input90"),
            SessionMessage(id: 651, role: "assistant", content: "已分派", submissionID: "input90"),
            SessionMessage(id: 655, role: "user", content: "private", displayKind: "async_delegation_complete"),
            SessionMessage(id: 656, role: "assistant", content: "404", displayKind: "failed_turn", submissionID: "automation91")
        ]
        let match = try XCTUnwrap(ChatEngine.recordedTurn(in: history, submissionID: "input90", rowID: nil))
        XCTAssertEqual(match.rowID, 637)
        XCTAssertTrue(match.hasFollowingTurn)
        XCTAssertTrue(match.result.found)
        XCTAssertFalse(match.result.failed)
        XCTAssertEqual(match.result.finalText, "已分派")
    }

    func testMissingAdmissionStopsAutomaticRechecksAndCanRecoverLater() {
        let engine = ChatEngine()
        defer { engine.reset() }
        let thread = UUID()
        let user = UUID()
        for _ in 0..<3 {
            engine.scheduleRecordedTurnCheck(user, threadID: thread)
            XCTAssertNotNil(engine.outboxWakeAts[thread])
            engine.outboxWakeTasks.removeValue(forKey: thread)?.cancel()
            engine.outboxWakeAts[thread] = nil
        }
        engine.scheduleRecordedTurnCheck(user, threadID: thread)
        XCTAssertNil(engine.outboxWakeAts[thread])
        XCTAssertTrue(ChatEngine.requiresRecordedTurnCheck(state: .accepted, rowID: nil, failure: nil))
        engine.finishRecordedTurnCheck(user)
        engine.scheduleRecordedTurnCheck(user, threadID: thread)
        XCTAssertNotNil(engine.outboxWakeAts[thread])
    }

    func testSceneActivationIsNotCapturedByHost() {
        let engine = ChatEngine()
        for active in [false, true, false, true] {
            engine.setSceneActive(active)
            XCTAssertEqual(engine.sceneIsActive, active)
        }
    }

    func testReplyCompletionHapticWaitsTenSecondsOfVisibleStreaming() {
        let engine = ChatEngine()
        let start = ContinuousClock.now
        engine.setSceneActive(true)
        XCTAssertNil(engine.replyCompletionVisibilityID)
        engine.setChatVisible(true)
        let visibilityID = engine.replyCompletionVisibilityID
        XCTAssertFalse(engine.shouldPlayReplyCompletionHaptic(
            visibilityID: visibilityID, since: start,
            receivedAt: start.advanced(by: .milliseconds(9_999))))
        XCTAssertTrue(engine.shouldPlayReplyCompletionHaptic(
            visibilityID: visibilityID, since: start,
            receivedAt: start.advanced(by: .seconds(10))))
    }

    func testReplyCompletionHapticDiscardsWaitWhenConversationStopsBeingVisible() {
        let engine = ChatEngine()
        let threadID = UUID()
        engine.activeRunThreadID = threadID
        engine.activeRunUserEntryID = "entry"
        engine.setChatVisible(true)
        engine.setSceneActive(true)
        let start = ContinuousClock.now
        let receivedAt = start.advanced(by: .seconds(11))

        let beforeBackground = engine.replyCompletionVisibilityID
        engine.setSceneActive(false)
        engine.setSceneActive(true)
        XCTAssertFalse(engine.shouldPlayReplyCompletionHaptic(
            visibilityID: beforeBackground, since: start, receivedAt: receivedAt))

        let beforeLeavingChat = engine.replyCompletionVisibilityID
        engine.setChatVisible(false)
        engine.setChatVisible(true)
        XCTAssertFalse(engine.shouldPlayReplyCompletionHaptic(
            visibilityID: beforeLeavingChat, since: start, receivedAt: receivedAt))

        let beforeThreadSwitch = engine.replyCompletionVisibilityID
        engine.focusThread(UUID())
        XCTAssertFalse(engine.shouldPlayReplyCompletionHaptic(
            visibilityID: beforeThreadSwitch, since: start, receivedAt: receivedAt))
    }

    func testResetClearsEngineState() {
        let engine = ChatEngine()
        _ = engine.beginDrive(entryID: "a")
        engine.isDrivingRun = true
        engine.activeRunThreadID = UUID()
        engine.reset()
        XCTAssertTrue(engine.beginDrive(entryID: "a"))
        XCTAssertFalse(engine.isDrivingRun)
        XCTAssertNil(engine.activeRunThreadID)
    }
}

extension ChatEngineKernel2Tests {
    func testLateAuthorityFramesCannotReachNextConversation() {
        let engine = ChatEngine(), a = UUID(), b = UUID()
        engine.activeRunThreadID = a
        engine.activeRunUserEntryID = "one"
        let first = engine.foregroundStore
        first.appendTextDelta("A", now: 0)
        engine.focusThread(b)
        XCTAssertFalse(engine.ownsPresentation(threadID: b))
        XCTAssertFalse(engine.ownsPresentation(threadID: nil))
        XCTAssertTrue(engine.foregroundStore.mergedFullText.isEmpty)
        engine.activeRunThreadID = b
        engine.activeRunUserEntryID = "two"
        engine.foregroundStore.appendTextDelta("B", now: 1)
        first.appendTextDelta(" delayed", now: 2)
        XCTAssertTrue(engine.ownsPresentation(threadID: b, entryID: "two"))
        XCTAssertFalse(engine.ownsPresentation(threadID: b, entryID: "one"))
        XCTAssertEqual(engine.foregroundStore.mergedFullText, "B")
        engine.focusThread(a)
        XCTAssertTrue(engine.foregroundStore.mergedFullText.isEmpty)
        XCTAssertFalse(engine.foregroundStore === first)
    }

    func testPickedMovieRejectsOversizedFileBeforeLoadingIt() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2, 3]).write(to: url)
        XCTAssertEqual(try ChatPickedMovie.read(from: url).data, Data([1, 2, 3]))
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(FileIntake.maxFileBytes) + 1)
        try file.close()
        XCTAssertNil(try ChatPickedMovie.read(from: url).data)
    }

    func testNewFilesAlongsideAnExistingRemoteReceipt() {
        let entry = ChatEntry(role: "user", content: "review")
        entry.setPendingFiles(1, retaining: ["old.txt"])
        XCTAssertEqual(entry.pendingFileCount, 1)
        XCTAssertEqual(entry.remoteFilePaths, ["old.txt"])
        entry.setPendingFiles(0, retaining: ["old.txt", "new.txt"])
        XCTAssertEqual(entry.remoteFilePaths, ["old.txt", "new.txt"])
        XCTAssertEqual(entry.pendingFileCount, 0)
    }

    func testSeedOnlyIncludesConfirmedHistoryPriorToTarget() {
        let rows = ["prior", "upload", "target", "later"].map { ChatEntry(role: "user", content: $0) }
        rows[1].sendStateRaw = ChatSendState.uploading.rawValue
        let seed = ChatView.seedEntries(sorted: rows, excluding: rows[2].id)
        XCTAssertEqual(seed.map(\.content), ["prior"])
    }

    func testReleaseOnlyClearsTheCorrectDrive() {
        let engine = ChatEngine()
        XCTAssertTrue(engine.beginDrive(entryID: "old"))
        XCTAssertTrue(engine.beginDrive(entryID: "new"))
        engine.endDrive(entryID: "old")
        XCTAssertTrue(engine.isDriving(entryID: "new"))
    }

    func testStopIsScopedToSelectedConversation() {
        let engine = ChatEngine(), a = UUID(), b = UUID()
        engine.stopOrders[a, default: StopOrderMachine()].beginStop()
        XCTAssertTrue(engine.stopOrders[a]!.isVoided(sendEpoch: 0))
        XCTAssertFalse(engine.stopOrders[b, default: StopOrderMachine()].isVoided(sendEpoch: 0))
    }
}
