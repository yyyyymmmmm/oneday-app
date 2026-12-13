import XCTest
import OneDayCore
@testable import OneDayApp

/// 验证 Dashboard 清单、开关写后回读、登录恢复、详情及终端后端的独立状态。
@MainActor
final class ToolsetsStoreTests: XCTestCase {

    // MARK: - 夹具

    private func makeScript() -> ToolsetsScript {
        let script = ToolsetsScript()
        script.listResponse = ToolsetsListResponse(data: [
            ToolsetRow(
                name: "web", label: "Web", enabled: true,
                configured: true, tools: ["web_search", "web_extract"]
            ),
            ToolsetRow(
                name: "image_gen", label: "Image Generation",
                enabled: true, configured: true,
                tools: ["image_generate"]
            ),
            ToolsetRow(
                name: "video_gen", label: "Video Generation",
                enabled: false, configured: false,
                tools: ["video_generate"]
            ),
            ToolsetRow(
                name: "stt", label: "Speech to Text",
                enabled: true, configured: true,
                tools: ["transcribe"], platform: "cli", platformLabel: "CLI"
            ),
        ])
        script.backendsValue = TerminalBackends(active: "local", backends: [
            TerminalBackend(
                name: "local", label: "本机", active: true,
                status: .ready
            ),
            TerminalBackend(
                name: "ssh", label: "SSH", active: false,
                status: .ready
            ),
            TerminalBackend(
                name: "docker", label: "Docker", active: false,
                status: .needsSetup, detail: "镜像未拉取"
            ),
        ])
        return script
    }

    private func makeAppState(script: ToolsetsScript) -> AppState {
        var client = ScriptedToolsetsClient()
        client.toolsetsScript = script
        return AppState(client: client, demoMode: .connected)
    }

    private func webPanel(active: String = "tavily") -> ToolsetConfigPanel {
        ToolsetConfigPanel(
            name: "web", hasCategory: true,
            providers: [
                ToolsetProvider(
                    name: "tavily", badge: "推荐",
                    envVars: [
                        ToolsetEnvVar(
                            key: "TAVILY_API_KEY", isSet: true
                        )
                    ],
                    isActive: active == "tavily", status: "ready"
                ),
                ToolsetProvider(
                    name: "brave",
                    envVars: [
                        ToolsetEnvVar(
                            key: "BRAVE_API_KEY", isSet: false
                        )
                    ],
                    isActive: active == "brave"
                ),
            ],
            activeProvider: active
        )
    }

    private func imageCatalog(
        current: String = "dall-e-3"
    ) -> ToolsetModelCatalog {
        ToolsetModelCatalog(
            name: "image_gen", hasModels: true, provider: "openai",
            models: [
                ToolsetModelOption(id: "dall-e-3", display: "DALL·E 3"),
                ToolsetModelOption(id: "gpt-image-1"),
            ],
            current: current, defaultModel: "dall-e-3"
        )
    }

    // MARK: - 装载

    func testLoadUsesDashboardEnabledAndPlatformWithoutReadingRawConfig() async {
        let script = makeScript()
        let store = ToolsetsStore()
        await store.load(appState: makeAppState(script: script))

        guard case .ready = store.state else {
            XCTFail("应为 ready，实际 \(store.state)")
            return
        }
        XCTAssertEqual(store.list?.data.count, 4)
        XCTAssertEqual(store.list?.data.filter(\.enabled).count, 3)
        XCTAssertEqual(store.list?.row(named: "stt")?.enabled, true)
        XCTAssertEqual(store.list?.row(named: "stt")?.platformLabel, "CLI")
        XCTAssertEqual(script.listCalls, 1)
        XCTAssertEqual(script.rawConfigCalls, 0)
        XCTAssertEqual(store.backends?.active, "local")
        XCTAssertFalse(store.backendsUnread)
    }

    func testLoadUnavailableWhenNotConnected() async {
        let store = ToolsetsStore()
        let appState = AppState(
            client: ScriptedToolsetsClient(), demoMode: .connectPage
        )
        await store.load(appState: appState)
        guard case .unavailable = store.state else {
            XCTFail("未连接应为 unavailable，实际 \(store.state)")
            return
        }
        XCTAssertNil(store.list)
    }

