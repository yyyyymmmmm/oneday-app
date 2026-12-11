import CryptoKit
import Foundation
import OneDayCore

/// 点子数据中枢（P5，0.11.0；0.32.0 P1 升级）：oneday-
/// bridge 点子仓的状态面＋「转任务」的执行面。口径：
/// ①桥未连接/未开通与 GoalsStore 同分法（共用其静态
/// 映射，不另立一套说法）；②写动作分档（§233）：转
/// 任务/新建/删除等确认类仍回读确认才算完成；**放
/// 下/忽略改乐观**——卡当拍离场、后台 PATCH，失败
/// 卡回来＋行内提示；③转任务经 P3 KanbanStore 适配层落板——板未开通
/// 如实提示、不假成功，确认建卡后把任务 id 经 PATCH
/// 回写桥端 idea（taskId＋status=adopted，服务端为
/// 「已转」唯一真源；0.32.0 退役旧本地 convertedIdeaIDs
/// 标记，换设备/清缓存不再丢状态）；④忽略走 PATCH
/// dismissed、不弹确认（低风险动作不打扰）；⑤关联
/// 目标名只从同批拉到的目标列表解析，解析不到不显示、
/// 不编名（目标被删后服务端会把 goalId 置 null，回读
/// 即自愈）；⑥生成管道账面（generationInfo）只供空态
/// 与页脚节奏文案，拉不到时这两处降级、不假造。
@MainActor
@Observable
final class IdeasStore: TenantResettable {
    typealias LoadState = GoalsStore.LoadState

    private(set) var loadState: LoadState = .loading
    private(set) var ideas: [BridgeIdea] = []
    /// 关联目标解析与新建 picker 的数据源（拉不到只
    /// 降级这两处，点子本体照常）
    private(set) var goals: [BridgeGoal] = []
    /// 生成管道账面（上次/下次运行与近轮记录）；旧桥
    /// 无此端点时为 nil，空态按「清完」侧收、不编时间
    private(set) var generationInfo: BridgeGenerationInfo?
    /// 正在转任务/忽略/删除的点子 id
    private(set) var actingIDs: Set<String> = []
    /// 正在新建（表单防重复提交）
    private(set) var creating = false
    private(set) var createError: String?
    /// 卡内行内提示（转任务/忽略/删除的人话，不弹模态）
    private(set) var notes: [String: String] = [:]
    /// 最近一次删除的成功回响（同类面口径：文件页/
    /// 交付物页删成落「已删除「名」。」小字明示）；
    /// 只在回读确认消失时落字，新一次删除开始即清、
    /// 不叠旧回响；删除未落定不落此字（只走 notes）
    private(set) var deleteNotice: String?

    private let client: OneDayBridgeClientProtocol
    private var loadRequest: UUID?
    private var loadingConfig: ServerConfig?
    /// 新鲜度门（§367）：读触发先过门，TTL 内零请求
    private var freshness = FreshnessGate(
        ttl: FreshnessGate.standardListTTL
    )

    // MARK: - 回写待核账（2026-12-02）

    /// 标记期望：回写后回读判定的期望态——
    /// 「已落地」看状态、「已转」看 taskId 落字
    enum MarkerExpectation: Equatable {
        case adopted
        case resultGoal(String)
        case task(String)

        func isMet(by idea: BridgeIdea) -> Bool {
            switch self {
            case .adopted:
                return idea.status == .adopted
            case .resultGoal(let id): return idea.status == .adopted && idea.resultGoalID == id
            case .task(let id):
                return idea.taskId == id
            }
        }
    }

    /// 待核条目：回写当拍回读判不出（读失败）时挂
    /// 账，等下轮成功刷新对账自愈。request 是原回
    /// 写体（重写即原样重发、幂等），note 是最终仍
    /// 没落时才亮的待同步提示
    struct PendingMarker: Equatable {
        var expectation: MarkerExpectation
        var request: BridgeIdeaPatchRequest
        var note: String
        var rewriteAttempted = false
    }

    /// 待核账：主动作已成、标记未定——不亮提示、
    /// 不假成功，下轮刷新对账（见 reconcilePending-
    /// Markers）；换服务器随 resetForServerSwitch 清
    private(set) var pendingMarkers: [String: PendingMarker] = [:]
    /// 正在后台重写对账的点子（防同条重复起单）
    private var markerReconciling: Set<String> = []

