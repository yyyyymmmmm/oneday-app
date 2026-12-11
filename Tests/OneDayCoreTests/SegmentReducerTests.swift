import XCTest
@testable import OneDayCore

/// 分段 fixture 四场景（治本一期第 5 条验收）：
/// text→tool→text、静默工具合并、连续工具 run、
/// interim 封口；外加 complete≠turn 结束与历史重写。
final class SegmentReducerTests: XCTestCase {

    private func messages(
        _ rows: [SegmentRow]
    ) -> [(text: String, interim: Bool)] {
        rows.compactMap {
            if case .message(_, let text, let interim, _) = $0 {
                return (text, interim)
            }
            return nil
        }
    }

    private func activityRuns(
        _ rows: [SegmentRow]
    ) -> [[Segment]] {
        rows.compactMap {
            if case .activityRun(let segments, _) = $0 {
                return segments
            }
            return nil
        }
    }

    /// 场景一：text→tool→text 三段，工具封前段，
    /// 前段按位置推断 interim，末段为答案。
    func testTextToolTextSegmentsAndInterimInference() {
        var reducer = SegmentReducer()
        reducer.apply(.messageStart(turnID: "t1"), now: 0)
        reducer.apply(.messageDelta("先查一下"), now: 1)
        reducer.apply(.messageDelta("资料"), now: 2)
        reducer.apply(.toolStart(
            id: "tool-1", name: "search", title: "搜索",
            summary: nil, silent: false
        ), now: 3)
        reducer.apply(.toolComplete(
            id: "tool-1", failed: false, summary: "3 条"
        ), now: 4)
        reducer.apply(.messageDelta("查到了，结论是…"), now: 5)
        reducer.apply(.messageComplete(nil), now: 6)

        let turn = reducer.currentTurn
        XCTAssertEqual(turn?.segments.count, 3)
        XCTAssertEqual(
            turn?.segments.map(\.sourceOrder), [0, 1, 2]
        )
        XCTAssertEqual(turn?.segments[0].text, "先查一下资料")
        XCTAssertEqual(turn?.segments[0].status, .sealed)

        let rows = SegmentProjection.rows(for: reducer)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(
            messages(rows).map(\.text),
            ["先查一下资料", "查到了，结论是…"]
        )
        XCTAssertEqual(
            messages(rows).map(\.interim), [true, false]
        )
        XCTAssertEqual(activityRuns(rows).first?.count, 1)
    }

    /// 场景二：只隔静默工具的相邻文本合并为一泡，
    /// 静默工具不成 activity 行。
    func testSilentToolMergesAdjacentText() {
        var reducer = SegmentReducer()
        reducer.apply(.messageStart(turnID: "t1"), now: 0)
        reducer.apply(.messageDelta("第一段"), now: 1)
        reducer.apply(.toolStart(
            id: "tool-quiet", name: "memory", title: nil,
            summary: nil, silent: true
        ), now: 2)
        reducer.apply(.toolComplete(
            id: "tool-quiet", failed: false, summary: nil
        ), now: 3)
        reducer.apply(.messageDelta("第二段"), now: 4)
        reducer.apply(.messageComplete(nil), now: 5)
        reducer.apply(.sessionInfo(running: false), now: 6)

        let rows = SegmentProjection.rows(for: reducer)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(
            messages(rows).map(\.text), ["第一段\n\n第二段"]
        )
        XCTAssertEqual(messages(rows).map(\.interim), [false])
        XCTAssertTrue(activityRuns(rows).isEmpty)
    }

    /// 场景三：连续工具合成一个 activity run 行，
    /// 消息段打断分组；同 tool_id 重放不新起段。
    func testContinuousToolsFormOneRun() {
        var reducer = SegmentReducer()
        reducer.apply(.messageStart(turnID: "t1"), now: 0)
        for index in 1...3 {
            reducer.apply(.toolStart(
                id: "tool-\(index)", name: "exec",
                title: "执行", summary: nil, silent: false
            ), now: TimeInterval(index))
            reducer.apply(.toolComplete(
                id: "tool-\(index)", failed: false, summary: nil
            ), now: TimeInterval(index))
        }
        // 重放同一 tool_id：upsert 原位，段数不变。
        reducer.apply(.toolStart(
            id: "tool-2", name: "exec", title: "执行",
            summary: "重放", silent: false
        ), now: 9)
        reducer.apply(.messageDelta("跑完了"), now: 10)
        reducer.apply(.messageComplete(nil), now: 11)
        reducer.apply(.sessionInfo(running: false), now: 12)

        XCTAssertEqual(reducer.currentTurn?.segments.count, 4)
        let rows = SegmentProjection.rows(for: reducer)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(activityRuns(rows).count, 1)
        XCTAssertEqual(activityRuns(rows).first?.count, 3)
        XCTAssertEqual(messages(rows).map(\.text), ["跑完了"])
    }

