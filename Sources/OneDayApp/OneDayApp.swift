import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI
import UIKit

/// §237（基础正解批 P10）：本地库启动结果——原库
/// 建不成时不许再 `try!` 把 App 砖死：先降级到临
/// 时内存库把界面打开，并把「原记录未删、本次内
/// 容不落盘」明示给用户；连内存库也建不成时只剩
/// 专门的不可用页，不伪造一个能用的主界面。
struct ChatModelContainerBootstrap {
    let container: ModelContainer?
    let usesFallback: Bool
    let failureMessage: String?
    /// 打开前备份的主文件（§332）：本次打开留的回
    /// 滚点；内存形态/首装无库/同版本免复制时为 nil
    let backupStoreURL: URL?
}

enum ChatModelContainerBootstrapFactory {
    /// 生产入口。§332（根治版包 3）起打开次序改
    /// 为「必要时先备份、带迁移链打开、失败才降
    /// 级」（2026-12-12 性能批：同版本免复制）：
    /// Schema 只许经 CurrentChatSchema＋ChatMigra-
    /// tionPlan 立，不许再裸 Schema 直开落盘库
    static func make(
        isStoredInMemoryOnly: Bool
    ) -> ChatModelContainerBootstrap {
        let schema = Schema(versionedSchema: CurrentChatSchema.self)
        if isStoredInMemoryOnly {
            // 内存形态（演示模式）：无文件、无迁移、
            // 无备份，走既有主/降级缝
            return make(
                primary: {
                    try ModelContainer(
                        for: schema,
                        migrationPlan: ChatMigrationPlan.self,
                        configurations: [ModelConfiguration(
                            schema: schema,
                            isStoredInMemoryOnly: true
                        )]
                    )
                },
                fallback: {
                    try ModelContainer(
                        for: schema,
                        migrationPlan: ChatMigrationPlan.self,
                        configurations: [ModelConfiguration(
                            schema: schema,
                            isStoredInMemoryOnly: true
                        )]
                    )
                }
            )
        }
        let storeURL = ModelConfiguration(
            schema: schema, isStoredInMemoryOnly: false
        ).url
        return makePersistent(storeURL: storeURL)
    }

    /// 落盘打开（可测缝：显式库文件 URL，次序与生
    /// 产入口同构）：①必要时迁移前备份（ChatStore-
    /// Backup.needsBackup 判定：同版本已成功打开过
    /// 的同一库文件免复制，冷启动不再同步拷全库；
    /// 将迁移/标记缺失/库文件被换照旧先备份，备份
    /// 失败留痕后继续——备份是兜底不是闸）；
    /// ②带迁移链打开（迁移在容器 init 内沿链逐级
    /// 走）；③成功落已开标记（下次免复制的依据）；
    /// 打开/迁移失败留痕＋走 P10 降级（内存库＋明
    /// 示＋原文件保留）、不落标记（下次仍先备份再
    /// 重试），备份随结果带出、提示里点名
    static func makePersistent(
        storeURL: URL
    ) -> ChatModelContainerBootstrap {
        let schema = Schema(versionedSchema: CurrentChatSchema.self)
        var backupURL: URL?
        if ChatStoreBackup.needsBackup(
            at: storeURL,
            versionTag: CurrentChatSchema.versionTag
        ) {
            do {
                backupURL = try ChatStoreBackup.backupStoreIfPresent(
                    at: storeURL,
                    versionTag: CurrentChatSchema.versionTag
                )
            } catch {
                ChatDiagTrace.record(
                    "本地库迁移前备份失败："
                        + error.localizedDescription
                        + "——继续尝试打开原库"
                )
            }
        }
        let result = make(
            primary: {
                do {
                    try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    return try ModelContainer(
                        for: schema,
                        migrationPlan: ChatMigrationPlan.self,
                        configurations: [ModelConfiguration(
                            schema: schema, url: storeURL
                        )]
                    )
                } catch {
                    ChatDiagTrace.record(
                        "本地库打开失败（将降级内存库）："
                            + error.localizedDescription
                    )
                    throw error
                }
            },
            fallback: {
                try ModelContainer(
                    for: schema,
                    migrationPlan: ChatMigrationPlan.self,
                    configurations: [ModelConfiguration(
                        schema: schema,
                        isStoredInMemoryOnly: true
                    )]
                )
            }
        )
        guard result.usesFallback else {
            ChatStoreBackup.recordOpened(
                at: storeURL,
                versionTag: CurrentChatSchema.versionTag
            )
            return ChatModelContainerBootstrap(
                container: result.container,
                usesFallback: false,
                failureMessage: nil,
                backupStoreURL: backupURL
            )
        }
        let message = (result.failureMessage ?? "")
            + (backupURL != nil
                ? "打开前的备份已保留，可供恢复。"
                : "")
        return ChatModelContainerBootstrap(
            container: result.container,
            usesFallback: true,
            failureMessage: message,
            backupStoreURL: backupURL
        )
    }

