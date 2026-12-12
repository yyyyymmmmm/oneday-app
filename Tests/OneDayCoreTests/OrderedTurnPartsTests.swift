import XCTest
@testable import OneDayCore

/// 有序部件钉测（2026-12-05 架构重构）：一轮一数组、
/// 活动纯派生、终条下无活动行。未接线渲染投影与历史
/// 映射已删，组装语义由 ChatRowBuilderTests 钉。
final class OrderedTurnPartsTests: XCTestCase {
    func testCardOnlyTerminalPreservesVisibleBodyAndUpdatesCardOnce() throws {
        let first = try XCTUnwrap(CardFence.makeText(id: "items", kind: "list", title: nil, data: ["items": ["甲"]]))
        let last = try XCTUnwrap(CardFence.makeText(id: "items", kind: "list", title: nil, data: ["items": ["乙"]]))
        for source in ["正文", "正文\n" + String(first.dropLast(5)), "正文\n" + first] {
            var turn = OrderedTurnParts()
            let id = turn.appendTextDelta(source, now: 1)
            turn.applyTerminalOutput(last, now: 2)
            turn.applyTerminalOutput(last, now: 3)
            turn.settle(now: 4)
            XCTAssertEqual(turn.parts.map(\.id), [try XCTUnwrap(id)])
            let result = CardFence.extract(from: turn.mergedFullText)
            XCTAssertEqual(result.strippedText, "正文")
            XCTAssertEqual(result.cards, CardFence.extract(from: last).cards)
            XCTAssertFalse(turn.mergedFullText.contains("甲"))
        }
    }

    func testTerminalReplaysMatchWholeSegmentsAndAllowRealCorrections() {
        var turn = OrderedTurnParts()
        turn.appendTextDelta("先查", now: 1)
        turn.sealCurrentText(now: 2)
        turn.applyTerminalOutput("先查", now: 3)
        XCTAssertEqual(turn.fullTextSegments, ["先查"])
        turn.appendTextDelta("结果", now: 4)
        turn.applyTerminalOutput("先查\n\n结果有两项", now: 5)
        XCTAssertEqual(turn.fullTextSegments, ["先查", "结果有两项"])
        turn.applyTerminalOutput("结果", now: 6)
        XCTAssertEqual(turn.fullTextSegments, ["先查", "结果有两项"])
        turn.applyTerminalOutput("先查的结果有三项", now: 7)
        XCTAssertEqual(turn.fullTextSegments, ["先查", "先查的结果有三项"])
    }

    func testSealedCardRevisionKeepsProseWithoutAppendingAnotherCard() throws {
        let first = try XCTUnwrap(CardFence.makeText(id: "row", kind: "list", title: nil, data: ["items": ["旧"]]))
        let last = try XCTUnwrap(CardFence.makeText(id: "row", kind: "list", title: nil, data: ["items": ["新"]]))
        var turn = OrderedTurnParts()
        turn.appendTextDelta("列表如下\n" + first, now: 1)
        turn.sealCurrentText(now: 2)
        turn.applyTerminalOutput(last, now: 3)
        XCTAssertEqual(turn.fullTextSegments, ["列表如下\n\n" + last])
    }

    func testToolBoundarySurvivesEitherEndOfTranscriptMissing() {
        let date = Date(timeIntervalSince1970: 100)
        let live = ["先说明原因", "结论"]
        for index in live.indices {
            var turn = SettledRunTurn(
                found: true, toolCards: [card("t", result: "工具原始结果")], reasoning: "摘要", finalText: live[index],
                failed: false, failureText: nil, assistantRowID: 12,
                assistantRowDate: date.addingTimeInterval(index == 0 ? -1 : 1), toolCardDates: [date])
            turn.retainObservedPrefix(live, fallbackDate: date)
            XCTAssertEqual(turn.displayTexts, live)
            XCTAssertEqual(turn.textOrigins[index].rowID, 12)
            XCTAssertLessThan(turn.textOrigins[0].date, date)
            XCTAssertGreaterThan(turn.textOrigins[1].date, date)
        }
        var interrupted = SettledRunTurn(found: true, toolCards: [], reasoning: "摘要", finalText: nil,
                                         failed: false, failureText: nil)
        interrupted.retainObservedPrefix(["已有正文\n```oneday-card\n{未完"], fallbackDate: date)
        XCTAssertEqual(interrupted.displayTexts, ["已有正文\n"])
    }

