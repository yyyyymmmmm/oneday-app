import XCTest
import OneDayCore
@testable import OneDayApp

/// OneDay 插件代装钉测（治本·插件安装线 B）：状态判定、
/// 失败文案映射、四步流程全走注入假响应，不碰真服。
@MainActor
final class OneDayPluginSetupTests: XCTestCase {

    private var config: ServerConfig {
        ServerConfig(rawInput: "https://a.test")!
    }

    private func notFound() -> HermesError {
        .unexpectedStatus(endpoint: "接口", status: 404)
    }

    private func context(_ version: String) -> OneDayPluginContext {
        OneDayPluginContext(plugin: "oneday", pluginVersion: version)
    }

    private func hubItem(enabled: Bool, version: String = "0.2.0") -> AgentPluginItem {
        AgentPluginItem(name: "oneday", version: version, enabled: enabled)
    }

    private func makeStore(
        _ client: FakePluginSetupClient, attempts: Int = 3
    ) -> OneDayPluginSetupStore {
        OneDayPluginSetupStore(setupClient: client, verifyAttempts: attempts)
    }

    // MARK: - 版本与状态判定（纯逻辑）

    func testVersionCompare() {
        XCTAssertEqual(OneDayPluginSetupStore.compareVersion("0.2.0", to: "0.2.0"), 0)
        XCTAssertEqual(OneDayPluginSetupStore.compareVersion("0.2", to: "0.2.0"), 0)
        XCTAssertEqual(OneDayPluginSetupStore.compareVersion("v0.2.0", to: "0.2.0"), 0)
        XCTAssertEqual(OneDayPluginSetupStore.compareVersion("0.1.9", to: "0.2.0"), -1)
        XCTAssertEqual(OneDayPluginSetupStore.compareVersion("0.10.0", to: "0.2.0"), 1)
        XCTAssertEqual(OneDayPluginSetupStore.compareVersion("1.0.0-beta", to: "0.2.0"), 1)
    }

    func testStateForContextVersion() {
        XCTAssertEqual(
            OneDayPluginSetupStore.state(forContextVersion: "0.2.0"),
            .ready(version: "0.2.0")
        )
        XCTAssertEqual(
            OneDayPluginSetupStore.state(forContextVersion: "0.3.1"),
            .ready(version: "0.3.1")
        )
        XCTAssertEqual(
            OneDayPluginSetupStore.state(forContextVersion: "0.1.0"),
            .updateAvailable(current: "0.1.0", target: "0.2.0")
        )
        XCTAssertEqual(OneDayPluginSetupStore.state(forContextVersion: nil), .unknown)
        XCTAssertEqual(OneDayPluginSetupStore.state(forContextVersion: ""), .unknown)
    }