    /// 可测缝：primary 失败才走 fallback；fallback
    /// 也失败则 container 为 nil，由根层显示不可用
    /// 页。任何一路都不删原库文件。
    static func make(
        primary: () throws -> ModelContainer,
        fallback: () throws -> ModelContainer
    ) -> ChatModelContainerBootstrap {
        do {
            return ChatModelContainerBootstrap(
                container: try primary(),
                usesFallback: false,
                failureMessage: nil,
                backupStoreURL: nil
            )
        } catch {
            do {
                return ChatModelContainerBootstrap(
                    container: try fallback(),
                    usesFallback: true,
                    failureMessage: "本地记录暂时不可用：原来的记录没有删除，重启 App 会再试；这次打开期间的新内容不会保存到本机。",
                    backupStoreURL: nil
                )
            } catch {
                return ChatModelContainerBootstrap(
                    container: nil,
                    usesFallback: true,
                    failureMessage: "本地记录暂时打不开：原来的记录没有删除。请先关闭 App 后重新打开；如果一直这样，请联系支持并说明聊天记录打不开。",
                    backupStoreURL: nil
                )
            }
        }
    }
}

/// Bind the old store in place so SQLite sidecars stay together. Only its recorded owner can open it.
@MainActor
final class AccountChatContainers {
    private let legacyURL: URL
    private let defaults: UserDefaults
    private var currentID: String?
    private var current: ChatModelContainerBootstrap?

    init(legacyURL: URL = ModelConfiguration(schema: Schema(versionedSchema: CurrentChatSchema.self)).url,
         defaults: UserDefaults = .standard) {
        self.legacyURL = legacyURL
        self.defaults = defaults
    }

    private var openGeneration = 0

    func open(accountID: String?) -> ChatModelContainerBootstrap {
        if currentID == accountID, let current { return current }
        let result: ChatModelContainerBootstrap
        if let accountID {
            let isLegacyOwner = defaults.string(forKey: AppState.legacyChatOwnerKey) == accountID
            let url = isLegacyOwner ? legacyURL : legacyURL.deletingLastPathComponent()
                .appendingPathComponent("ChatAccounts", isDirectory: true)
                .appendingPathComponent(accountID, isDirectory: true)
                .appendingPathComponent("history.store")
            result = ChatModelContainerBootstrapFactory.makePersistent(storeURL: url)
        } else {
            result = ChatModelContainerBootstrapFactory.make(isStoredInMemoryOnly: true)
        }
        currentID = accountID
        current = result
        return result
    }

