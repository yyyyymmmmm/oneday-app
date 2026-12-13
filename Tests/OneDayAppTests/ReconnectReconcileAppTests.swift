import XCTest
import SwiftData
import OneDayCore
@testable import OneDayApp

/// 七件之4-5 App 层钉测：receipt 拒绝透传（第二证
/// 据不吞）、manualOnly 手动入口开放且新消息换新
/// submission_id、补充未确认标记不被泵解除逻辑清。
@MainActor
final class ReconnectReconcileAppTests: XCTestCase {

    func testReceiptOutcomePassesAttachRefusalThrough() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { method, _ in
            XCTAssertEqual(method, "session.resume")
            return .refused(CanonicalRPCRefusal(
                code: "not_found", message: "session gone"))
        }
        let outcome = await gateway.receiptOutcome(
            storedSessionID: "stored", admissionID: "a1", timeout: 5)
        guard case .refused(let refusal) = outcome else {
            return XCTFail("attach 拒绝须透传为 refused，不得塌成 unknown")
        }
        XCTAssertEqual(refusal.code, "not_found")
        // 双证摘残账判定与此拒绝码同口径
        XCTAssertEqual(
            ReceiptEvidencePolicy.verdict(
                receiptStatus: nil, refusalCode: refusal.code,
                snapshotVerdict: .absentIdle),
            .retireResidual)
    }

    func testReceiptOutcomeUnknownWhenAttachUnknown() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { _, _ in .unknown }
        let outcome = await gateway.receiptOutcome(
            storedSessionID: "stored", admissionID: "a1", timeout: 5)
        guard case .unknown = outcome else {
            return XCTFail("传输未知须保持 unknown，不许冒充拒绝摘账")
        }
    }

    func testManualOnlyEntryHasManualExit() {
        // 旧口径 manualOnly 整挡手动入口；新口径开放
        // 新消息出口，自动链仍由政策钉死
        let store = TurnStateStore(persisted: false)
        let entryID = UUID()
        store.pinManualOnly(entryID: entryID)
        let record = store.record(for: entryID)
        XCTAssertEqual(
            ManualResendPolicy.verdict(
                state: .pending,
                manualOnly: record?.manualOnly == true,
                hasLedgerEntry: false, pumpInFlight: false,
                preparing: false),
            .asNewMessage)
        XCTAssertEqual(
            TurnRetryPolicy.decision(
                state: .pending, record: record, now: Date()),
            .manualOnly)
    }

    func testManualOnlyResendMintsNewSubmissionID() throws {
        let schema = Schema([ChatThread.self, ChatEntry.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        let context = container.mainContext
        let thread = ChatThread()
        context.insert(thread)
        let original = ChatEntry(role: "user", content: "补充", thread: thread)
        context.insert(original)
        original.clientMessageID = "uncertain-submission"
        original.markSendState(.pending, in: context, save: false)
        let fresh = ChatEntry(role: "user", content: original.content, thread: thread)
        context.insert(fresh)
        fresh.markSendState(.queued, in: context, save: false)
        // 新消息出口同点：原条目退出发件箱、新条目新
        // submission_id，不复用不确定投递的旧键
        ChatView.stageRunRetry(original: original, attempt: fresh, in: context)
        XCTAssertEqual(original.sendState, .delivered)
        XCTAssertEqual(original.clientMessageID, "uncertain-submission")
        let newKey = try XCTUnwrap(fresh.clientMessageID)
        XCTAssertFalse(newKey.isEmpty)
        XCTAssertNotEqual(newKey, "uncertain-submission")
    }

    func testSteerUnknownMarkerSurvivesManualOnlyClearGate() {
        // 补1：泵的存量解除逻辑不许清补充未确认标记
        let store = TurnStateStore(persisted: false)
        let supplement = UUID()
        store.holdUnconfirmedSteer(entryID: supplement)
        XCTAssertTrue(store.record(for: supplement)?.manualOnly == true)
        XCTAssertFalse(QueueMarkerPolicy.mayClearManualOnly(
            steerUnknown: true, unverifiedPreviousDelivery: false))
        // 标记在场时车道跳过补充、新消息先走
        let next = UUID()
        XCTAssertEqual(
            SubmissionLane.decision(entries: [
                .init(entryID: supplement, manualOnly: true,
                      awaitingSubmission: true),
                .init(entryID: next, awaitingSubmission: true),
            ]),
            .submit(next))
    }
}