    func testIncompleteTranscriptKeepsMiddleAndTailWithoutStealingServerIDs() {
        let date = Date(timeIntervalSince1970: 10)
        var turn = SettledRunTurn(found: true, toolCards: [], reasoning: "公开摘要",
                                  finalText: "首段\n\n第三段", failed: false, failureText: nil,
                                  finalTexts: ["首段", "第三段"])
        turn.textOrigins = [.init(rowID: 11, date: date), .init(rowID: 13, date: date.addingTimeInterval(2))]
        let live = ["首段", "第二段", "第三段", "实际结论"]
        turn.retainObservedPrefix(live, fallbackDate: date)
        turn.retainObservedPrefix(live, fallbackDate: date)
        XCTAssertEqual(turn.displayTexts, live)
        XCTAssertEqual(turn.textOrigins.map(\.rowID), [11, nil, 13, nil])
        XCTAssertEqual(turn.textOrigins.map(\.date), turn.textOrigins.map(\.date).sorted())
        XCTAssertEqual(turn.reasoning, "公开摘要")
        XCTAssertFalse(turn.finalText?.contains("公开摘要") == true)
    }

    func testTranscriptShortCommonPrefixCannotHidePreviousSteps() {
        var turn = SettledRunTurn(found: true, toolCards: [], reasoning: nil,
                                  finalText: "我已确认两项。", failed: false, failureText: nil, assistantRowID: 23)
        let live = ["我", "发现证据", "我已确认"]
        turn.retainObservedPrefix(live, fallbackDate: Date())
        turn.retainObservedPrefix(live, fallbackDate: Date())
        XCTAssertEqual(turn.displayTexts, ["我", "发现证据", "我已确认两项。"])
        XCTAssertEqual(turn.textOrigins.map(\.rowID), [nil, nil, 23])
    }

    func testTranscriptCardAndCumulativeOutputDoNotDuplicateVisibleText() throws {
        let card = try XCTUnwrap(CardFence.makeText(id: "place", kind: "map", title: nil, data: ["items": ["东门"]]))
        var turn = SettledRunTurn(found: true, toolCards: [], reasoning: nil, finalText: card,
                                  failed: false, failureText: nil, assistantRowID: 42)
        let live = ["到达方式", "向东走。\n\n" + card]
        turn.retainObservedPrefix(live, fallbackDate: Date())
        turn.retainObservedPrefix(live, fallbackDate: Date())
        XCTAssertEqual(turn.displayTexts, ["到达方式", "向东走。", card])
        XCTAssertEqual(turn.textOrigins.map(\.rowID), [nil, nil, 42])
        var combined = SettledRunTurn(found: true, toolCards: [], reasoning: nil,
                                      finalText: "说明\n\n完整结论", failed: false, failureText: nil)
        combined.retainObservedPrefix(["说明", "完整"], fallbackDate: Date())
        XCTAssertEqual(combined.displayTexts, ["说明\n\n完整结论"])
    }

