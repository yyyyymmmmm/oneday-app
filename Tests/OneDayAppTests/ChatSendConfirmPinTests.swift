import OneDayCore
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import OneDayApp

/// §426（缺陷一＋缺陷四）呈现层钉测：
/// 缺陷一——气泡浅色读数只认呈现单源
/// （ChatView.userBubbleOpacity），逐发送状态断
/// 言读数；受理转换（受理点同款
/// markSendState(.accepted)）落下后、整轮尚未落
/// 定（无 serverRowID、无落定条目）时读数即翻
/// 全色。气泡侧不挂状态标记（OpenBot 对齐），
/// 状态归泡下文字行。
/// 缺陷四——占位行视觉形态与文案单源全组合一
/// 致性：三点恰对应已受理四文案、未受理恒文字
/// 且文案恰「等待发送…」；三点动画测状态（相
/// 位/周期/幅度/静止档）不测像素。
@MainActor
final class ChatSendConfirmPinTests: XCTestCase {
    func testPromptRoutingRejectsAmbiguousOwnershipAndProtectsOtherSessions() async throws {
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        state.installPromptHandlers()
        for (session, run, generation) in [("main", "r", 3), ("main", "other", 4), ("side", "r", 3)] {
            var entry = RunLedgerEntry(threadID: UUID().uuidString, sessionID: session, runID: run,
                idempotencyKey: UUID().uuidString, userEntryID: UUID().uuidString, submittedAt: Date())
            entry.executionGeneration = generation
            state.runLedger.upsert(entry)
        }
        await state.gatewaySync.ingestFrameForTesting(["method": "approval", "params": [
            "session_id": "main", "request_id": "ambiguous", "command": "ls",
        ]])
        XCTAssertTrue(state.hubLiveToolApprovals.isEmpty)
        @MainActor func event(_ session: String, _ type: String, _ seq: Int, _ generation: Int) async {
            await state.gatewaySync.ingestFrameForTesting(["method": "event", "params": [
                "session_id": session, "admission_id": "r", "seq": seq, "type": type,
                "payload": ["prompt_id": "same", "execution_generation": generation, "choices": ["deny"]],
            ]])
        }
        await event("main", "approval.request", 2, 4)
        XCTAssertTrue(state.hubLiveToolApprovals.isEmpty)
        await event("side", "approval.request", 1, 3)
        await event("main", "approval.request", 3, 3)
        XCTAssertEqual(Set(state.hubLiveToolApprovals.map(\.runRequestKey)).count, 2)
        await event("main", "approval.settled", 4, 3)
        await event("main", "approval.request", 3, 3)
        XCTAssertEqual(state.hubLiveToolApprovals.map(\.sessionID), ["side"])
        XCTAssertTrue(state.hubRecentToolDecisions.isEmpty)
    }

    func testBareClarifyBatchWithdrawalAndStaleReplayCannotReplaceNextQuestion() async throws {
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        state.installPromptHandlers()
        let entry = RunLedgerEntry(threadID: "t", sessionID: "s", runID: "r",
            idempotencyKey: "k", userEntryID: UUID().uuidString, submittedAt: Date())
        state.runLedger.upsert(entry)
        await state.gatewaySync.ingestFrameForTesting(["id": "batch", "method": "clarify", "params": [
            "session_id": "s", "questions": [
                ["qid": "q1", "question": "One?"], ["qid": "q2", "question": "Two?"],
            ],
        ]])
        XCTAssertEqual(state.runLedger.entries.first?.clarifications.map(\.requestID), ["q1", "q2"])
        state.runLedger.clearClarify(runID: "r", requestID: "q1", sessionID: "s", serverRequestID: "batch")
        state.runLedger.upsert(entry)
        XCTAssertEqual(state.runLedger.entries.first?.pendingClarify?.requestID, "q2")
        @MainActor func frame(_ type: String, _ seq: Int, payload: [String: Any]) async {
            await state.gatewaySync.ingestFrameForTesting(["method": "event", "params": [
                "session_id": "s", "seq": seq, "type": type, "payload": payload,
            ]])
        }
        await frame("request.cancel", 3, payload: ["id": "other", "method": "clarify"])
        XCTAssertEqual(state.runLedger.entries.first?.pendingClarify?.requestID, "q2")
        await frame("request.cancel", 4, payload: ["id": "batch", "method": "clarify"])
        XCTAssertNil(state.runLedger.entries.first?.pendingClarify)
        await frame("clarify.request", 5, payload: ["prompt_id": "modern", "question": "Modern?", "execution_generation": 7])
        await frame("clarify.settled", 6, payload: ["prompt_id": "modern"])
        await frame("clarify.request", 5, payload: ["prompt_id": "modern", "question": "Modern?", "execution_generation": 7])
        XCTAssertNil(state.runLedger.entries.first?.pendingClarify)
    }

