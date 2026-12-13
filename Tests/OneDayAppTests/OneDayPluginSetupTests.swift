import XCTest
import OneDayCore
@testable import OneDayApp

@MainActor
final class OneDayPluginSetupTests: XCTestCase {
    private var config: ServerConfig { ServerConfig(rawInput: "https://a.test")! }
    private var missing: HermesError { .unexpectedStatus(endpoint: "context", status: 404) }

    func testHodiePluginRouteSegmentsAndPrefix() throws {
        typealias Routes = HodiePluginRoutes
        XCTAssertTrue(Routes.contains(path: Routes.status.path))
        XCTAssertFalse(Routes.contains(path: "/api/plugins/oneday-other/status"))
        XCTAssertFalse(Routes.contains(path: "/api/plugins/kanban/status"))
        XCTAssertEqual(Routes.feedUnit(12).path, "/api/plugins/oneday/feed/units/12")
        XCTAssertEqual(Routes.deleteIdea(23).method, "DELETE")
        let file = String(repeating: "a", count: 64)
        XCTAssertEqual(try Routes.fileTicket(file).path, "/api/plugins/oneday/files/catalog/\(file)/ticket")
        XCTAssertThrowsError(try Routes.hideFile("abc"))
        for id in ["", ".", "..", "../other", "a/b", "a\\b", "a%2fb", "a?x", "a#b", "a\nb"] {
            XCTAssertThrowsError(try Routes.activityRun(id))
            XCTAssertThrowsError(try Routes.deleteMemory(id))
            XCTAssertThrowsError(try Routes.deleteSSHKey(id))
            XCTAssertThrowsError(try Routes.claimDeviceRequest(id))
        }
        for base in ["https://example.org/profile", "https://example.org:9119/profile"] {
            let target = try XCTUnwrap(ServerConfig(rawInput: base))
            let url = target.endpoint(try Routes.activityRun("plugin:测试 状态").path)
            XCTAssertEqual(url.lastPathComponent, "plugin:测试 状态")
            XCTAssertFalse(url.absoluteString.contains("%25"))
        }
    }

    func testVersionAndBundleRecognition() {
        typealias Store = OneDayPluginSetupStore
        XCTAssertEqual(Store.compareVersion("v4.3", to: "4.3.1"), -1)
        XCTAssertEqual(Store.compareVersion("4.10.0", to: "4.3.1"), 1)
        XCTAssertEqual(Store.state(forContextVersion: "4.3.1"), .updateAvailable(current: "4.3.1", target: "4.3.2"))
        XCTAssertEqual(Store.state(forContextVersion: "4.3.2"), .ready(version: "4.3.2"))
        XCTAssertEqual(Store.state(forContextVersion: "0.2.0"),
                       .updateAvailable(current: "0.2.0", target: "4.3.2"))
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
        for invalid in ["", "main", "4.3.1", String(pin.dropLast()), pin + "a", String(repeating: "z", count: 40)] {
            XCTAssertThrowsError(try HodieReleaseInstall.body(revision: invalid))
        }
    }

    func testManagementToolsRequiredOnlyAfterUpgrade() {
        let basic: Set<String> = ["oneday_post_card", "oneday_deliver_file"]
        let required = basic.union(["oneday_feed_manage", "oneday_idea_manage"])
        XCTAssertEqual(HodiePluginStatus.requiredChatTools(version: "4.3.0"), basic)
        XCTAssertEqual(HodiePluginStatus.requiredChatTools(version: "4.3.1"), required)
        XCTAssertEqual(HodiePluginStatus.requiredChatTools(version: "4.4.0"), required)
    }

