import OneDayDesign
import OneDayCore
import SwiftUI

struct MemoryView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        AccountMemoryView().id(appState.accountGeneration)
    }
}

private struct AccountMemoryView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @State private var status: MemoryStatus?
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var toast: AppToast?
    @State private var memoriesStore = MemoriesStore()
    @State private var learningStore = LearningGraphStore()
    @State private var showMemoryAdvancedSheet = false
    var body: some View {
        List {
            Section {
                NavigationLink {
                    MemoryEntriesPage(store: memoriesStore)
                } label: { Label("长期记忆", systemImage: "text.book.closed") }
                NavigationLink {
                    List { LearningMemorySection(store: learningStore) }
                        .settingsListLayout().navigationTitle("经验沉淀")
                        .refreshable { await learningStore.load(appState: appState) }
                } label: { Label("经验沉淀", systemImage: "lightbulb") }
            }
            .foregroundStyle(DesignTokens.settingsText)
            .listRowBackground(settingsRowSurface)
            Section {
                Button { showMemoryAdvancedSheet = true } label: {
                    Label("高级管理", systemImage: "slider.horizontal.3").foregroundStyle(DesignTokens.settingsText)
                }
            }
            .listRowBackground(settingsRowSurface)
        }
        .settingsListLayout()
        .tint(DesignTokens.accent)
        .navigationTitle("记忆")
        .modifier(SettingsDetailTitle())
        .appToast($toast)
        .refreshable {
            await load()
            await memoriesStore.load(appState: appState)
            await learningStore.load(appState: appState)
        }
        .task {
            await load()
            await memoriesStore.loadIfNeeded(appState: appState)
            await learningStore.loadIfNeeded(appState: appState)
        }
        .sheet(isPresented: $showMemoryAdvancedSheet) {
            MemoryAdvancedView(
                status: $status,
                errorMessage: $errorMessage,
                isLoading: $isLoading,
                toast: $toast,
                reload: load
            )
        }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            status = try await appState.performAdmin { client, config in
                try await client.memoryStatus(config: config)
            }
            errorMessage = nil
        } catch {
            errorMessage = (error as? HermesError)?.userMessage ?? "记忆状态没读出来，可能是网络或服务暂时没响应"
        }
    }
}