    func testContextDecoding() throws {
        let data = Data(#"{"plugin":"oneday","pluginVersion":"0.2.0","features":["feed"],"unavailable":{}}"#.utf8)
        let decoded = try JSONDecoder().decode(OneDayPluginContext.self, from: data)
        XCTAssertEqual(decoded.pluginVersion, "0.2.0")
        XCTAssertEqual(decoded.features, ["feed"])
        XCTAssertEqual(decoded.unavailable, [:])

        let fallback = Data(#"{"version":"0.1.0"}"#.utf8)
        let decodedFallback = try JSONDecoder().decode(OneDayPluginContext.self, from: fallback)
        XCTAssertEqual(decodedFallback.pluginVersion, "0.1.0")
    }

    /// 真服形态钉测（plugin/oneday/core.py
    /// context()）：unavailable 是功能→原因码字典，
    /// push 中继未配时回 {"push":"relay_not_configured"}
    /// ——旧 [String] 解码在此必炸、整份 context 丢失。
    /// 解完须消费：probe 后 store 呈现原因一行
    func testContextUnavailableDictDecodesAndPresentsReason() async throws {
        let data = Data(#"{"plugin":"oneday","pluginVersion":"0.2.0","features":["feed","ideas"],"unavailable":{"push":"relay_not_configured"}}"#.utf8)
        let decoded = try JSONDecoder().decode(OneDayPluginContext.self, from: data)
        XCTAssertEqual(decoded.unavailable, ["push": "relay_not_configured"])
        XCTAssertEqual(decoded.features, ["feed", "ideas"])

        let client = FakePluginSetupClient()
        client.contextResults = [.success(decoded)]
        let store = makeStore(client)
        await store.probe(config: config)
        XCTAssertEqual(store.state, .ready(version: "0.2.0"))
        XCTAssertEqual(
            store.unavailableReasons, ["push": "relay_not_configured"])
        let summary = try XCTUnwrap(store.unavailableSummary)
        XCTAssertTrue(summary.contains("推送"), summary)
        XCTAssertTrue(summary.contains("中继"), summary)
    }

    func testSpecConstants() {
        XCTAssertEqual(OneDayPluginSpec.identifier, "yyyyymmmmm/oneday-app/plugin/oneday")
        XCTAssertEqual(OneDayPluginSpec.pluginName, "oneday")
        XCTAssertEqual(OneDayPluginSpec.targetVersion, "0.2.0")
    }

    // MARK: - 失败映射（纯逻辑）

    func testFailureKindMapping() {
        typealias Store = OneDayPluginSetupStore
        XCTAssertEqual(
            Store.failureKind(
                for: HermesError.serverError(endpoint: "安装插件", status: 400, code: "plugin_scan_rejected"),
                operation: .install
            ),
            .scanRejected
        )
        XCTAssertEqual(
            Store.failureKind(
                for: HermesError.unexpectedStatus(endpoint: "安装插件", status: 403),
                operation: .install
            ),
            .noPermission
        )
        XCTAssertEqual(
            Store.failureKind(
                for: HermesError.serverError(endpoint: "安装插件", status: 502, code: "clone_failed"),
                operation: .install
            ),
            .sourceUnreachable
        )
        XCTAssertEqual(
            Store.failureKind(
                for: HermesError.unexpectedStatus(endpoint: "安装插件", status: 404),
                operation: .install
            ),
            .sourceUnreachable
        )
        XCTAssertEqual(
            Store.failureKind(
                for: HermesError.unexpectedStatus(endpoint: "插件中心", status: 501),
                operation: .probe
            ),
            .hermesTooOld
        )
        XCTAssertEqual(
            Store.failureKind(for: HermesError.unreachable("连不上"), operation: .probe),
            .network
        )
        XCTAssertEqual(
            Store.failureKind(for: HermesError.transientNetwork, operation: .install),
            .network
        )
        XCTAssertEqual(
            Store.failureKind(for: HermesError.sessionExpired, operation: .install),
            .noPermission
        )
        XCTAssertEqual(
            Store.failureKind(
                for: HermesError.unexpectedStatus(endpoint: "安装插件", status: 500),
                operation: .install
            ),
            .generic
        )
    }

    func testFailureCopyAllKinds() {
        let kinds: [OneDayPluginFailureKind] = [
            .sourceUnreachable, .hermesTooOld, .noPermission,
            .scanRejected, .unconfirmed, .restartSlow, .network, .generic,
        ]
        for kind in kinds {
            let failure = OneDayPluginSetupStore.failure(kind: kind, detail: "真因原文")
            XCTAssertFalse(failure.title.isEmpty, "\(kind) 缺标题")
            XCTAssertFalse(failure.message.isEmpty, "\(kind) 缺人话")
            XCTAssertFalse(failure.actionTitle.isEmpty, "\(kind) 缺出路按钮")
            XCTAssertEqual(failure.detail, "真因原文", "\(kind) 吞了真因")
        }
        // 逐情形标题互不相同，用户一眼分得清是哪种失败。
        let titles = Set(kinds.map {
            OneDayPluginSetupStore.failure(kind: $0, detail: nil).title
        })
        XCTAssertEqual(titles.count, kinds.count)
    }

    /// 2026-12-12 NAS 真服代装实测原文：服务端 400 detail
    /// 是英文句子、无结构化码。插件变更口须保留原文，
    /// 失败分型才判得出 sourceUnreachable 而非 generic。
    func testRealServerDetailSentenceMapsToSourceUnreachable() {
        let body = Data(
            #"{"detail":"Plugin subdirectory 'plugin/oneday' does not exist in the repository."}"#
                .utf8
        )
        let error = HermesClient.pluginMutationError(
            endpoint: "安装插件", status: 400, data: body
        )
        XCTAssertEqual(
            OneDayPluginSetupStore.failureKind(for: error, operation: .install),
            .sourceUnreachable
        )
        XCTAssertTrue(
            OneDayPluginSetupStore.detail(for: error)
                .contains("does not exist in the repository")
        )
        XCTAssertFalse(OneDayPluginSetupStore.looksAlreadyInstalled(error))
    }

    func testDetailPreservesStatusAndCode() {
        let detail = OneDayPluginSetupStore.detail(
            for: HermesError.serverError(endpoint: "安装插件", status: 400, code: "scan_blocked")
        )
        XCTAssertTrue(detail.contains("400"))
        XCTAssertTrue(detail.contains("scan_blocked"))
    }

    // MARK: - probe 分流

    func testProbeReadyAndUpdateAvailable() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.success(context("0.2.0"))]
        let store = makeStore(client)
        await store.probe(config: config)
        XCTAssertEqual(store.state, .ready(version: "0.2.0"))
        XCTAssertEqual(store.phase, .idle)
        XCTAssertNil(store.failure)

        client.contextResults = [.success(context("0.1.0"))]
        await store.probe(config: config)
        XCTAssertEqual(
            store.state,
            .updateAvailable(current: "0.1.0", target: "0.2.0")
        )
    }

    func testProbeNotInstalledVsDisabled() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.failure(notFound())]
        client.hubResults = [.success([])]
        let store = makeStore(client)
        await store.probe(config: config)
        XCTAssertEqual(store.state, .notInstalled)
        XCTAssertNil(store.failure)

