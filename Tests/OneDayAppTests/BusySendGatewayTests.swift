import XCTest
import SwiftData
import OneDayCore
@testable import OneDayApp

@MainActor
final class BusySendGatewayTests: XCTestCase {
    private var retryMount = SwiftDataTestMount()

    func testManualRunRetryPreservesServerIdentityAndOnlyNewAttemptResumes() throws {
        let schema = Schema([ChatThread.self, ChatEntry.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        retryMount.retain(container)
        let context = container.mainContext
        let thread = ChatThread()
        context.insert(thread)
        let quote = MessageQuote(role: "assistant", content: "引用")
        let old = ChatEntry(role: "user", content: "再试一次", thread: thread, quote: quote)
        context.insert(old)
        old.turnOwnerID = old.id
        old.clientMessageID = "original"
        old.serverRowID = 773
        old.markSendState(.failed, in: context, save: false)
        XCTAssertTrue(ChatView.confirmedRunFailure(old, kind: .runService))
        let fresh = ChatEntry(role: "user", content: old.content, thread: thread, quote: old.quote)
        context.insert(fresh)
        fresh.turnOwnerID = fresh.id
        fresh.markSendState(.queued, in: context, save: false)
        ChatView.stageRunRetry(original: old, attempt: fresh, in: context)
        try context.save()

        let reopened = ModelContext(container)
        let rows = try reopened.fetch(FetchDescriptor<ChatEntry>())
        XCTAssertEqual(rows.count, 2)
        let accepted = try XCTUnwrap(rows.first { $0.id == old.id })
        XCTAssertEqual(accepted.serverRowID, 773)
        XCTAssertEqual(accepted.clientMessageID, "original")
        XCTAssertEqual(accepted.sendState, .delivered)
        XCTAssertFalse(accepted.sendFailed)
        XCTAssertFalse(ChatView.confirmedRunFailure(accepted, kind: .runService))
        let resumed = try XCTUnwrap(rows.first { $0.sendState?.mayAutoResume == true })
        XCTAssertEqual(resumed.id, fresh.id)
        XCTAssertNotEqual(try XCTUnwrap(resumed.clientMessageID), "original")
        XCTAssertNil(resumed.serverRowID)
        XCTAssertEqual(resumed.turnOwnerID, fresh.id)
        XCTAssertEqual(resumed.quote, quote)
        XCTAssertEqual(resumed.thread?.id, thread.id)
    }

    func testManualRunRetryRejectsUncertainResultsAndSteers() {
        let entry = ChatEntry(role: "user", content: "原消息")
        entry.sendFailed = true
        XCTAssertTrue(ChatView.confirmedRunFailure(entry, kind: .runInterrupted))
        for kind in [SendFailureKind.runResultLost, .sendConflict, .transportInterrupted, .unknown] {
            XCTAssertFalse(ChatView.confirmedRunFailure(entry, kind: kind))
        }
        XCTAssertFalse(ChatView.confirmedRunFailure(entry, kind: nil))
        entry.turnPartRole = "steer"
        XCTAssertFalse(ChatView.confirmedRunFailure(entry, kind: .runTimeout))
    }

    func testManualRunRetryNeverSilentlyDropsAttachments() {
        let pending = ChatEntry(role: "user", content: "带附件")
        XCTAssertFalse(ChatView.requiresAttachmentReselection(pending))
        pending.setPendingFiles(1)
        for entry in [
            pending, ChatEntry(role: "user", content: "", imageData: Data([1])),
            ChatEntry(role: "user", content: "", remoteImagePaths: ["image.jpg"]),
            ChatEntry(role: "user", content: "带附件", remoteFilePaths: ["report.pdf"])
        ] {
            XCTAssertTrue(ChatView.requiresAttachmentReselection(entry))
        }
    }

    func testQuietComposerDoesNotReserveSpaceForSyncOrSuccessfulCorrections() {
        let thread = ChatThread()
        thread.historyUnsynced = true
        thread.seedSyncState = .importing
        let correction = ChatEntry(role: "user", content: "改成一句")
        correction.turnPartRole = "steer"
        correction.sendStateRaw = ChatSendState.delivered.rawValue
        thread.entries = [correction]
        XCTAssertFalse(correction.startsChatTurn)
        XCTAssertNil(ComposerQueueNotice.visible(held: false, ready: true, entries: thread.entries))
        XCTAssertNil(ComposerQueueNotice.visible(held: false, ready: false, entries: thread.entries))
        XCTAssertEqual(ComposerQueueNotice.visible(held: true, ready: true, entries: thread.entries), .paused)
    }

    func testReconnectOnlyCountsMessagesThatCanActuallyBeSent() {
        let queued = ChatEntry(role: "user", content: "下一条")
        queued.sendStateRaw = ChatSendState.queued.rawValue
        let unknown = ChatEntry(role: "user", content: "待核对")
        unknown.sendStateRaw = ChatSendState.pending.rawValue
        let failed = ChatEntry(role: "user", content: "未发送")
        failed.sendFailed = true
        let entries = [queued, unknown, failed]
        BusyModeStore.setSteerUnknown(true, for: unknown.id)
        defer { BusyModeStore.setSteerUnknown(false, for: unknown.id) }
        XCTAssertEqual(ComposerQueueNotice.visible(held: false, ready: false, entries: entries), .reconnecting(1))
        XCTAssertNil(ComposerQueueNotice.visible(held: false, ready: true, entries: entries))
        XCTAssertEqual(ComposerQueueNotice.visible(held: true, ready: false, entries: entries), .paused)
    }

    func testUnknownSavedModeCannotRedirectOrStopAnExistingTurn() throws {
        let suite = "BusySendGatewayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = UUID()
        defaults.set([old.uuidString: "interrupt"], forKey: "busyMode.entryModes")
        XCTAssertEqual(BusyModeStore.entryMode(old, defaults: defaults), .queue)
        XCTAssertNil(BusyModeStore.entryMode(UUID(), defaults: defaults))
    }

    func testGlobalCronChangeUsesTheSharedGatewayAndDoesNotEnterChat() {
        let gateway = GatewaySyncClient()
        var refreshes = 0
        gateway.onCronRefresh = { signal in
            XCTAssertEqual(signal, .changed)
            refreshes += 1
        }
        gateway.onCanonicalEvent = { _ in XCTFail("Global change leaked into a conversation") }
        gateway.ingestFrameForTesting(["method": "event", "params": ["type": "cron.changed"]])
        XCTAssertEqual(refreshes, 1)
        gateway.onCronRefresh = nil
        gateway.ingestFrameForTesting(["method": "event", "params": ["type": "cron.changed"]])
        XCTAssertEqual(refreshes, 1)
    }

    func testWriteBoundaryOnlyJournalsTheActualSubmissionAndSurvivesAColdStart() async throws {
        let gateway = GatewaySyncClient()
        var journal = RunLedgerEntry(threadID: UUID().uuidString, sessionID: "stored", runID: nil,
            idempotencyKey: "ours", userEntryID: UUID().uuidString, submittedAt: Date())
        var received = 0
        gateway.rpcResponderOverride = { method, _ in
            if method == "session.resume" { return .unknown }
            XCTFail("A failed attach must not send")
            return .unknown
        }
        _ = await gateway.submit(storedSessionID: "stored", submissionID: "ours", text: "hi",
                                 beforeWrite: { journal.awaitingSubmitReceipt = true; return true })
        XCTAssertFalse(journal.awaitingSubmitReceipt)
        gateway.rpcResponderOverride = { method, _ in
            if method == "session.resume" { return .result(["session_id": "runtime", "stored_session_id": "stored"]) }
            XCTAssertEqual(method, "prompt.submit")
            XCTAssertTrue(journal.awaitingSubmitReceipt)
            received += 1
            return .unknown
        }
        _ = await gateway.submit(storedSessionID: "stored", submissionID: "ours", text: "hi", beforeWrite: { false })
        XCTAssertEqual(received, 0)
        _ = await gateway.submit(storedSessionID: "stored", submissionID: "ours", text: "hi",
                                 beforeWrite: { journal.awaitingSubmitReceipt = true; return true })
        XCTAssertEqual(received, 1)
        let restored = try JSONDecoder().decode(RunLedgerEntry.self, from: JSONEncoder().encode(journal))
        XCTAssertTrue(restored.awaitingSubmitReceipt)
        XCTAssertNil(restored.runID)
    }

    /// 保活直发：绑过零 resume——连发五轮只有首轮
    /// session.resume，后四轮直接 prompt.submit 写帧。
    func testBoundSessionSubmitsFiveRoundsWithSingleResume() async {
        let gateway = GatewaySyncClient()
        var resumes = 0
        var submits = 0
        gateway.rpcResponderOverride = { method, _ in
            switch method {
            case "session.resume":
                resumes += 1
                return .result(["session_id": "runtime",
                                "stored_session_id": "stored"])
            case "prompt.submit":
                submits += 1
                return .result(["submission_id": "s\(submits)",
                                "admission_id": "a\(submits)",
                                "status": "started"])
            default:
                XCTFail(method); return .unknown
            }
        }
        for round in 1...5 {
            let outcome = await gateway.submit(
                storedSessionID: "stored",
                submissionID: "s\(round)", text: "hi")
            guard case .admission = outcome else {
                return XCTFail("round \(round) not admitted")
            }
        }
        XCTAssertEqual(resumes, 1)
        XCTAssertEqual(submits, 5)
    }

    func testWrongSubmissionOrAdmissionCannotConfirmDelivery() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { method, params in
            switch method {
            case "session.resume": return .result(["session_id": "live", "stored_session_id": "stored"])
            case "prompt.receipt": return .result(["admission_id": "another", "status": "completed",
                                                  "output": "another conversation"])
            case "prompt.submit": return .result(["submission_id": "another", "admission_id": "other",
                                                 "status": "started"])
            default: XCTFail(method); return .unknown
            }
        }
        let outcome = await gateway.submit(storedSessionID: "stored", submissionID: "my-input", text: "hello")
        guard case .unknown = outcome else { return XCTFail("Wrong input confirmed") }
        let receipt = await gateway.receipt(storedSessionID: "stored", admissionID: "my-admission")
        XCTAssertNil(receipt)
    }

    func testMissingMainRepairsOnlyUnusedDraftAndNeverSubmitsWhileResolving() async {
        for (reason, empty, repairs) in [
            ("not_found", true, true), ("4007", true, true), ("session_not_found", true, true),
            ("not_found", false, false), ("permission_denied", true, false), ("unknown", true, false)
        ] {
            let gateway = GatewaySyncClient()
            var methods: [String] = []
            gateway.rpcResponderOverride = { method, params in
                methods.append(method)
                switch method {
                case "session.resume":
                    if reason == "unknown" { return .unknown }
                    return .refused(.init(code: reason, message: reason))
                case "session.create":
                    XCTAssertEqual(params["request_id"] as? String, "main-local")
                    XCTAssertNil(params["title"])
                    return .result(["session_id": "live", "stored_session_id": "local-fixed"])
                default: XCTFail(method); return .unknown
                }
            }
            let outcome = await gateway.attachMainDraft(storedID: "local-gone", requestID: "main-local",
                                                        stillEmpty: { empty })
            if case .attached(let session) = outcome {
                XCTAssertTrue(repairs)
                XCTAssertEqual(session.storedID, "local-fixed")
            } else {
                XCTAssertFalse(repairs)
            }
            XCTAssertEqual(methods, repairs ? ["session.resume", "session.create"] : ["session.resume"])
        }
    }

    func testBackgroundDispatchCarriesOnlyProgressFields() throws {
        let raw: [String: Any] = ["status": "dispatched", "mode": "background", "count": 3,
            "goals": ["a","b","c"], "subagent_ids": ["one","two","three"],
            "live_transcripts": ["/private/foo"], "control_hint": "private"]
        let e = CanonicalEventParser.parse(["method": "event", "params": [
            "type": "tool.complete", "session_id": "s",
            "payload": ["tool_id": "child", "tool_name": "delegate_task", "result": raw] as [String: Any]
        ] as [String: Any]])
        guard case .toolCompleted(let id, let name, let preview, _) = e?.envelope?.event else {
            return XCTFail("Missing dispatch")
        }
        XCTAssertFalse(preview.contains("private"))
        let card = ToolCard(id: id, toolName: name, category: ToolCardClassifier.category(forToolName: name),
                            title: "分身", summary: "", result: preview, resultFailed: false)
        let dispatch = try XCTUnwrap(SubagentDelegationParser.parse(from: card))
        XCTAssertEqual(dispatch.dispatchedCount, 3)
        XCTAssertEqual(dispatch.state, .dispatched)
    }

    func testRuntimeCannotBeReboundToAnotherStoredSession() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { _, _ in .result(["session_id": "live"]) }
        let first = await gateway.attach(storedSessionID: "main")
        let second = await gateway.attach(storedSessionID: "side")
        XCTAssertEqual(first?.storedID, "main")
        XCTAssertNil(second)
    }

