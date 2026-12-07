import Foundation
import OneDayCore

/// 目标数据中枢（P4，0.11.0）：oneday-bridge 目标仓的
/// 唯一状态面。口径（与 KanbanStore 同纪律）：
/// ①桥未连接/未开通如实露（noKey/401＝钥匙问题、
/// 集合 404 表示功能未开通）。②创建、表单与完成状态以服务端回读为准。
/// ③已就绪时刷新失败保持旧数据不翻态。
@MainActor
@Observable
final class GoalsStore: TenantResettable {
    enum LoadState: Equatable {
        case loading
        /// 桥未连接/未开通（消息说清是哪一种）
        case notConnected(String)
        case failed(String)
        case ready
    }

    /// 数据源双模协商态：优先直连 Hermes 官方看板（`/api/plugins/kanban/*`），
    /// 服务端未开启看板插件时自动无感回落工作区 `goals/INDEX.md`。
    enum DataSourceMode: Equatable {
        case unknown
        case kanban(board: String)
        case markdown
    }

    private(set) var loadState: LoadState = .loading
    private(set) var dataSourceMode: DataSourceMode = .unknown
    private(set) var availableBoards: [String] = []
    private(set) var activeBoardSlug: String = KanbanContract.boardSlug
    private(set) var kanbanTasksByID: [String: KanbanTask] = [:]
    private(set) var goals: [BridgeGoal] = []

    var isKanbanBacked: Bool {
        if case .kanban = dataSourceMode { return true }
        return false
    }

