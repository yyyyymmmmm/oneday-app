import XCTest
@testable import OneDayCore

/// HQ 发送/停止事件序钉测（1.0.36/371）：单入口、
/// 回执绑原气泡、历史按 ID 合并（跨秒同文一气泡）、
/// 停止序、闪屏节流。模拟服务端一条得一气泡。
final class HQSendStopOrderTests: XCTestCase {
    func testConsumerOnlyDrivesAdmitted() {
        XCTAssertFalse(SingleEntryDelivery.consumerMayDrive(
            runID: nil, queueHeld: false))
        XCTAssertFalse(SingleEntryDelivery.consumerMayDrive(
            runID: "", queueHeld: false))
        XCTAssertFalse(SingleEntryDelivery.consumerMayDrive(
            runID: "adm-1", queueHeld: true))
        XCTAssertTrue(SingleEntryDelivery.consumerMayDrive(
            runID: "adm-1", queueHeld: false))
        XCTAssertFalse(SingleEntryDelivery
            .ledgerAdditionKicksConsumer(runID: nil))
        XCTAssertTrue(SingleEntryDelivery
            .ledgerAdditionKicksConsumer(runID: "adm-1"))
    }

    func testReceiptBindingPinsOriginalOnly() {
        XCTAssertEqual(
            ReceiptRowBinding.decision(
                existingRowID: nil, incomingRowID: 42),
            .pin(42))
        XCTAssertEqual(
            ReceiptRowBinding.decision(
                existingRowID: 42, incomingRowID: "42"),
            .alreadyBound)
        XCTAssertEqual(
            ReceiptRowBinding.decision(
                existingRowID: 42, incomingRowID: 43),
            .conflict(existing: 42, incoming: 43))
        XCTAssertEqual(
            ReceiptRowBinding.decision(
                existingRowID: nil, incomingRowID: nil as Int?),
            .noRowID)
    }

    /// 跨秒同文：本地上屏 22:18:00.6、服务端落行
    /// 22:18:01.4（指纹秒取整必失配），服务端一条
    /// 只认领原气泡、不新插——得一气泡
    func testCrossSecondSameTextOneBubble() {
        let localID = UUID()
        let actions = HistoryMergePlanner.plan(
            local: [.init(
                id: localID, role: "user", content: "？",
                serverRowID: nil, submissionID: "sub-1")],
            server: [.init(
                role: "user", content: "？",
                serverRowID: 589, submissionID: nil)])
        XCTAssertEqual(actions, [
            .claimByOrderedText(localID: localID, serverIndex: 0),
        ])
    }

    func testSubmissionClaimBeatsTextAndRowUpserts() {
        let a = UUID(), b = UUID()
        let actions = HistoryMergePlanner.plan(
            local: [
                .init(id: a, role: "user", content: "你好",
                      serverRowID: 10, submissionID: "s-a"),
                .init(id: b, role: "user", content: "你好",
                      serverRowID: nil, submissionID: "s-b"),
            ],
            server: [
                .init(role: "user", content: "你好",
                      serverRowID: 10, submissionID: nil),
                .init(role: "user", content: "你好",
                      serverRowID: 11, submissionID: "s-b"),
                .init(role: "assistant", content: "在",
                      serverRowID: 12, submissionID: nil),
            ])
        XCTAssertEqual(actions, [
            .upsert(localID: a, serverIndex: 0),
            .claimBySubmission(localID: b, serverIndex: 1),
            .insert(serverIndex: 2),
        ])
    }

    func testTailClaimsSteerSeparatelyWhenAnswerWasAlreadyStreaming() {
        let prompt = UUID(), steer = UUID(), answer = UUID()
        let actions = HistoryMergePlanner.plan(local: [
            .init(id: prompt, role: "user", content: "继续", serverRowID: nil, submissionID: nil),
            .init(id: steer, role: "user", content: "继续", serverRowID: nil, submissionID: nil, isSteer: true),
            .init(id: answer, role: "assistant", content: "答复", serverRowID: nil, submissionID: nil)
        ], server: [
            .init(role: "assistant", content: "答复", serverRowID: 42, submissionID: nil),
            .init(role: "user", content: "继续", serverRowID: 43, submissionID: nil, isSteer: true),
            .init(role: "user", content: "继续", serverRowID: 44, submissionID: nil, isSteer: true)
        ])
        XCTAssertEqual(actions, [
            .claimByOrderedText(localID: answer, serverIndex: 0),
            .claimByOrderedText(localID: steer, serverIndex: 1),
            .insert(serverIndex: 2)
        ])
    }

