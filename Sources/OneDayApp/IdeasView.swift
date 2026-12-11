import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 点子格（0.11.0 P5 转正；0.47.0 §117 对标重做；
/// §177 分类对标改判）：形态照 Muse 点子页——行＝
/// 内容 emoji 大字（无底砖）＋semibold 标题＋次色宽
/// 松正文，行面不摆元信息；点行开底部 sheet 详情
/// （「包含哪些内容」交付物清单＋底部动作栏「开始
/// 吧」）。列表结构只有分类小节（标题＋其下卡片；
/// 分节键＝category（§177 七类原名；§459 曾换
/// domain 十二域，2026-11-30 皇上定回七类），
/// 页面不出现「待阅/已采纳」分区、
/// 状态字与角标（§123 M3 底栏角标随本包退役，用
/// 户 2026-11-12 亲定）。数据口径：生成卡由桥端管
/// 道每日晨间产出（source=generated、evidence 必
/// 填、14 天过期），手记保留；已转任务以桥 taskId
/// 为真源。桥未连接/未开通与目标格同口径、零假数据。
/// 点子详情 sheet 档位（§470，2026-11-24 用户裁）：
/// 默认半屏（.medium）打开、可上拖到大档（.large）。
/// 档位集与默认档单源于此——呈现层只引本表，钉测
/// 直断本表（IdeaDetailSheetDetentsTests）；此前为
/// [.large] 单档（§459 对位时量测冲突未擅改、维持
/// 现行，裁决回后按本节落码）
enum IdeaDetailSheet {
    static let detents: Set<PresentationDetent> = [.medium, .large]
    static let defaultDetent: PresentationDetent = .medium
}

