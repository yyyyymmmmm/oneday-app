import XCTest
@testable import OneDayApp

@MainActor
final class HodieGatewayInventoryTests: XCTestCase {
    private func attachFixture(_ gateway: GatewaySyncClient, id: String, source: String = "gui") async {
        gateway.rpcResponderOverride = { method, params in
            XCTAssertEqual(method, "session.resume")
            XCTAssertEqual(params["session_id"] as? String, id)
            return .result(["session_id": id, "stored_session_id": id,
                            "info": ["source": source, "launch_request": ["source": source]]])
        }
        _ = await gateway.attach(storedSessionID: id)
    }

    func testNoAttachOrCrossSessionGuess() async {
        let gateway = GatewaySyncClient()
        gateway.rpcResponderOverride = { method, _ in XCTFail(method); return .unknown }
        let missing = await gateway.hodieChatTools()
        XCTAssertNil(missing)
        await attachFixture(gateway, id: "api", source: "api_server")
        gateway.rpcResponderOverride = { method, _ in XCTFail(method); return .unknown }
        let wrongSurface = await gateway.hodieChatTools()
        XCTAssertNil(wrongSurface)
        await attachFixture(gateway, id: "main")
        await attachFixture(gateway, id: "side")
        var calls = 0
        gateway.rpcResponderOverride = { method, params in
            calls += 1
            XCTAssertEqual(method, "tools.show")
            XCTAssertEqual(params as? [String: String], ["session_id": "main"])
            return .result(["total": 3, "sections": [
                ["name": "other", "tools": [["name": "oneday_wrong"]]],
                ["name": "oneday", "tools": [["name": "oneday_post_card"], ["name": "oneday_deliver_file"]]]
            ]])
        }
        let ambiguous = await gateway.hodieChatTools()
        let wrong = await gateway.hodieChatTools(storedSessionID: "another")
        XCTAssertNil(ambiguous)
        XCTAssertNil(wrong)
        let tools = await gateway.hodieChatTools(storedSessionID: "main")
        XCTAssertEqual(tools, Set(["oneday_post_card", "oneday_deliver_file"]))
        XCTAssertEqual(calls, 1)
    }

    func testNegativeInventoryIsDistinctFromUnknownAndOldConnection() async {
        let gateway = GatewaySyncClient()
        await attachFixture(gateway, id: "chat")
        gateway.rpcResponderOverride = { _, _ in .result(["sections": [], "total": 0]) }
        let empty = await gateway.hodieChatTools()
        XCTAssertEqual(empty, Set<String>())
        gateway.rpcResponderOverride = { _, _ in .result(["sections": [], "total": 1]) }
        let malformed = await gateway.hodieChatTools()
        XCTAssertNil(malformed)
        gateway.rpcResponderOverride = { [weak gateway] _, _ in
            gateway?.stop()
            return .result(["sections": [], "total": 0])
        }
        let stale = await gateway.hodieChatTools()
        XCTAssertNil(stale)
    }

    func testGatewayPluginCheckDoesNotRequireChatOrClaimItsTools() async {
        let gateway = GatewaySyncClient()
        let plugin: [String: Any] = ["key": "oneday", "name": "oneday", "enabled": true,
                                    "version": "1.2.3", "tools": 2, "error": ""]
        for (platforms, expected) in [(["cli", "desktop"], true), (["api_server", "desktop"], false), ([], true)] {
            gateway.rpcResponderOverride = { method, params in
                XCTAssertEqual(method, "plugins.list")
                XCTAssertTrue(params.isEmpty)
                return .result(["plugins": [plugin],
                                "toolsets": [["key": "oneday", "default_platforms": platforms]]])
            }
            let matched = await gateway.hodieGatewayPluginReady(version: "1.2.3")
            let wrongVersion = await gateway.hodieGatewayPluginReady(version: "1.2.4")
            XCTAssertEqual(matched, expected)
            XCTAssertEqual(wrongVersion, false)
            let tools = await gateway.hodieChatTools()
            XCTAssertNil(tools)
        }
        gateway.rpcResponderOverride = { _, _ in .unknown }
        let unknown = await gateway.hodieGatewayPluginReady(version: "1.2.3")
        XCTAssertNil(unknown)
    }
}
