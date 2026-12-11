import OneDayDesign
import OneDayCore
import OSLog
import SwiftUI

/// 设置 sheet 使用原生导航栈和分组列表。首页按智能体、应用偏好、连接与扩展、
/// 服务与安全、支持划分；搜索与深链共享 SettingsRoute。
struct SettingsView: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    /// 0.20.0：呈现形态改根级 sheet（ContentView 呈现）
    /// ——关闭走本回调（页内大标题＋右上圆 X 头照 Muse
    /// 设置页图：navigationTitle 大标题＋toolbar 圆形
    /// 关闭钮，全系统件）；0.6.0 的应用格返回钮随应用
    /// 格退役
    var onClose: (() -> Void)? = nil
    /// 「去聊天」类动作（总览 sheet 内快捷动作）：关
    /// 设置并切聊天格（ContentView 注入）
    var onRequestChat: (() -> Void)? = nil
    // （工作区 sheet 呈现已于 §493 退役：电脑并入中
    // 枢电脑格、服务器文件正口归资源库，本页不再有
    // sheet 呈现的工作区面，ManageSheet 枚举一并删）
    // §164 合裁：§159 的身份卡 Menu 形态与呈现旗退役
    // ——身份卡改导航进 IdentityDetailView，编辑面本
    // 体在详情页内复用（AgentAvatarEditorView／
    // AgentNameEditorView 全仓一份不变）

    // （ManageSheet 枚举已于 §305 随 A-03/A-28 上移
    // AppRouter.swift 公共层——呈现槽枚举归呈现协调
    // 方，不再有枢纽页反向借用本页内部类型）

    @Environment(AppState.self) private var appState
    @State private var path: [SettingsRoute] = []

    /// 入栈守门 Binding（320）：重复值根本进不了 path。
    /// NavigationLink(value:) 不走 pushSettingsRoute，0.35s
    /// 过渡期内二次命中会把同一路由连塞两次，boundPathChange
    /// 直接陷阱；事后 onChange 清理来不及（陷阱在同一更新
    /// 周期内、onChange 跑之前先触发）。本处在值进入 state
    /// 之前就拦住，14 处 Link＋Button＋深链全走同一口。
    /// 只拦连续重复（末两项相等），合法往返（回退后再进
    /// 同一页）与整段替换不受影响。
    private var guardedSettingsPath: Binding<[SettingsRoute]> {
        Binding(
            get: { path },
            set: { newValue in
                if newValue.count >= 2,
                   newValue[newValue.count - 1] == newValue[newValue.count - 2] {
                    return
                }
                path = newValue
            }
        )
    }
    /// 顶部搜索词（§164）：非空即搜索态——列表只剩
    /// 搜索结果一节，过滤走 Core SettingsCatalog.search
    @AppStorage(Haptics.enabledStorageKey) private var hapticsEnabled = true
    @AppStorage(LanguageStorageKeys.appLanguage) private var appLanguageRaw = AppLanguagePreference.system.rawValue
    @State private var searchText = ""
    @State private var showAllConversations = false
    /// OneDay 插件代装（落点②④）：store 归共享 session，
    /// 关 sheet 不中断；本页只持呈现旗与观察
    @StateObject private var pluginSetup = OneDayPluginSetupSession.shared
    @State private var showPluginSetup = false
    /// 服务器状态：消费者——连接状态卡、网关状态副
    /// 行、身份详情与关于页的注入值（0.22.0 值位撤除
    /// 后，各行摘要状态与其加载一并退役，见 loadSummaries）
    @State private var status: ServerStatus?
    @State private var showDisconnectConfirm = false
    /// 根页 notice 行（§493，D8）：伴生异常才显——
    /// 值＝伴生探测 footerNote（未检测到/需升级 App
    /// 时才有值、其余恒 nil 不占行）。旧 @State 自
    /// §164 续存起从未被赋值、该行实际恒不渲染，本
    /// 轮接真源

    /// 设置注册表（§437）：能力位亮且拉到才有值；nil
    /// ＝回落内置目录（与注册表上线前逐字一致）——注
    /// 册表是增益不是依赖，失败对用户零感知
    @State private var settingsRegistry: SettingsRegistryResponse?
    @AppStorage(AppearanceStorageKeys.appearanceMode)
    private var appearanceModeRaw = AppearanceMode.system.rawValue

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack(path: guardedSettingsPath) {
            List {
                if isSearching {
                    searchSection
                } else {
                    // 插件未装/待更新/未启用时顶部安静一行
                    // （首连提示即此行，不强弹）；就绪即消失
                    if appState.config != nil, pluginSetup.needsAttention {
                        Section {
                            OneDayPluginSetupEntryRow {
                                showPluginSetup = true
                            }
                        }
                        .listRowBackground(DesignTokens.rowBackground)
                        .listRowInsets(OneDayMetrics.settingsRowInsets)
                    }
                    overviewSection
                    connectionsSection
                    agentCapabilitiesSection
                    preferencesSection
                    advancedAndSupportSection
                    versionFooter
                }
            }
            // 搜索入口（2026-12-04）：由工具栏放大镜＋
            // 点开输入框改系统 searchable——搜索字段常驻
            // 标题下方，进页即见，不再藏在角钮里
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("搜索设置")
            )
            .listStyle(.insetGrouped)
            .listSectionSpacing(OneDayMetrics.settingsSectionSpacing)
            .contentMargins(.horizontal, OneDayMetrics.settingsPageHorizontalMargin, for: .scrollContent)
            .contentMargins(.top, OneDayMetrics.settingsPageTopMargin, for: .scrollContent)
            .environment(\.defaultMinListRowHeight, OneDayMetrics.settingsNavigationRowHeight)
            .scrollContentBackground(.hidden)
            .background { ThemedPageBackground() }
            // 0.24.0（用户真机图：身份卡上沿被导航栏区
            // 横切成半截）：顶边改系统 soft 滚动边效——
            // 内容滑入栏下时渐隐而非被硬边切断（iOS 26
            // 官方解，沿本仓 chrome 定案的 scrollEdge-
            // Effect(.soft) 口径）；静止态无可见变化
            .scrollEdgeEffectStyle(.soft, for: .top)
            // 0.4.0（§3.2）：tabBarZone 手算底部留白删除——
            // 原生底栏回来后 List 底部避让由系统安全区自理
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                if let onClose {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: onClose) {
                            Image(systemName: "xmark").foregroundStyle(DesignTokens.primaryText)
                        }
                        // A6 根因修：关闭钮是结构钩子（冒烟门／回归
                        // 测试按「关闭设置」寻址），无障碍名必须逐字
                        // 稳定——字面量会走 LocalizedStringKey 查目录，
                        // 英文档下译成 "Close Settings"，钩子随之漂移、
                        // 测试找不到钮（sheet 本已呈现）。改 Text(verbatim:)
                        // 钉死逐字，与齿轮「设置」／底栏「聊天」等结构
                        // 名的既有口径一致；可见文案仍走目录本地化，不动。
                        .accessibilityLabel(Text(L10n.string("关闭设置")))
                    }
                }
            }
            .task {
                // 状态与注册表互不依赖：并发拉取，设置页
                // 首屏少等一个往返
                async let summaries: Void = loadSummaries()
                async let registry: Void = loadSettingsRegistry()
                _ = await (summaries, registry)
            }
            .task {
                // 进设置页触发插件探测（落点②首连提示）
                await pluginSetup.probeIfNeeded(config: appState.config)
            }
            .sheet(isPresented: $showPluginSetup) {
                OneDayPluginSetupView(config: appState.config)
            }
            .onAppear {
                consumePendingRoutes()
            }
            .onChange(of: appState.router.pendingSettingsRoute) { _, _ in
                consumePendingRoutes()
            }
            .onChange(of: appState.router.pendingAgentRoute) { _, _ in
                consumePendingRoutes()
            }
            .navigationDestination(for: SettingsRoute.self) { route in
                settingsDestination(route)
                    .environment(\.settingsDetailLayout, route.usesSettingsDetailLayout)
            }
            // 320：栈级防重第二道。第一道是入栈守门 Binding
            // guardedSettingsPath——重复值根本进不了 path；
            // NavigationLink 双击的重复若从别处漏网，本处再清
            // 一次。注意：事后清理不保证拦住陷阱（陷阱可能在
            // 同一更新周期内、onChange 跑之前先触发），所以
            // 本处只是兜底，不许当作唯一防线。合法往返不连续，
            // 不受影响。
            .onChange(of: path) { _, newPath in
                guard newPath.count >= 2,
                      newPath[newPath.count - 1] == newPath[newPath.count - 2] else { return }
                path.removeLast()
            }
            // §496：断开行已迁当前服务器页，本确认框
            // 只余搜索 activate(.disconnect) 路径在用
            .confirmAlert(
                isPresented: $showDisconnectConfirm,
                title: L10n.string("断开连接？"),
                message: L10n.string("将清除这台手机上保存的服务器凭据与登录会话。本地聊天记录保留。"),
                actionTitle: L10n.string("断开")
            ) {
                appState.disconnect()
            }
        }
        .fullscreenPopBridge()
        .fullScreenCover(isPresented: $showAllConversations) {
            AllConversationsView(
                onOpenSession: { id in
                    showAllConversations = false
                    onClose?()
                    appState.router.pendingChatSessionID = id
                },
                onOpenSearchHit: { hit in
                    showAllConversations = false
                    onClose?()
                    appState.router.pendingSearchFocusSnippet = hit.snippet
                    appState.router.pendingSearchFocusRole = hit.role
                    appState.router.pendingChatSessionID = hit.sessionID
                },
                onClose: { showAllConversations = false }
            )
        }
        .onChange(of: appearanceModeRaw, initial: true) { _, raw in
            AppearanceWindowStyle.apply(raw)
        }
    }

    @ViewBuilder
    private func settingsDestination(_ route: SettingsRoute) -> some View {
        switch route {
        case .serverDetail:
            ServerDetailView()
        case .profiles:
            ProfilesView()
        case .models:
            ModelSettingsView()
        case .envVars:
            EnvVarsView()
        case .usage:
            UsageDetailView()
        case .gateway:
            GatewayView()
        case .logs:
            LogsView()
        case .appearance:
            AppearanceView()
        case .language:
            LanguageSettingsView()
        case .interaction:
            ReactionSettingsView()
        case .identity:
            IdentityDetailView(
                serverStatusText: identityServerStatusText,
                onOpenChat: {
                    onClose?()
                    onRequestChat?()
                }
            )
        case .help:
            HelpView()
        case .about:
            AboutView()
        case .privacy:
            LegalDocumentView(kind: .privacy)
        case .terms:
            LegalDocumentView(kind: .terms)
        case .agent(let agentRoute):
            agentDestination(agentRoute)
        // （prototype-2 四个枢纽页已于结构归位
        // 2026-11-20 撤销：子项提回根组直达、
        // 路由退役，见 SettingsCatalog 迁移口径）
        case .mainSession:
            MainSessionView(
                onRequestChat: onRequestChat,
                onClose: onClose
            )
        case .advancedDiagnostics:
            advancedDiagnosticsView
        case .aiSettingsAudit:
            AISettingsAuditView()
        case .appLock:
            AppLockSettingsView()
        case .securityGuardrails:
            SecurityGuardrailsView()
        case .acpEditorBridge:
            ACPEditorApprovalView()
        case .externalSessionImport:
            ExternalSessionImportView()
        case .healthCheck:
            HealthCheckView()
        case .connectionSelfCheck:
            ConnectionSelfCheckView()
        case .voice:
            VoiceSettingsView()
        case .notifications:
            NotificationSettingsView()
        case .addDevice:
            AddDeviceView()
        case .authSessions:
            AuthSessionsView()
        case .pairingManagement:
            PairingManagementView()
        case .chatDiagnostics:
            ChatDiagnosticsView()
        case .crashReports:
            CrashReportsView()
        case .vault:
            EnvVarsView()
        case .cloudComputers:
            // 名单真源＝ConnectionsStore（托管 Box / VPS /
            // 穿透）；中枢「电脑」段跟当前选中台，不写死。
            // 终端后端（Daytona/Modal…）归「工具」页，不混进本页。
            CloudComputerListView()
        case .developerGroup(let group):
            developerGroupPage(group)
        case .agentWorkspace:
            agentWorkspaceView
        case .messagingChannels:
            MessagingChannelsSettingsView()
        case .quickDeploy:
            QuickDeployView()
        case .feedback(let initialCategory):
            FeedbackView(initialCategory: initialCategory)
        }
    }

    @ViewBuilder
    private func agentDestination(_ route: AgentRoute) -> some View {
        switch route {
        case .memory:
            MemoryView()
        case .skills:
            SkillsView()
        case .toolsets:
            ToolsetsSettingsView()
        case .delegation:
            DelegationRoutingView()
        case .cron:
            CronJobsView()
        case .serverSessionDetail(let id):
            ServerSessionDetailView(sessionID: id)
        case .mcp:
            // 本机服务详情原有的「总览」入口已随结构
            // 归位包撤除（纲要 D5-1 总览撤页）
            ConnectorsView()
        case .devicePermissions:
            DevicePermissionsView()
        case .plugins:
            AgentPluginsView()
        case .hostPTY:
            HostPTYTerminalView()
        case .customEndpoints:
            ModelSettingsView()
        case .botMode:
            BotModeCollaborationView()
        case .gitWorkbench:
            GitWorktreeWorkbenchView()
        case .localModels:
            LocalModelsManagerView()
        case .botRoster:
            BotRosterView()
        case .providerOAuthPortal:
            ModelSettingsView()
        case .messagingOnboardingRelay:
            MessagingOnboardingRelayView()
        case .workspaceFiles:
            WorkspaceFilesBrowserView()
        case .nativeDisplayEvents:
            NativeDisplayAndEventsView()
        }
    }

    // （自绘页标题行 pageTitleSection 已于 0.4.0 删除，
    // 审计 §3.1：标题回系统 navigationTitle；TypeScale
    // .settingsTitle 随之退役）

    // MARK: - 用量与预算

    private var overviewSection: some View {
        MonthlyTokenBudgetSection(server: appState.config?.baseString, scope: TokenBudgetPolicy.scope(appState), opensUsageDetail: true, onOpenUsage: { pushSettingsRoute(.usage) })
    }

    /// 风格胶囊文案：当前默认模型短名；未配置时回落
    private var identityStyleLabel: String {
        guard let model = appState.defaultModel, !model.isEmpty
        else { return L10n.string("未选模型") }
        return ModelDisplayNames.triggerLabel(for: model)
    }

    /// 身份详情页「服务器状态」值位：未配置显未连接、
    /// 状态未读到显 —、网关异常如实显异常、其余已连接
    private var identityServerStatusText: String {
        if appState.config == nil { return L10n.string("未连接") }
        guard status != nil else { return "—" }
        return gatewayStateWord == L10n.string("异常")
            ? L10n.string("异常")
            : L10n.string("已连接")
    }

    /// 网关状态词：委托 Core ServerLabels 单源派生
    private var gatewayStateWord: String {
        ServerLabels.gatewayStateWord(for: status)
    }

    // MARK: - 智能体

    private var agentCapabilitiesSection: some View {
        Section {
            navRow(icon: "brain.head.profile", title: L10n.string("记忆"), route: .agent(.memory))
            navRow(icon: "person.crop.circle", title: L10n.string("档案"), route: .profiles)
            valueNavRow(icon: "cpu", title: L10n.string("模型与服务商"), value: identityStyleLabel, route: .models)
                .accessibilityIdentifier("settings.models")
        } header: {
            sectionHeader(L10n.string("智能体"))
        }
        .settingsSectionRows(settingsRowSurface)
    }

    // MARK: - 连接与扩展

    private var connectionsSection: some View {
        Section {
            navRow(icon: "cable.connector", title: L10n.string("连接器"), route: .agent(.mcp))
            navRow(icon: "desktopcomputer", title: L10n.string("云电脑"), route: .cloudComputers)
            navRow(icon: "key", title: L10n.string("凭证库"), route: .vault)
            navRow(icon: "hand.raised", title: L10n.string("设备权限"), route: .agent(.devicePermissions))
            navRow(icon: "bubble.left.and.bubble.right", title: L10n.string("消息渠道"), route: .messagingChannels)
            navRow(icon: "qrcode.viewfinder", title: L10n.string("频道配对"), route: .agent(.messagingOnboardingRelay))
            navRow(icon: "puzzlepiece.extension", title: L10n.string("技能"), route: .agent(.skills))
        } header: {
            sectionHeader("连接与扩展")
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    // MARK: - 应用偏好

    private var preferencesSection: some View {
        Section {
            navRow(icon: "sun.max", title: L10n.string("外观"), route: .appearance)
            valueNavRow(icon: "globe", title: L10n.string("语言"), value: L10n.string((AppLanguagePreference(rawValue: appLanguageRaw) ?? .system).displayKey), route: .language)
            navRow(icon: "bell.badge", title: L10n.string("通知"), route: .notifications)
            navRow(icon: "face.smiling", title: L10n.string("互动"), route: .interaction)
            Toggle(isOn: $hapticsEnabled) {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "iphone.radiowaves.left.and.right")
                    VStack(alignment: .leading, spacing: 2) {
                        Text("触感反馈")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        // 副行说明影响面：开关语义不再只靠
                        // 标题猜
                        Text("操作确认和重要状态变化时轻震")
                            .font(.rowSubtitle)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
            }
            .tint(DesignTokens.accent)
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
            .settingsSeparatorToIconEdge()
        } header: {
            sectionHeader(L10n.string("应用偏好"))
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    // MARK: - 4. 服务 + 更多

    private var advancedAndSupportSection: some View {
        Group {
            Section {
                valueNavRow(
                    icon: "lock.shield",
                    title: L10n.string("应用锁"),
                    value: L10n.string(AppLockStore.shared.isEnabled ? "已开启" : "未开启"),
                    route: .appLock
                )
                navRow(icon: "server.rack", title: L10n.string("服务器"), route: .serverDetail)
                navRow(icon: "chevron.left.forwardslash.chevron.right", title: L10n.string("开发者"), route: .agentWorkspace)
            } header: {
                sectionHeader(L10n.string("服务与安全"))
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            Section {
                navRow(icon: "questionmark.circle", title: L10n.string("支持"), route: .help)
                navRow(icon: "info.circle", title: L10n.string("关于"), route: .about)
            } header: {
                sectionHeader(L10n.string("支持"))
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
    }

    @State private var developerQuery = ""

    private struct DeveloperTool: Identifiable {
        let title: String
        let symbol: String
        let route: SettingsRoute
        var value: String? = nil
        var id: SettingsRoute { route }
    }

    private func tools(in group: DeveloperSettingsGroup) -> [DeveloperTool] {
        switch group {
        case .diagnostics:
            [
                .init(title: L10n.string("连接"), symbol: "antenna.radiowaves.left.and.right", route: .connectionSelfCheck, value: lastSelfCheckWord ?? L10n.string("未检")),
                .init(title: L10n.string("体检"), symbol: "stethoscope", route: .healthCheck, value: lastHealthWord ?? L10n.string("未检")),
                .init(title: L10n.string("日志"), symbol: "doc.text", route: .logs),
                .init(title: L10n.string("诊断"), symbol: "doc.text.magnifyingglass", route: .chatDiagnostics)
            ]
        case .runtime:
            [
                .init(title: L10n.string("部署包"), symbol: "shippingbox", route: .quickDeploy),
                .init(title: L10n.string("工具集"), symbol: "wrench.and.screwdriver", route: .agent(.toolsets)),
                .init(title: L10n.string("定时任务"), symbol: "clock.arrow.2.circlepath", route: .agent(.cron)),
                .init(title: L10n.string("主会话"), symbol: "link", route: .mainSession),
                .init(title: L10n.string("插件"), symbol: "shippingbox", route: .agent(.plugins)),
                .init(title: L10n.string("导入"), symbol: "square.and.arrow.down.on.square", route: .externalSessionImport)
            ]
        case .security:
            [
                .init(title: L10n.string("护栏"), symbol: "shield.lefthalf.filled", route: .securityGuardrails),
                .init(title: L10n.string("审计"), symbol: "checklist.checked", route: .aiSettingsAudit),
                .init(title: L10n.string("配对"), symbol: "person.badge.key", route: .pairingManagement),
                .init(title: L10n.string("编辑器"), symbol: "macwindow.badge.plus", route: .acpEditorBridge)
            ]
        case .workbench:
            [
                .init(title: L10n.string("终端"), symbol: "terminal", route: .agent(.hostPTY)),
                .init(title: L10n.string("多智能体"), symbol: "person.3.sequence", route: .agent(.botRoster)),
                .init(title: L10n.string("委派"), symbol: "arrow.triangle.branch", route: .agent(.delegation)),
                .init(title: L10n.string("本地模型"), symbol: "cpu", route: .agent(.localModels)),
                .init(title: "Git", symbol: "arrow.triangle.pull", route: .agent(.gitWorkbench)),
                .init(title: L10n.string("工作区"), symbol: "folder", route: .agent(.workspaceFiles)),
                .init(title: L10n.string("实时桌面"), symbol: "display", route: .agent(.nativeDisplayEvents))
            ]
        }
    }

    private var agentWorkspaceView: some View {
        let groups = DeveloperSettingsGroup.allCases.compactMap { group -> (DeveloperSettingsGroup, [DeveloperTool])? in
            let items = tools(in: group).filter {
                developerQuery.isEmpty || L10n.string(group.rawValue).localizedCaseInsensitiveContains(developerQuery)
                    || L10n.string($0.title).localizedCaseInsensitiveContains(developerQuery)
            }
            return items.isEmpty ? nil : (group, items)
        }
        return List {
            ForEach(groups, id: \.0) { group, items in
                // 2026-12-04：撤 DisclosureGroup 折叠——分组
                // 即 Section、默认全展开，行走设置页唯一行
                // 组件；此前折叠组＋22pt 图标槽＋44 行高是
                // 另一套视觉语言，与主列表割裂
                Section {
                    ForEach(items) { item in
                        settingsNavRow(
                            icon: item.symbol,
                            title: L10n.string(item.title),
                            value: item.value,
                            route: item.route
                        )
                    }
                } header: {
                    sectionHeader(group.rawValue)
                }
                .listRowBackground(settingsRowSurface)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }
        .overlay { if groups.isEmpty { ContentUnavailableView.search(text: developerQuery) } }
        .searchable(
            text: $developerQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("搜索开发者工具")
        )
        .settingsListLayout()
        .navigationTitle("开发者")
    }

    private func developerGroupPage(_ group: DeveloperSettingsGroup) -> some View {
        List {
            Section {
                ForEach(tools(in: group)) { item in
                    settingsNavRow(
                        icon: item.symbol,
                        title: L10n.string(item.title),
                        value: item.value,
                        route: item.route
                    )
                }
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
        .settingsListLayout()
        .navigationTitle(L10n.string(group.rawValue))
    }

    /// 兼容路由：运维与诊断（由搜索或旧深链进入时与开发者选项保持一致）
    private var advancedDiagnosticsView: some View {
        agentWorkspaceView
    }

    @State private var healthSummaryStore = HealthSummaryStore.shared
    @State private var pairingSummaryStore = PairingSummaryStore.shared
    @State private var selfCheckSummaryStore = SelfCheckSummaryStore.shared

    private var pendingPairingCount: Int {
        pairingSummaryStore.pendingCount(
            for: appState.config?.baseString
        ) ?? 0
    }

    private var lastHealthWord: String? {
        healthSummaryStore
            .summary(for: appState.config?.baseString)?
            .overall.word
    }

    private var lastSelfCheckWord: String? {
        selfCheckSummaryStore
            .summary(for: appState.config?.baseString)?
            .word
    }

    private var voiceAvailabilityWord: String? {
        let availability = SpeechPlayer.shared.availability
        return availability == .unknown ? nil : availability.word
    }

    // MARK: - 搜索（§164）

    /// 搜索结果节：命中行＝题＋搜索副行＋chevron，点
    /// 按经 activate 点达（路由页压栈、管理三件开
    /// sheet、身份进详情页）；无命中给空态与清搜索
    /// 动作（原型同款）。搜索索引与浏览清单同源
    /// （SettingsCatalog），不另维护第二份
    private var searchSection: some View {
        let hits = SettingsCatalog.effectiveSearch(
            searchText, registry: settingsRegistry
        )
        return Section {
            if hits.isEmpty {
                VStack(spacing: OneDayMetrics.spacingS) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: FrameworkIcon.tabGlyphSize))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .accessibilityHidden(true)
                    Text("没有找到「\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))」")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                        .multilineTextAlignment(.center)
                    Text("试试「服务器」「记忆」或「外观」。")
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .multilineTextAlignment(.center)
                    Button("清除搜索") { searchText = "" }
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.accent)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, OneDayMetrics.spacingM)
            } else {
                ForEach(hits) { row in
                    switch row {
                    case .destination(let entry):
                        searchRow(entry)
                    case .value(let record):
                        SettingsRegistryRowView(record: record)
                    }
                }
            }
        } header: {
            sectionHeader(L10n.string("搜索结果"))
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func searchRow(_ entry: SettingsCatalogEntry) -> some View {
        Button {
            Haptics.impact(.soft)
            activate(entry)
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                rowIcon(iconName(for: entry))
                VStack(alignment: .leading, spacing: 2) {
                    Text(highlightedTitle(entry))
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(1)
                    // 所属分组面包屑：结果不再是一串无上
                    // 下文的孤行，用户先知道它藏在哪组
                    Text(groupBreadcrumb(entry.group))
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: OneDayMetrics.spacingS)
                DisclosureChevron(font: .system(size: FrameworkIcon.composerGlyphSize))
            }
            .frame(minHeight: OneDayMetrics.settingsNavigationRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.settingsRow)
        .settingsSeparatorToIconEdge()
    }

    /// 命中词高亮（2026-12-04）：题内命中段走主题色
    /// semibold，扫读时不必再逐字比对；未命中原样返回。
    /// 只着色、不改文案（仍走 L10n 目录）
    private func highlightedTitle(
        _ entry: SettingsCatalogEntry
    ) -> AttributedString {
        var text = AttributedString(L10n.string(entry.title))
        let query = searchText.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !query.isEmpty,
              let range = text.range(
                  of: query, options: .caseInsensitive
              ) else { return text }
        text[range].foregroundColor = DesignTokens.accent
        text[range].font = .rowTitleL.weight(.semibold)
        return text
    }

    /// 条目所属分组的面包屑名（与根页组头同词）
    private func groupBreadcrumb(_ group: SettingsGroupID) -> String {
        switch group {
        case .top: return L10n.string("身份")
        case .agent: return L10n.string("智能体")
        case .serverAndWorkspace: return L10n.string("服务与安全")
        case .preferences: return L10n.string("应用偏好")
        case .support: return L10n.string("支持")
        }
    }

    /// 搜索点达分发：断开连接起确认框、余者压设置
    /// 栈（与深链消费同一落点口径）
    private func activate(_ entry: SettingsCatalogEntry) {
        switch entry.destination {
        case .disconnect: showDisconnectConfirm = true
        case .serverSessions:
            showAllConversations = true
        default:
            if let route = route(for: entry.destination) {
                path = [route]
            }
        }
    }

    /// 目的地 → 设置路由（映射本体已收口 AppRouter
    /// 侧 SettingsRoute.from(destination:)，设置页与
    /// 全局搜索共用一份，DESIGN §391）
    private func route(
        for destination: SettingsDestination
    ) -> SettingsRoute? {
        SettingsRoute.from(destination: destination)
    }

    /// 条目行图标（SF 符号留 App 层；既有行图标沿旧
    /// 值不漂移，新行取同语义线性符号）
    private func iconName(for entry: SettingsCatalogEntry) -> String {
        switch entry.id {
        case "identity": return "person.crop.circle"
        case "profiles": return "archivebox"
        case "memory": return "memorychip"
        case "skills": return "puzzlepiece.extension"
        case "toolsets": return "wrench.and.screwdriver"
        case "delegation": return "arrow.triangle.branch"
        case "models": return "text.bubble"
        case "cron": return "clock.arrow.2.circlepath"
        case "serverSessions": return "bubble.left"
        case "server": return "server.rack"
        case "connectors": return "cable.connector"
        case "messagingChannels": return "bubble.left.and.bubble.right"
        case "devicePermissions": return "iphone"
        case "gateway": return "network"
        case "logs": return "doc.text"
        case "envVars": return "key"
        case "usage": return "chart.bar"
        case "appearance": return "sun.max"
        case "language": return "globe"
        case "interaction": return "face.smiling"
        case "help": return "questionmark.circle"
        case "about": return "info.circle"
        // 台账 198 收敛 S11：与体检行同为 stethoscope
        // 是根行图标唯一重名（搜索结果里两行同图易
        // 混）——诊断行换放大镜文档符号，体检保留听诊器
        case "chatDiagnostics": return "doc.text.magnifyingglass"
        case "crashReports": return "exclamationmark.triangle"
        case "privacy": return "lock.shield"
        case "terms": return "doc.text"
        // prototype-2 叶子（枢纽页四行图标随页退役）
        case "mainSession": return "link"
        case "healthCheck": return "stethoscope"
        case "connectionSelfCheck": return "antenna.radiowaves.left.and.right"
        case "voice": return "speaker.wave.2"
        case "notifications": return "bell"
        case "addDevice": return "qrcode"
        case "pairing": return "person.badge.key"
        case "disconnect": return "rectangle.portrait.and.arrow.right"
        case "authSessions": return "iphone.badge.checkmark"
        case "appLock": return "lock.shield"
        case "securityGuardrails": return "shield.lefthalf.filled"
        case "aiSettingsAudit": return "checklist.checked"
        case "acpEditorBridge": return "macwindow.badge.plus"
        case "hostPTY": return "terminal"
        case "botRoster": return "person.3.sequence"
        case "quickDeploy": return "shippingbox"
        case "providerOAuthPortal": return "person.badge.key"
        case "messagingOnboardingRelay": return "qrcode.viewfinder"
        case "workspaceFiles": return "folder"
        case "nativeDisplayEvents": return "display"
        case "localModels": return "cpu"
        case "gitWorkbench": return "arrow.triangle.pull"
        case "customEndpoints": return "point.3.connected.trianglepath.dotted"
        case "plugins": return "shippingbox"
        default: return "gearshape"
        }
    }

    /// 目录驱动导航行：图标/题自条目、去向自 route
    /// 映射。有栈内路由的走 navRow；无路由的是动作行
    /// （全部对话＝根级全屏页、工作区三件＝sheet 呈
    /// 现，route 恒 nil）——渲动作 Button 行，点按走
    /// activate 与搜索点达同一分发。动作行行貌与
    /// navRow 同构（图标＋标题、行高与分隔口径同），
    /// chevron 显式补（普通 Button 在 List 里没有系
    /// 统自带的揭示箭头，与 searchRow 同式）
    @ViewBuilder
    private func catalogNavRow(_ entry: SettingsCatalogEntry) -> some View {
        if route(for: entry.destination) == nil {
            Button {
                Haptics.impact(.soft)
                activate(entry)
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    rowIcon(iconName(for: entry))
                    Text(L10n.string(entry.title))
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                    DisclosureChevron(font: .system(size: FrameworkIcon.composerGlyphSize))
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.settingsRow)
            .settingsSeparatorToIconEdge()
        } else if let route = route(for: entry.destination) {
            navRow(
                icon: iconName(for: entry), title: L10n.string(entry.title),
                route: route
            )
        }
    }

    /// 组头（§164 随 IA 回归：小字 sectionLabel＋次
    /// 级墨，与全 App 详情页 SectionLabel 同字阶；
    /// 台账 198 收敛 B7 起走设计层共用件
    /// SettingsSectionHeader，本页只供已本地化的题）
    private func sectionHeader(_ title: String) -> some View {
        SettingsSectionHeader(L10n.string(title))
    }

    /// 页脚签名行（§188 补回原型形态：App 图标小图
    /// 19pt/角 5＋「OneDay」＋版本小字，一行居中）：
    /// 无卡底；字面仍走 OneDayVersionLabel 单源——名
    /// 为字面、版本取 hero 面（full 整串保留为同文件
    /// 字面锚）；墨色沿 0.22.0 审计口径 inkSecondary
    @State private var footerVersionCopied = false

    /// 页脚签名行（大厂克制品牌收尾：19pt 微型图标＋版本号，点按可轻触复制完整版本）
    private var versionFooter: some View {
        Section {
            Button {
                UIPasteboard.general.string = OneDayVersionLabel.full
                Haptics.success()
                footerVersionCopied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    footerVersionCopied = false
                }
            } label: {
                HStack(spacing: OneDayMetrics.iconTextGap) {
                    if footerVersionCopied {
                        Label(L10n.string("已复制版本信息"), systemImage: "checkmark")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.successText)
                    } else {
                        (
                            Text("\(OneDayVersionLabel.productName) ")
                                .font(.meta)
                            + Text(OneDayVersionLabel.hero)
                                .font(.badgeOnly)
                        )
                        .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .center)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .animation(.snappy(duration: 0.2), value: footerVersionCopied)
            .listRowBackground(Color.clear)
        }
    }

    // MARK: - 行盒与辅助

    // （本页统一行盒已于台账 198 收敛 B7 上收设计层
    // OneDayMetrics.settingsRowInsets 单源——0.3.8 第
    // 5 条的口径不变：纵向 0、横向 20 与页 gutter 对齐）

    // MARK: - 共用行组件

    @ViewBuilder
    private func rowIcon(_ name: String, color: Color? = nil) -> some View {
        // 大厂顶端 UI 标准（X / ChatGPT / Claude 设置风格）：
        // 列表行统一无色线性符号，仅危险语义保留红，不做彩色方块堆砌。
        SettingsRowIcon(symbol: name, color: color == DesignTokens.danger ? DesignTokens.danger : nil)
    }

    /// 设置栈唯一安全入队口：防重——栈顶已是同一路由时不再入队。
    /// 服务器行双击即此病：path 里塞进 [.serverDetail, .serverDetail]，
    /// SwiftUI 导航列状态无法区分两个相同值，boundPathChange 抛错陷阱
    /// （2026-12-06 真机 .ips＋模拟器复现双实证）。
    /// 只拦栈顶重复（连续两次点同一行），不拦栈内已有的非栈顶值，
    /// 合法往返（回退后再进同一页）不受影响。
    private func pushSettingsRoute(_ route: SettingsRoute) {
        guard path.last != route else { return }
        path.append(route)
    }

    /// 导航行（唯一行组件，2026-12-04 收敛）：图标＋
    /// 题＋可选副行＋可选值位，披露箭头显式补。
    /// 此前 navRow／valueNavRow／statusNavRow 三件各写
    /// 一遍 HStack，行高与字阶分散；现全部走本口——
    /// 副行承载状态，值位承载当前设置，窄屏与大字号
    /// 下自动改上下两行（ViewThatFits），不挤不裁
    private func settingsNavRow(
        icon: String,
        color: Color? = nil,
        title: String,
        subtitle: String? = nil,
        value: String? = nil,
        route: SettingsRoute
    ) -> some View {
        Button {
            Haptics.impact(.soft)
            pushSettingsRoute(route)
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                rowIcon(icon, color: color)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        titleBlock(title, subtitle: subtitle)
                        Spacer(minLength: OneDayMetrics.spacingSM)
                        if let value {
                            Text(value)
                                .font(.rowSubtitle)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        titleBlock(title, subtitle: subtitle)
                        if let value {
                            Text(value)
                                .font(.rowSubtitle)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
                DisclosureChevron(font: .system(size: FrameworkIcon.composerGlyphSize))
            }
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.settingsRow)
        .settingsSeparatorToIconEdge()
        // 触感与导航同在 Button action 内（301 急修：点按手势
        // 挂 NavigationLink 本体曾吞掉导航——手势识别成功后
        // Link 在 List 内的点按被取消，只剩触感；Button 行是
        // 不抢手势的标准形态，与 searchRow 同式）
    }

    @ViewBuilder
    private func titleBlock(
        _ title: String, subtitle: String?
    ) -> some View {
        if let subtitle, !subtitle.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Text(subtitle)
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
        } else {
            Text(title)
                .font(.rowTitleL)
                .foregroundStyle(DesignTokens.primaryText)
                .lineLimit(1)
        }
    }

    private func navRow(
        icon: String,
        color: Color? = nil,
        title: String,
        route: SettingsRoute
    ) -> some View {
        settingsNavRow(
            icon: icon, color: color, title: title, route: route
        )
    }

    private func valueNavRow(
        icon: String,
        title: String,
        value: String,
        route: SettingsRoute
    ) -> some View {
        settingsNavRow(
            icon: icon, title: title, value: value, route: route
        )
    }

    // （infoRow 已于 0.4.0 删除，审计 §3.1：键值行统一 LabeledContent）

    // MARK: - 数据与动作

    /// 深链消费：设置内路由直接落位（会话详情旧垫层
    /// ——设置内名单页——已随台账 199 删除，详情路由
    /// 直达本体）
    private func consumePendingRoutes() {
        if let route = appState.router.pendingSettingsRoute {
            appState.router.pendingSettingsRoute = nil
            path = [route]
            return
        }
        guard let route = appState.router.pendingAgentRoute else { return }
        appState.router.pendingAgentRoute = nil
        path = [.agent(route)]
    }

    /// 0.22.0 瘦身：值位撤除后本页只剩 status 一个数
    /// 据依赖（身份卡状态点＋网关状态副行＋§164 身份
    /// 详情/关于页注入）；旧形态为各行摘要并行发 7 个
    /// 管理请求只为行尾小字——随值位一并退役，打开
    /// 设置页的请求面回到 1 个
    private func loadSummaries() async {
        guard appState.config != nil else { return }
        if let loaded = try? await appState.performAdmin({ client, config in
            try await client.status(config: config)
        }) {
            status = loaded
        }
    }

    private func loadSettingsRegistry() async {
        guard let sourceConfig = appState.config else {
            settingsRegistry = nil
            return
        }
        let registry = try? await appState.performAdmin { client, config in
            try await client.settingsRegistry(config: config)
        }
        guard appState.config == sourceConfig else { return }
        settingsRegistry = registry
    }

    // （根页重启执行副本 restartGateway() 已于台账
    // 198 收敛 S4 删除：重启只走网关状态页控制组一
    // 条执行路径——确认＋执行＋状态回读，版本口径
    // 见 GatewayView）
}

/// Budget limits use tokens as the stored unit. The exchange rate is a personal estimate.
enum TokenPeriod: String, CaseIterable, Identifiable {
    case day, week, month
    var id: Self { self }
    var title: String { switch self { case .day: L10n.string("今日"); case .week: L10n.string("本周"); case .month: L10n.string("本月") } }
    var label: String { switch self { case .day: L10n.string("日预算"); case .week: L10n.string("周预算"); case .month: L10n.string("月预算") } }
    func start(_ now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        let unit: Calendar.Component = self == .day ? .day : self == .week ? .weekOfYear : .month
        return calendar.dateInterval(of: unit, for: now)!.start
    }
    func key(_ scope: String) -> String {
        self == .month ? "usage.tokenBudget." + scope : "usage.tokenBudget." + rawValue + "." + scope
    }
    func usedKey(_ scope: String, _ now: Date) -> String {
        if self == .month {
            let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: now)
            return "usage.tokens.\(scope).\(parts.year!)-\(parts.month!)"
        }
        return "usage.tokens.\(scope).\(rawValue)." + UsageAnalytics.dayKey(start(now))
    }
}

enum TokenBudgetPolicy {
    @MainActor static func scope(_ appState: AppState) -> String {
        appState.isDemo ? "demo" : ServerStorageScope.shared.activeHash
    }

    static func enabled(scope: String) -> Bool {
        let defaults = UserDefaults.standard
        return defaults.bool(forKey: "usage.stop." + scope)
            && TokenPeriod.allCases.contains { defaults.integer(forKey: $0.key(scope)) > 0 }
    }

    static func record(_ usage: UsageAnalytics, scope: String, now: Date) -> [TokenPeriod: Double] {
        var result: [TokenPeriod: Double] = [:]
        for period in TokenPeriod.allCases {
            let range = UsageAnalytics.dayKey(period.start(now))...UsageAnalytics.dayKey(now)
            let totals = usage.restricted(to: range).totals
            let used: Double
            if period == .month, usage.monthlySummary != nil, let tokens = usage.monthToDate(now).tokens {
                used = tokens
            } else if let input = totals.totalInput, let output = totals.totalOutput {
                used = input + output
            } else {
                continue
            }
            result[period] = used
            let key = period.usedKey(scope, now)
            if period == .month {
                UserDefaults.standard.set(usage.monthIncludesEstimates(now), forKey: key + ".includesEstimates")
            }
            if UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.double(forKey: key) != used {
                UserDefaults.standard.set(used, forKey: key)
            }
        }
        return result
    }

    @MainActor static func check(_ appState: AppState) async -> String? {
        let scope = Self.scope(appState)
        guard enabled(scope: scope) else { return nil }
        let generation = appState.accountGeneration
        do {
            let usage = try await appState.performAdmin { client, config in
                try await client.usageAnalytics(config: config, days: 32)
            }
            guard generation == appState.accountGeneration, scope == Self.scope(appState),
                  !Task.isCancelled else { return L10n.string("连接已切换，请重新发送。") }
            guard enabled(scope: scope) else { return nil }
            let readings = record(usage, scope: scope, now: .now)
            return blockReason(readings, scope: scope)
        } catch { return L10n.string("暂时无法核对用量，消息未发送。请检查连接后重试，或调整预算保护。") }
    }

    static func blockReason(_ readings: [TokenPeriod: Double], scope: String,
                            defaults: UserDefaults = .standard) -> String? {
        for period in TokenPeriod.allCases {
            let limit = defaults.integer(forKey: period.key(scope))
            guard limit > 0 else { continue }
            guard let used = readings[period] else { return L10n.string("暂时无法核对用量，消息未发送。请稍后重试或调整预算保护。") }
            if used >= Double(limit) {
                return L10n.format("%@已使用 %@ Token，达到%@ %@。请调整预算或等待新周期。", period.title, AdminFormat.count(used), period.label, AdminFormat.count(limit))
            }
        }
        return nil
    }

}

struct MonthlyTokenBudgetSection: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(AppState.self) private var appState
    let server: String?
    /// 设置页顶卡整卡点按进用量详情（宿主以闭包注入
    /// path 程序化导航）；UsageDetailView
    /// 本体内嵌本节时关掉，防自跳自
    let opensUsageDetail: Bool
    /// 用量详情页栈形态（间距三修）：页面改纯栈后限额段由宿主出卡，
    /// 本组件只出卡内容；设置页顶卡与 List 形态段不变
    let rendersAsCard: Bool
    /// 顶卡导航动作（宿主 SettingsView 注入：append .usage
    /// 路由）；未注入时回落 NavigationLink（无手势版）
    let onOpenUsage: (() -> Void)?
    @AppStorage private var lastRead: Double
    @AppStorage private var monthly: Int
    @AppStorage private var daily: Int
    @AppStorage private var weekly: Int
    @State private var editBudget = false
    private let scope: String

    init(server: String?, scope: String, opensUsageDetail: Bool = false, onOpenUsage: (() -> Void)? = nil, rendersAsCard: Bool = false) {
        self.server = server
        self.scope = scope
        self.opensUsageDetail = opensUsageDetail
        self.onOpenUsage = onOpenUsage
        self.rendersAsCard = rendersAsCard
        _monthly = AppStorage(wrappedValue: 0, TokenPeriod.month.key(scope))
        _daily = AppStorage(wrappedValue: 0, TokenPeriod.day.key(scope))
        _weekly = AppStorage(wrappedValue: 0, TokenPeriod.week.key(scope))
        _lastRead = AppStorage(wrappedValue: 0, "usage.read." + scope)
    }

    var body: some View {
        Group {
            if opensUsageDetail {
            // 设置页顶栏：紧凑面板形态（另一处参照），整卡点按进用量详情
            Section {
                if let onOpenUsage {
                    Button {
                        Haptics.impact(.soft)
                        onOpenUsage()
                    } label: {
                        panelContent.foregroundStyle(DesignTokens.primaryText)
                    }
                    .buttonStyle(.settingsRow)
                } else {
                    NavigationLink(value: SettingsRoute.usage) {
                        panelContent.foregroundStyle(DesignTokens.primaryText)
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
            .listRowBackground(settingsRowSurface)
            } else if rendersAsCard {
            // 用量详情页栈形态：卡由宿主 usageSection 出，本组件只出
            // 卡内容——计划内容＋发丝线＋预算行，横距 16 与卡口径一致
            VStack(alignment: .leading, spacing: 0) {
                planLimitContent
                    .padding(.horizontal, 16)
                Divider().padding(.leading, 16)
                budgetEntryRow
                    .padding(.horizontal, 16)
            }
            } else {
            // 用量详情页：照参照 PlanLimitsSummary 的限额段形态
            Section {
                planLimitContent
                budgetEntryRow
            } header: {
                SettingsSectionHeader(L10n.string("限额"))
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            }
        }
    }

    private var panelContent: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            VStack(alignment: .leading, spacing: 18) {
                ForEach(TokenPeriod.allCases.filter { $0 == .month || ($0 == .day ? daily : weekly) > 0 }) { period in
                    BudgetMeter(period: period, scope: scope, date: timeline.date)
                }
            }
            .padding(.vertical, 12)
            .task(id: "\(server ?? "")/\(scope)/\(Int(timeline.date.timeIntervalSince1970 / 60))") {
                await fetchAndRecord(date: timeline.date)
            }
        }
    }

    /// 用量详情页的限额段（参照 plan-limits-summary：名行左缩进环宽＋间距，
    /// 环＋窗口行；窗口行＝「周期 · 剩余 N%」＋右侧重置时间）
    private var planLimitContent: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            PlanLimitWindows(scope: scope, date: timeline.date)
                .padding(.vertical, 12)
                .task(id: "\(server ?? "")/\(scope)/\(Int(timeline.date.timeIntervalSince1970 / 60))") {
                    await fetchAndRecord(date: timeline.date)
                }
        }
    }

    /// 预算编辑入口（先生 2026-12-05 03:51 口径：入口必须在、只落用量详情页）：
    /// 照参照 SettingsRow 形态——行式、先 soft 触感再动作、按下 opacity 0.6
    private var budgetEntryRow: some View {
        Button {
            Haptics.impact(.soft)
            editBudget = true
        } label: {
            HStack {
                Text(monthly > 0 || daily > 0 || weekly > 0 ? L10n.string("调整预算") : L10n.string("设置预算"))
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
                DisclosureChevron(font: .footnote.weight(.semibold))
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsRowPressStyle())
        .sheet(isPresented: $editBudget) { TokenBudgetEditor(scope: scope) }
    }

    /// 拉近 32 天用量并把各周期已用量落盘（设置面板与详情限额段共用同一口径）
    private func fetchAndRecord(date: Date) async {
        guard let server else { return }
        let age = Date().timeIntervalSince1970 - lastRead
        guard !(0..<FreshnessGate.standardListTTL).contains(age)
                || UsageAnalytics.dayKey(Date(timeIntervalSince1970: lastRead)) != UsageAnalytics.dayKey(date) else { return }
        let generation = appState.accountGeneration
        let fetched = try? await appState.performAdmin { client, config in try await client.usageAnalytics(config: config, days: 32) }
        guard let fetched, !Task.isCancelled, generation == appState.accountGeneration,
              server == appState.config?.baseString else { return }
        if !TokenBudgetPolicy.record(fetched, scope: scope, now: date).isEmpty { lastRead = Date().timeIntervalSince1970 }
    }
}

/// 参照 SettingsRow 的按压形态：按下 opacity 0.6、无缩放
private struct SettingsRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// 限额段窗口块：34pt 同心环（照 plan-limit-ring 的几何比：描边 2.25/34、
/// 环间距 4.5/34，外圈起依次为月/周/日）＋各窗口行。环弧＝已用比，
/// 环色与行色同走窗口色调（充裕 success／剩余 <20% warning／超出 danger）。
private struct PlanLimitWindows: View {
    /// 名行行盒（参照 Paragraph semibold 行高口径；系统 .body 行高
    /// 22 偏紧，卡内容高按渲染总和倒推补到 27，随动态字号缩放）
    @ScaledMetric(relativeTo: .body) private var planNameLineHeight: CGFloat = 27
    @AppStorage private var monthLimit: Int
    @AppStorage private var weekLimit: Int
    @AppStorage private var dayLimit: Int
    @AppStorage private var monthUsed: Double
    @AppStorage private var monthIncludesEstimates: Bool
    @AppStorage private var weekUsed: Double
    @AppStorage private var dayUsed: Double

    init(scope: String, date: Date) {
        _monthLimit = AppStorage(wrappedValue: 0, TokenPeriod.month.key(scope))
        _weekLimit = AppStorage(wrappedValue: 0, TokenPeriod.week.key(scope))
        _dayLimit = AppStorage(wrappedValue: 0, TokenPeriod.day.key(scope))
        let monthKey = TokenPeriod.month.usedKey(scope, date)
        _monthUsed = AppStorage(wrappedValue: -1, monthKey)
        _monthIncludesEstimates = AppStorage(wrappedValue: true, monthKey + ".includesEstimates")
        _weekUsed = AppStorage(wrappedValue: -1, TokenPeriod.week.usedKey(scope, date))
        _dayUsed = AppStorage(wrappedValue: -1, TokenPeriod.day.usedKey(scope, date))
    }

    private struct Window {
        let period: TokenPeriod
        let limit: Int
        let used: Double
    }

    /// 月窗口恒在；周/日窗口设了限额才进列（与设置面板同一过滤口径）
    private var windows: [Window] {
        [
            Window(period: .month, limit: monthLimit, used: monthUsed),
            Window(period: .week, limit: weekLimit, used: weekUsed),
            Window(period: .day, limit: dayLimit, used: dayUsed),
        ].filter { $0.period == .month || $0.limit > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(monthUsed >= 0 && monthIncludesEstimates ? L10n.string("本月 Token 用量（含估算）") : L10n.string("本月 Token 用量"))
                .font(.body.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 46) // 环 34＋间距 12，照参照名行缩进口径
                .frame(minHeight: planNameLineHeight)
            HStack(alignment: .center, spacing: 12) {
                PlanLimitRings(windows: windows.map { (ratio: usedRatio($0), color: tone($0).ring) })
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(windows, id: \.period) { window in
                        windowLine(window)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func usedRatio(_ window: Window) -> Double {
        guard window.limit > 0, window.used >= 0 else { return 0 }
        return window.used / Double(window.limit)
    }

    /// 剩余占比（未设预算/待统计为 nil）
    private func remainingPercent(_ window: Window) -> Double? {
        guard window.limit > 0, window.used >= 0 else { return nil }
        return (Double(window.limit) - window.used) / Double(window.limit) * 100
    }

    private func tone(_ window: Window) -> (ring: Color, text: Color) {
        guard let remaining = remainingPercent(window) else {
            return (DesignTokens.secondaryText, DesignTokens.primaryText)
        }
        if remaining <= 0 { return (DesignTokens.danger, DesignTokens.danger) }
        if remaining < 20 { return (DesignTokens.warning, DesignTokens.warningText) }
        return (DesignTokens.success, DesignTokens.primaryText)
    }

    private func windowLine(_ window: Window) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(lineText(window))
                .font(.subheadline)
                .foregroundStyle(tone(window).text)
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 0)
            if window.limit > 0 {
                Text(L10n.string("重置 ") + Self.resetFormatter.string(from: resetDate(window.period)))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
        }
    }

    private func lineText(_ window: Window) -> String {
        let title = window.period.title
        if window.limit == 0, window.used >= 0 {
            return L10n.format("%@ · 已用 %@ Token", title, AdminFormat.count(window.used))
        }
        if window.used < 0 { return L10n.format("%@ · 待统计", title) }
        let remaining = remainingPercent(window) ?? 0
        let percent = { (value: Double) in
            value.formatted(.number.precision(.fractionLength(0...1)).locale(AppLocale.uiLocale))
        }
        if remaining < 0 { return L10n.format("%@ · 已超出 %@%", title, percent(-remaining)) }
        return L10n.format("%@ · 剩余 %@%", title, percent(remaining))
    }

    /// 重置时间格式照参照 PLAN_LIMIT_RESET_FORMAT：月/日＋时:分
    private static let resetFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = AppLocale.uiLocale
        formatter.setLocalizedDateFormatFromTemplate("MMMdHHmm")
        return formatter
    }()

    /// 周期重置点＝下个周期起点（与 TokenPeriod.start 同一历法口径）
    private func resetDate(_ period: TokenPeriod) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        let unit: Calendar.Component = period == .day ? .day : period == .week ? .weekOfYear : .month
        return calendar.dateInterval(of: unit, for: Date())!.end
    }
}

/// 同心环组：外圈起逐环内缩（描边 2.25、环间距 4.5，照 plan-limit-ring 比例）
private struct PlanLimitRings: View {
    let windows: [(ratio: Double, color: Color)]

    var body: some View {
        ZStack {
            ForEach(windows.indices, id: \.self) { index in
                let inset = CGFloat(index) * 4.5
                Circle()
                    .stroke(DesignTokens.usageTrack, lineWidth: 2.25)
                    .padding(inset)
                Circle()
                    .trim(from: 0, to: CGFloat(min(max(windows[index].ratio, 0), 1)))
                    .stroke(windows[index].color, style: StrokeStyle(lineWidth: 2.25, lineCap: .round))
                    .padding(inset)
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}

private struct BudgetMeter: View {
    let period: TokenPeriod
    @AppStorage private var limit: Int
    @AppStorage private var used: Double
    @AppStorage private var tokensPerYuan: Double
    @AppStorage private var monthIncludesEstimates: Bool

    init(period: TokenPeriod, scope: String, date: Date) {
        self.period = period
        _limit = AppStorage(wrappedValue: 0, period.key(scope))
        _used = AppStorage(wrappedValue: -1, period.usedKey(scope, date))
        _monthIncludesEstimates = AppStorage(wrappedValue: true, TokenPeriod.month.usedKey(scope, date) + ".includesEstimates")
        _tokensPerYuan = AppStorage(wrappedValue: 0, "usage.tokensPerYuan." + scope)
    }

    private var budgetLine: String {
        var line = L10n.string("预算 ") + compact(Double(limit)) + " Token"
        if used >= 0 {
            line += " · " + (used > Double(limit) ? L10n.string("已超出 ") : L10n.string("剩余 "))
            line += compact(abs(Double(limit) - used))
        }
        return line
    }

    private func compact(_ value: Double) -> String {
        value.formatted(.number.notation(.compactName).precision(.significantDigits(1...4)).locale(AppLocale.uiLocale))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                    Text(period == .month && used >= 0 && monthIncludesEstimates
                         ? L10n.string("本月 Token 用量（含估算）") : L10n.format("%@ Token 用量", period.title))
                        .font(.headline)
                    Spacer()
                    if limit > 0, used >= 0 {
                        let ratio = used / Double(limit)
                        Text(ratio > 0 && ratio < 0.001 ? L10n.string("已使用 <0.1%") : L10n.string("已使用 ") + ratio.formatted(.percent.precision(.fractionLength(0...1))))
                            .foregroundStyle(ratio > 1 ? DesignTokens.warningText : .secondary)
                            .contentTransition(.numericText())
                            .animation(.easeOut(duration: 0.18), value: ratio)
                    } else { Text(limit > 0 ? L10n.string("待统计") : L10n.string("未设预算")).foregroundStyle(.secondary) }
                }.font(.subheadline.monospacedDigit())
                if used >= 0 {
                    Text(L10n.string("已用 ") + AdminFormat.count(used) + " Token")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.18), value: used)
                }
                if limit > 0 {
                    Text(budgetLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.18), value: budgetLine)
                }
                // 轨道恒在位：未设预算/待统计时画空轨道，不让整条被数据条件关死。
                meterBar(ratio: limit > 0 && used >= 0 ? used / Double(limit) : 0)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("估算费用").font(.headline)
                if tokensPerYuan > 0, used >= 0 {
                    Text(L10n.string("估算已用 ") + (used / tokensPerYuan).formatted(.currency(code: "CNY")) +
                         (limit > 0 ? " / " + (Double(limit) / tokensPerYuan).formatted(.currency(code: "CNY")) : ""))
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                meterBar(ratio: limit > 0 && used >= 0 ? used / Double(limit) : 0)
            }
        }
    }

    private func meterBar(ratio: Double) -> some View {
        let fraction = max(0, min(1, ratio))
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(DesignTokens.usageTrack)
                Capsule().fill(DesignTokens.accent)
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel(period.label)
        .accessibilityValue(ratio.formatted(.percent.precision(.fractionLength(0...1))))
    }
}

struct TokenBudgetEditor: View {
    let scope: String
    @Environment(\.dismiss) private var dismiss
    @State private var amounts: [TokenPeriod: String]
    @State private var rateYuan: String
    @State private var rateTokens: String
    @State private var stop: Bool
    @State private var useMoney = false

    init(scope: String) {
        self.scope = scope
        let defaults = UserDefaults.standard
        let storedRate = defaults.double(forKey: "usage.tokensPerYuan." + scope)
        let money = defaults.bool(forKey: "usage.moneyInput." + scope) && storedRate > 0
        _useMoney = State(initialValue: money)
        _amounts = State(initialValue: Dictionary(uniqueKeysWithValues: TokenPeriod.allCases.map {
            let n = defaults.integer(forKey: $0.key(scope))
            return ($0, n == 0 ? "" : money ? String(Double(n) / storedRate) : String(n))
        }))
        _rateYuan = State(initialValue: defaults.string(forKey: "usage.rateYuan." + scope) ?? "")
        _rateTokens = State(initialValue: defaults.string(forKey: "usage.rateTokens." + scope) ?? "")
        _stop = State(initialValue: defaults.bool(forKey: "usage.stop." + scope))
    }
    private var rate: Double? {
        guard let yuan = Double(rateYuan), let tokens = Int(rateTokens), yuan > 0, yuan.isFinite, tokens > 0 else { return nil }
        let value = Double(tokens) / yuan
        return value.isFinite && value > 0 ? value : nil
    }
    private var limits: [TokenPeriod: Int]? {
        guard (rateYuan.isEmpty && rateTokens.isEmpty && !useMoney) || rate != nil else { return nil }
        var limits: [TokenPeriod: Int] = [:]
        for period in TokenPeriod.allCases {
            let text = amounts[period] ?? ""
            if text.isEmpty { limits[period] = 0; continue }
            if useMoney {
                guard let amount = Double(text), amount >= 0, let rate,
                      let count = Int(exactly: (amount * rate).rounded(.down)), amount == 0 || count > 0 else { return nil }
                limits[period] = count
            } else {
                guard let count = Int(text), count >= 0 else { return nil }
                limits[period] = count
            }
        }
        return limits
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach([TokenPeriod.month, .week, .day]) { period in
                        HStack {
                            Text(period.label)
                            TextField(L10n.string("不限"), text: Binding(get: { amounts[period] ?? "" }, set: { amounts[period] = $0 }))
                                .multilineTextAlignment(.trailing)
                                .keyboardType(useMoney ? .decimalPad : .numberPad)
                                .accessibilityLabel(period.label)
                                .accessibilityIdentifier(period == .month ? "budget.amount" : "budget." + period.rawValue)
                            Text(useMoney ? L10n.string("元") : "Token").foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("周期预算") } footer: { Text("留空或填 0 表示不限。日预算按天更新，周预算从周一开始，月预算从每月 1 日开始。") }
                Section {
                    HStack {
                        TextField(L10n.string("金额"), text: $rateYuan).keyboardType(.decimalPad).accessibilityLabel("换算金额")
                        Text("元 =")
                        TextField(L10n.string("Token 数量"), text: $rateTokens).keyboardType(.numberPad).accessibilityLabel("换算 Token 数量")
                        Text("Token")
                    }
                    if rate != nil || useMoney {
                        Picker(L10n.string("预算输入单位"), selection: Binding(get: { useMoney }, set: { money in
                            guard let limits, let rate else { return }
                            for period in TokenPeriod.allCases {
                                let n = limits[period] ?? 0
                                amounts[period] = n == 0 ? "" : money ? String(Double(n) / rate) : String(n)
                            }
                            useMoney = money
                        })) { Text("Token").tag(false); Text("人民币").tag(true) }
                    }
                } header: { Text("自定义换算") } footer: { Text("按你的比例估算，仅用于预算参考。") }
                if stop, limits?.values.allSatisfy({ $0 == 0 }) == true {
                    Text("请先设置至少一个周期的预算。").font(.footnote).foregroundStyle(.secondary)
                }
                if limits == nil {
                    Text("请输入有效预算。换算需要同时填写大于零的金额和整数 Token 数。")
                        .font(.footnote).foregroundStyle(DesignTokens.warningText)
                }
                Section {
                    Toggle(L10n.string("达到预算后暂停发送"), isOn: $stop)
                        .accessibilityIdentifier("budget.stop")
                } footer: { Text("任一周期达到预算后，本机暂停新消息。按已上报用量核对，已开始的回复可能超出预算。") }
            }
            .navigationTitle("Token 预算").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard let limits else { return }
                        let defaults = UserDefaults.standard
                        for (p, n) in limits { defaults.set(n, forKey: p.key(scope)) }
                        defaults.set(useMoney, forKey: "usage.moneyInput." + scope)
                        defaults.set(rateYuan, forKey: "usage.rateYuan." + scope)
                        defaults.set(rateTokens, forKey: "usage.rateTokens." + scope)
                        defaults.set(rate ?? 0, forKey: "usage.tokensPerYuan." + scope)
                        defaults.set(stop, forKey: "usage.stop." + scope)
                        dismiss()
                    }.disabled(limits == nil || (stop && limits?.values.contains(where: { $0 > 0 }) != true))
                }
            }
        }
    }
}

