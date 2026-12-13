import OneDayCore
import XCTest
@testable import OneDayApp

/// §368 模型目录新鲜度门钉测：假客户端（Counting-
/// CatalogClient）逐口计数——三入口同 TTL 窗内触发
/// 只发一轮、并发触发单飞一轮、TTL 过期再拉、配置
/// 键变绕过 TTL、强制口必真拉、写后失效必真拉、两
/// 口全灭不落 stamp。三入口（ChatView .task／模型
/// 设置 load 冷路／聊天页重挂）在产品代码里同走
/// AppState.refreshModelCatalog 冷口，本套件以冷口
/// 连发模拟三入口同窗触发；手动三处走强制口另测。
@MainActor
final class ModelCatalogFreshnessC2Tests: XCTestCase {

    private let catalogKeys = [
        "rawConfig", "modelOptionsRaw", "modelAnalytics"
    ]

    private func makeState(
        recorder: CatalogCallRecorder, delay: Double = 0,
        failCatalog: Bool = false
    ) -> AppState {
        AppState(
            client: CountingCatalogClient(
                recorder: recorder, rawConfigDelay: delay,
                failCatalog: failCatalog
            ),
            demoMode: .connected
        )
    }

    private func assertCounts(
        _ recorder: CatalogCallRecorder,
        _ expected: [String: Int],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for key in catalogKeys {
            XCTAssertEqual(
                recorder.count(key), expected[key] ?? 0,
                "目录口 \(key) 请求数不符", file: file, line: line
            )
        }
    }

    private var oneRound: [String: Int] {
        ["rawConfig": 1, "modelOptionsRaw": 1, "modelAnalytics": 0]
    }

    func testProviderModelsAppearBeforeAnyDefaultIsAssigned() async {
        let entry = ProviderRegistry.Entry(name: "New", baseURL: "https://provider.example/v1",
                                           keyEnv: "NEW_KEY", models: ["new-model"])
        let client = CountingCatalogClient(recorder: CatalogCallRecorder(),
            configFixture: ["providers": .object(["New": ProviderRegistry.configValue(for: entry)])])
        let state = AppState(client: client, demoMode: .connected)
        await state.refreshModelCatalog()
        XCTAssertEqual(state.chatModelGroups.first { $0.title == "New" }?.choices.first?.model, "new-model")
    }

    func testRapidDefaultPicksShowLastTapAndRestoreConfirmedChoiceOnFailure() async {
        let recorder = CatalogCallRecorder()
        let state = makeState(recorder: recorder, delay: 0.01)
        let store = ModelManagementStore()
        await state.refreshModelCatalog()
        store.selectDefault(.gateway("m-a"), appState: state)
        store.selectDefault(.gateway("m-b"), appState: state)
        XCTAssertEqual(store.pendingDefault?.model, "m-b")
        for _ in 0..<100 where store.pendingDefault != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(store.pendingDefault)
        XCTAssertEqual(store.defaultAssignment?.model, "m-b")
        XCTAssertEqual(recorder.count("updateConfig"), 1)
        store.selectDefault(.gateway("missing"), appState: state)
        XCTAssertEqual(store.pendingDefault?.model, "missing")
        for _ in 0..<100 where store.pendingDefault != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(store.pendingDefault)
        XCTAssertEqual(store.defaultAssignment?.model, "m-b")
        XCTAssertNotNil(store.notice)
    }

    /// 三入口同窗连发（冷口×3）＝只发一轮 Dashboard 请求
    func testRepeatedColdTriggersWithinTTLFetchOneRound() async {
        let recorder = CatalogCallRecorder()
        let state = makeState(recorder: recorder)
        await state.refreshModelCatalog()
        await state.refreshModelCatalog()
        await state.refreshModelCatalog()
        assertCounts(recorder, oneRound)
        // 目录落值仍走原消费口径：候选＝options ∪ 用量
        // ∪ 当前（内置代理别名 只作排除）
        XCTAssertEqual(state.availableModels, ["m-a", "m-b"])
        XCTAssertEqual(state.defaultModel, "m-a")
    }

