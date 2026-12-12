import OneDayCore
import OneDayDesign
import SwiftData
import XCTest
@testable import OneDayApp

/// 同轮去重＋组间距包（2026-12-02）App 层验收：
/// ①间距数值新旧对照——同组小距走 chatGroupGap
/// （梯队 spacingXS=4）、轮间距保持 spacingL=24
/// （现行 rowSpacing 喂入值，一字未动）；②存量
/// 收敛第③步集成——已落盘的累积快照对在回补收
/// 敛时只留最终版，真实消息与已钉桩行不误伤。
@MainActor
final class TurnGroupingPackageTests: XCTestCase {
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

    private let epoch = Date(timeIntervalSince1970: 1762000400)

    @discardableResult
    private func addEntry(
        role: String, content: String, seconds: Double,
        serverRowID: Int? = nil,
        in thread: ChatThread, context: ModelContext
    ) -> ChatEntry {
        let entry = ChatEntry(
            role: role, content: content, thread: thread
        )
        entry.createdAt = epoch.addingTimeInterval(seconds)
        entry.serverRowID = serverRowID
        context.insert(entry)
        return entry
    }

    // MARK: - 间距数值

    func testGapTokenValuesNewVsOld() {
        // 同组小距：梯队最小档 4（iMessage/微信同
        // 组量级），新令牌单源
        XCTAssertEqual(OneDayMetrics.chatGroupGap, 4)
        XCTAssertEqual(
            OneDayMetrics.chatGroupGap, OneDayMetrics.spacingXS
        )
        // 轮间距：现行喂入值 spacingL=24 不动——
        // 本包只给同组行加小距覆盖，跨轮几何与改
        // 前逐值一致
        XCTAssertEqual(OneDayMetrics.spacingL, 24)
        XCTAssertLessThan(
            OneDayMetrics.chatGroupGap, OneDayMetrics.spacingL
        )
    }

