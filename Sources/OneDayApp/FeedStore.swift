import Foundation
import OneDayCore

/// 动态帖列表来自 OneDay 插件。已读与点赞先在本地显示，再按服务器回执核对。
/// 请求失败时恢复点赞状态。生成状态只用于决定空列表文案。
@MainActor
@Observable
final class FeedStore {
    typealias LoadState = GoalsStore.LoadState

    private(set) var loadState: LoadState = .loading
    private(set) var posts: [BridgeFeedPost] = []
    /// 双生产者账面（汇编状态＋段二节奏＋未读数）；
    /// 旧桥无此端点时为 nil，对应呈现降级
    private(set) var generation: BridgeFeedGeneration?
    /// 简报（§459 单层）：当前生效全文＋润色状态；
    /// 拉不到时为 nil，简报行与编辑器呈现降级
    private(set) var briefDoc: BridgeBriefDoc?
    private(set) var briefSaving = false
    private(set) var briefPollID: UUID?
    private(set) var briefReadFailed = false
    @ObservationIgnored private var briefReadID: UUID?
    @ObservationIgnored private var briefSaveID: UUID?
    /// 简报保存的就地错误（人话，呈现于编辑器内）
    private(set) var briefError: String?
    /// 未保存的简报草稿（§459）：编辑器关掉再打开不
    /// 丢字；与服务端回读不一致时编辑器先问用户、
    /// 不许静默吞（判定在编辑器，Store 只留存）
    private(set) var briefDraftText: String?
    /// 点赞失败的轻提醒（§233）：乐观翻心被后台回执
    /// 否掉时落此一句，视图层以轻提示呈现、用户点掉
    /// 即清；成功路径恒 nil
    private(set) var likeNotice: String?
    /// 删除失败的轻提醒：与点赞通道分开——删失败只
    /// 报删除失败，不许借点赞文案顶上来（2026-12-06
    /// 先生报删动态弹「点赞没成功」即此串线）
    private(set) var deleteNotice: String?

    private let client: OneDayBridgeClientProtocol
    private var loadRequest: UUID?
    private var loadingConfig: ServerConfig?
    /// 新鲜度门（§367）：读触发先过门，TTL 内零请求
    private var freshness = FreshnessGate(
        ttl: FreshnessGate.standardListTTL
    )

    // MARK: - 落盘快照（缓存优先，2026-12-02）

    /// 快照文件（照 LibraryListStore 先例可注入，钉
    /// 测以临时文件隔离）
    private let snapshotFileURL: URL
    /// 内存内容所属的连接配置键；与快照载荷的键对
    /// 不上即弃用（换服不串读）
    private(set) var contentConfigKey: String?
    /// 当前内容的服务端拉取时刻（落盘种子取载荷的
    /// savedAt）；新鲜度提示的「上次更新」据此
    private(set) var contentUpdatedAt: Date?
    /// 有内容时最近一轮刷新失败（保旧呈现＋新鲜度
    /// 提示带网络异常字样）
    private(set) var lastRefreshFailed = false
    /// 已为哪个键播过种（换键重播、同学不重复播）
    private var cacheSeededForKey: String?

    /// 后台核对成功不改变版式；仅在保留旧内容的失败态提示。
    var staleNoticeText: String? {
        guard !posts.isEmpty,
              lastRefreshFailed,
              let contentUpdatedAt
        else { return nil }
        return ContentFreshnessText.line(
            updatedAt: contentUpdatedAt,
            refreshFailed: lastRefreshFailed
        )
    }

    nonisolated static var defaultSnapshotFileURL: URL {
        ContentSnapshotFile.fileURL("FeedListSnapshot-v1.json")
    }

    /// 服务器已无会话时删掉落盘快照（防下次冷启把
    /// 已清服务端的内容当种子复活）
    static func removeSnapshot() {
        ContentSnapshotFile.remove(
            from: defaultSnapshotFileURL
        )
    }

