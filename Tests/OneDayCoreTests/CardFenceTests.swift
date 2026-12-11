import XCTest
@testable import OneDayCore

final class CardFenceTests: XCTestCase {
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
}