    func openAsync(accountID: String?) async -> ChatModelContainerBootstrap {
        if currentID == accountID, let current { return current }
        openGeneration += 1
        let generation = openGeneration
        let isLegacyOwner = accountID.map {
            defaults.string(forKey: AppState.legacyChatOwnerKey) == $0
        } ?? false
        let url = accountID.map { id in
            isLegacyOwner ? legacyURL : legacyURL.deletingLastPathComponent()
                .appendingPathComponent("ChatAccounts", isDirectory: true)
                .appendingPathComponent(id, isDirectory: true)
                .appendingPathComponent("history.store")
        }
        let result = await Task.detached(priority: .userInitiated) {
            if let url {
                return ChatModelContainerBootstrapFactory.makePersistent(storeURL: url)
            }
            return ChatModelContainerBootstrapFactory.make(isStoredInMemoryOnly: true)
        }.value
        guard generation == openGeneration else { return result }
        currentID = accountID
        current = result
        return result
    }
}

@main
struct OneDayApp: App {
    @State private var appState: AppState
    /// 推送登记回调承接（总表 138，DESIGN §397）：
    /// APNs 令牌/失败回调只经此 adaptor 进 PushRegis-
    /// trationCenter（nonisolated 转 Sendable 值），
    /// 不进视图层
    @UIApplicationDelegateAdaptor(PushAppDelegate.self)
    private var pushAppDelegate
    @State private var storeFallbackNoticeDismissed = false
    private let accountContainers = AccountChatContainers()
    private let demoBootstrap: ChatModelContainerBootstrap?
    @State private var preparedBootstrap: PreparedChatBootstrap?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 运行时交互体验模式专用内存库（懒创建，退出时销毁，绝不写入本机磁盘库）
    private let interactiveDemoContainerBox = InteractiveDemoContainerBox()
    /// 语言覆盖档（§145）：设置页外观·语言 Picker
    /// 写同一 AppStorage 键（LanguageStorageKeys.
    /// appLanguage，单一事实源）；根层在此消费——
    /// 改值即触发 body 重估，下方 .environment 与
    /// .id 双管齐下整树按新语言重建、即时生效、
    /// 不重启、不写 appleLanguages
    @AppStorage(LanguageStorageKeys.appLanguage)
    private var appLanguageRaw = AppLanguagePreference.system.rawValue

