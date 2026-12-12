import XCTest
import OneDayCore
@testable import OneDayApp

@MainActor
final class CronStoreRefreshTests: XCTestCase {
    private func jobs(_ ids: [String]) throws -> [CronJob] {
        let data = try JSONSerialization.data(withJSONObject: ids.map { ["id": $0] })
        return try JSONDecoder().decode([CronJob].self, from: data)
    }

    func testEmptyListIsFreshAcrossHubReentryUntilTTLAndPullBypassesCache() async {
        let app = AppState(client: DemoHermesClient(), demoMode: .connected)
        var now = Date()
        var calls = 0
        let store = CronStore(appState: app, now: { now }, fetchJobs: {
            calls += 1
            return []
        })
        await store.loadIfNeeded()
        XCTAssertTrue(store.hasLoaded)
        now.addTimeInterval(FreshnessGate.standardListTTL - 1)
        await store.loadIfNeeded()
        XCTAssertEqual(calls, 1)
        now.addTimeInterval(1)
        await store.loadIfNeeded()
        XCTAssertEqual(calls, 2)
        await store.refresh()
        await store.loadIfNeeded()
        XCTAssertEqual(calls, 3)
    }

    func testHelloReusesRecentSnapshotButCronChangeAlwaysReloads() async {
        let app = AppState(client: DemoHermesClient(), demoMode: .connected)
        var calls = 0
        var now = Date()
        let store = CronStore(appState: app, now: { now }, fetchJobs: {
            calls += 1
            return []
        })
        await store.loadIfNeeded()
        await store.handleGatewaySignal(.gatewayReady)
        await store.handleGatewaySignal(.gatewayReady)
        XCTAssertEqual(calls, 1)
        await store.handleGatewaySignal(.changed)
        XCTAssertEqual(calls, 2)
        now.addTimeInterval(FreshnessGate.standardListTTL)
        await store.handleGatewaySignal(.gatewayReady)
        XCTAssertEqual(calls, 3)
    }

    func testFailureCanRetryAndLaterFailureKeepsLastGoodSnapshot() async throws {
        let app = AppState(client: DemoHermesClient(), demoMode: .connected)
        let rows = try jobs(["a", "", "a", "b"])
        var calls = 0
        let store = CronStore(appState: app, fetchJobs: {
            calls += 1
            if calls == 1 || calls == 3 { throw HermesError.transientNetwork }
            return rows
        })
        await store.loadIfNeeded()
        XCTAssertFalse(store.hasLoaded)
        XCTAssertNotNil(store.errorMessage)
        await store.loadIfNeeded()
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.jobs.map(\.id), ["a", "b"])
        await store.refresh()
        XCTAssertTrue(store.hasLoaded)
        XCTAssertTrue(store.loadFailed)
        XCTAssertEqual(store.jobs.map(\.id), ["a", "b"])
        await store.loadIfNeeded()
        XCTAssertEqual(calls, 4)
        XCTAssertFalse(store.loadFailed)
    }

    func testOverlappingReadsShareOneFetchEvenWhenFirstViewLeaves() async {
        let app = AppState(client: DemoHermesClient(), demoMode: .connected)
        var calls = 0
        var pending: CheckedContinuation<Void, Never>?
        let store = CronStore(appState: app, fetchJobs: {
            calls += 1
            if calls == 1 { await withCheckedContinuation { pending = $0 } }
            return []
        })
        let first = Task { await store.loadIfNeeded() }
        for _ in 0..<1_000 where pending == nil { await Task.yield() }
        guard pending != nil else { return XCTFail("First request did not start") }
        first.cancel()
        let resume = Task { @MainActor in
            await Task.yield()
            pending?.resume()
        }
        await store.handleGatewaySignal(.gatewayReady)
        XCTAssertTrue(store.hasLoaded)
        XCTAssertEqual(calls, 1)
        await first.value
        await resume.value
    }

    func testChangeDuringReadRequiresFreshSnapshotBeforeCompletion() async throws {
        let app = AppState(client: DemoHermesClient(), demoMode: .connected)
        let old = try jobs(["old"])
        let new = try jobs(["new"])
        var calls = 0
        var pending: CheckedContinuation<Void, Never>?
        let store = CronStore(appState: app, fetchJobs: {
            calls += 1
            if calls == 1 {
                await withCheckedContinuation { pending = $0 }
                return old
            }
            return new
        })
        let initial = Task { await store.loadIfNeeded() }
        for _ in 0..<1_000 where pending == nil { await Task.yield() }
        guard pending != nil else { return XCTFail("First request did not start") }
        Task { @MainActor in pending?.resume() }
        await store.refreshAfterChange()
        await initial.value
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(store.jobsRevision, 1)
        XCTAssertEqual(store.jobs.map(\.id), ["new"])
        let monitors = app.sharedMonitorsStore()
        monitors.installCronSnapshot(store, appState: app)
        XCTAssertEqual(monitors.monitors.map(\.id), ["new"])
        XCTAssertEqual(monitors.loadState, .ready)
    }

    func testDisconnectWhileLoadingIgnoresOldResponse() async throws {
        let app = AppState(client: DemoHermesClient(), demoMode: .connected)
        let previous = app.sharedCronStore()
        let rows = try jobs(["private"])
        let store = CronStore(appState: app, fetchJobs: {
            app.disconnect()
            return rows
        })
        await store.loadIfNeeded()
        XCTAssertFalse(store.hasLoaded)
        XCTAssertTrue(store.jobs.isEmpty)
        XCTAssertFalse(store.belongsToCurrentAccount)
        XCTAssertFalse(previous === app.sharedCronStore())
    }
}
