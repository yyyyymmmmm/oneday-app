import OneDayCore
import XCTest
@testable import OneDayApp

/// 缓存 C1 新鲜度门钉测（§367.6）：门纯值判定＋三
/// 店假客户端请求计数——首拉 1 轮、TTL 内二次读触
/// 发＝0 请求、过期＝1 轮、写后回读不经门仍全量
@MainActor
final class CacheFreshnessGateC1Tests: XCTestCase {

    private func isolatedSnapshot() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeAppState() -> AppState {
        AppState(client: DemoHermesClient(), demoMode: .connected)
    }

    // MARK: - 门纯值判定

    func testGateNeverLoadedIsNotFresh() {
        let gate = FreshnessGate(ttl: 60)
        XCTAssertFalse(
            gate.isFresh(configKey: "https://a", now: Date())
        )
    }

    func testGateFreshWithinTTLAndStaleAtBoundary() {
        var gate = FreshnessGate(ttl: 60)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        gate.stamp(configKey: "https://a", now: t0)
        XCTAssertTrue(gate.isFresh(
            configKey: "https://a", now: t0.addingTimeInterval(59)
        ))
        XCTAssertFalse(gate.isFresh(
            configKey: "https://a", now: t0.addingTimeInterval(60)
        ))
    }

    func testGateConfigKeyChangeOrNilIsNotFresh() {
        var gate = FreshnessGate(ttl: 60)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        gate.stamp(configKey: "https://a", now: t0)
        XCTAssertFalse(gate.isFresh(
            configKey: "https://b", now: t0.addingTimeInterval(5)
        ))
        XCTAssertFalse(gate.isFresh(
            configKey: nil, now: t0.addingTimeInterval(5)
        ))
    }

    // MARK: - 动态店计数

    func testFeedPullOnlyReads() async {
        let script = BridgeScript()
        let store = FeedStore(client: ScriptedBridgeClient(script: script), snapshotFileURL: isolatedSnapshot())
        store.startPullRefresh(appState: makeAppState())
        await store.refreshFeedback.waitUntilSettled()
        XCTAssertEqual(script.feedPostsCount, 1)
        XCTAssertEqual(store.refreshFeedback.phase, .finished(0))
    }

    func testFeedGateCountsRequests() async {
        let script = BridgeScript()
        let store = FeedStore(
            client: ScriptedBridgeClient(script: script), snapshotFileURL: isolatedSnapshot()
        )
        let appState = makeAppState()
        let t0 = Date()

        await store.loadIfNeeded(appState: appState, now: t0)
        XCTAssertEqual(script.feedPostsCount, 1)
        XCTAssertEqual(store.loadState, .ready)

        // TTL 内二次读触发：零请求
        await store.loadIfNeeded(
            appState: appState, now: t0.addingTimeInterval(30)
        )
        XCTAssertEqual(script.feedPostsCount, 1)

        // 过期：再付一轮
        await store.loadIfNeeded(
            appState: appState, now: t0.addingTimeInterval(61)
        )
        XCTAssertEqual(script.feedPostsCount, 2)
    }

    // MARK: - 点子店计数＋写后回读不经门

    func testIdeasGateCountsAndWriteRefetchBypassesGate() async {
        let script = BridgeScript()
        let store = IdeasStore(
            client: ScriptedBridgeClient(script: script), snapshotFileURL: isolatedSnapshot()
        )
        let appState = makeAppState()
        let t0 = Date()

        await store.loadIfNeeded(appState: appState, now: t0)
        XCTAssertEqual(script.ideasCount, 1)

        await store.loadIfNeeded(
            appState: appState, now: t0.addingTimeInterval(30)
        )
        XCTAssertEqual(script.ideasCount, 1)

        // 写路径不经门：门内仍走 create→整表回读确认
        let created = await store.create(
            appState: appState, title: "新点子", detail: "",
            goalId: nil, category: nil
        )
        XCTAssertTrue(created)
        XCTAssertEqual(script.createIdeaCount, 1)
        XCTAssertEqual(script.ideasCount, 2)

        // 回读已落账新鲜度：过期点再触发才再付一轮
        await store.loadIfNeeded(
            appState: appState, now: t0.addingTimeInterval(61)
        )
        XCTAssertEqual(script.ideasCount, 3)
    }

    func testIdeaCaptureReusesRequestAfterLostReadbackAcrossStoreRecreation() async {
        let script = BridgeScript()
        let client = ScriptedBridgeClient(script: script)
        let appState = makeAppState()
        let title = UUID().uuidString
        let store = IdeasStore(client: client, snapshotFileURL: isolatedSnapshot())
        script.ideasStaleReads = 1
        let unconfirmed = await store.create(appState: appState, title: title, detail: "", goalId: nil, category: nil)
        XCTAssertFalse(unconfirmed)
        let reopened = IdeasStore(client: client, snapshotFileURL: isolatedSnapshot())
        let confirmed = await reopened.create(appState: appState, title: title, detail: "", goalId: nil, category: nil)
        XCTAssertTrue(confirmed)
        let next = await reopened.create(appState: appState, title: title, detail: "", goalId: nil, category: nil)
        XCTAssertTrue(next)
        guard script.createdRequestIDs.count == 3 else { return XCTFail("Expected three request IDs") }
        XCTAssertEqual(script.createdRequestIDs[0], script.createdRequestIDs[1])
        XCTAssertNotEqual(script.createdRequestIDs[1], script.createdRequestIDs[2])
    }

