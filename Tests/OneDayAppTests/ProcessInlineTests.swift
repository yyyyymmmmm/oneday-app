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
    func testStreamingPacketsCoalesceAndMergedBubbleKeepsUpdating() throws {
        let store = ChatLiveTurnStore()
        store.appendTextDelta("先说一句", now: 1)
        store.sealCurrentText(now: 1)
        store.appendTextDelta("答", now: 2)
        store.publish(now: 2, reduceMotion: false)
        let ids = store.structureParts.filter { $0.kind.isText }.map(\.id)
        XCTAssertEqual(store.joinedText(for: ids), "先说一句\n\n答")
        let initial = store.generation
        for n in 0..<40 {
            store.appendTextDelta("字", now: 2.01)
            store.publish(now: 2.01 + Double(n) * 0.001, reduceMotion: false)
        }
        XCTAssertEqual(store.generation, initial)
        store.publish(now: 2.1, tick: true, reduceMotion: false)
        XCTAssertEqual(store.generation, initial + 1)
        XCTAssertTrue(store.joinedText(for: ids).hasPrefix("先说一句\n\n答字"))
        store.publish(now: 2.2, tick: true, reduceMotion: true)
        XCTAssertEqual(store.joinedText(for: ids), "先说一句\n\n答" + String(repeating: "字", count: 40))
        XCTAssertFalse(store.needsPublishFrame)
    }

    @MainActor
    func testLiveCardDoesNotFlashJSONOrLoseCardOnlyChanges() throws {
        let text = try XCTUnwrap(CardFence.makeText(id: "file", kind: "file", title: nil,
                                                    data: ["delivery_id": "test"]))
        let store = ChatLiveTurnStore()
        let partial = String(text.dropLast(3))
        store.appendTextDelta(partial, now: 1)
        store.publish(now: 1, reduceMotion: true)
        XCTAssertTrue(store.publishedSegmentsSnapshot.isEmpty)
        let previous = store.cardGeneration
        store.appendTextDelta("```", now: 2)
        store.publish(now: 2, tick: false, reduceMotion: true)
        store.publish(now: 2, tick: true, reduceMotion: true)
        XCTAssertGreaterThan(store.cardGeneration, previous)
        XCTAssertEqual(store.publishedCardsSnapshot.values.first?.first?.id, "file")
        XCTAssertTrue(store.publishedSegmentsSnapshot.isEmpty)
        XCTAssertTrue(ChatLiveTurnStore.presentation(of: partial, streaming: false).strippedText.contains("delivery_id"))
    }

    @MainActor
    func testFinalOnlyDrainLeavesReducerUntouchedAndCannotCrossReset() async throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "减弱动态直接落定")
        let store = ChatLiveTurnStore()
        let final = String(repeating: "最后一帧", count: 80)
        await store.drainForCompletion(finalText: final) { true }
        XCTAssertEqual(store.publishedText, final)
        XCTAssertTrue(store.turnParts.parts.isEmpty)
        store.reset()
        var checks = 0
        await store.drainForCompletion(finalText: final) {
            checks += 1
            if checks == 2 {
                store.reset()
                store.appendTextDelta("新对话", now: 1)
                store.publish(now: 1, flush: true)
                return false
            }
            return true
        }
        XCTAssertEqual(store.publishedText, "新对话")
        XCTAssertEqual(store.mergedFullText, "新对话")
    }

    @MainActor
    func testSmallCompletionAndCancelledTaskSkipDrain() async {
        let store = ChatLiveTurnStore()
        await store.drainForCompletion(finalText: "一二三四") { true }
        XCTAssertEqual(store.generation, 0)
        let cancelled = Task { @MainActor in
            await store.drainForCompletion(finalText: "已经取消的长回复") { true }
        }
        cancelled.cancel()
        await cancelled.value
        XCTAssertEqual(store.generation, 0)
    }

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
        XCTAssertEqual(ChatRowBuilder.processSteps(parts: store.structureParts, phase: .live).map(\.text), ["运行命令"])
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

        let steps = ProcessInlineStep.steps(from: ChatRowBuilder.processSummary(parts: timeline.parts, token: "t", phase: .live))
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
            ChatRowBuilder.processSteps(parts: timeline.parts, phase: .settled).isEmpty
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

        let steps = ProcessInlineStep.steps(from: ChatRowBuilder.processSummary(parts: timeline.parts, token: "t", phase: .settled))
        XCTAssertEqual(steps.map(\.kind), [.thought, .progress])
        XCTAssertEqual(steps.map(\.text), ["先核对要求", "读取附件"])
        // 旁白是气泡不入步（322 单一 RowBuilder 口径）
        let rows = ChatRowBuilder.rows(parts: timeline.parts, token: "t", phase: .settled)
        XCTAssertTrue(rows.contains { if case .text(_, let text, _) = $0 { return text.contains("正在查找附件") }; return false })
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
            steps: short
        )
        let longHeight = composer.processInlineContentHeight(
            steps: long
        )
        XCTAssertGreaterThan(shortHeight, 0)
        XCTAssertGreaterThan(longHeight, shortHeight)


        // 空步给一行高（「思考中…」占位）
        let emptyHeight = composer.processInlineContentHeight(
            steps: []
        )
        XCTAssertGreaterThan(emptyHeight, 0)
        XCTAssertLessThan(emptyHeight, shortHeight + 40)
    }

}