    /// 回读三分判定：确认落地／确认没落地／读不到
    /// 判不出——旧口径只有一拍回读且读失败被 try?
    /// 吞掉拿内存旧值验，三者混成同一个「没确认上」
    private enum MarkerVerdict {
        case confirmed
        case absent
        case unknown
    }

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
        guard !ideas.isEmpty,
              lastRefreshFailed,
              let contentUpdatedAt
        else { return nil }
        return ContentFreshnessText.line(
            updatedAt: contentUpdatedAt,
            refreshFailed: lastRefreshFailed
        )
    }

    nonisolated static var defaultSnapshotFileURL: URL {
        ContentSnapshotFile.fileURL("IdeaListSnapshot-v1.json")
    }

    /// 服务器已无会话时删掉落盘快照（防旧内容复活）
    static func removeSnapshot() {
        ContentSnapshotFile.remove(
            from: defaultSnapshotFileURL
        )
    }

    /// 播种（stale 半边）：load 入口首行调用，网络
    /// 返回前内容已在屏；换键先清外来货、键不符弃
    /// 用、解码失败按无快照处理
    func seedFromCacheIfNeeded(configKey: String) {
        guard cacheSeededForKey != configKey else { return }
        cacheSeededForKey = configKey
        if contentConfigKey != configKey {
            ideas = []
            goals = []
            generationInfo = nil
            refreshCategorySections()
            contentConfigKey = nil
            contentUpdatedAt = nil
            lastRefreshFailed = false
        }
        guard ideas.isEmpty,
              let payload = ContentSnapshotFile.load(
                  IdeaListCachePayload.self,
                  from: snapshotFileURL
              ),
              payload.configKey == configKey
        else { return }
        // 空载荷不算种子：不装、不翻态（无缓存＋拉
        // 取失败必须落诚实失败态，见状态机口径）
        guard !payload.ideas.isEmpty else { return }
        installLoadedIdeas(payload.ideas.map(\.idea))
        goals = payload.goals.map(\.goal)
        generationInfo = payload.generationInfo?.info
        contentConfigKey = configKey
        contentUpdatedAt = payload.savedAt
        if loadState != .ready { loadState = .ready }
    }

    /// 整份覆写快照（点子本体＋附带目标列表＋生成
    /// 账面同批）；无归属键不动磁盘
    private func persistSnapshot() {
        guard let contentConfigKey else { return }
        let payload = IdeaListCachePayload(
            configKey: contentConfigKey,
            savedAt: contentUpdatedAt ?? Date(),
            ideas: ideas.map(IdeaCacheDTO.init),
            goals: goals.map(GoalCacheDTO.init),
            generationInfo: generationInfo.map(
                GenerationInfoCacheDTO.init
            )
        )
        ContentSnapshotFile.save(
            payload, to: snapshotFileURL
        )
    }

    init(
        client: OneDayBridgeClientProtocol = NativeFeedIdeasClient(),
        snapshotFileURL: URL = IdeasStore.defaultSnapshotFileURL
    ) {
        self.client = client
        self.snapshotFileURL = snapshotFileURL
    }

    // MARK: - 呈现口径（收口在 Core IdeaBoard）

    /// 待阅：生成卡在前、手记在后，各按时间倒序。
    /// §177 后只余内部用途（忽略回读确认判据），不
    /// 再是页面分区——页面结构走 categorySections
    var pendingIdeas: [BridgeIdea] {
        IdeaBoard.pendingList(ideas)
    }

    /// 已采纳：近 30 天。§177 后只余内部用途（任务
    /// 板预拉判据），不再是页面分区
    var adoptedIdeas: [BridgeIdea] {
        IdeaBoard.adoptedList(ideas, now: Date().timeIntervalSince1970)
    }

    /// 页面唯一结构（§177 立形、§459 曾换 domain 键、2026-11-30 皇上定回七类）：分类
    /// 小节（标题＋卡片），分节键＝category（§177 七类原名
    /// 键或中文名），口径收口在 Core
    /// IdeaBoard.categorySections。
    /// §415 改存储快照：旧计算属性每次访问重分组
    /// （body 一趟多次访问多次付账）——现由三个数
    /// 据变更漏斗（installLoadedIdeas/applyOpti-
    /// misticDismiss/restoreDismissed）在落点重算，
    /// 呈现侧读零计算（照资源库快照模板收口）
    private(set) var categorySections: [IdeaCategorySection] = []

    /// 分节快照修订号（§415）：每次重算 +1，钉测
    /// 以此断言呈现侧反复读不重算
    private(set) var categorySectionsRevision = 0

    /// 快照重算落点（数据变更漏斗共用）：入参口径
    /// 与旧计算属性逐字同（IdeaBoard.categorySec-
    /// tions＋当前时刻——已采纳 30 天窗随数据变更
    /// 刷新，与旧「下次访问重算」在可见面同果）
    private func refreshCategorySections() {
        categorySections = IdeaBoard.categorySections(
            ideas, now: Date().timeIntervalSince1970
        )
        categorySectionsRevision += 1
    }

    var hasVisibleIdeas: Bool {
        !categorySections.isEmpty
    }

    /// 空态分法：还没生产过 vs 这一轮已清完
    var emptyKind: IdeaBoard.EmptyKind {
        IdeaBoard.emptyKind(
            totalIdeas: ideas.count,
            lastRunAt: generationInfo?.lastRunAt
        )
    }

    func isConverted(_ idea: BridgeIdea) -> Bool {
        idea.isAdopted
    }

    func goalTitle(for idea: BridgeIdea) -> String? {
        guard let goalId = idea.goalId else { return nil }
        return goals.first { $0.id == goalId }?.title
    }

    /// 已采纳行尾的任务状态文案：从任务板快照按
    /// taskId 查列名派生；查不到回 nil（只显已转任务）
    func taskStatusText(
        for idea: BridgeIdea, kanban: KanbanStore
    ) -> String? {
        let raw = idea.taskId.flatMap { id in
            kanban.snapshot?.tasks.first { $0.id == id }?.status
        }
        return IdeaBoard.taskStatusText(
            idea: idea, taskStatusRaw: raw
        )
    }

    // MARK: - 加载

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

    let refreshFeedback = ContentRefreshFeedback()

    func startPullRefresh(appState: AppState) {
        guard let token = refreshFeedback.begin() else { return }
        Task {
            let initialIDs = Set(ideas.map(\.id))
            let owner = appState.accountGeneration
            let readAt = Date()
            refreshFeedback.update(.reading, token: token)
            await load(appState: appState, now: readAt)
            guard appState.accountGeneration == owner else { return }
            if contentUpdatedAt == readAt {
                refreshFeedback.update(.finished(Set(ideas.map(\.id)).subtracting(initialIDs).count), token: token)
            } else {
                refreshFeedback.update(.failed(L10n.string("刷新失败，请稍后重试。")), token: token)
            }
        }
    }

    func load(appState: AppState, now: Date = Date()) async {
        guard let config = appState.config else {
            loadState = .failed(L10n.string("尚未连接服务器。"))
            return
        }
        // 缓存优先：先以落盘种子上屏，网络结果回来
        // 再换新——弱网冷启不再整屏报错／空白
        seedFromCacheIfNeeded(configKey: config.baseString)
        guard loadRequest == nil || loadingConfig != config else { return }
        let request = UUID()
        loadRequest = request
        loadingConfig = config
        defer { if loadRequest == request { loadRequest = nil } }
        func current() -> Bool { loadRequest == request && appState.config == config && !Task.isCancelled }
        do {
            let fetched = try await client.ideas(
                config: config
            )
            guard current() else { return }
            if fetched.isEmpty, !ideas.isEmpty {
                // 路径甲兜底：已持有内容时空结果不整
                // 表覆写（撕裂读／假空防线，与动态同
                // 式）；保旧内容＋标新鲜度
                lastRefreshFailed = true
            } else {
                installLoadedIdeas(fetched)
                contentConfigKey = config.baseString
                contentUpdatedAt = now
                lastRefreshFailed = false
                freshness.stamp(
                    configKey: config.baseString, now: now
                )
                // §219：名单到手即扫 §219 前的旧点子预填
                // 存量（逐字再生须拿原点子，这是最早能严
                // 格核验的时点；判定从严、亲笔零误伤，
                // 与 FeedStore 的动态清扫同式）
                appState.sideChats.purgeLegacyIdeaDrafts(
                    ideas: ideas,
                    links: appState.sessionLedger.ideaThreadIDs
                )
                // 待核账对账：本轮是权威新值，挂账的
                // 回写标记在此自愈销账（或落最终提示）
                reconcilePendingMarkers(appState: appState)
            }
            loadState = .ready
        } catch let error as OneDayBridgeError {
            guard current() else { return }
            if loadState == .ready {
                lastRefreshFailed = true
                return
            }
            loadState = GoalsStore.state(for: error)
        } catch {
            guard current() else { return }
            if loadState == .ready {
                lastRefreshFailed = true
                return
            }
            loadState = .failed(L10n.string("点子没读出来，可能是网络或服务暂时没响应"))
        }
        // 附带面：目标列表（只认 kanban，经共享
        // GoalsStore 投影）与生成账面，失败只降级
        await appState.sharedGoalsStore().loadIfNeeded(appState: appState)
        guard current() else { return }
        goals = appState.sharedGoalsStore().goals
        if let fetched = try? await client.generationInfo(
            config: config
        ) {
            guard current() else { return }
            generationInfo = fetched
        }
        // 本轮结果（点子＋附带面）整份回写快照
        guard current() else { return }
        persistSnapshot()
    }

    /// 静默回读（写动作确认专用）：失败不翻态、不动旧数
    private func refetch(appState: AppState) async {
        guard let config = appState.config else { return }
        let generation = appState.accountGeneration
        if let fetched = try? await client.ideas(config: config) {
            guard appState.accountGeneration == generation else { return }
            installLoadedIdeas(fetched)
            contentConfigKey = config.baseString
            contentUpdatedAt = Date()
            lastRefreshFailed = false
            // 写后回读即全量现值：落账新鲜度（回读本身
            // 不经门、不许被门跳过，§367.4）
            freshness.stamp(
                configKey: config.baseString, now: Date()
            )
            reconcilePendingMarkers(appState: appState)
        }
        await appState.sharedGoalsStore().loadIfNeeded(appState: appState)
        guard appState.accountGeneration == generation else { return }
        goals = appState.sharedGoalsStore().goals
        if let fetched = try? await client.generationInfo(
            config: config
        ) {
            guard appState.accountGeneration == generation else { return }
            generationInfo = fetched
        }
        guard appState.accountGeneration == generation else { return }
        persistSnapshot()
    }

    /// 写后权威回读＋三分判定（回执对账纪律，
    /// 2026-12-02）：直调桥端名单读权威源——不读本
    /// 地落盘快照、不拿内存旧值当判据。旧 refetch 以
    /// try? 吞读错、调用方再验内存数组：读失败、读
    /// 到写可见性未稳的旧文件，都与「真没落地」混
    /// 成同一个「没确认上」提示（真机实证：服务端
    /// 文件里标记已落、提示仍亮）。读成功顺手整表
    /// 安装＋落新鲜度（与 refetch 同落点）；读失败
    /// 判 unknown、不动旧数据
    private func refetchAndVerify(
        appState: AppState, ideaID: String,
        expectation: MarkerExpectation
    ) async -> MarkerVerdict {
        guard let config = appState.config else { return .unknown }
        let fetched: [BridgeIdea]
        do {
            fetched = try await client.ideas(config: config)
        } catch {
            return .unknown
        }
        installLoadedIdeas(fetched)
        contentConfigKey = config.baseString
        contentUpdatedAt = Date()
        lastRefreshFailed = false
        freshness.stamp(configKey: config.baseString, now: Date())
        await appState.sharedGoalsStore().loadIfNeeded(appState: appState)
        goals = appState.sharedGoalsStore().goals
        if let fetched = try? await client.generationInfo(
            config: config
        ) {
            generationInfo = fetched
        }
        persistSnapshot()
        guard let after = fetched.first(where: { $0.id == ideaID })
        else { return .absent }
        return expectation.isMet(by: after) ? .confirmed : .absent
    }

    /// 回写结算（三分）：confirmed→true（调用方落成
    /// 功口径）；absent→按原回写体幂等重写一次再
    /// 验，仍 absent→落待同步提示、false；
    /// unknown→挂待核账（不亮提示）、false——主
    /// 动作已成，标记由下轮刷新对账自愈
    private func settleMarker(
        appState: AppState, ideaID: String,
        expectation: MarkerExpectation,
        request: BridgeIdeaPatchRequest,
        unconfirmedNote: String
    ) async -> Bool {
        guard let config = appState.config else { return false }
        switch await refetchAndVerify(
            appState: appState, ideaID: ideaID,
            expectation: expectation
        ) {
        case .confirmed:
            pendingMarkers.removeValue(forKey: ideaID)
            return true
        case .absent:
            do {
                _ = try await client.patchIdea(
                    config: config, id: ideaID, request: request
                )
            } catch {
                notes[ideaID] = unconfirmedNote
                return false
            }
            switch await refetchAndVerify(
                appState: appState, ideaID: ideaID,
                expectation: expectation
            ) {
            case .confirmed:
                pendingMarkers.removeValue(forKey: ideaID)
                return true
            case .absent:
                notes[ideaID] = unconfirmedNote
                return false
            case .unknown:
                pendingMarkers[ideaID] = PendingMarker(
                    expectation: expectation, request: request,
                    note: unconfirmedNote, rewriteAttempted: true
                )
                return false
            }
        case .unknown:
            pendingMarkers[ideaID] = PendingMarker(
                expectation: expectation, request: request,
                note: unconfirmedNote, rewriteAttempted: false
            )
            return false
        }
    }

    /// 待核账对账（每轮成功刷新后）：标记已落→静
    /// 默销账；仍没落且没重写过→后台按原回写体幂
    /// 等重写一次再验（成了销账、败了落待同步提
    /// 示、读不到留账下轮再对）；重写过又经一轮成
    /// 功刷新仍没落→落待同步提示并销账
    private func reconcilePendingMarkers(appState: AppState) {
        guard let config = appState.config else { return }
        for ideaID in Array(pendingMarkers.keys) {
            guard let pending = pendingMarkers[ideaID],
                  !markerReconciling.contains(ideaID)
            else { continue }
            if let current = ideas.first(where: { $0.id == ideaID }),
               pending.expectation.isMet(by: current) {
                pendingMarkers.removeValue(forKey: ideaID)
                continue
            }
            if pending.rewriteAttempted {
                notes[ideaID] = pending.note
                pendingMarkers.removeValue(forKey: ideaID)
                continue
            }
            var entry = pending
            entry.rewriteAttempted = true
            pendingMarkers[ideaID] = entry
            markerReconciling.insert(ideaID)
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { markerReconciling.remove(ideaID) }
                do {
                    _ = try await client.patchIdea(
                        config: config, id: ideaID,
                        request: entry.request
                    )
                } catch {
                    if pendingMarkers[ideaID] != nil {
                        notes[ideaID] = entry.note
                        pendingMarkers.removeValue(forKey: ideaID)
                    }
                    return
                }
                let verdict = await refetchAndVerify(
                    appState: appState, ideaID: ideaID,
                    expectation: entry.expectation
                )
                switch verdict {
                case .confirmed:
                    pendingMarkers.removeValue(forKey: ideaID)
                case .absent:
                    if pendingMarkers[ideaID] != nil {
                        notes[ideaID] = entry.note
                        pendingMarkers.removeValue(forKey: ideaID)
                    }
                case .unknown:
                    break
                }
            }
        }
    }

    // MARK: - 新建（POST→回读确认出现才算完成）

    func create(
        appState: AppState, title: String, detail: String,
        goalId: String?, category: String?
    ) async -> Bool {
        guard !creating else { return false }
        guard let config = appState.config else {
            createError = L10n.string("尚未连接服务器。")
            return false
        }
        creating = true
        createError = nil
        defer { creating = false }
        var request = BridgeIdeaCreateRequest.make(
            title: title, detail: detail, goalId: goalId,
            category: category
        )
        // Persist only a digest and the outstanding request ID. A lost POST receipt or
        // a failed readback must retry the same creation, including after relaunch.
        let fields = [config.localAccountID(gatewayKey: KeychainStore.read(account: CredentialKey.apiKey) ?? ""), request.title, request.detail, request.category, request.goalId]
        let encoded = (try? JSONEncoder().encode(fields)) ?? Data()
        let digest = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        let pendingKey = "ideas.pendingCapture." + digest
        let requestID = UserDefaults.standard.string(forKey: pendingKey).flatMap(UUID.init(uuidString:)) ?? UUID()
        UserDefaults.standard.set(requestID.uuidString, forKey: pendingKey)
        request.requestID = requestID
        do {
            let created = try await client.createIdea(
                config: config, request: request
            )
            await refetch(appState: appState)
            if ideas.contains(where: { $0.id == created.id }) {
                UserDefaults.standard.removeObject(forKey: pendingKey)
                return true
            }
            createError = L10n.string("点子已提交，但还没有在列表里确认出现，请关闭后刷新核对。")
            return false
        } catch let error as OneDayBridgeError {
            createError = GoalsStore.message(for: error)
            return false
        } catch {
            createError = L10n.string("点子创建失败，请稍后再试。")
            return false
        }
    }

    // MARK: - 删除（DELETE→回读确认消失才算完成）

    func delete(appState: AppState, idea: BridgeIdea) async {
        // 新一次删除动作开始：旧回响先清，落点由本次
        // 回读定（未连接等早退分支同口径，不留陈字）
        deleteNotice = nil
        guard !actingIDs.contains(idea.id) else { return }
        guard let config = appState.config else {
            notes[idea.id] = L10n.string("尚未连接服务器。")
            return
        }
        let generation = appState.accountGeneration
        actingIDs.insert(idea.id)
        notes.removeValue(forKey: idea.id)
        defer {
            if appState.accountGeneration == generation { actingIDs.remove(idea.id) }
        }
        do {
            try await client.deleteIdea(config: config, id: idea.id)
            guard appState.accountGeneration == generation else { return }
            await refetch(appState: appState)
            guard appState.accountGeneration == generation else { return }
            applyDeleteOutcome(
                idea: idea,
                stillPresent: ideas.contains(
                    where: { $0.id == idea.id }
                )
            )
        } catch let error as OneDayBridgeError {
            guard appState.accountGeneration == generation else { return }
            if case .recordGone = error {
                await refetch(appState: appState)
                guard appState.accountGeneration == generation else { return }
                if !ideas.contains(where: { $0.id == idea.id }) {
                    // 服务端已无此条＝删成（以回读为准）
                    applyDeleteOutcome(idea: idea, stillPresent: false)
                    return
                }
            }
            notes[idea.id] = GoalsStore.message(for: error)
        } catch {
            guard appState.accountGeneration == generation else { return }
            notes[idea.id] = L10n.string("删除失败，请稍后再试。")
        }
    }

    /// 删除回读落点收口（列表长按菜单与详情 sheet
    /// 两处确认路径共用一个漏斗）：回读确认消失才算
    /// 删成——落删除回响明示删了哪条；还在列表＝未
    /// 落定，只留痕不报已删
    func applyDeleteOutcome(idea: BridgeIdea, stillPresent: Bool) {
        if stillPresent {
            notes[idea.id] = L10n.string("删除已发出，但列表里还在，请刷新核对。")
        } else {
            deleteNotice = L10n.format("已删除「%@」。", idea.title)
        }
    }

    // MARK: - 忽略（§233 乐观：卡先离场，后台 PATCH）

    /// 名单装载收口（load/回读/测试共用一个落点）
    func installLoadedIdeas(_ loaded: [BridgeIdea]) {
        var seen = Set<String>()
        ideas = loaded.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        refreshCategorySections()
    }

    /// 乐观离场落点：把点子从本地名单摘掉并返回摘下
    /// 的原条（失败恢复用）；不在名单里返回 nil
    func applyOptimisticDismiss(ideaID: String) -> BridgeIdea? {
        guard let index = ideas.firstIndex(
            where: { $0.id == ideaID }
        ) else { return nil }
        let removed = ideas.remove(at: index)
        refreshCategorySections()
        // 快照同步回写：冷启种子不得把已忽略的卡带
        // 回来（服务端回读未落定前以本地离场为准）
        persistSnapshot()
        return removed
    }

    /// 失败恢复落点：原条放回名单（呈现序由 IdeaBoard
    /// 派生排序，不靠数组位置）；已在名单里不重复插
    func restoreDismissed(_ idea: BridgeIdea) {
        guard !ideas.contains(where: { $0.id == idea.id })
        else { return }
        ideas.append(idea)
        refreshCategorySections()
        persistSnapshot()
    }

    /// 低风险动作：不弹确认；**卡当拍先离场**，后台
    /// PATCH dismissed＋回读对账——回读后仍在待阅列
    /// 说明服务端没落定，呈现已随回读把卡带回＋留
    /// 提示；网络失败把卡放回＋行内提示。已忽略是终
    /// 态（设计档 §1.4），页内不给恢复入口——想留的
    /// 点子请用删除前的详情页细看。
    /// tooGeneric＝用户标「太泛了」（0.39.0）：随 PATCH 带
    /// dismissReason，桥计入下一轮生成的避让与具体性校准
    func dismiss(
        appState: AppState, idea: BridgeIdea,
        tooGeneric: Bool = false
    ) async {
        guard !actingIDs.contains(idea.id) else { return }
        guard let config = appState.config else {
            notes[idea.id] = L10n.string("尚未连接服务器。")
            return
        }
        actingIDs.insert(idea.id)
        notes.removeValue(forKey: idea.id)
        defer { actingIDs.remove(idea.id) }
        let removed = applyOptimisticDismiss(ideaID: idea.id)
        do {
            _ = try await client.patchIdea(
                config: config, id: idea.id,
                request: BridgeIdeaPatchRequest(
                    status: .dismissed,
                    dismissReason: tooGeneric ? "tooGeneric" : nil
                )
            )
            await refetch(appState: appState)
            if pendingIdeas.contains(where: { $0.id == idea.id }) {
                notes[idea.id] = L10n.string("忽略已发出，但列表里还在，请刷新核对。")
            }
        } catch let error as OneDayBridgeError {
            if let removed { restoreDismissed(removed) }
            notes[idea.id] = GoalsStore.message(for: error)
        } catch {
            if let removed { restoreDismissed(removed) }
            notes[idea.id] = L10n.string("忽略失败，请稍后再试。")
        }
    }

    // MARK: - 一键转任务（经 P3 kanban 适配层＋回写桥）

    /// 流程：先让 KanbanStore 探板（未开通→如实提示、
    /// 不往下走）→ 按 IdeaTaskPlan 组装标题/正文 →
    /// createTaskReturningID（建卡→催派→回板确认并回
    /// 任务 id）→ PATCH 回写桥 taskId（桥同步置
    /// adopted）→ 结算段三分验核 taskId 落字才算完成。
    /// 回写失败时任务已在板上、点子未标已转：标记未
    /// 定走待核账／待同步提示，不假成功、也不回滚任务
    /// 原生点子派活意图：插件只回 canonical 意图
    /// （不标 built、不建会话），真派活在视图经
    /// NativeDispatchService 受理后调 confirmBuilt
    /// 才标 built（假动作扫查 1.2）。非原生点子回
    /// nil，视图回落 convertToTask 看板路。
    func runNative(
        appState: AppState, idea: BridgeIdea
    ) async throws -> NativeDispatchReceipt? {
        guard let config = appState.config else { return nil }
        return try await client.runIdea(
            config: config, id: idea.id
        )
    }

    /// 派活受理后确认 built：status=built＋task_id
    /// 记真会话（native-session: 前缀，打开对话据此
    /// 认会话）。回写失败只落行内提示——活已真派，
    /// 不回滚派活、也不假报状态已同步。
    func confirmBuilt(
        appState: AppState, idea: BridgeIdea, sessionID: String
    ) async {
        guard let config = appState.config else { return }
        do {
            _ = try await client.patchIdea(
                config: config, id: idea.id,
                request: BridgeIdeaPatchRequest(
                    status: .adopted,
                    taskId: NativeFeedIdeasID.sessionTask(sessionID)
                )
            )
            notes.removeValue(forKey: idea.id)
        } catch {
            notes[idea.id] = L10n.string(
                "已经开始干了，但点子状态没同步上，刷新后再看。"
            )
        }
        await refetch(appState: appState)
    }

    /// 派活失败行内提示（点子保持待阅，可重试）。
    func noteDispatchFailure(ideaID: String, message: String) {
        notes[ideaID] = message
    }

    func convertToTask(
        appState: AppState, idea: BridgeIdea, kanban: KanbanStore
    ) async {
        guard !actingIDs.contains(idea.id) else { return }
        guard !isConverted(idea) else {
            notes[idea.id] = L10n.string("这个点子已经转成任务了。")
            return
        }
        guard let config = appState.config else {
            notes[idea.id] = L10n.string("尚未连接服务器。")
            return
        }
        actingIDs.insert(idea.id)
        notes.removeValue(forKey: idea.id)
        defer { actingIDs.remove(idea.id) }

        await kanban.load(appState: appState)
        switch kanban.loadState {
        case .unavailable:
            notes[idea.id] = L10n.string("任务板未开通，暂时不能把点子转成任务。")
            return
        case .failed(let message):
            notes[idea.id] = message
            return
        case .loading:
            notes[idea.id] = L10n.string("任务板状态还没确认好，请稍后再试。")
            return
        case .ready:
            break
        }
        let plan = IdeaTaskPlan.make(
            idea: idea, goalTitle: goalTitle(for: idea)
        )
        let taskID = await kanban.createTaskReturningID(
            appState: appState, title: plan.title, body: plan.body
        )
        guard let taskID else {
            notes[idea.id] = kanban.createError
                ?? L10n.string("任务没有确认建成，请到枢纽任务段核对（聊天页点顶部胶囊打开）。")
            return
        }
        do {
            let request = BridgeIdeaPatchRequest(taskId: taskID)
            _ = try await client.patchIdea(
                config: config, id: idea.id,
                request: request
            )
            let settled = await settleMarker(
                appState: appState, ideaID: idea.id,
                expectation: .task(taskID), request: request,
                unconfirmedNote: L10n.string(
                    "任务已建在任务板上，点子的「已转」标记待同步，稍后刷新会自动对齐。"
                )
            )
            if settled {
                // 触感矩阵（0.36.2，规格 §2.3）：点子
                // 采纳＝任务成功——只在结算确认 taskId
                // 落字（＝采纳真落定）时响，未确认不响
                // （提示／挂账由结算段自理）
                Haptics.success()
            }
        } catch let error as OneDayBridgeError {
            notes[idea.id] = L10n.string("任务已建在任务板上，但回写点子状态失败：")
                + GoalsStore.message(for: error)
        } catch {
            notes[idea.id] = L10n.string("任务已建在任务板上，但回写点子状态失败，请刷新核对。")
        }
    }

    // MARK: - kind 落地（§459）：立为目标／建为例行

    /// 立为目标：POST /goals 建目标（标题＝点子标题、
    /// 备注＝点子正文、分类＝旧 category 折算的目
    /// 标分类）→ 回读目标列表确认新目标在列 → PATCH
    /// 点子 adopted 回写 → 回读确认点子状态落字才算
    /// 完成（回读判据，与转任务同档）。回写失败时目
    /// 标已建成、点子未标：如实留 notes、不假成功、
    /// 不回滚目标
    func convertToGoal(appState: AppState, idea: BridgeIdea) async {
        guard !actingIDs.contains(idea.id) else { return }
        guard !isConverted(idea) else {
            notes[idea.id] = L10n.string("这个点子已经落地了。")
            return
        }
        guard appState.config != nil else {
            notes[idea.id] = L10n.string("尚未连接服务器。")
            return
        }
        actingIDs.insert(idea.id)
        notes.removeValue(forKey: idea.id)
        defer { actingIDs.remove(idea.id) }
        // 统一收口至 sharedGoalsStore（自动遵循看板真源或 Markdown 真源，并联动刷新面板）
        let goalsStore = appState.sharedGoalsStore()
        await goalsStore.loadIfNeeded(appState: appState)
        let board = goalsStore.isKanbanBacked ? goalsStore.activeBoardSlug : nil
        let createdID = await goalsStore.createReturningID(
            appState: appState,
            title: idea.title,
            note: idea.detail,
            category: GoalCategory.from(idea.category), personalTaskKey: "idea-goal-" + idea.id
        )
        guard let createdID else {
            notes[idea.id] = goalsStore.createError
                ?? L10n.string("立为目标失败，请稍后再试。")
            return
        }
        goals = goalsStore.goals
        do {
            try await markAdopted(appState: appState, idea: idea, resultID: createdID, board: board)
        } catch is IdeaAdoptionUnconfirmed {
            // 回写段已自理（落待同步提示或挂待核账），不覆写
        } catch let error as OneDayBridgeError {
            notes[idea.id] = GoalsStore.message(for: error)
        } catch {
            notes[idea.id] = L10n.string("立为目标失败，请稍后再试。")
        }
    }

    /// 建为例行的回写段：例行本体由 CronJobFormView
    /// 建成、存在性回读在视图侧（共享 CronStore 名
    /// 单含新 job id）先行确认后以 routineConfirmed
    /// 传入；未确认到不回写、如实留 notes（不许标
    /// 已采纳）；确认后只做点子侧回写＋回读确认
    func markAdoptedForRoutine(
        appState: AppState, idea: BridgeIdea,
        routineConfirmed: Bool
    ) async {
        guard !actingIDs.contains(idea.id) else { return }
        guard appState.config != nil else {
            notes[idea.id] = L10n.string("尚未连接服务器。")
            return
        }
        guard routineConfirmed else {
            notes[idea.id] = L10n.string(
                "例行已提交，但回读列表里还没确认到，请刷新核对。"
            )
            return
        }
        actingIDs.insert(idea.id)
        notes.removeValue(forKey: idea.id)
        defer { actingIDs.remove(idea.id) }
        do {
            try await markAdopted(appState: appState, idea: idea)
        } catch is IdeaAdoptionUnconfirmed {
            // 回写段已自理（落待同步提示或挂待核账），不覆写
        } catch let error as OneDayBridgeError {
            notes[idea.id] = GoalsStore.message(for: error)
        } catch {
            notes[idea.id] = L10n.string("例行已建成，但点子状态回写失败，请刷新核对。")
        }
    }

    /// 采纳回写共用段：PATCH {status: adopted} → 结
    /// 算段三分验核（确认落地／没落地幂等重写一次
    /// 再验／判不出挂待核账），确认落字才算成；未
    /// 确认以 OneDayBridgeError 之外的哨兵错误上抛
    /// 防调用方覆写（结算段已自理：落待同步提示或
    /// 挂待核账，调用方 catch 只处理桥错误与未知
    /// 错误）
    private func markAdopted(
        appState: AppState, idea: BridgeIdea, resultID: String? = nil, board: String? = nil
    ) async throws {
        guard let config = appState.config else { return }
        let request = BridgeIdeaPatchRequest(status: .adopted, resultGoalID: resultID, resultBoard: board)
        _ = try await client.patchIdea(
            config: config, id: idea.id,
            request: request
        )
        let settled = await settleMarker(
            appState: appState, ideaID: idea.id,
            expectation: resultID.map(MarkerExpectation.resultGoal) ?? .adopted, request: request,
            unconfirmedNote: L10n.string(
                "已建成，点子的「已落地」标记待同步，稍后刷新会自动对齐。"
            )
        )
        if settled {
            Haptics.success()
        } else {
            throw IdeaAdoptionUnconfirmed()
        }
    }

    /// 采纳回写未确认哨兵（notes 已就地落字，catch
    /// 侧勿再覆写）
    private struct IdeaAdoptionUnconfirmed: Error {}

    func resetForServerSwitch() {
        refreshFeedback.clear()
        loadRequest = nil
        ideas = []
        goals = []
        generationInfo = nil
        actingIDs.removeAll()
        creating = false
        createError = nil
        notes.removeAll()
        pendingMarkers.removeAll()
        markerReconciling.removeAll()
        deleteNotice = nil
        contentConfigKey = nil
        contentUpdatedAt = nil
        lastRefreshFailed = false
        cacheSeededForKey = nil
        categorySections = []
        categorySectionsRevision += 1
        loadState = .loading
        freshness.invalidate()
        Self.removeSnapshot()
    }
}
