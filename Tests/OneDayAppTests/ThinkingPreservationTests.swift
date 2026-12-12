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
