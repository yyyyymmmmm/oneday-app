import XCTest

@testable import OneDayCore

/// 先生亲审四条钉测（2026-12-12）：可信状态单
/// 源、计时分账、延迟分布、思考展示分类。
final class TurnRunStateTests: XCTestCase {

    func testReconcilingAndUnknownAreNotThinking() {
        for phase in [RunTurnPhase.reconciling, .unknown] {
            let state = TurnRunState.derive(
                phase: phase,
                activity: .thinking(title: "残留"),
                hasApproval: false
            )
            XCTAssertEqual(
                state, .disconnectedPendingConfirm)
            XCTAssertNotEqual(state?.label, "思考中")
        }
    }

    func testThinkingOnlyWhenThinkingPartRuns() {
        XCTAssertEqual(
            TurnRunState.derive(
                phase: .generating(stopping: false),
                activity: .thinking(title: "想"),
                hasApproval: false
            ),
            .thinking
        )
        XCTAssertEqual(
            TurnRunState.derive(
                phase: .generating(stopping: false),
                activity: .tool(partID: "t1"),
                hasApproval: false
            ),
            .toolRunning
        )
        XCTAssertEqual(
            TurnRunState.derive(
                phase: .generating(stopping: false),
                activity: .replying,
                hasApproval: false
            ),
            .running
        )
        XCTAssertEqual(
            TurnRunState.derive(
                phase: .generating(stopping: false),
                activity: .phase,
                hasApproval: false
            ),
            .running
        )
    }

    func testApprovalAndStoppingAndTerminal() {
        XCTAssertEqual(
            TurnRunState.derive(
                phase: .generating(stopping: false),
                activity: .tool(partID: "t1"),
                hasApproval: true
            ),
            .waitingApproval
        )
        // 已发停止只报正在停止，已停止须终态确认
        XCTAssertEqual(
            TurnRunState.derive(
                phase: .generating(stopping: true),
                activity: .thinking(title: "想"),
                hasApproval: false
            ),
            .stopping
        )
        XCTAssertEqual(
            TurnRunState.derive(
                phase: .cancelled,
                activity: .none,
                hasApproval: false
            ),
            .terminal(.stopped)
        )
        XCTAssertEqual(
            TurnRunState.derive(
                phase: .submitting,
                activity: .none,
                hasApproval: false,
                queued: true
            ),
            .queued
        )
    }

    func testTimingLedgersAreSeparate() {
        let timing = TurnTiming(
            queuedAt: 0,
            acceptedAt: 2,
            firstVisibleAt: 5,
            finishedAt: 32,
            thinkingSeconds: 4
        )
        XCTAssertEqual(timing.queueSeconds, 2)
        XCTAssertEqual(timing.modelRunningSeconds, 30)
        XCTAssertEqual(timing.turnSeconds, 32)
        XCTAssertEqual(timing.thinkingSeconds, 4)
        XCTAssertEqual(timing.acceptLatency, 2)
        XCTAssertEqual(timing.firstVisibleLatency, 5)
        XCTAssertEqual(timing.finishLatency, 32)
    }

    func testLatencyDistributionPercentiles() {
        let dist = LatencyDistribution(
            samples: (1...100).map(Double.init)
        )
        XCTAssertEqual(dist?.count, 100)
        XCTAssertEqual(dist?.p50, 50)
        XCTAssertEqual(dist?.p90, 90)
        XCTAssertEqual(dist?.p99, 99)
        XCTAssertEqual(dist?.max, 100)
        XCTAssertNil(LatencyDistribution(samples: []))
    }

    func testThoughtDisplayPolicy() {
        XCTAssertEqual(
            ThoughtDisplayPolicy.decide(
                isLive: true, hasSummary: false,
                hasRawThought: true
            ),
            .livePlaceholder
        )
        XCTAssertEqual(
            ThoughtDisplayPolicy.decide(
                isLive: false, hasSummary: true,
                hasRawThought: true
            ),
            .summary
        )
        XCTAssertEqual(
            ThoughtDisplayPolicy.decide(
                isLive: false, hasSummary: false,
                hasRawThought: true
            ),
            .rawBehindToggle
        )
        XCTAssertEqual(
            ThoughtDisplayPolicy.decide(
                isLive: false, hasSummary: false,
                hasRawThought: false
            ),
            .none
        )
    }

    func testThinkingSecondsSumsOnlyThinkingParts() {
        var parts = OrderedTurnParts()
        parts.appendThinking("想一", now: 0)
        parts.openTextSegment(
            index: 0, now: 4, initialText: "答")
        // 正文生成 20 秒不进思考时长
        XCTAssertEqual(
            parts.thinkingSeconds(now: 24), 4)
        var noThought = OrderedTurnParts()
        noThought.openTextSegment(
            index: 0, now: 0, initialText: "答")
        XCTAssertNil(noThought.thinkingSeconds(now: 30))
    }
}
