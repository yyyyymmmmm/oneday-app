import OneDayCore
import OneDayDesign
import SwiftUI

/// 枢纽页「活动」段＝工作台账（规格 work-ledger-
/// design-20261110.md §5.6：会话拼装活动流退役、段
/// 名保留）：按天分组的工作时间线——标题是「干了
/// 什么」、进行中条目带真转指示与秒级已耗时、页首
/// 「正在进行 N 件」、失败与取消留在原位不隐藏、失
/// 联条目停转明示。段消费 AppState 共享 LedgerStore
/// （§259，段内 .task 驱动加载与轮询）。
/// §217（2026-11-13 枢纽收段）：本段兼收三撤段的
/// 内容与入口——①任务：台账本有看板同源条目，下
/// 钻在台账详情里补「打开任务详情」（答题/证据/
/// 控制动作都在任务详情里），新建任务入口迁来页
/// 首菜单；②审核：只并记录（审批仍只在聊天界面，
/// §155 不变）——审批条目在台账详情里补记录原文、
/// 只读「查看改动」与「查看原对话」锚点；审批规
/// 则曾随收段暂住列表首节，§244 已归位设置页权限
/// 区（大厂九项⑦），本段只留记录、不再兼收设置面；
/// ③监测：变化事件由 LedgerStore 合成同形条目并
/// 入同流，点达监测详情（变化在详情内对号呈现、
/// 控制动作也在详情里），新建监测同入页首菜单。
/// 通知落点（审批聚焦/监测深链）也改由本段消费。
/// §434（2026-11-24）：本段正名为中枢「工作」格
/// （注册表 HubSegmentID.work）；原定时段并入本
/// 段作列表首个折叠节「预定任务」（HubCronSec-
/// tion 整段退役）；行距与图标盒按参照行解剖放
/// 开（pitch ≈70pt、图标盒 40）。
/// §477（2026-11-24 全抄）：删页首「正在进行」段
/// （计数行＋蓝色 ⊕ 新建菜单整行退役，进行中条目
/// 并入今天段以状态副题呈现）；段制收口为预定任
/// 务＋按天两类、段头统一 HubSectionHeader 令牌件
/// 且均可折叠；台账按会话聚合一行；行改圆盘 44＋
/// 标题 20 semibold＋副题人话摘要，右列只留一行
/// HH:MM（「最后确认」撤出列表归详情面）。
struct HubLedgerSection: View {
    /// 枢纽共享审批 store（规则区与台账详情的审批
    /// 补齐用，与聊天就地卡同源同数据）
    let hubStore: AgentHubStore
    /// 运行类条目下钻打开会话（宿主负责置位通道＋
    /// 必要的关页，与旧活动行同路）
    var onOpenSession: (String) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// §259 三店合一：台账/任务/监测三店由 AppState
    /// 持有单例，本段只消费——条目只从共享 Ledger-
    /// Store 一口出；任务/监测数据面与全 App 各面同
    /// 一份（本段新建/动作在他面即时同见），不再私
    /// 建互不相通的副本（段内 .task 加载序列不变）。
    /// 活动记录来自当前账号本机回执和可选的 Dashboard 插件。
    private var store: LedgerStore {
        appState.sharedLedgerStore()
    }
    private var kanbanStore: KanbanStore {
        appState.sharedKanbanStore()
    }
    private var monitorsStore: MonitorsStore {
        appState.sharedMonitorsStore()
    }
    /// 预定任务折叠节展开态（§434）：默认收起——对
    /// 参照大头态列表格「N 项预定任务」折叠行形态
    @State private var cronExpanded = false
    /// 按天段折叠态（§477）：段头统一可折叠，默认全
    /// 展开、收起的组名记在此集（组名＝LedgerDay-
    /// Group.title，与分组单源同键）
    @State private var collapsedDayTitles: Set<String> = []
    /// 已初始化折叠的标题集（防空快照锁死＋防重复折叠）：
    /// 记录已处理过的标题，每轮只对首次出现且非今天的标题
    /// 写折叠，绝不覆盖用户手动操作态
    @State private var initializedDayTitles: Set<String> = []
    /// 定时数据（§434 并格）：与原定时段同源——共
    /// 享 CronStore 单源（台账 198 收敛口径不变）
    private var cronStore: CronStore {
        appState.sharedCronStore()
    }
    private var cronTotalCount: Int {
        cronStore.hubGroups.reduce(0) { $0 + $1.items.count }
    }
    /// 通知落点聚焦的条目 id（审批＝appr:<记录 id>、
    /// 监测＝monitor-change:<变化 id>）：置位后滚
    /// 动定位＋行底色点亮，与原审核段聚焦同形态
    @State private var focusItemID: String?
    /// 派生快照缓存（第 3 项，照抄 FeedListSnapshot）
    @State private var snapshotCache = LedgerSnapshotCache()
    /// Muse：点行开半屏详情，不再 NavigationLink 推页
    @State private var selectedDetailItem: LedgerItem?

