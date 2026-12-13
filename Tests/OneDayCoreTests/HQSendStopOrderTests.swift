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
        // 382 留痕：用户气泡去重后 steer 分类漂移不挡
        // 认领，prompt 与 steer 同文按序各认领一条、
        // 计数守恒三对三；旧期望（prompt 不认领＋新插
        // 一条＝四气泡）正是双份病形态，过期作废。
        XCTAssertEqual(actions, [
            .claimByOrderedText(localID: answer, serverIndex: 0),
            .claimByOrderedText(localID: prompt, serverIndex: 1),
            .claimByOrderedText(localID: steer, serverIndex: 2)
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

    /// 主线双份根因（2026-12-13）：状态落定段是
    /// 服务端全文前缀（半截/分段），逐字认领失配
    /// 不许新插——段认领绑原段，只出现一次
    func testSegmentPrefixClaimsOriginalNotInsert() {
        let user = UUID(), segment = UUID()
        let now = Date()
        let actions = HistoryMergePlanner.plan(
            local: [
                .init(id: user, role: "user", content: "问",
                      serverRowID: 10, submissionID: "s-1"),
                .init(id: segment, role: "assistant",
                      content: "答复前半",
                      serverRowID: nil, submissionID: nil,
                      createdAt: now, isUnverified: true),
            ],
            server: [
                .init(role: "user", content: "问",
                      serverRowID: 10, submissionID: nil),
                .init(role: "assistant", content: "答复前半与后半全文",
                      serverRowID: 11, submissionID: nil,
                      date: now),
            ])
        XCTAssertEqual(actions, [
            .upsert(localID: user, serverIndex: 0),
            .claimBySegment(localID: segment, serverIndex: 1),
        ])
    }

    /// 单对待核验段与服务端行正文不等（围栏/格式
    /// 差）时时间窗认领，不新插双份
    func testSingleUnverifiedSegmentClaimsByWindow() {
        let segment = UUID()
        let now = Date()
        let actions = HistoryMergePlanner.plan(
            local: [.init(
                id: segment, role: "assistant",
                content: "答复\n```oneday-card\n{}",
                serverRowID: nil, submissionID: nil,
                createdAt: now, isUnverified: true)],
            server: [.init(
                role: "assistant", content: "答复",
                serverRowID: 11, submissionID: nil, date: now)])
        XCTAssertEqual(actions, [
            .claimBySegment(localID: segment, serverIndex: 0),
        ])
    }

    /// 存量双份：同轮已钉行＋未钉同文残留，删未
    /// 钉份；不同轮真连发同文不碰
    func testStockDuplicateDeletedButRepeatTurnKept() {
        let u1 = UUID(), pinned = UUID(), residue = UUID()
        let u2 = UUID(), repeatReply = UUID()
        let now = Date()
        let actions = HistoryMergePlanner.plan(
            local: [
                .init(id: u1, role: "user", content: "问一",
                      serverRowID: 10, submissionID: nil),
                .init(id: pinned, role: "assistant", content: "好的",
                      serverRowID: 11, submissionID: nil,
                      createdAt: now),
                .init(id: residue, role: "assistant", content: "好的",
                      serverRowID: nil, submissionID: nil,
                      createdAt: now, isUnverified: true),
                .init(id: u2, role: "user", content: "问二",
                      serverRowID: 12, submissionID: nil),
                .init(id: repeatReply, role: "assistant",
                      content: "好的",
                      serverRowID: nil, submissionID: nil,
                      createdAt: now, isUnverified: true),
            ],
            server: [
                .init(role: "assistant", content: "好的",
                      serverRowID: 11, submissionID: nil, date: now),
            ])
        XCTAssertTrue(actions.contains(.deleteDuplicate(localID: residue)))
        XCTAssertFalse(actions.contains(.deleteDuplicate(localID: repeatReply)))
    }

    /// 用户气泡双份（2026-12-13 截图）：忙时补充
    /// 本地分类与服务端 steer 行漂移，顺序文本认
    /// 领原气泡不新插；存量无身份副本删之；带
    /// submission_id 的真连发同文不碰
    func testUserBubbleSteerDriftClaimedAndStockCopyDeleted() {
        let optimistic = UUID()
        let claim = HistoryMergePlanner.plan(
            local: [.init(id: optimistic, role: "user",
                          content: "哈哈户", serverRowID: nil,
                          submissionID: "sub-1", isSteer: false)],
            server: [.init(role: "user", content: "哈哈户",
                           serverRowID: 42, submissionID: nil,
                           isSteer: true)])
        XCTAssertEqual(claim, [
            .claimByOrderedText(localID: optimistic, serverIndex: 0),
        ])

        let pinned = UUID(), copy = UUID(), resend = UUID()
        let now = Date()
        let converge = HistoryMergePlanner.plan(
            local: [
                .init(id: pinned, role: "user", content: "哈哈户",
                      serverRowID: 42, submissionID: "sub-1",
                      createdAt: now),
                .init(id: copy, role: "user", content: "哈哈户",
                      serverRowID: nil, submissionID: nil,
                      createdAt: now),
                .init(id: resend, role: "user", content: "哈哈户",
                      serverRowID: nil, submissionID: "sub-2",
                      createdAt: now),
            ],
            server: [.init(role: "user", content: "哈哈户",
                           serverRowID: 42, submissionID: nil,
                           date: now)])
        XCTAssertTrue(converge.contains(.deleteDuplicate(localID: copy)))
        XCTAssertFalse(converge.contains(.deleteDuplicate(localID: resend)))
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


    func testStopFailureClassifyReinterruptOnceRestore() {
        XCTAssertEqual(StopOrderMachine.classifyInterrupt(code: "4064", transportUnknown: false), .profileGone)
        XCTAssertEqual(StopOrderMachine.classifyInterrupt(code: "5032", transportUnknown: false), .pendingRetry)
        XCTAssertEqual(StopOrderMachine.classifyInterrupt(code: "4001", transportUnknown: false), .runtimeGone)
        XCTAssertEqual(StopOrderMachine.classifyInterrupt(code: "4007", transportUnknown: false), .runtimeGone)
        XCTAssertEqual(StopOrderMachine.classifyInterrupt(code: nil, transportUnknown: true), .pendingRetry)
        XCTAssertEqual(StopOrderMachine.classifyInterrupt(code: "4999", transportUnknown: false), .failedNotice)
        var m = StopOrderMachine(); m.beginStop(anchorRowID: 10)
        XCTAssertTrue(m.queueParked)
        m.applyInterruptFailure(.pendingRetry)
        XCTAssertTrue(m.stopPending)
        XCTAssertTrue(m.claimReinterrupt())
        XCTAssertFalse(m.claimReinterrupt())
        m.restoreWholeReplyAfterFailedStop()
        XCTAssertFalse(m.interrupted); XCTAssertFalse(m.terminalPending)
    }

    func testStopSubmitHoldTimeoutSentPastStopAndAnchorDrop() {
        var m = StopOrderMachine(); m.beginStop(anchorRowID: 10)
        XCTAssertEqual(m.lateFrame(isComplete: true, completeInterrupted: true,
            shownText: "a", incomingText: "ab", incomingUserRowID: 9), .drop)
        XCTAssertTrue(m.beginSubmitHold())
        XCTAssertTrue(m.releaseSubmitHold(timedOut: true))
        XCTAssertTrue(m.sentPastStop); XCTAssertFalse(m.interrupted); XCTAssertFalse(m.queueParked)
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
