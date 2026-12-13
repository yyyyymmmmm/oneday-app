import NukeUI
import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 动态格（P3，0.35.0；0.38.0 换代）：形态按设计档
/// 第三章向 Muse 动态页收——帖子扁平排版（kind
/// 瓷砖＋标题＋正文摘＋真图缩略＋refs 蓝字内链＋相
/// 对时间）、单条时间流（§177 撤日期分组：无「今
/// 天/昨天」小节、纯发布时间序，与 Muse 一致）。
/// 紧凑化（§126，用户 2026-11-11 13:24/13:37 拍
/// 板）：顶部简报胶囊行整行删除（§117 胶囊口径作
/// 废），简报设置只归工具栏滑杆钮；一切未读提醒面
/// 撤下（底栏角标/行内蓝点/动作行未读文字，§104/
/// §117 未读口径作废）——已读回写与 readAt 保留为
/// 静默账本，只停提醒面、不停账本；搜索改工具栏
/// 点开式（.toolbar 落点，不再常驻一行）；列表顶
/// 距改条件化（见 topMargin）。
/// §486（2026-11-24，三页审计全抄）：页头安排再
/// 换代——§126 的「简报胶囊行删除＋工具栏点开搜
/// 索」口径就此作废：页内自持页头簇（身份簇＋34
/// 大标题＋标题下字段槽），字段槽静止态＝简报胶
/// 囊（胶囊行以此形态回归，与 §126 删的旧行不同
/// 件）、滚过阈值后＝搜索字段顶替【推定待真机帧
/// 翻案】；链接改 OG 式预览卡、链接出处图不再整
/// 幅渲染。细则见 DESIGN §486 与 feedPageHead。§177：帖面不单独设
/// 色——根 List 与点子页同口径隐藏系统滚动底、透
/// 出页面底 pageBG，帖行同色（此前本页根 List 没
/// 隐藏系统滚动底，列表区被系统默认底罩住、与页
/// 底 #FCFCFC 两色；同为 List 形态的点子页早有此
/// 口径，本页此前独缺）。
/// 数据口径：双生产者在桥端（段一确定性汇编＋段二
/// 简报驱动的调研五步链），App 只读＋已读回写；已
/// 读以服务端 readAt 为真源。简报两层在编辑器里分
/// 开存分开改（兴趣层用户原话、执行层 AI 整理）。
/// 空态二分如实（从未产出/今日无素材），不许假帖
/// 填充。refs 点达对象详情走本栈复用各详情页。
struct FeedView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store: FeedStore { appState.sessionScope.feedStore }
    /// refs 点达与标题解析的数据源（与点子/目标格同
    /// 一套 Store）：台账 199 改走 AppState 共享单例
    /// （§259 先例补齐），与点子格／目标格／目标详
    /// 情同一份，不再自持实例
    private var ideasStore: IdeasStore {
        appState.sharedIdeasStore()
    }
    private var goalsStore: GoalsStore {
        appState.sharedGoalsStore()
    }
    /// §259 三店合一：任务/监测两店走 AppState 共享
    /// 单例，与枢纽/目标/点子各面同一份，不再私建
    private var kanban: KanbanStore {
        appState.sharedKanbanStore()
    }
    private var monitorsStore: MonitorsStore {
        appState.sharedMonitorsStore()
    }
    @State private var path = NavigationPath()
    /// 318 横扫：动态栈防重入队。NavigationPath 塞重复值同样是未定义
    /// 行为（连续点同一帖/同一引用时第二下会再塞一个）；NavigationPath
    /// 不可按元素比对，改用 0.6s 窗口防抖：同一路由 0.6s 内第二下直接
    /// 拦，合法往返（返回再点至少 1s 后）不受影响。
    @State private var lastFeedAppend: (route: Route, at: Date)?
    @State private var imageViewerSession: ImageViewerSession?
    /// 单图快看（Stringers B32 变形查看器）：单张照片走它，多张仍走图库会话
    @State private var imageZoomItem: ImageZoomItem?
    /// 快看变形进度（0→1）：根内容据此同步模糊＋后退
    @State private var imageZoomProgress: CGFloat = 0

    /// 单张照片快看：取到图开变形查看器，取不到回落图库。
    private func openSingleImage(_ item: ChatImageViewerItem) {
        let owner = appState.accountGeneration
        Task {
            let image = await ImageZoomResolver.resolve(item: item, appState: appState)
            guard owner == appState.accountGeneration, !Task.isCancelled else { return }
            if let image {
                imageZoomItem = ImageZoomItem(
                    image: image, sourceRect: nil, accessibilityLabel: ImageZoomResolver.label(for: item)
                )
            } else {
                imageViewerSession = ImageViewerSession(items: [item], initialIndex: 0)
            }
        }
    }
    /// 简报编辑器（0.38.0 两层制）呈现
    @State private var briefEditorShown = false
    @StateObject private var pluginSetup = OneDayPluginSetupSession.shared
    @State private var showPluginSetup = false
    /// 页头身份簇开中枢（§486：簇自聊天页同件接入
    /// 本页，落点与聊天页同为本栈推 AgentHubView）
    @State private var showHub = false
    /// 页头字段槽切换态（§498）：列表内容偏移驱动
    /// （onScrollGeometryChange）——过阈值字段槽由简
    /// 报胶囊换搜索入口；共同簇与大标题行恒常驻（§
    /// 486.4 的整簇收起已废止，本状态不再触碰簇）
    @State private var fieldSlotSwapped = false

    /// 字段槽切换阈值（§486.2 翻案单点之一）：内容
    /// 上滚超此值字段槽换搜索形态（§498：只动字段
    /// 槽，不再收簇）
    private static let collapseThreshold: CGFloat = 24
    /// 搜索（0.47.0 §117；§126 改点开式；§486 改
    /// 页头字段槽）：激活态由标题下字段槽的搜索行
    /// 承载（FileSearchField 单源件），不再走 .sea-
    /// rchable 工具栏落点；按标题＋正文过滤当前已
    /// 载帖，收起即清过滤态（见 body 的 onChange）
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var expandedAboutIDs: Set<String> = []
    /// §208 原帖回跳挂起中的帖 id：回跳请求已消费、
    /// 帖名单未就绪时先挂起，posts 到达后再判（见
    /// resolveFeedOpen）
    @State private var pendingFeedOpenPostID: String?
    /// §208 回跳查无此帖的诚实提示（帖已过期/删除；
    /// 引用块里的快照仍可读，提示只管原帖不在）
    @State private var feedPostGoneNotice = false
    /// 讨论派活失败真因（假动作扫查 1.1：派活失败
    /// 如实报，不开空线程冒充已讨论）
    @State private var discussError: String?
    /// 讨论派活在飞集（派活双跑守卫）：同帖连点只
    /// 派一轮——确定性 submission_id（feed-{uid}）
    /// 是服务端幂等第二道，本集挡客户端重复建会话
    @State private var discussingPostIDs: Set<String> = []
    @State private var swipeRemoval = SpringSwipeRemoval()

    /// 页顶浮层的实测重叠高度（§126）：顶距改条件
    /// 化——§122 的无条件 64pt（spacingXXL＋spacingM）
    /// 在浮层不在场时照收、压出搜索框下约 80pt 死空
    /// （调研量测实证），本包废止。现行壳层没有覆盖
    /// 本页的浮层（全仓核查：任务进展胶囊只在聊天页
    /// safeAreaBar 内，本页工具栏由导航栏安全区托
    /// 管），故本值恒为 nil、顶距恒 0；壳层将来在本
    /// 页上方挂浮层时，把其实测高度写进此处，顶距
    /// 即按 FeedBoard.topClearance 政策（重叠高＋
    /// spacingS）生效。不许再回到无条件写死
    @State private var topOverlayHeight: CGFloat?

    /// §415：派生快照指纹缓存（visiblePosts 收口，
    /// 照资源库 LibrarySnapshotCache 模板）
    @State private var snapshotCache = FeedSnapshotCache()
    @State private var pendingReadPosts: [String: BridgeFeedPost] = [:]
    @State private var readDebounceTask: Task<Void, Never>?

    /// 列表顶部边距（§126）：政策收口在 Core
    /// FeedBoard.topClearance——无重叠恒 0，真重叠
    /// ＝实测重叠高度＋spacingS
    private var topMargin: CGFloat {
        FeedBoard.topClearance(
            overlayHeight: topOverlayHeight,
            gap: OneDayMetrics.spacingS
        )
    }

    enum Route: Hashable {
        case post(String)
        case ref(BridgeFeedRef)
    }

    var body: some View {
        // §415：派生快照一趟算齐下传（旧 visiblePosts
        // 计算属性＋readyContent 内 sorted 每趟重排
        // 已退役，派生收口 FeedListSnapshot）
        let hiddenIDs = swipeRemoval.hiddenIDs
        let snapshot = snapshotCache.snapshot(
            posts: store.posts.filter { !hiddenIDs.contains($0.id) }, searchText: searchText,
            isSearching: isSearching
        )
        return NavigationStack(path: $path) {
            feedRootStack(snapshot)
        }
        .fullscreenPopBridge()
        .blur(radius: 14 * imageZoomProgress)
        .scaleEffect(1 - 0.07 * imageZoomProgress)
        .overlay {
            if let item = imageZoomItem {
                ImageZoomViewer(
                    image: item.image,
                    sourceRect: item.sourceRect,
                    imageLabel: item.accessibilityLabel,
                    closeLabel: L10n.string("关闭"),
                    zoomHint: L10n.string("双击放大，再次双击还原"),
                    progressBinding: $imageZoomProgress,
                    onDismiss: { imageZoomItem = nil }
                )
            }
        }
        .fullScreenCover(item: $imageViewerSession) { session in
            ImageViewerView(items: session.items, initialIndex: session.initialIndex)
        }
        .onChange(of: appState.router.requestsFeedTopics, initial: true) { _, requested in
            guard requested else { return }
            appState.router.requestsFeedTopics = false
            briefEditorShown = true
        }
        .topAnchoredPanel(isPresented: $briefEditorShown) { size in
            FeedBriefEditorView(
                store: store,
                screenHeight: size.height,
                onClose: { briefEditorShown = false }
            )
        }
        .onDisappear {
            flushPendingReads()
        }
    }

    /// 动态页根栈：自 body 抽出——整段单表达式令类型检查器超时
    /// （315 构建实证），拆段各自求解；内容与修饰顺序逐字不变
    private func feedRootStackBase(_ snapshot: FeedListSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            loadStateContent(snapshot)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaBar(edge: .top, spacing: 0) { feedTopBar() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if swipeRemoval.canUndo {
                SpringSwipeUndoBar { swipeRemoval.undo(animated: !reduceMotion) }
            }
        }
        .refreshable { await refreshContent() }
        .background {
            ThemedPageBackground()
        }
        // §486：页头整簇改页内自持（ContentPage-
        // Header＋大标题＋字段槽，见 feedPageHead），
        // 系统导航栏在本页根隐藏——推入的详情页
        // 各自声明栏可见性（与文件页同式）；§126
        // 的工具栏滑杆钮与 .searchable 工具栏落点
        // 随之退役（滑杆进页头簇、搜索进字段槽）
        .toolbar(.hidden, for: .navigationBar)
    }

    /// 动态页顶栏（safeAreaBar 内）：自 feedRootStack 抽出——
    /// 整链单表达式令类型检查器超时，拆段各自求解。
    private func feedTopBar() -> some View {
        VStack(spacing: 0) {
            feedTopHeader
            HodieRefreshStatus(refresh: store.generationRefresh)
            ContentRefreshNotice(feedback: store.refreshFeedback) {
                Task { await refreshContent() }
            }
        }
    }

    /// 动态页根栈后半：事件与弹窗修饰——与 feedRootStackBase
    /// 拆段（315 chatScaffold 拆分同式），各段独自求解。
    private func feedRootStack(_ snapshot: FeedListSnapshot) -> some View {
        return feedRootStackBase(snapshot)
        .onChange(of: isSearching) { _, searching in
            if !searching {
                searchText = ""
            }
        }
        // §208：聊天里点动态引用块的原帖回跳——请
        // 求在此消费（清零先行防重入），落点判定走
        // resolveFeedOpen（在名单直达详情、名单就
        // 绪而查无给诚实提示、未就绪挂起等名单）
        .onChange(of: appState.router.feedOpenPostRequest) { _, id in
            if let id {
                appState.router.feedOpenPostRequest = nil
                pendingFeedOpenPostID = id
                resolveFeedOpen()
            }
        }
        .onChange(of: store.posts) { _, _ in
            resolveFeedOpen()
        }
        .blurScaleAlert(
            Text("这篇动态已不在了"),
            isPresented: $feedPostGoneNotice
        ) {
            Button("好", role: .cancel) {}
        }
        .blurScaleAlert(
            Text(discussError ?? ""),
            isPresented: Binding(
                get: { discussError != nil },
                set: { if !$0 { discussError = nil } }
            )
        ) {
            Button("好", role: .cancel) { discussError = nil }
        }
        // §233：点赞乐观翻心被后台否掉的轻提醒
        // （心已恢复原状，这里只告知一声；此通道
        // 只装点赞失败，删除失败走下面的 deleteNotice）
        .blurScaleAlert(
            Text("点赞没成功，请稍后再试。"),
            isPresented: Binding(
                get: { store.likeNotice != nil },
                set: { if !$0 { store.clearLikeNotice() } }
            )
        ) {
            Button("好", role: .cancel) {
                store.clearLikeNotice()
            }
        }
        // 2026-12-06 删除失败轻提醒：与点赞通道分开
        // ——删失败只报删除失败，不许再顶「点赞没成功」
        .blurScaleAlert(
            Text("删除没成功，请稍后再试。"),
            isPresented: Binding(
                get: { store.deleteNotice != nil },
                set: { if !$0 { store.clearDeleteNotice() } }
            )
        ) {
            Button("好", role: .cancel) {
                store.clearDeleteNotice()
            }
        }
        .task { await loadIfNeeded() }
        .task(id: scenePhase == .active ? store.briefPollID : nil) {
            guard scenePhase == .active else { return }
            await store.pollBriefIfPending(appState: appState)
        }
        .task(id: appState.accountGeneration) {
            await pluginSetup.probeIfNeeded(config: appState.config)
        }
        .sheet(isPresented: $showPluginSetup, onDismiss: {
            Task {
                await pluginSetup.probeIfNeeded(config: appState.config, force: true)
                await reload()
            }
        }) {
            NavigationStack { QuickDeployView() }
        }
        .onChange(of: appState.accountGeneration) { _, _ in
            briefEditorShown = false
            imageViewerSession = nil
            imageZoomItem = nil
            expandedAboutIDs.removeAll()
            swipeRemoval.undo(animated: false)
        }
        .navigationDestination(for: Route.self) { route in
            routeDestination(route)
        }
    }


    /// 强制重拉（下拉刷新/错误态重试专用）：只拉本
    /// 面——跨面联动已拆（§367.5）：点子/目标/看板/
    /// 监测各面按自己的触发自治，refs 标题解析改读
    /// 各店已载数据、缺数降级类别文案（既有口径）
    private func reload() async {
        await store.load(appState: appState)
    }

    private func refreshContent() async {
        store.pullLatest(appState: appState)
        // SwiftUI releases the list immediately, progress remains in the page header.
        await Task.yield()
    }

    /// 读触发入口（.task）：过新鲜度门，TTL 内零请求
    private func loadIfNeeded() async {
        await store.loadIfNeeded(appState: appState)
    }

    // MARK: - 页头（§486）

    /// 顶部固定身份簇：只固定圆钮、头像与身份胶囊，
    /// 大标题与简报/搜索槽随列表上下滑动
    private var feedTopHeader: some View {
        ContentPageHeader(title: "动态", showHub: $showHub) {
            PageHeaderCircleButton(
                symbol: "slider.horizontal.3",
                label: "关注话题"
            ) {
                briefEditorShown = true
            }
        }
    }

    /// 随列表滑动的大标题与字段槽
    private var feedScrollTitleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            fieldSlot
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.top, OneDayMetrics.spacingM)
                .padding(.bottom, OneDayMetrics.spacingM)
        }
        .id("feed-top")
    }

    /// 字段槽切换判定：过阈值换搜索入口、回阈值内
    /// 还简报头（状态不变不重写，免无谓重绘）
    private func updateFieldSlot(_ offset: CGFloat) {
        let swapped = offset > Self.collapseThreshold
        if swapped != fieldSlotSwapped {
            fieldSlotSwapped = swapped
        }
    }

    /// 标题下字段槽的形态（§486.2【推定待真机帧翻
    /// 案】）：静止态＝简报头首行、滚过阈值＝搜索
    /// 字段顶替、搜索激活中＝真搜索行。依据＝审计
    /// §1.3 槽位推定（静止帧见简报头、滚动帧同位
    /// 见搜索字段）；翻案时只改本判定与 collapse-
    /// Threshold，两形态件本体不动。§498：本切换是
    /// 全 App 唯一保留的滚动形态变化——整行交互件
    /// 互换、非收起（簇与标题不动、编辑简报另有滑
    /// 杆钮常驻入口）
    private enum FieldMode {
        case brief
        case searchEntry
        case searching
    }

    private var fieldMode: FieldMode {
        if isSearching { return .searching }
        return fieldSlotSwapped ? .searchEntry : .brief
    }

    @ViewBuilder
    private var fieldSlot: some View {
        switch fieldMode {
        case .searching:
            // 真搜索行：内嵌搜索件单源 FileSearchField
            // （第 88 条对账）＋取消，与资源库页同式；
            // 过滤仍走既有快照（searchText/isSearching）
            HStack(spacing: OneDayMetrics.spacingS) {
                FileSearchField(
                    query: $searchText,
                    placeholder: "搜索动态",
                    autoFocus: true
                )
                Button("取消") {
                    isSearching = false
                }
                .font(.body)
                .foregroundStyle(DesignTokens.accent)
                .buttonStyle(.odPressable)
            }
        case .searchEntry:
            // 滚动帧的搜索字段形态：浅灰填充、高 44、
            // 大圆角、占位「搜索动态」——点按进真搜索行
            Button {
                isSearching = true
            } label: {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                    Text("搜索动态")
                    Spacer(minLength: 0)
                }
                .font(.body)
                .foregroundStyle(DesignTokens.secondaryText)
                .padding(.horizontal, OneDayMetrics.spacingM)
                .frame(height: 44)
                .background(
                    DesignTokens.fieldFill,
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.odPressable)
            .accessibilityLabel("搜索动态")
        case .brief:
            // 简报头（321：分节／筛选头形态，不再是卡片）：
            // 当前关注主题一行素字＋右侧「编辑」文——不挂
            // 白面、描边与 chevron，不长得像列表项；编辑
            // 入口另有顶栏滑杆钮常驻，此处只留一个小文
            // 字钮不断可达性
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: "text.quote")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .accessibilityHidden(true)
                Text(briefPillText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    briefEditorShown = true
                } label: {
                    Text("编辑")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.accent)
                }
                .buttonStyle(.odPressable)
                .accessibilityLabel("关注话题")
            }
        }
    }

    /// 列表保留能辨认的原文首行，点进编辑器可查看当前生效的整理稿。
    private var briefPillText: String {
        let raw = store.briefDoc
            .map(\.rawText) ?? ""
        // S1：取首行前先剥 Markdown 标记——不再把偏好
        // 文件的标题行（# …）原样端上简报头
        let text = FeedBriefBoard.displayText(raw)
        let firstLine = text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        let trimmed = firstLine.trimmingCharacters(
            in: .whitespaces
        )
        return trimmed.isEmpty
            ? L10n.string("写下你想关注的话题") : trimmed
    }

    // MARK: - 就绪内容

    @ViewBuilder
    /// 加载态分发：自 body 抽出——整段单表达式令类型检查器超时
    /// （315 构建实证），拆段各自求解；分支与语义逐字不变
    private func loadStateContent(_ snapshot: FeedListSnapshot) -> some View {
        switch store.loadState {
        case .loading:
            ListSkeletonPlaceholder(rows: 5, showsAvatar: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, OneDayMetrics.pageGutter)
        case .notConnected(let message):
            if appState.config != nil, pluginSetup.needsAttention {
                OneDayPluginSetupEmptyState(
                    featureName: "动态",
                    onOpenSetup: { showPluginSetup = true },
                    onRetry: {
                        Task {
                            await pluginSetup.probeIfNeeded(
                                config: appState.config, force: true
                            )
                            await reload()
                        }
                    }
                )
            } else {
                ODLoadUnavailableState(.disconnected, message: message) {
                    Task { await reload() }
                }
            }
        case .failed(let message):
            ODLoadUnavailableState(
                .failed(title: "动态没读出来，可能是网络或服务暂时没响应"),
                message: message
            ) {
                Task { await reload() }
            }
        case .ready:
            readyContent(snapshot)
        }
    }

    /// 路由目的地：自 body 的 navigationDestination 抽出——整段单表达式
    /// 令类型检查器超时（315 构建实证），拆段各自求解；分支与语义逐字不变
    @ViewBuilder
    private func routeDestination(_ route: Route) -> some View {
        switch route {
        case .post(let id):
            FeedPostDetailView(
                store: store, postID: id,
                refInfo: { ref in
                    // §459：事件帖来源行存亡判据
                    // 与列表同源（就绪＋解析不到
                    // 才算已删除）
                    guard let type = ref.refType
                    else { return (nil, false) }
                    let title = refResolvedTitle(ref)
                    return (
                        title,
                        refSourceReady(type)
                            && title == nil
                    )
                },
                onOpenImageGallery: {
                    imageViewerSession = $0
                }
            ) { ref in
                appendFeedRoute(.ref(ref))
            }
        case .ref(let ref):
            refDestination(ref)
        }
    }

    @ViewBuilder
    private func readyContent(
        _ snapshot: FeedListSnapshot
    ) -> some View {
        ScrollViewReader { proxy in
            readyContentBody(snapshot)
                .onChange(of: appState.tabRetapTick) { _, _ in
                    guard appState.tabRetapTarget == .feed else { return }
                    Haptics.selection()
                    if !path.isEmpty {
                        path = NavigationPath()
                    } else {
                        withAnimation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion)) {
                            proxy.scrollTo("feed-top", anchor: .top)
                        }
                    }
                }
        }
    }

    @ViewBuilder
    private func readyContentBody(
        _ snapshot: FeedListSnapshot
    ) -> some View {
        if store.posts.isEmpty, !store.seedPosts.isEmpty {
            let hiddenIDs = swipeRemoval.hiddenIDs
            let seeds = store.seedPosts.filter { !hiddenIDs.contains($0.id) }
            List {
                Section {
                    feedScrollTitleBlock
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    if !seeds.isEmpty {
                        feedGroupHeader(title: FeedPostKind.seed.label, count: seeds.count)
                            .listRowBackground(DesignTokens.rowBackground)
                            .listRowSeparator(.hidden)
                    }
                    ForEach(seeds) { post in
                        postRow(post)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(DesignTokens.pageBackground)
            .listSectionSpacing(OneDayMetrics.spacingL)
            .contentMargins(.top, topMargin, for: .scrollContent)
            .contentMargins(.bottom, OneDayMetrics.spacingL, for: .scrollContent)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, newValue in
                updateFieldSlot(newValue)
            }
        } else if store.posts.isEmpty {
            ScrollView {
                VStack(spacing: 0) {
                    feedScrollTitleBlock
                    VStack(spacing: OneDayMetrics.spacingL) {
                        ODEmptyState(
                            "还没有动态", systemImage: "newspaper",
                            description: "保存关注话题后，有新内容会出现在这里。"
                        )
                        Button { briefEditorShown = true } label: {
                            Label("编辑我的关注主题", systemImage: "pencil")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.odPrimary)
                        .padding(.horizontal, OneDayMetrics.pageGutter)
                    }
                    .padding(.top, OneDayMetrics.spacingL)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                Section {
                    feedScrollTitleBlock
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                if isSearching, snapshot.visiblePosts.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "没有找到相关动态",
                            systemImage: "magnifyingglass"
                        )
                        .listRowBackground(Color.clear)
                    }
                }

                ForEach(snapshot.visiblePosts) { post in
                    postRow(post)
                }
                if let notice = store.staleNoticeText {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(DesignTokens.pageBackground)
            .listSectionSpacing(OneDayMetrics.spacingL)
            .contentMargins(.top, topMargin, for: .scrollContent)
            .contentMargins(.bottom, OneDayMetrics.spacingL, for: .scrollContent)
            .scrollEdgeEffectStyle(.soft, for: .top)
            // §498：滚动偏移只驱动字段槽切换（归一
            // 化偏移＝offset＋顶 inset，静止恒 0）
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, newValue in
                updateFieldSlot(newValue)
            }
            // §170（用户 2026-11-11 23:28 亲定「底部导航
            // 栏上边、下边都加上同款朦胧收边，与输入框下
            // 边那套同档」）：本页根 List 底缘挂 .hard——
            // 系统在原生 TabView 坞高内发放与输入框下方收边
            // 同档的均匀收边（坞浮于带内、带的上沿即坞
            // 的上边、下沿即坞的下边；原生坞无独立的上/
            // 下缘 API，映射口径见 DESIGN §170.2）
            // §185 按裁决改 .soft：该边缘内容可流到坞下、.hard 官方定义近乎不透明本身制造色带（solidband 裁决第四节）；§170 的 .hard 口径就此点被 §185 覆盖。
            .scrollEdgeEffectStyle(.soft, for: .bottom)
        }
    }

    /// 组标题（321，照点子 IdeasView.groupHeader 同文）：
    /// 类别名 subheadline semibold＋计数胶囊
    private func feedGroupHeader(title: String, count: Int) -> some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Text(L10n.string(title))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
                .accessibilityAddTraits(.isHeader)
            Text("\(count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
                .monospacedDigit()
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .overlay {
                    Capsule()
                        .strokeBorder(DesignTokens.separator, lineWidth: 1)
                }
                .accessibilityLabel("\(count) 条")
            Spacer(minLength: 0)
        }
        .textCase(nil)
        .padding(.top, OneDayMetrics.spacingM)
        .padding(.bottom, OneDayMetrics.spacingS)
    }

    private func postRow(_ post: BridgeFeedPost) -> some View {
        let aboutIsExpanded = expandedAboutIDs.contains(post.id)
        return HStack(alignment: .top, spacing: OneDayMetrics.spacingSM) {
            Text(post.displayEmoji)
                .font(.title2)
                .frame(width: 38)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
                ArticleBody(
                    post: post, compact: true,
                    onOpen: { session in
                        markRead(post)
                        imageViewerSession = session
                    },
                    onOpenSingleImage: { item in
                        markRead(post)
                        openSingleImage(item)
                    },
                    onOpenArticle: { openPost(post) }
                )
                if !post.refs.isEmpty { refsRow(post) }
                VStack(alignment: .leading, spacing: 0) {
                    actionRow(post, aboutIsExpanded: aboutIsExpanded)
                    if !FeedSeedPosts.isSeed(post.id) {
                        aboutDisclosure(post, isExpanded: aboutIsExpanded)
                    }
                }
            }
        }
        .padding(.vertical, OneDayMetrics.spacingS)
        .listRowInsets(EdgeInsets(
            top: OneDayMetrics.spacingS,
            leading: OneDayMetrics.pageGutter,
            bottom: OneDayMetrics.spacingS,
            trailing: OneDayMetrics.pageGutter
        ))
        .listRowSeparatorTint(DesignTokens.separator)
        .springSwipeActions(trailing: [feedDeleteSwipeAction(for: post)])
        .onAppear {
            markRead(post)
        }
        // 行底显式铺页面底色：与点子页同口径——列表底
        // 不再靠透传，避免容器默认底色（浅档白）从行
        // 下漏出来（2026-12-06 先生截图实证：帖区
        // 呈 #FFFFFF，与页底象牙纸 #FAF8F3 两色）。
        // 位置铁律：必须挂在链尾、最外层——.springSwipeActions
        // 会把行内容包进侧滑容器，写在它之前的行底修饰
        // List 读不到（2026-12-06 三遍复发的病根：本体
        // 早有 pageBG，仍呈白，只因被包在容器里）。
        .listRowBackground(DesignTokens.rowBackground)
    }

    private func feedDeleteSwipeAction(for post: BridgeFeedPost) -> SpringSwipeAction {
        let generation = appState.accountGeneration
        return .destructive(doneTitle: "已删除") {
            guard appState.accountGeneration == generation else { return }
            swipeRemoval.stage(id: post.id) {
                guard appState.accountGeneration == generation else { return }
                if FeedSeedPosts.isSeed(post.id) {
                    store.deleteSeed(post)
                } else if let current = store.post(id: post.id) {
                    await store.deletePost(appState: appState, post: current)
                }
            }
        }
    }

    /// 动作行（0.47.0；§453 收简约对 Muse 卡底
    /// 定版）：♡＋讨论＋短相对时间＋ⓘ 四件——类别
    /// 与方向撤出卡底归详情头，精确时刻搬进 ⓘ 的
    /// 「关于」展开节。行内含真按钮，0.43.0 的「动
    /// 作行合并元素」自此退役——合并吞按钮可达性
    @ViewBuilder
    private func actionRow(_ post: BridgeFeedPost, aboutIsExpanded: Bool) -> some View {
        if FeedSeedPosts.isSeed(post.id) {
            // FA-2 种子动作行：讨论（同真帖，带原文开
            // 旁聊）＋删除（本地标记、删了不复活）＋
            // 「上手指南」kicker 明示；无点赞/来源/时间
            // （不在桥上，没有这些账）
            HStack(spacing: OneDayMetrics.spacingM) {
                Button {
                    discuss(post)
                } label: {
                    HStack(spacing: OneDayMetrics.spacingXS) {
                        Image(systemName: "text.bubble")
                        Text("讨论")
                    }
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                }
                .buttonStyle(.plain)
                Button {
                    store.deleteSeed(post)
                } label: {
                    HStack(spacing: OneDayMetrics.spacingXS) {
                        Image(systemName: "trash")
                        Text("删除")
                    }
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                }
                .buttonStyle(.plain)
                Spacer()
            }
        } else {
            seedlessActionRow(post, aboutIsExpanded: aboutIsExpanded)
        }
    }

    private func seedlessActionRow(_ post: BridgeFeedPost, aboutIsExpanded: Bool) -> some View {
        HStack(spacing: OneDayMetrics.spacingM) {
            // 爱心（FA-1；§233 改乐观时序）：填充态读
            // likedAt、点按当拍先翻本地呈现，后台走
            // FeedStore.toggleLiked 幂等写＋回执对账，
            // 失败恢复原状＋轻提醒；行面只加一钮，
            // 不新增 why/edition 字样（守 §126 行面栈
            // 与 rev2 §1.9 冻结契约）
            FeedLikeButton(isLiked: post.isLiked) { onOptimisticChange in
                await store.toggleLiked(
                    appState: appState, post: post, onOptimisticChange: onOptimisticChange
                )
            }
            Button {
                discuss(post)
            } label: {
                HStack(spacing: OneDayMetrics.spacingXS) {
                    Image(systemName: "text.bubble")
                    Text("讨论")
                        .lineLimit(1)
                }
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .fixedSize(horizontal: true, vertical: false)
                // 第 83 条同式：命中域高外扩到 44、负内边
                // 距抵消布局——行高仍由字形主导
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -14)
            Spacer(minLength: OneDayMetrics.spacingS)
            Text(FeedBoard.relativeShortText(for: post.createdAt, now: Date()))
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .monospacedDigit()
            Button {
                var transaction = Transaction()
                transaction.scrollContentOffsetAdjustmentBehavior = .disabled
                withTransaction(transaction) {
                    if aboutIsExpanded {
                        expandedAboutIDs.remove(post.id)
                    } else {
                        expandedAboutIDs.insert(post.id)
                    }
                }
            } label: {
                Image(systemName: aboutIsExpanded ? "info.circle.fill" : "info.circle")
                    .font(.footnote)
                    .foregroundStyle(
                        aboutIsExpanded ? DesignTokens.primaryText : DesignTokens.secondaryText
                    )
                    // 第 83 条（命中域收口）：字形不变、命
                    // 中域外扩 44；负内边距按字形名义 15 抵
                    // 消（(44−15)/2），帖头行高由同排脚注文
                    // 本主导、布局不动
                    .frame(
                        width: OneDayMetrics.minTapTarget,
                        height: OneDayMetrics.minTapTarget
                    )
                    .contentShape(Rectangle())
                    .padding(-(OneDayMetrics.minTapTarget - 15) / 2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string(aboutIsExpanded ? "收起关于" : "关于"))
            .accessibilityIdentifier("feed.about.toggle." + post.id)
        }
    }

    private func aboutDisclosure(_ post: BridgeFeedPost, isExpanded: Bool) -> some View {
        FeedAboutDisclosure(isExpanded: isExpanded) {
            aboutSection(post)
                .padding(.top, OneDayMetrics.spacingSM)
        }
    }

    private func aboutSection(_ post: BridgeFeedPost) -> some View {
        let about = FeedBoard.aboutSection(for: post)
        return VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Divider()
            if about.showsHeading {
                Text("为何我创建这篇帖子")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.secondaryText)
                if let reason = about.reason {
                    Text(reason)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            Text(about.preciseTime)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.secondaryText)
                .accessibilityIdentifier("feed.about.details." + post.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 318：动态栈唯一入队口（除整段重置外），见 lastFeedAppend。
    private func appendFeedRoute(_ route: Route) {
        let now = Date()
        if let last = lastFeedAppend, last.route == route,
           now.timeIntervalSince(last.at) < 0.6 { return }
        lastFeedAppend = (route, now)
        path.append(route)
    }

    private func openPost(_ post: BridgeFeedPost) {
        markRead(post)
        appendFeedRoute(.post(post.id))
    }

    /// §208 回跳落点判定：挂起帖在已载名单里→直达
    /// 详情并销挂起；名单已就绪（.ready）而查无→帖
    /// 真不在了，诚实提示并销挂起；名单未就绪→继
    /// 续挂起，等 posts 变更时由 onChange 再判
    private func resolveFeedOpen() {
        guard let id = pendingFeedOpenPostID else { return }
        if store.post(id: id) != nil {
            pendingFeedOpenPostID = nil
            appendFeedRoute(.post(id))
        } else if case .ready = store.loadState {
            pendingFeedOpenPostID = nil
            feedPostGoneNotice = true
        }
    }

    /// 已读回写：未读才发（§233 本地先行——markRead
    /// 先落本地已读再向桥确认，失败静默留下轮名单纠正）
    private func markRead(_ post: BridgeFeedPost) {
        // 2026-12-04：双重守卫——快照里的帖可能带旧
        // readAt（快照命中不重算），以 store 现行值为
        // 准再判一次，避免同一帖反复排队、每 350ms 触
        // 发一次整份 posts 替换把列表重绘打断
        guard !post.isRead,
              store.post(id: post.id)?.isRead != true else { return }
        pendingReadPosts[post.id] = post
        readDebounceTask?.cancel()
        readDebounceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            flushPendingReads()
        }
    }

    private func flushPendingReads() {
        readDebounceTask?.cancel()
        readDebounceTask = nil
        guard !pendingReadPosts.isEmpty else { return }
        let batch = Array(pendingReadPosts.values)
        pendingReadPosts.removeAll()
        Task { @MainActor in
            for item in batch where !item.isRead {
                await store.markRead(appState: appState, post: item)
            }
        }
    }

    /// 讨论（0.47.0；§208 引用化）：以本帖为引用开
    /// 一条对话——帖以引用卡挂发送舱（FeedPostQuote
    /// 值快照），输入框恒空、亲笔才是草稿；引用直
    /// 写目标线程的待发状态（AppState.pendingFeed-
    /// QuotesByThread，§210 改挂、ChatView 派生呈
    /// 现），永不进草稿账。
    /// §208 前旧形（预填经 setDraft 直写草稿账）已
    /// 退役：预填文与亲笔在草稿账里同形、被防丢稿
    /// 保活永久保护，没发就赖着不走（用户
    /// 2026-11-13 点名）；存量旧预填由包 3 清扫。
    /// 去重：同帖已有讨论线程复用（FA-1 关联反
    /// 查，threadID(forFeedDiscussPostID:)），不
    /// 再堆空会话；复用不覆盖其草稿（本路根本不
    /// 写草稿账），关联在但线程已删则补建并改写
    /// 关联（与点子流 openIdeaChat 同形）
    /// 讨论只走真派活一条路：非原生帖/插件未装如
    /// 实报错，不再换路本地引用线程冒充讨论已开
    /// （discussLocally 本地回落已删——换路即假动
    /// 作，派活双跑批）。
    private func discuss(_ post: BridgeFeedPost) {
        guard !discussingPostIDs.contains(post.id) else { return }
        discussingPostIDs.insert(post.id)
        markRead(post)
        // 真派活（假动作扫查 1.1 根治）：插件只回
        // canonical 意图，客户端真建 canonical 会话
        // 并 prompt.submit，受理后开该线程看回复；
        // 虚构会话 id 永不落盘。非原生/未开通如实
        // 报错，不换路。
        Task {
            defer { discussingPostIDs.remove(post.id) }
            do {
                guard let receipt = try await store.discussNative(
                    appState: appState, post: post
                ) else {
                    discussError = L10n.string(
                        "这条动态不是服务器原生动态，没法派活讨论。"
                    )
                    return
                }
                let existing = appState.sessionLedger
                    .threadID(forFeedDiscussPostID: post.id)
                    .flatMap { fetchThread($0) }
                let outcome = try await NativeDispatchService.dispatch(
                    appState: appState, modelContext: modelContext,
                    receipt: receipt,
                    title: post.title.isEmpty
                        ? L10n.string("讨论动态") : post.title,
                    existingThread: existing
                )
                appState.sessionLedger.linkFeedDiscussThread(
                    outcome.thread.id, postID: post.id
                )
                appState.router.drawerThreadSelection = outcome.thread.id
                appState.router.mainTabSwitchRequest = .chat
            } catch OneDayBridgeError.bridgeMissing {
                discussError = L10n.string(
                    "这台服务器还没开通动态派活，讨论没有发出去。"
                )
            } catch {
                discussError = (error as? LocalizedError)?
                    .errorDescription ?? error.localizedDescription
            }
        }
    }

    /// 按 id 取本地线程（点子流 fetchThread 同形）
    private func fetchThread(_ id: UUID) -> ChatThread? {
        var descriptor = FetchDescriptor<ChatThread>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    /// refs 内链：行内自然折行的芯片流——旧横滑小链把
    /// 第二屏引用藏进不可见区（可发现性差）；现按可用
    /// 宽度折行、一次看全。芯片走 primary 淡底、点达对
    /// 象详情（标题解析不到回类别文案，不编名）；事件
    /// 帖源头已删除的芯片置灰、不给假链接（§459 口径
    /// 不变）
    private func refsRow(_ post: BridgeFeedPost) -> some View {
        FeedChipFlowLayout(spacing: OneDayMetrics.spacingS) {
            ForEach(
                Array(post.refs.enumerated()), id: \.offset
            ) { _, ref in
                if let type = ref.refType {
                    if post.kind == .event,
                       refSourceReady(type),
                       refResolvedTitle(ref) == nil {
                        refChip(
                            type: type,
                            title: L10n.format("%@ · 已删除", L10n.string(type.label)),
                            enabled: false
                        )
                    } else {
                        Button {
                            appendFeedRoute(.ref(ref))
                        } label: {
                            refChip(
                                type: type,
                                title: refLabel(ref),
                                enabled: true
                            )
                        }
                        .buttonStyle(.odPressable)
                        .accessibilityLabel(L10n.format("%@：%@", L10n.string(type.label), refLabel(ref)))
                    }
                }
            }
        }
    }

    /// 引用芯片（行面与详情共用视觉）：小字形＋单行题，
    /// 无底色＋发丝线描边（2026-12-06 去色令：淡底
    /// primaryPale／fieldFill 退役）；启用态与禁用态
    /// 只靠字色区分（蓝／灰）；命中域随字形外扩
    /// （mín 44 高由外层补，见 chip 内边距）
    private func refChip(
        type: FeedRefType, title: String, enabled: Bool
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingXS) {
            Image(systemName: type.symbolName)
                .font(.caption2)
            Text(title)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(
            enabled ? DesignTokens.accent : DesignTokens.secondaryText
        )
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, 6)
        .overlay {
            Capsule()
                .strokeBorder(DesignTokens.separator, lineWidth: 1)
        }
    }

    /// ref 源名单就绪判据（§459）：对应 store 已成
    /// 功加载过才许下「已删除」结论；未就绪（本会话
    /// 还没去过那个面）时存亡未知，事件帖来源行回
    /// 既有中性呈现（蓝链＋类别文案，点达后详情自
    /// 带懒拉见真章），不许把没加载冒充已删除
    private func refSourceReady(_ type: FeedRefType) -> Bool {
        switch type {
        case .idea:
            return ideasStore.loadState == .ready
        case .goal, .briefing:
            return goalsStore.loadState == .ready
        case .task:
            return kanban.snapshot != nil
        case .monitor:
            return monitorsStore.loadState == .ready
        }
    }

    /// ref 标题真解析：实体在对应名单里才有标题；
    /// 解析不到回 nil（与 refLabel 的类别文案兜底分
    /// 工——那是呈现兜底、这是存亡判据，不许混用）
    private func refResolvedTitle(
        _ ref: BridgeFeedRef
    ) -> String? {
        switch ref.refType {
        case .idea:
            return ideasStore.ideas
                .first { $0.id == ref.id }?.title
        case .goal:
            return goalsStore.goals
                .first { $0.id == ref.id }?.title
        case .task:
            return kanban.snapshot?.tasks
                .first { $0.id == ref.id }?.title
        case .monitor:
            return monitorsStore.monitors
                .first { $0.id == ref.id }?.name
        case .briefing:
            guard let gid = ref.goalId,
                  let goal = goalsStore.goals
                    .first(where: { $0.id == gid })
            else { return nil }
            return L10n.format("《%@》的简报", goal.title)
        case nil:
            return nil
        }
    }

    private func refLabel(_ ref: BridgeFeedRef) -> String {
        switch ref.refType {
        case .idea:
            return ideasStore.ideas.first { $0.id == ref.id }?.title
                ?? L10n.string("点子")
        case .goal:
            return goalsStore.goals.first { $0.id == ref.id }?.title
                ?? L10n.string("目标")
        case .task:
            return kanban.snapshot?.tasks.first { $0.id == ref.id }?.title
                ?? L10n.string("任务")
        case .monitor:
            return monitorsStore.monitors
                .first { $0.id == ref.id }?.name ?? L10n.string("监测")
        case .briefing:
            if let gid = ref.goalId,
               let goal = goalsStore.goals.first(where: { $0.id == gid }) {
                return L10n.format("《%@》的简报", goal.title)
            }
            return L10n.string("目标简报")
        case nil:
            return L10n.string("引用")
        }
    }

    // MARK: - refs 点达

    @ViewBuilder
    private func refDestination(_ ref: BridgeFeedRef) -> some View {
        switch ref.refType {
        case .idea:
            IdeaDetailView(
                store: ideasStore, ideaID: ref.id
            )
        case .goal:
            GoalDetailView(store: goalsStore, goalID: ref.id)
        case .briefing:
            if let gid = ref.goalId {
                GoalDetailView(store: goalsStore, goalID: gid)
            } else {
                ContentUnavailableView(
                    "简报所属目标已不在",
                    systemImage: "envelope.badge"
                )
            }
        case .task:
            KanbanTaskDetailView(store: kanban, taskID: ref.id)
        case .monitor:
            MonitorDetailView(store: monitorsStore, monitorID: ref.id)
        case nil:
            ContentUnavailableView(
                "引用已失效", systemImage: "link.badge.plus"
            )
        }
    }
}

/// 帖子详情：正文 Markdown 全文＋why＋链接清单＋引用
/// 列表；打开即已读（服务端真源，FeedStore.markRead
/// 以桥回执对账）
struct FeedPostDetailView: View {
    @Environment(AppState.self) private var appState
    let store: FeedStore
    let postID: String
    /// ref 呈现信息（§459）：标题真解析＋已删除判据
    /// 由列表面注入（与卡面来源行同源）；缺省＝无标
    /// 题、不断言已删除（独立呈现时不断言存亡）
    var refInfo: (BridgeFeedRef) -> (
        title: String?, isDeleted: Bool
    ) = { _ in (nil, false) }
    let onOpenImageGallery: (ImageViewerSession) -> Void
    let onOpenRef: (BridgeFeedRef) -> Void

    var body: some View {
        Group {
            if let post = store.post(id: postID) {
                ScrollView {
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
                        HStack(spacing: OneDayMetrics.spacingS) {
                            Image(systemName: post.kind.symbolName)
                                .font(.subheadline)
                                .foregroundStyle(DesignTokens.secondaryText)
                            Text(L10n.string(post.kind.label))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(DesignTokens.secondaryText)
                            // §453：方向自卡底撤出后归
                            // 此（类别原已在详情头）
                            if let direction = post.direction,
                               !direction.isEmpty {
                                Text(direction)
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .lineLimit(1)
                            }
                            Spacer()
                            // FA-2：种子帖无产出时刻，
                            // 详情头不显相对时间
                            if !FeedSeedPosts.isSeed(post.id) {
                                Text(FeedBoard.relativeText(
                                    for: post.createdAt, now: Date()
                                ))
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                        // §459：有用度只作弱提示——详情
                        // 头下一行小字，不进卡面主视觉、
                        // 不参与任何本地排序
                        if let usefulness = post.usefulness {
                            Text(L10n.format("有用度 %lld", Int(usefulness.rounded())))
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Text(post.title)
                            // 0.41.0（C14/P5）：字面量收编
                            // 内容标题定点 FontRoles
                            // .contentTitle（值不变）
                            .font(.contentTitle)
                            .foregroundStyle(DesignTokens.primaryText)
                        // why 一行（FA-1，契约 rev2
                        // §1.9 冻结）：正文上方一行
                        // 「为什么选这篇 · {why}」——
                        // 此前形态是正文下方的卡片块
                        // （标题＋正文＋底色），与冻结
                        // 契约的一行口径不符，本包归位
                        if let why = post.why, !why.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 0) {
                                // 标题走既有目录键；后段
                                // 是分隔符＋桥下发原文，
                                // 以变量入 Text 走原文呈
                                // 现，不造新本地化键
                                Text("为什么选这篇")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(DesignTokens.secondaryText)
                                Text(" · " + why)
                                    .font(.footnote)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ArticleBody(post: post, compact: false, onOpen: onOpenImageGallery)
                        if let card = post.sourceCard {
                            FeedSourceCardView(card: card)
                        }
                        if !post.links.isEmpty {
                            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                                Text("链接")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(DesignTokens.secondaryText)
                                ForEach(
                                    Array(post.links.enumerated()),
                                    id: \.offset
                                ) { _, link in
                                    FeedLinkPreviewCard(link: link)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !post.refs.isEmpty {
                            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                                Text("引用")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(DesignTokens.secondaryText)
                                ForEach(
                                    Array(post.refs.enumerated()),
                                    id: \.offset
                                ) { _, ref in
                                    if let type = ref.refType {
                                        let info = refInfo(ref)
                                        if post.kind == .event,
                                           info.isDeleted {
                                            // §459：源头已删除
                                            // ——置灰、不给假链接
                                            HStack(spacing: OneDayMetrics.rowInnerGap) {
                                                Image(
                                                    systemName: type.symbolName
                                                )
                                                .font(.caption)
                                                Text(L10n.format("%@ · 已删除", L10n.string(type.label)))
                                                Spacer()
                                            }
                                            .font(.subheadline)
                                            .foregroundStyle(DesignTokens.secondaryText)
                                        } else {
                                            Button {
                                                onOpenRef(ref)
                                            } label: {
                                                HStack(spacing: OneDayMetrics.rowInnerGap) {
                                                    Image(
                                                        systemName: type.symbolName
                                                    )
                                                    .font(.caption)
                                                    Text(
                                                        post.kind == .event
                                                            ? (info.title ?? L10n.string(type.label))
                                                            : L10n.string(type.label)
                                                    )
                                                    Spacer()
                                                    Image(
                                                        systemName: "chevron.right"
                                                    )
                                                    .font(.caption2.weight(.semibold))
                                                }
                                                .font(.subheadline)
                                                .foregroundStyle(DesignTokens.accent)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(OneDayMetrics.spacingM)
                }
                .background(DesignTokens.pageBackground)
                .task {
                    await store.markRead(appState: appState, post: post)
                }
            } else {
                ContentUnavailableView(
                    "帖子已不在",
                    systemImage: "doc.text",
                    description: Text("可能已过期或被删除。")
                )
            }
        }
        // 0.41.0（收口批 P5，随 C9 先例）：栏题「动态」
        // 与帖子自身大标题并存属标题冗余（宪法 §5）——
        // 撤栏题、内容领头；回退靠系统返回钮自明
    }
}

/// 信息流与内容详情共用的正文排版：摘要用于行内按钮，全文支持 Markdown 和看图。
struct ArticleBody: View {
    let text: String
    var attachments: [BridgeFeedImage] = []
    var compact = false
    var summaryLines: Int?
    /// 行内摘要字阶（缺省 Footnote；点子/目标行可传
    /// Subheadline 放大阅读密度，正文全文不读本值）
    var summaryFont: Font = .footnote
    var onOpen: ((ImageViewerSession) -> Void)?
    /// 单张照片快看回调（nil＝未接，单张也走图库）
    var onOpenSingleImage: ((ChatImageViewerItem) -> Void)?

    init(_ text: String, summaryLines: Int? = nil,
         summaryFont: Font = .footnote,
         onOpen: ((ImageViewerSession) -> Void)? = nil) {
        self.text = text
        self.summaryLines = summaryLines
        self.summaryFont = summaryFont
        self.onOpen = onOpen
        compact = summaryLines != nil
    }

    private var post: BridgeFeedPost?
    private var onOpenArticle: (() -> Void)?

    init(post: BridgeFeedPost, compact: Bool,
         onOpen: @escaping (ImageViewerSession) -> Void,
         onOpenSingleImage: ((ChatImageViewerItem) -> Void)? = nil,
         onOpenArticle: (() -> Void)? = nil) {
        text = post.body
        self.post = post
        self.compact = compact
        self.onOpen = onOpen
        self.onOpenSingleImage = onOpenSingleImage
        self.onOpenArticle = onOpenArticle
        attachments = post.images
    }

    var body: some View {
        let media = MarkdownText.articleContent(text)
        let photos = photoItems(inline: media.images)
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            if compact, let post, let onOpenArticle {
                let summary = FeedCardCopy.summary(post.summary, body: media.text)
                Button(action: onOpenArticle) {
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                        Text(post.title)
                            .font(.contentListTitle)
                        if !summary.isEmpty {
                            Text(summary)
                                .font(.body)
                                .lineSpacing(2)
                        }
                    }
                    .foregroundStyle(DesignTokens.primaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
                .accessibilityLabel(Text(post.title))
                .accessibilityValue(Text(summary))
                .accessibilityHint(Text("查看详情"))
                .accessibilityIdentifier("feed.post." + post.id)
            } else if !media.text.isEmpty {
                if let summaryLines {
                    Text(media.text)
                        .font(summaryFont)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(summaryLines)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                } else {
                    MarkdownText(text, showsInlineImages: false)
                }
            }
            if !photos.isEmpty {
                let visiblePhotos = compact ? Array(photos.prefix(1)) : photos
                LazyVGrid(columns: [GridItem(.flexible())], spacing: 6) {
                    ForEach(Array(visiblePhotos.enumerated()), id: \.element.id) { index, photo in
                        let open = {
                            let items = photos.map { photo -> ChatImageViewerItem in
                                if case .remoteURL(let url) = photo.source {
                                    return ChatImageViewerItem(source: .publicURL(url, previewLongEdge: compact ? 1200 : 1600))
                                }
                                return photo.viewerItem
                            }
                            if photos.count == 1,
                               let single = items.first,
                               let openSingle = onOpenSingleImage {
                                openSingle(single)
                            } else {
                                onOpen?(ImageViewerSession(items: items, initialIndex: index))
                            }
                        }
                        ZStack {
                            if case .remoteURL(let url) = photo.source {
                                FeedPostImagePreview(url: url, longEdgeCap: compact ? 1200 : 1600,
                                                     cornerRadius: OneDayMetrics.radiusPreview, onOpen: open,
                                                     alt: photo.alt, imageCount: compact ? photos.count : 1)
                            } else {
                                MarkdownInlineImageView(image: photo, onOpen: open)
                            }
                        }
                    }
                }
                .allowsHitTesting(onOpen != nil)
                .accessibilityHidden(onOpen == nil)
            }
        }
    }

    func photoItems(inline: [MarkdownInlineImage]) -> [MarkdownInlineImage] {
        var seen = Set<String>()
        var result = inline.compactMap { item -> MarkdownInlineImage? in
            if post == nil { return seen.insert(item.viewerItem.id).inserted ? item : nil }
            guard case .remoteURL(let raw) = item.source,
                  let url = BridgeFeedImage.publicURL(raw.absoluteString) else { return nil }
            let image = MarkdownInlineImage(id: item.id, alt: item.alt, source: .remoteURL(url))
            return seen.insert(image.viewerItem.id).inserted ? image : nil
        }
        for item in attachments {
            guard let url = BridgeFeedImage.publicURL(item.url) else { continue }
            let image = MarkdownInlineImage(id: url.absoluteString, alt: "", source: .remoteURL(url))
            if seen.insert(image.viewerItem.id).inserted { result.append(image) }
        }
        return result
    }
}

struct FeedPostImagePreview: View {
    let url: URL
    let longEdgeCap: Int
    let cornerRadius: CGFloat
    let onOpen: () -> Void
    var alt = ""
    var imageCount = 1

    // A decoded bitmap can be evicted before its cell reappears. Keep its
    // proportions while another size or the disk copy is decoded.
    private static let knownAspects: NSCache<NSURL, NSNumber> = {
        let cache = NSCache<NSURL, NSNumber>()
        cache.countLimit = 1024
        return cache
    }()

    var body: some View {
        let request = RemoteImageRequestFactory.publicRequest(url: url, longEdgeCap: longEdgeCap)
        Button(action: onOpen) {
            FeedCachedImage(request: request) { image, failed in
                let imageAspect = image.flatMap {
                    FeedImageAspect.clamped(width: $0.size.width, height: $0.size.height)
                }
                let aspect = imageAspect ?? Self.knownAspects.object(forKey: url as NSURL)
                    .map { CGFloat($0.doubleValue) } ?? FeedImageAspect.placeholder
                Rectangle().fill(DesignTokens.pageBackground)
                    .aspectRatio(aspect, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else if failed {
                            Label(alt.isEmpty ? L10n.string("图片加载失败，点按重试") : alt, systemImage: "photo")
                                .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                                .lineLimit(2).padding()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .onChange(of: imageAspect, initial: true) { _, value in
                        if let value {
                            Self.knownAspects.setObject(NSNumber(value: Double(value)), forKey: url as NSURL)
                        }
                    }
            }
        }
        .buttonStyle(.odPressable)
        .overlay(alignment: .bottomTrailing) {
            if imageCount > 1 {
                Label(String(imageCount), systemImage: "photo.stack")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.highlightWhite)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(DesignTokens.scrimBlack.opacity(0.62), in: Capsule())
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            ZoomSourceAnchor(
                sourceID: ChatImageViewerItem(
                    source: .publicURL(url, previewLongEdge: longEdgeCap)
                ).id
            )
            .allowsHitTesting(false)
        }
        .accessibilityLabel(alt.isEmpty ? A11yText.imageLabel(fileName: url.lastPathComponent) : alt)
        .accessibilityValue(imageCount > 1 ? L10n.format("共 %lld 张图片", imageCount) : "")
        .accessibilityHint(L10n.string("查看大图"))
        }
}

private struct FeedCachedImage<Content: View>: View {
    let request: ImageRequest
    @ViewBuilder var content: (UIImage?, Bool) -> Content

    var body: some View {
        let pipeline = OneDayImagePipelines.remote
        LazyImage(request: request) { state in
            // LazyImage starts on appearance. Read decoded memory before that callback
            // so the first layout can use both the image and its dimensions.
            let cached = state.imageContainer == nil
                ? pipeline.cache.cachedImage(for: request, caches: .memory)
                : nil
            content(state.imageContainer?.image ?? cached?.image, state.error != nil)
        }
        .pipeline(pipeline)
        .id(pipeline.cache.makeImageCacheKey(for: request))
    }
}

/// 来源嵌入卡（0.38.0；0.47.0 抽为共享组件，帖行
/// 与详情页同用一份）：头像＋名＋简介＋事实行，整
/// 卡点开来源原页；数据全是桥侧真抓，App 只摆
struct FeedSourceCardView: View {
    let card: BridgeFeedSourceCard

    var body: some View {
        let content = HStack(alignment: .top, spacing: OneDayMetrics.cardInnerGap) {
            if let imageUrl = card.imageUrl,
               let url = BridgeFeedImage.publicURL(imageUrl) {
                FeedCachedImage(
                    request: RemoteImageRequestFactory
                        .publicRequest(
                            url: url, longEdgeCap: 160)
                ) { image, _ in
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        DesignTokens.cardSurface
                    }
                }
                .frame(width: 40, height: 40)
                .clipShape(Circle())
            }
            VStack(alignment: .leading, spacing: OneDayMetrics.stackGap) {
                Text(card.name)
                    // 0.41.0（C14 同账）：副题级加粗回收
                    // 角色——来源名走 rowSubtitle regular，
                    // 与行题单轨同理
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                if !card.description.isEmpty {
                    Text(card.description)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                }
                if !card.facts.isEmpty {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        ForEach(
                            Array(card.facts.enumerated()),
                            id: \.offset
                        ) { _, fact in
                            Text("\(fact.label) \(fact.value)")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                }
            }
            Spacer()
            Image(systemName: "arrow.up.forward")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .padding(OneDayMetrics.spacingSM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(
                cornerRadius: OneDayMetrics.radiusCard,
                style: .continuous
            )
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: OneDayMetrics.radiusCard,
                style: .continuous
            )
            .strokeBorder(DesignTokens.separator, lineWidth: 1)
        }
        if let url = URL(string: card.url) {
            Link(destination: url) { content }
        } else {
            content
        }
    }
}

/// 链接预览卡（§486.3）：照 Muse 动态页 OG 卡形
/// 态——站点名（小字，顶）＋标题（大字 semibold）
/// ＋域名（小字，底），整卡点开链接。数据只用桥下
/// 发的 link{title, url}：桥不下发 og:site_name／
/// og:description，App 不自拼不假造（来源卡 §0.38
/// 同旨）——站点名位与域名位同由 url 的 host 派生
/// （去 www.），域名位在路径非根时带路径以与站点
/// 名位区分；根路径时域名位与站点名位同值、只显
/// 站点名位一行。卡面与来源卡同族（surface 底＋
/// radiusCard）
struct FeedLinkPreviewCard: View {
    let link: BridgeFeedLink

    @Environment(\.openURL) private var openURL

    private var url: URL? { URL(string: link.url) }

    /// 站点标识：host 去 www.（URL 事实派生，非编造）
    private var host: String {
        guard let host = url?.host(percentEncoded: false)
        else { return "" }
        return host.hasPrefix("www.")
            ? String(host.dropFirst(4)) : host
    }

    /// 域名行：host＋非根路径；根路径返回 nil（不与
    /// 站点名行重复）
    private var domainLine: String? {
        guard let url, !host.isEmpty else { return nil }
        let path = url.path(percentEncoded: false)
        guard !path.isEmpty, path != "/" else { return nil }
        return host + path
    }

    var body: some View {
        Button {
            if let url { openURL(url) }
        } label: {
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingS
            ) {
                if !host.isEmpty {
                    Text(host)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
                Text(link.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let domainLine {
                    Text(domainLine)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OneDayMetrics.spacingM)
            .background(
                DesignTokens.pageBackground,
                in: RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard,
                    style: .continuous
                )
            )
            .overlay {
                RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard,
                    style: .continuous
                )
                .strokeBorder(DesignTokens.separator, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel("链接：\(link.title)")
    }
}

/// 来源小 sheet 已退役（§453）：ⓘ 改 Muse 式
/// 「关于」原地展开节——why 归展开节，links/refs
/// 归详情页（详情头与正文区已全量呈现），卡面不
/// 再开 sheet

/// 订阅原文始终可编辑，AI 整理稿只读。回读和轮询不会覆盖用户正在输入的内容。
struct FeedBriefEditorView: View {
    @Environment(AppState.self) private var appState
    let store: FeedStore
    let screenHeight: CGFloat
    let onClose: () -> Void

    @State private var text = ""
    @State private var baselineText = ""
    @State private var initialized = false
    @State private var draftConflictShown = false
    @State private var showsPolished = false
    @State private var reading = false
    @State private var saveRequest: UUID?
    @FocusState private var editing: Bool

    private var textUnchanged: Bool {
        !FeedBriefBoard.textChanged(baselineText, text)
    }

    private var canPreview: Bool {
        store.briefDoc?.polished == true && store.briefDoc?.polishState == .done
    }

    var body: some View {
        VStack(spacing: TopPanelMetrics.cardButtonGap) {
            card
            buttonRow
        }
        .task { await read() }
        .onAppear { Haptics.impact(.light) }
        .onDisappear { saveRequest = nil }
        .onChange(of: store.briefDoc) { _, newDoc in
            if let newDoc { receive(newDoc) }
        }
        .onChange(of: text) { _, newValue in
            if initialized { store.noteBriefDraft(newValue, serverText: baselineText) }
        }
        .confirmationDialog(
            "有未保存的修改", isPresented: $draftConflictShown, titleVisibility: .visible
        ) {
            Button("继续编辑未保存的内容") {}
            Button("用服务器上的版本", role: .destructive) {
                text = baselineText
                store.discardBriefDraft()
            }
        } message: {
            Text("上次写的内容还没保存，和服务器上的原文不一样。")
        }
    }

    private func read() async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        let owner = appState.accountGeneration
        await store.loadBrief(appState: appState)
        guard !Task.isCancelled, owner == appState.accountGeneration, let doc = store.briefDoc else { return }
        receive(doc)
    }

    private func receive(_ doc: BridgeBriefDoc) {
        if !initialized {
            baselineText = doc.rawText
            if let draft = store.briefDraftText, FeedBriefBoard.textChanged(baselineText, draft) {
                text = draft
                draftConflictShown = true
            } else {
                text = baselineText
                store.discardBriefDraft()
            }
            initialized = true
        } else if doc.rawText != baselineText {
            // A newer read can advance the baseline without consuming a local edit.
            if text == baselineText { text = doc.rawText }
            baselineText = doc.rawText
            store.noteBriefDraft(text, serverText: baselineText)
        }
        if !canPreview { showsPolished = false }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            FeedBriefPanelHeader(briefError: store.briefError)
            if let doc = store.briefDoc, initialized {
                polishStatus(doc)
                if showsPolished && canPreview {
                    ScrollView {
                        Text(doc.text)
                            .font(.body)
                            .foregroundStyle(DesignTokens.onAccent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("feed.brief.polished")
                    }
                } else {
                    TextEditor(text: $text)
                        .focused($editing)
                        .font(.body)
                        .foregroundStyle(DesignTokens.onAccent)
                        .tint(DesignTokens.onAccent)
                        .scrollContentBackground(.hidden)
                        .padding(.leading, -5)
                        .disabled(store.briefSaving)
                        .accessibilityLabel("订阅原文")
                        .accessibilityIdentifier("feed.brief.original")
                }
            } else {
                Spacer()
                if reading || store.briefSaving {
                    ProgressView().tint(DesignTokens.onAccent).frame(maxWidth: .infinity)
                } else {
                    Text("未能读取订阅原文，请重新读取后编辑。")
                        .font(.subheadline)
                        .foregroundStyle(TopPanelMetrics.textSecondary)
                }
                Spacer()
            }
        }
        .padding(.horizontal, TopPanelMetrics.contentHorizontalInset)
        .padding(.top, 24)
        .padding(.bottom, 14)
        .frame(height: TopPanelMetrics.cardHeight(screenHeight: screenHeight))
        .frame(maxWidth: .infinity)
        .background(
            TopPanelMetrics.cardFill,
            in: RoundedRectangle(cornerRadius: TopPanelMetrics.cornerRadius, style: .continuous)
        )
        .padding(.horizontal, TopPanelMetrics.cardHorizontalInset)
    }

    @ViewBuilder
    private func polishStatus(_ doc: BridgeBriefDoc) -> some View {
        if canPreview {
            Picker("订阅内容", selection: $showsPolished) {
                Text("我的原文").tag(false)
                Text("AI 整理稿 · 已生效").tag(true)
            }
            .pickerStyle(.segmented)
            .environment(\.colorScheme, .dark)
            .onChange(of: showsPolished) { _, value in
                if value { editing = false }
            }
        }
        if store.briefReadFailed || (doc.polishState == .pending && store.briefPollID == nil) {
            HStack {
                Text("还没确认最新状态。")
                    .foregroundStyle(TopPanelMetrics.textSecondary)
                Spacer()
                Button("重新读取") { Task { await read() } }
                    .disabled(reading || store.briefSaving)
            }
            .font(.subheadline)
            .foregroundStyle(DesignTokens.onAccent)
        } else if doc.supportsPolish && doc.polishState == .idle && textUnchanged
                    && !doc.rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Button {
                Task { await save(doc.rawText) }
            } label: {
                Label("用 AI 整理原文", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
            }
            .disabled(store.briefSaving || reading)
            .accessibilityIdentifier("feed.brief.polish")
        } else if doc.polishState == .pending || doc.polishState == .error {
            HStack(spacing: OneDayMetrics.spacingS) {
                if doc.polishState == .pending {
                    ProgressView().controlSize(.small).tint(DesignTokens.onAccent)
                }
                if let hint = FeedBriefBoard.polishHint(doc) {
                    Text(hint)
                        .font(.footnote)
                        .lineLimit(3)
                        .foregroundStyle(TopPanelMetrics.textSecondary)
                }
                if doc.polishState == .error && textUnchanged {
                    Spacer()
                    Button("重新整理") {
                        Task { await save(doc.rawText) }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
                    .fixedSize()
                    .disabled(store.briefSaving || reading)
                    .accessibilityIdentifier("feed.brief.retry")
                }
            }
        }
    }

    private var buttonRow: some View {
        HStack(spacing: TopPanelMetrics.buttonSpacing) {
            Button {
                if initialized { store.noteBriefDraft(text, serverText: baselineText) }
                onClose()
            } label: {
                Text(textUnchanged ? "关闭" : "取消")
                    .font(.headline)
                    .foregroundStyle(DesignTokens.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: TopPanelMetrics.buttonHeight)
                    .background(TopPanelMetrics.cardFill, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.odPressable)
            Button {
                if !initialized {
                    Task { await read() }
                } else {
                    let original = text
                    Task { await save(original) }
                }
            } label: {
                ZStack {
                    Text(initialized ? "保存原文" : "重新读取")
                        .font(.headline)
                        .foregroundStyle(DesignTokens.highlightWhite)
                    if store.briefSaving {
                        HStack {
                            Spacer()
                            ProgressView().controlSize(.small).tint(DesignTokens.onAccent)
                        }
                        .padding(.trailing, OneDayMetrics.spacingM)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: TopPanelMetrics.buttonHeight)
                .background(TopPanelMetrics.cardFill, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.odPressable)
            .disabled(store.briefSaving || reading || (initialized && (textUnchanged || store.briefReadFailed)))
            .accessibilityIdentifier("feed.brief.save")
        }
        .padding(.horizontal, TopPanelMetrics.buttonRowHorizontalInset)
    }

    private func save(_ original: String) async {
        guard !store.briefSaving, !FeedBriefBoard.textChanged(original, text) else { return }
        editing = false
        let request = UUID()
        saveRequest = request
        store.noteBriefDraft(text, serverText: baselineText)
        let owner = appState.accountGeneration
        let saved = await store.saveBriefText(appState: appState, original)
        guard !Task.isCancelled, saveRequest == request, owner == appState.accountGeneration else { return }
        if saved, let doc = store.briefDoc {
            receive(doc)
            Haptics.success()
            if doc.polishState == .idle, textUnchanged { onClose() }
        } else if store.briefError != nil {
            Haptics.error()
        }
    }
}

struct FeedBriefPanelHeader: View {
    let briefError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("关注话题")
                .font(.title2.bold())
                .foregroundStyle(DesignTokens.onAccent)
            Text("保存后，下拉刷新可让助手查找新动态。定时推送由早报任务控制。")
                .font(.subheadline)
                .foregroundStyle(TopPanelMetrics.textSecondary)
            if let briefError {
                Text(briefError)
                    .font(.footnote)
                    .foregroundStyle(TopPanelMetrics.errorText)
            }
        }
    }
}

private struct FeedAboutDisclosure<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var keepContentMounted = false
    let isExpanded: Bool
    @ViewBuilder let content: Content

    var body: some View {
        FeedAboutRevealLayout(progress: isExpanded ? 1 : 0) {
            if isExpanded || keepContentMounted {
                content
                    .scaleEffect(x: 1, y: reduceMotion || isExpanded ? 1 : 0.94, anchor: .top)
            }
        }
        .clipped()
        .accessibilityHidden(!isExpanded)
        .animation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion), value: isExpanded)
        .onChange(of: isExpanded, initial: true) { _, expanded in
            if expanded { keepContentMounted = true }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            // Drop the collapsed text from the accessibility tree after the height closes.
            if !isExpanded, height < 0.5 { keepContentMounted = false }
        }
    }
}

/// Reveals the detail downward without animating the article or its action row.
private struct FeedAboutRevealLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard progress > 0, let detail = subviews.first else {
            return CGSize(width: proposal.width ?? 0, height: 0)
        }
        let size = detail.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

/// 芯片自动折行布局：引用芯片数量不定，旧横滑把超出一
/// 屏的引用藏进不可见区；本布局按可用宽度自然换行，行
/// 内可发现性优先（Layout 协议，iOS 16+；本 App 下限
/// iOS 26）
private struct FeedChipFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var width: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + spacing + size.width > maxWidth {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            x += (x > 0 ? spacing : 0) + size.width
            width = max(width, x)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(
            width: min(width, maxWidth),
            height: y + lineHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize,
        subviews: Subviews, cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX,
               x + spacing + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

private struct FeedLikeButton: View {
    let isLiked: Bool
    let toggle: @MainActor (@escaping (Bool) -> Void) async -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 红心粒子喷射（HeartSprayBurst.swift，2026-12-06 取代
    /// 旧 8 点环）：每次点亮记一个起爆时刻，层内按时间函数画
    @State private var bursts: [Double] = []

    /// .footnote 下心形字形半宽约 7pt（13pt 字号的 SF 心形）
    private static let heartHalfWidth: CGFloat = 7

    var body: some View {
        Button {
            Task { @MainActor in
                await toggle { liked in
                    guard liked, !reduceMotion else { return }
                    let now = Date().timeIntervalSinceReferenceDate
                    bursts.removeAll { now - $0 >= HeartSprayMotion.burstLife }
                    bursts.append(now)
                }
            }
        } label: {
            Image(systemName: isLiked ? "heart.fill" : "heart")
                .font(.footnote)
                .foregroundStyle(isLiked ? DesignTokens.accent : DesignTokens.secondaryText)
                .modifier(HeartSprayPop(burstAt: isLiked ? bursts.last : nil))
                // 第 83 条同式：字形不动、命中域外扩 44
                .frame(width: 28, height: 28)
                .background {
                    // 粒子层在心形之下（参考绘制序），画布放大
                    // 到喷射半径，不参与布局与命中
                    if !reduceMotion, isLiked, !bursts.isEmpty {
                        HeartSprayBurstLayer(
                            bursts: bursts,
                            heartHalfWidth: Self.heartHalfWidth
                        )
                        .frame(width: 240, height: 240)
                    }
                }
                .contentShape(Rectangle())
                .padding(.vertical, 8)
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
        .padding(.vertical, -8)
        .zIndex(isLiked && !bursts.isEmpty ? 1 : 0)
        .accessibilityLabel(L10n.string(isLiked ? "取消点赞" : "点赞"))
    }
}