extension View {
    /// 分隔线贯通到图标左缘（0.36.3，用户 18:25 点名③）：
    /// 本页是原生 insetGrouped List，系统分隔线默认对齐
    /// 到文字列（图标下无线）——以 listRowSeparatorLeading
    /// 对齐引导把起始点钉到行内容左缘（＝图标左缘），与
    /// 0.36.0 自绘分组的贯通口径对齐。逐行施加于行根视图。
    func settingsSeparatorToIconEdge() -> some View {
        alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    func settingsSectionRows(_ surface: Color) -> some View {
        listRowBackground(surface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
    }
}

/// 大厂级 iOS 26 设置页统一设计系统组件（治本收口）：
/// 所有设置二级页共用同一套视觉骨架——顶部 Hero 摘要卡、
/// 语义状态胶囊、图标导航行与操作按钮，消除各页风格割裂。
enum SettingsStatusTone {
    case healthy
    case warning
    case error
    case neutral

    var dotColor: Color {
        switch self {
        case .healthy: return DesignTokens.success
        case .warning: return DesignTokens.warning
        case .error: return DesignTokens.danger
        case .neutral: return DesignTokens.tertiaryText
        }
    }

    var textColor: Color {
        switch self {
        case .healthy: return DesignTokens.successText
        case .warning: return DesignTokens.warningText
        case .error: return DesignTokens.danger
        case .neutral: return DesignTokens.secondaryText
        }
    }

    var pillBackground: Color {
        switch self {
        case .healthy: return DesignTokens.success.opacity(0.12)
        case .warning: return DesignTokens.warning.opacity(0.14)
        case .error: return DesignTokens.danger.opacity(0.12)
        case .neutral: return DesignTokens.tertiaryText.opacity(0.12)
        }
    }
}

extension EnvironmentValues {
    @Entry var settingsDetailLayout = false
}

struct SettingsDetailTitle: ViewModifier {
    @Environment(\.settingsDetailLayout) private var detailLayout

    func body(content: Content) -> some View {
        content.navigationBarTitleDisplayMode(detailLayout ? .large : .inline)
    }
}

extension View {
    /// 输入后仍显示字段名；示例、格式提示继续由系统输入框显示。
    func settingsFieldLabel(_ title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.footnote).foregroundStyle(DesignTokens.secondaryText).accessibilityHidden(true)
            self.accessibilityLabel(Text(title))
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
    }

    func settingsFormLayout() -> some View {
        formStyle(.grouped)
            .listSectionSpacing(OneDayMetrics.settingsSectionSpacing)
            .contentMargins(.horizontal, OneDayMetrics.settingsPageHorizontalMargin, for: .scrollContent)
            .contentMargins(.top, OneDayMetrics.settingsPageTopMargin, for: .scrollContent)
            .environment(\.defaultMinListRowHeight, OneDayMetrics.settingsRowHeight)
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .listRowBackground(DesignTokens.settingsSurface)
            .background { ThemedPageBackground() }
    }

    /// 列表负责分组和安全区；内容的最小行高随系统辅助字号继续增长。
    func settingsListLayout(minimumRowHeight: CGFloat = 54) -> some View {
        listStyle(.insetGrouped)
            .listSectionSpacing(OneDayMetrics.settingsSectionSpacing)
            .contentMargins(.horizontal, OneDayMetrics.settingsPageHorizontalMargin, for: .scrollContent)
            .contentMargins(.top, OneDayMetrics.settingsPageTopMargin, for: .scrollContent)
            .environment(\.defaultMinListRowHeight, minimumRowHeight)
            .scrollContentBackground(.hidden)
            .listRowBackground(DesignTokens.settingsSurface)
            .background { ThemedPageBackground() }
            .scrollDismissesKeyboard(.interactively)
    }
}

/// 设置子页顶部极简状态栏（iOS 26 大厂标准：单行无色线性图标 + 简洁标题 + 尾部状态胶囊，
/// 彻底移除复杂说明文字堆砌，全站所有二级设置页自动收口为统一极简视觉）
struct SettingsHeroCard: View {
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.settingsDetailLayout) private var detailLayout
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var statusText: String? = nil
    var statusTone: SettingsStatusTone = .neutral

