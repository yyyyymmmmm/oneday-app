import Foundation
import OneDayCore

/// 监测数据中枢（纯原生 Hermes 模式）：
/// 与中枢共用 CronStore 的名单，映射为监测任务。
@MainActor
@Observable
final class MonitorsStore {
    enum LoadState: Equatable {
        case loading
        case notConnected(String)
        case sourceNotOpened(String)
        case failed(String)
        case ready
    }

    private(set) var loadState: LoadState = .loading
    private(set) var monitors: [BridgeMonitor] = []
    private(set) var changes: [String: [BridgeMonitorChange]] = [:]
    private(set) var changesLoading: Set<String> = []
    private(set) var changesErrors: [String: String] = [:]
    private(set) var markingIDs: Set<String> = []
    private(set) var actingIDs: Set<String> = []
    private(set) var notes: [String: String] = [:]
    private(set) var creating = false
    private(set) var createError: String?

    private var loadInFlight = false
    private var freshness = FreshnessGate(ttl: FreshnessGate.standardListTTL)

    var sortedMonitors: [BridgeMonitor] {
        MonitorOrdering.sorted(monitors)
    }

    var totalUnread: Int {
        MonitorPresentation.totalUnread(monitors)
    }

    func monitor(id: String) -> BridgeMonitor? {
        monitors.first { $0.id == id }
    }

    // MARK: - 加载（官方 /api/cron/jobs）

    func load(appState: AppState) async {
        await load(appState: appState, now: Date())
    }

    func load(appState: AppState, now: Date) async {
        await load(
            appState: appState, now: now,
            fetch: { _ in
                try await self.fetchNativeCronMonitors(appState: appState, force: true)
            }
        )
    }

    func loadIfNeeded(appState: AppState) async {
        await loadIfNeeded(appState: appState, now: Date())
    }

    func loadIfNeeded(appState: AppState, now: Date) async {
        await loadIfNeeded(appState: appState, now: now) { _ in
            try await self.fetchNativeCronMonitors(appState: appState)
        }
    }

    func loadIfNeeded(
        appState: AppState, now: Date,
        fetch: (ServerConfig) async throws -> [BridgeMonitor]
    ) async {
        guard !freshness.isFresh(
            configKey: appState.config?.baseString, now: now
        ) else { return }
        await load(appState: appState, now: now, fetch: fetch)
    }

    func load(
        appState: AppState, now: Date,
        fetch: (ServerConfig) async throws -> [BridgeMonitor]
    ) async {
        guard !loadInFlight else { return }
        guard let config = appState.config else {
            loadState = .failed(L10n.string("尚未连接服务器。"))
            return
        }
        loadInFlight = true
        defer { loadInFlight = false }
        do {
            installLoadedMonitors(try await fetch(config))
            loadState = .ready
            freshness.stamp(configKey: config.baseString, now: now)
        } catch {
            if loadState == .ready { return }
            loadState = .failed(
                (error as? HermesError)?.userMessage
                    ?? L10n.string("监测任务没读出来，可能是网络或服务暂时没响应")
            )
        }
    }

    private func fetchNativeCronMonitors(appState: AppState, force: Bool = false) async throws -> [BridgeMonitor] {
        let store = appState.sharedCronStore()
        if force { await store.refresh() } else { await store.loadIfNeeded() }
        guard store.belongsToCurrentAccount else { throw CancellationError() }
        guard store.hasLoaded, !store.loadFailed else { throw HermesError.transientNetwork }
        return Self.monitors(from: store.jobs)
    }

    func installCronSnapshot(_ store: CronStore, appState: AppState) {
        guard let config = appState.config, store.belongsToCurrentAccount,
              store.hasLoaded, !store.loadFailed else { return }
        installLoadedMonitors(Self.monitors(from: store.jobs))
        freshness.stamp(configKey: config.baseString, now: Date())
        loadState = .ready
    }

    private static func monitors(from jobs: [CronJob]) -> [BridgeMonitor] {
        let now = Date().timeIntervalSince1970
        return jobs.map { job in
            BridgeMonitor(
                id: job.id,
                name: job.name ?? job.id,
                target: job.prompt ?? "",
                scheduleText: job.scheduleDisplay ?? "",
                cronJobId: job.id,
                enabled: job.enabled,
                lastCheckedAt: nil,
                lastResult: job.state,
                lastError: job.lastError,
                unreadChanges: 0,
                latestChangeSummary: nil,
                latestChangeAt: nil,
                createdAt: now,
                updatedAt: now,
                goalId: nil
            )
        }
    }

    private func refetch(appState: AppState) async {
        let store = appState.sharedCronStore()
        await store.refreshAfterChange()
        installCronSnapshot(store, appState: appState)
    }

    func installLoadedMonitors(_ loaded: [BridgeMonitor]) {
        monitors = loaded
    }

    func applyMonitor(_ monitor: BridgeMonitor) {
        monitors = monitors.map { $0.id == monitor.id ? monitor : $0 }
    }

    static func state(for error: OneDayBridgeError) -> LoadState {
        switch error {
        case .noKey: return .notConnected(L10n.string("尚未连接服务器。"))
        case .unauthorized: return .notConnected(L10n.string("服务器拒绝了这次登录。"))
        case .bridgeMissing: return .sourceNotOpened(L10n.string("暂无定时监测任务。"))
        case .recordGone: return .failed(L10n.string("这条记录已经不在了，请刷新后重试。"))
        case .failed(let message): return .failed(message)
        }
    }

