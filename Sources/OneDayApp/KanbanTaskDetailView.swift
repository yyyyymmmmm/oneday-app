import OneDayCore
import OneDayDesign
import SwiftUI
import SwiftData

/// 任务详情（P3，0.10.0）：头部状态＋说明＋（等答
/// 时）问题与答题框＋结果/摘要＋证据（结果/运行/
/// 事件拼装）＋评论＋控制动作。动作全走 KanbanStore
/// 的回读确认：未确认不消失、原因留在「操作」段内。
struct KanbanTaskDetailView: View {
    let store: KanbanStore
    let taskID: String

    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var answerText = ""
    @State private var showCancelConfirm = false
    @State private var availableProfiles: [ProfileItem] = []
    @State private var isAssigningProfile = false
    @State private var assignNotice: String?
    @State private var assignFailed = false
    @State private var viewer: ChatImageViewerItem?

    /// 当前任务：详情回读优先，列表快照兜底（刚从
    /// 列表点入时详情未到先有行可看）
    private var task: KanbanTask? {
        if let detail = store.detail, detail.task.id == taskID {
            return detail.task
        }
        return store.snapshot?.tasks.first { $0.id == taskID }
    }

    private var detail: KanbanTaskDetail? {
        guard let detail = store.detail, detail.task.id == taskID
        else { return nil }
        return detail
    }

    private var acting: Bool { store.actingIDs.contains(taskID) }

