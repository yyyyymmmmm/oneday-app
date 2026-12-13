import Foundation
import OneDayCore

/// 版本状态属于当前账号，独立于服务器通知账本。只保留每类当前有效的一条，
/// 删除后仍记住提示过的版本，不发送已读回执、系统推送或安装请求。
struct ServerUpdateInbox: Codable, Equatable {
    private enum Kind: String {
        case hermes = "hermes_update_available"
        case installed = "hermes_updated"
        case deployment = "hodie_update_available"
        case deploymentInstalled = "hodie_updated"
    }

    private(set) var version: String?
    private(set) var items: [OverviewNotification] = []
    private var notified: [String: String] = [:]
    private var lastCheck: Date?
    private var lastPluginCheck: Date?
    private var pluginTarget: String?
    private var observedPluginVersion: String?

    static func storageKey(_ account: String) -> String {
        ScopedUserDefaults.scopePrefix(forHash: account) + "inbox.versions.v1"
    }

    static func load(_ account: String, defaults: UserDefaults = .standard) -> Self {
        guard let bytes = defaults.data(forKey: storageKey(account)),
              let value = try? JSONDecoder().decode(Self.self, from: bytes) else { return Self() }
        return value
    }

    func save(_ account: String, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.storageKey(account)) }
    }

    static func isLocal(_ id: String) -> Bool { id.hasPrefix("local.version.") }

    func route(_ id: String) -> SettingsRoute? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        return [Kind.deployment.rawValue, Kind.deploymentInstalled.rawValue].contains(item.kind)
            ? .quickDeploy : .serverDetail
    }

    mutating func read(_ ids: Set<String>) {
        for index in items.indices where ids.contains(items[index].id) { items[index].read = true }
    }

    mutating func remove(_ ids: Set<String>) { items.removeAll { ids.contains($0.id) } }

    private mutating func record(_ kind: Kind, key: String, title: String, body: String, now: Date) {
        let id = "local.version.\(kind.rawValue).\(key)"
        guard notified[kind.rawValue] != id else { return }
        notified[kind.rawValue] = id
        items.removeAll { $0.kind == kind.rawValue }
        items.append(OverviewNotification(id: id, kind: kind.rawValue, title: title, body: body,
                                          createdAt: ISO8601DateFormatter().string(from: now), read: false))
    }

    private static func clean(_ value: String?) -> String? {
        guard var text = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.utf8.count <= 64 else { return nil }
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        guard text.first?.isNumber == true,
              text.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || [43, 45, 46].contains($0) }) else { return nil }
        return text
    }

    /// /api/status 已经随探活返回版本，外部换镜像后无需等待下一次更新检查。
    @MainActor
    mutating func observe(_ observed: String?, now: Date) {
        guard let next = Self.clean(observed), next != version else { return }
        let previous = version
        version = next
        lastCheck = nil
        items.removeAll { $0.kind == Kind.hermes.rawValue || $0.kind == Kind.installed.rawValue }
        guard let previous, OneDayPluginSetupStore.compareVersion(next, to: previous) > 0 else { return }
        record(.installed, key: next, title: L10n.string("Hermes 已更新"),
               body: L10n.string("服务器版本") + " \(previous) → \(next)", now: now)
    }

    func needsCheck(at now: Date) -> Bool {
        guard let lastCheck else { return true }
        return now < lastCheck || now.timeIntervalSince(lastCheck) >= 6 * 3600
    }

    func needsPluginCheck(at now: Date, target: String) -> Bool {
        guard let lastPluginCheck, pluginTarget == target else { return true }
        let pending = items.contains { $0.kind == Kind.deployment.rawValue }
        return now < lastPluginCheck || now.timeIntervalSince(lastPluginCheck) >= (pending ? 60 : 1800)
    }

    mutating func checked(_ result: UpdateCheckResponse?, now: Date) {
        lastCheck = now
        guard let result, let current = version, Self.clean(result.currentVersion) == current,
              let available = result.upgradeAvailable else { return }
        guard available else {
            items.removeAll { $0.kind == Kind.hermes.rawValue }
            return
        }
        let target = Self.clean(result.sourceVersion)
        record(.hermes, key: current + "-" + (target ?? ""), title: L10n.string("Hermes 有可用更新"),
               body: L10n.string("当前版本") + " " + current + " · " + L10n.string("查看服务器详情"), now: now)
    }

    @MainActor
    mutating func checkedPlugin(_ state: OneDayPluginState, target: String, now: Date) {
        lastPluginCheck = now
        pluginTarget = target
        switch state {
        case .updateAvailable(let current, let latest):
            guard let installed = Self.clean(current), let available = Self.clean(latest) else { return }
            observePlugin(installed, now: now)
            record(.deployment, key: available, title: L10n.string("有天部署包有更新"),
                   body: L10n.string("有天插件") + " \(installed) → \(available) · " + L10n.string("查看部署中心"), now: now)
        case .ready(let version):
            if let version = Self.clean(version) { observePlugin(version, now: now) }
            items.removeAll { $0.kind == Kind.deployment.rawValue }
        case .dashboardRestartRequired(_, let running):
            if let version = Self.clean(running) { observePlugin(version, now: now) }
            items.removeAll { $0.kind == Kind.deployment.rawValue }
        case .notInstalled:
            observedPluginVersion = nil
            items.removeAll { $0.kind == Kind.deployment.rawValue }
        case .installedDisabled:
            items.removeAll { $0.kind == Kind.deployment.rawValue }
        case .unknown, .unreachable:
            break
        }
    }

    @MainActor
    private mutating func observePlugin(_ version: String, now: Date) {
        let previous = observedPluginVersion
        observedPluginVersion = version
        guard let previous, OneDayPluginSetupStore.compareVersion(version, to: previous) > 0 else { return }
        record(.deploymentInstalled, key: version, title: L10n.string("有天插件已更新"),
               body: L10n.string("有天插件") + " \(previous) → \(version) · " + L10n.string("查看部署中心"), now: now)
    }
}

