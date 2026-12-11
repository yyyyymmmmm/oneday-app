import XCTest
@testable import OneDayCore

/// API 边首轮 + 主线误切改绑钉测（2026-12-12 主线续用）
final class APIFirstTurnTests: XCTestCase {
    func testSSEDeltaAndCompleted() {
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "assistant.delta",
                data: #"{"delta":"pong"}"#),
            .delta("pong"))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "assistant.completed",
                data: #"{"content":"pong","completed":true}"#),
            .completed(content: "pong", replayed: false))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "assistant.completed",
                data: #"{"content":"pong","completed":true,"replayed":true}"#),
            .completed(content: "pong", replayed: true))
    }

    func testSSEErrorAndUnknown() {
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "error",
                data: #"{"status":404,"upstream":"no session"}"#),
            .failed(message: "API 边首轮失败（HTTP 404）：no session"))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "run.started", data: "{}"),
            .ignored)
        XCTAssertEqual(
            APIFirstTurnSSE.parse(event: "done", data: "{}"),
            .done)
    }

    func testRebindSingleCandidate() {
        XCTAssertEqual(
            MainlineRebindDirective.directive(
                currentSessionID: "local-019eafe7",
                candidates: [
                    (id: "oneday-main-387c4ae6", messageCount: 19),
                    (id: "oneday-side-x", messageCount: 5),
                    (id: "local-019eafe7", messageCount: 2),
                ]),
            .rebind(
                sessionID: "oneday-main-387c4ae6",
                messageCount: 19))
    }

    func testRebindAmbiguousAndNone() {
        XCTAssertEqual(
            MainlineRebindDirective.directive(
                currentSessionID: "local-a",
                candidates: [
                    (id: "oneday-main-1", messageCount: 3),
                    (id: "oneday-main-2", messageCount: 4),
                ]),
            .ambiguous(candidateCount: 2))
        XCTAssertEqual(
            MainlineRebindDirective.directive(
                currentSessionID: "local-a",
                candidates: [
                    (id: "oneday-main-1", messageCount: 0),
                ]),
            .noCandidate)
        XCTAssertEqual(
            MainlineRebindDirective.directive(
                currentSessionID: "oneday-main-1",
                candidates: [
                    (id: "oneday-main-2", messageCount: 4),
                ]),
            .notMisrouted)
    }
}

/// 改绑后呈现/回补钉测（2026-12-12 紧急排查）：
/// 构造先生场景——本地条目数 ≥ 服务端条数、线程
/// 绑定落后账本、混排大行号水位、新回复跨轮不
/// 被收敛误删
extension APIFirstTurnTests {
    func testBackfillOwedRegardlessLocalCount() {
        // 服务端 21 条、本地含工具/待发 ≥21 条：
        // 旧条数门永不回补，新判定有历史即欠
        XCTAssertTrue(MainlineRebindPresentation
            .historyBackfillOwed(serverMessageCount: 21))
        XCTAssertFalse(MainlineRebindPresentation
            .historyBackfillOwed(serverMessageCount: 0))
    }

    func testBindingAlignmentOwed() {
        XCTAssertTrue(MainlineRebindPresentation
            .bindingAlignmentOwed(
                ledgerSessionID: "oneday-main-387c4ae6",
                threadSessionID: "local-019eafe7"))
        XCTAssertTrue(MainlineRebindPresentation
            .bindingAlignmentOwed(
                ledgerSessionID: "oneday-main-387c4ae6",
                threadSessionID: nil))
        XCTAssertFalse(MainlineRebindPresentation
            .bindingAlignmentOwed(
                ledgerSessionID: "oneday-main-387c4ae6",
                threadSessionID: "oneday-main-387c4ae6"))
        XCTAssertFalse(MainlineRebindPresentation
            .bindingAlignmentOwed(
                ledgerSessionID: nil,
                threadSessionID: "local-019eafe7"))
    }

    func testHistoryVerificationOwedSelfHeal() {
        // 354 已改绑存量：无验证标记 → 欠一轮；
        // 验证过同一会话 → 不再欠；换会话 → 再欠
        XCTAssertTrue(MainlineRebindPresentation
            .historyVerificationOwed(
                verifiedSessionID: nil,
                currentSessionID: "oneday-main-387c4ae6"))
        XCTAssertFalse(MainlineRebindPresentation
            .historyVerificationOwed(
                verifiedSessionID: "oneday-main-387c4ae6",
                currentSessionID: "oneday-main-387c4ae6"))
        XCTAssertTrue(MainlineRebindPresentation
            .historyVerificationOwed(
                verifiedSessionID: "oneday-main-old",
                currentSessionID: "oneday-main-387c4ae6"))
    }

    func testTailWatermarkMixedRows() {
        // 混排：local-* 时代大行号 900、原主线旧
        // 行 <900、新回复在服务端尾部。回补未齐
        // 时不带水位（拉最新页含新回复）；拉齐后
        // 恢复增量水位；待修复恒不带
        XCTAssertNil(MainlineRebindPresentation
            .tailAfterRowID(
                pinnedRowIDs: [120, 900],
                hasPendingRepair: false,
                historyUnsynced: true))
        XCTAssertEqual(MainlineRebindPresentation
            .tailAfterRowID(
                pinnedRowIDs: [120, 900],
                hasPendingRepair: false,
                historyUnsynced: false), 900)
        XCTAssertNil(MainlineRebindPresentation
            .tailAfterRowID(
                pinnedRowIDs: [900],
                hasPendingRepair: true,
                historyUnsynced: false))
        XCTAssertNil(MainlineRebindPresentation
            .tailAfterRowID(
                pinnedRowIDs: [],
                hasPendingRepair: false,
                historyUnsynced: false))
    }

    func testMixedTurnReplyNotConvergedAway() {
        // 混排落定：local-* 时代未钉桩段与新主线
        // 回复同文/前缀关系，但隔着 user 轮界——
        // 收敛不得跨轮删新回复或旧段
        let facts = [
            ConvergeEntryFact(
                role: "assistant", content: "你好呀。",
                isPinned: false, isAnchored: false,
                hasToolCard: false),
            ConvergeEntryFact(
                role: "user", content: "你好呀",
                isPinned: true, isAnchored: false,
                hasToolCard: false),
            ConvergeEntryFact(
                role: "assistant", content: "你好呀。",
                isPinned: false, isAnchored: false,
                hasToolCard: false),
        ]
        XCTAssertTrue(
            CumulativeEntryConverger
                .indicesToDelete(facts).isEmpty)
    }
}
