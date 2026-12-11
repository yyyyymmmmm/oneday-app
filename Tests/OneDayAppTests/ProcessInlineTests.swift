import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import XCTest

@testable import OneDayApp

/// 思考原地展开钉测（2026-12-05 先生给图定版）：
/// 直播步派生序、失败文字呈现、展开区行高合成、
/// 摘要账本身份。呈现形态由装配截图另验。
final class ProcessInlineTests: XCTestCase {

    @MainActor
    func testToolBoundaryPublishesSealedTextAndStartsAFreshBubble() throws {
        let store = ChatLiveTurnStore()
        let previous = String(repeating: "先查一下结果。", count: 16)
        store.appendTextDelta(previous, now: 1)
        store.publish(now: 1)
        let first = try XCTUnwrap(store.structureParts.first)
        XCTAssertLessThan(store.publishedSegments[first.id]?.count ?? 0, previous.count)

        store.sealCurrentText(now: 2)
        store.appendTool(card: ToolCard(id: "tool", toolName: "terminal",
            category: .terminal, title: "运行命令", summary: "", result: nil,
            resultFailed: false), interactive: false, now: 2)
        store.publish(now: 2, flush: true)
        XCTAssertEqual(store.publishedSegments[first.id], previous)
        XCTAssertTrue(store.hasRunningTool)
        XCTAssertFalse(store.hasOpenPublishedText)

        store.appendTextDelta("最终答复", now: 3)
        store.publish(now: 3, flush: true)
        let final = try XCTUnwrap(store.structureParts.last)
        XCTAssertNotEqual(first.id, final.id)
        XCTAssertEqual(store.publishedSegments[first.id], previous)
        XCTAssertEqual(store.publishedSegments[final.id], "最终答复")
        XCTAssertTrue(store.hasOpenPublishedText)
        XCTAssertEqual(ProcessInlineStep.activitySteps(from: store.structureParts).map(\.text), [previous, "运行命令"])
    }

    func testLiveStepsKeepArrivalOrderAndSkipText() {
        var timeline = OrderedTurnParts()
        timeline.appendThinking("先想想从哪查", now: 0)
        timeline.appendTool(
            card: ToolCard(
                id: "t1", toolName: "terminal",
                category: .terminal, title: "执行命令",
                summary: "docker ps", result: nil,
                resultFailed: false
            ),
            interactive: false, now: 1
        )
        timeline.updateTool(
            card: ToolCard(
                id: "t1", toolName: "terminal",
                category: .terminal, title: "执行命令",
                summary: "docker ps", result: "x",
                resultFailed: true
            ),
            interactive: false, now: 2
        )
        timeline.openTextSegment(index: 0, now: 3)
        timeline.appendThinking("再想想下一步", now: 4)

        let steps = ProcessInlineStep.liveSteps(from: timeline.parts)
        XCTAssertEqual(steps.map(\.kind), [.thought, .progress, .thought])
        XCTAssertEqual(steps[0].text, "先想想从哪查")
        XCTAssertEqual(steps[1].text, "执行命令")
        // 失败只以文字呈现，不标红
        XCTAssertEqual(steps[1].detail, "docker ps · 未成功")
        XCTAssertEqual(steps[2].text, "再想想下一步")
    }

    func testActivityStepsDropBlankReasoning() {
        var timeline = OrderedTurnParts()
        timeline.appendThinking("   \n  ", now: 0)
        XCTAssertTrue(
            ProcessInlineStep.activitySteps(from: timeline.parts).isEmpty
        )
    }

    func testActivityStepsKeepCommentaryInOrderAndExcludeTheAnswer() {
        var timeline = OrderedTurnParts()
        timeline.appendThinking("先核对要求", now: 0)
        timeline.applyInterim("  正在查找附件。  ", now: 1)
        timeline.appendTool(
            card: ToolCard(id: "t1", toolName: "read_file", category: .file,
                           title: "读取附件", summary: "", result: nil, resultFailed: false),
            interactive: false, now: 2
        )
        timeline.appendTextDelta("最终答复", now: 3, phase: .final)
        timeline.settle(now: 4)

        let steps = ProcessInlineStep.activitySteps(from: timeline.parts)
        XCTAssertEqual(steps.map(\.kind), [.thought, .narration, .progress])
        XCTAssertEqual(steps.map(\.text), ["先核对要求", "正在查找附件。", "读取附件"])
    }

