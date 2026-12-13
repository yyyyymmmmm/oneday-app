import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 消息记录。已读只更新阅读状态，历史记录仍可回看。
/// 待处理事项由中枢展示，系统提醒偏好在设置中管理。
struct NotificationsView: View {
    let store: OverviewBridgeStore
    var onOpenUpdate: ((SettingsRoute) -> Void)? = nil
    let onOpen: (NotificationDestination) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    /// 锚点解析的本地索引来源（§165/§166 合裁）：审
    /// 批回执先查本机锚定条目/会话绑定，命中走原对
    /// 话落点、未命中回 §123 枢纽落点
    @Environment(\.modelContext) private var modelContext


    /// 筛选档（全部/未读）：纯本页呈现态，不落盘
    @State private var filter: NotificationDetail.Filter = .all
    /// 相对时间的新鲜度时钟：开页期间每 60 秒重算
    /// 一次，不许停留半小时还显旧「刚刚」（S7，沿旧版）
    @State private var now = Date()
    /// 「全部已读」部分失败的提示开关（S10 三段式
    /// 文案在 alert 内一次说清，沿旧版）
    @State private var markAllFailed = false
    @State private var updateDestination: SettingsRoute?
    @State private var editingNotifications = false
    @State private var stagedRemoval: [String] = []
    @State private var removalScope = ""

    private var messages: [OverviewNotification] {
        let pendingDeletion = Set(stagedRemoval)
        return store.historyNotifications.filter { !pendingDeletion.contains($0.id) }
    }

    private var unreadCount: Int {
        messages.filter { !$0.read }.count
    }

    private var visibleItems: [OverviewNotification] {
        NotificationDetail.filtered(messages, filter: filter)
    }