/// 维护 Dashboard 在线状态和通知。业务请求成功或 /api/status 探活成功后更新可用状态。
@MainActor
@Observable
final class OverviewBridgeStore {
    private(set) var snapshot: OverviewSnapshot?
    private(set) var notifications: [OverviewNotification] = []
    private(set) var notificationsLoaded = false
    private(set) var notificationsFailed = false
    private(set) var hermesChannelUp: Bool?

    private var liveness = ConnectionLiveness()
    private var isRefreshing = false
    private var isLoadingNotifications = false
    private var updates = ServerUpdateInbox()
    private var updateScope: String?
    // The OneDay inbox is optional. Local read/delete receipts survive until it is available.
    private var inboxUnavailable = false

    @ObservationIgnored private var archive: [OverviewNotification] = []
    @ObservationIgnored private var archiveLoaded = false
    @ObservationIgnored private var demoMode = false
    private var hidden: Set<String> = []
    private var pendingRead: Set<String> = []
    private var pendingRemoval: Set<String> = []
    private(set) var receiptsNeedSync = false

    private var receiptKey: String { ScopedUserDefaults.scopePrefix(forHash: ServerStorageScope.shared.activeHash) + "inbox.receipts.v1" }

    private func persistReceipts() {
        UserDefaults.standard.set(["hidden": Array(hidden), "read": Array(pendingRead), "remove": Array(pendingRemoval)], forKey: receiptKey)
    }

    var historyNotifications: [OverviewNotification] {
        guard !demoMode else { return notifications }
        loadArchiveIfNeeded()
        let local = updateScope == ServerStorageScope.shared.activeHash ? updates.items : []
        return ReportCardHistory.merge(live: local + notifications, archived: archive).filter { !hidden.contains($0.id) }
    }

    func updateRoute(for item: OverviewNotification) -> SettingsRoute? {
        guard !demoMode, updateScope == ServerStorageScope.shared.activeHash else { return nil }
        return updates.route(item.id)
    }

    private func storeUpdates(_ next: ServerUpdateInbox) {
        guard let scope = updateScope, scope == ServerStorageScope.shared.activeHash,
              next != updates else { return }
        let changed = next.items != updates.items
        updates = next
        next.save(scope)
        if changed { syncUnreadSnapshot() }
    }

