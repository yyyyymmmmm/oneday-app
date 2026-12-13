import OneDayCore
import SwiftData
import XCTest
@testable import OneDayApp

/// 收敛包（2026-11-24）App 层验收：带引用消息回补
/// 全链（导入拆解→落盘回填槽位→再同步不新增行，
/// P3-1/P4-1）与存量收敛（修复前落盘的线格式原文
/// 行原地规范化、同指纹重复行在同步时合并）。
@MainActor
final class HistoryConvergeFixTests: XCTestCase {
    private var swiftDataMount = SwiftDataTestMount()

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([ChatThread.self, ChatEntry.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true
            )]
        )
        swiftDataMount.retain(container)
        return container
    }

    func testRunSessionFollowsMainBindingAndRejectsReboundOrDeletedSideChat() throws {
        let context = try makeContainer().mainContext
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        let main = ChatThread(title: "主聊")
        let side = ChatThread(title: "旁聊")
        context.insert(main)
        context.insert(side)
        try context.save()
        let primary = "oneday-main-binding"
        state.sessionLedger.designateMainThread(main.id)
        state.sessionLedger.setMainServerSessionID(primary)
        XCTAssertTrue(state.ownsRunSession(primary, thread: main, context: context))
        XCTAssertFalse(state.ownsRunSession(primary, thread: side, context: context))
        main.serverSessionID = primary
        side.serverSessionID = "first-side"
        XCTAssertTrue(state.ownsRunSession("first-side", thread: side, context: context))
        side.serverSessionID = "second-side"
        XCTAssertFalse(state.ownsRunSession("first-side", thread: side, context: context))
        XCTAssertTrue(state.ownsRunSession("second-side", thread: side, context: context))
        state.sessionLedger.setMainServerSessionID("oneday-main-next")
        XCTAssertFalse(state.ownsRunSession(primary, thread: main, context: context))
        context.delete(side)
        XCTAssertFalse(state.ownsRunSession("second-side", thread: side, context: context))
    }

    func testOldTranscriptCannotClearNewSessionLedgerOrWriteIntoReboundThread() async throws {
        let context = try makeContainer().mainContext
        let thread = ChatThread(title: "会话")
        thread.serverSessionID = "new-session"
        context.insert(thread)
        try context.save()
        let script = RunsScript()
        script.messages = [SessionMessage(id: 1, role: "user", content: "旧问题"),
                           SessionMessage(id: 2, role: "assistant", content: "旧回答")]
        let state = AppState(client: ScriptedRunsClient(recorder: CatalogCallRecorder(), runs: script), demoMode: .connected)
        let old = RunLedgerEntry(threadID: thread.id.uuidString, sessionID: "old-session", runID: "old",
            idempotencyKey: "old-key", userEntryID: UUID().uuidString, submittedAt: Date())
        let new = RunLedgerEntry(threadID: thread.id.uuidString, sessionID: "new-session", runID: "new",
            idempotencyKey: "new-key", userEntryID: UUID().uuidString, submittedAt: Date())
        state.runLedger.upsert(old)
        state.runLedger.upsert(new)
        let settled = await state.settleRunFromTranscriptAtAppLevel(
            thread: thread, entry: old, statusHint: nil, context: context)
        XCTAssertFalse(settled)
        XCTAssertTrue(thread.entries.isEmpty)
        XCTAssertEqual(Set(state.runLedger.entries(forThreadID: thread.id).compactMap(\.runID)), ["old", "new"])
    }

    func testTailIgnoresOldResponseAfterSessionRebind() async throws {
        let context = try makeContainer().mainContext
        let thread = ChatThread(title: "当前会话")
        thread.serverSessionID = "first"
        context.insert(thread)
        let kept = ChatEntry(role: "assistant", content: "保留", thread: thread)
        kept.serverRowID = 1
        context.insert(kept)
        try context.save()
        var client = ScriptedSessionsClient()
        client.scriptedMessagePages["first|0"] = [
            SessionMessage(id: 1, role: "assistant", content: "已隐藏", displayKind: "hidden"),
            SessionMessage(id: 2, role: "assistant", content: "上一会话的回答")
        ]
        client.beforeMessagePageResponse = { _, _ in thread.serverSessionID = "second" }
        let state = AppState(client: client, demoMode: .connected)
        let changed = await SessionHistoryBackfiller(appState: state).syncTail(thread: thread, context: context)
        XCTAssertEqual(thread.serverSessionID, "second")
        XCTAssertEqual(changed, 0)
        XCTAssertEqual(thread.entries.map(\.content), ["保留"])
    }

    func testBackfillFailureCannotSetPendingOnReboundThread() async throws {
        let context = try makeContainer().mainContext
        let thread = ChatThread(title: "重绑")
        thread.serverSessionID = "old"
        thread.historyUnsynced = true
        context.insert(thread)
        try context.save()
        var client = ScriptedSessionsClient()
        client.beforeMessagePageResponse = { _, _ in
            thread.serverSessionID = "new"
            thread.historyUnsynced = false
            thread.historyLoadedCount = 7
        }
        let state = AppState(client: client, demoMode: .connected)
        let outcome = await SessionHistoryBackfiller(appState: state).backfill(thread: thread, context: context)
        XCTAssertEqual(outcome, .failed)
        XCTAssertEqual(thread.serverSessionID, "new")
        XCTAssertFalse(thread.historyUnsynced)
        XCTAssertEqual(thread.historyLoadedCount, 7)
    }

    func testDeletedThreadRejectsLateHistoryPage() async throws {
        let context = try makeContainer().mainContext
        let thread = ChatThread(title: "已删除")
        thread.serverSessionID = "removed"
        context.insert(thread)
        try context.save()
        var client = ScriptedSessionsClient()
        client.scriptedMessagePages["removed|0"] = [SessionMessage(id: 1, role: "assistant", content: "迟到的回复")]
        client.beforeMessagePageResponse = { _, _ in context.delete(thread) }
        let state = AppState(client: client, demoMode: .connected)
        let changed = await SessionHistoryBackfiller(appState: state).syncTail(thread: thread, context: context)
        XCTAssertEqual(changed, 0)
        try context.save()
        XCTAssertTrue(try context.fetch(FetchDescriptor<ChatThread>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<ChatEntry>()).isEmpty)
    }

    func testBackfillSharesServerRowsWithConcurrentTailAndKeepsSeparateRepeats() async throws {
        let context = try makeContainer().mainContext
        let thread = ChatThread(title: "重叠历史")
        thread.serverSessionID = "overlap"
        context.insert(thread)
        try context.save()
        var client = ScriptedSessionsClient()
        let page = [
            SessionMessage(id: 1, role: "user", content: "复述"),
            SessionMessage(id: 2, role: "assistant", content: "重复"),
            SessionMessage(id: 3, role: "assistant", content: "重复")
        ]
        client.scriptedMessagePages["overlap|0"] = page
        client.beforeMessagePageResponse = { _, _ in
            SessionHistoryInserter.insert(messages: Array(page.prefix(2)), into: thread, context: context)
        }
        let state = AppState(client: client, demoMode: .connected)
        let outcome = await SessionHistoryBackfiller(appState: state).backfill(thread: thread, context: context)
        XCTAssertEqual(outcome, .complete)
        SessionHistoryInserter.insert(messages: page, into: thread, context: context)
        XCTAssertEqual(thread.entries.compactMap(\.serverRowID).sorted(), [1, 2, 3])
    }

    func testTailSyncNeverMaterializesHiddenHistoryAsBubbles() async throws {
        let context = try makeContainer().mainContext
        let thread = ChatThread(title: "历史同步")
        thread.serverSessionID = "session-hidden-test"
        context.insert(thread)
        let stale = ChatEntry(role: "assistant", content: "旧缓存", thread: thread)
        stale.serverRowID = 3
        context.insert(stale)
        try context.save()
        let script = RunsScript()
        script.messages = [
            SessionMessage(id: 1, role: "user", content: "正常问题"),
            SessionMessage(id: 2, role: "user", content: "内部消息", displayKind: "hidden"),
            SessionMessage(id: 3, role: "assistant", content: "旧缓存"),
            SessionMessage(id: 3, role: "assistant", content: "内部回复", displayKind: "hidden"),
            SessionMessage(id: 4, role: "assistant", content: "正常回复")
        ]
        let state = AppState(client: ScriptedRunsClient(recorder: CatalogCallRecorder(), runs: script), demoMode: .connected)
        let sync = SessionHistoryBackfiller(appState: state)
        for _ in 0..<2 { _ = await sync.syncTail(thread: thread, context: context) }
        let stored = try context.fetch(FetchDescriptor<ChatEntry>())
        XCTAssertEqual(Set(stored.map(\.content)), ["正常问题", "正常回复"])
        XCTAssertEqual(stored.count, 2)
    }

    /// 主线双份全链（2026-12-13）：状态落定未钉
    /// 段（半截）在位，尾读拉回服务端全文只认领
    /// 原段钉行号、不新插——同回复只出现一次；
    /// 存量已双份（已钉＋未钉同文）尾读删残留。
    func testTailSegmentClaimAndStockDuplicateOnlyOnce() async throws {
        let context = try makeContainer().mainContext
        let thread = ChatThread(title: "主线")
        thread.serverSessionID = "session-dedup-test"
        context.insert(thread)
        let user = ChatEntry(role: "user", content: "问", thread: thread)
        user.serverRowID = 10
        context.insert(user)
        let segment = ChatEntry(
            role: "assistant", content: "答复前半", thread: thread)
        segment.turnOwnerID = user.id
        segment.turnPartRole = "answer"
        context.insert(segment)
        UnverifiedEntryStore.shared.mark(segment.id)
        defer { UnverifiedEntryStore.shared.clear(segment.id) }
        try context.save()
        let script = RunsScript()
        script.messages = [
            SessionMessage(id: 10, role: "user", content: "问"),
            SessionMessage(
                id: 11, role: "assistant", content: "答复前半与后半全文"),
        ]
        let state = AppState(
            client: ScriptedRunsClient(
                recorder: CatalogCallRecorder(), runs: script),
            demoMode: .connected)
        let sync = SessionHistoryBackfiller(appState: state)
        _ = await sync.syncTail(thread: thread, context: context)
        var assistants = thread.entries.filter { $0.role == "assistant" }
        XCTAssertEqual(assistants.count, 1)
        XCTAssertEqual(assistants.first?.id, segment.id)
        XCTAssertEqual(assistants.first?.serverRowID, 11)
        XCTAssertEqual(assistants.first?.content, "答复前半与后半全文")

        // 存量双份残留再入：尾读删未钉份，只留已钉
        let residue = ChatEntry(
            role: "assistant", content: "答复前半与后半全文",
            thread: thread)
        residue.turnOwnerID = user.id
        residue.turnPartRole = "answer"
        residue.createdAt = segment.createdAt
        context.insert(residue)
        try context.save()
        _ = await sync.syncTail(thread: thread, context: context)
        assistants = thread.entries.filter { $0.role == "assistant" }
        XCTAssertEqual(assistants.count, 1)
        XCTAssertEqual(assistants.first?.id, segment.id)
    }

    func testImageReplayRepairKeepsLocalOriginalAndDistinctServerRows() throws {
        let context = try makeContainer().mainContext
        let thread = ChatThread(title: "图片")
        context.insert(thread)
        let original = ChatEntry(role: "user", content: "正文", thread: thread)
        original.imageData = Data("abc".utf8)
        original.serverRowID = 9
        original.clientMessageID = UUID().uuidString
        context.insert(original)
        let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let path = "/cache/native-inputs/\(hash)/image.jpg"
        let paths = [path, "/another/photo.jpg"]
        let echo = ChatEntry(role: "user", content: "正文\n[screenshot]", thread: thread, remoteImagePaths: paths)
        echo.serverRowID = 9
        context.insert(echo)
        let repeated = ChatEntry(role: "user", content: "正文", thread: thread)
        repeated.serverRowID = 10
        context.insert(repeated)
        try context.save()
        for _ in 0..<2 { SessionHistoryInserter.repairUserImageRows(in: thread, context: context) }
        XCTAssertEqual(Set(thread.entries.map(\.id)), [original.id, repeated.id])
        XCTAssertEqual(original.remoteImagePaths, paths)
        XCTAssertEqual(original.additionalRemoteImages(local: original.allImageDatas), [paths[1]])
    }

    private let epoch = Date(timeIntervalSince1970: 1762000400)

    /// 本地原条：干净正文＋引用槽位（发送时落盘形态）
    @discardableResult
    private func makeLocalOriginal(
        in thread: ChatThread, context: ModelContext
    ) -> ChatEntry {
        let entry = ChatEntry(
            role: "user", content: "展开讲讲", thread: thread
        )
        entry.quoteRole = "assistant"
        entry.quoteContent = "原回答"
        entry.createdAt = epoch
        context.insert(entry)
        return entry
    }

    private func serverMessages() -> [SessionMessage] {
        [
            SessionMessage(
                id: 41, role: "assistant", content: "原回答",
                timestamp: 1762000399, displayKind: nil
            ),
            SessionMessage(
                id: 42, role: "user",
                content: "[引用 Hermes 的消息]\n原回答\n\n展开讲讲",
                timestamp: 1762000400, displayKind: nil
            ),
        ]
    }

    /// 全链：服务端线格式回补到已有本地原条的线程——
    /// 指纹判同不新增行、原条结构在位、对账钉桩落原条
    func testBackfillDoesNotDuplicateQuotedMessage() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "收敛全链")
        context.insert(thread)
        let original = makeLocalOriginal(in: thread, context: context)
        let assistant = ChatEntry(
            role: "assistant", content: "原回答", thread: thread
        )
        assistant.createdAt = Date(timeIntervalSince1970: 1762000399)
        context.insert(assistant)
        try context.save()

        // 回补一轮的落盘三步（与 Backfiller.ingest 同
        // 序）：对账 → 指纹过滤 → 落盘
        let items = SessionHistoryImport.richItems(
            from: serverMessages()
        )
        SessionHistoryInserter.reconcileReactions(
            items: items, entries: thread.entries
        )
        let existing = thread.entries.map {
            SessionHistoryInserter.fingerprint(of: $0)
        }
        let unseen = SessionHistorySync.unseenItems(
            items, existing: existing
        )
        XCTAssertTrue(
            unseen.isEmpty, "带引用消息不许再被判为本地没有"
        )
        SessionHistoryInserter.insert(
            items: unseen, into: thread, context: context
        )
        try context.save()
        XCTAssertEqual(thread.entries.count, 2)
        XCTAssertEqual(original.content, "展开讲讲")
        XCTAssertEqual(original.quoteContent, "原回答")
        XCTAssertEqual(original.serverRowID, 42)
    }

    /// 导入落盘：线格式 user 消息落成（干净正文＋引
    /// 用槽位），不再把线格式原文直写 content
    func testInsertFillsQuoteSlotsFromWireItem() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "导入落盘")
        context.insert(thread)
        let items = SessionHistoryImport.richItems(
            from: serverMessages()
        )
        SessionHistoryInserter.insert(
            items: items, into: thread, context: context
        )
        try context.save()
        let userEntry = try XCTUnwrap(
            thread.entries.first { $0.role == "user" }
        )
        XCTAssertEqual(userEntry.content, "展开讲讲")
        XCTAssertEqual(userEntry.quoteRole, "assistant")
        XCTAssertEqual(userEntry.quoteContent, "原回答")
    }

    /// 存量收敛：修复前回补落的重复行（正文＝线格式
    /// 原文、无槽位、带 serverRowID）与本地原条并存
    /// 时，一轮收敛后只剩一行——正文拆净、槽位与服
    /// 务端锚都在
    func testConvergeMergesPrefixedDuplicateRows() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "存量合并")
        context.insert(thread)
        makeLocalOriginal(in: thread, context: context)
        let legacy = ChatEntry(
            role: "user",
            content: "[引用 Hermes 的消息]\n原回答\n\n展开讲讲",
            thread: thread
        )
        legacy.createdAt = epoch
        legacy.serverRowID = 42
        context.insert(legacy)
        try context.save()
        XCTAssertEqual(thread.entries.count, 2)

        let removed = SessionHistoryInserter
            .convergeStockDuplicates(
                entries: thread.entries, context: context
            )
        try context.save()
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(thread.entries.count, 1)
        let keeper = try XCTUnwrap(thread.entries.first)
        XCTAssertEqual(keeper.content, "展开讲讲")
        XCTAssertEqual(keeper.quoteRole, "assistant")
        XCTAssertEqual(keeper.quoteContent, "原回答")
        XCTAssertEqual(keeper.serverRowID, 42)
    }

    /// 存量收敛·孤行：没有本地原条、只有修复前落的
    /// 原文行时，原地拆回（正文＋槽位），行数不变
    func testConvergeNormalizesLoneLegacyRowInPlace() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "存量孤行")
        context.insert(thread)
        let legacy = ChatEntry(
            role: "user",
            content: "[引用 我 的消息]\n我之前说的\n\n对，就是这个",
            thread: thread
        )
        legacy.createdAt = epoch
        legacy.serverRowID = 43
        context.insert(legacy)
        try context.save()

        let removed = SessionHistoryInserter
            .convergeStockDuplicates(
                entries: thread.entries, context: context
            )
        try context.save()
        XCTAssertEqual(removed, 0)
        XCTAssertEqual(thread.entries.count, 1)
        XCTAssertEqual(legacy.content, "对，就是这个")
        XCTAssertEqual(legacy.quoteRole, "user")
        XCTAssertEqual(legacy.quoteContent, "我之前说的")
    }

    /// 同文同秒连发钉：两条本地发送身份不同（或
    /// 两行号不同）时收敛全保留，不当孪生合并
    func testConvergeKeepsSameTextSameSecondRepeats() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "连发")
        context.insert(thread)
        for index in 0..<2 {
            let entry = ChatEntry(
                role: "user", content: "在吗", thread: thread
            )
            entry.createdAt = epoch
            entry.clientMessageID = "client-\(index)"
            context.insert(entry)
        }
        try context.save()
        let removed = SessionHistoryInserter
            .convergeStockDuplicates(
                entries: thread.entries, context: context
            )
        try context.save()
        XCTAssertEqual(removed, 0)
        XCTAssertEqual(thread.entries.count, 2)
    }

    /// 不误伤：正文互异、无引用的行收敛后全保留
    func testConvergeLeavesUnrelatedEntriesAlone() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "不误伤")
        context.insert(thread)
        for (index, text) in ["一问", "二问", "三问"].enumerated() {
            let entry = ChatEntry(
                role: "user", content: text, thread: thread
            )
            entry.createdAt = Date(
                timeIntervalSince1970: 1762000400 + Double(index)
            )
            context.insert(entry)
        }
        try context.save()
        let removed = SessionHistoryInserter
            .convergeStockDuplicates(
                entries: thread.entries, context: context
            )
        try context.save()
        XCTAssertEqual(removed, 0)
        XCTAssertEqual(thread.entries.count, 3)
    }
}