    init() {
        // 通知中心委托安装（总表 138，DESIGN §397）：
        // 必须赶在任何本地通知到达前——前台呈现与点按
        // 落点都经它；装晚了首个前台通知会被系统静默
        NotificationCenterDelegate.install()
        // §384（G-14）：崩溃/诊断采集订阅（MetricKit
        // 平台通道）——开关缺省开，关口在关于页内部
        // 实验节；记录过隐私门落本机、报告面回读
        CrashDiagnosticsCollector.shared.startIfEnabled()
        MetricKitDiagnostics.shared.start()
#if ONEDAY_TABBAR_DIAG
        // §382 底栏诊断（诊断分支专用）：只登记激活
        // 通知、进程内自启四点快照，不碰视图树
        TabBarDiagRecorder.shared.arm()
#endif
        // 演示模式（截图验收环）：启动参数触发，换假客户端＋
        // 内存库，正常启动路径与持久化口径零变化。
        #if DEBUG
        // XCTest loads hosted unit tests into the app process. Keep its background
        // scene off the real account while tests mount their own configured roots.
        let demo: DemoMode = HostedAppTests.active ? .connectPage : DemoMode.current
        #else
        let demo = DemoMode.current
        #endif
        _appState = State(initialValue: AppState(
            client: demo.isDemo ? DemoHermesClient() : HermesClient(),
            demoMode: demo
        ))
        // §237 P10：建库走可降级工厂——原库失败降
        // 级内存库＋明示，原库文件保留不删；不再用
        // try! 让一次库故障把整个 App 砖死。
        demoBootstrap = demo.isDemo ? ChatModelContainerBootstrapFactory.make(isStoredInMemoryOnly: true) : nil
        #if DEBUG
        // 通知/灵动岛截图探针（仅 DEBUG 启动参数）：
        // 起一轮活动走 生成→待批准→完成 三态，
        // 供模拟器三态截图验收，不进正式包
        if ProcessInfo.processInfo.arguments
            .contains("-odNotifyProbe") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                await RunLiveActivityCenter.shared.begin(
                    taskName: "帮我整理本周周报"
                )
                await RunLiveActivityCenter.shared.update(
                    phase: .generating, statusPhrase: "正在搜索资料"
                )
                if ProcessInfo.processInfo.arguments
                    .contains("-odNotifyProbeApproval") {
                    await RunLiveActivityCenter.shared.update(
                        phase: .approval, statusPhrase: "需要批准"
                    )
                    return
                }
                if ProcessInfo.processInfo.arguments
                    .contains("-odNotifyProbeCompleted") {
                    try? await Task.sleep(for: .seconds(3))
                    await RunLiveActivityCenter.shared.finish(
                        failed: false
                    )
                    return
                }
                try? await Task.sleep(for: .seconds(8))
                await RunLiveActivityCenter.shared.update(
                    phase: .approval, statusPhrase: "需要批准"
                )
                try? await Task.sleep(for: .seconds(10))
                await RunLiveActivityCenter.shared.finish(
                    failed: false
                )
            }
        }
        #endif
        if let container = demoBootstrap?.container {
            DemoSeeder.seedIfNeeded(context: container.mainContext)
        }
    }

    var body: some Scene {
        WindowGroup {
            rootSceneContent
                .overlay {
                    if let request = appState.router.firstMeeting.request,
                       request.owner == appState.accountGeneration, appState.phase == .connected {
                        FirstMeetingOverlay(request: request)
                            .id(request.id)
                            .environment(appState)
                    }
                }
                .background {
                    AppLockWindowAnchor(
                        enabled: AppLockStore.shared.isEnabled,
                        locked: AppLockStore.shared.isLocked
                    )
                }
                .blurScaleStage()
                .themeRefresh()
                .onOpenURL { url in
                    handleDeepLink(url)
                }
        }
    }

    /// oneday:// 深链（灵动岛/锁屏点按）：chat 回
    /// 聊天格、approvals 开枢纽审批段、feed[/id]
    /// 动态格/单帖、session/<id> 打开会话。未知
    /// host 不动（快捷指令回调等旧口径不受扰）。
    private func handleDeepLink(_ url: URL) {
        guard url.scheme == "oneday" else { return }
        let router = appState.router
        switch url.host {
        case "chat":
            router.mainTabSwitchRequest = .chat
        case "approvals":
            router.requestHubDestination(.approvalHome)
            router.mainTabSwitchRequest = .chat
            router.hubOpenRequested = true
        case "feed":
            let id = url.pathComponents.dropFirst().first
            if let id, !id.isEmpty {
                router.requestHubDestination(.feedPost(id: id))
            } else {
                router.requestHubDestination(.feedHome)
            }
        case "session":
            if let id = url.pathComponents.dropFirst().first,
               !id.isEmpty {
                router.requestHubDestination(.session(id: id))
            }
        default:
            break
        }
    }

    private struct PreparedChatBootstrap {
        let owner: String
        let bootstrap: ChatModelContainerBootstrap
    }

    /// 根内容（容器分叉＋存储降级条）。
    @ViewBuilder
    private var rootSceneContent: some View {
        let owner = appState.chatAccountID
        if appState.phase == .needsConnection, demoBootstrap == nil {
            ConnectView()
                .environment(appState)
                .environment(\.locale, AppLocale.uiLocale)
                .pageSelectionMotion(appState.phase)
        } else if let demoBootstrap {
            readyRootContent(demoBootstrap, owner: "demo")
        } else if let preparedBootstrap,
                  preparedBootstrap.owner == (owner ?? "local") {
            readyRootContent(preparedBootstrap.bootstrap,
                             owner: preparedBootstrap.owner)
        } else {
            StartupPreparationView()
                .task(id: owner ?? "local") {
                    let key = owner ?? "local"
                    let result = await accountContainers.openAsync(accountID: owner)
                    guard !Task.isCancelled,
                          (appState.chatAccountID ?? "local") == key else { return }
                    let canFade = !reduceMotion && appState.router.firstMeeting.request == nil
                    withAnimation(canFade ? MotionTokens.pageCrossfade : nil) {
                        preparedBootstrap = PreparedChatBootstrap(owner: key, bootstrap: result)
                    }
                    if result.container == nil { appState.router.firstMeeting.reset() }
                }
        }
    }

    @ViewBuilder
    private func readyRootContent(
        _ modelBootstrap: ChatModelContainerBootstrap,
        owner: String
    ) -> some View {
        let activeContainer = appState.isInteractiveDemo
            ? interactiveDemoContainerBox.container
            : modelBootstrap.container
        if let container = activeContainer {
                // （症二实验台 CapsuleTapHarness 已随
                // §202 路线 B 退役：动作级点按验证改打真
                // App 演示模式装配，见 TopBarSingleAction-
                // TapTests；正常启动路径自此无实验分支）
                RootView()
                    .environment(appState)
                    // 0.42.0 国际化包：旧版「全 App 固定中文
                    // 区域」（沿礼记口径钉 zh_CN）退役——环
                    // 境语言改钉 AppLocale.uiLocale（App 随
                    // 系统语言解析出的界面语言），系统控件
                    // 与视图内格式化器随之与界面语言一致
                    // §145：uiLocale 已改覆盖优先（设置页
                    // 语言档），此处仍只读它一口；再以语言
                    // 档值作 .id 强制整树重建——字面量取词、
                    // Core 格式化与各页缓存的语言形态在切
                    // 换瞬间全体换档，不留半吊子混排
                    .environment(\.locale, AppLocale.uiLocale)
                    .id(appLanguageRaw)
                    .modelContainer(container)
                    .onChange(of: appState.isInteractiveDemo) { _, isInteractive in
                        if !isInteractive {
                            interactiveDemoContainerBox.reset()
                        }
                    }
                    .overlay(alignment: .top) {
                        if modelBootstrap.usesFallback,
                           !storeFallbackNoticeDismissed,
                           let message = modelBootstrap.failureMessage {
                            LocalStoreFallbackBanner(
                                message: message
                            ) {
                                storeFallbackNoticeDismissed = true
                            }
                            .padding(.horizontal, OneDayMetrics.pageGutter)
                            .padding(.top, OneDayMetrics.spacingS)
                        }
                    }
            } else {
                LocalStoreUnavailableView(
                    message: modelBootstrap.failureMessage
                        ?? "本地记录暂时打不开：原来的记录没有删除。请先关闭 App 后重新打开。"
                )
                .environment(\.locale, AppLocale.uiLocale)
            }
    }
}

