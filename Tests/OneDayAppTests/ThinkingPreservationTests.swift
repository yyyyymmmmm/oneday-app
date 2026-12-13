import SwiftUI
import UIKit
import OneDayCore
import SwiftData
import XCTest
@testable import OneDayApp

/// 思考整层保留钉测（2026-12-12）：失败/停止/半截/
/// 无正文只有工具/纯思考/vault 串轮/收敛转移——
/// 消失场景逐件钉在数据层与聚合层。
@MainActor
final class ThinkingPreservationTests: XCTestCase {
    private var swiftDataMount = SwiftDataTestMount()

    private func makeContext() throws -> ModelContext {
        let schema = Schema([ChatThread.self, ChatEntry.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true
            )]
        )
        swiftDataMount.retain(container)
        return container.mainContext
    }

    private func card(_ id: String) -> ToolCard {
        ToolCard(
            id: id, toolName: "terminal", category: .terminal,
            title: "运行命令", summary: "ls",
            result: "ok", resultFailed: false
        )
    }

    func testCheckpointRetainsOrderWithoutCrossingThreadOrCountingTimeAway() throws {
        let context = try makeContext()
        let primary = ChatThread(title: "主聊"), side = ChatThread(title: "旁聊")
        context.insert(primary)
        context.insert(side)
        let user = ChatEntry(role: "user", content: "主问题", thread: primary)
        let other = ChatEntry(role: "user", content: "旁问题", thread: side)
        context.insert(user)
        context.insert(other)
        let engine = ChatEngine()
        engine.activeRunThreadID = primary.id
        engine.activeRunUserEntryID = user.id.uuidString
        let old = engine.foregroundStore
        let file = FilePart(fileID: "report", fileName: "report.txt", isCatalogFile: true)
        old.restore([.thinking("先检查", seconds: 2), .tool(card("same"), interactive: false),
                     .file(file), .thinking("再汇总", seconds: 3)], now: 5)
        old.lastEventSeq = 9
        engine.focusThread(side.id)
        engine.preparingContext.insert(side.id)
        XCTAssertFalse(engine.ownsPresentation(threadID: side.id))
        XCTAssertTrue(engine.foregroundStore.turnParts.parts.isEmpty)
        engine.activeRunThreadID = side.id
        engine.activeRunUserEntryID = other.id.uuidString
        let fresh = engine.foregroundStore
        fresh.restore([.thinking("旁聊摘要", seconds: 1), .tool(card("same"), interactive: false)], now: 10)
        let rows = TurnProcessPreservation.Checkpoint.capture(old.turnParts.parts, now: 70)
        XCTAssertTrue(TurnProcessPreservation.Checkpoint.write(
            rows, thread: side, ownerID: user.id, context: context).isEmpty)
        let ids = TurnProcessPreservation.Checkpoint.write(
            rows, thread: primary, ownerID: user.id, context: context)
        try context.save()
        let saved = TurnProcessPreservation.Checkpoint.saved(in: primary, ownerID: user.id.uuidString)
        XCTAssertEqual(ids, saved.map(\.id))
        XCTAssertEqual(saved.compactMap(\.turnPartRole), ["partialTool", "partialFile", "partialThought"])
        XCTAssertEqual(side.entries.count, 1)
        old.reset()
        XCTAssertTrue(engine.foregroundStore === fresh)
        XCTAssertEqual(fresh.turnParts.reasoningPreview, "旁聊摘要")
        XCTAssertEqual(fresh.toolCards.count, 1)
        engine.focusThread(primary.id)
        let resumed = engine.foregroundStore
        resumed.restore(TurnProcessPreservation.Checkpoint.restore(saved), now: 3_600)
        XCTAssertEqual(resumed.turnParts.parts.map(\.kind), [.thinking, .tool, .file, .thinking])
        XCTAssertEqual(resumed.turnParts.reasoningPreview, "先检查\n\n再汇总")
        XCTAssertEqual(resumed.turnParts.fileParts.map(\.fileID), ["report"])
        XCTAssertEqual(ChatRowBuilder.thinkingSeconds(parts: resumed.structureParts), 5)
    }

    func testBackgroundTerminalPreservesMeasuredThoughtsOnBothSidesOfTool() throws {
        let context = try makeContext()
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        let thread = ChatThread(title: "主聊")
        thread.serverSessionID = "s"
        context.insert(thread)
        let user = ChatEntry(role: "user", content: "问题", thread: thread)
        context.insert(user)
        var turn = OrderedTurnParts()
        turn.restore([.thinking("先检查", seconds: 2), .tool(card("step-1"), interactive: false),
                      .thinking("再汇总", seconds: 4)], now: 10)
        let rows = TurnProcessPreservation.Checkpoint.capture(turn.parts, now: 10)
        _ = TurnProcessPreservation.Checkpoint.write(
            rows, thread: thread, ownerID: user.id, context: context)
        try context.save()
        let ledger = RunLedgerEntry(threadID: thread.id.uuidString, sessionID: "s", runID: "a",
                                    idempotencyKey: "one", userEntryID: user.id.uuidString, submittedAt: user.createdAt)
        let result = SettledRunTurn(found: true, toolCards: [card("step-1")],
                                    reasoning: nil, finalText: "答复", failed: false, failureText: nil)
        state.applySettledTurnData(thread: thread, entry: ledger, settled: result, statusHint: nil, context: context)
        try context.save()
        let entries = thread.sortedEntries.filter { !$0.isDeleted && $0.turnOwnerID == user.id }
        XCTAssertEqual(entries.compactMap(\.reasoning), ["先检查", "再汇总"])
        XCTAssertEqual(entries.compactMap(\.reasoningSeconds), [2, 4])
        XCTAssertEqual(entries.compactMap(\.turnPartRole), ["tool", "answer"])
        let tool = try XCTUnwrap(entries.first)
        let answer = try XCTUnwrap(entries.last)
        let summaries = ChatView.settledTurnSteps([.entry(user), .traceGroup([tool]), .entry(answer)])
        XCTAssertEqual(summaries.values.first?.steps.map(\.kind), [.thought, .progress, .thought])
    }

    func testCheckpointSequenceDoesNotSuppressAnotherSessionOrNewEpoch() throws {
        let a = UUID(), b = UUID()
        var ledger = RunLedgerEntry(threadID: UUID().uuidString, sessionID: "s", runID: "run",
                                    idempotencyKey: "one", userEntryID: UUID().uuidString, submittedAt: Date())
        ledger.recordCheckpoint([a, b], sequence: 44, epoch: "one")
        ledger = try JSONDecoder().decode(RunLedgerEntry.self, from: JSONEncoder().encode(ledger))
        XCTAssertEqual(ledger.checkpointSequence([a, b], epoch: "one"), 44)
        XCTAssertEqual(ledger.checkpointSequence([b], epoch: "one"), -1)
        XCTAssertEqual(ledger.checkpointSequence([a, b], epoch: "two"), -1)
        ledger.runID = "other"
        XCTAssertEqual(ledger.checkpointSequence([a, b], epoch: "one"), -1)
        ledger.runID = "run"
        ledger.sessionID = "side"
        XCTAssertEqual(ledger.checkpointSequence([a, b], epoch: "one"), -1)
    }

    func testProjectedHistoryJoinsPlainTextWithoutChangingEntries() throws {
        let user = ChatEntry(role: "user", content: "问")
        let intro = ChatEntry(role: "assistant", content: "重要提示")
        let answer = ChatEntry(role: "assistant", content: "答复", reasoning: "公开摘要")
        let items: [ChatView.EntryRenderItem] = [.entry(user), .entry(intro), .entry(answer)]
        let plan = ChatView.settledTurnProjection(items)
        XCTAssertEqual(plan.covered, [intro.id])
        XCTAssertEqual(plan.members[answer.id], [intro.id])
        XCTAssertEqual(plan.visibleLandedIDs([intro.id, answer.id], in: items), [answer.id])
        XCTAssertEqual(plan.joinedText[answer.id], "重要提示\n\n答复")
        XCTAssertEqual(plan.steps[answer.id]?.steps.map(\.text), ["公开摘要"])
        XCTAssertEqual([intro.content, answer.content], ["重要提示", "答复"])
        let protected = ChatView.settledTurnProjection(items) { $0.id == intro.id }
        XCTAssertTrue(protected.covered.isEmpty)
        XCTAssertTrue(protected.joinedText.isEmpty)
        XCTAssertEqual(protected.visibleLandedIDs([answer.id, intro.id], in: items), [intro.id, answer.id])
        intro.content = "请看 [文档](https://example.org)"
        XCTAssertTrue(ChatView.settledTurnProjection(items).covered.isEmpty)
    }

    func testShortProgressIsAvailableInExpandedHistoryAndNeverDeletesText() {
        let user = ChatEntry(role: "user", content: "问")
        let intro = ChatEntry(role: "assistant", content: "我先查一下。")
        let tool = ChatEntry(role: "tool", content: "", toolCard: card("t"))
        let answer = ChatEntry(role: "assistant", content: "完整答复")
        let items: [ChatView.EntryRenderItem] = [
            .entry(user), .entry(intro), .traceGroup([tool]), .entry(answer)
        ]
        let plan = ChatView.settledTurnProjection(items)
        XCTAssertEqual(plan.covered, [intro.id])
        XCTAssertEqual(plan.steps[answer.id]?.steps.map(\.text), ["我先查一下。", "运行命令"])
        XCTAssertEqual(plan.visibleLandedIDs([intro.id, answer.id], in: items), [answer.id])
        XCTAssertEqual(intro.content, "我先查一下。")
        XCTAssertTrue(ChatView.settledTurnProjection(
            items, visibility: .init(showToolProgress: false)).covered.isEmpty)
        intro.content += "查到 3 个问题。"
        XCTAssertTrue(ChatView.settledTurnProjection(items).covered.isEmpty)
        intro.content = "我先查一下。"
        answer.turnPartRole = "partialAnswer"
        XCTAssertTrue(ChatView.settledTurnProjection(items).covered.isEmpty)
    }

    func testSettledProcessStaysAboveFirstVisibleBubbleAndOmitsEmptyDisclosure() throws {
        let user = ChatEntry(role: "user", content: "问")
        let first = ChatEntry(role: "assistant", content: "第一项检查没有发现连接问题。")
        let tool = ChatEntry(role: "tool", content: "", toolCard: card("t"))
        let answer = ChatEntry(role: "assistant", content: "后续结果")
        let items: [ChatView.EntryRenderItem] = [.entry(user), .entry(first), .traceGroup([tool]), .entry(answer)]
        let imported = ChatView.settledTurnProjection(items)
        XCTAssertEqual(imported.steps[answer.id]?.steps.map(\.text), ["运行命令"])
        XCTAssertNil(imported.steps[first.id])
        for entry in [first, tool, answer] { entry.turnOwnerID = user.id }
        let plan = ChatView.settledTurnProjection(items)
        XCTAssertEqual(plan.steps[first.id]?.steps.map(\.text), ["运行命令"])
        XCTAssertNil(plan.steps[answer.id])
        answer.reasoningSeconds = 12
        let timed = try XCTUnwrap(ChatView.settledTurnSteps([.entry(user), .entry(answer)])[answer.id])
        XCTAssertTrue(timed.steps.isEmpty)
        XCTAssertEqual(timed.seconds, 12)
    }

    func testToolHistoryUsesUserTurnEvenAfterFilteringAlreadyCachedRows() throws {
        let context = try makeContext()
        let call = SessionToolCall(id: "shared", name: "terminal", arguments: "{}")
        let messages = [
            SessionMessage(id: 1, role: "user", content: "第一次"),
            SessionMessage(id: 2, role: "user", content: "补充", displayKind: "steer"),
            SessionMessage(id: 3, role: "assistant", content: "", toolCalls: [call, call]),
            SessionMessage(id: 4, role: "user", content: "第二次"),
            SessionMessage(id: 5, role: "assistant", content: "", toolCalls: [call])
        ]
        let items = SessionHistoryImport.richItems(from: messages)
        let tools = items.filter { $0.toolCard != nil }
        XCTAssertEqual(tools.compactMap(\.toolTurnRowID), [1, 1, 4])
        for _ in 0..<2 {
            let thread = ChatThread(title: "测试")
            context.insert(thread)
            let users = SessionHistoryInserter.insertReturningEntries(
                items: items.filter { $0.role == "user" }, into: thread, context: context)
            let inserted = SessionHistoryInserter.insertReturningEntries(
                items: tools, into: thread, context: context)
            XCTAssertEqual(inserted.compactMap(\.turnOwnerID), users.filter(\.startsChatTurn).map(\.id))
            XCTAssertEqual(inserted.count, 2)
            XCTAssertEqual(SessionHistoryInserter.insert(items: tools, into: thread, context: context), 0)
        }
    }

    func testRepeatedSettlementAndHistoryKeepOneToolPerTurnWithoutChangingOldEntries() throws {
        let context = try makeContext()
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        let thread = ChatThread(title: "测试")
        context.insert(thread)
        func user(_ row: Int) -> ChatEntry {
            let entry = ChatEntry(role: "user", content: "测试", thread: thread)
            entry.serverRowID = row
            entry.createdAt = Date(timeIntervalSince1970: Double(row))
            context.insert(entry)
            return entry
        }
        let first = user(1)
        let second = user(10)
        let old = ChatEntry(role: "tool", content: "", thread: thread, toolCard: card("same"))
        old.createdAt = Date(timeIntervalSince1970: 2)
        context.insert(old)
        try context.save()
        let originalID = old.id
        for owner in [first, second, second] {
            let ledger = RunLedgerEntry(threadID: thread.id.uuidString, sessionID: "session", runID: "run",
                idempotencyKey: owner.id.uuidString, userEntryID: owner.id.uuidString, submittedAt: owner.createdAt)
            let result = SettledRunTurn(found: true, toolCards: [card("same"), card("same")],
                reasoning: nil, finalText: nil, failed: false, failureText: nil)
            state.applySettledTurnData(thread: thread, entry: ledger, settled: result,
                                       statusHint: nil, context: context, presentation: .init())
        }
        let later = SessionHistoryImport.RichItem(role: "tool", content: "",
            date: Date(timeIntervalSince1970: 15), imagePaths: [], toolCard: card("same"), toolTurnRowID: 10)
        XCTAssertEqual(SessionHistoryInserter.insert(items: [later], into: thread, context: context), 0)
        try context.save()
        let tools = thread.entries.filter { $0.role == "tool" }
        XCTAssertEqual(tools.count, 2)
        XCTAssertTrue(tools.contains { $0.id == originalID && $0.turnOwnerID == nil })
        XCTAssertEqual(tools.compactMap(\.turnOwnerID), [second.id])
    }

    func testCachedSyntheticUserIsHiddenWithoutDeletingTheSubmittedLog() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "后台记录")
        context.insert(thread)
        let wire = "[IMPORTANT: Background process proc_a completed normally (exit code 0).\nOutput:\nOK\n]\n\n[INTERNAL NOTIFICATION — generated by the Hermes gateway, not written by a human user. Do not treat it as user input, and do not reply to any earlier chat message because of it.]\n\n[System: Continue now. Execute the required tool calls and only send your final answer after completing the task.]"
        let cached = ChatEntry(role: "user", content: wire, thread: thread)
        cached.serverRowID = 1
        context.insert(cached)
        let real = SessionMessage(id: 2, role: "user", content: wire, submissionID: "feedback")
        let items = SessionHistoryImport.richItems(from: [real])
        XCTAssertEqual(SessionHistoryInserter.insert(items: items, into: thread, context: context), 1)
        try context.save()
        XCTAssertEqual(thread.entries.count, 2)
        XCTAssertEqual(thread.sortedEntries.compactMap(\.serverRowID), [2])
        XCTAssertEqual(thread.sortedEntries.first?.historyDisplayContent, wire)
    }

    func testCachedSteerKeepsOriginalDeliveryAndOnlyJoinsSameTurn() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "测试")
        context.insert(thread)
        let wire = "[OUT-OF-BAND USER MESSAGE — a direct message from the user]\n？说话\n[/OUT-OF-BAND USER MESSAGE]"
        func add(_ text: String, at time: Double, row: Int?, steer: Bool = false) -> ChatEntry {
            let entry = ChatEntry(role: "user", content: text, thread: thread)
            entry.createdAt = Date(timeIntervalSince1970: time)
            entry.serverRowID = row
            if steer { entry.turnPartRole = "steer" }
            context.insert(entry)
            return entry
        }
        let prompt = add(wire, at: 10, row: 1)
        let sent = add("？说话", at: 11, row: nil, steer: true)
        sent.clientMessageID = "client"
        sent.turnOwnerID = prompt.id
        sent.sendStateRaw = ChatSendState.delivered.rawValue
        _ = add(wire, at: 14, row: 2, steer: true)
        _ = add("新一轮", at: 15, row: 3)
        let other = add(wire, at: 16, row: 4, steer: true)
        let pending = add(wire, at: 17, row: nil, steer: true)
        try context.save()
        XCTAssertEqual(other.historyDisplayContent, "？说话")
        XCTAssertEqual(prompt.historyDisplayContent, wire)
        XCTAssertEqual(pending.historyDisplayContent, wire)
        SessionHistoryInserter.repairCachedSteers(in: thread, context: context)
        try context.save()
        XCTAssertEqual(sent.serverRowID, 2)
        XCTAssertEqual(sent.sendState, .delivered)
        XCTAssertEqual(sent.clientMessageID, "client")
        XCTAssertEqual(thread.entries.filter { $0.serverRowID == 2 }.count, 1)
        XCTAssertEqual(other.content, "？说话")
        XCTAssertEqual(prompt.content, wire)
        XCTAssertEqual(pending.content, wire)
        XCTAssertEqual(SessionHistoryInserter.repairCachedSteers(in: thread, context: context), 0)
    }

    func testInterruptedSteerKeepsLocalIdentityAndOneSetOfToolsOnReplay() throws {
        let context = try makeContext()
        let text = "继续核对"
        let calls = (0..<5).map { SessionToolCall(id: "call-\($0)", name: "terminal", arguments: "{}") }
        let page = [
            SessionMessage(id: 204, role: "user", content: text, timestamp: 100),
            SessionMessage(id: 205, role: "assistant", content: "", timestamp: 106, displayKind: "hidden"),
            SessionMessage(id: 206, role: "user", content: text, timestamp: 108),
            SessionMessage(id: 207, role: "assistant", content: "", timestamp: 109, toolCalls: calls),
            SessionMessage(id: 216, role: "assistant", content: "核对完成", timestamp: 120)
        ]
        let items = SessionHistoryImport.richItems(from: page)
        XCTAssertEqual(items.compactMap(\.toolTurnRowID), Array(repeating: 206, count: 5))
        for alreadyCached in [false, true] {
            let thread = ChatThread(title: "中断后继续")
            context.insert(thread)
            let owner = ChatEntry(role: "user", content: text, thread: thread)
            owner.serverRowID = 204
            owner.createdAt = Date(timeIntervalSince1970: 100)
            owner.turnOwnerID = owner.id
            owner.sendStateRaw = ChatSendState.delivered.rawValue
            let sent = ChatEntry(role: "user", content: text, thread: thread)
            sent.createdAt = Date(timeIntervalSince1970: 107)
            sent.turnPartRole = "steer"
            sent.turnOwnerID = owner.id
            sent.clientMessageID = "delivery-31"
            sent.sendStateRaw = ChatSendState.delivered.rawValue
            let answer = ChatEntry(role: "assistant", content: "核对完成", thread: thread)
            answer.serverRowID = 216
            answer.createdAt = Date(timeIntervalSince1970: 120)
            answer.turnPartRole = "answer"
            answer.turnOwnerID = owner.id
            context.insert(owner)
            context.insert(sent)
            context.insert(answer)
            let originalTools = calls.map { call in
                let tool = ChatEntry(role: "tool", content: "", thread: thread, toolCard: card(call.id))
                tool.turnPartRole = "tool"
                tool.turnOwnerID = owner.id
                context.insert(tool)
                return tool.id
            }
            try context.save()
            if alreadyCached {
                let cached = SessionHistoryInserter.insertReturningEntries(items: items, into: thread, context: context)
                XCTAssertEqual(cached.count, 6)
                cached.first(where: { $0.role == "tool" })?.reasoning = "核对历史"
                try context.save()
            }
            // 尾页可能恰好不含 204，重复回补还会拿到完整页。
            let newest = alreadyCached ? page : Array(page.dropFirst())
            XCTAssertEqual(SessionHistoryInserter.bindInterruptedSteers(newest, in: thread, context: context), 1)
            try context.save()
            XCTAssertEqual(SessionHistoryInserter.bindInterruptedSteers(page, in: thread, context: context), 0)
            XCTAssertEqual(SessionHistoryInserter.insert(items: items, into: thread, context: context), 0)
            let entries = thread.sortedEntries
            XCTAssertEqual(entries.filter(\.startsChatTurn).map(\.id), [owner.id])
            XCTAssertEqual(entries.filter { $0.role == "user" }.map(\.id), [owner.id, sent.id])
            XCTAssertEqual(sent.serverRowID, 206)
            XCTAssertEqual(sent.turnOwnerID, owner.id)
            XCTAssertEqual(sent.createdAt, Date(timeIntervalSince1970: 107))
            XCTAssertEqual(sent.clientMessageID, "delivery-31")
            XCTAssertEqual(sent.sendState, .delivered)
            XCTAssertEqual(answer.turnOwnerID, owner.id)
            let tools = entries.filter { $0.role == "tool" }
            XCTAssertEqual(Set(tools.map(\.id)), Set(originalTools))
            XCTAssertEqual(tools.compactMap(\.turnOwnerID), Array(repeating: owner.id, count: 5))
            if alreadyCached { XCTAssertEqual(tools.compactMap(\.reasoning), ["核对历史"]) }
        }
    }

    /// Hermes 的中断补充没有 submission_id，只有模型侧副本携带中断标记。
    /// 第一批两个并行调用，后续 32 批单调用，尾页看不到最初的用户行。
    private func longRedirectPage(text: String, otherSubmission: String? = nil) throws -> [SessionMessage] {
        var rows: [[String: Any]] = [
            ["id": 445, "role": "user", "content": "核对清单",
             "display_metadata": ["submission_id": "original-445"]]
        ]
        var index = 446
        while index < 513 {
            let ids = index == 446 ? ["a", "b"] : ["step-\(index)"]
            let calls: [[String: Any]] = ids.map { id in
                ["id": id, "type": "function", "function": ["name": "terminal", "arguments": "{}"]]
            }
            rows.append(["id": index, "role": "assistant", "content": "", "tool_calls": calls])
            index += 1
            for id in ids {
                rows.append(["id": index, "role": "tool", "tool_call_id": id, "content": "ok"])
                index += 1
            }
        }
        rows.append(["id": 513, "role": "assistant", "content": "", "display_kind": "hidden",
                     "api_content": "[interrupt: no assistant output for this turn]"])
        var correction: [String: Any] = ["id": 514, "role": "user", "content": text,
                                         "message_uid": "msg-514", "display_identity": "row-514", "display_order": 514]
        if let otherSubmission {
            correction["submission_id"] = otherSubmission
        } else {
            correction["api_content"] = "[Context from the interrupted assistant response]\n"
                + "[This response was interrupted by a user correction.]\n\n" + text
        }
        rows.append(correction)
        rows.append(["id": 515, "role": "assistant", "content": "核对完毕"])
        for offset in rows.indices { rows[offset]["timestamp"] = 445 + offset }
        let data = try JSONSerialization.data(withJSONObject: ["messages": rows])
        return try JSONDecoder().decode(SessionMessagesResponse.self, from: data).messages
    }

    private func deliveredRedirect(in context: ModelContext) throws -> (ChatThread, ChatEntry, ChatEntry) {
        let thread = ChatThread(title: "长工具轮次")
        thread.serverSessionID = "long-redirect"
        context.insert(thread)
        let owner = ChatEntry(role: "user", content: "核对清单", thread: thread)
        owner.serverRowID = 445
        owner.turnOwnerID = owner.id
        owner.clientMessageID = "original-445"
        owner.createdAt = Date(timeIntervalSince1970: 445)
        owner.sendStateRaw = ChatSendState.delivered.rawValue
        context.insert(owner)
        let sent = ChatEntry(role: "user", content: "请把剩下的检查结果也发给我", thread: thread)
        sent.createdAt = Date(timeIntervalSince1970: 512.5)
        sent.clientMessageID = "local-correction"
        sent.turnPartRole = "steer"
        sent.turnOwnerID = owner.id
        sent.steerTargetRunID = "run-445"
        sent.sendStateRaw = ChatSendState.delivered.rawValue
        context.insert(sent)
        try context.save()
        return (thread, owner, sent)
    }

    func testLongRedirectHealsFullAndTailReplayWithoutDuplicatingDeliveredUser() throws {
        let state = AppState(demoMode: .connectPage)
        for isTail in [false, true] {
            for hasCopy in [false, true] {
                let context = try makeContext()
                let (thread, owner, sent) = try deliveredRedirect(in: context)
                let originalID = sent.id
                let text = sent.content
                let rows = try longRedirectPage(text: text)
                let page = isTail ? Array(rows.suffix(20)) : rows
                XCTAssertEqual(page.first?.id, isTail ? 496 : 445)
                if hasCopy {
                    let copy = ChatEntry(role: "user", content: text, thread: thread)
                    copy.serverRowID = 514
                    copy.createdAt = Date(timeIntervalSince1970: 514)
                    context.insert(copy)
                    try context.save()
                }
                func heal(_ page: [SessionMessage]) throws -> [SessionMessage] {
                    let result = state.healMissingUserEntries(
                        thread: thread, sessionID: "long-redirect",
                        messages: SessionHistoryImport.visibleTranscript(page), context: context)
                    try context.save()
                    let entries = thread.sortedEntries
                    XCTAssertEqual(entries.filter(\.startsChatTurn).map(\.id), [owner.id])
                    XCTAssertEqual(entries.filter { $0.role == "user" }.map(\.id), [owner.id, originalID])
                    let saved = try XCTUnwrap(entries.first { $0.serverRowID == 514 })
                    XCTAssertEqual(saved.id, originalID)
                    XCTAssertEqual(saved.content, text)
                    XCTAssertEqual(saved.createdAt, Date(timeIntervalSince1970: 512.5))
                    XCTAssertEqual(saved.clientMessageID, "local-correction")
                    XCTAssertEqual(saved.turnOwnerID, owner.id)
                    XCTAssertEqual(saved.steerTargetRunID, "run-445")
                    XCTAssertEqual(saved.turnPartRole, "steer")
                    XCTAssertEqual(saved.sendState, .delivered)
                    XCTAssertEqual(result.filter { $0.id == 514 }.map(\.content), [text])
                    return result
                }
                _ = try heal(page)
                let full = try heal(rows)
                let turn = RunTranscriptSettle.settle(messages: full, anchorRowID: 445)
                XCTAssertEqual(turn.userRowID, 445)
                XCTAssertEqual(turn.assistantRowID, 515)
                XCTAssertEqual(turn.displayTexts, ["核对完毕"])
                XCTAssertEqual(turn.toolCards.count, 34)
                let run = RunLedgerEntry(threadID: thread.id.uuidString, sessionID: "long-redirect",
                                         runID: "run-445", idempotencyKey: "original-445",
                                         userEntryID: owner.id.uuidString, submittedAt: owner.createdAt)
                state.applySettledTurnData(thread: thread, entry: run, settled: turn, statusHint: nil,
                                           context: context, presentation: .init())
                _ = try heal(page)
                let answers = thread.sortedEntries.filter { $0.role == "assistant" && $0.serverRowID == 515 }
                XCTAssertEqual(answers.compactMap(\.turnOwnerID), [owner.id])
                XCTAssertEqual(answers.map(\.content), ["核对完毕"])
            }
        }
    }

    func testLongRedirectDoesNotClaimAnotherSubmissionWithIdenticalText() throws {
        let state = AppState(demoMode: .connectPage)
        let context = try makeContext()
        let (thread, owner, sent) = try deliveredRedirect(in: context)
        let page = try longRedirectPage(text: sent.content, otherSubmission: "independent-514")
        for _ in 0..<2 {
            let result = state.healMissingUserEntries(
                thread: thread, sessionID: "long-redirect", messages: page, context: context)
            try context.save()
            XCTAssertNil(sent.serverRowID)
            XCTAssertEqual(sent.turnOwnerID, owner.id)
            XCTAssertEqual(sent.sendState, .delivered)
            XCTAssertEqual(thread.sortedEntries.filter { $0.role == "user" }.count, 3)
            let other = try XCTUnwrap(thread.sortedEntries.first { $0.serverRowID == 514 })
            XCTAssertNotEqual(other.id, sent.id)
            XCTAssertEqual(other.content, sent.content)
            XCTAssertTrue(other.startsChatTurn)
            XCTAssertNil(RunTranscriptSettle.settle(messages: result, anchorRowID: 445).assistantRowID)
            XCTAssertEqual(RunTranscriptSettle.settle(messages: result, anchorRowID: 514).assistantRowID, 515)
        }
    }

    func testInterruptedSteerRequiresUniqueDeliveredMessageAndItsOwnTurn() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "主聊")
        let side = ChatThread(title: "旁聊")
        context.insert(thread)
        context.insert(side)
        let owner = ChatEntry(role: "user", content: "原问题", thread: thread)
        owner.serverRowID = 204
        context.insert(owner)
        func steer() -> ChatEntry {
            let entry = ChatEntry(role: "user", content: "继续", thread: thread)
            entry.turnPartRole = "steer"
            entry.turnOwnerID = owner.id
            entry.clientMessageID = entry.id.uuidString
            entry.sendStateRaw = ChatSendState.delivered.rawValue
            context.insert(entry)
            return entry
        }
        let first = steer()
        let hidden = SessionMessage(id: 205, role: "assistant", content: "", displayKind: "hidden")
        let plain = SessionMessage(id: 206, role: "user", content: "继续")
        let wrongID = SessionMessage(id: 206, role: "user", content: "继续", submissionID: "other")
        let later = SessionMessage(id: 210, role: "user", content: "另一轮")
        let other = SessionMessage(id: 211, role: "assistant", content: "", displayKind: "hidden")
        let repeated = SessionMessage(id: 212, role: "user", content: "继续")
        try context.save()
        for page in [[plain], [hidden, wrongID], [later, other, repeated], [hidden, plain, other, repeated]] {
            XCTAssertEqual(SessionHistoryInserter.bindInterruptedSteers(page, in: thread, context: context), 0)
        }
        let page = [hidden, plain]
        XCTAssertEqual(SessionHistoryInserter.bindInterruptedSteers(page, in: side, context: context), 0)
        first.sendStateRaw = ChatSendState.pending.rawValue
        XCTAssertEqual(SessionHistoryInserter.bindInterruptedSteers(page, in: thread, context: context), 0)
        first.sendStateRaw = ChatSendState.delivered.rawValue
        let second = steer()
        try context.save()
        XCTAssertEqual(SessionHistoryInserter.bindInterruptedSteers(page, in: thread, context: context), 0)
        XCTAssertNil(first.serverRowID)
        XCTAssertNil(second.serverRowID)
        XCTAssertEqual(thread.entries.count, 3)
    }

    func testBackfillRepairsPinnedProjectionAndDropsPreviouslyVisibleMachineRows() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "测试")
        context.insert(thread)
        let stored = ChatEntry(role: "user", content: "较长的内部消息", thread: thread)
        stored.serverRowID = 1
        let hidden = ChatEntry(role: "user", content: "内部消息", thread: thread)
        hidden.serverRowID = 2
        context.insert(stored)
        context.insert(hidden)
        try context.save()
        let data = Data("""
        [{"id":1,"role":"user","content":"较长的内部消息","display_content":"提问"},
         {"id":2,"role":"user","content":"内部消息","display_metadata":{"model_only":true}}]
        """.utf8)
        let rows = try JSONDecoder().decode([SessionMessage].self, from: data)
        let visible = SessionHistoryImport.visibleTranscript(rows)
        let hiddenIDs = SessionHistoryInserter.hiddenRowIDs(messages: rows, visible: visible)
        var changed = false
        SessionHistoryInserter.reconcileReactions(
            items: SessionHistoryImport.richItems(from: visible), entries: thread.entries,
            didRepairProjection: { changed = true })
        XCTAssertTrue(changed)
        XCTAssertEqual(stored.content, "提问")
        XCTAssertEqual(SessionHistoryInserter.deleteHiddenEntries(hiddenIDs, entries: thread.entries, context: context), 1)
        try context.save()
        XCTAssertEqual(thread.entries.map(\.id), [stored.id])
    }

    func testImportedSteerIsNotANewTurnAndPreservesItsWords() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "测试")
        context.insert(thread)
        let messages = [
            SessionMessage(id: 1, role: "user", content: "查日志"),
            SessionMessage(id: 2, role: "assistant", content: "发现问题", reasoningContent: "摘要一"),
            SessionMessage(id: 3, role: "user",
                content: "[OUT-OF-BAND USER MESSAGE — a direct message from the user]\n只看今天\n[/OUT-OF-BAND USER MESSAGE]",
                displayKind: "steer"),
            SessionMessage(id: 4, role: "assistant", content: "完成", reasoningContent: "摘要二")
        ]
        let entries = SessionHistoryInserter.insertReturningEntries(
            items: SessionHistoryImport.richItems(from: messages), into: thread, context: context)
        try context.save()
        XCTAssertEqual(entries.filter(\.startsChatTurn).map(\.content), ["查日志"])
        XCTAssertEqual(entries.first(where: { $0.turnPartRole == "steer" })?.content, "只看今天")
        let plan = ChatView.settledTurnProjection(entries.map(ChatView.EntryRenderItem.entry))
        XCTAssertEqual(plan.steps.count, 1)
        XCTAssertEqual(plan.steps.values.first?.steps.map(\.text), ["摘要一\n\n摘要二"])
        XCTAssertTrue(plan.covered.isEmpty)
    }

    /// 纯思考（无正文/工具）：建载体条目，思考有处挂
    func testPureThinkingCarrier() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "t")
        context.insert(thread)
        let owner = UUID()
        TurnProcessPreservation.attachReasoning(
            "只想了想", thread: thread, ownerID: owner,
            context: context
        )
        let carriers = thread.entries.filter {
            $0.reasoning == "只想了想"
        }
        XCTAssertEqual(carriers.count, 1)
        XCTAssertEqual(carriers.first?.content, "")
        XCTAssertEqual(carriers.first?.turnOwnerID, owner)
    }

    /// 落定无正文只有工具卡：reasoning 挂工具条目，
    /// 聚合出思考行（锚工具条目）
    func testToolOnlyReasoningAttachesAndAggregates() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "t")
        context.insert(thread)
        let user = ChatEntry(role: "user", content: "问", thread: thread)
        context.insert(user)
        TurnProcessPreservation.insertProcessEntries(
            thread: thread, ownerID: user.id,
            toolCards: [card("t1")], texts: [],
            reasoning: "查之前先想", context: context
        )
        let toolEntry = try XCTUnwrap(
            thread.entries.first { $0.role == "tool" })
        XCTAssertEqual(toolEntry.reasoning, "查之前先想")
        let summaries = ChatView.settledTurnSteps([
            .entry(user), .traceGroup([toolEntry]),
        ])
        let summary = try XCTUnwrap(summaries[toolEntry.id])
        XCTAssertEqual(
            summary.steps.map(\.kind), [.thought, .progress])
        XCTAssertEqual(summary.steps.first?.text, "查之前先想")
    }

    /// 首段双落定幂等跳过：reasoning 补写到既有条目
    func testAttachReasoningFillsExistingEntry() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "t")
        context.insert(thread)
        let existing = ChatEntry(
            role: "assistant", content: "答复", thread: thread)
        existing.serverRowID = 42
        context.insert(existing)
        TurnProcessPreservation.attachReasoning(
            "补写的思考", thread: thread, ownerID: UUID(),
            candidates: [existing], context: context
        )
        XCTAssertEqual(existing.reasoning, "补写的思考")
        // 已有思考不覆写
        TurnProcessPreservation.attachReasoning(
            "不许覆盖", thread: thread, ownerID: UUID(),
            candidates: [existing], context: context
        )
        XCTAssertEqual(existing.reasoning, "补写的思考")
    }

    /// 失败轮过程入账：工具+已流正文+思考全保留
    func testFailedTurnProcessPreserved() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "t")
        context.insert(thread)
        let owner = UUID()
        TurnProcessPreservation.insertProcessEntries(
            thread: thread, ownerID: owner,
            toolCards: [card("t1")],
            texts: ["查到一半"],
            reasoning: "失败前的思考", context: context
        )
        XCTAssertEqual(
            thread.entries.filter { $0.role == "tool" }.count, 1)
        let answer = try XCTUnwrap(thread.entries.first {
            $0.role == "assistant" && $0.content == "查到一半"
        })
        XCTAssertEqual(answer.reasoning, "失败前的思考")
        XCTAssertEqual(answer.turnOwnerID, owner)
    }

    /// 半截纯思考载体晋升后聚合仍出思考行；
    /// 半截条目在聚合层不撤行
    func testPartialThinkingAggregates() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "t")
        context.insert(thread)
        let user = ChatEntry(role: "user", content: "问", thread: thread)
        context.insert(user)
        let carrier = ChatEntry(
            role: "assistant", content: "", thread: thread,
            reasoning: "半截思考")
        carrier.turnOwnerID = user.id
        carrier.turnPartRole = "partialText"
        context.insert(carrier)
        var summaries = ChatView.settledTurnSteps([
            .entry(user), .entry(carrier),
        ])
        XCTAssertEqual(
            summaries[carrier.id]?.steps.first?.text, "半截思考")
        XCTAssertTrue(TurnProcessPreservation.promotePartials(
            in: thread, ownerID: user.id.uuidString))
        XCTAssertEqual(carrier.turnPartRole, "narration")
        summaries = ChatView.settledTurnSteps([
            .entry(user), .entry(carrier),
        ])
        XCTAssertEqual(
            summaries[carrier.id]?.steps.first?.text, "半截思考")
    }

    /// vault 回执轮（user 行不上屏）思考不串入上一轮：
    /// owner 变化即新轮聚合
    func testVaultTurnReasoningNotMergedIntoPrevious() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "t")
        context.insert(thread)
        let user = ChatEntry(role: "user", content: "问", thread: thread)
        context.insert(user)
        let first = ChatEntry(
            role: "assistant", content: "第一答", thread: thread,
            reasoning: "第一轮思考")
        first.turnOwnerID = user.id
        first.turnPartRole = "answer"
        context.insert(first)
        let vaultOwner = UUID()
        let second = ChatEntry(
            role: "assistant", content: "凭据轮答复", thread: thread,
            reasoning: "凭据轮思考")
        second.turnOwnerID = vaultOwner
        second.turnPartRole = "answer"
        context.insert(second)
        let summaries = ChatView.settledTurnSteps([
            .entry(user), .entry(first), .entry(second),
        ])
        XCTAssertEqual(
            summaries[first.id]?.steps.map(\.text), ["第一轮思考"])
        XCTAssertEqual(
            summaries[second.id]?.steps.map(\.text), ["凭据轮思考"])
        XCTAssertEqual(
            summaries[second.id]?.key,
            ChatView.thinkingRowKey(token: vaultOwner.uuidString))
    }

    /// 历史打开：reasoning 条目聚合出思考行
    func testHistoryReasoningRow() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "t")
        context.insert(thread)
        let user = ChatEntry(role: "user", content: "问", thread: thread)
        context.insert(user)
        let answer = ChatEntry(
            role: "assistant", content: "历史答复", thread: thread,
            reasoning: "历史思考原文")
        answer.turnPartRole = "answer"
        context.insert(answer)
        let summaries = ChatView.settledTurnSteps([
            .entry(user), .entry(answer),
        ])
        XCTAssertEqual(
            summaries[answer.id]?.steps.first?.text, "历史思考原文")
    }

    /// 半截前半截＋状态路后半截拼齐；段思考已含
    /// 半截时不重复拼
    func testMergedReasoning() {
        XCTAssertEqual(
            TurnProcessPreservation.mergedReasoning(
                settled: "后半截", partial: "前半截"),
            "前半截\n\n后半截")
        XCTAssertEqual(
            TurnProcessPreservation.mergedReasoning(
                settled: "前半截\n\n后半截", partial: "前半截"),
            "前半截\n\n后半截")
        XCTAssertEqual(
            TurnProcessPreservation.mergedReasoning(
                settled: nil, partial: "只有半截"),
            "只有半截")
        XCTAssertNil(TurnProcessPreservation.mergedReasoning(
            settled: nil, partial: nil))
    }
}