    private func checkUpdates(appState: AppState) async {
        guard !Task.isCancelled, !appState.isDemo, appState.phase == .connected,
              hermesChannelUp == true, let config = appState.config, let scope = updateScope else { return }
        let owner = appState.accountGeneration
        func current() -> Bool {
            !Task.isCancelled && owner == appState.accountGeneration && config == appState.config
                && scope == updateScope && scope == ServerStorageScope.shared.activeHash
        }
        let target = OneDayPluginSpec.targetVersion
        if current(), updates.needsPluginCheck(at: Date(), target: target) {
            let plugin = OneDayPluginSetupStore(client: appState.client)
            await plugin.probe(config: config)
            guard current() else { return }
            var next = updates
            next.checkedPlugin(plugin.state, target: target, now: Date())
            storeUpdates(next)
        }
        if current(), updates.needsCheck(at: Date()) {
            let result = try? await appState.client.updateCheck(config: config)
            guard current() else { return }
            var next = updates
            next.checked(result, now: Date())
            storeUpdates(next)
        }
    }

    private static var archiveFileURL: URL {
        let dir = ServerStorageScope.shared.applicationSupportDirectory(subdirectory: "ReportCards")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("archive.json")
    }

    func resetForServerSwitch() {
        snapshot = nil
        notifications = []
        notificationsLoaded = false
        notificationsFailed = false
        hermesChannelUp = nil
        liveness = ConnectionLiveness()
        archive = []
        archiveLoaded = false
        inboxUnavailable = false
        updateScope = nil
        updates = ServerUpdateInbox()
        hidden = []; pendingRead = []; pendingRemoval = []; receiptsNeedSync = false
    }

    private func loadArchiveIfNeeded() {
        guard !archiveLoaded else { return }
        archiveLoaded = true
        let saved = UserDefaults.standard.dictionary(forKey: receiptKey) as? [String: [String]]
        hidden = Set(saved?["hidden"] ?? [])
        pendingRead = Set(saved?["read"] ?? [])
        pendingRemoval = Set(saved?["remove"] ?? [])
        guard let data = try? Data(contentsOf: Self.archiveFileURL),
              let items = try? JSONDecoder().decode([OverviewNotification].self, from: data)
        else { return }
        archive = items
        if saved == nil {
            pendingRead = Set(items.filter(\.read).map(\.id))
            persistReceipts()
        }
    }

    private static let archiveWriteQueue = DispatchQueue(label: "site.didichou.oneday.notification-archive", qos: .utility)