    var body: some View {
        Group {
            if let task {
                content(task)
            } else if store.detailLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("任务没读出来，可能是网络或服务暂时没响应", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(DesignTokens.pageText)
                } description: {
                    Text("请返回列表刷新后重试。").foregroundStyle(DesignTokens.pageHint)
                }
            }
        }
        .background(DesignTokens.pageBackground)
        .tint(DesignTokens.accent)
        .fullScreenCover(item: Binding(
            get: { viewer.map { ImageViewerSession(items: [$0], initialIndex: 0) } },
            set: { viewer = $0?.items.first }
        )) { session in
            ImageViewerView(items: session.items, initialIndex: session.initialIndex)
        }
        .fullscreenPopBridge()
        .toolbar(.visible, for: .navigationBar)
        .navigationTitle("任务详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await appState.sharedGoalsStore().organizer.load(
                app: appState,
                board: appState.sharedGoalsStore().organizationBoard
            )
            await store.loadDetail(appState: appState, id: taskID)
            if let profiles = try? await appState.performAdmin({ client, config in
                try await client.profiles(config: config)
            }) {
                availableProfiles = profiles
            }
        }
    }

    // MARK: - 内容

    private func content(_ task: KanbanTask) -> some View {
        List {
            headerSection(task)
            if let threadID = appState.sessionLedger.threadID(forGoalID: taskID) {
                let activeRun = appState.runLedger.entry(forThreadID: threadID)
                Section {
                    if let activeRun {
                        Label(
                            L10n.string(activeRun.pendingApprovals.isEmpty
                                ? "AI 正在处理这项待办" : "AI 正在等待你的审批"),
                            systemImage: activeRun.pendingApprovals.isEmpty ? "ellipsis" : "checkmark.shield"
                        )
                        .foregroundStyle(activeRun.pendingApprovals.isEmpty ? DesignTokens.settingsHint : DesignTokens.warning)
                    } else {
                        Text("这项子任务的执行记录和交付结果会保留在专属对话中。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.settingsHint)
                    }
                    Button("打开这项任务的 AI 对话") {
                        appState.router.drawerThreadSelection = threadID
                        appState.router.mainTabSwitchRequest = .chat
                        dismiss()
                    }
                } header: {
                    Text(L10n.string(activeRun == nil ? "AI 对话" : "AI 执行")).foregroundStyle(DesignTokens.pageHint)
                }
                .listRowBackground(settingsRowSurface)
            } else if task.status == "triage",
                      appState.sharedGoalsStore().organizer.records[taskID]?.isTask == true {
                Section {
                    Button {
                        Task { await startInAssistantChat(task) }
                    } label: {
                        Label("交给 AI", systemImage: "bubble.left.and.bubble.right")
                    }
                } header: {
                    Text("执行").foregroundStyle(DesignTokens.pageHint)
                }
                .listRowBackground(settingsRowSurface)
            }
            if !task.body.isEmpty {
                Section {
                    MarkdownText(task.body, textSurface: .settings)
                        .font(.body)
                        .foregroundStyle(DesignTokens.settingsText)
                        .accessibilityIdentifier("kanban.task.body")
                } header: {
                    Text("说明").foregroundStyle(DesignTokens.pageHint)
                }
                .listRowBackground(settingsRowSurface)
            }
            if task.presentation == .needsInput {
                answerSection(task)
            }
            if let result = task.result, !result.isEmpty {
                Section {
                    MarkdownText(result, textSurface: .settings)
                        .font(.body)
                        .foregroundStyle(DesignTokens.settingsText)
                } header: {
                    Text("结果").foregroundStyle(DesignTokens.pageHint)
                }
                .listRowBackground(settingsRowSurface)
            }
            if let summary = task.latestSummary,
               !summary.isEmpty, summary != task.result {
                Section {
                    Text(summary)
                        .font(.body)
                        .foregroundStyle(DesignTokens.settingsText)
                } header: {
                    Text("最近摘要").foregroundStyle(DesignTokens.pageHint)
                }
                .listRowBackground(settingsRowSurface)
            }
            deliveryPaths(task)
            evidenceSection
            commentsSection
            if let detail, !detail.attachmentNames.isEmpty {
                Section {
                    ForEach(detail.attachmentNames, id: \.self) { name in
                        Label(name, systemImage: "paperclip")
                            .font(.body)
                            .foregroundStyle(DesignTokens.settingsText)
                    }
                } header: {
                    Text("附件").foregroundStyle(DesignTokens.pageHint)
                }
                .listRowBackground(settingsRowSurface)
            }
            assigneeSection(task)
            actionsSection(task)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(DesignTokens.pageBackground)
        .refreshable {
            await store.loadDetail(appState: appState, id: taskID)
            await store.load(appState: appState)
        }
    }

    @ViewBuilder
    private func deliveryPaths(_ task: KanbanTask) -> some View {
        let details = [task.result, task.latestSummary].compactMap { $0 }
            + (detail?.comments.map(\.body) ?? [])
        let paths = Set(details.flatMap { FileRefDetector.detect(in: $0) }
            .filter(FileRefDetector.isInDownloadRoot)).sorted()
        if !paths.isEmpty {
            Section {
                ForEach(paths, id: \.self) { path in
                    NavigationLink {
                        FileOpenContent(target: FileOpenTarget(path: path),
                                        origin: .serverFile, showsCloseButton: false)
                    } label: {
                        Label((path as NSString).lastPathComponent, systemImage: "doc.text")
                    }
                }
            } header: {
                Text("交付物").foregroundStyle(DesignTokens.pageHint)
            }
            .listRowBackground(settingsRowSurface)
        }
    }

    private func startInAssistantChat(_ task: KanbanTask) async {
        let goals = appState.sharedGoalsStore()
        guard await goals.markAssistantTask(taskID, appState: appState) else {
            assignNotice = goals.organizer.error ?? L10n.string("任务归属尚未确认，请刷新后重试。")
            assignFailed = true
            return
        }
        let thread = ChatThread(title: task.title)
        thread.titleIsManual = true
        modelContext.insert(thread)
        try? modelContext.save()
        appState.sessionLedger.linkAssistantTaskThread(thread.id, taskID: task.id)
        let parentID = goals.organizer.records[task.id]?.parent
        let parentTitle = parentID.flatMap { goals.goal(id: $0)?.title }
        let prompt = """
        请直接完成我从清单交给你的这项子任务：「\(task.title)」。
        任务编号：\(task.id)
        所属目标：\(parentTitle ?? "我的清单")
        任务说明：\(task.body.isEmpty ? "无补充说明" : task.body)
        这是现有清单里的子任务。请直接处理，不要另建父目标或重复建任务。完成后请总结实际结果，并列出真实生成且可打开的交付文件。若未完成，请说明阻碍。
        """
        appState.router.goalTaskHandoffRequest = GoalTaskHandoffRequest(
            id: UUID(), threadID: thread.id, taskID: task.id, prompt: prompt
        )
        appState.router.drawerThreadSelection = thread.id
        appState.router.mainTabSwitchRequest = .chat
        dismiss()
    }

    // MARK: - 头部

    private func headerSection(_ task: KanbanTask) -> some View {
        Section {
            VStack(alignment: .leading, spacing: OneDayMetrics.rowInnerGap) {
                Text(task.displayTitle)
                    .font(.headline)
                    .foregroundStyle(DesignTokens.settingsText)
                HStack(spacing: OneDayMetrics.rowInnerGap) {
                    Text(task.presentation.label)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, OneDayMetrics.spacingS)
                        .padding(.vertical, OneDayMetrics.stackGap)
                        .background(DesignTokens.accent, in: Capsule())
                        .foregroundStyle(DesignTokens.onAccent)
                    if let assignee = task.displayAssignee {
                        Text("执行：\(assignee)")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.settingsHint)
                    }
                }
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                    if let created = task.createdAt {
                        metaLine("创建", AdminFormat.short(created))
                    }
                    if let started = task.startedAt {
                        metaLine("开始", AdminFormat.short(started))
                    }
                    if let completed = task.completedAt {
                        metaLine("完成", AdminFormat.short(completed))
                    }
                    if task.consecutiveFailures > 0 {
                        metaLine(
                            "连续失败", "\(task.consecutiveFailures) 次"
                        )
                    }
                }
                if let error = task.lastFailureError, !error.isEmpty {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                }
                // 0.18.0（问题原文定案，P3 验收实查）：
                // task 对象没有 block_reason 字段，问题
                // 原文在详情 events 里 blocked 事件的
                // payload.reason（及 blocked run 的
                // summary）——改从 detail.blockDetailText
                // 取；详情未到先不显，到了仍取不到如实
                // 标注「问题原文未取到」，不许拿任务标题
                // 或其他文本冒充
                if task.presentation == .blocked, let detail {
                    Text(detail.blockDetailText ?? L10n.string("问题原文未取到"))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.settingsHint)
                }
            }
            .padding(.vertical, OneDayMetrics.spacingMicro)
        }
        .listRowBackground(settingsRowSurface)
    }

    private func metaLine(_ label: String, _ value: String) -> some View {
        HStack(spacing: OneDayMetrics.rowInnerGap) {
            Text(L10n.string(label))
                .foregroundStyle(DesignTokens.settingsHint)
            Text(value)
                .foregroundStyle(DesignTokens.settingsHint)
        }
        .font(.caption)
    }

    // MARK: - 答题（等你回答态）

    private func answerSection(_ task: KanbanTask) -> some View {
        let gate = KanbanActionPolicy.gate(
            action: .answer,
            takeoverActive: appState.boxTakeoverActive,
            readOnly: store.readOnly
        )
        return Section {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                // 问题原文（0.18.0 定案）：详情 events 的
                // blocked 事件 payload.reason 为正源；
                // 详情已到仍取不到如实标注，不冒充
                if let detail {
                    Text(detail.pendingQuestion ?? L10n.string("问题原文未取到"))
                        .font(.body)
                        .foregroundStyle(DesignTokens.settingsText)
                } else {
                    Text("执行方在等你的回答。")
                        .font(.body)
                        .foregroundStyle(DesignTokens.settingsText)
                }
                TextField(
                    "写下你的回答",
                    text: $answerText, axis: .vertical
                )
                .lineLimit(2...5)
                Button {
                    let answer = answerText.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    )
                    Task {
                        await store.perform(
                            appState: appState, task: task,
                            action: .answer, answer: answer
                        )
                        if store.notes[taskID] == nil {
                            answerText = ""
                        }
                    }
                } label: {
                    Label("回答并继续", systemImage: "text.bubble")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    answerText.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty || acting || !gate.enabled
                )
                if !gate.enabled, let reason = gate.reason {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                }
            }
            .padding(.vertical, OneDayMetrics.spacingMicro)
        } header: {
            Text("等你回答").foregroundStyle(DesignTokens.pageHint)
        }
        .listRowBackground(settingsRowSurface)
    }

    // MARK: - 证据与评论

    @ViewBuilder
    private var evidenceSection: some View {
        if let detail, !detail.evidenceItems.isEmpty {
            Section {
                ForEach(detail.evidenceItems) { item in
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                        HStack(spacing: OneDayMetrics.rowInnerGap) {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(DesignTokens.settingsText)
                            Spacer()
                            if let at = item.at {
                                Text(AdminFormat.short(at))
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.settingsHint)
                            }
                        }
                        if let text = item.detail, !text.isEmpty {
                            Text(text)
                                .font(.subheadline)
                                .foregroundStyle(DesignTokens.settingsHint)
                        }
                    }
                    .padding(.vertical, 1)
                }
            } header: {
                Text("证据").foregroundStyle(DesignTokens.pageHint)
            }
            .listRowBackground(settingsRowSurface)
        }
    }

    @ViewBuilder
    private var commentsSection: some View {
        if let detail, !detail.comments.isEmpty {
            Section {
                ForEach(detail.comments) { comment in
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                        HStack(spacing: OneDayMetrics.rowInnerGap) {
                            Text(authorLabel(comment.author))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(DesignTokens.settingsHint)
                            Spacer()
                            if let at = comment.createdAt {
                                Text(AdminFormat.short(at))
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.settingsHint)
                            }
                        }
                        MarkdownText(comment.body, textSurface: .settings)
                            .font(.body)
                            .foregroundStyle(DesignTokens.settingsText)
                    }
                    .padding(.vertical, 1)
                }
            } header: {
                Text("评论").foregroundStyle(DesignTokens.pageHint)
            }
            .listRowBackground(settingsRowSurface)
        }
    }

    /// 评论作者呈现：App 答题标记译「我」，其余原生
    /// 档案名原样（执行方是谁要看得清）
    private func authorLabel(_ author: String) -> String {
        switch author {
        case KanbanContract.answerAuthor: return L10n.string("我")
        case "dashboard": return L10n.string("面板")
        case "": return L10n.string("执行方")
        default: return author
        }
    }

    // MARK: - 多 Agent 看板协同：指派专家分身

    private func assigneeSection(_ task: KanbanTask) -> some View {
        let currentAssignee = task.displayAssignee ?? L10n.string("默认主分身")
        return Section {
            HStack(spacing: OneDayMetrics.spacingSM) {
                SettingsRowIcon(symbol: "person.crop.circle.badge.checkmark", color: DesignTokens.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("执行分身")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.settingsText)
                    Text(currentAssignee)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.settingsHint)
                }
                Spacer()
                if isAssigningProfile {
                    ProgressView().controlSize(.small)
                } else if !store.readOnly, !availableProfiles.isEmpty {
                    Menu("指派分身") {
                        ForEach(availableProfiles, id: \.name) { profile in
                            Button {
                                Task { await assignProfile(profile, to: task) }
                            } label: {
                                Label(profile.name, systemImage: task.assignee == profile.name ? "checkmark.circle" : "person.crop.circle")
                            }
                        }
                    }
                    .font(.footnote.weight(.medium))
                }
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
            if let assignNotice {
                Text(assignNotice)
                    .font(.footnote)
                    .foregroundStyle(assignFailed ? DesignTokens.danger : DesignTokens.successText)
            }
        } header: {
            SettingsSectionHeader("分身协同与指派")
        }
        .listRowBackground(settingsRowSurface)
    }

    private func assignProfile(_ profile: ProfileItem, to task: KanbanTask) async {
        guard !store.readOnly, !isAssigningProfile else { return }
        isAssigningProfile = true
        assignNotice = nil
        assignFailed = false
        defer { isAssigningProfile = false }
        do {
            try await appState.performAdmin { client, config in
                try await client.kanbanAssignTask(
                    config: config, board: KanbanContract.boardSlug,
                    id: task.id, assignee: profile.name
                )
            }
            await store.loadDetail(appState: appState, id: task.id)
            guard store.detail?.task.assignee == profile.name else {
                assignFailed = true
                assignNotice = L10n.string("暂未确认任务指派结果，请刷新后查看。")
                return
            }
            assignNotice = L10n.format("任务已指派给「%@」。", profile.name)
            Haptics.success()
        } catch {
            assignFailed = true
            assignNotice = (error as? HermesError)?.userMessage ?? error.localizedDescription
            Haptics.error()
        }
    }

    // MARK: - 操作

    private func actionsSection(_ task: KanbanTask) -> some View {
        // 答题走「等你回答」段的专属框，此处不重复列
        let actions = KanbanActionPolicy.actions(for: task)
            .filter { $0 != .answer }
        return Section {
            if acting {
                HStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView().controlSize(.small)
                    Text("正在执行…")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.settingsHint)
                }
            }
            if actions.isEmpty {
                Text("当前状态没有可执行的操作。")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.settingsHint)
            }
            ForEach(actions, id: \.self) { action in
                actionButton(task: task, action: action)
            }
            if let note = store.notes[taskID] {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.danger)
            }
        } header: {
            Text("操作").foregroundStyle(DesignTokens.pageHint)
        }
        .listRowBackground(settingsRowSurface)
    }

    private func actionButton(
        task: KanbanTask, action: KanbanAction
    ) -> some View {
        let gate = KanbanActionPolicy.gate(
            action: action,
            takeoverActive: appState.boxTakeoverActive,
            readOnly: store.readOnly
        )
        return VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
            Button(role: action.isDestructive ? .destructive : nil) {
                if action == .cancel {
                    showCancelConfirm = true
                } else {
                    Task {
                        await store.perform(
                            appState: appState, task: task, action: action
                        )
                    }
                }
            } label: {
                Label(action.title, systemImage: action.systemImage)
            }
            .disabled(acting || !gate.enabled)
            if !gate.enabled, let reason = gate.reason {
                Text(reason)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.settingsHint)
            }
        }
        .confirmAlert(
            isPresented: $showCancelConfirm,
            title: "取消这个任务？",
            message: "运行中的任务会先停止，然后从任务板上删除，无法恢复。",
            actionTitle: "取消任务"
        ) {
            Task {
                await store.perform(
                    appState: appState, task: task, action: .cancel
                )
                // 回读确认任务已消失＝取消生效，自动回列表
                if self.task == nil {
                    dismiss()
                }
            }
        }
    }
}

