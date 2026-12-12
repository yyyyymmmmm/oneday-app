import XCTest
@testable import OneDayCore

/// Canonical event replay into OrderedTurnParts:
/// interim replacement, tool boundaries and terminal
/// output must not duplicate or reorder presentation.
final class HermesEventReplayTests: XCTestCase {

    // MARK: - 回放驱动（与 App 事件分支同一映射）

    private func replay(_ lines: [String]) -> OrderedTurnParts {
        var turn = OrderedTurnParts()
        var now: TimeInterval = 0
        for line in lines {
            now += 1
            let jsonText = line.hasPrefix("data: ")
                ? String(line.dropFirst(6)) : line
            guard let data = jsonText.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(
                    with: data) as? [String: Any],
                  let envelope = CanonicalEventParser.parse(root)?
                    .envelope else {
                continue
            }
            switch envelope.event {
            case .contentDelta(let delta):
                turn.appendTextDelta(delta, now: now, phase: envelope.textPhase)
            case .interim(let text):
                turn.applyInterim(text, now: now)
            case .interimBoundary:
                turn.sealCurrentText(now: now)
            case .reasoningDelta(let text):
                turn.appendThinking(text, now: now)
            case .reasoningAvailable(let text):
                turn.applyReasoningAvailable(text, now: now)
            case .toolStarted(let id, let name, _):
                _ = turn.sealCurrentText(now: now)
                turn.appendTool(
                    card: card(id, name: name), interactive: false,
                    now: now
                )
            case .toolCompleted(let id, let name, let preview, let failed):
                turn.updateTool(
                    card: card(
                        id, name: name, result: preview, failed: failed
                    ),
                    interactive: false, now: now
                )
            case .terminal(let kind, let output):
                if kind == .completed, let output {
                    turn.applyTerminalOutput(output, now: now)
                }
                turn.settle(now: now)
            default:
                break
            }
        }
        return turn
    }

    private func card(
        _ id: String, name: String, result: String? = nil,
        failed: Bool = false
    ) -> ToolCard {
        ToolCard(
            id: id, toolName: name, category: .terminal,
            title: name, summary: "", result: result,
            resultFailed: failed
        )
    }

    private func json(_ object: [String: Any]) -> String {
        var payload = object
        let type = payload.removeValue(forKey: "event") as? String ?? ""
        let seq = payload.removeValue(forKey: "seq")
        if let delta = payload.removeValue(forKey: "delta") {
            payload["text"] = delta
        }
        if type == "tool.started" || type == "tool.completed" {
            payload["tool_id"] = payload.removeValue(
                forKey: "tool_call_id")
            payload["name"] = payload.removeValue(forKey: "tool")
        }
        if type == "run.completed" {
            payload["text"] = payload.removeValue(forKey: "output")
            payload["status"] = "complete"
        }
        let canonicalType = switch type {
        case "tool.started": "tool.start"
        case "tool.completed": "tool.complete"
        case "run.completed": "message.complete"
        default: type
        }
        var params: [String: Any] = [
            "type": canonicalType, "session_id": "s",
            "payload": payload,
        ]
        if let seq { params["seq"] = seq }
        let data = try! JSONSerialization.data(
            withJSONObject: ["method": "event", "params": params],
            options: [.sortedKeys])
        return "data: " + String(data: data, encoding: .utf8)!
    }

    private func delta(_ seq: Int, _ text: String) -> String {
        json(["seq": seq, "event": "message.delta", "delta": text])
    }

    private func interim(
        _ seq: Int, _ text: String, streamed: Bool
    ) -> String {
        json([
            "seq": seq, "event": "message.interim", "text": text,
            "already_streamed": streamed,
        ])
    }

    private func reasoning(_ seq: Int, _ text: String) -> String {
        json(["seq": seq, "event": "reasoning.available", "text": text])
    }

    private func toolStart(_ seq: Int, _ id: String) -> String {
        json([
            "seq": seq, "event": "tool.started", "tool": "terminal",
            "preview": "ls", "tool_call_id": id,
        ])
    }

    private func toolDone(_ seq: Int, _ id: String) -> String {
        json([
            "seq": seq, "event": "tool.completed", "tool": "terminal",
            "duration": 0.2, "error": false, "tool_call_id": id,
        ])
    }

    private func completed(_ seq: Int, _ output: String) -> String {
        json(["seq": seq, "event": "run.completed", "output": output])
    }

    private func texts(_ turn: OrderedTurnParts) -> [String] {
        turn.parts.filter { $0.kind.isText }.map(\.text)
    }

    // MARK: - 根因 1：interim 是替换，不是增量