    private func persistArchive() {
        let snapshot = archive
        let url = Self.archiveFileURL
        Self.archiveWriteQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private func absorbIntoArchive(_ items: [OverviewNotification]) {
        loadArchiveIfNeeded()
        let merged = ReportCardHistory.merge(live: items, archived: archive)
        guard merged != archive else { return }
        archive = merged
        persistArchive()
    }

    private func markArchiveRead(id: String) {
        loadArchiveIfNeeded()
        guard let index = archive.firstIndex(where: { $0.id == id }),
              !archive[index].read else { return }
        archive[index].read = true
        persistArchive()
    }

    var channelUp: Bool? {
        hermesChannelUp ?? snapshot?.hermesUp
    }

    var statusLine: String {
        OverviewStatusLine.resolve(
            channelUp: channelUp,
            pendingApprovals: snapshot?.pendingApprovals ?? 0
        )
    }

    var statusTone: OverviewStatusLine.Tone {
        OverviewStatusLine.tone(
            channelUp: channelUp,
            pendingApprovals: snapshot?.pendingApprovals ?? 0
        )
    }

    func poll(appState: AppState) async {
        while !Task.isCancelled {
            await refresh(appState: appState)
            // 通知账本随探活同轮拉取：回前台即刷新、
            // 前台每 30 秒一轮，不再只靠聊天页快照变化
            // 间接触发（停在动态/目标格时失败通知也要到）
            await loadNotifications(appState: appState)
            await checkUpdates(appState: appState)
            try? await Task.sleep(for: .seconds(30))
        }
    }

    func refresh(appState: AppState) async {
        guard !isRefreshing else { return }
        guard appState.phase == .connected, let config = appState.config else {
            snapshot = nil
            hermesChannelUp = nil
            liveness = ConnectionLiveness()
            updateConnectionStatus(in: appState) {
                $0.markNotConnected(at: Date())
            }
            return
        }
        if appState.isDemo {
            snapshot = OverviewSnapshot(
                hermesUp: true, activeSessions: 0, pendingApprovals: 0,
                unreadNotifications: 0,
                generatedAt: SharedFormatterPool.shared.formatISO8601()
            )
            liveness.recordSuccess()
            hermesChannelUp = true
            updateConnectionStatus(in: appState) {
                $0.probeSucceeded(at: Date())
            }
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        let scope = ServerStorageScope.shared.activeHash
        let owner = appState.accountGeneration
        if updateScope != scope {
            if updateScope != nil { resetForServerSwitch() }
            updates = ServerUpdateInbox.load(scope)
            updateScope = scope
        }
        await probeChannel(appState: appState, config: config)
        guard !Task.isCancelled, appState.accountGeneration == owner, appState.config == config,
              ServerStorageScope.shared.activeHash == scope else { return }
        let unreadCount = historyNotifications.filter { !$0.read }.count
        snapshot = OverviewSnapshot(
            hermesUp: hermesChannelUp ?? true,
            activeSessions: appState.sessionLedger.visibleSessions.count,
            pendingApprovals: appState.hubPendingToolApprovals.count,
            unreadNotifications: unreadCount,
            generatedAt: SharedFormatterPool.shared.formatISO8601()
        )
    }

    private func probeChannel(
        appState: AppState, config: ServerConfig
    ) async {
        let owner = appState.accountGeneration
        var failuresThisRound = 0
        updateConnectionStatus(in: appState) {
            $0.beginProbe(at: Date())
        }
        while true {
            do {
                let health = try await appState.client.health(config: config)
                guard !Task.isCancelled, owner == appState.accountGeneration, config == appState.config else { return }
                guard ServiceHealth.from(health: health) == .up else {
                    throw HermesError.healthCheckFailed(status: 200)
                }
                var next = updates
                next.observe(health.version, now: Date())
                storeUpdates(next)
                liveness.recordSuccess()
                hermesChannelUp = true
                updateConnectionStatus(in: appState) {
                    $0.probeSucceeded(at: Date())
                }
                return
            } catch {
                guard !Task.isCancelled, owner == appState.accountGeneration, config == appState.config else { return }
                failuresThisRound += 1
                let verdict = liveness.recordFailure()
                updateConnectionStatus(in: appState) {
                    $0.probeFailed(
                        attempt: failuresThisRound,
                        reason: ConnectionSelfCheckStore.classify(error).reasonText,
                        settledOffline: verdict == false,
                        at: Date()
                    )
                }
                if verdict == false {
                    hermesChannelUp = false
                    return
                }
                let wait = RetryBackoff.delay(
                    afterFailure: failuresThisRound,
                    base: 1.0, cap: 4.0,
                    jitterUnit: Double.random(in: 0...1)
                )
                if wait > 0 {
                    try? await Task.sleep(for: .seconds(wait))
                }
                if Task.isCancelled { return }
            }
        }
    }

    private func updateConnectionStatus(
        in appState: AppState,
        _ mutate: (inout ConnectionStatus) -> Void
    ) {
        var next = appState.connectionStatus
        mutate(&next)
        if next != appState.connectionStatus {
            appState.connectionStatus = next
        }
    }

    func noteBusinessSuccess(appState: AppState) {
        liveness.recordSuccess()
        if hermesChannelUp != true {
            hermesChannelUp = true
        }
        updateConnectionStatus(in: appState) {
            $0.probeSucceeded(at: Date())
        }
    }

    func loadNotifications(appState: AppState) async {
        let scope = ServerStorageScope.shared.activeHash
        let owner = appState.accountGeneration
        demoMode = appState.isDemo
        guard let sourceConfig = appState.config else {
            notifications = []
            notificationsLoaded = true
            notificationsFailed = true
            return
        }
        if appState.isDemo {
            notificationsFailed = false
            notifications = []
            notificationsLoaded = true
            return
        }
        guard !isLoadingNotifications else { return }
        isLoadingNotifications = true
        defer { isLoadingNotifications = false }
        loadArchiveIfNeeded()
        let readIDs = Set(archive.filter(\.read).map(\.id))
        async let replies = FeedbackService.inboxUpdates()
        var briefings: [OverviewNotification] = []
        var briefingsOK = false
        do {
            let listing = try await appState.performAdmin { client, config in
                let root = try await HermesWorkspaceRoot.resolve(using: client, config: config)
                let briefingsPath = root.isEmpty ? "briefings" : "\(root)/briefings"
                return try await client.files(config: config, path: briefingsPath)
            }
            guard appState.config == sourceConfig else { return }
            let mdFiles = listing.entries
                .filter { !$0.isDirectory && $0.name.lowercased().hasSuffix(".md") }
                .sorted { ($0.mtime ?? 0) > ($1.mtime ?? 0) }
                .prefix(20)
            let formatter = ISO8601DateFormatter()
            briefings = mdFiles.map { entry in
                let id = "briefing:\(entry.path)"
                let title = entry.name.replacingOccurrences(of: ".md", with: "")
                let createdAt: String
                if let mtime = entry.mtime {
                    createdAt = formatter.string(from: Date(timeIntervalSince1970: mtime))
                } else {
                    createdAt = ""
                }
                return OverviewNotification(
                    id: id,
                    kind: "briefing",
                    title: title,
                    body: L10n.string("工作区简报已生成，可在「动态」或「资源库」查看全文。"),
                    createdAt: createdAt,
                    read: readIDs.contains(id),
                    refId: entry.path
                )
            }
            briefingsOK = true
        } catch let error as HermesError where OneDayPluginSetupStore.httpStatus(of: error) == 404 {
            // The briefings directory is created on first use.
            briefingsOK = true
        } catch {
            briefingsOK = false
        }
        // Hermes Inbox is distinct from the optional plugin notification ledger.
        // A failed or unavailable socket must not discard the locally archived items.
        var hermesInbox: [OverviewNotification] = []
        var hermesInboxOK = false
        if case .result(let payload) = await appState.gatewaySync.rpcOutcome(
            method: "inbox.list", params: ["limit": 200], timeout: 5
        ) {
            guard appState.accountGeneration == owner, appState.config == sourceConfig, ServerStorageScope.shared.activeHash == scope else { return }
            hermesInbox = HermesInboxNotification.decode(payload)
            hermesInboxOK = payload["items"] is [[String: Any]]
        }
        guard appState.accountGeneration == owner, appState.config == sourceConfig, ServerStorageScope.shared.activeHash == scope else { return }
        var ledger: [OverviewNotification] = []
        var ledgerOK = false
        do {
            let response = try await appState.performAdmin { client, config in
                try await client.serverNotifications(config: config)
            }
            guard appState.config == sourceConfig else { return }
            ledger = response.notifications.map(\.overviewNotification)
            ledgerOK = true
            inboxUnavailable = false
        } catch let error as HermesError where OneDayPluginSetupStore.isRouteMissing(error) {
            guard appState.accountGeneration == owner, appState.config == sourceConfig, ServerStorageScope.shared.activeHash == scope else { return }
            inboxUnavailable = true
            receiptsNeedSync = false
        } catch {
            ledgerOK = false
        }
        guard appState.config == sourceConfig else { return }
        let feedback = await replies
        guard appState.accountGeneration == owner, appState.config == sourceConfig, ServerStorageScope.shared.activeHash == scope else { return }
        if !briefingsOK && !ledgerOK && !hermesInboxOK && feedback == nil {
            if !notificationsLoaded {
                installLoadedNotifications([])
            }
            notificationsLoaded = true
            notificationsFailed = true
            return
        }
        // 合并去重：同 id 以账本为准（已读真值在服务端），
        // 按创建时间倒序；本地已读存档只兜简报与旧条目
        var byID: [String: OverviewNotification] = [:]
        for item in feedback ?? [] { byID[item.id] = item }
        for item in briefings { byID[item.id] = item }
        for item in hermesInbox { byID[item.id] = item }
        for item in ledger where !ServerUpdateInbox.isLocal(item.id) {
            var merged = item
            if readIDs.contains(item.id) { merged.read = true }
            byID[item.id] = merged
        }
        await syncHermesInboxReads(appState: appState)
        guard appState.accountGeneration == owner, appState.config == sourceConfig, ServerStorageScope.shared.activeHash == scope else { return }
        let ids = Set(byID.keys).union(archive.map(\.id)).filter { !HermesInboxNotification.isInboxID($0) }
        let remote: InboxReceipts?
        if ledgerOK && (!ids.isEmpty || !pendingRead.isEmpty || !pendingRemoval.isEmpty) {
            remote = await syncReceipts(appState: appState, lookup: Array(ids.prefix(600)))
        } else {
            remote = nil
        }
        guard appState.accountGeneration == owner, appState.config == sourceConfig, ServerStorageScope.shared.activeHash == scope else { return }
        let seen = Set(remote?.read ?? []).union(archive.filter(\.read).map(\.id)).union(pendingRead)
        for id in Set(remote?.read ?? []) { markArchiveRead(id: id) }
        let loaded = byID.values.filter { !hidden.contains($0.id) }.map { item in
            var next = item
            next.read = next.read || seen.contains(next.id)
            return next
        }.sorted {
            $0.createdAt > $1.createdAt
        }
        installLoadedNotifications(loaded)
        notificationsLoaded = true
        notificationsFailed = false
        absorbIntoArchive(notifications)
        syncUnreadSnapshot()
        await NotificationTierAlerter.consume(items: notifications, scope: scope)
    }

    /// 全部已读：按历史面（现行∪存档）清未读——
    /// 面板列表读的是 historyNotifications，不能只扫
    /// 现行窗口；archive 为 ObservationIgnored，写完
    /// 必须碰一下被观察的 notifications 才会重绘。
    func markAllRead(appState: AppState) async -> Bool {
        var next = updates
        next.read(Set(next.items.map(\.id)))
        storeUpdates(next)
        let pending = historyNotifications.filter { !$0.read && !ServerUpdateInbox.isLocal($0.id) }.map(\.id)
        guard !pending.isEmpty else { return true }
        for id in pending {
            _ = applyLocalRead(id: id)
            if !appState.isDemo { markArchiveRead(id: id) }
        }
        pokeNotificationObservation()
        syncUnreadSnapshot()
        guard !appState.isDemo else { return true }
        pendingRead.formUnion(pending)
        persistReceipts()
        await syncHermesInboxReads(appState: appState)
        if inboxUnavailable { return pendingRead.allSatisfy { !HermesInboxNotification.isInboxID($0) } }
        let result = await syncReceipts(appState: appState)
        return result != nil && pendingRead.allSatisfy { !HermesInboxNotification.isInboxID($0) }
    }

    /// Event receipts only advance. Concurrent exchanges can acknowledge the same IDs safely.
    private func syncReceipts(appState: AppState, lookup: [String] = []) async -> InboxReceipts? {
        guard !inboxUnavailable else { return nil }
        let scope = receiptKey
        let read = Array(pendingRead.filter { !HermesInboxNotification.isInboxID($0) }.prefix(600))
        let removed = Array(pendingRemoval.filter { !HermesInboxNotification.isInboxID($0) }.prefix(600))
        do {
            let result = try await appState.performAdmin { client, config in
                try await client.inboxReceipts(config: config, lookup: lookup, read: read, removed: removed)
            }
            guard receiptKey == scope else { return nil }
            pendingRead.subtract(read); pendingRemoval.subtract(removed)
            hidden.formUnion(result.removed)
            persistReceipts()
            receiptsNeedSync = !pendingRead.isEmpty || !pendingRemoval.isEmpty
            return result
        } catch {
            if receiptKey == scope { receiptsNeedSync = !pendingRead.isEmpty || !pendingRemoval.isEmpty }
            return nil
        }
    }

    func remove(appState: AppState, ids: [String]) async {
        guard !appState.isDemo else { return }
        var next = updates
        next.remove(Set(ids))
        storeUpdates(next)
        let ids = ids.filter { !ServerUpdateInbox.isLocal($0) }
        guard !ids.isEmpty else { return }
        loadArchiveIfNeeded()
        hidden.formUnion(ids)
        pendingRemoval.formUnion(ids.filter { !HermesInboxNotification.isInboxID($0) })
        persistReceipts()
        notifications.removeAll { hidden.contains($0.id) }
        syncUnreadSnapshot()
        _ = await syncReceipts(appState: appState)
    }

    @discardableResult
    func applyLocalRead(id: String) -> Bool {
        guard let index = notifications.firstIndex(where: { $0.id == id }),
              !notifications[index].read else { return false }
        // 整组替换，避免数组元素原地改写漏触发 Observation
        var next = notifications
        next[index].read = true
        notifications = next
        if var current = snapshot, current.unreadNotifications > 0 {
            current.unreadNotifications -= 1
            snapshot = current
        }
        return true
    }

    func installLoadedNotifications(_ loaded: [OverviewNotification]) {
        notifications = loaded
    }

    func markRead(appState: AppState, id: String) async {
        if ServerUpdateInbox.isLocal(id) {
            var next = updates
            next.read([id])
            storeUpdates(next)
            return
        }
        let touchedLive = applyLocalRead(id: id)
        if !appState.isDemo {
            markArchiveRead(id: id)
        }
        // 仅存档里的条目：applyLocalRead 是 no-op，
        // 必须主动 poke，否则历史面未读数不动
        if !touchedLive {
            pokeNotificationObservation()
            syncUnreadSnapshot()
        }
        guard !appState.isDemo else { return }
        pendingRead.insert(id)
        persistReceipts()
        if HermesInboxNotification.isInboxID(id) {
            await syncHermesInboxReads(appState: appState)
        } else {
            _ = await syncReceipts(appState: appState)
        }
    }

    private func syncHermesInboxReads(appState: AppState) async {
        let owner = appState.accountGeneration
        let scope = ServerStorageScope.shared.activeHash
        let ids = pendingRead.filter(HermesInboxNotification.isInboxID).prefix(10)
        for id in ids {
            guard owner == appState.accountGeneration, scope == ServerStorageScope.shared.activeHash,
                  let sessionID = HermesInboxNotification.sessionID(id) else { return }
            let outcome = await appState.gatewaySync.rpcOutcome(
                method: "inbox.read", params: ["session_id": sessionID, "read": true], timeout: 5
            )
            guard owner == appState.accountGeneration, scope == ServerStorageScope.shared.activeHash else { return }
            if case .result = outcome {
                pendingRead.remove(id)
                persistReceipts()
            } else {
                break
            }
        }
    }

    private func pokeNotificationObservation() {
        notifications = Array(notifications)
    }

    private func syncUnreadSnapshot() {
        guard var current = snapshot else { return }
        let unread = historyNotifications.filter { !$0.read }.count
        guard current.unreadNotifications != unread else { return }
        current.unreadNotifications = unread
        snapshot = current
    }
}

/// Hermes uses one inbox session per delivered task result. The session ID is
/// the stable receipt key and also opens the result in its original context.
enum HermesInboxNotification {
    private static let prefix = "hermes.inbox:"

    static func isInboxID(_ id: String) -> Bool { id.hasPrefix(prefix) }
    static func sessionID(_ id: String) -> String? {
        guard isInboxID(id) else { return nil }
        let value = String(id.dropFirst(prefix.count))
        return value.isEmpty ? nil : value
    }

    static func decode(_ payload: [String: Any]) -> [OverviewNotification] {
        guard let items = payload["items"] as? [[String: Any]] else { return [] }
        let formatter = ISO8601DateFormatter()
        var seen = Set<String>()
        return items.compactMap { item in
            guard let session = item["session_id"] as? String, !session.isEmpty,
                  let running = item["running"] as? Bool, !running,
                  let unread = item["unread"] as? Bool,
                  let timestamp = item["delivered_at"] as? Double,
                  timestamp.isFinite, timestamp > 0,
                  seen.insert(session).inserted else { return nil }
            let name = (item["job_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = (item["preview"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return OverviewNotification(
                id: prefix + session, kind: "task_completed",
                title: name.isEmpty ? L10n.string("定时任务已完成") : name,
                body: preview, createdAt: formatter.string(from: Date(timeIntervalSince1970: timestamp)),
                read: !unread, refId: session, actionKind: "open_session"
            )
        }
    }
}