    var recentlyCompletedAssistantTasks: [BridgeGoal] {
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60).timeIntervalSince1970
        return organizationRows.filter { $0.isTask && $0.isAssistantTask }
            .compactMap { row -> BridgeGoal? in
                guard let goal = goal(id: row.id),
                      goal.status == .completed,
                      (kanbanTask(id: row.id)?.completedAt?.timeIntervalSince1970 ?? 0) >= cutoff else { return nil }
                return goal
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var awaitingReview: [BridgeGoal] {
        guard isKanbanBacked else { return [] }
        return goals.filter { kanbanTasksByID[$0.id]?.status == "review" }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func kanbanTask(id: String) -> KanbanTask? {
        kanbanTasksByID[id]
    }
    /// 正在执行写动作的目标 id（只禁用当前行）
    private(set) var actingIDs: Set<String> = []
    /// 行内提示（未确认/失败的人话，不弹模态）
    private(set) var notes: [String: String] = [:]
    private(set) var creating = false
    private(set) var createError: String?
    /// 详情面数据（P2）：按目标 id 分仓的条目流与简报，
    /// 只在进详情时拉、写后回读刷新——呈现读的永远是
    /// 桥的现值，本地不另立账（审计 R 档口径）
    private(set) var entriesByGoal: [String: [BridgeGoalEntry]] = [:]
    private(set) var briefingsByGoal: [String: [BridgeBriefing]] = [:]
    /// 详情面关联任务实时行（GD-2 读面一）：桥把任务的
    /// goalId 字段与任务板现况拼好的行，与条目/简报同
    /// 纪律进详情时拉、写后回读刷新，本地不另立账；
    /// §308 起关联判定只读行自带的 goalId（单轨真值），
    /// 回响物化与关联段呈现都读这一面
    private(set) var goalTasksByGoal:
        [String: [BridgeGoalTask]] = [:]
    /// 未归类任务（GD-2 读面二）：用户发起类（点子
    /// 采纳/对话派发）且未归任何目标的任务，随列表
    /// load 一并拉；失败保持旧值、不翻主 loadState
    private(set) var ungroupedTasks: [BridgeUngroupedTask] = []
    /// 未归类区的人话提示（归组失败时任务原样留在
    /// 面上，这行说明发生了什么）
    private(set) var ungroupedNote: String?
    /// 详情面已拉过至少一次的目标（区分「还没拉」与
    /// 「拉过、确实为空」——空态不许靠猜）
    private(set) var detailLoadedIDs: Set<String> = []

    private let client: OneDayBridgeClientProtocol
    private var activeLoad: UUID?
    /// 新鲜度门（§367）：读触发先过门，TTL 内零请求
    private var freshness = FreshnessGate(
        ttl: FreshnessGate.standardListTTL
    )

    // MARK: - 落盘快照（缓存优先，2026-12-02）

    /// 快照文件（可注入，钉测以临时文件隔离）
    private let snapshotFileURL: URL
    /// 内存内容所属的连接配置键；与快照键不符即弃
    /// 用（换服不串读）
    private(set) var contentConfigKey: String?
    /// 当前内容的服务端拉取时刻（新鲜度提示据此）
    private(set) var contentUpdatedAt: Date?
    /// 有内容时最近一轮刷新失败（保旧＋新鲜度提示）
    private(set) var lastRefreshFailed = false
    /// 已为哪个键播过种
    private var cacheSeededForKey: String?

    /// 后台核对成功不改变版式；仅在保留旧内容的失败态提示。
    var staleNoticeText: String? {
        guard !goals.isEmpty,
              lastRefreshFailed,
              let contentUpdatedAt
        else { return nil }
        return ContentFreshnessText.line(
            updatedAt: contentUpdatedAt,
            refreshFailed: lastRefreshFailed
        )
    }

    nonisolated static var defaultSnapshotFileURL: URL {
        ContentSnapshotFile.fileURL("GoalListSnapshot-v1.json")
    }

    /// 服务器已无会话时删掉落盘快照（防旧内容复活）
    static func removeSnapshot() {
        ContentSnapshotFile.remove(
            from: defaultSnapshotFileURL
        )
    }

    /// 快照里的数据源模式串（看板模式连 board slug
    /// 一并记，种子对账用）
    private var dataSourceModeTag: String {
        switch dataSourceMode {
        case .kanban(let board): return "kanban:\(board)"
        case .markdown: return "markdown"
        case .unknown: return "unknown"
        }
    }

    /// 播种（stale 半边）：load 入口首行调用，网络
    /// 返回前内容已在屏；换键先清外来货、键不符弃
    /// 用、解码失败按无快照处理。模式一并还原（看
    /// 板模式连 board 与名单一起回，协商口径不靠
    /// 猜）
    func seedFromCacheIfNeeded(configKey: String) {
        guard cacheSeededForKey != configKey else { return }
        cacheSeededForKey = configKey
        if contentConfigKey != configKey {
            goals = []
            kanbanTasksByID = [:]
            dataSourceMode = .unknown
            contentConfigKey = nil
            contentUpdatedAt = nil
            lastRefreshFailed = false
        }
        guard goals.isEmpty,
              let payload = ContentSnapshotFile.load(
                  GoalListCachePayload.self,
                  from: snapshotFileURL
              ),
              payload.configKey == configKey
        else { return }
        // 空载荷不算种子：不装、不翻态（无缓存＋拉
        // 取失败必须落诚实失败态，见状态机口径）
        guard !payload.goals.isEmpty else { return }
        if payload.dataSourceMode.hasPrefix("kanban:") {
            let board = String(
                payload.dataSourceMode.dropFirst("kanban:".count)
            )
            dataSourceMode = .kanban(board: board)
            activeBoardSlug = payload.activeBoardSlug
        } else if payload.dataSourceMode == "markdown" {
            dataSourceMode = .markdown
        } else {
            return
        }
        availableBoards = payload.availableBoards
        installLoadedGoals(payload.goals.map(\.goal))
        contentConfigKey = configKey
        contentUpdatedAt = payload.savedAt
        if loadState != .ready { loadState = .ready }
    }

    /// 整份覆写快照（目标名单＋数据源模式同批）；
    /// 无归属键或模式未协商出结果时不动磁盘
    private func persistSnapshot() {
        guard let contentConfigKey,
              dataSourceMode != .unknown
        else { return }
        let payload = GoalListCachePayload(
            configKey: contentConfigKey,
            savedAt: contentUpdatedAt ?? Date(),
            goals: goals.map(GoalCacheDTO.init),
            dataSourceMode: dataSourceModeTag,
            activeBoardSlug: activeBoardSlug,
            availableBoards: availableBoards
        )
        ContentSnapshotFile.save(
            payload, to: snapshotFileURL
        )
    }

    init(
        client: OneDayBridgeClientProtocol = NativeWorkspaceBridgeClient(),
        snapshotFileURL: URL = GoalsStore.defaultSnapshotFileURL
    ) {
        self.client = client
        self.snapshotFileURL = snapshotFileURL
    }

    func goal(id: String) -> BridgeGoal? {
        goals.first { $0.id == id }
    }

    let organizer = GoalOrganizer()
    var organizationBoard: String { isKanbanBacked ? "board-" + activeBoardSlug : "workspace" }
    var organizationRows: [GoalPlacement] {
        var rows = organizer.records.values.filter { $0.folderName != nil }
        for (index, goal) in goals.enumerated() {
            var row = organizer.records[goal.id] ?? GoalPlacement(id: goal.id, parent: goal.parentId,
                position: Double(index) * 1024, folderName: nil, category: goal.category,
                isTask: isKanbanBacked)
            if !row.categoryIsExplicit && row.category == nil {
                row.category = goal.category ?? GoalCategorySuggestion.infer(from: goal.title + " " + goal.note)
            }
            if row.category == nil,
               let suggestion = GoalCategorySuggestion.infer(from: goal.title + " " + goal.note) {
                row.category = suggestion
            }
            rows.append(row)
        }
        let ids = Set(rows.map(\.id))
        return rows.map { row in
            var value = row
            if let parent = row.parent, !ids.contains(parent) || !organizer.canMove(row.id, into: parent) { value.parent = nil }
            return value
        }.sorted { ($0.position, $0.id) < ($1.position, $1.id) }
    }
    func children(of goalID: String) -> [BridgeGoal] {
        let byID = Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0) })
        return organizationRows.filter { $0.parent == goalID }.compactMap { byID[$0.id] }
    }

    // MARK: - 加载（Hermes 官方看板优先 ＋ Markdown 自动兜底）

    /// 切换多看板（服务端存在多个看板时由目标页头极简胶囊触发）
    func selectBoard(_ slug: String, appState: AppState) async {
        guard slug != activeBoardSlug else { return }
        activeLoad = nil
        organizer.reset()
        activeBoardSlug = slug
        dataSourceMode = .kanban(board: slug)
        loadState = .loading
        goals = []
        goalFingerprints = [:]
        kanbanTasksByID = [:]
        entriesByGoal = [:]
        goalTasksByGoal = [:]
        briefingsByGoal = [:]
        detailLoadedIDs.removeAll()
        freshness.invalidate()
        await load(appState: appState, now: Date())
    }

    /// 读触发入口（§367 新鲜度门）：TTL 内且配置没变
    /// 直接用已载数据、零请求；首载/过期/换服务器才
    /// 走 load 全量。下拉刷新与错误态重试不经此门、
    /// 恒走 load 强制
    func loadIfNeeded(appState: AppState) async {
        await loadIfNeeded(appState: appState, now: Date())
    }

    /// 时刻注入的门控本体（钉测用：推进时刻验过期）
    func loadIfNeeded(appState: AppState, now: Date) async {
        guard !freshness.isFresh(
            configKey: appState.config?.baseString, now: now
        ) else { return }
        await load(appState: appState, now: now)
    }

    func load(appState: AppState, now: Date = Date()) async {
        guard activeLoad == nil else { return }
        guard let config = appState.config else {
            loadState = .failed(L10n.string("尚未连接服务器。"))
            return
        }
        // 缓存优先：先以落盘种子上屏，网络结果回来
        // 再换新——弱网冷启不再整屏报错／空白
        seedFromCacheIfNeeded(configKey: config.baseString)
        let request = UUID()
        activeLoad = request
        defer { if activeLoad == request { activeLoad = nil } }

        if (!appState.isDemo || appState.client is DemoHermesClient), await tryLoadFromKanban(appState: appState, now: now, request: request) {
            return
        }

        do {
            let loaded = try await client.goals(config: config)
            guard activeLoad == request, appState.config == config else { return }
            if loaded.isEmpty, !goals.isEmpty {
                // 路径甲兜底：已持有内容时空结果不整
                // 表覆写、模式也不翻（撕裂读／假空防
                // 线，与动态／点子同式）；保旧内容＋
                // 标新鲜度，未归类附带面照常刷新
                lastRefreshFailed = true
                loadState = .ready
                await refreshUngrouped(appState: appState)
                return
            }
            dataSourceMode = .markdown
            kanbanTasksByID = [:]
            installLoadedGoals(loaded)
            loadState = .ready
            contentConfigKey = config.baseString
            contentUpdatedAt = now
            lastRefreshFailed = false
            freshness.stamp(configKey: config.baseString, now: now)
            persistSnapshot()
            await refreshUngrouped(appState: appState)
        } catch let error as OneDayBridgeError {
            guard activeLoad == request, appState.config == config else { return }
            if loadState == .ready {
                lastRefreshFailed = true
                return
            }
            loadState = Self.state(for: error)
        } catch {
            guard activeLoad == request, appState.config == config else { return }
            if loadState == .ready {
                lastRefreshFailed = true
                return
            }
            loadState = .failed(L10n.string("目标没读出来，可能是网络或服务暂时没响应"))
        }
    }

    /// 尝试从 Hermes 官方看板插件拉取任务并投影为目标列表；未开启看板插件时返回 false 触发无感回落
    private func tryLoadFromKanban(appState: AppState, now: Date, request: UUID) async -> Bool {
        guard let config = appState.config else { return false }
        var boardDirectoryAvailable = false
        do {
            let boards = try await appState.performAdmin { client, cfg in
                try await client.kanbanBoards(config: cfg)
            }
            boardDirectoryAvailable = true
            guard activeLoad == request, appState.config == config else { return true }
            availableBoards = boards
            let targetBoard: String
            if boards.contains(activeBoardSlug) {
                targetBoard = activeBoardSlug
            } else if boards.contains(KanbanContract.boardSlug) {
                targetBoard = KanbanContract.boardSlug
            } else if let first = boards.first {
                targetBoard = first
            } else {
                targetBoard = KanbanContract.boardSlug
            }
            let snapshot = try await appState.performAdmin { client, cfg in
                try await client.kanbanBoard(config: cfg, board: targetBoard)
            }
            guard activeLoad == request, appState.config == config else { return true }
            activeBoardSlug = targetBoard
            dataSourceMode = .kanban(board: targetBoard)
            installKanbanSnapshot(snapshot)
            loadState = .ready
            contentConfigKey = config.baseString
            contentUpdatedAt = now
            lastRefreshFailed = false
            freshness.stamp(configKey: config.baseString, now: now)
            persistSnapshot()
            return true
        } catch {
            guard activeLoad == request, appState.config == config else { return true }
            let routeMissing: Bool
            switch error {
            case HermesError.unexpectedStatus(_, 404), HermesError.unexpectedStatus(_, 405),
                 HermesError.serverError(_, 404, _), HermesError.serverError(_, 405, _):
                routeMissing = true
            default:
                routeMissing = false
            }
            if !boardDirectoryAvailable && !isKanbanBacked && routeMissing { return false }
            if loadState != .ready { loadState = .failed((error as? HermesError)?.userMessage ?? error.localizedDescription) }
            lastRefreshFailed = true
            return true
        }
    }

    private func installKanbanSnapshot(_ snapshot: KanbanBoardSnapshot) {
        kanbanTasksByID = Dictionary(
            uniqueKeysWithValues: snapshot.tasks.map { ($0.id, $0) }
        )
        let projected = snapshot.tasks.map(Self.projectKanbanTask)
        installLoadedGoals(projected)
    }

    /// 将 Hermes 官方看板任务 1:1 投影为现有极简目标模型（样式零破坏，直接获得真实执行态）
    private static func projectKanbanTask(_ task: KanbanTask) -> BridgeGoal {
        let lowerStatus = task.status.lowercased()
        let isDone = lowerStatus == "done" || lowerStatus == "completed"
        let created = task.createdAt?.timeIntervalSince1970 ?? 0
        let updated = (task.completedAt ?? task.startedAt ?? task.createdAt)?.timeIntervalSince1970 ?? created
        let activityState: GoalActivityState
        let activityLabel: String
        switch lowerStatus {
        case "running", "in_progress":
            activityState = .running
            activityLabel = "智能体正在执行中"
        case "blocked":
            activityState = .blocked
            activityLabel = task.blockReason?.isEmpty == false
                ? "卡住了：\(task.blockReason!)"
                : "卡住了，需要你回复推进"
        case "review":
            activityState = .waiting
            activityLabel = "待你验收确认"
        case "triage", "todo":
            activityState = .idle
            activityLabel = "待办"
        case "ready", "scheduled":
            activityState = .waiting
            activityLabel = "等待智能体认领执行"
        default:
            activityState = .idle
            activityLabel = isDone ? "已完成" : "空闲"
        }
        let summaryText = (task.latestSummary ?? task.result ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let latestProgress = summaryText.isEmpty
            ? nil
            : BridgeGoalActivity.LatestProgress(text: summaryText, at: updated)
        let latestEntry = summaryText.isEmpty
            ? nil
            : BridgeGoalEntry(
                id: "kanban-summary-\(task.id)",
                goalId: task.id,
                body: summaryText,
                source: .agent,
                createdAt: updated
            )
        let activity = BridgeGoalActivity(
            state: activityState,
            label: activityLabel,
            since: task.startedAt?.timeIntervalSince1970,
            focusTask: BridgeGoalActivity.FocusTask(
                id: task.id,
                title: task.title,
                status: task.status
            ),
            runningCount: activityState == .running ? 1 : 0,
            blockedCount: activityState == .blocked ? 1 : 0,
            failedCount: task.consecutiveFailures > 0 ? 1 : 0,
            waitingCount: activityState == .waiting ? 1 : 0,
            doneCount: isDone ? 1 : 0,
            linkedCount: 1,
            latestProgress: latestProgress,
            lastActivityAt: updated,
            polledAt: Date().timeIntervalSince1970
        )
        let fp = "\(task.status)|\(Int(updated))|\(MemoryDigest.sha256Hex(summaryText))|\(task.currentRunId ?? 0)"
        return BridgeGoal(
            id: task.id,
            title: task.title,
            note: task.body,
            entriesFingerprint: fp,
            createdAt: created,
            updatedAt: updated,
            status: isDone ? .completed : .active,
            completedAt: isDone ? (task.completedAt?.timeIntervalSince1970 ?? updated) : nil,
            parentId: nil,
            source: .manual,
            category: nil,
            latestEntry: latestEntry,
            activity: activity
        )
    }

    /// 静默回读（写动作确认专用）：失败不翻态、不动旧数
    @discardableResult
    private func refetch(appState: AppState) async -> Bool {
        guard let config = appState.config else { return false }
        if case .kanban(let board) = dataSourceMode {
            if let snapshot = try? await appState.performAdmin({ client, cfg in
                try await client.kanbanBoard(config: cfg, board: board)
            }) {
                guard appState.config == config, dataSourceMode == .kanban(board: board) else { return false }
                installKanbanSnapshot(snapshot)
                contentConfigKey = config.baseString
                contentUpdatedAt = Date()
                lastRefreshFailed = false
                freshness.stamp(configKey: config.baseString, now: Date())
                persistSnapshot()
                // 单一真源双向联动：目标看板任何写操作确认后，立即同步刷新中枢面板的共享 KanbanStore
                await appState.sharedKanbanStore().load(appState: appState)
                return appState.config == config && dataSourceMode == .kanban(board: board)
            }
            return false
        }
        if let fetched = try? await client.goals(config: config) {
            guard appState.config == config, dataSourceMode == .markdown else { return false }
            installLoadedGoals(fetched)
            contentConfigKey = config.baseString
            contentUpdatedAt = Date()
            lastRefreshFailed = false
            freshness.stamp(
                configKey: config.baseString, now: Date()
            )
            persistSnapshot()
            return true
        }
        return false
    }

    /// 名单装载收口（load/回读/测试共用一个落点）
    func installLoadedGoals(_ loaded: [BridgeGoal]) {
        var seen = Set<String>()
        goals = loaded.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        goalFingerprints = Dictionary(
            uniqueKeysWithValues: goals.map {
                ($0.id, $0.entriesFingerprint ?? "")
            }
        )
    }

    /// 上次装载名单的条目指纹集（G-3a 在面重验的比对底）
    private(set) var goalFingerprints: [String: String] = [:]

    /// G-3a（2026-11-24）在面指纹重验：目标面可见期间定期轻拉对账
    func revalidateFingerprints(appState: AppState) async {
        guard loadState == .ready,
              let config = appState.config else { return }
        if case .kanban(let board) = dataSourceMode {
            guard let snapshot = try? await appState.performAdmin({ client, cfg in
                try await client.kanbanBoard(config: cfg, board: board)
            }) else { return }
            guard appState.config == config, dataSourceMode == .kanban(board: board), activeLoad == nil else { return }
            let changedIDs = snapshot.tasks.filter { kanbanTasksByID[$0.id] != $0 }.map(\.id)
            guard !changedIDs.isEmpty || snapshot.tasks.map(\.id) != goals.map(\.id) else { return }
            installKanbanSnapshot(snapshot)
            contentUpdatedAt = Date()
            persistSnapshot()
            for gid in changedIDs where detailLoadedIDs.contains(gid) {
                await loadDetail(appState: appState, goalID: gid)
            }
            return
        }
        guard let fetched = try? await client.goals(
            config: config
        ) else { return }
        guard appState.config == config, dataSourceMode == .markdown, activeLoad == nil else { return }
        var seen = Set<String>()
        let unique = fetched.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        guard unique != goals else { return }
        let changedIDs = unique.filter { goalFingerprints[$0.id] != ($0.entriesFingerprint ?? "") }.map(\.id)
        installLoadedGoals(unique)
        contentUpdatedAt = Date()
        persistSnapshot()
        for gid in changedIDs where detailLoadedIDs.contains(gid) {
            await refetchEntries(appState: appState, goalID: gid)
        }
    }

    /// 乐观呈现落点（§233）：以同 id 副本整行替换本
    /// 地呈现（勾选/状态流转的即时翻面与失败恢复共
    /// 用）；名单里没有该 id 时不动
    func applyGoal(_ goal: BridgeGoal) {
        goals = goals.map { $0.id == goal.id ? goal : $0 }
        // 快照同步回写：冷启种子不得把已流转的状态
        // 带回旧态
        persistSnapshot()
    }

    static func state(for error: OneDayBridgeError) -> LoadState {
        switch error {
        case .noKey:
            return .notConnected(
                L10n.string("还没有可用的登录信息：目标和点子用的是你的 Hermes 登录。先到「设置」里确认已经连接并登录，就能用了。")
            )
        case .unauthorized:
            return .notConnected(
                L10n.string("服务器拒绝了这次登录。请到「设置」里检查登录是否还有效。")
            )
        case .bridgeMissing:
            return .notConnected(L10n.string("服务器上这项服务还没有开通。"))
        case .recordGone:
            return .failed(L10n.string("这条记录已经不在了，请刷新后重试。"))
        case .failed(let message):
            return .failed(message)
        }
    }

    static func message(for error: OneDayBridgeError) -> String {
        switch error {
        case .noKey:
            return L10n.string("还没连上你的服务：还没有可用的登录信息。")
        case .unauthorized:
            return L10n.string("还没连上你的服务：服务器拒绝了这次登录。")
        case .bridgeMissing:
            return L10n.string("服务器上这项服务还没有开通。")
        case .recordGone:
            return L10n.string("这条记录已经不在了。")
        case .failed(let message):
            return message
        }
    }

    // MARK: - 新建（POST→回读确认出现才算完成）

    func create(
        appState: AppState, title: String, note: String,
        parentId: String? = nil,
        category: GoalCategory? = nil, personalTaskKey: String? = nil
    ) async -> Bool {
        await createReturningID(appState: appState, title: title, note: note, parentId: parentId,
                                category: category, personalTaskKey: personalTaskKey) != nil
    }

    func createReturningID(
        appState: AppState, title: String, note: String,
        parentId: String? = nil,
        category: GoalCategory? = nil, personalTaskKey: String? = nil
    ) async -> String? {
        guard !creating else { return nil }
        guard let config = appState.config else {
            createError = L10n.string("尚未连接服务器。")
            return nil
        }
        creating = true
        createError = nil
        defer { creating = false }
        if dataSourceMode == .unknown {
            await load(appState: appState)
            guard appState.config == config, dataSourceMode != .unknown else {
                createError = L10n.string("目标列表尚未同步，请刷新后重试。")
                return nil
            }
        }
        if case .kanban(let board) = dataSourceMode {
            do {
                if let parentId, personalTaskKey != nil {
                    await organizer.load(app: appState, board: "board-" + board)
                    guard organizer.ready else {
                        createError = organizer.error ?? "清单布局尚未同步，请刷新后重试。"
                        return nil
                    }
                }
                let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedBody = note.trimmingCharacters(in: .whitespacesAndNewlines)
                let created = try await appState.performAdmin { client, cfg in
                    if let personalTaskKey {
                        return try await client.kanbanCreatePersonalTask(config: cfg, board: board,
                                                                        title: trimmedTitle, body: trimmedBody, idempotencyKey: personalTaskKey)
                    }
                    return try await client.kanbanCreateTask(
                        config: cfg,
                        board: board,
                        title: trimmedTitle,
                        body: trimmedBody,
                        idempotencyKey: UUID().uuidString
                    )
                }
                // 建卡后静默催派一次，让 Hermes 调度器立即感知新目标
                if personalTaskKey == nil {
                    _ = try? await appState.performAdmin { client, cfg in
                        try await client.kanbanDispatch(config: cfg, board: board)
                    }
                }
                if let personalTaskKey {
                    let boardKey = organizationBoard
                    await organizer.load(app: appState, board: boardKey)
                    guard organizer.ready else {
                        createError = organizer.error ?? "任务已创建，但分类和清单位置尚未确认，请刷新核对。"
                        return nil
                    }
                    let position = (organizationRows.last { $0.parent == parentId }?.position ?? 0) + 1024
                    let placement = GoalPlacement(
                        id: created.id, parent: parentId, position: position,
                        folderName: nil,
                        category: category ?? GoalCategorySuggestion.infer(from: trimmedTitle + " " + trimmedBody),
                        categoryIsExplicit: category != nil,
                        isAssistantTask: false, isTask: true
                    )
                    if !(await organizer.save(placement, app: appState, board: boardKey)) {
                        createError = organizer.error ?? "任务已创建，但清单位置尚未确认，请刷新核对。"
                        return nil
                    }
                }
                await refetch(appState: appState)
                if goals.contains(where: { $0.id == created.id }) {
                    return created.id
                }
                createError = L10n.string("目标已提交，但还没有在看板里确认出现，请刷新核对。")
                return nil
            } catch let error as HermesError {
                createError = error.userMessage
                return nil
            } catch {
                createError = L10n.string("目标创建失败，请稍后再试。")
                return nil
            }
        }
        let suggestedCategory = category ?? GoalCategorySuggestion.infer(from: title + " " + note)
        let request = BridgeGoalCreateRequest.make(
            title: title, note: note,
            parentId: parentId, category: suggestedCategory, idempotencyKey: personalTaskKey
        )
        do {
            let created = try await client.createGoal(
                config: config, request: request
            )
            await refetch(appState: appState)
            if goals.contains(where: { $0.id == created.id }) {
                return created.id
            }
            createError = L10n.string("目标已提交，但还没有在列表里确认出现，请关闭后刷新核对。")
            return nil
        } catch let error as OneDayBridgeError {
            createError = Self.message(for: error)
            return nil
        } catch {
            createError = L10n.string("目标创建失败，请稍后再试。")
            return nil
        }
    }

    // MARK: - 编辑保存（PATCH 全量→回读确认字段一致）

    /// 改标题/备注走此路：PATCH 体只带标题/备注
    /// （G-6 里程碑移除后编辑面无第三项），回读后对账
    /// （标题/备注全等）才算保存成功
    func saveEdits(
        appState: AppState, goalID: String, title: String,
        note: String
    ) async -> Bool {
        guard !actingIDs.contains(goalID) else { return false }
        guard let config = appState.config else {
            notes[goalID] = L10n.string("尚未连接服务器。")
            return false
        }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .kanban(let board) = dataSourceMode {
            do {
                try await appState.performAdmin { client, cfg in
                    try await client.kanbanUpdateTask(
                        config: cfg, board: board, id: goalID,
                        title: trimmedTitle, body: trimmedNote
                    )
                }
                await refetch(appState: appState)
                if let current = goal(id: goalID), current.title == trimmedTitle {
                    return true
                }
                notes[goalID] = L10n.string("保存已发出，但再确认时内容对不上，请刷新核对。")
                return false
            } catch let error as HermesError {
                notes[goalID] = error.userMessage
                return false
            } catch {
                notes[goalID] = L10n.string("保存失败，请稍后再试。")
                return false
            }
        }
        let request = BridgeGoalPatchRequest.edited(
            title: title, note: note
        )
        do {
            _ = try await client.patchGoal(
                config: config, id: goalID, request: request
            )
            await refetch(appState: appState)
            guard let current = goal(id: goalID) else {
                notes[goalID] = L10n.string("保存已发出，但再确认时目标不见了，请刷新核对。")
                return false
            }
            let confirmed = current.title == request.title
                && current.note == request.note
            if confirmed {
                return true
            }
            notes[goalID] = L10n.string("保存已发出，但再确认时内容对不上，请刷新核对。")
            return false
        } catch let error as OneDayBridgeError {
            notes[goalID] = Self.message(for: error)
            return false
        } catch {
            notes[goalID] = L10n.string("保存失败，请稍后再试。")
            return false
        }
    }

    // MARK: - 删除（DELETE→回读确认消失才算完成）

    func delete(appState: AppState, goalID: String) async -> Bool {
        guard !actingIDs.contains(goalID) else { return false }
        guard let config = appState.config else {
            notes[goalID] = L10n.string("尚未连接服务器。")
            return false
        }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        if case .kanban(let board) = dataSourceMode {
            do {
                try await appState.performAdmin { client, cfg in
                    try await client.kanbanDeleteTask(
                        config: cfg, board: board, id: goalID
                    )
                }
                await refetch(appState: appState)
                return goal(id: goalID) == nil
            } catch let error as HermesError {
                notes[goalID] = error.userMessage
                return false
            } catch {
                notes[goalID] = L10n.string("删除失败，请稍后再试。")
                return false
            }
        }
        do {
            try await client.deleteGoal(config: config, id: goalID)
            await refetch(appState: appState)
            if goal(id: goalID) == nil {
                return true
            }
            notes[goalID] = L10n.string("删除已发出，但列表里还在，请刷新核对。")
            return false
        } catch let error as OneDayBridgeError {
            // 记录本就已不在＝删除目的已达（回读同口径）
            if case .recordGone = error {
                await refetch(appState: appState)
                return goal(id: goalID) == nil
            }
            notes[goalID] = Self.message(for: error)
            return false
        } catch {
            notes[goalID] = L10n.string("删除失败，请稍后再试。")
            return false
        }
    }

    // MARK: - 状态流转

    /// 请求期间保留原行；服务端回读确认后移动分组，未确认时显示原因。
    func setStatus(
        appState: AppState, goalID: String, status: GoalStatus, restoreColumn: String? = nil
    ) async -> Bool {
        guard !actingIDs.contains(goalID) else { return false }
        guard goal(id: goalID) != nil else { return false }
        guard let config = appState.config else {
            notes[goalID] = L10n.string("尚未连接服务器。")
            return false
        }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        if case .kanban(let board) = dataSourceMode {
            do {
                let targetKanbanStatus = status == .completed ? "done" : (restoreColumn ?? (kanbanTask(id: goalID)?.assignee == nil ? "triage" : "ready"))
                try await appState.performAdmin { client, cfg in
                    try await client.kanbanPatchTaskStatus(
                        config: cfg,
                        board: board,
                        id: goalID,
                        status: targetKanbanStatus
                    )
                }
                let loaded = await refetch(appState: appState)
                guard loaded, goal(id: goalID)?.status == status else {
                    notes[goalID] = L10n.string("状态已提交，请刷新核对结果。")
                    return false
                }
                return true
            } catch let error as HermesError {
                notes[goalID] = error.userMessage
                return false
            } catch {
                notes[goalID] = L10n.string("状态更新失败，请稍后再试。")
                return false
            }
        }
        do {
            _ = try await client.patchGoalStatus(
                config: config, id: goalID, status: status
            )
            let loaded = await refetch(appState: appState)
            guard loaded, let current = goal(id: goalID) else {
                notes[goalID] = L10n.string("状态已提交，但再确认时目标不见了，请刷新核对。")
                return false
            }
            let confirmed = current.status == status
                && (status == .completed
                    ? current.completedAt != nil
                    : current.completedAt == nil)
            if confirmed {
                return true
            }
            notes[goalID] = L10n.string("状态已提交，但再确认时对不上，请刷新核对。")
            return false
        } catch let error as OneDayBridgeError {
            notes[goalID] = Self.message(for: error)
            return false
        } catch {
            notes[goalID] = L10n.string("状态更新失败，请稍后再试。")
            return false
        }
    }

    // MARK: - 分类变更（0.40.0：PATCH {category}→回读确认）

    /// 改/清分类：分类是独立动作（编辑 sheet 里改），走
    /// 专用小体 PATCH、不混全量编辑；回读后分类与请求
    /// 一致才算数。存量目标补分类也走这里（用户自选，
    /// 系统不推断）
    func setCategory(
        appState: AppState, goalID: String,
        category: GoalCategory?
    ) async -> Bool {
        guard !actingIDs.contains(goalID) else { return false }
        if case .kanban = dataSourceMode {
            // 看板任务无独立分类列，避免误写 goals/INDEX.md 触发 recordGone 假报错
            return true
        }
        guard let config = appState.config else {
            notes[goalID] = L10n.string("尚未连接服务器。")
            return false
        }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        do {
            _ = try await client.patchGoalCategory(
                config: config, id: goalID, category: category
            )
            await refetch(appState: appState)
            guard let current = goal(id: goalID) else {
                notes[goalID] = L10n.string("分类已提交，但再确认时目标不见了，请刷新核对。")
                return false
            }
            if current.category == category {
                return true
            }
            notes[goalID] = L10n.string("分类已提交，但再确认时对不上，请刷新核对。")
            return false
        } catch let error as OneDayBridgeError {
            notes[goalID] = Self.message(for: error)
            return false
        } catch {
            notes[goalID] = L10n.string("分类更新失败，请稍后再试。")
            return false
        }
    }

    // MARK: - 详情面（P2：条目流＋简报）

    /// 进详情拉条目与简报：失败保持旧缓存不翻空
    /// （与列表同纪律）；目标已不在时如实记 notes
    func loadDetail(appState: AppState, goalID: String) async {
        guard let config = appState.config else { return }
        if case .kanban(let board) = dataSourceMode {
            if let detail = try? await appState.performAdmin({ client, cfg in
                try await client.kanbanTaskDetail(
                    config: cfg, board: board, id: goalID
                )
            }) {
                guard appState.config == config, dataSourceMode == .kanban(board: board) else { return }
                kanbanTasksByID[goalID] = detail.task
                applyGoal(Self.projectKanbanTask(detail.task))
                let mappedEntries = detail.comments.map { comment in
                    let author = comment.author.lowercased()
                    let own = author == "user" || author == KanbanContract.answerAuthor
                    return BridgeGoalEntry(
                        id: comment.id,
                        goalId: goalID,
                        body: comment.body,
                        source: own ? .user : .agent,
                        createdAt: (comment.createdAt ?? Date()).timeIntervalSince1970,
                        title: own || comment.author.isEmpty || comment.author == "default" ? nil : comment.author
                    )
                }.sorted { $0.createdAt < $1.createdAt }
                entriesByGoal[goalID] = mappedEntries
                briefingsByGoal[goalID] = []
                detailLoadedIDs.insert(goalID)
            }
            return
        }
        async let entriesFetch = client.goalEntries(
            config: config, goalID: goalID
        )
        async let briefingsFetch = client.goalBriefings(
            config: config, goalID: goalID
        )
        async let tasksFetch = client.goalTasks(
            config: config, goalID: goalID
        )
        let entries = try? await entriesFetch
        let briefings = try? await briefingsFetch
        let tasks = try? await tasksFetch
        guard appState.config == config, dataSourceMode == .markdown else { return }
        if let entries {
            entriesByGoal[goalID] = entries
        }
        if let briefings {
            briefingsByGoal[goalID] = briefings
        }
        if let tasks {
            goalTasksByGoal[goalID] = tasks
        }
        if entries != nil || briefings != nil {
            detailLoadedIDs.insert(goalID)
        }
    }

    private func refetchGoalTasks(
        appState: AppState, goalID: String
    ) async {
        guard let config = appState.config else { return }
        if let fetched = try? await client.goalTasks(
            config: config, goalID: goalID
        ) {
            guard appState.config == config, dataSourceMode == .markdown else { return }
            goalTasksByGoal[goalID] = fetched
        }
    }

    private func refetchEntries(
        appState: AppState, goalID: String
    ) async {
        guard let config = appState.config else { return }
        if let fetched = try? await client.goalEntries(
            config: config, goalID: goalID
        ) {
            guard appState.config == config, dataSourceMode == .markdown else { return }
            entriesByGoal[goalID] = fetched
            detailLoadedIDs.insert(goalID)
        }
    }

    // MARK: - GD-3 打开记录 / GD-2 归组

    /// 打开一封简报时记下打开时刻（GD-3）：只供台账
    /// 看「写了没看」，不是用户写动作——失败静默、
    /// 不打扰；成功后以桥的回执整行替换本地这封信
    /// （lastOpenedAt 就此在本地可见）
    func markBriefingOpened(
        appState: AppState, goalID: String, briefingID: String
    ) async {
        guard let config = appState.config else { return }
        guard let updated = try? await client.markBriefingOpened(
            config: config, goalID: goalID, briefingID: briefingID
        ) else { return }
        if var list = briefingsByGoal[goalID],
           let idx = list.firstIndex(where: { $0.id == briefingID }) {
            list[idx] = updated
            briefingsByGoal[goalID] = list
        }
    }

    /// 未归类面静默刷新：失败保持旧值（与 load 同纪律，
    /// 附属读面不翻主状态）
    private func refreshUngrouped(appState: AppState) async {
        guard let config = appState.config else { return }
        if let response = try? await client.ungroupedTasks(
            config: config
        ) {
            guard appState.config == config else { return }
            installUngroupedTasks(response.items)
        }
    }

    /// 未归类面装载收口（刷新/测试共用一个落点）
    func installUngroupedTasks(_ items: [BridgeUngroupedTask]) {
        ungroupedTasks = items
    }

    /// 归组乐观落点：行同步先从未归类面摘下（接缝，
    /// 单测钉死）；面上没有该行时返回 nil 不动
    @discardableResult
    func applyOptimisticUngroup(taskID: String) -> BridgeUngroupedTask? {
        guard let row = ungroupedTasks.first(where: {
            $0.taskId == taskID
        }) else { return nil }
        ungroupedTasks.removeAll { $0.taskId == taskID }
        return row
    }

    /// 归组失败恢复落点：原行整行放回（按 createdAt
    /// 降序归位，与桥下发序一致）；已在面上不重复放
    func restoreUngrouped(_ row: BridgeUngroupedTask) {
        guard !ungroupedTasks.contains(where: {
            $0.taskId == row.taskId
        }) else { return }
        ungroupedTasks.append(row)
        ungroupedTasks.sort { $0.createdAt > $1.createdAt }
    }

    /// 一键归组（GD-2）：乐观先行——行先从未归类面
    /// 摘下，后台写归属字段；失败把行原样放回＋人话提示
    /// （总纲时序口径）。成功后静默回读两面收口真值
    func assignUngroupedTask(
        appState: AppState, taskID: String, toGoalID goalID: String
    ) async {
        guard ungroupedTasks.contains(where: {
            $0.taskId == taskID
        }) else { return }
        guard let config = appState.config else {
            ungroupedNote = L10n.string("尚未连接服务器。")
            return
        }
        ungroupedNote = nil
        guard let row = applyOptimisticUngroup(taskID: taskID)
        else { return }
        do {
            _ = try await client.setTaskGoal(
                config: config, taskID: taskID,
                request: BridgeTaskGoalWrite(goalId: goalID)
            )
            await refreshUngrouped(appState: appState)
            await refetchGoalTasks(appState: appState, goalID: goalID)
        } catch let error as OneDayBridgeError {
            restoreUngrouped(row)
            ungroupedNote = Self.message(for: error)
        } catch {
            restoreUngrouped(row)
            ungroupedNote = L10n.string("没归上组，任务还在未归类里，请稍后再试。")
        }
    }

    /// 记一条进展（POST→回读确认新条目出现才算完成）
    func addEntry(
        appState: AppState, goalID: String, body: String
    ) async -> Bool {
        guard !actingIDs.contains(goalID) else { return false }
        guard let config = appState.config else {
            notes[goalID] = L10n.string("尚未连接服务器。")
            return false
        }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        if case .kanban(let board) = dataSourceMode {
            do {
                let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
                try await appState.performAdmin { client, cfg in
                    try await client.kanbanComment(
                        config: cfg, board: board, id: goalID, body: trimmed
                    )
                }
                await loadDetail(appState: appState, goalID: goalID)
                await refetch(appState: appState)
                return true
            } catch let error as HermesError {
                notes[goalID] = error.userMessage
                return false
            } catch {
                notes[goalID] = L10n.string("回复进展失败，请稍后再试。")
                return false
            }
        }
        do {
            let created = try await client.createGoalEntry(
                config: config, goalID: goalID,
                request: .userNote(body)
            )
            await refetchEntries(appState: appState, goalID: goalID)
            // 条目流与目标视图的 latestEntry 是同一份事实
            // 的两面：列表摘要靠 goals 回读，一并刷新
            await refetch(appState: appState)
            if entriesByGoal[goalID]?.contains(
                where: { $0.id == created.id }
            ) == true {
                return true
            }
            notes[goalID] = L10n.string("进展已提交，但还没有在记录里确认出现，请刷新核对。")
            return false
        } catch let error as OneDayBridgeError {
            notes[goalID] = Self.message(for: error)
            return false
        } catch {
            notes[goalID] = L10n.string("记录进展失败，请稍后再试。")
            return false
        }
    }

    // MARK: - 委派「安排一件事」（0.40.0，§308 单轨改形）

    /// §308 前是两步两账：App 直连任务板建卡、再回桥补
    /// 关联，中途失败就留「卡在、关联不在」的半成品。
    /// 现在一次调用走完：桥的 delegate 在同一操作里建卡
    /// ＋写任务的 goalId 字段（桥是目标域属主、补 API
    /// 不加桥），App 回读目标任务面确认新行出现才算
    /// 完成；失败桥侧不落归属，如实留 notes，不假成功
    func delegateTask(
        appState: AppState, goalID: String, title: String
    ) async -> Bool {
        guard !actingIDs.contains(goalID) else { return false }
        guard let config = appState.config else {
            notes[goalID] = L10n.string("尚未连接服务器。")
            return false
        }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .kanban = dataSourceMode {
            let key = UUID().uuidString
            let parent = goal(id: goalID)
            let context = [
                parent.map { "所属目标：\($0.title)" },
                parent?.note.isEmpty == false ? "目标说明：\(parent!.note)" : nil,
                "这是目标下的一项子任务。只完成这项工作，完成后如实提交结果和交付文件。"
            ].compactMap { $0 }.joined(separator: "\n")
            let createdID = await createReturningID(appState: appState, title: trimmedTitle,
                note: context, parentId: goalID, personalTaskKey: key)
            if let createdID {
                await loadDetail(appState: appState, goalID: goalID)
                notes[goalID] = "待办已加入这个目标。需要 AI 执行时，打开子任务点「交给 AI」。"
                return goals.contains(where: { $0.id == createdID })
            }
            notes[goalID] = createError ?? "待办没有确认创建，请刷新核对。"
            return false
        }
        do {
            let created = try await client.delegateGoalTask(
                config: config, goalID: goalID,
                request: BridgeGoalDelegateRequest(
                    title: trimmedTitle,
                    idempotencyKey: UUID().uuidString
                )
            )
            await refetchEntries(appState: appState, goalID: goalID)
            await refetchGoalTasks(appState: appState, goalID: goalID)
            if created.taskId.hasPrefix("native-") || goalTasksByGoal[goalID]?.contains(
                where: { $0.taskId == created.taskId }
            ) == true {
                return true
            }
            notes[goalID] = L10n.string("任务没有确认建成，请到中枢工作段核对。")
            return false
        } catch let error as OneDayBridgeError {
            notes[goalID] = Self.message(for: error)
            return false
        } catch {
            notes[goalID] = L10n.string("安排失败，请稍后再试。")
            return false
        }
    }

    /// 删一条进展纠错（DELETE→回读确认消失才算完成）
    func deleteEntry(
        appState: AppState, goalID: String, entryID: String
    ) async -> Bool {
        guard !actingIDs.contains(goalID) else { return false }
        guard let config = appState.config else {
            notes[goalID] = L10n.string("尚未连接服务器。")
            return false
        }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        do {
            try await client.deleteGoalEntry(
                config: config, goalID: goalID, entryID: entryID
            )
            await refetchEntries(appState: appState, goalID: goalID)
            await refetch(appState: appState)
            if entriesByGoal[goalID]?.contains(
                where: { $0.id == entryID }
            ) != true {
                return true
            }
            notes[goalID] = L10n.string("删除已发出，但记录里还在，请刷新核对。")
            return false
        } catch let error as OneDayBridgeError {
            if case .recordGone = error {
                await refetchEntries(appState: appState, goalID: goalID)
                return entriesByGoal[goalID]?.contains(
                    where: { $0.id == entryID }
                ) != true
            }
            notes[goalID] = Self.message(for: error)
            return false
        } catch {
            notes[goalID] = L10n.string("删除进展失败，请稍后再试。")
            return false
        }
    }

    // MARK: - Hermes 官方看板专属协同动作（催派执行 / AI 一键拆解 / 运行急停 / 释放认领）

    func markAssistantTask(_ taskID: String, appState: AppState) async -> Bool {
        guard organizer.ready,
              let row = organizationRows.first(where: { $0.id == taskID }),
              row.isTask else { return false }
        var updated = row
        updated.isAssistantTask = true
        return await organizer.save(updated, app: appState, board: organizationBoard)
    }

    func completeAssistantTask(
        appState: AppState, taskID: String, runID: String?,
        summary: String, filePaths: [String]
    ) async -> Bool {
        guard case .kanban(let board) = dataSourceMode,
              let config = appState.config,
              let task = kanbanTask(id: taskID) else { return false }
        let shortSummary = String(summary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2400))
        let body = ([shortSummary] + filePaths.map { "交付文件：\($0)" })
            .filter { !$0.isEmpty }.joined(separator: "\n")
        do {
            let marker = "[Hodie 完成回执：\(runID ?? "当前回合")]"
            try await appState.performAdmin { client, cfg in
                let detail = try await client.kanbanTaskDetail(config: cfg, board: board, id: taskID)
                if detail.task.status != "done" {
                    if detail.task.status == "triage" || detail.task.status == "todo" {
                        try await client.kanbanPatchTaskStatus(
                            config: cfg, board: board, id: taskID, status: "ready"
                        )
                    }
                    try await client.kanbanCompleteTask(
                        config: cfg, board: board, id: taskID,
                        result: body.isEmpty ? "AI 已完成这项子任务。" : body,
                        summary: shortSummary.isEmpty ? "AI 已完成这项子任务。" : shortSummary
                    )
                }
                if !detail.comments.contains(where: { $0.body.contains(marker) }) {
                    let files = filePaths.isEmpty ? "" : "\n交付文件：\(filePaths.joined(separator: "、"))"
                    try await client.kanbanComment(
                        config: cfg, board: board, id: taskID,
                        body: "\(marker)\n\(shortSummary.isEmpty ? "AI 已完成这项子任务。" : shortSummary)\(files)"
                    )
                }
                if let parent = organizer.records[taskID]?.parent,
                   let parentTask = try? await client.kanbanTaskDetail(config: cfg, board: board, id: parent),
                   !parentTask.comments.contains(where: { $0.body.contains(marker) }) {
                    try await client.kanbanComment(
                        config: cfg, board: board, id: parent,
                        body: "子任务「\(task.title)」已完成。\n\(marker)\n\(summary)\n\(filePaths.map { "交付文件：\($0)" }.joined(separator: "\n"))"
                    )
                }
            }
            guard appState.config == config else { return false }
            await refetch(appState: appState)
            await loadDetail(appState: appState, goalID: taskID)
            if let parent = organizer.records[taskID]?.parent {
                await loadDetail(appState: appState, goalID: parent)
            }
            return kanbanTask(id: taskID)?.status == "done"
        } catch let error as HermesError {
            notes[taskID] = error.userMessage
            return false
        } catch {
            notes[taskID] = "AI 已回复，但任务完成状态尚未确认。请刷新任务核对。"
            return false
        }
    }

    /// 一键催派当前看板（POST /api/plugins/kanban/dispatch）
    func dispatchBoard(appState: AppState, goalID: String) async -> Bool {
        guard case .kanban(let board) = dataSourceMode,
              !actingIDs.contains(goalID) else { return false }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        do {
            _ = try await appState.performAdmin { client, cfg in
                try await client.kanbanDispatch(config: cfg, board: board)
            }
            await refetch(appState: appState)
            await loadDetail(appState: appState, goalID: goalID)
            return true
        } catch let error as HermesError {
            notes[goalID] = error.userMessage
            return false
        } catch {
            notes[goalID] = L10n.string("派发执行失败，请稍后再试。")
            return false
        }
    }

    /// AI 一键拆解子任务（POST /api/plugins/kanban/tasks/{id}/decompose）
    func decomposeTask(appState: AppState, goalID: String) async -> Bool {
        guard case .kanban(let board) = dataSourceMode,
              !actingIDs.contains(goalID) else { return false }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        do {
            let receipt = try await appState.performAdmin { client, cfg in
                try await client.kanbanDecompose(config: cfg, board: board, id: goalID)
            }
            await refetch(appState: appState)
            await loadDetail(appState: appState, goalID: goalID)
            if !receipt.ok, !receipt.reason.isEmpty {
                notes[goalID] = receipt.reason
                return false
            }
            return true
        } catch let error as HermesError {
            notes[goalID] = error.userMessage
            return false
        } catch {
            notes[goalID] = L10n.string("AI 拆解失败，请稍后再试。")
            return false
        }
    }

    /// 运行中急停（POST /api/plugins/kanban/runs/{run_id}/terminate）
    func terminateTaskRun(appState: AppState, goalID: String, runID: Int) async -> Bool {
        guard case .kanban(let board) = dataSourceMode,
              !actingIDs.contains(goalID) else { return false }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        do {
            try await appState.performAdmin { client, cfg in
                try await client.kanbanTerminateRun(config: cfg, board: board, runID: runID)
            }
            await refetch(appState: appState)
            await loadDetail(appState: appState, goalID: goalID)
            return true
        } catch let error as HermesError {
            notes[goalID] = error.userMessage
            return false
        } catch {
            notes[goalID] = L10n.string("停止运行失败，请稍后再试。")
            return false
        }
    }

    /// 释放卡住认领（POST /api/plugins/kanban/tasks/{id}/reclaim）
    func reclaimTask(appState: AppState, goalID: String) async -> Bool {
        guard case .kanban(let board) = dataSourceMode,
              !actingIDs.contains(goalID) else { return false }
        actingIDs.insert(goalID)
        notes.removeValue(forKey: goalID)
        defer { actingIDs.remove(goalID) }
        do {
            try await appState.performAdmin { client, cfg in
                try await client.kanbanReclaimTask(config: cfg, board: board, id: goalID)
            }
            await refetch(appState: appState)
            await loadDetail(appState: appState, goalID: goalID)
            return true
        } catch let error as HermesError {
            notes[goalID] = error.userMessage
            return false
        } catch {
            notes[goalID] = L10n.string("释放认领失败，请稍后再试。")
            return false
        }
    }

    func resetForServerSwitch() {
        organizer.reset()
        activeLoad = nil
        loadState = .loading
        dataSourceMode = .unknown
        availableBoards = []
        activeBoardSlug = KanbanContract.boardSlug
        kanbanTasksByID = [:]
        goals = []
        actingIDs.removeAll()
        notes.removeAll()
        creating = false
        createError = nil
        entriesByGoal.removeAll()
        briefingsByGoal.removeAll()
        goalTasksByGoal.removeAll()
        ungroupedTasks = []
        ungroupedNote = nil
        detailLoadedIDs.removeAll()
        contentConfigKey = nil
        contentUpdatedAt = nil
        lastRefreshFailed = false
        cacheSeededForKey = nil
        goalFingerprints.removeAll()
        freshness.invalidate()
        Self.removeSnapshot()
    }
}
