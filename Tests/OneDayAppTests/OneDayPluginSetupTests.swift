import XCTest
import OneDayCore
@testable import OneDayApp

@MainActor
final class OneDayPluginSetupTests: XCTestCase {
    private var config: ServerConfig { ServerConfig(rawInput: "https://a.test")! }
    private var missing: HermesError { .unexpectedStatus(endpoint: "context", status: 404) }

    func testVersionAndBundleRecognition() {
        typealias Store = OneDayPluginSetupStore
        XCTAssertEqual(Store.compareVersion("v0.3", to: "0.3.0"), 0)
        XCTAssertEqual(Store.compareVersion("0.10.0", to: "0.3.0"), 1)
        XCTAssertEqual(Store.state(forContextVersion: "0.3.0"), .ready(version: "0.3.0"))
        XCTAssertEqual(Store.state(forContextVersion: "0.2.0"),
                       .updateAvailable(current: "0.2.0", target: "0.3.0"))
        XCTAssertEqual(Store.state(forContextVersion: nil), .unknown)
        XCTAssertEqual(Store.state(forContextVersion: "unknown"), .unknown)
        XCTAssertTrue(OneDayPluginSpec.isBundled(" Oneday "))
        XCTAssertTrue(OneDayPluginSpec.isBundled("https://example.org/repo/plugin/oneday/"))
        XCTAssertTrue(OneDayPluginSpec.isBundled("owner/repo/plugin%2Foneday@v0.2.0"))
        XCTAssertFalse(OneDayPluginSpec.isBundled("other-plugin"))
        XCTAssertFalse(OneDayPluginSpec.isBundled("owner/repo/plugin/oneday-extra"))
    }

    func testAvailableContextRetainsFeatureReasons() async throws {
        let json = #"{"plugin":"oneday","pluginVersion":"0.3.0","features":["feed"],"unavailable":{"push":"relay_not_configured"}}"#
        let context = try JSONDecoder().decode(OneDayPluginContext.self, from: Data(json.utf8))
        let client = PluginProbeClient(context: .success(context))
        let store = OneDayPluginSetupStore(setupClient: client)
        await store.probe(config: config)
        XCTAssertEqual(store.state, .ready(version: "0.3.0"))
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
    private let context: Result<OneDayPluginContext, HermesError>
    private let plugins: Result<[AgentPluginItem], HermesError>
    private(set) var hubCalls = 0
    private(set) var deletions: [String] = []

    init(context: Result<OneDayPluginContext, HermesError>,
         plugins: Result<[AgentPluginItem], HermesError> = .success([])) {
        self.context = context
        self.plugins = plugins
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
