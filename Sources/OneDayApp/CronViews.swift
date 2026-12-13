import OneDayDesign
import OneDayCore
import SwiftUI

/// 任务与模板的读取、保存反馈均置于透明行，和中枢内的空状态共用页底颜色。
enum CronStatusRow: View {
    case loading(LocalizedStringKey)
    case error(String)

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: OneDayMetrics.spacingS) {
            switch self {
            case let .loading(title):
                ProgressView()
                    .tint(DesignTokens.pageHint)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.pageHint)
            case let .error(message):
                Image(systemName: "exclamationmark.circle")
                    .foregroundStyle(DesignTokens.danger)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.pageText)
            }
        }
    }
}

/// 定时任务页（智能体格，IA v3 §5.2）：任务列表＋新建，
/// 点入详情做暂停/恢复/立即触发/编辑/删除与运行记录。
/// 接口口径：POST /api/cron/jobs（schedule 传字符串）、
/// PUT …/{id} {"updates": {…}}、POST …/pause|resume|trigger、
/// GET …/runs（运行记录与会话同构）。
struct CronJobsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface

    @State private var showCreate = false
    @State private var showBlueprints = false
    @State private var toast: AppToast?
    @State private var swipeDeleteJob: CronJob?
    @State private var searchText = ""
    @State private var activeTab: CronTab = .all

    private enum CronTab: String, CaseIterable, Identifiable {
        case all = "全部"
        case running = "运行中"
        case paused = "已暂停"
        var id: String { rawValue }
    }

    /// 名单走共享 CronStore（台账 198 收敛·普查
    /// R4/D2）：与枢纽定时段、状态页摘录同一份取数
    /// 与缓存，本页不再自拉自存
    private var store: CronStore { appState.sharedCronStore() }
    private var jobs: [CronJob] { store.userJobs }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredJobs: [CronJob] {
        let base: [CronJob]
        switch activeTab {
        case .all: base = jobs
        case .running: base = jobs.filter(\.enabled)
        case .paused: base = jobs.filter { !$0.enabled }
        }
        guard !trimmedQuery.isEmpty else { return base }
        return base.filter {
            $0.title.lowercased().contains(trimmedQuery)
                || $0.scheduleText.lowercased().contains(trimmedQuery)
        }
    }

    var body: some View {
        List {
            if !store.hasLoaded, let errorMessage = store.errorMessage {
                Section {
                    CronStatusRow.error(errorMessage)
                    Button("重新加载") { Task { await store.refresh() } }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                }
                .listRowBackground(Color.clear)
            } else if !store.hasLoaded {
                Section {
                    CronStatusRow.loading("正在加载…")
                }
                .listRowBackground(Color.clear)
            } else {
                if let liveUpdateError = store.liveUpdateError {
                    Section {
                        CronStatusRow.error(liveUpdateError)
                    }
                    .listRowBackground(Color.clear)
                }
                searchAndTabsSection

                if jobs.isEmpty {
                    Section {
                        SettingsEmptyStateCard(
                            symbol: "clock.arrow.2.circlepath",
                            title: L10n.string("还没有定时任务"),
                            message: L10n.string("点右上角 + 新建，或从模板快速创建。"),
                            actionTitle: L10n.string("新建任务")
                        ) {
                            showCreate = true
                        }
                    }
                    .listRowBackground(settingsRowSurface)
                } else if filteredJobs.isEmpty {
                    Section {
                        Text(trimmedQuery.isEmpty ? "此分组暂无任务。" : "没有匹配的定时任务。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.settingsHint)
                            .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    }
                    .settingsSectionRows(settingsRowSurface)
                } else {
                    Section {
                        ForEach(filteredJobs) { job in
                            jobRow(job)
                        }
                    } header: {
                        SettingsSectionHeader(
                            activeTab == .all ? "任务" : activeTab.rawValue
                        )
                    }
                    .settingsSectionRows(settingsRowSurface)
                }
            }

        }
        .pageSelectionMotion(activeTab)
        .settingsListLayout()
        .tint(DesignTokens.accent)
        .searchable(text: $searchText, prompt: Text("搜索定时任务"))
        .navigationTitle("定时任务")
        .modifier(SettingsDetailTitle())
        .appToast($toast)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    CronRelationGraphView()
                } label: {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                }
                .accessibilityLabel("关系图")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    NavigationLink("外部事件") { WebhooksView() }
                    NavigationLink("钩子") { OpsHooksView() }
                    Divider()
                    Button {
                        showCreate = true
                    } label: {
                        Label("新建任务", systemImage: "plus")
                    }
                    Button {
                        showBlueprints = true
                    } label: {
                        Label("从模板创建", systemImage: "doc.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新建定时任务")
            }
        }
        .sheet(isPresented: $showCreate) {
            CronJobFormView(job: nil) {
                Task { await store.refreshAfterChange() }
            }
        }
        .sheet(isPresented: $showBlueprints) {
            CronBlueprintPickerView {
                Task { await store.refreshAfterChange() }
            }
            .presentationDetents([.large])
        }
        .confirmAlert(
            isPresented: Binding(
                get: { swipeDeleteJob != nil },
                set: { if !$0 { swipeDeleteJob = nil } }
            ),
            title: "删除这个定时任务？",
            message: "任务与计划将被删除，运行记录保留在服务端。此操作无法撤销。",
            actionTitle: "删除"
        ) {
            if let job = swipeDeleteJob {
                Task { await swipeDelete(job) }
            }
            swipeDeleteJob = nil
        }
        .refreshable { await store.refresh() }
        .task { await store.loadIfNeeded() }
        .onAppear {
            if appState.router.cronCreateRequested {
                appState.router.cronCreateRequested = false
                showCreate = true
            }
        }
    }

    private var searchAndTabsSection: some View {
        HubChoiceBar(
            label: "任务筛选", selection: $activeTab,
            choices: CronTab.allCases.map { ($0, LocalizedStringKey($0.rawValue)) }
        )
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
    }

    private func jobRow(_ job: CronJob) -> some View {
        NavigationLink {
            CronJobDetailView(job: job)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title).font(.body).foregroundStyle(DesignTokens.settingsText)
                if job.enabled, let next = AdminFormat.iso(job.nextRunAt) {
                    Text(L10n.format("下次 %@", AdminFormat.short(next))).font(.subheadline).foregroundStyle(DesignTokens.settingsHint)
                } else {
                    Text("暂无下次运行时间").font(.subheadline).foregroundStyle(DesignTokens.settingsHint)
                }
            }
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .springSwipeActions(trailing: [
            SpringSwipeAction("立即触发", systemImage: "bolt.fill", doneTitle: "已触发") {
                Task { await swipeTrigger(job) }
            },
            SpringSwipeAction(
                job.enabled ? "暂停" : "恢复",
                systemImage: job.enabled ? "pause.fill" : "play.fill",
                tint: DesignTokens.warningText,
                doneTitle: job.enabled ? "已暂停" : "已恢复"
            ) {
                Task { await swipeTogglePause(job) }
            },
            // 删除走二次确认：不涨满，回弹后弹确认
            .destructive { swipeDeleteJob = job },
        ])
    }

    private func swipeTogglePause(_ job: CronJob) async {
        do {
            try await appState.performAdmin { client, config in
                if job.enabled {
                    try await client.pauseCronJob(config: config, id: job.id)
                } else {
                    try await client.resumeCronJob(config: config, id: job.id)
                }
            }
            await store.refreshAfterChange()
            toast = .info(L10n.format(job.enabled ? "已暂停「%@」" : "已恢复「%@」", job.title))
        } catch {
            // 回执不明先回读名单定性（审计 9d 同
            // 族）：开关已翻到目标值就是已生效，不
            // 许冒充失败
            if ReceiptAmbiguity.isAmbiguous(error) {
                await store.refreshAfterChange()
                if store.loadFailed {
                    toast = .error(L10n.string("操作回执未确认，名单也没刷新出来，请下拉刷新核对。"))
                } else if let fresh = store.jobs.first(where: { $0.id == job.id }) {
                    toast = fresh.enabled != job.enabled
                        ? .info(L10n.format(job.enabled ? "已暂停「%@」" : "已恢复「%@」", job.title))
                        : .error(
                            (error as? HermesError)?.userMessage
                                ?? L10n.string("操作失败，请稍后再试。")
                        )
                } else {
                    toast = .error(L10n.string("操作回执未确认，请下拉刷新核对。"))
                }
            } else {
                toast = .error(
                    (error as? HermesError)?.userMessage ?? L10n.string("操作失败，请稍后再试。")
                )
            }
        }
    }

    private func swipeTrigger(_ job: CronJob) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.triggerCronJob(config: config, id: job.id)
            }
            await store.refreshAfterChange()
            toast = .info(L10n.format("已触发「%@」", job.title))
        } catch {
            // 触发回执不明：回读 lastRunAt 变了即证
            // 明这一轮真跑过，按已触发收尾
            if ReceiptAmbiguity.isAmbiguous(error) {
                await store.refreshAfterChange()
                if store.loadFailed {
                    toast = .error(L10n.string("触发回执未确认，名单也没刷新出来，请下拉刷新核对。"))
                } else if let fresh = store.jobs.first(where: { $0.id == job.id }),
                          fresh.lastRunAt != job.lastRunAt {
                    toast = .info(L10n.format("已触发「%@」", job.title))
                } else {
                    toast = .error(
                        (error as? HermesError)?.userMessage
                            ?? L10n.string("触发失败，请稍后再试。")
                    )
                }
            } else {
                toast = .error(
                    (error as? HermesError)?.userMessage ?? L10n.string("触发失败，请稍后再试。")
                )
            }
        }
    }

    private func swipeDelete(_ job: CronJob) async {
        swipeDeleteJob = nil
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteCronJob(config: config, id: job.id)
            }
            await store.refreshAfterChange()
            toast = .info(L10n.format("已删除「%@」", job.title))
        } catch {
            // 删除回执不明：回读名单里已消失即已删
            if ReceiptAmbiguity.isAmbiguous(error) {
                await store.refreshAfterChange()
                if store.loadFailed {
                    toast = .error(L10n.string("删除回执未确认，名单也没刷新出来，请下拉刷新核对。"))
                } else if !store.jobs.contains(where: { $0.id == job.id }) {
                    toast = .info(L10n.format("已删除「%@」", job.title))
                } else {
                    toast = .error(
                        (error as? HermesError)?.userMessage
                            ?? L10n.string("删除失败，请稍后再试。")
                    )
                }
            } else {
                toast = .error(
                    (error as? HermesError)?.userMessage ?? L10n.string("删除失败，请稍后再试。")
                )
            }
        }
    }

}