    func testRejectedResumeNeverReleasesHeldQueue() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { method, _ in
            method == "session.resume" ? .result(["session_id": "live", "queue_held": true])
                : .result(["status": "rejected"])
        }
        let resumed = await gateway.resumeQueue(storedSessionID: "stored")
        XCTAssertFalse(resumed)
    }

    func testResumeNeedsAffirmativeQueueState() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { method, _ in
            XCTAssertEqual(method, "session.resume")
            return .result(["session_id": "runtime"])
        }
        let released = await gateway.resumeQueue(storedSessionID: "s")
        XCTAssertFalse(released)
    }

    func testUpgradeDoesNotResubmitUnconfirmedPriorDelivery() throws {
        let suite = "BusySendGatewayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = UUID(), b = UUID()
        defaults.set("authority", forKey: "chat.pendingTransport." + a.uuidString)
        defaults.set("previous", forKey: "chat.pendingTransport." + b.uuidString)
        let restored = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertTrue(BusyModeStore.hasUnverifiedPreviousDelivery(b, defaults: restored))
        BusyModeStore.clearEntryMode(b, defaults: restored)
        XCTAssertFalse(BusyModeStore.hasUnverifiedPreviousDelivery(a, defaults: restored))
        XCTAssertFalse(BusyModeStore.hasUnverifiedPreviousDelivery(b, defaults: restored))
    }

    func testUnsettledMessagesKeepIntentAndUnknownReceiptsPastThreeHundred() throws {
        let suite = "BusySendGatewayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ids = (0..<302).map { _ in UUID() }
        for id in ids {
            BusyModeStore.setEntryMode(.queue, for: id, defaults: defaults)
            BusyModeStore.setSteerUnknown(true, for: id, defaults: defaults)
        }
        let restored = try XCTUnwrap(UserDefaults(suiteName: suite))
        for id in ids {
            XCTAssertEqual(BusyModeStore.entryMode(id, defaults: restored), .queue)
            XCTAssertTrue(BusyModeStore.isSteerUnknown(id, defaults: restored))
        }
        BusyModeStore.clearEntryMode(ids[0], defaults: restored)
        XCTAssertNil(BusyModeStore.entryMode(ids[0], defaults: restored))
        XCTAssertTrue(BusyModeStore.isSteerUnknown(ids[0], defaults: restored))
        BusyModeStore.setSteerUnknown(false, for: ids[0], defaults: restored)
        XCTAssertFalse(BusyModeStore.isSteerUnknown(ids[0], defaults: restored))
        XCTAssertEqual(BusyModeStore.entryMode(ids[1], defaults: restored), .queue)
        XCTAssertTrue(BusyModeStore.isSteerUnknown(ids[1], defaults: restored))
    }

    func testUnconfirmedCorrectionDoesNotBlockAnotherMessage() {
        let store = TurnStateStore(persisted: false)
        let first = UUID(), next = UUID()
        store.holdUnconfirmedSteer(entryID: first)
        let policy = TurnRetryPolicy.decision(state: .pending, record: store.record(for: first), now: Date())
        XCTAssertEqual(policy, .manualOnly)
        XCTAssertEqual(SubmissionLane.decision(entries: [
            .init(entryID: first, manualOnly: policy == .manualOnly, awaitingSubmission: true),
            .init(entryID: next, awaitingSubmission: true)
        ]), .submit(next))
        XCTAssertNil(store.record(for: first)?.lastFailureKind)
    }

    private func verify(
        _ first: GatewaySyncClient.RPCOutcome,
        expected: GatewaySyncClient.SteerOutcome,
        second: GatewaySyncClient.RPCOutcome? = nil, nextID: String? = nil,
        nextGeneration: Int? = nil, stopped: Bool = false
    ) async {
        let gateway = GatewaySyncClient()
        var methods: [String] = []
        let pending: [String: Any] = ["admission_id": "r", "input_id": "submission",
                                     "status": "started", "execution_generation": 7]
        gateway.rpcResponderOverride = { method, params in
            methods.append(method)
            if method == "session.resume" {
                var row = pending
                if let nextID { row["admission_id"] = nextID }
                row["execution_generation"] = nextGeneration ?? 7
                return .result(["session_id": "runtime", "stored_session_id": "stored", "running": true,
                                "execution_generation": nextGeneration ?? 7, "pending": [row]])
            }
            XCTAssertEqual(params["execution_generation"] as? Int, 7)
            XCTAssertEqual(params["session_id"] as? String, "runtime")
            XCTAssertEqual(params["text"] as? String, "补充文字")
            return method == "session.redirect" ? first : second ?? .unknown
        }
        let session = GatewaySyncClient.AttachedSession(
            storedID: "stored", runtimeID: "runtime", generation: 7,
            running: true, queueHeld: false,
            pending: [CanonicalPendingAdmission.parse(pending)!], lastSequence: nil)
        var run = RunLedgerEntry(threadID: "thread", sessionID: "stored", runID: "r",
                                 idempotencyKey: "submission", userEntryID: "u", submittedAt: .distantPast)
        run.executionGeneration = 7
        let result = await gateway.steer(session: session, text: "补充文字", target: run) {
            var current = run
            current.stopRequested = stopped
            return current
        }
        XCTAssertEqual(result, expected)
        var expectedMethods = ["session.redirect"]
        if second != nil || nextID != nil || nextGeneration != nil || stopped {
            expectedMethods.append("session.resume")
        }
        if second != nil { expectedMethods.append("session.steer") }
        XCTAssertEqual(methods, expectedMethods)
    }

    private func reply(_ status: String, undelivered: Bool = false) -> GatewaySyncClient.RPCOutcome {
        var result: [String: Any] = ["status": status, "text": "补充文字", "execution_generation": 7]
        if undelivered { result["delivered"] = false }
        return .result(result)
    }

    func testRedirectAndNextTurnAreDifferent() async {
        await verify(reply("redirected"), expected: .absorbed)
        await verify(reply("queued"), expected: .nextTurn)
        await verify(.result(["voice_stopped": true]), expected: .voiceStopped)
    }

    func testOnlyExplicitNonDeliveryCanLatchOnTheSameGeneration() async {
        let refused = reply("rejected", undelivered: true)
        await verify(refused, expected: .pendingStep, second: reply("queued"))
        await verify(refused, expected: .unknown, second: .unknown)
        await verify(refused, expected: .unknown, second: reply("rejected"))
        await verify(refused, expected: .notAbsorbed, second: refused)
        await verify(refused, expected: .notAbsorbed, nextID: "new")
        await verify(refused, expected: .notAbsorbed, nextGeneration: 8)
        await verify(refused, expected: .notAbsorbed, stopped: true)
    }

    func testAmbiguousRepliesDoNotTriggerAnotherDelivery() async {
        await verify(.unknown, expected: .unknown)
        await verify(reply("rejected"), expected: .unknown)
        await verify(.result(["status": "rejected", "delivered": false]), expected: .unknown)
        await verify(.result(["status": "redirected", "execution_generation": 8, "text": "补充文字"]),
                     expected: .unknown)
    }

    func testUnsupportedRedirectNeverChangesTransport() async {
        await verify(.refused(.init(code: "-32601", message: "unsupported")), expected: .unknown)
        await verify(.refused(.init(code: "stale_generation", message: "expired")), expected: .notAbsorbed)
    }

    func testInterruptRejectsAnotherGenerationAnotherRunAndQueuedTargets() async {
        let gateway = GatewaySyncClient()
        var pendingID = "r"
        var pendingGeneration = 7
        var status = "started"
        var steering = false
        var calls = 0
        gateway.rpcResponderOverride = { method, params in
            calls += 1
            guard method == "session.resume" else {
                XCTFail("Unexpected interrupt on a stale or ambiguous turn")
                return .unknown
            }
            XCTAssertEqual(params["session_id"] as? String, "stored")
            return .result([
                "session_id": "runtime", "running": true, "execution_generation": 7,
                "pending": [["admission_id": pendingID, "execution_generation": pendingGeneration,
                             "status": status, "steering": steering]],
            ])
        }
        let missing = await gateway.interrupt(storedSessionID: "stored", generation: 7, admissionID: nil)
        XCTAssertFalse(missing)
        XCTAssertEqual(calls, 0)
        let stale = await gateway.interrupt(storedSessionID: "stored", generation: 6, admissionID: "r")
        XCTAssertFalse(stale)
        pendingID = "newer"
        let replaced = await gateway.interrupt(storedSessionID: "stored", generation: 7, admissionID: "r")
        XCTAssertFalse(replaced)
        pendingID = "r"
        pendingGeneration = 6
        let mismatch = await gateway.interrupt(storedSessionID: "stored", generation: nil, admissionID: "r")
        XCTAssertFalse(mismatch)
        pendingGeneration = 7
        status = "queued"
        let queued = await gateway.interrupt(storedSessionID: "stored", generation: 7, admissionID: "r")
        XCTAssertFalse(queued)
        status = "started"
        steering = true
        let transferring = await gateway.interrupt(storedSessionID: "stored", generation: 7, admissionID: "r")
        XCTAssertFalse(transferring)
        XCTAssertEqual(calls, 5)
    }

    func testInterruptSendsQueueHoldOnlyWhenSupportedAndRequested() async {
        for (supported, requested) in [(false, true), (true, true), (true, false)] {
            let gateway = GatewaySyncClient()
            var methods: [String] = []
            gateway.rpcResponderOverride = { method, params in
                methods.append(method)
                if method == "session.resume" {
                    var snapshot: [String: Any] = [
                        "session_id": "runtime", "running": true, "execution_generation": 7,
                        "pending": [["admission_id": "r", "status": "started"]],
                    ]
                    if supported { snapshot["queue_held"] = false }
                    return .result(snapshot)
                }
                XCTAssertEqual(method, "session.interrupt")
                XCTAssertEqual(params["session_id"] as? String, "runtime")
                XCTAssertEqual(params["execution_generation"] as? Int, 7)
                if supported && requested { XCTAssertEqual(params["hold_queue"] as? Bool, true) }
                else { XCTAssertNil(params["hold_queue"]) }
                return .result(["status": "interrupted"])
            }
            let stopped = await gateway.interrupt(
                storedSessionID: "stored", generation: 7, admissionID: "r", holdQueue: requested)
            XCTAssertTrue(stopped)
            XCTAssertEqual(methods, ["session.resume", "session.interrupt"])
        }
    }

    func testResumeQueueNeedsAcknowledgementOrVerifiedRelease() async {
        let cases: [(Bool, GatewaySyncClient.RPCOutcome, Bool?, Bool)] = [
            (false, .unknown, nil, true), // released on another device
            (true, .result(["status": "resumed"]), nil, true),
            (true, .unknown, false, true),
            (true, .unknown, true, false),
            (true, .refused(.init(code: "permission_denied", message: "denied")), true, false),
            (true, .unknown, nil, false),
        ]
        for (held, receipt, after, expected) in cases {
            let gateway = GatewaySyncClient()
            var methods: [String] = []
            gateway.rpcResponderOverride = { method, params in
                methods.append(method)
                if method == "session.resume" {
                    XCTAssertEqual(params["session_id"] as? String, "stored")
                    guard let isHeld = methods.count == 1 ? held : after else { return .unknown }
                    return .result(["session_id": "runtime", "queue_held": isHeld])
                }
                XCTAssertEqual(method, "prompt.resume_queue")
                XCTAssertEqual(params["session_id"] as? String, "runtime")
                return receipt
            }
            let resumed = await gateway.resumeQueue(storedSessionID: "stored")
            XCTAssertEqual(resumed, expected)
            var expectedMethods = ["session.resume"]
            if held {
                expectedMethods.append("prompt.resume_queue")
                switch receipt {
                case .result: break
                case .unknown, .refused: expectedMethods.append("session.resume")
                }
            }
            XCTAssertEqual(methods, expectedMethods)
        }
    }

    func testAmbiguousResumeWithoutQueueStateDoesNotReleaseLocalRows() async {
        let gateway = GatewaySyncClient()
        var methods: [String] = []
        gateway.rpcResponderOverride = { method, _ in
            methods.append(method)
            if method == "prompt.resume_queue" { return .unknown }
            if methods.count == 1 { return .result(["session_id": "runtime", "queue_held": true]) }
            return .result(["session_id": "runtime"])
        }
        let resumed = await gateway.resumeQueue(storedSessionID: "stored")
        XCTAssertFalse(resumed)
        XCTAssertEqual(methods, ["session.resume", "prompt.resume_queue", "session.resume"])
    }

    func testOpeningChatAndSendingShareOneResumePerSession() async {
        let gateway = GatewaySyncClient()
        var calls: [String: Int] = [:]
        gateway.rpcResponderOverride = { method, params in
            XCTAssertEqual(method, "session.resume")
            guard let id = params["session_id"] as? String else { return .unknown }
            calls[id, default: 0] += 1
            await Task.yield()
            return .result(["session_id": id, "stored_session_id": id, "info": ["model": id]])
        }
        let first = Task { await gateway.attach(storedSessionID: "a") }
        let second = Task { await gateway.attach(storedSessionID: "a") }
        let separate = Task { await gateway.attach(storedSessionID: "b") }
        let (a, b, c) = await (first.value, second.value, separate.value)
        XCTAssertEqual(a?.storedID, "a")
        XCTAssertEqual(a, b)
        XCTAssertEqual(c?.storedID, "b")
        XCTAssertEqual(calls, ["a": 1, "b": 1])
        _ = await gateway.refreshSnapshot(storedSessionID: "a")
        XCTAssertEqual(calls["a"], 2)
    }

    func testOnlyInteractiveChatsWithoutAModelFollowProfile() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { method, params in
            XCTAssertEqual(method, "session.create")
            let key = params["request_id"] as? String
            XCTAssertEqual(params["follow_profile_config"] as? Bool, key == "new" ? true : nil)
            return .result(["session_id": "runtime", "stored_session_id": "stored",
                            "info": ["model": "deepseek-flash"]])
        }
        _ = await gateway.createCanonicalSession(title: nil, model: nil, provider: nil, requestID: "new")
        XCTAssertEqual(gateway.sessionDefaultModel(storedSessionID: "stored"), "deepseek-flash")
        XCTAssertNil(gateway.sessionDefaultModel(storedSessionID: "other"))
        _ = await gateway.createCanonicalSession(title: nil, model: "chosen", provider: "p", requestID: "fixed")
        _ = await gateway.createCanonicalSession(title: nil, model: nil, provider: nil, requestID: "worker", hidden: true)
        gateway.stop()
        XCTAssertNil(gateway.sessionDefaultModel(storedSessionID: "stored"))
    }

    func testCreateKeepsStableRequestIDWhenFirstReceiptWasLost() async {
        let gateway = GatewaySyncClient()
        let id = UUID().uuidString
        var sent: [String] = []
        gateway.rpcResponderOverride = { method, params in
            XCTAssertEqual(method, "session.create")
            XCTAssertEqual(params["source"] as? String, "gui")
            sent.append(params["request_id"] as? String ?? "")
            if sent.count == 1 { return .unknown }
            return .result(["session_id": "runtime", "stored_session_id": "stored"])
        }
        let missing = await gateway.createCanonicalSession(title: nil, model: nil, provider: nil, requestID: "")
        XCTAssertNil(missing)
        let lost = await gateway.createCanonicalSession(title: nil, model: nil, provider: nil, requestID: id)
        XCTAssertNil(lost)
        let accepted = await gateway.createCanonicalSession(title: nil, model: nil, provider: nil, requestID: id)
        XCTAssertEqual(accepted?.storedID, "stored")
        XCTAssertEqual(gateway.attachedSession(storedSessionID: "stored")?.runtimeID, "runtime")
        XCTAssertEqual(sent, [id, id])
    }

    func testStoppedGatewayCannotRestartOnForegroundOrNetworkRecovery() throws {
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://logout-\(UUID().uuidString).invalid"))
        let gateway = GatewaySyncClient()
        let prefix = "gatewayWatermarks.\(config.canonicalAddress)."
        let defaults = UserDefaults.standard
        let account = UUID().uuidString
        let oldKey = prefix + account
        let unscoped = prefix + ".repairs"
        defer {
            gateway.stop()
            defaults.removeObject(forKey: oldKey)
            defaults.removeObject(forKey: oldKey + ".repairs")
            defaults.removeObject(forKey: unscoped)
        }
        // Starting a loop loads the pending repairs synchronously, before any
        // ticket is issued. A legacy unscoped repair must never be adopted.
        defaults.set(["legacy"], forKey: unscoped)
        gateway.start(config: config, accountID: account) { throw CancellationError() }
        gateway.requestSnapshot("s", mark: .init(seq: 8, epoch: "old"))
        let ticket = try XCTUnwrap(gateway.snapshotTicket(for: "s"))
        XCTAssertTrue(gateway.snapshotPersisted("s", ticket: ticket))
        gateway.stop()
        XCTAssertEqual(gateway.replayEpoch(for: "s"), "")
        gateway.handlePathChange(.lost)
        gateway.handlePathChange(.restored)
        XCTAssertNil(gateway.snapshotTicket(for: "legacy"))
        gateway.stop()
        gateway.enterForeground()
        XCTAssertNil(gateway.snapshotTicket(for: "legacy"))

        gateway.start(config: config, accountID: account) { throw CancellationError() }
        XCTAssertEqual(gateway.replayEpoch(for: "s"), "old")
    }

    func testOutstandingSnapshotSurvivesRestartAndRejectsStaleTicketsAcrossAccounts() throws {
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://repair-\(UUID().uuidString).invalid"))
        let account = UUID().uuidString
        let key = "gatewayWatermarks.\(config.canonicalAddress).\(account)"
        let defaults = UserDefaults.standard
        defer {
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: key + ".repairs")
        }
        // Synchronous on MainActor: stop before the scheduled loop can run, with no credential.
        let gateway = GatewaySyncClient()
        defer { gateway.stop() }
        gateway.start(config: config, accountID: account) { throw CancellationError() }
        gateway.requestSnapshot("s", mark: .init(seq: 8, epoch: "e"))
        let retired = try XCTUnwrap(gateway.snapshotTicket(for: "s"))
        gateway.requestSnapshot("s", mark: .init(seq: 10, epoch: "e"))
        let pending = try XCTUnwrap(gateway.snapshotTicket(for: "s"))
        XCTAssertNotEqual(pending, retired)
        XCTAssertFalse(gateway.snapshotPersisted("s", ticket: retired))
        XCTAssertEqual(gateway.snapshotTicket(for: "s"), pending)
        XCTAssertEqual(defaults.stringArray(forKey: key + ".repairs"), ["s"])
        gateway.stop()
        gateway.start(config: config, accountID: "other") { throw CancellationError() }
        XCTAssertNil(gateway.snapshotTicket(for: "s"))
        XCTAssertFalse(gateway.snapshotPersisted("s", ticket: pending))
        gateway.stop()
        gateway.start(config: config, accountID: account) { throw CancellationError() }
        let current = try XCTUnwrap(gateway.snapshotTicket(for: "s"))
        XCTAssertNotEqual(current, pending)
        XCTAssertFalse(gateway.snapshotPersisted("s", ticket: pending))
        XCTAssertTrue(gateway.snapshotPersisted("s", ticket: current))
        XCTAssertNil(gateway.snapshotTicket(for: "s"))
        XCTAssertTrue(defaults.stringArray(forKey: key + ".repairs")?.isEmpty ?? true)
        XCTAssertFalse(gateway.snapshotPersisted("s", ticket: current))
        gateway.requestSnapshot("s", mark: .init(seq: 14, epoch: "e"))
        let latest = try XCTUnwrap(gateway.snapshotTicket(for: "s"))
        XCTAssertFalse(gateway.snapshotPersisted("s", ticket: current))
        XCTAssertTrue(gateway.snapshotPersisted("s", ticket: latest))
        let raw = try XCTUnwrap(defaults.data(forKey: key))
        let book = try JSONDecoder().decode(GatewayWatermarkBook.self, from: raw)
        XCTAssertEqual(book.marks["s"], .init(seq: 14, epoch: "e"))
    }

    func testReleaseQueueOnlyUpdatesLiveRowsInMatchingThreadAndSession() throws {
        let suite = "BusySendGatewayTests.release.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = RunLedgerStore(defaults: defaults)
        let thread = UUID()
        let other = UUID()
        var rows: [RunLedgerEntry] = []
        for (id, session) in [(thread, "a"), (thread, "a"), (thread, "b"), (other, "a")] {
            var row = RunLedgerEntry(threadID: id.uuidString, sessionID: session,
                                     runID: UUID().uuidString, idempotencyKey: UUID().uuidString,
                                     userEntryID: UUID().uuidString, submittedAt: Date())
            row.queueHeld = true
            rows.append(row)
            ledger.upsert(row)
        }
        let removed = try XCTUnwrap(UUID(uuidString: rows[1].userEntryID))
        ledger.remove(userEntryID: removed)
        ledger.releaseQueue(threadID: thread, sessionID: "a")
        let restored = RunLedgerStore(defaults: defaults)
        XCTAssertEqual(restored.entries.count, 3)
        XCTAssertNil(restored.entry(forUserEntryID: removed))
        for row in restored.entries {
            XCTAssertEqual(row.queueHeld, row.threadID != thread.uuidString || row.sessionID != "a")
        }
    }

    func testOnlyAuthorityHandshakeCanPublishReadiness() async throws {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { method, _ in
            XCTFail("Incompatible handshake must never trigger \(method)")
            return .unknown
        }
        func ready(_ authority: Bool, _ resumed: Bool) throws -> GatewayReadyFrame {
            let frame: [String: Any] = ["method": "event", "params": [
                "type": "gateway.ready", "payload": [
                    "session_authority": authority, "resumed_handshake": resumed,
                    "change_events": true, "replay_epoch": "e",
                ],
            ]]
            return try XCTUnwrap(GatewayReadyFrame.parse(JSONSerialization.data(withJSONObject: frame)))
        }
        for (authority, resumed) in [(false, false), (false, true), (true, false)] {
            XCTAssertFalse(gateway.acceptReady(try ready(authority, resumed)))
            XCTAssertTrue(gateway.sendUnsupported)
            XCTAssertFalse(gateway.isConnected)
            XCTAssertFalse(gateway.isReady)
            let readyForSend = await gateway.awaitConnectionReady(seconds: 0.01)
            XCTAssertFalse(readyForSend)
            let outcome = await gateway.submit(storedSessionID: "s", submissionID: "k", text: "你好")
            guard case .unknown = outcome else { return XCTFail() }
        }
        var readySignals = 0
        gateway.onReady = { readySignals += 1 }
        XCTAssertTrue(gateway.acceptReady(try ready(true, true)))
        XCTAssertFalse(gateway.sendUnsupported)
        // 七件之3：ready 帧到即 publish，不等 hello 应答
        XCTAssertTrue(gateway.isReady, "ready publishes before hello completes")
        XCTAssertFalse(gateway.helloDegraded)
        XCTAssertEqual(readySignals, 1)
    }

    func testLongStreamReplaysNewestThousandInOrderAcrossBufferCompaction() async {
        let gateway = GatewaySyncClient()
        for seq in 1...1600 {
            gateway.ingestFrameForTesting(["method": "event", "params": [
                "type": "message.delta", "session_id": "s", "admission_id": "a", "seq": seq,
                "payload": ["delta": "文"],
            ]])
        }
        var sequences: [Int] = []
        for await event in gateway.canonicalEvents(storedSessionID: "s", admissionID: "a") {
            if let seq = event.seq { sequences.append(seq) }
        }
        XCTAssertEqual(sequences, Array(601...1600))
    }

    func testDisconnectedSubscriptionReplaysOnlyMatchingAdmissionThenEnds() async {
        let gateway = GatewaySyncClient()
        for (session, admission) in [("s", "a"), ("other", "a"), ("s", "other")] {
            gateway.ingestFrameForTesting(["method": "event", "params": [
                "type": "message.complete", "session_id": session, "admission_id": admission, "seq": 2,
                "payload": ["text": "你好", "persisted_turn": ["user_row_id": 1]],
            ]])
        }
        var frames: [CanonicalLiveEvent] = []
        for await event in gateway.canonicalEvents(storedSessionID: "s", admissionID: "a") {
            frames.append(event)
        }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.userRowID, "1")
        XCTAssertEqual(frames.first?.sessionID, "s")
        XCTAssertEqual(frames.first?.admissionID, "a")
    }

    func testQuietStreamChecksUntilItGetsATerminalReceipt() async throws {
        let watch = ForegroundReceiptWatch(silence: .milliseconds(10))
        let started = try XCTUnwrap(CanonicalAdmission.parse(["admission_id": "a", "status": "started"]))
        let completed = try XCTUnwrap(CanonicalAdmission.parse([
            "admission_id": "a", "status": "terminal", "outcome": "completed",
            "result": ["final_response": "你好", "persisted_turn": ["user_row_id": 1]],
        ]))
        var checks = 0
        var active = 0
        let receipt = await watch.poll(for: 1, isCurrent: { true }, receipt: {
            checks += 1
            switch checks {
            case 1: return started
            case 2: return nil
            default: return completed
            }
        }, onActive: { _ in active += 1 })
        XCTAssertEqual(checks, 3)
        XCTAssertEqual(active, 1)
        XCTAssertEqual(receipt?.userRowID, "1")
        XCTAssertEqual(receipt?.terminalKind(), .completed)
    }

    func testQuietStreamDoesNotPollWhileReceivingOrApplyStaleReplies() async throws {
        let streaming = ForegroundReceiptWatch(silence: .seconds(1))
        streaming.noteActivity()
        let deferred = await streaming.poll(for: 0.01, isCurrent: { true }, receipt: {
            XCTFail("No need to poll during live output")
            return nil
        }, onActive: { _ in XCTFail() })
        XCTAssertNil(deferred)

        let completed = try XCTUnwrap(CanonicalAdmission.parse(["admission_id": "a", "status": "terminal"]))
        let watch = ForegroundReceiptWatch()
        var current = true
        let stale = await watch.poll(for: 1, isCurrent: { current }, receipt: {
            current = false
            return completed
        }, onActive: { _ in XCTFail() })
        XCTAssertNil(stale)

        let live = ForegroundReceiptWatch()
        let duplicate = await live.poll(for: 1, isCurrent: { true }, receipt: {
            live.finish() // A live message.complete won the race.
            return completed
        }, onActive: { _ in XCTFail() })
        XCTAssertNil(duplicate)
    }

    func testReplayGapEndsOnlyAffectedSessionAndForcesNewResume() async {
        let gateway = GatewaySyncClient()
        var attached: [String] = []
        gateway.rpcResponderOverride = { method, params in
            XCTAssertEqual(method, "session.resume")
            let id = params["session_id"] as? String ?? ""
            attached.append(id)
            return .result(["session_id": id, "stored_session_id": id])
        }
        _ = await gateway.attach(storedSessionID: "main")
        _ = await gateway.attach(storedSessionID: "side")
        var main = gateway.canonicalEvents(storedSessionID: "main", admissionID: "a").makeAsyncIterator()
        var side = gateway.canonicalEvents(storedSessionID: "side", admissionID: "b").makeAsyncIterator()
        gateway.ingestFrameForTesting(["method": "event", "params": [
            "type": "session.replay_gap", "session_id": "main", "payload": ["latest_seq": 18],
        ]])
        gateway.ingestFrameForTesting(["method": "event", "params": [
            "type": "message.complete", "session_id": "side", "admission_id": "b", "seq": 3,
            "payload": ["text": "完成"],
        ]])
        let mainEvent = await main.next()
        let sideEvent = await side.next()
        XCTAssertNil(mainEvent)
        XCTAssertEqual(sideEvent?.completeText, "完成")
        XCTAssertNotNil(gateway.snapshotTicket(for: "main"))
        XCTAssertNil(gateway.snapshotTicket(for: "side"))
        _ = await gateway.attach(storedSessionID: "main")
        _ = await gateway.attach(storedSessionID: "side")
        XCTAssertEqual(attached, ["main", "side", "main"])
        gateway.stop()
    }

    func testReceiptBindsPersistedTurnAndRejectsAnotherSessionOrAdmission() async {
        let gateway = GatewaySyncClient()
        var sessionID = "stored"
        var receiptID = "a"
        gateway.rpcResponderOverride = { method, params in
            if method == "session.resume" {
                return .result(["session_id": "runtime", "stored_session_id": "stored"])
            }
            XCTAssertEqual(method, "prompt.receipt")
            XCTAssertEqual(params["session_id"] as? String, "runtime")
            XCTAssertEqual(params["admission_id"] as? String, "a")
            XCTAssertEqual(params["include_result"] as? Bool, true)
            return .result([
                "admission_id": receiptID, "ref": ["session_id": sessionID],
                "status": "terminal", "outcome": "completed",
                "result": ["final_response": "你好", "persisted_turn": ["user_row_id": 1, "submission_id": "k"]],
            ])
        }
        let receipt = await gateway.receipt(storedSessionID: "stored", admissionID: "a")
        XCTAssertEqual(receipt?.userRowID, "1")
        XCTAssertEqual(receipt?.submissionID, "k")
        XCTAssertEqual(receipt?.terminalKind(), .completed)
        XCTAssertEqual(receipt?.resultText, "你好")
        sessionID = "other"
        let other = await gateway.receipt(storedSessionID: "stored", admissionID: "a")
        XCTAssertNil(other)
        sessionID = "stored"
        receiptID = "wrong"
        let wrong = await gateway.receipt(storedSessionID: "stored", admissionID: "a")
        XCTAssertNil(wrong)
    }
}
