import OneDayCore
import OneDayDesign
import SwiftUI

/// 显示 Dashboard 当前档案下的工具配置，实际会话可用的工具由对应平台决定。
struct ToolsetsSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var store = ToolsetsStore()
    @State private var selectedName: String?
    @State private var configuringBackend: TerminalBackend?
    @State private var searchMode: SearchMode?
    @State private var searchBusy = false
    @State private var searchError: String?
    @State private var searchRequest = UUID()

    private enum SearchMode: String {
        case auto, on, off
    }

    private var enabledToolsetCount: Int {
        store.list?.data.filter(\.enabled).count ?? 0
    }

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "wrench.and.screwdriver.fill",
                tint: DesignTokens.accent,
                title: L10n.string("工具集"),
                subtitle: L10n.string("工具开关和执行环境。"),
                statusText: store.list.map { L10n.format("已开 %@/%@", String(enabledToolsetCount), String($0.data.count)) },
                statusTone: enabledToolsetCount > 0 ? .healthy : .neutral
            )

            if let list = store.list {
                DisclosureGroup("统计") {
                    SettingsKPIRow(items: [
                        .init(title: L10n.string("工具集"), value: "\(list.data.count)"),
                        .init(title: L10n.string("已启用"), value: "\(enabledToolsetCount)", valueColor: DesignTokens.successText),
                        .init(title: L10n.string("终端后端"), value: "\(store.backends?.backends.count ?? 0)"),
                    ])
                }
                .foregroundStyle(DesignTokens.primaryText)
                .listRowBackground(DesignTokens.rowBackground)
            }

            content
            if let message = store.refreshError {
                Section { InlineError(message) }
            }
        }
        .settingsListLayout()
        .navigationTitle("工具集")
        .modifier(SettingsDetailTitle())
        .task(id: appState.accountGeneration) {
            searchRequest = UUID()
            searchMode = nil
            searchBusy = false
            searchError = nil
            await reload()
        }
        .refreshable { await reload() }
        .navigationDestination(item: $selectedName) { name in
            ToolsetDetailView(store: store, name: name)
        }
        .sheet(item: $configuringBackend) { backend in
            TerminalBackendConfigSheet(backend: backend)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let note = store.note {
            Section {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(
                        store.noteIsProblem
                            ? DesignTokens.danger : DesignTokens.secondaryText
                    )
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
        switch store.state {
        case .idle, .loading:
            Section {
                SettingsInlineLoadingRow(message: L10n.string("正在读取工具集…"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        case .unavailable(let message), .failed(let message):
            Section {
                SettingsEmptyStateCard(
                    symbol: "exclamationmark.triangle",
                    title: L10n.string("工具集读取失败"),
                    message: message,
                    actionTitle: L10n.string("重新加载")
                ) {
                    Task { await reload() }
                }
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        case .ready:
            readyContent
        }
    }

    @ViewBuilder
    private var readyContent: some View {
        if let list = store.list {
            Section {
                if list.data.isEmpty {
                    Text("当前服务器没有可配置的工具集。")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                ForEach(list.data) { row in
                    toolsetRow(row)
                }
            } header: {
                SettingsSectionHeader(L10n.string("服务器工具集"))
            } footer: {
                Text("不同平台和会话可用的工具可能不同。")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
        toolSearchSection
        backendsSection
    }

    private var toolSearchSection: some View {
        Section {
            if let current = searchMode {
                Picker(L10n.string("按需加载工具"), selection: Binding(
                    get: { current },
                    set: { selected in
                        guard selected != current, !searchBusy else { return }
                        let owner = appState.accountGeneration
                        Task {
                            guard owner == appState.accountGeneration else { return }
                            await syncSearchMode(change: selected)
                        }
                    }
                )) {
                    Text("自动").tag(SearchMode.auto)
                    Text("开启").tag(SearchMode.on)
                    Text("关闭").tag(SearchMode.off)
                }
                .font(.rowTitleL)
                .disabled(searchBusy)
            } else if searchBusy {
                SettingsInlineLoadingRow(message: L10n.string("正在读取按需加载设置…"))
            }
            if let searchError { InlineError(searchError) }
        } header: {
            SettingsSectionHeader(L10n.string("按需加载"))
        } footer: {
            Text("自动模式由服务器决定哪些工具在使用时加载。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func reload() async {
        let owner = appState.accountGeneration
        await store.load(appState: appState)
        guard owner == appState.accountGeneration, !Task.isCancelled,
              case .ready = store.state, store.refreshError == nil else { return }
        await syncSearchMode()
    }

    /// 只有 Picker 的用户操作携带 change。初次进入、重试和下拉均只读。
    private func syncSearchMode(change: SearchMode? = nil) async {
        guard appState.config != nil, !searchBusy else { return }
        let owner = appState.accountGeneration
        let id = UUID()
        searchRequest = id
        searchBusy = true
        searchError = nil
        defer { if id == searchRequest { searchBusy = false } }
        do {
            if let change {
                try await appState.applyDashboardConfig([
                    "tools": .object(["tool_search": .object(["enabled": .string(change.rawValue)])])
                ])
                guard owner == appState.accountGeneration, id == searchRequest else { return }
            }
            let config = try await appState.readDashboardConfig()
            guard owner == appState.accountGeneration, id == searchRequest, !Task.isCancelled else { return }
            let raw = config["tools"]?.objectValue?["tool_search"]?.objectValue?["enabled"]
            switch raw {
            case .string(let value): searchMode = SearchMode(rawValue: value.lowercased())
            case .bool(let enabled): searchMode = enabled ? .on : .off
            default: searchMode = nil
            }
            if searchMode == nil {
                searchError = "服务器未提供可识别的按需加载设置。"
            } else if let change, change != searchMode {
                searchError = "服务器未确认修改，已显示最新设置。"
            }
        } catch {
            guard owner == appState.accountGeneration, id == searchRequest, !Task.isCancelled else { return }
            searchMode = nil
            searchError = change == nil
                ? "暂时无法读取按需加载设置，请下拉刷新。"
                : "暂时无法确认修改结果，请下拉刷新。"
        }
    }

    private func toolsetRow(_ row: ToolsetRow) -> some View {
        return HStack(spacing: OneDayMetrics.spacingSM) {
            Button {
                selectedName = row.name
            } label: {
                VStack(
                    alignment: .leading,
                    spacing: OneDayMetrics.spacingMicro
                ) {
                    Text(row.displayLabel)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    if !row.description.isEmpty,
                       ServerLabels.isChineseText(row.description) {
                        Text(row.description)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                    HStack(
                        spacing: OneDayMetrics.spacingXS
                    ) {
                        if !row.configured {
                            Text("未配置")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.warningText)
                        }
                        if let platform = row.platformLabel, row.platform != "cli", !platform.isEmpty {
                            Text(platform)
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Text("\(row.tools.count) 个工具")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: OneDayMetrics.spacingS)
            Toggle(
                "",
                isOn: Binding(
                    get: { row.enabled },
                    set: { newValue in
                        Task {
                            await store.toggle(
                                row, to: newValue,
                                appState: appState
                            )
                        }
                    }
                )
            )
            .labelsHidden()
            .accessibilityIdentifier("tools.enabled.\(row.name)")
            .disabled(store.togglingNames.contains(row.name))
            .accessibilityLabel(
                "\(row.displayLabel)，\(row.enabled ? L10n.string("已启用") : L10n.string("已停用"))"
            )
        }
    }

    // MARK: 终端后端（列表页尾独立段，§358 施工口径）

    @ViewBuilder
    private var backendsSection: some View {
        Section {
            if let backends = store.backends {
                if backends.backends.isEmpty {
                    Text("暂无可用终端后端。")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                ForEach(backends.backends) { backend in
                    backendRow(backend)
                }
            } else if store.backendsUnread {
                Text("终端后端读取失败，请下拉刷新重试。")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        } header: {
            SettingsSectionHeader(L10n.string("终端后端"))
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func backendRow(_ backend: TerminalBackend) -> some View {
        let isActive = store.backends?.active == backend.name
            || backend.active
        return Button {
            if !isActive {
                Task {
                    await store.selectBackend(
                        backend, appState: appState
                    )
                }
            }
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                VStack(
                    alignment: .leading,
                    spacing: OneDayMetrics.spacingMicro
                ) {
                    Text(backend.displayLabel)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Text(backendStatusText(backend))
                        .font(.caption)
                        .foregroundStyle(
                            backend.status == .ready
                                ? DesignTokens.secondaryText
                                : DesignTokens.warningText
                        )
                    if !backend.detail.isEmpty {
                        Text(backend.detail)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: OneDayMetrics.spacingS)
                if store.selectingBackend {
                    ProgressView()
                } else {
                    HStack(spacing: 10) {
                        if isActive {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(DesignTokens.accent)
                                .accessibilityHidden(true)
                        }
                        Button {
                            Haptics.impact(.soft)
                            configuringBackend = backend
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(DesignTokens.secondaryText)
                                .frame(width: 30, height: 30)
                                .background(DesignTokens.cardSurface, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("配置 \(backend.displayLabel) 参数")
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.selectingBackend)
        .accessibilityLabel(
            "\(backend.displayLabel)，\(backendStatusText(backend))\(isActive ? L10n.string("，当前使用") : "")"
        )
    }

    private func backendStatusText(
        _ backend: TerminalBackend
    ) -> String {
        switch backend.status {
        case .ready: return L10n.string("就绪")
        case .needsSetup: return L10n.string("还没配置好")
        case .unavailable: return L10n.string("不可用")
        case .other(let raw): return raw.isEmpty ? L10n.string("状态未知") : raw
        }
    }
}

// MARK: - 详情（细调）

/// 工具集详情：基本（说明/开关/工具清单）＋服务商＋
/// 模型＋密钥状态四段。细调写口（provider/model）走
/// 9119 会话面、写全局 config——页脚如实标注全平台
/// 生效；密钥只显状态、不做录入入口（一期口径）
struct ToolsetDetailView: View {
    let store: ToolsetsStore
    let name: String
    @Environment(AppState.self) private var appState
    @State private var envDrafts: [String: String] = [:]
    @State private var savingEnv = false
    @State private var runningPostSetup = false
    @State private var grantingComputerUse = false
    @State private var actionFeedback: String?
    @State private var actionIsError = false

    private var row: ToolsetRow? {
        store.list?.row(named: name)
    }

    var body: some View {
        List {
            if let row {
                basicSection(row)
            }
            if let note = store.detailNote {
                Section {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(
                            store.detailNoteIsProblem
                                ? DesignTokens.danger
                                : DesignTokens.secondaryText
                        )
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
            detailSections
        }
        .settingsListLayout()
        .navigationTitle(row?.displayLabel ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.loadDetail(name: name, appState: appState)
        }
    }

    private func basicSection(_ row: ToolsetRow) -> some View {
        return Section {
            if !row.description.isEmpty {
                Text(row.description)
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            Toggle(L10n.string("启用"), isOn: Binding(
                    get: { row.enabled },
                    set: { newValue in
                        Task {
                            await store.toggle(
                                row, to: newValue,
                                appState: appState
                            )
                        }
                    }
                )
            )
            .disabled(store.togglingNames.contains(row.name))
            if !row.tools.isEmpty {
                DisclosureGroup(
                    L10n.format("包含的工具（%@）", String(row.tools.count))
                ) {
                    ForEach(row.tools, id: \.self) { tool in
                        Text(tool)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
            }
        } header: {
            SettingsSectionHeader(L10n.string("基本"))
        } footer: {
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingXS
            ) {
                if let platform = row.platformLabel, !platform.isEmpty {
                    Text("适用平台为 \(platform)")
                }
                if !row.configured {
                    Text("当前尚未完成配置，请在下方检查服务商与密钥状态。")
                }
            }
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    @ViewBuilder
    private var detailSections: some View {
        if store.detail.loading {
            Section {
                HStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView()
                    Text("正在读取配置…")
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        } else {
            providerSection
            modelSection
            envSection
        }
    }

    @ViewBuilder
    private var providerSection: some View {
        if let panel = store.detail.panel,
           !panel.providers.isEmpty {
            Section {
                ForEach(panel.providers) { provider in
                    providerRow(provider, panel: panel)
                }
            } header: {
                SettingsSectionHeader(L10n.string("服务商"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        } else if store.detail.panelFailed {
            Section {
                Text("服务商清单读取失败，请返回重试。")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            } header: {
                SettingsSectionHeader(L10n.string("服务商"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
    }

    private func providerRow(
        _ provider: ToolsetProvider, panel: ToolsetConfigPanel
    ) -> some View {
        let isActive = panel.activeProvider == provider.name
            || provider.isActive
        return Button {
            if !isActive {
                Task {
                    await store.selectProvider(
                        provider, appState: appState
                    )
                }
            }
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                VStack(
                    alignment: .leading,
                    spacing: OneDayMetrics.spacingMicro
                ) {
                    HStack(
                        spacing: OneDayMetrics.spacingXS
                    ) {
                        Text(provider.name)
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        if !provider.badge.isEmpty {
                            Text(provider.badge)
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    if !provider.tag.isEmpty {
                        Text(provider.tag)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                    if provider.requiresNousAuth {
                        Text("需要 Nous 账号授权")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.warningText)
                    }
                }
                Spacer(minLength: OneDayMetrics.spacingS)
                if store.detailBusy {
                    ProgressView()
                } else if isActive {
                    Image(systemName: "checkmark")
                        .font(
                            .system(
                                size: FrameworkIcon.smallGlyphSize,
                                weight: .semibold
                            )
                        )
                        .foregroundStyle(DesignTokens.accent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.detailBusy)
        .accessibilityLabel(
            "\(provider.name)\(isActive ? L10n.string("，当前使用") : "")"
        )
    }

    @ViewBuilder
    private var modelSection: some View {
        if let catalog = store.detail.catalog,
           catalog.hasModels, !catalog.models.isEmpty {
            Section {
                ForEach(catalog.models) { model in
                    modelRow(model, catalog: catalog)
                }
            } header: {
                SettingsSectionHeader(L10n.string("后端模型"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        } else if store.detail.catalogFailed {
            Section {
                Text("模型目录读取失败，请返回重试。")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            } header: {
                SettingsSectionHeader(L10n.string("后端模型"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
    }

    private func modelRow(
        _ model: ToolsetModelOption,
        catalog: ToolsetModelCatalog
    ) -> some View {
        let isCurrent = catalog.current == model.id
        return Button {
            if !isCurrent {
                Task {
                    await store.selectModel(
                        model, appState: appState
                    )
                }
            }
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                VStack(
                    alignment: .leading,
                    spacing: OneDayMetrics.spacingMicro
                ) {
                    Text(model.displayName)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    HStack(
                        spacing: OneDayMetrics.spacingXS
                    ) {
                        if catalog.defaultModel == model.id {
                            Text("默认")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        if !model.speed.isEmpty {
                            Text(model.speed)
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        if !model.price.isEmpty {
                            Text(model.price)
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    if !model.strengths.isEmpty {
                        Text(model.strengths)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: OneDayMetrics.spacingS)
                if store.detailBusy {
                    ProgressView()
                } else if isCurrent {
                    Image(systemName: "checkmark")
                        .font(
                            .system(
                                size: FrameworkIcon.smallGlyphSize,
                                weight: .semibold
                            )
                        )
                        .foregroundStyle(DesignTokens.accent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(store.detailBusy)
        .accessibilityLabel(
            "\(model.displayName)\(isCurrent ? L10n.string("，当前使用") : "")"
        )
    }

    /// 密钥与初始化段：支持直写服务端工具集环境变量、一键初始化及电脑操控授权
    @ViewBuilder
    private var envSection: some View {
        if let panel = store.detail.panel {
            var seen = Set<String>()
            let envVars = panel.providers
                .flatMap(\.envVars)
                .filter { seen.insert($0.key).inserted }
            if !envVars.isEmpty {
                Section {
                    ForEach(envVars, id: \.key) { envVar in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: OneDayMetrics.spacingSM) {
                                Text(envVar.key)
                                    .font(.footnote.monospaced().weight(.medium))
                                    .foregroundStyle(DesignTokens.primaryText)
                                Spacer()
                                SettingsStatusPill(
                                    text: envVar.isSet ? L10n.string("已配置") : L10n.string("未配置"),
                                    tone: envVar.isSet ? .healthy : .warning
                                )
                            }
                            if !envVar.prompt.isEmpty {
                                Text(envVar.prompt)
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .lineLimit(2)
                            }
                            SecureField(
                                envVar.isSet ? L10n.string("输入新值以覆盖（留空不变）") : L10n.format("输入 %@", envVar.key),
                                text: Binding(
                                    get: { envDrafts[envVar.key] ?? "" },
                                    set: { envDrafts[envVar.key] = $0 }
                                )
                            )
                            .font(.callout.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        }
                        .padding(.vertical, 4)
                    }

                    Button {
                        Task { await saveEnvDrafts() }
                    } label: {
                        HStack(spacing: OneDayMetrics.spacingS) {
                            if savingEnv {
                                ProgressView().controlSize(.small)
                            } else {
                                SettingsRowIcon(symbol: "key", color: DesignTokens.accent)
                            }
                            Text(savingEnv ? L10n.string("正在写入密钥…") : L10n.string("保存已填写的密钥"))
                                .font(.rowTitleL.weight(.medium))
                                .foregroundStyle(DesignTokens.accent)
                            Spacer()
                        }
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    }
                    .disabled(savingEnv || envDrafts.values.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                } header: {
                    SettingsSectionHeader(L10n.string("密钥配置"))
                } footer: {
                    Text("提交后直接写入服务端工具集环境，仅更新本次填写的项。")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }

        Section {
            Button {
                Task { await triggerPostSetup() }
            } label: {
                HStack(spacing: OneDayMetrics.spacingS) {
                    if runningPostSetup {
                        ProgressView().controlSize(.small)
                    } else {
                        SettingsRowIcon(symbol: "wand.and.stars")
                    }
                    Text(runningPostSetup ? L10n.string("正在执行初始化…") : L10n.string("执行工具集初始化 (Post-Setup)"))
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .disabled(runningPostSetup)

            if name.lowercased().contains("computer") || name.lowercased().contains("desktop") || name.lowercased().contains("gui") {
                Button {
                    Task { await requestComputerUseGrant() }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        if grantingComputerUse {
                            ProgressView().controlSize(.small)
                        } else {
                            SettingsRowIcon(symbol: "hand.raised", color: DesignTokens.accent)
                        }
                        Text(grantingComputerUse ? L10n.string("正在请求授权…") : L10n.string("授予电脑操控权限 (Computer Use)"))
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.accent)
                        Spacer()
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
                .disabled(grantingComputerUse)
            }

            if let actionFeedback {
                SettingsInlineBanner(
                    symbol: actionIsError ? "exclamationmark.triangle" : "checkmark.circle",
                    message: actionFeedback,
                    tone: actionIsError ? .error : .healthy
                )
                .padding(.vertical, 4)
            }
        } header: {
            SettingsSectionHeader(L10n.string("初始化与权限"))
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func saveEnvDrafts() async {
        let payload = envDrafts.compactMapValues { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard !payload.isEmpty else { return }
        savingEnv = true
        actionFeedback = nil
        defer { savingEnv = false }
        do {
            try await appState.performAdmin { client, config in
                try await client.saveToolsetEnv(config: config, name: name, env: payload)
            }
            envDrafts = [:]
            actionIsError = false
            actionFeedback = L10n.format("已保存 %@ 项工具集密钥", String(payload.count))
            Haptics.success()
            await store.loadDetail(name: name, appState: appState)
        } catch {
            actionIsError = true
            actionFeedback = error.localizedDescription
            Haptics.error()
        }
    }

    private func triggerPostSetup() async {
        runningPostSetup = true
        actionFeedback = nil
        defer { runningPostSetup = false }
        do {
            let receipt = try await appState.performAdmin { client, config in
                try await client.runToolsetPostSetup(config: config, name: name)
            }
            actionIsError = !receipt.ok
            actionFeedback = receipt.message
            Haptics.success()
            await store.loadDetail(name: name, appState: appState)
        } catch {
            actionIsError = true
            actionFeedback = error.localizedDescription
            Haptics.error()
        }
    }

    private func requestComputerUseGrant() async {
        grantingComputerUse = true
        actionFeedback = nil
        defer { grantingComputerUse = false }
        do {
            let receipt = try await appState.performAdmin { client, config in
                try await client.grantComputerUsePermissions(config: config)
            }
            actionIsError = !receipt.ok
            actionFeedback = receipt.message
            Haptics.success()
        } catch {
            actionIsError = true
            actionFeedback = error.localizedDescription
            Haptics.error()
        }
    }
}
