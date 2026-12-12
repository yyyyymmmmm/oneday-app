import XCTest
@testable import OneDayCore

/// 思考摘要契约钉测（2026-12-05 原地展开）：
/// ready 节数组、generating 空节、未知状态回落
/// unknown（客户端显原文）、缺字段不崩。
final class ThinkingSummaryTests: XCTestCase {

    private func decode(_ json: String) throws -> ThinkingSummaryResponse {
        try JSONDecoder().decode(
            ThinkingSummaryResponse.self, from: Data(json.utf8)
        )
    }

    func testReadySections() throws {
        let response = try decode("""
        {
          "session_id": "s1",
          "reply_message_id": 2409,
          "user_message_id": 2400,
          "status": "ready",
          "sections": [
            {"title": "先查状态", "body": "确认网关与容器都活着。"},
            {"title": "再看内存", "body": "水位在红线以内。"}
          ],
          "model": "deepseek-flash",
          "generated_at": "2026-12-05T08:00:00Z",
          "source_message_ids": [2401, 2405, 2409],
          "source_chars": 4200,
          "summary_chars": 180
        }
        """)
        XCTAssertEqual(response.status, .ready)
        XCTAssertEqual(response.sessionID, "s1")
        XCTAssertEqual(response.replyMessageID, 2409)
        XCTAssertEqual(response.sections.count, 2)
        XCTAssertEqual(response.sections[0].title, "先查状态")
        XCTAssertEqual(response.sourceMessageIDs, [2401, 2405, 2409])
    }

    func testCanonicalMessageStartTurnID() {
        let event = CanonicalEventParser.parse([
            "method": "event",
            "params": [
                "type": "message.start", "session_id": "s",
                "seq": 1, "payload": ["turn_id": "turn-1"],
            ],
        ])
        XCTAssertEqual(event?.segment, .messageStart(turnID: "turn-1"))
    }

    func testGeneratingAndTerminalStates() throws {
        for (raw, expected) in [
            ("generating", ThinkingSummaryStatus.generating),
            ("failed", .failed),
            ("not_applicable", .notApplicable),
            ("absent", .absent),
        ] {
            let response = try decode(
                #"{"status": "\#(raw)", "sections": []}"#
            )
            XCTAssertEqual(response.status, expected)
            XCTAssertTrue(response.sections.isEmpty)
        }
    }

    func testUnknownStatusAndMissingFieldsFallBack() throws {
        let response = try decode(#"{"status": "queued_v2"}"#)
        XCTAssertEqual(response.status, .unknown)
        XCTAssertTrue(response.sections.isEmpty)
        XCTAssertNil(response.replyMessageID)

        let empty = try decode("{}")
        XCTAssertEqual(empty.status, .unknown)
        XCTAssertTrue(empty.sourceMessageIDs.isEmpty)
    }
}