    static func message(for error: OneDayBridgeError) -> String {
        switch error {
        case .noKey: return L10n.string("尚未连接服务器。")
        case .unauthorized: return L10n.string("服务器拒绝了这次登录。")
        case .bridgeMissing: return L10n.string("暂无定时监测任务。")
        case .recordGone: return L10n.string("这条记录已经不在了。")
        case .failed(let message): return message
        }
    }

    // MARK: - 变化记录（官方 /api/cron/jobs/{id}/runs）

    func loadChanges(appState: AppState, monitorID: String) async {
        guard !changesLoading.contains(monitorID) else { return }
        changesLoading.insert(monitorID)
        changesErrors.removeValue(forKey: monitorID)
        defer { changesLoading.remove(monitorID) }
        do {
            let runs = try await appState.performAdmin { client, config in
                try await client.cronRuns(config: config, id: monitorID, limit: 20)
            }
            let mapped = runs.map { session in
                BridgeMonitorChange(
                    id: session.id,
                    monitorId: monitorID,
                    detectedAt: session.startedAt ?? Date().timeIntervalSince1970,
                    summary: session.title ?? L10n.string("定时执行完成"),
                    before: nil,
                    after: nil,
                    read: true
                )
            }
            changes[monitorID] = MonitorChangeOrdering.sorted(mapped)
        } catch {
            if changes[monitorID] == nil {
                changesErrors[monitorID] = L10n.string("运行记录没读出来，请稍后重试")
            }
        }
    }

    func markRead(
        appState: AppState, monitorID: String, changeID: String
    ) async {
        if var list = changes[monitorID] {
            list = list.map { $0.id == changeID ? $0.markingRead() : $0 }
            changes[monitorID] = list
        }
    }

    // MARK: - 新建（官方 POST /api/cron/jobs）

    func clearCreateError() {
        createError = nil
    }

    func create(
        appState: AppState, name: String, target: String,
        frequency: MonitorFrequency
    ) async -> Bool {
        guard !creating else { return false }
        if let problem = MonitorCreateValidation.problem(name: name, target: target) {
            createError = problem
            return false
        }
        creating = true
        createError = nil
        defer { creating = false }
        let schedule: String
        switch frequency {
        case .hourly: schedule = "0 * * * *"
        case .daily: schedule = "0 9 * * *"
        case .manual: schedule = "0 9 * * *"
        }
        let prompt = "请检查并汇报以下监测目标的最新变化：\(target)"
        do {
            let job = try await appState.performAdmin { client, config in
                try await client.createCronJob(
                    config: config, name: name, prompt: prompt, schedule: schedule, deliver: "local"
                )
            }
            if frequency == .manual {
                // 手动档不许自己跑（假动作扫查 1.13：
                // 旧实现与每日同 schedule 自动跑）：建
                // 后立即暂停，只留 checkNow 手动触发；
                // 暂停失败删任务报错，不留自动跑的尾巴
                do {
                    try await appState.performAdmin { client, config in
                        try await client.pauseCronJob(
                            config: config, id: job.id
                        )
                    }
                } catch {
                    try? await appState.performAdmin { client, config in
                        try await client.deleteCronJob(
                            config: config, id: job.id
                        )
                    }
                    throw error
                }
            }
            await refetch(appState: appState)
            return true
        } catch {
            createError = (error as? HermesError)?.userMessage ?? L10n.string("监测创建失败，请稍后再试。")
            return false
        }
    }

    // MARK: - 立即检查（官方 POST /api/cron/jobs/{id}/trigger）

    func checkNow(appState: AppState, monitorID: String) async {
        guard !actingIDs.contains(monitorID) else { return }
        actingIDs.insert(monitorID)
        notes.removeValue(forKey: monitorID)
        defer { actingIDs.remove(monitorID) }
        do {
            try await appState.performAdmin { client, config in
                try await client.triggerCronJob(config: config, id: monitorID)
            }
            await refetch(appState: appState)
        } catch {
            notes[monitorID] = (error as? HermesError)?.userMessage ?? L10n.string("检查失败，请稍后再试。")
        }
    }

    // MARK: - 暂停/恢复（官方 pause/resume）

    func setEnabled(
        appState: AppState, monitorID: String, enabled: Bool
    ) async {
        guard !actingIDs.contains(monitorID) else { return }
        guard let original = monitor(id: monitorID) else { return }
        actingIDs.insert(monitorID)
        notes.removeValue(forKey: monitorID)
        defer { actingIDs.remove(monitorID) }
        applyMonitor(original.withEnabled(enabled))
        do {
            try await appState.performAdmin { client, config in
                if enabled {
                    try await client.resumeCronJob(config: config, id: monitorID)
                } else {
                    try await client.pauseCronJob(config: config, id: monitorID)
                }
            }
            await refetch(appState: appState)
        } catch {
            applyMonitor(original)
            notes[monitorID] = (error as? HermesError)?.userMessage ?? L10n.string("状态切换失败，请稍后再试。")
        }
    }

    // MARK: - 删除（官方 DELETE /api/cron/jobs/{id}）

    func delete(appState: AppState, monitorID: String) async -> Bool {
        guard !actingIDs.contains(monitorID) else { return false }
        actingIDs.insert(monitorID)
        notes.removeValue(forKey: monitorID)
        defer { actingIDs.remove(monitorID) }
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteCronJob(config: config, id: monitorID)
            }
            await refetch(appState: appState)
            purgeCaches(monitorID: monitorID)
            return true
        } catch {
            notes[monitorID] = (error as? HermesError)?.userMessage ?? L10n.string("删除失败，请稍后再试。")
            return false
        }
    }

    private func purgeCaches(monitorID: String) {
        changes.removeValue(forKey: monitorID)
        changesErrors.removeValue(forKey: monitorID)
        notes.removeValue(forKey: monitorID)
    }
}
