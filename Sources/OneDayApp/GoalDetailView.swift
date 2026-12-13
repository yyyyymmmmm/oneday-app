import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 目标详情（统一原生 iOS 26 List(.insetGrouped) + SettingsSectionHeader）：
/// 头部（标题＋状态＋分类＋备注）→ 活动 → 简报 → 安排一件事 → 进展 → 子目标 → 关联 → 状态与危险动作。
struct GoalDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let store: GoalsStore
    let goalID: String

    @State private var showEdit = false
    @State private var showDeleteConfirm = false
    @State private var gallery: ImageViewerSession?
    @State private var newEntryBody = ""
    @State private var newSubgoalTitle = ""
    @State private var subgoalError: String?
    @State private var showDelegate = false
    @State private var reflection: GoalReflectionKind?

    private var ideasStore: IdeasStore {
        appState.sharedIdeasStore()
    }
    private var monitorsStore: MonitorsStore {
        appState.sharedMonitorsStore()
    }
    private var kanban: KanbanStore {
        appState.sharedKanbanStore()
    }

    private var goal: BridgeGoal? { store.goal(id: goalID) }
    private var acting: Bool { store.actingIDs.contains(goalID) }
    private var entries: [BridgeGoalEntry] {
        store.entriesByGoal[goalID] ?? []
    }
    private var briefings: [BridgeBriefing] {
        store.briefingsByGoal[goalID] ?? []
    }
    private var detailLoaded: Bool {
        store.detailLoadedIDs.contains(goalID)
    }

    private func loadAssociationStores(force: Bool) async {
        if force {
            await ideasStore.load(appState: appState)
            await monitorsStore.load(appState: appState)
            await kanban.load(appState: appState)
        } else {
            await ideasStore.loadIfNeeded(appState: appState)
            await monitorsStore.loadIfNeeded(appState: appState)
            await kanban.loadIfNeeded(appState: appState)
        }
    }

    private func materializeGoalEchoes() {
        guard let threadID = appState.sessionLedger
            .threadID(forGoalID: goalID) else { return }
        let descriptor = FetchDescriptor<ChatThread>(
            predicate: #Predicate { $0.id == threadID }
        )
        guard let thread = try? modelContext.fetch(descriptor).first
        else { return }
        let linked = GoalAssociations.linkedTasks(
            goalID: goalID,
            rows: store.goalTasksByGoal[goalID] ?? [],
            tasks: kanban.snapshot?.tasks ?? []
        )
        let existing = Set(thread.entries.compactMap(\.echoKey))
        let planned = GoalEcho.plan(
            linkedTasks: linked, existingKeys: existing
        )
        guard !planned.isEmpty else { return }
        for item in planned {
            let entry = ChatEntry(
                role: "assistant",
                content: GoalEcho.text(
                    kind: item.kind, taskTitle: item.taskTitle
                ),
                thread: thread, echoKey: item.key
            )
            modelContext.insert(entry)
        }
        thread.updatedAt = Date()
        try? modelContext.save()
    }

    private func openGoalThread() {
        guard let threadID = appState.sessionLedger
            .threadID(forGoalID: goalID) else { return }
        appState.router.drawerThreadSelection = threadID
        appState.router.mainTabSwitchRequest = .chat
    }

    var body: some View {
        Group {
            if let goal {
                List {
                    headerSection(goal)
                    if let task = store.kanbanTask(id: goalID), task.status == "review" {
                        Section("验收结果") {
                            if let text = task.latestSummary ?? task.result, !text.isEmpty {
                                ArticleBody(text) { gallery = $0 }
                            } else {
                                Text("这项任务已提交验收，执行方尚未附上结果说明。")
                                    .foregroundStyle(.secondary)
                            }
                            Button("验收并完成") {
                                Task { _ = await store.setStatus(appState: appState, goalID: goalID, status: .completed) }
                            }.disabled(acting)
                        }
                    }
                    deliverablesSection(goal)
                    activitySection(goal)
                    Section {
                        Button { reflection = .thought } label: {
                            Label("写下我的思路", systemImage: "square.and.pencil")
                        }
                        Button { reflection = .review } label: {
                            Label("回顾与调整", systemImage: "arrow.triangle.2.circlepath")
                        }
                    } header: {
                        SettingsSectionHeader("目标跟进")
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                    entriesSection(goal)
                    delegationSection(goal)
                    briefingSection(goal)
                    subgoalsSection(goal)
                    associationSection(goal)
                    actionsSection(goal)
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(OneDayMetrics.settingsSectionSpacing)
                .scrollContentBackground(.hidden)
                .background(DesignTokens.pageBackground)
                .refreshable {
                    await store.load(appState: appState)
                    await store.loadDetail(
                        appState: appState, goalID: goalID
                    )
                    await loadAssociationStores(force: true)
                    materializeGoalEchoes()
                }
                .sheet(item: $reflection) { kind in
                    GoalReflectionForm(kind: kind, goalID: goalID, store: store)
                }
                .sheet(isPresented: $showDelegate) {
                    GoalDelegateView(
                        store: store, goal: goal
                    )
                }
            } else {
                ContentUnavailableView(
                    "目标已不在",
                    systemImage: "questionmark.folder",
                    description: Text("这个目标可能已被删除，返回列表刷新看看。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(DesignTokens.pageBackground)
            }
        }
        .fullScreenCover(item: $gallery) { session in
            ImageViewerView(items: session.items, initialIndex: session.initialIndex)
        }
        .fullscreenPopBridge()
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("目标详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("编辑") { showEdit = true }
                    .disabled(goal == nil)
            }
        }
        .task(id: store.organizationBoard) { await store.organizer.load(app: appState, board: store.organizationBoard) }
        .task {
            await store.loadDetail(appState: appState, goalID: goalID)
            await loadAssociationStores(force: false)
            materializeGoalEchoes()
        }
        .sheet(isPresented: $showEdit) {
            GoalEditView(store: store, goalID: goalID)
        }
        .confirmAlert(
            isPresented: $showDeleteConfirm,
            title: "删除这个目标？",
            message: "将从当前目标列表删除这项记录。此操作无法撤销。",
            actionTitle: "删除"
        ) {
            Task {
                if await store.delete(
                    appState: appState, goalID: goalID
                ) {
                    dismiss()
                }
            }
        }
    }

    // MARK: 头部

    private func headerSection(_ goal: BridgeGoal) -> some View {
        Section {
            HStack(alignment: .top, spacing: OneDayMetrics.spacingM) {
                VStack(spacing: 2) {
                    ProgressRingReveal(progress: completionProgress(goal), size: 64)
                    Text("完成度")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    Text(goal.title)
                        .font(.detailTitle)
                        .foregroundStyle(DesignTokens.primaryText)
                    HStack(spacing: OneDayMetrics.spacingS) {
                        GoalStatusChip(goal: goal)
                        if goal.source == .chat {
                            Text("对话创建")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        if let category = goal.category
                            ?? store.organizationRows.first(where: { $0.id == goal.id })?.category {
                            Label(category.title + (goal.category == nil ? L10n.string(" · 建议") : ""),
                                  systemImage: category.symbolName)
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    if !goal.note.isEmpty {
                        ArticleBody(goal.note) { gallery = $0 }
                    }
                }
            }
            .padding(.vertical, 4)

            if let parentID = store.organizer.records[goal.id]?.parent ?? goal.parentId,
               let parent = store.goal(id: parentID) {
                NavigationLink {
                    GoalDetailView(store: store, goalID: parent.id)
                } label: {
                    Label("所属目标：\(parent.title)", systemImage: "arrow.turn.up.left")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.primaryText)
                }
            }
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    /// 完成度（只读派生）：有子目标＝已完成／总数；无子目标＝已完成 1.0／未完成 0.0。
    private func completionProgress(_ goal: BridgeGoal) -> Double {
        let children = store.children(of: goalID)
        guard !children.isEmpty else {
            return goal.status == .completed ? 1.0 : 0.0
        }
        let done = children.filter { $0.status == .completed }.count
        return Double(done) / Double(children.count)
    }

    @ViewBuilder
    private func deliverablesSection(_ goal: BridgeGoal) -> some View {
        let task = store.kanbanTask(id: goalID)
        let childEvidence = store.children(of: goalID).flatMap {
            [$0.latestEntry?.body, $0.note]
        }.compactMap { $0 }
        let evidence = entries.filter { $0.source == .agent }.map(\.body)
            + [task?.result, task?.latestSummary].compactMap { $0 }
            + childEvidence
        let files = Set(evidence.flatMap { text in
            text.components(separatedBy: .newlines)
                .flatMap { FileRefDetector.detectStandaloneAnchored(in: $0).map(\.path) }
                .filter(FileRefDetector.isInDownloadRoot)
        }).sorted()
        if !files.isEmpty {
            Section("交付文件") {
                ForEach(files, id: \.self) { path in
                    NavigationLink {
                        FileOpenContent(target: FileOpenTarget(path: path), origin: .serverFile, showsCloseButton: false)
                    } label: { Label((path as NSString).lastPathComponent, systemImage: "doc.text") }
                }
            }
        }
    }

    // MARK: 活动

    @ViewBuilder
    private func activitySection(_ goal: BridgeGoal) -> some View {
        if let activity = goal.activity,
           activity.linkedCount > 0 || activity.note != nil {
            Section {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        Circle()
                            .fill(goalActivityDotColor(activity.state))
                            .frame(width: 8, height: 8)
                        Text(activity.state.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                        if !activity.label.isEmpty {
                            Text(activity.label)
                                .font(.body)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    if let focus = activity.focusTask,
                       !focus.title.isEmpty {
                        Text("眼下这件：《\(focus.title)》")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    if let note = activity.note {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    if store.isKanbanBacked && goal.status == .active {
                        kanbanActionStrip(goal)
                            .padding(.top, 4)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                SettingsSectionHeader("活动")
            }
            .listRowBackground(DesignTokens.rowBackground)
        }
    }

    @ViewBuilder
    private func kanbanActionStrip(_ goal: BridgeGoal) -> some View {
        let task = store.kanbanTask(id: goal.id)
        let isRunning = task?.currentRunId != nil
            || goal.activity?.state == .running
        let isBlocked = goal.activity?.state == .blocked
        HStack(spacing: 8) {
            if isRunning, let runID = task?.currentRunId {
                kanbanPillButton(
                    title: "停止运行",
                    symbol: "stop.circle",
                    isDestructive: true
                ) {
                    Task {
                        _ = await store.terminateTaskRun(
                            appState: appState, goalID: goal.id, runID: runID
                        )
                    }
                }
            } else if let task, ["triage", "todo"].contains(task.status) {
                NavigationLink {
                    KanbanTaskDetailView(store: kanban, taskID: task.id)
                } label: {
                    Label("打开任务详情", systemImage: "checklist")
                        .font(.subheadline.weight(.medium))
                }
            } else {
                kanbanPillButton(
                    title: "派发执行",
                    symbol: "play.circle",
                    isDestructive: false
                ) {
                    Task {
                        _ = await store.dispatchBoard(
                            appState: appState, goalID: goal.id
                        )
                    }
                }
                kanbanPillButton(
                    title: "AI 拆解",
                    symbol: "sparkles",
                    isDestructive: false
                ) {
                    Task {
                        _ = await store.decomposeTask(
                            appState: appState, goalID: goal.id
                        )
                    }
                }
            }
            if isBlocked {
                kanbanPillButton(
                    title: "释放认领",
                    symbol: "arrow.uturn.backward.circle",
                    isDestructive: false
                ) {
                    Task {
                        _ = await store.reclaimTask(
                            appState: appState, goalID: goal.id
                        )
                    }
                }
            }
        }
        .disabled(acting)
    }

    private func kanbanPillButton(
        title: String,
        symbol: String,
        isDestructive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(DesignTokens.meta)
                Text(L10n.string(title))
                    .font(.footnote.weight(.medium))
            }
            .foregroundStyle(isDestructive ? DesignTokens.danger : DesignTokens.primaryText)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(
                isDestructive
                    ? DesignTokens.danger.opacity(0.08)
                    : DesignTokens.primaryText.opacity(0.05),
                in: Capsule()
            )
            .frame(minHeight: OneDayMetrics.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
    }

    // MARK: 简报

    @ViewBuilder
    private func briefingSection(_ goal: BridgeGoal) -> some View {
        Section {
            if let latest = briefings.first {
                NavigationLink {
                    GoalBriefingsView(store: store, goalID: goalID)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(latest.title)
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                            .multilineTextAlignment(.leading)
                        Text(BriefingPresentation.summary(of: latest.body))
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(briefingDateLine(latest))
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .padding(.vertical, 4)
                }
            } else if detailLoaded {
                Text("还没有简报。每周一早上，系统会按这个目标这周的进展、任务和监测变化写一封；没有进展的那周不会硬凑。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            } else {
                HStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView()
                    Text("正在读取简报…")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
        } header: {
            SettingsSectionHeader("简报")
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    private func briefingDateLine(_ briefing: BridgeBriefing) -> String {
        let date = Date(timeIntervalSince1970: briefing.createdAt)
        return "\(ChatTimeline.dividerText(for: date, now: Date())) · \(briefing.period)"
    }

    private func associationTaskDetail(
        _ linked: GoalAssociations.LinkedTask
    ) -> String {
        let status = linked.task.map { task in
            KanbanStatusPresentation.resolve(
                status: task.status,
                blockKind: task.blockKind,
                lastFailureError: task.lastFailureError
            ).label
        } ?? L10n.string("任务")
        guard let updatedAt = linked.row.updatedAt
        else { return status }
        let when = ChatTimeline.dividerText(
            for: Date(timeIntervalSince1970: updatedAt), now: Date()
        )
        return "\(status) · \(when)"
    }

    // MARK: 委派

    private func delegationSection(_ goal: BridgeGoal) -> some View {
        Section {
            Button {
                showDelegate = true
            } label: {
                Label("安排一件事", systemImage: "plus.circle")
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.accent)
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .disabled(acting)

            if appState.sessionLedger.threadID(forGoalID: goal.id) != nil {
                Button {
                    openGoalThread()
                } label: {
                    HStack {
                        Label("进展对话", systemImage: "bubble.left.and.text.bubble.right")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                        DisclosureChevron(font: .footnote.weight(.semibold))
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
            }
        } header: {
            SettingsSectionHeader("委派与对话")
        } footer: {
            Text("把这个目标下的一件事放上任务板交给智能体办，并和这个目标关联起来；开始、办完或失败，都会记进这个目标的进展对话，进展里也会留一条。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    // MARK: 关联

    @ViewBuilder
    private func associationSection(_ goal: BridgeGoal) -> some View {
        let ideas = GoalAssociations.ideas(
            for: goalID, in: ideasStore.ideas
        )
        let monitors = GoalAssociations.monitors(
            for: goalID, in: monitorsStore.monitors
        )
        let tasks = GoalAssociations.linkedTasks(
            goalID: goalID,
            rows: store.goalTasksByGoal[goalID] ?? [],
            tasks: kanban.snapshot?.tasks ?? []
        )
        if !GoalAssociations.isEmpty(
            ideas: ideas, tasks: tasks, monitors: monitors
        ) {
            Section {
                ForEach(ideas) { idea in
                    NavigationLink {
                        IdeaDetailView(
                            store: ideasStore,
                            ideaID: idea.id
                        )
                    } label: {
                        associationRow(
                            symbol: "lightbulb",
                            title: idea.title,
                            detail: L10n.string("点子")
                        )
                    }
                }
                ForEach(tasks, id: \.row.id) { linked in
                    NavigationLink {
                        KanbanTaskDetailView(
                            store: kanban,
                            taskID: linked.row.taskId
                        )
                    } label: {
                        associationRow(
                            symbol: "checklist",
                            title: linked.title ?? L10n.string("任务"),
                            detail: associationTaskDetail(linked)
                        )
                    }
                }
                ForEach(monitors) { monitor in
                    NavigationLink {
                        MonitorDetailView(
                            store: monitorsStore,
                            monitorID: monitor.id
                        )
                    } label: {
                        associationRow(
                            symbol: "eye",
                            title: monitor.name,
                            detail: monitor.unreadChanges > 0
                                ? L10n.format("监测 · %lld 条未读变化", monitor.unreadChanges)
                                : L10n.string("监测")
                        )
                    }
                }
            } header: {
                SettingsSectionHeader("关联")
            }
            .listRowBackground(DesignTokens.rowBackground)
        }
    }

    private func associationRow(
        symbol: String, title: String, detail: String
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: 进展

    private func entriesSection(_ goal: BridgeGoal) -> some View {
        Section {
            HStack(spacing: OneDayMetrics.spacingS) {
                TextField("记一条进展", text: $newEntryBody, axis: .vertical)
                    .lineLimit(1...4)
                Button("记录") {
                    let body = newEntryBody
                    Task {
                        if await store.addEntry(
                            appState: appState, goalID: goalID, body: body
                        ) {
                            newEntryBody = ""
                        }
                    }
                }
                .disabled(
                    acting || newEntryBody.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
                )
            }

            if !detailLoaded {
                HStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView()
                    Text("正在读取进展…")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            } else if entries.isEmpty {
                Text("还没有进展记录。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            } else {
                ForEach(entries.reversed()) { entry in
                    entryRow(entry)
                }
            }
        } header: {
            SettingsSectionHeader("进展")
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    private func entryRow(_ entry: BridgeGoalEntry) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: OneDayMetrics.spacingS) {
                Text(L10n.string(entry.source == .user ? "你记的" : "智能体记的"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(
                        entry.source == .user
                            ? DesignTokens.accent : DesignTokens.secondaryText
                    )
                if entry.createdAt > 0 {
                    Text(
                        ChatTimeline.dividerText(
                            for: Date(timeIntervalSince1970: entry.createdAt),
                            now: Date()
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            if let entryTitle = entry.title, !entryTitle.isEmpty {
                Text(entryTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
            }
            ArticleBody(entry.body) { gallery = $0 }
        }
        .padding(.vertical, 2)
        .springSwipeActions(trailing: [
            .destructive(doneTitle: "已删除") {
                Task {
                    _ = await store.deleteEntry(
                        appState: appState, goalID: goalID,
                        entryID: entry.id
                    )
                }
            },
        ])
        .contextMenu {
            Button(role: .destructive) {
                Task {
                    _ = await store.deleteEntry(
                        appState: appState, goalID: goalID,
                        entryID: entry.id
                    )
                }
            } label: {
                Label("删除这条进展", systemImage: "trash")
            }
        }
    }

    // MARK: 子目标

    private func subgoalsSection(_ goal: BridgeGoal) -> some View {
        let children = store.children(of: goalID)
        return Section {
            ForEach(children) { child in
                HStack(alignment: .center, spacing: OneDayMetrics.spacingS) {
                    GoalCheckBox(done: child.status == .completed) {
                        Task {
                            _ = await store.setStatus(
                                appState: appState, goalID: child.id,
                                status: child.status == .completed
                                    ? .active : .completed
                            )
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(store.actingIDs.contains(child.id))

                    NavigationLink {
                        if store.isKanbanBacked {
                            KanbanTaskDetailView(store: kanban, taskID: child.id)
                        } else {
                            GoalDetailView(store: store, goalID: child.id)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(child.title)
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                                .multilineTextAlignment(.leading)
                            let summary = GoalBoard.summary(
                                for: child,
                                latestEntry: child.latestEntry
                            )
                            if !summary.isEmpty {
                                Text(summary)
                                    .font(.footnote)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .lineLimit(1)
                                    .multilineTextAlignment(.leading)
                            }
                            if let threadID = appState.sessionLedger.threadID(forGoalID: child.id),
                               let handoff = appState.runLedger.entry(forThreadID: threadID) {
                                Label(
                                    L10n.string(handoff.pendingApprovals.isEmpty ? "AI 正在处理" : "AI 等待审批"),
                                    systemImage: handoff.pendingApprovals.isEmpty ? "ellipsis" : "checkmark.shield"
                                )
                                .font(.caption.weight(.medium))
                                .foregroundStyle(handoff.pendingApprovals.isEmpty ? DesignTokens.accent : DesignTokens.warning)
                            } else if store.organizer.records[child.id]?.isAssistantTask == true,
                                      store.kanbanTask(id: child.id)?.status == "running" {
                                Label("AI 正在处理", systemImage: "ellipsis")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(DesignTokens.accent)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            HStack(spacing: OneDayMetrics.spacingS) {
                TextField("添加一项待办", text: $newSubgoalTitle)
                Button("添加") {
                    let title = newSubgoalTitle
                    Task {
                        subgoalError = nil
                        let board = store.organizationBoard
                        if !store.organizer.ready {
                            await store.organizer.load(app: appState, board: board)
                        }
                        guard store.organizer.ready else {
                            subgoalError = store.organizer.error ?? L10n.string("清单尚未就绪，请重试。")
                            return
                        }
                        if let _ = await store.createReturningID(appState: appState, title: title, note: "",
                                                                  parentId: goalID, personalTaskKey: UUID().uuidString) {
                            newSubgoalTitle = ""
                        } else {
                            subgoalError = store.createError
                        }
                    }
                }
                .disabled(
                    store.creating || newSubgoalTitle.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
                )
            }
        } header: {
            SettingsSectionHeader("子任务")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let subgoalError {
                    Text(subgoalError)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                }
                Text("完成子目标后，可以在这里回顾整个目标。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    // MARK: 状态与危险动作

    private func actionsSection(_ goal: BridgeGoal) -> some View {
        Section {
            Button {
                Task {
                    _ = await store.setStatus(
                        appState: appState, goalID: goalID,
                        status: goal.status == .completed
                            ? .active : .completed
                    )
                }
            } label: {
                HStack {
                    Spacer()
                    Text(L10n.string(goal.status == .completed ? "重新打开" : "标为完成"))
                        .font(.rowTitleL.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .disabled(acting)

            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                HStack {
                    Spacer()
                    Text("删除目标")
                        .font(.rowTitleL.weight(.medium))
                        .foregroundStyle(DesignTokens.danger)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .disabled(acting)
        } footer: {
            if let note = store.notes[goalID] {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.danger)
            }
        }
        .listRowBackground(DesignTokens.rowBackground)
    }
}