    func testConsecutiveInterimItemsSurviveDirectFinalWithoutTools() {
        let turn = replay([interim(1, "先查资料", streamed: false),
                           interim(2, "查到两份", streamed: false), completed(3, "结论")])
        XCTAssertEqual(texts(turn), ["先查资料", "查到两份", "结论"])
    }

    func testTypedFinalStartsANewBubbleAtFirstDelta() {
        let turn = replay([json(["event": "message.delta", "phase": "commentary", "delta": "正在检查"]),
                           json(["event": "message.delta", "phase": "analysis", "delta": "hidden"]),
                           json(["event": "message.delta", "phase": "final_answer", "delta": "结果"]),
                           delta(4, "如下")])
        XCTAssertEqual(texts(turn), ["正在检查", "结果如下"])
        XCTAssertEqual(turn.parts.last?.kind, .final)
    }

    /// 服务端判定「增量只流了半截」→ interim 全文重发。
    /// 旧实现 += 拼接，得「我先查一我先查一下目录」。
    func testInterimAfterPartialStreamReplacesStepText() {
        let turn = replay([
            delta(1, "我先查一"),
            interim(2, "我先查一下目录", streamed: false),
            toolStart(3, "c1"),
            toolDone(4, "c1"),
            delta(5, "\n\n查到了"),
            completed(6, "查到了"),
        ])
        XCTAssertEqual(texts(turn), ["我先查一下目录", "查到了"])
    }

    func testInterimAlreadyStreamedClosesWithoutRepeatingText() {
        let turn = replay([
            delta(1, "我先查一下"),
            interim(2, "我先查一下", streamed: true),
            toolStart(3, "c1"),
            toolDone(4, "c1"),
            delta(5, "\n\n好了"),
            completed(6, "好了"),
        ])
        XCTAssertEqual(texts(turn), ["我先查一下", "好了"])
    }

    /// 本步一个增量都没流（provider 不流式）：interim 直接
    /// 成段，不吞不叠
    func testInterimWithoutAnyDeltaOpensSegment() {
        let turn = replay([
            interim(1, "先看一眼", streamed: false),
            toolStart(2, "c1"),
            toolDone(3, "c1"),
            completed(4, "看完了"),
        ])
        XCTAssertEqual(texts(turn), ["先看一眼", "看完了"])
    }

    // MARK: - 根因 2：工具后段首 "\n\n" 与终条 output

    /// 旧实现：新泡以 "\n\n" 开头（顶部空两行），且终条
    /// output 不带前缀→累积对账失败→末段新开＝重复一遍
    func testToolBoundaryBreakIsStrippedAndFinalNotDuplicated() {
        let turn = replay([
            delta(1, "我查一下"),
            toolStart(2, "c1"),
            toolDone(3, "c1"),
            delta(4, "\n\n"),
            delta(5, "结果是"),
            delta(6, " 42"),
            completed(7, "结果是 42"),
        ])
        XCTAssertEqual(texts(turn), ["我查一下", "结果是 42"])
        XCTAssertEqual(turn.parts.last?.kind, .final)
    }

    /// 终条 output 比流出的更完整（尾部增量丢了）：替换补齐
    func testFinalOutputCompletesTruncatedStream() {
        let turn = replay([
            delta(1, "答案"),
            completed(2, "答案是 7。"),
        ])
        XCTAssertEqual(texts(turn), ["答案是 7。"])
    }

    /// 多工具连发、中间无正文：终条只替换最后一步，前面
    /// 的旁白原样保留
    func testFinalOutputOnlyTouchesLastStep() {
        let turn = replay([
            delta(1, "第一步说明"),
            toolStart(2, "a"), toolDone(3, "a"),
            delta(4, "\n\n第二步说明"),
            toolStart(5, "b"), toolDone(6, "b"),
            delta(7, "\n\n最终"),
            completed(8, "最终答复"),
        ])
        XCTAssertEqual(
            texts(turn), ["第一步说明", "第二步说明", "最终答复"]
        )
    }

    /// 最后一步没有任何增量（工具后直接终态）：终条追加
    func testFinalOutputAppendsWhenLastStepHasNoText() {
        let turn = replay([
            delta(1, "我查"),
            toolStart(2, "a"), toolDone(3, "a"),
            completed(4, "查好了"),
        ])
        XCTAssertEqual(texts(turn), ["我查", "查好了"])
    }

    // MARK: - 根因 3：思考是本步快照、排在本步正文前

    func testReasoningSnapshotPrecedesStepText() {
        let turn = replay([
            delta(1, "我看看"),
            reasoning(2, "用户要目录列表，先 ls"),
            toolStart(3, "a"), toolDone(4, "a"),
            delta(5, "\n\n有三个文件"),
            reasoning(6, "列完了，直接回答"),
            completed(7, "有三个文件"),
        ])
        XCTAssertEqual(
            turn.parts.map(\.kind),
            [.thinking, .narration, .tool, .thinking, .final]
        )
        XCTAssertEqual(
            turn.parts.first?.text, "用户要目录列表，先 ls"
        )
    }

