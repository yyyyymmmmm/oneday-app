import XCTest
@testable import OneDayApp
@testable import OneDayCore

/// 墓碑竞态保护测试（2026-11-26 闪退修复 bcc03891）
///
/// 验证要点：
/// 1. 裁决成功后落墓碑，防轮询带回已决记录
/// 2. 记录连续两次快照不含→解除墓碑
/// 3. 墓碑超时 60 秒→解除（无论记录是否再现）
/// 注：渲染层过滤已决记录由 ChatApprovalRenderingTests 覆盖
@MainActor
final class AgentHubStoreTombstoneTests: XCTestCase {

    private func makeTestRecord(id: String) -> WriteGateRecord {
        WriteGateRecord(
            id: id,
            subsystem: .skills,
            action: "edit",
            summary: "测试记录 \(id)",
            origin: "test_origin",
            createdAt: Date(),
            anchor: nil
        )
    }

    func testChatStatusUsesLiveHandshakeInsteadOfMessagingGatewayOrProbe() {
        typealias Connection = AgentHubStore.ChatConnection
        func status(
            signedIn: Bool = true, demo: Bool = false, open: Bool = false, ready: Bool = false,
            unsupported: Bool = false, auth: Bool = false, prior: Bool = false,
            failed: Bool = false, probe: ConnectionPhase = .online
        ) -> Connection {
            .resolve(
                signedIn: signedIn, demo: demo, socketOpen: open, ready: ready,
                sendUnsupported: unsupported, authIssue: auth, previouslyReady: prior,
                dialFailed: failed, probe: probe
            )
        }
        XCTAssertEqual(status(), .connecting)
        XCTAssertEqual(status(open: true), .connecting)
        XCTAssertEqual(status(ready: true), .connecting)
        XCTAssertEqual(status(open: true, ready: true, probe: .offline), .connected)
        XCTAssertEqual(status(open: true, unsupported: true), .unavailable)
        XCTAssertEqual(status(unsupported: true, failed: true), .unavailable)
        XCTAssertEqual(status(prior: true), .reconnecting)
        XCTAssertEqual(status(failed: true), .reconnecting)
        XCTAssertEqual(status(probe: .retrying), .reconnecting)
        XCTAssertEqual(status(prior: true, failed: true, probe: .offline), .disconnected)
        XCTAssertEqual(status(auth: true, prior: true), .disconnected)
        XCTAssertEqual(status(signedIn: false, open: true, ready: true), .disconnected)
        XCTAssertEqual(status(demo: true), .demo)
    }

    func testRecoveryDistinguishesPathLossFromAuthFailureAndServerBackoff() {
        let due = Date(timeIntervalSince1970: 105)
        func recovery(
            _ state: AgentHubStore.ChatConnection, network: Bool = true,
            auth: PasswordAuthority.IssueKind? = nil
        ) -> GatewayRecovery {
            .resolve(connection: state, networkUp: network, authIssue: auth, retryAt: due)
        }
        XCTAssertFalse(recovery(.connected).shouldShowBanner)
        XCTAssertFalse(recovery(.connecting).shouldShowBanner)
        XCTAssertFalse(recovery(.demo).shouldShowBanner)
        XCTAssertEqual(recovery(.disconnected, network: false, auth: .adminSessionExpired), .offline)
        XCTAssertEqual(recovery(.disconnected, auth: .adminSessionExpired), .signIn)
        XCTAssertEqual(recovery(.disconnected, auth: .adminTransient), .retrying(due))
        XCTAssertEqual(recovery(.unavailable), .unsupported)
        let waiting = recovery(.reconnecting)
        XCTAssertEqual(waiting.retrySeconds(at: due.addingTimeInterval(-4.2)), 5)
        XCTAssertEqual(waiting.retrySeconds(at: due.addingTimeInterval(1)), 0)
    }

    func testChatOnlyDefersTransientGatewayErrors() {
        for state in [GatewayRecovery.retrying(nil), .retrying(Date())] {
            XCTAssertEqual(state.forChat(retryNoticeDue: false), .none)
            XCTAssertEqual(state.forChat(retryNoticeDue: true), state)
        }
        for state in [GatewayRecovery.offline, .unsupported, .signIn, .none] {
            XCTAssertEqual(state.forChat(retryNoticeDue: false), state)
        }
    }