/// 历史成段二期 App 验收：兜底落定的未钉桩段绑回
/// 各自行身份（旁白不被终条覆写）、回补不重复落
/// 段、历史导入落盘后段序与思考在位。
@MainActor
final class HistorySegmentsAppTests: XCTestCase {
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

    private func interleavedMessages() -> [SessionMessage] {
        [
            SessionMessage(
                id: 10, role: "user", content: "明天天气如何",
                timestamp: 1762000000
            ),
            SessionMessage(
                id: 11, role: "assistant",
                content: "我先查一下天气",
                timestamp: 1762000001,
                reasoningContent: "先想第一步"
            ),
            SessionMessage(
                id: 12, role: "assistant", content: "",
                timestamp: 1762000002,
                toolCalls: [SessionToolCall(
                    id: "call-1", name: "web_search",
                    arguments: "{}"
                )],
                reasoningContent: "再想第二步"
            ),
            SessionMessage(
                id: 13, role: "tool",
                content: "{\"ok\":true}",
                timestamp: 1762000003,
                toolCallID: "call-1", toolName: "web_search"
            ),
            SessionMessage(
                id: 14, role: "assistant",
                content: "我先查一下天气，明天晴，最高 18 度。",
                timestamp: 1762000004,
                reasoningContent: "最后想第三步"
            ),
        ]
    }