/// 任务详情：信息、动作（暂停/恢复/触发/编辑/删除）、运行记录。
struct CronJobDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.dismiss) private var dismiss

    @State private var current: CronJob
    @State private var runs: [ServerSession] = []
    @State private var runsError: String?
    @State private var toast: AppToast?
    @State private var isTriggering = false
    @State private var showEdit = false
    @State private var showDeleteConfirm = false
    /// 错误原文折叠态（§123 N2）：正文位只显摘要，
    /// 全文收进「原始信息（排障用）」折叠、默认收起
    @State private var showErrorRaw = false

    init(job: CronJob) {
        _current = State(initialValue: job)
    }

    var body: some View {
        List {
            summaryGroup
            actionsGroup
            runsGroup
            if hasDetailRows {
                infoGroup
            }
            webhookTriggerGroup
            dangerGroup
        }
        .settingsListLayout()
        .tint(DesignTokens.accent)
        .navigationTitle(current.title)
        .navigationBarTitleDisplayMode(.inline)
        .appToast($toast)
        .task { await loadRuns() }
        .sheet(isPresented: $showEdit) {
            CronJobFormView(job: current) {
                // 编辑页已核对并更新共享名单。
                applyCurrentJob()
            }
        }
        .confirmAlert(
            isPresented: $showDeleteConfirm,
            title: "删除这个定时任务？",
            message: "任务与它的计划将被删除，运行记录保留在服务端会话里。此操作无法撤销。",
            actionTitle: "删除"
        ) {
            Task { await deleteJob() }
        }
    }

    /// 附则（卡 15）：状态/计划/下次运行升摘要卡置顶
    /// （键值行走 KeyValueRow，台账 198 收敛 S5）
    private var summaryGroup: some View {
        Section {
            keyValueRow("状态", value: L10n.string(current.enabled ? "启用" : "已暂停"))
            keyValueRow("计划", value: current.scheduleText)
            if let next = AdminFormat.iso(current.nextRunAt) {
                keyValueRow("下次运行", value: AdminFormat.short(next))
            }
        } header: {
            SettingsSectionHeader("任务")
        }
        .settingsSectionRows(settingsRowSurface)
    }

    /// 详情组有行才渲染（前三行升摘要卡后，空组不留壳）
    private var hasDetailRows: Bool {
        current.lastRunAt != nil
            || (current.deliver?.isEmpty == false)
            || (current.model?.isEmpty == false)
            || (current.prompt?.isEmpty == false)
            || (current.lastError?.isEmpty == false)
    }

    /// 详情组块集（台账 198 收敛 S5）：原实现每块以
    /// GroupDivider 开头——首块在位时卡顶悬一条发丝
    /// 线；改块集枚举＋索引分隔（与 CronJobsView 组
    /// 内同式），线只出现在块间。键值块走 KeyValueRow
    private enum InfoBlock {
        case keyValue(label: String, value: String)
        case prompt(String)
        case error(String)
    }

    private var infoBlocks: [InfoBlock] {
        var blocks: [InfoBlock] = []
        if let last = AdminFormat.iso(current.lastRunAt) {
            blocks.append(.keyValue(label: "上次运行", value: AdminFormat.short(last)))
        }
        // §123（N2）：投递目标走值域译名，原始
        // deliver 值（origin/local/平台:会话 id）不上行面
        if let deliverText = CronPresentation.deliverLabel(current.deliver) {
            blocks.append(.keyValue(label: "投递到", value: deliverText))
        }
        if let model = current.model, !model.isEmpty {
            // 0.4.0（审计 §3.3 #7）：只读行走显示名
            // 映射，未知 id 回落原文
            blocks.append(.keyValue(
                label: "模型",
                value: ModelDisplayNames.displayName(for: model) ?? model
            ))
        }
        if let prompt = current.prompt, !prompt.isEmpty {
            blocks.append(.prompt(prompt))
        }
        if let error = current.lastError, !error.isEmpty {
            blocks.append(.error(error))
        }
        return blocks
    }

    private var infoGroup: some View {
        Section {
            ForEach(Array(infoBlocks.enumerated()), id: \.offset) { _, block in
                infoBlockView(block)
            }
        } header: {
            SettingsSectionHeader("详情")
        }
        .settingsSectionRows(settingsRowSurface)
    }

    @ViewBuilder
    private func infoBlockView(_ block: InfoBlock) -> some View {
        switch block {
        case let .keyValue(label, value):
            keyValueRow(label, value: value)
        case let .prompt(prompt):
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                Text("指令")
                    .font(.callout)
                    .foregroundStyle(DesignTokens.settingsHint)
                Text(prompt)
                    .font(.callout)
                    .foregroundStyle(DesignTokens.settingsText)
            }
            .padding(.vertical, OneDayMetrics.spacingSM)
            .frame(maxWidth: .infinity, alignment: .leading)
        case let .error(error):
            // §123（N2）：错误正文位只留摘要（原文
            // 第一行限长，Core CronPresentation），
            // 全文进折叠——长堆栈不再整段直铺主区
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingXS
            ) {
                HStack(
                    alignment: .top,
                    spacing: OneDayMetrics.spacingS
                ) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: FrameworkIcon.composerGlyphSize))
                        .foregroundStyle(DesignTokens.danger)
                        .accessibilityHidden(true)
                    Text(CronPresentation.errorSummary(error))
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.settingsText)
                }
                Button {
                    showErrorRaw.toggle()
                } label: {
                    HStack(
                        spacing: OneDayMetrics.spacingXS
                    ) {
                        Text("原始信息（排障用）")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.settingsHint)
                        Image(
                            systemName: showErrorRaw
                                ? "chevron.up" : "chevron.down"
                        )
                        .font(.system(size: FrameworkIcon.badgeGlyphSize, weight: .regular))
                        .foregroundStyle(DesignTokens.settingsHint)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
                if showErrorRaw {
                    Text(error)
                        .font(.footnote)
                        .monospaced()
                        .foregroundStyle(DesignTokens.settingsHint)
                        .textSelection(.enabled)
                }
            }
            .padding(.vertical, OneDayMetrics.spacingSM)
            .frame(maxWidth: .infinity, alignment: .leading)
}
    }

    private var actionsGroup: some View {
        Section {
            actionRow(
                title: current.enabled ? "暂停" : "恢复",
                icon: current.enabled ? "pause.circle" : "play.circle"
            ) {
                Task { await togglePause() }
            }
            actionRow(
                title: isTriggering ? "触发中（等任务跑完）…" : "立即触发一次",
                icon: "play.circle"
            ) {
                Task { await trigger() }
            }
            .disabled(isTriggering)
            actionRow(title: "取消当前运行", icon: "stop.circle") {
                Task { await cancelRunning() }
            }
            actionRow(title: "编辑", icon: "pencil.circle") {
                showEdit = true
            }
        } header: {
            SettingsSectionHeader("动作")
        }
        .settingsSectionRows(settingsRowSurface)
    }

    private var webhookTriggerGroup: some View {
        let base = appState.config?.baseString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? "https://your-hermes-host"
        let webhookURL = "\(base)/api/cron/jobs/\(current.id)/trigger"
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("Webhook 触发地址（POST）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.settingsHint)
                Text(webhookURL)
                    .font(DesignTokens.codeCaption)
                    .foregroundStyle(DesignTokens.settingsText)
                    .textSelection(.enabled)
            }
            .padding(.vertical, 4)

            Button {
                UIPasteboard.general.string = "curl -X POST \"\(webhookURL)\" -H \"Authorization: Bearer <YOUR_API_KEY>\""
                Haptics.success()
                toast = .info(L10n.string("已复制 Webhook 触发 curl 命令到剪贴板。"))
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "link.badge.plus", color: DesignTokens.accent)
                    Text("复制 Webhook 触发命令（curl）")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.accent)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .buttonStyle(.odPressable)
        } header: {
            SettingsSectionHeader("Webhook 触发器")
        } footer: {
            Text("支持从 GitHub Actions、飞书机器人或监控告警通过 HTTP POST 远程触发本任务。")
                .font(.caption)
                .foregroundStyle(DesignTokens.pageHint)
        }
        .settingsSectionRows(settingsRowSurface)
    }

    private var runsGroup: some View {
        Section {
            if runs.isEmpty {
                Text(runsError ?? L10n.string("还没有运行记录"))
                    .font(.callout)
                    .foregroundStyle(DesignTokens.settingsHint)
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            ForEach(Array(runs.enumerated()), id: \.element.id) { _, run in
                runRow(run)
            }
        } header: {
            SettingsSectionHeader("运行记录")
        }
        .settingsSectionRows(settingsRowSurface)
    }

    private func runRow(_ run: ServerSession) -> some View {
        // 0.4.0（§3.4）：运行记录点按改道聊天页续聊（运行
        // 记录本体即服务端会话），不再进只读详情页
        Button {
            appState.router.pendingChatSessionID = run.id
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                    Text(AdminFormat.short(run.startedDate))
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.settingsText)
                    Text(runSubtitle(run))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.settingsHint)
                }
                Spacer(minLength: OneDayMetrics.spacingS)
                Image(systemName: "chevron.forward")
                    .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .regular))
                    .foregroundStyle(DesignTokens.settingsHint)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, OneDayMetrics.spacingS)
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
    }

    private func runSubtitle(_ run: ServerSession) -> String {
        var parts: [String] = []
        // §123（N2）：结束原因走全集映射，未知值落
        // 「已结束」兜底——ws_orphan_reap 等内部原值
        // 不再直印副题
        if let reasonText = CronPresentation.endReasonLabel(
            run.endReason
        ) {
            parts.append(reasonText)
        }
        if let count = run.messageCount {
            parts.append(L10n.format("%lld 条消息", Int64(count)))
        }
        if let start = run.startedDate, let end = run.endedDate {
            let seconds = Int(end.timeIntervalSince(start))
            if seconds >= 0 {
                parts.append(L10n.format("耗时 %lld 秒", Int64(seconds)))
            }
        }
        return parts.isEmpty ? L10n.string("运行记录") : parts.joined(separator: " · ")
    }

    private var dangerGroup: some View {
        Section {
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                HStack {
                    Text("删除任务")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.danger)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.odPressable)
        } header: {
            SettingsSectionHeader("危险操作")
        }
        .settingsSectionRows(settingsRowSurface)
    }

    // （键值行沿革：infoRow（0.4.0 删）→ LabeledContent
    // → KeyValueRow（台账 198 收敛 S5：组卡内键值行单源件））

    /// 组内键值行（List 行内联形）：标签墨色＋值等宽次色，
    /// 行高走设置页行高（settingsRowHeight），水平内缩由
    /// Section 的 listRowInsets 统一管，不再自带横向 padding。
    private func keyValueRow(_ label: String, value: String) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Text(L10n.string(label))
                .font(.body)
                .foregroundStyle(DesignTokens.settingsText)
                .lineLimit(1)
            Spacer(minLength: OneDayMetrics.spacingS)
            Text(value)
                .font(.metaMonospaced)
                .tabularDigits()
                .foregroundStyle(DesignTokens.settingsHint)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
        .contentShape(Rectangle())
    }

    private func actionRow(
        title: String, icon: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: OneDayMetrics.spacingSM) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(DesignTokens.settingsHint)
                    .frame(width: OneDayMetrics.iconSlot, alignment: .leading)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.settingsText)
                Spacer()
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
    }

    // MARK: - 数据与动作

    private func loadRuns() async {
        do {
            runs = try await appState.performAdmin { client, config in
                try await client.cronRuns(config: config, id: current.id, limit: 20)
            }
        } catch {
            runsError = L10n.string("运行记录没读出来，可能是网络或服务暂时没响应")
        }
    }

    /// 动作后取鲜（台账 198 收敛）：全量重拉改走共享
    /// CronStore——本页取鲜值的同时枢纽段/状态页摘录
    /// 同帧同步，不再各拉一份
    private func reloadJob() async {
        await appState.sharedCronStore().refreshAfterChange()
        applyCurrentJob()
    }

    private func applyCurrentJob() {
        if let fresh = appState.sharedCronStore().jobs.first(where: { $0.id == current.id }) {
            current = fresh
        }
    }

    private func togglePause() async {
        let wasEnabled = current.enabled
        do {
            if current.enabled {
                try await appState.performAdmin { client, config in
                    try await client.pauseCronJob(config: config, id: current.id)
                }
            } else {
                try await appState.performAdmin { client, config in
                    try await client.resumeCronJob(config: config, id: current.id)
                }
            }
            await reloadJob()
        } catch {
            // 回执不明先回读定性（审计 9d 同族）：
            // 开关已翻到目标值即已生效，静默按成功
            // 收尾（与本面成功路径同为无 toast）
            if ReceiptAmbiguity.isAmbiguous(error) {
                await reloadJob()
                if appState.sharedCronStore().loadFailed {
                    toast = .error(L10n.string("操作回执未确认，任务也没刷新出来，请返回列表核对。"))
                } else if current.enabled == wasEnabled {
                    toast = .error(
                        (error as? HermesError)?.userMessage
                            ?? L10n.string("操作失败，请稍后再试。")
                    )
                }
            } else {
                toast = .error(
                    (error as? HermesError)?.userMessage ?? L10n.string("操作失败，请稍后再试。")
                )
            }
        }
    }

    private func trigger() async {
        isTriggering = true
        defer { isTriggering = false }
        let previousRunAt = current.lastRunAt
        do {
            try await appState.performAdmin { client, config in
                try await client.triggerCronJob(config: config, id: current.id)
            }
            toast = .info(L10n.string("已触发并执行完成。"))
            await loadRuns()
            await reloadJob()
        } catch {
            // 触发回执不明：回读 lastRunAt 变了即
            // 证明真跑过，按已触发收尾
            if ReceiptAmbiguity.isAmbiguous(error) {
                await reloadJob()
                if appState.sharedCronStore().loadFailed {
                    toast = .error(L10n.string("触发回执未确认，任务也没刷新出来，请返回列表核对。"))
                } else if current.lastRunAt != previousRunAt {
                    toast = .info(L10n.string("已触发并执行完成。"))
                    await loadRuns()
                } else {
                    toast = .error(
                        (error as? HermesError)?.userMessage
                            ?? L10n.string("触发失败，请稍后再试。")
                    )
                }
            } else {
                toast = .error(
                    (error as? HermesError)?.userMessage ?? L10n.string("触发失败，请稍后再试。")
                )
            }
        }
    }

    private func cancelRunning() async {
        do {
            try await appState.performAdmin { client, config in
                try await client.cancelCronJob(config: config, id: current.id)
            }
            toast = .info(L10n.string("已发送取消运行指令。"))
            await reloadJob()
        } catch {
            toast = .error(
                (error as? HermesError)?.userMessage
                    ?? "取消失败（当前可能没有在跑的实例）。"
            )
        }
    }

    private func deleteJob() async {
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteCronJob(config: config, id: current.id)
            }
            await appState.sharedCronStore().refreshAfterChange()
            dismiss()
        } catch {
            // 删除回执不明：回读名单里已消失即已删，
            // 按删除成功收尾
            if ReceiptAmbiguity.isAmbiguous(error) {
                let store = appState.sharedCronStore()
                await store.refreshAfterChange()
                if store.loadFailed {
                    toast = .error(L10n.string("删除回执未确认，名单也没刷新出来，请返回列表核对。"))
                } else if !store.jobs.contains(where: { $0.id == current.id }) {
                    dismiss()
                } else {
                    toast = .error(
                        (error as? HermesError)?.userMessage
                            ?? L10n.string("删除失败，请稍后再试。")
                    )
                }
            } else {
                toast = .error(
                    (error as? HermesError)?.userMessage ?? L10n.string("删除失败，请稍后再试。")
                )
            }
        }
    }
}

