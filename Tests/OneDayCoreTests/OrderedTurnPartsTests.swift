import XCTest
@testable import OneDayCore

/// 有序部件钉测（2026-12-05 架构重构）：一轮一数组、
/// 活动纯派生、终条下无活动行。未接线渲染投影与历史
/// 映射已删，投影语义由 SegmentReducerTests 钉。
final class OrderedTurnPartsTests: XCTestCase {
    private func card(
        _ id: String, result: String? = nil, failed: Bool = false
    ) -> ToolCard {
        ToolCard(
            id: id, toolName: "terminal", category: .terminal,
            title: "运行命令", summary: "docker ps",
            result: result, resultFailed: failed
        )
    }

    func testThinkingStateActivityRow() {
        var turn = OrderedTurnParts()
        turn.appendThinking("先查网关", now: 0)
        XCTAssertEqual(turn.parts.map(\.kind), [.thinking])
        XCTAssertEqual(
            turn.activity(liveTitle: "核验网关"),
            .thinking(title: "核验网关"))
        XCTAssertTrue(
            turn.activity(liveTitle: "核验网关").rendersAsRow)
    }

    func testToolStateBeatsTitle() {
        var turn = OrderedTurnParts()
        turn.appendThinking("先查", now: 0)
        turn.appendTextDelta("我先查一下", now: 1)
        turn.appendTool(card: card("t1"), interactive: false, now: 2)
        XCTAssertEqual(
            turn.parts.map(\.kind), [.thinking, .narration, .tool])
        XCTAssertEqual(turn.parts[1].status, .completed)
        guard case .tool = turn.activity(liveTitle: "标题") else {
            return XCTFail("工具期应派生工具活动")
        }
    }

    func testFinalStreamingHasNoActivityRowBelowBubble() {
        var turn = OrderedTurnParts()
        turn.appendThinking("想", now: 0)
        turn.appendTool(
            card: card("t1", result: "ok"), interactive: false, now: 1)
        turn.appendTextDelta("最终答复", now: 2)
        XCTAssertEqual(
            turn.activity(hasPublishedText: true), .replying)
        XCTAssertFalse(
            turn.activity(hasPublishedText: true).rendersAsRow,
            "终条气泡下不许挂活动行")
        XCTAssertEqual(turn.parts.last?.kind, .narration)
    }

    func testSettledKeepsFinalAndInteractiveKinds() {
        var turn = OrderedTurnParts()
        turn.appendThinking("先想", now: 0)
        turn.appendTextDelta("我先查", now: 1)
        turn.appendTool(
            card: card("t1", result: "ok"), interactive: false, now: 2)
        turn.appendTool(
            card: card("ask", result: "ok"), interactive: true, now: 3)
        turn.appendTextDelta("查完了", now: 4)
        turn.settle(now: 5)

        XCTAssertEqual(turn.activity(), .none)
        XCTAssertEqual(
            turn.parts.map(\.kind),
            [.thinking, .narration, .tool, .interactive, .final])
        XCTAssertEqual(turn.parts[1].text, "我先查")
        XCTAssertEqual(turn.parts[4].text, "查完了")
    }

    func testNarrationOnlyDoesNotManufactureProcessHeader() {
        var turn = OrderedTurnParts()
        turn.appendTextDelta("第一段", now: 0)
        _ = turn.sealCurrentText(now: 1)
        turn.appendTextDelta("第二段", now: 2)
        turn.settle(now: 3)
        XCTAssertEqual(
            turn.parts.map(\.text), ["第一段", "第二段"])
        XCTAssertEqual(
            turn.parts.map(\.kind), [.narration, .final])
    }

    func testCumulativeSnapshotKeepsSegmentIdentity() {
        var turn = OrderedTurnParts()
        turn.appendTextDelta("第一段", now: 0)
        _ = turn.sealCurrentText(now: 1)
        turn.appendTextDelta("第二", now: 2)
        XCTAssertTrue(
            turn.applyCumulativeSnapshot("第一段第二段全文", now: 3))
        XCTAssertEqual(turn.sealedTextSegments, ["第一段"])
        XCTAssertEqual(turn.currentText, "第二段全文")
        XCTAssertFalse(
            turn.applyCumulativeSnapshot("分叉文本", now: 4))
        XCTAssertEqual(turn.currentText, "第二段全文")
    }