    func testTemporaryKeychainFailureCannotRestoreAPartialAccount() {
        for unavailable in CredentialKey.all {
            XCTAssertNil(KeychainStore.restoreSnapshot { key in
                key == unavailable ? .unavailable : .found("fixture")
            })
        }
        let restored = KeychainStore.restoreSnapshot { key in
            key == CredentialKey.apiKey ? .notFound : .found("fixture")
        }
        XCTAssertEqual(restored?[CredentialKey.username], "fixture")
        XCTAssertNil(restored?[CredentialKey.apiKey])
    }

    func testIntentionalSleepDropsStaleTicketWithoutFailureOrDuplicateDial() async throws {
        let gateway = GatewaySyncClient()
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://example.invalid"))
        var attempts = 0
        var first: CheckedContinuation<String, Error>?
        var second: CheckedContinuation<String, Error>?
        gateway.start(config: config, accountID: UUID().uuidString) {
            attempts += 1
            return try await withCheckedThrowingContinuation { continuation in
                if attempts == 1 { first = continuation } else { second = continuation }
            }
        }
        defer {
            gateway.stop()
            first?.resume(throwing: CancellationError())
            second?.resume(throwing: CancellationError())
        }
        let start = ContinuousClock.now
        while first == nil && start.duration(to: .now) < .seconds(1) { await Task.yield() }
        XCTAssertNotNil(first)
        gateway.enterBackground()
        gateway.pauseForBackground()
        gateway.enterForeground()
        gateway.enterForeground()
        first?.resume(throwing: URLError(.networkConnectionLost))
        first = nil
        let returned = ContinuousClock.now
        while attempts < 2 && returned.duration(to: .now) < .milliseconds(800) { await Task.yield() }
        XCTAssertEqual(attempts, 2)
        XCTAssertNil(gateway.lastError)
        XCTAssertNil(gateway.nextRetryAt)
        XCTAssertFalse(gateway.isReady)
        XCTAssertFalse(gateway.retryNoticeDue)
    }