    /// 场景四：interim 全文替换封口（不拼接半句），
    /// complete 只终结段不结束 turn，running=false
    /// 才落定整 turn。
    func testInterimSealsAndCompleteDoesNotEndTurn() {
        var reducer = SegmentReducer()
        reducer.apply(.messageStart(turnID: "t1"), now: 0)
        reducer.apply(.messageDelta("我先看"), now: 1)
        reducer.apply(.messageInterim("我先看一下配置"), now: 2)

        var turn = reducer.currentTurn
        XCTAssertEqual(turn?.segments.count, 1)
        XCTAssertEqual(turn?.segments[0].text, "我先看一下配置")
        XCTAssertEqual(turn?.segments[0].status, .sealed)
        XCTAssertTrue(turn?.segments[0].explicitInterim == true)
        XCTAssertTrue(reducer.isRunning)

        reducer.apply(.toolStart(
            id: "tool-1", name: "read", title: "读配置",
            summary: nil, silent: false
        ), now: 3)
        reducer.apply(.toolComplete(
            id: "tool-1", failed: false, summary: nil
        ), now: 4)
        reducer.apply(.messageDelta("配置没问题"), now: 5)
        reducer.apply(.messageComplete("配置没问题"), now: 6)

        turn = reducer.currentTurn
        // complete 后 turn 仍在跑、未落定。
        XCTAssertTrue(reducer.isRunning)
        XCTAssertEqual(turn?.isSettled, false)
        XCTAssertEqual(turn?.segments.last?.endsTurn, true)

        reducer.apply(.sessionInfo(running: false), now: 7)
        XCTAssertFalse(reducer.isRunning)
        XCTAssertEqual(reducer.currentTurn?.isSettled, true)

        let rows = SegmentProjection.rows(for: reducer)
        XCTAssertEqual(
            messages(rows).map(\.interim), [true, false]
        )
    }

    /// 历史重写入口：与直播同一投影，末段 endsTurn
    /// 不降级，前段按位置推断 interim。
    func testHistoryRowsProjectLikeLive() {
        let reducer = SegmentReducer(history: [
            SegmentHistoryRow(
                id: "h1", kind: .text, text: "先查", at: 1
            ),
            SegmentHistoryRow(
                id: "h2", kind: .tool, toolID: "tool-1",
                toolName: "search", at: 2
            ),
            SegmentHistoryRow(
                id: "h3", kind: .text, text: "结论", at: 3
            ),
        ], turnID: "history-1")

        XCTAssertEqual(reducer.currentTurn?.isSettled, true)
        XCTAssertFalse(reducer.isRunning)
        let rows = SegmentProjection.rows(for: reducer)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(
            messages(rows).map(\.interim), [true, false]
        )
        XCTAssertEqual(
            rows.map(\.sourceOrder), [0, 1, 2]
        )
    }

    /// 路1实测：start 前无 admission 的
    /// session.info running=false 不误落定空 turn；
    /// delta offset 重放去重；complete 重放不重复轮。
    func testRoute1PreStartIdleAndReplayDedupe() {
        var reducer = SegmentReducer()
        // start 前的 session.info running=false 不误落定
        reducer.apply(.sessionInfo(running: false), now: 0)
        reducer.apply(.messageStart(turnID: "t1"), now: 0)
        XCTAssertEqual(reducer.currentTurn?.isSettled, false)
        reducer.applyDelta("命令", offset: 0, now: 1)
        reducer.applyDelta("命令", offset: 0, now: 2)
        // offset=1 的增量「令行」＝全文[1...]，与已显
        // 「命令」重叠 1 字，剪后拼「行」→「命令行」
        reducer.applyDelta("令行", offset: 1, now: 3)
        XCTAssertEqual(
            reducer.currentTurn?.segments.last?.text, "命令行")
        reducer.apply(.messageComplete("命令行"), now: 4)
        reducer.apply(.sessionInfo(running: true), now: 4)
        reducer.apply(.sessionInfo(running: false), now: 5)
        XCTAssertEqual(reducer.currentTurn?.isSettled, true)
        let turnCount = reducer.turns.count
        reducer.apply(.messageComplete("命令行"), now: 6)
        XCTAssertEqual(reducer.turns.count, turnCount)
    }

}