struct IdeasView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// 台账 199：点子店走 AppState 共享单例（§259
    /// 先例补齐），与动态格／目标详情同一份，不再
    /// 私建
    private var store: IdeasStore {
        appState.sharedIdeasStore()
    }
    /// §259 三店合一：任务店走 AppState 共享单例，
    /// 与枢纽/目标/动态各面同一份，不再私建
    private var kanban: KanbanStore {
        appState.sharedKanbanStore()
    }
    @State private var swipeRemoval = SpringSwipeRemoval()
    @State private var deleteCandidate: BridgeIdea?
    /// OneDay 插件代装（落点②）：store 归共享 session，
    /// 关 sheet 不中断；本页只持呈现旗与观察
    @StateObject private var pluginSetup = OneDayPluginSetupSession.shared
    @State private var showPluginSetup = false
    /// 页头身份簇开中枢（§486：与动态页同件接入，
    /// 落点本栈推 AgentHubView）
    @State private var showHub = false
    /// 详情 sheet 的当前点子（0.47.0：点行不再推页）
    @State private var selectedIdeaID: String?
    /// 2026-12-06 why 入口：卡面「为什么推这条」
    /// 点开时置真，详情 sheet 出场即滚到 why 节；
    /// sheet 关闭时清零（见 selectedIdeaID onChange）
    @State private var detailStartAtWhy = false
    /// 详情 sheet 当前档位（§470）：每次打开回默认
    /// 档 .medium（onChange 于 selectedIdeaID 落定），
    /// 用户上拖到 .large 只管本次呈现
    @State private var detailDetent = IdeaDetailSheet.defaultDetent
    /// §219：聊天里点点子引用块回跳的待决请求——名
    /// 单未就绪时挂起、就绪后由 resolveIdeaOpen 落
    /// 定（FeedView resolveFeedOpen 同式）
    @State private var pendingIdeaOpenID: String?
    /// §219：回跳的点子已不在名单（删除/过期）时的
    /// 诚实提示——引用块快照仍可读，不假定位
    @State private var ideaGoneNotice = false

    /// 点子加载态内容（自 body 抽出——整段单表达式令
    /// 类型检查器超时，拆段各自求解）。
    @ViewBuilder private func ideasLoadStateContent() -> some View {
        switch store.loadState {
        case .loading:
            ListSkeletonPlaceholder(rows: 5, showsAvatar: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, OneDayMetrics.pageGutter)
        case .notConnected(let message):
            // 插件缺席时明说插件未装并给一键装入口，
            // 不再只写「服务未开通」（落点②）
            if appState.config != nil, pluginSetup.needsAttention {
                OneDayPluginSetupEmptyState(
                    featureName: "点子",
                    onOpenSetup: { showPluginSetup = true },
                    onRetry: {
                        Task {
                            await pluginSetup.probeIfNeeded(
                                config: appState.config, force: true
                            )
                            await store.load(appState: appState)
                        }
                    }
                )
            } else {
                ContentUnavailableView {
                    Label("还没连上你的服务", systemImage: "link.badge.plus")
                } description: {
                    Text(message)
                } actions: {
                    Button("重新检查") {
                        Task { await store.load(appState: appState) }
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("点子没读出来，可能是网络或服务暂时没响应", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重试") {
                    Task { await store.load(appState: appState) }
                }
                .buttonStyle(.bordered)
            }
        case .ready:
            readyContent
        }
    }

    /// 点子页顶栏（safeAreaBar 内）：自 body 抽出。
    private func ideasTopBar() -> some View {
        VStack(spacing: 0) {
            ideasTopHeader
            ContentRefreshNotice(feedback: store.refreshFeedback, onRetry: { store.startPullRefresh(appState: appState) }, suppressInProgress: true)
        }
    }

    var body: some View {
        // 水滴活动态先取局部量：直接写进 safeAreaBar 链会令
        // 类型检查器超时（FeedView 同式），拆段各自求解。
        return NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                ideasLoadStateContent()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top, spacing: 0) { ideasTopBar() }
            .refreshable { await refreshContent() }
            .background {
                ThemedPageBackground()
            }
            // §486.5：页头整簇改页内自持（ContentPage-
            // Header＋大标题，见 ideasPageHead）——本
            // 页此前整簇缺失（状态栏下 87.7pt 空白直
            // 达标题，审计 §2.2），系统导航栏在根隐藏
            .toolbar(.hidden, for: .navigationBar)
            .task {
                await store.loadIfNeeded(appState: appState)
                // §177：底栏角标退役后进页不再推进
                // 「已见」水位（水位制整套随角标下线）
                if !store.adoptedIdeas.isEmpty {
                    await kanban.loadIfNeeded(appState: appState)
                }
            }
            .task {
                // 进点子页触发插件探测（落点②首连提示）
                await pluginSetup.probeIfNeeded(config: appState.config)
            }
            .sheet(isPresented: $showPluginSetup) {
                OneDayPluginSetupView(config: appState.config)
            }
            .sheet(isPresented: Binding(
                get: { selectedIdeaID != nil },
                set: { if !$0 { selectedIdeaID = nil } }
            )) {
                if let selectedIdeaID {
                    IdeaDetailView(
                        store: store,
                        ideaID: selectedIdeaID,
                        startAtWhy: detailStartAtWhy
                    )
                    .presentationDetents(
                        IdeaDetailSheet.detents,
                        selection: $detailDetent
                    )
                    // §489（HIG 批 A／P1-02）：可调 sheet
                    // 补抓手（HIG Sheets：Include a grabber
                    // in a resizable sheet）
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(28)
                }
            }
            .confirmAlert(
                isPresented: Binding(
                    get: { deleteCandidate != nil },
                    set: { if !$0 { deleteCandidate = nil } }
                ),
                title: "删除这个点子？",
                message: "只删点子本身；已经转成的任务不会受影响。此操作无法撤销。",
                actionTitle: "删除"
            ) {
                if let idea = deleteCandidate {
                    // 触感矩阵（规格 §2.3）：删除确认
                    // 落锤＝impact heavy；删除成功后不
                    // 再叠 success（同一因果链只震一次）
                    Haptics.impact(.heavy)
                    Task { await store.delete(appState: appState, idea: idea) }
                }
            }
            .onChange(of: selectedIdeaID) { _, newValue in
                if newValue != nil {
                    detailDetent = IdeaDetailSheet.defaultDetent
                } else {
                    detailStartAtWhy = false
                }
            }
            // §219：聊天里点点子引用块的回跳——请求在
            // 此消费（清零先行防重入），落点判定走
            // resolveIdeaOpen（在名单开详情、名单就绪
            // 而查无给诚实提示、未就绪挂起等名单）
            .onChange(of: appState.router.ideaOpenRequest, initial: true) { _, id in
                if let id {
                    appState.router.ideaOpenRequest = nil
                    pendingIdeaOpenID = id
                    resolveIdeaOpen()
                }
            }
            .onChange(of: appState.accountGeneration) { _, _ in
                swipeRemoval.undo(animated: false)
            }
            .onChange(of: store.ideas) { _, _ in
                resolveIdeaOpen()
            }
            .blurScaleAlert(Text("这个点子已不在了"), isPresented: $ideaGoneNotice) {
                Button("好", role: .cancel) {}
            }
        }
        .fullscreenPopBridge()
    }

    /// 点子回跳落点判定（§219，FeedView 的
    /// resolveFeedOpen 同式）：名单里有即开详情
    /// sheet；名单已就绪仍查无（点子已删/已过期）
    /// 给诚实提示；名单未就绪不判死、挂起等下一次
    /// 名单变化再试
    private func resolveIdeaOpen() {
        guard let id = pendingIdeaOpenID else { return }
        if store.ideas.contains(where: { $0.id == id }) {
            pendingIdeaOpenID = nil
            selectedIdeaID = id
        } else if case .ready = store.loadState {
            pendingIdeaOpenID = nil
            ideaGoneNotice = true
        }
    }

    private func refreshContent() async {
        store.startPullRefresh(appState: appState)
        await store.refreshFeedback.waitUntilSettled()
    }

    /// 顶部固定身份簇：只固定圆钮、头像与身份胶囊
    private var ideasTopHeader: some View {
        ContentPageHeader(title: "点子", showHub: $showHub) {
            EmptyView()
        }
    }

    /// 随列表滑动的大标题
    private var ideasTitleBlock: some View {
        Color.clear.frame(height: 0)
            .id("ideas-top")
    }

    @ViewBuilder
    private var readyContent: some View {
        ScrollViewReader { proxy in
            readyContentBody
                .onChange(of: appState.tabRetapTick) { _, _ in
                    guard appState.tabRetapTarget == .ideas else { return }
                    Haptics.selection()
                    if selectedIdeaID != nil {
                        selectedIdeaID = nil
                    } else {
                        withAnimation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion)) {
                            proxy.scrollTo("ideas-top", anchor: .top)
                        }
                    }
                }
        }
        // 删除回响（同类面口径：文件页/交付物页删成
        // 落小字明示）：回读确认删除后，页面底部明示
        // 删了哪条；列表与空态两形态都够得着，留痕
        // （失败原因）仍走卡面 notes 不走这里
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if swipeRemoval.canUndo {
                SpringSwipeUndoBar { swipeRemoval.undo(animated: !reduceMotion) }
            } else if let notice = store.deleteNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, OneDayMetrics.pageGutter)
                    .padding(.vertical, OneDayMetrics.spacingS)
                    .background(DesignTokens.pageBackground)
            }
        }
    }

    @ViewBuilder
    private var readyContentBody: some View {
        if !store.hasVisibleIdeas {
            ScrollView {
                VStack(spacing: OneDayMetrics.spacingL) {
                    ideasTitleBlock
                    if store.emptyKind == .cleared {
                        ODEmptyState(
                            "这一轮的点子都处理完了",
                            systemImage: "checkmark.circle",
                            description: "有新的点子时会出现在这里。"
                        )
                    } else {
                        ODEmptyState(
                            "还没有点子",
                            systemImage: "lightbulb",
                            description: "有值得推进的想法时，天天会在这里给你建议。"
                        )
                        Button("设置关注话题") {
                            appState.router.requestsFeedTopics = true
                            appState.router.mainTabSwitchRequest = .feed
                        }
                        .buttonStyle(.odPressable)
                    }
                }
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.top, OneDayMetrics.spacingL)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ideasTitleBlock
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(DesignTokens.rowBackground)
                    .listRowSeparator(.hidden)
                ForEach(visibleIdeaSections) { section in
                    groupHeader(section)
                        .listRowBackground(DesignTokens.rowBackground)
                        .listRowSeparator(.hidden)
                    ForEach(section.ideas) { idea in
                        ideaRow(idea)
                            // 行底显式铺页面底色：列表底不再靠透传，
                            // 避免容器默认底色（黑）从行缝漏出来
                            .listRowBackground(DesignTokens.rowBackground)
                            // 细分割线分隔、不收大留白（图二口径）；
                            // 行内边距与动态页同一条 20 边线与 8 节距
                            .listRowSeparator(.visible)
                            .listRowSeparatorTint(DesignTokens.separator)
                            .listRowInsets(EdgeInsets(
                                top: OneDayMetrics.spacingS,
                                leading: OneDayMetrics.pageGutter,
                                bottom: OneDayMetrics.spacingS,
                                trailing: OneDayMetrics.pageGutter
                            ))
                    }
                }
                if let notice = store.staleNoticeText {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
                        .listRowBackground(DesignTokens.rowBackground)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(DesignTokens.pageBackground)
            .listSectionSpacing(OneDayMetrics.spacingL)
            .contentMargins(.bottom, OneDayMetrics.spacingL, for: .scrollContent)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
        }
    }

    /// 组标题（0.47.0 §117）：照 Muse 分类组头的
    /// 大粗体——原色、非大写，压掉 List 分区头的系
    /// 统小字。本轮补一组计数胶囊：同组条数一眼可
    /// 量，扫读时先见规模再见内容
    private func groupHeader(
        _ section: IdeaCategorySection
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Text(section.category.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
                .accessibilityAddTraits(.isHeader)
            Text("\(section.ideas.count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
                .monospacedDigit()
                .padding(.horizontal, 7)
                .padding(.vertical, 1)
                .overlay {
                    Capsule()
                        .strokeBorder(DesignTokens.separator, lineWidth: 1)
                }
                .accessibilityLabel("\(section.ideas.count) 条")
            Spacer(minLength: 0)
        }
        .textCase(nil)
        .padding(.top, OneDayMetrics.spacingM)
        .padding(.bottom, OneDayMetrics.spacingS)
    }

    private var visibleIdeaSections: [IdeaCategorySection] {
        let hiddenIDs = swipeRemoval.hiddenIDs
        guard !hiddenIDs.isEmpty else { return store.categorySections }
        return store.categorySections.compactMap { section in
            let ideas = section.ideas.filter { !hiddenIDs.contains($0.id) }
            guard !ideas.isEmpty else { return nil }
            return IdeaCategorySection(category: section.category, ideas: ideas)
        }
    }

    /// 待阅点子同时提供忽略和删除。
    private func ideaRow(_ idea: BridgeIdea) -> some View {
        VStack(
            alignment: .leading,
            spacing: OneDayMetrics.spacingXS
        ) {
            rowButton(for: idea)
            // 2026-12-06 why 入口：生成卡才出（手记卡
            // 没有「推」的账）；行按钮之外独立成钮，
            // 点开详情 sheet 并滚到 why 节
            if idea.source == .generated {
                Button {
                    detailStartAtWhy = true
                    selectedIdeaID = idea.id
                } label: {
                    HStack(spacing: OneDayMetrics.spacingXS) {
                        Image(systemName: "questionmark.circle")
                        Text(L10n.string("为什么推这条"))
                    }
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                }
                .buttonStyle(.plain)
                // 与正文列对齐（emoji 44 ＋行间距）
                .padding(.leading, 44 + OneDayMetrics.spacingM)
            }
        }
        .springSwipeActions(
            trailing: swipeActions(for: idea)
        )
    }

    private func rowButton(for idea: BridgeIdea) -> some View {
        // 2026-12-06 展开卡退役：点行直接开原生详情 sheet（selectedIdeaID → IdeaDetailView），
        // 不再弹自定义展开卡。卡里详情（标题＋正文＋时间）本就是详情页里已有的内容，卡面纯重复。
        Button {
            selectedIdeaID = idea.id
        } label: {
            IdeaRowView(
                idea: idea,
                note: store.notes[idea.id]
            )
        }
        .accessibilityHint(Text("查看详情"))
        .accessibilityIdentifier("ideas.row." + idea.id)
        // 手感 A 档（全 App 普查 B1a）：整行补按压
        // 反馈——与目标页同式走公用按压件；行点击
        // 按表 D 防腻清单不配触感
        .buttonStyle(.odPressable)
        .listRowBackground(Color.clear)
        .contextMenu {
            rowActions(for: idea)
        }
    }

    private func swipeActions(for idea: BridgeIdea) -> [SpringSwipeAction] {
        var actions: [SpringSwipeAction] = []
        if idea.status == .pending {
            actions.append(SpringSwipeAction(
                "忽略", systemImage: "eye.slash.fill",
                tint: DesignTokens.secondaryText, doneTitle: "已忽略"
            ) {
                Task { await store.dismiss(appState: appState, idea: idea) }
            })
        }
        let generation = appState.accountGeneration
        actions.append(.destructive(doneTitle: "已删除", isEnabled: !store.actingIDs.contains(idea.id)) {
            guard appState.accountGeneration == generation else { return }
            swipeRemoval.stage(id: idea.id) {
                guard appState.accountGeneration == generation,
                      store.ideas.contains(where: { $0.id == idea.id }) else { return }
                await store.delete(appState: appState, idea: idea)
            }
        })
        return actions
    }

    @ViewBuilder
    private func rowActions(for idea: BridgeIdea) -> some View {
        if idea.status == .pending {
            Button("忽略") {
                Task {
                    await store.dismiss(
                        appState: appState, idea: idea
                    )
                }
            }
            .tint(DesignTokens.secondaryText)
            if idea.source == .generated {
                Button("太泛了，忽略") {
                    Task {
                        await store.dismiss(
                            appState: appState, idea: idea,
                            tooGeneric: true
                        )
                    }
                }
                .tint(DesignTokens.secondaryText)
            }
        }
        Button("删除", role: .destructive) {
            deleteCandidate = idea
        }
    }

    /// 行内日期口径：今天/昨天带时刻、再远只给日期
    /// （0.36.0 收编至全 App 唯一格式器 DisplayDate，
    /// 审计 C11——旧实现远期档走 .formatted 随系统
    /// locale 漏英文）
    static func dayTimeText(_ epoch: Double) -> String {
        DisplayDate.relativeDateTime(Date(timeIntervalSince1970: epoch))
    }
}

/// 列表按主题分组。行面＝内容 emoji（无底砖，§117.5）
/// ＋标题＋次色摘要＋弱时间行；尾部轻 chevron 明示可
/// 点开详情。元信息只留相对时间一行弱化呈现（旧实现
/// 置顶右对齐，与标题抢第一眼），扫读顺序回到「主题
/// →标题→摘要→时间」。
struct IdeaRowView: View {
    let idea: BridgeIdea
    let note: String?

    var body: some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingM) {
            Text(IdeaEmoji.display(
                emoji: idea.emoji, category: idea.category
            ))
            .font(.contentEmoji)
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: OneDayMetrics.rowInnerGap) {
                Text(idea.title)
                    .font(.contentListTitle)
                    .foregroundStyle(DesignTokens.primaryText)
                    .multilineTextAlignment(.leading)
                    .a11yLineLimit(2, ax: 4)
                if !idea.detail.isEmpty {
                    ArticleBody(
                        idea.detail, summaryLines: 2,
                        summaryFont: .subheadline
                    )
                }
                if idea.createdAt > 0 {
                    Text(IdeasView.dayTimeText(idea.createdAt))
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .monospacedDigit()
                }
                if let note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.quaternaryText)
                .padding(.top, 6)
                .accessibilityHidden(true)
        }
        .padding(.vertical, OneDayMetrics.spacingXS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 点子详情（0.47.0 §117 对标形态；§453 用户
/// 2026-11-24 亲裁收构成）：底部 sheet 呈现——只
/// 留标题→摘要正文→「包含哪些内容」交付物清单
/// （蓝勾圆）；依据小节与信息组（来源/生成于罗
/// 列）整形态退役、不许搬进 sheet；底部固定动作
/// 栏＝左侧浅灰圆形「···」菜单（太泛了/忽略/删除，
/// 沿用既有 store 动作）＋通栏蓝色胶囊主钮。
/// §486.6 口径变更（同日、后令覆盖 §453 此点）：
/// 「依据」随卡面收口收进本 sheet——只收依据一
/// 件（生成卡且 evidence 非空才出），§453 退役的
/// 信息组（来源/生成于罗列）不复活。
/// 2026-12-06 先生亲令（再覆盖）：新增「为什么推
/// 这条」节（来源服务端原值＋选题理由＋生成时间），
/// 与「依据」节并存；退役口径仅就此节被覆盖。
/// 0.48.0（§122，用户亲定）：主钮落点改开旁聊——
/// 未动手卡的「开始吧」＝做这件事的唯一主动作：后
/// 台照旧建 kanban 任务（台账记账不动），成功后新
/// 建旁聊、点子上下文预填进输入舱（不代发）、切聊
/// 天页打开；已转任务的主钮改「打开对话」回同一条
/// 旁聊（关联存 SideChatStore，存量无关联/线程已删
/// 时点按补建）。不再把用户丢进任务详情。深链落点
/// （动态 refs 点达）以同一视图推页呈现，形态与动
/// 作不变。§177：卡面与详情都不再出现「采纳」这一
/// 动作名与状态字——主钮就是「做」，没有先批后做的
/// 两段式
struct IdeaDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    let store: IdeasStore
    let ideaID: String
    /// 2026-12-06：卡面 why 入口点开时为真，sheet
    /// 出场即滚到 why 节；其余入口（行点按/回跳）
    /// 保持默认顶（FeedView/GoalDetailView 调用点
    /// 不传即 false）
    var startAtWhy: Bool = false

    @State private var gallery: ImageViewerSession?
    @State private var confirmDelete = false
    /// §459 kind=routine：例行创建表单（既有 cron 面）
    /// 的呈现开关
    @State private var routineFormShown = false

    private var idea: BridgeIdea? {
        store.ideas.first { $0.id == ideaID }
    }

    var body: some View {
        Group {
            if let idea {
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(
                        alignment: .leading,
                        spacing: OneDayMetrics.spacingL
                    ) {
                        // 详情头改组（点子详情排版修复）：emoji 与标题
                        // 同一行、正文独立成行落全宽列。旧组法把标题＋
                        // 正文塞进 HStack 侧列，正文量测回报内容拟合宽、
                        // 整列被锁窄（窄柱）；新组法正文回到纵列全宽。
                        VStack(
                            alignment: .leading,
                            spacing: OneDayMetrics.spacingS
                        ) {
                            HStack(
                                alignment: .top,
                                spacing: OneDayMetrics.spacingM
                            ) {
                                // 行首内容 emoji 与列表行同源同值
                                // （IdeaEmoji 单口），详情头不再
                                // 换一套模样
                                Text(IdeaEmoji.display(
                                    emoji: idea.emoji,
                                    category: idea.category
                                ))
                                .font(.contentEmoji)
                                .accessibilityHidden(true)

                                Text(idea.title)
                                    .font(.detailTitle)
                                    .foregroundStyle(DesignTokens.primaryText)
                                    .frame(
                                        maxWidth: .infinity,
                                        alignment: .leading
                                    )
                            }
                            if !idea.detail.isEmpty {
                                // 承载处钉全宽：与「依据」节同一口径
                                // （同组件在全宽帧下呈现正常），不动
                                // 共用的正文量测层
                                ArticleBody(idea.detail) { gallery = $0 }
                                    .frame(
                                        maxWidth: .infinity,
                                        alignment: .leading
                                    )
                            }
                        }
                        if IdeaDeliverablesSection.isVisible(
                            idea.deliverables
                        ) {
                            GroupDivider()
                            deliverablesSection(idea)
                        }
                        // §486.6：依据收进 sheet（卡面已
                        // 撤）——生成卡且 evidence 非空才
                        // 出，全文呈现不截断
                        if idea.source == .generated,
                           !idea.evidence.isEmpty {
                            GroupDivider()
                            VStack(
                                alignment: .leading,
                                spacing: OneDayMetrics.spacingS
                            ) {
                                Text("依据")
                                    .font(.headline)
                                    .foregroundStyle(DesignTokens.primaryText)
                                ArticleBody(idea.evidence) { gallery = $0 }
                            }
                            .frame(
                                maxWidth: .infinity,
                                alignment: .leading
                            )
                        }
                        // 2026-12-06 why 节：生成卡才出，
                        // 与「依据」节并存——来源取服务端
                        // 原值 verbatim（sourceRaw，旧载
                        // 荷回落 source 原串）、选题理由
                        // 取 evidence 原文、生成时间取
                        // createdAt；空证据不编理由
                        if idea.source == .generated {
                            GroupDivider()
                            VStack(
                                alignment: .leading,
                                spacing: OneDayMetrics.spacingS
                            ) {
                                Text(L10n.string("为什么推这条"))
                                    .font(.headline)
                                    .foregroundStyle(DesignTokens.primaryText)
                                Text("\(L10n.string("来源"))：\(idea.sourceRaw ?? idea.source.rawValue)")
                                    .font(.subheadline)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                if !idea.evidence.isEmpty {
                                    Text(L10n.string("选题理由"))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DesignTokens.secondaryText)
                                    ArticleBody(idea.evidence) { gallery = $0 }
                                }
                                if idea.createdAt > 0 {
                                    Text("\(L10n.string("生成时间"))：\(IdeasView.dayTimeText(idea.createdAt))")
                                        .font(.subheadline)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                        .monospacedDigit()
                                }
                            }
                            .frame(
                                maxWidth: .infinity,
                                alignment: .leading
                            )
                            .id("whySection")
                        }
                        if let note = store.notes[idea.id] {
                            InlineError(note)
                        }
                    }
                    .padding(.horizontal, OneDayMetrics.pageGutter)
                    .padding(.bottom, OneDayMetrics.spacingXL)
                }
                // 顶部内容顶距（点子详情排版修复）：给抓手与
                // 圆角（28）留出明确距离，首行与行首图标不再
                // 进入抓手/圆角作用区被裁。原内层顶 padding
                // 只有 spacingM 且随内容滚走，现改钉在滚动
                // 内容边距上
                .contentMargins(
                    .top, OneDayMetrics.spacingL, for: .scrollContent
                )
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    actionBar(idea)
                }
                // 2026-12-06：why 入口点开时出场即滚
                // 到 why 节（下一 run loop 再滚，等布
                // 局落定；行点按/回跳不滚）
                .onAppear {
                    guard startAtWhy else { return }
                    DispatchQueue.main.async {
                        withAnimation {
                            proxy.scrollTo("whySection", anchor: .top)
                        }
                    }
                }
                }
            } else {
                ContentUnavailableView(
                    "这个点子已不在列表里",
                    systemImage: "lightbulb.slash"
                )
            }
        }
        // §367.5：refs 落点自带门控懒拉——从动态点引
        // 用进入时本店可能从未加载，落点自己保底（已
        // 载/新鲜＝0 请求），不再靠动态面预热全量联动
        .task {
            await store.loadIfNeeded(appState: appState)
        }
        .background(DesignTokens.pageBackground)
        .fullScreenCover(item: $gallery) { session in
            ImageViewerView(items: session.items, initialIndex: session.initialIndex)
        }
        .confirmAlert(
            isPresented: $confirmDelete,
            title: "删除这个点子？",
            message: "只删点子本身；已经转成的任务不会受影响。此操作无法撤销。",
            actionTitle: "删除"
        ) {
            // 触感矩阵（规格 §2.3）：删除确认落锤
            // ＝impact heavy；删除成功后不再叠
            // success（同一因果链只震一次）
            Haptics.impact(.heavy)
            if let idea {
                Task {
                    await store.delete(
                        appState: appState, idea: idea
                    )
                    // 删成（回读确认不在列表）才退页；
                    // 失败留在本页看 notes 的原因
                    if !store.ideas.contains(
                        where: { $0.id == idea.id }
                    ) {
                        dismiss()
                    }
                }
            }
        }
        // §459：建为例行走既有 cron 创建面（预填点子
        // 标题/正文，用户在面里定计划）；建成回执带
        // 新 job 本体，回读共享 CronStore 名单确认在
        // 列后才回写点子状态（回读判据）
        .sheet(isPresented: $routineFormShown) {
            if let idea {
                CronJobFormView(
                    job: nil,
                    prefillName: idea.title,
                    prefillPrompt: idea.detail.isEmpty
                        ? idea.title : idea.detail,
                    onCreated: { created in
                        Task {
                            await confirmRoutine(
                                created, idea: idea
                            )
                        }
                    }
                )
            }
        }
    }

    /// 例行建成确认：刷新共享 CronStore 名单，新
    /// job id 在列才算建成（§459 回读判据）；回写
    /// 落定后退页，未落定留在本页看 notes 原因
    private func confirmRoutine(
        _ created: CronJob, idea: BridgeIdea
    ) async {
        let cron = appState.sharedCronStore()
        await cron.refresh()
        let confirmed = cron.jobs.contains {
            $0.id == created.id
        }
        await store.markAdoptedForRoutine(
            appState: appState, idea: idea,
            routineConfirmed: confirmed
        )
        if confirmed,
           let fresh = store.ideas.first(
               where: { $0.id == idea.id }
           ), fresh.status == .adopted,
           store.notes[idea.id] == nil {
            dismiss()
        }
    }

    /// 「包含哪些内容」（0.47.0 §117）：交付物行＝粗
    /// 体名＋灰副文＋右侧蓝色实心对勾圆；小节标题右
    /// 侧剪贴板图标与 Muse 同位
    private func deliverablesSection(
        _ idea: BridgeIdea
    ) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
            HStack {
                Text("包含哪些内容")
                    .font(.headline)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
                Image(systemName: "list.clipboard")
                    .font(.system(size: FrameworkIcon.fileGlyphSize))
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            ForEach(
                Array(idea.deliverables.enumerated()), id: \.offset
            ) { _, item in
                HStack(
                    alignment: .top, spacing: OneDayMetrics.spacingM
                ) {
                    VStack(
                        alignment: .leading,
                        spacing: OneDayMetrics.spacingXS
                    ) {
                        Text(item.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                        if !item.summary.isEmpty {
                            Text(item.summary)
                                .font(.subheadline)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: FrameworkIcon.tabGlyphSize))
                        .foregroundStyle(DesignTokens.accent)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 底部动作栏（0.47.0 §117）：「···」圆钮收次要
    /// 动作、蓝色胶囊主钮只做当前主动作
    private func actionBar(_ idea: BridgeIdea) -> some View {
        let acting = store.actingIDs.contains(idea.id)
        return HStack(spacing: OneDayMetrics.spacingM) {
            Menu {
                if idea.status == .pending {
                    Button("忽略") {
                        Task {
                            await store.dismiss(
                                appState: appState, idea: idea
                            )
                            dismiss()
                        }
                    }
                    if idea.source == .generated {
                        Button("太泛了，忽略") {
                            Task {
                                await store.dismiss(
                                    appState: appState, idea: idea,
                                    tooGeneric: true
                                )
                                dismiss()
                            }
                        }
                    }
                }
                Button("删除点子", role: .destructive) {
                    confirmDelete = true
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: FrameworkIcon.moreGlyphSize, weight: .semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .frame(width: 48, height: 48)
                    .background(DesignTokens.pageBackground, in: Circle())
                    // §459 对位 Muse 参照：白底轻描边——
                    // 参照像素实测钮面纯白 (255,255,255)、
                    // 靠细边与浅灰页底分界；OneDay 截图
                    // 实测为灰填充 (229,229,229)。白面
                    // （surface 浅档 #FFF）＋separator
                    // 1pt 描边把分界写实，不靠面色对比
                    .overlay {
                        Circle()
                            .stroke(
                                DesignTokens.separator, lineWidth: 1
                            )
                    }
            }
            .disabled(acting)
            if idea.status == .pending {
                // §459：主钮按 kind 分形——chat 开始吧
                // （现行落点不变）／goal 立为目标／
                // routine 建为例行；三态建成判据都是回
                // 读（口径在 IdeasStore 与 confirmRoutine）
                pendingPrimaryButton(idea, acting: acting)
            } else if idea.isAdopted, idea.taskId != nil {
                Button {
                    openIdeaChat(idea)
                } label: {
                    Text("打开对话")
                        .font(.headline)
                        // 主按钮统一口径（2026-11-24 主线
                        // 裁决，§453 改判后续）：与「开始吧」
                        // 同栏同槽同为主钮——饱和蓝底＋白
                        // 字（primarySaturated），不再走第
                        // 85 条 BC-1 的 primaryPale 配对
                        .foregroundStyle(DesignTokens.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(DesignTokens.accent, in: Capsule())
                }
                // 手感 A 档：与「开始吧」同式补按下态
                .buttonStyle(.odPressable)
            } else if idea.isAdopted, let goalID = idea.resultGoalID {
                Button("打开目标") {
                    let goals = appState.sharedGoalsStore()
                    Task {
                        if let board = idea.resultBoard {
                            await goals.selectBoard(board, appState: appState)
                        }
                        dismiss()
                        appState.router.goalOpenRequest = goalID
                        appState.router.mainTabSwitchRequest = .goals
                    }
                }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity, minHeight: 48)
            } else if idea.isAdopted {
                // §459：goal/routine 落地后无任务关联，
                // 主钮位如实标已落地形态，不给假动作
                Text(adoptedKindText(idea))
                    .font(.headline)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
            }
        }
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .padding(.vertical, OneDayMetrics.spacingSM)
        .background(DesignTokens.pageBackground)
    }

    /// 待阅主钮（§459 kind 分形）：三钮同几何同配色
    /// （饱和蓝底白字，DesignTokens.accent，对
    /// 位 Muse 样张 #0064D4——2026-11-24 用户亲裁，
    /// §453 改判追记；「打开对话」未跟改、待主线裁）
    @ViewBuilder
    private func pendingPrimaryButton(
        _ idea: BridgeIdea, acting: Bool
    ) -> some View {
        switch idea.kind {
        case .chat:
            Button {
                Task { await startIdeaChat(idea) }
            } label: {
                primaryButtonLabel(
                    icon: "sparkles",
                    title: acting ? "处理中…" : "开始吧"
                )
            }
            // 手感 A 档：页面主动作补按下态（公用
            // 按压件）；采纳结果触感已由 IdeasStore
            // 按表 D 落 success，此处不叠震
            .buttonStyle(.odPressable)
            .disabled(acting)
        case .goal:
            Button {
                Task {
                    await store.convertToGoal(
                        appState: appState, idea: idea
                    )
                    // 回读确认落字（目标在列＋点子 adop-
                    // ted）才退页；未落定留在本页看原因
                    if let fresh = store.ideas.first(
                        where: { $0.id == idea.id }
                    ), fresh.status == .adopted,
                       store.notes[idea.id] == nil {
                        dismiss()
                    }
                }
            } label: {
                primaryButtonLabel(
                    icon: "target",
                    title: acting ? "处理中…" : "立为目标"
                )
            }
            .buttonStyle(.odPressable)
            .disabled(acting)
        case .routine:
            Button {
                routineFormShown = true
            } label: {
                primaryButtonLabel(
                    icon: "repeat",
                    title: "建为例行"
                )
            }
            .buttonStyle(.odPressable)
            .disabled(acting)
        }
    }

    /// 主钮标签（三态共用）：图标＋标题、饱和蓝胶囊
    /// （开始吧图标＝sparkles 星簇，与 Muse 参照同
    /// 名符号——大四角星＋两小星，像素比对坐实；用
    /// 户 05:52 截图中 107 构建呈现魔杖形，与本分支
    /// 代码不符、疑发货构建树差异，真机以新构建复
    /// 核为准，见 §459 交卷对位表）
    private func primaryButtonLabel(
        icon: String, title: String
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Image(systemName: icon)
            Text(title)
        }
        .font(.headline)
        .foregroundStyle(DesignTokens.onAccent)
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .background(DesignTokens.accent, in: Capsule())
    }

    /// 已落地（无任务关联）的主钮位文案：按 kind 如
    /// 实回显落地形态
    private func adoptedKindText(_ idea: BridgeIdea) -> String {
        switch idea.kind {
        case .goal: return "已立为目标"
        case .routine: return "已建为例行"
        case .chat: return "已开始"
        }
    }

    /// 开旁聊（§122 立形；§219 引用化）：关联线程还
    /// 在就回那条；没有关联（存量已采纳点子）或线程
    /// 已被删，则现在补建一条并记关联——建线程走既
    /// 有旁聊创建链（DrawerView.createThread／动态
    /// 「讨论」同形：本地插入 ChatThread 即出生记
    /// 录，服务端会话由该线程首发时经 SideChatLink
    /// 铸 oneday-side- 会话）。点子上下文改走引用道
    /// （§219，与动态「讨论」§210 同型）：新建与回
    /// 既有两路都把引用直写目标线程的待发状态
    /// （AppState.pendingSourceQuotesByThread 按线程
    /// 寻址，落点决定与写入同动作），点子以引用卡
    /// 挂目标线程发送舱（IdeaQuote 值快照），输入框
    /// 恒空、亲笔才是草稿、不代发；§219 前只在新建
    /// 时经 setDraft 把 IdeaChatPrefill 预填直写草稿
    /// 账——与亲笔同形且被防丢稿保活，是通道选错
    /// （定性见 §208），本包堵死；回既有线程的旧
    /// 「不覆盖草稿」顾虑随之消解：引用与草稿分属
    /// 两道，挂引用不动该线程已有的亲笔草稿
    /// 「开始吧」真派活（假动作扫查 1.2 根治）：取
    /// 插件 canonical 意图→真建 canonical 会话并
    /// prompt.submit→受理后才标 built→开线程看回
    /// 复。派活失败点子保持待阅＋行内真因；非原生
    /// 点子/插件未装如实报错——转看板换路已删，不
    /// 许拿建任务冒充派活已开。在飞守卫在 store
    /// actingIDs（同点子连点只派一轮，派活双跑）。
    private func startIdeaChat(_ idea: BridgeIdea) async {
        guard store.beginDispatch(ideaID: idea.id) else { return }
        defer { store.endDispatch(ideaID: idea.id) }
        let receipt: NativeDispatchReceipt?
        do {
            receipt = try await store.runNative(
                appState: appState, idea: idea
            )
        } catch OneDayBridgeError.bridgeMissing {
            store.noteDispatchFailure(
                ideaID: idea.id,
                message: L10n.string(
                    "这台服务器还没开通点子派活，没有发出去。"
                )
            )
            return
        } catch {
            store.noteDispatchFailure(
                ideaID: idea.id,
                message: (error as? LocalizedError)?
                    .errorDescription ?? error.localizedDescription
            )
            return
        }
        guard let receipt else {
            store.noteDispatchFailure(
                ideaID: idea.id,
                message: L10n.string(
                    "这个点子不是服务器原生点子，没法派活。"
                )
            )
            return
        }
        do {
            let existing = appState.sessionLedger
                .threadID(forIdeaID: idea.id)
                .flatMap { fetchThread($0) }
            let outcome = try await NativeDispatchService.dispatch(
                appState: appState, modelContext: modelContext,
                receipt: receipt,
                title: idea.title.isEmpty
                    ? L10n.string("点子") : idea.title,
                existingThread: existing
            )
            if outcome.admitted {
                await store.confirmBuilt(
                    appState: appState, idea: idea,
                    sessionID: outcome.sessionID
                )
            }
            appState.sessionLedger.linkThread(
                outcome.thread.id, forIdeaID: idea.id
            )
            appState.router.drawerThreadSelection = outcome.thread.id
            appState.router.mainTabSwitchRequest = .chat
            dismiss()
        } catch {
            store.noteDispatchFailure(
                ideaID: idea.id,
                message: (error as? LocalizedError)?
                    .errorDescription ?? error.localizedDescription
            )
        }
    }

    private func openIdeaChat(_ idea: BridgeIdea) {
        let thread: ChatThread
        if let linkedID = appState.sessionLedger.threadID(
            forIdeaID: idea.id
        ), let existing = fetchThread(linkedID) {
            thread = existing
        } else {
            let fresh = ChatThread()
            modelContext.insert(fresh)
            try? modelContext.save()
            appState.sessionLedger.linkThread(
                fresh.id, forIdeaID: idea.id
            )
            thread = fresh
        }
        // §219：引用直写目标线程的待发状态（落点决定
        // 与引用写入同动作完成），不再经种子消费
        appState.pendingQuotes.sourceQuotesByThread[thread.id] =
            .idea(IdeaQuote(idea: idea))
        appState.router.drawerThreadSelection = thread.id
        appState.router.mainTabSwitchRequest = .chat
        dismiss()
    }

    private func fetchThread(_ id: UUID) -> ChatThread? {
        var descriptor = FetchDescriptor<ChatThread>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }
}