    func testRapidNetworkRestoresCoalesceWithin15SecondPathGate() async throws {
        // 七件之2：路径重连 15 秒至多一次。首个
        // restored 立即唤醒停泊循环拨号；窗内第二次
        // lost/restored 合并成窗末尾触发，不立即重拨
        // （旧「窗内二次恢复立即重拨」口径作废）。
        let gateway = GatewaySyncClient()
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://example.invalid"))
        gateway.handlePathChange(.lost)
        var attempts = 0
        gateway.start(config: config, accountID: UUID().uuidString) {
            attempts += 1
            throw URLError(.cannotConnectToHost)
        }
        defer { gateway.stop() }
        await Task.yield()
        XCTAssertFalse(gateway.networkUp)
        XCTAssertNil(gateway.nextRetryAt)
        XCTAssertEqual(attempts, 0)
        gateway.handlePathChange(.restored)
        let timeout = ContinuousClock.now.advanced(by: .seconds(3))
        while (attempts < 1 || gateway.nextRetryAt == nil) && ContinuousClock.now < timeout {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(attempts, 1)
        XCTAssertNotNil(gateway.nextRetryAt)
        gateway.handlePathChange(.lost)
        XCTAssertNil(gateway.nextRetryAt)
        gateway.handlePathChange(.restored)
        XCTAssertTrue(gateway.networkUp)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(attempts, 1, "窗内第二次恢复只合并尾触发，不立即重拨")
        XCTAssertNil(gateway.nextRetryAt)
    }

    func testNonDemoScopeSkipsLocalApprovalAndTracksGatewayPrompts() async {
        // 使用隔离的账本，同时按真实账号的 SessionScope 构建中枢。
        let app = AppState(client: DemoHermesClient(), demoMode: .connected)
        let scope = SessionScope(appState: app, isDemo: false)
        let store = scope.hubStore()
        XCTAssertFalse(store.hasLocalApprovalSource)
        XCTAssertEqual(store.approvalState, .ready([]))
        store.onAnchorDataRefreshed = { XCTFail("不应触发本地审批刷新") }
        await store.loadApproval(force: true)
        await store.refreshApprovalForChat()
        XCTAssertEqual(store.approvalState, .ready([]))
        XCTAssertFalse(store.needsApproval)

        app.installPromptHandlers()
        var entry = RunLedgerEntry(
            threadID: UUID().uuidString, sessionID: "main", runID: "run-1",
            idempotencyKey: UUID().uuidString, userEntryID: UUID().uuidString, submittedAt: Date()
        )
        entry.executionGeneration = 3
        app.runLedger.upsert(entry)
        @MainActor func event(_ type: String, _ sequence: Int) async {
            await app.gatewaySync.ingestFrameForTesting(["method": "event", "params": [
                "session_id": "main", "admission_id": "run-1", "seq": sequence, "type": type,
                "payload": ["prompt_id": "request-1", "execution_generation": 3, "choices": ["deny"]],
            ]])
        }
        await event("approval.request", 1)
        XCTAssertTrue(store.needsApproval)
        XCTAssertFalse(store.hasPendingApprovals)
        await store.refreshApprovalForChat()
        XCTAssertEqual(app.hubLiveToolApprovals.map(\.id), ["request-1"])
        await event("approval.settled", 2)
        XCTAssertFalse(store.needsApproval)
    }

    func testDemoScopeRetainsInMemoryApprovals() async {
        let app = AppState(client: DemoHermesClient(), demoMode: .connected)
        let store = SessionScope(appState: app, isDemo: true).hubStore()
        XCTAssertTrue(store.hasLocalApprovalSource)
        await store.loadApproval()
        XCTAssertTrue(store.hasPendingApprovals)
        XCTAssertTrue(app.hubLiveToolApprovals.isEmpty)
    }

    func testPendingApprovalRemainsVisibleWithoutMessagingStatus() async {
        let appState = AppState(client: DemoHermesClient(), demoMode: .connected)
        let client = MockWriteGateClient()
        let store = AgentHubStore(appState: appState, gateClient: client)
        XCTAssertNil(store.serverStatus)
        XCTAssertFalse(store.needsApproval)
        client.gateStatusResponse = WriteGateStatus(
            supported: true, memoryGateEnabled: false, skillsGateEnabled: true,
            memoryCount: 0, skillsCount: 1
        )
        client.pendingListResponse = WriteGatePendingList(
            records: [makeTestRecord(id: "approval-without-status")], supported: true
        )
        await store.loadApproval(force: true)
        XCTAssertTrue(store.needsApproval)
        XCTAssertNil(store.serverStatus)
        XCTAssertEqual(store.chatConnection, .demo)
        client.pendingListResponse = WriteGatePendingList(records: [], supported: true)
        await store.loadApproval(force: true)
        XCTAssertFalse(store.needsApproval)
    }

    // MARK: - 裁决成功落墓碑 + 轮询带回被过滤

    func testDecideSuccessCreatesTombstoneAndRefreshFiltersRecord() async {
        let appState = AppState(client: DemoHermesClient(), demoMode: .connected)
        let mockClient = MockWriteGateClient()
        let store = AgentHubStore(appState: appState, gateClient: mockClient)

        let record = makeTestRecord(id: "test-1")

        // 模拟裁决成功
        mockClient.approveResponse = WriteGateDecisionResponse(
            success: true,
            output: nil,
            decision: "approved"
        )
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.loadApproval(force: true)
        await store.decide(record, approve: true)

        // 验证裁决后记录被 removeRecord 移除
        if case .ready(let records) = store.approvalState {
            XCTAssertFalse(records.contains(where: { $0.id == "test-1" }),
                          "裁决成功后记录应从待批列表移除（decide 自带的 removeRecord）")
        } else {
            XCTFail("approvalState 应为 ready")
        }

        // 模拟轮询带回同一记录（桥侧数据未一致）
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )

        await store.refreshApprovalForChat()

        // 验证记录被墓碑过滤，不在 approvalState 中
        // 删掉墓碑过滤逻辑（applyTombstoneFilter）会变红
        if case .ready(let records) = store.approvalState {
            XCTAssertFalse(records.contains(where: { $0.id == "test-1" }),
                          "墓碑保护窗口内的记录应被过滤")
        } else {
            XCTFail("approvalState 应为 ready")
        }
    }

