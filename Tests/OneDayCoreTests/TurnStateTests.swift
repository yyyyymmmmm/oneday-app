import XCTest
@testable import OneDayCore

/// 内核1期钉测：状态单账三段耗时/文案单派生、
/// 事件归约同入口 reasoning 分家不丢段。
final class TurnStateTests: XCTestCase {
    func testPublicPreviewAndMeasuredTimeExcludeToolAndAnswer() {
        var reducer = TurnEventReducer()
        reducer.apply(.init(seq: nil, event: .reasoningDelta("只计时")), now: 1)
        XCTAssertNil(reducer.parts.reasoningPreview)
        let steps = ChatRowBuilder.processSteps(parts: reducer.parts.parts, phase: .live)
        XCTAssertEqual(steps.map(\.text), [""])
        reducer.apply(.init(seq: nil, event: .reasoningAvailable("第一步")), now: 3)
        _ = reducer.parts.appendTool(card: ToolCard(id: "f", toolName: "read_file", category: .file,
            title: "读取文件", summary: "", result: "ok", resultFailed: false), interactive: false, now: 3)
        reducer.apply(.init(seq: nil, event: .reasoningAvailable("第二步")), now: 23)
        reducer.apply(.init(seq: nil, event: .reasoningAvailable("第二步修订")), now: 24)
        reducer.apply(.init(seq: nil, event: .contentDelta("答案")), now: 25)
        reducer.parts.settle(now: 31)
        XCTAssertEqual(reducer.parts.reasoningPreview, "第一步\n\n第二步修订")
        XCTAssertEqual(ChatRowBuilder.thinkingSeconds(parts: reducer.parts.parts), 2)
        XCTAssertEqual(reducer.parts.fullTextSegments, ["答案"])
    }

    func testSessionSealedCommentarySurvivesCompletionExactlyOnce() {
        var reducer = TurnEventReducer()
        reducer.apply(.init(seq: nil, event: .contentDelta("已输出")), now: 1)
        reducer.apply(.init(seq: nil, event: .interimBoundary), now: 2)
        reducer.apply(.init(seq: nil, event: .contentDelta("答案")), now: 3)
        _ = reducer.apply(.init(seq: 4, event: .terminal(kind: .completed, output: "答案全文")), now: 4)
        XCTAssertEqual(reducer.parts.fullTextSegments, ["已输出", "答案全文"])
        var restored = OrderedTurnParts()
        restored.restore([.thinking("已保存的摘要")], now: 4)
        restored.appendTextDelta("已恢复", now: 30)
        XCTAssertEqual(restored.reasoningPreview, "已保存的摘要")
        XCTAssertNil(ChatRowBuilder.thinkingSeconds(parts: restored.parts))
    }

    func testSessionCommentaryReplacesPartialAndSeals() {
        var reducer = TurnEventReducer()
        reducer.apply(.init(seq: nil, event: .contentDelta("部分")), now: 1)
        reducer.apply(.init(seq: nil, event: .interim("部分旁白")), now: 2)
        reducer.apply(.init(seq: nil, event: .contentDelta("终文")), now: 3)
        XCTAssertEqual(reducer.parts.fullTextSegments, ["部分旁白", "终文"])
    }

    func testPublicPreviewWithoutDeltasHasNoInventedDuration() {
        var reducer = TurnEventReducer()
        reducer.apply(.init(seq: nil, event: .contentDelta("正文")), now: 1)
        reducer.apply(.init(seq: nil, event: .reasoningAvailable("摘要")), now: 42)
        reducer.parts.settle(now: 43)
        XCTAssertEqual(reducer.parts.reasoningPreview, "摘要")
        XCTAssertNil(ChatRowBuilder.thinkingSeconds(parts: reducer.parts.parts))
    }

    func testTimingsSplitQueueModelTotal() {
        var state = TurnState()
        let t0 = Date(timeIntervalSince1970: 1000)
        state.advance(to: .queued, at: t0)
        state.advance(
            to: .running, at: t0.addingTimeInterval(5))
        state.advance(
            to: .finished, at: t0.addingTimeInterval(35))
        XCTAssertEqual(
            state.queueSeconds(now: t0), 5)
        XCTAssertEqual(
            state.modelSeconds(now: t0), 30)
        XCTAssertEqual(
            state.totalSeconds(now: t0), 35)
    }

    func testStatusTextNeverFakesThinking() {
        XCTAssertEqual(
            TurnState(phase: .running)
                .statusText(reasoningActive: true), "思考中")
        for phase: TurnPhase in [
            .queued, .waitingApproval, .waitingChoice,
            .reconciling, .unknown, .stopping,
        ] {
            XCTAssertNotEqual(
                TurnState(phase: phase)
                    .statusText(reasoningActive: true),
                "思考中", "\(phase) 不许误报思考")
        }
        XCTAssertEqual(
            TurnState(phase: .waitingApproval).statusText(),
            "等待批准")
        XCTAssertEqual(
            TurnState(phase: .reconciling).statusText(),
            "对账中")
        XCTAssertEqual(
            TurnState(phase: .unknown).statusText(),
            "状态确认中")
        XCTAssertNil(
            TurnState(phase: .finished).statusText())
    }

    /// delta 累加、available 整块对账本步、别步不覆
    /// 盖；正文/工具/思考分开不丢段（补帧同入口）
    func testReducerReasoningSplitNoSegmentLoss() {
        var reducer = TurnEventReducer()
        func apply(_ event: RunStreamEvent, _ now: Double) {
            _ = reducer.apply(
                RunEventEnvelope(seq: nil, event: event),
                now: now)
        }
        apply(.reasoningDelta("想"), 1)
        apply(.reasoningDelta("法"), 2)
        apply(.contentDelta("答"), 3)
        apply(.reasoningAvailable("想法整块"), 4)
        apply(.toolStarted(id: "t1", name: "read", preview: ""), 5)
        apply(.reasoningDelta("第二步"), 6)
        apply(.contentDelta("案"), 7)
        let thinking = reducer.parts.parts
            .filter { $0.kind == .thinking }
            .map(\.text)
        XCTAssertEqual(thinking, ["想法整块", "第二步"])
        XCTAssertTrue(
            reducer.parts.mergedFullText.contains("答"))
        XCTAssertTrue(
            reducer.parts.mergedFullText.contains("案"))
    }

    func testSessionSameReducer() {
        var reducer = TurnEventReducer()
        _ = reducer.apply(.init(seq: nil, event: .reasoningDelta("甲")), now: 1)
        _ = reducer.apply(.init(seq: nil, event: .reasoningDelta("乙")), now: 2)
        _ = reducer.apply(.init(seq: nil, event: .contentDelta("正文")), now: 3)
        let thinking = reducer.parts.parts
            .filter { $0.kind == .thinking }.map(\.text)
        XCTAssertEqual(thinking, ["甲乙"])
        XCTAssertTrue(
            reducer.parts.mergedFullText.contains("正文"))
    }

    /// 补帧重放正文 offset 去重不翻倍、不丢
    func testReplayOffsetNoDuplicate() {
        var reducer = TurnEventReducer()
        var first = RunEventEnvelope(
            seq: 1, event: .contentDelta("你好世界"))
        first.deltaOffset = 0
        var replay = RunEventEnvelope(
            seq: 1, event: .contentDelta("你好世界"))
        replay.deltaOffset = 0
        _ = reducer.apply(first, now: 1)
        _ = reducer.apply(replay, now: 2)
        XCTAssertEqual(reducer.parts.currentText, "你好世界")
    }
}