/// §237 P10 降级明示条：只说用户能理解和行动的
/// 话——记录没删、重启再试、本次内容不落盘；不
/// 把 SwiftData/迁移错误原文甩给用户。
private struct LocalStoreFallbackBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DesignTokens.danger)
                .accessibilityHidden(true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .regular))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(
                        width: OneDayMetrics.minTapTarget,
                        height: OneDayMetrics.minTapTarget
                    )
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("关闭提示")
        }
        .padding(OneDayMetrics.spacingM)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(
                cornerRadius: OneDayMetrics.containerCorner
            )
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: OneDayMetrics.containerCorner
            )
            .strokeBorder(DesignTokens.separator, lineWidth: 1)
        }
    }
}

/// §237 P10 最末降级页：原库与内存库都建不成时
/// 的唯一诚实出口，不进主界面、不假装记录可用。
private struct LocalStoreUnavailableView: View {
    let message: String

    var body: some View {
        ContentUnavailableView {
            Label(
                "本地记录暂时打不开",
                systemImage: "exclamationmark.triangle"
            )
        } description: {
            Text(message)
        }
        .background(DesignTokens.pageBackground)
    }
}

/// 把外观三档写进当前窗口。只改窗口，不改子控制器：
/// 写到抽屉的 UIHostingController 上会把它的页面清空，
/// 再叠上设置 sheet 被拆掉，看起来就是切个模式跳进
/// 一块空白抽屉。跟随系统用 .unspecified，状态栏和
/// 已经打开的设置页都跟着系统走，不再另挂
/// preferredColorScheme（nil 清不掉上一档深色）。
enum AppearanceWindowStyle {
    /// H1：强制覆盖只在用户显式选浅/深时生效。跟随系统
    /// 时不写任何窗口——从未写过的窗口保持系统继承；
    /// 只清掉此前显式选浅/深留下的旧强制值（切回系统
    /// 必须清，否则窗口会一直钉在旧档上）。此前每次
    /// 启动（initial: true）与每次变更都全量写一遍
    /// （含 .unspecified），是 App 级开关与系统外观
    /// 打架的写侧根源。
    static func apply(_ raw: String) {
        let style: UIUserInterfaceStyle
        switch AppearanceMode(rawValue: raw) {
        case .dark: style = .dark
        case .light: style = .light
        default: style = .unspecified
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if style == .unspecified {
                    // 跟随系统：只清旧强制值，不动未写过的窗口。
                    if window.overrideUserInterfaceStyle != .unspecified {
                        window.overrideUserInterfaceStyle = .unspecified
                    }
                } else {
                    window.overrideUserInterfaceStyle = style
                }
            }
        }
    }
}