    var body: some View {
        if detailLayout {
            if let statusText, !statusText.isEmpty {
                Section {
                    LabeledContent {
                        Text(LocalizedStringKey(statusText))
                            .foregroundStyle(statusTone == .error ? DesignTokens.danger : DesignTokens.secondaryText)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Label {
                            Text("状态")
                        } icon: {
                            SettingsRowIcon(symbol: symbol)
                        }
                    }
                    .frame(minHeight: 52)
                } footer: {
                    Text(LocalizedStringKey(subtitle))
                }
                .listRowBackground(settingsRowSurface)
            } else if !subtitle.isEmpty {
                Text(LocalizedStringKey(subtitle))
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        } else {
            Section {
                HStack(alignment: .center, spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: symbol, color: tint == DesignTokens.danger ? DesignTokens.danger : nil)
                    Text(title).font(.body.weight(.semibold)).foregroundStyle(DesignTokens.primaryText).lineLimit(1)
                    Spacer(minLength: OneDayMetrics.spacingS)
                    if let statusText, !statusText.isEmpty { SettingsStatusPill(text: statusText, tone: statusTone) }
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowSeparator(.hidden)
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
    }
}

/// 语义状态胶囊（克制轻态，带数字/状态平滑过渡）
struct SettingsStatusPill: View {
    let text: String
    let tone: SettingsStatusTone

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tone.dotColor)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(tone.textColor)
                .lineLimit(1)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tone.pillBackground, in: Capsule())
        .animation(.snappy(duration: 0.22), value: text)
    }
}