    func testRepeatedSameTextKeepsCount() {
        let a = UUID()
        // 本地一条、服务端同文两条（真连发）：认领
        // 一条、新插一条，不吞不双
        let actions = HistoryMergePlanner.plan(
            local: [.init(id: a, role: "user", content: "好",
                          serverRowID: nil, submissionID: nil)],
            server: [
                .init(role: "user", content: "好",
                      serverRowID: 20, submissionID: nil),
                .init(role: "user", content: "好",
                      serverRowID: 21, submissionID: nil),
            ])
        XCTAssertEqual(actions, [
            .claimByOrderedText(localID: a, serverIndex: 0),
            .insert(serverIndex: 1),
        ])
    }

    func testStopOrderEpochReceiptTerminalLateFrame() {
        var machine = StopOrderMachine()
        let sendEpoch = machine.stopEpoch
        machine.beginStop()
        XCTAssertTrue(machine.isVoided(sendEpoch: sendEpoch))
        XCTAssertTrue(machine.interrupted)
        XCTAssertTrue(machine.terminalPending)
        // interrupt 回执不落定
        machine.interruptReceipt(ok: true)
        XCTAssertTrue(machine.interrupted)
        XCTAssertTrue(machine.terminalPending)
        // 迟到 delta 丢弃；complete interrupted 只许延长
        XCTAssertEqual(machine.lateFrame(
            isComplete: false, completeInterrupted: false,
            shownText: "abc", incomingText: "abcd"), .drop)
        XCTAssertEqual(machine.lateFrame(
            isComplete: true, completeInterrupted: true,
            shownText: "abc", incomingText: "abcdef"),
            .extendOnly)
        XCTAssertEqual(machine.lateFrame(
            isComplete: true, completeInterrupted: true,
            shownText: "abc", incomingText: "xyz"), .drop)
        // 终局帧确认清待确认，标留到下一轮放行
        machine.terminalFrameReached()
        XCTAssertFalse(machine.terminalPending)
        XCTAssertTrue(machine.interrupted)
        machine.releaseForNextSend()
        XCTAssertFalse(machine.interrupted)
    }

    func testStopPendingWholeReplySettles() {
        var machine = StopOrderMachine()
        machine.beginStop()
        machine.interruptReceipt(ok: false)
        XCTAssertTrue(machine.stopPending)
        XCTAssertEqual(machine.lateFrame(
            isComplete: true, completeInterrupted: false,
            shownText: "a", incomingText: "完整回复"),
            .settleWholeReply)
    }

    func testPresentationFlipGate() {
        XCTAssertTrue(PresentationFlipGate.shouldPublish(
            newValue: "排队中", lastPublished: nil,
            secondsSinceLastPublish: 0))
        XCTAssertFalse(PresentationFlipGate.shouldPublish(
            newValue: "排队中", lastPublished: "排队中",
            secondsSinceLastPublish: 10))
        XCTAssertFalse(PresentationFlipGate.shouldPublish(
            newValue: "发送中", lastPublished: "排队中",
            secondsSinceLastPublish: 0.05))
        XCTAssertTrue(PresentationFlipGate.shouldPublish(
            newValue: "发送中", lastPublished: "排队中",
            secondsSinceLastPublish: 0.3))
    }

    func testAuthorityAdmissionCarriesUserRowID() {
        let admitted = CanonicalAdmission.parse(["admission_id": "a", "status": "started", "user_row_id": 589])
        XCTAssertEqual(admitted?.userRowID, "589")
    }

    func testQueuedLabelNotSending() {
        XCTAssertEqual(
            SendingLabelPolicy.presentationLabel(
                state: .queued, elapsed: 5,
                hasGenerationSignal: false),
            "排队中")
    }
}
