import OneDayDesign
import OneDayCore
import SwiftUI

/// Connection management and server defaults share one destination. Per-conversation
/// model choices stay in the hub and reference the same provider catalog.
struct ModelSettingsView: View {
    @Environment(AppState.self) private var appState
    static var defaultScopeText: String { L10n.string("新对话使用这里的默认模型。已有对话可单独选模型。") }

    var body: some View {
        let store = appState.sessionScope.modelSettingsStore
        ModelSettingsContent(store: store)
            .id(ObjectIdentifier(store))
    }
}

private struct ModelSettingsContent: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface

    let store: ModelManagementStore
    @State private var reasoningStore = ReasoningEffortStore()
    @State private var showProviderEditor = false
    @State private var editingProvider: ProviderRegistry.Entry?
    @State private var pendingDeleteProvider: ProviderRegistry.Entry?
    @State private var pendingRefresh: PendingRefresh?

    // 详情页本地态：测连接结果、进行中标记、清单搜索
    // （两个详情页共用一词，栈里同时只见一页，可接受）
    @State private var testResults: [String: ProviderConnectionOutcome] = [:]
    @State private var busyCards: Set<String> = []
    @State private var detailQuery = ""
    /// 隐藏网关组待确认（§158）：网关是现行默认通
    /// 道，隐藏前弹后果确认（B6 收编口径）；内置组
    /// 的恢复在本页、隐藏动作在选择面长按
    /// 隐藏网关组后的可撤销通知（287 件六）：5 秒
    /// 自清，点「撤销」即恢复
    @State private var gatewayHideUndo = false
    @State private var toast: AppToast?


    private struct PendingRefresh: Identifiable {
        var entry: ProviderRegistry.Entry
        var diff: ModelListDiff
        var models: [String]
        var id: String { entry.name }
    }

    private static let mainCardID = "默认服务商"

    /// 默认是否在默认服务商（网关）名下（回读未到/
    /// 归属不明时回落 §119 旧呈现：默认归主通道）
    private var gatewayOwnsDefault: Bool {
        switch store.defaultAssignment?.owner {
        case .named, .other:
            return false
        case .gateway, .unknown, nil:
            return true
        }
    }

    private var gatewayModels: [String] {
        appState.chatModelGroups.models(providerField: ChatModelGroups.gatewayProviderField)
    }

    private func modelProviderField(for entry: ProviderRegistry.Entry) -> String {
        "custom:" + MainModelAssignment.slug(forProviderName: entry.name)
    }

    private func accountChanged() async {
        await store.loadAccounts(appState: appState, force: true)
        guard !Task.isCancelled, store === appState.sessionScope.modelSettingsStore else { return }
        await store.load(appState: appState, forceCatalog: true)
    }

    var body: some View {
        List {
            defaultSection
            providersSection
            auxSection
            Section {
                NavigationLink {
                    List {
                        Section {
                            NavigationLink { ProviderCredentialPoolView() } label: {
                                ModelConnectionRow(symbol: "key.2.on.ring", title: L10n.string("多 Key 凭据池"))
                            }
                            NavigationLink { ProviderKeyValidationView() } label: {
                                ModelConnectionRow(symbol: "checkmark.shield", title: L10n.string("密钥测试"))
                            }
                        }
                        .settingsSectionRows(settingsRowSurface)
                    }
                    .settingsListLayout()
                    .navigationTitle("高级")
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    ModelConnectionRow(symbol: "slider.horizontal.3", title: L10n.string("高级"))
                }
            }
            .settingsSectionRows(settingsRowSurface)
            if let errorMessage = store.errorMessage {
                Section {
                    InlineError(errorMessage)
                }
                .settingsSectionRows(settingsRowSurface)
            }
        }
        .settingsListLayout(minimumRowHeight: OneDayMetrics.settingsNavigationRowHeight)
        .navigationTitle("模型与服务商")
        .navigationBarTitleDisplayMode(.inline)
        .appToast($toast)
        .overlay(alignment: .top) {
            if gatewayHideUndo {
                FloatingToastView(
                    message: L10n.string("已隐藏默认服务商"),
                    actionTitle: L10n.string("撤销"),
                    onAction: {
                        appState.restoreProviderGroup(key: "gateway")
                        gatewayHideUndo = false
                    },
                    onDismiss: { gatewayHideUndo = false }
                )
                .padding(.top, 8)
            }
        }
        .task(id: gatewayHideUndo) {
            guard gatewayHideUndo else { return }
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { gatewayHideUndo = false }
        }
        .onChange(of: store.notice) { _, notice in
            guard let notice else { return }
            let isError =
                notice.contains("失败") || notice.contains("没能")
            toast = isError ? .error(notice) : .info(notice)
            store.notice = nil
        }
        .refreshable { await accountChanged() }
        .task(id: appState.accountGeneration) {
            async let readAccounts: Void = store.loadAccounts(appState: appState)
            await store.load(appState: appState)
            await readAccounts
        }
        .sheet(isPresented: $showProviderEditor) {
            ProviderEditorView(store: store) { added in
                if added { Task { await store.load(appState: appState) } }
            }
        }
        .sheet(item: $editingProvider) { entry in
            ProviderEditorView(store: store, editing: entry) { saved in
                if saved { Task { await store.load(appState: appState) } }
            }
        }
        .confirmAlert(
            isPresented: Binding(
                get: { pendingDeleteProvider != nil },
                set: { if !$0 { pendingDeleteProvider = nil } }
            ),
            title: L10n.string("删除服务商？"),
            message: L10n.string("将从服务端配置里移除这家服务商，它的密钥也会一并删掉；如果有辅助模型或预设还指着它，会先拦下来告诉你。"),
            actionTitle: L10n.string("删除")
        ) {
            if let entry = pendingDeleteProvider {
                Task { await store.deleteProvider(entry, appState: appState) }
            }
            pendingDeleteProvider = nil
        }
        .confirmAlert(
            isPresented: Binding(
                get: { pendingRefresh != nil },
                set: { if !$0 { pendingRefresh = nil } }
            ),
            title: L10n.string("更新模型清单？"),
            message: pendingRefresh.map { refreshDialogMessage($0) },
            actionTitle: L10n.string("更新"),
            isDestructive: false
        ) {
            if let pending = pendingRefresh {
                Task {
                    await store.applyRefreshedModels(
                        entry: pending.entry, models: pending.models,
                        appState: appState
                    )
                }
            }
            pendingRefresh = nil
        }
    }

    private func refreshDialogMessage(_ pending: PendingRefresh) -> String {
        var parts: [String] = []
        if !pending.diff.removed.isEmpty {
            parts.append(L10n.format(L10n.string("将删 %lld 个：%@"), pending.diff.removed.count,
                pending.diff.removed.joined(separator: "、")
            ))
        }
        if !pending.diff.added.isEmpty {
            parts.append(L10n.format(L10n.string("新增 %lld 个：%@"), pending.diff.added.count,
                pending.diff.added.joined(separator: "、")
            ))
        }
        parts.append(L10n.string("确认后才保存；上一份清单会留着，可以恢复。"))
        return parts.joined(separator: "\n")
    }

    // MARK: - 第一段：默认（B3，本页主角）

    private var defaultSection: some View {
        Section {
            NavigationLink {
                DefaultModelPickerView(store: store, gatewayModels: gatewayModels, isCurrentDefault: isCurrentDefault)
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "cpu")
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text("默认模型").font(.rowTitleL).fixedSize()
                            Spacer(minLength: OneDayMetrics.spacingSM)
                            Text(defaultModelTitle).font(.rowSubtitle).foregroundStyle(DesignTokens.secondaryText).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("默认模型").font(.rowTitleL)
                            Text(defaultModelTitle).font(.rowSubtitle).foregroundStyle(DesignTokens.secondaryText)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .settingsSeparatorToIconEdge()
            .accessibilityHint(ModelSettingsView.defaultScopeText)
            .accessibilityIdentifier("models.default")
        }
        .settingsSectionRows(settingsRowSurface)
    }

    private var defaultModelTitle: String {
        guard let model = store.defaultAssignment?.model ?? store.currentModel ?? appState.defaultModel else { return L10n.string("未配置") }
        return ChatModels.displayName(for: ModelDisplayNames.canonicalID(for: model))
    }

    /// 某家某模型是不是当前默认（默认的唯一判定口，
    /// 选择面/详情清单/徽标共用，不许各算各的）
    private func isCurrentDefault(
        owner: DefaultPickOwner, model: String
    ) -> Bool {
        if let pending = store.pendingDefault {
            return pending.owner == owner && pending.model == model
        }
        let currentModel = store.defaultAssignment?.model
            ?? store.currentModel
        guard model == currentModel else { return false }
        switch (owner, store.defaultAssignment?.owner) {
        case (.gateway, .gateway), (.gateway, .unknown), (.gateway, nil):
            return gatewayOwnsDefault
        case (.provider(let name), .named(let current)):
            return name == current
        case (.provider(let name), .other(let slug)):
            return name == slug
        default:
            return false
        }
    }

    private func selectDefault(_ selection: DefaultPickSelection) {
        store.selectDefault(selection, appState: appState)
    }

    // MARK: - 第二段：服务商（B5，一家一行；§158 行组折叠＋隐藏治理）

    @ViewBuilder
    private var providersSection: some View {
        let accounts = store.accounts ?? []
        let connected = accounts.filter(\.connected)
        let disconnected = accounts.filter { !$0.connected }
        let showsGateway = !gatewayGroupHidden && (!gatewayModels.isEmpty || store.gatewayEntry != nil)
        if store.accounts == nil && store.accountError == nil {
            Section { ListSkeletonPlaceholder(rows: 2, showsAvatar: true) }
                .listRowBackground(Color.clear)
        }
        if !connected.isEmpty || showsGateway {
            Section {
                ForEach(connected) { account in accountLink(account) }
                if showsGateway {
                    NavigationLink { gatewayDetail } label: {
                        ModelConnectionRow(symbol: "server.rack", title: L10n.string("服务器网关"))
                    }
                    .contextMenu {
                        Button {
                            appState.hideProviderGroup(key: "gateway")
                            gatewayHideUndo = true
                        } label: { Label("从列表中隐藏", systemImage: "eye.slash") }
                    }
                }
            } header: { SettingsSectionHeader(L10n.string("已连接")) }
            .settingsSectionRows(settingsRowSurface)
        }
        if !disconnected.isEmpty || store.accountError != nil {
            Section {
                ForEach(disconnected) { account in accountLink(account) }
                if let accountError = store.accountError {
                    InlineError(accountError)
                    Button("重试") { Task { await store.loadAccounts(appState: appState, force: true) } }
                }
            } header: { SettingsSectionHeader(L10n.string("未连接")) }
            .settingsSectionRows(settingsRowSurface)
        }
        Section {
            ForEach(store.userProviders) { entry in
                NavigationLink { providerDetail(entry) } label: {
                    ModelConnectionRow(symbol: "link", title: entry.displayName, brandID: entry.displayName)
                }
                .springSwipeActions(trailing: [
                    .destructive(L10n.string("删除")) { pendingDeleteProvider = entry }
                ])
            }
            Button { showProviderEditor = true } label: {
                ModelConnectionRow(symbol: "plus", title: L10n.string("添加自定义服务商"), action: true)
            }
            .accessibilityIdentifier("providers.add")
        } header: { SettingsSectionHeader(L10n.string("自定义服务商")) }
        .settingsSectionRows(settingsRowSurface)
        hiddenProvidersRows
    }

    private func accountLink(_ account: OAuthProviderItem) -> some View {
        NavigationLink {
            ProviderOAuthPortalView(provider: account, onChange: accountChanged)
        } label: {
            ModelConnectionRow(symbol: "person.crop.circle", title: account.displayName, brandID: account.id)
        }
        .accessibilityIdentifier("provider." + account.id)
    }

    /// 网关组是否已被隐藏（本机账，AppState 唯一账本）
    private var gatewayGroupHidden: Bool {
        appState.hiddenProviderGroupKeys.contains("gateway")
    }

    /// 「已隐藏的服务商」恢复区（§158）：仅当本机隐
    /// 藏名单非空时出现——逐行＝回执里真实存在且已
    /// 隐藏的组（Core hiddenEntries 对账全量分组），
    /// 点「恢复」回原位；网关组隐藏后其行也归此区
    /// （标题「默认服务商」）。隐藏只是本机不呈现，
    /// footer 把这层说清（不是服务端删除）
    @ViewBuilder
    private var hiddenProvidersRows: some View {
        let entries = ProviderGroupVisibility.hiddenEntries(
            in: appState.chatModelGroups,
            hidden: appState.hiddenProviderGroupKeys
        )
        if !entries.isEmpty {
            Text("已隐藏的服务商")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
            ForEach(entries, id: \.key) { entry in
                HStack(spacing: OneDayMetrics.spacingSM) {
                    Text(entry.title)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: OneDayMetrics.spacingS)
                    Button("恢复") {
                        appState.restoreProviderGroup(key: entry.key)
                    }
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.accent)
                }
            }
            Text("隐藏后，这个服务商和它的模型不会再出现在模型列表里。之后可以在设置页的「已隐藏的服务商」中恢复。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
    }


    // MARK: - 第三段：辅助模型＋预设入口（B5，降权）

    private var auxSection: some View {
        Section {
            let activeModelName = store.defaultAssignment?.model ?? store.currentModel ?? "default"
            NavigationLink {
                ReasoningEffortSheet(modelName: activeModelName, store: reasoningStore)
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "brain.head.profile")
                    Text("推理与响应速度")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                    Text(reasoningStore.summaryBadge(for: activeModelName))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DesignTokens.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(DesignTokens.accent.opacity(0.10), in: Capsule())
                        .lineLimit(1)
                }
                .frame(minHeight: 54)
            }

            NavigationLink {
                AuxModelsView(store: store)
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "slider.horizontal.3")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("给各用途分配模型")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Text(auxSummaryLine)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                }
                .frame(minHeight: 54)
            }
            NavigationLink {
                PresetsView(store: store)
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "wand.and.stars")
                    Text("预设")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                }
                .frame(minHeight: 54)
            }
            NavigationLink {
                MoaView(modelStore: store)
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "person.3")
                    Text("多模型会商")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                }
                .frame(minHeight: 54)
            }
        } header: {
            SettingsSectionHeader(L10n.string("用途与预设"))
        }
        .settingsSectionRows(settingsRowSurface)
    }

    private var auxSummaryLine: String {
        let specified = store.auxAssignments.values
            .filter { !$0.isFollow }.count
        return specified == 0
            ? L10n.string("全部用途都跟随主模型")
            : L10n.format(L10n.string("已给 %lld 个用途单独指定"), specified)
    }

    // MARK: - 详情页：默认服务商

    private var gatewayDetail: some View {
        List {
            Section {
                detailInfoRow(L10n.string("密钥"), "在服务器上保管")
            } header: {
                SettingsSectionHeader(L10n.string("默认服务商"))
            }
            .settingsSectionRows(settingsRowSurface)
            Section {
                GovernedModelRows(
                    models: gatewayModels,
                    query: detailQuery,
                    isDefault: { model in
                        isCurrentDefault(owner: .gateway, model: model)
                    },
                    onSelect: { model in
                        selectDefault(.gateway(model))
                    }
                )
            } header: {
                SettingsSectionHeader(L10n.format(L10n.string("模型（%lld）"), gatewayModels.count))
            }
            .settingsSectionRows(settingsRowSurface)
            Section {
                actionRow(L10n.string("刷新模型目录"), busy: busyCards.contains(Self.mainCardID)) {
                    await refreshMainCard()
                }
                if let outcome = testResults[Self.mainCardID] {
                    outcomeRow(outcome)
                }
            }
            .settingsSectionRows(settingsRowSurface)
        }
        .settingsListLayout()
        .searchable(text: $detailQuery, prompt: Text("搜索模型"))
        .navigationTitle("默认服务商")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - 详情页：具名服务商

    private func providerDetail(_ initialEntry: ProviderRegistry.Entry) -> some View {
        let entry = store.userProviders.first { $0.name == initialEntry.name } ?? initialEntry
        let models = appState.chatModelGroups.models(providerField: modelProviderField(for: entry))
        return List {
            Section {
                if let baseURL = entry.baseURL, !baseURL.isEmpty {
                    detailInfoRow(L10n.string("接口地址"), baseURL)
                }
                detailInfoRow(L10n.string("密钥"),
                    (entry.keyEnv?.isEmpty == false) ? L10n.string("已保存") : L10n.string("未保存")
                )
            } header: {
                SettingsSectionHeader(entry.displayName)
            }
            .settingsSectionRows(settingsRowSurface)
            Section {
                if models.isEmpty {
                    Text("暂无可用模型")
                        .font(.callout)
                        .foregroundStyle(DesignTokens.secondaryText)
                } else {
                    GovernedModelRows(
                        models: models,
                        query: detailQuery,
                        isDefault: { model in
                            isCurrentDefault(
                                owner: .provider(entry.name), model: model
                            )
                        },
                        onSelect: { model in
                            selectDefault(.provider(entry, model))
                        }
                    )
                }
            } header: {
                SettingsSectionHeader(L10n.format(L10n.string("模型（%lld）"), models.count))
            }
            .settingsSectionRows(settingsRowSurface)
            Section {
                actionRow(L10n.string("检测接口并获取模型"), busy: busyCards.contains(entry.name)) {
                    await refreshProviderCard(entry)
                }
                actionRow(L10n.string("编辑"), busy: false) {
                    editingProvider = entry
                }
                if let outcome = testResults[entry.name] {
                    outcomeRow(outcome)
                }
                if store.previousModels(for: entry) != nil {
                    actionRow(L10n.string("恢复上一份模型清单"), busy: false) {
                        await store.restorePreviousModels(
                            entry: entry, appState: appState
                        )
                    }
                }
            }
            .settingsSectionRows(settingsRowSurface)
            Section {
                Button(role: .destructive) {
                    pendingDeleteProvider = entry
                } label: {
                    Text("删除服务商")
                        .font(.rowTitleL)
                }
            }
            .settingsSectionRows(settingsRowSurface)
        }
        .settingsListLayout()
        .searchable(text: $detailQuery, prompt: Text("搜索模型"))
        .navigationTitle(entry.displayName)
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - 详情页部件

    private func detailInfoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Text(label)
                .font(.callout)
                .foregroundStyle(DesignTokens.secondaryText)
            Spacer(minLength: OneDayMetrics.spacingS)
            Text(value)
                .font(.callout)
                .foregroundStyle(DesignTokens.primaryText)
                .lineLimit(1)
        }
    }

    private func actionRow(
        _ title: String, busy: Bool,
        action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            HStack(spacing: OneDayMetrics.spacingMicro) {
                if busy {
                    ProgressView()
                }
                Text(title)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.accent)
            }
        }
        .disabled(busy)
    }

    private func outcomeRow(_ outcome: ProviderConnectionOutcome) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
            Text(outcome.headline())
                .font(.footnote)
                .foregroundStyle(DesignTokens.primaryText)
            if let advice = outcome.advice() {
                Text(advice)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
    }

    private func refreshMainCard() async {
        busyCards.insert(Self.mainCardID)
        defer { busyCards.remove(Self.mainCardID) }
        // §368：手动刷新走强制口，必真拉不清 TTL 的账
        await appState.refreshModelCatalogForced()
        testResults[Self.mainCardID] = gatewayModels.isEmpty
            ? .failed(message: L10n.string("没能读到网关的模型清单，检查网络与登录状态后再试。"))
            : .connected(modelCount: gatewayModels.count)
    }

    /// 获取模型（具名家）：先拉新清单算差异——没变
    /// 直接报；有移除项才弹确认（不可逆，B6 保留），
    /// 纯新增直接落（K4 的 diff 呈现打磨不在本包）
    private func refreshProviderCard(_ entry: ProviderRegistry.Entry) async {
        busyCards.insert(entry.name)
        defer { busyCards.remove(entry.name) }
        let result = await store.fetchRefreshedModels(
            entry: entry, appState: appState
        )
        guard let models = result.models else {
            testResults[entry.name] = result.outcome
            return
        }
        let diff = ModelListDiff.between(old: entry.models, new: models)
        if diff.isUnchanged {
            testResults[entry.name] = .connected(modelCount: models.count)
            store.notice = L10n.format(L10n.string("「%@」的模型清单没有变化。"), entry.name)
        } else if diff.removed.isEmpty {
            await store.applyRefreshedModels(
                entry: entry, models: models, appState: appState
            )
        } else {
            pendingRefresh = PendingRefresh(
                entry: entry, diff: diff, models: models
            )
        }
    }
}