/// 设置行图标（大厂极简无色线性标准：默认统一 DesignTokens.primaryText，自动收口为线性描边符号，仅破坏性操作保留危险红）
struct SettingsRowIcon: View {
    @Environment(\.settingsDetailLayout) private var detailLayout
    @ScaledMetric(relativeTo: .body) private var scaledSize = CGFloat(20)
    let symbol: String
    var color: Color? = nil

    private var resolvedColor: Color {
        if let color, color == .red || color == DesignTokens.danger {
            return DesignTokens.danger
        }
        return DesignTokens.primaryText
    }

    static func outlineSymbol(for raw: String) -> String {
        if raw.hasSuffix(".fill") {
            return String(raw.dropLast(5))
        }
        if raw.hasSuffix(".inverse") {
            return String(raw.dropLast(8))
        }
        return raw
    }

    var body: some View {
        Image(systemName: Self.outlineSymbol(for: symbol))
            .font(.system(size: detailLayout ? scaledSize : FrameworkIcon.settingsGlyphSize, weight: .regular))
            .foregroundStyle(resolvedColor)
            .frame(width: columnSize, height: columnSize)
            .accessibilityHidden(true)
    }

    private var columnSize: CGFloat {
        let width = OneDayMetrics.settingsIconColumnWidth
        return detailLayout ? max(width, scaledSize + 6) : width
    }
}