    func testLoadFailedWhenListThrows() async {
        let script = makeScript()
        script.listResponse = nil
        let store = ToolsetsStore()
        await store.load(appState: makeAppState(script: script))
        guard case .failed = store.state else {
            XCTFail("清单抛错应为 failed，实际 \(store.state)")
            return
        }
    }

    func testUnauthorizedListRecoversOnceWithDashboardSession() async {
        let script = makeScript()
        script.loginSucceeds = true
        script.nextListError = .unexpectedStatus(endpoint: "GET /api/tools/toolsets", status: 401)
        let store = ToolsetsStore()
        await store.load(appState: makeAppState(script: script))
        guard case .ready = store.state else {
            XCTFail("Dashboard 重新登录后应恢复清单，实际 \(store.state)")
            return
        }
        XCTAssertEqual(script.loginCalls, 1)
        XCTAssertEqual(script.listCalls, 2)
        XCTAssertEqual(store.list, script.listResponse)
        XCTAssertEqual(script.rawConfigCalls, 0)
    }

    func testFailedRefreshPreservesLastDashboardRows() async {
        let script = makeScript()
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let original = store.list
        script.nextListError = .transientNetwork
        await store.load(appState: appState)
        guard case .ready = store.state else {
            XCTFail("刷新时临时断网应保留已有清单，实际 \(store.state)")
            return
        }
        XCTAssertEqual(store.list, original)
        XCTAssertNotNil(store.refreshError)
        XCTAssertEqual(script.listCalls, 2)
        await store.load(appState: appState)
        XCTAssertNil(store.refreshError)
        XCTAssertEqual(script.listCalls, 3)
    }

    func testLoadBackendsUnreadDegradesOnlyBackends() async {
        let script = makeScript()
        script.backendsValue = nil
        let store = ToolsetsStore()
        await store.load(appState: makeAppState(script: script))
        guard case .ready = store.state else {
            XCTFail("后端读不到不拖垮清单，实际 \(store.state)")
            return
        }
        XCTAssertTrue(store.backendsUnread)
        XCTAssertNil(store.backends)
        XCTAssertEqual(store.list?.data.count, 4)
    }

    // MARK: - 启停

    func testToggleNormalSetConfirmedByReadback() async {
        let script = makeScript()
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let row = store.list!.row(named: "image_gen")!
        await store.toggle(row, to: false, appState: appState)
        XCTAssertNil(store.note)
        XCTAssertEqual(
            store.list?.row(named: "image_gen")?.enabled, false
        )
        XCTAssertEqual(script.toggleCalls.count, 1)
        XCTAssertEqual(script.toggleCalls.first?.name, "image_gen")
        XCTAssertEqual(script.toggleCalls.first?.enabled, false)
        XCTAssertEqual(script.listCalls, 2)
        XCTAssertEqual(script.rawConfigCalls, 0)
    }

    func testToggleUnconfirmedLeavesProblemNote() async {
        let script = makeScript()
        script.toggleApplies = false
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let row = store.list!.row(named: "image_gen")!
        await store.toggle(row, to: false, appState: appState)
        // 回读没变：如实留问题话，清单保持服务端原样
        XCTAssertTrue(store.noteIsProblem)
        XCTAssertNotNil(store.note)
        XCTAssertEqual(
            store.list?.row(named: "image_gen")?.enabled, true
        )
    }

    func testToggleSttUsesDashboardReadbackAndKeepsPlatform() async throws {
        let script = makeScript()
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let stt = try XCTUnwrap(store.list?.row(named: "stt"))
        XCTAssertTrue(stt.enabled)
        await store.toggle(stt, to: false, appState: appState)
        XCTAssertNil(store.note)
        XCTAssertEqual(store.list?.row(named: "stt")?.enabled, false)
        XCTAssertEqual(store.list?.row(named: "stt")?.platform, "cli")
        XCTAssertEqual(store.list?.row(named: "stt")?.platformLabel, "CLI")
        XCTAssertEqual(script.listCalls, 2)
        XCTAssertEqual(script.rawConfigCalls, 0)
    }

