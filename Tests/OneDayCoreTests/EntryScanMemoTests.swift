import XCTest
@testable import OneDayCore

/// §199：条目级派生扫描备忘——等值性（与逐遍现算
/// 逐字相等）＋零重扫（同内容第二遍起未命中不增
/// 长）＋失效面（内容变/摘行集变即重算）
final class EntryScanMemoTests: XCTestCase {

    private let content = """
        前文一行
        ```oneday-card
        {"id":"file-dlv_0123456789abcdef0123","kind":"file","title":"report.png","data":{"delivery_id":"dlv_0123456789abcdef0123","name":"report.png","path":"/opt/data/files/report.png"}}
        ```
        /opt/data/files/report.png
        后文一行
        """

    override func setUp() {
        super.setUp()
        EntryScanMemo.removeAll()
        EntryScanMemo.resetMetrics()
    }

    func testFileEnvelopeProducesTextAndUniqueCardsWithoutRawTicket() throws {
        let remote = FilePart(fileID: "f1", fileName: "说明.pdf", fileSize: 900,
            downloadURL: URL(string: "https://example.test/api/files/stream?ticket=sample"))
        let catalog = FilePart(fileID: "c1", fileName: "记录.csv", isCatalogFile: true)
        let encoded = try XCTUnwrap(MessageBlockCodec.encode([
            .text("请查收"), .file(remote), .file(catalog), .file(remote)
        ]))
        let parsed = EntryScanMemo.scans(entryID: UUID(), content: encoded, remoteImagePaths: [])
        XCTAssertEqual(parsed.text, "请查收")
        XCTAssertEqual(parsed.envelopeFiles, [remote, catalog])
        XCTAssertTrue(parsed.standalonePaths.isEmpty)
    }

    func testScansEqualDirectComputation() {
        let entryID = UUID()
        let scans = EntryScanMemo.scans(
            entryID: entryID, content: content, remoteImagePaths: []
        )
        let fence = CardFence.extract(from: content)
        XCTAssertEqual(scans.cards, fence.cards)
        XCTAssertEqual(scans.text, fence.strippedText)
        XCTAssertEqual(
            scans.deliveryIDs,
            ["dlv_0123456789abcdef0123"]
        )
        XCTAssertEqual(
            scans.inlineCandidates,
            FileRefDetector.inlineImageCandidates(
                in: fence.strippedText, excluding: []
            )
        )
        XCTAssertEqual(
            Set(scans.standalonePaths),
            Set(
                FileRefDetector
                    .detectStandaloneAnchored(in: fence.strippedText)
                    .map(\.path)
            )
        )
        XCTAssertTrue(
            scans.standalonePaths.contains("/opt/data/files/report.png")
        )
    }

    /// 旧标记族删除后：旧历史标记原文降级纯文本，
    /// 不解析、不摘除、内容不丢
    func testOldMarkersDegradeToPlainText() {
        let old = """
            前文
            [[card:list|{"items":["a"]}]]
            [[deliver:dlv_0123456789abcdef0123]]
            [[vreq:vreq_abcdefghijklmnopqrstuvwx]]
            MEDIA:/opt/data/cache/images/img_a.png
            后文
            """
        let scans = EntryScanMemo.scans(
            entryID: UUID(), content: old, remoteImagePaths: []
        )
        XCTAssertTrue(scans.cards.isEmpty)
        XCTAssertTrue(scans.deliveryIDs.isEmpty)
        XCTAssertTrue(scans.text.contains("[[card:list|"))
        XCTAssertTrue(scans.text.contains("[[deliver:"))
        XCTAssertTrue(scans.text.contains("[[vreq:"))
        XCTAssertTrue(scans.text.contains("MEDIA:/opt/data"))
    }

    func testLegacyCredentialRequestsStayInertAlongsideTextAndOptions() throws {
        let marker = "示例 [[vreq:vreq_example|旧凭据标记]]"
        XCTAssertEqual(MessageBlockCodec.decode(marker), [.text(marker)])
        let envelope = """
            {"version":1,"content_blocks":[
                {"type":"text","text":"前文"},
                {"type":"vault_request","id":"vreq_example","summary":"已停用"},
                {"type":"vreq","id":"vreq_other"},
                {"type":"text","text":"后文"}
            ]}
            """
        XCTAssertEqual(MessageBlockCodec.decodeEnvelope(envelope), [
            .text("前文"), .text(""), .text(""), .text("后文")
        ])

        let raw = """
            {"id":3,"role":"assistant","content":"保留选项",
             "options":{"options":[{"label":"继续"}]},
             "vault_request":{"type":"vault_request","request_id":"vreq_example",
                              "service":"Simular Box","fields":["api_key"],"status":"pending"}}
            """
        let message = try JSONDecoder().decode(SessionMessage.self, from: Data(raw.utf8))
        let imported = try XCTUnwrap(SessionHistoryImport.richItems(from: [message]).first)
        XCTAssertEqual(imported.content, "保留选项")
        XCTAssertEqual(imported.options?.options.first?.label, "继续")
    }

