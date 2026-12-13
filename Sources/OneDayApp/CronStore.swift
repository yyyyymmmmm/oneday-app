import Foundation
import OneDayCore

/// 预定任务、监测和搜索共用同一账号下的名单，包括上次查到的空名单。
@MainActor
@Observable
final class CronStore {
    private let appState: AppState
    private let owner: UUID
    private let config: ServerConfig?
    private let now: @MainActor () -> Date
    private let fetchJobs: @MainActor () async throws -> [CronJob]

    var belongsToCurrentAccount: Bool {
        owner == appState.accountGeneration && config == appState.config
    }

    /// 全量任务名单（服务端原序，排序归各呈现面）
    private(set) var jobs: [CronJob] = []
    var userJobs: [CronJob] { jobs.filter { $0.isSystem != true && !$0.isManagedContentSchedule } }
    /// 最近一次运行时刻（job id → 时刻）：枢纽概览
    /// 的间隔行「上次运行」补拉所得，懒加载、只补缺
    private(set) var lastRuns: [String: Date] = [:]
    private(set) var loadFailed = false
    /// 首拉失败的人话（管理页错误行用；后续刷新失败
    /// 不覆盖已加载名单、只立 loadFailed）
    private(set) var errorMessage: String?
    private(set) var isLoading = false
    /// 已成功拉过至少一次（区分「空名单」与「未加载」）
    private(set) var hasLoaded = false
    private(set) var jobsRevision = 0
    @ObservationIgnored private var freshness = FreshnessGate(ttl: FreshnessGate.standardListTTL)
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var changedDuringFetch = false
    @ObservationIgnored private var loadingRuns: Task<Void, Never>?
    @ObservationIgnored private var loadedRunsRevision: Int?
    private var subscribed = false

    var liveUpdateError: String? {
        subscribed ? appState.gatewaySync.lastError : nil
    }

    init(
        appState: AppState,
        now: @escaping @MainActor () -> Date = { Date() },
        fetchJobs: (@MainActor () async throws -> [CronJob])? = nil
    ) {
        self.appState = appState
        owner = appState.accountGeneration
        config = appState.config
        self.now = now
        self.fetchJobs = fetchJobs ?? {
            try await appState.performAdmin { client, config in
                try await client.cronJobs(config: config)
            }
        }
    }

    /// 枢纽概览分组（Core 分类器单源派生：分组/组内
    /// 序/间隔人话全在 CronHubClassifier，本店只喂数）
    private var deploymentRevision = 0

    private static func deploymentKey(_ config: ServerConfig) -> String {
        "upcoming.deployedJobIDs." + config.baseString + "|" + (config.username ?? "")
    }

    func noteOfficialDeployment(jobID: String, config: ServerConfig) {
        let key = Self.deploymentKey(config)
        var ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        if ids.insert(jobID).inserted {
            UserDefaults.standard.set(Array(ids), forKey: key)
            deploymentRevision += 1
        }
    }

    var hubGroups: [(kind: HubCronKind, items: [HubCronItem])] {
        _ = deploymentRevision
        let ids = appState.config.flatMap { UserDefaults.standard.stringArray(forKey: Self.deploymentKey($0)) } ?? []
        return CronHubClassifier.grouped(userJobs, lastRuns: lastRuns,
            deployedIDs: Set(ids), bundledPresets: [])
    }

    /// 切页、重入、搜索均可复用最近的成功结果。下拉刷新始终核对服务端。
    func loadIfNeeded() async {
        guard belongsToCurrentAccount, let config else { return }
        startLiveUpdates()
        if let loading {
            await loading.value
            return
        }
        if freshness.isFresh(configKey: config.baseString, now: now()) { return }
        await refresh()
    }

    private func startLiveUpdates() {
        guard !appState.isDemo, !subscribed else { return }
        subscribed = true
        let stream = appState.gatewaySync.signals.subscribe {
            if case .cronRefresh = $0 { return true }
            return false
        }
        Task { @MainActor [weak self] in
            for await signal in stream {
                guard case .cronRefresh(let refresh) = signal
                else { continue }
                await self?.handleGatewaySignal(refresh)
            }
        }
    }

    func handleGatewaySignal(_ signal: GatewaySyncClient.CronRefreshSignal) async {
        switch signal {
        case .gatewayReady: await loadIfNeeded()
        case .changed: await refreshAfterChange()
        }
    }

    /// 写操作或网关通知可能晚于当前请求发出。合并这段时间内的变更，
    /// 等旧请求结束再读一次，禁止用写入前的快照确认本次操作。
    func refreshAfterChange() async {
        guard belongsToCurrentAccount else { return }
        freshness.invalidate()
        if loading != nil { changedDuringFetch = true }
        await refresh()
    }

    func refresh() async {
        guard belongsToCurrentAccount, let config else { return }
        startLiveUpdates()
        if let loading {
            await loading.value
            return
        }
        // 读取属于共享名单。离开某个子页面不会取消其他页面正在等待的结果。
        let request = Task { @MainActor in
            isLoading = true
            defer {
                loading = nil
                isLoading = false
            }
            repeat {
                changedDuringFetch = false
                guard belongsToCurrentAccount else { return }
                do {
                    let fetched = try await fetchJobs()
                    guard belongsToCurrentAccount else { return }
                    if changedDuringFetch { continue }
                    var seen = Set<String>()
                    jobs = fetched.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
                    jobsRevision += 1
                    loadingRuns?.cancel()
                    loadingRuns = nil
                    // 保留仍属当前任务的补查值，避免后台刷新时「上次运行」消失再出现。
                    let missing = Set(jobs.filter { $0.lastRunAt == nil }.map(\.id))
                    lastRuns = lastRuns.filter { missing.contains($0.key) }
                    loadFailed = false
                    errorMessage = nil
                    hasLoaded = true
                    freshness.stamp(configKey: config.baseString, now: now())
                } catch {
                    guard belongsToCurrentAccount else { return }
                    if changedDuringFetch { continue }
                    freshness.invalidate()
                    loadFailed = true
                    if !hasLoaded {
                        errorMessage = (error as? HermesError)?.userMessage
                            ?? "定时任务没读出来，可能是网络或服务暂时没响应"
                    }
                }
            } while changedDuringFetch
        }
        loading = request
        await request.value
    }

    /// 仅在展开时为缺失上次运行时间的间隔任务补查。相同版本的空结果也有效。
    func loadLastRunsIfNeeded() async {
        guard belongsToCurrentAccount, hasLoaded, loadedRunsRevision != jobsRevision else { return }
        if let loadingRuns {
            await loadingRuns.value
            return
        }
        let revision = jobsRevision
        let request = Task { @MainActor in
            defer { if revision == jobsRevision { loadingRuns = nil } }
            var complete = true
            for item in hubGroups.flatMap(\.items) where item.kind == .interval {
                let job = item.job
                guard CronHubClassifier.classify(job).lastRunAt == nil else { continue }
                guard !Task.isCancelled, belongsToCurrentAccount, revision == jobsRevision else { return }
                if let runs = try? await appState.performAdmin({ client, config in
                    try await client.cronRuns(config: config, id: job.id, limit: 1)
                }) {
                    guard belongsToCurrentAccount, revision == jobsRevision else { return }
                    lastRuns[job.id] = runs.compactMap(\.startedDate).max()
                } else { complete = false }
            }
            if complete, belongsToCurrentAccount, revision == jobsRevision { loadedRunsRevision = revision }
        }
        loadingRuns = request
        await request.value
    }
}
