import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 目标格（0.11.0 P4 转正；0.33.0 P2 改呈现形态）：列表
/// 照 Muse 目标行实测形态——状态分组（色点组头）＋扁平
/// 行（22pt 方形勾选框＝完成开关、标题、进展摘要、⋮
/// 菜单），里程碑进度条退出列表行、移详情头部；详情改
/// 「呈现页」（简报/里程碑/进展时间线/子目标/状态动作），
/// 编辑收进独立编辑 sheet。桥未连接/未开通如实露、零假
/// 数据；写动作全部走 GoalsStore 的回读确认口径。
/// 创建流（0.40.0 两步：选分类→表单；§238 改三步
/// 终局：选分类→介绍卡→开目标旁聊在对话里聊定，
/// GA-1/GA-2 定版）——空态整页与有目标时的底部创
/// 建段共用同一条流（分类组件
/// GoalCategoryRowsView 共用）；表单降为介绍卡上
/// 的次级入口「直接填写」，不删
/// §485（2026-11-24 全抄修复）：页头改兄弟页同款
/// 身份胶囊簇（资源库 identityHeader 同构）、撤自
/// 带工具栏孤悬＋钮与系统 largeTitle、页题改
/// ≈24pt 粗体档；创建入口收唯一＝列表底创建段
/// （点段进分类 sheet），段内七分类行摘除
private enum GoalCreateSheet: Identifiable {
    case quickAdd
    case categories
    case intro(GoalCategory)

    var id: String {
        switch self {
        case .quickAdd: return "quick-add"
        case .categories:
            return "categories"
        case .intro(let category):
            return "intro-\(category.rawValue)"
        }
    }
}

/// 目标页页题：与资源库页同档 `.largeTitle.weight(.bold)`。
struct GoalsPageTitle: View {
    var body: some View {
        Text("目标")
            .font(.pageTitle)
            .foregroundStyle(DesignTokens.primaryText)
    }
}

/// 折叠行把手字形：统一使用标准 SF Symbol `ellipsis`，与全 App 图标风格保持一致
struct GoalFoldHandleGlyph: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: FrameworkIcon.inlineGlyphSize, weight: .medium))
            .foregroundStyle(DesignTokens.tertiaryText)
    }
}

