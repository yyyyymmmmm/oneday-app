import XCTest
@testable import OneDayCore

/// 七件之4-5＋补1-3 钉测：重连快照对账摘账、attach
/// 终局停止、receipt 第二证据、manualOnly 新消息出
/// 口、标记不误清新消息、离线排队恢复按序、停止
/// 收口跳过无受理 ID、停止呈现三态。
final class ReconnectReconcileTests: XCTestCase {

    private func pending(
        _ admission: String, submission: String? = nil,
        status: AdmissionStatus = .started, steering: Bool = false
    ) -> CanonicalPendingAdmission {
        CanonicalPendingAdmission(
            admissionID: admission, submissionID: submission,
            status: status, text: nil, controls: [],
            sequence: nil, generation: nil, steering: steering)
    }

    // MARK: 4 快照对账摘账分类

    func testSnapshotStillPendingKeepsLedger() {
        XCTAssertEqual(
            SnapshotLedgerPolicy.verdict(
                admissionID: "a1", submissionID: "s1",
                pending: [pending("a1", submission: "s1")], running: true),
            .stillPending(.started))
    }

    func testSnapshotAbsentIdleIsTerminalCandidate() {
        XCTAssertEqual(
            SnapshotLedgerPolicy.verdict(
                admissionID: "a1", submissionID: "s1",
                pending: [], running: false),
            .absentIdle)
        XCTAssertEqual(
            SnapshotLedgerPolicy.verdict(
                admissionID: "a1", submissionID: "s1",
                pending: [pending("other")], running: true),
            .absentRunning)
    }

    func testSnapshotRebindsByOriginalSubmissionID() {
        XCTAssertEqual(
            SnapshotLedgerPolicy.verdict(
                admissionID: nil, submissionID: "s1",
                pending: [pending("a9", submission: "s1", status: .queued)],
                running: false),
            .rebindable(admissionID: "a9", status: .queued))
    }

    func testSnapshotIdentityMismatchIsNotEvidence() {
        // 同 admission 挂别人 submission_id：不认作本轮在跑
        XCTAssertEqual(
            SnapshotLedgerPolicy.verdict(
                admissionID: "a1", submissionID: "s1",
                pending: [pending("a1", submission: "someone-else")],
                running: false),
            .absentIdle)
        // submission 命中不唯一/是 steer：不重绑
        XCTAssertEqual(
            SnapshotLedgerPolicy.verdict(
                admissionID: nil, submissionID: "s1",
                pending: [pending("a1", submission: "s1"),
                          pending("a2", submission: "s1")],
                running: true),
            .noAdmissionRecord)
        XCTAssertEqual(
            SnapshotLedgerPolicy.verdict(
                admissionID: nil, submissionID: "s1",
                pending: [pending("a1", submission: "s1", steering: true)],
                running: true),
            .noAdmissionRecord)
    }

    // MARK: 4 receipt 第二证据

    func testReceiptProvesTerminalWithoutFrame() {
        XCTAssertEqual(
            ReceiptEvidencePolicy.verdict(
                receiptStatus: .terminal, refusalCode: nil,
                snapshotVerdict: .absentIdle),
            .terminal)
        XCTAssertEqual(
            ReceiptEvidencePolicy.verdict(
                receiptStatus: .cancelled, refusalCode: nil,
                snapshotVerdict: nil),
            .terminal)
        XCTAssertEqual(
            ReceiptEvidencePolicy.verdict(
                receiptStatus: .started, refusalCode: nil,
                snapshotVerdict: .absentRunning),
            .acceptedActive(.started))
    }

    func testRetireResidualNeedsDoubleEvidence() {
        // 拒绝＋快照空闲双证才摘残账
        XCTAssertEqual(
            ReceiptEvidencePolicy.verdict(
                receiptStatus: nil, refusalCode: "not_found",
                snapshotVerdict: .absentIdle),
            .retireResidual)
        // 单证不摘：无快照/快照在跑/未知回执一律保持
        XCTAssertEqual(
            ReceiptEvidencePolicy.verdict(
                receiptStatus: nil, refusalCode: "not_found",
                snapshotVerdict: nil),
            .unknownKeep)
        XCTAssertEqual(
            ReceiptEvidencePolicy.verdict(
                receiptStatus: nil, refusalCode: "not_found",
                snapshotVerdict: .absentRunning),
            .unknownKeep)
        XCTAssertEqual(
            ReceiptEvidencePolicy.verdict(
                receiptStatus: .unknown, refusalCode: nil,
                snapshotVerdict: .absentIdle),
            .unknownKeep)
        XCTAssertEqual(
            ReceiptEvidencePolicy.verdict(
                receiptStatus: nil, refusalCode: nil,
                snapshotVerdict: .absentIdle),
            .unknownKeep)
    }

