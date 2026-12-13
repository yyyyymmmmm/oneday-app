import AuthenticationServices
import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import WebKit

/// 连接器页（像素级对标大厂标准）：
/// - 顶部白色圆角搜索栏 + 两段式大药丸切换「可连接 ｜ 已连接」；
/// - 「可连接」：精选大卡（左文案 + 右 52×52 真实品牌图标）→ 场景分类分组（效率提升 / 开发与云服务 / 商业与协作，带「查看全部 >」，纯蓝字「查看 / 连接」）→ 自定义连接器卡；
/// - 「已连接」：极简纯白大圆角列表（32×32 真实品牌图标 + 名称 + 原生 `>` 箭头），零多余开关与红绿点；
/// - 真实品牌图标：内置官方品牌域名映射，经内存+磁盘缓存异步加载 128px 高清官方品牌 Logo，离线时优雅回落。
struct ConnectorsView: View {
    @Environment(AppState.self) private var appState

    @State private var facade = ConnectorsFacade()
    @State private var query = ""
    @State private var activeTab: MainTab = .available
    @State private var detailTarget: DetailTarget?
    @State private var showAddCustomMCPSheet = false
    @State private var activeEnterprisePreset: EnterpriseEcosystemPreset?
    @State private var toast: AppToast?
    @Namespace private var tabNamespace

    private enum MainTab: String, CaseIterable, Identifiable {
        case available = "可连接"
        case connected = "已连接"
        var id: String { rawValue }
    }

    private enum ServiceGroup: String, CaseIterable, Identifiable {
        case productivity = "效率提升"
        case developer = "开发与云服务"
        case business = "商业与协作"
        case social = "社交与生活"
        var id: String { rawValue }
    }

    private enum DetailTarget: Identifiable {
        case mcpServer(String)
        case catalogEntry(MCPCatalogEntry)

        var id: String {
            switch self {
            case .mcpServer(let name): return "mcp-\(name)"
            case .catalogEntry(let entry): return "catalog-\(entry.name)"
            }
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 合并：Hermes 全量 66 兜底 → 精选预设 → 服务端 `/api/mcp/catalog`（后者覆盖）
    private var allCatalogEntries: [MCPCatalogEntry] {
        var byKey: [String: MCPCatalogEntry] = [:]
        for entry in HermesMCPBrandCatalog.fallbackCatalogEntries {
            byKey[entry.name.lowercased()] = Self.enrichCatalogEntry(entry)
        }
        for preset in Self.officialFeaturedPresets {
            byKey[preset.name.lowercased()] = Self.enrichCatalogEntry(preset)
        }
        for entry in facade.catalogEntries {
            byKey[entry.name.lowercased()] = Self.enrichCatalogEntry(entry)
        }
        return byKey.values.sorted { lhs, rhs in
            let lRank = Self.featuredOrder[lhs.name.lowercased()] ?? 999
            let rRank = Self.featuredOrder[rhs.name.lowercased()] ?? 999
            if lRank != rRank { return lRank < rRank }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// 补齐 n8n 等服务端漏下的必填 env，避免点连接才缺参
    private static func enrichCatalogEntry(_ entry: MCPCatalogEntry) -> MCPCatalogEntry {
        let env = HermesMCPBrandCatalog.enrichedRequiredEnv(for: entry)
        let sameEnv = env.count == entry.requiredEnv.count
            && zip(env, entry.requiredEnv).allSatisfy {
                $0.name == $1.name && $0.prompt == $1.prompt && $0.required == $1.required
            }
        guard !sameEnv else { return entry }
        return MCPCatalogEntry(
            name: entry.name,
            description: entry.description,
            connectorSlug: entry.connectorSlug,
            source: entry.source,
            transport: entry.transport,
            authType: entry.authType,
            requiredEnv: env,
            command: entry.command,
            args: entry.args,
            url: entry.url,
            installUrl: entry.installUrl,
            installRef: entry.installRef,
            bootstrap: entry.bootstrap,
            postInstall: entry.postInstall,
            needsInstall: entry.needsInstall,
            installed: entry.installed,
            enabled: entry.enabled
        )
    }

    private func connectedServer(for rawName: String) -> MCPServerItem? {
        let lower = rawName.lowercased()
        return facade.servers.first { $0.name.lowercased() == lower && facade.isTrulyConnected($0) }
    }

    private var featuredEntries: [MCPCatalogEntry] {
        let picks = ["notion", "github", "figma"]
        let matched = picks.compactMap { key in
            allCatalogEntries.first { $0.name.lowercased() == key }
        }
        return matched.isEmpty ? Array(allCatalogEntries.prefix(3)) : matched
    }

    private func entries(in group: ServiceGroup) -> [MCPCatalogEntry] {
        let base = allCatalogEntries.filter { Self.group(for: $0.name) == group }
        guard !trimmedQuery.isEmpty else { return base }
        let needle = trimmedQuery.lowercased()
        return base.filter { entry in
            entry.name.lowercased().contains(needle)
                || ConnectorBrandStyle.displayName(for: entry.name).lowercased().contains(needle)
                || entry.description.lowercased().contains(needle)
        }
    }

    private var filteredConnectedServers: [MCPServerItem] {
        let active = facade.servers.filter { facade.isTrulyConnected($0) }
        guard !trimmedQuery.isEmpty else { return active }
        let needle = trimmedQuery.lowercased()
        return active.filter { server in
            server.name.lowercased().contains(needle)
                || ConnectorBrandStyle.displayName(for: server.name).lowercased().contains(needle)
        }
    }

    private var customServerCount: Int {
        let known = Set(allCatalogEntries.map { $0.name.lowercased() })
        return facade.servers.filter { !$0.isPluginProvided && !known.contains($0.name.lowercased()) }.count
    }

    var body: some View {
        Group {
            if activeTab == .connected {
                VStack(alignment: .leading, spacing: 20) {
                    searchBar
                    tabSwitcher
                    connectedContent
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        searchBar
                        tabSwitcher
                        availableContent
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
        }
        .background(DesignTokens.pageBackground.ignoresSafeArea())
        .appToast($toast)
        .onChange(of: facade.notice) { _, newValue in
            presentFacadeNotice(newValue)
        }
        .onChange(of: facade.catalogNotice) { _, newValue in
            presentFacadeNotice(newValue)
        }
        .navigationTitle("连接器")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            async let base: Void = facade.refresh(appState: appState)
            async let catalog: Void = facade.loadCatalog(appState: appState)
            _ = await (base, catalog)
        }
        .task {
            async let base: Void = facade.refresh(appState: appState)
            async let catalog: Void = facade.loadCatalog(appState: appState)
            _ = await (base, catalog)
        }
        .sheet(item: $detailTarget) { target in
            detailSheet(for: target)
        }
        .blurScaleSheet(isPresented: $showAddCustomMCPSheet) {
            AddCustomMCPServerSheet(
                existingNames: facade.servers.map(\.name),
                facade: facade,
                appState: appState
            )
        }
        .blurScaleSheet(item: $activeEnterprisePreset) { preset in
            EnterpriseConnectorWizardSheet(
                preset: preset,
                facade: facade,
                appState: appState
            )
        }
    }

    // MARK: - 顶部白色搜索栏 + 大药丸分段控件

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(DesignTokens.calloutText)
                .foregroundStyle(DesignTokens.tertiaryText)
            TextField("搜索连接器", text: $query)
                .font(.body)
                .foregroundStyle(DesignTokens.primaryText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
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
                Button {
                    Haptics.selection()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                        activeTab = tab
                    }
                } label: {
                    Text(L10n.string(tab.rawValue))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? DesignTokens.primaryText : DesignTokens.secondaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(DesignTokens.cardSurface)
                                    .matchedGeometryEffect(id: "connectorsTabPill", in: tabNamespace)
                            }
                        }
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
            }
        }
        .padding(4)
        .background(DesignTokens.pageBackground, in: Capsule())
    }

