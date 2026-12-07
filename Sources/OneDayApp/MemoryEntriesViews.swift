import OneDayCore
import OneDayDesign
import SwiftUI

/// 展示当前实例的记忆条目，用户修改通过 Hermes 学习节点接口落盘。
struct MemoryEntriesSection: View {
    @Environment(AppState.self) private var appState
    let store: MemoriesStore
    @Binding var searchText: String

    @State private var forgetTarget: BridgeMemoryEntry?

    init(
        store: MemoriesStore,
        searchText: Binding<String> = .constant("")
    ) {
        self.store = store
        self._searchText = searchText
    }

    var body: some View {
        Group {
        switch store.loadState {
        case .loading:
            Section {
                ListSkeletonPlaceholder(rows: 4, showsAvatar: false)
            } header: {
                SettingsSectionHeader("记忆条目")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

        case .notConnected(let message):
            stateSection(title: "还没连上你的服务", message: message)

        case .sourceNotOpened(let message):
            stateSection(title: "记忆条目尚未开通", message: message)

        case .failed(let message):
            Section {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    InlineError(message)
                    Button("重试") {
                        Task { await store.load(appState: appState) }
                    }
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.accent)
                }
                .padding(.vertical, OneDayMetrics.spacingS)
            } header: {
                SettingsSectionHeader("记忆条目")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

        case .ready:
            readyContent
        }
        }
        .confirmAlert(
            isPresented: Binding(
                get: { forgetTarget != nil },
                set: { if !$0 { forgetTarget = nil } }
            ),
            title: "遗忘这条记忆？",
            message: "确认后将从此 Hermes 实例删除这条记忆。",
            actionTitle: "遗忘",
            isDestructive: true
        ) {
            if let entry = forgetTarget {
                Task {
                    store.clearDeleteNote()
                    _ = await store.proposeDelete(
                        appState: appState, entry: entry
                    )
                }
            }
            forgetTarget = nil
        }
    }