/// HQ 等待行活动派生钉测（2026-12-12）：
/// 工具期短语优先、正文开流 replying 不成行
/// （等待行消失）、无部件 phase；文案走 Core
/// waitingWords。
final class ActivityRowDerivationTests: XCTestCase {

    private func thinkingParts() -> [TurnPart] {
        var timeline = OrderedTurnParts()
        timeline.appendThinking("先查网关状态再看内存", now: 0)
        return timeline.parts
    }

    private func toolTimeline(closed: Bool) -> OrderedTurnParts {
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
        if closed {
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
        }
        return timeline
    }

    func testThinkingWaitingWords() {
        let turn = OrderedTurnParts(
            parts: thinkingParts(), isSettled: false)
        guard case .thinking = turn.activity(
            hasPublishedText: false) else {
            return XCTFail("思考期应派生 thinking")
        }
        XCTAssertEqual(
            ReasoningPresentation.waitingWords(
                agentName: "Hermes", toolPhrase: nil,
                hasSteps: false, elapsed: 3),
            "Hermes 正在思考…")
    }

    func testOpenToolPhraseBeatsThinking() {
        let turn = toolTimeline(closed: false)
        guard case .tool(let partID) = turn.activity(
            hasPublishedText: false) else {
            return XCTFail("工具执行期应派生 tool")
        }
        let tool = turn.parts.first { $0.id == partID }
        let phrase = ToolCardClassifier.capsuleStatusPhrase(
            forToolName: tool?.toolName ?? "",
            preview: tool?.toolSummary ?? "")
        XCTAssertTrue(phrase.contains("运行命令"), phrase)
        XCTAssertEqual(
            ReasoningPresentation.waitingWords(
                agentName: "Hermes", toolPhrase: phrase,
                hasSteps: true, elapsed: 3),
            "Hermes 正在\(phrase)…")
    }

    func testClosedToolReturnsToThinking() {
        let turn = toolTimeline(closed: true)
        guard case .thinking = turn.activity(
            hasPublishedText: false) else {
            return XCTFail("工具闭合后应回 thinking")
        }
    }

    /// 正文已在流：replying 且不成行——HQ 等待行
    /// 正文开流即消失，不报「回复中」
    func testPublishedTextReplyingNotRow() {
        let turn = OrderedTurnParts(
            parts: thinkingParts(), isSettled: false)
        XCTAssertEqual(
            turn.activity(hasPublishedText: true), .replying)
        XCTAssertFalse(
            turn.activity(hasPublishedText: true).rendersAsRow)
    }

    func testOpenToolBeatsReplying() {
        let turn = toolTimeline(closed: false)
        guard case .tool = turn.activity(
            hasPublishedText: true) else {
            return XCTFail("工具期应显工具短语")
        }
    }

    func testPhaseFallbackWithoutParts() {
        let turn = OrderedTurnParts(parts: [], isSettled: false)
        XCTAssertEqual(
            turn.activity(hasPublishedText: false), .phase)
    }
}

final class ProcessInlineViewportTests: XCTestCase {
    @MainActor
    func testPanHandsOffAtBothEdgesAndLeavesHorizontalGestureAlone() {
        let scroll = ProcessReadingScrollView(frame: CGRect(x: 0, y: 0, width: 280, height: 150))
        scroll.contentSize = CGSize(width: 280, height: 400)
        let up = CGPoint(x: 2, y: -100)
        let down = CGPoint(x: -2, y: 100)
        XCTAssertTrue(scroll.canPan(up))
        XCTAssertFalse(scroll.canPan(down))
        scroll.contentOffset.y = 100
        XCTAssertTrue(scroll.canPan(up))
        XCTAssertTrue(scroll.canPan(down))
        XCTAssertTrue(scroll.canPan(.zero))
        XCTAssertFalse(scroll.canPan(CGPoint(x: 30, y: -10)))
        scroll.contentOffset.y = 250
        XCTAssertFalse(scroll.canPan(up))
        XCTAssertTrue(scroll.canPan(down))
        scroll.contentSize.height = 150
        XCTAssertFalse(scroll.canPan(up))
        XCTAssertFalse(scroll.canPan(down))
    }

    func testHeightLimitRespondsToKeyboardSpaceAndTypeSize() {
        let compact = ProcessInlineMetrics.limit(viewport: 280, lineHeight: 19)
        let regular = ProcessInlineMetrics.limit(viewport: 740, lineHeight: 19)
        let large = ProcessInlineMetrics.limit(viewport: 740, lineHeight: 40)
        XCTAssertLessThan(compact, regular)
        XCTAssertLessThan(regular, large)
        XCTAssertLessThanOrEqual(large, 740 * 0.65)
        XCTAssertGreaterThanOrEqual(ProcessInlineMetrics.limit(viewport: 60, lineHeight: 42), 44)
    }

