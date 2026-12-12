import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import XCTest
@testable import OneDayApp

@MainActor
final class ChatScrollOwnershipTests: XCTestCase {
    func testFocusIsBoundToRequestThreadAndAccount() {
        let thread = UUID(), account = UUID()
        let older = ChatFocusRequest(threadID: thread, account: account)
        let latest = ChatFocusRequest(threadID: thread, account: account)
        XCTAssertTrue(latest.isCurrent(latest, thread: thread, owner: account))
        XCTAssertFalse(older.isCurrent(latest, thread: thread, owner: account))
        XCTAssertFalse(latest.isCurrent(latest, thread: UUID(), owner: account))
        XCTAssertFalse(latest.isCurrent(latest, thread: thread, owner: UUID()))
        XCTAssertFalse(latest.isCurrent(nil, thread: thread, owner: account))
    }

    private func anchor() -> ChatListAnchor {
        ChatListAnchor(entryID: UUID(), intraEntryOffset: 23, atBottom: false)
    }

    func testQuickSwitchKeepsUnappliedAnchorWithItsOriginalThread() {
        let list = ChatRootViewController()
        let a = UUID(), b = UUID(), original = anchor()
        XCTAssertTrue(list.changeDisplayedThread(to: a, restoreAnchor: { original }) { _, _ in
            XCTFail("首次装配不得保存无归属的位置")
        })
        XCTAssertFalse(list.changeDisplayedThread(to: a, restoreAnchor: {
            XCTFail("普通增量更新不得重新加载位置")
            return .bottom
        }) { _, _ in XCTFail() })
        var saved: [UUID: ChatListAnchor] = [:]
        XCTAssertTrue(list.changeDisplayedThread(to: b, restoreAnchor: { .bottom }) {
            saved[$1] = $0
        })
        XCTAssertEqual(saved, [a: original])
        XCTAssertEqual(list.displayedThreadID, b)
    }

    func testDragDiscardsRestoreBeforeFirstLayout() {
        let list = ChatRootViewController()
        var drags = 0
        list.callbacks = ChatNativeListCallbacks(
            onScrollGeometry: {}, onTopVisibleEntry: { _ in }, onBlankTap: {},
            onDragBegin: { drags += 1 }
        )
        list.changeDisplayedThread(to: UUID(), restoreAnchor: { self.anchor() }) { _, _ in }
        list.scrollViewWillBeginDragging(list.collectionView)
        list.scrollViewDidEndDragging(list.collectionView, willDecelerate: false)
        XCTAssertEqual(drags, 1)
        // 无行可捕获时，不得再把手势前的待恢复位置当作当前阅读位置。
        list.changeDisplayedThread(to: UUID(), restoreAnchor: { .bottom }) { _, _ in
            XCTFail("用户已接管滚动")
        }
    }

    func testReadingPositionSurvivesLandingAndThreadRoundTrip() async throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(
            frame: CGRect(x: 0, y: 0, width: 402, height: 874)
        )
        defer { window.isHidden = true }
        let list = ChatRootViewController()
        let handle = ChatNativeListHandle()
        list.handle = handle
        handle.controller = list
        window.rootViewController = list
        window.makeKeyAndVisible()
        let a = UUID(), b = UUID()
        let ids = (0..<80).map { _ in UUID() }
        let wanted = ChatListAnchor(entryID: ids[35], intraEntryOffset: 13, atBottom: false)
        var saved: [UUID: ChatListAnchor] = [a: wanted]
        func open(_ thread: UUID, ids: [UUID]) {
            list.changeDisplayedThread(to: thread, restoreAnchor: {
                saved[thread] ?? .bottom
            }) { saved[$1] = $0 }
            list.apply(
                rows: ids.map { id in
                    ChatNativeRow(
                        key: id.uuidString, entryID: id, revision: ChatNativeRowRevision(),
                        height: 80, makeView: { AnyView(Text("测试").frame(height: 80)) }
                    )
                },
                layout: ChatNativeLayout(
                    horizontalPadding: OneDayMetrics.pageGutter, topPadding: 16,
                    bottomPadding: 8, rowSpacing: 16, arrowTrailing: 16, arrowSize: 44
                ),
                topInset: 80, bottomMargin: 0,
                composerView: AnyView(Color.clear.frame(height: 50)), arrowView: nil
            )
            window.layoutIfNeeded()
        }
        open(a, ids: ids)
        try await Task.sleep(for: .milliseconds(750))
        let captured = try XCTUnwrap(list.captureAnchor())
        XCTAssertEqual(captured.entryID, wanted.entryID)
        XCTAssertEqual(captured.intraEntryOffset, wanted.intraEntryOffset, accuracy: 1)
        open(b, ids: ids.map { _ in UUID() })
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertEqual(list.captureAnchor(), .bottom)
        open(a, ids: ids)
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertEqual(list.captureAnchor()?.entryID, wanted.entryID)
        XCTAssertEqual(saved[b], .bottom)
    }
}
