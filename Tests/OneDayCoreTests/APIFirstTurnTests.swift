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
        // 受理证据帧（2026-12-12 362 复查）：run/
        // message 已起、reasoning 已到即受理，不
        // 再 ignored 丢弃等首字
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "run.started", data: "{}"),
            .accepted(reasoning: false))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "message.started", data: "{}"),
            .accepted(reasoning: false))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "assistant.reasoning", data: "{}"),
            .accepted(reasoning: true))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "reasoning.delta", data: "{}"),
            .accepted(reasoning: true))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "tool.started", data: "{}"),
            .accepted(reasoning: false))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "unknown.frame", data: "{}"),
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

/// 双份发送治本钉测（2026-12-12）：首轮未知态恒
/// 同键对账/停泊，永不判业务拒绝；存量双份删失败份
extension APIFirstTurnTests {
    func testReconcileUnknownNeverTerminal() {
        XCTAssertEqual(
            APIFirstTurnReconcile.disposition(
                hasFinalContent: false,
                explicitRunFailure: false,
                preClaimRefusal: false, unknownAttempts: 0),
            .retrySameKey)
        XCTAssertEqual(
            APIFirstTurnReconcile.disposition(
                hasFinalContent: false,
                explicitRunFailure: false,
                preClaimRefusal: false,
                unknownAttempts:
                    APIFirstTurnReconcile.maxUnknownRetries),
            .parkUnknown)
        XCTAssertEqual(
            APIFirstTurnReconcile.disposition(
                hasFinalContent: true,
                explicitRunFailure: false,
                preClaimRefusal: false, unknownAttempts: 99),
            .settled)
        XCTAssertEqual(
            APIFirstTurnReconcile.disposition(
                hasFinalContent: false,
                explicitRunFailure: true,
                preClaimRefusal: false, unknownAttempts: 0),
            .terminalFailure)
    }

    func testRunFailedDistinctFromError() {
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "run.failed",
                data: #"{"error":"boom"}"#),
            .runFailed(message: "boom"))
    }

    /// API 首轮思考原文与工具步入事件（旧口径只置
    /// 计时/短语，原文与工具卡全丢）
    func testSSEReasoningAndToolEvents() {
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "reasoning.delta",
                data: #"{"text":"先想"}"#),
            .reasoningDelta("先想"))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "reasoning.available",
                data: #"{"text":"整段思考"}"#),
            .reasoningAvailable("整段思考"))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "tool.started",
                data: #"{"tool_name":"terminal","tool_call_id":"c1","preview":"ls"}"#),
            .toolStarted(id: "c1", name: "terminal", preview: "ls"))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "tool.completed",
                data: #"{"tool_name":"terminal","tool_call_id":"c1","summary":"done"}"#),
            .toolCompleted(
                id: "c1", name: "terminal",
                preview: "done", failed: false))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "tool.failed",
                data: #"{"tool_name":"terminal","tool_call_id":"c1"}"#),
            .toolCompleted(
                id: "c1", name: "terminal",
                preview: "", failed: true))
    }

    func testDuplicateCleanupRemovesFailedTwinOnly() {
        let entries: [DuplicateSendCleanup.Entry] = [
            .init(id: "f", content: "你好", isFailed: true,
                  isDelivered: false, createdAt: 1),
            .init(id: "d", content: "你好", isFailed: false,
                  isDelivered: true, createdAt: 2),
            .init(id: "x", content: "真失败", isFailed: true,
                  isDelivered: false, createdAt: 3),
        ]
        XCTAssertEqual(
            DuplicateSendCleanup.failedIDsToRemove(
                entries: entries), ["f"])
    }
}