    /// 播种（stale 半边，照 LibraryListStore 口径）：
    /// 同步完成、无网络——load 入口首行调用，网络返
    /// 回前内容已在屏。换键先清外来货；载荷键不符
    /// 弃用；解码失败按无快照处理
    func seedFromCacheIfNeeded(configKey: String) {
        guard cacheSeededForKey != configKey else { return }
        cacheSeededForKey = configKey
        if contentConfigKey != configKey {
            posts = []
            generation = nil
            contentConfigKey = nil
            contentUpdatedAt = nil
            lastRefreshFailed = false
        }
        guard posts.isEmpty,
              let payload = ContentSnapshotFile.load(
                  FeedListCachePayload.self,
                  from: snapshotFileURL
              ),
              payload.configKey == configKey
        else { return }
        // 空载荷不算种子：不装、不翻态（无缓存＋拉
        // 取失败必须落诚实失败态，见状态机口径）
        guard !payload.posts.isEmpty else { return }
        installLoadedPosts(payload.posts.map(\.post))
        generation = payload.generation?.generation
        contentConfigKey = configKey
        contentUpdatedAt = payload.savedAt
        if loadState != .ready { loadState = .ready }
    }

    /// 整份覆写快照（savedAt＝内容拉取时刻，本地乐
    /// 观变更回写不推进）；无归属键不动磁盘
    private func persistSnapshot() {
        guard let contentConfigKey else { return }
        let payload = FeedListCachePayload(
            configKey: contentConfigKey,
            savedAt: contentUpdatedAt ?? Date(),
            posts: posts.map(FeedPostCacheDTO.init),
            generation: generation.map(
                FeedGenerationCacheDTO.init
            )
        )
        ContentSnapshotFile.save(
            payload, to: snapshotFileURL
        )
    }
    /// 点赞在飞集（FA-1）：同帖连点防竞态——在飞期
    /// 间再点直接忽略，等回执落定后才接受下一次
    private var likeInFlight: Set<String> = []

    // MARK: - FA-2 种子帖（本地账，不进桥）

    /// 删过的种子帖 id（本地标记，删了不复活——规格
    /// FA-2 写死）；UserDefaults 落盘，键只存 id 集合
    private(set) var deletedSeedIDs: Set<String> = []
    private static let seedDeletedKey = "feed.seed.deletedIDs.v1"
    /// 删过的简报文件帖 id（本地标记，删了不复活——
    /// 与种子帖同式）；UserDefaults 落盘，键只存 id 集合
    private(set) var deletedBriefingIDs: Set<String> = []
    private static let briefingDeletedKey = "feed.briefing.deletedIDs.v1"

    /// 当前可见的种子帖：从未产出且无真帖时才非空
    /// （判定收口在 Core FeedSeedPosts.visible）
    var seedPosts: [BridgeFeedPost] {
        FeedSeedPosts.visible(
            realPostCount: posts.count,
            neverProduced: emptyKind == .neverProduced,
            deletedIDs: deletedSeedIDs
        )
    }

    /// 删一张种子帖：只落本地标记（种子帖不在桥上，
    /// 没有服务端删除这回事），删后本机不再呈现
    func deleteSeed(_ post: BridgeFeedPost) {
        guard FeedSeedPosts.isSeed(post.id) else { return }
        deletedSeedIDs.insert(post.id)
        ScopedUserDefaults.shared.set(
            Array(deletedSeedIDs), forKey: Self.seedDeletedKey
        )
    }

    /// 服务器已无会话：清掉本机已读/点赞和「种子帖已删」标记
    static func clearPersistedMarks() {
        let scoped = ScopedUserDefaults.shared
        scoped.removeObject(forKey: seedDeletedKey)
        scoped.removeObject(forKey: briefingDeletedKey)
        scoped.removeAll(withPrefix: "native.feed.read.")
        scoped.removeAll(withPrefix: "native.feed.liked.")
        // 落盘内容快照同清（缓存优先包）：服务端既
        // 已无会话，旧内容不许再作种子上屏
        removeSnapshot()
    }

    /// 内存投影丢掉，下一轮 load 按服务端重拉
    func discardLocalProjection() {
        generationRefresh.reset()
        refreshFeedback.clear()
        loadRequest = nil
        posts = []
        generation = nil
        briefReadID = nil
        briefSaveID = nil
        briefPollID = nil
        briefSaving = false
        briefReadFailed = false
        briefDoc = nil
        briefDraftText = nil
        briefError = nil
        likeNotice = nil
        deleteNotice = nil
        deletedSeedIDs = []
        if let saved = ScopedUserDefaults.shared.stringArray(forKey: Self.seedDeletedKey) {
            deletedSeedIDs = Set(saved)
        }
        deletedBriefingIDs = []
        if let saved = ScopedUserDefaults.shared.stringArray(forKey: Self.briefingDeletedKey) {
            deletedBriefingIDs = Set(saved)
        }
        freshness = FreshnessGate(ttl: FreshnessGate.standardListTTL)
        loadState = .loading
        // 落盘快照一并作废（本机投影既已按服务端真
        // 源丢弃，种子不得把旧内容再带回来）
        ContentSnapshotFile.remove(from: snapshotFileURL)
        contentConfigKey = nil
        contentUpdatedAt = nil
        lastRefreshFailed = false
        cacheSeededForKey = nil
    }