/// 带图标的键值信息行（支持点按复制）
struct SettingsValueRow: View {
    @Environment(\.settingsDetailLayout) private var detailLayout
    let symbol: String
    let tint: Color
    let title: String
    let value: String
    var monospaced: Bool = false
    var copyable: Bool = false

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var copied = false

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            if !detailLayout { SettingsRowIcon(symbol: symbol) }
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(title)
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 4) }
                valueContent
            }
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }

    @ViewBuilder
    private var valueContent: some View {
        if copyable {
            Button {
                UIPasteboard.general.string = value
                Haptics.success()
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    copied = false
                }
            } label: {
                HStack(spacing: 4) {
                    Text(copied ? L10n.string("已复制") : value)
                        .font(monospaced ? .metaMonospaced : .rowSubtitle)
                        .foregroundStyle(copied ? DesignTokens.successText : DesignTokens.secondaryText)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .truncationMode(.middle)
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(copied ? DesignTokens.successText : DesignTokens.accent)
                        .contentTransition(.symbolEffect(.replace))
                }
                .animation(.snappy(duration: 0.22), value: copied)
            }
            .buttonStyle(.plain)
        } else {
            Text(value)
                .font(monospaced ? .metaMonospaced : .rowSubtitle)
                .foregroundStyle(DesignTokens.secondaryText)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .truncationMode(.middle)
        }
    }
}