    // MARK: - 目标店新鲜度门（只认 kanban，演示板出演）

    func testGoalsGateSkipsWithinTTL() async {
        let store = GoalsStore(snapshotFileURL: isolatedSnapshot())
        let appState = makeAppState()
        let t0 = Date()

        await store.loadIfNeeded(appState: appState, now: t0)
        XCTAssertEqual(store.loadState, .ready)
        XCTAssertFalse(store.goals.isEmpty)
        let loaded = store.goals

        // TTL 内二次读触发：门挡住，内容不变
        await store.loadIfNeeded(
            appState: appState, now: t0.addingTimeInterval(30)
        )
        XCTAssertEqual(store.goals, loaded)

        // 过期：再付一轮，仍 ready（演示板时间戳
        // 随生成时刻走，只比 id 序不比全等）
        await store.loadIfNeeded(
            appState: appState, now: t0.addingTimeInterval(61)
        )
        XCTAssertEqual(store.loadState, .ready)
        XCTAssertEqual(store.goals.map(\.id), loaded.map(\.id))
    }
}

/// 刷新相位残留钉测（状态残留实锤三）：Feed/Ideas
/// 下拉刷新切账号早退曾把 phase 停在 reading，begin
/// 恒 nil、此后永远刷不动。两道防线各钉一测：早退
/// abandon 立即复位；所有者身亡无复位时 begin 见陈
/// 旧进行态自愈接管，且不许抢新鲜进行态
@MainActor
final class ContentRefreshFeedbackResidueTests: XCTestCase {

    func testForegroundTimeoutAllowsRetryAndRejectsLateResult() async throws {
        let feedback = ContentRefreshFeedback()
        let first = try XCTUnwrap(feedback.begin())
        feedback.update(.reading, token: first)

        await feedback.waitUntilSettled(limit: .zero)

        guard case .failed = feedback.phase else { return XCTFail("Expected a visible timeout") }
        let retry = try XCTUnwrap(feedback.begin())
        feedback.update(.reading, token: retry)
        feedback.finishReading(.finished(1), token: first)
        XCTAssertEqual(feedback.phase, .reading)
        feedback.finishReading(.finished(0), token: retry)
        feedback.finishReading(.finished(1), token: retry)
        XCTAssertEqual(feedback.phase, .finished(0))
    }

    func testAbandonResetsPhaseSoNextBeginWorks() {
        let feedback = ContentRefreshFeedback()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let token = feedback.begin(now: t0)
        XCTAssertNotNil(token)
        feedback.update(.reading, token: token!, now: t0)
        // 进行中第二记 begin 被挡（防双跑不变）
        XCTAssertNil(feedback.begin(now: t0.addingTimeInterval(1)))
        // 切账号早退复位：相位回 nil、下一记可 begin
        feedback.abandon(token: token!)
        XCTAssertNil(feedback.phase)
        XCTAssertNotNil(feedback.begin(now: t0.addingTimeInterval(2)))
        // 旧轮迟到 update 被 token 围栏挡下，不复活残留
        feedback.update(.finished(3), token: token!)
        XCTAssertEqual(feedback.phase, .requesting)
    }

    func testBeginSelfHealsStaleInProgress() {
        let feedback = ContentRefreshFeedback()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let token = feedback.begin(now: t0)
        XCTAssertNotNil(token)
        // 陈旧上限内不许抢（真在飞的轮次受保护）
        XCTAssertNil(feedback.begin(
            now: t0.addingTimeInterval(
                ContentRefreshFeedback.staleInProgressLimit - 1
            )
        ))
        // 超上限＝所有者已身亡/早退未复位：begin 接管
        let healed = feedback.begin(
            now: t0.addingTimeInterval(
                ContentRefreshFeedback.staleInProgressLimit
            )
        )
        XCTAssertNotNil(healed)
        XCTAssertNotEqual(healed, token)
        XCTAssertEqual(feedback.phase, .requesting)
        // 旧轮 abandon 不许误清已被接管的新轮
        feedback.abandon(token: token!)
        XCTAssertEqual(feedback.phase, .requesting)
    }

    func testReadingTransitionRestartsStaleClock() {
        let feedback = ContentRefreshFeedback()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let token = feedback.begin(now: t0)!
        // 生成段耗满 39 秒才转 reading：陈旧钟重起算，
        // 读取段不被生成段耗时误判身亡
        let readingAt = t0.addingTimeInterval(39)
        feedback.update(.reading, token: token, now: readingAt)
        XCTAssertNil(feedback.begin(
            now: readingAt.addingTimeInterval(
                ContentRefreshFeedback.staleInProgressLimit - 1
            )
        ))
        XCTAssertNotNil(feedback.begin(
            now: readingAt.addingTimeInterval(
                ContentRefreshFeedback.staleInProgressLimit
            )
        ))
    }
}
