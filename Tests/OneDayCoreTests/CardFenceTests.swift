import CryptoKit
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
    func testMissingDocumentFieldsAndUnsafeKindsRejected() {
        for kind in ["options", "connect", "html", "html_ref", "vreq"] {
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

final class CardFenceDocumentTests: XCTestCase {
    private let html = "<style>p{color:teal}</style><p>门票 · 12 月</p>"
    private var bytes: Data { Data(html.utf8) }
    private var digest: String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

    private func card(_ kind: String, _ data: [String: Any]) -> CardFence? {
        guard let text = CardFence.makeText(id: "example", kind: kind, title: "日程", data: data) else {
            return nil
        }
        return CardFence.extract(from: text).cards.first
    }

    func testConnectionShowsActualHostRatherThanServiceName() throws {
        let url = "https://Login.Example.org/oauth?scope=calendar.read&redirect_uri=https%3A%2F%2Fclient.example.org"
        let fence = try XCTUnwrap(card("connect", [
            "service": "日历", "auth_url": url, "permission_summary": "只读日程"
        ]))
        guard case let .connect(request)? = fence.document else { return XCTFail() }
        XCTAssertEqual(request.host, "login.example.org")
        XCTAssertEqual(request.url.absoluteString, url)
        XCTAssertEqual(request.service, "日历")
        XCTAssertEqual(request.permissionSummary, "只读日程")
        XCTAssertNil(fence.deliveryID)
    }

    func testConnectionCannotRequestSecretsOrBypassHostConfirmation() {
        for url in ["http://example.org", "file:///tmp/preview", "javascript:bad",
                    "https://example.org@other.test", "https://name:password@example.org",
                    "https://example.org%2f@other.test", "https://foo.example.org\\@evil.test",
                    "https://127.0.0.1", "https://[::1]", "https://example.org:9443",
                    "https://home.local", "https://xn--example.org", "https://example.org/\nlogin",
                    "https://example.org/?token=a", "https://example.org/?%70assword=a",
                    "https://example.org/#access_token=a", "https://example.org/?next=file:///tmp"] {
            XCTAssertNil(card("connect", ["service": "日历", "permission_summary": "只读", "auth_url": url]), url)
        }
        let safe = ["service": "日历", "permission_summary": "只读", "auth_url": "https://example.org"]
        for key in ["password", "fields", "status", "token", "username"] {
            var data = safe
            data[key] = "x"
            XCTAssertNil(card("connect", data))
        }
        XCTAssertNil(card("connect", ["service": "日历", "auth_url": "https://example.org"]))
        XCTAssertNil(card("connect", ["service": "日历", "auth_url": "https://example.org",
                                     "permission_summary": "请核对\u{202e}假的域名"]))
    }

    func testStaticHTMLAndReferencesRoundTripWithoutFileCardActions() throws {
        let inline = try XCTUnwrap(card("html", ["html": html]))
        let reference = try XCTUnwrap(card("html_ref", ["delivery_id": digest]))
        XCTAssertEqual(inline.document, .html(html))
        XCTAssertEqual(reference.document, .htmlReference(digest))
        XCTAssertNil(reference.deliveryID)
        XCTAssertEqual(CardFenceDocument.verifiedHTML(bytes, id: digest, declaredSize: Int64(bytes.count)), html)
    }

    func testUnsafeHTMLRejectedForInlineAndCatalogDocuments() {
        for value in ["", "  ", "<script>run()</script>", "<ScRiPt src='x'>",
                      "<form><input type='password'></form>", "<textarea>内容</textarea>",
                      "<p contenteditable>账号</p>", "<h1 onclick = 'x'>", "<img/onerror=x>",
                      "<link rel='preconnect'>", "<iframe src='https://example.org'>",
                      "<meta http-equiv='refresh' content='1'>", "<svg onload='run()'>",
                      "<object data='anything'>", "<embed>", "<style>@import 'x'</style>"] {
            XCTAssertNil(card("html", ["html": value]), value)
            let source = Data(value.utf8)
            let id = SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
            XCTAssertNil(CardFenceDocument.verifiedHTML(source, id: id, declaredSize: Int64(source.count)), value)
        }
        XCTAssertNil(card("html", ["html": String(repeating: "字", count: CardFence.maxBytes)]))
    }

    func testReferenceRequiresBoundCatalogTicketAndMatchingBytes() throws {
        for id in ["/workspace/private.html", "dlv_0123456789abcdef0123", digest.uppercased(), "x"] {
            XCTAssertNil(card("html_ref", ["delivery_id": id]))
        }
        XCTAssertNil(card("html_ref", ["delivery_id": digest, "path": "/tmp/secret.html"]))
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://provider.example.org/dashboard"))
        let ticket = HodiePluginRoutes.fileDownload.path + "?path=deliveries/" + digest + "/test.html&ticket=" + digest
        func download(_ url: String, name: String = "test.html", size: Int64? = nil,
                      isCatalog: Bool = true) -> URL? {
            let part = FilePart(fileID: digest, fileName: name, fileSize: size ?? Int64(bytes.count),
                                sha256: digest, downloadURL: URL(string: url), isCatalogFile: isCatalog)
            return CardFenceDocument.downloadURL(for: part, id: digest, config: config)
        }
        XCTAssertEqual(download(ticket)?.absoluteString, "https://provider.example.org/dashboard" + ticket)
        XCTAssertNil(download("https://evil.example.org" + ticket))
        XCTAssertNil(download("//evil.example.org" + ticket))
        XCTAssertNil(download(ticket + "&ticket=other"))
        XCTAssertNil(download(ticket.replacingOccurrences(of: "deliveries/", with: "../")))
        XCTAssertNil(download(ticket, name: "test.txt"))
        XCTAssertNil(download(ticket, size: Int64(CardFenceDocument.maxReferenceBytes + 1)))
        XCTAssertNil(download(ticket, isCatalog: false))
        XCTAssertNil(CardFenceDocument.verifiedHTML(bytes, id: digest, declaredSize: 1))
        XCTAssertNil(CardFenceDocument.verifiedHTML(Data(bytes.reversed()), id: digest, declaredSize: Int64(bytes.count)))
    }
}