    func testResumeRestoresPendingAndAlreadyResolvedDoesNotAttributeApprovalToMe() async throws {
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        state.installPromptHandlers()
        state.runLedger.upsert(RunLedgerEntry(threadID: "t", sessionID: "s", runID: "r",
            idempotencyKey: "k", userEntryID: UUID().uuidString, submittedAt: Date()))
        state.gatewaySync.rpcResponderOverride = { method, params in
            if method == "session.resume" {
                return .result([
                    "session_id": "runtime", "stored_session_id": "s", "execution_generation": 8,
                    "running": true, "last_sequence": 8, "pending": [["admission_id": "r", "status": "started"]],
                    "prompts": [["kind": "approval", "prompt_id": "ap", "choices": ["once", "deny"]]],
                ])
            }
            XCTAssertEqual(method, "approval.respond")
            XCTAssertEqual(params["session_id"] as? String, "runtime")
            XCTAssertEqual(params["execution_generation"] as? Int, 8)
            XCTAssertEqual(params["prompt_id"] as? String, "ap")
            return .result(["status": "already_resolved", "prompt_id": "ap"])
        }
        let refreshed = await state.refreshHubToolApprovals()
        XCTAssertTrue(refreshed)
        let record = try XCTUnwrap(state.hubLiveToolApprovals.first)
        guard case .deliveredAfterReconcile = await state.submitToolApproval(record, choice: "once")
        else { return XCTFail("Already resolved is not a receipt for this choice") }
        XCTAssertTrue(state.hubLiveToolApprovals.isEmpty)
        XCTAssertTrue(state.hubRecentToolDecisions.isEmpty)
    }