    // MARK: - 连续两次不含解除墓碑

    func testTombstoneReleasedAfterTwoMisses() async {
        let appState = AppState(client: DemoHermesClient(), demoMode: .connected)
        let mockClient = MockWriteGateClient()
        let store = AgentHubStore(appState: appState, gateClient: mockClient)

        let record = makeTestRecord(id: "test-3")

        // 1. 裁决成功（创建墓碑）
        mockClient.approveResponse = WriteGateDecisionResponse(
            success: true,
            output: nil,
            decision: "approved"
        )
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.loadApproval(force: true)
        await store.decide(record, approve: true)

        // 2. 第一次轮询：记录不在列表中（未见计数 +1）
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 0
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [],
            supported: true
        )

        await store.refreshApprovalForChat()

        // 3. 第二次轮询：记录仍不在列表中（未见计数 +1 → 2，解除墓碑）
        await store.refreshApprovalForChat()

        // 4. 第三次轮询：记录再次出现，应该通过过滤（墓碑已解除）
        // 删掉墓碑解除逻辑（applyTombstoneFilter 中 newMissCount >= 2 的 removeValue）会变红
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.refreshApprovalForChat()

        if case .ready(let records) = store.approvalState {
            XCTAssertTrue(records.contains(where: { $0.id == "test-3" }),
                         "连续两次不含后墓碑应解除，记录应通过过滤")
        } else {
            XCTFail("approvalState 应为 ready")
        }
    }

    // MARK: - 60 秒超时解除墓碑（记录再现分支）

    func testTombstoneReleasedAfter60SecondsEvenIfRecordReappears() async {
        let appState = AppState(client: DemoHermesClient(), demoMode: .connected)
        let mockClient = MockWriteGateClient()
        let store = AgentHubStore(appState: appState, gateClient: mockClient)

        let record = makeTestRecord(id: "test-4")

        // 注入可控时钟
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var currentTime = t0
        store.nowProvider = { currentTime }

        // 1. 裁决成功（创建墓碑，时刻 = t0）
        mockClient.approveResponse = WriteGateDecisionResponse(
            success: true,
            output: nil,
            decision: "approved"
        )
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.loadApproval(force: true)
        await store.decide(record, approve: true)

        // 2. 推进时间到 65 秒后
        currentTime = t0.addingTimeInterval(65)

        // 3. 模拟轮询带回记录（桥侧异常一直返回已决记录）
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )

        await store.refreshApprovalForChat()

        // 4. 验证墓碑已超时解除，记录通过过滤
        // 删掉超时解除逻辑（applyTombstoneFilter 中 elapsed > 60.0 的 removeValue 和 return true）会变红
        if case .ready(let records) = store.approvalState {
            XCTAssertTrue(records.contains(where: { $0.id == "test-4" }),
                         "60 秒超时后墓碑应解除，即使记录再现也应通过过滤")
        } else {
            XCTFail("approvalState 应为 ready")
        }
    }

    // MARK: - 60 秒超时解除（记录未见分支）

    func testTombstoneReleasedAfter60SecondsWhenMissing() async {
        let appState = AppState(client: DemoHermesClient(), demoMode: .connected)
        let mockClient = MockWriteGateClient()
        let store = AgentHubStore(appState: appState, gateClient: mockClient)

        let record = makeTestRecord(id: "test-5")

        // 注入可控时钟
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var currentTime = t0
        store.nowProvider = { currentTime }

        // 1. 裁决成功（创建墓碑，时刻 = t0）
        mockClient.approveResponse = WriteGateDecisionResponse(
            success: true,
            output: nil,
            decision: "approved"
        )
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.loadApproval(force: true)
        await store.decide(record, approve: true)

        // 2. 第一次轮询：记录不在列表中（未见计数 +1）
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 0
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [],
            supported: true
        )

        await store.refreshApprovalForChat()

        // 3. 推进时间到 65 秒后
        currentTime = t0.addingTimeInterval(65)

        // 4. 第二次轮询：记录仍不在列表中，但已超时 60 秒
        await store.refreshApprovalForChat()

        // 5. 第三次轮询：记录再现，应通过过滤（墓碑已被超时解除）
        // 本用例覆盖「超时＋未见后记录最终能回来」的系统行为；
        // 未见分支的 elapsed 解除在 approvalState 层不可隔离观察（记录再现必经 filter 的 elapsed 复判）
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.refreshApprovalForChat()

        if case .ready(let records) = store.approvalState {
            XCTAssertTrue(records.contains(where: { $0.id == "test-5" }),
                         "60 秒超时后墓碑应解除，即使之前记录未见也应通过过滤")
        } else {
            XCTFail("approvalState 应为 ready")
        }
    }

    // MARK: - 真机时序测试：loadApproval 路径墓碑过滤

    /// 真机时序 ①：load → decide → loadApproval（滞后快照仍含已决记录）→ 断言不在待批列表
    func testLoadApprovalFiltersDecidedRecordInStaleSnapshot() async {
        let appState = AppState(client: DemoHermesClient(), demoMode: .connected)
        let mockClient = MockWriteGateClient()
        let store = AgentHubStore(appState: appState, gateClient: mockClient)

        let record = makeTestRecord(id: "real-seq-1")

        // 1. loadApproval：初始加载待批记录
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.loadApproval(force: true)

        // 验证记录在待批列表
        if case .ready(let records) = store.approvalState {
            XCTAssertTrue(records.contains(where: { $0.id == "real-seq-1" }),
                         "初始 loadApproval 应加载待批记录")
        } else {
            XCTFail("approvalState 应为 ready")
        }

        // 2. decide：裁决成功（创建墓碑）
        mockClient.approveResponse = WriteGateDecisionResponse(
            success: true,
            output: nil,
            decision: "approved"
        )
        await store.decide(record, approve: true)

        // 验证裁决后记录被移除
        if case .ready(let records) = store.approvalState {
            XCTAssertFalse(records.contains(where: { $0.id == "real-seq-1" }),
                          "裁决成功后记录应从待批列表移除")
        } else {
            XCTFail("approvalState 应为 ready")
        }

        // 3. loadApproval：模拟滞后快照仍含已决记录（桥侧数据未一致）
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],  // 滞后快照：服务端仍返回已决记录
            supported: true
        )
        await store.loadApproval(force: true)

        // 4. 断言：已决记录被墓碑过滤，不在待批列表
        // 删掉 loadApproval 的 applyTombstoneFilter 调用会变红
        if case .ready(let records) = store.approvalState {
            XCTAssertFalse(records.contains(where: { $0.id == "real-seq-1" }),
                          "loadApproval 路径应过滤墓碑保护窗口内的已决记录")
        } else {
            XCTFail("approvalState 应为 ready")
        }
    }

    /// 真机时序 ②：decide → loadApproval → refreshApprovalForChat → 断言仍不在
    func testDecideThenLoadThenRefreshKeepsRecordFiltered() async {
        let appState = AppState(client: DemoHermesClient(), demoMode: .connected)
        let mockClient = MockWriteGateClient()
        let store = AgentHubStore(appState: appState, gateClient: mockClient)

        let record = makeTestRecord(id: "real-seq-2")

        // 1. 初始加载
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.loadApproval(force: true)

        // 2. decide：裁决成功
        mockClient.approveResponse = WriteGateDecisionResponse(
            success: true,
            output: nil,
            decision: "approved"
        )
        await store.decide(record, approve: true)

        // 3. loadApproval：滞后快照带回已决记录
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.loadApproval(force: true)

        // 验证 loadApproval 过滤成功
        if case .ready(let records) = store.approvalState {
            XCTAssertFalse(records.contains(where: { $0.id == "real-seq-2" }),
                          "loadApproval 应过滤已决记录")
        } else {
            XCTFail("approvalState 应为 ready")
        }

        // 4. refreshApprovalForChat：滞后快照再次带回
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.refreshApprovalForChat()

        // 5. 断言：两条路径都过滤，记录仍不在
        if case .ready(let records) = store.approvalState {
            XCTAssertFalse(records.contains(where: { $0.id == "real-seq-2" }),
                          "refreshApprovalForChat 应继续过滤墓碑保护窗口内的记录")
        } else {
            XCTFail("approvalState 应为 ready")
        }
    }

    /// 真机时序 ③：墓碑解除条件达成后 loadApproval 可重新显示
    func testLoadApprovalShowsRecordAfterTombstoneReleased() async {
        let appState = AppState(client: DemoHermesClient(), demoMode: .connected)
        let mockClient = MockWriteGateClient()
        let store = AgentHubStore(appState: appState, gateClient: mockClient)

        let record = makeTestRecord(id: "real-seq-3")

        // 注入可控时钟
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var currentTime = t0
        store.nowProvider = { currentTime }

        // 1. 初始加载
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.loadApproval(force: true)

        // 2. decide：裁决成功（创建墓碑，时刻 = t0）
        mockClient.approveResponse = WriteGateDecisionResponse(
            success: true,
            output: nil,
            decision: "approved"
        )
        await store.decide(record, approve: true)

        // 3. 推进时间到 65 秒后（超过 60 秒墓碑超时）
        currentTime = t0.addingTimeInterval(65)

        // 4. loadApproval：滞后快照带回记录，但墓碑已超时
        mockClient.gateStatusResponse = WriteGateStatus(
            supported: true,
            memoryGateEnabled: false,
            skillsGateEnabled: true,
            memoryCount: 0,
            skillsCount: 1
        )
        mockClient.pendingListResponse = WriteGatePendingList(
            records: [record],
            supported: true
        )
        await store.loadApproval(force: true)

        // 5. 断言：墓碑已解除，记录通过过滤重新显示
        if case .ready(let records) = store.approvalState {
            XCTAssertTrue(records.contains(where: { $0.id == "real-seq-3" }),
                         "墓碑超时解除后，loadApproval 应允许记录重新显示")
        } else {
            XCTFail("approvalState 应为 ready")
        }
    }
}