    // An iPhone cannot read the checkout on the build Mac. Exercise the real ZIP,
    // release and upgrade parsers in memory. verify-kit-zip.py checks the shipped files.
    private func upgradeFixture() throws -> (HodieKitManifest, Data) {
        let version = OneDayPluginSpec.targetVersion
        let entries = [
            ("README.md", "# Hodie v\(version)\n"),
            ("install-to-hermes.sh", "#!/bin/sh\nexit 1\n"),
            ("plugin/oneday/plugin.yaml", "name: oneday\nversion: \"\(version)\"\n"),
            ("plugin/oneday/__init__.py", "# fixture\n"),
            ("plugin/oneday/dashboard/plugin_api.py", "# fixture\n"),
            ("skills/claude-chat-cards/SKILL.md", "name: Cards\n"),
            ("config-templates/core-skills.txt", "claude-chat-cards\n")
        ]
        // STORE records and central directory, including valid CRCs.
        func le<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        var archive = Data(), directory = Data()
        for (path, content) in entries {
            let name = Data(path.utf8), body = Data(content.utf8)
            var crc = UInt32.max
            for byte in body {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320) }
            }
            let offset = le(UInt32(archive.count)), size = le(UInt32(body.count))
            var header = le(UInt16(20)) + Data(repeating: 0, count: 8)
            header += le(~crc) + size + size + le(UInt16(name.count)) + le(UInt16(0))
            archive += le(UInt32(0x04034b50)) + header + name + body
            directory += le(UInt32(0x02014b50)) + le(UInt16(20)) + header
            directory += Data(repeating: 0, count: 10) + offset + name
        }
        let offset = le(UInt32(archive.count)), count = le(UInt16(entries.count))
        archive += directory + le(UInt32(0x06054b50)) + le(UInt32(0))
        archive += count + count + le(UInt32(directory.count)) + offset + le(UInt16(0))
        let manifest: [String: Any] = [
            "schema": 1, "product": "Hodie", "version": version, "file": "hodie-kit-cn-v\(version).zip",
            "size": archive.count, "sha256": HodieKitManifest.digest(archive),
            "plugin": ["id": "oneday", "version": version, "revision": String(repeating: "ab", count: 20)],
            "skills": 1, "coreSkills": 1, "scheduledTasks": 0
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest)
        return (try JSONDecoder().decode(HodieKitManifest.self, from: data), archive)
    }

    func testUpgradeRequiresVerifiedOfficialReleaseAndMatchingPriorPin() throws {
        typealias Upgrade = HodieReleaseInstall.Upgrade
        let (manifest, bytes) = try upgradeFixture()
        var tampered = bytes
        tampered[0] ^= 1
        XCTAssertThrowsError(try manifest.verifiedPackage(tampered))
        let official = try manifest.verifiedPackage(bytes)
        let local = try QuickDeployKitPackage.parse(archiveData: bytes, sourceName: manifest.file)
        let previous: [String: Any] = ["source": Upgrade.source, "revision": Upgrade.previousRevision, "pinned": true]
        func candidate(_ changes: [String: Any] = [:], installed: String = "4.3.0", verified: Bool = true,
                       package: QuickDeployKitPackage? = nil) throws -> Upgrade? {
            let metadata = try JSONSerialization.data(withJSONObject: [
                "oneday": previous.merging(changes) { _, next in next }
            ])
            return Upgrade(home: "/profile", installed: installed, metadata: metadata,
                           kit: package ?? official, official: verified)
        }

        let upgrade = try XCTUnwrap(candidate())
        let replacement = try HodieReleaseInstall.body(revision: upgrade.revision, upgrade: upgrade)
        XCTAssertEqual(replacement["force"], .bool(true))
        XCTAssertEqual(replacement["ref"], .string(try XCTUnwrap(official.pluginRevision)))
        XCTAssertThrowsError(try HodieReleaseInstall.body(revision: Upgrade.previousRevision, upgrade: upgrade))
        XCTAssertNil(try candidate(package: local))
        XCTAssertNil(try candidate(verified: false))
        XCTAssertNil(try candidate(installed: "4.3.1"))
        for revision in ["26a8dc67db13b63495eb4eef4cb62608ce15fefc", "7ccd7dadf707a0ac09eba4e547fcf76a55eb7114"] {
            let upgrade = try XCTUnwrap(candidate(["revision": revision], installed: "4.3.1"))
            XCTAssertEqual(upgrade.installedVersion, "4.3.1")
            XCTAssertEqual(upgrade.installedRevision, revision)
            XCTAssertFalse(Upgrade.unchanged(["custom.py": "altered"], version: "4.3.1", revision: revision))
        }
        XCTAssertNil(try candidate(installed: "4.2.0"))
        XCTAssertNil(try candidate(["revision": String(repeating: "f", count: 40)]))
        XCTAssertNil(try candidate(["source": "https://example.org/yyyyymmmmm/oneday-app.git#plugin/oneday"]))
        XCTAssertNil(try candidate(["source": Upgrade.source + "-extra"]))
        XCTAssertNil(try candidate(["pinned": false]))
        XCTAssertNil(try candidate(["pinned": "true"]))
        XCTAssertFalse(Upgrade.matches(Data("{}".utf8), revision: Upgrade.previousRevision))
        var hashes = Dictionary(uniqueKeysWithValues: Upgrade.previousFiles.map { ($0, "different") })
        XCTAssertFalse(Upgrade.unchanged(hashes))
        hashes["custom.py"] = "custom"
        XCTAssertFalse(Upgrade.unchanged(hashes))
    }

    func testUpgradePreflightRejectsSecurityFindingsAndAmbiguousErrors() throws {
        typealias Installer = HodieReleaseInstall
        let collision = "Plugin 'oneday' already exists. Use force reinstall or run `hermes plugins update oneday`."
        let cases: [(Int, [String: Any], Installer.Problem)] = [
            (400, ["detail": collision], .alreadyInstalled),
            (500, ["detail": collision], .rejected),
            (400, ["detail": collision, "scan_blocked": true, "scan_verdict": "dangerous"], .blocked),
            (400, ["detail": collision, "scan_verdict": "caution"], .caution),
            (400, ["detail": collision, "consent_required": true], .consent),
            (400, ["detail": "Plugin 'other' already exists."], .rejected),
            (400, ["detail": "Security scan blocked plugin install: caution. " + collision], .caution),
            (400, ["detail": "Security scan blocked plugin install: dangerous. " + collision], .blocked),
            (200, ["ok": false, "scan_blocked": true, "scan_verdict": "caution"], .caution),
            (200, ["ok": false, "scan_blocked": true, "scan_verdict": "dangerous"], .blocked)
        ]
        for (status, object, expected) in cases {
            let bytes = try JSONSerialization.data(withJSONObject: object)
            XCTAssertThrowsError(try Installer.checkReceipt(bytes, status: status)) {
                XCTAssertEqual($0 as? Installer.Problem, expected)
            }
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
        let plugin = AgentPluginItem(name: "oneday", version: "4.3.2", enabled: true)
        let context = OneDayPluginContext(plugin: "oneday", pluginVersion: "4.3.2")
        let message = try HodieReleaseInstall.confirmedMessage(plugins: [plugin], context: context)
        XCTAssertTrue(message.contains("新会话"))
        XCTAssertThrowsError(try HodieReleaseInstall.confirmedMessage(plugins: [], context: context))
        XCTAssertThrowsError(try HodieReleaseInstall.confirmedMessage(plugins: [plugin],
            context: OneDayPluginContext(plugin: "oneday", pluginVersion: "0.2.0")))
        XCTAssertThrowsError(try HodieReleaseInstall.confirmedMessage(plugins: [
            AgentPluginItem(name: "oneday", version: "4.3.2", enabled: false)
        ], context: context))
    }

    func testLegacyContextKeepsVersionWhenUnavailableIsArray() throws {
        let json = #"{"plugin":"oneday","plugin_version":"0.2.0","unavailable":["push","push"]}"#
        let result = try JSONDecoder().decode(OneDayPluginContext.self, from: Data(json.utf8))
        XCTAssertEqual(result.unavailable, ["push":"unavailable"])
        XCTAssertEqual(OneDayPluginSetupStore.state(forContextVersion: result.pluginVersion),
                       .updateAvailable(current: "0.2.0", target: "4.3.2"))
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
        XCTAssertEqual(store.state, .ready(version: "4.3.2"))
    }

    func testAvailableContextRetainsFeatureReasons() async throws {
        let json = #"{"plugin":"oneday","pluginVersion":"4.3.2","features":["feed"],"unavailable":{"push":"relay_not_configured"}}"#
        let context = try JSONDecoder().decode(OneDayPluginContext.self, from: Data(json.utf8))
        let client = PluginProbeClient(context: .success(context))
        let store = OneDayPluginSetupStore(setupClient: client)
        await store.probe(config: config)
        XCTAssertEqual(store.state, .ready(version: "4.3.2"))
        XCTAssertEqual(store.unavailableReasons, ["push":"relay_not_configured"])
        let calls = await client.hubCalls
        XCTAssertEqual(calls, 0)
    }

    func testStaleDashboardAfterUpgradeClearsOnlyDeploymentNoticeUntilRestart() async {
        let target = OneDayPluginSpec.targetVersion
        let client = PluginProbeClient(context: .success(OneDayPluginContext(
            plugin: "oneday", pluginVersion: "4.3.0", unavailable: ["push": "relay_not_configured"]
        )), plugins: .success([AgentPluginItem(name: "oneday", version: target)]))
        let store = OneDayPluginSetupStore(setupClient: client)
        let now = Date()
        var inbox = ServerUpdateInbox()
        inbox.observe("1.0.1", now: now)
        inbox.observe("1.0.2", now: now)
        let unrelated = inbox.items
        XCTAssertEqual(unrelated.count, 1)
        inbox.checkedPlugin(.updateAvailable(current: "4.3.0", target: target), target: target, now: now)
        XCTAssertEqual(inbox.items.count, 2)
        for _ in 0..<2 {
            await store.probe(config: config)
            XCTAssertEqual(store.state, .dashboardRestartRequired(installed: target, running: "4.3.0"))
            XCTAssertEqual(store.unavailableReasons, ["push": "relay_not_configured"])
            inbox.checkedPlugin(store.state, target: target, now: now)
            XCTAssertEqual(inbox.items, unrelated)
        }
        await client.respondWithInstalledPlugin()
        await store.probe(config: config)
        XCTAssertEqual(store.state, .ready(version: target))
        XCTAssertTrue(store.unavailableReasons.isEmpty)
        let hubCalls = await client.hubCalls
        XCTAssertEqual(hubCalls, 2)
    }

    func testOldDashboardRequiresAnUnambiguousInstalledVersionToOfferUpgrade() async {
        let old = AgentPluginItem(name: "oneday", version: "4.3.0")
        let newer = AgentPluginItem(name: "oneday", version: "4.4.0")
        let current = OneDayPluginSpec.targetVersion
        let cases: [([AgentPluginItem], OneDayPluginState)] = [
            ([old], .updateAvailable(current: "4.3.0", target: current)),
            ([newer], .dashboardRestartRequired(installed: "4.4.0", running: "4.3.0")),
            ([AgentPluginItem(name: "oneday", version: current, enabled: false)], .installedDisabled),
            ([AgentPluginItem(name: "oneday", version: "unknown")], .unknown),
            ([AgentPluginItem(name: "other", version: current)], .unknown),
            ([old, newer], .unknown),
            ([], .unknown)
        ]
        for (plugins, expected) in cases {
            let client = PluginProbeClient(context: .success(OneDayPluginContext(
                plugin: "oneday", pluginVersion: "4.3.0")), plugins: .success(plugins))
            let store = OneDayPluginSetupStore(setupClient: client)
            await store.probe(config: config)
            XCTAssertEqual(store.state, expected)
            let hubCalls = await client.hubCalls
            XCTAssertEqual(hubCalls, 1)
        }
    }

    func testInaccessibleHubCannotConfirmUpgradeOrCompletionForAnOldDashboard() async {
        for error in [missing, .unexpectedStatus(endpoint: "hub", status: 403)] {
            let client = PluginProbeClient(context: .success(OneDayPluginContext(
                plugin: "oneday", pluginVersion: "4.3.0")), plugins: .failure(error))
            let store = OneDayPluginSetupStore(setupClient: client)
            await store.probe(config: config)
            switch store.state {
            case .unknown, .unreachable: break
            default: XCTFail("A failed plugin inventory read must not trigger an installation prompt")
            }
            let hubCalls = await client.hubCalls
            XCTAssertEqual(hubCalls, 1)
        }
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
        context = .success(OneDayPluginContext(plugin: "oneday", pluginVersion: "4.3.2"))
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
