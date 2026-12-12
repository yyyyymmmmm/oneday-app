import OneDayCore
import XCTest

/// 思考折叠单元呈现判定（0.5.1，§32）：展开口径与
/// 标题文案（流式计时/落盘秒数/无数据不编数）。
final class ReasoningPresentationTests: XCTestCase {

    // HQ 状态机钉测（2026-12-12 照 hermes-hq-app）
    func testFormatElapsed() {
        XCTAssertEqual(ReasoningPresentation.formatElapsed(0), "0s")
        XCTAssertEqual(ReasoningPresentation.formatElapsed(7), "7s")
        XCTAssertEqual(ReasoningPresentation.formatElapsed(59), "59s")
        XCTAssertEqual(ReasoningPresentation.formatElapsed(245), "4:05")
        XCTAssertEqual(ReasoningPresentation.formatElapsed(3723), "1:02:03")
    }

    func testWaitingWordsAndTimer() {
        typealias R = ReasoningPresentation
        XCTAssertEqual(
            R.waitingWords(agentName: "Hermes", toolPhrase: nil,
                           hasSteps: false, elapsed: 3),
            "Hermes 正在思考…")
        XCTAssertEqual(
            R.waitingWords(agentName: "Hermes", toolPhrase: "运行命令",
                           hasSteps: true, elapsed: 3),
            "Hermes 正在运行命令…")
        // 60s 无 running 步换 still；有步仍在工作、无步仍在思考
        XCTAssertEqual(
            R.waitingWords(agentName: "Hermes", toolPhrase: nil,
                           hasSteps: false, elapsed: 61),
            "Hermes 仍在思考…")
        XCTAssertEqual(
            R.waitingWords(agentName: "Hermes", toolPhrase: nil,
                           hasSteps: true, elapsed: 61),
            "Hermes 仍在工作…")
        // running 步永不换 still
        XCTAssertEqual(
            R.waitingWords(agentName: "Hermes", toolPhrase: "搜索网页",
                           hasSteps: true, elapsed: 300),
            "Hermes 正在搜索网页…")
        XCTAssertNil(R.waitingTimer(elapsed: 9.9))
        XCTAssertEqual(R.waitingTimer(elapsed: 10), "· 0:10")
        XCTAssertEqual(R.waitingTimer(elapsed: 65), "· 1:05")
    }

    func testThoughtTitle() {
        typealias R = ReasoningPresentation
        XCTAssertEqual(R.thoughtTitle(live: true, seconds: nil), "思考中")
        XCTAssertEqual(R.thoughtTitle(live: false, seconds: nil), "已思考")
        XCTAssertEqual(R.thoughtTitle(live: false, seconds: 0.4), "略作思考")
        XCTAssertEqual(R.thoughtTitle(live: false, seconds: 7.9), "思考了 7s")
        XCTAssertEqual(R.thoughtTitle(live: false, seconds: 245), "思考了 4:05")
    }

    func testOneLine() {
        typealias R = ReasoningPresentation
        XCTAssertEqual(
            R.oneLine(seconds: 245, stepCount: 14).title,
            "工作了 4:05 · 14 步")
        XCTAssertEqual(
            R.oneLine(seconds: 0.4, stepCount: 3).title,
            "略作工作 · 3 步")
        XCTAssertEqual(
            R.oneLine(seconds: 42, stepCount: 1).title, "工作了 42s")
        XCTAssertEqual(
            R.oneLine(seconds: 7, stepCount: 0).title, "思考了 7s")
        XCTAssertEqual(
            R.oneLine(seconds: nil, stepCount: 0).title, "已思考")
        let past = R.oneLine(
            seconds: nil, stepCount: 5, pastSummary: "执行命令、读取文件")
        XCTAssertEqual(past.title, "执行命令、读取文件")
        XCTAssertEqual(past.meta, "5 步")
        XCTAssertEqual(
            R.oneLine(seconds: 42, stepCount: 5, failedCount: 2).meta,
            "2 失败")
    }

    func testStepTruncation() {
        typealias R = ReasoningPresentation
        XCTAssertEqual(R.visibleStepCount(total: 12, showAll: false), 12)
        XCTAssertEqual(R.visibleStepCount(total: 13, showAll: false), 10)
        XCTAssertEqual(R.visibleStepCount(total: 13, showAll: true), 13)
        XCTAssertNil(R.showAllTitle(total: 12, showAll: false))
        XCTAssertEqual(
            R.showAllTitle(total: 14, showAll: false), "显示全部 14 步")
        XCTAssertEqual(R.showAllTitle(total: 14, showAll: true), "收起")
    }

    // 0.20.0 硬规格（用户 23:36）：相位默认展开态——
    // 只有纯思考期默认展开；正文起流即默认收起；落盘
    // ／历史载入（finished）恒默认收起（截图里旧会话
    // 满屏思考原文即此条钉死的形态，不许回归）
    func testPhaseDefaultExpandedOnlyWhilePureThinking() {
        // 2026-12-12 先生令：全相位默认折叠行，点击展开
        XCTAssertFalse(
            ReasoningPresentation.defaultExpanded(phase: .streaming)
        )
        XCTAssertFalse(
            ReasoningPresentation.defaultExpanded(phase: .contentStarted)
        )
        XCTAssertFalse(
            ReasoningPresentation.defaultExpanded(phase: .finished)
        )
    }

    // 思考正文区限高：钉 240pt，且不许超过主流视高
    // 三分之一的保守界（730/3≈243）
    func testReasoningBodyHeightCap() {
        XCTAssertEqual(ReasoningPresentation.maxBodyHeight, 240)
        XCTAssertLessThanOrEqual(
            ReasoningPresentation.maxBodyHeight, 730.0 / 3.0
        )
    }

}