    private func stateSection(title: String, message: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .padding(.vertical, OneDayMetrics.spacingS)
            Button("重新检查") {
                Task { await store.load(appState: appState) }
            }
            .font(.rowTitleL)
            .foregroundStyle(DesignTokens.accent)
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        } header: {
            SettingsSectionHeader("记忆条目")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    // MARK: - 就绪态

    @ViewBuilder
    private var readyContent: some View {
        if store.hasProposalRows {
            proposalsSection
        }
        if store.entries.isEmpty {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "brain")
                        .font(DesignTokens.titleText.weight(.light))
                        .foregroundStyle(DesignTokens.tertiaryText)
                    Text("暂无记忆条目")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Text("智能体会在对话中自动积累长期记忆，也可点右上角 + 手动添加。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, OneDayMetrics.spacingL)
            } header: {
                SettingsSectionHeader("记忆条目")
            } footer: {
                if store.memoryGateEnabled == false {
                    Text("写入审批未启用，暂不能新增或修改记忆。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        } else {
            let groups = store.groupedEntries(query: searchText)
            if groups.isEmpty {
                Section {
                    Text(
                        searchText.isEmpty
                            ? "暂无记忆条目"
                            : "没有找到匹配的记忆。"
                    )
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                } header: {
                    SettingsSectionHeader("记忆条目")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else {
                ForEach(
                    Array(groups.enumerated()), id: \.offset
                ) { index, group in
                    Section {
                        ForEach(group.entries) { entry in
                            let writable = !store.hasPendingOperation(entry)
                                && store.memoryGateEnabled != false
                            NavigationLink {
                                MemoryEntryDetailView(store: store, entryID: entry.id)
                            } label: {
                                entryRow(entry)
                            }
                            .springSwipeActions(trailing: [
                                .destructive("遗忘", isEnabled: writable) {
                                    Haptics.selection()
                                    store.clearDeleteNote()
                                    forgetTarget = entry
                                },
                            ])
                        }
                    } header: {
                        SettingsSectionHeader(
                            index == 0
                                ? "记忆条目 · \(group.target.label)"
                                : group.target.label
                        )
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }
            }
        }
    }

    private var proposalsSection: some View {
        Section {
            ForEach(store.proposals) { proposal in
                proposalRow(proposal)
            }
            ForEach(store.externalPending) { record in
                externalPendingRow(record)
            }
        } header: {
            SettingsSectionHeader("待审批修改")
        } footer: {
            Text("批准或驳回在枢纽的审批区进行（聊天页点顶部胶囊打开）；批准后这里会刷新确认结果。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func proposalRow(_ proposal: MemoryProposal) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text("\(proposal.operation.label) · \(proposal.target.label)")
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                if let note = proposal.note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            statusChip(proposal.statusLabel)
        }
        .padding(.vertical, 6)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }

    private func externalPendingRow(_ record: WriteGateRecord) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(record.headline)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Text("上次打开时提交的，还在等审批。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            statusChip("待审批")
        }
        .padding(.vertical, 6)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }

    private func statusChip(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(DesignTokens.accent)
            .padding(.horizontal, OneDayMetrics.spacingS)
            .padding(.vertical, OneDayMetrics.stackGap)
            .background(
                DesignTokens.cardSurface,
                in: Capsule()
            )
    }

    /// 条目行：来源图标 + 清洗后的标签/值 + 时间
    private func entryRow(_ entry: BridgeMemoryEntry) -> some View {
        let parts = MemoryEntryPresentation.fieldParts(of: entry)
        return HStack(spacing: OneDayMetrics.spacingSM) {
            SettingsRowIcon(
                symbol: entry.target == .user
                    ? "person.text.rectangle"
                    : "brain"
            )
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                if let label = parts.label {
                    Text(label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                    Text(parts.value)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                } else {
                    Text(parts.value)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                }
                if entry.updatedAt > 0 {
                Text(AdminFormat.short(
                    Date(timeIntervalSince1970: entry.updatedAt)
                ))
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            if store.hasPendingOperation(entry) {
                statusChip("待审批")
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
        .contentShape(Rectangle())
    }
}

/// 记忆条目详情：全文＋来源＋文件时刻；动作只有
/// 编辑与遗忘，两者都只发起待批（提交后明示去向），
/// 批准后回读确认才算生效——详情内容永远以服务端
/// 回读为准，不本地改字冒充已改。
struct MemoryEntryDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let store: MemoriesStore
    let entryID: String

    @State private var showingEditor = false
    @State private var confirmingForget = false

    var body: some View {
        Group {
            if let entry = store.entry(id: entryID) {
                content(entry)
            } else {
                ContentUnavailableView(
                    "这条记忆已不在",
                    systemImage: "brain",
                    description: Text("它可能已经被遗忘或修改了。")
                )
            }
        }
        .navigationTitle("记忆详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.loadDetail(appState: appState, id: entryID)
        }
        .refreshable {
            await store.load(appState: appState)
            await store.loadDetail(appState: appState, id: entryID)
        }
        .sheet(isPresented: $showingEditor) {
            if let entry = store.entry(id: entryID),
               let detail = store.details[entryID] {
                MemoryEntryEditorView(
                    store: store,
                    mode: .edit(entry: entry, currentContent: detail.content)
                )
            }
        }
        .confirmAlert(
            isPresented: $confirmingForget,
            title: "遗忘这条记忆？",
            message: "确认后将从此 Hermes 实例删除这条记忆。",
            actionTitle: "遗忘",
            isDestructive: true
        ) {
            Task {
                if let entry = store.entry(id: entryID),
                   await store.proposeDelete(
                       appState: appState, entry: entry
                   ) {
                    dismiss()
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ entry: BridgeMemoryEntry) -> some View {
        let pending = store.hasPendingOperation(entry)
        List {
            metaGroup(entry)
            contentGroup(entry)
            if pending {
                Section {
                    Text("这条记忆有一条修改正在待审批，批准前内容保持原样。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.accent)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
            if let note = store.notesOnDelete {
                Section {
                    InlineError(note)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
            actionsGroup(entry, pending: pending)
        }
        .settingsListLayout()
    }

    private func metaGroup(_ entry: BridgeMemoryEntry) -> some View {
        Section {
            // 键值行走 KeyValueRow（台账 198 收敛
            // S5 嫌疑页查实：来源/更新时间两行同构造）
            KeyValueRow("来源", value: entry.target.label)
            if entry.updatedAt > 0 {
                KeyValueRow("更新时间", value: AdminFormat.short(Date(timeIntervalSince1970: entry.updatedAt)))
            }
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func contentGroup(_ entry: BridgeMemoryEntry) -> some View {
        Section {
            if let detail = store.details[entryID] {
                MarkdownText(detail.content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(OneDayMetrics.spacingM)
            } else if let error = store.detailErrors[entryID] {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    InlineError(error)
                    Button("重试") {
                        Task {
                            await store.loadDetail(
                                appState: appState, id: entryID
                            )
                        }
                    }
                    .buttonStyle(.odSecondary)
                }
                .padding(OneDayMetrics.spacingM)
            } else {
                HStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView()
                    Text("正在读取全文…")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .padding(OneDayMetrics.spacingM)
            }
        } header: {
            SettingsSectionHeader("全文")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func actionsGroup(
        _ entry: BridgeMemoryEntry, pending: Bool
    ) -> some View {
        let writable = !pending && store.memoryGateEnabled != false
        return Section {
            VStack(spacing: OneDayMetrics.spacingS) {
                Button {
                    showingEditor = true
                } label: {
                    Label("编辑这条记忆", systemImage: "pencil")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.odSecondary)
                .disabled(!writable || store.details[entryID] == nil)
                Button(role: .destructive) {
                    store.clearDeleteNote()
                    confirmingForget = true
                } label: {
                    Label("遗忘这条记忆", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.odSecondary)
                .disabled(!writable)
                if store.memoryGateEnabled == false {
                    Text("记忆写入审批未启用，暂时不能提交修改或遗忘。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }
}

/// 记忆编辑器（新建/编辑共用）：字段件口径——新建
/// 选目标（长期记忆/用户档案），编辑目标只读；正文
/// TextEditor 全量编辑。提交只发起 propose：成功
/// 即关表单、回列表看「待审批」状态，绝不在本地
/// 把条目改成新内容冒充已生效。
struct MemoryEntryEditorView: View {
    enum Mode {
        case create
        case edit(entry: BridgeMemoryEntry, currentContent: String)
    }

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let store: MemoriesStore
    let mode: Mode

    @State private var target: MemoryTarget = .memory
    @State private var content: String = ""

    private var isEdit: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var validationProblem: String? {
        switch mode {
        case .create:
            return MemoryProposalValidation.problem(
                operation: .create, content: content
            )
        case .edit(_, let currentContent):
            return MemoryProposalValidation.problem(
                operation: .update, content: content,
                originalContent: currentContent
            )
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isEdit {
                        LabeledContent("记到哪里") {
                            Text(target.label)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    } else {
                        Picker("记到哪里", selection: $target) {
                            Text("长期记忆").tag(MemoryTarget.memory)
                            Text("用户档案").tag(MemoryTarget.user)
                        }
                        .pickerStyle(.segmented)
                    }
                } header: {
                    SettingsSectionHeader("目标")
                } footer: {
                    if isEdit {
                        Text("目标文件不能改")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .listRowBackground(DesignTokens.rowBackground)

                Section {
                    TextEditor(text: $content)
                        .frame(minHeight: 160)
                } header: {
                    SettingsSectionHeader("内容")
                } footer: {
                    if let problem = validationProblem {
                        Text(problem)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.danger)
                    } else if let error = store.proposeError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.danger)
                    } else {
                        Text("保存后，新会话会读取更新的记忆。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .listRowBackground(DesignTokens.rowBackground)

                Section {
                    Button(store.proposing ? "保存中…" : "保存") {
                        Task { await submit() }
                    }
                    .disabled(
                        store.proposing || validationProblem != nil
                    )
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(
                        store.proposing || validationProblem != nil
                            ? DesignTokens.tertiaryText
                            : DesignTokens.accent
                    )
                }
                .listRowBackground(DesignTokens.rowBackground)
            }
            .settingsFormLayout()
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DesignTokens.pageBackground)
            .navigationTitle(isEdit ? "编辑记忆" : "新建记忆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if case .edit(let entry, let currentContent) = mode {
                    target = entry.target
                    if content.isEmpty { content = currentContent }
                }
            }
        }
        .fullscreenPopBridge()
    }

    private func submit() async {
        store.clearProposeError()
        let ok: Bool
        switch mode {
        case .create:
            ok = await store.proposeCreate(
                appState: appState, target: target, content: content
            )
        case .edit(let entry, let currentContent):
            ok = await store.proposeUpdate(
                appState: appState, entry: entry,
                currentContent: currentContent, newContent: content
            )
        }
        if ok { dismiss() }
    }
}
