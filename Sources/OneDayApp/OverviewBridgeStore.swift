import Foundation
import OneDayCore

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
        return ReportCardHistory.merge(live: notifications, archived: archive).filter { !hidden.contains($0.id) }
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
        await probeChannel(appState: appState, config: config)
        let unreadCount = notifications.filter { !$0.read }.count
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
        var failuresThisRound = 0
        updateConnectionStatus(in: appState) {
            $0.beginProbe(at: Date())
        }
        while true {
            do {
                let health = try await appState.client.health(config: config)
                guard ServiceHealth.from(health: health) == .up else {
                    throw HermesError.healthCheckFailed(status: 200)
                }
                liveness.recordSuccess()
                hermesChannelUp = true
                updateConnectionStatus(in: appState) {
                    $0.probeSucceeded(at: Date())
                }
                return
            } catch {
                if Task.isCancelled { return }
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
            guard appState.config == sourceConfig, ServerStorageScope.shared.activeHash == scope else { return }
            inboxUnavailable = true
            receiptsNeedSync = false
        } catch {
            ledgerOK = false
        }
        guard appState.config == sourceConfig else { return }
        let feedback = await replies
        guard appState.config == sourceConfig, ServerStorageScope.shared.activeHash == scope else { return }
        if !briefingsOK && !ledgerOK && feedback == nil {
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
        for item in ledger {
            var merged = item
            if readIDs.contains(item.id) { merged.read = true }
            byID[item.id] = merged
        }
        let ids = Set(byID.keys).union(archive.map(\.id))
        let remote: InboxReceipts?
        if ledgerOK && (!ids.isEmpty || !pendingRead.isEmpty || !pendingRemoval.isEmpty) {
            remote = await syncReceipts(appState: appState, lookup: Array(ids.prefix(600)))
        } else {
            remote = nil
        }
        guard appState.config == sourceConfig, ServerStorageScope.shared.activeHash == scope else { return }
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
        let pending = historyNotifications.filter { !$0.read }.map(\.id)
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
        if inboxUnavailable { return true }
        return await syncReceipts(appState: appState) != nil
    }

    /// Event receipts only advance. Concurrent exchanges can acknowledge the same IDs safely.
    private func syncReceipts(appState: AppState, lookup: [String] = []) async -> InboxReceipts? {
        guard !inboxUnavailable else { return nil }
        let scope = receiptKey
        let read = Array(pendingRead.prefix(600)), removed = Array(pendingRemoval.prefix(600))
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
        loadArchiveIfNeeded()
        hidden.formUnion(ids); pendingRemoval.formUnion(ids)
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
        _ = await syncReceipts(appState: appState)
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
