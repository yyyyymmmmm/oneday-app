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


/// 滚动标题契约钉测（插件 v0.2 /live）：五态＋
/// superseded、terminal 字段与状态推导、缺字段
/// 不崩；事件解析器 turn_id 宽容提取（服务端现行
/// 不带、缺席恒 nil）。
final class ThinkingLiveTitleTests: XCTestCase {

    private func decode(
        _ json: String
    ) throws -> ThinkingLiveTitleResponse {
        try JSONDecoder().decode(
            ThinkingLiveTitleResponse.self, from: Data(json.utf8)
        )
    }

    func testReadyTitle() throws {
        let response = try decode("""
        {
          "session_id": "s1",
          "turn_id": "s1:s1:39f19168",
          "status": "ready",
          "title": "核验插件加载与日志证据",
          "seq": 2,
          "updated_at": "2026-12-05T08:00:00Z",
          "terminal": false
        }
        """)
        XCTAssertEqual(response.status, .ready)
        XCTAssertEqual(response.title, "核验插件加载与日志证据")
        XCTAssertEqual(response.seq, 2)
        XCTAssertFalse(response.terminal)
    }

    func testGeneratingNullTitleAndAbsent() throws {
        let generating = try decode(
            #"{"status": "generating", "title": null, "seq": 0, "terminal": false}"#
        )
        XCTAssertEqual(generating.status, .generating)
        XCTAssertNil(generating.title)
        XCTAssertFalse(generating.terminal)

        let absent = try decode(
            #"{"status": "absent", "title": null, "seq": 0, "terminal": false}"#
        )
        XCTAssertEqual(absent.status, .absent)
        XCTAssertFalse(absent.terminal)
    }

    func testTerminalStates() throws {
        for (raw, expected) in [
            ("superseded", ThinkingLiveTitleStatus.superseded),
            ("failed", .failed),
            ("not_applicable", .notApplicable),
        ] {
            let response = try decode(
                #"{"status": "\#(raw)", "title": null, "seq": 3, "terminal": true}"#
            )
            XCTAssertEqual(response.status, expected)
            XCTAssertTrue(response.terminal)
        }
        // terminal 字段缺席时按状态推导
        let derived = try decode(#"{"status": "superseded"}"#)
        XCTAssertTrue(derived.terminal)
        let unknown = try decode(#"{"status": "queued_v2"}"#)
        XCTAssertEqual(unknown.status, .unknown)
        XCTAssertFalse(unknown.terminal)
        XCTAssertEqual(unknown.seq, 0)
    }

}


/// 轮次门钉测（session-current 补环）：用 2026-12-05
/// 真服联调实抓的 /live/current 载荷序列回放——长轮
/// absent→generating→ready 滚动→superseded 停；短轮
/// absent→superseded(seq 0) 全程 ignore（活动行回落
/// 微光、不停轮询等窗口关闭）；上一轮终态行是历史。
final class LiveTitleGateTests: XCTestCase {

    private func decode(
        _ json: String
    ) throws -> ThinkingLiveTitleResponse {
        try JSONDecoder().decode(
            ThinkingLiveTitleResponse.self, from: Data(json.utf8)
        )
    }

    func testRealLongTurnSequence() throws {
        let payloads = [
            #"{"session_id":"livetitle-current-long-20261205","turn_id":null,"status":"absent","title":null,"seq":0,"updated_at":null,"terminal":false}"#,
            #"{"session_id":"livetitle-current-long-20261205","turn_id":"livetitle-current-long-20261205:livetitle-current-long-20261205:0b278a66","status":"generating","title":null,"seq":0,"updated_at":"2026-12-05T08:54:35.986993+00:00","terminal":false}"#,
            #"{"session_id":"livetitle-current-long-20261205","turn_id":"livetitle-current-long-20261205:livetitle-current-long-20261205:0b278a66","status":"ready","title":"查询高陵房价与西安房贷利率","seq":1,"updated_at":"2026-12-05T08:54:37.825500+00:00","terminal":false}"#,
            #"{"session_id":"livetitle-current-long-20261205","turn_id":"livetitle-current-long-20261205:livetitle-current-long-20261205:0b278a66","status":"ready","title":"核算租金涨幅盈亏平衡点","seq":10,"updated_at":"2026-12-05T08:56:17.318027+00:00","terminal":false}"#,
            #"{"session_id":"livetitle-current-long-20261205","turn_id":"livetitle-current-long-20261205:livetitle-current-long-20261205:0b278a66","status":"superseded","title":"撰写租买十年账分析报告","seq":11,"updated_at":"2026-12-05T08:56:37.162122+00:00","terminal":true}"#,
        ]
        var gate = LiveTitleGate()
        let decisions = try payloads.map {
            gate.ingest(try decode($0))
        }
        XCTAssertEqual(decisions, [
            .ignore, .apply, .apply, .apply, .applyAndStop,
        ])
    }

    func testRealShortTurnAllIgnored() throws {
        let payloads = [
            #"{"session_id":"livetitle-current-short-20261205","turn_id":null,"status":"absent","title":null,"seq":0,"updated_at":null,"terminal":false}"#,
            #"{"session_id":"livetitle-current-short-20261205","turn_id":"livetitle-current-short-20261205:livetitle-current-short-20261205:7ac4b6e4","status":"superseded","title":null,"seq":0,"updated_at":"2026-12-05T08:56:38.723734+00:00","terminal":true}"#,
        ]
        var gate = LiveTitleGate()
        let decisions = try payloads.map {
            gate.ingest(try decode($0))
        }
        XCTAssertEqual(decisions, [.ignore, .ignore])
    }

    func testHistoryThenTurnSwitch() {
        var gate = LiveTitleGate()
        // 上一轮终态行：历史，不认领
        XCTAssertEqual(
            gate.ingest(ThinkingLiveTitleResponse(
                turnID: "old", status: .superseded,
                title: "旧", seq: 8
            )),
            .ignore
        )
        XCTAssertEqual(
            gate.ingest(ThinkingLiveTitleResponse(
                turnID: "a", status: .ready, title: "甲", seq: 3
            )),
            .apply
        )
        // 异轮终态：不误停
        XCTAssertEqual(
            gate.ingest(ThinkingLiveTitleResponse(
                turnID: "b", status: .superseded,
                title: "乙", seq: 1
            )),
            .ignore
        )
        // 异轮活行：换轮重置
        XCTAssertEqual(
            gate.ingest(ThinkingLiveTitleResponse(
                turnID: "b", status: .ready, title: "乙", seq: 1
            )),
            .applyResettingSeq
        )
        XCTAssertEqual(
            gate.ingest(ThinkingLiveTitleResponse(
                turnID: "b", status: .superseded,
                title: "乙", seq: 1
            )),
            .applyAndStop
        )
    }
}