    // MARK: 4 attach 终局停止

    func testAttachStopsWaitingOnTerminalEvidence() {
        XCTAssertEqual(
            AttachWaitPolicy.verdict(
                terminalFrameSeen: true, snapshotVerdict: .stillPending(.started)),
            .stopWaitTerminal)
        XCTAssertEqual(
            AttachWaitPolicy.verdict(
                terminalFrameSeen: false, snapshotVerdict: .absentIdle),
            .stopWaitUseReceipt)
        XCTAssertEqual(
            AttachWaitPolicy.verdict(
                terminalFrameSeen: false, snapshotVerdict: .absentRunning),
            .stopWaitUseReceipt)
        XCTAssertEqual(
            AttachWaitPolicy.verdict(
                terminalFrameSeen: false, snapshotVerdict: .stillPending(.queued)),
            .waitForFrames)
        XCTAssertEqual(
            AttachWaitPolicy.verdict(
                terminalFrameSeen: false, snapshotVerdict: nil),
            .waitForFrames)
    }

    // MARK: 5 manualOnly 新消息出口

    func testManualOnlyResendsOnlyAsNewMessage() {
        for state: ChatSendState in [.pending, .failed, .queued] {
            XCTAssertEqual(
                ManualResendPolicy.verdict(
                    state: state, manualOnly: true,
                    hasLedgerEntry: false, pumpInFlight: false,
                    preparing: false),
                .asNewMessage, "\(state)")
        }
        // 无账本 sending 孤儿（投递不确定）：用户裁决走新消息
        XCTAssertEqual(
            ManualResendPolicy.verdict(
                state: .sending, manualOnly: true,
                hasLedgerEntry: false, pumpInFlight: false,
                preparing: false),
            .asNewMessage)
        // 账本在飞：对账链管辖，手动也不许重复投递
        XCTAssertEqual(
            ManualResendPolicy.verdict(
                state: .accepted, manualOnly: true,
                hasLedgerEntry: true, pumpInFlight: false,
                preparing: false),
            .blocked)
        XCTAssertEqual(
            ManualResendPolicy.verdict(
                state: .pending, manualOnly: true,
                hasLedgerEntry: false, pumpInFlight: true,
                preparing: false),
            .blocked)
        // 普通失败维持原条目重发
        XCTAssertEqual(
            ManualResendPolicy.verdict(
                state: .failed, manualOnly: false,
                hasLedgerEntry: false, pumpInFlight: false,
                preparing: false),
            .sameEntry)
        XCTAssertEqual(
            ManualResendPolicy.verdict(
                state: .delivered, manualOnly: true,
                hasLedgerEntry: false, pumpInFlight: false,
                preparing: false),
            .blocked)
    }

    func testManualOnlyNeverAutoResubmits() {
        // 自动链：manualOnly 政策恒钉死，车道恒跳过
        let record = TurnRetryState(manualOnly: true)
        XCTAssertEqual(
            TurnRetryPolicy.decision(state: .pending, record: record, now: Date()),
            .manualOnly)
        let pinned = UUID(), next = UUID()
        XCTAssertEqual(
            SubmissionLane.decision(entries: [
                .init(entryID: pinned, manualOnly: true, awaitingSubmission: true),
                .init(entryID: next, awaitingSubmission: true),
            ]),
            .submit(next))
    }

    // MARK: 补1 标记不误清新消息＋离线排队按序

    func testMarkerCleanupNeverClearsNewMessage() {
        let oldSupplement = UUID(), newMessage = UUID(), other = UUID()
        let clearable = QueueMarkerPolicy.clearable(
            removing: [oldSupplement, newMessage, other],
            protected: [newMessage])
        XCTAssertEqual(clearable, [oldSupplement, other])
        XCTAssertFalse(clearable.contains(newMessage))
        // 补充未确认标记不许被存量解除逻辑清掉
        XCTAssertFalse(QueueMarkerPolicy.mayClearManualOnly(
            steerUnknown: true, unverifiedPreviousDelivery: false))
        XCTAssertFalse(QueueMarkerPolicy.mayClearManualOnly(
            steerUnknown: false, unverifiedPreviousDelivery: true))
        XCTAssertTrue(QueueMarkerPolicy.mayClearManualOnly(
            steerUnknown: false, unverifiedPreviousDelivery: false))
    }