        client.contextResults = [.failure(notFound())]
        client.hubResults = [.success([hubItem(enabled: false)])]
        await store.probe(config: config)
        XCTAssertEqual(store.state, .installedDisabled)
        XCTAssertNil(store.failure)
    }

    func testProbeEnabledButRouteMissingIsRestartSlow() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.failure(notFound())]
        client.hubResults = [.success([hubItem(enabled: true)])]
        let store = makeStore(client)
        await store.probe(config: config)
        guard case .unreachable = store.state else {
            return XCTFail("已启用未生效应判 unreachable，实得 \(store.state)")
        }
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .restartSlow, detail: nil).title
        )
    }

    func testProbeOldHermesAndNetworkAndPermission() async {
        let client = FakePluginSetupClient()
        let store = makeStore(client)

        client.contextResults = [.failure(notFound())]
        client.hubResults = [.failure(notFound())]
        await store.probe(config: config)
        XCTAssertEqual(store.state, .unknown)
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .hermesTooOld, detail: nil).title
        )

        client.contextResults = [.failure(HermesError.unreachable("连不上"))]
        await store.probe(config: config)
        guard case .unreachable = store.state else {
            return XCTFail("网络失败应判 unreachable，实得 \(store.state)")
        }
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .network, detail: nil).title
        )

        client.contextResults = [
            .failure(HermesError.unexpectedStatus(endpoint: "接口", status: 401))
        ]
        await store.probe(config: config)
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .noPermission, detail: nil).title
        )
    }

    // MARK: - install 四步

    func testInstallHappyPath() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.failure(notFound()), .success(context("0.2.0"))]
        client.hubResults = [.success([]), .success([hubItem(enabled: true)])]
        let store = makeStore(client)
        await store.install(config: config)
        XCTAssertEqual(store.phase, .done)
        XCTAssertEqual(store.state, .ready(version: "0.2.0"))
        XCTAssertNil(store.failure)
        XCTAssertEqual(client.installIdentifiers, [OneDayPluginSpec.identifier])
    }

    func testInstallAlreadyReadySkipsInstall() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.success(context("0.2.0"))]
        let store = makeStore(client)
        await store.install(config: config)
        XCTAssertEqual(store.phase, .done)
        XCTAssertTrue(client.installIdentifiers.isEmpty)
    }

    func testInstallDisabledOnlyEnables() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.failure(notFound()), .success(context("0.2.0"))]
        client.hubResults = [
            .success([hubItem(enabled: false)]),
            .success([hubItem(enabled: true)]),
        ]
        let store = makeStore(client)
        await store.install(config: config)
        XCTAssertEqual(store.phase, .done)
        XCTAssertTrue(client.installIdentifiers.isEmpty)
        XCTAssertEqual(client.enableCalls, ["oneday"])
    }

    func testInstallSourceFailureKeepsCauseAndState() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.failure(notFound()), .failure(notFound())]
        client.hubResults = [.success([]), .success([])]
        client.installError = HermesError.serverError(
            endpoint: "安装插件", status: 502, code: "clone_failed"
        )
        let store = makeStore(client)
        await store.install(config: config)
        XCTAssertEqual(store.phase, .failed)
        XCTAssertEqual(store.state, .notInstalled)
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .sourceUnreachable, detail: nil).title
        )
        XCTAssertTrue(store.failure?.detail?.contains("clone_failed") ?? false)
    }

    func testInstallRestartSlowIsRetryableFailure() async {
        let client = FakePluginSetupClient()
        client.contextResults = [
            .failure(notFound()), .failure(notFound()),
            .failure(notFound()), .failure(notFound()),
        ]
        client.hubResults = [.success([])]
        let store = makeStore(client)
        await store.install(config: config)
        XCTAssertEqual(store.phase, .failed)
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .restartSlow, detail: nil).title
        )
        XCTAssertFalse(store.failure?.actionTitle.isEmpty ?? true)
    }

    func testInstallUnconfirmedWhenVersionStaysOld() async {
        let client = FakePluginSetupClient()
        client.contextResults = [
            .success(context("0.1.0")), .success(context("0.1.0")),
            .success(context("0.1.0")), .success(context("0.1.0")),
        ]
        let store = makeStore(client)
        await store.install(config: config)
        XCTAssertEqual(store.phase, .failed)
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .unconfirmed, detail: nil).title
        )
        XCTAssertTrue(store.failure?.detail?.contains("0.1.0") ?? false)
    }

    func testInstallUnconfirmedWhenHubDoesNotConfirm() async {
        let client = FakePluginSetupClient()
        client.contextResults = [
            .failure(notFound()), .success(context("0.2.0")),
            .success(context("0.2.0")), .success(context("0.2.0")),
        ]
        client.hubResults = [
            .success([]), .success([]), .success([]), .success([]),
        ]
        let store = makeStore(client)
        await store.install(config: config)
        XCTAssertEqual(store.phase, .failed)
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .unconfirmed, detail: nil).title
        )
    }

    // MARK: - update / enableExisting / uninstall

    func testUpdateFallsBackToNativeUpdateWhenAlreadyExists() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.success(context("0.1.0")), .success(context("0.2.0"))]
        client.hubResults = [.success([hubItem(enabled: true)])]
        client.installError = HermesError.serverError(
            endpoint: "安装插件", status: 409, code: "already_exists"
        )
        let store = makeStore(client)
        await store.update(config: config)
        XCTAssertEqual(store.phase, .done)
        XCTAssertEqual(store.state, .ready(version: "0.2.0"))
        XCTAssertEqual(client.updateCalls, ["oneday"])
    }

    func testEnableExistingHappyAndPermissionFailure() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.success(context("0.2.0"))]
        client.hubResults = [.success([hubItem(enabled: true)])]
        let store = makeStore(client)
        await store.enableExisting(config: config)
        XCTAssertEqual(store.phase, .done)
        XCTAssertEqual(client.enableCalls, ["oneday"])

        client.enableError = HermesError.unexpectedStatus(
            endpoint: "插件开关", status: 403
        )
        client.contextResults = [.failure(notFound())]
        client.hubResults = [.success([hubItem(enabled: false)])]
        await store.enableExisting(config: config)
        XCTAssertEqual(store.phase, .failed)
        XCTAssertEqual(store.state, .installedDisabled)
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .noPermission, detail: nil).title
        )
    }

    func testUninstallReturnsToNotInstalled() async {
        let client = FakePluginSetupClient()
        client.contextResults = [.failure(notFound()), .failure(notFound())]
        client.hubResults = [.success([])]
        let store = makeStore(client)
        await store.uninstall(config: config)
        XCTAssertEqual(store.phase, .done)
        XCTAssertEqual(store.state, .notInstalled)
        XCTAssertEqual(client.deleteCalls, ["oneday"])
    }

    func testUninstallStillRespondingIsRestartSlow() async {
        let client = FakePluginSetupClient()
        client.contextResults = [
            .success(context("0.2.0")), .success(context("0.2.0")),
            .success(context("0.2.0")),
        ]
        let store = makeStore(client)
        await store.uninstall(config: config)
        XCTAssertEqual(store.phase, .failed)
        XCTAssertEqual(
            store.failure?.title,
            OneDayPluginSetupStore.failure(kind: .restartSlow, detail: nil).title
        )
    }
}

