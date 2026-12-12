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
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "run.completed", data: "{}"),
            .done)
    }

    /// 363 忙碌卡死钉：终局帧必须当场收流，不等
    /// HTTP EOF——上一轮 completed 已到而流不关时，
    /// 单泵占死、后续消息永不投递
    func testTerminalFramesEndStream() {
        XCTAssertTrue(APIFirstTurnEvent
            .completed(content: "x", replayed: false)
            .endsStream)
        XCTAssertTrue(APIFirstTurnEvent
            .runFailed(message: "x").endsStream)
        XCTAssertTrue(APIFirstTurnEvent
            .failed(message: "x").endsStream)
        XCTAssertTrue(APIFirstTurnEvent.done.endsStream)
        XCTAssertFalse(APIFirstTurnEvent
            .accepted(reasoning: false).endsStream)
        XCTAssertFalse(APIFirstTurnEvent
            .delta("x").endsStream)
        XCTAssertFalse(APIFirstTurnEvent
            .commentary("x").endsStream)
        XCTAssertFalse(APIFirstTurnEvent
            .toolProgress(name: "x").endsStream)
        XCTAssertFalse(APIFirstTurnEvent.ignored.endsStream)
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

    /// 先生亲审②：同文不同附件不判双份；同文同附
    /// 件判；提交 ID 不同（已证两次提交）不判
    func testDuplicateCleanupRespectsAttachmentsAndSubmission() {
        func entry(
            _ id: String, failed: Bool, delivered: Bool,
            at: Double, sub: String? = nil, fp: String = ""
        ) -> DuplicateSendCleanup.Entry {
            .init(id: id, content: "看图", isFailed: failed,
                  isDelivered: delivered, createdAt: at,
                  submissionID: sub, attachmentFingerprint: fp)
        }
        // 同文、附件不同：失败份保留
        XCTAssertEqual(
            DuplicateSendCleanup.failedIDsToRemove(entries: [
                entry("f", failed: true, delivered: false,
                      at: 1, fp: "img:10:1:2"),
                entry("d", failed: false, delivered: true,
                      at: 2, fp: "img:99:3:4"),
            ]), [])
        // 同文同附件：判双份
        XCTAssertEqual(
            DuplicateSendCleanup.failedIDsToRemove(entries: [
                entry("f", failed: true, delivered: false,
                      at: 1, fp: "img:10:1:2"),
                entry("d", failed: false, delivered: true,
                      at: 2, fp: "img:10:1:2"),
            ]), ["f"])
        // 提交 ID 不同：不判
        XCTAssertEqual(
            DuplicateSendCleanup.failedIDsToRemove(entries: [
                entry("f", failed: true, delivered: false,
                      at: 1, sub: "sub-1"),
                entry("d", failed: false, delivered: true,
                      at: 2, sub: "sub-2"),
            ]), [])
        // 同提交 ID：判
        XCTAssertEqual(
            DuplicateSendCleanup.failedIDsToRemove(entries: [
                entry("f", failed: true, delivered: false,
                      at: 1, sub: "sub-1"),
                entry("d", failed: false, delivered: true,
                      at: 2, sub: "sub-1"),
            ]), ["f"])
    }

    /// 先生亲审③：切 B 聊天清理只动 B 条目，
    /// A 的工单/泵标记原样保留
    func testHousekeepingScopeKeepsOtherThreadJobs() {
        let a1 = UUID(), a2 = UUID(), bLive = UUID(), bDone = UUID()
        let threadB: Set<UUID> = [bLive, bDone]
        XCTAssertTrue(OutboxHousekeepingScope.keepsJob(
            entryID: a1, threadEntryIDs: threadB,
            liveEntryIDs: [bLive]))
        XCTAssertTrue(OutboxHousekeepingScope.keepsJob(
            entryID: bLive, threadEntryIDs: threadB,
            liveEntryIDs: [bLive]))
        XCTAssertFalse(OutboxHousekeepingScope.keepsJob(
            entryID: bDone, threadEntryIDs: threadB,
            liveEntryIDs: [bLive]))
        XCTAssertEqual(
            OutboxHousekeepingScope.stalePumpMarks(
                threadEntryIDs: threadB,
                pumpLiveIDs: [bLive]),
            [bDone])
        XCTAssertFalse(
            OutboxHousekeepingScope.stalePumpMarks(
                threadEntryIDs: threadB,
                pumpLiveIDs: [bLive]).contains(a2))
    }
}