@MainActor
final class LiveReasoningFlowTests: XCTestCase {
    func testStreamingDisplayRequiresPermissionAndFinalSnapshotReplacesDeltas() throws {
        let a = ChatLiveTurnStore(), b = ChatLiveTurnStore()
        let first = RunEventEnvelope(seq: 1, event: .reasoningDelta("检查"))
        let next = RunEventEnvelope(seq: 2, event: .reasoningDelta("进度"))
        _ = a.applyEvent(first, now: 0, displayReasoningStream: true)
        _ = a.applyEvent(next, now: 1, displayReasoningStream: true)
        _ = b.applyEvent(first, now: 0)
        _ = b.applyEvent(.init(seq: 1, event: .reasoningDelta("只计时")), now: 1)
        let id = try XCTUnwrap(a.structureParts.first?.id)
        XCTAssertEqual(a.turnParts.reasoningPreview, "检查进度")
        XCTAssertNil(b.turnParts.reasoningPreview)
        XCTAssertTrue(ChatRowBuilder.processSteps(parts: b.structureParts, phase: .live).allSatisfy(\.text.isEmpty))
        XCTAssertTrue(ChatRowBuilder.processSteps(parts: a.structureParts, phase: .live,
                                                   visibility: .init(showReasoning: false)).isEmpty)
        XCTAssertTrue(a.turnParts.fullTextSegments.isEmpty)
        _ = a.applyEvent(.init(seq: 3, event: .reasoningAvailable("进度摘要")), now: 3)
        XCTAssertEqual(a.structureParts.count, 1)
        XCTAssertEqual(a.structureParts.first?.id, id)
        XCTAssertEqual(a.turnParts.reasoningPreview, "进度摘要")
        XCTAssertNil(b.turnParts.reasoningPreview)
        a.reset()
        XCTAssertTrue(a.structureParts.isEmpty)
    }