    func testFinalStepOnlyTranscriptKeepsEarlierVisibleTextAndServerAnchor() {
        var turn = SettledRunTurn(found: true, toolCards: [], reasoning: nil, finalText: "choose B", failed: false, failureText: nil, assistantRowID: 42)
        let observed = ["A cannot work offline", "choose"]
        turn.retainObservedPrefix(observed, fallbackDate: Date())
        XCTAssertEqual(turn.displayTexts, ["A cannot work offline", "choose B"])
        XCTAssertEqual(turn.textOrigins.map(\.rowID), [nil, 42])
        turn.retainObservedPrefix(observed, fallbackDate: Date())
        XCTAssertEqual(turn.displayTexts.count, 2)
    }

    func testRestoreKeepsArrivalOrder() {
        var turn = OrderedTurnParts()
        turn.restore([
            .thinking("想"),
            .text(segmentIndex: 0, text: "旁白"),
            .tool(card("t1", result: "ok"), interactive: false),
            .text(segmentIndex: 1, text: "终条"),
        ], now: 10)
        XCTAssertEqual(
            turn.parts.map(\.kind),
            [.thinking, .narration, .tool, .narration])
        XCTAssertEqual(turn.currentText, "终条")
    }
}

/// 旧时间线/段装配钉测迁移（2026-12-05 有序部件
/// 重构）：顺序守恒、段身份、快照对账、恢复往返
/// 语义逐条保留，载体换有序部件。
final class OrderedTurnPartsLegacySemanticsTests: XCTestCase {
    private func toolCard(_ id: String, failed: Bool = false) -> ToolCard {
        ToolCard(
            id: id, toolName: "shell", category: .terminal,
            title: "执行命令", summary: "ls",
            result: failed ? "err" : nil, resultFailed: failed
        )
    }

    func testAlternatingSequenceKeepsArrivalOrder() {
        var turn = OrderedTurnParts()
        turn.appendThinking("先想一下", now: 0)
        turn.appendThinking("再想一下", now: 0.1)
        turn.appendTool(card: toolCard("t1"), interactive: false, now: 1)
        turn.updateTool(
            card: ToolCard(
                id: "t1", toolName: "shell", category: .terminal,
                title: "执行命令", summary: "ls", result: "ok",
                resultFailed: false
            ),
            interactive: false, now: 2.2
        )
        turn.openTextSegment(index: 0, now: 2.3)
        turn.appendTextDelta("旁白", now: 2.4)
        turn.appendThinking("又想了想", now: 5)
        turn.openTextSegment(index: 1, now: 6)
        XCTAssertEqual(
            turn.parts.map(\.kind),
            [.thinking, .tool, .narration, .thinking, .narration])
    }

    func testThinkingDeltasMergeAndTextInterruptResumes() {
        var turn = OrderedTurnParts()
        let first = turn.appendThinking("第一句", now: 0)
        let second = turn.appendThinking("，第二句", now: 0.05)
        XCTAssertEqual(first, second)
        XCTAssertEqual(turn.parts[0].text, "第一句，第二句")
        let textID = turn.openTextSegment(index: 0, now: 1)
        turn.appendThinking("插队想想", now: 2)
        XCTAssertTrue(
            turn.parts.first { $0.id == textID }?.isOpen ?? false,
            "思考插队不许收掉正在写的正文部件")
        let resumed = turn.openTextSegment(index: 0, now: 3)
        XCTAssertEqual(resumed, textID)
    }

    func testToolCompletesInPlaceAndReplayDoesNotDuplicate() {
        var turn = OrderedTurnParts()
        turn.appendThinking("想", now: 0)
        let row = turn.appendTool(
            card: toolCard("t1"), interactive: false, now: 1)
        let replay = turn.appendTool(
            card: toolCard("t1"), interactive: false, now: 5)
        XCTAssertEqual(row, replay)
        XCTAssertEqual(turn.parts.count, 2)
        XCTAssertEqual(turn.parts.last?.startedAt, 1)
        turn.updateTool(
            card: toolCard("t1", failed: true),
            interactive: false, now: 3.5)
        XCTAssertEqual(turn.parts.count, 2)
        XCTAssertEqual(turn.parts.last?.toolFailed, true)
        XCTAssertEqual(
            turn.parts.last?.elapsedSeconds(now: 99) ?? 0,
            2.5, accuracy: 0.001)
        turn.updateTool(
            card: toolCard("nope"), interactive: false, now: 4)
        XCTAssertEqual(turn.parts.count, 2, "未知工具完成忽略")
    }