    /// 并发触发单飞：三路同时触发、应答延迟保证重叠
    /// 在飞，仍只发一轮
    func testConcurrentTriggersSingleFlightOneRound() async {
        let recorder = CatalogCallRecorder()
        let state = makeState(recorder: recorder, delay: 0.15)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask { await state.refreshModelCatalog() }
            }
        }
        assertCounts(recorder, oneRound)
    }

    func testFirstColdLoadAfterScopeResetSkipsOldRequestAndSharesNewOne() async throws {
        let recorder = CatalogCallRecorder()
        let state = makeState(recorder: recorder, delay: 0.25)
        let oldLoad = Task { await state.refreshModelCatalog() }
        for _ in 0..<100 where recorder.count("rawConfig") == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(recorder.count("rawConfig"), 1)
        XCTAssertNotNil(state.modelCatalogLoadTask)

        // 同一服务器切号时 baseString 不变。首个新入口也须拿到新目录。
        state.resetSessionScope()
        let firstOpen = Task {
            await state.refreshModelCatalog()
            return state.availableModels
        }
        await oldLoad.value
        // 旧轮收尾后又一个入口加入，应复用正在加载的新轮。
        await state.refreshModelCatalog()
        let modelsAtFirstOpen = await firstOpen.value
        XCTAssertEqual(modelsAtFirstOpen, ["m-a", "m-b"])
        XCTAssertEqual(state.modelCatalogLoadedEpoch, state.modelCatalogEpoch)
        assertCounts(recorder, ["rawConfig": 2, "modelOptionsRaw": 1])
    }

    /// TTL 内 0 请求；拨过 TTL 后再触发＝第二轮
    func testTTLExpiryFetchesAgain() async {
        let recorder = CatalogCallRecorder()
        let state = makeState(recorder: recorder)
        await state.refreshModelCatalog()
        assertCounts(recorder, oneRound)
        state.modelCatalogLoadedAt = Date(
            timeIntervalSinceNow: -AppState.modelCatalogTTL - 1
        )
        await state.refreshModelCatalog()
        assertCounts(recorder, [
            "rawConfig": 2,
            "modelOptionsRaw": 2, "modelAnalytics": 0
        ])
    }

    /// 配置键变（换服务器）绕过 TTL：TTL 内也真拉
    func testConfigKeyChangeBypassesTTL() async throws {
        let recorder = CatalogCallRecorder()
        let state = makeState(recorder: recorder)
        await state.refreshModelCatalog()
        assertCounts(recorder, oneRound)
        let other = try XCTUnwrap(
            ServerConfig(rawInput: "https://other.example.com")
        )
        try await state.connectDirect(config: other, apiKey: "k")
        await state.refreshModelCatalog()
        XCTAssertEqual(recorder.count("rawConfig"), 2)
        XCTAssertEqual(recorder.count("modelOptionsRaw"), 2)
        XCTAssertEqual(recorder.count("modelAnalytics"), 0)
        XCTAssertEqual(
            state.modelCatalogLoadedForConfig, other.baseString
        )
    }

    /// 强制口：TTL 内也真拉；拉完冷口回归 0 请求
    func testForcedRefreshBypassesTTL() async {
        let recorder = CatalogCallRecorder()
        let state = makeState(recorder: recorder)
        await state.refreshModelCatalog()
        await state.refreshModelCatalogForced()
        assertCounts(recorder, [
            "rawConfig": 2,
            "modelOptionsRaw": 2, "modelAnalytics": 0
        ])
        await state.refreshModelCatalog()
        assertCounts(recorder, [
            "rawConfig": 2,
            "modelOptionsRaw": 2, "modelAnalytics": 0
        ])
    }

    /// 写后失效：setDefaultModel 写成功后，冷口必真拉
    func testSetDefaultModelInvalidatesCatalog() async throws {
        let recorder = CatalogCallRecorder()
        let state = makeState(recorder: recorder)
        await state.refreshModelCatalog()
        try await state.setDefaultModel("m-b")
        XCTAssertEqual(state.defaultModel, "m-b")
        XCTAssertEqual(recorder.count("updateConfig"), 1)
        // 写路径自身读了一次 rawConfig（整包写回口径）
        XCTAssertEqual(recorder.count("rawConfig"), 2)
        await state.refreshModelCatalog()
        XCTAssertEqual(recorder.count("rawConfig"), 3)
        XCTAssertEqual(recorder.count("modelOptionsRaw"), 2)
        XCTAssertEqual(recorder.count("modelAnalytics"), 0)
    }

    /// 两口全灭不落 stamp：每次触发都重试（失败恢复
    /// 与修前一致），不许被 TTL 吞掉重试
    func testTotalFailureLeavesNoStampAndRetries() async {
        let recorder = CatalogCallRecorder()
        let state = makeState(recorder: recorder, failCatalog: true)
        await state.refreshModelCatalog()
        await state.refreshModelCatalog()
        XCTAssertEqual(recorder.count("rawConfig"), 2)
        XCTAssertEqual(recorder.count("modelOptionsRaw"), 2)
        XCTAssertNil(state.modelCatalogLoadedAt)
    }
}

@MainActor
final class ProviderConnectionContractTests: XCTestCase {
    func testOAuthCatalogAndDeviceApproval() throws {
        let decoder = JSONDecoder()
        let raw = #"{"providers":[{"id":"xai-oauth","name":"xAI","flow":"device_code","status":{"logged_in":true}},{"id":"cli","flow":"external","disconnectable":false,"status":{"logged_in":false}}]}"#
        let providers = try decoder.decode(OAuthProvidersListResponse.self, from: Data(raw.utf8)).providers
        XCTAssertEqual(providers.map(\.connected), [true, false])
        XCTAssertEqual(providers[1].flowType, "external")
        XCTAssertFalse(providers[1].disconnectable)
        let start = #"{"session_id":"s","verification_url":"https://example.com/device","user_code":"ABC","poll_interval":5,"expires_in":180}"#
        let pending = try decoder.decode(OAuthSessionResponse.self, from: Data(start.utf8))
        XCTAssertEqual(pending.verificationURI, "https://example.com/device")
        XCTAssertEqual(pending.pollInterval, 5)
        XCTAssertFalse(pending.connected)
        let approved = try decoder.decode(OAuthSessionResponse.self, from: Data(#"{"session_id":"s","status":"approved"}"#.utf8))
        XCTAssertTrue(approved.connected)
    }

    func testProviderIdentitySurvivesChineseNamesAndDictionaryCatalogs() {
        let id = ModelManagementStore.newEndpointID("星河")
        XCTAssertEqual(id, ModelManagementStore.newEndpointID("星河"))
        XCTAssertNotEqual(id, ModelManagementStore.newEndpointID("另一家"))
        let provider = ProviderRegistry.entries(from: .object([id: .object([
            "name": .string("星河"), "model": .string("b"),
            "models": .object(["a": .object([:]), "b": .object([:])])
        ])])).first
        XCTAssertEqual(provider?.displayName, "星河")
        XCTAssertEqual(provider?.models, ["b", "a"])
        XCTAssertEqual(provider?.id, id)
    }
}