    func testExpandedReaderIsScopedToItsRowAndConversation() {
        let ledger = ChatRowStateLedger()
        let key = ChatRowBuilder.processKey(token: "a")
        ledger.setExpansion(true, for: key)
        let a = ledger.processReader(for: key)
        XCTAssertTrue(a === ledger.processReader(for: key))
        XCTAssertFalse(a === ledger.processReader(for: ChatRowBuilder.processKey(token: "b")))
        ledger.setExpansion(false, for: key)
        let reopened = ledger.processReader(for: key)
        XCTAssertFalse(a === reopened)
        ledger.resetProcessReaders()
        XCTAssertFalse(reopened === ledger.processReader(for: key))
    }

    func testExpandedLiveFooterFollowsGrowthPausesAndReturnsToLatest() async throws {
        let store = ChatLiveTurnStore()
        let reader = ProcessInlineReadingState()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func find(_ name: String, in view: UIView) -> UIView? {
            if view.accessibilityIdentifier == name { return view }
            for child in view.subviews {
                if let match = find(name, in: child) { return match }
            }
            return nil
        }
        var total = 0
        var sequence = 0
        func render(_ count: Int, dark: Bool = false, large: Bool = false) async throws -> UIScrollView {
            let delta = (total..<(total + count)).map { i in
                "正在核对第 \(i + 1) 项服务的检查结果，确认连接状态与响应时间。"
            }.joined(separator: "\n\n")
            total += count
            sequence += 1
            _ = store.applyEvent(.init(seq: sequence, event: .reasoningDelta(delta + "\n\n")),
                                 now: TimeInterval(sequence), displayReasoningStream: true)
            let summary = ChatRowBuilder.processSummary(parts: store.structureParts, token: "live-1", phase: .live)
            let footer = ChatLiveActivityFooter(store: store, agentName: "Hermes", phaseLabel: "思考中",
                showsActivity: true, expanded: true, steps: ProcessInlineStep.steps(from: summary),
                onToggle: {}, startedAt: Date().addingTimeInterval(-16))
            host.overrideUserInterfaceStyle = dark ? .dark : .light
            host.rootView = AnyView(footer
                .environment(\.processInlineReader, reader)
                .environment(\.dynamicTypeSize, large ? .accessibility5 : .large)
                .frame(maxWidth: 375, alignment: .leading))
            try await Task.sleep(for: .milliseconds(450))
            host.view.layoutIfNeeded()
            return try XCTUnwrap(find("chat.turnSteps.viewport", in: host.view) as? UIScrollView)
        }
        func capture(_ name: String) {
            let view = host.view!
            let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
                view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
            }
            let shot = XCTAttachment(image: image)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        var scroll = try await render(9)
        XCTAssertGreaterThan(scroll.contentOffset.y, 0)
        let original = scroll.contentOffset.y
        scroll = try await render(2)
        XCTAssertGreaterThan(scroll.contentOffset.y, original)
        XCTAssertEqual(scroll.contentOffset.y, scroll.contentSize.height - scroll.bounds.height, accuracy: 1)
        let fade = try XCTUnwrap(scroll.layer.mask as? CAGradientLayer)
        XCTAssertEqual(fade.locations?[2].doubleValue ?? 0, 1, accuracy: 0.001)
        capture("reasoning-following")
        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        scroll.contentOffset.y = 30
        scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
        scroll = try await render(3)
        XCTAssertEqual(scroll.contentOffset.y, 30, accuracy: 1)
        let latest = try XCTUnwrap(find("chat.turnSteps.latest", in: host.view) as? UIButton)
        XCTAssertFalse(latest.isHidden)
        XCTAssertLessThan(try XCTUnwrap((scroll.layer.mask as? CAGradientLayer)?.locations?[2].doubleValue), 1)
        capture("reasoning-reading")
        latest.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertTrue(reader.follows)
        XCTAssertEqual(scroll.contentOffset.y, scroll.contentSize.height - scroll.bounds.height, accuracy: 1)
        scroll = try await render(1, dark: true, large: true)
        XCTAssertLessThanOrEqual(scroll.bounds.width, 375)
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        XCTAssertEqual(scroll.contentOffset.y, scroll.contentSize.height - scroll.bounds.height, accuracy: 1)
        capture("reasoning-dark-accessibility")
    }
}