    func testClarifyWireUsesOuterIDOnlyForBatchAndRejectsMismatchedReceipt() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { method, params in
            switch method {
            case "session.resume":
                return .result(["session_id": "runtime", "execution_generation": 9])
            case "clarify.lock":
                XCTAssertEqual(params["request_id"] as? String, "srq")
                XCTAssertEqual(params["question_id"] as? String, "q")
                XCTAssertTrue(params["answer"] is NSNull)
                XCTAssertNil(params["session_id"])
                return .result(["status": "ok", "remaining": []])
            case "clarify.respond":
                XCTAssertEqual(params["prompt_id"] as? String, "prompt")
                XCTAssertEqual(params["session_id"] as? String, "runtime")
                XCTAssertEqual(params["answer"] as? String, "ok")
                XCTAssertEqual(params["execution_generation"] as? Int, 9)
                return .result(["status": "resolved", "prompt_id": "other"])
            default: XCTFail(method); return .unknown
            }
        }
        guard case .result = await gateway.clarifyOutcome(storedSessionID: "s", generation: nil,
            promptID: "q", answer: "", serverRequestID: "srq") else { return XCTFail() }
        let accepted = await gateway.clarifyRespond(storedSessionID: "s", generation: 9,
            promptID: "prompt", answer: "ok")
        XCTAssertFalse(accepted)
    }

    func testHubApprovalKeepsRunIdentityAndConfirmedDecisionAfterStreamClears() throws {
        let state = AppState()
        let prompt = RunApprovalPrompt(requestID: "approval-A", command: "example",
            description: "示例", choices: ["once", "deny"], executionGeneration: 7)
        for id in ["run-A", "run-B"] {
            state.runLedger.upsert(RunLedgerEntry(threadID: "thread", sessionID: "session", runID: id,
                idempotencyKey: id, userEntryID: UUID().uuidString, submittedAt: Date()))
            state.runLedger.setApproval(prompt, runID: id)
        }
        let record = try XCTUnwrap(state.hubLiveToolApprovals.first { $0.runID == "run-A" })
        XCTAssertTrue(record.answerable)
        XCTAssertEqual(state.runLedger.entries.first?.pendingApprovals.first?.prompt.executionGeneration, 7)
        state.clearHubLiveToolApproval(requestID: record.id, runID: "run-A")
        state.clearHubLiveToolApproval(requestID: record.id, runID: "run-A", decidedChoice: "deny", confirmedRecord: record)
        XCTAssertEqual(state.hubRecentToolDecisions.first?.status, "denied")
        XCTAssertEqual(state.hubLiveToolApprovals.map(\.runID), ["run-B"])

    }

    func testPendingApprovalSurvivesRestartWithoutReopeningOnReplay() throws {
        let suite = "approval-replay-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = RunLedgerStore(defaults: defaults)
        let entry = RunLedgerEntry(threadID: "local", sessionID: "session", runID: "run",
            idempotencyKey: "key", userEntryID: UUID().uuidString, submittedAt: Date())
        let prompt = RunApprovalPrompt(requestID: "p", command: "example", description: "example",
            choices: ["deny"], executionGeneration: 4)
        ledger.upsert(entry)
        ledger.setApproval(prompt, runID: "run", sequence: 8)
        ledger.upsert(entry)
        let reopened = RunLedgerStore(defaults: defaults)
        XCTAssertEqual(reopened.entries.first?.pendingApprovals.first?.prompt, prompt)
        reopened.clearApproval(runID: "run", requestID: "p", sequence: 10)
        let settled = RunLedgerStore(defaults: defaults)
        settled.setApproval(prompt, runID: "run", sequence: 8)
        XCTAssertTrue(try XCTUnwrap(settled.entries.first).pendingApprovals.isEmpty)
    }

    func testReplayedToolStartKeepsCompletedStepAndTimestampAfterRestart() throws {
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://replay-\(UUID().uuidString).invalid"))
        let entry = RunLedgerEntry(threadID: "thread", sessionID: "s", runID: "run", idempotencyKey: "k",
            userEntryID: UUID().uuidString, submittedAt: Date())
        let finished = ToolCard(id: "one", toolName: "read_file", category: .file, title: "读取", summary: "",
                                result: "ok", resultFailed: false)
        let store = LedgerStore()
        store.noteStep(finished, entry: entry, config: config)
        let before = try XCTUnwrap(store.receipts.values.first?.savedSteps?.first)
        let restored = LedgerStore()
        let started = ToolCard(id: "one", toolName: "read_file", category: .file, title: "读取", summary: "", result: nil, resultFailed: false)
        restored.noteStep(started, entry: entry, config: config)
        restored.noteStep(finished, entry: entry, config: config)
        XCTAssertEqual(restored.receipts.values.first?.savedSteps, [before])
    }

    func testRetiredLocalApprovalCannotFallBackToRemoteResolution() async {
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        let record = ExecApprovalRecord(requestID: "old", runID: "finished", choices: ["once"])
        let result = await state.submitToolApproval(record, choice: "once")
        guard case .unconfirmed(let error) = result else { return XCTFail("Unexpected decision") }
        XCTAssertTrue(error is CancellationError)
        XCTAssertTrue(state.hubRecentToolDecisions.isEmpty)
    }

    func testChatAndHubSendOneDecisionAndOnlyRecordAcknowledgedChoice() async throws {
        let script = RunsScript()
        let state = AppState(client: ScriptedRunsClient(recorder: CatalogCallRecorder(), runs: script), demoMode: .connected)
        state.gatewaySync.rpcResponderOverride = script.gatewayResponder()
        let started = expectation(description: "first decision reached gateway")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        script.approvalHandler = { run, request, choice, generation in
            XCTAssertEqual(run, "session")
            XCTAssertEqual(request, "first")
            XCTAssertEqual(choice, "deny")
            XCTAssertEqual(generation, 7)
            started.fulfill()
            for await _ in release { break }
        }
        let entry = RunLedgerEntry(threadID: "thread", sessionID: "session", runID: "R",
            idempotencyKey: "k", userEntryID: UUID().uuidString, submittedAt: Date())
        state.runLedger.upsert(entry)
        func add(_ id: String) throws -> ExecApprovalRecord {
            let prompt = RunApprovalPrompt(requestID: id, command: "test", description: "example",
                choices: ["once", "deny"], executionGeneration: 7)
            state.runLedger.setApproval(prompt, runID: "R")
            return try XCTUnwrap(state.hubLiveToolApprovals.first { $0.id == id })
        }
        let first = try add("first")
        let submission = Task { await state.submitToolApproval(first, choice: "deny") }
        await fulfillment(of: [started], timeout: 2)
        let duplicate = await state.submitToolApproval(first, choice: "once")
        guard case .unconfirmed = duplicate else { return XCTFail("Duplicate decision submitted") }
        continuation.yield(())
        guard case .sent = await submission.value else { return XCTFail("Gateway receipt lost") }
        XCTAssertEqual(state.hubRecentToolDecisions.map(\.choice), ["deny"])
        let second = try add("second")
        script.approvalHandler = { _, _, _, _ in
            throw HermesError.serverError(endpoint: "approval", status: 409, code: "approval_not_pending")
        }
        guard case .deliveredAfterReconcile = await state.submitToolApproval(second, choice: "once")
        else { return XCTFail("Expected a retired request") }
        XCTAssertTrue(state.hubLiveToolApprovals.isEmpty)
        XCTAssertEqual(state.hubRecentToolDecisions.map(\.id), ["first"])
    }

    func testHubOmitsPlainChatBeforeAndAfterAdmissionButKeepsExplicitActions() throws {
        let runs = RunLedgerStore(persisted: false)
        let store = LedgerStore(runLedger: runs, archiveEnabled: false)
        let native = LedgerStore(runLedger: runs, archiveEnabled: false, nativePreferred: true)
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://pending.invalid"))
        var entry = RunLedgerEntry(threadID: UUID().uuidString, sessionID: "main", runID: nil,
            idempotencyKey: "key", userEntryID: UUID().uuidString, userText: "你好", submittedAt: Date())
        runs.upsert(entry)
        XCTAssertTrue(store.pendingTurns.isEmpty)
        entry.runID = "admission"
        entry.userRowID = "70"
        runs.upsert(entry)
        store.recordProgress(.init(seq: 1, event: .toolStarted(id: "t", name: "_thinking", preview: "摘要")),
                             entry: entry, config: config)
        store.recordProgress(.init(seq: 2, event: .contentDelta("你好")), entry: entry, config: config)
        XCTAssertTrue(store.allItems.isEmpty)
        XCTAssertTrue(store.pendingTurns.isEmpty)
        XCTAssertTrue(native.pendingTurns.isEmpty)
        XCTAssertEqual(runs.entries, [entry])
        entry.queueHeld = true
        runs.upsert(entry)
        XCTAssertEqual(store.pendingTurns.map(\.action), [.heldQueue])
        XCTAssertEqual(native.pendingTurns.map(\.action), [.heldQueue])
        entry.queueHeld = false
        runs.upsert(entry)
        let question = RunClarifyPrompt(requestID: "q", question: "请选择", options: ["继续"], executionGeneration: 2)
        runs.setClarify(question, runID: "admission", sessionID: "main")
        XCTAssertEqual(store.pendingTurns.map(\.action), [.clarification])
        runs.clearClarify(runID: "admission", sessionID: "main")
        XCTAssertTrue(store.pendingTurns.isEmpty)
        XCTAssertTrue(native.pendingTurns.isEmpty)
        XCTAssertTrue(store.receipts.isEmpty)
    }

    func testHubApprovalMatchesSessionAndRunWithoutRepeatingTask() throws {
        let runs = RunLedgerStore(persisted: false)
        let store = LedgerStore(runLedger: runs, archiveEnabled: false)
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://hub.invalid"))
        func makeEntry(_ session: String) -> RunLedgerEntry {
            RunLedgerEntry(threadID: UUID().uuidString, sessionID: session, runID: "same",
                idempotencyKey: session, userEntryID: UUID().uuidString, submittedAt: Date())
        }
        let main = makeEntry("main"), side = makeEntry("side")
        runs.upsert(main)
        runs.upsert(side)
        store.noteAction("请求审批", entry: main, config: config)
        let prompt = RunApprovalPrompt(requestID: "p", command: "example", description: "example",
            choices: ["deny"], executionGeneration: 1)
        runs.setApproval(prompt, runID: "same", sessionID: "side")
        XCTAssertEqual(store.pendingTurns.map(\.action), [.approval])
        XCTAssertEqual(store.pendingTurns.first?.entry.sessionID, "side")
        XCTAssertEqual(store.allItems.first?.status, .running)
        store.noteAction("请求审批", entry: side, config: config)
        XCTAssertTrue(store.pendingTurns.isEmpty)
        XCTAssertEqual(store.allItems.count, 2)
        XCTAssertEqual(store.allItems.filter { $0.status == .blockedApproval }.compactMap(\.sessionId), ["side"])
        runs.clearApproval(runID: "same", sessionID: "side")
        XCTAssertFalse(store.allItems.contains { $0.status == .blockedApproval })
    }

    func testHubIgnoresEmptyPluginHooksButKeepsConfirmedWork() {
        func record(_ id: String, category: String = "tool", tools: Int = 0,
                    name: String? = nil, status: String = "completed") -> ActivityRunRecord {
            ActivityRunRecord(runID: id, sessionID: "session", status: status,
                createdAt: 1, updatedAt: 2, category: category, toolName: name,
                toolNames: name.map { [$0] }, toolCount: tools, fileCount: 0, approvalCount: 0)
        }
        let items = LedgerStore.activityItems([record("plugin:empty"), record("chat", category: "chat"),
            record("thinking", tools: 1, name: "_thinking"), record("actual", tools: 1),
            record("named", name: "read_file"), record("waiting", status: "waiting_for_approval"),
            record("approval", category: "approval"), record("file", category: "file")])
        XCTAssertEqual(items.compactMap(\.runId), ["actual", "named", "waiting", "approval", "file"])
        for state in ["running", "completed"] {
            let summary = record("plugin:session", tools: 1, status: state).item
            XCTAssertEqual(summary.status, .other("已记录"))
            XCTAssertFalse(summary.status.isActive)
            XCTAssertNil(summary.endedAt)
        }
        XCTAssertEqual(record("plugin:session", tools: 1, status: "failed").item.status, .failed)
        XCTAssertEqual(record("plugin:session", status: "waiting_for_approval").item.status, .blockedApproval)
        XCTAssertEqual(record("individual-run", tools: 1, status: "running").item.status, .running)
    }

    func testFirstEvidencePromotesRequestBeforeReplyAndReplayKeepsParallelSteps() throws {
        let runs = RunLedgerStore(persisted: false)
        let store = LedgerStore(runLedger: runs, archiveEnabled: false)
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://progress.invalid"))
        let entry = RunLedgerEntry(threadID: "thread", sessionID: "s", runID: "r",
            idempotencyKey: "k", userEntryID: UUID().uuidString, submittedAt: Date(timeIntervalSince1970: 1))
        runs.upsert(entry)
        func ingest(_ seq: Int, _ event: RunStreamEvent) {
            var envelope = RunEventEnvelope(seq: seq, event: event)
            envelope.timestamp = Double(seq)
            store.recordProgress(envelope, entry: entry, config: config)
        }
        ingest(2, .reasoningDelta("thinking"))
        ingest(3, .contentDelta("hello"))
        XCTAssertTrue(store.pendingTurns.isEmpty)
        XCTAssertTrue(store.allItems.isEmpty)
        XCTAssertTrue(store.receipts.isEmpty)
        ingest(4, .toolStarted(id: "A", name: "read_file", preview: "report.md"))
        XCTAssertEqual(store.loadState, .ready)
        XCTAssertTrue(store.pendingTurns.isEmpty)
        XCTAssertTrue(store.items.first?.summary?.contains("report.md") == true)
        ingest(5, .toolStarted(id: "B", name: "terminal", preview: "ls"))
        ingest(6, .toolCompleted(id: "B", name: "terminal", preview: "error", failed: true))
        ingest(5, .toolStarted(id: "B", name: "terminal", preview: "ls"))
        let receipt = try XCTUnwrap(store.receipts.values.first)
        XCTAssertEqual(receipt.currentStep?.id, "A")
        XCTAssertEqual(receipt.savedSteps?.map(\.id), ["A", "B"])
        XCTAssertEqual(receipt.savedSteps?.last?.endedAt, 6)
        XCTAssertEqual(receipt.savedSteps?.last?.status, .failed)
        store.archiveTermination(entry, status: .cancelled, config: config)
        XCTAssertNil(store.receipts.values.first?.currentStep)
        XCTAssertEqual(receipt.currentStep?.displayed(afterRunStopped: true).status, .unconfirmed)
    }

    func testChildStartAndCompletionAreCorrelatedWithoutExposingInternalTools() throws {
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://child.invalid"))
        let entry = RunLedgerEntry(threadID: "thread", sessionID: "root", runID: "run",
            idempotencyKey: "k", userEntryID: UUID().uuidString, submittedAt: Date())
        let store = LedgerStore(archiveEnabled: false)
        var started = RunEventEnvelope(
            seq: 1, event: .other(name: "subagent.start"))
        started.timestamp = 10
        started.child = RunChildProgress(
            id: "agent", goal: "校对资料", summary: nil,
            state: "running", sessionID: "child")
        var completed = RunEventEnvelope(
            seq: 2, event: .other(name: "subagent.complete"))
        completed.timestamp = 20
        completed.child = RunChildProgress(
            id: "agent", goal: "校对资料", summary: "校对完成",
            state: "completed", sessionID: "child")
        for envelope in [started, completed] {
            store.recordProgress(
                envelope, entry: entry, config: config)
        }
        let step = try XCTUnwrap(store.receipts.values.first?.savedSteps?.first)
        XCTAssertEqual(step.sessionID, "child")
        XCTAssertEqual(step.parentSessionID, "root")
        XCTAssertEqual(step.duration, 10)
        XCTAssertEqual(step.status, .succeeded)
        XCTAssertEqual(store.receipts.values.first?.savedSteps?.count, 1)
    }

    func testAwayFromChatToolStartAppearsBeforeCompletionOrReply() async throws {
        let script = RunsScript()
        let started = Date().timeIntervalSince1970
        script.activityPage = ActivityRunPage(items: [
            ActivityRunRecord(runID: "r", sessionID: "s", status: "running",
                createdAt: started, updatedAt: started, category: "tool", toolName: "read_file",
                toolNames: ["read_file"], toolCount: 1, fileCount: 0, approvalCount: 0)
        ], nextCursor: nil)
        let state = AppState(client: ScriptedRunsClient(recorder: CatalogCallRecorder(), runs: script), demoMode: .off)
        state.gatewaySync.rpcResponderOverride = script.gatewayResponder()
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://progress-\(UUID().uuidString).invalid"))
        try await state.connectDirect(config: config, apiKey: "fixture")
        let thread = UUID()
        defer { state.clearThreadRunning(thread); state.disconnect() }
        let entry = RunLedgerEntry(threadID: thread.uuidString, sessionID: "s", runID: "r",
            idempotencyKey: "key", userEntryID: UUID().uuidString, submittedAt: Date())
        state.runLedger.upsert(entry)
        state.watchBackgroundThreadRun(threadID: thread, runID: "r", sessionID: "s")
        try await Task.sleep(for: .milliseconds(100))
        await state.gatewaySync.ingestFrameForTesting([
            "method": "event",
            "params": [
                "type": "tool.start", "session_id": "s", "seq": 1,
                "admission_id": "r",
                "payload": [
                    "tool_id": "file", "name": "read_file",
                    "preview": "report.md",
                ],
            ],
        ])
        let store = state.sharedLedgerStore()
        await store.load(appState: state)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while store.items.isEmpty && clock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.items.first?.status, .running)
        XCTAssertEqual(store.items.first?.runId, "r")
        XCTAssertEqual(store.items.first?.counts["toolCalls"], 1)
    }

    func testActivityCopyDoesNotRepeatRawChatOrMarkdown() {
        let receipt = LedgerStore.TaskReceipt(id: "turn:1", session: "s", request: "你好，你会干什么？",
            result: "我能帮你把事做完：\n- **日常协同**：整理提醒\n- **开发与项目**：读代码",
            status: "completed", started: 1, ended: 2, stepIDs: ["t"])
        XCTAssertEqual(receipt.item.title, "了解助手能力")
        XCTAssertEqual(receipt.item.summary, "列出了 2 类内容")
        XCTAssertEqual(receipt.item.detailSummary, "日常协同、开发与项目。")
    }

    func testChoiceCreatesActivityBeforeReplyAndInterruptedStatusSurvivesRestart() throws {
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://activity-\(UUID().uuidString).invalid"))
        let run = RunLedgerEntry(threadID: "local", sessionID: "s", runID: "choice",
            idempotencyKey: "k", userEntryID: UUID().uuidString, userText: "如何使用 VS Code",
            submittedAt: Date(), stopRequested: false)
        let store = LedgerStore()
        store.noteAction("提供了选项", entry: run, config: config)
        XCTAssertEqual(store.items.first?.status, .running)
        XCTAssertNil(store.items.first?.endedAt)
        let restored = LedgerStore()
        restored.openArchive(config)
        XCTAssertEqual(restored.items.first?.status, .running)
        restored.archiveTermination(run, status: .other("interrupted"), config: config)
        store.openArchive(try XCTUnwrap(ServerConfig(rawInput: "https://other.invalid")))
        store.openArchive(config)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items.first?.status.rawValue, "interrupted")
        XCTAssertEqual(store.items.first?.status.isTerminal, true)
    }

    func testActivitySurvivesReloadWithTwoTasksInOneSession() throws {
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://test-\(UUID().uuidString).invalid"))
        let store = LedgerStore()
        for id in ["first", "second", "plain"] {
            let run = RunLedgerEntry(threadID: "local", sessionID: "same", runID: id,
                idempotencyKey: id, userEntryID: UUID().uuidString, userText: id,
                submittedAt: Date(), stopRequested: false)
            let card = ToolCard(id: id, toolName: "read_file", category: .file,
                title: "读取文件", summary: "", result: "ok", resultFailed: false)
            let turn = SettledRunTurn(found: true, toolCards: id == "plain" ? [] : [card], reasoning: nil, finalText: nil,
                failed: false, failureText: nil)
            store.archive(run, settled: turn, status: .completed, config: config)
        }
        let restored = LedgerStore()
        restored.openArchive(config)
        XCTAssertEqual(Set(restored.items.compactMap(\.runId)), ["first", "second"])
        let snapshot = LedgerListSnapshot.make(items: restored.items, now: Date())
        XCTAssertEqual(snapshot.daySections.flatMap(\.sessionGroups).count, 2)
        restored.openArchive(try XCTUnwrap(ServerConfig(rawInput: "https://other-\(UUID().uuidString).invalid")))
        XCTAssertTrue(restored.items.isEmpty)
    }

    // MARK: - 装配（与 ChatFailKeepPinTests 同式）

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([ChatThread.self, ChatEntry.self])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true
            )]
        )
    }

    private func seedEntry(
        in container: ModelContainer
    ) throws -> (entry: ChatEntry, context: ModelContext) {
        let context = ModelContext(container)
        let thread = ChatThread(title: "426 钉测线程")
        context.insert(thread)
        let entry = ChatEntry(
            role: "user", content: "你好", thread: thread
        )
        context.insert(entry)
        try context.save()
        let fetched = try context.fetch(
            FetchDescriptor<ChatThread>()
        )
        return (
            try XCTUnwrap(fetched.first?.sortedEntries.first),
            context
        )
    }

    private func readings(
        for entry: ChatEntry
    ) -> Double {
        ChatView.userBubbleOpacity(
            isWaitingOutbox: ChatView.isOutboxWaitingState(entry.sendState)
        )
    }

    // MARK: - 缺陷一：逐态呈现读数

    func testBubbleReadingsPerSendState() throws {
        let container = try makeContainer()
        let (entry, context) = try seedEntry(in: container)
        // 无状态：已确认口径（全色）
        XCTAssertEqual(readings(for: entry), 1)
        // 排队、上传与链接准备：淡化用户气泡，队列状态行
        // 只给当前队列末条展示，气泡侧不挂任何标记。
        for state in [
            ChatSendState.queued, .uploading, .linking,
        ] {
            entry.markSendState(state, in: context)
            XCTAssertEqual(
                readings(for: entry), 0.55,
                "\(state) 应浅色"
            )
        }
        entry.markSendState(.sending, in: context)
        XCTAssertEqual(
            readings(for: entry), 1,
            "正在发送时维持正常气泡对比度"
        )
        // 失败：泡体回全色，状态交给泡下失败行
        entry.markSendState(.failed, in: context)
        XCTAssertEqual(readings(for: entry), 1)
        // 已投递：全色
        entry.markSendState(.delivered, in: context)
        XCTAssertEqual(readings(for: entry), 1)
    }

    /// 受理转换在「生成仍在飞」时落下：条目只走
    /// 受理点同款一笔（accepted），不经落定（不
    /// 钉 serverRowID、不产落定条目）——读数必须
    /// 立刻翻正。这正是用户口径：服务器确认收到
    /// ＝发送成功，不等回复完成
    func testAcceptanceFlipsReadingsBeforeSettlement() throws {
        let container = try makeContainer()
        let (entry, context) = try seedEntry(in: container)
        entry.markSendState(.sending, in: context)
        XCTAssertEqual(readings(for: entry), 1)
        // 受理点同款转换（markAcceptedEntryAccepted
        // 的本体一笔）
        entry.markSendState(.accepted, in: context)
        XCTAssertNil(
            entry.serverRowID,
            "受理≠落定：服务端行 id 尚未钉桩（落定点职责）"
        )
        XCTAssertEqual(
            readings(for: entry), 1,
            "受理后气泡应立即全色（不等落定）"
        )
    }

    /// 断网未受理：保留淡化气泡与最后一条队列状态行。
    func testOfflineUnacceptedKeepsReadings() throws {
        let container = try makeContainer()
        let (entry, context) = try seedEntry(in: container)
        entry.markPendingSend(in: context)
        XCTAssertEqual(readings(for: entry), 0.55)
    }

    // MARK: - Send-state row presentation

    // 原 testAssistantPlaceholderOnlyAppearsWhenGenerationHasStarted 已删
    // （2026-12-05 测试基线修复）：被测的 ChatView.placeholderVisual
    // 已于 98fc9532（2026-12-04 发送状态 OpenBot 收口）退役——助手侧
    // 占位气泡整体废除，生成前状态改由列表尾智能体活动行唯一承载
    // （livePlaceholderRow／agentActivity），原断言无等价新宿主可改指，
    // 故删断言本体；同组其余读数钉测（受理翻正／离线保留）不受影响。

    // MARK: - 缺陷二：前台消账的 App 侧合成

    private func runNotification(
        id: String, session: String?, read: Bool = false,
        kind: String = "task_completed"
    ) -> OverviewNotification {
        OverviewNotification(
            id: id, kind: kind, title: "运行完成",
            body: "一轮运行已完成",
            createdAt: "2026-11-24T00:00:00+08:00",
            read: read, refId: session
        )
    }

    /// 活动会话终态：消账后卡不现、记录仍在名单；
    /// 非活动会话终态：卡照现（基线行为不许改坏）
    func testForegroundRunResolutionKeepsHistory() async {
        let store = OverviewBridgeStore()
        let mine = runNotification(id: "run-1", session: "sess-open")
        let other = runNotification(id: "run-2", session: "sess-other")
        store.installLoadedNotifications([mine, other])
        let resolved = RunCompletionResolution.receiptsToResolve(
            notifications: store.notifications,
            foregroundServerSessionID: "sess-open"
        )
        XCTAssertEqual(resolved, ["run-1"])
        for id in resolved {
            await store.markRead(appState: AppState(), id: id)
        }
        // 记录保留：两条都还在名单里，只翻已读
        XCTAssertEqual(store.notifications.count, 2)
        XCTAssertEqual(
            store.notifications.map(\.read), [true, false]
        )
        let records = store.historyNotifications.filter { $0.id == mine.id || $0.id == other.id }
        XCTAssertEqual(Set(records.map(\.id)), [mine.id, other.id])
    }
    func testNativeActivityLoadUsesSharedGatewayLedgerAndDetail() async throws {
        let script = RunsScript()
        let started = Date().timeIntervalSince1970 - 20
        let record = ActivityRunRecord(runID: "activity-1", sessionID: "session-1",
            status: "completed", createdAt: started, updatedAt: started + 8,
            category: "tool", toolName: "read_file", toolNames: ["read_file", "write_file"],
            toolCount: 2, fileCount: 0, approvalCount: 0)
        let detail = ActivityRunDetail(run: record, events: [
            ActivityRunEvent(kind: "run.queued", at: started, toolName: nil, count: nil),
            ActivityRunEvent(kind: "tool.started", at: started + 1, toolName: "read_file", count: nil),
            ActivityRunEvent(kind: "tool.completed", at: started + 4, toolName: "read_file", count: nil),
            ActivityRunEvent(kind: "run.completed", at: started + 8, toolName: nil, count: nil)
        ])
        script.activityPage = ActivityRunPage(items: [record], nextCursor: nil)
        script.activityDetail = detail
        let client = ScriptedRunsClient(recorder: CatalogCallRecorder(), runs: script)
        let state = AppState(client: client, demoMode: .off)
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://ledger-\(UUID().uuidString).invalid"))
        try await state.connectDirect(config: config, apiKey: "fixture")
        defer { state.disconnect() }

        let store = state.sharedLedgerStore()
        await store.load(appState: state)
        XCTAssertTrue(store.usesServerHistory)
        XCTAssertEqual(store.allItems.map(\.id), ["gateway-run:activity-1"])
        XCTAssertEqual(store.allItems.first?.title, ["read_file", "write_file"]
            .map { ToolCardClassifier.capsuleStatusPhrase(forToolName: $0, preview: "") }
            .joined(separator: "、"))
        XCTAssertEqual(store.allItems.first?.runId, "activity-1")
        XCTAssertEqual(script.sessionReadCount, 0)

        await store.loadDetail(appState: state, id: "gateway-run:activity-1")
        XCTAssertEqual(store.detail?.runId, "activity-1")
        XCTAssertEqual(store.nativeSteps(for: "gateway-run:activity-1", serverNow: started + 9).count, 4)
        XCTAssertEqual(script.sessionReadCount, 0)
    }

    func testActivityMissingPluginKeepsLocalEvidenceAndNeverScansChatHistory() async throws {
        let script = RunsScript()
        script.activityError = .unexpectedStatus(endpoint: "activity", status: 404)
        let state = AppState(client: ScriptedRunsClient(recorder: CatalogCallRecorder(), runs: script), demoMode: .off)
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://local-activity-\(UUID().uuidString).invalid"))
        try await state.connectDirect(config: config, apiKey: "fixture")
        defer { state.disconnect() }
        let store = state.sharedLedgerStore()
        await store.load(appState: state)
        XCTAssertEqual(store.activityScope, .local)
        XCTAssertEqual(store.loadState, .ready)
        XCTAssertNil(store.syncIssue)
        XCTAssertNotNil(store.emptyActivityMessage)
        XCTAssertTrue(store.allItems.isEmpty)

        let entry = RunLedgerEntry(threadID: "local", sessionID: "s", runID: "r",
            idempotencyKey: "key", userEntryID: UUID().uuidString, userText: "检查文件",
            submittedAt: Date(), stopRequested: false)
        let card = ToolCard(id: "read", toolName: "read_file", category: .file,
            title: "读取文件", summary: "结果", result: "已读取", resultFailed: false)
        let turn = SettledRunTurn(found: true, toolCards: [card], reasoning: nil, finalText: nil,
            failed: false, failureText: nil)
        for _ in 0..<2 { store.archive(entry, settled: turn, status: .completed, config: config) }
        await store.load(appState: state)
        XCTAssertEqual(store.allItems.compactMap(\.runId), ["r"])
        XCTAssertNil(store.emptyActivityMessage)
        let reopened = LedgerStore(accountID: state.chatAccountID, nativePreferred: true)
        reopened.openArchive(config)
        XCTAssertEqual(reopened.allItems.compactMap(\.runId), ["r"])
        XCTAssertEqual(reopened.receipts.values.first?.stepIDs, ["read"])

        // The plugin can become available on manual refresh. A matching remote
        // record replaces the local projection without deleting its receipt.
        script.activityError = nil
        script.activityPage = ActivityRunPage(items: [ActivityRunRecord(
            runID: "r", sessionID: "s", status: "completed", createdAt: 10, updatedAt: 15,
            category: "tool", toolName: "read_file", toolNames: nil, toolCount: 1,
            fileCount: 0, approvalCount: 0)], nextCursor: nil)
        await reopened.load(appState: state)
        XCTAssertEqual(reopened.activityScope, .dashboard)
        XCTAssertEqual(reopened.allItems.map(\.id), ["gateway-run:r"])
        XCTAssertEqual(reopened.receipts.count, 1)
        XCTAssertEqual(script.sessionReadCount, 0)
    }

    func testActivityBrokenRoutesAndOfflineAreNotEmptySuccesses() async throws {
        let script = RunsScript()
        script.activityError = .unexpectedStatus(endpoint: "activity", status: 404)
        script.activityPluginContext = OneDayPluginContext(plugin: "oneday", features: ["activity"])
        let state = AppState(client: ScriptedRunsClient(recorder: CatalogCallRecorder(), runs: script), demoMode: .off)
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://activity-errors-\(UUID().uuidString).invalid"))
        try await state.connectDirect(config: config, apiKey: "fixture")
        defer { state.disconnect() }
        let store = state.sharedLedgerStore()
        for error in [HermesError.unexpectedStatus(endpoint: "activity", status: 404),
                      .unexpectedStatus(endpoint: "activity", status: 503), .unreachable("offline")] {
            script.activityError = error
            await store.load(appState: state)
            guard case .failed = store.loadState else { return XCTFail("Expected a visible failure") }
            XCTAssertNotNil(store.syncIssue)
            XCTAssertNil(store.emptyActivityMessage)
        }
        script.activityError = nil
        await store.load(appState: state)
        XCTAssertEqual(store.activityScope, .dashboard)
        XCTAssertEqual(store.loadState, .ready)
        XCTAssertNil(store.syncIssue)
        XCTAssertNotNil(store.emptyActivityMessage)
        XCTAssertEqual(script.sessionReadCount, 0)
    }

    func testNativeActivityOfflineKeepsOnlyTheSameAccountCache() async throws {
        let script = RunsScript()
        let record = ActivityRunRecord(runID: "cached", sessionID: nil, status: "failed",
            createdAt: 100, updatedAt: 101, category: "approval", toolName: nil,
            toolNames: [], toolCount: 0, fileCount: 0, approvalCount: 1)
        script.activityPage = ActivityRunPage(items: [record], nextCursor: nil)
        let client = ScriptedRunsClient(recorder: CatalogCallRecorder(), runs: script)
        let state = AppState(client: client, demoMode: .off)
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://offline-ledger-\(UUID().uuidString).invalid"))
        try await state.connectDirect(config: config, apiKey: "fixture")
        let store = state.sharedLedgerStore()
        await store.load(appState: state)
        XCTAssertEqual(store.allItems.map(\.runId), ["cached"])

        script.activityError = .unreachable("offline")
        await store.load(appState: state)
        XCTAssertEqual(store.allItems.map(\.runId), ["cached"])
        XCTAssertNotNil(store.syncIssue)

        let other = LedgerStore(accountID: "different-account", archiveEnabled: true, nativePreferred: true)
        other.openArchive(config)
        XCTAssertTrue(other.allItems.isEmpty)
        state.disconnect()
    }

}

