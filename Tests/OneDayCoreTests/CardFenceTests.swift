import XCTest
@testable import OneDayCore

final class CardFenceTests: XCTestCase {
    func testNativeListReadsBothToolTitlePlacements() throws {
        let nested = #"{"data":{"items":[{"title":"早餐"},{"title":"散步"}],"title":"有天卡片验收"},"id":"acceptance-checklist","kind":"list"}"#
        let card = try XCTUnwrap(CardFence.parse(nested))
        XCTAssertEqual(card.title, "有天卡片验收")
        let top = try XCTUnwrap(CardFence.makeText(id: "list", kind: "list", title: "标题",
                                                   data: ["title": "嵌套标题", "items": ["早餐"]]))
        XCTAssertEqual(CardFence.extract(from: top).cards.first?.title, "标题")
        let blank = try XCTUnwrap(CardFence.makeText(id: "list", kind: "list", title: "  ",
                                                     data: ["title": "嵌套标题", "items": ["早餐"]]))
        XCTAssertEqual(CardFence.extract(from: blank).cards.first?.title, "嵌套标题")
    }

    func testExtractDedupeAndStrip() {
        let fence = """
        ```oneday-card
        {"id":"c1","kind":"file","title":"报告","data":{"name":"a.pdf","size":12}}
        ```
        """
        let (cards, stripped) = CardFence.extract(
            from: "给你文件\n\(fence)\n\(fence)\n完")
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards.first?.kind, "file")
        XCTAssertEqual(stripped, "给你文件\n完")
    }
    func testInteractiveAndUnsafeKindsRejected() {
        for kind in ["options", "connect", "html", "vreq"] {
            XCTAssertNil(CardFence.parse(
                "{\"id\":\"x\",\"kind\":\"\(kind)\",\"data\":{}}"))
        }
        XCTAssertNil(CardFence.parse(
            "{\"id\":\"x\",\"kind\":\"list\",\"data\":{\"url\":\"javascript:alert(1)\"}}"))
        let (cards, stripped) = CardFence.extract(
            from: "```oneday-card\n{\"id\":\"x\",\"kind\":\"options\",\"data\":{}}\n```")
        XCTAssertTrue(cards.isEmpty)
        XCTAssertTrue(stripped.contains("oneday-card"))
    }

    /// 直播/历史同渲染 fixture：同一回复文本经直播
    /// 闭合段路径（CitationMarker+extract）与历史
    /// 路径（EntryScanMemo.scans）产出同一 cards 与
    /// 同一剥后正文——呈现层两处共用 CardFenceStack
    func testLiveAndHistoryRenderSameCards() {
        let fence = CardFence.makeText(
            id: "c9", kind: "list", title: "清单",
            data: ["items": ["甲", "乙"]])!
        let reply = "看清单\n\(fence)\n完"
        let live = CardFence.extract(
            from: CitationMarker.strip(in: reply))
        let history = EntryScanMemo.scans(
            entryID: UUID(), content: reply,
            remoteImagePaths: [])
        XCTAssertEqual(live.cards, history.cards)
        XCTAssertEqual(live.strippedText, history.text)
        XCTAssertEqual(history.cards.first?.title, "清单")
    }

    /// 文件交付围栏生产端往返：结构化附件合成的
    /// 围栏可被 extract 还原、delivery_id 可取
    func testFileDeliveryFenceRoundTrip() {
        let text = CardFence.fileDeliveryText(
            deliveryID: "dlv_0123456789abcdef0123",
            name: "a.pdf", path: "/opt/data/a.pdf")!
        let (cards, stripped) = CardFence.extract(
            from: "文件好了\n\(text)")
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(
            cards.first?.deliveryID,
            "dlv_0123456789abcdef0123")
        XCTAssertEqual(stripped, "文件好了")
        XCTAssertTrue(
            BridgeDelivery.isValidID(
                "dlv_0123456789abcdef0123"))
        XCTAssertFalse(BridgeDelivery.isValidID("dlv_xyz"))
    }
}