    private func presentFacadeNotice(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        toast = AppToast(text, tone: noticeTone(for: text))
        facade.notice = nil
        facade.catalogNotice = nil
    }

    private func noticeTone(for text: String) -> FloatingToastView.Tone {
        if text.contains("失败") || text.contains("异常") || text.contains("无法") {
            return .error
        }
        return .info
    }

    // MARK: - 「可连接」Tab（精选大卡 + 分类列表 + 自定义）

    @ViewBuilder
    private var availableContent: some View {
        if trimmedQuery.isEmpty {
            featuredSection
        }

        ForEach(ServiceGroup.allCases) { group in
            let items = entries(in: group)
            if !items.isEmpty {
                categoryGroupSection(group: group, items: items)
            }
        }

        if trimmedQuery.isEmpty {
            customConnectorSection
        }


    }

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("精选")
                .font(.headline.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText)
                .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(featuredEntries.enumerated()), id: \.element.id) { index, entry in
                    let connected = connectedServer(for: entry.name)
                    Button {
                        Haptics.impact(.soft)
                        if let connected {
                            detailTarget = .mcpServer(connected.name)
                        } else {
                            detailTarget = .catalogEntry(entry)
                        }
                    } label: {
                        HStack(alignment: .center, spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(ConnectorBrandStyle.displayName(for: entry.name))
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(DesignTokens.primaryText)
                                let desc = entry.description.isEmpty
                                    ? ConnectorBrandStyle.defaultDescription(for: entry.name)
                                    : entry.description
                                Text(desc)
                                    .font(.subheadline)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer(minLength: 8)
                            ConnectorBrandBadge(name: entry.name, size: 52)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // 2026-12-06 可连接行左滑：已连接的条目
                    // 复用已连接 Tab 同口径（断开＋停用/启用）；
                    // 未连接的条目无可断开/停用的操作，不挂
                    .springSwipeActions(trailing: connected.map { connectedServerSwipeActions(for: $0) } ?? [])

                    if index < featuredEntries.count - 1 {
                        Divider().padding(.leading, 16)
                    }
                }
            }
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private func categoryGroupSection(group: ServiceGroup, items: [MCPCatalogEntry]) -> some View {
        let visibleItems = trimmedQuery.isEmpty ? Array(items.prefix(5)) : items

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.string(group.rawValue))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
                if trimmedQuery.isEmpty {
                    NavigationLink {
                        ConnectorCategoryDetailView(
                            title: L10n.string(group.rawValue),
                            entries: items,
                            facade: facade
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
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, entry in
                    let connected = connectedServer(for: entry.name)
                    let isBusy = facade.installingCatalog.contains(entry.name) || facade.startingOAuth.contains(entry.name)
                    Button {
                        Haptics.impact(.soft)
                        if let connected {
                            detailTarget = .mcpServer(connected.name)
                        } else {
                            detailTarget = .catalogEntry(entry)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            ConnectorBrandBadge(name: entry.name, size: 32)
                            Text(ConnectorBrandStyle.displayName(for: entry.name))
                                .font(.body)
                                .foregroundStyle(DesignTokens.primaryText)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            if isBusy {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(connected != nil ? "查看" : "连接")
                                    .font(.body)
                                    .foregroundStyle(DesignTokens.accent)
                            }
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 54)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    // 2026-12-06 可连接行左滑：已连接的条目
                    // 复用已连接 Tab 同口径（断开＋停用/启用）；
                    // 未连接的条目无可断开/停用的操作，不挂
                    .springSwipeActions(trailing: connected.map { connectedServerSwipeActions(for: $0) } ?? [])

                    if index < visibleItems.count - 1 {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    private var customConnectorSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("自定义")
                .font(.headline.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText)
                .padding(.horizontal, 4)

            Button {
                Haptics.impact(.soft)
                showAddCustomMCPSheet = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "square.grid.2x2")
                        .font(DesignTokens.bodyText)
                        .foregroundStyle(DesignTokens.primaryText)
                        .frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自定义连接器")
                            .font(.body)
                            .foregroundStyle(DesignTokens.primaryText)
                        Text(customServerCount > 0
                            ? L10n.format("%lld 个连接器", Int64(customServerCount))
                            : L10n.string("添加远程 HTTP / 本地 stdio MCP"))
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
            .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    // MARK: - 「已连接」Tab（大厂极简白卡列表：真实图标 + 名称 + 原生 `>`）

    @ViewBuilder
    private var connectedContent: some View {
        List {
            if filteredConnectedServers.isEmpty {
                connectedEmptyState
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                let knownNames = Set(allCatalogEntries.map { $0.name.lowercased() })
                Section {
                    ForEach(filteredConnectedServers) { server in
                        let isCustom = !server.isPluginProvided
                            && !knownNames.contains(server.name.lowercased())
                        connectedServerRow(server, isCustom: isCustom)
                            .springSwipeActions(trailing: connectedServerSwipeActions(for: server))
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 12))
                .listRowBackground(DesignTokens.rowBackground)
                .listRowSeparatorTint(DesignTokens.separator.opacity(0.6))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var connectedEmptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "cable.connector")
                .font(DesignTokens.titleText.weight(.light))
                .foregroundStyle(DesignTokens.tertiaryText)
            Text("暂无已连接的连接器")
                .font(.body.weight(.medium))
                .foregroundStyle(DesignTokens.primaryText)
            Text("切到「可连接」即可接入 Notion、GitHub 或 Figma。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
        .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private func connectedServerRow(_ server: MCPServerItem, isCustom: Bool) -> some View {
        let current = resolvedConnectedServer(server)
        Button {
            Haptics.impact(.soft)
            detailTarget = .mcpServer(current.name)
        } label: {
            HStack(spacing: 12) {
                if isCustom {
                    Image(systemName: "square.grid.2x2")
                        .font(DesignTokens.calloutText)
                        .foregroundStyle(DesignTokens.primaryText)
                        .frame(width: 32, height: 32)
                } else {
                    ConnectorBrandBadge(name: current.name, size: 32)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(ConnectorBrandStyle.displayName(for: current.name))
                        .font(.body)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(1)
                    if isCustom {
                        Text("自定义")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    } else if !current.enabled {
                        Text("已停用")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DesignTokens.tertiaryText)
            }
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func resolvedConnectedServer(_ server: MCPServerItem) -> MCPServerItem {
        facade.servers.first(where: { $0.id == server.id }) ?? server
    }

    /// 弹性侧滑动作（2026-12-06 取代系统 swipeActions，见 SpringSwipeRow）
    private func connectedServerSwipeActions(for server: MCPServerItem) -> [SpringSwipeAction] {
        let current = resolvedConnectedServer(server)
        var actions: [SpringSwipeAction] = []
        if !current.isPluginProvided {
            actions.append(.destructive(
                "断开", systemImage: "trash.fill", doneTitle: "已断开",
                isEnabled: !facade.deletingServers.contains(current.name)
            ) {
                Haptics.selection()
                Task {
                    _ = await facade.deleteServer(current, appState: appState)
                }
            })
        }
        actions.append(SpringSwipeAction(
            current.enabled ? "停用" : "启用",
            systemImage: current.enabled ? "pause.circle.fill" : "play.circle.fill",
            tint: current.enabled ? DesignTokens.warning : DesignTokens.accent,
            doneTitle: current.enabled ? "已停用" : "已启用",
            isEnabled: !facade.toggling.contains(current.name)
        ) {
            Haptics.selection()
            Task {
                await facade.setEnabled(current, to: !current.enabled, appState: appState)
            }
        })
        return actions
    }

    // MARK: - 分类映射与 Hermes 官方精选目录

    private static func group(for rawName: String) -> ServiceGroup {
        let key = rawName.lowercased()
        if [
            "gmail", "google-calendar", "google-drive", "google-sheets",
            "notion", "linear", "atlassian", "jira", "confluence", "asana",
            "airtable", "todoist", "clickup", "feishu", "lark", "microsoft-learn",
            "microsoft", "m365", "outlook", "craft", "monday", "attio", "close",
            "calendly", "gamma",
        ].contains(where: { key.contains($0) }) {
            return .productivity
        }
        if [
            "github", "gitlab", "figma", "supabase", "vercel", "sentry", "n8n",
            "box", "cloudflare", "postgres", "sqlite", "neon", "railway", "netlify",
            "datadog", "grafana", "circleci", "buildkite", "betterstack", "postman",
            "semgrep", "prisma", "motherduck", "globalping", "comfy", "unreal",
            "context7", "deepwiki", "aws-knowledge", "twilio-docs", "hugging",
            "cloudinary", "fireflies",
        ].contains(where: { key.contains($0) }) {
            return .developer
        }
        if [
            "spotify", "instagram", "discord", "telegram", "whatsapp", "line",
            "qq", "signal", "strava", "alltrails", "kiwi", "trivago", "wolfram",
            "robinhood", "rentahuman",
        ].contains(where: { key.contains($0) }) {
            return .social
        }
        return .business
    }

    private static let featuredOrder: [String: Int] = [
        "notion": 1, "linear": 2, "atlassian": 3, "asana": 4, "todoist": 5, "airtable": 6, "clickup": 7,
        "github": 8, "figma": 9, "supabase": 10, "vercel": 11, "sentry": 12, "cloudflare": 13,
        "canva": 14, "stripe": 15, "miro": 16, "intercom": 17, "paypal": 18, "webflow": 19,
    ]

    /// 精选预设：OAuth 一键仅放 DCR 可用的远程 MCP；
    /// GitHub 等改为 PAT／stdio（见 MCPConnectorConnectPolicy）
    private static let officialFeaturedPresets: [MCPCatalogEntry] = {
        let oauth: [(String, String, String)] = [
            ("notion", "读写 Notion 页面、数据库与知识库", "https://mcp.notion.com/mcp"),
            ("linear", "创建与追踪 Linear Issue、周期与项目状态", "https://mcp.linear.app/mcp"),
            ("atlassian", "连接 Jira 工单与 Confluence 文档知识库", "https://mcp.atlassian.com/v1/sse"),
            ("asana", "同步 Asana 任务清单与项目进度", "https://mcp.asana.com/sse"),
            ("todoist", "管理 Todoist 待办事项与日程清单", "https://ai.todoist.net/mcp"),
            ("airtable", "查询与更新 Airtable 多维表格", "https://mcp.airtable.com/mcp"),
            ("clickup", "管理 ClickUp 空间、任务与文档", "https://mcp.clickup.com/mcp"),
            ("figma", "读取 Figma 设计稿节点、组件样式与标注", "https://mcp.figma.com/mcp"),
            ("supabase", "管理 Supabase 数据库表与 SQL 查询", "https://mcp.supabase.com/mcp"),
            ("vercel", "查看 Vercel 部署记录与日志", "https://mcp.vercel.com"),
            ("sentry", "检索 Sentry 线上报错堆栈与异常趋势", "https://mcp.sentry.dev/mcp"),
            ("cloudflare", "管理 Cloudflare 域名 DNS、Workers 与 Pages", "https://mcp.cloudflare.com/mcp"),
            ("canva", "创建和检索 Canva 设计稿与素材模板", "https://mcp.canva.com/mcp"),
            ("stripe", "查询 Stripe 账单、订阅与支付状态", "https://mcp.stripe.com"),
            ("miro", "读取与协作编辑 Miro 在线白板", "https://mcp.miro.com/mcp"),
            ("intercom", "读取 Intercom 客户会话与工单", "https://mcp.intercom.com/sse"),
            ("paypal", "查询 PayPal 订单、发票与交易流水", "https://mcp.paypal.com/mcp"),
            ("webflow", "管理 Webflow 站点 CMS 与发布状态", "https://mcp.webflow.com/sse"),
        ]
        var entries = oauth.map { name, desc, url in
            MCPCatalogEntry(
                name: name, description: desc,
                source: "official_preset", transport: "http",
                authType: "oauth", url: url
            )
        }
        if case .personalAccessToken(let spec) =
            MCPConnectorConnectPolicy.path(forConnectorName: "github") {
            entries.insert(
                MCPCatalogEntry(
                    name: "github",
                    description: "访问代码仓库、Pull Request 与 Issue（填写 GitHub PAT，不走网页 OAuth）",
                    source: "official_preset",
                    transport: spec.transport,
                    authType: "token",
                    requiredEnv: [
                        MCPCatalogEnvSpec(
                            name: spec.envKey,
                            prompt: spec.prompt,
                            required: true
                        ),
                    ],
                    command: spec.command,
                    args: spec.args
                ),
                at: 7
            )
        }
        return entries
    }()

    // MARK: - 详情页

    @ViewBuilder
    private func detailSheet(for target: DetailTarget) -> some View {
        switch target {
        case .mcpServer(let name):
            if let server = facade.servers.first(where: { $0.name == name }) {
                MCPServerDetailView(
                    server: server,
                    facade: facade,
                    appState: appState
                )
            }
        case .catalogEntry(let entry):
            MCPCatalogInstallSheet(
                entry: entry,
                facade: facade,
                appState: appState
            )
        }
    }
}

// MARK: - MCP 服务详情页（真实测试结果、工具数、协议元数据与开关）

private struct MCPServerDetailView: View {
    let server: MCPServerItem
    let facade: ConnectorsFacade
    let appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var showDeleteConfirm = false
    @State private var oauthPollTask: Task<Void, Never>?

    private var currentServer: MCPServerItem {
        facade.servers.first(where: { $0.name == server.name }) ?? server
    }

    private var testResult: MCPTestResult? {
        facade.testResults[server.name]
    }

    private var isTesting: Bool {
        facade.testing.contains(server.name)
    }

    private var toolCount: Int? {
        facade.cachedToolCounts[server.name]
            ?? testResult?.toolCount
            ?? currentServer.tools
    }

    var body: some View {
        NavigationStack {
            List {
                Section("服务概览") {
                    LabeledContent("名称", value: currentServer.name)
                    LabeledContent("来源", value: L10n.string(currentServer.originLabel))
                    if let transport = currentServer.transport, !transport.isEmpty {
                        LabeledContent("传输协议", value: transport.uppercased())
                    }
                    if let endpoint = currentServer.endpointLine {
                        LabeledContent("地址 / 命令") {
                            Text(endpoint)
                                .font(.footnote.monospaced())
                                .foregroundStyle(DesignTokens.secondaryText)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                    if let toolCount {
                        LabeledContent("可用工具数", value: toolCount.formatted(.number.locale(AppLocale.uiLocale)))
                    }
                    Toggle("启用此连接器", isOn: Binding(
                        get: { currentServer.enabled },
                        set: { newValue in
                            Task {
                                await facade.setEnabled(
                                    currentServer, to: newValue, appState: appState
                                )
                            }
                        }
                    ))
                    .disabled(facade.toggling.contains(currentServer.name))
                }

                Section {
                    let policyStore = ToolApprovalPolicyStore.shared
                    let currentTier = policyStore.tier(for: currentServer.name)
                    Picker("工具调用审批策略", selection: Binding(
                        get: { policyStore.tier(for: currentServer.name) },
                        set: { newTier in
                            Haptics.selection()
                            policyStore.setTier(newTier, for: currentServer.name)
                        }
                    )) {
                        ForEach(ToolApprovalTier.allCases) { tier in
                            Text(L10n.string(tier.title)).tag(tier)
                        }
                    }
                    Text(L10n.string(currentTier.subtitle))
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                } header: {
                    Text("读写审批策略档位")
                }

                MCPBudgetPolicySection(serverName: currentServer.name)

                Section {
                    let subStore = MCPEventSubscriptionStore.shared
                    let currentSub = subStore.config(for: currentServer.name)
                    Toggle(isOn: Binding(
                        get: { subStore.config(for: currentServer.name).subscribeEvents },
                        set: { enabled in
                            var updated = subStore.config(for: currentServer.name)
                            updated.subscribeEvents = enabled
                            subStore.update(updated, for: currentServer.name)
                            Task {
                                try? await appState.applyDashboardConfig([
                                    "mcp_servers": .object([
                                        currentServer.name: .object(["subscribe_events": .bool(enabled)]),
                                    ]),
                                ])
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("订阅服务端实时事件推送")
                                .font(.rowTitleL)
                            Text("接收该 MCP 服务的异步通知与状态变更事件")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }

                    if currentSub.subscribeEvents {
                        Toggle("事件同步写入通知中心", isOn: Binding(
                            get: { subStore.config(for: currentServer.name).routeToNotifications },
                            set: { val in
                                var updated = subStore.config(for: currentServer.name)
                                updated.routeToNotifications = val
                                subStore.update(updated, for: currentServer.name)
                            }
                        ))
                    }

                    Toggle(isOn: Binding(
                        get: { subStore.config(for: currentServer.name).allowElicitationForms },
                        set: { val in
                            var updated = subStore.config(for: currentServer.name)
                            updated.allowElicitationForms = val
                            subStore.update(updated, for: currentServer.name)
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("允许对话内 Elicitation 交互表单")
                                .font(.rowTitleL)
                            Text("服务请求补充参数时，直接在对话流渲染原生表单卡")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                } header: {
                    Text("事件订阅与 Elicitation")
                }

                if currentServer.url != nil && !currentServer.isPluginProvided {
                    let connectPath = MCPConnectorConnectPolicy.path(
                        forConnectorName: currentServer.name
                    )
                    Section("OAuth 2.1 授权") {
                        let flow = facade.oauthFlows[currentServer.name]
                        let isStarting = facade.startingOAuth.contains(currentServer.name)
                        let canOneTap = MCPConnectorConnectPolicy.allowsOneTapOAuth(
                            forConnectorName: currentServer.name
                        )
                        if case .openInstall = connectPath {
                            Text("此服务无需网页授权，安装后即可测通。")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if !canOneTap {
                            Text(
                                connectPath.blockedOrTokenHint(
                                    displayName: ConnectorBrandStyle.displayName(
                                        for: currentServer.name
                                    )
                                )
                            )
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        } else {
                            if let caveat = MCPConnectorConnectPolicy.oneTapCaveat(
                                forConnectorName: currentServer.name
                            ) {
                                Text(caveat)
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Button {
                                Task {
                                    await runDetailOAuthFlow()
                                }
                            } label: {
                                HStack {
                                    Label(
                                        "完成 OAuth 授权",
                                        systemImage: "person.badge.key.fill"
                                    )
                                    Spacer()
                                    if isStarting {
                                        ProgressView().controlSize(.small)
                                    }
                                }
                            }
                            .disabled(isStarting)
                        }

                        if let flow {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    if flow.isSuccess {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(DesignTokens.success)
                                        Text("授权已完成")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(DesignTokens.successText)
                                    } else if flow.isTerminal {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .foregroundStyle(DesignTokens.danger)
                                        Text("授权未完成")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(DesignTokens.danger)
                                    } else {
                                        ProgressView().controlSize(.small)
                                        Text("正在等待授权确认，完成后会自动返回…")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(DesignTokens.primaryText)
                                    }
                                    Spacer()
                                    if !flow.isTerminal {
                                        Button("取消", role: .destructive) {
                                            oauthPollTask?.cancel()
                                            Task {
                                                await facade.cancelOAuth(
                                                    for: currentServer.name,
                                                    appState: appState
                                                )
                                            }
                                        }
                                        .font(.caption.weight(.semibold))
                                    }
                                }
                                if let err = flow.error, !err.isEmpty {
                                    Text(
                                        MCPOAuthErrorHumanizer.userMessage(
                                            raw: err,
                                            displayName: ConnectorBrandStyle.displayName(
                                                for: currentServer.name
                                            )
                                        )
                                    )
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.danger)
                                    .fixedSize(horizontal: false, vertical: true)
                                }
                                if let tools = flow.tools, !tools.isEmpty {
                                    Text(L10n.format("已发现 %lld 个工具：%@", Int64(tools.count), tools.prefix(5).formatted(.list(type: .and).locale(AppLocale.uiLocale))))
                                        .font(.caption)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .onDisappear {
                        oauthPollTask?.cancel()
                    }
                }

                Section("连通性测试") {
                    Button {
                        Task {
                            await facade.test(currentServer, appState: appState)
                        }
                    } label: {
                        HStack {
                            Label("立即测试连接", systemImage: "bolt.horizontal.circle")
                            Spacer()
                            if isTesting {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(isTesting)

                    if let result = testResult {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: result.succeeded
                                      ? "checkmark.circle.fill"
                                      : "xmark.circle.fill")
                                    .foregroundStyle(result.succeeded ? DesignTokens.success : DesignTokens.danger)
                                Text(result.succeeded ? "连接正常" : "测试未通过")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(result.succeeded ? DesignTokens.successText : DesignTokens.danger)
                                if let count = result.toolCount {
                                    Text(L10n.format("· 发现 %lld 个工具", Int64(count)))
                                        .font(.footnote)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                            }
                            if let msg = result.displayMessage, !msg.isEmpty {
                                Text(msg)
                                    .font(.footnote)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                if !currentServer.isPluginProvided {
                    Section {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            HStack {
                                Label("移除此 MCP 服务", systemImage: "trash")
                                Spacer()
                                if facade.deletingServers.contains(currentServer.name) {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .disabled(facade.deletingServers.contains(currentServer.name))
                    }
                }
            }
            .navigationTitle(currentServer.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .confirmAlert(
                isPresented: $showDeleteConfirm,
                title: L10n.format("移除「%@」？", currentServer.name),
                message: L10n.string("移除后 Hermes 将不再挂载此 MCP 服务的工具，可随时重新添加。"),
                actionTitle: "移除",
                isDestructive: false
            ) {
                Task {
                    let removed = await facade.deleteServer(currentServer, appState: appState)
                    if removed { dismiss() }
                }
            }
        }
    }

    /// 详情页授权：与精选一键同一套——应用内会话＋
    /// 关页后 settle／test，禁止 openURL 外跳后误判失败
    private func runDetailOAuthFlow() async {
        let name = currentServer.name
        guard MCPConnectorConnectPolicy.allowsOneTapOAuth(
            forConnectorName: name
        ) else { return }

        oauthPollTask?.cancel()
        guard let authURL = await facade.startOAuth(
            for: currentServer, appState: appState, silent: true
        ) else {
            if facade.oauthFlows[name]?.isSuccess == true {
                await facade.loadServers(appState: appState)
            }
            return
        }
        let flowID = facade.oauthFlows[name]?.flowID
        if let flowID {
            oauthPollTask = Task {
                await facade.pollOAuthUntilSettled(
                    serverName: name,
                    flowID: flowID,
                    appState: appState,
                    silent: true
                )
                await MainActor.run {
                    if facade.oauthFlows[name]?.isTerminal == true {
                        ConnectorWebAuthSession.shared.cancelActive()
                    }
                }
            }
        }
        await ConnectorWebAuthSession.shared.present(
            url: authURL,
            title: L10n.format("连接 %@", ConnectorBrandStyle.displayName(for: name))
        )
        _ = await facade.settleOAuthAfterBrowserDismiss(
            serverName: name,
            flowID: flowID,
            appState: appState
        )
        oauthPollTask?.cancel()
        oauthPollTask = nil
    }
}

// MARK: - 添加自定义 Remote HTTP/SSE 或 stdio MCP 服务表单

private struct AddCustomMCPServerSheet: View {
    let existingNames: [String]
    let facade: ConnectorsFacade
    let appState: AppState
    @Environment(\.dismiss) private var dismiss

    private enum Mode: String, CaseIterable, Identifiable {
        case remoteHTTP = "远程 HTTP / SSE"
        case localStdio = "本地命令行 (stdio)"
        var id: String { rawValue }
    }

    private enum AuthMode: String, CaseIterable, Identifiable {
        case none = "无需鉴权"
        case header = "Bearer 密钥"
        case oauth = "OAuth 2.1"
        var id: String { rawValue }

        var apiValue: String {
            switch self {
            case .none: return "none"
            case .header: return "header"
            case .oauth: return "oauth"
            }
        }
    }

    @State private var mode: Mode = .remoteHTTP
    @State private var name = ""
    @State private var url = ""
    @State private var authMode: AuthMode = .none
    @State private var bearerToken = ""
    @State private var command = ""
    @State private var argsText = ""
    @State private var envLines = ""

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameConflict: Bool {
        !trimmedName.isEmpty && existingNames.contains(trimmedName)
    }

    private var canSubmit: Bool {
        guard !trimmedName.isEmpty, !nameConflict, !facade.isAddingServer else { return false }
        switch mode {
        case .remoteHTTP:
            let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmedURL.hasPrefix("http://") || trimmedURL.hasPrefix("https://")
        case .localStdio:
            return !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基础信息") {
                    TextField("服务名称（如 github / notion）", text: $name)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if nameConflict {
                        Text("已有同名 MCP 服务，请换一个名称。")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.danger)
                    }
                    Picker("接入方式", selection: $mode) {
                        ForEach(Mode.allCases) { m in
                            Text(L10n.string(m.rawValue)).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if mode == .remoteHTTP {
                    Section("远程 MCP 地址") {
                        TextField("https://example.com/mcp", text: $url)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                        Picker("鉴权方式", selection: $authMode) {
                            ForEach(AuthMode.allCases) { item in
                                Text(L10n.string(item.rawValue)).tag(item)
                            }
                        }
                        if authMode == .header {
                            SecureField("Bearer Token / API Key", text: $bearerToken)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                    }
                } else {
                    Section("本地命令（运行在 Hermes 宿主机）") {
                        TextField("命令（如 npx / uvx / python3）", text: $command)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("参数（空格分隔，如 -y @modelcontextprotocol/server-github）", text: $argsText)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    Section("环境变量（可选，每行 KEY=VALUE）") {
                        TextEditor(text: $envLines)
                            .font(.footnote.monospaced())
                            .frame(minHeight: 72)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
            }
            .pageSelectionMotion(mode)
            .navigationTitle("添加自定义 MCP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(facade.isAddingServer ? "添加中…" : "添加") {
                        Task { await submit() }
                    }
                    .disabled(!canSubmit)
                }
            }
        }
    }

    private func submit() async {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedArgs = argsText
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        var parsedEnv: [String: String] = [:]
        for line in envLines.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let v = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if !k.isEmpty { parsedEnv[k] = v }
        }
        let ok = await facade.addCustomServer(
            name: trimmedName,
            url: mode == .remoteHTTP ? trimmedURL : nil,
            command: mode == .localStdio ? trimmedCmd : nil,
            args: mode == .localStdio ? parsedArgs : [],
            env: mode == .localStdio ? parsedEnv : [:],
            auth: mode == .remoteHTTP ? authMode.apiValue : nil,
            bearerToken: (mode == .remoteHTTP && authMode == .header) ? bearerToken : nil,
            appState: appState
        )
        if ok { dismiss() }
    }
}

// MARK: - 连接器一键授权底弹页（对标大厂授权确认卡：品牌大图标 + 3条权益说明 + 蓝渐变「连接」一键拉起网页 OAuth）

private struct MCPCatalogInstallSheet: View {
    let entry: MCPCatalogEntry
    let facade: ConnectorsFacade
    let appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var envValues: [String: String] = [:]
    @State private var isConnecting = false
    @State private var statusMessage: String?
    @State private var alertMessage: String?
    @State private var showErrorAlert = false
    @State private var oauthPollTask: Task<Void, Never>?

    private var displayName: String {
        ConnectorBrandStyle.displayName(for: entry.name)
    }

    private var subtitleText: String {
        let desc = entry.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return desc.isEmpty ? ConnectorBrandStyle.defaultDescription(for: entry.name) : desc
    }

    private var connectPolicy: MCPConnectorConnectPolicy {
        MCPConnectorConnectPolicy.path(forConnectorName: entry.name)
    }

    private var connectButtonTitle: String {
        if isConnecting {
            switch connectPolicy {
            case .personalAccessToken: return L10n.string("正在登记…")
            case .oneTapOAuth: return L10n.string("正在跳转授权…")
            case .openInstall: return L10n.string("正在安装…")
            case .blockedOneTap: return L10n.string("无法一键连接")
            }
        }
        switch connectPolicy {
        case .personalAccessToken: return L10n.string("用令牌连接")
        case .oneTapOAuth, .openInstall: return L10n.string("连接")
        case .blockedOneTap: return L10n.string("无法一键连接")
        }
    }

    private var canConnect: Bool {
        guard !isConnecting, !facade.installingCatalog.contains(entry.name) else { return false }
        if case .blockedOneTap = connectPolicy { return false }
        for spec in entry.requiredEnv where spec.required {
            let value = envValues[spec.name]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if value.isEmpty { return false }
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    // 顶部品牌图标 + 标题 + 一句话说明
                    VStack(spacing: 10) {
                        ConnectorBrandBadge(name: entry.name, size: 56)
                            .padding(.top, 26)

                        Text(displayName)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(DesignTokens.primaryText)
                            .multilineTextAlignment(.center)

                        if !subtitleText.isEmpty {
                            Text(subtitleText)
                                .font(.subheadline)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 12)
                        }
                    }

                    // 三条大厂标准权限与安全说明
                    VStack(alignment: .leading, spacing: 18) {
                        consentFeatureRow(
                            symbol: "sparkles",
                            title: "随时获取最新内容",
                            detail: "有天会按你的指令读取 \(displayName) 中的最新信息，帮助你高效处理日常工作。"
                        )
                        consentFeatureRow(
                            symbol: "slider.horizontal.3",
                            title: "你可以选择有天能执行的操作",
                            detail: "默认情况下，有天会先询问确认，再执行涉及写入或修改的操作。你随时可以在设置中管理权限或断开连接。"
                        )
                        consentFeatureRow(
                            symbol: "eye",
                            title: "时刻保持关注",
                            detail: "有天可能会按流程自动执行操作，请留意审批提示。所有数据仅在你的 Hermes 服务器与 \(displayName) 之间流转。"
                        )
                    }
                    .padding(.top, 4)

                    if let caveat = MCPConnectorConnectPolicy.oneTapCaveat(
                        forConnectorName: entry.name
                    ) {
                        Text(caveat)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }
                    if case .personalAccessToken = connectPolicy {
                        Text("此连接器使用个人访问令牌接入，不会打开网页授权。令牌只发给你的 Hermes 服务器。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }
                    if case .openInstall = connectPolicy {
                        Text("此连接器无需网页授权，点连接后会直接在 Hermes 安装并测通。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }

                    // 仅当该服务明确需要 API Key / 凭据时才展示极简输入框
                    if !entry.requiredEnv.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(entry.requiredEnv) { spec in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        Text(spec.prompt.isEmpty ? spec.name : spec.prompt)
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(DesignTokens.primaryText)
                                        if spec.required {
                                            Text("必填")
                                                .font(.caption2)
                                                .foregroundStyle(DesignTokens.danger)
                                        }
                                    }
                                    let binding = Binding<String>(
                                        get: { envValues[spec.name] ?? "" },
                                        set: { envValues[spec.name] = $0 }
                                    )
                                    Group {
                                        if spec.looksSecret {
                                            SecureField("输入 \(spec.name)", text: binding)
                                        } else {
                                            TextField("输入 \(spec.name)", text: binding)
                                        }
                                    }
                                    .font(.subheadline)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                    .padding(.horizontal, 14)
                                    .frame(height: 44)
                                    .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                            }
                        }
                    }

                    // 实时授权进度条（仅授权进行中显示）
                    if let statusMessage {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(statusMessage)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(DesignTokens.primaryText)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    // 底部细分隔线 + 隐私说明
                    VStack(alignment: .leading, spacing: 10) {
                        Divider()
                        Text("连接后，有天 会通过你的 Hermes 服务器与 \(displayName) 交换授权信息。你可以随时在「已连接」列表中查看权限、测试连通性或断开连接。")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }

            // 底部固定双按钮：大厂蓝渐变胶囊「连接」+「取消」
            VStack(spacing: 10) {
                Button {
                    Haptics.impact(.soft)
                    Task { await performOneTapConnect() }
                } label: {
                    HStack(spacing: 8) {
                        if isConnecting {
                            ProgressView()
                                .tint(DesignTokens.onAccent)
                                .controlSize(.small)
                        }
                        Text(connectButtonTitle)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.onAccent)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(
                        LinearGradient(
                            colors: canConnect
                                ? [BadgeGradient.blue.top, BadgeGradient.blue.bottom]
                                : [DesignTokens.tertiaryText, DesignTokens.tertiaryText],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canConnect)

                Button {
                    Haptics.impact(.soft)
                    oauthPollTask?.cancel()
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
        .presentationDetents([.fraction(0.84), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
        .blurScaleAlert(Text("无法连接 \(displayName)"), isPresented: $showErrorAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(alertMessage ?? L10n.string("授权未完成，请稍后重试。"))
        }
        .onDisappear {
            oauthPollTask?.cancel()
        }
    }

    private func consentFeatureRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(DesignTokens.listRowTitle.weight(.medium))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(width: 24, height: 24)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func presentError(_ raw: String?) {
        alertMessage = MCPOAuthErrorHumanizer.userMessage(
            raw: raw, displayName: displayName
        )
        showErrorAlert = true
    }

    /// 按 MCPConnectorConnectPolicy 分流：令牌登记 /
    /// 一键 OAuth（含关页 settle）／禁止一键。
    private func performOneTapConnect() async {
        isConnecting = true
        defer {
            if isConnecting {
                isConnecting = false
                statusMessage = nil
            }
        }

        switch connectPolicy {
        case .blockedOneTap(let reason):
            presentError(reason)
            isConnecting = false
            statusMessage = nil
            return

        case .personalAccessToken(let spec):
            statusMessage = L10n.format("正在向 Hermes 登记 %@…", displayName)
            await connectWithPersonalAccessToken(spec)

        case .openInstall:
            statusMessage = L10n.format("正在安装 %@…", displayName)
            await connectWithOpenInstall()

        case .oneTapOAuth:
            statusMessage = L10n.format("正在向 %@ 发起官方授权…", displayName)
            await connectWithOneTapOAuth()
        }
    }

    /// auth:none 公开 MCP：目录安装 + 测连，不走 OAuth
    private func connectWithOpenInstall() async {
        let cleaned = envValues
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty }

        let existingServer = facade.servers.first {
            $0.name.lowercased() == entry.name.lowercased()
        }
        let targetName = existingServer?.name ?? entry.name
        var registeredOK = (existingServer != nil)

        if !registeredOK {
            if entry.source == "official_preset" || entry.source == "hermes_catalog",
               !facade.catalogEntries.contains(where: {
                   $0.name.lowercased() == entry.name.lowercased()
               }) {
                registeredOK = await facade.addCustomServer(
                    name: entry.name,
                    url: entry.url,
                    command: entry.command,
                    args: entry.args,
                    env: cleaned,
                    auth: "none",
                    bearerToken: nil,
                    appState: appState,
                    silent: true
                )
            } else {
                registeredOK = await facade.installCatalogEntry(
                    entry,
                    env: cleaned,
                    enable: true,
                    appState: appState,
                    silent: true
                )
            }
        }

        guard registeredOK else {
            isConnecting = false
            statusMessage = nil
            presentError(
                facade.lastOAuthError
                    ?? "无法在 Hermes 安装 \(displayName)，请检查服务器连接。"
            )
            return
        }

        if let server = facade.servers.first(where: {
            $0.name.lowercased() == targetName.lowercased()
        }) {
            statusMessage = L10n.format("正在测通 %@…", displayName)
            await facade.test(server, appState: appState)
        }
        await facade.loadServers(appState: appState)

        let testResult = facade.testResults[targetName]
        let isInstalled = facade.servers.contains(where: {
            $0.name.lowercased() == targetName.lowercased()
        })
        let trulyConnected = isInstalled && (testResult?.succeeded == true)

        isConnecting = false
        statusMessage = nil
        if trulyConnected {
            Haptics.success()
            dismiss()
        } else {
            if existingServer == nil && isInstalled {
                _ = await facade.deleteServer(
                    name: targetName, appState: appState, silent: true
                )
            }
            presentError(
                testResult?.displayMessage
                    ?? "\(displayName) 连通性测试未通过，请检查服务器网络后重试。"
            )
        }
    }

    private func connectWithPersonalAccessToken(
        _ spec: MCPConnectorConnectPolicy.PersonalAccessTokenSpec
    ) async {
        let cleaned = envValues
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty }
        guard let token = cleaned[spec.envKey], !token.isEmpty else {
            presentError("请先填写 \(spec.prompt)。")
            isConnecting = false
            statusMessage = nil
            return
        }

        let existing = facade.servers.first {
            $0.name.lowercased() == entry.name.lowercased()
        }
        let targetName = existing?.name ?? entry.name
        let registeredOK: Bool
        if existing != nil {
            registeredOK = true
        } else {
            registeredOK = await facade.addCustomServer(
                name: targetName,
                url: nil,
                command: entry.command ?? spec.command,
                args: entry.args.isEmpty ? spec.args : entry.args,
                env: cleaned,
                auth: "none",
                bearerToken: nil,
                appState: appState,
                silent: true
            )
        }
        guard registeredOK else {
            presentError(
                facade.lastOAuthError
                    ?? "无法在 Hermes 登记 \(displayName)，请检查服务器连接。"
            )
            isConnecting = false
            statusMessage = nil
            return
        }

        if let server = facade.servers.first(where: {
            $0.name.lowercased() == targetName.lowercased()
        }) {
            await facade.test(server, appState: appState)
        }
        await facade.loadServers(appState: appState)
        let connected = facade.servers.first(where: {
            $0.name.lowercased() == targetName.lowercased()
        }).map { facade.isTrulyConnected($0) } ?? false
            || facade.testResults[targetName]?.succeeded == true
            || facade.verifiedOAuthServers.contains(targetName.lowercased())

        isConnecting = false
        statusMessage = nil
        if connected || facade.servers.contains(where: {
            $0.name.lowercased() == targetName.lowercased()
        }) {
            // stdio 登记成功即保留；测连失败仍留服务供用户重试
            Haptics.success()
            dismiss()
        } else {
            presentError("\(displayName) 登记未成功，请检查令牌后重试。")
        }
    }

    private func connectWithOneTapOAuth() async {
        let cleaned = envValues
            .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.value.isEmpty }

        let existingServer = facade.servers.first {
            $0.name.lowercased() == entry.name.lowercased()
        }
        let shouldRollbackOnFailure = (existingServer == nil)
            || (existingServer.map { !facade.isTrulyConnected($0) } ?? false)
        let targetName = existingServer?.name ?? entry.name
        var registeredOK = (existingServer != nil)

        if !registeredOK {
            if entry.source == "official_preset"
                && !facade.catalogEntries.contains(where: {
                    $0.name.lowercased() == entry.name.lowercased()
                }) {
                registeredOK = await facade.addCustomServer(
                    name: entry.name,
                    url: entry.url,
                    command: entry.command,
                    args: entry.args,
                    env: cleaned,
                    auth: entry.authType ?? "oauth",
                    bearerToken: nil,
                    appState: appState,
                    silent: true
                )
            } else {
                registeredOK = await facade.installCatalogEntry(
                    entry,
                    env: cleaned,
                    enable: true,
                    appState: appState,
                    silent: true
                )
            }
        }

        guard registeredOK else {
            isConnecting = false
            statusMessage = nil
            presentError(
                facade.lastOAuthError
                    ?? "无法在 Hermes 服务端登记 \(displayName)，请检查服务器连接。"
            )
            return
        }

        if let authURL = await facade.startOAuth(
            serverName: targetName, appState: appState, silent: true
        ) {
            statusMessage = L10n.format("请在授权页完成 %@ 登录，完成后会自动返回…", displayName)
            let flowID = facade.oauthFlows[targetName]?.flowID

            if let flowID {
                oauthPollTask?.cancel()
                oauthPollTask = Task {
                    await facade.pollOAuthUntilSettled(
                        serverName: targetName,
                        flowID: flowID,
                        appState: appState,
                        silent: true
                    )
                    await MainActor.run {
                        if facade.oauthFlows[targetName]?.isTerminal == true {
                            ConnectorWebAuthSession.shared.cancelActive()
                        }
                    }
                }
            }

            await ConnectorWebAuthSession.shared.present(
                url: authURL,
                title: L10n.format("连接 %@", displayName)
            )

            statusMessage = L10n.format("正在确认 %@ 授权结果…", displayName)
            let succeeded = await facade.settleOAuthAfterBrowserDismiss(
                serverName: targetName,
                flowID: flowID,
                appState: appState
            )
            oauthPollTask?.cancel()
            oauthPollTask = nil
            isConnecting = false
            statusMessage = nil
            if succeeded {
                await facade.loadServers(appState: appState)
                Haptics.success()
                dismiss()
            } else {
                let rawErr = facade.oauthFlows[targetName]?.error
                if shouldRollbackOnFailure {
                    await facade.cancelOAuth(
                        for: targetName, appState: appState
                    )
                    _ = await facade.deleteServer(
                        name: targetName, appState: appState, silent: true
                    )
                }
                presentError(
                    rawErr
                        ?? "还没确认到 \(displayName) 已连接，请下拉刷新连接器列表查看，或稍后重试。"
                )
            }
            return
        }

        if facade.oauthFlows[targetName]?.isSuccess == true {
            await facade.loadServers(appState: appState)
            isConnecting = false
            statusMessage = nil
            Haptics.success()
            dismiss()
            return
        }

        let rawErr = facade.oauthFlows[targetName]?.error
            ?? facade.lastOAuthError
        if shouldRollbackOnFailure {
            _ = await facade.deleteServer(
                name: targetName, appState: appState, silent: true
            )
        }
        isConnecting = false
        statusMessage = nil
        presentError(rawErr)
    }
}

// MARK: - 原生应用内 OAuth 授权会话（拦截 Hermes 回调零闪屏自动收起 + 一键切 Safari 兜底）

@MainActor
private final class ConnectorWebAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = ConnectorWebAuthSession()
    private var activeSession: ASWebAuthenticationSession?
    private weak var activeWebNav: UINavigationController?
    private var pendingResume: (() -> Void)?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let key = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }) {
            return key
        }
        if let first = scenes.first?.windows.first {
            return first
        }
        return ASPresentationAnchor()
    }

    private func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let root = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow })?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }

    func cancelActive() {
        activeSession?.cancel()
        activeSession = nil
        if let nav = activeWebNav {
            activeWebNav = nil
            let resume = pendingResume
            pendingResume = nil
            nav.dismiss(animated: true) {
                resume?()
            }
        } else if let resume = pendingResume {
            pendingResume = nil
            resume()
        }
    }

    /// 默认用应用内原生 Web 授权页：在 Hermes `/api/mcp/oauth/callback/` 抵达瞬间
    /// 立即遮罩并自动关闭，彻底消除裸 HTML `Authorization received` 停留；
    /// 右上角提供「Safari」一键切换（兼容 Google/Apple SSO 与 Passkey）。
    func present(url: URL, title: String = L10n.string("安全授权")) async {
        guard let hostVC = topMostViewController() else {
            await presentInSystemSafari(url: url)
            return
        }
        var handoffToSafariURL: URL?
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            let finishOnce: () -> Void = { [weak self] in
                guard !resumed else { return }
                resumed = true
                self?.pendingResume = nil
                self?.activeWebNav = nil
                continuation.resume()
            }
            self.pendingResume = finishOnce

            let webVC = ConnectorOAuthWebViewController(
                initialURL: url,
                titleText: title,
                onRequestSafariHandoff: { currentURL in
                    handoffToSafariURL = currentURL
                },
                onDismissed: {
                    finishOnce()
                }
            )
            let nav = UINavigationController(rootViewController: webVC)
            nav.modalPresentationStyle = .pageSheet
            nav.presentationController?.delegate = webVC
            self.activeWebNav = nav
            hostVC.present(nav, animated: true)
        }
        if let safariURL = handoffToSafariURL {
            await presentInSystemSafari(url: safariURL)
        }
    }

    private func presentInSystemSafari(url: URL) async {
        await withCheckedContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: nil) { [weak self] _, _ in
                Task { @MainActor in
                    self?.activeSession = nil
                    continuation.resume()
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                continuation.resume()
            }
        }
    }
}

@MainActor
private final class ConnectorOAuthWebViewController: UIViewController,
    WKNavigationDelegate,
    WKUIDelegate,
    UIAdaptivePresentationControllerDelegate
{
    private let initialURL: URL
    private let titleText: String
    private let onRequestSafariHandoff: (URL) -> Void
    private let onDismissed: () -> Void

    private var webView: WKWebView!
    private let progressBar = UIProgressView(progressViewStyle: .bar)
    private let ssoHintBanner = UIView()
    private let completingOverlay = UIView()
    private var progressObservation: NSKeyValueObservation?
    private var isCompletingCallback = false
    private var hasNotifiedDismiss = false

    init(
        initialURL: URL,
        titleText: String,
        onRequestSafariHandoff: @escaping (URL) -> Void,
        onDismissed: @escaping () -> Void
    ) {
        self.initialURL = initialURL
        self.titleText = titleText
        self.onRequestSafariHandoff = onRequestSafariHandoff
        self.onDismissed = onDismissed
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = DesignTokens.UI.pageBackground
        navigationItem.title = titleText
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: L10n.string("关闭"), style: .plain, target: self, action: #selector(handleClose)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Safari", style: .plain, target: self, action: #selector(handleSwitchToSafari)
        )

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.translatesAutoresizingMaskIntoConstraints = false
        self.webView = wv

        view.addSubview(wv)
        setupProgressBar()
        setupSSOHintBanner()
        setupCompletingOverlay()

        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            wv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            wv.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        progressObservation = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let p = Float(view.estimatedProgress)
                self.progressBar.setProgress(p, animated: true)
                self.progressBar.isHidden = p >= 1.0
            }
        }

        wv.load(URLRequest(url: initialURL))
    }

    private func setupProgressBar() {
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.trackTintColor = .clear
        view.addSubview(progressBar)
        NSLayoutConstraint.activate([
            progressBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            progressBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),
        ])
    }

    private func setupSSOHintBanner() {
        ssoHintBanner.translatesAutoresizingMaskIntoConstraints = false
        ssoHintBanner.backgroundColor = .secondarySystemBackground
        ssoHintBanner.isHidden = true
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = L10n.string("如遇 Google / Apple 登录受限，请点右上角「Safari」继续")
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 2
        ssoHintBanner.addSubview(label)
        view.addSubview(ssoHintBanner)
        NSLayoutConstraint.activate([
            ssoHintBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            ssoHintBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            ssoHintBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            label.topAnchor.constraint(equalTo: ssoHintBanner.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: ssoHintBanner.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: ssoHintBanner.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: ssoHintBanner.trailingAnchor, constant: -16),
        ])
    }

    private func setupCompletingOverlay() {
        completingOverlay.translatesAutoresizingMaskIntoConstraints = false
        completingOverlay.backgroundColor = DesignTokens.UI.pageBackground
        completingOverlay.isHidden = true

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12

        let spinner = UIActivityIndicatorView(style: .large)
        spinner.startAnimating()
        let label = UILabel()
        label.text = L10n.string("授权已收到，正在返回应用…")
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .secondaryLabel

        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(label)
        completingOverlay.addSubview(stack)
        view.addSubview(completingOverlay)

        NSLayoutConstraint.activate([
            completingOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            completingOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            completingOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            completingOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: completingOverlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: completingOverlay.centerYAnchor),
        ])
    }

    private static func isOAuthCallbackURL(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        if path.contains("/api/mcp/oauth/callback/") {
            return true
        }
        let host = (url.host ?? "").lowercased()
        if (host == "127.0.0.1" || host == "localhost") && path.hasSuffix("/callback") {
            return true
        }
        return false
    }

    private static func isRestrictedSSOHost(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        return host == "accounts.google.com" || host.hasSuffix(".accounts.google.com")
            || host == "appleid.apple.com"
    }

    private func beginCompletingCallback() {
        guard !isCompletingCallback else { return }
        isCompletingCallback = true
        completingOverlay.isHidden = false
        // 兜底：即使回调页未触发 didFinish，也在 2.5s 内自动返回 App
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.dismissAndNotify()
        }
    }

    private func dismissAndNotify() {
        guard !hasNotifiedDismiss else { return }
        hasNotifiedDismiss = true
        let callback = onDismissed
        dismiss(animated: true) {
            callback()
        }
    }

    @objc private func handleClose() {
        dismissAndNotify()
    }

    @objc private func handleSwitchToSafari() {
        let target = webView.url ?? initialURL
        onRequestSafariHandoff(target)
        dismissAndNotify()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard !hasNotifiedDismiss else { return }
        hasNotifiedDismiss = true
        onDismissed()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url {
            if Self.isOAuthCallbackURL(url) {
                // 在 Hermes 回调 HTML 渲染之前立刻盖上原生过渡层，
                // 放行请求确保 Hermes 收到 code + state，随后自动关页。
                beginCompletingCallback()
            } else if Self.isRestrictedSSOHost(url) {
                ssoHintBanner.isHidden = false
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if isCompletingCallback || (webView.url.map(Self.isOAuthCallbackURL) ?? false) {
            beginCompletingCallback()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.dismissAndNotify()
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }
}

// MARK: - 分类「查看全部」独立子页面（搜索栏 + 精选大卡 + 完整列表，像素对齐大厂二层页）

private struct ConnectorCategoryDetailView: View {
    @Environment(AppState.self) private var appState
    let title: String
    let entries: [MCPCatalogEntry]
    let facade: ConnectorsFacade

    @State private var query = ""
    @State private var detailTarget: Target?

    private enum Target: Identifiable {
        case mcpServer(String)
        case catalogEntry(MCPCatalogEntry)
        var id: String {
            switch self {
            case .mcpServer(let name): return "mcp-\(name)"
            case .catalogEntry(let entry): return "catalog-\(entry.name)"
            }
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredEntries: [MCPCatalogEntry] {
        guard !trimmedQuery.isEmpty else { return entries }
        let needle = trimmedQuery.lowercased()
        return entries.filter { entry in
            entry.name.lowercased().contains(needle)
                || ConnectorBrandStyle.displayName(for: entry.name).lowercased().contains(needle)
                || entry.description.lowercased().contains(needle)
        }
    }

    private var featured: [MCPCatalogEntry] {
        Array(entries.prefix(3))
    }

    private func connectedServer(for rawName: String) -> MCPServerItem? {
        let lower = rawName.lowercased()
        return facade.servers.first { $0.name.lowercased() == lower && facade.isTrulyConnected($0) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                // 顶部白色胶囊搜索栏
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(DesignTokens.calloutText)
                        .foregroundStyle(DesignTokens.tertiaryText)
                    TextField("搜索连接器", text: $query)
                        .font(.body)
                        .foregroundStyle(DesignTokens.primaryText)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !query.isEmpty {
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

                // 分类精选大卡
                if trimmedQuery.isEmpty && !featured.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("精选")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(featured.enumerated()), id: \.element.id) { index, entry in
                                let connected = connectedServer(for: entry.name)
                                Button {
                                    Haptics.impact(.soft)
                                    detailTarget = connected.map { .mcpServer($0.name) } ?? .catalogEntry(entry)
                                } label: {
                                    HStack(alignment: .center, spacing: 14) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(ConnectorBrandStyle.displayName(for: entry.name))
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(DesignTokens.primaryText)
                                            let desc = entry.description.isEmpty
                                                ? ConnectorBrandStyle.defaultDescription(for: entry.name)
                                                : entry.description
                                            Text(desc)
                                                .font(.subheadline)
                                                .foregroundStyle(DesignTokens.secondaryText)
                                                .lineLimit(2)
                                                .multilineTextAlignment(.leading)
                                        }
                                        Spacer(minLength: 8)
                                        ConnectorBrandBadge(name: entry.name, size: 52)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 16)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if index < featured.count - 1 {
                                    Divider().padding(.leading, 16)
                                }
                            }
                        }
                        .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                }

                // 该分类全部列表
                VStack(spacing: 0) {
                    ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { index, entry in
                        let connected = connectedServer(for: entry.name)
                        let isBusy = facade.installingCatalog.contains(entry.name) || facade.startingOAuth.contains(entry.name)
                        Button {
                            Haptics.impact(.soft)
                            detailTarget = connected.map { .mcpServer($0.name) } ?? .catalogEntry(entry)
                        } label: {
                            HStack(spacing: 12) {
                                ConnectorBrandBadge(name: entry.name, size: 32)
                                Text(ConnectorBrandStyle.displayName(for: entry.name))
                                    .font(.body)
                                    .foregroundStyle(DesignTokens.primaryText)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                if isBusy {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(connected != nil ? "查看" : "连接")
                                        .font(.body)
                                        .foregroundStyle(DesignTokens.accent)
                                }
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 54)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusy)

                        if index < filteredEntries.count - 1 {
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
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $detailTarget) { target in
            switch target {
            case .mcpServer(let name):
                if let server = facade.servers.first(where: { $0.name == name }) {
                    MCPServerDetailView(server: server, facade: facade, appState: appState)
                }
            case .catalogEntry(let entry):
                MCPCatalogInstallSheet(entry: entry, facade: facade, appState: appState)
            }
        }
    }
}