extension ChatSendConfirmPinTests {
    func testLiveRunAndTranscriptReplayMergeByToolIDsAndAnchor() throws {
        func receipt(_ id: String, run: String?, anchor: Int?, start: Double, result: String) -> LedgerStore.TaskReceipt {
            LedgerStore.TaskReceipt(id: id, session: "S", run: run, anchor: anchor, request: "起床锚点定 8:00",
                result: result, status: "已记录", started: start, ended: start + 1,
                stepIDs: ["read", "write"], latestActionID: nil, lastProgressSequence: nil,
                savedSteps: [], aiOutcome: nil, aiTitle: nil, aiSummary: nil,
                deliveredFiles: nil, interaction: nil, hasDeliverable: nil)
        }
        var rows = [
            "history": receipt("history", run: nil, anchor: 180, start: 100, result: "结果"),
            "live": receipt("live", run: "r1", anchor: nil, start: 100.03, result: "")
        ]
        XCTAssertTrue(LedgerStore.reconcileArchive(&rows))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows["live"]?.anchor, 180)
        XCTAssertFalse(LedgerStore.reconcileArchive(&rows))
    }

    func testPaperPlaneMotionAndReceiptTimeline() {
        XCTAssertEqual(SendFlightMotion.bubbleDelay, 0.07, accuracy: 0.0001)
        XCTAssertEqual(SendFlightMotion.afterConfirmation, 0.36, accuracy: 0.0001)
        XCTAssertEqual(SendFlightMotion.receiptDelay, 0.68, accuracy: 0.0001)
        XCTAssertEqual(SendFlightMotion.flightDuration, 0.72, accuracy: 0.0001)
        XCTAssertEqual(SendFlightMotion.receiptHold, 3.2, accuracy: 0.0001)
        XCTAssertEqual(SendFlightMotion.fadeDuration, 0.42, accuracy: 0.0001)
        XCTAssertEqual(SendFlightGeometry.point(0), .zero)
        XCTAssertEqual(SendFlightGeometry.point(0.5), CGPoint(x: 33, y: -62.5))
        XCTAssertEqual(SendFlightGeometry.point(1), CGPoint(x: 52, y: -158))
    }
}
