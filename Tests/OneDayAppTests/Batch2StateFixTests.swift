import OneDayCore
import XCTest
@testable import OneDayApp

/// 批次二状态页两件钉测：
/// ③重连触发漏刷新——触发闸合并/补跑/成功才记账；
/// ④目标页布局两套——任务与布局同板同批加载、
/// 分类保存失败明示。场景走演示客户端真链路
/// （看板两块、布局文件面、上传恒拒）。
@MainActor
final class Batch2StateFixTests: XCTestCase {

    private func isolatedSnapshot() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
        return url
    }

    private func makeAppState() -> AppState {
        AppState(
            client: DemoHermesClient(), demoMode: .connected
        )
    }

    // MARK: - ③ 触发闸

    func testGateFailureDoesNotRecordAndRetryRuns() {
        var gate = CoalescingTriggerGate()
        XCTAssertTrue(gate.request(key: "srv#1#0"))
        XCTAssertEqual(
            gate.finishPass(success: false, key: "srv#1#0"),
            .done
        )
        XCTAssertNil(gate.completedKey)
        // 弱网失败后同连接下一次触发照旧重试
        XCTAssertTrue(gate.request(key: "srv#1#0"))
        XCTAssertEqual(
            gate.finishPass(success: true, key: "srv#1#0"),
            .done
        )
        XCTAssertEqual(gate.completedKey, "srv#1#0")
        // 同键已成功：不重复全量拉；换键照跑
        XCTAssertFalse(gate.request(key: "srv#1#0"))
        XCTAssertTrue(gate.request(key: "srv#1#1"))
        XCTAssertEqual(
            gate.finishPass(success: true, key: "srv#1#1"),
            .done
        )
    }

    func testGateCoalescesRuntimeTriggersIntoOneRerun() {
        var gate = CoalescingTriggerGate()
        XCTAssertTrue(gate.request(key: "a"))
        // 运行期三次触发合并成一次补跑，键取最新
        XCTAssertFalse(gate.request(key: "b"))
        XCTAssertFalse(gate.request(key: "b"))
        XCTAssertFalse(gate.request(key: "c"))
        XCTAssertEqual(
            gate.finishPass(success: true, key: "a"),
            .rerun(key: "c")
        )
        XCTAssertTrue(gate.isRunning)
        XCTAssertEqual(
            gate.finishPass(success: true, key: "c"),
            .done
        )
        XCTAssertFalse(gate.isRunning)
        XCTAssertEqual(gate.completedKey, "c")
    }

    func testGatePendingSameKeyRerunsAfterSuccess() {
        var gate = CoalescingTriggerGate()
        XCTAssertTrue(gate.request(key: "a"))
        // 本轮快照可能早于该触发：同键成功也不吞
        XCTAssertFalse(gate.request(key: "a"))
        XCTAssertEqual(
            gate.finishPass(success: true, key: "a"),
            .rerun(key: "a")
        )
        XCTAssertEqual(
            gate.finishPass(success: true, key: "a"),
            .done
        )
    }

    func testGatePendingAfterFailureRerunsOnceOnly() {
        var gate = CoalescingTriggerGate()
        XCTAssertTrue(gate.request())
        XCTAssertFalse(gate.request())
        XCTAssertFalse(gate.request())
        XCTAssertEqual(
            gate.finishPass(success: false),
            .rerun(key: nil)
        )
        // 补跑再失败且无新触发：收尾，不自旋重试
        XCTAssertEqual(
            gate.finishPass(success: false),
            .done
        )
        XCTAssertFalse(gate.isRunning)
        // 下一次外部触发仍可开跑
        XCTAssertTrue(gate.request())
        XCTAssertEqual(
            gate.finishPass(success: true), .done
        )
    }

    func testGateResetClearsCompletedAndPending() {
        var gate = CoalescingTriggerGate()
        XCTAssertTrue(gate.request(key: "a"))
        XCTAssertFalse(gate.request(key: "b"))
        gate.reset()
        XCTAssertFalse(gate.isRunning)
        XCTAssertFalse(gate.hasPendingRerun)
        XCTAssertNil(gate.completedKey)
        XCTAssertTrue(gate.request(key: "a"))
    }

    // MARK: - ④ 同板同批加载

    func testLoadInstallsTasksAndLayoutTogether() async {
        let store = GoalsStore(
            snapshotFileURL: isolatedSnapshot()
        )
        await store.load(appState: makeAppState())
        XCTAssertEqual(store.loadState, .ready)
        XCTAssertFalse(store.goals.isEmpty)
        // 布局随任务同批就绪，不靠页面另拉一轮
        XCTAssertTrue(store.organizer.ready)
        XCTAssertNil(store.organizer.error)
        XCTAssertEqual(
            store.organizationRows.count, store.goals.count
        )
    }

    func testSelectBoardLoadsNewBoardLayout() async {
        let store = GoalsStore(
            snapshotFileURL: isolatedSnapshot()
        )
        let appState = makeAppState()
        await store.load(appState: appState)
        XCTAssertEqual(
            store.activeBoardSlug, KanbanContract.boardSlug
        )
        XCTAssertTrue(store.organizer.ready)

        await store.selectBoard("default", appState: appState)
        XCTAssertEqual(store.activeBoardSlug, "default")
        XCTAssertEqual(store.loadState, .ready)
        XCTAssertFalse(store.goals.isEmpty)
        // 切板清旧布局后必须加载新板布局（旧病：
        // reset 后无人加载，ready 恒 false、分类
        // 全靠推断、排序归零）
        XCTAssertTrue(store.organizer.ready)
        XCTAssertNil(store.organizer.error)
        XCTAssertEqual(
            store.organizationRows.count, store.goals.count
        )
    }

    // MARK: - ④ 分类保存失败明示

    func testSetCategoryFailureIsExplicitNotFakeSuccess() async throws {
        let store = GoalsStore(
            snapshotFileURL: isolatedSnapshot()
        )
        let appState = makeAppState()
        await store.load(appState: appState)
        let goalID = try XCTUnwrap(store.goals.first?.id)
        // 演示客户端上传恒拒：保存必须如实失败＋
        // 行内提示，旧桩恒回 true 是假成功
        let saved = await store.setCategory(
            appState: appState, goalID: goalID,
            category: .health
        )
        XCTAssertFalse(saved)
        XCTAssertNotNil(store.notes[goalID])
        XCTAssertNil(store.organizer.records[goalID])
    }

    func testSetCategoryUnknownGoalFailsWithNote() async {
        let store = GoalsStore(
            snapshotFileURL: isolatedSnapshot()
        )
        let saved = await store.setCategory(
            appState: makeAppState(), goalID: "nope",
            category: .finance
        )
        XCTAssertFalse(saved)
        XCTAssertNotNil(store.notes["nope"])
    }

    func testEffectiveCategoryReadsLayoutRecord() async throws {
        let store = GoalsStore(
            snapshotFileURL: isolatedSnapshot()
        )
        await store.load(appState: makeAppState())
        let goalID = try XCTUnwrap(store.goals.first?.id)
        store.organizer.record(GoalPlacement(
            id: goalID, position: 2048,
            category: .career, categoryIsExplicit: true,
            isTask: true
        ))
        XCTAssertEqual(
            store.effectiveCategory(goalID: goalID), .career
        )
        XCTAssertEqual(
            store.organizationRows
                .first { $0.id == goalID }?.position,
            2048
        )
    }

    func testOrganizerSaveGuardFailureSetsError() async {
        let organizer = GoalOrganizer()
        let appState = makeAppState()
        await organizer.load(app: appState, board: "board-oneday")
        XCTAssertTrue(organizer.ready)
        // 移动到自己下级：前置校验失败也必须明示
        let saved = await organizer.save(
            GoalPlacement(id: "t1", parent: "t1"),
            app: appState, board: "board-oneday"
        )
        XCTAssertFalse(saved)
        XCTAssertNotNil(organizer.error)
    }

    func testOrganizerConcurrentSameBoardLoadsCoalesce() async {
        let organizer = GoalOrganizer()
        let appState = makeAppState()
        async let first: Void = organizer.load(
            app: appState, board: "board-oneday"
        )
        async let second: Void = organizer.load(
            app: appState, board: "board-oneday"
        )
        _ = await (first, second)
        XCTAssertTrue(organizer.ready)
        XCTAssertNil(organizer.error)
    }

    // MARK: - 结构钉（旧形态不许回潮）

    private func source(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: root.appendingPathComponent(relative),
            encoding: .utf8
        )
    }

    func testReconnectGateWiringPins() throws {
        let root = try source(
            "Sources/OneDayApp/OneDayApp.swift"
        )
        XCTAssertFalse(root.contains("lastSessionReconcileKey"))
        XCTAssertTrue(root.contains("sessionReconcileGate"))
        let ledger = try source(
            "Sources/OneDayApp/SessionLedger.swift"
        )
        XCTAssertTrue(ledger.contains("async -> Bool"))
        let appState = try source(
            "Sources/OneDayApp/AppState.swift"
        )
        XCTAssertFalse(
            appState.contains("lastSceneActiveLifecyclePassAt")
        )
        XCTAssertTrue(appState.contains("lifecycleGate"))
        let runReconcile = try source(
            "Sources/OneDayApp/AppState+RunReconcile.swift"
        )
        XCTAssertTrue(
            runReconcile.contains("appRunReconcileGate")
        )
        XCTAssertFalse(
            runReconcile.contains("appRunReconcilePassInFlight")
        )
    }

    func testGoalsLayoutWiringPins() throws {
        let store = try source(
            "Sources/OneDayApp/GoalsStore.swift"
        )
        XCTAssertTrue(
            store.contains(
                "organizer.load(\n                app: appState, board: \"board-\" + targetBoard"
            )
        )
        XCTAssertFalse(store.contains("恒成功"))
        let view = try source(
            "Sources/OneDayApp/GoalsView.swift"
        )
        XCTAssertFalse(view.contains("store.organizer.save"))
        XCTAssertTrue(view.contains("store.setCategory"))
        XCTAssertFalse(
            view.contains("async let organizer")
        )
        let form = try source(
            "Sources/OneDayApp/GoalFormViews.swift"
        )
        XCTAssertTrue(form.contains("effectiveCategory"))
    }
}