    init(
        client: OneDayBridgeClientProtocol = NativeFeedIdeasClient(),
        snapshotFileURL: URL = FeedStore.defaultSnapshotFileURL
    ) {
        self.client = client
        self.snapshotFileURL = snapshotFileURL
        if let saved = ScopedUserDefaults.shared.stringArray(
            forKey: Self.seedDeletedKey
        ) {
            deletedSeedIDs = Set(saved)
        }
        if let saved = ScopedUserDefaults.shared.stringArray(
            forKey: Self.briefingDeletedKey
        ) {
            deletedBriefingIDs = Set(saved)
        }
    }

    // MARK: - 呈现口径（收口在 Core FeedBoard）

    var sortedPosts: [BridgeFeedPost] {
        FeedBoard.sorted(posts)
    }

    var dayGroups: [FeedBoard.DayGroup] {
        FeedBoard.dayGroups(sortedPosts, now: Date())
    }

    var unreadCount: Int {
        FeedBoard.unreadCount(posts)
    }

    /// 简报胶囊落点（今日汇编优先，见 FeedBoard）
    var capsulePost: BridgeFeedPost? {
        FeedBoard.capsulePost(posts, now: Date())
    }

    var emptyKind: FeedBoard.EmptyKind {
        FeedBoard.emptyKind(
            hasAnyPost: !posts.isEmpty,
            morningLastRunAt: generation?.segmentTwo?.lastRunAt,
            eventsToday: generation?.assembly?.eventsToday ?? 0
        )
    }

