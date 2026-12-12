import OneDayCore
import OneDayDesign
import SwiftUI

/// Hermes 原生记忆与有天插件记忆分组呈现，各自使用所属接口。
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
            message: "确认后将从对应数据源永久删除这条记忆。",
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
        Section {
            if let name = store.profileName {
                KeyValueRow("当前档案", value: name)
            } else {
                Text("无法确认当前档案，记忆暂时只读。")
            }
            if let message = store.nativeNotice { InlineError(message) }
            if let message = store.pluginNotice { InlineError(message) }
            if let message = store.notesOnDelete { InlineError(message) }
            if store.lastRefreshFailed { InlineError("刷新失败，显示上次读取的记忆。") }
        } footer: {
            Text("Hermes 原生记忆由当前档案管理。通过右上角新增的记忆保存在有天插件中，供按需检索。")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
        if store.entries.isEmpty {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "brain")
                        .font(DesignTokens.titleText.weight(.light))
                        .foregroundStyle(DesignTokens.tertiaryText)
                    Text("暂无记忆条目")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Text("当前可读取的数据源中没有记忆。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, OneDayMetrics.spacingL)
            } header: {
                SettingsSectionHeader("记忆条目")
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
                ) { _, group in
                    Section {
                        ForEach(group.entries) { entry in
                            let writable = store.writable(entry)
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
                        SettingsSectionHeader(group.title)
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }
            }
        }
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
        }
        .padding(.vertical, 6)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
        .contentShape(Rectangle())
    }
}

/// 详情与编辑操作始终绑定列表中选中的来源。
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
        .task(id: store.entry(id: entryID)) {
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
            message: "确认后将从对应数据源永久删除这条记忆。",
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
        List {
            metaGroup(entry)
            contentGroup(entry)
            if let note = store.notesOnDelete {
                Section {
                    InlineError(note)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
            actionsGroup(entry)
        }
        .settingsListLayout()
    }

    private func metaGroup(_ entry: BridgeMemoryEntry) -> some View {
        Section {
            // 键值行走 KeyValueRow（台账 198 收敛
            // S5 嫌疑页查实：来源/更新时间两行同构造）
            KeyValueRow("来源", value: MemoriesStore.sourceLabel(for: entry))
            KeyValueRow("类别", value: entry.target.label)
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
        _ entry: BridgeMemoryEntry
    ) -> some View {
        let writable = store.writable(entry)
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
                if !writable && !store.proposing {
                    Text("暂时无法核实这条记忆的来源或档案，请下拉刷新。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }
}

/// 新增仅写入插件数据库，编辑只能修改原始来源。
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

    private var saveExplanation: String {
        if case .edit(let entry, _) = mode, !MemoriesStore.isPlugin(entry) {
            let filename = entry.target == .user ? "USER.md" : "MEMORY.md"
            return "保存会更新当前档案的 Hermes 原生记忆文件 \(filename)。"
        }
        return L10n.string("保存到有天插件数据库，供按需检索。不会修改 Hermes 原生记忆文件，也不会自动加入每次对话。")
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
                        Text("编辑会直接更新原始来源，不能切换类别。")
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
                        Text(saveExplanation)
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
            .navigationTitle(isEdit ? "编辑记忆" : "新建插件记忆")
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
