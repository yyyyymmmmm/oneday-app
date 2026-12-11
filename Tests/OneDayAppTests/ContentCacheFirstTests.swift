import Foundation
import OneDayCore
import XCTest
@testable import OneDayApp

/// 三内容面缓存优先钉测（2026-12-02，用户亲点修复）：
/// 内容落盘＋种子先行、失败保旧内容、空结果不覆写、
/// 开启态落盘不回落。理由：修复前三面正文零落盘、
/// 桥读 try? 把失败收敛成假空整表覆写、isEnabled 靠
/// 内存 job——弱网冷启即「未开启」／空白／报错。本
/// 套钉住状态机四格（成功／失败 × 有缓存／无缓存）
/// 与 DTO 全字段往返，防回漂
@MainActor
final class ContentCacheFirstTests: XCTestCase {

    private func makeAppState() -> AppState {
        AppState(client: DemoHermesClient(), demoMode: .connected)
    }

    /// 全抛桩夹具：看板路抛错，出演断网刷新失败
    private func makeFailingAppState() -> AppState {
        AppState(client: FailingHermesClient(), demoMode: .connected)
    }

    private func tempSnapshotURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "oneday-cachefix-\(UUID().uuidString)-\(name)"
            )
    }

    private func samplePost(id: String) -> BridgeFeedPost {
        BridgeFeedPost(
            id: id, kind: .research, title: "缓存帖 \(id)",
            body: "正文", createdAt: 1_700_000_000
        )
    }

    private func sampleIdea(id: String) -> BridgeIdea {
        BridgeIdea(
            id: id, title: "缓存点子 \(id)", detail: "细节",
            goalId: nil, createdAt: 1_700_000_000
        )
    }

    // MARK: - DTO 全字段往返

    func testFeedPostDTORoundTripPreservesAllFields() {
        // 理由（2026-12-02）：落盘镜像漏字段＝冷启种
        // 子与服务端真值不等，呈现会悄悄丢来源卡／
        // 点赞态——逐字段满配往返钉死
        let post = BridgeFeedPost(
            id: "cachefix-full-post", kind: .research,
            title: "满配帖", body: "正文 **粗**",
            refs: [BridgeFeedRef(type: "goal", id: "g1", goalId: "g1")],
            links: [BridgeFeedLink(title: "原文", url: "https://example.com/a")],
            why: "与目标相关",
            images: [BridgeFeedImage(url: "https://example.com/i.png", sourceUrl: "https://example.com/p")],
            sourceCard: BridgeFeedSourceCard(
                kind: "repo", name: "仓库", description: "描述",
                url: "https://example.com/r", imageUrl: "https://example.com/c.png",
                facts: [BridgeFeedCardFact(label: "星", value: "42")]
            ),
            direction: "GitHub 热门", createdAt: 123.5,
            expiresAt: 999.0, readAt: 500.0, emoji: "🔥",
            likedAt: 600.0, category: "开源", usefulness: 0.75,
            eventKind: "idea"
        )
        XCTAssertEqual(FeedPostCacheDTO(post).post, post)
    }

    func testIdeaDTORoundTripPreservesAllFields() {
        let idea = BridgeIdea(
            id: "cachefix-full-idea", title: "满配点子",
            detail: "细节", goalId: "g1", createdAt: 42.0,
            source: .generated, evidence: "依据",
            evidenceRef: "ref", anchorId: "a1",
            dismissReason: nil, status: .pending,
            taskId: "t1", expiresAt: 100.0, emoji: "💡",
            category: "career",
            deliverables: [BridgeIdeaDeliverable(name: "稿", summary: "摘要")],
            domain: "事业", categoryLabel: "事业类",
            kind: .routine
        )
        XCTAssertEqual(IdeaCacheDTO(idea).idea, idea)
    }

    func testGoalDTORoundTripPreservesEntryAndActivity() {
        let goal = BridgeGoal(
            id: "cachefix-full-goal", title: "满配目标",
            note: "备注", entriesFingerprint: "fp1",
            createdAt: 10.0, updatedAt: 20.0,
            status: .active, completedAt: nil,
            parentId: "parent", source: .manual,
            category: .career,
            latestEntry: BridgeGoalEntry(
                id: "e1", goalId: "cachefix-full-goal",
                body: "进展正文", source: .agent,
                createdAt: 15.0, title: "条目标题",
                origin: "bookkeeping"
            ),
            activity: BridgeGoalActivity(
                state: .running, label: "正在办",
                since: 11.0,
                focusTask: BridgeGoalActivity.FocusTask(
                    id: "task1", title: "焦点任务", status: "running"
                ),
                runningCount: 2, blockedCount: 1,
                failedCount: 0, waitingCount: 3,
                doneCount: 4, cancelledCount: 0,
                linkedCount: 6, missingCount: 1,
                latestProgress: BridgeGoalActivity.LatestProgress(
                    text: "最新进展", at: 19.0
                ),
                lastActivityAt: 19.5, polledAt: 20.0,
                note: "注记"
            )
        )
        XCTAssertEqual(GoalCacheDTO(goal).goal, goal)
    }

    func testGenerationInfoDTORoundTrip() {
        let info = BridgeGenerationInfo(
            lastRunAt: 100.0, nextRunAt: 200.0, running: true,
            history: [BridgeGenerationRun(
                at: 90.0, trigger: "cron", status: "ok",
                produced: 3, dropped: 1
            )]
        )
        XCTAssertEqual(GenerationInfoCacheDTO(info).info, info)
    }

    func testCronJobDTORoundTripPreservesSwitchFields() {
        // 理由（2026-12-02）：路径乙的落盘真值靠
        // CronJob 线格式往返——enabled／计划／名字
        // 任一丢失，冷启开关态即失真
        let json = """
        {"id":"job-feed-1","name":"oneday 每日动态 调研",
         "prompt":"生成动态","enabled":true,"state":"scheduled",
         "deliver":"local","model":"m","provider":"p",
         "schedule_display":"每天 07:30",
         "schedule":{"kind":"cron","expr":"30 7 * * *"},
         "last_run_at":"2026-12-01T23:00:00Z",
         "next_run_at":"2026-12-02T23:30:00Z",
         "last_error":null,"is_system":false}
        """
        let original = try! JSONDecoder().decode(
            CronJob.self, from: Data(json.utf8)
        )
        let restored = CronJobCacheDTO(original).job
        XCTAssertEqual(restored?.id, "job-feed-1")
        XCTAssertEqual(restored?.name, "oneday 每日动态 调研")
        XCTAssertEqual(restored?.enabled, true)
        XCTAssertEqual(restored?.scheduleDisplay, "每天 07:30")
        XCTAssertEqual(restored?.scheduleRaw, original.scheduleRaw)
        XCTAssertEqual(restored?.lastRunAt, "2026-12-01T23:00:00Z")
        XCTAssertEqual(restored?.isSystem, false)
    }

    // MARK: - 动态：失败保旧／无缓存诚实失败／空不覆写

    func testFeedFailureKeepsCachedContent() async {
        // 「失败保旧内容」核心断言：落盘后新店冷启，
        // 拉取抛错——内容仍是缓存、状态仍 ready、
        // 新鲜度提示在场
        let url = tempSnapshotURL("FeedListSnapshot-v1.json")
        let appState = makeAppState()
        let post = samplePost(id: "cachefix-feed-1")

        let scriptA = BridgeScript()
        scriptA.feedPostsResult = [post]
        let storeA = FeedStore(
            client: ScriptedBridgeClient(script: scriptA),
            snapshotFileURL: url
        )
        await storeA.load(appState: appState)
        XCTAssertEqual(storeA.posts, [post])
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: url.path),
            "成功拉取后必须落盘"
        )

        let scriptB = BridgeScript()
        scriptB.feedPostsError = .failed("断网")
        let storeB = FeedStore(
            client: ScriptedBridgeClient(script: scriptB),
            snapshotFileURL: url
        )
        let key = try! XCTUnwrap(appState.config?.baseString)
        storeB.seedFromCacheIfNeeded(configKey: key)
        XCTAssertEqual(storeB.posts, [post])
        XCTAssertNil(storeB.staleNoticeText, "读取到缓存后，列表不应短暂多出时间提示行")
        await storeB.load(appState: appState)
        XCTAssertEqual(storeB.posts, [post])
        XCTAssertEqual(storeB.loadState, .ready)
        XCTAssertTrue(storeB.lastRefreshFailed)
        XCTAssertNotNil(storeB.staleNoticeText)
    }

    func testFeedNoCacheFailureIsHonestFailure() async {
        // 无缓存＋失败：诚实失败态，不许冒充空／未开启
        let url = tempSnapshotURL("FeedListSnapshot-v1.json")
        let script = BridgeScript()
        script.feedPostsError = .failed("断网")
        let store = FeedStore(
            client: ScriptedBridgeClient(script: script),
            snapshotFileURL: url
        )
        await store.load(appState: makeAppState())
        XCTAssertTrue(store.posts.isEmpty)
        guard case .failed = store.loadState else {
            return XCTFail("无缓存失败应落 .failed，实际 \(store.loadState)")
        }
        XCTAssertNil(store.staleNoticeText)
    }

    func testFeedEmptyRefreshDoesNotWipeContent() async {
        // 路径甲 Store 侧防线：已持有内容时空结果
        // （撕裂读／假空）不许整表覆写
        let url = tempSnapshotURL("FeedListSnapshot-v1.json")
        let appState = makeAppState()
        let post = samplePost(id: "cachefix-feed-2")
        let script = BridgeScript()
        script.feedPostsResult = [post]
        let store = FeedStore(
            client: ScriptedBridgeClient(script: script),
            snapshotFileURL: url
        )
        await store.load(appState: appState)
        XCTAssertEqual(store.posts, [post])

        script.feedPostsResult = []
        await store.load(appState: appState)
        XCTAssertEqual(store.posts, [post])
        XCTAssertTrue(store.lastRefreshFailed)
    }

    func testFeedServerDeletionConvergesOnNonEmptyRefresh() async {
        // 服务端真删随成功刷新消失（以服务端为准）：
        // 非空新名单整替，删除项不复活
        let url = tempSnapshotURL("FeedListSnapshot-v1.json")
        let appState = makeAppState()
        let p1 = samplePost(id: "cachefix-feed-3a")
        let p2 = samplePost(id: "cachefix-feed-3b")
        let script = BridgeScript()
        script.feedPostsResult = [p1, p2]
        let store = FeedStore(
            client: ScriptedBridgeClient(script: script),
            snapshotFileURL: url
        )
        await store.load(appState: appState)
        script.feedPostsResult = [p2]
        await store.load(appState: appState)
        XCTAssertEqual(store.posts, [p2])
        XCTAssertFalse(store.lastRefreshFailed)
        XCTAssertNil(store.staleNoticeText)
    }

    func testFeedSnapshotFromAnotherServerIsIgnored() async {
        // 换服不串读：别服落盘的快照键不符即弃用，
        // 本服无缓存＋失败仍落诚实失败态
        let url = tempSnapshotURL("FeedListSnapshot-v1.json")
        let payload = FeedListCachePayload(
            configKey: "https://other.example.com",
            savedAt: Date(),
            posts: [FeedPostCacheDTO(samplePost(id: "cachefix-feed-x"))],
            generation: nil
        )
        ContentSnapshotFile.save(payload, to: url)
        let script = BridgeScript()
        script.feedPostsError = .failed("断网")
        let store = FeedStore(
            client: ScriptedBridgeClient(script: script),
            snapshotFileURL: url
        )
        await store.load(appState: makeAppState())
        XCTAssertTrue(store.posts.isEmpty)
        guard case .failed = store.loadState else {
            return XCTFail("异服快照不得播种，实际 \(store.loadState)")
        }
    }

    // MARK: - 点子：失败保旧／无缓存诚实失败／空不覆写

    func testIdeasFailureKeepsCachedContent() async {
        let url = tempSnapshotURL("IdeaListSnapshot-v1.json")
        let appState = makeAppState()
        let idea = sampleIdea(id: "cachefix-idea-1")

        let scriptA = BridgeScript()
        scriptA.ideasList = [idea]
        let storeA = IdeasStore(
            client: ScriptedBridgeClient(script: scriptA),
            snapshotFileURL: url
        )
        await storeA.load(appState: appState)
        XCTAssertEqual(storeA.ideas, [idea])
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: url.path)
        )

        let scriptB = BridgeScript()
        scriptB.ideasError = .failed("断网")
        let storeB = IdeasStore(
            client: ScriptedBridgeClient(script: scriptB),
            snapshotFileURL: url
        )
        let key = try! XCTUnwrap(appState.config?.baseString)
        storeB.seedFromCacheIfNeeded(configKey: key)
        XCTAssertEqual(storeB.ideas, [idea])
        XCTAssertNil(storeB.staleNoticeText, "读取到缓存后，列表不应短暂多出时间提示行")
        await storeB.load(appState: appState)
        XCTAssertEqual(storeB.ideas, [idea])
        XCTAssertEqual(storeB.loadState, .ready)
        XCTAssertTrue(storeB.lastRefreshFailed)
        XCTAssertNotNil(storeB.staleNoticeText)
    }

    func testIdeasNoCacheFailureIsHonestFailure() async {
        let url = tempSnapshotURL("IdeaListSnapshot-v1.json")
        let script = BridgeScript()
        script.ideasError = .failed("断网")
        let store = IdeasStore(
            client: ScriptedBridgeClient(script: script),
            snapshotFileURL: url
        )
        await store.load(appState: makeAppState())
        XCTAssertTrue(store.ideas.isEmpty)
        guard case .failed = store.loadState else {
            return XCTFail("无缓存失败应落 .failed，实际 \(store.loadState)")
        }
        XCTAssertNil(store.staleNoticeText)
    }

    func testIdeasEmptyRefreshDoesNotWipeContent() async {
        let url = tempSnapshotURL("IdeaListSnapshot-v1.json")
        let appState = makeAppState()
        let idea = sampleIdea(id: "cachefix-idea-2")
        let script = BridgeScript()
        script.ideasList = [idea]
        let store = IdeasStore(
            client: ScriptedBridgeClient(script: script),
            snapshotFileURL: url
        )
        await store.load(appState: appState)
        script.ideasList = []
        await store.load(appState: appState)
        XCTAssertEqual(store.ideas, [idea])
        XCTAssertTrue(store.lastRefreshFailed)
    }

    // MARK: - 目标：失败保旧／无缓存诚实失败（只认 kanban）

    func testGoalsFailureKeepsCachedContent() async {
        let url = tempSnapshotURL("GoalListSnapshot-v1.json")
        let appState = makeAppState()
        let storeA = GoalsStore(snapshotFileURL: url)
        await storeA.load(appState: appState)
        XCTAssertEqual(storeA.loadState, .ready)
        XCTAssertFalse(storeA.goals.isEmpty)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: url.path)
        )
        let cached = storeA.goals

        let storeB = GoalsStore(snapshotFileURL: url)
        let key = try! XCTUnwrap(appState.config?.baseString)
        storeB.seedFromCacheIfNeeded(configKey: key)
        XCTAssertEqual(storeB.goals, cached)
        XCTAssertNil(storeB.staleNoticeText, "读取到缓存后，列表不应短暂多出时间提示行")
        // 断网刷新失败：保旧内容＋新鲜度提示
        await storeB.load(appState: makeFailingAppState())
        XCTAssertEqual(storeB.goals, cached)
        XCTAssertEqual(storeB.loadState, .ready)
        XCTAssertTrue(storeB.lastRefreshFailed)
        XCTAssertNotNil(storeB.staleNoticeText)
    }

    func testGoalsNoCacheFailureIsHonestFailure() async {
        let url = tempSnapshotURL("GoalListSnapshot-v1.json")
        let store = GoalsStore(snapshotFileURL: url)
        await store.load(appState: makeFailingAppState())
        XCTAssertTrue(store.goals.isEmpty)
        XCTAssertNotEqual(store.loadState, .ready)
        XCTAssertNil(store.staleNoticeText)
    }

    // MARK: - 路径乙：开启态落盘不回落

    private func cronJob(id: String, enabled: Bool) -> CronJob {
        let flag = enabled ? "true" : "false"
        let json = """
        {"id":"\(id)","name":"oneday 每日动态 调研",
         "enabled":\(flag),"schedule_display":"每天 07:30"}
        """
        return try! JSONDecoder().decode(
            CronJob.self, from: Data(json.utf8)
        )
    }

    func testProactiveSeedRestoresEnabledState() async {
        // 「开启状态失败不回落」：上次成功落盘为开
        // 启——新店播种后 isEnabled 仍为 true，不许
        // 回落默认 false 冒充「未开启」
        let appState = makeAppState()
        let key = appState.config?.baseString
        let url = tempSnapshotURL("ProactiveJobsSnapshot-v1.json")
        let payload = ProactiveJobsCachePayload(
            configKey: key ?? "",
            savedAt: Date(),
            feedJob: CronJobCacheDTO(
                cronJob(id: "job-feed-on", enabled: true)
            ),
            ideasJob: nil,
            optimisticEnabled: [:]
        )
        ContentSnapshotFile.save(payload, to: url)

        let store = ProactiveAutomationStore()
        store.snapshotFileURL = url
        store.seedJobsIfNeeded(configKey: key)
        XCTAssertTrue(store.isEnabled(.feed))
        XCTAssertEqual(store.job(for: .feed)?.id, "job-feed-on")
        XCTAssertNotNil(store.jobsSnapshotAt)
    }

    func testProactiveSeedRestoresPausedState() async {
        // 落盘为暂停：种子如实恢复「有 job 且未开启」
        // ——与「从未配置」（job 为 nil）严格分开
        let appState = makeAppState()
        let key = appState.config?.baseString
        let url = tempSnapshotURL("ProactiveJobsSnapshot-v1.json")
        let payload = ProactiveJobsCachePayload(
            configKey: key ?? "",
            savedAt: Date(),
            feedJob: CronJobCacheDTO(
                cronJob(id: "job-feed-off", enabled: false)
            ),
            ideasJob: nil,
            optimisticEnabled: [:]
        )
        ContentSnapshotFile.save(payload, to: url)

        let store = ProactiveAutomationStore()
        store.snapshotFileURL = url
        store.seedJobsIfNeeded(configKey: key)
        XCTAssertFalse(store.isEnabled(.feed))
        XCTAssertEqual(store.job(for: .feed)?.id, "job-feed-off")
    }

    func testProactiveSeedRestoresConfirmedNotEnabled() async {
        // 「未开启只在成功且明确未开时出现」的落盘
        // 半边：成功拉取确认无 job 的结论落盘后，种
        // 子恢复的是「已确认未开启」（jobsSnapshotAt
        // 非 nil）而非未知态——未知态（无快照）时
        // jobsSnapshotAt 必须为 nil，呈现不得据此
        // 断言未开启
        let appState = makeAppState()
        let key = appState.config?.baseString
        let url = tempSnapshotURL("ProactiveJobsSnapshot-v1.json")
        let payload = ProactiveJobsCachePayload(
            configKey: key ?? "", savedAt: Date(),
            feedJob: nil, ideasJob: nil,
            optimisticEnabled: [:]
        )
        ContentSnapshotFile.save(payload, to: url)

        let seeded = ProactiveAutomationStore()
        seeded.snapshotFileURL = url
        seeded.seedJobsIfNeeded(configKey: key)
        XCTAssertNotNil(seeded.jobsSnapshotAt)
        XCTAssertNil(seeded.job(for: .feed))
        XCTAssertFalse(seeded.isEnabled(.feed))

        let unknown = ProactiveAutomationStore()
        unknown.snapshotFileURL = tempSnapshotURL(
            "ProactiveJobsSnapshot-v1.json"
        )
        unknown.seedJobsIfNeeded(configKey: key)
        XCTAssertNil(unknown.jobsSnapshotAt)
        XCTAssertNil(unknown.job(for: .feed))
    }
}