    func testSegmentSwitchClosesPreviousAndEmptySealIsNil() {
        var turn = OrderedTurnParts()
        XCTAssertNil(turn.sealCurrentText(now: 0))
        turn.appendTextDelta("甲", now: 0)
        XCTAssertEqual(turn.sealCurrentText(now: 1), "甲")
        XCTAssertNil(turn.sealCurrentText(now: 1))
        turn.appendTextDelta("乙", now: 2)
        XCTAssertEqual(turn.currentText, "乙")
        XCTAssertEqual(turn.fullTextSegments, ["甲", "乙"])
        XCTAssertEqual(turn.mergedFullText, "甲\n\n乙")
    }

    func testIncidentReplaySegmentsDoNotCarryOver() {
        let segmentA = "好，我换个更可靠的方式——用 Replicate 的公开 "
            + "DeOldify 模型，不需要 API key 的那种，或者直接调一个免费的彩色化服务。"
        let segmentB = "好，我直接用 colorize.cc 或 DeepAI 的免费接口，不需要注册。先试 DeepAI。"
        var turn = OrderedTurnParts()
        for chunk in ["好，我换个", "更可靠的方式——用 Replicate 的公开 ",
                      "DeOldify 模型，不需要 API key 的那种，",
                      "或者直接调一个免费的彩色化服务。"] {
            turn.appendTextDelta(chunk, now: 0)
        }
        XCTAssertEqual(turn.sealCurrentText(now: 1), segmentA)
        for chunk in ["好，我直接用 colorize.cc 或 ",
                      "DeepAI 的免费接口，不需要注册。先试 DeepAI。"] {
            turn.appendTextDelta(chunk, now: 2)
        }
        XCTAssertEqual(turn.currentText, segmentB)
        XCTAssertEqual(turn.sealedTextSegments, [segmentA])
        XCTAssertEqual(turn.mergedFullText, segmentA + "\n\n" + segmentB)
    }

    func testSnapshotWhitespaceAndTerminalOutputLastMessage() {
        var turn = OrderedTurnParts()
        let original = "    first  \n    "
        XCTAssertTrue(turn.applyCumulativeSnapshot(original, now: 0))
        XCTAssertEqual(turn.currentText, original)
        _ = turn.sealCurrentText(now: 1)
        // 2026-12-06：新段首换行剥除（Hermes 工具后前置
        // "\n\n"，客户端已分泡）
        turn.appendTextDelta("\nnext", now: 2)
        XCTAssertEqual(turn.currentText, "next")

        var other = OrderedTurnParts()
        other.appendTextDelta("我查一下", now: 0)
        _ = other.sealCurrentText(now: 1)
        other.appendTextDelta("查到", now: 2)
        other.applyTerminalOutput("查到了", now: 3)
        XCTAssertEqual(other.fullTextSegments, ["我查一下", "查到了"])
    }

    func testRestoreRoundTripAndReset() {
        var turn = OrderedTurnParts()
        turn.restoreTextSegments(
            sealed: ["第一段"], current: "第二段半截", now: 0)
        turn.appendTextDelta("续", now: 1)
        XCTAssertEqual(turn.fullTextSegments, ["第一段", "第二段半截续"])
        turn.reset()
        XCTAssertTrue(turn.isEmpty)
        let id = turn.appendThinking("新一轮", now: 10)
        XCTAssertEqual(id, "thinking-1")
    }


    /// 路1实测：delta offset 重放/回填重叠剪除，
    /// 正文不翻倍。
    func testRoute1DeltaOffsetDedupe() {
        var turn = OrderedTurnParts()
        turn.appendTextDelta("命令", now: 0, offset: 0)
        turn.appendTextDelta("命令", now: 1, offset: 0)
        turn.appendTextDelta("令行", now: 2, offset: 1)
        XCTAssertEqual(turn.currentText, "命令令行")
    }

}
