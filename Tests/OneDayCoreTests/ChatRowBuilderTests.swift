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

    private func fixtureParts() -> [TurnPart] {
        [
            part("r1", .thinking, text: "先想", start: 0, end: 2),
            part("n1", .narration, text: "我先查一下", start: 2),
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
        XCTAssertEqual(narration, "我先查一下")
        XCTAssertEqual(answer, "查完了")
        XCTAssertEqual(summary.key, "thinking-u1")
        XCTAssertEqual(summary.steps.map(\.text),
                       ["先想", "运行命令", "再想"])
        XCTAssertEqual(summary.stepCount, 1)
        XCTAssertEqual(summary.oneLine.title, "工作了 4:05")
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
