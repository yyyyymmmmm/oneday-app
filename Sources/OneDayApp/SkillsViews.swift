import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 技能页（接入 SkillHub.cn 实时技能社区 + 个性化推荐 + 大厂视觉规范）：
/// - `#F6F6F7` 浅灰底 + `#FFFFFF` 20pt 大圆角卡片 + 白色胶囊搜索栏（支持全站实时检索）+ 两段式大药丸切换「可安装 ｜ 已安装」；
/// - 「可安装」：为你推荐（基于工作区偏好/目标与高频使用技能自动调整）→ 精选大卡（实时拉取 SkillHub Top 榜）→ 动态一级分类（每组带「查看全部 >」跳独立二级页）→ 更多扩展；
/// - 「已安装」：实时同步 Hermes `/api/skills`，按分类展示并带计数与错误重试；
/// - 点击「安装」：弹出 32pt 白底大圆角确认卡，一键开启旁聊按 SkillHub 官方协议（`https://skillhub.cn/install/skillhub.md`）让 AI 自动安装。
struct SkillsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var installedSkills: [SkillItem] = []
    @State private var isLoadingInstalled = false
    @State private var installedLoadError: String?

    @State private var categories: [SkillHubCNCategory] = SkillHubCNClient.fallbackCategories
    @State private var topSkills: [SkillHubCNSkill] = Array(SkillHubCNClient.fallbackSkills.prefix(6))
    @State private var skillsByCategory: [String: [SkillHubCNSkill]] = [:]
    @State private var recommendation: PersonalizedSkillRecommendation?
    @State private var searchResults: [SkillHubCNSkill] = []
    @State private var isSearchingRemote = false

    @State private var query = ""
    @State private var activeTab: MainTab = .discover
    @State private var showCreateSkill = false
    @State private var installTarget: SkillHubCNSkill?
    @State private var confirmDeleteSkill: SkillItem?
    @State private var mutatingSkillName: String?
    @State private var toast: AppToast?
    @Namespace private var tabNamespace

    private enum MainTab: String, CaseIterable, Identifiable {
        case discover = "可安装"
        case installed = "已安装"
        var id: String { rawValue }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var installedByName: [String: SkillItem] {
        var map: [String: SkillItem] = [:]
        for item in installedSkills {
            map[item.name.lowercased()] = item
        }
        return map
    }

    private func matchedInstalled(for skill: SkillHubCNSkill) -> SkillItem? {
        if let exact = installedByName[skill.slug.lowercased()] {
            return exact
        }
        let compact = skill.slug.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        return installedSkills.first {
            $0.name.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "") == compact
        }
    }

    private var visibleCategories: [SkillHubCNCategory] {
        Array(categories.prefix(6))
    }

    private func items(for category: SkillHubCNCategory) -> [SkillHubCNSkill] {
        if let live = skillsByCategory[category.key], !live.isEmpty {
            return live
        }
        return SkillHubCNClient.fallbackSkills.filter { $0.category == category.key }
    }

    private var filteredInstalledSkills: [SkillItem] {
        guard !trimmedQuery.isEmpty else { return installedSkills }
        let needle = trimmedQuery.lowercased()
        return installedSkills.filter { item in
            item.name.lowercased().contains(needle)
                || (item.description?.lowercased().contains(needle) ?? false)
                || (item.category?.lowercased().contains(needle) ?? false)
        }
    }

    var body: some View {
        Group {
            if activeTab == .discover {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        searchBar
                        tabSwitcher
                        discoverContent
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
                .refreshable {
                    await loadAll(forceRefresh: true)
                }
            } else {
                VStack(spacing: 0) {
                    VStack(spacing: 14) {
                        searchBar
                        tabSwitcher
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                    installedListView
                }
            }
        }
        .background(DesignTokens.pageBackground.ignoresSafeArea())
        .appToast($toast)
        .navigationTitle("技能")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.selection()
                    showCreateSkill = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新建技能")
            }
        }
        .sheet(isPresented: $showCreateSkill) {
            CreateSkillSheet {
                Task { await loadInstalled() }
            }
            .presentationDetents([.large])
        }
        .sheet(item: $installTarget) { target in
            SkillInstallConsentSheet(skill: target) { prompt in
                installTarget = nil
                launchAIInstallSideChat(prompt: prompt)
            }
        }
        .confirmAlert(
            isPresented: Binding(
                get: { confirmDeleteSkill != nil },
                set: { if !$0 { confirmDeleteSkill = nil } }
            ),
            title: confirmDeleteSkill.map { L10n.format("删除技能「%@」？", $0.name) } ?? L10n.string("删除技能？"),
            message: L10n.string("删除后 Hermes 将不再加载此技能，可随时在「可安装」中重新安装。"),
            actionTitle: "删除",
            isDestructive: false
        ) {
            if let target = confirmDeleteSkill {
                confirmDeleteSkill = nil
                Task { await deleteSkill(target) }
            }
        }
        .task {
            await loadAll(forceRefresh: false)
        }
        .task(id: trimmedQuery) {
            guard activeTab == .discover else { return }
            guard !trimmedQuery.isEmpty else {
                searchResults = []
                isSearchingRemote = false
                return
            }
            isSearchingRemote = true
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            let hits = await SkillHubCNClient.shared.fetchSkills(
                category: nil,
                keyword: trimmedQuery,
                sortBy: "score",
                pageSize: 25
            )
            guard !Task.isCancelled else { return }
            searchResults = hits
            isSearchingRemote = false
        }
    }

    // MARK: - 顶部白色胶囊搜索栏 + 两段式大药丸切换

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(DesignTokens.calloutText)
                .foregroundStyle(DesignTokens.tertiaryText)
            TextField(activeTab == .discover ? "搜索 SkillHub 热门技能" : "搜索已安装技能", text: $query)
                .font(.body)
                .foregroundStyle(DesignTokens.primaryText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if isSearchingRemote && activeTab == .discover {
                ProgressView().controlSize(.small)
            } else if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(DesignTokens.tertiaryText)
                }
                .accessibilityLabel(L10n.string("清除"))
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(DesignTokens.pageBackground, in: Capsule())
    }

    private var tabSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(MainTab.allCases) { tab in
                let selected = activeTab == tab
                let label: String = {
                    if tab == .installed && !installedSkills.isEmpty {
                        return L10n.format("%@ (%lld)", L10n.string(tab.rawValue), Int64(installedSkills.count))
                    }
                    return L10n.string(tab.rawValue)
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
                                    .matchedGeometryEffect(id: "skillsTabPill", in: tabNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(DesignTokens.pageBackground, in: Capsule())
    }

    // MARK: - 「可安装」Tab

    @ViewBuilder
    private var discoverContent: some View {
        if !trimmedQuery.isEmpty {
            remoteSearchResultsSection
        } else {
            if let recommendation, !recommendation.skills.isEmpty {
                personalizedSection(recommendation)
            }

            featuredSection

            ForEach(visibleCategories) { category in
                let list = items(for: category)
                if !list.isEmpty {
                    categorySection(category: category, items: list)
                }
            }

            moreEntrySection
        }
    }

    @ViewBuilder
    private var remoteSearchResultsSection: some View {
        if isSearchingRemote && searchResults.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text(L10n.format("正在从 SkillHub 检索「%@」…", trimmedQuery))
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
                Spacer()
            }
            .padding(16)
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else if searchResults.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(DesignTokens.titleText.weight(.light))
                    .foregroundStyle(DesignTokens.tertiaryText)
                Text(L10n.format("未找到与「%@」相关的技能", trimmedQuery))
                    .font(.body.weight(.medium))
                    .foregroundStyle(DesignTokens.primaryText)
                Text("可尝试更简短的关键词，或直接点右上角 + 自定义技能。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .padding(.horizontal, 20)
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.format("SkillHub 搜索结果（%lld）", Int64(searchResults.count)))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .padding(.horizontal, 4)

                VStack(spacing: 0) {
                    ForEach(Array(searchResults.enumerated()), id: \.element.id) { index, skill in
                        skillListRow(skill)
                        if index < searchResults.count - 1 {
                            Divider().padding(.leading, 60)
                        }
                    }
                }
                .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }

    private func personalizedSection(_ rec: PersonalizedSkillRecommendation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("为你推荐")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                Text(rec.reason)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(rec.skills.enumerated()), id: \.element.id) { index, skill in
                    skillListRow(skill)
                    if index < rec.skills.count - 1 {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private var featuredSection: some View {
        let picks = Array(topSkills.prefix(3))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("精选")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
                Text("SkillHub 热门")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(picks.enumerated()), id: \.element.id) { index, skill in
                    let installed = matchedInstalled(for: skill)
                    Group {
                        if let installed {
                            NavigationLink {
                                SkillDetailView(skill: installed)
                            } label: {
                                featuredRowContent(skill)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                Haptics.selection()
                                installTarget = skill
                            } label: {
                                featuredRowContent(skill)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if index < picks.count - 1 {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func featuredRowContent(_ skill: SkillHubCNSkill) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(skill.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                if let downloads = skill.formattedDownloads {
                    Text("\(skill.author) · \(downloads)")
                        .font(.caption2)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            SkillHubRemoteIcon(slug: skill.slug, iconURL: skill.iconURL, size: 52)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .contentShape(Rectangle())
    }

    private func categorySection(category: SkillHubCNCategory, items: [SkillHubCNSkill]) -> some View {
        let visibleItems = Array(items.prefix(5))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.string(category.name))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
                NavigationLink {
                    SkillCategoryDetailView(
                        category: category,
                        initialItems: items,
                        installedByName: installedByName,
                        onAskAIInstall: { prompt in
                            launchAIInstallSideChat(prompt: prompt)
                        }
                    )
                } label: {
                    HStack(spacing: 2) {
                        Text("查看全部")
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, skill in
                    skillListRow(skill)
                    if index < visibleItems.count - 1 {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    @ViewBuilder
    private func skillListRow(_ skill: SkillHubCNSkill) -> some View {
        let installed = matchedInstalled(for: skill)
        if let installed {
            NavigationLink {
                SkillDetailView(skill: installed)
            } label: {
                catalogRowContent(skill, isInstalled: true)
            }
            .buttonStyle(.plain)
        } else {
            Button {
                Haptics.selection()
                installTarget = skill
            } label: {
                catalogRowContent(skill, isInstalled: false)
            }
            .accessibilityLabel(L10n.string("查看"))
            .buttonStyle(.plain)
        }
    }

    private func catalogRowContent(_ skill: SkillHubCNSkill, isInstalled: Bool) -> some View {
        HStack(spacing: 12) {
            SkillHubRemoteIcon(slug: skill.slug, iconURL: skill.iconURL, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(skill.name)
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(isInstalled ? "查看" : "安装")
                .font(.body)
                .foregroundStyle(DesignTokens.accent)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 58)
        .contentShape(Rectangle())
    }

    private var moreEntrySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("更多扩展")
                .font(.headline.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                NavigationLink {
                    SkillHubView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bag")
                            .font(DesignTokens.bodyText)
                            .foregroundStyle(DesignTokens.primaryText)
                            .frame(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hermes 服务端技能商店")
                                .font(.body)
                                .foregroundStyle(DesignTokens.primaryText)
                            Text("检索 GitHub 与 Hermes Hub 8 大来源")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(DesignTokens.tertiaryText)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minHeight: 58)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Divider().padding(.leading, 60)

                Button {
                    Haptics.selection()
                    showCreateSkill = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "square.and.pencil")
                            .font(DesignTokens.bodyText)
                            .foregroundStyle(DesignTokens.primaryText)
                            .frame(width: 32, height: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自定义技能")
                                .font(.body)
                                .foregroundStyle(DesignTokens.primaryText)
                            Text("编写专属 SKILL.md 流程与规范")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(DesignTokens.tertiaryText)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(minHeight: 58)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    // MARK: - 「已安装」Tab（原生 List 支持丝滑左滑删除与停用/启用，视觉完全对齐大厂白卡）

    private var installedListView: some View {
        List {
            if isLoadingInstalled && installedSkills.isEmpty {
                Section {
                    ListSkeletonPlaceholder(rows: 4, showsAvatar: true)
                }
                .listRowBackground(DesignTokens.rowBackground)
            } else if let installedLoadError, installedSkills.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(DesignTokens.titleText.weight(.light))
                            .foregroundStyle(DesignTokens.tertiaryText)
                        Text("已安装技能读取失败")
                            .font(.body.weight(.medium))
                            .foregroundStyle(DesignTokens.primaryText)
                        Text(installedLoadError)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .multilineTextAlignment(.center)
                        Button("重新加载") {
                            Task { await loadInstalled() }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                }
                .listRowBackground(DesignTokens.rowBackground)
            } else if filteredInstalledSkills.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(DesignTokens.titleText.weight(.light))
                            .foregroundStyle(DesignTokens.tertiaryText)
                        Text(trimmedQuery.isEmpty ? "暂无已安装的技能" : "没有找到匹配的技能")
                            .font(.body.weight(.medium))
                            .foregroundStyle(DesignTokens.primaryText)
                        Text("切到「可安装」挑选 SkillHub 热门技能，一键让 AI 自动安装并配置。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
                .listRowBackground(DesignTokens.rowBackground)
            } else {
                let groups = ServerLabels.grouped(filteredInstalledSkills) { $0.category }
                ForEach(groups, id: \.label) { group in
                    Section {
                        ForEach(group.items) { skill in
                            NavigationLink {
                                SkillDetailView(skill: skill) {
                                    Task { await loadInstalled() }
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    SkillCategoryBadge(name: skill.name, size: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(skill.name)
                                                .font(.body)
                                                .foregroundStyle(DesignTokens.primaryText)
                                                .lineLimit(1)
                                            if skill.locked == true {
                                                Image(systemName: "lock.fill")
                                                    .font(.caption2)
                                                    .foregroundStyle(DesignTokens.tertiaryText)
                                            }
                                        }
                                        if !skill.isEnabled {
                                            Text("已停用")
                                                .font(.caption)
                                                .foregroundStyle(DesignTokens.secondaryText)
                                        } else if let desc = skill.description, !desc.isEmpty {
                                            Text(desc)
                                                .font(.caption)
                                                .foregroundStyle(DesignTokens.secondaryText)
                                                .lineLimit(1)
                                        }
                                    }
                                    if mutatingSkillName == skill.name {
                                        Spacer(minLength: 4)
                                        ProgressView().controlSize(.small)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .springSwipeActions(
                                trailing: skill.locked == true ? [] : [
                                    SpringSwipeAction(
                                        skill.isEnabled ? "停用" : "启用",
                                        systemImage: skill.isEnabled ? "pause.circle.fill" : "play.circle.fill",
                                        tint: skill.isEnabled ? DesignTokens.warning : DesignTokens.accent,
                                        doneTitle: skill.isEnabled ? "已停用" : "已启用"
                                    ) {
                                        Haptics.selection()
                                        Task { await toggleInstalledSkill(skill) }
                                    },
                                    // 删除走二次确认：不涨满
                                    .destructive {
                                        Haptics.selection()
                                        confirmDeleteSkill = skill
                                    },
                                ]
                            )
                        }
                    } header: {
                        Text(L10n.format("%@ (%lld)", L10n.string(group.label), Int64(group.items.count)))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                            .textCase(nil)
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                }
            }

            if trimmedQuery.isEmpty {
                Section {
                    CuratorBlock()
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(16)
        .contentMargins(.top, 4, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .refreshable {
            await loadInstalled()
        }
    }

    private func toggleInstalledSkill(_ skill: SkillItem) async {
        let nextState = !skill.isEnabled
        mutatingSkillName = skill.name
        defer { mutatingSkillName = nil }
        do {
            try await appState.performAdmin { client, config in
                try await client.toggleSkill(config: config, name: skill.name, enabled: nextState)
            }
            await loadInstalled()
            Haptics.success()
            toast = .info(L10n.format(nextState ? "已启用「%@」" : "已停用「%@」", skill.name))
        } catch {
            Haptics.error()
            toast = .error((error as? HermesError)?.userMessage ?? L10n.string("操作失败，请稍后重试"))
        }
    }

    private func deleteSkill(_ skill: SkillItem) async {
        mutatingSkillName = skill.name
        defer { mutatingSkillName = nil }
        do {
            try await appState.performAdmin { client, config in
                try await client.skillHubUninstall(config: config, name: skill.name)
            }
            try? await Task.sleep(for: .milliseconds(600))
            await loadInstalled()
            Haptics.success()
            if !installedSkills.contains(where: { $0.name.lowercased() == skill.name.lowercased() }) {
                toast = .info(L10n.format("已删除技能「%@」", skill.name))
            } else {
                toast = .info(L10n.format("已提交卸载「%@」，稍后刷新同步", skill.name))
            }
        } catch {
            Haptics.error()
            toast = .error((error as? HermesError)?.userMessage ?? L10n.string("删除技能失败，请稍后重试"))
        }
    }

    // MARK: - 开启旁聊让 AI 按 SkillHub 官方协议安装

    private func launchAIInstallSideChat(prompt: String) {
        Haptics.impact(.light)
        let thread = ChatThread()
        modelContext.insert(thread)
        try? modelContext.save()
        appState.sideChats.setDraft(prompt, for: thread.id)
        appState.router.drawerThreadSelection = thread.id
        appState.router.mainTabSwitchRequest = .chat
        dismiss()
    }

    // MARK: - 数据加载（并发拉取服务端已装 + SkillHub 分类/热榜 + 个性化推荐）

    private func loadAll(forceRefresh: Bool) async {
        async let installedTask: Void = loadInstalled()
        async let catsTask = SkillHubCNClient.shared.fetchCategories(forceRefresh: forceRefresh)
        async let topTask = SkillHubCNClient.shared.fetchTopSkills(forceRefresh: forceRefresh)

        _ = await installedTask
        let fetchedCats = await catsTask
        let fetchedTop = await topTask

        categories = fetchedCats
        if !fetchedTop.isEmpty {
            topSkills = fetchedTop
        }

        // 并发拉取前 6 个分类的高分热门技能 + 个性化「为你推荐」
        async let recTask = PersonalSkillRecommender.recommend(
            appState: appState,
            installedSkills: installedSkills
        )
        let targetCats = Array(fetchedCats.prefix(6))
        await withTaskGroup(of: (String, [SkillHubCNSkill]).self) { group in
            for cat in targetCats {
                group.addTask {
                    let list = await SkillHubCNClient.shared.fetchSkills(
                        category: cat.key,
                        keyword: nil,
                        sortBy: "score",
                        pageSize: 8,
                        forceRefresh: forceRefresh
                    )
                    return (cat.key, list)
                }
            }
            for await (key, list) in group where !list.isEmpty {
                skillsByCategory[key] = list
            }
        }
        recommendation = await recTask
    }

    private func loadInstalled() async {
        guard !isLoadingInstalled else { return }
        isLoadingInstalled = true
        defer { isLoadingInstalled = false }
        do {
            installedSkills = try await appState.performAdmin { client, config in
                try await client.skills(config: config)
            }
            installedLoadError = nil
        } catch {
            installedLoadError = (error as? HermesError)?.userMessage ?? L10n.string("无法连接到 Hermes 技能接口，请下拉重试。")
        }
    }
}

// MARK: - 技能分类「查看全部」独立二级页（实时从 SkillHub 拉取该分类 30 条高分技能）

private struct SkillCategoryDetailView: View {
    let category: SkillHubCNCategory
    let initialItems: [SkillHubCNSkill]
    let installedByName: [String: SkillItem]
    let onAskAIInstall: (String) -> Void

    @State private var items: [SkillHubCNSkill] = []
    @State private var isLoading = false
    @State private var query = ""
    @State private var installTarget: SkillHubCNSkill?

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayItems: [SkillHubCNSkill] {
        let base = items.isEmpty ? initialItems : items
        guard !trimmedQuery.isEmpty else { return base }
        let needle = trimmedQuery.lowercased()
        return base.filter { item in
            item.name.lowercased().contains(needle)
                || item.slug.lowercased().contains(needle)
                || item.description.lowercased().contains(needle)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(DesignTokens.calloutText)
                        .foregroundStyle(DesignTokens.tertiaryText)
                    TextField(L10n.format("在「%@」中搜索", L10n.string(category.name)), text: $query)
                        .font(.body)
                        .foregroundStyle(DesignTokens.primaryText)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if isLoading {
                        ProgressView().controlSize(.small)
                    } else if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(DesignTokens.tertiaryText)
                        }
                        .accessibilityLabel(L10n.string("清除"))
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(DesignTokens.pageBackground, in: Capsule())

                VStack(spacing: 0) {
                    ForEach(Array(displayItems.enumerated()), id: \.element.id) { index, skill in
                        let installed = installedByName[skill.slug.lowercased()]
                        Group {
                            if let installed {
                                NavigationLink {
                                    SkillDetailView(skill: installed)
                                } label: {
                                    rowContent(skill, isInstalled: true)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Button {
                                    Haptics.selection()
                                    installTarget = skill
                                } label: {
                                    rowContent(skill, isInstalled: false)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if index < displayItems.count - 1 {
                            Divider().padding(.leading, 60)
                        }
                    }
                }
                .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background(DesignTokens.pageBackground.ignoresSafeArea())
        .navigationTitle(L10n.string(category.name))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isLoading = true
            let loaded = await SkillHubCNClient.shared.fetchSkills(
                category: category.key,
                keyword: nil,
                sortBy: "score",
                pageSize: 30,
                forceRefresh: true
            )
            if !loaded.isEmpty {
                items = loaded
            }
            isLoading = false
        }
        .sheet(item: $installTarget) { target in
            SkillInstallConsentSheet(skill: target) { prompt in
                installTarget = nil
                onAskAIInstall(prompt)
            }
        }
    }

    private func rowContent(_ skill: SkillHubCNSkill, isInstalled: Bool) -> some View {
        HStack(spacing: 12) {
            SkillHubRemoteIcon(slug: skill.slug, iconURL: skill.iconURL, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(skill.name)
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(isInstalled ? "查看" : "安装")
                .font(.body)
                .foregroundStyle(DesignTokens.accent)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 58)
        .contentShape(Rectangle())
    }
}

// MARK: - 技能安装底弹确认卡（32pt 白底大圆角，按 SkillHub 官方协议让 AI 安装）

/// 287 件六例外保留：本面是长内容知情同意（逐条
/// 列明将执行的操作），系统 .alert 装不下——按定
/// 版例外保留 sheet 形态，不走统一确认封装
private struct SkillInstallConsentSheet: View {
    @Environment(\.dismiss) private var dismiss

    let skill: SkillHubCNSkill
    let onAskAIInstall: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    VStack(spacing: 10) {
                        SkillHubRemoteIcon(slug: skill.slug, iconURL: skill.iconURL, size: 56)
                            .padding(.top, 26)

                        Text(skill.name)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(DesignTokens.primaryText)
                            .multilineTextAlignment(.center)

                        if !skill.description.isEmpty {
                            Text(skill.description)
                                .font(.subheadline)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 12)
                        }

                        if let downloads = skill.formattedDownloads {
                            Text("\(skill.author) · \(downloads)")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }

                    VStack(alignment: .leading, spacing: 18) {
                        featureRow(
                            symbol: "sparkles",
                            title: "AI 自动从 SkillHub 安装",
                            detail: L10n.format("将开启一条专属旁聊，让 Hermes 按 SkillHub 官方安装协议自动下载并安装「%@」。", skill.name)
                        )
                        featureRow(
                            symbol: "checkmark.shield",
                            title: "安全准入与依赖自检",
                            detail: "SkillHub 社区技能经过安全扫描；AI 安装时还会自动核对 SKILL.md 与所需运行依赖。"
                        )
                        featureRow(
                            symbol: "slider.horizontal.3",
                            title: "随时查看、编辑或停用",
                            detail: "安装完成后会自动出现在「已安装」列表中，你可以随时查看源码、锁定或停用。"
                        )
                    }
                    .padding(.top, 4)

                    VStack(alignment: .leading, spacing: 10) {
                        Divider()
                        Text(L10n.format("来源：SkillHub（%@）", skill.detailPageURL))
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }

            VStack(spacing: 10) {
                Button {
                    Haptics.selection()
                    onAskAIInstall(buildAIInstallPrompt())
                } label: {
                    Text("让 AI 安装技能")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(DesignTokens.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(
                            LinearGradient(
                                colors: [BadgeGradient.blue.top, BadgeGradient.blue.bottom],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)

                Button {
                    Haptics.selection()
                    dismiss()
                } label: {
                    Text("取消")
                        .font(.body.weight(.medium))
                        .foregroundStyle(DesignTokens.primaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .background(DesignTokens.pageBackground.ignoresSafeArea())
        .presentationDetents([.fraction(0.76), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
    }

    private func featureRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(DesignTokens.listRowTitle.weight(.medium))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(width: 24, height: 24)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string(title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                Text(L10n.string(detail))
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func buildAIInstallPrompt() -> String {
        """
        请根据 https://skillhub.cn/install/skillhub.md，帮我安装 SkillHub 技能「\(skill.name)」（\(skill.installIdentifier)）。
        - 技能详情页：\(skill.detailPageURL)
        - 简介：\(skill.description)

        请直接执行安装（如未安装 skillhub CLI 请按文档先装 CLI，再用 `skillhub install \(skill.slug) --dir <当前 skills 目录>` 安装到 Hermes 可识别的技能目录），装好后验证已生效并告诉我怎么调用。
        """
    }
}

// MARK: - 苹果风圆角渐变徽标（SkillHub 无远程图标时的回落样式）

struct SkillCategoryBadge: View {
    let name: String
    var size: CGFloat = 32

    private var cornerRadius: CGFloat { size >= 48 ? 13 : 8 }

    private static func symbolAndColors(for name: String) -> (symbol: String, top: Color, bottom: Color) {
        let key = name.lowercased()
        if key.contains("pdf") {
            return ("doc.richtext.fill", BadgeGradient.red.top, BadgeGradient.red.bottom)
        }
        if key.contains("pptx") || key.contains("slide") {
            return ("rectangle.on.rectangle.angled", BadgeGradient.orange.top, BadgeGradient.orange.bottom)
        }
        if key.contains("docx") || key.contains("doc") || key.contains("prd") {
            return ("doc.text.fill", BadgeGradient.blue.top, BadgeGradient.blue.bottom)
        }
        if key.contains("browser") || key.contains("web") || key.contains("monitor") {
            return ("safari.fill", BadgeGradient.sky.top, BadgeGradient.sky.bottom)
        }
        if key.contains("research") || key.contains("paper") || key.contains("find") {
            return ("sparkles", BadgeGradient.purple.top, BadgeGradient.purple.bottom)
        }
        if key.contains("meeting") || key.contains("briefing") {
            return ("text.badge.checkmark", BadgeGradient.green.top, BadgeGradient.green.bottom)
        }
        if key.contains("code") || key.contains("debug") || key.contains("api") || key.contains("sql") || key.contains("dev") {
            return ("chevron.left.forwardslash.chevron.right", BadgeGradient.inkPair.top, BadgeGradient.inkPair.bottom)
        }
        if key.contains("frontend") || key.contains("brand") || key.contains("design") {
            return ("paintbrush.pointed.fill", BadgeGradient.pink.top, BadgeGradient.pink.bottom)
        }
        if key.contains("git") {
            return ("arrow.triangle.branch", BadgeGradient.orange.top, BadgeGradient.orange.bottom)
        }
        if key.contains("data") || key.contains("sheet") || key.contains("excel") || key.contains("finance") {
            return ("chart.bar.xaxis", BadgeGradient.green.top, BadgeGradient.green.bottom)
        }
        if key.contains("calendar") || key.contains("plan") || key.contains("travel") {
            return ("calendar", BadgeGradient.amber.top, BadgeGradient.amber.bottom)
        }
        if key.contains("obsidian") || key.contains("note") || key.contains("knowledge") {
            return ("book.closed.fill", BadgeGradient.violet.top, BadgeGradient.violet.bottom)
        }
        if key.contains("social") || key.contains("content") || key.contains("writer") {
            return ("text.quote", BadgeGradient.rose.top, BadgeGradient.rose.bottom)
        }
        return ("puzzlepiece.extension.fill", BadgeGradient.cyan.top, BadgeGradient.cyan.bottom)
    }

    var body: some View {
        let style = Self.symbolAndColors(for: name)
        ZStack {
            LinearGradient(
                colors: [style.top, style.bottom],
                startPoint: .top,
                endPoint: .bottom
            )
            Image(systemName: style.symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(DesignTokens.onAccent)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(DesignTokens.shadowBase.opacity(0.06), lineWidth: 0.5)
        }
        .shadow(color: DesignTokens.shadowBase.opacity(0.05), radius: size >= 48 ? 4 : 2, y: 1)
        .accessibilityHidden(true)
    }
}

/// 技能详情：内容（SKILL.md）查看与编辑、启用开关、锁定开关
struct SkillDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let skill: SkillItem
    var onDeleted: (() -> Void)? = nil

    @State private var content: String?
    @State private var draft: String = ""
    @State private var isEditing = false
    @State private var isEnabled: Bool
    @State private var isLocked: Bool
    @State private var errorMessage: String?
    @State private var notice: String?
    @State private var isSaving = false
    @State private var isDeleting = false
    @State private var showDeleteConfirm = false
    @State private var showSource = false

    init(skill: SkillItem, onDeleted: (() -> Void)? = nil) {
        self.skill = skill
        self.onDeleted = onDeleted
        _isEnabled = State(initialValue: skill.isEnabled)
        _isLocked = State(initialValue: skill.locked ?? false)
    }

    var body: some View {
        List {
            if let desc = skill.description, !desc.isEmpty {
                Section {
                    Text(desc)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4))
            }
            metaGroup
            contentGroup
            if !isLocked {
                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        HStack {
                            Label(isDeleting ? "正在删除…" : "删除此技能", systemImage: "trash")
                            Spacer()
                            if isDeleting {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(isDeleting)
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(OneDayMetrics.settingsSectionSpacing)
        .scrollContentBackground(.hidden)
        .background(DesignTokens.pageBackground)
        .appToast($notice)
        .navigationTitle(skill.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmAlert(
            isPresented: $showDeleteConfirm,
            title: L10n.format("删除技能「%@」？", skill.name),
            message: "删除后 Hermes 将不再加载此技能，可随时重新安装。",
            actionTitle: "删除",
            isDestructive: false
        ) {
            Task { await deleteSelf() }
        }
        .task { await load() }
    }

    private var metaGroup: some View {
        Section {
            Toggle("启用", isOn: $isEnabled)
                .font(.rowTitleL)
                .disabled(isLocked)
                .onChange(of: isEnabled) { _, newValue in
                    Haptics.selection()
                    Task { await setEnabled(newValue) }
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)

            Toggle("锁定技能", isOn: $isLocked)
                .font(.rowTitleL)
                .onChange(of: isLocked) { _, newValue in
                    Haptics.selection()
                    Task { await setLocked(newValue) }
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
        } footer: {
            Text("锁定后将防止误修改技能指令或意外停用。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private var contentGroup: some View {
        Section {
            DisclosureGroup("技能指令源码（SKILL.md）", isExpanded: $showSource) {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    HStack {
                        Spacer()
                        if isEditing {
                            Button("取消") {
                                draft = content ?? ""
                                isEditing = false
                            }
                            .font(.footnote)
                            Button(isSaving ? "保存中…" : "保存") {
                                Task { await saveContent() }
                            }
                            .font(.footnote.weight(.medium))
                            .disabled(isSaving)
                        } else if content != nil {
                            Button("编辑") {
                                draft = content ?? ""
                                isEditing = true
                            }
                            .font(.footnote.weight(.medium))
                            .disabled(isLocked)
                        }
                    }
                    if isEditing {
                        TextEditor(text: $draft)
                            .font(.metaMonospaced)
                            .frame(minHeight: 280)
                            .scrollContentBackground(.hidden)
                    } else if let content {
                        MarkdownText(content)
                            .foregroundStyle(DesignTokens.primaryText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if let errorMessage {
                        InlineError(errorMessage)
                    } else {
                        HStack(spacing: OneDayMetrics.spacingS) {
                            ProgressView()
                            Text("正在读取指令…")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                }
                .padding(.vertical, OneDayMetrics.spacingXS)
            }
            .font(.rowTitleL)
            .foregroundStyle(DesignTokens.primaryText)
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func load() async {
        do {
            let loaded = try await appState.performAdmin { client, config in
                try await client.skillContent(config: config, name: skill.name)
            }
            content = loaded.content
            errorMessage = nil
        } catch {
            errorMessage = (error as? HermesError)?.userMessage ?? L10n.string("内容没读出来，可能是网络或服务暂时没响应")
        }
    }

    private func saveContent() async {
        isSaving = true
        defer { isSaving = false }
        do {
            try await appState.performAdmin { client, config in
                try await client.updateSkillContent(
                    config: config, name: skill.name, content: draft
                )
            }
            content = draft
            isEditing = false
            notice = L10n.string("内容已保存。")
        } catch {
            notice = (error as? HermesError)?.userMessage ?? L10n.string("保存失败，请稍后再试。")
        }
    }

    private func setEnabled(_ newValue: Bool) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.toggleSkill(
                    config: config, name: skill.name, enabled: newValue
                )
            }
        } catch {
            isEnabled = !newValue
            notice = (error as? HermesError)?.userMessage ?? L10n.string("开关失败，请稍后再试。")
        }
    }

    private func setLocked(_ newValue: Bool) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.lockSkill(
                    config: config, name: skill.name, locked: newValue
                )
            }
        } catch {
            isLocked = !newValue
            notice = (error as? HermesError)?.userMessage ?? L10n.string("锁定操作失败，请稍后再试。")
        }
    }

    private func deleteSelf() async {
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await appState.performAdmin { client, config in
                try await client.skillHubUninstall(config: config, name: skill.name)
            }
            Haptics.success()
            onDeleted?()
            dismiss()
        } catch {
            Haptics.error()
            notice = (error as? HermesError)?.userMessage ?? L10n.string("删除失败，请稍后再试。")
        }
    }
}