struct GoalsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    /// 台账 199：目标店走 AppState 共享单例（§259
    /// 先例补齐），与动态格同一份，不再私建
    private var store: GoalsStore {
        appState.sharedGoalsStore()
    }
    @State private var createSheet: GoalCreateSheet?
    @State private var selectedCategory: GoalCategory?
    @State private var expandedActive = false
    @State private var showCompletedGroup = false
    @State private var expandedCompleted = false
    @State private var openedGoalID: String?
    @State private var editTarget: BridgeGoal?
    @State private var deleteTarget: BridgeGoal?
    @State private var lastCompletedID: String?
    @State private var previousColumn: String?
    @State private var snapshotCache = GoalSnapshotCache()

    /// 身份簇点按进中枢（§498：ContentPageHeader 的
    /// onOpenHub 落点，与动态/点子同式——原 §485 小
    /// 胶囊在本页不可点，收编后同义补齐）
    @State private var showHub = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                switch store.loadState {
                case .loading:
                    ListSkeletonPlaceholder(rows: 5, showsAvatar: false)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, OneDayMetrics.pageGutter)
                case .notConnected(let message):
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
                case .failed(let message):
                    ContentUnavailableView {
                        Label("目标没读出来，可能是网络或服务暂时没响应", systemImage: "exclamationmark.triangle")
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top, spacing: 0) {
                identityHeader
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let id = lastCompletedID, let goal = store.goal(id: id), goal.status == .completed {
                    HStack {
                        Label(goal.title, systemImage: "checkmark.circle.fill")
                            .font(.subheadline)
                            .lineLimit(2)
                            .accessibilityLabel(Text("已完成：\(goal.title)"))
                        Spacer()
                        Button("撤销") { changeStatus(goal, restoreColumn: previousColumn) }
                            .disabled(store.actingIDs.contains(id))
                            .frame(minHeight: 44)
                        Button { lastCompletedID = nil } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("关闭提示")
                    }
                    .padding(.leading)
                    .background(.bar)
                }
            }
            .onChange(of: store.activeBoardSlug) { lastCompletedID = nil }
            .onChange(of: appState.accountGeneration) { lastCompletedID = nil }
            .background {
                ThemedPageBackground()
            }
            // §485：自带导航栏隐藏（页头簇自理，资源
            // 库同例）；详情页 push 后目的地各自的栏
            // 由目的地自理（GoalDetailView/Ungrou-
            // pedTasksView 均自带 navigationTitle）
            .toolbar(.hidden, for: .navigationBar)
            .task {
                // 任务与布局由 store 按同一看板一起加
                // 载；页面不再并行另拉一份布局（旧口径
                // 在看板未落定时按旧板拉、切板后无人
                // 加载新板布局）
                await loadGoalsForCurrentMode()
            }
            .onChange(of: appState.router.goalOpenRequest, initial: true) { _, id in
                guard let id else { return }
                openedGoalID = id
                appState.router.goalOpenRequest = nil
            }
            .navigationDestination(item: $openedGoalID) { id in
                GoalDetailView(store: store, goalID: id)
            }
            .sheet(item: $createSheet) { sheet in
                switch sheet {
                case .quickAdd:
                    GoalQuickAddView(store: store)

                case .categories:
                    GoalCategorySheetView { category in
                        createSheet = .intro(category)
                    }
                case .intro(let category):
                    GoalIntroView(
                        category: category,
                        onStart: { openGoalChat(category) }
                    )
                }
            }
            .sheet(item: $editTarget) { goal in
                GoalEditView(store: store, goalID: goal.id)
            }
            .confirmAlert(
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                title: "删除这个目标？",
                message: "将从当前目标列表删除这项记录。此操作无法撤销。",
                actionTitle: "删除"
            ) {
                if let goal = deleteTarget {
                    Task {
                        _ = await store.delete(
                            appState: appState, goalID: goal.id
                        )
                    }
                }
                deleteTarget = nil
            }
        }
        .fullscreenPopBridge()
    }

    private func loadGoalsForCurrentMode() async {
        if appState.isDemo {
            await store.load(appState: appState)
        } else {
            await store.loadIfNeeded(appState: appState)
        }
    }

    private func changeStatus(_ goal: BridgeGoal, restoreColumn: String? = nil) {
        let completing = goal.status != .completed
        let column = store.kanbanTask(id: goal.id)?.status
        let reversible = !store.isKanbanBacked || ["ready", "triage", "todo"].contains(column ?? "")
        let board = store.activeBoardSlug
        let owner = appState.accountGeneration
        Task {
            let saved = await store.setStatus(appState: appState, goalID: goal.id,
                                              status: completing ? .completed : .active, restoreColumn: restoreColumn)
            guard saved, owner == appState.accountGeneration, board == store.activeBoardSlug else { return }
            if completing { Haptics.success() }
            previousColumn = column
            lastCompletedID = completing && reversible ? goal.id : nil
        }
    }

    /// 开目标旁聊（GA-1/GA-2 终局，§238）：新建一条旁
    /// 聊线程（本地出生记录，与点子开旁聊同一条链），
    /// 目标创建引用直写其待发状态（§219 引用道：不代
    /// 发、不写草稿账），切聊天格。目标本体不在这里
    /// 建——在对话里聊定后由智能体经 goals_create 落
    /// 桥（source=chat），回目标页回读列表见它出现才
    /// 算落定，不在此假报已创建
    private func openGoalChat(_ category: GoalCategory) {
        let fresh = ChatThread()
        modelContext.insert(fresh)
        try? modelContext.save()
        appState.pendingQuotes.sourceQuotesByThread[fresh.id] =
            .goal(GoalQuote(category: category))
        appState.router.drawerThreadSelection = fresh.id
        appState.router.mainTabSwitchRequest = .chat
        createSheet = nil
    }

    /// 页头簇（§498 收编）：ContentPageHeader 共同簇
    /// 本体（与聊天基准/动态/点子/资源库同件同数），
    /// 取代 §485 的 IdentityAnchor 小横胶囊自写簇。
    /// 右侧不设圆钮：目标页无页级菜单动作，参照右
    /// 钮（···）功能单帧未验证（审计 §六），造空菜
    /// 单违僵尸禁令——§498 右位登记为空
    private var identityHeader: some View {
        ContentPageHeader(title: "目标", showHub: $showHub) {
            if store.isKanbanBacked && store.availableBoards.count > 1 {
                Menu {
                    ForEach(store.availableBoards, id: \.self) { board in
                        Button {
                            Haptics.selection()
                            Task {
                                await store.selectBoard(board, appState: appState)
                            }
                        } label: {
                            if board == store.activeBoardSlug {
                                Label(board, systemImage: "checkmark")
                            } else {
                                Text(board)
                            }
                        }
                    }
                } label: {
                    PageHeaderCircleGlyph(symbol: "rectangle.3.group")
                }
                .accessibilityLabel(L10n.string("切换看板"))
                .accessibilityValue(store.activeBoardSlug)
            }
            if !store.goals.isEmpty {
                Menu {
                    Button("添加待办", systemImage: "checklist") { createSheet = .quickAdd }
                    Button("和 AI 设定目标", systemImage: "bubble.left.and.bubble.right") { createSheet = .categories }
                } label: {
                    PageHeaderCircleGlyph(symbol: "plus")
                }
                .accessibilityLabel("创建目标")
            }
        }
    }

    @ViewBuilder
    private var readyContent: some View {
        ScrollViewReader { proxy in
            readyContentBody
                .onChange(of: appState.tabRetapTick) { _, _ in
                    guard appState.tabRetapTarget == .goals else { return }
                    Haptics.selection()
                    withAnimation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion)) {
                        proxy.scrollTo("goals-top", anchor: .top)
                    }
                }
        }
    }

    @ViewBuilder
    private var readyContentBody: some View {
        if store.goals.isEmpty {
            categoryCreateFlow
        } else {
            let organization = Dictionary(uniqueKeysWithValues: store.organizationRows.map { ($0.id, $0) })
            let categorized = store.goals.map { goal -> BridgeGoal in
                guard let row = organization[goal.id] else { return goal }
                let category = row.categoryIsExplicit ? row.category : (row.category ?? goal.category)
                return goal.withOrganization(parentId: row.parent, category: category)
            }
            let filtered = selectedCategory.map { category in categorized.filter { $0.category == category } } ?? categorized
            let groups = snapshotCache.snapshot(goals: filtered)
            ScrollView {
                LazyVStack(
                    alignment: .leading, spacing: OneDayMetrics.spacingL
                ) {
                    organizerLink
                        .id("goals-top")
                    layoutNotice
                    categoryFilters
                    if !groups.active.isEmpty {
                        goalGroup(
                            // §485：段名「进行中」→
                            // 「追踪」（照 Muse 参照
                            // 的动作命名，审计 D3/R4）
                            title: "追踪", completed: false,
                            goals: groups.active,
                            expanded: $expandedActive
                        )
                    }
                    if !groups.completed.isEmpty {
                        completedGroup(goals: groups.completed)
                    }
                    if !store.ungroupedTasks.isEmpty
                        || store.ungroupedNote != nil {
                        ungroupedEntryRow
                    }
                    if let liveUpdateError = store.liveUpdateError {
                        Text(liveUpdateError)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    if let notice = store.staleNoticeText {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.vertical, OneDayMetrics.spacingM)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .refreshable {
                await store.load(appState: appState)
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
        }
    }

    /// 无目标态整页＝分类创建流（0.40.0，规格第三章；
    /// §238 改三步终局）：「＋创建目标」标题行＋一句实
    /// 话说明＋七分类行；点一行先出该分类的介绍卡，
    /// 「开始吧」开目标旁聊在对话里聊定（GA-1/GA-2），
    /// 表单是介绍卡上的次级入口。普通空态（「暂无目
    /// 标」＋单个按钮）自 0.40.0 废弃
    private var categoryFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: OneDayMetrics.spacingS) {
                categoryChip("全部", selected: selectedCategory == nil) { selectedCategory = nil }
                ForEach(GoalCategory.creationOrder, id: \.self) { category in
                    categoryChip(category.title, selected: selectedCategory == category) {
                        selectedCategory = selectedCategory == category ? nil : category
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityLabel("按目标分类筛选")
    }

    private func categoryChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? DesignTokens.primaryText : DesignTokens.secondaryText)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(selected ? DesignTokens.tertiaryBackground : DesignTokens.pageBackground,
                            in: Capsule())
        }
        .buttonStyle(.odPressable)
    }

    private func setCategory(_ category: GoalCategory?, for goal: BridgeGoal) {
        // 唯一入口在 store：保存失败落行内提示
        // （notes 已在行下呈现），不再丢弃结果
        Task {
            _ = await store.setCategory(
                appState: appState, goalID: goal.id,
                category: category
            )
        }
    }

    /// 布局未同步明示：分类/排序读不到时如实说，
    /// 不拿推断值冒充已同步
    @ViewBuilder
    private var layoutNotice: some View {
        if !store.organizer.ready {
            Text(store.organizer.error
                ?? "清单布局正在同步，分类和排序稍后更新。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
    }

    private var organizerLink: some View {
        NavigationLink { GoalOrganizerView(store: store) } label: {
            Label("我的清单", systemImage: "folder").frame(minHeight: 44)
        }
    }

    private var categoryCreateFlow: some View {
        ScrollView {
            VStack(
                alignment: .leading, spacing: OneDayMetrics.spacingL
            ) {
                VStack(
                    alignment: .leading, spacing: OneDayMetrics.spacingS
                ) {
                    Text("创建目标")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                    Text("选择类别，在对话中设定目标。")
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                Button("添加待办", systemImage: "plus") { createSheet = .quickAdd }
                    .buttonStyle(.bordered)
                layoutNotice
                organizerLink
                GoalCategoryRowsView { category in
                    createSheet = .intro(category)
                }
            }
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.vertical, OneDayMetrics.spacingM)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .refreshable {
            await store.load(appState: appState)
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
    }

    /// 状态分组（照 Muse 行形态）：色点组头＋扁平行，
    /// 超过 4 条折叠为「显示另外N项」
    /// §485：组内距 spacingSM 12→spacingM 16——行
    /// pitch 合成口径（审计 §四.7：行高 ≈86＋组内
    /// 距 ≈16＝102±6；本实现行实高 83［标题行 24
    /// ＋gap 3＋摘要块 56］，组内距取审计的 16 合
    /// 成 99 落带内；已完成组同口径）
    private func goalGroup(
        title: String, completed: Bool, goals: [BridgeGoal],
        expanded: Binding<Bool>
    ) -> some View {
        let folded = GoalBoard.folded(goals, expanded: expanded.wrappedValue)
        return VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
            GoalGroupHeader(title: title, completed: completed)
            ForEach(folded.visible) { goal in
                GoalRowView(
                    store: store,
                    goal: goal,
                    summary: GoalBoard.summary(
                        for: goal, latestEntry: goal.latestEntry
                    ),
                    acting: store.actingIDs.contains(goal.id),
                    onToggleStatus: { changeStatus(goal) },
                    onEdit: { editTarget = goal },
                    onDelete: { deleteTarget = goal },
                    onSetCategory: { category in setCategory(category, for: goal) }
                )
                if let note = store.notes[goal.id] {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if folded.hiddenCount > 0 {
                Button {
                    withAnimation(MotionTokens.resolved(MotionTokens.sectionCollapse, reduceMotion: reduceMotion)) {
                        expanded.wrappedValue = true
                    }
                } label: {
                    Label {
                        Text("显示另外\(folded.hiddenCount)项")
                    } icon: {
                        GoalFoldHandleGlyph()
                    }
                    .font(.body)
                    .foregroundStyle(DesignTokens.secondaryText)
                }
                .buttonStyle(.odPressable)
            }
        }
    }

    /// 已完成组：默认收起，点头展开（组内同样 4 条折叠）
    /// §485：组内距同 goalGroup 改 spacingM（pitch
    /// 合成口径见 goalGroup 注）
    private func completedGroup(goals: [BridgeGoal]) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
            Button {
                withAnimation(MotionTokens.resolved(MotionTokens.sectionCollapse, reduceMotion: reduceMotion)) {
                    showCompletedGroup.toggle()
                }
            } label: {
                HStack(spacing: OneDayMetrics.spacingS) {
                    GoalGroupHeader(
                        title: "已完成", completed: true
                    )
                    Text("\(goals.count)")
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                    Spacer()
                    Image(systemName: showCompletedGroup
                          ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DesignTokens.tertiaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.odPressable)
            if showCompletedGroup {
                let folded = GoalBoard.folded(
                    goals, expanded: expandedCompleted
                )
                ForEach(folded.visible) { goal in
                    GoalRowView(
                        store: store,
                        goal: goal,
                        summary: GoalBoard.summary(
                            for: goal, latestEntry: goal.latestEntry
                        ),
                        acting: store.actingIDs.contains(goal.id),
                        onToggleStatus: { changeStatus(goal) },
                        onEdit: { editTarget = goal },
                        onDelete: { deleteTarget = goal },
                        onSetCategory: { category in setCategory(category, for: goal) }
                    )
                    if let note = store.notes[goal.id] {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.danger)
                            .frame(
                                maxWidth: .infinity, alignment: .leading
                            )
                    }
                }
                if folded.hiddenCount > 0 {
                    Button {
                        expandedCompleted = true
                    } label: {
                        Label {
                            Text("显示另外\(folded.hiddenCount)项")
                        } icon: {
                            GoalFoldHandleGlyph()
                        }
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .buttonStyle(.odPressable)
                }
            }
        }
    }

    /// 未归类任务入口行（§453，用户 2026-11-24 亲
    /// 点）：GD-2 整区（说明段＋逐条归组行）原占目标页
    /// 主体——Muse 目标页是干净的目标列表（追踪中＋已
    /// 完成折叠），归类杂务不占主体。整区移入独立管理
    /// 页 UngroupedTasksView，主体只留此一行入口（有
    /// 任务或有失败注记时才出现，口径同旧区）
    private var ungroupedEntryRow: some View {
        NavigationLink {
            UngroupedTasksView()
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                Image(systemName: "checklist")
                    .font(.body)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(width: 24)
                Text("未归类任务")
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText)
                if !store.ungroupedTasks.isEmpty {
                    Text("\(store.ungroupedTasks.count)")
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                Spacer()
                DisclosureChevron(
                    font: .system(size: FrameworkIcon.inlineGlyphSize, weight: .regular)
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel(
            "未归类任务，\(store.ungroupedTasks.count) 条"
        )
    }
}