    @MainActor
    func testReadingAnchorSurvivesGrowthAboveAndSameTurnSettlement() {
        let reader = ProcessInlineReadingState()
        reader.configure(live: true)
        XCTAssertTrue(reader.follows)
        reader.pause(at: 86, origins: ["first": 0, "current": 76, "next": 170])
        XCTAssertEqual(reader.restoredOffset(origins: ["first": 0, "current": 112], maximum: 500), 122)
        reader.configure(live: false)
        XCTAssertFalse(reader.follows)
        XCTAssertEqual(reader.restoredOffset(origins: ["current": 112], maximum: 500), 122)
        XCTAssertEqual(reader.restoredOffset(origins: [:], maximum: 54), 54)
        let history = ProcessInlineReadingState()
        history.configure(live: false)
        XCTAssertFalse(history.follows)
        XCTAssertEqual(history.restoredOffset(origins: [:], maximum: 500), 0)
    }

    @MainActor
    private func content(count: Int, reader: ProcessInlineReadingState, live: Bool,
                         identity: Int = 0, typeSize: DynamicTypeSize = .large) -> AnyView {
        let steps = (0..<count).map { index in
            ProcessInlineStep(id: "s-\(index)", kind: .thought, text: "步骤 \(index + 1)",
                              detail: nil, at: nil)
        }
        return AnyView(ProcessInlineContentView(steps: steps, emptyText: "思考中", followLive: live)
            .environment(\.processInlineReader, reader)
            .environment(\.dynamicTypeSize, typeSize)
            .fixedSize(horizontal: false, vertical: true)
            .id(identity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
    }

    @MainActor
    private func mount(_ host: UIHostingController<AnyView>) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    @MainActor
    private func find(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for child in view.subviews {
            if let found = find(identifier, in: child) { return found }
        }
        return nil
    }

    @MainActor
    private func viewport(_ host: UIHostingController<AnyView>) async throws -> UIScrollView {
        try await Task.sleep(for: .milliseconds(100))
        host.view.layoutIfNeeded()
        return try XCTUnwrap(find("chat.turnSteps.viewport", in: host.view) as? UIScrollView)
    }

    @MainActor
    func testSameDocumentKeepsGeometryWhenSettledAndReopened() async throws {
        let reader = ProcessInlineReadingState()
        func page(live: Bool, state: ProcessInlineReadingState) -> AnyView {
            let step = ProcessInlineStep(id: "paragraph", kind: .thought,
                text: String(repeating: "对比同一段文字的换行位置和可滚动区域。", count: 26), detail: nil, at: nil)
            return AnyView(ProcessInlineContentView(steps: [step], emptyText: "", followLive: live)
                .environment(\.processInlineReader, state))
        }
        let host = UIHostingController(rootView: page(live: true, state: reader))
        let window = try mount(host)
        defer { window.isHidden = true }
        let original = try await viewport(host)
        let bounds = original.bounds.size
        let content = original.contentSize
        XCTAssertTrue(original.isScrollEnabled)
        for state in [reader, ProcessInlineReadingState()] {
            host.rootView = page(live: false, state: state)
            let history = try await viewport(host)
            XCTAssertEqual(history.bounds.size, bounds)
            XCTAssertEqual(history.contentSize, content)
            XCTAssertTrue(history.isScrollEnabled)
        }
    }

    @MainActor
    func testShortContentPassesPanToOuterListAndHistoryStartsAtTop() async throws {
        let reader = ProcessInlineReadingState()
        let host = UIHostingController(rootView: content(count: 1, reader: reader, live: false))
        let window = try mount(host)
        defer { window.isHidden = true }
        let short = try await viewport(host)
        let initial = short.bounds.height
        XCTAssertGreaterThan(initial, 0)
        XCTAssertLessThanOrEqual(abs(initial - short.contentSize.height), 1)
        XCTAssertFalse(short.isScrollEnabled)
        XCTAssertTrue(try XCTUnwrap(find("chat.turnSteps.position", in: host.view)).isHidden)
        host.rootView = content(count: 30, reader: reader, live: false)
        let history = try await viewport(host)
        XCTAssertTrue(history.isScrollEnabled)
        let mark = try XCTUnwrap(find("chat.turnSteps.position", in: host.view))
        XCTAssertFalse(mark.isHidden)
        XCTAssertFalse(mark.isUserInteractionEnabled)
        let top = mark.frame.minY
        XCTAssertEqual(history.contentOffset.y, 0, accuracy: 1)
        history.delegate?.scrollViewWillBeginDragging?(history)
        history.contentOffset.y = history.contentSize.height - history.bounds.height
        history.delegate?.scrollViewDidEndDragging?(history, willDecelerate: false)
        XCTAssertGreaterThan(mark.frame.minY, top)
        XCTAssertLessThanOrEqual(mark.frame.maxY, history.bounds.height)
        XCTAssertGreaterThan(history.bounds.height, initial)
        // Thirty steps are present, including the earliest. No ten-step suffix.
        XCTAssertGreaterThan(history.contentSize.height, initial * 25)
        XCTAssertTrue(try XCTUnwrap(find("chat.turnSteps.latest", in: host.view)).isHidden)
    }

    @MainActor
    func testLiveGrowthPausesDuringDragSurvivesHostRebuildAndResumes() async throws {
        try XCTSkipIf(UIAccessibility.isVoiceOverRunning, "VoiceOver 保留当前位置")
        let reader = ProcessInlineReadingState()
        let host = UIHostingController(rootView: content(count: 20, reader: reader, live: true))
        let window = try mount(host)
        defer { window.isHidden = true }
        func bottom(_ scroll: UIScrollView) -> CGFloat { scroll.contentSize.height - scroll.bounds.height }
        var scroll = try await viewport(host)
        XCTAssertEqual(scroll.contentOffset.y, bottom(scroll), accuracy: 1)
        host.rootView = content(count: 23, reader: reader, live: true)
        try await Task.sleep(for: .milliseconds(420))
        scroll = try await viewport(host)
        XCTAssertEqual(scroll.contentOffset.y, bottom(scroll), accuracy: 1)

        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        scroll.contentOffset.y = 63
        scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
        XCTAssertFalse(reader.follows)
        host.rootView = content(count: 27, reader: reader, live: true, identity: 1)
        scroll = try await viewport(host)
        XCTAssertEqual(scroll.contentOffset.y, 63, accuracy: 1)
        let button = try XCTUnwrap(find("chat.turnSteps.latest", in: host.view) as? UIButton)
        XCTAssertFalse(button.isHidden)
        XCTAssertGreaterThanOrEqual(button.bounds.width, 44)
        button.sendActions(for: .touchUpInside)
        try await Task.sleep(for: .milliseconds(510))
        XCTAssertTrue(reader.follows)
        XCTAssertTrue(button.isHidden)
        XCTAssertEqual(scroll.contentOffset.y, bottom(scroll), accuracy: 1)

        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        scroll.contentOffset.y = bottom(scroll) - 5
        scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
        XCTAssertTrue(reader.follows)
        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
        scroll.contentOffset.y = 51
        scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
        host.rootView = content(count: 27, reader: reader, live: false, identity: 2)
        scroll = try await viewport(host)
        XCTAssertEqual(scroll.contentOffset.y, 51, accuracy: 1)
        XCTAssertTrue(try XCTUnwrap(find("chat.turnSteps.latest", in: host.view)).isHidden)
    }

    @MainActor
    func testFollowingSettlementStaysAtEndUntilDragOrReopen() {
        let reader = ProcessInlineReadingState()
        reader.configure(live: true)
        reader.configure(live: false)
        XCTAssertFalse(reader.follows)
        XCTAssertEqual(reader.restoredOffset(origins: [:], maximum: 267), 267)
        reader.configure(live: false)
        XCTAssertEqual(reader.restoredOffset(origins: ["settled": 0], maximum: 309), 309)
        reader.pause(at: 47, origins: ["settled": 0])
        XCTAssertEqual(reader.restoredOffset(origins: ["settled": 0], maximum: 309), 47)
        let reopened = ProcessInlineReadingState()
        reopened.configure(live: false)
        XCTAssertEqual(reopened.restoredOffset(origins: ["settled": 0], maximum: 309), 0)
    }
}

/// 实际聊天视图的渲染记录。只给视图提供协议输入，图片存入 xcresult。
/// 测试不点按、不访问服务器。卡片出现和卡片字段齐全是两项独立的检查。
@MainActor
final class CardSurfaceCoverageTests: XCTestCase {
    func testProcessSizingKeepsAccessibilitySymbolsAndAnEmptyLineAligned() {
        XCTAssertEqual(ProcessInlineMetrics.symbolWidth(for: .large), 12, accuracy: 0.1)
        XCTAssertGreaterThan(ProcessInlineMetrics.symbolWidth(for: .accessibilityExtraExtraExtraLarge), 12)
        XCTAssertGreaterThanOrEqual(ProcessInlineMetrics.limit(viewport: 400, lineHeight: 48),
                                    ProcessInlineMetrics.limit(viewport: 400, lineHeight: 20))
    }

    func testVaultPromptsOnlyComeFromTheOwningSessionAndSocket() throws {
        let vault = HermesVaultPrompts()
        let metadata = ["session_id": "runtime", "site": "example.org", "origin": "https://example.org"]
        func parse(_ fields: [String: String]) -> HermesVaultRequest? {
            HermesVaultRequest(frame: ["method": "vault.save_login", "id": "srq-v", "params": fields])
        }
        let request = try XCTUnwrap(parse(metadata))
        XCTAssertNil(parse(metadata.merging(["origin": "http://example.org"]) { _, new in new }))
        XCTAssertNil(parse(metadata.merging(["origin": "https://example.org@other.org"]) { _, new in new }))
        XCTAssertNil(parse(metadata.merging(["site": "other.org"]) { _, new in new }))
        XCTAssertNil(HermesVaultRequest(frame: ["type": "vault_request", "params": metadata]))
        vault.offer(request, storedID: "main")
        let token = try XCTUnwrap(vault.token(storedID: "main"))
        vault.offer(request, storedID: "main")
        XCTAssertNil(vault.current("side"))
        XCTAssertFalse(vault.take(request, storedID: "side"))
        vault.withdraw(id: request.id, method: request.method, sessionID: "side")
        XCTAssertEqual(vault.current("main"), request)
        vault.reset()
        vault.offer(request, storedID: "main")
        XCTAssertFalse(vault.isCurrent(token: token, request: request, storedID: "main"))
        vault.reconcile(prior: [token], with: [], storedID: "main")
        XCTAssertEqual(vault.current("main"), request)
        vault.reconcile(prior: vault.tokens(storedID: "main"), with: [], storedID: "main")
        XCTAssertNil(vault.current("main"))
        vault.reset()
        vault.offer(request, storedID: "main")
        XCTAssertTrue(vault.take(request, storedID: "main"))
        XCTAssertFalse(vault.take(request, storedID: "main"))
    }

    func testAllCardKindsCanBeMeasuredOnTheBackgroundQueue() async throws {
        let cards = try CardFence.allowedKinds.subtracting(CardFence.documentKinds).sorted().map { kind in
            try checkedFence(kind: kind, title: "示例", data: ["items": ["早餐", ["title": "散步"]]])
        }
        let measures = await Task.detached {
            cards.map { card in
                (CardFenceLayout.estimatedHeight(for: card), CardFenceLayout.bodyLines(for: card))
            }
        }.value
        XCTAssertEqual(measures.count, CardFence.allowedKinds.subtracting(CardFence.documentKinds).count)
        for (card, measure) in zip(cards, measures) {
            let (height, lines) = measure
            XCTAssertGreaterThan(height, 0)
            if card.kind == "file" {
                XCTAssertEqual(height, 96)
            } else {
                XCTAssertEqual(height, try XCTUnwrap(card.nativePayload, card.kind).estimatedHeight)
            }
            XCTAssertEqual(lines, ["早餐", "散步"])
        }
    }

    private let fileID = "d1df68fccc7805ae314921f25ebfcdc6c9f91b1d51283970f765cee8dd4fe162"

    /// 旧技能的嵌套数据仍可能出现在历史消息里。保留真实输出供对照，
    /// 不把丢失字段、没有专用控件等现象设为必须保持的行为。
    func testHistoricalSkillExamplesLiveAndSettled() throws {
        let examples: [(String, [String: Any])] = [
            ("map", ["places": [["name": "上海虹桥国际机场", "address": "上海市闵行区",
                                  "lat": 31.1979, "lng": 121.3364]]]),
            ("list", ["title": "接下来", "rows": [
                ["kind": "reply", "title": "先看路线", "send_text": "先给我详细路线"],
                ["kind": "reply", "title": "改去别处", "send_text": "换个地点"]
            ]]),
            ("schedule", ["date": "2026-12-01", "title": "12月1日安排", "events": [
                ["start": "09:00", "end": "10:00", "title": "站会", "location": "线上"],
                ["start": "14:30", "title": "客户拜访", "location": "陆家嘴"]
            ]]),
            ("letter", ["subject": "本周简报", "salutation": "你好，",
                        "body": "本周完成了卡片协议底盘与新手包发卡说明。",
                        "signoff": "天天", "date": "2026-11-30"]),
            ("image_pick", ["image_urls": ["https://example.com/a.jpg", "https://example.com/b.jpg"]]),
            ("product", ["items": [["name": "示例商品", "price": "¥199", "merchant": "店铺",
                                     "image_url": "https://example.com/a.jpg", "url": "https://example.com/x"]]]),
            ("hotel", ["name": "示例酒店", "location": "市中心", "rating": 4.6,
                       "stay": "12-01 → 12-03 · 2晚",
                       "rooms": [["name": "大床房", "bed": "1.8m", "total_price": "¥1280"]]]),
            ("flight", ["title": "上海 → 北京 · 12月1日", "flights": [
                ["airline": "东航", "flight_number": "MU5137", "depart_time": "08:00",
                 "arrive_time": "10:25", "route": "SHA → PEK", "stops": "直飞", "price": "¥680"]
            ]]),
            ("file", ["delivery_id": fileID, "name": "示例.pdf"])
        ]
        XCTAssertEqual(Set(examples.map { $0.0 }), CardFence.allowedKinds.subtracting(CardFence.documentKinds))
        let state = AppState()
        let part = FilePart(fileID: fileID, fileName: "示例.pdf", fileSize: 131072, isCatalogFile: true)
        DeliveryStore.shared.ingest([BridgeDelivery(catalogPart: part)])
        var evidence: [String] = []
        for (kind, data) in examples {
            let card = try checkedFence(kind: kind, title: nil, data: data)
            if kind == "file" {
                XCTAssertEqual(card.deliveryID, fileID)
            } else {
                XCTAssertNotNil(card.nativePayload, kind)
                let lines = CardFenceLayout.bodyLines(for: card).prefix(8)
                evidence.append("\(kind) \(card.dataJSON)\n→ \(lines.joined(separator: " / "))")
            }
            try snapshot("history-\(kind)", stack(card).environment(state))
        }
        let attachment = XCTAttachment(string: evidence.joined(separator: "\n\n"))
        attachment.name = "history-input-and-generic-body-lines"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testReleaseSkillExamplesReachTheRenderer() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Distribution/Hodie")
        let manifest = try JSONDecoder().decode(HodieKitManifest.self, from: Data(contentsOf: dir.appendingPathComponent("hodie-kit.json")))
        let url = try manifest.archiveURL(relativeTo: XCTUnwrap(URL(string: "https://example.org/kits/hodie-kit.json")))
        XCTAssertEqual(url.lastPathComponent, manifest.file)
        let bytes = try Data(contentsOf: dir.appendingPathComponent(manifest.file))
        let package = try manifest.verifiedPackage(bytes)
        XCTAssertThrowsError(try manifest.verifiedPackage(bytes.dropLast()))
        XCTAssertThrowsError(try HodieKitManifest.source("http://example.org/hodie-kit.json"))
        XCTAssertThrowsError(try HodieKitManifest.source("https://user:password@example.org/hodie-kit.json"))
        XCTAssertEqual(package.pluginVersion, manifest.version)
        XCTAssertEqual(manifest.version, OneDayPluginSpec.targetVersion)
        XCTAssertEqual(package.pluginRevision, manifest.plugin.revision)
        XCTAssertEqual(package.cronPresets.count, 4)
        XCTAssertEqual(package.deployConfig?.version, 2)
        XCTAssertEqual(Set(package.coreSkills.map(\.folderName)),
                       ["claude-wide-research", "claude-delivery-qa", "claude-chat-cards"])
        XCTAssertEqual(package.librarySkills.count, 32)
        XCTAssertEqual(package.skills.count, Set(package.skills.map(\.displayName)).count)
        XCTAssertTrue(package.librarySkills.contains { $0.folderName == "claude-tailscale" })
        XCTAssertTrue(package.librarySkills.contains { $0.folderName == "claude-google-workspace" })
        XCTAssertTrue(package.skills.allSatisfy { skill in
            skill.files.filter { $0.relativePath.hasSuffix("SKILL.md") }.count == 1
        })
        let cards = try XCTUnwrap(package.coreSkills.first { $0.folderName == "claude-chat-cards" })
        let schema = try XCTUnwrap(cards.files.first { $0.relativePath == "references/schemas.md" })
        let markdown = String(decoding: schema.data, as: UTF8.self)
        var kinds: Set<String> = []
        var layouts: Set<String> = []
        for block in markdown.components(separatedBy: "```json\n").dropFirst() {
            let json = try XCTUnwrap(block.components(separatedBy: "\n```").first)
            let example = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            let kind = try XCTUnwrap(example["kind"] as? String)
            let title = try XCTUnwrap(example["title"] as? String)
            let data = try XCTUnwrap(example["data"] as? [String: Any])
            let card = try checkedFence(kind: kind, title: title, data: data)
            XCTAssertEqual(card.title, title)
            let typed = try XCTUnwrap(card.nativePayload, kind)
            let layout: String
            switch typed {
            case .list: layout = "list"
            case .imagePick: layout = "image_pick"
            case .letter: layout = "letter"
            case .map(let map):
                XCTAssertFalse(map.places.isEmpty)
                layout = "map"
            case .schedule: layout = "schedule"
            case .product: layout = "product"
            case .cart: layout = "cart"
            case .hotel: layout = "hotel"
            case .flight: layout = "flight"
            }
            XCTAssertEqual(kind, layout == "cart" ? "product" : layout)
            XCTAssertTrue(layouts.insert(layout).inserted)
            kinds.insert(kind)
            try snapshot("kit-\(layout)", stack(card))
        }
        XCTAssertEqual(kinds, CardFence.allowedKinds.subtracting(CardFence.documentKinds).subtracting(["file"]))
        XCTAssertEqual(layouts, kinds.union(["cart"]))
    }

    func testStaticItemsIncludeTitleAndDetail() throws {
        let rows = [
            ("map", "地点", "上海虹桥国际机场", "上海市闵行区"),
            ("list", "接下来", "先看路线", "或改去别处"),
            ("schedule", "12月1日安排", "09:00–10:00", "站会 · 线上"),
            ("letter", "本周简报", "你好，", "本周完成了卡片协议底盘与新手包发卡说明。"),
            ("image_pick", "图片说明", "图片 1", "虹桥机场"),
            ("product", "示例商品", "商品名称", "¥199 · 店铺"),
            ("hotel", "示例酒店", "大床房", "2 晚总价 ¥1280"),
            ("flight", "上海 → 北京", "东航 MU5137", "08:00–10:25 · 直飞 · ¥680")
        ]
        XCTAssertEqual(Set(rows.map { $0.0 }), CardFence.allowedKinds.subtracting(CardFence.documentKinds).subtracting(["file"]))
        for (kind, title, name, detail) in rows {
            let card = try checkedFence(
                kind: kind, title: title, data: ["items": [["title": name, "detail": detail]]]
            )
            XCTAssertEqual(card.title, title)
            XCTAssertEqual(CardFenceLayout.bodyLines(for: card), ["\(name) · \(detail)"], kind)
            try snapshot("items-\(kind)", stack(card))
        }
    }

    /// 工具、回告和选项有各自的数据入口，不能算成更多 oneday-card 类型。
    func testIndependentChatComponents() throws {
        func tool(_ name: String, arguments: String? = nil, result: String? = nil) -> ToolCard {
            ToolCard(id: name, toolName: name, category: .task, title: "", summary: "",
                     result: result, resultFailed: false, arguments: arguments)
        }
        let todo = try XCTUnwrap(TodoChecklistParser.parse(from: tool(
            "todo", arguments: #"{"todos":[{"content":"核对行程","status":"completed"},{"content":"整理清单","status":"in_progress"}]}"#
        )))
        XCTAssertEqual(todo.count, 2)
        try snapshot("chat-todo", TodoChecklistCardView(items: todo))

        let clarify = try XCTUnwrap(ClarifyPromptParser.parse(from: tool(
            "clarify", arguments: #"{"question":"接下来做什么？","choices":["先看路线","改去别处"]}"#
        )))
        try snapshot("chat-clarify", ClarifyPromptCardView(prompt: clarify) { _ in })

        let delegate = try XCTUnwrap(SubagentDelegationParser.parse(from: tool(
            "delegate_task", arguments: #"{"tasks":[{"goal":"查找地点"},{"goal":"整理路线"}]}"#,
            result: "两项任务均已完成。"
        )))
        try snapshot("chat-delegation", SubagentDelegationCardView(card: delegate))

        let callback = try XCTUnwrap(AsyncDelegationCallbackParser.parse(from: """
        [ASYNC DELEGATION BATCH COMPLETE — batch-276fit]
        Dispatched: 2026-11-29 00:40
        Model: claude-sonnet
        Total duration: 3m 20s

        --- Subagent 1: 地点 ---
        地点已查找。

        --- Subagent 2: 路线 ---
        路线已整理。
        """))
        XCTAssertEqual(callback.individualReports.count, 2)
        try snapshot("chat-callback", AsyncDelegationResultCardView(data: callback, onPinAsResident: {}))

        let form = try XCTUnwrap(MCPElicitationParser.parse(from: tool(
            "mcp_elicitation", result: #"{"server":"files","message":"请确认。","requestedSchema":{"type":"object","properties":{"agree":{"type":"boolean","title":"是否覆盖"}}}}"#
        )))
        try snapshot("chat-form", MCPElicitationCardView(prompt: form) { _ in })

        let options = try JSONDecoder().decode(MessageOptions.self, from: Data(
            #"{"options":[{"label":"先看路线","send_text":"先给我详细路线"},{"label":"改去别处"}]}"#.utf8
        ))
        XCTAssertEqual(options.options.map(\.sendText), ["先给我详细路线", "改去别处"])
        try snapshot("chat-options", OptionsCardView(state: .live, options: options.options) { _ in })
    }

    private func checkedFence(kind: String, title: String?, data: [String: Any]) throws -> CardFence {
        let text = try XCTUnwrap(CardFence.makeText(id: "probe-\(kind)", kind: kind, title: title, data: data))
        let history = EntryScanMemo.scans(entryID: UUID(), content: text, remoteImagePaths: [])
        XCTAssertTrue(history.text.isEmpty, kind)
        XCTAssertEqual(history.cards.map(\.kind), [kind])

        let live = ChatLiveTurnStore()
        live.appendTextDelta(String(text.dropLast(3)), now: 1)
        live.publish(now: 1, reduceMotion: true)
        XCTAssertTrue(live.publishedSegmentsSnapshot.isEmpty, kind)
        XCTAssertTrue(live.publishedCardsSnapshot.values.allSatisfy(\.isEmpty), kind)
        live.appendTextDelta(String(text.suffix(3)), now: 2)
        live.publish(now: 2, reduceMotion: true)
        live.publish(now: 2, tick: true, reduceMotion: true)
        XCTAssertTrue(live.publishedSegmentsSnapshot.isEmpty, kind)
        XCTAssertEqual(live.publishedCardsSnapshot.values.flatMap { $0 }, history.cards, kind)
        return try XCTUnwrap(history.cards.first)
    }

    private func stack(_ card: CardFence) -> some View {
        CardFenceStack(cards: [card], onOpenImage: { _ in }, onOpenFile: { _ in },
                       onOpenURL: { _ in }, onPreviewFile: { _, _ in })
    }

    private func snapshot(_ name: String, _ view: some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.isHidden = false
        defer { window.isHidden = true }

        let host = UIHostingController(rootView: view
            .frame(width: 350, alignment: .leading)
            .padding(10)
            .background(DesignTokens.pageBackground)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .large))
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.didMove(toParent: parent)
        let size = host.sizeThatFits(in: CGSize(width: 370, height: 2000))
        XCTAssertGreaterThan(size.height, 20, name)
        host.view.frame = CGRect(origin: parent.view.safeAreaLayoutGuide.layoutFrame.origin, size: size)
        host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true), name)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}