    func testUnpinnedSegmentsBindToOwnRows() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "成段")
        context.insert(thread)
        // 状态 output 兜底落定形态：段在位、行号缺席、
        // 合成时刻（与服务端行时刻不等）
        let narration = ChatEntry(
            role: "assistant", content: "我先查一下天气",
            thread: thread
        )
        narration.createdAt = Date(
            timeIntervalSince1970: 1762000100
        )
        let final = ChatEntry(
            role: "assistant",
            content: "我先查一下天气，明天晴，最高 18 度。",
            thread: thread
        )
        final.createdAt = Date(
            timeIntervalSince1970: 1762000101
        )
        context.insert(narration)
        context.insert(final)
        try context.save()

        let items = SessionHistoryImport.richItems(
            from: interleavedMessages()
        )
        let bound = SessionHistoryInserter
            .bindUnpinnedSegments(
                items: items, entries: thread.entries,
                isUnverified: { _ in true }
            )
        XCTAssertEqual(Set(bound), [narration.id, final.id])
        XCTAssertEqual(narration.serverRowID, 11)
        XCTAssertEqual(narration.content, "我先查一下天气")
        XCTAssertEqual(final.serverRowID, 14)
        // 工具前的摘要随对应工具回补，工具后的摘要归最后一条答复。
        XCTAssertNil(narration.reasoning)
        XCTAssertEqual(items.first(where: { $0.toolCard?.id == "call-1" })?.reasoning,
                       "先想第一步\n\n再想第二步")
        XCTAssertEqual(final.reasoning, "最后想第三步")

        // 回补过滤（行号＋指纹）：已绑段不重复落盘
        let knownRowIDs = Set(
            thread.entries.compactMap(\.serverRowID)
        )
        let prints = thread.entries.map {
            SessionHistoryInserter.fingerprint(of: $0)
        }
        // 与生产同序：计数配对先行、行号过滤在后
        let unseen = SessionHistorySync.unseenItems(
            items, existing: prints
        ).filter { item in
            guard let rowID = item.serverRowID
            else { return true }
            return !knownRowIDs.contains(rowID)
        }
        XCTAssertFalse(unseen.contains {
            $0.role == "assistant"
        })
    }

    func testHistoryImportLandsSegmentsInOrder() throws {
        let context = try makeContext()
        let thread = ChatThread(title: "历史成段")
        context.insert(thread)
        SessionHistoryInserter.insert(
            messages: interleavedMessages(),
            into: thread, context: context
        )
        try context.save()
        let sorted = thread.sortedEntries
        XCTAssertEqual(
            sorted.map(\.role),
            ["user", "assistant", "tool", "assistant"]
        )
        XCTAssertEqual(
            sorted.map(\.content),
            ["明天天气如何", "我先查一下天气", "",
             "我先查一下天气，明天晴，最高 18 度。"]
        )
        XCTAssertEqual(
            sorted.map(\.serverRowID), [10, 11, nil, 14]
        )
        XCTAssertNil(sorted[1].reasoning)
        XCTAssertEqual(sorted[2].reasoning, "先想第一步\n\n再想第二步")
        XCTAssertEqual(sorted[3].reasoning, "最后想第三步")
        let summary = try XCTUnwrap(ChatView.settledTurnSteps([
            .entry(sorted[0]), .entry(sorted[1]), .traceGroup([sorted[2]]), .entry(sorted[3])
        ]).values.first)
        XCTAssertEqual(summary.steps.filter { $0.kind == .thought }.map(\.text),
                       ["先想第一步\n\n再想第二步", "最后想第三步"])
    }
}
