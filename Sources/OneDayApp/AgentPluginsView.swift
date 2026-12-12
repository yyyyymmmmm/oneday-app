import OneDayCore
import OneDayDesign
import SwiftUI

/// Hermes 原生插件管理。随部署包交付的有天插件只在部署中心安装和升级。
struct AgentPluginsView: View {
    @Environment(AppState.self) private var appState

    @State private var installed: [AgentPluginItem] = []
    @State private var catalog: [AgentPluginCatalogEntry] = []
    @State private var autoUpdate = false
    @State private var query = ""
    @State private var isLoading = false
    @State private var busyNames: Set<String> = []
    @State private var isUpdatingAll = false
    @State private var showCustomInstall = false
    /// 卸载确认候选（落点④）：左滑与按钮都先过确认框，
    /// 不再左滑直删
    @State private var uninstallCandidate: AgentPluginItem?
    @State private var errorMessage: String?
    @State private var notice: String?
    @State private var activeTab: PluginTab = .installed
    @Namespace private var tabNamespace

    private enum PluginTab: String, CaseIterable, Identifiable {
        case installed = "已安装"
        case catalog = "精选目录"
        var id: String { rawValue }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var availableUpdates: [AgentPluginItem] {
        installed.filter { $0.updateAvailable && !OneDayPluginSpec.isBundled($0.name) }
    }

    private var updateCount: Int { availableUpdates.count }

    private func displayName(_ plugin: AgentPluginItem) -> String {
        OneDayPluginSpec.isBundled(plugin.name) ? L10n.string("有天") : plugin.name
    }

    private var filteredInstalled: [AgentPluginItem] {
        guard !trimmedQuery.isEmpty else { return installed }
        return installed.filter {
            displayName($0).lowercased().contains(trimmedQuery)
                || ($0.description?.lowercased().contains(trimmedQuery) ?? false)
        }
    }

    private var filteredCatalog: [AgentPluginCatalogEntry] {
        let notInstalled = catalog.filter { !$0.installed }
        guard !trimmedQuery.isEmpty else { return notInstalled }
        return notInstalled.filter {
            $0.name.lowercased().contains(trimmedQuery)
                || ($0.title?.lowercased().contains(trimmedQuery) ?? false)
                || ($0.description?.lowercased().contains(trimmedQuery) ?? false)
        }
    }

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "shippingbox",
                tint: DesignTokens.systemPurple,
                title: "插件",
                subtitle: "管理 Hermes 插件。有天插件由部署中心统一更新。",
                statusText: installed.isEmpty ? nil : "已装 \(installed.count)",
                statusTone: .healthy
            )

            searchAndTabsSection