// MARK: - 设置页状态与操作组件


// MARK: - 2. 顶部 3 列 KPI 指标条（对齐 UsageDetailView）

struct SettingsKPIItem: Identifiable {
    let id: String
    let title: String
    let value: String
    var valueColor: Color? = nil

    init(id: String? = nil, title: String, value: String, valueColor: Color? = nil) {
        self.id = id ?? title
        self.title = title
        self.value = value
        self.valueColor = valueColor
    }
}

struct SettingsKPIRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let items: [SettingsKPIItem]

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(items) { item in
                    LabeledContent(item.title, value: item.value)
                }
            }
            .padding(.vertical, 8)
        } else {
            compactMetrics
        }
    }

    private var compactMetrics: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                VStack(spacing: OneDayMetrics.spacingMicro) {
                    Text(item.value)
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(item.valueColor ?? DesignTokens.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(item.title)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)

                if index < items.count - 1 {
                    Divider().frame(height: 32)
                }
            }
        }
        .padding(.vertical, OneDayMetrics.spacingS)
    }
}

// MARK: - 3. 白色胶囊搜索栏（对齐 ConnectorsView / SkillsView）

struct SettingsCapsuleSearchBar: View {
    let placeholder: String
    @Binding var text: String
    var isLoading: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(DesignTokens.calloutText)
                .foregroundStyle(DesignTokens.tertiaryText)
                .accessibilityHidden(true)
            TextField(placeholder, text: $text)
                .font(.body)
                .foregroundStyle(DesignTokens.primaryText)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if isLoading {
                ProgressView().controlSize(.small)
            } else if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(DesignTokens.tertiaryText)
                }
                .buttonStyle(.plain)
                .frame(minWidth: 32, minHeight: 32)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(DesignTokens.pageBackground, in: Capsule())
    }
}

