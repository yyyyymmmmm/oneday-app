import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import XCTest
@testable import OneDayApp

/// 台账 149（贴底四触发源验收清单）：数据到达/
/// 行布局变化/页脚变化/整体布局变化四源，逐源成
/// 对钉住——读者在底时保持贴底、离底时不拽回。
/// 判定面是句柄回读的离底距离（report 链）与偏移
/// 本体；机制映射见 Core BottomFollowTrigger
@MainActor
final class ChatNativeFollowSourceTests: XCTestCase {
    private var window: UIWindow!
    private var controller: ChatRootViewController!
    private var handle: ChatNativeListHandle!

    override func tearDown() {
        window?.isHidden = true
        window = nil
        controller = nil
        handle = nil
        super.tearDown()
    }

    private func assemble(in scene: UIWindowScene? = nil) {
        let activeScene = scene ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let win = activeScene.map(UIWindow.init(windowScene:)) ?? UIWindow(
            frame: CGRect(x: 0, y: 0, width: 402, height: 874)
        )
        let root = UIViewController()
        win.rootViewController = root
        win.makeKeyAndVisible()
        let listHandle = ChatNativeListHandle()
        let list = ChatRootViewController()
        list.handle = listHandle
        list.callbacks = ChatNativeListCallbacks(
            onScrollGeometry: {},
            onTopVisibleEntry: { _ in },
            onBlankTap: {}
        )
        listHandle.controller = list
        root.addChild(list)
        list.view.frame = root.view.bounds
        root.view.addSubview(list.view)
        list.didMove(toParent: root)
        root.view.layoutIfNeeded()
        window = win
        controller = list
        handle = listHandle
    }

    private func apply(
        _ rows: [ChatNativeRow], composerHeight: CGFloat = 54
    ) {
        controller?.apply(
            rows: rows,
            layout: ChatNativeLayout(
                horizontalPadding: OneDayMetrics.pageGutter,
                topPadding: OneDayMetrics.spacingM,
                bottomPadding: 8,
                rowSpacing: OneDayMetrics.spacingL,
                arrowTrailing: OneDayMetrics.spacingM,
                arrowGapAboveComposer: 8,
                arrowSize: OneDayMetrics.minTapTarget
            ),
            topInset: 122,
            bottomMargin: 0,
            composerView: AnyView(
                Rectangle()
                    .fill(Color.gray)
                    .frame(height: composerHeight)
            ),
            arrowView: AnyView(Color.clear)
        )
        window?.layoutIfNeeded()
    }

    private func drain(_ seconds: TimeInterval) {
        let exp = expectation(description: "drain \(seconds)")
        DispatchQueue.main.asyncAfter(
            deadline: .now() + seconds
        ) { exp.fulfill() }
        wait(for: [exp], timeout: seconds + 10)
        window?.layoutIfNeeded()
    }

    private func row(
        _ index: Int, height: CGFloat = 60
    ) -> ChatNativeRow {
        ChatNativeRow(
            key: "r\(index)", entryID: nil,
            revision: ChatNativeRowRevision(
                parts: [.text("row \(index) h\(Int(height))")]
            ),
            height: height,
            makeView: {
                AnyView(
                    Text("row")
                        .frame(
                            maxWidth: .infinity,
                            alignment: .leading
                        )
                )
            }
        )
    }

    private func rows(_ count: Int) -> [ChatNativeRow] {
        (0..<count).map { row($0) }
    }

    private func scrollUpFromBottom(by delta: CGFloat) {
        let cv = controller.collectionView
        cv.setContentOffset(
            CGPoint(x: 0, y: cv.contentOffset.y - delta),
            animated: false
        )
        window?.layoutIfNeeded()
    }

    // MARK: - 源一：数据到达（dataChange）