    func testSecondCallDoesNotRescan() {
        let entryID = UUID()
        _ = EntryScanMemo.scans(
            entryID: entryID, content: content, remoteImagePaths: []
        )
        _ = EntryScanMemo.scans(
            entryID: entryID, content: content, remoteImagePaths: []
        )
        let metrics = EntryScanMemo.metrics()
        XCTAssertEqual(metrics.scanMisses, 1, "同内容第二遍不许重扫")
        XCTAssertEqual(metrics.scanHits, 1)

        // 内容一变（流式增长/编辑）自动失效重算
        _ = EntryScanMemo.scans(
            entryID: entryID,
            content: content + "\n新增一行",
            remoteImagePaths: []
        )
        XCTAssertEqual(EntryScanMemo.metrics().scanMisses, 2)
    }

    func testDisplayTextMemoizedAndStripSetSensitive() {
        let entryID = UUID()
        let mediaText = "前文\n/opt/data/files/report.png\n后文"
        let strip: Set<String> = ["/opt/data/files/report.png"]

        let first = EntryScanMemo.displayText(
            entryID: entryID, mediaText: mediaText, stripPaths: strip
        )
        XCTAssertEqual(
            first,
            FileRefDetector.strippingStandaloneLines(
                in: mediaText, paths: strip
            )
        )
        XCTAssertFalse(first.contains("report.png"))

        _ = EntryScanMemo.displayText(
            entryID: entryID, mediaText: mediaText, stripPaths: strip
        )
        XCTAssertEqual(
            EntryScanMemo.metrics().stripMisses, 1,
            "同（正文，摘行集）第二遍不许重扫"
        )

        // 摘行集变化（存在性后到翻转）必须重算且结果不同
        let unstripped = EntryScanMemo.displayText(
            entryID: entryID, mediaText: mediaText, stripPaths: []
        )
        XCTAssertEqual(EntryScanMemo.metrics().stripMisses, 2)
        XCTAssertTrue(unstripped.contains("report.png"))
    }

    func testPlainTextMemoized() {
        let entryID = UUID()
        let markdown = "# 标题\n正文 **粗体** 一行"
        let first = EntryScanMemo.plainText(
            entryID: entryID, content: markdown
        )
        XCTAssertEqual(first, MessagePlainText.make(from: markdown))
        _ = EntryScanMemo.plainText(entryID: entryID, content: markdown)
        let metrics = EntryScanMemo.metrics()
        XCTAssertEqual(metrics.plainMisses, 1)
        XCTAssertEqual(metrics.plainHits, 1)
    }

    /// §333：facet 路径并集与逐遍现算（五源并集
    /// 原式）逐字相等——备忘只许省算、不许改值
    func testFacetPathsEqualDirectComputation() {
        let entryID = UUID()
        let paths = EntryScanMemo.facetPaths(
            entryID: entryID, content: content,
            remoteImagePaths: []
        )
        let scans = EntryScanMemo.scans(
            entryID: entryID, content: content,
            remoteImagePaths: []
        )
        var expected = Set<String>()
        expected.formUnion(
            scans.inlineCandidates.map(\.path)
        )
        expected.formUnion(scans.standalonePaths)
        let whole = FileRefDetector.wholeMessagePath(
            in: scans.text
        )
        if let whole { expected.insert(whole.path) }
        let anchored = FileRefDetector
            .detectStandaloneAnchored(
                in: content,
                excluding: scans.inlineCandidates.map(\.path)
                    + (whole.map { [$0.path] } ?? [])
            )
        expected.formUnion(anchored.map(\.path))
        XCTAssertEqual(paths, expected.sorted())
        XCTAssertTrue(
            paths.contains("/opt/data/files/report.png")
        )
    }

    /// §333：同（条目，内容，远端图集）第二遍起
    /// 零重扫；内容变／条目变即失效重算
    func testFacetPathsMemoized() {
        let entryID = UUID()
        _ = EntryScanMemo.facetPaths(
            entryID: entryID, content: content,
            remoteImagePaths: []
        )
        _ = EntryScanMemo.facetPaths(
            entryID: entryID, content: content,
            remoteImagePaths: []
        )
        var metrics = EntryScanMemo.metrics()
        XCTAssertEqual(
            metrics.facetMisses, 1, "同内容第二遍不许重扫"
        )
        XCTAssertEqual(metrics.facetHits, 1)

        _ = EntryScanMemo.facetPaths(
            entryID: entryID,
            content: content + "\n/opt/data/files/other.png",
            remoteImagePaths: []
        )
        metrics = EntryScanMemo.metrics()
        XCTAssertEqual(metrics.facetMisses, 2, "内容变必须重算")

        _ = EntryScanMemo.facetPaths(
            entryID: UUID(), content: content,
            remoteImagePaths: []
        )
        XCTAssertEqual(
            EntryScanMemo.metrics().facetMisses, 3,
            "条目变必须重算"
        )
    }
}
