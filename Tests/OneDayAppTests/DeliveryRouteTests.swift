import Foundation
import OneDayCore
import XCTest
@testable import OneDayApp

@MainActor
final class DeliveryRouteTests: XCTestCase {
    private let sha = String(repeating: "a1", count: 32)

    private let historicalID = "dlv_0123456789abcdef0123"

    func testOnlyCatalogIDsAndWorkspacePathsHaveNetworkRoutes() {
        XCTAssertEqual(
            DeliveryResourceClient.route(for: sha), .catalogTicket)
        XCTAssertEqual(
            DeliveryResourceClient.route(
                for: "dlv_0123456789abcdef0123"),
            .gone)
        XCTAssertEqual(
            DeliveryResourceClient.route(for: "/opt/data/报告.pdf"),
            .workspacePath)
    }

    func testRouteGoneShapes() {
        for id in ["", "relative/path.pdf", "dlv_invalid",
                   "/", "//server/file", "/dir/", "/a//b", "/a/../b", "/a/./b", "/a\\b", "/a\0b",
                   String(repeating: "A", count: 64),
                   String(repeating: "a", count: 63)] {
            XCTAssertEqual(
                DeliveryResourceClient.route(for: id), .gone, id)
        }
    }

    func testNotFoundTextNeverExposesMachineIDs() {
        XCTAssertEqual(
            AssistantDeliveryItem.notFoundText(for: sha),
            L10n.string("附件已不在服务器上"))
        XCTAssertEqual(
            AssistantDeliveryItem.notFoundText(
                for: "dlv_0123456789abcdef0123"),
            L10n.string("此历史附件暂不可用"))
        // 路径本身有信息量，原样显示
        XCTAssertEqual(
            AssistantDeliveryItem.notFoundText(
                for: "/opt/data/报告.pdf"),
            "/opt/data/报告.pdf")
    }

    func testOnlyCatalog404MeansFileIsMissing() {
        XCTAssertTrue(DeliveryResourceClient.isNotFound(
            .unexpectedStatus(endpoint: "资源库", status: 404)))
        XCTAssertTrue(DeliveryResourceClient.isNotFound(
            .serverError(endpoint: "资源库", status: 404, code: "x")))
        XCTAssertFalse(DeliveryResourceClient.isNotFound(
            .unexpectedStatus(endpoint: "资源库", status: 500)))
        XCTAssertFalse(DeliveryResourceClient.isNotFound(
            .unexpectedStatus(endpoint: "资源库", status: 401)))
    }

    private func metadata(_ id: String, path: String, status: BridgeDelivery.Status = .ok) -> BridgeDelivery {
        BridgeDelivery(id: id, status: status, name: "note.md", path: path, size: 64,
                       mime: "text/markdown", kind: "file", cover: .init(thumb: false, cover: false))
    }

    func testOnlyMetadataBoundToTheCorrectFileAllowsWorkspaceActions() {
        let path = "/opt/data/note.md"
        XCTAssertEqual(DeliveryResourceClient.workspacePath(for: metadata(path, path: path)), path)
        XCTAssertEqual(DeliveryResourceClient.workspacePath(for: metadata(historicalID, path: path)), path)
        XCTAssertNil(DeliveryResourceClient.workspacePath(for: metadata(historicalID, path: path, status: .gone)))
        XCTAssertNil(DeliveryResourceClient.workspacePath(for: metadata(historicalID, path: "../note.md")))
        XCTAssertNil(DeliveryResourceClient.workspacePath(for: metadata("/another.md", path: path)))
        XCTAssertNil(DeliveryResourceClient.workspacePath(for: metadata("invalid", path: path)))
        XCTAssertNil(DeliveryResourceClient.workspacePath(for: metadata(sha, path: path)))
    }

    func testAbsentOpaqueIDDoesNotProbeARegistryAndInlineMetadataCanRecoverIt() async {
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        let store = DeliveryStore()
        let client = DeliveryResourceClient(appState: state)
        await store.loadMeta(id: historicalID, client: client, appState: state)
        XCTAssertEqual(store.metaResult(for: historicalID), .notFound)
        XCTAssertEqual(store.metaFailureCount(for: historicalID), 0)
        let unavailable = await store.content(id: historicalID, client: client, appState: state)
        XCTAssertNil(unavailable)
        let inline = metadata(historicalID, path: "/opt/data/note.md")
        store.ingest([inline])
        await store.loadMeta(id: historicalID, client: client, appState: state)
        XCTAssertEqual(store.metaResult(for: historicalID), .loaded(inline))
        let data = await store.content(id: historicalID, client: client, appState: state)
        XCTAssertEqual(data?.isEmpty, false)
        store.ingest([metadata(historicalID, path: inline.path, status: .gone)])
        let deleted = await store.content(id: historicalID, client: client, appState: state)
        XCTAssertNil(deleted)
        store.resetForAccountChange()
        XCTAssertNil(store.metaResult(for: historicalID))
    }

    func testContentRejectsAnotherAttachmentAndAnExpiredAccount() async throws {
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        let client = DeliveryResourceClient(appState: state)
        let config = try XCTUnwrap(state.config)
        let path = "/opt/data/note.md"
        let data = try await client.content(config: config, id: path, metadata: nil)
        XCTAssertFalse(data.isEmpty)
        do {
            _ = try await client.content(config: config, id: historicalID,
                                         metadata: metadata(path, path: path))
            XCTFail("A different attachment cannot lend its path to a missing id")
        } catch DeliveryResourceError.unavailable { }
        state.disconnect()
        do {
            _ = try await client.content(config: config, id: path, metadata: nil)
            XCTFail("The previous account cannot open workspace files")
        } catch is CancellationError { }
    }

    func testAccountChangeWhileResolvingAnAttachmentDiscardsResponse() async {
        let state = AppState(client: DemoHermesClient(), demoMode: .connected)
        let store = DeliveryStore()
        let item = metadata(historicalID, path: "/opt/data/note.md")
        let client = AccountChangeReader(state: state, item: item)
        await store.loadMeta(id: historicalID, client: client, appState: state)
        XCTAssertNil(store.metaResult(for: historicalID))
        XCTAssertEqual(store.metaFailureCount(for: historicalID), 0)
    }

    @MainActor
    private struct AccountChangeReader: DeliveryMetadataReading {
        let state: AppState
        let item: BridgeDelivery

        func delivery(config: ServerConfig, id: String) async throws -> BridgeDelivery {
            state.disconnect()
            return item
        }
    }
}