/// 定时任务表单：新建（POST）与编辑（PUT updates）共用。
/// 计划字段收 cron 表达式字符串，附常用预设一键填入。
struct CronJobFormView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.dismiss) private var dismiss

    let job: CronJob?
    var onSaved: () -> Void = {}
    /// 新建建成回执（§459 点子建为例行用）：只在新建
    /// 分支、服务端回执到手时以新 job 本体回调，供调
    /// 用方做名单回读确认；编辑分支不触发
    var onCreated: (CronJob) -> Void = { _ in }

    @State private var name: String
    @State private var prompt: String
    @State private var schedule: String
    @State private var noAgentScriptMode: Bool
    /// 可视化频率（高级再切表达式）
    @State private var scheduleMode: CronScheduleMode
    @State private var scheduleHour: Int
    @State private var scheduleMinute: Int
    @State private var scheduleWeekday: Int
    /// 投递目标（§388 H6）：服务端单源拉取，""＝不指定
    /// （沿服务端默认）；拉不到时只剩「默认」一档、不假造
    @State private var deliveryTargets: [CronDeliveryTarget] = []
    @State private var selectedDeliver: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    init(
        job: CronJob?,
        onSaved: @escaping () -> Void = {},
        prefillName: String = "",
        prefillPrompt: String = "",
        onCreated: @escaping (CronJob) -> Void = { _ in }
    ) {
        self.job = job
        self.onSaved = onSaved
        self.onCreated = onCreated
        let initialPrompt = job?.prompt ?? prefillPrompt
        _noAgentScriptMode = State(initialValue: initialPrompt.hasPrefix("!script\n") || initialPrompt.hasPrefix("#!/"))
        _name = State(initialValue: job?.name ?? prefillName)
        _prompt = State(initialValue: initialPrompt)
        _selectedDeliver = State(initialValue: job?.deliver ?? "")
        // 编辑态预填：schedule 是字符串时原样，对象时用展示串
        // 兜底（服务端能解析展示串之外的表达式才建议改动）
        let raw: String
        if case .string(let value) = job?.scheduleRaw {
            raw = value
        } else {
            raw = job?.scheduleDisplay ?? "0 9 * * *"
        }
        _schedule = State(initialValue: raw)
        let parsed = CronScheduleMode.parse(raw)
        _scheduleMode = State(initialValue: parsed.mode)
        _scheduleHour = State(initialValue: parsed.hour)
        _scheduleMinute = State(initialValue: parsed.minute)
        _scheduleWeekday = State(initialValue: parsed.weekday)
    }

    private var isValid: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !schedule.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $noAgentScriptMode) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No-Agent 纯脚本模式")
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.settingsText)
                            Text("直接执行 Shell/Python 脚本，零模型 Token 消耗")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.settingsHint)
                        }
                    }
                    fieldRow("名称（可选）") {
                        TextField("如：节点巡检", text: $name)
                    }
                    fieldRow(noAgentScriptMode ? "纯脚本命令（Shell / Python）" : "指令") {
                        TextField(
                            noAgentScriptMode ? "#!/usr/bin/env bash\npython3 check_health.py" : "要 Hermes 执行的事",
                            text: $prompt,
                            axis: .vertical
                        )
                        .font(noAgentScriptMode ? .system(.body, design: .monospaced) : .body)
                        .lineLimit(2...6)
                    }
                    Picker("频率", selection: $scheduleMode) {
                        ForEach(CronScheduleMode.allCases) { mode in
                            Text(L10n.string(mode.title)).tag(mode)
                        }
                    }
                    .foregroundStyle(DesignTokens.settingsText)
                    .onChange(of: scheduleMode) { _, _ in
                        applyVisualSchedule()
                    }

                    if scheduleMode != .custom {
                        if scheduleMode != .hourly {
                            DatePicker(
                                "时间",
                                selection: scheduleTimeBinding,
                                displayedComponents: .hourAndMinute
                            )
                            .foregroundStyle(DesignTokens.settingsText)
                        }
                        if scheduleMode == .weekly {
                            Picker("星期", selection: $scheduleWeekday) {
                                Text("周一").tag(1)
                                Text("周二").tag(2)
                                Text("周三").tag(3)
                                Text("周四").tag(4)
                                Text("周五").tag(5)
                                Text("周六").tag(6)
                                Text("周日").tag(0)
                            }
                            .foregroundStyle(DesignTokens.settingsText)
                            .onChange(of: scheduleWeekday) { _, _ in
                                applyVisualSchedule()
                            }
                        }
                        Text(schedule)
                            .font(DesignTokens.codeCaption)
                            .foregroundStyle(DesignTokens.settingsHint)
                    } else {
                        fieldRow("计划（cron 表达式）") {
                            TextField("0 9 * * *", text: $schedule)
                                .font(DesignTokens.codeBody)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                } header: {
                    SettingsSectionHeader("任务")
                }
                .settingsSectionRows(settingsRowSurface)

                Section {
                    fieldRow("投递目标") {
                        Picker("", selection: $selectedDeliver) {
                            Text("默认（按服务器设置）").tag("")
                            ForEach(deliveryTargets) { target in
                                Text(deliveryTargetTitle(target))
                                    .tag(target.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                } header: {
                    SettingsSectionHeader("投递")
                }
                .settingsSectionRows(settingsRowSurface)

                if let errorMessage {
                    Section {
                        CronStatusRow.error(errorMessage)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .settingsListLayout()
            .navigationTitle(job == nil ? "新建定时任务" : "编辑定时任务")
            .navigationBarTitleDisplayMode(.inline)
            .task { await loadDeliveryTargets() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中…" : "保存") {
                        Task { await save() }
                    }
                    .disabled(!isValid || isSaving)
                }
            }
        }
        .fullscreenPopBridge()
        .tint(DesignTokens.accent)
        .presentationBackground(DesignTokens.pageBackground)
    }

    private var scheduleTimeBinding: Binding<Date> {
        Binding(
            get: {
                var components = DateComponents()
                components.hour = scheduleHour
                components.minute = scheduleMinute
                return Calendar.current.date(from: components) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents(
                    [.hour, .minute], from: date
                )
                scheduleHour = parts.hour ?? 9
                scheduleMinute = parts.minute ?? 0
                applyVisualSchedule()
            }
        )
    }

    private func applyVisualSchedule() {
        schedule = scheduleMode.cronExpression(
            hour: scheduleHour,
            minute: scheduleMinute,
            weekday: scheduleWeekday
        )
    }

    /// 表单字段行（List 行内联形）：标签在上、本体在下，
    /// 横向内缩由 Section 的 listRowInsets 统一管，不再自带
    /// 横向 padding；垂直留白沿原 FieldRow 口径 spacingSM。
    private func fieldRow<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.rowInnerGap) {
            Text(L10n.string(label))
                .font(.footnote)
                .foregroundStyle(DesignTokens.settingsHint)
            content()
                .font(.body)
                .foregroundStyle(DesignTokens.settingsText)
        }
        .padding(.vertical, OneDayMetrics.spacingSM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSchedule = schedule.trimmingCharacters(in: .whitespaces)
        do {
            if let job {
                guard await saveEdit(
                    job: job, name: trimmedName,
                    prompt: trimmedPrompt, schedule: trimmedSchedule
                ) else { return }
            } else {
                let created = try await appState.performAdmin {
                    client, config in
                    try await client.createCronJob(
                        config: config,
                        name: trimmedName.isEmpty ? nil : trimmedName,
                        prompt: trimmedPrompt,
                        schedule: trimmedSchedule,
                        deliver: selectedDeliver.isEmpty
                            ? nil : selectedDeliver
                    )
                }
                onCreated(created)
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = (error as? HermesError)?.userMessage ?? L10n.string("保存失败，请稍后再试。")
        }
    }

    /// 编辑保存（审计 9d）：PUT 后回读该 job 核对
    /// 关键字段（名称/指令/计划/投递/开关），对不
    /// 上不报成功；PUT 回执不明时先回读定性——已
    /// 落值按成功收尾，没落才报失败，回读也断报
    /// 未确认。返回 true＝可按保存成功收尾（错误
    /// 文案已就地落 errorMessage）。
    private func saveEdit(
        job: CronJob, name trimmedName: String,
        prompt trimmedPrompt: String, schedule trimmedSchedule: String
    ) async -> Bool {
        var updates: [String: JSONValue] = [
            "prompt": .string(trimmedPrompt),
            "schedule": .string(trimmedSchedule),
        ]
        updates["name"] = .string(trimmedName)
        // 投递目标改了才带（清空回默认的语义服务端
        // 未定，只许改到具体目标、不许假装能清空）
        let deliverChanged = !selectedDeliver.isEmpty
            && selectedDeliver != (job.deliver ?? "")
        if deliverChanged {
            updates["deliver"] = .string(selectedDeliver)
        }
        let expected = CronEditReadback.Expected(
            name: trimmedName, prompt: trimmedPrompt,
            schedule: trimmedSchedule,
            deliver: deliverChanged ? selectedDeliver : nil,
            enabled: job.enabled
        )

        var updateError: Error?
        do {
            try await appState.performAdmin { client, config in
                try await client.updateCronJob(
                    config: config, id: job.id, updates: updates
                )
            }
        } catch {
            updateError = error
        }
        let readback = await verifyEditedJob(id: job.id, expected: expected)

        if let updateError {
            guard ReceiptAmbiguity.isAmbiguous(updateError) else {
                errorMessage = (updateError as? HermesError)?.userMessage
                    ?? L10n.string("保存失败，请稍后再试。")
                return false
            }
            switch readback {
            case .verified:
                // 回执丢了但值已落：按保存成功收尾
                return true
            case .assessment(let assessment):
                errorMessage = L10n.format(
                    "无法确认保存：%@。以下字段未更新：%@。请核对后重试。",
                    (updateError as? HermesError)?.userMessage ?? L10n.string("请求失败"),
                    assessment.mismatched.map { L10n.string(cronFieldLabel($0)) }
                        .formatted(.list(type: .and).locale(AppLocale.uiLocale))
                )
                return false
            case .readFailed:
                errorMessage = L10n.string("保存回执未确认，重新读取也没读到，请回列表核对任务是否已更新。")
                return false
            }
        }

        switch readback {
        case .verified, .readFailed:
            // readFailed 时 PUT 的 2xx 回执在手，不
            // 拿回读断链拦保存结论；列表重进会再读
            return true
        case .assessment(let assessment):
            errorMessage = L10n.format(
                "已提交保存，但以下字段的读取结果不一致：%@。请返回列表核对后重试。",
                assessment.mismatched.map { L10n.string(cronFieldLabel($0)) }
                    .formatted(.list(type: .and).locale(AppLocale.uiLocale))
            )
            return false
        }
    }

    private enum EditReadback {
        case verified
        case assessment(CronEditReadback.Assessment)
        case readFailed
    }

    /// 回读编辑结果：名单拉到且核对过才谈对不
    /// 上；只有「判不了」的字段（如计划被存成无
    /// 表达式对象）而无对不上时按已核过收尾，不
    /// 拿服务端存储形态差异冒充保存失败
    private func verifyEditedJob(
        id: String, expected: CronEditReadback.Expected
    ) async -> EditReadback {
        let store = appState.sharedCronStore()
        await store.refreshAfterChange()
        guard store.belongsToCurrentAccount, store.hasLoaded, !store.loadFailed else { return .readFailed }
        let jobs = store.jobs
        let assessment = CronEditReadback.assess(
            expected: expected,
            actual: jobs.first { $0.id == id }
        )
        if assessment.isVerified || assessment.mismatched.isEmpty {
            return .verified
        }
        return .assessment(assessment)
    }

    private func cronFieldLabel(_ field: CronEditReadback.Field) -> String {
        switch field {
        case .name: return "名称"
        case .prompt: return "指令"
        case .schedule: return "计划"
        case .deliver: return "投递目标"
        case .enabled: return "开关"
        case .jobMissing: return "任务已不存在"
        }
    }

    /// 投递目标行题：名字＋未设主频道的如实标注
    private func deliveryTargetTitle(_ target: CronDeliveryTarget) -> String {
        if let note = target.availabilityNote {
            return "\(target.name)（\(note)）"
        }
        return target.name
    }

    /// 投递目标取数：失败静默降级为仅「默认」一档（表单
    /// 本体可用优先，不拿投递名单的失败拦住建任务）
    private func loadDeliveryTargets() async {
        guard deliveryTargets.isEmpty else { return }
        if let targets = try? await appState.performAdmin({ client, config in
            try await client.cronDeliveryTargets(config: config)
        }) {
            deliveryTargets = targets
        }
    }
}

/// 可视化频率 → cron 表达式（高级模式保留手写）
enum CronScheduleMode: String, CaseIterable, Identifiable {
    case hourly
    case daily
    case weekdays
    case weekly
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hourly: return "每小时"
        case .daily: return "每天"
        case .weekdays: return "工作日"
        case .weekly: return "每周"
        case .custom: return "高级（表达式）"
        }
    }

    func cronExpression(hour: Int, minute: Int, weekday: Int) -> String {
        switch self {
        case .hourly:
            return "\(minute) * * * *"
        case .daily:
            return "\(minute) \(hour) * * *"
        case .weekdays:
            return "\(minute) \(hour) * * 1-5"
        case .weekly:
            return "\(minute) \(hour) * * \(weekday)"
        case .custom:
            return "0 9 * * *"
        }
    }

    static func parse(
        _ expression: String
    ) -> (mode: CronScheduleMode, hour: Int, minute: Int, weekday: Int) {
        let parts = expression.split(separator: " ").map(String.init)
        guard parts.count >= 5,
              let minute = Int(parts[0])
        else {
            return (.custom, 9, 0, 1)
        }
        if parts[1] == "*", parts[2] == "*", parts[3] == "*", parts[4] == "*" {
            return (.hourly, 9, minute, 1)
        }
        guard let hour = Int(parts[1]) else {
            return (.custom, 9, minute, 1)
        }
        if parts[2] == "*", parts[3] == "*", parts[4] == "*" {
            return (.daily, hour, minute, 1)
        }
        if parts[2] == "*", parts[3] == "*", parts[4] == "1-5" {
            return (.weekdays, hour, minute, 1)
        }
        if parts[2] == "*", parts[3] == "*", let weekday = Int(parts[4]),
           (0...6).contains(weekday) {
            return (.weekly, hour, minute, weekday)
        }
        return (.custom, hour, minute, 1)
    }
}