final class QuickDeployLocationTests: XCTestCase {
    func testPluginRevisionRequiresVerifiedManifestAndFullGitSHA() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Distribution/Hodie")
        let data = try Data(contentsOf: directory.appendingPathComponent("hodie-kit.json"))
        let source = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sourcePlugin = try XCTUnwrap(source["plugin"] as? [String: Any])
        func manifest(_ revision: String?) throws -> HodieKitManifest {
            var payload = source
            var plugin = sourcePlugin
            plugin["revision"] = revision
            payload["plugin"] = plugin
            return try JSONDecoder().decode(
                HodieKitManifest.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let pin = "3a6f31d3a901ad35e6307ec4e8e73252a05c3bea"
        let release = try manifest(pin)
        let bytes = try Data(contentsOf: directory.appendingPathComponent(release.file))
        XCTAssertEqual(release.plugin.revision, pin)
        XCTAssertEqual(try release.verifiedPackage(bytes).pluginRevision, pin)
        XCTAssertThrowsError(try release.verifiedPackage(bytes.dropLast()))
        let local = try QuickDeployKitPackage.parse(archiveData: bytes, sourceName: release.file)
        XCTAssertNil(local.pluginRevision)
        let legacy = try manifest(nil)
        XCTAssertNil(legacy.plugin.revision)
        XCTAssertThrowsError(try legacy.verifiedPackage(bytes))
        var mixed = source
        var oldPlugin = sourcePlugin
        oldPlugin["version"] = "0.3.0"
        mixed["plugin"] = oldPlugin
        let mismatched = try JSONDecoder().decode(HodieKitManifest.self, from: JSONSerialization.data(withJSONObject: mixed))
        XCTAssertThrowsError(try mismatched.verifiedPackage(bytes))

        let url = try XCTUnwrap(URL(string: "https://example.org/kits/hodie-kit.json"))
        for revision in ["", "main", "3a6f31d3", pin.uppercased(), pin + "\n", pin + "/..",
                         String(repeating: "g", count: 40), String(repeating: "0", count: 40)] {
            let invalid = try manifest(revision)
            XCTAssertThrowsError(try invalid.archiveURL(relativeTo: url), revision)
            XCTAssertThrowsError(try invalid.verifiedPackage(bytes), revision)
        }
    }

    private func root(_ path: String, locked: Bool = true) throws -> FilesListing {
        var fields: [String: Any] = ["path": path, "entries": [], "can_change_path": !locked]
        if locked { fields["locked_root"] = path }
        return try JSONDecoder().decode(FilesListing.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testEmptyWorkspaceAndUnlockedDesktop() throws {
        for (listing, home) in [
            (try root("/opt/data"), "/opt/data"),
            (try root("/Users/me", locked: false), "/Users/me/.hermes"),
            (try root("/volume1/personal"), "/volume1/personal/My Hermes")
        ] {
            let result = try QuickDeployLocation.resolve(root: listing, current: "default",
                                                         profiles: [ProfileItem(name: "default", path: home)])
            XCTAssertEqual(result.capability,
                           .fullDirectWrite(skillsRoot: home + "/skills", workspaceRoot: home + "/workspace"))
        }
    }

    func testCurrentDashboardProfileWinsOverNextCLIProfile() throws {
        let current = try JSONDecoder().decode(ActiveProfileResponse.self,
            from: Data(#"{"active":"default","current":"office"}"#.utf8))
        let profiles = try JSONDecoder().decode(ProfilesResponse.self, from: Data("""
        {"profiles":[{"name":"default","path":"/opt/data","is_default":true},
                     {"name":"office","path":"/opt/data/profiles/office"}]}
        """.utf8))
        let result = try QuickDeployLocation.resolve(root: root("/opt/data"), current: current.current,
                                                    profiles: profiles.profiles)
        XCTAssertEqual(result.home, "/opt/data/profiles/office")
        XCTAssertEqual(result.capability.workspaceRoot, "/opt/data/profiles/office/workspace")
    }

    func testWorkspaceOnlyAndAmbiguousRoots() throws {
        let profiles = [ProfileItem(name: "default", path: "/opt/data")]
        let result = try QuickDeployLocation.resolve(root: root("/opt/data/workspace"), current: "default",
                                                    profiles: profiles)
        XCTAssertEqual(result.capability, .workspaceOnlyDirectWrite(workspaceRoot: "/opt/data/workspace"))
        for locked in ["/opt/data/memories", "/opt/dat", "/tmp/unrelated"] {
            XCTAssertThrowsError(try QuickDeployLocation.resolve(root: root(locked), current: "default",
                                                                profiles: profiles))
        }
        XCTAssertThrowsError(try QuickDeployLocation.resolve(root: root("/opt/data"), current: "other",
                                                            profiles: profiles))
        XCTAssertThrowsError(try QuickDeployLocation.resolve(root: root("/opt/data"), current: nil,
                                                            profiles: profiles))
        XCTAssertThrowsError(try QuickDeployLocation.resolve(root: root("/opt/data"), current: "default",
                                                            profiles: [ProfileItem(name: "default")]))
        XCTAssertThrowsError(try QuickDeployLocation.check(root("/opt/data/memories"),
                                                          expected: "/opt/data/workspace"))
    }

    func testTerminalFallbackQuotesTheConfirmedHomeAndArchive() {
        let command = QuickDeployLocation.shellCommand(home: "/volume/Dev's NAS",
                                                       zip: "/volume/Dev's NAS/workspace/kit.zip", full: true,
                                                       digest: String(repeating: "a", count: 64), skills: true, plugin: false)
        XCTAssertTrue(command.contains("HERMES_HOME='/volume/Dev'\\''s NAS'"))
        XCTAssertTrue(command.contains("'/volume/Dev'\\''s NAS/workspace/kit.zip'"))
        XCTAssertTrue(command.contains("mktemp -d"))
        XCTAssertTrue(command.hasSuffix("--skills-only --full)"))
    }

    func testDisabledSkillsAndDuplicateNamesDoNotInflateTheCount() throws {
        let server = try JSONDecoder().decode([SkillItem].self, from: Data("""
        [{"name":"聊天卡片","enabled":false},{"name":"claude-delivery-qa","enabled":true},
         {"name":"文件制作与交付","enabled":true}]
        """.utf8))
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Distribution/Hodie")
        let manifest = try JSONDecoder().decode(HodieKitManifest.self, from: Data(contentsOf: url.appendingPathComponent("hodie-kit.json")))
        let package = try manifest.verifiedPackage(Data(contentsOf: url.appendingPathComponent(manifest.file)))
        XCTAssertEqual(QuickDeployLocation.enabledCount(server, in: package.coreSkills), 1)
    }
}