// MARK: - Mock WriteGateClient

final class MockWriteGateClient: WriteGateClientProtocol, @unchecked Sendable {
    var gateStatusResponse: WriteGateStatus?
    var pendingListResponse: WriteGatePendingList?
    var approveResponse: WriteGateDecisionResponse?
    var rejectResponse: WriteGateDecisionResponse?
    var decisionsResponse: [WriteGateDecisionRecord] = []

    func gateStatus(config: ServerConfig) async throws -> WriteGateStatus {
        gateStatusResponse ?? WriteGateStatus(
            supported: false,
            memoryGateEnabled: false,
            skillsGateEnabled: false,
            memoryCount: 0,
            skillsCount: 0
        )
    }

    func pendingList(config: ServerConfig) async throws -> WriteGatePendingList {
        pendingListResponse ?? WriteGatePendingList(records: [], supported: false)
    }

    func detail(config: ServerConfig, subsystem: WriteGateSubsystem, id: String) async throws -> WriteGateDetail {
        fatalError("Not implemented in mock")
    }

    func approve(config: ServerConfig, subsystem: WriteGateSubsystem, id: String) async throws -> WriteGateDecisionResponse {
        approveResponse ?? WriteGateDecisionResponse(
            success: false,
            output: nil,
            decision: "approved"
        )
    }

    func reject(config: ServerConfig, subsystem: WriteGateSubsystem, id: String) async throws -> WriteGateDecisionResponse {
        rejectResponse ?? WriteGateDecisionResponse(
            success: false,
            output: nil,
            decision: "rejected"
        )
    }

    func decisions(config: ServerConfig, limit: Int) async throws -> [WriteGateDecisionRecord] {
        decisionsResponse
    }

    func decisionsForAnchor(config: ServerConfig, limit: Int) async throws -> [WriteGateDecisionRecord] {
        decisionsResponse
    }

    func rules(config: ServerConfig) async throws -> [WriteGateRule] {
        []
    }

    func createRule(config: ServerConfig, subsystem: WriteGateSubsystem, origin: String) async throws -> WriteGateRule {
        fatalError("Not implemented in mock")
    }

    func deleteRule(config: ServerConfig, id: String) async throws {
        fatalError("Not implemented in mock")
    }

    // 分组动态面（806bee01 落地后协议新增要求）：本组
    // 测试不覆盖分组，恒回未分组空态，store 侧回落平铺
    func activity(config: ServerConfig, limit: Int) async throws -> WriteGateActivityResponse {
        WriteGateActivityResponse(groups: [], grouped: false)
    }
}