/// 默认的归属口（选择面与详情清单共用同一套语言）
enum DefaultPickOwner: Equatable {
    case gateway
    case provider(String)
}

/// 设默认的一次点选（ModelSettingsView.performSwitch 消费）
enum DefaultPickSelection {
    case gateway(String)
    case provider(ProviderRegistry.Entry, String)
    case builtin(String, String)

    var owner: DefaultPickOwner {
        switch self {
        case .gateway: .gateway
        case .provider(let entry, _): .provider(entry.name)
        case .builtin(let slug, _): .provider(slug)
        }
    }

    var model: String {
        switch self {
        case .gateway(let model), .provider(_, let model), .builtin(_, let model): model
        }
    }
}

/// 治理过的模型行组（搜索＋折叠，口径在 Core
/// ModelListGovernance）：当前默认行显「默认」标
/// （全页唯一说法）且不可再点，其余行整行可点，
/// 点选动作由宿主给（设默认/选择面回填共用）
struct GovernedModelRows: View {
    let models: [String]
    /// 搜索词由宿主持有（宿主 List 挂 .searchable），
    /// 分组多实例时各组同词过滤
    let query: String
    let isDefault: (String) -> Bool
    let onSelect: (String) -> Void

    @State private var expanded = false

    var body: some View {
        let presentation = ModelListGovernance.presentation(
            models: models, query: query, expanded: expanded
        )
        if !presentation.isFiltering && models.count > ModelListGovernance.foldThreshold {
            Button {
                expanded.toggle()
            } label: {
                Label(expanded ? L10n.string("收起模型列表") : L10n.format("显示全部（共 %@ 个）", String(models.count)),
                      systemImage: expanded ? "chevron.up" : "chevron.down")
            }
            .accessibilityValue(expanded ? L10n.string("已展开") : L10n.string("已折叠"))
        }
        ForEach(presentation.shown, id: \.self) { model in
            modelRow(model)
        }
        if presentation.isFiltering && presentation.matchCount == 0 {
            Text("没有找到匹配的模型")
                .font(.callout)
                .foregroundStyle(DesignTokens.secondaryText)
        }

    }