final class ReasoningEffortContractTests: XCTestCase {
    func testLadderAndProviderSpecificCapabilities() throws {
        XCTAssertEqual(ReasoningEffortLevel.allCases.map(\.rawValue),
                       ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"])
        let options: JSONValue = .object([
            "model": .string("demo"),
            "providers": .array([
                .object(["is_current": .bool(false)]),
                .object(["is_current": .bool(true), "slug": .string("active"),
                    "capabilities": .object(["demo": .object([
                        "reasoning": .bool(true), "can_disable_reasoning": .bool(false),
                        "reasoning_efforts": .array([.string("ultra"), .string("xhigh")]),
                        "fast": .bool(true)
                    ])])])
            ])
        ])
        let caps = try XCTUnwrap(ReasoningModelCapabilities(model: "demo", options: options))
        XCTAssertTrue(caps.fast)
        XCTAssertEqual(caps.levels, [.xhigh, .ultra])
        XCTAssertNil(ReasoningModelCapabilities(model: "changed", options: options))
    }

    func testDisabledAndUnspecifiedReasoning() throws {
        let options: JSONValue = .object(["model": .string("plain"), "providers": .array([
            .object(["is_current": .bool(true), "capabilities": .object([
                "plain": .object(["reasoning": .bool(false)])
            ])])
        ])])
        let caps = try XCTUnwrap(ReasoningModelCapabilities(model: "plain", options: options))
        XCTAssertTrue(caps.levels.isEmpty)
        XCTAssertFalse(caps.fast)
        let generic = try XCTUnwrap(ReasoningModelCapabilities(
            model: "unlisted", options: .object(["model": .string("unlisted")])))
        XCTAssertEqual(generic.levels, ReasoningEffortLevel.allCases)
    }

    func testWriteTouchesOnlyChosenFieldAndRequiresMatchingReadback() {
        let effort = ReasoningConfigChange.effort(.xhigh)
        let patch = effort.patch(model: "a")
        XCTAssertEqual(patch, ["agent": .object(["reasoning_overrides": .object(["a": .string("xhigh")])])])
        XCTAssertTrue(effort.confirmed(model: "a", config: patch))
        XCTAssertFalse(effort.confirmed(model: "b", config: patch))
        XCTAssertFalse(ReasoningConfigChange.effort(.ultra).confirmed(model: "a", config: patch))
        XCTAssertEqual(ReasoningConfigChange.level(.bool(false)), ReasoningEffortLevel.none)
        XCTAssertFalse(ReasoningConfigChange.fast(false).confirmed(model: "a", config: [:]))
        XCTAssertTrue(ReasoningConfigChange.fast(true).confirmed(
            model: "a", config: ["agent": .object(["service_tier": .string("priority")])]))
        XCTAssertNil(ReasoningConfigChange.fastState("auto"))
    }
}
