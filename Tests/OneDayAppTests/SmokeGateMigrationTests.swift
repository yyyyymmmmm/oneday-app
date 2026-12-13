import Foundation
import OneDayCore
import XCTest

@testable import OneDayApp

/// 这些测试也会在日用安装上运行。每例只操作独立偏好域、内存身份账和临时头像目录。
/// AppState 初始化会装载全局身份档案，因此这里直接调用可隔离的迁移和持久化接口。
@MainActor
final class SmokeGateMigrationTests: XCTestCase {
    private func makeDefaults() throws -> UserDefaults {
        let suite = "SmokeGateMigrationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        return defaults
    }

    /// 仅注入回写结果。迁移计划、失败折叠与本地存量读取均调用生产逻辑。
    func testHostedTestsUseEphemeralCredentials() throws {
        #if DEBUG
        // Never try a production key, even if an environment change breaks host detection.
        let key = "fixture." + UUID().uuidString
        XCTAssertTrue(HostedAppTests.active)
        guard HostedAppTests.active else { return }
        defer { KeychainStore.delete(account: key) }
        KeychainStore.save("temporary", account: key)
        XCTAssertEqual(HostedAppTests.credentials.withLock { $0[key] }, "temporary")
        XCTAssertEqual(KeychainStore.readResult(account: key), .found("temporary"))
        XCTAssertEqual(KeychainStore.read(account: key), "temporary")
        KeychainStore.delete(account: key)
        XCTAssertEqual(KeychainStore.readResult(account: key), .notFound)
        #endif
    }

    func testA2MigrationFailureRetainsStock() throws {
        let defaults = try makeDefaults()
        defaults.set(["server:fixture-b"], forKey: "sideChats.archivedKeys")
        let ledger = SessionLedger(defaults: defaults, identityStore: MemoryIdentityValueStore())
        let sideChats = SideChatStore(defaults: defaults)
        sideChats.setTitleOverride("存量标题", for: "fixture-a")
        let overrides = SideChatStore(defaults: defaults).titleOverrides
        let plan = SessionMigration.plan(titleOverrides: overrides, archivedKeys: ledger.archivedKeys)
        XCTAssertEqual(plan, [
            .init(sessionID: "fixture-a", kind: .rename(title: "存量标题")),
            .init(sessionID: "fixture-b", kind: .archive)
        ])
        let outcome = SessionMigration.fold(
            plan: plan, failureReasons: Dictionary(plan.map { ($0, "回写失败") }, uniquingKeysWith: { first, _ in first }),
            titleOverrides: overrides, archivedKeys: ledger.archivedKeys
        )
        XCTAssertEqual(outcome.failures.map(\.item), plan)
        XCTAssertEqual(outcome.remainingTitleOverrides, ["fixture-a": "存量标题"])
        XCTAssertEqual(outcome.remainingArchivedKeys, ["server:fixture-b"])
    }

    /// 旧全局模型没有会话和来源信息，不能占用独立会话的模型选择。
    func testLegacyGlobalChoiceDoesNotOverrideServerRoute() throws {
        let defaults = try makeDefaults()
        defaults.set("deepseek-v4-pro", forKey: "chatModelID")
        XCTAssertTrue(AppPreferences.loadSessionModelChoices(defaults: defaults).isEmpty)

        let key = AppState.sessionModelKey(serverSessionID: nil, threadID: UUID())
        let choice = ChatModelChoice(model: "deepseek-flash", providerField: "custom")
        AppPreferences.saveSessionModelChoices([key: choice], defaults: defaults)
        let restored = AppPreferences.loadSessionModelChoices(defaults: defaults)
        XCTAssertEqual(restored, [key: choice])
        XCTAssertNil(restored["main"])
        XCTAssertEqual(defaults.string(forKey: "chatModelID"), "deepseek-v4-pro")
    }

    /// 旧文件清理固定指向应用支持目录，无法注入。只验证旧值裁决和独立缓存回读。
    func testA2AgentProfileLegacyDecisionAndIsolatedCacheReload() throws {
        let defaults = try makeDefaults()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SmokeGateMigrationTests." + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let presetID = try XCTUnwrap(AgentAvatarPreset.all.first { $0.id != AgentAvatarPreset.defaultID }?.id)
        let soulAt = Date(timeIntervalSince1970: 1_700_000_000)
        let name = IdentityLegacyMigration.effectiveName(
            override: nil, provenance: nil, soulName: "存量魂名", soulUpdatedAt: soulAt
        )
        let avatar = IdentityLegacyMigration.effectiveAvatar(
            aiPresetID: nil, aiItemID: nil, aiUpdatedAt: nil,
            user: .preset(id: presetID), userSelectedAt: nil, userEverSelected: true
        )
        XCTAssertFalse(name.needsPush)
        XCTAssertTrue(avatar.userWon)
        guard case .preset(let selection) = try XCTUnwrap(avatar.selection) else {
            return XCTFail("旧预置头像应保留")
        }
        let store = AgentProfileStore(defaults: defaults, directory: directory)
        store.applyName(try XCTUnwrap(name.name), serverUpdatedAt: soulAt)
        XCTAssertTrue(store.applyAvatarFromSync(
            cache: IdentityAvatarCache(
                selection: .preset(id: selection), itemID: nil, serverUpdatedAt: nil, cachedAt: soulAt
            ),
            imageData: nil
        ))
        let restored = AgentProfileStore(defaults: defaults, directory: directory)
        XCTAssertEqual(restored.nameCache?.name, "存量魂名")
        XCTAssertEqual(restored.avatarCache?.selection, .preset(id: presetID))
    }

    func testA2SideChatStoreReloadsLegacyMainFlags() throws {
        let defaults = try makeDefaults()
        defaults.set("fixture-main", forKey: "sideChats.mainServerSessionID")
        defaults.set(true, forKey: "sideChats.mainServerSeeded")
        defaults.set(true, forKey: "sideChats.mainServerConfirmed")
        defaults.set(try JSONEncoder().encode(["fixture-a": "存量标题"]), forKey: "sideChats.titleOverrides")
        defaults.set(["server:fixture-b"], forKey: "sideChats.archivedKeys")

        let ledger = SessionLedger(defaults: defaults, identityStore: MemoryIdentityValueStore())
        XCTAssertEqual(ledger.mainServerSessionID, "fixture-main")
        XCTAssertTrue(ledger.mainServerSeeded)
        XCTAssertTrue(ledger.mainServerConfirmed)
        XCTAssertTrue(ledger.archivedKeys.contains("server:fixture-b"))
        let sideChats = SideChatStore(defaults: defaults)
        XCTAssertEqual(sideChats.titleOverrides["fixture-a"], "存量标题")
    }
}