    private var groups: [NotificationDayGroup] {
        NotificationGrouping.groups(
            notifications: visibleItems, now: now
        )
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                content
                if !stagedRemoval.isEmpty {
                    SpringSwipeUndoBar(title: "通知已删除") {
                        withAnimation(reduceMotion ? nil : SpringSwipeMotion.fold) {
                            stagedRemoval = []
                        }
                    }
                }
                if store.receiptsNeedSync { Text("更改已保存在本机，等待同步").font(.footnote) }
            }
            .background(DesignTokens.pageBackground)
            .navigationTitle("消息记录")
            .navigationDestination(item: $updateDestination) { route in
                switch route {
                case .quickDeploy: QuickDeployView()
                case .serverDetail: ServerDetailView()
                default: EmptyView()
                }
            }
            .onChange(of: appState.accountGeneration) { _, _ in updateDestination = nil }
            .task(id: stagedRemoval) {
                guard !stagedRemoval.isEmpty else { return }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                commitRemoval()
            }
            .onDisappear { commitRemoval() }
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if unreadCount > 0 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("全部已读") {
                            Haptics.success()
                            Task {
                                let ok = await store.markAllRead(
                                    appState: appState
                                )
                                if !ok { markAllFailed = true }
                            }
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !appState.isDemo && (editingNotifications || !visibleItems.isEmpty) {
                        Button(L10n.string(editingNotifications ? "完成" : "编辑")) {
                            editingNotifications.toggle()
                        }
                    }
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(DesignTokens.listRowDetail.weight(.semibold))
                    }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("hub.messages.close")
                }
            }
            .task {
                if !store.notificationsLoaded || store.notificationsFailed {
                    await store.loadNotifications(appState: appState)
                }
            }
            .onReceive(
                Timer.publish(every: 60, on: .main, in: .common)
                    .autoconnect()
            ) { tick in
                now = tick
            }
            .blurScaleAlert(Text("没有全部标上已读"), isPresented: $markAllFailed) {
                Button("知道了", role: .cancel) {}
            } message: {
                Text("有几条通知的已读状态还没同步成功，下拉刷新后再确认一次。")
            }
        }
        .fullscreenPopBridge()
        .presentationDragIndicator(.visible)
    }

    // MARK: - 顶部筛选与状态条（原生导航栏承接标题与关闭）

    private func stageRemoval(_ ids: [String]) {
        commitRemoval()
        removalScope = ServerStorageScope.shared.activeHash
        stagedRemoval = ids
    }

    private func commitRemoval() {
        let ids = stagedRemoval, scope = removalScope
        stagedRemoval = []
        guard !ids.isEmpty else { return }
        Task { @MainActor in
            guard scope == ServerStorageScope.shared.activeHash else { return }
            await store.remove(appState: appState, ids: ids)
        }
    }

    @ViewBuilder
    private var header: some View {
        if !messages.isEmpty {
            filterBar
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.top, OneDayMetrics.spacingXS)
                .padding(.bottom, OneDayMetrics.spacingS)
        }
    }

    private var filterBar: some View {
        Picker("筛选", selection: $filter) {
            Text(
                L10n.format("全部 %lld", messages.count)
            )
            .tag(NotificationDetail.Filter.all)
            Text(L10n.format("未读 %lld", unreadCount))
                .tag(NotificationDetail.Filter.unread)
        }
        .pickerStyle(.segmented)
        .odSensoryFeedback(.selection, trigger: filter)
    }

    // MARK: - 内容面（四态：骨架/失败/空/列表）

    @ViewBuilder
    private var content: some View {
        if !store.notificationsLoaded && messages.isEmpty {
            skeleton
        } else if store.notificationsFailed && messages.isEmpty {
            ContentUnavailableView {
                Label("暂时联系不上", systemImage: "bell.slash")
            } description: {
                Text("通知暂时读不到。请检查服务器连接，或稍后重试。")
            } actions: {
                Button("重新加载") {
                    Task {
                        await store.loadNotifications(appState: appState)
                    }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if messages.isEmpty {
            ContentUnavailableView(
                "暂无消息",
                systemImage: "tray",
                description: Text("服务更新、主动消息和反馈回复会保留在这里。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleItems.isEmpty {
            ContentUnavailableView {
                Label("没有未读通知", systemImage: "tray")
            } actions: {
                Button("查看全部通知") {
                    filter = .all
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            notificationList
        }
    }

    /// 加载骨架（原型同款行数与行形）：图标砖＋三行
    /// 线，全走 selectionFill 静默面、无假文案；真数
    /// 据到达即整面替换（状态由 store.notifications-
    /// Loaded 驱动，不编造进度）
    private var skeleton: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingL) {
            ForEach(0..<4, id: \.self) { _ in
                HStack(
                    alignment: .top,
                    spacing: OneDayMetrics.spacingSM
                ) {
                    RoundedRectangle(
                        cornerRadius: OneDayMetrics.radiusTile,
                        style: .continuous
                    )
                    .fill(DesignTokens.cardSurface)
                    .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                        Capsule().fill(DesignTokens.cardSurface)
                            .frame(height: 12)
                        Capsule().fill(DesignTokens.cardSurface)
                            .frame(height: 12)
                            .padding(.trailing, OneDayMetrics.spacingXL)
                        Capsule().fill(DesignTokens.cardSurface)
                            .frame(width: 90, height: 9)
                    }
                }
            }
            Spacer()
        }
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .padding(.top, OneDayMetrics.spacingM)
        .accessibilityLabel("正在加载")
    }

    private var notificationList: some View {
        List {
            ForEach(groups) { group in
                Section {
                    if editingNotifications {
                        ForEach(group.items) { item in
                            HStack {
                                Text(item.title)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button(role: .destructive) {
                                    stageRemoval([item.id])
                                } label: {
                                    Text("删除")
                                        .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("删除通知，\(item.title)")
                            }
                            .listRowBackground(DesignTokens.rowBackground)
                        }
                    } else {
                        ForEach(NotificationIntakePolicy.rows(items: group.items)) { row in
                            notificationRow(row)
                                .listRowBackground(DesignTokens.rowBackground)
                        }
                    }
                } header: {
                    SettingsSectionHeader(group.title)
                }
            }
            if store.historyNotifications.count
                >= ReportCardHistory.retentionLimit {
                Section {
                    Text("仅保留近期通知记录")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .listRowSeparator(.hidden)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(OneDayMetrics.spacingM)
        .scrollContentBackground(.hidden)
        .refreshable {
            await store.loadNotifications(appState: appState)
        }
    }

    // MARK: - 列表行

    /// 版本提醒直达对应设置。其他消息依旧先查看详情，再由用户决定是否跳转。
    @ViewBuilder
    private func notificationLink<Label: View>(
        _ row: NotificationIntakePolicy.Row, @ViewBuilder label: () -> Label
    ) -> some View {
        let item = row.lead
        if let route = store.updateRoute(for: item) {
            Button {
                let owner = appState.accountGeneration
                Task { @MainActor in
                    guard appState.accountGeneration == owner, store.updateRoute(for: item) == route else { return }
                    await store.markRead(appState: appState, id: item.id)
                    guard appState.accountGeneration == owner else { return }
                    if let onOpenUpdate { onOpenUpdate(route) }
                    else { updateDestination = route }
                }
            } label: {
                HStack {
                    label()
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DesignTokens.tertiaryText)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("notification." + item.kind)
        } else {
            NavigationLink {
                if row.isAggregate {
                    List(row.items) { entry in
                        NavigationLink(entry.title) {
                            NotificationDetailView(store: store, item: entry, destination: destination(for: entry), onOpen: onOpen)
                        }
                    }.navigationTitle("消息记录")
                } else {
                    NotificationDetailView(store: store, item: item, destination: destination(for: item), onOpen: onOpen)
                }
            } label: { label() }
        }
    }

    private func notificationRow(
        _ row: NotificationIntakePolicy.Row
    ) -> some View {
        let item = row.lead
        let presentation = NotificationSummary.presentation(
            kind: item.kind, title: item.title, body: item.body
        )
        return notificationLink(row) {
            HStack(
                alignment: .top,
                spacing: OneDayMetrics.spacingSM
            ) {
                iconTile(item)
                VStack(
                    alignment: .leading,
                    spacing: OneDayMetrics.spacingXS

                ) {
                    Text(item.title)
                        .font(row.hasUnread
                            ? .rowTitleL.weight(.semibold)
                            : .rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                    if !presentation.summary.isEmpty {
                        Text(presentation.summary)
                            .font(.rowSubtitle)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(2)
                    }
                    metaLine(row)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel(
            row.hasUnread ? L10n.format("未读，%@", item.title) : item.title
        )
        .springSwipeActions(trailing: [
            .archive(row.isAggregate ? "本组已读" : "标已读", systemImage: "envelope.open",
                     doneTitle: "已读", isEnabled: row.hasUnread) {
                Task {
                    for entry in row.items where !entry.read {
                        await store.markRead(appState: appState, id: entry.id)
                    }
                }
            },
            .destructive(row.isAggregate ? "删除本组" : "删除", doneTitle: "已删除",
                         isEnabled: !appState.isDemo) { stageRemoval(row.items.map(\.id)) }
        ])
        .listRowInsets(EdgeInsets(
            top: OneDayMetrics.spacingSM,
            leading: OneDayMetrics.pageGutter,
            bottom: OneDayMetrics.spacingSM,
            trailing: OneDayMetrics.pageGutter
        ))
        // 分隔整行贯通（宪法 §3）：引导归零、发丝线
        // 自左缘起（沿旧版落法）
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    /// 列表与详情共用同一类目符号，未读由标题、圆点和朗读标签表达。
    private func iconTile(
        _ item: OverviewNotification
    ) -> some View {
        NotificationGlyph(item: item, size: 36)
            .accessibilityHidden(true)
    }

    /// 元信息行：未读蓝点（5pt，只此一处未读点——旧
    /// 版左列点已随行形态收编）＋相对时间＋「· 类别」
    private func metaLine(
        _ row: NotificationIntakePolicy.Row
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingXS) {
            if row.hasUnread {
                Circle()
                    .fill(DesignTokens.accent)
                    .frame(width: 5, height: 5)
                    .accessibilityHidden(true)
            }
            Text(metaText(row))
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .monospacedDigit()
        }
    }

    /// 元信息文案：相对时间＋类别词（类别走 Core 单
    /// 源——旧版只给监测加「· 监测」、裁决不加的口径
    /// 随原型收编为全类带类别）。createdAt 解析不了
    /// 原样呈现（不编造时间，沿旧版）
    private func metaText(
        _ row: NotificationIntakePolicy.Row
    ) -> String {
        let item = row.lead
        let time: String
        if let date = NotificationGrouping.parseCreatedAt(item.createdAt) {
            time = DisplayDate.relative(date, now: now)
        } else {
            time = item.createdAt
        }
        var text = time + " · "
            + NotificationDetail.categoryName(for: item)
        // 聚合行计数申报（§454）：行面以最新一条为
        // 准，组内总数在元信息行如实给出
        if row.isAggregate {
            text += L10n.format(" · 共 %lld 条", row.items.count)
        }
        return text
    }

    // MARK: - 落点（详情页消费，跳转机制单一来源）

    /// 条目落点（§123＋§166 合裁）：审批回执先查本
    /// 机锚（§165 ApprovalNotificationRouting——已
    /// 物化条目/锚会话线程），未命中回落 §123
    /// resolve——出入点只此一处
    private func destination(
        for item: OverviewNotification
    ) -> NotificationDestination {
        guard item.isDecisionReceipt,
              let refId = item.refId, !refId.isEmpty
        else {
            return NotificationDestination.resolve(item)
        }
        let hubStore = appState.sharedHubStore()
        // §259：已决账读 store 单源合成面，View 不自拼
        let decided = hubStore.decidedRecords
        guard let record = decided.first(where: { $0.id == refId })
        else {
            return NotificationDestination.resolve(item)
        }
        let threads = (try? modelContext.fetch(
            FetchDescriptor<ChatThread>()
        )) ?? []
        var threadIDByKey: [String: UUID] = [:]
        var entryIDByKey: [String: UUID] = [:]
        var bySession: [String: UUID] = [:]
        for thread in threads {
            if let sessionID = thread.serverSessionID,
               !sessionID.isEmpty {
                bySession[sessionID] = thread.id
            }
            for entry in thread.entries {
                if let key = entry.approvalKey {
                    threadIDByKey[key] = thread.id
                    entryIDByKey[key] = entry.id
                }
            }
        }
        let target = ApprovalAnchorNavigation.target(
            subsystem: record.subsystem, recordID: refId,
            anchorSessionID: record.anchor?.sessionId,
            threadIDByServerSessionID: bySession,
            materialized: ApprovalAnchorNavigation.MaterializedIndex(
                threadIDByKey: threadIDByKey,
                entryIDByKey: entryIDByKey
            )
        )
        return ApprovalNotificationRouting.destination(
            notification: item, anchorTarget: target
        )
    }

}

/// 通知详情页（§166，原型 detail 面）：面板内导航栈
/// 推入。大符号砖＋标题（detailTitle）＋时间·类别＋
/// 结果标签＋人话正文＋「涉及的变更」清单＋审批固
/// 定提示＋落点按钮＋「技术记录」折叠置页底。
///
/// 进页即标已读由列表侧 .task 承接（行点按时数据
/// 已在手）；本页只读呈现，不持有第二份状态——条
/// 目以 id 回 store 取最新一份（标已读后 read 翻真、
/// 呈现随之收敛），取不到（刷新被清）回落进页快照。
private struct NotificationDetailView: View {
    let store: OverviewBridgeStore
    let item: OverviewNotification
    let destination: NotificationDestination
    let onOpen: (NotificationDestination) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @State private var technicalExpanded = false

    /// 最新一份条目（历史面优先、快照兜底）：§241
    /// 后已读记录可能只在存档里，详情取数须认历史面
    private var current: OverviewNotification {
        store.historyNotifications.first(where: { $0.id == item.id })
            ?? item
    }

    /// 锚点命中申报（§166 合裁）：落点为锚点两档
    /// （approvalAnchor/approvalThread）时按钮走
    /// 「返回关联会话」文案（Core destinationLabel
    /// 既备），其余落点恒 false
    private var hasAnchorRoute: Bool {
        switch destination {
        case .approvalAnchor, .approvalThread: return true
        default: return false
        }
    }

    var body: some View {
        let current = current
        let presentation = NotificationSummary.presentation(
            kind: current.kind, title: current.title, body: current.body
        )
        let lines = NotificationDetail.changeLines(for: current)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                detailSymbol(current)
                    .padding(.bottom, OneDayMetrics.spacingSM)
                Text(current.title)
                    .font(.detailTitle)
                    .foregroundStyle(DesignTokens.primaryText)
                Text(timeLine(current))
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .padding(.top, OneDayMetrics.spacingXS)
                if let outcome = NotificationDetail.outcome(for: current) {
                    outcomeChip(outcome)
                        .padding(.top, OneDayMetrics.spacingSM)
                }
                if current.kind == "feedback_reply" {
                    if let ticket = current.refId {
                        Text(verbatim: ticket).font(.caption)
                        if let entry = FeedbackHistoryStore.load().first(where: { $0.ticketID == ticket }) {
                            sectionLabel(L10n.string("你的反馈"))
                            Text(verbatim: entry.resendMessage ?? entry.excerpt)
                        }
                    }
                    sectionLabel(L10n.string("团队回复"))
                    Text(verbatim: current.body).textSelection(.enabled)
                } else if !presentation.summary.isEmpty {
                    Text(presentation.summary)
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .padding(.top, OneDayMetrics.spacingM)
                }
                if !lines.isEmpty {
                    sectionLabel(
                        NotificationDetail.changeSectionTitle(for: current)
                    )
                    changeBox(lines)
                }
                if let note = NotificationDetail.approvalNote(for: current) {
                    approvalNote(note)
                }
                if let label = NotificationDetail.destinationLabel(
                    destination: destination,
                    hasAnchorRoute: hasAnchorRoute
                ) {
                    destinationButton(label)
                        .padding(.top, OneDayMetrics.spacingSM)
                }
                if let raw = presentation.rawDetail {
                    technicalRecord(raw)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.top, OneDayMetrics.spacingM)
            .padding(.bottom, OneDayMetrics.spacingXL)
        }
        .background(DesignTokens.pageBackground)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { Text("通知详情").font(.headline) }
        }
        .task {
            // 点行即标已读：进页触发（行点按与本页推
            // 入同拍）；已记者 store 侧自然跳过
            if !item.read {
                await store.markRead(appState: appState, id: item.id)
            }
        }
    }

    /// 大符号砖：48pt、radiusPreview；着色与列表砖同
    /// 源同档（按 kind 与结果），字形 22pt
    private func detailSymbol(
        _ item: OverviewNotification
    ) -> some View {
        NotificationGlyph(item: item, size: 44)
            .accessibilityHidden(true)
    }

    /// 时间行：相对时间＋「· 类别」（与列表元信息同
    /// 源同口径；解析不了原样呈现）
    private func timeLine(_ item: OverviewNotification) -> String {
        let time: String
        if let date = NotificationGrouping.parseCreatedAt(item.createdAt) {
            time = DisplayDate.relative(date, now: Date())
        } else {
            time = item.createdAt
        }
        return time + " · " + NotificationDetail.categoryName(for: item)
    }

    /// 结果标签 chip：强调弱面＋强调字＋对勾（已批
    /// 准/已恢复/已完成）或叉（已被驳回）
    private func outcomeChip(
        _ outcome: NotificationDetail.Outcome
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingXS) {
            Image(systemName: outcome == .rejected ? "xmark" : "checkmark")
                .font(.system(size: FrameworkIcon.tinyGlyphSize, weight: .semibold))
                .accessibilityHidden(true)
            Text(outcome.label())
                .font(.footnote.weight(.medium))
        }
        .foregroundStyle(DesignTokens.accent)
        .padding(.horizontal, OneDayMetrics.spacingS)
        .padding(.vertical, OneDayMetrics.spacingXS)
        .background(DesignTokens.cardSurface, in: Capsule())
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.sectionLabel)
            .foregroundStyle(DesignTokens.secondaryText)
            .padding(.top, OneDayMetrics.spacingL)
            .padding(.bottom, OneDayMetrics.spacingS)
    }

    /// 变更清单：fieldFill 底＋radiusCard；行＝doc 符
    /// 号＋名/标识两行＋描述右列（描述为空不显，是
    /// 多技能归属不确凿时的如实留空）
    private func changeBox(
        _ lines: [NotificationDetail.ChangeLine]
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.element.id) {
                index, line in
                if index > 0 {
                    Divider()
                }
                HStack(
                    alignment: .top,
                    spacing: OneDayMetrics.spacingSM
                ) {
                    Image(systemName: "doc.text")
                        .font(.system(size: FrameworkIcon.composerGlyphSize))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .accessibilityHidden(true)
                        .padding(.top, OneDayMetrics.spacingMicro)
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                        Text(line.name)
                            .font(.rowSubtitle.weight(.medium))
                            .foregroundStyle(DesignTokens.primaryText)
                        if let identifier = line.identifier {
                            Text(identifier)
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    Spacer(minLength: OneDayMetrics.spacingS)
                    if !line.changeDescription.isEmpty {
                        Text(line.changeDescription)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .padding(OneDayMetrics.spacingSM)
            }
        }
        .background(DesignTokens.fieldFill, in: RoundedRectangle(
            cornerRadius: OneDayMetrics.radiusCard,
            style: .continuous
        ))
    }

    /// 审批固定提示：info 符号＋小字两行（文案走
    /// Core 单源，逐字口径见 NotificationDetail）
    private func approvalNote(_ note: String) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Image(systemName: "info.circle")
                .font(.system(size: FrameworkIcon.composerGlyphSize))
                .foregroundStyle(DesignTokens.tertiaryText)
                .accessibilityHidden(true)
                .padding(.top, 1)
            Text(note)
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .padding(.top, OneDayMetrics.spacingM)
    }

    /// 落点按钮：fieldFill 行钮（落点符号＋文案＋右
    /// 箭头）；点按＝关面板走既有分发（openDestin-
    /// ation 在父视图，同一入口）。符号按落点类取：
    /// 审批＝文档、原对话＝链接、监测＝波形
    private func destinationButton(_ label: String) -> some View {
        Button {
            onOpen(destination)
        } label: {
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: destinationSymbol)
                    .font(.system(size: FrameworkIcon.composerGlyphSize))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .accessibilityHidden(true)
                Text(label)
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
                DisclosureChevron(font: .system(size: FrameworkIcon.miniGlyphSize, weight: .regular))
            }
            .padding(OneDayMetrics.spacingSM)
            .frame(minHeight: OneDayMetrics.minTapTarget)
            .background(DesignTokens.fieldFill, in: RoundedRectangle(
                cornerRadius: OneDayMetrics.radiusCard,
                style: .continuous
            ))
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
    }

    private var destinationSymbol: String {
        switch NotificationDetail.iconKind(for: item) {
        case .decision: return "doc.text"
        case .monitor: return "waveform.path.ecg"
        case .task: return "link"
        case .feed: return "newspaper"
        case .failure: return "exclamationmark.triangle"
        case .other: return "arrow.up.right"
        }
    }

    /// 技术记录折叠（页底）：上发丝线分区；展开显
    /// rawDetail 等宽小字（机器原文只在此处出现——
    /// 行内「原始记录」展开已收编至此）
    private func technicalRecord(_ raw: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
                .padding(.top, OneDayMetrics.spacingL)
            Button {
                withAnimation(
                    MotionTokens.resolved(
                        MotionTokens.swap, reduceMotion: reduceMotion
                    )
                ) { technicalExpanded.toggle() }
            } label: {
                HStack {
                    Text("技术记录")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                    Spacer()
                    Image(systemName: technicalExpanded
                        ? "chevron.up" : "chevron.down")
                        .font(.system(size: FrameworkIcon.tinyGlyphSize, weight: .regular))
                        .foregroundStyle(DesignTokens.tertiaryText)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: OneDayMetrics.minTapTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.odPressable)
            if technicalExpanded {
                Text(raw)
                    .font(.footnote)
                    .monospaced()
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(OneDayMetrics.spacingSM)
                    .background(DesignTokens.fieldFill, in: RoundedRectangle(
                        cornerRadius: OneDayMetrics.radiusCard,
                        style: .continuous
                    ))
            }
        }
    }
}

private struct NotificationGlyph: View {
    let item: OverviewNotification
    let size: CGFloat

    var body: some View {
        let symbol = switch NotificationDetail.iconKind(for: item) {
        case .decision: "checkmark.shield"
        case .monitor: "waveform.path.ecg"
        case .task: "checklist"
        case .feed: "newspaper"
        case .failure: "exclamationmark.triangle"
        case .other: "bell"
        }
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.body.weight(.medium))
            .foregroundStyle(DesignTokens.primaryText)
            .frame(width: size, height: size)
            .background(DesignTokens.tertiaryBackground, in: RoundedRectangle(cornerRadius: size / 3))
    }
}
