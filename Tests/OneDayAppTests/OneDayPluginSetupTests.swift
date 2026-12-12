import XCTest
import OneDayCore
@testable import OneDayApp

@MainActor
final class OneDayPluginSetupTests: XCTestCase {
    private var config: ServerConfig { ServerConfig(rawInput: "https://a.test")! }
    private var missing: HermesError { .unexpectedStatus(endpoint: "context", status: 404) }

    func testVersionAndBundleRecognition() {
        typealias Store = OneDayPluginSetupStore
        XCTAssertEqual(Store.compareVersion("v4.3", to: "4.3.0"), 0)
        XCTAssertEqual(Store.compareVersion("4.10.0", to: "4.3.0"), 1)
        XCTAssertEqual(Store.state(forContextVersion: "4.3.0"), .ready(version: "4.3.0"))
        XCTAssertEqual(Store.state(forContextVersion: "0.2.0"),
                       .updateAvailable(current: "0.2.0", target: "4.3.0"))
        XCTAssertEqual(Store.state(forContextVersion: nil), .unknown)
        XCTAssertEqual(Store.state(forContextVersion: "unknown"), .unknown)
        XCTAssertTrue(OneDayPluginSpec.isBundled(" Oneday "))
        XCTAssertTrue(OneDayPluginSpec.isBundled("https://example.org/repo/plugin/oneday/"))
        XCTAssertTrue(OneDayPluginSpec.isBundled("owner/repo/plugin%2Foneday@v0.2.0"))
        XCTAssertFalse(OneDayPluginSpec.isBundled("other-plugin"))
        XCTAssertFalse(OneDayPluginSpec.isBundled("owner/repo/plugin/oneday-extra"))
    }

    func testHodieReleaseRequiresExactSHAAndNeverForcesReplacement() throws {
        let pin = String(repeating: "aB", count: 20)
        let body = try HodieReleaseInstall.body(revision: pin)
        XCTAssertEqual(body["ref"], .string(pin.lowercased()))
        XCTAssertEqual(body["identifier"], .string("yyyyymmmmm/oneday-app/plugin/oneday"))
        XCTAssertEqual(body["enable"], .bool(true))
        XCTAssertEqual(body["force"], .bool(false))
        for invalid in ["", "main", "4.3.0", String(pin.dropLast()), pin + "a", String(repeating: "z", count: 40)] {
            XCTAssertThrowsError(try HodieReleaseInstall.body(revision: invalid))
        }
    }

