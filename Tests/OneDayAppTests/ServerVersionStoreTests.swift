import OneDayCore
import XCTest
@testable import OneDayApp

/// 台账 36「版本与更新」段（DESIGN §360，案 A 只读
/// 感知）：Store 三路隔离/回执分型/会话过期口径＋
/// 装配钉测（段在位、托管态无执行钮——§4.5 关键口
/// 径钉成测试）。样本口径同 Core 契约套件（探活报
/// 告 §4.1 定形＋2026-11-22 生产实测）。
@MainActor
final class ServerVersionStoreTests: XCTestCase {

    private let decoder = JSONDecoder()

    private func status(_ json: String) throws -> ServerStatus {
        try decoder.decode(ServerStatus.self, from: Data(json.utf8))
    }

    private func check(_ json: String) throws -> UpdateCheckResponse {
        try decoder.decode(UpdateCheckResponse.self, from: Data(json.utf8))
    }

    func testVersionInboxStartsQuietAndReplacesAvailableWithActualUpgrade() throws {
        var inbox = ServerUpdateInbox()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        inbox.observe("v1.0.1", now: now)
        XCTAssertTrue(inbox.items.isEmpty)
        let available = try check(#"{"current_version":"1.0.1","update_available":true,"source_version":"1.0.2"}"#)
        inbox.checked(available, now: now)
        let notice = try XCTUnwrap(inbox.items.first)
        XCTAssertEqual(inbox.route(notice.id), .serverDetail)
        XCTAssertTrue(ServerUpdateInbox.isLocal(notice.id))
        inbox.read([notice.id])
        inbox.checked(available, now: now.addingTimeInterval(30))
        XCTAssertEqual(inbox.items.count, 1)
        XCTAssertTrue(inbox.items[0].read)
        inbox.checked(try check(#"{"current_version":"1.0.1","update_available":false,"behind":null}"#), now: now)
        XCTAssertEqual(inbox.items.first?.id, notice.id)
        inbox.observe("1.0.2", now: now)
        inbox.checked(available, now: now)
        XCTAssertEqual(inbox.items.map(\.kind), ["hermes_updated"])
        XCTAssertFalse(inbox.items[0].read)
        XCTAssertTrue(inbox.items[0].body.contains("1.0.1 → 1.0.2"))
        XCTAssertNil(inbox.route(notice.id))
        inbox.observe("v1.0.2", now: now)
        XCTAssertEqual(inbox.items.count, 1)
        inbox.observe("1.0.1", now: now)
        XCTAssertTrue(inbox.items.isEmpty)
    }

    func testUpdateInboxRejectsRollbacksUnknownAndStaleChecks() throws {
        let now = Date()
        var inbox = ServerUpdateInbox()
        inbox.observe("1.0.3", now: now)
        for json in [
            #"{"current_version":"1.0.3","update_available":true,"rollback_to":"1.0.1"}"#,
            #"{"current_version":"1.0.3","update_available":false,"behind":null}"#,
            #"{"current_version":"1.0.2","update_available":true}"#,
            #"{"current_version":"1.0.3","install_method":"managed-runtime","update_available":false}"#
        ] {
            inbox.checked(try check(json), now: now)
        }
        inbox.observe(nil, now: now)
        inbox.observe("unknown", now: now)
        XCTAssertEqual(inbox.version, "1.0.3")
        XCTAssertTrue(inbox.items.isEmpty)
        XCTAssertFalse(inbox.needsCheck(at: now.addingTimeInterval(60)))
        XCTAssertTrue(inbox.needsCheck(at: now.addingTimeInterval(6 * 3600)))
    }

    func testDeploymentInboxIsAccountScopedAndDismissalsSurviveChecks() throws {
        let suite = "test.hodie.updates." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let target = OneDayPluginSpec.targetVersion
        let available = OneDayPluginSetupStore.state(forContextVersion: "0.3.0")
        var inbox = ServerUpdateInbox()
        inbox.checkedPlugin(.unknown, target: target, now: now)
        XCTAssertTrue(inbox.items.isEmpty)
        XCTAssertFalse(inbox.needsPluginCheck(at: now.addingTimeInterval(30), target: target))
        XCTAssertTrue(inbox.needsPluginCheck(at: now, target: "next"))
        inbox.checkedPlugin(available, target: target, now: now)
        let item = try XCTUnwrap(inbox.items.first)
        XCTAssertEqual(inbox.route(item.id), .quickDeploy)
        XCTAssertTrue(inbox.needsPluginCheck(at: now.addingTimeInterval(60), target: target))
        inbox.save("account-a", defaults: defaults)
        XCTAssertTrue(ServerUpdateInbox.load("account-b", defaults: defaults).items.isEmpty)
        var installed = ServerUpdateInbox.load("account-a", defaults: defaults)
        installed.checkedPlugin(.ready(version: target), target: target, now: now)
        let completed = try XCTUnwrap(installed.items.first)
        XCTAssertEqual(completed.kind, "hodie_updated")
        XCTAssertEqual(installed.route(completed.id), .quickDeploy)
        installed.checkedPlugin(.ready(version: target), target: target, now: now.addingTimeInterval(1800))
        XCTAssertEqual(installed.items.count, 1)
        inbox.remove([item.id])
        inbox.save("account-a", defaults: defaults)
        var restored = ServerUpdateInbox.load("account-a", defaults: defaults)
        restored.checkedPlugin(available, target: target, now: now.addingTimeInterval(1800))
        XCTAssertTrue(restored.items.isEmpty)
        XCTAssertNil(restored.route(item.id))
    }

    private func receipt(_ json: String) throws -> UpdateReceiptResponse {
        try decoder.decode(UpdateReceiptResponse.self, from: Data(json.utf8))
    }

    private var testConfig: ServerConfig {
        ServerConfig(rawInput: "https://hermes.didichou.site")!
    }

    private var productionStatusJSON: String {
        """
        {"version": "0.23.0", "release_date": "2026.9.24",
         "config_version": 52, "latest_config_version": 52,
         "can_update_hermes": false,
         "gateway_running": true, "gateway_state": "running",
         "gateway_platforms": {}}
        """
    }

    private var managedCheckJSON: String {
        """
        {"install_method": "managed-runtime", "current_version": "0.23.0",
         "behind": null, "update_available": false, "can_apply": false,
         "update_command": ""}
        """
    }

    /// 生产形态全景：三路各就各位——版本事实齐、回执
    /// 404 落 absent（常态空态，不是失败）
    func testLoadProductionShape() async throws {
        let store = ServerVersionStore()
        await store.load(
            config: testConfig,
            fetchers: .init(
                status: { _ in try self.status(self.productionStatusJSON) },
                updateCheck: { try self.check(self.managedCheckJSON) },
                updateReceipt: { throw UpdateReceiptError.absent }
            )
        )
        XCTAssertTrue(store.hasLoaded)
        XCTAssertFalse(store.statusFailed)
        XCTAssertFalse(store.sessionExpired)
        XCTAssertEqual(store.receiptState, .absent)
        XCTAssertEqual(store.facts.versionText, "0.23.0")
        XCTAssertEqual(store.facts.releaseDateText, "2026.9.24")
        XCTAssertEqual(store.facts.configVersionText, "52 / 52")
        XCTAssertEqual(
            store.facts.managedNote, ServerVersionBuilder.managedNoteText
        )
    }

    func testStatusOnlyRefreshDropsStaleGatewayWithoutCheckingUpdates() async throws {
        let store = ServerVersionStore()
        await store.load(config: testConfig, fetchers: .init(
            status: { _ in try self.status(#"{"gateway_running":false,"gateway_state":"stopped"}"#) },
            updateCheck: { try self.check(self.managedCheckJSON) },
            updateReceipt: { throw UpdateReceiptError.absent }
        ))
        XCTAssertEqual(store.status?.gatewayRunning, false)
        await store.load(config: testConfig, fetchers: .init(
            status: { _ in throw HermesError.unreachable("offline") },
            updateCheck: { XCTFail("Unexpected check"); throw CancellationError() },
            updateReceipt: { XCTFail("Unexpected receipt"); throw CancellationError() }
        ), statusOnly: true)
        XCTAssertNil(store.status)
        XCTAssertTrue(store.statusFailed)
        XCTAssertFalse(store.readingStatus)
        XCTAssertNotNil(store.check)
        XCTAssertEqual(store.receiptState, .absent)
    }

    func testLateServerStatusCannotReplaceNewerLoad() async throws {
        let store = ServerVersionStore()
        let other = try XCTUnwrap(ServerConfig(rawInput: "https://other.invalid"))
        await store.load(config: testConfig, fetchers: .init(
            status: { _ in
                await store.load(config: other, fetchers: .init(
                    status: { _ in try self.status(self.productionStatusJSON) },
                    updateCheck: { try self.check(self.managedCheckJSON) },
                    updateReceipt: { throw UpdateReceiptError.absent }
                ))
                return try self.status(#"{"gateway_running":false,"gateway_state":"stopped"}"#)
            },
            updateCheck: { XCTFail("Old account check"); throw CancellationError() },
            updateReceipt: { XCTFail("Old account receipt"); throw CancellationError() }
        ))
        XCTAssertEqual(store.status?.gatewayRunning, true)
        XCTAssertEqual(store.receiptState, .absent)
        XCTAssertFalse(store.isLoading)
    }

    /// 回执在位：摘要原话直达 present
    func testLoadReceiptPresent() async throws {
        let store = ServerVersionStore()
        await store.load(
            config: testConfig,
            fetchers: .init(
                status: { _ in try self.status(self.productionStatusJSON) },
                updateCheck: { try self.check(self.managedCheckJSON) },
                updateReceipt: {
                    try self.receipt(
                        #"{"receipt": {"outcome": "success"}, "summary": "Updated to 0.24.0"}"#
                    )
                }
            )
        )
        XCTAssertEqual(store.receiptState, .present("Updated to 0.24.0"))
    }

    /// 回执普通失败落 .failed，与 404 空态严格分型
    func testLoadReceiptFailureIsNotAbsent() async throws {
        let store = ServerVersionStore()
        await store.load(
            config: testConfig,
            fetchers: .init(
                status: { _ in try self.status(self.productionStatusJSON) },
                updateCheck: { try self.check(self.managedCheckJSON) },
                updateReceipt: {
                    throw HermesError.unexpectedStatus(
                        endpoint: "更新回执", status: 500
                    )
                }
            )
        )
        XCTAssertEqual(store.receiptState, .failed)
    }

    /// 状态面失败被隔离：检查面照常落地、版本走回落
    func testLoadStatusFailureIsolated() async throws {
        let store = ServerVersionStore()
        await store.load(
            config: testConfig,
            fetchers: .init(
                status: { _ in throw HermesError.unreachable("离线") },
                updateCheck: { try self.check(self.managedCheckJSON) },
                updateReceipt: { throw UpdateReceiptError.absent }
            )
        )
        XCTAssertTrue(store.statusFailed)
        XCTAssertNotNil(store.check)
        XCTAssertEqual(store.facts.versionText, "0.23.0")
        XCTAssertEqual(store.receiptState, .absent)
    }

    /// 会话过期：check 与 receipt 两路同落过期口径，
    /// 状态面（免登录）不受拖累
    func testLoadSessionExpired() async throws {
        let store = ServerVersionStore()
        await store.load(
            config: testConfig,
            fetchers: .init(
                status: { _ in try self.status(self.productionStatusJSON) },
                updateCheck: { throw HermesError.sessionExpired },
                updateReceipt: { throw HermesError.sessionExpired }
            )
        )
        XCTAssertTrue(store.sessionExpired)
        XCTAssertEqual(store.receiptState, .sessionExpired)
        XCTAssertFalse(store.statusFailed)
        XCTAssertEqual(store.facts.versionText, "0.23.0")
    }

    /// 未连接：整段如实不可用，不冒充空数据
    func testLoadUnavailableWithoutConfig() async {
        let appState = AppState(
            client: DemoHermesClient(), demoMode: .connectPage
        )
        let store = ServerVersionStore()
        await store.load(appState: appState)
        XCTAssertNotNil(store.unavailableMessage)
        XCTAssertTrue(store.hasLoaded)
    }

    // MARK: - 装配钉测（源码层）

    private func sectionCode() throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let repositoryRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repositoryRoot.appendingPathComponent(
            "Sources/OneDayApp/ServerVersionSection.swift"
        )
        return Self.stripComments(
            try String(contentsOf: url, encoding: .utf8)
        )
    }

    /// 案 A 红线钉死：段内不许有「立即更新/执行更
    /// 新」执行形态——托管态做更新执行入口即僵尸功
    /// 能（§360）。清扫改钉（2026-11-30 归因亲验）：
    /// 现行段内唯一的钮是「检查更新」回读刷新——点按
    /// 真走 store.load 回读状态/检查/回执三面（非执
    /// 行更新、非占位），属实功能不入禁列；红线收窄
    /// 为禁执行形态与 updateHermes 直调，§360 防僵尸
    /// 的实质不变
    func testSectionHasNoActionAffordance() throws {
        let code = try sectionCode()
        XCTAssertFalse(code.contains("立即更新"))
        XCTAssertFalse(code.contains("执行更新"))
        XCTAssertFalse(code.contains("updateHermes"))
    }

    /// 段已挂上服务器详情页（装配在位）
    func testSectionMountedInServerDetail() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let repositoryRoot = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repositoryRoot.appendingPathComponent(
            "Sources/OneDayApp/ServerDetailView.swift"
        )
        let code = Self.stripComments(
            try String(contentsOf: url, encoding: .utf8)
        )
        XCTAssertTrue(code.contains("ServerVersionSection()"))
    }

    /// 去注释（与 ChatComposerQuote332Tests 同式状态
    /// 机：字符串内的 // 不误伤）
    private static func stripComments(_ source: String) -> String {
        var result = ""
        var index = source.startIndex
        var inLineComment = false
        var inBlockComment = false
        var inString = false
        while index < source.endIndex {
            let char = source[index]
            let next = source.index(after: index)
            let peek: Character? = next < source.endIndex ? source[next] : nil
            if inLineComment {
                if char == "\n" {
                    inLineComment = false
                    result.append(char)
                }
            } else if inBlockComment {
                if char == "*", peek == "/" {
                    inBlockComment = false
                    index = source.index(after: next)
                    continue
                }
            } else if inString {
                result.append(char)
                if char == "\\", let peek {
                    result.append(peek)
                    index = source.index(after: next)
                    continue
                } else if char == "\"" {
                    inString = false
                }
            } else if char == "/", peek == "/" {
                inLineComment = true
                index = source.index(after: next)
                continue
            } else if char == "/", peek == "*" {
                inBlockComment = true
                index = source.index(after: next)
                continue
            } else {
                if char == "\"" { inString = true }
                result.append(char)
            }
            index = next
        }
        return result
    }
}

final class HermesInboxNotificationTests: XCTestCase {
    func testCompletedResultsHaveStableIdentityAndSessionDestination() {
        let completed: [String: Any] = ["session_id": "cron-123", "job_name": "日报",
            "preview": "已完成", "delivered_at": 1_700_000_000.0,
            "unread": true, "running": false]
        var running = completed
        running["session_id"] = "cron-456"
        running["running"] = true
        let result = HermesInboxNotification.decode(["items": [completed, completed, running]])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.id, "hermes.inbox:cron-123")
        XCTAssertEqual(result.first?.refId, "cron-123")
        XCTAssertEqual(result.first?.actionKind, "open_session")
        XCTAssertEqual(result.first?.read, false)
        XCTAssertEqual(HermesInboxNotification.sessionID(result[0].id), "cron-123")
        XCTAssertNil(HermesInboxNotification.sessionID("another-source"))
    }

    func testIncompleteAndMalformedResultsAreIgnored() {
        XCTAssertTrue(HermesInboxNotification.decode(["items": [["session_id": "x"]]]).isEmpty)
        XCTAssertTrue(HermesInboxNotification.decode([:]).isEmpty)
    }
}
