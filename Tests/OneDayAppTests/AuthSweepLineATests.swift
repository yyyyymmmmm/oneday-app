import Foundation
import OneDayCore
import XCTest
@testable import OneDayApp

/// 鉴权横扫线 A 钉测：S5 密码会话 AT 不落盘/不覆盖
/// 真钥/污染清理，S7 Bearer 面校验。
@MainActor
final class AuthSweepLineATests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() async throws {
        for suite in suites {
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        try await super.tearDown()
    }

    private func scratchDefaults() -> UserDefaults {
        let suite = "auth-sweep-line-a-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    func testPasswordSessionAccessTokenIsNotPersistedAsAPIKey() throws {
        let defaults = scratchDefaults()
        let store = MultiGatewayStore(defaults: defaults)
        defer { for item in store.instances { store.delete(id: item.id) } }
        let address = "https://gateway-\(UUID().uuidString).invalid"
        let seeded = SavedGatewayInstance(
            name: "Seeded", serverAddress: address, apiKey: "true-gateway-key"
        )
        XCTAssertTrue(store.upsert(seeded))

        var config = try XCTUnwrap(ServerConfig(rawInput: address))
        config.username = "alice"
        store.ensureCurrentRecorded(
            config: config, apiKey: "session-access-token",
            isPasswordSession: true
        )

        XCTAssertFalse(
            store.instances.contains { $0.apiKey == "session-access-token" },
            "AT 不许落盘成 savedGateway apiKey"
        )
        XCTAssertEqual(
            store.instances.first { $0.id == seeded.id }?.apiKey,
            "true-gateway-key",
            "真网关钥不许被 AT 覆盖"
        )
        let recorded = try XCTUnwrap(
            store.instances.first { $0.username == "alice" }
        )
        XCTAssertEqual(recorded.apiKey, "")
        // 重载后仍无 AT（钥匙串也没藏）
        let restored = MultiGatewayStore(defaults: defaults)
        XCTAssertFalse(
            restored.instances.contains { $0.apiKey == "session-access-token" }
        )
    }

    func testPoisonedAccessTokenInstanceIsCleared() throws {
        let defaults = scratchDefaults()
        let store = MultiGatewayStore(defaults: defaults)
        defer { for item in store.instances { store.delete(id: item.id) } }
        let address = "https://gateway-\(UUID().uuidString).invalid"
        let poisoned = SavedGatewayInstance(
            name: "Poisoned", serverAddress: address,
            apiKey: "session-access-token", username: "alice"
        )
        XCTAssertTrue(store.upsert(poisoned))

        var config = try XCTUnwrap(ServerConfig(rawInput: address))
        config.username = "alice"
        store.ensureCurrentRecorded(
            config: config, apiKey: "session-access-token",
            isPasswordSession: true
        )

        XCTAssertEqual(
            store.instances.first { $0.id == poisoned.id }?.apiKey, ""
        )
        let restored = MultiGatewayStore(defaults: defaults)
        XCTAssertEqual(
            restored.instances.first { $0.id == poisoned.id }?.apiKey, "",
            "钥匙串残项须同批删净，防重载复活"
        )
    }

    func testKeyModeStillRecordsGatewayKey() throws {
        let defaults = scratchDefaults()
        let store = MultiGatewayStore(defaults: defaults)
        defer { for item in store.instances { store.delete(id: item.id) } }
        let config = try XCTUnwrap(
            ServerConfig(rawInput: "https://gateway-\(UUID().uuidString).invalid")
        )
        store.ensureCurrentRecorded(config: config, apiKey: "true-gateway-key")
        XCTAssertEqual(store.instances.first?.apiKey, "true-gateway-key")
        let restored = MultiGatewayStore(defaults: defaults)
        XCTAssertEqual(restored.instances.first?.apiKey, "true-gateway-key")
    }

    func testGatewayBearerSurfaceGuard() {
        XCTAssertNil(HermesClient.gatewayBearer("k", path: "/api/plugins/oneday/feed"))
        XCTAssertNil(HermesClient.gatewayBearer("k", path: "/api/sessions"))
        XCTAssertEqual(
            HermesClient.gatewayBearer("k", path: "/api/sessions", gatewaySurface: true),
            "k"
        )
        XCTAssertEqual(HermesClient.gatewayBearer("k", path: "/v1/models"), "k")
        XCTAssertEqual(HermesClient.gatewayBearer("k", path: "/health/detailed"), "k")
        XCTAssertNil(HermesClient.gatewayBearer("", path: "/v1/models"))
        XCTAssertNil(HermesClient.gatewayBearer(nil, path: "/v1/models"))
    }
}
