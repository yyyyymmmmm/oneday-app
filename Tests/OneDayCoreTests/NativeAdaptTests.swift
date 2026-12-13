import XCTest
@testable import OneDayCore

/// 本体适配钉测：分端口路由、Dashboard 会话、
/// 原生动态/点子 DTO 映射、密码会话过期判定。
final class NativeAdaptTests: XCTestCase {
    func testSplitPortRouting() {
        let config = ServerConfig(rawInput: "http://192.168.31.173:19119")!
        XCTAssertEqual(
            config.endpoint("/v1/models").port, 18642
        )
        XCTAssertEqual(
            config.endpoint("/api/tools/toolsets").port, 19119
        )
        XCTAssertEqual(
            config.endpoint("/api/feed/units").port, 19119
        )
        XCTAssertEqual(
            config.endpoint("/auth/password-login").port, 19119
        )
        XCTAssertEqual(
            config.endpoint("/api/model/options").port, 19119
        )
        let gatewaySide = ServerConfig(
            rawInput: "http://192.168.31.173:18642"
        )!
        XCTAssertEqual(
            gatewaySide.canonicalAddress, config.canonicalAddress
        )
        for path in ["/api/status", "/api/model/options", "/api/auth/me", "/api/auth/ws-ticket", "/api/sessions/import", "/api/tools/toolsets", "/api/tools/toolsets/web"] {
            XCTAssertEqual(gatewaySide.endpoint(path).port, 19119, path)
        }
        let prod = ServerConfig(rawInput: "https://hermes.example.com")!
        XCTAssertEqual(
            prod.endpoint("/api/tools/toolsets").absoluteString,
            "https://hermes.example.com/api/tools/toolsets"
        )
    }

    func testNativeBriefSeparatesOriginalFromAppliedPolishAndOlderText() throws {
        let json = #"""
        {"changed":true,"brief":{"raw_text":"# 原文","text":"整理稿","polished":true,
          "polish_state":"done","updated_at":"2026-12-13T08:30:00Z"}}
        """#
        let decoded = try JSONDecoder().decode(NativeFeedBriefSaveResponse.self, from: Data(json.utf8))
        let doc = try XCTUnwrap(decoded.brief?.bridgeDoc())
        XCTAssertEqual(doc.rawText, "# 原文")
        XCTAssertEqual(FeedBriefBoard.effectiveText(doc), "整理稿")
        XCTAssertEqual(doc.polishState, .done)
        XCTAssertTrue(doc.polished)
        XCTAssertTrue(doc.supportsPolish)
        XCTAssertNotNil(doc.interestUpdatedAt)

        let old = try JSONDecoder().decode(NativeFeedBrief.self, from: Data(#"{"text":"旧订阅"}"#.utf8)).bridgeDoc()
        XCTAssertEqual(old.rawText, "旧订阅")
        XCTAssertEqual(old.text, "旧订阅")
        XCTAssertEqual(old.polishState, .idle)
        XCTAssertFalse(old.polished)
        XCTAssertFalse(old.supportsPolish)
        XCTAssertNil(FeedBriefBoard.polishHint(old))

        let migrated = #"{"text":"旧订阅","raw_text":"旧订阅","polished":false,"polish_state":"idle"}"#
        let available = try JSONDecoder().decode(NativeFeedBrief.self, from: Data(migrated.utf8)).bridgeDoc()
        XCTAssertTrue(available.supportsPolish)
        XCTAssertEqual(available.rawText, old.rawText)
        XCTAssertEqual(available.polishState, .idle)
    }

    func testNativeBriefPendingOrFailedKeepsOriginalAndRejectsMissingOriginal() throws {
        for state in ["pending", "error"] {
            let input = """
            {"text":"过期整理稿","raw_text":"原文","polished":false,"polish_state":"\(state)","polish_hint":"暂时无法整理"}
            """
            let doc = try JSONDecoder().decode(NativeFeedBrief.self, from: Data(input.utf8)).bridgeDoc()
            XCTAssertEqual(doc.text, "原文")
            XCTAssertEqual(doc.rawText, "原文")
            XCTAssertEqual(doc.polishState.rawValue, state)
            XCTAssertFalse(doc.polished)
            if state == "error" { XCTAssertEqual(FeedBriefBoard.polishHint(doc), "暂时无法整理") }
        }
        let invalid = #"{"text":"整理稿","polished":true,"polish_state":"done"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(NativeFeedBrief.self, from: Data(invalid.utf8)))
    }

    func testNativeFeedImagesTolerateMixedSourceSpellingAndMalformedItems() throws {
        let input = #"""
        {"units":[{"id":1,"body_md":"仍可阅读","images":[null,42,{"url":false},{"broken":true},
         {"url":"https://img.example.com/1.jpg","source_url":"https://example.com/a"},
         {"url":"https://img.example.com/2.jpg","sourceUrl":"https://example.com/b"},
         {"url":"https://user:pass@example.com/private.png"},{"url":"https://img.oneday.invalid/path"},
         {"url":"https://127.0.0.1/1.jpg"},{"url":"https://img.example.com/3?token=private"}]},
         {"id":2,"images":"invalid"},{"id":3}]}
        """#
        let rows = try JSONDecoder().decode(NativeFeedUnitsResponse.self, from: Data(input.utf8)).units
        XCTAssertEqual(rows.map(\.id), [1, 2, 3])
        XCTAssertEqual(rows.first?.bridgePost.body, "仍可阅读")
        XCTAssertEqual(rows.first?.images.map(\.sourceUrl), ["https://example.com/a", "https://example.com/b"])
        XCTAssertTrue(rows.dropFirst().allSatisfy { $0.images.isEmpty })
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