    /// 行渲染走全 App 共用行件 ModelListRow（台账
    /// 199，与顶栏选择面同一套）：当前默认行＝勾＋
    /// 「默认」标双保险（DefaultModelPickerView 定
    /// 版口径）且静态不可再点，其余行整行可点
    private func modelRow(_ model: String) -> some View {
        let current = isDefault(model)
        return ModelListRow(
            title: model,
            isCurrent: current,
            currentTag: current ? L10n.string("默认") : nil,
            monospaced: true,
            onSelect: current ? nil : { onSelect(model) }
        )
    }
}

/// 点行只更新页面草稿；保存后才提交全局设置，返回即丢弃未保存的选择。
struct DefaultModelPickerView: View {
    let store: ModelManagementStore
    let gatewayModels: [String]
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @State private var loadingProvider: String?
    @State private var discoveryErrors: [String: String] = [:]
    let isCurrentDefault: (DefaultPickOwner, String) -> Bool

    @State private var query = ""
    @State private var draft: DefaultPickSelection?
    @State private var saveFailed = false

    // 不加 private：普通 private 存储属性会让成员初始化器变 private（CI Xcode 26.6），跨文件构造即报错
    var disclosure = ModelProviderDisclosure()
    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func matches(_ models: [String]) -> [String] {
        search.isEmpty ? models : models.filter { $0.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        let gateway = ChatModelGroups.gatewayGroupTitle
        let gatewayMatches = matches(gatewayModels)
        let providerChoices = appState.chatModelGroups
            .flatMap(\.choices)
            .filter { $0.providerField?.hasPrefix("custom:") == true }
        let providers = store.userProviders.filter { entry in
            let field = "custom:" + MainModelAssignment.slug(forProviderName: entry.name)
            let models = providerChoices.filter { $0.providerField == field }.map(\.model)
            return models.isEmpty || search.isEmpty || !matches(models).isEmpty
        }
        let showGateway = !gatewayMatches.isEmpty
        let builtins = appState.chatModelGroups.filter { ProviderGroupVisibility.isBuiltinGroup($0) && !$0.choices.isEmpty && !matches($0.choices.map(\.model)).isEmpty }
        List {
            Section {
                ForEach(builtins) { group in
                    let models = matches(group.choices.map(\.model))
                    disclosure.row(group.title, count: models.count, searching: !search.isEmpty)
                    if !disclosure.collapsed(group.title, searching: !search.isEmpty) {
                        rows(models, owner: .provider(group.title)) { .builtin(group.title, $0) }
                    }
                }
                if showGateway {
                    disclosure.row(gateway, count: gatewayMatches.count, searching: !search.isEmpty)
                    if !disclosure.collapsed(gateway, searching: !search.isEmpty) {
                        rows(gatewayMatches, owner: .gateway, selection: DefaultPickSelection.gateway)
                    }
                }
                ForEach(providers, id: \.name) { entry in
                    let field = "custom:" + MainModelAssignment.slug(forProviderName: entry.name)
                    let catalogModels = providerChoices
                        .filter { $0.providerField == field }
                        .map(\.model)
                    let models = matches(catalogModels)
                    disclosure.row(entry.displayName, count: models.count, searching: !search.isEmpty)
                    if !disclosure.collapsed(entry.displayName, searching: !search.isEmpty) {
                        if models.isEmpty {
                            discover(entry)
                        }
                        rows(models, owner: .provider(entry.name)) { .provider(entry, $0) }
                    }
                }
            }
            .settingsSectionRows(settingsRowSurface)
        }
        .settingsListLayout(minimumRowHeight: OneDayMetrics.settingsNavigationRowHeight)
        .overlay {
            if !showGateway && providers.isEmpty && builtins.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .onChange(of: query) { disclosure.resetSearch() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard let draft, store.pendingDefault == nil else { return }
                    guard let write = store.selectDefault(draft, appState: appState) else { return }
                    Task {
                        await write.value
                        if isCurrentDefault(draft.owner, draft.model) {
                            self.draft = nil
                        } else {
                            saveFailed = true
                        }
                    }
                }
                .disabled(store.pendingDefault != nil || draft.map { isCurrentDefault($0.owner, $0.model) } != false)
            }
        }
        .blurScaleAlert(Text(L10n.string("默认模型未保存")), isPresented: $saveFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("已保留你的选择，可以再次保存。")
        }
        .searchable(text: $query, prompt: Text("搜索模型"))
        .navigationTitle("默认模型")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            Text(ModelSettingsView.defaultScopeText)
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.vertical, OneDayMetrics.spacingS)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DesignTokens.pageBackground)
        }
    }

    private func rows(_ models: [String], owner: DefaultPickOwner,
                      selection: @escaping (String) -> DefaultPickSelection) -> some View {
        ForEach(models, id: \.self) { model in
            let current = draft.map { $0.owner == owner && $0.model == model } ?? isCurrentDefault(owner, model)
            ModelListRow(title: model, isCurrent: current,
                         monospaced: true, onSelect: current ? nil : {
                draft = selection(model)
            })
            .disabled(store.pendingDefault != nil)
        }
    }

    @ViewBuilder
    private func discover(_ entry: ProviderRegistry.Entry) -> some View {
        Button(loadingProvider == entry.name ? L10n.string("正在获取模型…") : L10n.string("获取可选模型")) {
            Task {
                guard loadingProvider == nil else { return }
                loadingProvider = entry.name
                defer { loadingProvider = nil }
                let result = await store.fetchRefreshedModels(entry: entry, appState: appState)
                if let models = result.models {
                    discoveryErrors[entry.name] = nil
                    await store.applyRefreshedModels(entry: entry, models: models, appState: appState)
                } else {
                    discoveryErrors[entry.name] = result.outcome.headline()
                }
            }
        }
        .disabled(loadingProvider != nil)
        if let message = discoveryErrors[entry.name] {
            Text(message).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private extension Array where Element == ChatModelGroup {
    func models(providerField: String) -> [String] {
        flatMap(\.choices)
            .filter { $0.providerField == providerField }
            .map(\.model)
    }
}

struct ProviderBrandMark: View {
    let id: String
    let fallback: String
    var size: CGFloat = 22

    static func asset(for id: String) -> String? {
        switch id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "claude-code", "claude": "ProviderClaude"
        case "anthropic": "ProviderAnthropic"
        case "openai-codex", "chatgpt", "openai", "codex": "ProviderOpenAI"
        case "xai-oauth", "xai", "grok": "ProviderGrok"
        case "nous", "nous portal", "nous research": "ProviderNous"
        case "qwen-oauth", "qwen": "ProviderQwen"
        case "minimax-oauth", "minimax": "ProviderMiniMax"
        case "deepseek": "ProviderDeepSeek"
        case "gemini", "google-gemini-cli": "ProviderGemini"
        case "openrouter": "ProviderOpenRouter"
        case "copilot", "github-copilot": "ProviderCopilot"
        default: nil
        }
    }

    var body: some View {
        Group {
            if let asset = Self.asset(for: id) {
                Image(asset).resizable().scaledToFit()
            } else {
                Image(systemName: fallback).font(.body)
            }
        }
        .frame(width: size, height: size)
        .foregroundStyle(.primary)
        .accessibilityHidden(true)
    }
}

private struct ModelConnectionRow: View {
    let symbol: String
    let title: String
    var brandID: String? = nil
    var action = false

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            if let brandID {
                ProviderBrandMark(id: brandID, fallback: symbol, size: FrameworkIcon.settingsGlyphSize)
                    .frame(width: OneDayMetrics.settingsIconColumnWidth)
            } else if action {
                Image(systemName: symbol)
                    .font(.system(size: FrameworkIcon.settingsGlyphSize))
                    .frame(width: OneDayMetrics.settingsIconColumnWidth)
                    .accessibilityHidden(true)
            } else {
                SettingsRowIcon(symbol: symbol)
            }
            Text(title).font(.rowTitleL).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(action ? DesignTokens.accent : DesignTokens.primaryText)
        .contentShape(Rectangle())
        .settingsSeparatorToIconEdge()
    }
}
