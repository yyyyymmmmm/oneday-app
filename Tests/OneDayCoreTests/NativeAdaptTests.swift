import XCTest
@testable import OneDayCore

/// 本体适配钉测：分端口路由、capabilities 分流字段、
/// 原生动态/点子 DTO 映射、密码会话过期判定。
final class NativeAdaptTests: XCTestCase {
    func testSplitPortRouting() {
        let config = ServerConfig(rawInput: "http://192.168.31.173:19119")!
        XCTAssertEqual(
            config.endpoint("/v1/models").port, 18642
        )
        XCTAssertEqual(
            config.endpoint("/api/feed/units").port, 19119
        )
        XCTAssertEqual(
            config.endpoint("/auth/password-login").port, 19119
        )
        XCTAssertEqual(
            config.gatewayEndpoint("/api/sessions").port, 18642
        )
        let gatewaySide = ServerConfig(
            rawInput: "http://192.168.31.173:18642"
        )!
        XCTAssertEqual(
            gatewaySide.canonicalAddress, config.canonicalAddress
        )
        let prod = ServerConfig(rawInput: "https://hermes.example.com")!
        XCTAssertEqual(
            prod.endpoint("/v1/models").absoluteString,
            "https://hermes.example.com/v1/models"
        )
    }

    func testCapabilitiesPasswordSessionField() throws {
        let json = """
        {"object":"hermes.api_server.capabilities",
         "auth":{"type":"bearer","required":true,
                 "api_key":false,"password_session":true},
         "features":{},"endpoints":{}}
        """
        let caps = try JSONDecoder().decode(
            CapabilitiesResponse.self, from: Data(json.utf8)
        )
        XCTAssertEqual(caps.authPasswordSession, true)
        XCTAssertEqual(caps.authAPIKey, false)
        let legacy = """
        {"auth":{"type":"bearer","required":true},
         "features":{},"endpoints":{}}
        """
        let old = try JSONDecoder().decode(
            CapabilitiesResponse.self, from: Data(legacy.utf8)
        )
        XCTAssertNil(old.authPasswordSession)
    }

    func testNativeFeedUnitMapping() throws {
        let json = """
        {"units":[{"id":7,"kind":"post","category":"科技",
          "title":"标题","body_md":"正文","why":"理由",
          "sources":[{"title":"源","url":"https://example.com"}],
          "images":[{"url":"https://example.com/cover.jpg","sourceUrl":"https://example.com"}],
          "loved":true,"seen":false,
          "created_at":"2026-12-05T10:00:00Z"}]}
        """
        let response = try JSONDecoder().decode(
            NativeFeedUnitsResponse.self, from: Data(json.utf8)
        )
        let post = response.units[0].bridgePost
        XCTAssertEqual(post.id, NativeFeedIdeasID.feed(7))
        XCTAssertEqual(post.title, "标题")
        XCTAssertTrue(post.isLiked)
        XCTAssertFalse(post.isRead)
        XCTAssertEqual(post.links.count, 1)
        let updated = post.withWhy("新理由", links: [])
        XCTAssertEqual(updated.why, "新理由")
        XCTAssertEqual(updated.images, [BridgeFeedImage(url: "https://example.com/cover.jpg", sourceUrl: "https://example.com")])
        XCTAssertEqual(updated.title, "标题")
    }

    func testNativeIdeaMapping() throws {
        let json = """
        {"ideas":[{"id":3,"title":"点子","body":"做它",
          "status":"built","source":"generated",
          "built_session_id":"sess-1",
          "created_at":"2026-12-05T10:00:00Z"}]}
        """
        let response = try JSONDecoder().decode(
            NativeIdeasResponse.self, from: Data(json.utf8)
        )
        let idea = response.ideas[0].bridgeIdea
        XCTAssertEqual(idea.id, NativeFeedIdeasID.idea(3))
        XCTAssertEqual(idea.status, .adopted)
        XCTAssertEqual(
            NativeFeedIdeasID.sessionID(taskID: idea.taskId), "sess-1"
        )
    }

    func testStructuredIdeaRetainsArchiveAndOutcomeFields() throws {
        let json = """
        {"id":9,"title":"手记","source":"manual","status":"built","task_id":"task-7",
         "legacy_id":"old","goal_id":"start","result_goal_id":"next","result_board":"career",
         "emoji":"💡","category":"efficiency","category_label":"复盘","evidence_ref":"G1","kind":"goal",
         "deliverables":[{"name":"报告","summary":"结果"}]}
        """
        let item = try JSONDecoder().decode(NativeIdea.self, from: Data(json.utf8))
        let idea = item.bridgeIdea
        XCTAssertEqual(item.legacyID, "old")
        XCTAssertEqual(idea.taskId, "task-7")
        XCTAssertEqual(idea.goalId, "start")
        XCTAssertEqual(idea.resultGoalID, "next")
        XCTAssertEqual(idea.resultBoard, "career")
        XCTAssertEqual(idea.kind, .goal)
        XCTAssertEqual(idea.category, "efficiency")
        XCTAssertEqual(idea.categoryLabel, "复盘")
        XCTAssertEqual(idea.deliverables.first?.summary, "结果")
        let older = try JSONDecoder().decode(NativeFeedStatus.self, from: Data("{}".utf8))
        XCTAssertFalse(older.manualIdeaCapture)
    }

    func testPasswordSessionRefreshWindow() {
        let tokens = PasswordSessionTokens(
            accessToken: "at", refreshToken: "rt",
            expiresAt: 1_000
        )
        XCTAssertTrue(
            tokens.needsRefresh(
                now: Date(timeIntervalSince1970: 900)
            )
        )
        XCTAssertFalse(
            tokens.needsRefresh(
                now: Date(timeIntervalSince1970: 100)
            )
        )
    }

    func testDispatchReceiptDecodesCanonicalIntent() throws {
        let json = #"{"session_id":null,"run_id":null,"canonical":{"method":"prompt.submit","submission_id":"oneday-feed-7-abc","text":"讨论这条动态：t"}}"#
        let receipt = try JSONDecoder().decode(
            NativeDispatchReceipt.self, from: Data(json.utf8)
        )
        XCTAssertEqual(receipt.dispatchIntent?.submissionID, "oneday-feed-7-abc")
        XCTAssertEqual(receipt.dispatchIntent?.text, "讨论这条动态：t")
        // 旧插件虚构 session_id 不再被当真会话消费；
        // 无 canonical 意图即不可派活
        let legacy = #"{"session_id":"oneday-feed-7","run_id":null}"#
        let legacyReceipt = try JSONDecoder().decode(
            NativeDispatchReceipt.self, from: Data(legacy.utf8)
        )
        XCTAssertNil(legacyReceipt.dispatchIntent)
        XCTAssertTrue(
            NativeDispatchReceipt.isFabricatedSessionID("oneday-feed-7")
        )
        XCTAssertTrue(
            NativeDispatchReceipt.isFabricatedSessionID("oneday-idea-3")
        )
        XCTAssertFalse(
            NativeDispatchReceipt.isFabricatedSessionID("local-abc")
        )
        XCTAssertFalse(NativeDispatchReceipt.isFabricatedSessionID(nil))
    }
}