    @MainActor
    func testInlineContentHeightGrowsWithContent() {
        let composer = ChatNativeRowHeightComposer(
            screenWidth: 402,
            horizontalPadding: 20,
            sizeCategory: .large,
            boldText: false,
            displayScale: 3,
            ledger: ChatRowStateLedger(),
            hubStore: AppState().sharedHubStore(),
            agentDisplayName: "天天",
            emptyStateAvatarSize: 40
        )
        let short = [
            ProcessInlineStep(
                id: "a", kind: .thought, text: "想一下",
                detail: nil, at: nil
            )
        ]
        let long = [
            ProcessInlineStep(
                id: "a", kind: .thought,
                text: String(repeating: "这是一段较长的思考文字。", count: 12)
                    + "\n\n第二段继续展开说明理由与取舍。",
                detail: nil, at: nil
            ),
            ProcessInlineStep(
                id: "b", kind: .progress, text: "执行命令",
                detail: "docker ps · 未成功", at: nil
            ),
        ]
        let shortHeight = composer.processInlineContentHeight(
            steps: short, summarySections: nil
        )
        let longHeight = composer.processInlineContentHeight(
            steps: long, summarySections: nil
        )
        XCTAssertGreaterThan(shortHeight, 0)
        XCTAssertGreaterThan(longHeight, shortHeight)

        // 摘要就绪：节数组替思考原文，工具步仍计高
        let summaryHeight = composer.processInlineContentHeight(
            steps: long,
            summarySections: [
                ThinkingSummarySection(
                    title: "先查状态", body: "确认容器都活着。"
                )
            ]
        )
        XCTAssertGreaterThan(summaryHeight, 0)
        XCTAssertLessThan(summaryHeight, longHeight)

        // 空步给一行高（「思考中…」占位）
        let emptyHeight = composer.processInlineContentHeight(
            steps: [], summarySections: nil
        )
        XCTAssertGreaterThan(emptyHeight, 0)
        XCTAssertLessThan(emptyHeight, shortHeight + 40)
    }

    @MainActor
    func testSummaryLedgerIdentity() {
        let ledger = ChatRowStateLedger()
        ledger.setThinkingSummary(
            ThinkingSummaryState(
                sessionID: "s1", replyMessageID: 42,
                phase: .ready,
                sections: [
                    ThinkingSummarySection(title: "一节", body: "正文")
                ]
            ),
            for: "thinking-x"
        )
        let state = ledger.thinkingSummary(for: "thinking-x")
        XCTAssertEqual(state?.sessionID, "s1")
        XCTAssertEqual(state?.replyMessageID, 42)
        XCTAssertEqual(state?.phase, .ready)
        XCTAssertEqual(state?.sections.count, 1)
        XCTAssertNil(ledger.thinkingSummary(for: "thinking-y"))
    }
}


/// 滚动标题活动行钉测：标题替尾巴、工具期短语
/// 优先、无标题回落微光尾巴、正文优先不变；
/// 标题账 seq 只增不换、空响应不清屏、reset 归零。
final class LiveTitleActivityRowTests: XCTestCase {

    private func thinkingParts() -> [TurnPart] {
        var timeline = OrderedTurnParts()
        timeline.appendThinking("先查网关状态再看内存", now: 0)
        return timeline.parts
    }

    func testTitleReplacesReasoningTail() {
        let label = LiveActivityRowView.derive(
            parts: thinkingParts(),
            publishedTextEmpty: true,
            liveTitle: "核验网关与内存"
        )
        XCTAssertEqual(label, .title("核验网关与内存"))
    }

    func testOpenToolPhraseBeatsTitle() {
        var timeline = OrderedTurnParts()
        timeline.appendThinking("先查状态", now: 0)
        timeline.appendTool(
            card: ToolCard(
                id: "t1", toolName: "terminal",
                category: .terminal, title: "执行命令",
                summary: "docker ps", result: nil,
                resultFailed: false
            ),
            interactive: false, now: 1
        )
        let label = LiveActivityRowView.derive(
            parts: timeline.parts,
            publishedTextEmpty: true,
            liveTitle: "核验网关与内存"
        )
        guard case .tool(let phrase) = label else {
            return XCTFail("工具执行期应显工具短语，实得 \(label)")
        }
        XCTAssertTrue(phrase.contains("运行命令"), phrase)
    }