    func testOfflineQueueDrainsInOrderAfterReconnect() {
        // 离线入队三条（pending 待发）＋一条钉死补充在队首：
        // 恢复后车道逐条按序提交，钉死补充跳过不堵新消息
        let supplement = UUID()
        let queued = [UUID(), UUID(), UUID()]
        var entries: [SubmissionLane.Entry] = [
            .init(entryID: supplement, manualOnly: true, awaitingSubmission: true)
        ] + queued.map { .init(entryID: $0, awaitingSubmission: true) }
        var submitted: [UUID] = []
        for _ in 0..<10 {
            guard case .submit(let id) = SubmissionLane.decision(entries: entries)
            else { break }
            submitted.append(id)
            // 受理后该条进账本、不再占提交车道
            entries = entries.map { entry in
                var copy = entry
                if copy.entryID == id {
                    copy.hasLedgerEntry = true
                    copy.awaitingSubmission = false
                }
                return copy
            }
        }
        XCTAssertEqual(submitted, queued)
        XCTAssertEqual(SubmissionLane.decision(entries: entries), .idle)
    }

    func testOfflineFailureBlocksLaterUntilRetryDue() {
        // 离线恢复后首条失败退避中：后条保序等待，不越队
        let first = UUID(), second = UUID()
        XCTAssertEqual(
            SubmissionLane.decision(entries: [
                .init(entryID: first, unacceptedFailure: true,
                      failureRetryDue: false),
                .init(entryID: second, awaitingSubmission: true),
            ]),
            .blocked(failedEntryID: first))
        XCTAssertEqual(
            SubmissionLane.decision(entries: [
                .init(entryID: first, unacceptedFailure: true,
                      failureRetryDue: true),
                .init(entryID: second, awaitingSubmission: true),
            ]),
            .submit(first))
    }

    // MARK: 补2 无受理 ID 跳过停止收口

    func testStopRecoverySkipsNoAdmissionRecord() {
        XCTAssertEqual(
            StopRecoveryPolicy.verdict(
                admissionID: nil, submissionID: "s1", snapshot: nil),
            .skipNoAdmission)
        XCTAssertEqual(
            StopRecoveryPolicy.verdict(
                admissionID: nil, submissionID: "s1",
                snapshot: (pending: [], running: false)),
            .skipNoAdmission)
        XCTAssertEqual(
            StopRecoveryPolicy.verdict(
                admissionID: "", submissionID: nil,
                snapshot: (pending: [pending("a1")], running: true)),
            .skipNoAdmission)
        // 按原 submission_id 唯一重绑成功才有停止对象
        XCTAssertEqual(
            StopRecoveryPolicy.verdict(
                admissionID: nil, submissionID: "s1",
                snapshot: (pending: [pending("a9", submission: "s1")],
                           running: true)),
            .sendStop)
    }

    // MARK: 补3 停止口径更严

    func testStopOnlyForConfirmedRunningTurn() {
        XCTAssertEqual(
            StopRecoveryPolicy.verdict(
                admissionID: "a1", submissionID: "s1",
                snapshot: (pending: [pending("a1", submission: "s1")],
                           running: true)),
            .sendStop)
        XCTAssertEqual(
            StopRecoveryPolicy.verdict(
                admissionID: "a1", submissionID: "s1",
                snapshot: (pending: [pending("a1", submission: "s1",
                                             status: .queued)],
                           running: false)),
            .sendStop)
        // 拿不到快照：未确认，不发停止
        XCTAssertEqual(
            StopRecoveryPolicy.verdict(
                admissionID: "a1", submissionID: "s1", snapshot: nil),
            .unconfirmedWaitReconnect)
        // 本轮不在 pending、别轮在跑：不许冒充确认
        XCTAssertEqual(
            StopRecoveryPolicy.verdict(
                admissionID: "a1", submissionID: "s1",
                snapshot: (pending: [pending("other")], running: true)),
            .unconfirmedWaitReconnect)
        // 快照空闲无此轮：已终局候选，不再发停止
        XCTAssertEqual(
            StopRecoveryPolicy.verdict(
                admissionID: "a1", submissionID: "s1",
                snapshot: (pending: [], running: false)),
            .alreadyAbsentIdle)
    }

    func testStopPresentationSeparatesUnconfirmedFromRunning() {
        XCTAssertEqual(
            StopRecoveryPolicy.presentation(verdict: .sendStop),
            .stillRunning)
        XCTAssertEqual(
            StopRecoveryPolicy.presentation(verdict: .unconfirmedWaitReconnect),
            .unconfirmed)
        XCTAssertEqual(
            StopRecoveryPolicy.presentation(verdict: .skipNoAdmission),
            .unconfirmed)
        XCTAssertEqual(
            StopRecoveryPolicy.presentation(verdict: .alreadyAbsentIdle),
            .endedCandidate)
    }
}