/// 记忆高级管理：提供方、内置文件、四层记忆与重置，与主列表分离以减轻首屏负担。
struct MemoryAdvancedView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.dismiss) private var dismiss

    @Binding var status: MemoryStatus?
    @Binding var errorMessage: String?
    @Binding var isLoading: Bool
    @Binding var toast: AppToast?
    var reload: () async -> Void

    @State private var showClearOptions = false
    @State private var resetTarget: String?

    var body: some View {
        NavigationStack {
            List {
                if let status {
                    builtinSection(status)
                    providersSection(status)
                    resetSection
                } else if let errorMessage {
                    Section {
                        InlineError(errorMessage)
                        Button("重试") { Task { await reload() } }
                            .foregroundStyle(DesignTokens.accent)
                    }
                    .listRowBackground(settingsRowSurface)
                } else {
                    Section {
                        ListSkeletonPlaceholder(rows: 4, showsAvatar: false)
                    }
                    .listRowBackground(Color.clear)
                }

                LayeredMemorySection()
            }
            .settingsListLayout()
            .tint(DesignTokens.accent)
            .navigationTitle("高级管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .refreshable { await reload() }
            // 287 件六：两段都换系统 .alert——第一段
            // 三选一用多钮承载，第二段走统一确认封装
            // （标题按范围点名对象，不再用「确认清空？」）
            .blurScaleAlert(Text("选择要清空的范围"), isPresented: $showClearOptions) {
                Button("清空全部记忆与档案", role: .destructive) {
                    resetTarget = "all"
                }
                Button("仅清空长期记忆（MEMORY）", role: .destructive) {
                    resetTarget = "memory"
                }
                Button("仅清空用户档案（USER）", role: .destructive) {
                    resetTarget = "user"
                }
                Button("取消", role: .cancel) {}
            }
            .confirmAlert(
                isPresented: Binding(
                    get: { resetTarget != nil },
                    set: { if !$0 { resetTarget = nil } }
                ),
                title: resetTitle,
                message: resetDescription,
                actionTitle: "清空"
            ) {
                if let target = resetTarget {
                    Task { await reset(target) }
                }
                resetTarget = nil
            }
        }
        .fullscreenPopBridge()
    }

    /// 清空确认标题（287 件六）：按所选范围点名对象
    private var resetTitle: String {
        switch resetTarget {
        case "memory":
            return "清空长期记忆？"
        case "user":
            return "清空用户档案？"
        default:
            return "清空全部记忆与档案？"
        }
    }

    private var resetDescription: String {
        switch resetTarget {
        case "memory":
            return "将删除内置记忆文件（MEMORY），用户档案文件保留。此操作不可恢复。"
        case "user":
            return "将删除内置用户文件（USER），记忆文件保留。此操作不可恢复。"
        default:
            return "将删除全部内置记忆文件（MEMORY 与 USER）。此操作不可恢复。"
        }
    }

    private func providersSection(_ status: MemoryStatus) -> some View {
        let builtinActive = (status.active ?? "").isEmpty
        return Section {
            HStack(spacing: OneDayMetrics.spacingSM) {
                SettingsRowIcon(symbol: "internaldrive")
                Text("内置记忆")
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.settingsText)
                Spacer()
                if builtinActive {
                    SettingsStatusPill(text: "使用中", tone: .healthy)
                }
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)

            ForEach(status.providers) { provider in
                NavigationLink {
                    MemoryProviderConfigView(
                        provider: provider,
                        isActive: isActive(provider, in: status)
                    )
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "brain")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(provider.name)
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.settingsText)
                            if let desc = provider.description, !desc.isEmpty,
                               ServerLabels.isChineseText(desc) {
                                Text(desc)
                                    .font(.footnote)
                                    .foregroundStyle(DesignTokens.settingsHint)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        if isActive(provider, in: status) {
                            SettingsStatusPill(text: "使用中", tone: .healthy)
                        }
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
            }
        } header: {
            SettingsSectionHeader("记忆提供方")
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func isActive(
        _ provider: MemoryStatus.MemoryProvider, in status: MemoryStatus
    ) -> Bool {
        status.active == provider.name
    }

    private func builtinSection(_ status: MemoryStatus) -> some View {
        Section {
            SettingsValueRow(
                symbol: "doc.text",
                tint: DesignTokens.accent,
                title: "MEMORY（长期记忆）",
                value: status.builtinFiles["memory"].map { AdminFormat.count($0) } ?? "—",
                monospaced: true
            )
            SettingsValueRow(
                symbol: "person.text.rectangle",
                tint: DesignTokens.accent,
                title: "USER（用户档案）",
                value: status.builtinFiles["user"].map { AdminFormat.count($0) } ?? "—",
                monospaced: true
            )
        } header: {
            SettingsSectionHeader("内置记忆文件")
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private var resetSection: some View {
        Section {
            Button(role: .destructive) {
                Haptics.impact(.light)
                showClearOptions = true
            } label: {
                Text("清空记忆…")
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.danger)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: OneDayMetrics.settingsRowHeight,
                        alignment: .center
                    )
            }
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func reset(_ target: String) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.resetMemory(config: config, target: target)
            }
            toast = AppToast.info("已重置。新的记忆会从下一次对话重新积累。")
            await reload()
        } catch {
            toast = AppToast.error(
                (error as? HermesError)?.userMessage ?? "重置失败，请稍后再试。"
            )
        }
    }
}

