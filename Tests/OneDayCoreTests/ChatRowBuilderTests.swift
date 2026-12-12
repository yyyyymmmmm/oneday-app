import XCTest
@testable import OneDayCore

/// 内核 3 期单一 RowBuilder 钉测：直播=落定=历史
/// 同部件同行序逐行一致、workedSinceWords 并泡、
/// 思考步/秒/展开键单派生。
final class ChatRowBuilderTests: XCTestCase {
    private func part(
        _ id: String, _ kind: TurnPartKind, text: String = "",
        toolName: String? = nil, toolTitle: String? = nil,
        failed: Bool = false, start: TimeInterval,
        end: TimeInterval? = nil
    ) -> TurnPart {
        TurnPart(
            id: id, kind: kind,
            status: failed ? .failed : .completed, text: text,
            toolName: toolName, toolTitle: toolTitle,
            startedAt: start, endedAt: end ?? start
        )
    }

    func testHermesDisplayFlagsApplyToLiveAndHistory() {
        for value: JSONValue in [.bool(false), .number(0), .string(" FALSE ")] {
            let flags = ChatProcessVisibility(config: [
                "display": .object(["show_reasoning": value, "tool_progress": .string("off")])
            ])
            for phase: ChatRowBuilder.Phase in [.live, .settled] {
                let steps = ChatRowBuilder.processSteps(
                    parts: fixtureParts(), phase: phase, visibility: flags)
                XCTAssertTrue(steps.isEmpty)
                var failed = fixtureParts()
                failed[2].status = .failed
                let failures = ChatRowBuilder.processSteps(
                    parts: failed, phase: phase, visibility: flags)
                XCTAssertEqual(failures.map(\.kind), [.progress])
                XCTAssertTrue(failures[0].failed)
            }
        }
        XCTAssertEqual(ChatProcessVisibility(config: [:]), .init())
    }

    private func fixtureParts() -> [TurnPart] {
        [
            part("r1", .thinking, text: "先想", start: 0, end: 2),
            part("n1", .narration, text: "我先查一下，当前有两条告警。", start: 2),
            part("t1", .tool, toolName: "terminal",
                 toolTitle: "运行命令", start: 3, end: 5),
            part("r2", .thinking, text: "再想", start: 5, end: 6),
            part("a1", .final, text: "查完了", start: 6),
        ]
    }

    /// 直播终条到齐与历史映射同部件：行描述逐行一致
    /// （展开键、步序、秒数、标题全同）。
    func testLiveEqualsSettledEqualsHistory() {
        let parts = fixtureParts()
        let live = ChatRowBuilder.rows(
            parts: parts, token: "u1", phase: .live,
            turnSeconds: 245
        )
        let settled = ChatRowBuilder.rows(
            parts: parts, token: "u1", phase: .settled,
            turnSeconds: 245
        )
        XCTAssertEqual(live, settled)
        XCTAssertEqual(live.count, 3)
        guard case .text(_, let narration, false) = live[0],
              case .process(let summary) = live[1],
              case .text(_, let answer, true) = live[2]
        else { return XCTFail("行序应为旁白泡/过程行/终条") }
        XCTAssertEqual(narration, "我先查一下，当前有两条告警。")
        XCTAssertEqual(answer, "查完了")
        XCTAssertEqual(summary.key, "thinking-u1")
        XCTAssertEqual(summary.steps.map(\.text),
                       ["先想", "运行命令", "再想"])
        XCTAssertEqual(summary.stepCount, 1)
        XCTAssertEqual(summary.oneLine.title, "工作了 4:05")
    }

    func testOnlyExactProgressCanMoveIntoSettledProcess() throws {
        var parts = fixtureParts()
        parts[1].text = "我先查一下。"
        func rows(_ phase: ChatRowBuilder.Phase, tools: Bool = true) -> [ChatRowDescriptor] {
            ChatRowBuilder.rows(parts: parts, token: "turn", phase: phase,
                                visibility: .init(showToolProgress: tools))
        }
        func texts(_ rows: [ChatRowDescriptor]) -> [String] {
            rows.compactMap { if case let .text(_, text, _) = $0 { return text }; return nil }
        }
        XCTAssertEqual(texts(rows(.live)), ["我先查一下。", "查完了"])
        XCTAssertEqual(texts(rows(.settled, tools: false)), ["我先查一下。", "查完了"])
        let settled = rows(.settled)
        XCTAssertEqual(texts(settled), ["查完了"])
        let summary = try XCTUnwrap(settled.compactMap(\.processSummary).first)
        XCTAssertEqual(summary.stepCount, 1)
        XCTAssertEqual(summary.steps.map(\.text), ["先想", "我先查一下。", "运行命令", "再想"])
        for important in ["我先查一下？", "我先查一下。请先备份。", "我先查一下\nhttps://example.org", "错误 404"] {
            parts[1].text = important
            XCTAssertEqual(texts(rows(.settled)), [important, "查完了"])
        }
        parts[1].text = "我先查一下。"
        parts.removeLast()
        XCTAssertEqual(texts(rows(.settled)), ["我先查一下。"])
    }

    func testSilentReactionAndTodoFailuresRemainVisibleAndSplitBubbles() {
        for name in ["react", "react_to_message", "todo", "todo_list"] {
            var parts = fixtureParts()
            parts[2].toolName = name
            let quiet = ChatRowBuilder.rows(parts: parts, token: "u", phase: .settled)
            XCTAssertEqual(quiet.count, 2)
            XCTAssertEqual(quiet.first?.processSummary?.stepCount, 0)
            parts[2].status = .failed
            let rows = ChatRowBuilder.rows(parts: parts, token: "u", phase: .settled,
                                           visibility: .init(showReasoning: false, showToolProgress: false))
            XCTAssertEqual(rows.count, 3)
            XCTAssertEqual(rows.compactMap(\.processSummary).first?.failedCount, 1)
        }
    }