    var body: some View {
        Group {
            if !store.pendingTurns.isEmpty || !appState.sharedGoalsStore().awaitingReview.isEmpty {
                readyContent
            } else {
                switch store.loadState {
                case .loading:
                    ListSkeletonPlaceholder(rows: 5, showsAvatar: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, OneDayMetrics.hubGutter)
                case .unavailable(let message):
                    ContentUnavailableView {
                        Label("活动记录暂不可用", systemImage: "list.bullet")
                            .foregroundStyle(DesignTokens.pageText)
                    } description: {
                        Text(message ?? L10n.string("暂时无法读取 Hermes 会话，请稍后重试。"))
                            .foregroundStyle(DesignTokens.pageHint)
                    } actions: {
                        Button("重新检查") {
                            Task { await store.load(appState: appState) }
                        }
                        .buttonStyle(.bordered)
                        .tint(DesignTokens.accent)
                        .foregroundStyle(DesignTokens.pageText)
                    }
                case .failed(let message):
                    ContentUnavailableView {
                        Label("活动记录暂未同步", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(DesignTokens.pageText)
                    } description: {
                        Text(message)
                            .foregroundStyle(DesignTokens.pageHint)
                    } actions: {
                        Button("重试") {
                            Task { await store.load(appState: appState) }
                        }
                        .buttonStyle(.bordered)
                        .tint(DesignTokens.accent)
                        .foregroundStyle(DesignTokens.pageText)
                    }
                case .ready:
                    readyContent
                }
            }
        }
        .background(DesignTokens.pageBackground)
        .sheet(item: $selectedDetailItem) { item in
            NavigationStack {
                destination(for: item, chrome: .bottomSheet)
            }
            .tint(DesignTokens.accent)
            .presentationBackground(DesignTokens.pageBackground)
            .fullscreenPopBridge()
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
            .presentationCornerRadius(32)
        }
        .task(id: appState.accountGeneration) {
            // 名单与活动独立加载。监测来自同一份任务快照，不再重复取数。
            async let schedules: Void = cronStore.loadIfNeeded()
            await store.load(appState: appState)
            await kanbanStore.loadIfNeeded(appState: appState)
            await schedules
            guard !Task.isCancelled else { return }
            monitorsStore.installCronSnapshot(cronStore, appState: appState)
            consumeFocusFields()
            await store.runVisibleLoop(appState: appState)
        }
        .onChange(of: appState.router.hubApprovalFocusID) { _, id in
            if id != nil { consumeFocusFields() }
        }
        .onChange(of: appState.router.monitorDeepLink?.changeID) { _, id in
            if id != nil { consumeFocusFields() }
        }
        .task(id: cronExpanded ? cronStore.jobsRevision : nil) {
            if cronExpanded { await cronStore.loadLastRunsIfNeeded() }
        }
    }

    /// 通知落点聚焦消费（§123 置位—消费—清零同式）：
    /// 审批聚焦字段换算成台账条目 id 后清零；监测深
    /// 链带变化 id 时按 id 契约（LedgerMonitorChange）
    /// 换算成台账条目 id——monitorDeepLink 本体不清
    /// 零（监测详情页还要靠它对号推变化详情，与原监
    /// 测段口径同），只在目标监测已不存在时按旧段口
    /// 径清掉防陈年链复活
    private func consumeFocusFields() {
        if let id = appState.router.hubApprovalFocusID {
            focusItemID = "appr:\(id)"
            appState.router.hubApprovalFocusID = nil
        }
        if let deepLink = appState.router.monitorDeepLink {
            if monitorsStore.monitor(id: deepLink.monitorID) == nil,
               monitorsStore.loadState == .ready {
                appState.router.monitorDeepLink = nil
            } else if let changeID = deepLink.changeID {
                focusItemID = LedgerMonitorChange.itemID(
                    changeID: changeID
                )
            }
        }
    }

    // MARK: - 就绪态

    @ViewBuilder
    private var readyContent: some View {
        VStack(spacing: 0) {
            if let syncIssue = store.syncIssue {
                banner(
                    icon: "arrow.clockwise",
                    text: L10n.string("活动记录暂未同步"),
                    detail: syncIssue
                )
            }
            ledgerList
        }
    }

    private var ledgerSnapshot: LedgerListSnapshot {
        snapshotCache.snapshot(
            items: store.allItems,
            now: Date(timeIntervalSince1970: store.serverNow)
        )
    }

    /// 原生 List 的行背景独立于列表背景；空白和加载时都透出同一张主题页底。
    private func statusRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.footnote)
            .foregroundStyle(DesignTokens.pageHint)
            .tint(DesignTokens.pageHint)
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
            .listRowBackground(Color.clear)
    }

    private var ledgerList: some View {
        let snapshot = ledgerSnapshot
        let pending = store.pendingTurns
        let goals = appState.sharedGoalsStore()
        let reviews = goals.awaitingReview
        return ScrollViewReader { proxy in
            List {
                if !reviews.isEmpty {
                    Section {
                        ForEach(reviews) { goal in
                            NavigationLink {
                                GoalDetailView(store: goals, goalID: goal.id)
                            } label: {
                                Label(goal.title, systemImage: "checklist")
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.pageText)
                                    .lineLimit(2)
                                    .frame(minHeight: OneDayMetrics.minTapTarget)
                            }
                            .listRowBackground(Color.clear)
                            .listRowInsets(rowInsets)
                        }
                    } header: {
                        Text("待验收")
                            .foregroundStyle(DesignTokens.pageHint)
                    }
                }
                if !pending.isEmpty {
                    Section {
                        ForEach(pending) { request in
                            Button {
                                onOpenSession(request.entry.sessionID)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(request.action.title)
                                            .font(.rowTitleL)
                                            .foregroundStyle(DesignTokens.pageText)
                                        Text(ServerSession.contentSummaryTitle(request.entry.userText ?? "")
                                             ?? L10n.string("打开对话处理"))
                                            .font(.rowSubtitle)
                                            .foregroundStyle(DesignTokens.pageHint)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.forward")
                                        .foregroundStyle(DesignTokens.pageHint)
                                        .accessibilityHidden(true)
                                }
                                .frame(minHeight: OneDayMetrics.minTapTarget)
                                .padding(.vertical, OneDayMetrics.spacingSM)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("打开对话处理")
                            .listRowInsets(rowInsets)
                            .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text("待处理").foregroundStyle(DesignTokens.pageHint)
                    }
                }
                // §502 改版：预定任务为一级分类，与按天
                // 分组同级——计数行即分类标题，不再叠一
                // 层静态 header；空/加载态保留原行
                if cronStore.hasLoaded, !cronStore.hubGroups.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: $cronExpanded) {
                            ForEach(cronStore.hubGroups, id: \.kind) { group in
                                ForEach(group.items) { item in
                                    NavigationLink {
                                        CronJobDetailView(job: item.job)
                                    } label: {
                                        CronOverviewRow(item: item)
                                    }
                                    .listRowInsets(rowInsets)
                                    .listRowBackground(Color.clear)
                                }
                            }
                            NavigationLink {
                                List(cronStore.hubGroups.flatMap(\.items)) { item in
                                    NavigationLink { CronJobDetailView(job: item.job) }
                                        label: { CronOverviewRow(item: item) }
                                        .listRowBackground(Color.clear)
                                }
                                .scrollContentBackground(.hidden)
                                .background { ThemedPageBackground() }
                                .tint(DesignTokens.accent)
                                .navigationTitle("预定任务")
                            } label: {
                                Text("查看所有预定任务")
                                    .foregroundStyle(DesignTokens.accent)
                                    .frame(maxWidth: .infinity)
                            }
                            .listRowBackground(Color.clear)
                        } label: {
                            sectionTitle(L10n.format("%lld 项预定任务", cronTotalCount))
                                .accessibilityIdentifier("hub.cron.loaded")
                        }
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                        .listRowBackground(Color.clear)
                    }
                } else if !cronStore.loadFailed {
                    if cronStore.hasLoaded {
                        statusRow { Text("暂无预定任务") }
                            .accessibilityIdentifier("hub.cron.loaded")
                    } else {
                        statusRow { ProgressView() }
                            .accessibilityIdentifier("hub.cron.loading")
                    }
                }
                if cronStore.loadFailed {
                    statusRow {
                        Button {
                            Task { await cronStore.refresh() }
                        } label: {
                            HStack {
                                Text(cronStore.hasLoaded
                                     ? L10n.string("预定任务暂未更新")
                                     : L10n.string("预定任务加载失败"))
                                Spacer()
                                Text("重试")
                            }
                        }
                        .disabled(cronStore.isLoading)
                    }
                }
                // §502 改版：按天分段为一级分类，与预定
                // 任务同级——每组自成 Section，不再包在
                // 「活动记录」一节之下；今天默认展开、
                // 其余默认折叠（初始化见 initializeCollapsedDays）
                if store.activityScope == .local, !snapshot.daySections.isEmpty, store.syncIssue == nil {
                    statusRow { Text("仅显示本机记录的活动") }
                        .accessibilityIdentifier("hub.activity.deviceScope")
                }
                if snapshot.daySections.isEmpty && pending.isEmpty {
                    switch store.loadState {
                    case .ready:
                        if let emptyMessage = store.emptyActivityMessage {
                            statusRow { Text(emptyMessage) }
                                .accessibilityIdentifier("hub.activity.empty")
                        }
                    case .loading:
                        statusRow { ProgressView() }
                    case .failed(let message):
                        statusRow { Text(message) }
                    case .unavailable(let message):
                        statusRow { Text(message ?? L10n.string("活动记录暂不可用")) }
                    }
                }
                ForEach(snapshot.daySections) { section in
                    Section {
                        DisclosureGroup(
                            isExpanded: dayExpandedBinding(for: section.title)
                        ) {
                            ForEach(section.sessionGroups) { sessionGroup in
                                Button {
                                    Haptics.selection()
                                    selectedDetailItem =
                                        sessionGroup.representative
                                } label: {
                                    ledgerRow(sessionGroup)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("hub.activity.row")
                                .id(sessionGroup.representative.id)
                                .listRowInsets(rowInsets)
                                .listRowBackground(
                                    sessionGroup.members.contains {
                                        $0.id == focusItemID
                                    }
                                        ? DesignTokens.selectionSurface
                                        : Color.clear
                                )
                            }
                        } label: {
                            sectionTitle(section.title)
                        }
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                        .listRowBackground(Color.clear)
                    }
                }
                if store.nativeCursor != nil {
                    Button("载入更早的活动") {
                        Task { await store.loadMore(appState: appState) }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .tint(DesignTokens.accent)
            .scrollContentBackground(.hidden)
            .background(DesignTokens.pageBackground)
            .refreshable {
                async let updateReviews: Void = goals.load(appState: appState)
                await cronStore.refresh()
                await updateReviews
                await store.load(appState: appState)
                if hubStore.hasLocalApprovalSource {
                    await hubStore.loadApproval(force: true)
                }
            }
            // 通知落点聚焦滚动（§123/§217）：焦点置位
            // 时一次、条目落位（首拉/轮询合并）后再试
            // ——目标不在流里（已滚出窗口）时静默落空，
            // 不假装定位（与原审核段聚焦同口径）
            .onChange(of: focusItemID) { _, id in
                scrollToFocus(proxy, id: id)
            }
            .onChange(of: store.allItems) { _, _ in
                scrollToFocus(proxy, id: focusItemID)
            }
            .onAppear {
                initializeCollapsedDays(snapshot: snapshot)
            }
            .onChange(of: snapshot.daySections) { _, _ in
                initializeCollapsedDays(snapshot: snapshot)
            }
        }
    }

    /// 行下钻分发（§217）：监测条目（服务端直供
    /// kind=monitor）的「详情」就是监测详情本体（变
    /// 化对号、控制动作都在那里），不走台账详情读
    /// 面；其余条目一律台账详情（任务/审批的补齐在
    /// 详情内续行）
    @ViewBuilder
    private func destination(
        for item: LedgerItem,
        chrome: LedgerDetailChrome = .pushed
    ) -> some View {
        if let step = store.eventStep(for: item) {
            ActivityStepDetailView(record: step, onClose: { selectedDetailItem = nil })
        } else if item.origin == "activity_files" {
            VStack(alignment: .leading, spacing: 12) {
                Text(item.title).font(.headline)
                if let names = item.summary { Text(names).foregroundStyle(DesignTokens.pageHint) }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .foregroundStyle(DesignTokens.pageText)
            .background(DesignTokens.pageBackground)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { selectedDetailItem = nil } } }
        } else if item.link?.kind == "monitor",
           let monitorID = item.link?.targetId {
            MonitorDetailView(
                store: monitorsStore, monitorID: monitorID,
                onClose: { selectedDetailItem = nil }
            )
        } else {
            LedgerDetailView(
                store: store, item: item,
                hubStore: hubStore, kanbanStore: kanbanStore,
                onOpenSession: { sessionID in
                    selectedDetailItem = nil
                    onOpenSession(sessionID)
                },
                chrome: chrome
            )
        }
    }

    private func scrollToFocus(
        _ proxy: ScrollViewProxy, id: String?
    ) {
        guard let id else { return }
        // 第 3 项：直接从快照索引 O(1) 查代表行 id
        guard let targetID = ledgerSnapshot.representativeIDByMemberID[id]
        else { return }
        withAnimation(
            MotionTokens.resolved(
                MotionTokens.systemDefault, reduceMotion: reduceMotion
            )
        ) {
            proxy.scrollTo(targetID, anchor: .center)
        }
    }

    // MARK: - 段头（第 3 项：原生 Section + DisclosureGroup）

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(
                size: OneDayMetrics.hubTitleSize,
                weight: .semibold
            ))
            .foregroundStyle(DesignTokens.pageText)
            .lineLimit(1)
            .padding(.vertical, OneDayMetrics.spacingXS)
    }

    /// 初始化按天折叠态（§502 修订）：每轮只对首次出现且非
    /// 今天的标题写折叠，绝不覆盖用户手动操作态——「今天」是
    /// 本地化标题（L10n.string("今天")），与 FeedBoard.groupTitle
    /// 同源。修法解决两症：①首轮快照为空（冷启动 allItems 尚
    /// 空、或后续加载才补条目）时 hasInitializedCollapse 即被
    /// 锁 true，后到非今天组默认展开；②午夜滚动「今天」变「昨
    /// 天」同样漏折。改记「已初始化标题集」，onChange 每轮只
    /// 对首次出现且非今天的标题写折叠，首轮空快照不锁死
    private func initializeCollapsedDays(snapshot: LedgerListSnapshot) {
        let todayTitle = L10n.string("今天", locale: AppLocale.uiLocale)
        for section in snapshot.daySections {
            // 只处理首次出现的标题
            guard !initializedDayTitles.contains(section.title) else { continue }
            // 标记为已处理
            initializedDayTitles.insert(section.title)
            // 非今天的标题默认折叠（用户未手动操作过的情况下）
            if section.title != todayTitle,
               !collapsedDayTitles.contains(section.title) {
                collapsedDayTitles.insert(section.title)
            }
        }
    }

    private func dayExpandedBinding(for title: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedDayTitles.contains(title) },
            set: { expanded in
                if expanded {
                    collapsedDayTitles.remove(title)
                } else {
                    collapsedDayTitles.insert(title)
                }
            }
        )
    }

    /// 列表行边距（§477：中枢局部 16，段头与数据行
    /// 同一条左缘线）
    private var rowInsets: EdgeInsets {
        EdgeInsets(
            top: 0, leading: OneDayMetrics.hubGutter,
            bottom: 0, trailing: OneDayMetrics.hubGutter
        )
    }

    // MARK: - 行

    /// 会话聚合行（对位 Muse Activity）：左圆盘 + 右三行
    /// 文案栈——①标题 ②内容摘要 ③时刻（时刻在标题块
    /// 下方左对齐，不再右挂 HH:MM）。详情面 rowParts
    /// 单源不动。
    private func ledgerRow(_ group: LedgerSessionGroup) -> some View {
        let item = group.representative
        let displayTitle = item.titleHuman ?? item.title
        return HStack(alignment: .top, spacing: OneDayMetrics.spacingSM) {
            iconBox(item)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(displayTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.pageText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                bodyLine(group)
                Text(rowTime(item))
                    .font(.meta)
                    .monospacedDigit()
                    .foregroundStyle(DesignTokens.pageHint)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, OneDayMetrics.spacingSM)
        .contentShape(Rectangle())
        .opacity(item.status == .cancelled ? 0.55 : 1)
        .accessibilityElement(children: .combine)
    }

    /// 内容行（中段）：优先服务端 summary；活跃态每秒
    /// 刷新已耗时，列表本体不整表重绘。
    @ViewBuilder
    private func bodyLine(_ group: LedgerSessionGroup) -> some View {
        let item = group.representative
        if item.status.isActive {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(
                    bodyText(
                        group,
                        serverNow: store.displayServerNow(
                            at: context.date
                        )
                    )
                )
                .font(.rowSubtitle)
                .foregroundStyle(DesignTokens.pageHint)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(bodyText(group, serverNow: store.serverNow))
                .font(.rowSubtitle)
                .foregroundStyle(
                    item.status == .stale
                        ? DesignTokens.danger : DesignTokens.pageHint
                )
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 内容人话：summary 优先；否则 [共 N 次 ·] 状态
    /// [· 已运行/已等] [· 工具 N 次]——时刻单独在第三行。
    private func bodyText(
        _ group: LedgerSessionGroup, serverNow: Double
    ) -> String {
        let item = group.representative
        if let summary = item.summary, !summary.isEmpty {
            return summary
        }
        let parts = LedgerBoard.rowParts(
            for: item, serverNow: serverNow
        )
        var segments: [String] = []
        if group.count > 1 {
            segments.append(
                L10n.format("共 %lld 次运行", group.count)
            )
        }
        var status = parts.subtitle
        if item.status.isActive, let elapsed = parts.trailing {
            status += " · " + (
                item.status == .running
                    ? L10n.format("已运行 %@", elapsed)
                    : L10n.format("已等 %@", elapsed)
            )
        }
        segments.append(status)
        if let toolCalls = item.toolCalls, toolCalls > 0 {
            segments.append(
                L10n.format("工具调用 %lld 次", toolCalls)
            )
        }
        return segments.joined(separator: " · ")
    }

    /// 第三行时刻：终态取结束时刻、活跃态取开始时刻
    private func rowTime(_ item: LedgerItem) -> String {
        let epoch = item.status.isActive
            ? item.startedAt
            : (item.endedAt ?? item.startedAt)
        return LedgerClock.time(epoch)
    }

    /// 活动行图标盘（对齐 Muse / OpenBot Activity）：
    /// 底盘按状态取色；盘心是动作类型 glyph；进行中
    /// ＝弧线真转（不是裸 ProgressView 顶替整盘）；
    /// 完成＝绿色实心勾；失败／待审／失联各有状态
    /// 主符。Reduce Motion 时停转动画、改静态弧。
    private func iconBox(_ item: LedgerItem) -> some View {
        ZStack {
            Circle()
                .fill(diskTint(item))
            diskContent(item)
        }
        .frame(width: 44, height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(iconAccessibilityLabel(item))
    }

    @ViewBuilder
    private func diskContent(_ item: LedgerItem) -> some View {
        if item.origin.hasPrefix("activity_") {
            Image(systemName: item.origin == "activity_search" ? "magnifyingglass" :
                    (item.origin == "activity_files" ? "doc.on.doc" : "person.2"))
                .modifier(ActivityIconMotion(running: item.status == .running))
                .foregroundStyle(iconTint(item))
        } else if item.kind == .monitor {
            Image(systemName: "eye.fill")
                .modifier(ActivityIconMotion(running: item.status == .running))
                .font(DesignTokens.listRowTitle.weight(.semibold))
                .foregroundStyle(iconTint(item))
        } else {
            switch item.status {
            case .running:
                if let step = store.receipts[item.id]?.currentStep {
                    Image(systemName: ToolCardClassifier.category(forToolName: step.toolName).symbol)
                        .modifier(ActivityIconMotion(running: true))
                        .foregroundStyle(DesignTokens.accent)
                } else {
                    runningGlyph(item)
                }
            case .completed:
                // Muse / 审核段同款：完成＝绿勾；进行中仍走 runningGlyph
                Image(systemName: "checkmark.circle.fill")
                    .font(DesignTokens.sectionTitle.weight(.semibold))
                    .foregroundStyle(DesignTokens.successText)
                    .symbolRenderingMode(.hierarchical)
            case .failed:
                Image(systemName: glyph(item.kind))
                    .font(DesignTokens.bodyText.weight(.semibold))
                    .foregroundStyle(DesignTokens.danger)
            case .blockedApproval:
                Image(systemName: "exclamationmark.shield.fill")
                    .font(DesignTokens.cardTitle.weight(.semibold))
                    .foregroundStyle(DesignTokens.warning)
            case .stale:
                Image(systemName: "wifi.slash")
                    .font(DesignTokens.bodyText.weight(.semibold))
                    .foregroundStyle(DesignTokens.settingsHint)
            case .queued:
                ZStack(alignment: .bottomTrailing) {
                    Image(systemName: glyph(item.kind))
                        .font(DesignTokens.bodyText.weight(.semibold))
                        .foregroundStyle(DesignTokens.settingsText.opacity(0.72))
                    Circle()
                        .fill(DesignTokens.settingsHint)
                        .frame(width: 8, height: 8)
                        .offset(x: 2, y: 2)
                }
            case .cancelled:
                Image(systemName: "minus.circle.fill")
                    .font(DesignTokens.sectionTitle.weight(.semibold))
                    .foregroundStyle(DesignTokens.settingsHint)
                    .symbolRenderingMode(.hierarchical)
            case .other:
                Image(systemName: glyph(item.kind))
                    .font(DesignTokens.bodyText.weight(.semibold))
                    .foregroundStyle(DesignTokens.settingsText.opacity(0.72))
            }
        }
    }

    /// 进行中：类型符浅底 + GPU 驱动主色弧线旋转（零主线程 30fps TimelineView 刷新）
    private func runningGlyph(_ item: LedgerItem) -> some View {
        ZStack {
            Image(systemName: glyph(item.kind))
                .font(DesignTokens.calloutText.weight(.semibold))
                .foregroundStyle(DesignTokens.accent.opacity(0.55))
            RunningArcSpinnerView(reduceMotion: reduceMotion || scenePhase != .active)
        }
    }

    private func glyph(_ kind: LedgerKind) -> String {
        switch kind {
        case .run: return "bubble.left.fill"
        case .kanban: return "checklist"
        case .job: return "clock.fill"
        case .approval: return "checkmark.shield.fill"
        case .device: return "iphone"
        case .monitor: return "eye.fill"
        case .other: return "doc.text.fill"
        }
    }

    private func iconTint(_ item: LedgerItem) -> Color {
        switch item.status {
        case .completed: return DesignTokens.successText
        case .failed: return DesignTokens.danger
        default: return DesignTokens.settingsHint
        }
    }

    private func diskTint(_ item: LedgerItem) -> Color {
        switch item.status {
        case .completed: return DesignTokens.successSurface
        case .failed: return DesignTokens.dangerSurface
        case .running, .blockedApproval, .stale, .cancelled, .queued, .other:
            return DesignTokens.settingsSurface
        }
    }

    private func iconAccessibilityLabel(_ item: LedgerItem) -> String {
        switch item.status {
        case .running: return L10n.string("进行中")
        case .completed: return L10n.string("已完成")
        case .failed: return L10n.string("失败")
        case .blockedApproval: return L10n.string("待确认")
        case .stale: return L10n.string("失联")
        case .queued: return L10n.string("排队中")
        case .cancelled: return L10n.string("已取消")
        case .other: return L10n.string("活动")
        }
    }

    // MARK: - 横幅（与任务段同形态）

    private func banner(
        icon: String, text: String, detail: String?
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Image(systemName: icon)
                .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text(text)
                    .font(.subheadline.weight(.semibold))
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.settingsHint)
                }
            }
            Spacer()
        }
        .foregroundStyle(DesignTokens.settingsText)
        .padding(.horizontal, OneDayMetrics.hubGutter)
        .padding(.vertical, OneDayMetrics.spacingS)
        .background(DesignTokens.settingsSurface)
    }
}

/// GPU Render Server 驱动的旋转进度弧（替代 30fps TimelineView）
private struct RunningArcSpinnerView: View {
    let reduceMotion: Bool
    @State private var spinning = false

    var body: some View {
        Circle()
            .trim(from: 0.08, to: 0.78)
            .stroke(
                DesignTokens.accent,
                style: StrokeStyle(lineWidth: 2.4, lineCap: .round)
            )
            .frame(width: 28, height: 28)
            .rotationEffect(.degrees(spinning ? 270 : -90))
            .animation(
                reduceMotion
                    ? nil
                    : .linear(duration: 1.1).repeatForever(autoreverses: false),
                value: spinning
            )
            .onAppear {
                guard !reduceMotion, !spinning else { return }
                spinning = true
            }
            .onChange(of: reduceMotion) { _, newValue in
                spinning = !newValue
            }
    }
}
