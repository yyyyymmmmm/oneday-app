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

    func testStatusReconcilesOnlyItsOwnRunAndNeverInventsDecision() throws {
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        let entry = RunLedgerEntry(threadID: "thread", sessionID: "session", runID: "A",
            idempotencyKey: "key", userEntryID: UUID().uuidString, submittedAt: Date())
        state.runLedger.upsert(entry)
        let waiting = RunStatusResponse(runID: "A", status: .waitingForApproval, output: nil, error: nil,
            sessionID: "session", approvalRequestID: "p", approvalChoices: ["once", "deny"])
        state.reconcileRunApprovals(waiting, entry: entry)
        XCTAssertEqual(state.hubLiveToolApprovals.first?.choices, ["once", "deny"])
        let activity = state.sharedLedgerStore().allItems.first { $0.runId == "A" && $0.origin == "task_receipt" }
        XCTAssertEqual(activity?.status, .blockedApproval)
        XCTAssertNil(activity?.endedAt)
        let oldRunning = RunStatusResponse(runID: "A", status: .running, output: nil, error: nil, sessionID: "session")
        state.reconcileRunApprovals(oldRunning, entry: entry)
        XCTAssertEqual(state.hubLiveToolApprovals.count, 1, "An earlier poll cannot clear an approval received later")
        for (run, expected) in [("B", 1), ("A", 0)] {
            let status = RunStatusResponse(runID: run, status: .completed, output: nil, error: nil, sessionID: "session")
            state.reconcileRunApprovals(status, entry: entry)
            XCTAssertEqual(state.hubLiveToolApprovals.count, expected)
        }
        XCTAssertTrue(state.hubRecentToolDecisions.isEmpty)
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
        let started = expectation(description: "first decision reached gateway")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        script.approvalHandler = { run, request, choice, generation in
            XCTAssertEqual(run, "R")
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

    func testToolOnlyTranscriptSurvivesWithoutFinalTextAndReplayIsOneStep() throws {
        let user = SessionMessage(id: 1, role: "user", content: "检查进度", timestamp: 100)
        let call = SessionMessage(id: 2, role: "assistant", content: "", timestamp: 101,
            toolCalls: [SessionToolCall(id: "call", name: "read_file", arguments: "{}")])
        let result = SessionMessage(id: 3, role: "tool", content: "ok", timestamp: 102,
            toolCallID: "call", toolName: "read_file")
        let receipt = try XCTUnwrap(LedgerStore.historicalReceipt([user, call, call, result], sessionID: "S"))
        XCTAssertEqual(receipt.stepIDs, ["call"])
        XCTAssertEqual(receipt.savedSteps?.first?.status, .succeeded)
        XCTAssertEqual(receipt.status, "已记录")
        XCTAssertNil(LedgerStore.historicalReceipt([user], sessionID: "S"))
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
        ingest(2, .reasoningPreview("thinking"))
        ingest(3, .contentDelta("hello"))
        XCTAssertEqual(store.pendingTurns.count, 1)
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
        var parser = RunEventParser()
        let store = LedgerStore(archiveEnabled: false)
        for line in [
            #"data: {"event":"subagent.start","seq":1,"timestamp":10,"subagent_id":"agent","child_session_id":"child","goal":"校对资料"}"#,
            #"data: {"event":"subagent.complete","seq":2,"timestamp":20,"subagent_id":"agent","child_session_id":"child","status":"completed","summary":"校对完成"}"#
        ] {
            store.recordProgress(try XCTUnwrap(parser.consume(line: line)), entry: entry, config: config)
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
        script.progressEvents = [.init(seq: 1, event: .toolStarted(id: "file", name: "read_file", preview: "report.md"))]
        let started = Date().timeIntervalSince1970
        script.activityPage = ActivityRunPage(items: [
            ActivityRunRecord(runID: "r", sessionID: "s", status: "running",
                createdAt: started, updatedAt: started, category: "tool", toolName: "read_file",
                toolNames: ["read_file"], toolCount: 1, fileCount: 0, approvalCount: 0)
        ], nextCursor: nil)
        let state = AppState(client: ScriptedRunsClient(recorder: CatalogCallRecorder(), runs: script), demoMode: .off)
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://progress-\(UUID().uuidString).invalid"))
        try await state.connectDirect(config: config, apiKey: "fixture")
        let thread = UUID()
        defer { state.clearThreadRunning(thread); state.disconnect() }
        let entry = RunLedgerEntry(threadID: thread.uuidString, sessionID: "s", runID: "r",
            idempotencyKey: "key", userEntryID: UUID().uuidString, submittedAt: Date())
        state.runLedger.upsert(entry)
        state.watchBackgroundThreadRun(threadID: thread, runID: "r", sessionID: "s")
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

    // MARK: - 缺陷四：三点动画状态（不测像素）

    func testTypingDotsAnimationState() {
        // iMessage 口径落数钉死（改数须同批改 §426）
        XCTAssertEqual(TypingDots.dotDiameter, 8)
        XCTAssertEqual(TypingDots.cycleDuration, 1.4)
        XCTAssertEqual(TypingDots.stagger, 0.22)
        // 幅度域：全程 ∈ [0.3, 1.0]
        for step in 0..<56 {
            let t = Double(step) * 0.025
            for index in 0..<3 {
                let value = TypingDots.opacity(
                    at: t, index: index, reduceMotion: false
                )
                XCTAssertGreaterThanOrEqual(value, 0.3)
                XCTAssertLessThanOrEqual(value, 1.0)
            }
        }
        // 错峰在走：同一时刻三点相位互异（t=0.35
        // 三值两两不等）
        let at35 = (0..<3).map {
            TypingDots.opacity(at: 0.35, index: $0, reduceMotion: false)
        }
        XCTAssertNotEqual(at35[0], at35[1])
        XCTAssertNotEqual(at35[1], at35[2])
        XCTAssertNotEqual(at35[0], at35[2])
        // 周期性：相隔恰一周期读数复现
        for t in [0.0, 0.35, 0.9] {
            for index in 0..<3 {
                XCTAssertEqual(
                    TypingDots.opacity(
                        at: t, index: index, reduceMotion: false
                    ),
                    TypingDots.opacity(
                        at: t + TypingDots.cycleDuration,
                        index: index, reduceMotion: false
                    ),
                    accuracy: 1e-9
                )
            }
        }
        // Reduce Motion：静止恒值
        for index in 0..<3 {
            XCTAssertEqual(
                TypingDots.opacity(
                    at: 0.35, index: index, reduceMotion: true
                ),
                0.6
            )
        }
    }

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
    func testForegroundRunResolutionSuppressesCardKeepsRecord() async {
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
        // 卡面：通知已统一收口到顶栏铃铛面板，聊天流底部不再堆卡
        let cards = ReportCardPolicy.cards(
            notifications: store.notifications, isMainThread: true
        )
        XCTAssertTrue(cards.isEmpty)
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

    func testNativeLedgerKeepsLegacyArchiveVisibleAndDoesNotOverwriteIt() async throws {
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://legacy-ledger-\(UUID().uuidString).invalid"))
        let account = UUID().uuidString
        let old = LedgerStore(accountID: account)
        let entry = RunLedgerEntry(threadID: "local", sessionID: "legacy-session", runID: "old-run",
            idempotencyKey: "old-key", userEntryID: UUID().uuidString, userText: "旧任务",
            submittedAt: Date(timeIntervalSince1970: 10), stopRequested: false)
        let card = ToolCard(id: "read", toolName: "read_file", category: .file,
            title: "读取文件", summary: "结果", result: "已读取", resultFailed: false)
        let turn = SettledRunTurn(found: true, toolCards: [card], reasoning: nil, finalText: "完成",
            failed: false, failureText: nil)
        old.archive(entry, settled: turn, status: .completed, config: config)
        XCTAssertEqual(old.items.count, 1)

        let current = LedgerStore(accountID: account, nativePreferred: true)
        current.openArchive(config)
        XCTAssertTrue(current.usesServerHistory)
        XCTAssertEqual(current.allItems.count, 0)
        XCTAssertEqual(current.archivedItems.map(\.runId), ["old-run"])

        let reopened = LedgerStore(accountID: account)
        reopened.openArchive(config)
        XCTAssertEqual(reopened.items.count, 1)
        XCTAssertEqual(reopened.items.first?.runId, "old-run")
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
}