    func testAnonymousCompletionUsesNearestOpenMatchInCurrentTurn() {
        let parts = [
            TurnPart(id: "a", kind: .tool, status: .running, toolID: "live-anonymous-10", toolName: "read", startedAt: 0),
            TurnPart(id: "b", kind: .tool, status: .running, toolID: "live-anonymous-11", toolName: "list", startedAt: 1),
            TurnPart(id: "c", kind: .tool, status: .completed, toolID: "live-anonymous-12", toolName: "read", startedAt: 2),
            TurnPart(id: "d", kind: .tool, status: .running, toolID: "server", toolName: "read", startedAt: 3),
        ]
        let live = OrderedTurnParts(parts: parts, isSettled: false)
        XCTAssertEqual(live.openAnonymousToolID(named: "read"), "live-anonymous-10")
        XCTAssertEqual(live.openAnonymousToolID(named: "tool_call"), "live-anonymous-11")
        XCTAssertNil(live.openAnonymousToolID(named: "search"))
    }

    func testSteerDoesNotSplitHistoryReasoningOrBecomeFallbackAnchor() {
        let messages = [
            SessionMessage(id: 10, role: "user", content: "查询"),
            SessionMessage(id: 11, role: "assistant", content: "第一段", reasoningContent: "预览一"),
            SessionMessage(id: 12, role: "user", content: "只看今天", displayKind: "steer"),
            SessionMessage(id: 13, role: "assistant", content: "第二段", reasoningContent: "预览二")
        ]
        let turn = RunTranscriptSettle.settle(messages: messages)
        XCTAssertEqual(turn.userRowID, 10)
        XCTAssertEqual(turn.reasoning, "预览一\n\n预览二")
        XCTAssertEqual(turn.displayTexts, ["第一段", "第二段"])
        let items = SessionHistoryImport.richItems(from: messages)
        XCTAssertEqual(items.filter(\.isSteer).map(\.content), ["只看今天"])
        XCTAssertEqual(items.compactMap(\.reasoning), ["预览一\n\n预览二"])
    }

    /// workedSinceWords：只隔思考/静默工具的正文并
    /// 一泡；真实工具打断不并。
    func testWorkedSinceWordsMerging() {
        let merged = ChatRowBuilder.rows(parts: [
            part("n1", .narration, text: "第一段", start: 0),
            part("r1", .thinking, text: "想", start: 1, end: 2),
            part("s1", .tool, toolName: "todo_list",
                 toolTitle: "待办", start: 2),
            part("a1", .final, text: "第二段", start: 3),
        ], token: "u", phase: .settled, turnSeconds: 10)
        let texts = merged.compactMap { row -> String? in
            if case .text(_, let text, _) = row { return text }
            return nil
        }
        XCTAssertEqual(texts, ["第一段\n\n第二段"])
        // 静默工具不入步
        let summary = merged.compactMap(\.processSummary).first
        XCTAssertEqual(summary?.stepCount, 0)

        let broken = ChatRowBuilder.rows(parts: [
            part("n1", .narration, text: "第一段", start: 0),
            part("t1", .tool, toolName: "terminal",
                 toolTitle: "运行命令", start: 1),
            part("a1", .final, text: "第二段", start: 2),
        ], token: "u", phase: .settled, turnSeconds: 10)
        let brokenTexts = broken.compactMap { row -> String? in
            if case .text(_, let text, _) = row { return text }
            return nil
        }
        XCTAssertEqual(brokenTexts, ["第一段", "第二段"])
    }

    /// 纯思考秒数认思考区间和，不认整轮墙钟；
    /// 无思考区间不编秒。
    func testPureThinkingSecondsFromIntervals() {
        let summary = ChatRowBuilder.processSummary(parts: [
            part("r1", .thinking, text: "想了想", start: 0, end: 7),
            part("a1", .final, text: "答", start: 100),
        ], token: "u", phase: .settled, turnSeconds: 100)
        XCTAssertEqual(summary?.seconds, 7)
        XCTAssertEqual(summary?.oneLine.title, "思考了 7s")

        let noSeconds = ChatRowBuilder.processSummary(parts: [
            TurnPart(id: "r1", kind: .thinking, status: .completed,
                     text: "历史思考", startedAt: 0),
            part("a1", .final, text: "答", start: 100),
        ], token: "u", phase: .settled, turnSeconds: 100)
        XCTAssertNil(noSeconds?.seconds)
        XCTAssertEqual(noSeconds?.oneLine.title, "已思考")
    }

    /// 直播无终条出等待行，与落定过程行同键同步骤
    /// （展开一本账）；失败步计数进 meta。
    func testActivityAndProcessShareKeyAndSteps() {
        var parts = fixtureParts()
        parts.removeLast()
        parts[2] = part("t1", .tool, toolName: "terminal",
                        toolTitle: "运行命令", failed: true,
                        start: 3, end: 5)
        let live = ChatRowBuilder.rows(
            parts: parts, token: "u1", phase: .live)
        guard case .activity(let activity) = live.last
        else { return XCTFail("直播无终条应出等待行") }
        let settled = ChatRowBuilder.rows(
            parts: parts, token: "u1", phase: .settled,
            turnSeconds: 65)
        guard case .process(let process) = settled.last
        else { return XCTFail("落定无终条过程行置尾不消失") }
        XCTAssertEqual(activity.key, process.key)
        XCTAssertEqual(activity.steps, process.steps)
        XCTAssertEqual(process.failedCount, 1)
        XCTAssertEqual(process.oneLine.meta, "1 失败")
        XCTAssertEqual(process.steps[1].detail, "未成功")
    }
}