    func testSuccessfulToggleWithFailedReadbackDoesNotChangeDisplayedValue() async throws {
        let script = makeScript()
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let row = try XCTUnwrap(store.list?.row(named: "web"))
        script.listResponse = nil
        await store.toggle(row, to: false, appState: appState)
        XCTAssertTrue(store.noteIsProblem)
        XCTAssertNotNil(store.note)
        XCTAssertEqual(store.list?.row(named: "web"), row)
        XCTAssertEqual(script.toggleCalls.count, 1)
        XCTAssertEqual(script.listCalls, 2)
        XCTAssertTrue(store.togglingNames.isEmpty)
    }

    func testBadRequestConfirmsRemovalOnlyWhenRowIsGone() async throws {
        let script = makeScript()
        script.toggleError = HermesError.fromHTTPResponse(
            endpoint: "PUT /api/tools/toolsets/web", status: 400,
            data: Data(#"{"detail":"Unknown toolset: web"}"#.utf8)
        )
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let list = try XCTUnwrap(store.list)
        let row = try XCTUnwrap(list.row(named: "web"))
        script.listResponse = ToolsetsListResponse(data: list.data.filter { $0.name != row.name })
        await store.toggle(row, to: false, appState: appState)
        XCTAssertFalse(store.noteIsProblem)
        XCTAssertNotNil(store.note)
        XCTAssertEqual(script.listCalls, 2)
        XCTAssertEqual(script.toggleCalls.count, 1)
        XCTAssertNil(store.list?.row(named: "web"))
        XCTAssertEqual(store.list?.data.count, 3)
    }

    func testBadRequestWithExistingRowIsAWriteFailure() async throws {
        let script = makeScript()
        script.toggleError = .unexpectedStatus(endpoint: "PUT /api/tools/toolsets/web", status: 400)
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let row = try XCTUnwrap(store.list?.row(named: "web"))
        await store.toggle(row, to: false, appState: appState)
        XCTAssertTrue(store.noteIsProblem)
        XCTAssertNotNil(store.note)
        XCTAssertEqual(store.list?.row(named: "web"), row)
        XCTAssertEqual(script.listCalls, 2)
        XCTAssertEqual(script.toggleCalls.count, 1)
    }

    func testBadRequestWithFailedReadbackDoesNotClaimRemoval() async throws {
        let script = makeScript()
        script.toggleError = .unexpectedStatus(endpoint: "PUT /api/tools/toolsets/web", status: 400)
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let row = try XCTUnwrap(store.list?.row(named: "web"))
        script.listResponse = nil
        await store.toggle(row, to: false, appState: appState)
        XCTAssertTrue(store.noteIsProblem)
        XCTAssertNotNil(store.note)
        XCTAssertEqual(store.list?.row(named: "web"), row)
        XCTAssertEqual(script.listCalls, 2)
        XCTAssertEqual(script.toggleCalls.count, 1)
    }

    func testToggleUnauthorizedRetriesOnceThroughDashboardLogin() async throws {
        let script = makeScript()
        script.loginSucceeds = true
        script.toggleError = .unexpectedStatus(endpoint: "PUT /api/tools/toolsets/web", status: 401)
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let row = try XCTUnwrap(store.list?.row(named: "web"))
        await store.toggle(row, to: false, appState: appState)
        XCTAssertEqual(script.loginCalls, 1)
        XCTAssertEqual(script.toggleCalls.count, 2)
        XCTAssertEqual(script.listCalls, 1)
        XCTAssertTrue(store.noteIsProblem)
        XCTAssertNotNil(store.note)
        XCTAssertEqual(store.list?.row(named: "web")?.enabled, true)
    }

    func testUnprocessableToggleIsRejectedWithoutRetryOrReload() async throws {
        let script = makeScript()
        script.toggleError = HermesError.fromHTTPResponse(
            endpoint: "PUT /api/tools/toolsets/web", status: 422,
            data: Data(#"{"detail":[{"loc":["body","enabled"],"type":"bool_parsing"}]}"#.utf8)
        )
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let row = try XCTUnwrap(store.list?.row(named: "web"))
        await store.toggle(row, to: false, appState: appState)
        XCTAssertTrue(store.noteIsProblem)
        XCTAssertNotNil(store.note)
        XCTAssertEqual(store.list?.row(named: "web"), row)
        XCTAssertEqual(script.toggleCalls.count, 1)
        XCTAssertEqual(script.listCalls, 1)
        XCTAssertEqual(script.loginCalls, 0)
    }

    // MARK: - 详情细调

    func testDetailLoadSplitsPanelAndCatalogOutcomes() async {
        let script = makeScript()
        script.panels["web"] = webPanel()
        // catalogs 故意缺席：目录一面失败不拖垮面板
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.loadDetail(name: "web", appState: appState)
        XCTAssertEqual(store.detail.panel?.activeProvider, "tavily")
        XCTAssertFalse(store.detail.panelFailed)
        XCTAssertNil(store.detail.catalog)
        XCTAssertTrue(store.detail.catalogFailed)
    }

    func testSelectProviderConfirmedByReadback() async {
        let script = makeScript()
        script.panels["web"] = webPanel()
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.loadDetail(name: "web", appState: appState)
        let brave = store.detail.panel!.provider(named: "brave")!
        await store.selectProvider(brave, appState: appState)
        XCTAssertNil(store.detailNote)
        XCTAssertEqual(store.detail.panel?.activeProvider, "brave")
    }

    func testSelectProviderUnconfirmedLeavesProblemNote() async {
        let script = makeScript()
        script.panels["web"] = webPanel()
        script.providerApplies = false
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.loadDetail(name: "web", appState: appState)
        let brave = store.detail.panel!.provider(named: "brave")!
        await store.selectProvider(brave, appState: appState)
        XCTAssertTrue(store.detailNoteIsProblem)
        XCTAssertNotNil(store.detailNote)
        XCTAssertEqual(store.detail.panel?.activeProvider, "tavily")
    }

    func testSelectModelConfirmedByReadback() async {
        let script = makeScript()
        script.catalogs["image_gen"] = imageCatalog()
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.loadDetail(name: "image_gen", appState: appState)
        let model = store.detail.catalog!.models[1]
        await store.selectModel(model, appState: appState)
        XCTAssertNil(store.detailNote)
        XCTAssertEqual(store.detail.catalog?.current, "gpt-image-1")
    }

    func testSelectModelUnconfirmedLeavesProblemNote() async {
        let script = makeScript()
        script.catalogs["image_gen"] = imageCatalog()
        script.modelApplies = false
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.loadDetail(name: "image_gen", appState: appState)
        let model = store.detail.catalog!.models[1]
        await store.selectModel(model, appState: appState)
        XCTAssertTrue(store.detailNoteIsProblem)
        XCTAssertEqual(store.detail.catalog?.current, "dall-e-3")
    }

    // MARK: - 终端后端

    func testSelectBackendConfirmedByReadback() async {
        let script = makeScript()
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let ssh = store.backends!.backend(named: "ssh")!
        await store.selectBackend(ssh, appState: appState)
        XCTAssertNil(store.note)
        XCTAssertEqual(store.backends?.active, "ssh")
        XCTAssertEqual(script.backendSelectCalls, ["ssh"])
    }

    func testSelectBackendNotReadyIsInterceptedLocally() async {
        let script = makeScript()
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let docker = store.backends!.backend(named: "docker")!
        await store.selectBackend(docker, appState: appState)
        // 未就绪：本地拦截、不发写口、active 不变
        XCTAssertTrue(store.noteIsProblem)
        XCTAssertNotNil(store.note)
        XCTAssertEqual(script.backendSelectCalls, [])
        XCTAssertEqual(store.backends?.active, "local")
    }

    func testSelectBackendUnconfirmedLeavesProblemNote() async {
        let script = makeScript()
        script.backendApplies = false
        let appState = makeAppState(script: script)
        let store = ToolsetsStore()
        await store.load(appState: appState)
        let ssh = store.backends!.backend(named: "ssh")!
        await store.selectBackend(ssh, appState: appState)
        XCTAssertTrue(store.noteIsProblem)
        XCTAssertNotNil(store.note)
        XCTAssertEqual(store.backends?.active, "local")
    }
}