    func testOwnSendMovesVisibleHistoryAndNewBubbleTogether() throws {
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "系统已开启减弱动态效果")
        assemble(in: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        let history = rows(30)
        apply(history)
        drain(0.5)
        let id = UUID()
        handle.beginOutgoingBubble(id)
        let sent = ChatNativeRow(key: "outgoing", entryID: id, revision: ChatNativeRowRevision(),
            height: 46, makeView: { AnyView(Text("收到").frame(height: 46)) })
        apply(history + [sent])
        let layout = try XCTUnwrap(controller.collectionView.collectionViewLayout as? ChatMessageCollectionLayout)
        let path = try XCTUnwrap(layout.outgoingIndexPath)
        let initial = try XCTUnwrap(layout.initialLayoutAttributesForAppearingItem(at: path))
        XCTAssertEqual(initial.transform, .identity, "气泡入场由 SwiftUI 绘制，列表不能再次缩放")
        XCTAssertEqual(initial.alpha, 1)
        drain(0.7)
        XCTAssertNil(layout.outgoingIndexPath)
        XCTAssertEqual(layout.layoutAttributesForItem(at: path)?.transform, .identity)
        XCTAssertLessThanOrEqual(abs(handle.latestDistance), 1)
    }

    private func waitForFlight(
        timeout: Duration = .seconds(1), file: StaticString = #filePath, line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func testFreshBubbleWaitsForDeliveryConfirmation() async throws {
        let entry = ChatEntry(role: "user", content: "Hello")
        let director = SendFlightDirector()
        defer { director.leaveConversation() }
        director.launch(entry: entry, reduceMotion: false)
        let message = try XCTUnwrap(director.latestMessage)
        XCTAssertNil(director.confirmedMessage)
        await director.finishReceipt(message, reduceMotion: false)
        XCTAssertFalse(message.showedReceipt)
        entry.sendStateRaw = ChatSendState.accepted.rawValue
        director.startReceiptIfConfirmed(reduceMotion: false)
        XCTAssertTrue(director.confirmedMessage === message)
        XCTAssertEqual(director.stage, .flying)
        try await Task.sleep(for: .milliseconds(360))
        XCTAssertEqual(director.stage, .flying)
        XCTAssertFalse(message.showedReceipt)
        try await waitForFlight { message.showedReceipt }
        XCTAssertGreaterThanOrEqual(message.launchElapsedSeconds, 0.679)
        try await waitForFlight { director.stage == .ready }
        XCTAssertEqual(director.flight, 0)
        XCTAssertTrue(message.showedReceipt)
        XCTAssertFalse(message.fading)
        let receiptTime = try XCTUnwrap(message.receiptTime)
        entry.sendStateRaw = ChatSendState.delivered.rawValue
        director.startReceiptIfConfirmed(reduceMotion: false)
        try await waitForFlight(timeout: .seconds(5)) { director.latestMessage == nil }
        XCTAssertEqual(message.receiptTime, receiptTime)
        XCTAssertTrue(message.fading)
        XCTAssertTrue(message.receiptFinished)
        XCTAssertEqual(director.stage, .ready)
        XCTAssertEqual(entry.content, "Hello")
    }

    func testUnconfirmedStatesNeverShowSuccessFromElapsedTime() async throws {
        let states: [ChatSendState] = [.pending, .queued, .uploading, .linking, .sending, .failed]
        let attempts = try states.map { state in
            let entry = ChatEntry(role: "user", content: "等待确认")
            let director = SendFlightDirector()
            director.launch(entry: entry, reduceMotion: false)
            let message = try XCTUnwrap(director.latestMessage)
            entry.sendStateRaw = state.rawValue
            entry.sendFailed = state == .failed
            director.startReceiptIfConfirmed(reduceMotion: false)
            return (state, director, message)
        }
        defer { for (_, director, _) in attempts { director.leaveConversation() } }
        for _ in 0..<2 {
            try await Task.sleep(for: .milliseconds(450))
            for (state, director, message) in attempts {
                XCTAssertNil(director.confirmedMessage, state.rawValue)
                XCTAssertNil(message.receiptTime, state.rawValue)
                XCTAssertFalse(message.showedReceipt, state.rawValue)
            }
        }
    }