// MARK: - 4. 大厂标准空态卡（对齐 ConnectorsView / SkillsView）

struct SettingsEmptyStateCard: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(DesignTokens.titleText.weight(.light))
                .foregroundStyle(DesignTokens.tertiaryText)
                .accessibilityHidden(true)
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(DesignTokens.primaryText)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button {
                    Haptics.impact(.soft)
                    action()
                } label: {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 36)
                        .background(DesignTokens.accent.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
    }
}

// MARK: - 5. 大厂蓝渐变胶囊主按钮（对齐 ConnectorsView / SkillsView）

struct SettingsPrimaryCapsuleButton: View {
    let title: String
    var symbol: String? = nil
    var isLoading: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    private var effectiveDisabled: Bool { isLoading || isDisabled }

    var body: some View {
        Button {
            Haptics.impact(.soft)
            action()
        } label: {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                        .tint(DesignTokens.onAccent)
                        .controlSize(.small)
                } else if let symbol {
                    Image(systemName: SettingsRowIcon.outlineSymbol(for: symbol))
                        .font(DesignTokens.calloutText.weight(.medium))
                }
                Text(title)
                    .font(.body.weight(.semibold))
            }
            .foregroundStyle(DesignTokens.onAccent)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(
                effectiveDisabled ? DesignTokens.tertiaryText.opacity(0.55) : DesignTokens.accent,
                in: Capsule()
            )
            .animation(.snappy(duration: 0.2), value: effectiveDisabled)
        }
        .buttonStyle(.odPressable)
        .disabled(effectiveDisabled)
    }
}

// MARK: - 6. 列表内联加载行（避免全屏阻塞菊花）

struct SettingsInlineLoadingRow: View {
    let message: String

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            ProgressView()
            Text(message)
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, OneDayMetrics.spacingM)
    }
}

// MARK: - 7. 语义徽标状态条（图标 + 文案，绝不单靠颜色传达状态）

struct SettingsInlineBanner: View {
    let symbol: String
    let message: String
    let tone: SettingsStatusTone

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(DesignTokens.listRowDetail.weight(.semibold))
                .foregroundStyle(tone.dotColor)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(DesignTokens.primaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(tone.pillBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