            if let notice {
                Section {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .listRowBackground(Color.clear)
            }

            if isLoading && installed.isEmpty && catalog.isEmpty {
                Section {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        ProgressView()
                        Text("正在读取插件市场…")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .listRowBackground(Color.clear)
            } else if let errorMessage, installed.isEmpty && catalog.isEmpty {
                Section {
                    InlineError(errorMessage)
                    Button("重试") { Task { await load() } }
                        .foregroundStyle(DesignTokens.accent)
                }
                .listRowBackground(DesignTokens.rowBackground)
            } else {
                switch activeTab {
                case .installed:
                    installedControlsSection
                    installedListSection
                case .catalog:
                    catalogListSection
                }
            }
            kpiSection
        }
        .pageSelectionMotion(activeTab)
        .settingsListLayout()
        .navigationTitle("插件")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showCustomInstall = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("通过地址安装插件")
            }
        }
        .sheet(isPresented: $showCustomInstall) {
            InstallCustomPluginSheet { identifier in
                await installCustom(identifier: identifier)
            }
            .presentationDetents([.medium, .large])
        }
        .refreshable { await load() }
        .task { await load() }
        .confirmAlert(
            isPresented: Binding(
                get: { uninstallCandidate != nil },
                set: { if !$0 { uninstallCandidate = nil } }
            ),
            title: uninstallCandidate.map { "卸载插件「\(displayName($0))」？" } ?? "卸载插件？",
            message: uninstallConfirmMessage,
            actionTitle: "卸载"
        ) {
            if let plugin = uninstallCandidate {
                uninstallCandidate = nil
                Task { await deletePlugin(plugin) }
            }
        }
    }

    /// 卸载确认文案：讲清删文件、可重装；自家插件另讲
    /// 动态点子将不可用（落点④）
    private var uninstallConfirmMessage: String {
        guard let plugin = uninstallCandidate else { return "" }
        if OneDayPluginSpec.isBundled(plugin.name) {
            return "将移除 Hermes 上的有天插件。动态、点子与手机操作等功能会暂停，聊天不受影响。可在部署中心重新安装。"
        }
        return "会删掉 Hermes 上的插件文件，之后可以随时重新安装。重启 Hermes 后生效。"
    }

    private var kpiSection: some View {
        Section {
            SettingsKPIRow(items: [
                .init(title: "已安装", value: "\(installed.count)"),
                .init(
                    title: "可更新",
                    value: "\(updateCount)",
                    valueColor: updateCount > 0 ? DesignTokens.accent : nil
                ),
                .init(title: "精选", value: "\(catalog.filter { !$0.installed }.count)"),
            ])
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private var searchAndTabsSection: some View {
        Section {
            VStack(spacing: OneDayMetrics.spacingSM) {
                SettingsCapsuleSearchBar(
                    placeholder: activeTab == .installed ? "搜索已装插件" : "搜索精选目录",
                    text: $query
                )
                pluginTabSwitcher
            }
            .padding(.vertical, 6)
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowSeparator(.hidden)
    }

    /// Mark the entire unfiltered inventory, including rows outside the viewport.
    private var installedTabIdentifier: String {
        guard activeTab == .installed, trimmedQuery.isEmpty, !appState.isDemo,
              appState.config != nil, !isLoading, errorMessage == nil, busyNames.isEmpty
        else { return "plugins.installed" }
        let matches = installed.filter { OneDayPluginSpec.isBundled($0.name) }
        if matches.count == 1, let plugin = matches.first, plugin.name == OneDayPluginSpec.pluginName,
           plugin.version == "0.3.0" || plugin.version == "v0.3.0" {
            return "plugins.installed.hodie.0.3.0"
        }
        return matches.isEmpty ? "plugins.installed.withoutHodie" : "plugins.installed"
    }

    private var pluginTabSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(PluginTab.allCases) { tab in
                let selected = activeTab == tab
                let label: String = {
                    switch tab {
                    case .installed:
                        return installed.isEmpty ? tab.rawValue : "\(tab.rawValue) (\(installed.count))"
                    case .catalog:
                        let count = catalog.filter { !$0.installed }.count
                        return count == 0 ? tab.rawValue : "\(tab.rawValue) (\(count))"
                    }
                }()
                Button {
                    Haptics.selection()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                        activeTab = tab
                    }
                } label: {
                    Text(label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? DesignTokens.primaryText : DesignTokens.secondaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(DesignTokens.cardSurface)
                                    .matchedGeometryEffect(id: "pluginTabPill", in: tabNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                .accessibilityIdentifier(tab == .installed ? installedTabIdentifier : "plugins.catalog")
            }
        }
        .padding(4)
        .background(DesignTokens.pageBackground, in: Capsule())
    }

    private var installedControlsSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { autoUpdate },
                set: { newValue in
                    Task { await toggleAutoUpdate(newValue) }
                }
            )) {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "arrow.triangle.2.circlepath")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动更新")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Text("无风险变更时后台更新已装插件")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)

            if updateCount > 0 {
                Button {
                    Task { await updateAll() }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "arrow.down.circle")
                        Text(isUpdatingAll ? "正在更新…" : "更新全部可更新插件")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.accent)
                        Spacer()
                        if isUpdatingAll { ProgressView().controlSize(.small) }
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
                .disabled(isUpdatingAll)
            }
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    @ViewBuilder
    private var installedListSection: some View {
        if filteredInstalled.isEmpty {
            Section {
                if trimmedQuery.isEmpty {
                    SettingsEmptyStateCard(
                        symbol: "shippingbox",
                        title: "还没有安装插件",
                        message: "切换到「精选目录」安装，或点右上角 + 用地址安装。",
                        actionTitle: "浏览精选"
                    ) {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                            activeTab = .catalog
                        }
                    }
                } else {
                    Text("没有匹配的已装插件。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        } else {
            Section {
                ForEach(filteredInstalled) { plugin in
                    installedRow(plugin)
                }
            } header: {
                SettingsSectionHeader("已安装")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
    }

    @ViewBuilder
    private var catalogListSection: some View {
        if filteredCatalog.isEmpty {
            Section {
                Text(trimmedQuery.isEmpty ? "精选目录暂时为空。" : "没有匹配的精选插件。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        } else {
            Section {
                ForEach(filteredCatalog) { entry in
                    catalogRow(entry)
                }
            } header: {
                SettingsSectionHeader("可安装")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
    }

    private func installedRow(_ plugin: AgentPluginItem) -> some View {
        let isBusy = busyNames.contains(plugin.name)
        return HStack(spacing: OneDayMetrics.spacingSM) {
            SettingsRowIcon(symbol: "shippingbox")
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(displayName(plugin))
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(1)
                    if let version = plugin.version, !version.isEmpty {
                        Text(version)
                            .font(.caption2.monospaced())
                            .foregroundStyle(DesignTokens.secondaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(DesignTokens.cardSurface, in: Capsule())
                    }
                    if !plugin.enabled {
                        Text("已停用")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                if OneDayPluginSpec.isBundled(plugin.name) {
                    Text("随有天部署包更新")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                } else if let desc = plugin.description, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                if plugin.updateAvailable && !OneDayPluginSpec.isBundled(plugin.name) {
                    Button("更新") {
                        Task { await updatePlugin(plugin) }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(DesignTokens.cardSurface, in: Capsule())
                    .buttonStyle(.plain)
                }
                Toggle("", isOn: Binding(
                    get: { plugin.enabled },
                    set: { newValue in
                        Task { await togglePlugin(plugin, enabled: newValue) }
                    }
                ))
                .labelsHidden()
                // 卸载按钮入口（与左滑同过确认框，落点④）
                Menu {
                    Button(role: .destructive) {
                        uninstallCandidate = plugin
                    } label: {
                        Label("卸载插件", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(
                            width: OneDayMetrics.minTapTarget,
                            height: OneDayMetrics.minTapTarget
                        )
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("插件「\(displayName(plugin))」的更多操作")
                .accessibilityIdentifier(
                    plugin.name == OneDayPluginSpec.pluginName && installedTabIdentifier == "plugins.installed.hodie.0.3.0"
                        ? "plugins.installed.hodie.0.3.0.more" : "plugins.installed.more"
                )
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
        // doneTitle 为 nil＝不涨满、回弹后弹确认框（落点④）
        .springSwipeActions(trailing: [
            .destructive("卸载") {
                uninstallCandidate = plugin
            },
        ])
    }

    private func catalogRow(_ entry: AgentPluginCatalogEntry) -> some View {
        let isBusy = busyNames.contains(entry.name)
        return HStack(spacing: OneDayMetrics.spacingSM) {
            SettingsRowIcon(symbol: "sparkles.rectangle.stack")
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title ?? entry.name)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                if let desc = entry.description, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                Button("安装") {
                    Task { await installCatalog(entry) }
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(DesignTokens.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(DesignTokens.cardSurface, in: Capsule())
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            async let hub = appState.performAdmin { client, config in
                try await client.pluginsHub(config: config)
            }
            async let cat = appState.performAdmin { client, config in
                try await client.pluginsCatalog(config: config)
            }
            async let auto = appState.performAdmin { client, config in
                try await client.pluginsAutoUpdate(config: config)
            }
            let fetchedHub = try await hub
            installed = fetchedHub
            do {
                let entries = try await cat
                catalog = entries.filter {
                    !OneDayPluginSpec.isBundled($0.name) && !OneDayPluginSpec.isBundled($0.identifier)
                }
            } catch {
                catalog = []
                notice = "暂时无法读取插件目录，请稍后重试。"
            }
            if let autoState = try? await auto {
                autoUpdate = autoState.enabled
            }
            errorMessage = nil
        } catch let error as HermesError {
            if installed.isEmpty && catalog.isEmpty {
                errorMessage = error.userMessage
            } else {
                notice = "插件列表刷新失败：\(error.userMessage)"
            }
        } catch {
            if installed.isEmpty && catalog.isEmpty {
                errorMessage = L10n.string("插件市场没读出来，可能是网络或服务暂时没响应。")
            } else {
                notice = "插件列表刷新失败，当前显示上次已加载内容。"
            }
        }
    }

    private func toggleAutoUpdate(_ enabled: Bool) async {
        autoUpdate = enabled
        do {
            let state = try await appState.performAdmin { client, config in
                try await client.setPluginsAutoUpdate(config: config, enabled: enabled)
            }
            autoUpdate = state.enabled
        } catch {
            autoUpdate = !enabled
            notice = (error as? HermesError)?.userMessage ?? "自动更新设置失败。"
        }
    }

    private func togglePlugin(_ plugin: AgentPluginItem, enabled: Bool) async {
        busyNames.insert(plugin.name)
        defer { busyNames.remove(plugin.name) }
        do {
            try await appState.performAdmin { client, config in
                try await client.setAgentPluginEnabled(config: config, name: plugin.name, enabled: enabled)
            }
            await refreshOneDayPluginState(plugin)
            await load()
        } catch {
            notice = (error as? HermesError)?.userMessage ?? "切换插件状态失败。"
        }
    }

    private func updatePlugin(_ plugin: AgentPluginItem) async {
        guard !OneDayPluginSpec.isBundled(plugin.name) else { return }
        busyNames.insert(plugin.name)
        defer { busyNames.remove(plugin.name) }
        do {
            try await appState.performAdmin { client, config in
                try await client.updateAgentPlugin(config: config, name: plugin.name)
            }
            notice = "插件「\(plugin.name)」已更新。"
            await refreshOneDayPluginState(plugin)
            await load()
        } catch {
            notice = (error as? HermesError)?.userMessage ?? "更新插件失败。"
        }
    }

    private func updateAll() async {
        let updates = availableUpdates.filter { !busyNames.contains($0.name) }
        guard !isUpdatingAll, !updates.isEmpty else { return }
        isUpdatingAll = true
        let names = Set(updates.map(\.name))
        busyNames.formUnion(names)
        defer {
            isUpdatingAll = false
            busyNames.subtract(names)
        }
        let account = appState.accountGeneration
        var successes = 0
        for plugin in updates {
            guard !Task.isCancelled, appState.accountGeneration == account else { return }
            do {
                try await appState.performAdmin { client, config in
                    try await client.updateAgentPlugin(config: config, name: plugin.name)
                }
                successes += 1
            } catch {
                continue
            }
        }
        guard appState.accountGeneration == account else { return }
        await load()
        notice = "更新成功 \(successes) 个，失败 \(updates.count - successes) 个。"
    }

    private func deletePlugin(_ plugin: AgentPluginItem) async {
        busyNames.insert(plugin.name)
        defer { busyNames.remove(plugin.name) }
        if OneDayPluginSpec.isBundled(plugin.name) {
            guard let config = appState.config else { return }
            let removed = await OneDayPluginSetupSession.shared.store.uninstall(config: config)
            guard appState.config == config else { return }
            await load()
            notice = removed ? "已卸载有天插件。" : "暂未确认卸载完成，请检查插件状态和 Hermes 服务。"
            return
        }
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteAgentPlugin(config: config, name: plugin.name)
            }
            notice = "已卸载插件「\(plugin.name)」。"
            await load()
        } catch {
            notice = (error as? HermesError)?.userMessage ?? "卸载插件失败。"
        }
    }

    /// 自家插件在通用面被启停/更新后，同步探测一次，
    /// 免得入口行与空态还停在旧状态
    private func refreshOneDayPluginState(_ plugin: AgentPluginItem) async {
        guard OneDayPluginSpec.isBundled(plugin.name) else { return }
        await OneDayPluginSetupSession.shared.probeIfNeeded(
            config: appState.config, force: true
        )
    }

    private func installCatalog(_ entry: AgentPluginCatalogEntry) async {
        guard !OneDayPluginSpec.isBundled(entry.name), !OneDayPluginSpec.isBundled(entry.identifier) else {
            notice = "请在部署中心安装或更新有天插件。"
            return
        }
        busyNames.insert(entry.name)
        defer { busyNames.remove(entry.name) }
        do {
            try await appState.performAdmin { client, config in
                try await client.installAgentPlugin(
                    config: config,
                    identifier: entry.identifier,
                    catalogName: entry.name,
                    enable: true
                )
            }
            notice = "已安装插件「\(entry.title ?? entry.name)」。"
            await load()
        } catch {
            notice = (error as? HermesError)?.userMessage ?? "安装插件失败。"
        }
    }

    private func installCustom(identifier: String) async -> Bool {
        guard !OneDayPluginSpec.isBundled(identifier) else { return false }
        do {
            try await appState.performAdmin { client, config in
                try await client.installAgentPlugin(
                    config: config,
                    identifier: identifier,
                    catalogName: nil,
                    enable: true
                )
            }
            notice = "已安装插件「\(identifier)」。"
            await load()
            return true
        } catch {
            notice = (error as? HermesError)?.userMessage ?? "安装自定义插件失败。"
            return false
        }
    }
}

private struct InstallCustomPluginSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onInstall: (String) async -> Bool

    @State private var identifier = ""
    @State private var isSubmitting = false

    private var trimmed: String {
        identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("插件来源") {
                    TextField("GitHub owner/repo 或插件标识", text: $identifier)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Text(OneDayPluginSpec.isBundled(trimmed)
                         ? "请在部署中心安装或更新有天插件。"
                         : "支持 Hermes 目录名、GitHub 仓库路径（如 owner/repo）或 Git URL。")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .settingsFormLayout()
            .navigationTitle("安装外部插件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "安装中…" : "安装") {
                        Task {
                            isSubmitting = true
                            let ok = await onInstall(trimmed)
                            isSubmitting = false
                            if ok { dismiss() }
                        }
                    }
                    .disabled(trimmed.isEmpty || isSubmitting || OneDayPluginSpec.isBundled(trimmed))
                }
            }
        }
    }
}