    func testClosedToolReturnsToTitle() {
        var timeline = OrderedTurnParts()
        timeline.appendThinking("先查状态", now: 0)
        timeline.appendTool(
            card: ToolCard(
                id: "t1", toolName: "terminal",
                category: .terminal, title: "执行命令",
                summary: "docker ps", result: nil,
                resultFailed: false
            ),
            interactive: false, now: 1
        )
        timeline.updateTool(
            card: ToolCard(
                id: "t1", toolName: "terminal",
                category: .terminal, title: "执行命令",
                summary: "docker ps", result: "ok",
                resultFailed: false
            ),
            interactive: false, now: 2
        )
        timeline.appendThinking("再想想下一步", now: 3)
        let label = LiveActivityRowView.derive(
            parts: timeline.parts,
            publishedTextEmpty: true,
            liveTitle: "整理下一步"
        )
        XCTAssertEqual(label, .title("整理下一步"))
    }

    func testNoTitleShowsThinkingNotRawTail() {
        for title in [nil, ""] as [String?] {
            let label = LiveActivityRowView.derive(
                parts: thinkingParts(),
                publishedTextEmpty: true,
                liveTitle: title
            )
            XCTAssertEqual(label, .thinking)
        }
    }

    /// 正文已在流：活动派生 replying 且不成行，
    /// 永不居终条下方报「正在回复」（先生
    /// 2026-12-05 真机亲点；有序部件口径取代
    /// 309 过程头补丁形态）
    func testPublishedTextReplyingNotRow() {
        let label = LiveActivityRowView.derive(
            parts: thinkingParts(),
            publishedTextEmpty: false,
            liveTitle: "核验网关与内存"
        )
        XCTAssertEqual(label, .replying)
        let turn = OrderedTurnParts(
            parts: thinkingParts(), isSettled: false
        )
        XCTAssertFalse(
            turn.activity(hasPublishedText: true).rendersAsRow
        )
    }

    /// 工具执行期即使正文残留也报工具短语
    /// （活动行居尾，封段后正文已清为常态）
    func testOpenToolBeatsReplying() {
        var timeline = OrderedTurnParts()
        timeline.appendThinking("先查状态", now: 0)
        timeline.appendTool(
            card: ToolCard(
                id: "t1", toolName: "terminal",
                category: .terminal, title: "执行命令",
                summary: "docker ps", result: nil,
                resultFailed: false
            ),
            interactive: false, now: 1
        )
        let label = LiveActivityRowView.derive(
            parts: timeline.parts,
            publishedTextEmpty: false,
            liveTitle: nil
        )
        guard case .tool = label else {
            return XCTFail("工具期应显工具短语，实得 \(label)")
        }
    }

    func testPhaseFallbackWithoutPartsOrTitle() {
        let label = LiveActivityRowView.derive(
            parts: [], publishedTextEmpty: true, liveTitle: nil
        )
        XCTAssertEqual(label, .phase)
    }

    @MainActor
    func testStoreSeqGuardAndReset() {
        let store = ChatLiveTurnStore()
        store.applyLiveTitle(ThinkingLiveTitleResponse(
            status: .ready, title: "甲", seq: 1
        ))
        XCTAssertEqual(store.liveTitle, "甲")
        // seq 不增不换
        store.applyLiveTitle(ThinkingLiveTitleResponse(
            status: .ready, title: "乙", seq: 1
        ))
        XCTAssertEqual(store.liveTitle, "甲")
        // 空标题不清空已上屏
        store.applyLiveTitle(ThinkingLiveTitleResponse(
            status: .generating, title: nil, seq: 2
        ))
        XCTAssertEqual(store.liveTitle, "甲")
        // seq 递增才换
        store.applyLiveTitle(ThinkingLiveTitleResponse(
            status: .ready, title: "乙", seq: 2
        ))
        XCTAssertEqual(store.liveTitle, "乙")
        // reset 归零，seq 从头收
        store.reset()
        XCTAssertNil(store.liveTitle)
        store.applyLiveTitle(ThinkingLiveTitleResponse(
            status: .ready, title: "丙", seq: 1
        ))
        XCTAssertEqual(store.liveTitle, "丙")
    }
}