    func post(id: String) -> BridgeFeedPost? {
        // FA-2：详情解析同样认种子帖（它们只在本地）
        posts.first { $0.id == id }
            ?? seedPosts.first { $0.id == id }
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

    /// A tool receipt can arrive while a pull started before the write is still in flight.
    /// Supersede that read so it cannot reinstall the old feed over the new one.
    func refreshAfterChat(appState: AppState) {
        guard let config = appState.config, !appState.isDemo else { return }
        let owner = appState.accountGeneration
        loadRequest = nil
        Task { @MainActor [weak self, weak appState] in
            guard let self, let appState, owner == appState.accountGeneration,
                  appState.config == config else { return }
            await self.load(appState: appState)
        }
    }

    func load(
        appState: AppState, now: Date = Date(), onListRead: (@MainActor () -> Void)? = nil
    ) async {
        #if DEBUG
        if appState.isDemo, ProcessInfo.processInfo.arguments.contains("-odFeedNavigationFixture") {
            installLoadedPosts([
                BridgeFeedPost(
                    id: "demo-navigation", kind: .digest, title: "动态导航测试",
                    body: "这是一篇用于验证详情页返回手势的演示简报。",
                    createdAt: now.timeIntervalSince1970, emoji: nil
                ),
                BridgeFeedPost(
                    id: "demo-about-second", kind: .digest, title: "第二条演示动态",
                    body: "此内容用于验证展开关于时的阅读位置。",
                    why: "这条演示动态有可展开的说明。",
                    createdAt: now.timeIntervalSince1970 - 60
                ),
            ])
            loadState = .ready
            contentUpdatedAt = now
            onListRead?()
            return
        }
        #endif
        guard let config = appState.config else {
            loadState = .failed(L10n.string("尚未连接服务器。"))
            return
        }
        // 缓存优先：先以落盘种子上屏（有内容即
        // .ready），网络结果回来再换新——弱网冷启不
        // 再整屏报错／空白
        seedFromCacheIfNeeded(configKey: config.baseString)
        guard onListRead != nil || loadRequest == nil || loadingConfig != config else { return }
        let request = UUID()
        loadRequest = request
        loadingConfig = config
        defer { if loadRequest == request { loadRequest = nil } }
        func current() -> Bool { loadRequest == request && appState.config == config && !Task.isCancelled }
        do {
            let fetched = try await client.feedPosts(
                config: config
            )
            guard current() else { return }
            // 原生客户端只在列表与状态同时确认空时返回空数组。
            installLoadedPosts(fetched)
            contentConfigKey = config.baseString
            contentUpdatedAt = now
            lastRefreshFailed = false
            freshness.stamp(
                configKey: config.baseString, now: now
            )
            // §208 包 3：名单到手即扫存量旧预填草稿
            // ——逐字再生核验须拿原帖，本点是最早能
            // 严格核验的时点；清扫幂等、逐字不符一
            // 字不动（判定与留痕在 SideChatStore）
            appState.sideChats.purgeLegacyFeedDiscussDrafts(
                posts: posts,
                links: appState.sessionLedger.feedDiscussPostIDs
            )
            loadState = .ready
        } catch let error as OneDayBridgeError {
            guard current() else { return }
            if loadState == .ready {
                // 有内容（含种子）：保旧不翻态，只标
                // 新鲜度——网络失败不再把有内容的面
                // 打回错误态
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
            loadState = .failed(L10n.string("动态没读出来，可能是网络或服务暂时没响应"))
        }
        onListRead?()
        // 附带面：账面失败只降级胶囊/空态口径，帖子照常
        if let fetched = try? await client.feedGeneration(
            config: config
        ) {
            guard current() else { return }
            generation = fetched
        }
        // 本轮结果（帖子＋账面）整份回写快照
        guard current() else { return }
        persistSnapshot()
        // 简报同为附带面：失败只降级简报行（单读口径
        // 与编辑器共用 loadBrief，§473 件一）
        await loadBrief(appState: appState)
    }

    // MARK: - 简报单层（§459）

    /// 用户写入会使先前发起的读取失效。轮询只读这一项，不拉取列表或提交生成任务。
    func loadBrief(appState: AppState) async {
        guard let config = appState.config, !briefSaving, !Task.isCancelled else { return }
        let owner = appState.accountGeneration
        let scope = ServerStorageScope.shared.activeHash
        let request = UUID()
        briefReadID = request
        let doc = try? await client.feedBrief(config: config)
        guard !Task.isCancelled, briefReadID == request, !briefSaving,
              owner == appState.accountGeneration, config == appState.config,
              scope == ServerStorageScope.shared.activeHash else { return }
        briefReadFailed = doc == nil
        if let doc { acceptBrief(doc) }
    }

    private func acceptBrief(_ doc: BridgeBriefDoc) {
        if doc.polishState != .pending {
            briefPollID = nil
        } else if briefPollID == nil || briefDoc?.rawText != doc.rawText {
            briefPollID = UUID()
        }
        briefDoc = doc
        briefReadFailed = false
    }

    /// 仅在动态页可见且前台时由视图任务驱动。耗尽后保留服务端状态，允许手动查询。
    func pollBriefIfPending(
        appState: AppState,
        intervals: [Duration] = [.seconds(2), .seconds(3), .seconds(5), .seconds(8),
                                 .seconds(12), .seconds(17)]
    ) async {
        guard let poll = briefPollID, let config = appState.config else { return }
        let owner = appState.accountGeneration
        let scope = ServerStorageScope.shared.activeHash
        func current() -> Bool {
            !Task.isCancelled && briefPollID == poll && !briefSaving &&
                appState.accountGeneration == owner && appState.config == config &&
                ServerStorageScope.shared.activeHash == scope
        }
        for delay in intervals {
            do { try await Task.sleep(for: delay) } catch { return }
            guard current() else { return }
            await loadBrief(appState: appState)
            guard current() else { return }
        }
        if current() { briefPollID = nil }
    }

    /// PUT 始终发送原文。只有收到相同原文的回执才能清理该版草稿。
    @discardableResult
    func saveBriefText(appState: AppState, _ text: String) async -> Bool {
        guard let config = appState.config, !briefSaving else { return false }
        let owner = appState.accountGeneration
        let scope = ServerStorageScope.shared.activeHash
        let request = UUID()
        briefReadID = nil
        briefPollID = nil
        briefSaveID = request
        briefSaving = true
        briefError = nil
        defer {
            if briefSaveID == request {
                briefSaving = false
                briefSaveID = nil
            }
        }
        func current() -> Bool {
            briefSaveID == request && owner == appState.accountGeneration &&
                config == appState.config && scope == ServerStorageScope.shared.activeHash
        }
        do {
            let doc = try await client.saveFeedText(config: config, text: text)
            guard current() else { return false }
            guard !FeedBriefBoard.textChanged(text, doc.rawText) else {
                briefError = L10n.string("服务器上的原文与本次保存不一致，已保留你的修改。")
                return false
            }
            acceptBrief(doc)
            if briefDraftText == text { briefDraftText = nil }
            return true
        } catch {
            guard current() else { return false }
            if let error = error as? OneDayBridgeError {
                briefError = GoalsStore.message(for: error)
            } else {
                briefError = L10n.string("保存失败，请稍后再试。")
            }
            return false
        }
    }

    /// 编辑器每次改字留存草稿；改回与服务端一致即清
    func noteBriefDraft(_ text: String, serverText: String) {
        briefDraftText = FeedBriefBoard.textChanged(serverText, text)
            ? text : nil
    }

    /// 用户在冲突询问里选了服务端版本：草稿作废
    func discardBriefDraft() {
        briefDraftText = nil
    }

    let generationRefresh = HodieContentRefresh()

    func pullLatest(appState: AppState) {
        generationRefresh.start(.feed, appState: appState, feedback: refreshFeedback,
            ids: { [weak self] in Set(self?.posts.map(\.id) ?? []) },
            read: { [weak self, weak appState] in
                guard let self, let appState else { return false }
                let readAt = Date()
                self.loadRequest = nil
                await self.load(appState: appState, now: readAt)
                return self.contentUpdatedAt == readAt
            })
    }

    let refreshFeedback = ContentRefreshFeedback()

    func startPullRefresh(appState: AppState) {
        guard let token = refreshFeedback.begin() else { return }
        Task { await readLatestPosts(appState: appState, token: token) }
    }

    private func readLatestPosts(appState: AppState, token: UUID) async {
        guard let config = appState.config else {
            refreshFeedback.update(.failed(L10n.string("尚未连接服务器")), token: token)
            return
        }
        let initialIDs = Set(posts.map(\.id))
        let owner = appState.accountGeneration
        refreshFeedback.update(.reading, token: token)
        let readAt = Date()
        @MainActor func finishReading() {
            guard appState.accountGeneration == owner, appState.config == config else {
                refreshFeedback.abandon(token: token)
                return
            }
            let result: ContentRefreshFeedback.Phase = contentUpdatedAt == readAt
                ? .finished(Set(posts.map(\.id)).subtracting(initialIDs).count)
                : .failed(L10n.string("刷新失败，请稍后重试。"))
            refreshFeedback.finishReading(result, token: token)
        }
        await load(appState: appState, now: readAt, onListRead: finishReading)
        finishReading()
    }

    // MARK: - 点赞（§233 乐观时序：点即翻心，桥回执对账）

    /// 名单装载收口（load 与测试共用一个落点）：整表
    /// 替换，附带清扫仍由 load 在装载后单独走
    func installLoadedPosts(_ loaded: [BridgeFeedPost]) {
        var seen = Set<String>()
        posts = loaded.filter {
            !$0.id.isEmpty && !deletedBriefingIDs.contains($0.id)
                && seen.insert($0.id).inserted
        }
    }

    /// 乐观翻心（同步落点，点按当拍生效）：只改目标
    /// 帖的 likedAt，其余帖原样；帖不在名单里不动
    func applyOptimisticLike(
        postID: String, liked: Bool, at ts: Double
    ) {
        posts = posts.map {
            $0.id == postID
                ? $0.withLikedAt(liked ? ts : nil)
                : $0
        }
        // 快照同步回写：冷启种子不得把已翻的心带回
        // 旧态（savedAt 不推进，见 persistSnapshot）
        persistSnapshot()
    }

    /// 回执落定（整帖替换，桥的最终形态为准）
    func settlePost(_ settled: BridgeFeedPost) {
        posts = posts.map { $0.id == settled.id ? settled : $0 }
        persistSnapshot()
    }

    /// 失败恢复（以动作前的原帖整帖放回，呈现回到点
    /// 按前；帖已被新名单换掉时不强插）
    func restorePost(_ original: BridgeFeedPost) {
        posts = posts.map { $0.id == original.id ? original : $0 }
        persistSnapshot()
    }

    func clearLikeNotice() {
        likeNotice = nil
    }

    func clearDeleteNotice() {
        deleteNotice = nil
    }

    /// 点/取消点赞：目标态由当前态取反——**点按当拍
    /// 先翻本地呈现**，后台走桥幂等写（契约 rev2
    /// §1.9），回执到达整帖替换对账；失败恢复原帖＋
    /// 落轻提醒（likeNotice），不许再 try? 静默吞。
    /// 在飞期同帖连点忽略（防两次相反写竞态）
    func toggleLiked(
        appState: AppState, post: BridgeFeedPost,
        onOptimisticChange: (Bool) -> Void
    ) async {
        // FA-2（§239）：种子帖没有桥行，点赞回写短路
        // ——不许拿本地 id 去打桥（行面本地态由视图层管）
        guard !FeedSeedPosts.isSeed(post.id),
              let config = appState.config,
              !likeInFlight.contains(post.id),
              let current = self.post(id: post.id) else { return }
        likeInFlight.insert(post.id)
        defer { likeInFlight.remove(post.id) }
        let target = !current.isLiked
        applyOptimisticLike(
            postID: post.id, liked: target,
            at: Date().timeIntervalSince1970
        )
        onOptimisticChange(target)
        do {
            let settled = try await client.setFeedPostLiked(
                config: config, id: post.id, liked: target
            )
            settlePost(settled)
        } catch {
            restorePost(current)
            likeNotice = L10n.string("点赞没成功，请稍后再试。")
        }
    }

    // MARK: - 已读（§233 本地先行：先落呈现，后台确认）

    /// 本地先落已读（同步落点）：目标帖换已读副本＋
    /// 账面未读数即时按本地名单重算；重复调用幂等
    func applyLocalRead(postID: String, at ts: Double) {
        guard let current = post(id: postID), !current.isRead
        else { return }
        settlePost(current.markedRead(at: ts))
        if let gen = generation {
            generation = BridgeFeedGeneration(
                assembly: gen.assembly,
                morning: gen.morning,
                research: gen.research,
                unread: FeedBoard.unreadCount(posts)
            )
        }
    }

    /// 打开帖子即标记：**本地先落已读**（呈现与未读
    /// 数当拍生效），再向桥确认——回执到达整帖替换
    /// 对账；确认失败静默保留本地已读（低危纯呈现
    /// 态，下轮 load 以服务端名单纠正，不打扰用户）
    func markRead(appState: AppState, post: BridgeFeedPost) async {
        // FA-2（§239）：种子帖没有桥行，已读回写短路
        guard !FeedSeedPosts.isSeed(post.id), !post.isRead else {
            return
        }
        applyLocalRead(
            postID: post.id, at: Date().timeIntervalSince1970
        )
        guard let config = appState.config else { return }
        if let settled = try? await client.markFeedPostRead(
            config: config, id: post.id
        ) {
            settlePost(settled)
        }
    }

    // MARK: - 原生面（新本体：讨论派活/删除/理由回读）

    func discussNative(
        appState: AppState, post: BridgeFeedPost
    ) async throws -> NativeDispatchReceipt? {
        guard let config = appState.config else { return nil }
        return try await client.discussFeedPost(
            config: config, id: post.id
        )
    }

    func deletePost(appState: AppState, post: BridgeFeedPost) async {
        // 非原生帖（存量缓存里的旧文件帖，id 不是
        // native-feed: 数字）：服务端没有这条——走
        // 种子帖同式本地标记删除，删了不复活
        if NativeFeedIdeasID.feedID(post.id) == nil {
            deleteBriefingPostLocally(post)
            return
        }
        guard let config = appState.config else { return }
        let generation = appState.accountGeneration
        guard let index = posts.firstIndex(where: { $0.id == post.id }) else { return }
        let removed = posts.remove(at: index)
        persistSnapshot()
        do {
            try await client.deleteFeedPost(config: config, id: post.id)
            guard appState.accountGeneration == generation else { return }
            if let refreshedIndex = posts.firstIndex(where: { $0.id == post.id }) {
                posts.remove(at: refreshedIndex)
                persistSnapshot()
            }
        } catch {
            guard appState.accountGeneration == generation else { return }
            if !posts.contains(where: { $0.id == post.id }) {
                posts.insert(removed, at: min(index, posts.count))
                persistSnapshot()
            }
            deleteNotice = L10n.string("删除没成功，请稍后再试。")
        }
    }

    /// 存量旧帖本地删除（与 deleteSeed 同式）：只
    /// 落本地墓碑标记＋快照，本机不再呈现；下轮拉
    /// 取经 installLoadedPosts 过滤，不复活
    private func deleteBriefingPostLocally(_ post: BridgeFeedPost) {
        deletedBriefingIDs.insert(post.id)
        ScopedUserDefaults.shared.set(
            Array(deletedBriefingIDs), forKey: Self.briefingDeletedKey
        )
        posts = posts.filter { $0.id != post.id }
        persistSnapshot()
    }

    func refreshWhy(appState: AppState, post: BridgeFeedPost) async {
        guard let config = appState.config,
              let current = self.post(id: post.id) else { return }
        if let settled = try? await client.feedPostWhy(
            config: config, post: current
        ) {
            settlePost(settled)
        }
    }
}
