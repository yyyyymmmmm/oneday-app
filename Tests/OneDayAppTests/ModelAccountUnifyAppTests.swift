import OneDayCore
import XCTest
@testable import OneDayApp

/// 主聊和旁聊的模型显示、选择与迁移。演示档只使用内存，不读写宿主的模型偏好。
@MainActor
final class ModelAccountUnifyAppTests: XCTestCase {

    private func makeState() -> AppState {
        AppState(client: DemoHermesClient(), demoMode: .connected)
    }

    private func key(
        _ ids: (serverSessionID: String?, threadID: UUID?)
    ) -> String {
        AppState.sessionModelKey(
            serverSessionID: ids.serverSessionID, threadID: ids.threadID
        )
    }

    private func publishSession(
        _ state: AppState, id: String, model: String
    ) throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": id, "model": model
        ])
        let session = try JSONDecoder().decode(ServerSession.self, from: data)
        state.sessionLedger.publishVisible([session])
    }

    // MARK: - Read-time fossil rule

    func testRecentModelsUseExactVisibleRoutesInSelectionOrder() {
        let state = makeState()
        let gateway = ChatModelChoice(model: "shared", providerField: "custom")
        let direct = ChatModelChoice(model: "shared", providerField: "custom:direct")
        let old = ChatModelChoice(model: "old", providerField: "custom:direct")
        let current = ChatModelChoice(model: "current", providerField: "custom:direct")
        state.chatModelGroups = [ChatModelGroup(title: "Direct", choices: [gateway, direct, old, current])]
        XCTAssertTrue(state.recentChatModels(excluding: current).isEmpty)
        for choice in [old, direct, gateway, direct, current] {
            state.selectSessionModel(choice, serverSessionID: "one", threadID: nil)
        }
        XCTAssertEqual(state.recentChatModels(excluding: current), [direct, gateway, old])
        XCTAssertEqual(state.recentChatModels(excluding: old), [current, direct, gateway])
        // The provider disappeared and an identically named model became the default elsewhere.
        var newDefault = gateway
        newDefault.isDefault = true
        state.chatModelGroups = [ChatModelGroup(title: "Gateway", choices: [newDefault, current])]
        XCTAssertEqual(state.recentChatModels(excluding: current), [newDefault])
        XCTAssertNil(state.chatOverride(serverSessionID: "another", threadID: nil))
    }

    func testNoOverrideDuringColdStartOrWhenFollowingDefault() {
        let state = makeState()
        state.defaultModel = nil
        state.chatModelGroups = []
        let threadID = UUID()
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: nil, threadID: threadID).model,
                       L10n.string("会话默认"))
        XCTAssertNil(state.chatOverride(serverSessionID: "s", threadID: threadID))
        let first = ChatModelChoice(model: "deepseek-flash", providerField: "custom")
        state.chatModelGroups = [ChatModelGroup(title: "A", choices: [first])]
        XCTAssertNil(state.chatOverride(serverSessionID: "s", threadID: threadID))
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: "s", threadID: threadID).model,
                       L10n.string("会话默认"))
        state.sessionModelChoices["main"] = first
        XCTAssertNil(state.effectiveStoredChoice(serverSessionID: nil, threadID: nil))
        XCTAssertNil(state.chatOverride(serverSessionID: nil, threadID: nil))
        state.defaultModel = "configured-default"
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: "s", threadID: threadID).model,
                       L10n.string("会话默认"))
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: nil, threadID: threadID).model,
                       "configured-default")
        XCTAssertNil(state.chatOverride(serverSessionID: "s", threadID: threadID))
        let parameters = CanonicalWire.params(.submit, sessionID: "s", text: "ping")
        XCTAssertNil(parameters["model_override"])
    }

    func testSessionDefaultsFollowEachResumeWithoutCreatingOverrides() async {
        let state = makeState()
        let profile = ChatModelChoice(model: "profile-default", providerField: "custom", isDefault: true)
        state.chatModelGroups = [ChatModelGroup(title: "Models", choices: [profile])]
        state.sessionLedger.setMainServerSessionID("main-session")
        state.gatewaySync.rpcResponderOverride = { method, params in
            guard method == "session.resume", let id = params["session_id"] as? String else {
                XCTFail("Reading the session default must not write configuration or submit a turn")
                return .unknown
            }
            return .result(["session_id": "runtime-" + id, "stored_session_id": id,
                            "info": ["source": "gui", "model": "model-" + id]])
        }

        let main = await state.gatewaySync.attach(storedSessionID: "main-session")
        XCTAssertNotNil(main)
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: "side", threadID: nil).model, L10n.string("会话默认"))
        let side = await state.gatewaySync.attach(storedSessionID: "side")
        XCTAssertNotNil(side)
        for id in ["main-session", "side"] {
            let shown = state.sessionModelChoice(serverSessionID: id, threadID: nil)
            XCTAssertEqual(shown.model, "model-" + id)
            XCTAssertTrue(shown.isDefault)
            XCTAssertNil(shown.providerField)
            XCTAssertNil(state.chatOverride(serverSessionID: id, threadID: nil))
        }
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: nil, threadID: UUID()), profile)
        state.gatewaySync.rpcResponderOverride = { method, _ in
            XCTAssertEqual(method, "session.resume")
            return .result(["session_id": "runtime-side", "stored_session_id": "side",
                            "info": ["source": "gui", "model": ModelDisplayNames.gatewayAlias]])
        }
        let refreshed = await state.gatewaySync.refreshSnapshot(storedSessionID: "side")
        XCTAssertNotNil(refreshed)
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: "side", threadID: nil).model, L10n.string("会话默认"))
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: "main-session", threadID: nil).model, "model-main-session")
        XCTAssertTrue(state.sessionModelChoices.isEmpty)
    }

    func testClearingChoiceRestoresOnlyTheCurrentSessionDefault() async {
        let state = makeState()
        let explicit = ChatModelChoice(model: "selected", providerField: "custom:example")
        state.chatModelGroups = [ChatModelGroup(title: "Models", choices: [explicit])]
        state.gatewaySync.rpcResponderOverride = { method, _ in
            XCTAssertEqual(method, "session.resume")
            return .result(["session_id": "runtime", "stored_session_id": "one",
                            "info": ["source": "gui", "model": "session-default"]])
        }
        let session = await state.gatewaySync.attach(storedSessionID: "one")
        XCTAssertNotNil(session)
        for id in ["one", "two"] { state.selectSessionModel(explicit, serverSessionID: id, threadID: nil) }
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: "one", threadID: nil), explicit)
        XCTAssertEqual(state.chatOverride(serverSessionID: "one", threadID: nil), explicit)
        state.clearSessionModelChoice(serverSessionID: "one", threadID: nil)
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: "one", threadID: nil).model, "session-default")
        XCTAssertNil(state.chatOverride(serverSessionID: "one", threadID: nil))
        XCTAssertEqual(state.chatOverride(serverSessionID: "two", threadID: nil), explicit)
    }

    func testDraftKeepsExactModelAndProviderWithoutReusingOtherProviders() {
        let state = makeState()
        let thread = UUID()
        let exact = ChatModelChoice(model: "deepseek-chat", providerField: "custom:example")
        let other = ChatModelChoice(model: exact.model, providerField: "custom")
        state.chatModelGroups = [ChatModelGroup(title: "Models", choices: [exact, other])]
        state.selectSessionModel(exact, serverSessionID: nil, threadID: thread)
        state.bindDraftChoice(threadID: thread, to: "bound")
        XCTAssertNil(state.chatOverride(serverSessionID: nil, threadID: thread))
        XCTAssertEqual(state.chatOverride(serverSessionID: "bound", threadID: thread), exact)
        state.chatModelGroups = [ChatModelGroup(title: "Models", choices: [other])]
        XCTAssertNil(state.chatOverride(serverSessionID: "bound", threadID: thread))
        XCTAssertNil(state.chatOverride(serverSessionID: "other", threadID: thread))
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: "bound", threadID: thread), exact)
        XCTAssertEqual(state.effectiveStoredChoice(serverSessionID: "bound", threadID: thread), exact)
    }

    func testMainlineHistoryCannotCreateOrMigrateAnOverrideAfterRestart() throws {
        let state = makeState()
        let id = "local-old"
        state.sessionLedger.setMainServerSessionID(id)
        let old = ChatModelChoice(model: "old", providerField: nil)
        let route = ChatModelChoice(model: "old", providerField: "previous")
        let configured = ChatModelChoice(model: "new", providerField: "current", isDefault: true)
        state.sessionModelChoices = ["s:" + id: old]
        state.chatModelGroups = [ChatModelGroup(title: "Models", choices: [route, configured])]
        // 目录先回，历史仍未就绪。
        XCTAssertNil(state.effectiveStoredChoice(serverSessionID: id, threadID: nil))
        XCTAssertNil(state.chatOverride(serverSessionID: id, threadID: nil))
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: id, threadID: nil).model, L10n.string("会话默认"))
        try publishSession(state, id: id, model: old.model)
        XCTAssertNil(state.effectiveStoredChoice(serverSessionID: id, threadID: nil))
        XCTAssertNil(state.chatOverride(serverSessionID: id, threadID: nil))
        XCTAssertFalse(state.migrateSessionModelChoice(fromServerSessionID: id, toServerSessionID: "new"))
        XCTAssertEqual(state.sessionModelChoices["s:" + id], old)
        XCTAssertNil(state.sessionModelChoices["s:new"])
        // 真实用户选择带来源，即使与历史同名也不能被过滤。
        state.selectSessionModel(route, serverSessionID: id, threadID: nil)
        XCTAssertEqual(state.effectiveStoredChoice(serverSessionID: id, threadID: nil), route)
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: id, threadID: nil), route)
        XCTAssertEqual(state.chatOverride(serverSessionID: id, threadID: nil), route)
    }

    func testProviderlessLegacyChoiceNeedsUniqueRouteAndNeverRewritesAccount() {
        let state = makeState()
        let id = "local-side"
        let old = ChatModelChoice(model: "shared", providerField: nil)
        let a = ChatModelChoice(model: "shared", providerField: "a")
        let b = ChatModelChoice(model: "shared", providerField: "b", isDefault: true)
        state.sessionModelChoices = ["s:" + id: old]
        state.chatModelGroups = [ChatModelGroup(title: "Models", choices: [a, b])]
        XCTAssertNil(state.chatOverride(serverSessionID: id, threadID: nil))
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: id, threadID: nil), old)
        state.chatModelGroups = [ChatModelGroup(title: "Models", choices: [a])]
        XCTAssertEqual(state.chatOverride(serverSessionID: id, threadID: nil), a)
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: id, threadID: nil), a)
        XCTAssertEqual(state.sessionModelChoices["s:" + id], old)
    }

    func testDraftBindingDoesNotReplaceAnExplicitChoiceOnAnExistingSession() {
        let state = makeState()
        let thread = UUID()
        let draft = ChatModelChoice(model: "same", providerField: "draft")
        let existing = ChatModelChoice(model: "same", providerField: "existing")
        state.chatModelGroups = [ChatModelGroup(title: "Models", choices: [draft, existing])]
        state.selectSessionModel(draft, serverSessionID: nil, threadID: thread)
        state.selectSessionModel(existing, serverSessionID: "real", threadID: nil)
        state.bindDraftChoice(threadID: thread, to: "real")
        XCTAssertEqual(state.chatOverride(serverSessionID: "real", threadID: thread), existing)
        XCTAssertEqual(state.sessionModelChoice(serverSessionID: "real", threadID: thread), existing)
        state.sessionModelChoices.removeValue(forKey: "s:real")
        state.bindDraftChoice(threadID: thread, to: "real")
        XCTAssertNil(state.chatOverride(serverSessionID: "real", threadID: thread))
    }

    func testMainlineHistoryDoesNotConfirmSessionDefault() async throws {
        let state = makeState()
        await state.refreshModelCatalog()
        let mainID = "oneday-main-fossil"
        state.sessionLedger.setMainServerSessionID(mainID)
        state.selectSessionModel(
            ChatModelChoice(model: "deepseek-flash", providerField: nil),
            serverSessionID: mainID, threadID: nil
        )
        try publishSession(state, id: mainID, model: "deepseek-flash")

        XCTAssertEqual(
            state.sessionModelChoice(serverSessionID: mainID, threadID: nil).model,
            L10n.string("会话默认")
        )
    }

    func testMainlineDifferentStoredChoiceIsNotFiltered() async throws {
        let state = makeState()
        await state.refreshModelCatalog()
        let mainID = "oneday-main-fossil"
        state.sessionLedger.setMainServerSessionID(mainID)
        state.selectSessionModel(
            ChatModelChoice(model: "deepseek-v4-pro", providerField: "custom"),
            serverSessionID: mainID, threadID: nil
        )
        try publishSession(state, id: mainID, model: "deepseek-flash")

        XCTAssertEqual(
            state.sessionModelChoice(serverSessionID: mainID, threadID: nil).model,
            "deepseek-v4-pro"
        )
    }

    func testSideChatMatchingServerModelIsNotFiltered() async throws {
        let state = makeState()
        await state.refreshModelCatalog()
        let mainID = "oneday-main-fossil"
        let sideID = "oneday-side-fossil"
        state.sessionLedger.setMainServerSessionID(mainID)
        state.selectSessionModel(
            ChatModelChoice(model: "deepseek-v4-pro", providerField: "custom"),
            serverSessionID: sideID, threadID: nil
        )
        try publishSession(state, id: sideID, model: "deepseek-v4-pro")

        XCTAssertEqual(
            state.sessionModelChoice(serverSessionID: sideID, threadID: nil).model,
            "deepseek-v4-pro"
        )
    }

    // MARK: - 账面同源（题三验收主断言）

    /// 分叉实景：主线线程绑定收养会话 A、store 副本
    /// 还停在旧值 B。枢纽派生与胶囊派生必须落同一
    /// 键；枢纽经该键写账后，胶囊按自家派生键读到的
    /// 正是同一笔——「枢纽改模型、发送/显示不认」在
    /// 账面层不许再发生
    func testHubWriteLandsInCapsuleKeyUnderFork() {
        let state = makeState()
        let threadID = UUID()
        let hubIDs = SessionModelAccount.mainlineAccountIDs(
            mainThreadServerSessionID: "oneday-main-adopted",
            mainThreadID: threadID,
            mainServerSessionID: "oneday-main-stale"
        )
        let capsuleIDs = SessionModelAccount.accountIDs(
            threadServerSessionID: "oneday-main-adopted",
            threadID: threadID, isMainThread: true,
            mainServerSessionID: "oneday-main-stale"
        )
        XCTAssertEqual(key(hubIDs), "s:oneday-main-adopted")
        XCTAssertEqual(key(hubIDs), key(capsuleIDs))

        // 枢纽写账（用户在枢纽点选）
        let picked = ChatModelChoice(
            model: "claude-sonnet-4-6", providerField: "custom"
        )
        state.selectSessionModel(
            picked, serverSessionID: hubIDs.serverSessionID,
            threadID: hubIDs.threadID
        )
        // 胶囊键下正是这一笔（账面同源）
        XCTAssertEqual(
            state.sessionModelChoices[key(capsuleIDs)]?.model,
            "claude-sonnet-4-6"
        )
        // 两面读数同值（演示档无分组时同走回落口径，
        // 亦不许一面一值）
        XCTAssertEqual(
            state.sessionModelChoice(
                serverSessionID: hubIDs.serverSessionID,
                threadID: hubIDs.threadID
            ),
            state.sessionModelChoice(
                serverSessionID: capsuleIDs.serverSessionID,
                threadID: capsuleIDs.threadID
            )
        )
        // 链接对齐落定后（store 副本与线程绑定同值），
        // 以 store 副本取键（发送计划的会话 id 来源）
        // 派生出的仍是同一本账
        let alignedIDs = SessionModelAccount.accountIDs(
            threadServerSessionID: "oneday-main-adopted",
            threadID: threadID, isMainThread: true,
            mainServerSessionID: "oneday-main-adopted"
        )
        XCTAssertEqual(key(alignedIDs), key(capsuleIDs))
    }

    // MARK: - 枢纽跟随当前会话（§263，第 80 条）

    /// 锚点②账面实证：当前会话＝旁聊时，枢纽经跟随
    /// 派生键写账，胶囊按旁聊自家派生键读到的正是同
    /// 一笔、两面读数同值；主线账不被跟随写殃及
    func testHubFollowWriteLandsInSideChatCapsuleKey() {
        let state = makeState()
        let mainThreadID = UUID()
        let sideThreadID = UUID()
        let hubIDs = SessionModelAccount.hubTargetAccountIDs(
            currentThreadServerSessionID: "oneday-side-1",
            currentThreadID: sideThreadID,
            mainThreadServerSessionID: "oneday-main-adopted",
            mainThreadID: mainThreadID,
            mainServerSessionID: "oneday-main-stale"
        )
        let capsuleIDs = SessionModelAccount.accountIDs(
            threadServerSessionID: "oneday-side-1",
            threadID: sideThreadID, isMainThread: false,
            mainServerSessionID: "oneday-main-stale"
        )
        XCTAssertEqual(key(hubIDs), "s:oneday-side-1")
        XCTAssertEqual(key(hubIDs), key(capsuleIDs))

        // 枢纽写账（用户在旁聊里开枢纽点选）
        let picked = ChatModelChoice(
            model: "claude-sonnet-4-6", providerField: "custom"
        )
        state.selectSessionModel(
            picked, serverSessionID: hubIDs.serverSessionID,
            threadID: hubIDs.threadID
        )
        // 胶囊键下正是这一笔、两面读数同值
        XCTAssertEqual(
            state.sessionModelChoices[key(capsuleIDs)]?.model,
            "claude-sonnet-4-6"
        )
        XCTAssertEqual(
            state.sessionModelChoice(
                serverSessionID: hubIDs.serverSessionID,
                threadID: hubIDs.threadID
            ),
            state.sessionModelChoice(
                serverSessionID: capsuleIDs.serverSessionID,
                threadID: capsuleIDs.threadID
            )
        )
        // 主线账未被跟随写殃及
        let mainIDs = SessionModelAccount.mainlineAccountIDs(
            mainThreadServerSessionID: "oneday-main-adopted",
            mainThreadID: mainThreadID,
            mainServerSessionID: "oneday-main-stale"
        )
        XCTAssertNil(state.sessionModelChoices[key(mainIDs)])
    }

    /// 锚点③账面实证：无当前会话时枢纽目标键与现行
    /// 主线键恒等——回落读写的仍是主线那本账
    func testHubTargetWithoutCurrentUsesLegacyMainlineKey() {
        let mainThreadID = UUID()
        let followIDs = SessionModelAccount.hubTargetAccountIDs(
            currentThreadServerSessionID: nil, currentThreadID: nil,
            mainThreadServerSessionID: "oneday-main-adopted",
            mainThreadID: mainThreadID,
            mainServerSessionID: "oneday-main-stale"
        )
        let legacyIDs = SessionModelAccount.mainlineAccountIDs(
            mainThreadServerSessionID: "oneday-main-adopted",
            mainThreadID: mainThreadID,
            mainServerSessionID: "oneday-main-stale"
        )
        XCTAssertEqual(key(followIDs), key(legacyIDs))
        XCTAssertEqual(key(followIDs), "s:oneday-main-adopted")
    }

    // MARK: - 迁账语义

    /// 改绑/收养：旧键存量选择迁到新键，源账保留
    func testMigrationMovesChoiceAndKeepsSource() {
        let state = makeState()
        let picked = ChatModelChoice(
            model: "claude-sonnet-4-6", providerField: "custom"
        )
        state.selectSessionModel(
            picked, serverSessionID: "oneday-main-old", threadID: nil
        )
        let moved = state.migrateSessionModelChoice(
            fromServerSessionID: "oneday-main-old",
            toServerSessionID: "oneday-main-adopted"
        )
        XCTAssertTrue(moved)
        XCTAssertEqual(
            state.sessionModelChoices["s:oneday-main-adopted"]?.model,
            "claude-sonnet-4-6"
        )
        XCTAssertEqual(
            state.sessionModelChoices["s:oneday-main-old"]?.model,
            "claude-sonnet-4-6"
        )
    }

    /// 目标键已有自己的存量 → 不覆盖、不迁
    func testMigrationDoesNotOverwriteOccupiedTarget() {
        let state = makeState()
        state.selectSessionModel(
            ChatModelChoice(model: "model-old", providerField: "custom"),
            serverSessionID: "oneday-main-old", threadID: nil
        )
        state.selectSessionModel(
            ChatModelChoice(model: "model-new", providerField: "custom"),
            serverSessionID: "oneday-main-adopted", threadID: nil
        )
        let moved = state.migrateSessionModelChoice(
            fromServerSessionID: "oneday-main-old",
            toServerSessionID: "oneday-main-adopted"
        )
        XCTAssertFalse(moved)
        XCTAssertEqual(
            state.sessionModelChoices["s:oneday-main-adopted"]?.model,
            "model-new"
        )
    }

    /// 源键无存量 / 同键 / 空 id → 不动账
    func testMigrationNoOps() {
        let state = makeState()
        XCTAssertFalse(
            state.migrateSessionModelChoice(
                fromServerSessionID: "oneday-main-old",
                toServerSessionID: "oneday-main-adopted"
            )
        )
        state.selectSessionModel(
            ChatModelChoice(model: "model-old", providerField: "custom"),
            serverSessionID: "oneday-main-old", threadID: nil
        )
        XCTAssertFalse(
            state.migrateSessionModelChoice(
                fromServerSessionID: "oneday-main-old",
                toServerSessionID: "oneday-main-old"
            )
        )
        XCTAssertFalse(
            state.migrateSessionModelChoice(
                fromServerSessionID: nil,
                toServerSessionID: "oneday-main-adopted"
            )
        )
        XCTAssertFalse(
            state.migrateSessionModelChoice(
                fromServerSessionID: "oneday-main-old",
                toServerSessionID: ""
            )
        )
        XCTAssertNil(state.sessionModelChoices["s:oneday-main-adopted"])
    }
}
