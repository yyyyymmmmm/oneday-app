import XCTest
@testable import OneDayCore

/// 文件专题①：delivery_id 三形态（catalog SHA /
/// legacy dlv_ / 绝对路径）的形状判定与 catalog
/// 票据 part → BridgeDelivery 映射。SHA 形态此前被
/// DeliveryStore 判 recordGone 露裸 SHA，本测钉死
/// 它是合法交付号且能合成可下载的文件卡部件。
final class DeliveryCatalogIDTests: XCTestCase {
    private let sha = String(repeating: "a1", count: 32)

    func testCatalogSHAIDShape() {
        XCTAssertTrue(BridgeDelivery.isCatalogSHAID(sha))
        XCTAssertTrue(BridgeDelivery.isCatalogSHAID(
            "0123456789abcdef0123456789abcdef"
                + "0123456789abcdef0123456789abcdef"))
        // 大写/短一截/混非 hex/dlv_ 形态都不是 catalog 号
        XCTAssertFalse(BridgeDelivery.isCatalogSHAID(sha.uppercased()))
        XCTAssertFalse(BridgeDelivery.isCatalogSHAID(String(sha.dropLast())))
        XCTAssertFalse(BridgeDelivery.isCatalogSHAID(
            String(repeating: "g", count: 64)))
        XCTAssertFalse(BridgeDelivery.isCatalogSHAID(
            "dlv_0123456789abcdef0123"))
        XCTAssertFalse(BridgeDelivery.isCatalogSHAID("/opt/data/a.pdf"))
        XCTAssertFalse(BridgeDelivery.isCatalogSHAID(""))
    }

    func testLegacyIDShapeUnchanged() {
        XCTAssertTrue(BridgeDelivery.isValidID("dlv_0123456789abcdef0123"))
        XCTAssertFalse(BridgeDelivery.isValidID(sha))
        XCTAssertFalse(BridgeDelivery.isValidID("/opt/data/a.pdf"))
    }

    func testCatalogPartMapsToDeliveryMeta() {
        let part = FilePart(
            fileID: sha, fileName: "报告.pdf", fileSize: 2048,
            mimeType: "application/pdf", sha256: sha,
            downloadURL: URL(string:
                "/api/plugins/oneday/files/download?path=deliveries/"
                + sha + "/报告.pdf&ticket=" + sha),
            isCatalogFile: true)
        let meta = BridgeDelivery(catalogPart: part)
        XCTAssertEqual(meta.id, sha)
        XCTAssertEqual(meta.name, "报告.pdf")
        XCTAssertEqual(meta.path, "file:" + sha)
        XCTAssertEqual(meta.size, 2048)
        XCTAssertEqual(meta.kind, "file")
        XCTAssertEqual(meta.status, .ok)
        XCTAssertEqual(meta.resolvedCatalogPart, part)
        XCTAssertTrue(part.isFirstPartyTicketURL)
    }

    func testCatalogImageKindByExtensionAndMime() {
        let byExt = BridgeDelivery(catalogPart: FilePart(
            fileID: sha, fileName: "截图.PNG", fileSize: 10,
            isCatalogFile: true))
        XCTAssertEqual(byExt.kind, "image")
        let byMime = BridgeDelivery(catalogPart: FilePart(
            fileID: sha, fileName: "photo", fileSize: 10,
            mimeType: "image/jpeg", isCatalogFile: true))
        XCTAssertEqual(byMime.kind, "image")
    }

    func testResolvedCatalogPartSynthesizedWithoutTicket() {
        // meta 自落定消息投影 ingest、无票据往返时，
        // 仍须合成 catalog part 供 FileDownloadStore
        // 续票下载，不许退回路径卡
        let meta = BridgeDelivery(
            id: sha, status: .ok, name: "a.zip",
            path: "file:" + sha, size: 99, mime: nil,
            kind: "file", sha256: sha,
            cover: .init(thumb: false, cover: false))
        let part = meta.resolvedCatalogPart
        XCTAssertEqual(part?.fileID, sha)
        XCTAssertEqual(part?.fileName, "a.zip")
        XCTAssertEqual(part?.fileSize, 99)
        XCTAssertEqual(part?.isCatalogFile, true)
        XCTAssertEqual(part?.isValid, true)
    }

    func testNonCatalogDeliveryHasNoCatalogPart() {
        for id in ["dlv_0123456789abcdef0123", "/opt/data/a.pdf"] {
            let meta = BridgeDelivery(
                id: id, status: .ok, name: "a.pdf",
                path: "/opt/data/a.pdf", size: 1, mime: nil,
                kind: "file",
                cover: .init(thumb: false, cover: false))
            XCTAssertNil(meta.resolvedCatalogPart, id)
        }
    }

    func testLegacyPayloadDecodesWithNilCatalogPart() throws {
        let json = """
        {"id":"dlv_0123456789abcdef0123","status":"ok",
         "name":"a.pdf","path":"/opt/data/a.pdf","size":12,
         "mime":"application/pdf","kind":"file",
         "cover":{"thumb":false,"cover":true}}
        """
        let meta = try JSONDecoder().decode(
            BridgeDelivery.self, from: Data(json.utf8))
        XCTAssertEqual(meta.id, "dlv_0123456789abcdef0123")
        XCTAssertNil(meta.catalogPart)
        XCTAssertNil(meta.resolvedCatalogPart)
    }
}
