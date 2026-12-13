import OneDayCore
import OneDayDesign
import SwiftUI

/// 本对话的模型选择。首屏放默认、当前和最近使用，搜索始终覆盖全部可见服务商。
struct ChatModelPickerView: View {
    let groups: [ChatModelGroup]
    let current: ChatModelChoice
    let recent: [ChatModelChoice]
    let onSelect: (ChatModelChoice) -> Void
    var followsDefault = false
    var followDefault: (() -> Void)?
    /// 隐藏一组（宿主＝ChatView→AppState 落账）；nil
    /// 时不给隐藏动作（枢纽等只读复用面）。收纳组
    /// （未配置的服务商）隐藏按行原组逐家回调——本
    /// 回调收到的恒是回执原组、不是收纳组本体
    var onHideGroup: ((ChatModelGroup) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var showsAllModels = false
    @State private var detent: PresentationDetent = .medium
    // 不加 private：普通 private 存储属性会让成员初始化器变 private（CI Xcode 26.6），跨文件构造即报错
    var disclosure = ModelProviderDisclosure()

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 呈现拼装（§158）：先过搜索过滤，再分拣内置行
    /// 收成一组；搜索态不收纳（查到哪组就摊开哪组，
    /// 不让用户在搜索结果里再翻一层）
    private var displayGroups: [DisplayGroup] {
        let filtered = ChatModelGroups.filtered(groups, query: query)
        if isSearching {
            return filtered.map {
                DisplayGroup(group: $0, isBuiltinBucket: false)
            }
        }
        let parts = ProviderGroupVisibility.partition(filtered)
        var result = parts.main.map {
            DisplayGroup(group: $0, isBuiltinBucket: false)
        }
        if let bucket = ProviderGroupVisibility.bucketGroup(parts.builtin) {
            // 收纳组内每行的原服务商名随行带走（行副行
            // 拼名用），组本体标题换收纳标题；原组清单
            // 随组带走供长按逐家隐藏与恢复名单对账
            let named = parts.builtin.flatMap { source in
                source.choices.map {
                    DisplayChoice(choice: $0, originTitle: source.title)
                }
            }
            result.append(DisplayGroup(
                group: bucket, isBuiltinBucket: true,
                choices: named, sourceGroups: parts.builtin
            ))
        }
        return result
    }

    @ViewBuilder
    private var quickChoices: some View {
        Section {
            if let followDefault {
                ModelListRow(
                    title: L10n.string("使用会话默认"),
                    subline: followsDefault && current.isDefault ? current.model : nil,
                    isCurrent: followsDefault, titleLineLimit: 2, onSelect: followDefault
                )
            }
            if !followsDefault {
                if groups.contains(where: { group in group.choices.contains { $0.id == current.id } }) {
                    row(current, origin: current.providerField)
                } else {
                    // 保留用户原选择。已隐藏或下架时不提供重复选择入口。
                    ModelListRow(
                        title: current.model, subline: L10n.string("当前选择不在列表中"),
                        titleLineLimit: 2
                    )
                }
            }
        } footer: {
            Text("只对这条对话生效")
                .font(.footnote)
                .foregroundStyle(DesignTokens.pageHint)
        }
        .settingsSectionRows(settingsRowSurface)

        if !recent.isEmpty && !showsAllModels {
            Section("最近使用") {
                ForEach(recent) { choice in
                    row(choice, origin: choice.providerField)
                }
            }
            .settingsSectionRows(settingsRowSurface)
        }
    }

    private var providerRows: some View {
        ForEach(displayGroups) { display in
            groupHeader(display)
            if !disclosure.collapsed(display.id, searching: isSearching) {
                ForEach(display.rows) { item in
                    row(item.choice, origin: item.originTitle)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !isSearching { quickChoices }
                if groups.isEmpty {
                    ContentUnavailableView(
                        "还没有可用的模型",
                        systemImage: "cpu",
                        description: Text("连接服务器后，这里会列出全部服务商的模型。")
                    )
                    .foregroundStyle(DesignTokens.pageText, DesignTokens.pageHint)
                    .listRowBackground(Color.clear)
                } else if isSearching {
                    if displayGroups.isEmpty {
                        ContentUnavailableView.search(text: query)
                            .foregroundStyle(DesignTokens.pageText, DesignTokens.pageHint)
                            .listRowBackground(Color.clear)
                    } else {
                        Section { providerRows }
                            .settingsSectionRows(settingsRowSurface)
                    }
                } else {
                    Section {
                        DisclosureGroup(isExpanded: $showsAllModels) {
                            providerRows
                        } label: {
                            Label("全部模型", systemImage: "square.grid.2x2")
                                .foregroundStyle(DesignTokens.settingsText)
                        }
                    }
                    .settingsSectionRows(settingsRowSurface)
                }
                Section {
                    NavigationLink { ModelSettingsView() } label: {
                        Label("管理模型与服务商", systemImage: "slider.horizontal.3")
                            .foregroundStyle(DesignTokens.settingsText)
                    }
                }
                .settingsSectionRows(settingsRowSurface)
            }
            .settingsListLayout(minimumRowHeight: OneDayMetrics.settingsNavigationRowHeight)
            .onAppear {
                if !recent.isEmpty || typeSize.isAccessibilitySize { detent = .large }
            }
            .onChange(of: showsAllModels) {
                if showsAllModels { detent = .large }
            }
            .onChange(of: query) {
                disclosure.resetSearch()
                if isSearching { detent = .large }
            }
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("搜索模型")
            )
            .navigationTitle("本对话模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .fullscreenPopBridge()
        .tint(DesignTokens.accent)
        .presentationBackground(DesignTokens.pageBackground)
        .presentationDetents([.medium, .large], selection: $detent)
        // §489（HIG 批 A／P1-02）：可调 sheet 补抓手
        //（HIG Sheets：Include a grabber in a resizable sheet）
        .presentationDragIndicator(.visible)
    }

    // MARK: - §158 折叠与隐藏

    /// 一组的呈现形态：本体组＋是否内置收纳组＋行级
    /// 原名（收纳组行需要知道自己来自哪家）
    private struct DisplayGroup: Identifiable {
        var group: ChatModelGroup
        var isBuiltinBucket: Bool
        var choices: [DisplayChoice]? = nil
        /// 收纳组的原组清单（逐家隐藏/计数对账用）
        var sourceGroups: [ChatModelGroup] = []
        var id: String { group.title }
        var rows: [DisplayChoice] {
            choices ?? group.choices.map {
                DisplayChoice(choice: $0, originTitle: nil)
            }
        }
    }

    private struct DisplayChoice: Identifiable {
        var choice: ChatModelChoice
        var originTitle: String?
        var id: String { choice.id }
    }

    @ViewBuilder
    private func groupHeader(_ display: DisplayGroup) -> some View {
        let header = disclosure.row(display.id, count: display.group.choices.count, searching: isSearching)
        if let onHideGroup {
            if display.isBuiltinBucket {
                header.contextMenu {
                    ForEach(display.sourceGroups) { source in
                        Button(role: .destructive) {
                            onHideGroup(source)
                        } label: {
                            Label(
                                L10n.format(
                                    "隐藏 %@",
                                    source.title
                                ),
                                systemImage: "eye.slash"
                            )
                        }
                    }
                }
            } else if ProviderGroupVisibility.groupKey(
                for: display.group
            ) != nil {
                header.contextMenu {
                    Button(role: .destructive) {
                        onHideGroup(display.group)
                    } label: {
                        Label("从列表中隐藏", systemImage: "eye.slash")
                    }
                }
            } else {
                header
            }
        } else {
            header
        }
    }

    /// 模型行：名（执行值原文——具名服务商的模型名
    /// 就是它在自家目录里的名字）＋副行（来源标注，
    /// 默认行加「默认」），当前行尾系统 checkmark；
    /// 收纳组内的行副行带原服务商名（origin 非 nil）。
    /// 行渲染走全 App 共用行件 ModelListRow（台账
    /// 199，与设置侧治理清单同一套）
    private func row(
        _ choice: ChatModelChoice, origin: String?
    ) -> some View {
        ModelListRow(
            title: choice.model,
            subline: subline(for: choice, origin: origin),
            isCurrent: !followsDefault && choice.providerField == current.providerField &&
                choice.model == current.model,
            titleLineLimit: 2,
            onSelect: { onSelect(choice) }
        )
    }

    /// 副行拼装：「经网关」/「直连 · 名」＋默认标记；
    /// 内置收纳组行没有来源标注时以原服务商名兜底
    /// （否则同名模型在收纳组里分不清是谁家的）
    private func subline(
        for choice: ChatModelChoice, origin: String?
    ) -> String? {
        var parts: [String] = []
        if let provider = choice.providerField, provider.hasPrefix("custom:") {
            parts.append(L10n.format("直连 · %@", String(provider.dropFirst("custom:".count))))
        } else if let label = choice.sourceLabel {
            parts.append(L10n.string(label))
        } else if let origin {
            parts.append(origin)
        }
        if choice.isDefault {
            parts.append(L10n.string("档案默认"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// 两个选择器共用一份服务商开合偏好。搜索结果的开合只在当前搜索中生效。
struct ModelProviderDisclosure: DynamicProperty {
    @AppStorage(SectionCollapseStorageKeys.modelSections) private var data = Data()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var searchCollapsed: Set<String> = []

    func resetSearch() { searchCollapsed.removeAll() }

    func collapsed(_ title: String, searching: Bool) -> Bool {
        searching ? searchCollapsed.contains(title) : SectionCollapseState.decode(data)[title] ?? true
    }

    private func set(_ titles: [String], collapsed: Bool, searching: Bool) {
        if searching {
            if collapsed { searchCollapsed.formUnion(titles) }
            else { searchCollapsed.subtract(titles) }
        } else {
            var saved = SectionCollapseState.decode(data)
            for title in titles { saved[title] = collapsed }
            data = SectionCollapseState.encode(saved) ?? data
        }
    }

    func row(_ title: String, count: Int, searching: Bool) -> some View {
        let closed = collapsed(title, searching: searching)
        let isSystemGroup = title == ChatModelGroups.gatewayGroupTitle || title == ProviderGroupVisibility.builtinBucketTitle
        return Button {
            withAnimation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion)) {
                set([title], collapsed: !closed, searching: searching)
            }
        } label: {
            HStack {
                Text(isSystemGroup ? L10n.string(title) : title).foregroundStyle(DesignTokens.settingsText)
                Text(count, format: .number).foregroundStyle(DesignTokens.settingsHint)
                Spacer()
                Image(systemName: closed ? "chevron.forward" : "chevron.down")
                    .font(.caption.weight(.semibold)).foregroundStyle(DesignTokens.settingsHint)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .accessibilityValue(closed ? L10n.string("已折叠") : L10n.string("已展开"))
    }
}