    func testConvergeCarriesThoughtTimingAndOwnerToServerCopy() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "同轮回补")
        context.insert(thread)
        let local = addEntry(role: "assistant", content: "结果", seconds: 1.1,
                             in: thread, context: context)
        let owner = UUID()
        local.turnOwnerID = owner
        local.turnPartRole = "answer"
        local.reasoning = "公开摘要"
        local.reasoningSeconds = 4
        let remote = addEntry(role: "assistant", content: "结果", seconds: 1.2, serverRowID: 21,
                              in: thread, context: context)
        try context.save()
        XCTAssertEqual(SessionHistoryInserter.convergeStockDuplicates(
            entries: thread.entries, context: context), 1)
        try context.save()
        XCTAssertEqual(remote.reasoning, "公开摘要")
        XCTAssertEqual(remote.reasoningSeconds, 4)
        XCTAssertEqual(remote.turnOwnerID, owner)
        XCTAssertEqual(remote.turnPartRole, "answer")
        XCTAssertEqual(SessionHistoryInserter.convergeStockDuplicates(
            entries: thread.entries, context: context), 0)
    }

    func testConvergeProtectsDifferentOwnersAndConflictingThoughts() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "跨轮保护")
        context.insert(thread)
        let first = addEntry(role: "assistant", content: "相同", seconds: 1.1,
                             in: thread, context: context)
        let second = addEntry(role: "assistant", content: "相同", seconds: 1.2,
                              in: thread, context: context)
        let third = addEntry(role: "assistant", content: "相同后缀", seconds: 2,
                             in: thread, context: context)
        first.turnOwnerID = UUID()
        second.turnOwnerID = UUID()
        third.turnOwnerID = second.turnOwnerID
        first.reasoning = "上一轮"
        second.reasoning = "本轮"
        third.reasoning = "本轮另一阶段"
        try context.save()
        XCTAssertEqual(SessionHistoryInserter.convergeStockDuplicates(
            entries: thread.entries, context: context), 0)
        try context.save()
        XCTAssertEqual(thread.entries.count, 3)
        XCTAssertEqual(second.reasoning, "本轮")
        XCTAssertEqual(third.reasoning, "本轮另一阶段")
    }

    func testConvergeNeverAttachesLateThoughtToNextOwnerlessReply() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "迟到回补")
        context.insert(thread)
        let old = addEntry(role: "user", content: "一", seconds: 1, in: thread, context: context)
        addEntry(role: "user", content: "二", seconds: 2, in: thread, context: context)
        let late = addEntry(role: "assistant", content: "完成", seconds: 3.1, in: thread, context: context)
        late.turnOwnerID = old.id
        late.reasoning = "上一轮摘要"
        let current = addEntry(role: "assistant", content: "完成", seconds: 3.2,
                               serverRowID: 42, in: thread, context: context)
        try context.save()
        XCTAssertEqual(SessionHistoryInserter.convergeStockDuplicates(
            entries: thread.entries, context: context), 0)
        try context.save()
        XCTAssertNil(current.reasoning)
        XCTAssertNil(current.turnOwnerID)
    }

    func testConvergePreservesMeasuredTimeAcrossSnapshotChain() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "累计快照")
        context.insert(thread)
        let partial = addEntry(role: "assistant", content: "一", seconds: 1,
                               in: thread, context: context)
        partial.reasoning = "摘要"
        partial.reasoningSeconds = 7
        let full = addEntry(role: "assistant", content: "一二", seconds: 2,
                            in: thread, context: context)
        try context.save()
        XCTAssertEqual(SessionHistoryInserter.convergeStockDuplicates(
            entries: thread.entries, context: context), 1)
        try context.save()
        XCTAssertEqual(full.reasoning, "摘要")
        XCTAssertEqual(full.reasoningSeconds, 7)
    }

    // MARK: - 存量收敛第③步

    /// 截图事故存量形态：同轮两条未钉桩累积快照
    /// （后条＝前条全文＋续写）→ 收敛删前条、留
    /// 最终版，用户行不动
    func testConvergeRemovesCumulativeSnapshotPair() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "累积存量")
        context.insert(thread)
        addEntry(
            role: "user", content: "还在干活吗", seconds: 0,
            in: thread, context: context
        )
        addEntry(
            role: "assistant",
            content: "我查到已有同名协议扩展。我继续修，不再只报状态。",
            seconds: 10, in: thread, context: context
        )
        let final = addEntry(
            role: "assistant",
            content: "我查到已有同名协议扩展。我继续修，不再只报状态。我在干。先精确补到现有协议扩展里。",
            seconds: 20, in: thread, context: context
        )
        try context.save()
        XCTAssertEqual(thread.entries.count, 3)

        let removed = SessionHistoryInserter
            .convergeStockDuplicates(
                entries: thread.entries, context: context
            )
        try context.save()
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(thread.entries.count, 2)
        XCTAssertTrue(thread.entries.contains { $0.id == final.id })
        XCTAssertEqual(
            thread.entries.filter { $0.role == "assistant" }.count, 1
        )
    }

    /// 不误删：同轮真实连续两条不同消息（互不为
    /// 前缀）收敛后全保留
    func testConvergeKeepsRealConsecutiveAssistantMessages() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "真实连发")
        context.insert(thread)
        addEntry(
            role: "user", content: "看看构建为什么失败",
            seconds: 0, in: thread, context: context
        )
        addEntry(
            role: "assistant",
            content: "我先看失败摘要，定位是哪一处编译断点。",
            seconds: 10, in: thread, context: context
        )
        addEntry(
            role: "assistant",
            content: "查到了：协议扩展里缺一个会话适配方法，我现在补上。",
            seconds: 20, in: thread, context: context
        )
        try context.save()

        let removed = SessionHistoryInserter
            .convergeStockDuplicates(
                entries: thread.entries, context: context
            )
        try context.save()
        XCTAssertEqual(removed, 0)
        XCTAssertEqual(thread.entries.count, 3)
    }

    /// 身份优先：两行都已钉桩、互为前缀＝服务端
    /// 真行（模型真实复述）→ 收敛不删
    func testConvergeKeepsPinnedPrefixPair() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let thread = ChatThread(title: "钉桩前缀对")
        context.insert(thread)
        addEntry(
            role: "user", content: "报进度", seconds: 0,
            in: thread, context: context
        )
        addEntry(
            role: "assistant", content: "先说结论。",
            seconds: 10, serverRowID: 687,
            in: thread, context: context
        )
        addEntry(
            role: "assistant", content: "先说结论。再补细节。",
            seconds: 20, serverRowID: 689,
            in: thread, context: context
        )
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