/// 脚本化假客户端：context/hub 按队列回放，写动作可注入
/// 错误并记录调用。队列耗尽即抛 generic，防假绿。
final class FakePluginSetupClient: OneDayPluginSetupClient, @unchecked Sendable {
    private let lock = NSLock()
    var contextResults: [Result<OneDayPluginContext, Error>] = []
    var hubResults: [Result<[AgentPluginItem], Error>] = []
    var installError: Error?
    var enableError: Error?
    var updateError: Error?
    var deleteError: Error?
    private(set) var installIdentifiers: [String?] = []
    private(set) var enableCalls: [String] = []
    private(set) var updateCalls: [String] = []
    private(set) var deleteCalls: [String] = []

    func oneDayPluginContext(config: ServerConfig) async throws -> OneDayPluginContext {
        let result: Result<OneDayPluginContext, Error>? = lock.withLock {
            contextResults.isEmpty ? nil : contextResults.removeFirst()
        }
        guard let result else {
            throw HermesError.unexpectedStatus(endpoint: "假客户端", status: 500)
        }
        return try result.get()
    }

    func pluginsHub(config: ServerConfig) async throws -> [AgentPluginItem] {
        let result: Result<[AgentPluginItem], Error>? = lock.withLock {
            hubResults.isEmpty ? nil : hubResults.removeFirst()
        }
        guard let result else {
            throw HermesError.unexpectedStatus(endpoint: "假客户端", status: 500)
        }
        return try result.get()
    }

    func installAgentPlugin(
        config: ServerConfig, identifier: String?, catalogName: String?, enable: Bool
    ) async throws {
        lock.withLock { installIdentifiers.append(identifier) }
        if let installError { throw installError }
    }

    func setAgentPluginEnabled(
        config: ServerConfig, name: String, enabled: Bool
    ) async throws {
        lock.withLock { enableCalls.append(name) }
        if let enableError { throw enableError }
    }

    func updateAgentPlugin(config: ServerConfig, name: String) async throws {
        lock.withLock { updateCalls.append(name) }
        if let updateError { throw updateError }
    }

    func deleteAgentPlugin(config: ServerConfig, name: String) async throws {
        lock.withLock { deleteCalls.append(name) }
        if let deleteError { throw deleteError }
    }
}