/// 记忆提供方配置页：字段表单（GET …/config 的 fields 驱动）＋切换当前提供方
struct MemoryProviderConfigView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    let provider: MemoryStatus.MemoryProvider
    let isActive: Bool

    @State private var config: MemoryProviderConfig?
    @State private var values: [String: String] = [:]
    @State private var errorMessage: String?
    @State private var isSaving = false
    @State private var isSwitching = false
    // 287 件六：切换记忆提供方是纯切换，确认已摘
    // （showSwitchConfirm 状态随之退役）
    @State private var toast: AppToast?

    var body: some View {
        List {
            statusGroup
            if let config, !config.fields.isEmpty {
                fieldsGroup(config)
            } else if let errorMessage {
                Section {
                    InlineError(errorMessage)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else if config != nil {
                Section {
                    Text("该提供方没有可配置项。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.pageHint)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else {
                Section {
                    ListSkeletonPlaceholder(rows: 3, showsAvatar: false)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }
        .settingsListLayout()
        .tint(DesignTokens.accent)
        .navigationTitle(provider.name)
        .navigationBarTitleDisplayMode(.inline)
        .appToast($toast)
        .task { await load() }
    }

    @ViewBuilder
    private var statusGroup: some View {
        Section {
            KeyValueRow("可用", value: provider.available == true ? "是" : "否")
            KeyValueRow("已配置", value: provider.configured == true ? "是" : "否")
            if let state = provider.status, !state.isEmpty {
                KeyValueRow("状态", value: state)
            }
        } header: {
            SettingsSectionHeader("状态")
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
        if !isActive {
            Section {
                Button(isSwitching ? "切换中…" : "切换为当前提供方") {
                    Task { await switchProvider() }
                }
                .buttonStyle(.odPrimary)
                .disabled(isSwitching)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
    }

    @ViewBuilder
    private func fieldsGroup(_ config: MemoryProviderConfig) -> some View {
        Section {
            ForEach(config.fields) { field in
                fieldRow(field)
            }
        } header: {
            SettingsSectionHeader("配置")
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
        Section {
            Button(isSaving ? "保存中…" : "保存配置") {
                Task { await save(config) }
            }
            .primaryAction(isLoading: isSaving)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func fieldRow(_ field: MemoryProviderConfig.Field) -> some View {
        FieldRow(label: field.label ?? field.key) {
            Group {
                if field.kind == "secret" || field.kind == "password" {
                    SecureField(
                        field.isSet == true ? "已设置（输入新值替换）" : (field.placeholder ?? ""),
                        text: binding(for: field)
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                } else {
                    TextField(
                        field.placeholder ?? "",
                        text: binding(for: field)
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
            }
        }
    }

    private func binding(for field: MemoryProviderConfig.Field) -> Binding<String> {
        Binding(
            get: { values[field.key] ?? field.value?.stringValue ?? "" },
            set: { values[field.key] = $0 }
        )
    }

    private func load() async {
        do {
            let loaded = try await appState.performAdmin { client, config in
                try await client.memoryProviderConfig(config: config, name: provider.name)
            }
            config = loaded
            errorMessage = nil
        } catch {
            errorMessage = (error as? HermesError)?.userMessage ?? "配置没读出来，可能是网络或服务暂时没响应"
        }
    }

    private func save(_ config: MemoryProviderConfig) async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        var changed: [String: JSONValue] = [:]
        for field in config.fields {
            if let value = values[field.key],
               value != (field.value?.stringValue ?? "") {
                changed[field.key] = .string(value)
            }
        }
        guard !changed.isEmpty else {
            toast = .info("没有改动。")
            return
        }
        do {
            try await appState.performAdmin { client, config in
                try await client.updateMemoryProviderConfig(
                    config: config, name: provider.name, values: changed
                )
            }
            values = [:]
            toast = .info("已保存。")
            await load()
        } catch {
            toast = .error(
                (error as? HermesError)?.userMessage ?? "保存失败，请稍后再试。"
            )
        }
    }

    private func switchProvider() async {
        isSwitching = true
        defer { isSwitching = false }
        do {
            try await appState.performAdmin { client, config in
                try await client.setMemoryProvider(config: config, name: provider.name)
            }
            toast = .info("已切换。返回上一页可看到新的当前提供方。")
        } catch {
            toast = .error(
                (error as? HermesError)?.userMessage ?? "切换失败，请稍后再试。"
            )
        }
    }
}