    /// 本步无正文时重复快照整段替换而不叠加（HQ）
    func testRepeatedReasoningSnapshotReplaces() {
        var turn = OrderedTurnParts()
        turn.applyReasoningAvailable("想法 v1", now: 1)
        turn.applyReasoningAvailable("想法 v2", now: 2)
        let thinking = turn.parts.filter { $0.kind == .thinking }
        XCTAssertEqual(thinking.map(\.text), ["想法 v2"])
    }

    /// reasoning.delta 增量续段：多片拼成全文，不许
    /// 只剩最后一片（2026-12-12 消失洞①）
    func testReasoningDeltaAppendsAcrossFrames() {
        var turn = OrderedTurnParts()
        turn.appendThinking("先查", now: 1)
        turn.appendThinking("网关", now: 2)
        turn.appendThinking("再看内存", now: 3)
        XCTAssertEqual(
            turn.parts.filter { $0.kind == .thinking }
                .map(\.text),
            ["先查网关再看内存"])
        XCTAssertEqual(turn.reasoningText, "先查网关再看内存")
    }

    /// 正文已流＋增量思考在场时，available 快照不许
    /// 冲掉增量全文；本步无思考时快照入段排正文前
    func testReasoningAvailableDoesNotClobberDelta() {
        var turn = OrderedTurnParts()
        turn.appendThinking("增量思考全文", now: 1)
        turn.appendTextDelta("正文", now: 2)
        turn.applyReasoningAvailable("截断快照", now: 3)
        XCTAssertEqual(turn.reasoningText, "增量思考全文")

        var snapshotOnly = OrderedTurnParts()
        snapshotOnly.appendTextDelta("正文", now: 1)
        snapshotOnly.applyReasoningAvailable("快照思考", now: 2)
        XCTAssertEqual(
            snapshotOnly.parts.map(\.kind),
            [.thinking, .narration])
        XCTAssertEqual(snapshotOnly.reasoningText, "快照思考")
    }

    /// 工具多步：每步思考各成段、步序不乱
    func testMultiStepReasoningOrder() {
        var turn = OrderedTurnParts()
        turn.appendThinking("第一步想", now: 1)
        turn.appendTool(
            card: card("a", name: "terminal", result: "ok"),
            interactive: false, now: 2)
        turn.appendThinking("第二步想", now: 3)
        turn.appendTool(
            card: card("b", name: "terminal", result: "ok"),
            interactive: false, now: 4)
        turn.appendTextDelta("答复", now: 5)
        XCTAssertEqual(
            turn.parts.map(\.kind),
            [.thinking, .tool, .thinking, .tool, .narration])
        XCTAssertEqual(
            turn.reasoningText, "第一步想\n\n第二步想")
    }

    // MARK: - 落定形态：终条唯一

    func testSettledHasSingleFinal() {
        let turn = replay([
            delta(1, "我查"),
            reasoning(2, "需要 ls"),
            toolStart(3, "a"), toolDone(4, "a"),
            delta(5, "\n\n完成"),
            completed(6, "完成"),
        ])
        XCTAssertEqual(
            turn.parts.filter { $0.kind.isProcess }.map(\.kind),
            [.thinking, .tool])
        let bubbles = turn.parts.filter { $0.kind.isText }
        XCTAssertEqual(bubbles.map(\.kind), [.narration, .final])
        XCTAssertEqual(bubbles.map(\.text), ["我查", "完成"])
    }

    /// 逐字流式期间文本部件 id 恒定（行键不变＝气泡原位
    /// 长字，不换行不跳）
    func testTextPartIdentityStableAcrossDeltasAndInterim() {
        var turn = OrderedTurnParts()
        turn.appendTextDelta("一", now: 1)
        let id = turn.parts.last?.id
        turn.appendTextDelta("二", now: 2)
        turn.applyInterim("一二三", now: 3)
        XCTAssertEqual(turn.parts.last?.id, id)
        XCTAssertEqual(turn.sealedTextSegments, ["一二三"])
        XCTAssertTrue(turn.currentText.isEmpty)
        turn.appendTextDelta("下一段", now: 4)
        XCTAssertNotEqual(turn.parts.last?.id, id)
        XCTAssertEqual(turn.fullTextSegments, ["一二三", "下一段"])
    }

    /// 段首只剥换行，不剥缩进（缩进代码块首行空格是内容）
    func testLeadingIndentPreserved() {
        var turn = OrderedTurnParts()
        turn.appendTextDelta("\n\n    code", now: 1)
        XCTAssertEqual(turn.currentText, "    code")
    }
}
