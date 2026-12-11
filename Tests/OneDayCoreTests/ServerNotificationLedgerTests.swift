import XCTest
@testable import OneDayCore

/// 服务端通知账本（中枢 notifications）到 App 的
/// 通路钉测：解码/映射、分级、落点、点按路由、
/// 灵动岛阶段与整轮计时兼容。
final class ServerNotificationLedgerTests: XCTestCase {

    private func decodeList(_ json: String) throws
        -> ServerNotificationListResponse {
        try JSONDecoder().decode(
            ServerNotificationListResponse.self,
            from: Data(json.utf8)
        )
    }

    func testLedgerDecodeAndMapping() throws {
        let response = try decodeList("""
        {"notifications":[
          {"id":7,"kind":"feed_failure","title":"动态生成失败",
           "body":"模型没响应","action_kind":"retry_feed",
           "ref_id":42,"created_at":"2026-12-05T19:30:00Z"},
          {"id":8,"kind":"feed_success","title":"新动态已生成",
           "body":"已生成","action_kind":"open_feed",
           "ref_id":9,"created_at":"2026-12-05T19:31:00Z"}
        ],"unread":1}
        """)
        XCTAssertEqual(response.unread, 1)
        let failure = response.notifications[0].overviewNotification
        XCTAssertEqual(failure.id, "hub:7")
        XCTAssertEqual(failure.kind, "feed_failure")
        XCTAssertEqual(failure.refId, "42")
        XCTAssertEqual(failure.actionKind, "retry_feed")
        XCTAssertFalse(failure.read)
        let success = response.notifications[1].overviewNotification
        // 已读只认 receipts 账，账本映射恒未读
        XCTAssertFalse(success.read)
        XCTAssertEqual(success.actionKind, "open_feed")
    }

    func testTierForLedgerKinds() {
        func item(_ kind: String) -> OverviewNotification {
            OverviewNotification(
                id: kind, kind: kind, title: "t", body: "b",
                createdAt: "2026-12-05T00:00:00Z", read: false
            )
        }
        XCTAssertEqual(
            NotificationTier.tier(for: item("feed_failure")),
            .interrupt
        )
        XCTAssertEqual(
            NotificationTier.tier(for: item("approval_pending")),
            .interrupt
        )
        XCTAssertEqual(
            NotificationTier.tier(for: item("feed_success")),
            .inbox
        )
        XCTAssertEqual(
            NotificationTier.tier(for: item("run_failed")),
            .interrupt
        )
        XCTAssertEqual(
            NotificationTier.tier(for: item("briefing")),
            .badgeOnly
        )
    }

    func testDestinations() {
        func item(
            kind: String, refId: String?, action: String?
        ) -> OverviewNotification {
            OverviewNotification(
                id: "x", kind: kind, title: "t", body: "b",
                createdAt: "2026-12-05T00:00:00Z", read: false,
                refId: refId, actionKind: action
            )
        }
        XCTAssertEqual(
            NotificationDestination.resolve(
                item(kind: "feed_success", refId: "9", action: "open_feed")
            ),
            .feedPost(id: "9")
        )
        XCTAssertEqual(
            NotificationDestination.resolve(
                item(kind: "feed_failure", refId: "42", action: "retry_feed")
            ),
            .feedHome
        )
        XCTAssertEqual(
            NotificationDestination.resolve(
                item(kind: "task_completed", refId: "s1", action: "open_session")
            ),
            .session(id: "s1")
        )
        XCTAssertEqual(
            NotificationDestination.resolve(
                item(kind: "approval_pending", refId: "r1", action: nil)
            ),
            .approvalHome
        )
    }

    func testPushRouteResolverLedgerKinds() {
        XCTAssertEqual(
            PushNotificationRouteResolver.resolve(userInfo: [
                "kind": "feed_failure", "ref_id": "42",
                "action_kind": "retry_feed",
            ]),
            .feedHome
        )
        XCTAssertEqual(
            PushNotificationRouteResolver.resolve(userInfo: [
                "kind": "feed_success", "ref_id": "9",
            ]),
            .feedPost(id: "9")
        )
        XCTAssertEqual(
            PushNotificationRouteResolver.resolve(userInfo: [
                "kind": "run_failed", "ref_id": "s1",
            ]),
            .session(sessionID: "s1")
        )
        XCTAssertEqual(
            PushNotificationRouteResolver.resolve(userInfo: [
                "kind": "approval_pending", "ref_id": "r1",
            ]),
            .approval(requestID: "r1")
        )
    }

    func testLiveActivityPhasesAndStartedAtFallback() throws {
        XCTAssertTrue(RunLiveActivityAttributes.Phase.completed.isTerminal)
        XCTAssertTrue(RunLiveActivityAttributes.Phase.failed.isTerminal)
        XCTAssertFalse(RunLiveActivityAttributes.Phase.approval.isTerminal)
        // 旧活动内容态无 startedAt：回落 phaseStartedAt
        let json = """
        {"phase":"generating","phaseStartedAt":0,"statusPhrase":"搜索中"}
        """
        let state = try JSONDecoder().decode(
            RunLiveActivityAttributes.ContentState.self,
            from: Data(json.utf8)
        )
        XCTAssertEqual(state.startedAt, state.phaseStartedAt)
        XCTAssertEqual(state.displayStatus, "搜索中")
    }
}