    func testAbsentOrFailedTurnCannotAdoptAnotherReply() {
        var missing = SettledRunTurn.notFound
        missing.retainObservedPrefix(["旧消息"], fallbackDate: Date())
        XCTAssertTrue(missing.displayTexts.isEmpty)
        var failed = SettledRunTurn(found: true, toolCards: [], reasoning: "摘要", finalText: nil,
                                    failed: true, failureText: "错误细节")
        failed.retainObservedPrefix(["旧消息"], fallbackDate: Date())
        XCTAssertTrue(failed.displayTexts.isEmpty)
    }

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
            turn.activity(),
            .thinking(title: "先查网关"))
        XCTAssertTrue(turn.activity().rendersAsRow)
    }

    func testToolStateBeatsThinking() {
        var turn = OrderedTurnParts()
        turn.appendThinking("先查", now: 0)
        turn.appendTextDelta("我先查一下", now: 1)
        turn.appendTool(card: card("t1"), interactive: false, now: 2)
        XCTAssertEqual(
            turn.parts.map(\.kind), [.thinking, .narration, .tool])
        XCTAssertEqual(turn.parts[1].status, .completed)
        guard case .tool = turn.activity() else {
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

    func testRestorePreservesMeasuredThinkingToolAndFileOrderAcrossReplay() {
        var turn = OrderedTurnParts()
        let file = FilePart(fileID: "report", fileName: "report.txt", isCatalogFile: true)
        turn.restore([
            .thinking("先查看", seconds: 1.5),
            .tool(card("t1", result: "ok"), interactive: false),
            .file(file),
            .thinking("检查结果", seconds: 2),
            .text(segmentIndex: 0, text: "正文")
        ], now: 1_000)
        XCTAssertEqual(turn.parts.map(\.kind), [.thinking, .tool, .file, .thinking, .narration])
        XCTAssertEqual(turn.parts.map(\.startedAt), [996.5, 998, 998, 998, 1_000])
        XCTAssertEqual(turn.parts.filter { $0.kind == .thinking }.map(\.status), [.completed, .completed])
        XCTAssertEqual(turn.currentText, "正文")
        let ids = turn.parts.map(\.id)
        turn.appendFile(file, now: 1_100)
        turn.applyStepReasoning("检查结果修订", now: 1_101)
        turn.applyStepReasoning("检查结果修订", now: 1_102)
        turn.settle(now: 1_200)
        XCTAssertEqual(turn.fileParts, [file])
        XCTAssertEqual(turn.parts.map(\.id), ids)
        XCTAssertEqual(turn.reasoningPreview, "先查看\n\n检查结果修订")
        XCTAssertEqual(ChatRowBuilder.thinkingSeconds(parts: turn.parts), 3.5)
    }

    func testRestoredThinkingOnlyResumesTimingOnFirstVisibleDelta() {
        var turn = OrderedTurnParts()
        let file = FilePart(fileID: "f", fileName: "f.md", isCatalogFile: true)
        turn.restore([.thinking("原文", seconds: 3), .file(file)], now: 50)
        let originalID = turn.parts.first?.id
        XCTAssertEqual(ChatRowBuilder.thinkingSeconds(parts: turn.parts), 3)
        XCTAssertEqual(turn.appendThinking("续传", now: 100), originalID)
        XCTAssertEqual(turn.appendThinking("后续", now: 101), originalID)
        XCTAssertEqual(turn.reasoningPreview, "原文续传后续")
        turn.applyStepReasoning("更新后的完整预览", now: 102)
        turn.applyStepReasoning("更新后的完整预览", now: 500)
        XCTAssertEqual(turn.parts.map(\.kind), [.thinking, .file])
        XCTAssertEqual(turn.parts.first?.id, originalID)
        XCTAssertEqual(turn.reasoningPreview, "更新后的完整预览")
        XCTAssertEqual(ChatRowBuilder.thinkingSeconds(parts: turn.parts), 5)
    }

    func testRestoredPreviewAndPrivateDeltaCollapseIntoOnePublicSnapshot() {
        var turn = OrderedTurnParts()
        turn.restore([.thinking("已公开", seconds: 2)], now: 100)
        let id = turn.parts.first?.id
        turn.appendThinking("不可展示", now: 200, awaitingPreview: true)
        XCTAssertEqual(turn.reasoningPreview, "已公开")
        turn.appendTextDelta("回复", now: 201)
        turn.applyStepReasoning("服务端公开摘要", now: 220)
        XCTAssertEqual(turn.parts.map(\.kind), [.thinking, .narration])
        XCTAssertEqual(turn.parts.first?.id, id)
        XCTAssertEqual(turn.reasoningPreview, "服务端公开摘要")
        XCTAssertEqual(ChatRowBuilder.thinkingSeconds(parts: turn.parts), 3)
    }

    func testRestoreNeverInventsMissingOrInvalidDurations() {
        let durations: [Double?] = [nil, -1, .infinity, .nan]
        for seconds in durations {
            var turn = OrderedTurnParts()
            turn.restore([.thinking("已有摘要", seconds: seconds)], now: 1)
            turn.applyStepReasoning("公开摘要", now: 50)
            turn.settle(now: 150)
            XCTAssertEqual(turn.reasoningPreview, "公开摘要")
            XCTAssertNil(ChatRowBuilder.thinkingSeconds(parts: turn.parts))
        }
    }

    func testFirstTurnPreviewSurvivesWaitAndReplacesRestoredStep() throws {
        var reducer = TurnEventReducer()
        func apply(_ type: String, _ payload: [String: String], seq: Int) throws {
            let event = CanonicalEventParser.parse([
                "method": "event",
                "params": [
                    "type": type, "session_id": "test", "seq": seq,
                    "admission_id": "a1", "execution_generation": 1, "payload": payload
                ]
            ])
            let envelope = try XCTUnwrap(event?.envelope)
            reducer.apply(envelope, now: Double(seq))
        }
        try apply("tool.progress", ["tool_name": "_thinking", "delta": "首个摘要"], seq: 1)
        XCTAssertEqual(reducer.parts.reasoningPreview, "首个摘要")
        reducer.parts.restore([.thinking("首个摘要")], now: 2)
        try apply("thinking.delta", ["text": "Waiting for provider"], seq: 3)
        XCTAssertEqual(reducer.parts.reasoningPreview, "首个摘要")
        try apply("tool.progress", ["name": "_thinking", "preview": "新摘要"], seq: 4)
        XCTAssertEqual(reducer.parts.reasoningPreview, "新摘要")
        try apply("reasoning.available", ["text": "已核实摘要"], seq: 5)
        XCTAssertEqual(reducer.parts.parts.map(\.text), ["已核实摘要"])
        XCTAssertNil(ChatRowBuilder.thinkingSeconds(parts: reducer.parts.parts))
    }

    func testRestoredDurationWithoutPreviewSurvivesSettlementButNotEmptyPlaceholders() {
        var turn = OrderedTurnParts()
        turn.restore([.thinking(""), .thinking(" ", seconds: -1),
                      .thinking("", seconds: 2.5), .thinking(" ", seconds: 0)], now: 100)
        XCTAssertEqual(turn.parts.count, 2)
        XCTAssertNil(turn.reasoningPreview)
        turn.appendTextDelta("正文", now: 200)
        turn.settle(now: 300)
        XCTAssertEqual(turn.parts.map(\.kind), [.thinking, .thinking, .final])
        XCTAssertNil(turn.reasoningPreview)
        XCTAssertEqual(ChatRowBuilder.thinkingSeconds(parts: turn.parts), 2.5)
        turn.reset()
        turn.appendThinking("", now: 1)
        turn.settle(now: 10)
        XCTAssertTrue(turn.parts.isEmpty)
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
        XCTAssertEqual(turn.currentText, "命令行")
    }

    func testWireOffsetsIncludeUTF16AndTrimmedLeadingNewlines() {
        var turn = OrderedTurnParts()
        turn.appendTextDelta("\n🚀好", now: 0, offset: 0)
        turn.appendTextDelta("🚀好", now: 1, offset: 1)
        turn.appendTextDelta("好呀", now: 2, offset: 3)
        XCTAssertEqual(turn.currentText, "🚀好呀")
        turn.appendTextDelta("哈", now: 3, offset: 5)
        turn.appendTextDelta("哈", now: 4, offset: 6)
        XCTAssertEqual(turn.currentText, "🚀好呀哈哈")
    }

    func testWireOffsetDedupeCombiningMarks() {
        var turn = OrderedTurnParts()
        turn.appendTextDelta("e\u{301}", now: 0, offset: 0)
        turn.appendTextDelta("\u{301}!", now: 1, offset: 1)
        XCTAssertEqual(turn.currentText, "e\u{301}!")
    }

}