    func testLateDeliveryUsesActualConfirmationTime() async throws {
        let entry = ChatEntry(role: "user", content: "稍后确认")
        entry.sendStateRaw = ChatSendState.sending.rawValue
        let director = SendFlightDirector()
        defer { director.leaveConversation() }
        director.launch(entry: entry, reduceMotion: false)
        let message = try XCTUnwrap(director.latestMessage)
        try await Task.sleep(for: .milliseconds(860))
        XCTAssertEqual(director.stage, .ready)
        XCTAssertFalse(message.showedReceipt)
        let acknowledged = ContinuousClock.now
        entry.sendStateRaw = ChatSendState.delivered.rawValue
        director.startReceiptIfConfirmed(reduceMotion: false)
        try await waitForFlight { message.showedReceipt }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(message.receiptTime), acknowledged)
        XCTAssertFalse(message.fading)
    }

    func testFailureOrWithdrawnConfirmationCancelsScheduledSuccess() async throws {
        let attempts = try [ChatSendState.failed, .sending].map { state in
            let entry = ChatEntry(role: "user", content: "撤回确认")
            let director = SendFlightDirector()
            director.launch(entry: entry, reduceMotion: false)
            let message = try XCTUnwrap(director.latestMessage)
            entry.sendStateRaw = ChatSendState.accepted.rawValue
            director.startReceiptIfConfirmed(reduceMotion: false)
            return (state, director, message)
        }
        defer { for (_, director, _) in attempts { director.leaveConversation() } }
        try await Task.sleep(for: .milliseconds(100))
        for (state, director, message) in attempts {
            message.entry.sendStateRaw = state.rawValue
            message.entry.sendFailed = state == .failed
            director.startReceiptIfConfirmed(reduceMotion: false)
        }
        try await Task.sleep(for: .milliseconds(700))
        for (state, director, message) in attempts {
            XCTAssertNil(director.confirmedMessage, state.rawValue)
            XCTAssertEqual(director.stage, .ready, state.rawValue)
            XCTAssertFalse(message.showedReceipt, state.rawValue)
        }
    }

    func testTwoRapidSendsKeepIndependentReceiptsAndOnlyLatestControlsButton() async throws {
        let director = SendFlightDirector()
        defer { director.leaveConversation() }
        let first = ChatEntry(role: "user", content: "第一条")
        let second = ChatEntry(role: "user", content: "第二条")
        first.sendStateRaw = ChatSendState.sending.rawValue
        second.sendStateRaw = ChatSendState.sending.rawValue
        director.launch(entry: first, reduceMotion: false)
        let previous = try XCTUnwrap(director.latestMessage)
        director.launch(entry: second, reduceMotion: false)
        let current = try XCTUnwrap(director.latestMessage)
        XCTAssertTrue(director.messages[first.id] === previous)
        XCTAssertTrue(director.messages[second.id] === current)

        first.sendStateRaw = ChatSendState.accepted.rawValue
        director.startReceiptIfConfirmed(reduceMotion: false)
        try await waitForFlight { previous.showedReceipt }
        XCTAssertTrue(director.latestMessage === current)
        XCTAssertNil(director.confirmedMessage)
        XCTAssertNil(current.receiptTime)
        XCTAssertFalse(current.showedReceipt)

        second.sendStateRaw = ChatSendState.accepted.rawValue
        director.startReceiptIfConfirmed(reduceMotion: false)
        try await waitForFlight { current.showedReceipt }
        XCTAssertTrue(director.confirmedMessage === current)
        XCTAssertTrue(previous.showedReceipt)
        XCTAssertTrue(current.showedReceipt)
        XCTAssertEqual(director.messages.count, 2)
    }

    func testRapidRetryAndConversationChangeRejectOldCallbacks() async throws {
        let entry = ChatEntry(role: "user", content: "原消息")
        let director = SendFlightDirector()
        defer { director.leaveConversation() }
        director.launch(entry: entry, reduceMotion: false)
        let first = try XCTUnwrap(director.latestMessage)
        entry.sendStateRaw = ChatSendState.accepted.rawValue
        director.startReceiptIfConfirmed(reduceMotion: false)
        await Task.yield()
        entry.sendStateRaw = ChatSendState.sending.rawValue
        director.launch(entry: entry, reduceMotion: false)
        let retry = try XCTUnwrap(director.latestMessage)
        XCTAssertFalse(first === retry)
        XCTAssertNotEqual(first.attempt, retry.attempt)
        XCTAssertNil(first.receiptTask)
        XCTAssertNil(first.receiptTime)
        XCTAssertEqual(director.messages.count, 1)
        XCTAssertTrue(director.messages[entry.id] === retry)
        entry.sendStateRaw = ChatSendState.accepted.rawValue
        director.startReceiptIfConfirmed(reduceMotion: false)
        await Task.yield()
        director.leaveConversation()
        XCTAssertNil(director.latestMessage)
        XCTAssertTrue(director.messages.isEmpty)
        XCTAssertNil(retry.receiptTask)
        XCTAssertEqual(director.stage, .ready)
        let next = ChatEntry(role: "user", content: "下一段对话")
        next.sendStateRaw = ChatSendState.pending.rawValue
        director.launch(entry: next, reduceMotion: false)
        let current = try XCTUnwrap(director.latestMessage)
        await director.finishReceipt(first, reduceMotion: false)
        await director.finishReceipt(retry, reduceMotion: false)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertTrue(director.latestMessage === current)
        XCTAssertEqual(director.stage, .ready)
        XCTAssertFalse(first.showedReceipt)
        XCTAssertFalse(retry.showedReceipt)
        XCTAssertFalse(current.showedReceipt)
    }

    func testReducedMotionSkipsFlightButKeepsConfirmedReceipt() async throws {
        let entry = ChatEntry(role: "user", content: "减弱动态")
        entry.sendStateRaw = ChatSendState.pending.rawValue
        let director = SendFlightDirector()
        defer { director.leaveConversation() }
        director.launch(entry: entry, reduceMotion: true)
        let message = try XCTUnwrap(director.latestMessage)
        XCTAssertEqual(director.stage, .ready)
        XCTAssertEqual(director.flight, 0)
        XCTAssertFalse(message.showedReceipt)
        entry.sendStateRaw = ChatSendState.accepted.rawValue
        director.startReceiptIfConfirmed(reduceMotion: true)
        try await waitForFlight(timeout: .milliseconds(500)) { message.showedReceipt }
        XCTAssertEqual(director.stage, .ready)
        XCTAssertEqual(director.flight, 0)
        XCTAssertFalse(message.fading)
    }

    func testReceiptDoesNotResizeBubbleDuringConfirmationFadeOrRemoval() {
        let entry = ChatEntry(role: "user", content: "你好")
        let message = SendFlightMessage(entry: entry)
        message.arrived = true
        func fitted(_ current: SendFlightMessage?, pending: String? = nil) -> CGSize {
            let host = UIHostingController(rootView: SendFlightBubble(
                message: current, presentationLabel: pending
            ) { Color.clear.frame(width: 276, height: 45) })
            return host.sizeThatFits(in: CGSize(width: 320, height: 240))
        }
        let baseline = fitted(nil)
        XCTAssertEqual(baseline, CGSize(width: 276, height: 45))
        XCTAssertEqual(fitted(message), baseline)
        XCTAssertEqual(fitted(message, pending: "等待连接"), baseline)
        entry.sendStateRaw = ChatSendState.accepted.rawValue
        message.showedReceipt = true
        XCTAssertEqual(fitted(message), baseline)
        message.fading = true
        XCTAssertEqual(fitted(message), baseline)
        message.receiptFinished = true
        XCTAssertEqual(fitted(message), baseline)
    }

    func testDataChangeAtBottomStaysPinned() {
        assemble()
        apply(rows(30))
        drain(1.2)
        XCTAssertLessThanOrEqual(
            abs(handle.latestDistance), 0.5,
            "冷开须贴底，实测 \(handle.latestDistance)"
        )
        apply(rows(31))
        drain(0.8)
        XCTAssertLessThanOrEqual(
            abs(handle.latestDistance), 0.5,
            "在底时新数据到达经生产跟随链须保持贴底，实测 \(handle.latestDistance)"
        )
    }

    func testStreamingHandoffKeepsCellSpacingAndMeasuredHeight() throws {
        assemble()
        let turn = StreamingRowIdentity.streamRowKey(userEntryID: "handoff")
        let key = turn + "-first"
        func bubble(settled: Bool) -> ChatNativeRow {
            ChatNativeRow(
                key: key, entryID: settled ? UUID() : nil,
                revision: ChatNativeRowRevision(parts: [.flag(settled)]),
                height: settled ? 188 : 84, heightIsProvisional: !settled,
                gapBefore: ChatNativeRow.bubbleGap(joined: false, belowProcess: true),
                streamBubble: .init(text: "最终答复", style: "body"),
                makeView: { AnyView(Text("最终答复").frame(height: 64)) })
        }
        let before = rows(30) + [ChatNativeRow(
            key: "thinking-handoff", entryID: nil, height: 44,
            makeView: { AnyView(Text("已思考").frame(height: 44)) })]
        apply(before + [bubble(settled: false)])
        drain(0.45)
        XCTAssertEqual(handle.streamedBubbleKeys(for: turn), [key])
        let liveHeight = try XCTUnwrap(controller.testRowHeightsByKey[key])
        XCTAssertEqual(liveHeight, 64, accuracy: 1)
        let offset = controller.collectionView.contentOffset.y
        let liveCell = try XCTUnwrap(controller.collectionView.visibleCells
            .compactMap { $0 as? ChatNativeHostingCell }.first { $0.configuredKey == key })
        apply(before + [bubble(settled: true)])
        XCTAssertEqual(try XCTUnwrap(controller.testRowHeightsByKey[key]), liveHeight, accuracy: 1)
        XCTAssertTrue(handle.streamedBubbleKeys(for: turn).isEmpty)
        drain(0.3)
        XCTAssertTrue(controller.collectionView.visibleCells.contains { $0 === liveCell })
        XCTAssertEqual(liveCell.configuredKey, key)
        XCTAssertEqual(controller.collectionView.contentOffset.y, offset, accuracy: 1)
        XCTAssertNil(ChatNativeRow.bubbleGap(joined: false, belowProcess: false))
        XCTAssertEqual(ChatNativeRow.bubbleGap(joined: false, belowProcess: true), OneDayMetrics.chatGroupGap)
        XCTAssertEqual(ChatNativeRow.bubbleGap(joined: true, belowProcess: false), OneDayMetrics.chatGroupGap)
    }

    func testLiveGroupingResetsAtCorrectionsAndKeepsProcessGap() {
        func text(_ index: Int) -> ChatNativeRow {
            ChatNativeRow(key: "stream-test-\(index)", entryID: nil,
                          streamBubble: .init(text: "正文", style: "body"),
                          makeView: { AnyView(Text("正文")) })
        }
        let process = ChatNativeRow(key: "thinking-test", entryID: nil, makeView: { AnyView(Text("思考")) })
        let rows = [process, text(1), text(2)]
        let together = ChatView.groupedLiveRows(rows[...])
        XCTAssertEqual(together[1].gapBefore, OneDayMetrics.chatGroupGap)
        XCTAssertEqual(together[2].gapBefore, OneDayMetrics.chatGroupGap)
        let afterCorrection = ChatView.groupedLiveRows(rows[2...])
        XCTAssertNil(afterCorrection.first?.gapBefore)
        XCTAssertEqual(afterCorrection.first?.key, together[2].key)
        XCTAssertNotEqual(afterCorrection.first?.revision, together[2].revision)
    }

    func testStreamKeysExcludeFilesHistoryAndOtherTurnsAndChangedTextDoesNotReuseHeight() throws {
        assemble()
        let turn = StreamingRowIdentity.streamRowKey(userEntryID: "turn")
        func reply(_ key: String, text: String, settled: Bool = false) -> ChatNativeRow {
            ChatNativeRow(
                key: key, entryID: settled ? UUID() : nil,
                revision: ChatNativeRowRevision(parts: [.text(text), .flag(settled)]),
                height: settled ? 132 : 48,
                streamBubble: .init(text: text, style: "body"),
                makeView: { AnyView(Text(text).frame(height: settled ? 132 : 48)) })
        }
        let before = [
            reply(turn + "-history", text: "相同", settled: true),
            reply("stream-other-first", text: "相同"),
            reply(turn + "-first", text: "相同"),
            ChatNativeRow(key: turn + "-file", entryID: nil, height: 48,
                          makeView: { AnyView(Text("文件").frame(height: 48)) })
        ]
        let last = turn + "-last"
        apply(before + [reply(last, text: "相同")])
        drain(0.3)
        XCTAssertEqual(handle.streamedBubbleKeys(for: turn), [turn + "-first", last])
        apply(before + [reply(last, text: "服务端补齐", settled: true)])
        XCTAssertEqual(try XCTUnwrap(controller.testRowHeightsByKey[last]), 132, accuracy: 1)
    }

    func testStreamSettlementKeepsMountedSnapshotAndTerminalRunState() {
        let store = ChatLiveTurnStore()
        store.machine.apply(.submitAccepted)
        store.machine.apply(.statusTerminal(.completed))
        store.machine.apply(.transcriptSettled)
        store.lastEventSeq = 37
        store.appendTextDelta("最终答复", now: 1)
        store.publish(now: 1, flush: true)
        let next = store.successorAfterSettlement()
        next.reset()
        XCTAssertEqual(store.publishedText, "最终答复")
        XCTAssertTrue(store.hasPublishedText)
        XCTAssertFalse(next.hasPublishedText)
        XCTAssertEqual(next.lastEventSeq, 37)
        XCTAssertEqual(next.machine, store.machine)
        XCTAssertTrue(next.machine.isSettled)
    }

    func testGrowingLiveReplyFollowsUntilReaderScrollsAwayAndResumesAtLatest() {
        assemble()
        let key = StreamingRowIdentity.streamRowKey(userEntryID: "follow-test")
        func publish(height: CGFloat, settled: Bool = false) {
            let tail = ChatNativeRow(key: key, entryID: settled ? UUID() : nil,
                revision: ChatNativeRowRevision(parts: [.real(Double(height)), .flag(settled)]),
                height: height, makeView: { AnyView(Text("回复").frame(height: height)) })
            apply(rows(30) + [tail])
            drain(0.35)
        }
        publish(height: 70)
        publish(height: 210)
        publish(height: 370)
        XCTAssertLessThanOrEqual(abs(handle.latestDistance), 1)
        let list = controller.collectionView
        controller.scrollViewWillBeginDragging(list)
        scrollUpFromBottom(by: 300)
        controller.scrollViewDidEndDragging(list, willDecelerate: false)
        let readingOffset = list.contentOffset.y
        publish(height: 530)
        XCTAssertEqual(list.contentOffset.y, readingOffset, accuracy: 1)
        controller.scrollToBottom(animated: false)
        publish(height: 720, settled: true)
        XCTAssertLessThanOrEqual(abs(handle.latestDistance), 1)
    }

    func testReadingLiveProcessStopsAnswerFromPushingItOffscreen() throws {
        assemble()
        let reader = ProcessInlineReadingState()
        let steps = (0..<18).map {
            ProcessInlineStep(id: "step-\($0)", kind: .thought, text: "核对第 \($0) 步", detail: nil, at: nil)
        }
        let process = ChatNativeRow(key: "thinking-live-test", entryID: nil,
            revision: ChatNativeRowRevision(parts: [.text("live")]), height: 200, heightIsProvisional: true,
            makeView: { AnyView(ProcessInlineContentView(steps: steps, emptyText: "", followLive: true)
                .environment(\.processInlineReader, reader)) })
        let items = rows(30) + [process]
        apply(items)
        drain(0.85)
        let list = controller.collectionView
        func viewport(_ view: UIView) -> UIScrollView? {
            if view.accessibilityIdentifier == "chat.turnSteps.viewport" { return view as? UIScrollView }
            for subview in view.subviews {
                if let scroll = viewport(subview) { return scroll }
            }
            return nil
        }
        let nested = try XCTUnwrap(viewport(list))
        XCTAssertTrue(reader.follows)
        XCTAssertGreaterThan(nested.contentOffset.y, 50)
        nested.delegate?.scrollViewWillBeginDragging?(nested)
        nested.contentOffset.y = 24
        nested.delegate?.scrollViewDidEndDragging?(nested, willDecelerate: false)
        let position = list.contentOffset.y
        apply(items + [row(31, height: 220)])
        drain(0.45)
        XCTAssertEqual(list.contentOffset.y, position, accuracy: 1)
        XCTAssertGreaterThan(handle.latestDistance, 100)
        controller.scrollToBottom(animated: false)
        drain(0.35)
        XCTAssertLessThanOrEqual(abs(handle.latestDistance), 1)
    }

    func testSingleLineSwipeStopsGrowthAndComposerFollowUntilExplicitReturn() {
        assemble()
        apply(rows(30))
        drain(0.8)
        let list = controller.collectionView
        controller.scrollViewWillBeginDragging(list)
        scrollUpFromBottom(by: 24)
        controller.scrollViewDidEndDragging(list, willDecelerate: false)
        let readingOffset = list.contentOffset.y
        // Near the bottom, but the reader deliberately left it.
        apply(rows(30), composerHeight: 76)
        drain(0.3)
        apply(rows(31), composerHeight: 76)
        drain(0.3)
        XCTAssertEqual(list.contentOffset.y, readingOffset, accuracy: 1)
        controller.scrollToBottom(animated: false)
        drain(0.3)
        XCTAssertLessThanOrEqual(abs(handle.latestDistance), 1)
    }

    func testDataChangeOffBottomDoesNotYank() {
        assemble()
        apply(rows(30))
        drain(1.2)
        let list = controller.collectionView
        controller.scrollViewWillBeginDragging(list)
        scrollUpFromBottom(by: 400)
        controller.scrollViewDidEndDragging(list, willDecelerate: false)
        drain(0.5)
        let before = controller.collectionView.contentOffset.y
        XCTAssertGreaterThan(handle.latestDistance, 100)
        apply(rows(31))
        drain(0.8)
        XCTAssertEqual(
            controller.collectionView.contentOffset.y, before,
            accuracy: 1,
            "离底读史时新数据到达不得拽动位置"
        )
    }

    // MARK: - 源二：行布局变化（itemLayout）

    func testHistoricalProcessPreservesItsHeaderAcrossBothHeightPasses() throws {
        assemble()
        apply(rows(30))
        drain(0.7)
        let list = controller.collectionView
        func headerTop() throws -> CGFloat {
            let path = list.numberOfSections == 1
                ? IndexPath(item: 27, section: 0) : IndexPath(item: 0, section: 27)
            return try XCTUnwrap(list.layoutAttributesForItem(at: path)).frame.minY - list.contentOffset.y
        }
        let top = try headerTop()
        // Reduce Motion changes only the animation. A row above also
        // adjusts, so holding the list offset alone would be insufficient.
        handle.prepareProcessDisclosure(for: "r27", animated: false, expanding: true)
        var expanded = rows(30)
        expanded[26] = row(26, height: 90)
        expanded[27] = row(27, height: 152)
        apply(expanded)
        drain(0.12)
        XCTAssertEqual(try headerTop(), top, accuracy: 1)
        expanded[26] = row(26, height: 102)
        expanded[27] = row(27, height: 212)
        apply(expanded)
        drain(0.2)
        XCTAssertEqual(try headerTop(), top, accuracy: 1)
        XCTAssertGreaterThan(handle.latestDistance, 100)
        handle.prepareProcessDisclosure(for: "r27", animated: false)
        apply(rows(30))
        drain(0.2)
        XCTAssertEqual(try headerTop(), top, accuracy: 1)
    }

    func testExpansionNearComposerRevealsEntireReadingArea() throws {
        assemble()
        apply(rows(30))
        drain(0.7)
        let list = controller.collectionView
        let path = list.numberOfSections == 1
            ? IndexPath(item: 28, section: 0) : IndexPath(item: 0, section: 28)
        let original = try XCTUnwrap(list.layoutAttributesForItem(at: path)).frame.minY - list.contentOffset.y
        handle.prepareProcessDisclosure(for: "r28", animated: false, expanding: true)
        var expanded = rows(30)
        expanded[28] = row(28, height: 260)
        apply(expanded)
        drain(0.18)
        let frame = try XCTUnwrap(list.layoutAttributesForItem(at: path)).frame
        let bottom = list.bounds.height - list.adjustedContentInset.bottom
        XCTAssertLessThan(frame.minY - list.contentOffset.y, original)
        XCTAssertEqual(frame.maxY - list.contentOffset.y, bottom, accuracy: 1)
    }

    func testNewestProcessKeepsTailUntilManualScrollCancelsDisclosure() {
        assemble()
        apply(rows(30))
        drain(0.7)
        let list = controller.collectionView
        handle.prepareProcessDisclosure(for: "r29", animated: false)
        var expanded = rows(30)
        expanded[29] = row(29, height: 176)
        apply(expanded)
        drain(0.15)
        XCTAssertLessThanOrEqual(abs(handle.latestDistance), 1)
        controller.scrollViewWillBeginDragging(list)
        scrollUpFromBottom(by: 140)
        controller.scrollViewDidEndDragging(list, willDecelerate: false)
        let reading = list.contentOffset.y
        expanded[29] = row(29, height: 224)
        apply(expanded)
        drain(0.2)
        XCTAssertEqual(list.contentOffset.y, reading, accuracy: 1)
        XCTAssertGreaterThan(handle.latestDistance, 140)
    }

    func testItemLayoutAtBottomStaysPinned() {
        assemble()
        apply(rows(30))
        drain(1.2)
        var changed = rows(30)
        changed[10] = row(10, height: 160)
        apply(changed)
        drain(0.8)
        XCTAssertLessThanOrEqual(
            abs(handle.latestDistance), 0.5,
            "在底时行高变须保持贴底，实测 \(handle.latestDistance)"
        )
    }

    func testItemLayoutOffBottomKeepsVisiblePosition() throws {
        assemble()
        apply(rows(30))
        drain(1.2)
        scrollUpFromBottom(by: 400)
        drain(0.5)
        let cv = controller.collectionView
        // 视口上方行变高：可见内容位置不得跳（保位）
        let anchor = try XCTUnwrap(cv.indexPathsForVisibleItems.sorted().first)
        XCTAssertNotEqual(anchor, IndexPath(item: 0, section: 0))
        let attrsBefore = try XCTUnwrap(cv.layoutAttributesForItem(at: anchor))
        let shownBefore = attrsBefore.frame.minY - cv.contentOffset.y
        var changed = rows(30)
        changed[0] = row(0, height: 160)
        apply(changed)
        drain(0.8)
        let attrsAfter = try XCTUnwrap(cv.layoutAttributesForItem(at: anchor))
        let shownAfter = attrsAfter.frame.minY - cv.contentOffset.y
        XCTAssertEqual(
            shownAfter, shownBefore, accuracy: 2,
            "离底时上方行高变须保可见位置（偏移随增高补偿）"
        )
    }

    // MARK: - 源三：页脚变化（footerLayout）

    func testFooterLayoutAtBottomStaysPinned() {
        assemble()
        apply(rows(30))
        drain(1.2)
        apply(rows(30), composerHeight: 110)
        drain(1.0)
        XCTAssertLessThanOrEqual(
            abs(handle.latestDistance), 0.5,
            "在底时输入舱变高须保持贴底，实测 \(handle.latestDistance)"
        )
    }

    func testFooterLayoutOffBottomDoesNotYank() {
        assemble()
        apply(rows(30))
        drain(1.2)
        scrollUpFromBottom(by: 400)
        drain(0.5)
        let before = controller.collectionView.contentOffset.y
        apply(rows(30), composerHeight: 110)
        drain(1.0)
        XCTAssertEqual(
            controller.collectionView.contentOffset.y, before,
            accuracy: 1,
            "离底时页脚变化不得拽动位置"
        )
    }

    // MARK: - 源四：整体布局变化（layout）

    func testLayoutAtBottomStaysPinned() {
        assemble()
        apply(rows(30))
        drain(1.2)
        controller.view.frame = CGRect(
            x: 0, y: 0, width: 402, height: 700
        )
        window?.layoutIfNeeded()
        drain(0.8)
        XCTAssertLessThanOrEqual(
            abs(handle.latestDistance), 0.5,
            "在底时视口变高须保持贴底，实测 \(handle.latestDistance)"
        )
    }

    func testLayoutOffBottomDoesNotYank() {
        assemble()
        apply(rows(30))
        drain(1.2)
        scrollUpFromBottom(by: 400)
        drain(0.5)
        let before = controller.collectionView.contentOffset.y
        controller.view.frame = CGRect(
            x: 0, y: 0, width: 402, height: 700
        )
        window?.layoutIfNeeded()
        drain(0.8)
        XCTAssertEqual(
            controller.collectionView.contentOffset.y, before,
            accuracy: 2,
            "离底时视口变化不得拽动位置"
        )
    }
}