/// 根切换：未连接只给连接页，连上才进五格。
/// 会话 cookie 可能已过期，总览页拉配置时由 AppState 自动重登兜底。
struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    /// 设备会话生命周期驱动（0.34.0）：前台＋已连接
    /// 才注册设备会话，退后台即断开（见 deviceHooks）
    @Environment(\.scenePhase) private var scenePhase
    /// 登录后会话对账触发闸：同键成功后不重复全量
    /// 拉；弱网失败不记账、下次触发重试；运行期新
    /// 触发合并成一次补跑（见 CoalescingTriggerGate）
    @State private var foregroundRefresh = GatewayBackgroundPolicy.ReturnGate()
    @State private var sessionReconcileGate =
        CoalescingTriggerGate()
    /// 外观三档：Picker 写同一 AppStorage 键。根层只观察
    /// 并交给窗口 overrideUserInterfaceStyle，不挂
    /// preferredColorScheme。
    @AppStorage("appearanceMode") private var appearanceModeRaw =
        AppearanceMode.system.rawValue
    /// 外观·聊天主题/形象大小（0.26.0）：根层只观察
    /// （body 里读一次挂上依赖）——任一键变更即重渲
    /// 整棵树，Palette 主题角色与各页档位在重渲中重
    /// 新求值，是主题/形象切换即时全 App 生效的机制
    /// 本体（值本身由 Palette/各组件各自消费）
    @AppStorage(AppearanceStorageKeys.avatarSize)
    private var avatarSizeRaw = AvatarSizeTier.medium.rawValue
    // 强调色/背景/圆角/文字大小（§503）：根层同样只
    // 观察（body 读一次挂依赖）。此前只观察主题与形象
    // 大小，漏了这四个键——改强调色等只重渲设置页本
    // 身，主页/聊天要等下一次导航才迟到读到新值（用
    // 户 2026-11-25 报「切换主页半天反应不过来」）。
    // 补齐后任一外观键变更即重渲整棵树，即时全 App 生效。
    @AppStorage(AppearanceStorageKeys.chatBubbleStyle)
    private var bubbleStyleRaw = ChatBubbleStyle.standard.rawValue
    @AppStorage(AppearanceStorageKeys.chatTextSize)
    private var chatTextSizeRaw = ChatTextSizeTier.system.rawValue

    private var workspaceIdentity: String {
        appState.isInteractiveDemo ? "demo" : appState.chatAccountID ?? "local"
    }

    var body: some View {
        _ = appearanceModeRaw
        _ = avatarSizeRaw
        _ = bubbleStyleRaw
        _ = chatTextSizeRaw
        return ZStack {
            switch appState.phase {
            case .needsConnection:
                ConnectView()
                    .transition(.opacity)
            case .keychainUnavailable:
                // Keychain 读不到不当登出（抄 HQ
                // unavailable 档）：不进登录页，
                // 回前台自动重读，按钮手动重试
                VStack(spacing: 14) {
                    ProgressView()
                    Text(L10n.string("正在恢复登录状态…"))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                    Button(L10n.string("重试")) {
                        appState.retryRestoreIfKeychainUnavailable()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
            case .connected:
                ContentView()
                    .id(workspaceIdentity)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if appState.isInteractiveDemo {
                            InteractiveDemoBanner {
                                Haptics.selection()
                                appState.exitInteractiveDemo()
                            }
                        }
                    }
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .pageSelectionMotion(appState.phase)
        .onChange(of: appearanceModeRaw, initial: true) { _, raw in
            AppearanceWindowStyle.apply(raw)
        }
        .tint(DesignTokens.accent)
        .background(DesignTokens.pageBackground)
        // 身份跟随：回前台／连通／冷启拉 SOUL 名＋头像仓
        // （有 identity-bridge 则跟 Hermes；无桥静默保本地）
        // willEnterForeground 阶段就拨号（抄 HQ），
        // 连接层按实际进入后台的次数去重。
        .onReceive(
            NotificationCenter.default.publisher(
                for: UIApplication.willEnterForegroundNotification)
        ) { _ in
            appState.retryRestoreIfKeychainUnavailable()
            appState.startGatewaySyncIfNeeded()
            appState.gatewaySync.enterForeground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            appState.retryRestoreIfKeychainUnavailable()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                appState.retryRestoreIfKeychainUnavailable()
                // 回前台：WS 重挂重读（hello 水位补帧），
                // 历史为准走既有对账
                appState.startGatewaySyncIfNeeded()
                appState.gatewaySync.enterForeground()
                // drain 挂连接层/App 生命周期（七件之4）：
                // 回前台即排空发件箱，不等聊天页 scenePhase
                appState.chatEngine.drainFromConnectionLayer()
                guard foregroundRefresh.takeReturn() else { return }
                Task {
                    await appState.runLifecycleOrchestrationPass(
                        trigger: "sceneActive",
                        modelContext: modelContext
                    ) {
                        await reconcileSessionsAfterConnectIfNeeded()
                    }
                }
            } else if newPhase == .background {
                foregroundRefresh.enterBackground()
                // 切后台：立即 flush 落盘 + WS grace 保连接
                ChatSaveCoalescer.shared.flushNow(
                    context: modelContext,
                    reason: "sceneBackground"
                )
                // 会话 cookie 刷回 Keychain（抄 HQ
                // persistForBackground）再进 grace
                appState.persistSessionCookiesForBackground()
                appState.gatewaySync.enterBackground()
            }
        }
        .onChange(of: appState.credentialsRecoveredEpoch) { _, _ in
            // 密码重登 / 换票成功：服务端可能已重建，立刻对账清幽灵旁聊
            Task { await reconcileSessionsAfterConnectIfNeeded() }
        }
        // App 级对账触发二：网络路径恢复/切换——离
        // 线期间无证据的未落定 run 即刻续对账（与回
        // 前台同一入口，信号只做触发器不预判成败）
        .onChange(of: appState.networkPathEpoch) { _, _ in
            Task {
                await appState.reconcileAllRunsAtAppLevel(
                    context: modelContext
                )
            }
        }
        // App 级对账触发三：后台哨兵见终态回铃——
        // 用户停在其他页面时 run 在服务端跑完，成
        // 品即刻落回本地（点进聊天页前已在）
        .onChange(of: appState.backgroundRunTerminalTick) { _, _ in
            Task {
                await appState.reconcileAllRunsAtAppLevel(
                    context: modelContext
                )
            }
        }
        .task(id: appState.phase == .connected ? workspaceIdentity : nil) {
            // 冷启 cache-first：本地 transcript 先挂、输入
            // 不阻塞；WS 同步后台握手补帧
            appState.startGatewaySyncIfNeeded()
            await appState.runLifecycleOrchestrationPass(
                trigger: "coldLaunch",
                modelContext: modelContext
            ) {
                await reconcileSessionsAfterConnectIfNeeded()
            }
        }
    }

    /// 大厂对账：连上同一服务器后，以 `/api/sessions` 名单为准，
    /// 清掉服务端已不存在的本机幽灵旁聊（数据目录重建后的典型口子）。
    private func reconcileSessionsAfterConnectIfNeeded() async {
        guard let initialKey = sessionReconcileKey() else { return }
        // 成功前不记账：闸只在整轮完整成功后落键；
        // 在飞期间的新触发（回前台/换票/冷启）合并
        // 成一次补跑，不再被在飞轮次吞掉
        var gate = sessionReconcileGate
        let shouldRun = gate.request(key: initialKey)
        sessionReconcileGate = gate
        guard shouldRun else { return }
        while true {
            let pass = await performSessionReconcilePass()
            var gate = sessionReconcileGate
            let next = gate.finishPass(
                success: pass.success, key: pass.key
            )
            sessionReconcileGate = gate
            switch next {
            case .done:
                return
            case .rerun:
                continue
            }
        }
    }

    private func sessionReconcileKey() -> String? {
        guard appState.phase == .connected,
              !appState.isDemo,
              let base = appState.config?.baseString
        else { return nil }
        return "\(base)#\(appState.accountGeneration)"
            + "#\(appState.credentialsRecoveredEpoch)"
    }

    /// 单轮对账：键以本轮实际状态为准回给闸记账，
    /// 补跑轮次不拿触发时的旧键冒充
    private func performSessionReconcilePass() async
        -> (key: String?, success: Bool)
    {
        guard let key = sessionReconcileKey() else {
            return (nil, false)
        }
        let generation = appState.accountGeneration
        // cookie 回装后直接拉名单；401 由 performAdmin
        // refresh 重试，不串 bootstrap 探钥链（整删）
        appState.restoreSessionCookiesFromKeychain()
        guard generation == appState.accountGeneration,
              !Task.isCancelled
        else { return (key, false) }
        let success = await appState.sessionLedger
            .reconcileAfterConnect(
                appState: appState,
                modelContext: modelContext
            )
        return (key, success)
    }
}

/// 运行时交互体验模式的独立内存 SwiftData 容器盒（懒创建、退出即销毁，绝不写入本机磁盘库）。
@MainActor
private final class InteractiveDemoContainerBox {
    private var cached: ModelContainer?

    var container: ModelContainer? {
        if let cached { return cached }
        let created = ChatModelContainerBootstrapFactory.make(isStoredInMemoryOnly: true).container
        if let created { DemoSeeder.seedIfNeeded(context: created.mainContext) }
        cached = created
        return created
    }

    func reset() {
        cached = nil
    }
}

/// Keep fast restores on the same background as the first interactive frame.
/// The delay controls only the status label, never the opening of the store.
private struct StartupPreparationView: View {
    @State private var showProgress = false
    var body: some View {
        DesignTokens.pageBackground
            .ignoresSafeArea()
            .overlay {
                if showProgress {
                    ProgressView(L10n.string("正在准备你的工作区…"))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.pageHint)
                        .tint(DesignTokens.accent)
                        .accessibilityIdentifier("startup.preparingWorkspace")
                }
            }
            .task {
                do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                showProgress = true
            }
    }
}

private struct InteractiveDemoBanner: View {
    let onConnectServer: () -> Void

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Image(systemName: "sparkles")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.accent)
                .accessibilityHidden(true)
            Text("体验模式 · 模拟数据不会写入本机")
                .font(.caption.weight(.medium))
                .foregroundStyle(DesignTokens.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: OneDayMetrics.spacingXS)
            Button(action: onConnectServer) {
                Text("连接服务器")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(DesignTokens.accent, in: Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("demo.exitToConnect")
        }
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .padding(.vertical, 7)
        .background(DesignTokens.pageBackground)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DesignTokens.separator)
                .frame(height: 0.5)
        }
    }
}