    func testHodieReleaseChecksConsentReloadAndActivation() throws {
        typealias Installer = HodieReleaseInstall
        let ok: [String: Any] = [
            "ok": true, "plugin_name": "oneday", "enabled": true,
            "gateway_reloaded": true, "restart_required": false,
            "activation": ["name": "oneday", "deferred": ["tools": ["oneday_computers"]]]
        ]
        func receipt(_ changes: [String: Any]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ok.merging(changes) { _, new in new })
        }
        XCTAssertNoThrow(try Installer.checkReceipt(receipt([:]), status: 200))
        let invalid: [([String: Any], Installer.Problem)] = [
            (["ok": false, "consent_required": true], .consent),
            (["ok": false, "scan_blocked": true], .blocked),
            (["enabled": false], .disabled),
            (["restart_required": true], .needsRestart),
            (["gateway_reloaded": false], .needsRestart),
            (["activation": ["load_error":"failed"]], .loadFailed),
            (["activation": NSNull()], .unconfirmed),
            (["plugin_name": "other"], .unconfirmed)
        ]
        for (changes, expected) in invalid {
            XCTAssertThrowsError(try Installer.checkReceipt(receipt(changes), status: 200)) {
                XCTAssertEqual($0 as? Installer.Problem, expected)
            }
        }
        XCTAssertThrowsError(try Installer.checkReceipt(Data("{}".utf8), status: 200))
        XCTAssertThrowsError(try Installer.checkReceipt(Data(), status: 403)) {
            XCTAssertEqual($0 as? Installer.Problem, .permission)
        }
        XCTAssertThrowsError(try Installer.checkReceipt(Data(#"{"detail":"Plugin already exists."}"#.utf8), status: 400)) {
            XCTAssertEqual($0 as? Installer.Problem, .alreadyInstalled)
        }
    }

    func testHodieReleaseConfirmsHubAndLoadedVersions() throws {
        let plugin = AgentPluginItem(name: "oneday", version: "4.3.0", enabled: true)
        let context = OneDayPluginContext(plugin: "oneday", pluginVersion: "4.3.0")
        let message = try HodieReleaseInstall.confirmedMessage(plugins: [plugin], context: context)
        XCTAssertTrue(message.contains("新会话"))
        XCTAssertThrowsError(try HodieReleaseInstall.confirmedMessage(plugins: [], context: context))
        XCTAssertThrowsError(try HodieReleaseInstall.confirmedMessage(plugins: [plugin],
            context: OneDayPluginContext(plugin: "oneday", pluginVersion: "0.2.0")))
        XCTAssertThrowsError(try HodieReleaseInstall.confirmedMessage(plugins: [
            AgentPluginItem(name: "oneday", version: "4.3.0", enabled: false)
        ], context: context))
    }

    func testLegacyContextKeepsVersionWhenUnavailableIsArray() throws {
        let json = #"{"plugin":"oneday","plugin_version":"0.2.0","unavailable":["push","push"]}"#
        let result = try JSONDecoder().decode(OneDayPluginContext.self, from: Data(json.utf8))
        XCTAssertEqual(result.unavailable, ["push":"unavailable"])
        XCTAssertEqual(OneDayPluginSetupStore.state(forContextVersion: result.pluginVersion),
                       .updateAvailable(current: "0.2.0", target: "4.3.0"))
    }

    func testInstallRefreshReplacesCachedAbsenceOnlyForMatchingServer() async {
        let client = PluginProbeClient(context: .failure(missing))
        let store = OneDayPluginSetupStore(setupClient: client)
        await store.probe(config: config)
        XCTAssertEqual(store.state, .notInstalled)
        await client.respondWithInstalledPlugin()
        await store.refreshAfterInstall(config: ServerConfig(rawInput: "https://other.test")!)
        XCTAssertEqual(store.state, .notInstalled)
        await store.refreshAfterInstall(config: config)
        XCTAssertEqual(store.state, .ready(version: "4.3.0"))
    }

    func testAvailableContextRetainsFeatureReasons() async throws {
        let json = #"{"plugin":"oneday","pluginVersion":"4.3.0","features":["feed"],"unavailable":{"push":"relay_not_configured"}}"#
        let context = try JSONDecoder().decode(OneDayPluginContext.self, from: Data(json.utf8))
        let client = PluginProbeClient(context: .success(context))
        let store = OneDayPluginSetupStore(setupClient: client)
        await store.probe(config: config)
        XCTAssertEqual(store.state, .ready(version: "4.3.0"))
        XCTAssertEqual(store.unavailableReasons, ["push":"relay_not_configured"])
        let calls = await client.hubCalls
        XCTAssertEqual(calls, 0)
    }

    func testUnknownOrForeignContextIsNotReady() async {
        let client = PluginProbeClient(context: .success(
            OneDayPluginContext(plugin: "another", pluginVersion: "1.0.0")
        ))
        let store = OneDayPluginSetupStore(setupClient: client)
        await store.probe(config: config)
        XCTAssertEqual(store.state, .unknown)
    }

    func testMissingRouteChecksNativePluginList() async {
        for enabled in [nil, false, true] as [Bool?] {
            let plugins = enabled.map { [AgentPluginItem(name: "oneday", enabled: $0)] } ?? []
            let client = PluginProbeClient(context: .failure(missing), plugins: .success(plugins))
            let store = OneDayPluginSetupStore(setupClient: client)
            await store.probe(config: config)
            switch enabled {
            case nil: XCTAssertEqual(store.state, .notInstalled)
            case false: XCTAssertEqual(store.state, .installedDisabled)
            case true:
                guard case .unreachable = store.state else { return XCTFail("Enabled plugin with no route") }
            }
        }
    }

    func testUnavailableHubAndAccessFailureDoNotSuggestReinstall() async {
        let client = PluginProbeClient(context: .failure(missing), plugins: .failure(missing))
        let store = OneDayPluginSetupStore(setupClient: client)
        await store.probe(config: config)
        XCTAssertEqual(store.state, .unknown)

        let forbidden = HermesError.unexpectedStatus(endpoint: "context", status: 403)
        let denied = PluginProbeClient(context: .failure(forbidden))
        let other = OneDayPluginSetupStore(setupClient: denied)
        await other.probe(config: config)
        guard case .unreachable = other.state else { return XCTFail("403 must not imply absent") }
        let calls = await denied.hubCalls
        XCTAssertEqual(calls, 0)
    }

    func testUninstallConfirmsBothRouteAndPluginList() async {
        let client = PluginProbeClient(context: .failure(missing))
        let store = OneDayPluginSetupStore(setupClient: client)
        let removed = await store.uninstall(config: config)
        XCTAssertTrue(removed)
        let deletions = await client.deletions
        XCTAssertEqual(deletions, ["oneday"])
        XCTAssertEqual(store.state, .notInstalled)

        let pending = PluginProbeClient(context: .failure(missing),
            plugins: .success([AgentPluginItem(name: "oneday", enabled: false)]))
        let other = OneDayPluginSetupStore(setupClient: pending)
        let confirmed = await other.uninstall(config: config)
        XCTAssertFalse(confirmed)
        XCTAssertEqual(other.state, .installedDisabled)
    }
}

private actor PluginProbeClient: OneDayPluginSetupClient {
    private var context: Result<OneDayPluginContext, HermesError>
    private let plugins: Result<[AgentPluginItem], HermesError>
    private(set) var hubCalls = 0
    private(set) var deletions: [String] = []

    init(context: Result<OneDayPluginContext, HermesError>,
         plugins: Result<[AgentPluginItem], HermesError> = .success([])) {
        self.context = context
        self.plugins = plugins
    }

    func respondWithInstalledPlugin() {
        context = .success(OneDayPluginContext(plugin: "oneday", pluginVersion: "4.3.0"))
    }

    func oneDayPluginContext(config: ServerConfig) async throws -> OneDayPluginContext {
        try context.get()
    }

    func pluginsHub(config: ServerConfig) async throws -> [AgentPluginItem] {
        hubCalls += 1
        return try plugins.get()
    }

    func deleteAgentPlugin(config: ServerConfig, name: String) async throws {
        deletions.append(name)
    }
}
