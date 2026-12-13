import CoreTransferable
import NukeUI
import OneDayDesign
import OneDayCore
import Photos
import QuickLook
import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// 在照片选择器的临时文件仍有效时检查长度，避免完整加载超限视频。
struct ChatPickedMovie: Transferable, Sendable {
    let data: Data?
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { file in
            try read(from: file.file)
        }
    }

    static func read(from url: URL) throws -> ChatPickedMovie {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size <= UInt64(FileIntake.maxFileBytes) else { return Self(data: nil) }
        try file.seek(toOffset: 0)
        guard let data = try file.read(upToCount: Int(size)), data.count == size, size > 0
        else { throw CocoaError(.fileReadCorruptFile) }
        return Self(data: data)
    }
}

struct ChatView: View {
    // （0.4.5 删：onOpenServerSession／onSelectTab 两注
    // 入闭包——它们唯一的调用方是抽屉，抽屉已提到壳
    // 层并自带通道（DrawerView），本页不再需要）
    /// 中枢消息记录使用壳层的总览数据。
    var overviewStore: OverviewBridgeStore?

    init(overviewStore: OverviewBridgeStore? = nil) {
        self.overviewStore = overviewStore
    }
    /// 顶部身份按钮和系统通知共用中枢入口。
    @Namespace var hubZoomNamespace
    @State var showHub = false
    @State var showPendingApprovalSheet = false
    /// 云电脑全屏接管（实时流 / 免登直控）；对话卡与预览入口共用
    @State var activeCloudTakeover: CloudComputerTarget?
    @State var showContextMeterSheet = false
    @State var showCheckpointHistorySheet = false
    @State var showSessionExportSheet = false
    @State var showInteractivePreviewSheet = false
    /// 快开 sheet 单弹（2026-12-06 真机实证：顶栏两套工具条叠成一行
    /// 「完成 取消 完成 关闭」）。blurScaleSheet 是 overlay 实现，多个
    /// 布尔同时为 true 会叠卡、两套 NavigationStack 工具栏同行重叠；
    /// 系统 .sheet 单弹但 overlay 不单弹。开一个快开面即关其余——
    /// 快开面与审批面同属一族，一并收口。
    enum QuickSheetKind {
        case context, checkpoint, export, preview, approval
    }
    func presentQuickSheet(_ kind: QuickSheetKind) {
        showContextMeterSheet = kind == .context
        showCheckpointHistorySheet = kind == .checkpoint
        showSessionExportSheet = kind == .export
        showInteractivePreviewSheet = kind == .preview
        showPendingApprovalSheet = kind == .approval
    }
    @State var mentionRosterProfiles: [ProfileItem] = []
    @State var isLoadingMentionRoster = false
    /// pending_steer 已回队的 run 集（防终态状态多
    /// 次轮询重复回队）
    @StateObject var residentSubagents = ResidentSubagentStore.shared
    var visibleRunEntry: RunLedgerEntry? {
        guard let thread = currentThread, activeRunThreadID == nil || activeRunThreadID == thread.id else { return nil }
        if let token = activeRunUserEntryID, let id = UUID(uuidString: token) {
            guard let entry = appState.runLedger.entry(forUserEntryID: id), entry.threadID == thread.id.uuidString
            else { return nil }
            return entry
        }
        return appState.runLedger.entry(forThreadID: thread.id)
    }
    var activeRunApproval: RunApprovalPrompt? {
        guard let entry = visibleRunEntry, !entry.stopRequested else { return nil }
        return entry.pendingApprovals.first?.prompt
    }
    /// The account's ledger is the only copy. A withdrawal while the screen
    /// is hidden must not leave a view-local prompt behind.
    var visibleClarify: RunClarifyPrompt? {
        guard let entry = visibleRunEntry, !entry.stopRequested else { return nil }
        return entry.pendingClarify
    }
    @State private var vaultSelection: HermesVaultPresenter.Selection?

    private var vaultStoredID: String? {
        currentThread?.serverSessionID ?? (isCurrentMainThread ? appState.sessionLedger.mainServerSessionID : nil)
    }

    private var vaultBanner: AnyView? {
        let prompts = appState.gatewaySync.vaultPrompts
        guard let session = vaultStoredID else { return nil }
        if let request = prompts.current(session), let token = prompts.token(storedID: session) {
            return AnyView(HermesVaultBanner(request: request) {
                guard vaultStoredID == session,
                      prompts.isCurrent(token: token, request: request, storedID: session) else { return }
                Haptics.selection()
                vaultSelection = .init(id: token, request: request)
            })
        }
        guard let receipt = prompts.receipt(session) else { return nil }
        return AnyView(HermesVaultReceiptCard(receipt: receipt) { prompts.dismissReceipt(receipt) })
    }

    private var hasLiveRunDock: Bool {
        if activeRunApproval != nil || visibleClarify != nil { return true }
        guard let thread = currentThread, activeRunThreadID == nil || activeRunThreadID == thread.id else { return false }
        return (isStreaming || activeRunThreadID == thread.id) && !userFacingInteractiveCards.isEmpty
    }
    // （§449 退役：顶栏模型选择面开关 showModel-
    // Picker 与隐藏服务商待确认 pendingHideGroup
    // 随顶栏模型胶囊整件删除——模型入口唯一收中
    // 枢、隐藏服务商整套迁中枢选择面，见 Agent-
    // HubView 与 DESIGN §449.2）

    @Environment(AppState.self) var appState
    /// 锚点物化落盘口（§165）：store 刷新回调经它落盘
    /// （物化方 ApprovalAnchorMaterialization 用环境
    /// context，与 GoalEcho 物化同一落盘面）
    @Environment(\.modelContext) var modelContext
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    /// 字号档（0.43.0，A11Y-D1）：发送舱量测按档贯穿
    /// ——经 OneDayDesign 映射交给 ComposerBarLayout，
    /// 与文本视图自身 trait 档同源（量测≡排版）
    @Environment(\.dynamicTypeSize)
    var systemDynamicTypeSize
    /// §503 聊天文字大小档（外观页写、本页读）：未设
    /// ＝「跟随系统」
    @AppStorage(AppearanceStorageKeys.chatTextSize)
    var chatTextSizeRaw = ChatTextSizeTier.system.rawValue
    /// 聊天面生效字阶（§503 单源）：档位覆盖优先、
    /// 「跟随系统」恒等环境值。档位→DynamicType-
    /// Size 的映射单源在 ChatTextSizeTier.fixed-
    /// DynamicTypeSize（外观页文件）。本视图全部字阶消费点（量测喂入/
    /// 行高合成/行样式键/原生面 facets）同读本口，
    /// 量测≡排版不分叉；聊天根另以同值施 .dynamic-
    /// TypeSize 环境覆盖（见 nativeListSurface 挂载
    /// 点），SwiftUI 渲染与原生量测同源
    var dynamicTypeSize: DynamicTypeSize {
        let tier = ChatTextSizeTier(
            rawValue: chatTextSizeRaw
        ) ?? .system
        // 系统辅助字号需要足够的可读空间，显示与行高测量使用相同的字阶。
        return systemDynamicTypeSize.isAccessibilitySize
            ? systemDynamicTypeSize : (tier.fixedDynamicTypeSize ?? systemDynamicTypeSize)
    }
    /// 0.20.0 恢复链：本页自此观察前后台（此前全页无
    /// scenePhase 观察——切后台杀流后回前台无人对账，
    /// 是「显示无网络」误报的生命周期半侧定因）
    @Environment(\.scenePhase) var scenePhase
    /// R3（§295）：原生散文规格的拼装环境——全环
    /// 境值（颜色 resolve 与字号/字重档的同源读
    /// 口，与 SelectableInlineText 的 @Environ-
    /// ment(\.self) 同式）＋链接出口（原生文本委
    /// 托的 openURL 与托管形态同一环境动作）
    @Environment(\.self) var environment
    @Environment(\.openURL) var openURL
    @Query(ChatThreadQueries.recent(limit: 200)) var threads: [ChatThread]

    @State var currentThreadID: UUID?
    /// 输入框草稿独立状态容器（P0 流畅度根治）：
    /// 隔离高频输入状态，避免每次按键触发 11,000 行 ChatView.body 重绘与消息流 diff。
    @State var checkingBudget = false
    @State var budgetNotice: String?
    @State var composerStore = ChatComposerStore()
    /// 命令式读写代理（仅供 send/编辑/回调等非 body 路径访问）
    var input: String {
        get { composerStore.text }
        nonmutating set { composerStore.text = newValue }
    }

    /// 指令只能填入来源会话的草稿。保留已输入的内容，等用户确认后发送。
    private func insertCardChoice(_ text: String, in threadID: UUID?) {
        guard let threadID, currentThread?.id == threadID,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let draft = input
        input = draft + (draft.isEmpty || draft.hasSuffix("\n") ? "" : "\n") + text
        composerFocusHandle.focusAtEnd()
    }

    /// 语音输入控制器（0.36.6，§71）：端上识别、录音
    /// 条占住发送舱；文本经 onTextChange 回写 input
    @State var dictation = DictationController()
    /// 链接预览提供者（按 iMessage 通行做法）：检出输入文本
    /// 中第一个 URL、异步获取元数据、会话级缓存
    @State var linkPreviewProvider = LinkPreviewProvider()
    /// 本轮首个思考增量的到达时刻（0.5.1）：落盘
    /// reasoningSeconds 的计时起点（直播思考块已
    /// 随 §409 步 A 退役，呈现侧无读者，计时口径
    /// 保留待 S3 过程行）
    var reasoningStartedAt: Date? {
        get { liveTurnStore.reasoningStartedAt }
        nonmutating set { liveTurnStore.reasoningStartedAt = newValue }
    }
    /// §494→2026-12-02 换代：流式单一匀速平滑
    /// 队列（Core StreamingSmoothQueue）＋已发布
    /// 快照与代次——部件数组只管精确累积、出队匀
    /// 速归本队列单点裁定（旧发布门＋词级 reveal
    /// 双门串联整件退役，跳尾窗/skip 随之删除）

    @State private var didRepairHistoricalUserRows = false
    /// 聊天内核引擎（2 期）：泵/消费环/停止/恢复
    /// 唯一主人，AppState 持有、跨页面存活；本页
    /// 只读投影＋注入 Host 呈现叶子，不持有调度状态
    var engine: ChatEngine { appState.chatEngine }
    var sendTask: Task<Void, Never>? {
        get { engine.sendTask } nonmutating set { engine.sendTask = newValue }
    }
    var submitPumpThreads: Set<UUID> {
        get { engine.submitPumpThreads } nonmutating set { engine.submitPumpThreads = newValue }
    }
    var submitPumpTasks: [UUID: Task<Void, Never>] {
        get { engine.submitPumpTasks } nonmutating set { engine.submitPumpTasks = newValue }
    }
    var submitPumpGenerations: [UUID: UUID] {
        get { engine.submitPumpGenerations } nonmutating set { engine.submitPumpGenerations = newValue }
    }
    var submitPumpRecheckThreads: Set<UUID> {
        get { engine.submitPumpRecheckThreads } nonmutating set { engine.submitPumpRecheckThreads = newValue }
    }
    var consumeTask: Task<Void, Never>? {
        get { engine.consumeTask } nonmutating set { engine.consumeTask = newValue }
    }
    var pumpInFlightEntryIDs: Set<UUID> {
        get { engine.pumpInFlightEntryIDs } nonmutating set { engine.pumpInFlightEntryIDs = newValue }
    }
    @State var sendingLabelWakeEpoch = 0
    /// 宽限唤醒已武装条目集（闪屏节流）：同条只武
    /// 装一次，到期只敲一次 epoch——旧口径每次清标/
    /// 重投都新起一记唤醒，epoch 高频自增整页重算、
    /// 行戳翻转即闪。ChangeSet 只重建触碰行是第一
    /// 道闸，本集是唤醒源头节流
    @State var sendingLabelWakeArmed: Set<UUID> = []
    var sendDeliveryStartedAt: [UUID: Date] {
        get { engine.sendDeliveryStartedAt } nonmutating set { engine.sendDeliveryStartedAt = newValue }
    }
    var submitJobs: [UUID: SubmitJob] {
        get { engine.submitJobs } nonmutating set { engine.submitJobs = newValue }
    }
    /// 本轮 run 的状态机（0.31.0）：相位与终态证据的
    /// 单一出处（Core RunTurnStateMachine），驱动见
    /// reconcileRun。0.20.0 的切后台记账＋待
    /// 恢复账（内存版）就此退役——记账改走持久账本
    /// （AppState.runLedger），恢复不再靠「是否经历
    /// 过后台」分型：断线恒为结果未知、恒走对账
    var runMachine: RunTurnStateMachine {
        get { liveTurnStore.machine }
        nonmutating set { liveTurnStore.machine = newValue }
    }
    /// 正在驱动/对账的 run 所属线程（呈现状态只对它
    /// 有意义；切线程时旧轮在后台任务里继续落定）
    var activeRunUserEntryID: String? {
        get { engine.activeRunUserEntryID } nonmutating set { engine.activeRunUserEntryID = newValue }
    }
    var activeRunThreadID: UUID? {
        get { engine.activeRunThreadID } nonmutating set { engine.activeRunThreadID = newValue }
    }
    /// events 重挂的续传位（Last-Event-ID）
    var lastEventSeq: Int {
        get { liveTurnStore.lastEventSeq }
        nonmutating set { liveTurnStore.lastEventSeq = newValue }
    }
    /// 驱动在途标记（防 resume 与 send 双驱同一轮）
    var isDrivingRun: Bool {
        get { engine.isDrivingRun } nonmutating set { engine.isDrivingRun = newValue }
    }
    /// 驱动代次令牌：driveAcceptedTurn 的 defer 只
    /// 复位自己这一代的 isDrivingRun，旧驱动迟到收
    /// 尾不许清掉新驱动的在途标记
    var drivingRunToken: UUID? {
        get { engine.drivingRunToken } nonmutating set { engine.drivingRunToken = newValue }
    }
    /// 已落盘的半截条目 id（落定时整段替换的名单）
    @State var livePartialEntryIDs: [UUID] = []
    /// 终态事件携带的 output（transcript 滞后时的合
    /// 成落定兜底；failed 时是服务端说明原文）
    @State var terminalOutputHint: String?
    /// 终态状态回执（合成落定与失败文案的证据源）
    @State var terminalStatusHint: CanonicalTerminalHint?

    /// 外观·聊天主题/形象大小（0.26.0）：本页观察主题＋
    /// 覆盖键——主题/自定义色一变即重渲本页（气泡/强调重
    /// 新求值，见 nativeRowStyleKey 指纹）、形象档喂胶囊
    /// 头像与空态形象边长。键名单一出处＝Core
    /// AppearanceStorageKeys
    @AppStorage(AppearanceStorageKeys.chatTheme)
    var chatThemeID: String?
    @AppStorage(AppearanceStorageKeys.chatUserBubbleOverride)
    var userBubbleOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatAIBubbleOverride)
    var aiBubbleOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatBackgroundColorOverride)
    var bgColorOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatTextColorOverride)
    var textColorOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.chatAITextColorOverride)
    var aiTextColorOverrideRaw = -1
    @AppStorage(AppearanceStorageKeys.avatarSize)
    var avatarSizeRaw = AvatarSizeTier.medium.rawValue
    @AppStorage(AppearanceStorageKeys.chatBubbleStyle)
    var bubbleStyleRaw = ChatBubbleStyle.standard.rawValue
    @AppStorage(AppearanceStorageKeys.appearanceMode)
    var appearanceModeRaw = AppearanceMode.system.rawValue

    /// 当前形象档（脏值回中档，与 Appearance-
    /// Preferences 同口径）
    var avatarTier: AvatarSizeTier {
        AvatarSizeTier(rawValue: avatarSizeRaw) ?? .medium
    }

    @State var errorMessage: String?
    /// G-03（§389）：错误横幅的诊断详情与发生时
    /// 刻——技术原文（状态码/接口名/错误码）只许
    /// 随 HermesError.diagnosticDetail 进横幅的
    /// 「详情」展开，主文案恒人话；时刻由
    /// presentError 同点记下（字面赋值点由
    /// errorMessage 变化观察补记，见 bottomBar
    /// 组装口）
    @State var errorDetail: String?
    @State var errorOccurredAt: Date?
    @State var errorDetailExpanded = false
    /// 0.2.1：非错误提示条。§140 提示纪律起分档自消：
    /// 呈现状态与代号在 Core NoticePresentation，赋值
    /// 一律走 showNotice（中性 5s／重要 8s 自清）；错
    /// 误族走 errorMessage、常驻不动。发送失败机制
    /// 包（语义 5）起横幅只投影全局状况（凭据失效/
    /// 服务不可用）、无重发动作位——单条失败的呈
    /// 现与恢复全在条目行内（叹号）＋小提示，见
    /// presentSendFailure
    @State var noticePresentation = NoticePresentation()
    /// H3 系统 Undo：撤回类本地删除的撤销栈（只
    /// 在 ChatView 持有；挂到共享 ModelContext 上，
    /// 封顶 20 步）。
    @State private var chatUndoManager = UndoManager()
    @State var noticeDismissTask: Task<Void, Never>?
    /// §119 未配模型引导卡：「先等等」点过后本次不再
    /// 显示（判定本体在 Core ModelSetupGuidance，有
    /// 任何可用模型时永不出现、生产恒不误报）
    @State var modelSetupCardDismissed = false
    /// 空态个性化推荐「换一批」探索种子（递增即原地重排推荐卡片）
    @State var starterExplorationSeed = 0
    @State var consumedGoalTaskHandoffs = Set<UUID>()

    var showsModelSetupCard: Bool {
        currentThread == nil
            && !modelSetupCardDismissed
            && ModelSetupGuidance.needsSetup(
                gatewayModels: appState.availableModels,
                providerModelTotal: appState.providerModelTotal
            )
    }

    /// 未配模型引导卡（空态处）：去设置直达服务商
    /// 管理页（pendingSettingsRoute 现成通道）
    var modelSetupCard: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Text("还没配置模型")
                .font(.callout.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText)
            Text("先去加一家服务商、选好模型，回来就能聊。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
            HStack(spacing: OneDayMetrics.spacingM) {
                Button("先等等") {
                    modelSetupCardDismissed = true
                }
                .font(.callout)
                .foregroundStyle(DesignTokens.secondaryText)
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                Button("去设置") {
                    appState.router.pendingSettingsRoute = .models
                    appState.router.settingsSheetRequested = true
                }
                .font(.callout)
                .foregroundStyle(DesignTokens.accent)
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(OneDayMetrics.spacingSM)
        .odGroup()
    }
    // （0.4.5 迁出：抽屉开合/跟手/搜索/重命名/服务端会
    // 话组状态随抽屉本体迁往 DrawerView 与壳层
    // ContentView，见 §30）
    /// 消息区是否贴近底部：决定自动跟随滚动与「回到底部」钮
    @State var isNearBottom = true
    /// 发送贴底令牌（0.36.5，聊天审计 bug 1）：send()
    /// 的条目落盘且链接成功（条目确定留下）后递增，
    /// messageList 的 onChange 消费它执行贴底三步——
    /// send() 本体没有 ScrollViewProxy，滚动只能经
    /// 令牌通道回到列表作用域执行；链接失败回滚删条
    /// 目的分支不递增、不贴底
    @State var sendPinToken = 0
    @State var preparingSend: ChatEntry?
    /// （最后一条可见事实信号与最近可见集已于 §135
    /// 退役，发送空屏诊断 A 案：回底钮显隐改几何单
    /// 源派生，可见集只余 topVisibleEntryID 一职喂
    /// 滚动锚存取，见 messageList 的可见性回调注）
    /// 贴底单一所有者记账（§135）：一切贴底请求经
    /// scrollToBottom 单口裁决（同帧合并＋全局唯一
    /// 复贴），判定在 Core BottomStickCoordinator
    @State var stickCoordinator = BottomStickCoordinator()
    /// 落定状态机（键盘整包 R4；Core BottomSettle-
    /// Machine，五量事件源与转移在 Core 钉死）＋本
    /// 笔观察的协调者代号＋有界单发兜底任务。旧形
    /// 态 [120, 320, 640, 1100]ms 定时复核序列
    /// （症④的落定尾巴本体）整件退役；兜底任务是
    /// 评审口径留的口子——2 秒单发、只把当前读数
    /// 喂回同一判定、不循环、不自成机制（见 eva-
    /// luateSettleFallback）
    @State var settleMachine = BottomSettleMachine()
    /// §329 行状态账本：行内展开态（推理块/工具
    /// 卡/组）与审批详情四态的跨视图单源——托管
    /// cell 重建不丢、行高合成器同步可读（.abso-
    /// lute 回喂的前提，见 ChatRowStateLedger）
    @State var rowStateLedger = ChatRowStateLedger()
    /// §331 后台量测台（题 3 根治）：行高未就绪
    /// 时投单后台量测、回填后经发布代次重喂列表
    @State var rowMeasureDesk =
        ChatNativeRowMeasureDesk()
    /// 2026-11-20 卡顿修复包：行描述备忘——未变
    /// 行整行复用上趟描述（喂入层增量化，见
    /// ChatNativeRowDescriptorMemo）
    @State var nativeRowMemo =
        ChatNativeRowDescriptorMemo()
    /// §362（流畅度专项 S2）：行构建增量备忘——
    /// 未变行免 entryBase 全文哈希与 facet 扫描键
    /// 组装（见 ChatEntryRowBuildMemo）
    @State var rowBuildMemo =
        ChatEntryRowBuildMemo()
    /// §374（换引擎步骤 1/2）：增量喂入开关
    /// （Core ChatListIncrementalFeature，缺省开；
    /// 设置页实验区同键同源）与变更集追踪器——开
    /// 时逐趟产出变更集＋行值缓存并实际交付控制
    /// 器 applyChanges（步骤 2 转正；影子账对账
    /// 保留作过渡期交叉核验），关时本视图行为与
    /// 现行逐字一致（追踪器零调用、零状态、喂入
    /// 走旧路 apply 全量对账）
    @AppStorage(ChatListIncrementalFeature.defaultsKey)
    var chatListIncrementalEnabled = true
    @State var feedChangeTracker =
        ChatFeedChangeTracker()
    @State var settleGeneration: Int?
    @State var settleFallbackTask: Task<Void, Never>?
    /// 渲染计划缓存（§135 B 案）：按键（Core Chat-
    /// RenderPlanKey）命中即复用上轮的排序＋分隔＋
    /// 成组结果，无关状态写入不再全线程重算
    @State private var renderPlanCache = RenderPlanCache()
    /// 发送帧打点（§135 D 案）：本轮发送的起手时刻
    /// ——落盘→链接、首帧复核、发送→落定三段读数经
    /// ChatDiagTrace 留痕供真机复验对读数；无在飞
    /// 发送时为 nil、不留痕
    @State var sendFrameStartedAt: Date?
    /// 发送帧首帧复核读数是否已留痕（每轮只记一笔）
    @State var sendFrameRestickLogged = false
    /// 最近一次实测距底（0.36.13，修法 1 落定复贴）：
    /// 与 isNearBottom 同出 onScrollGeometryChange
    /// 一路——迟滞判定消费它之外，原始读数另存一份
    /// 喂贴底后的复核（仍 >7pt 才补贴，§176 阈值
    /// 24 → 7 收紧，Core BottomSettle 钉死）
    /// §199：原始读数改存 BottomDistanceRecorder 引
    /// 用匣（见文件头注），不再走 @State 逐帧回写
    @State var bottomDistanceRecorder =
        BottomDistanceRecorder()
    /// 离底未读计数（0.41.0 收口批，台账 H 节正修）：
    /// Core AwayUnreadCounter 记账——条目变化与可见
    /// 集变化两路喂 ingest（见 messageList 两处
    /// onChange）、发送走 noteOwnSend、切线程 resetAll；
    /// 呈现只读 count/displayText（回底钮角标）
    @State var awayUnread = AwayUnreadCounter()
    /// （回底钮落位三轮沿革见 §124：发送区 frame 发
    /// 布链（§121）与宿主安全区推算（0.47.1）均已退
    /// 役——钮现居发送区布局流内（bottomBar 输入舱
    /// 上方一行），无跨树状态、无几何推算）

    /// 计数口径的「在底」事实：与回底钮显隐同一政策
    /// 派生（BottomFollowPolicy）——钮不显即在底，两
    /// 处判定永不分叉
    var isAtBottomForUnread: Bool {
        !BottomFollowPolicy.showsScrollToBottomButton(
            isNearBottom: isNearBottom
        )
    }

    /// 回底钮显隐（单一出处：bottomBar 钮行的存在与
    /// 未读计数的「在底」事实共用同一派生，不许两处
    /// 各算一遍分叉）——无现线程恒不显；政策本体在
    /// Core BottomFollowPolicy
    var showsBackToBottomButton: Bool {
        currentThread != nil
            && BottomFollowPolicy.showsScrollToBottomButton(
                isNearBottom: isNearBottom
            )
    }

    /// 未读计数喂入（条目/可见集两路共用一处，口径不
    /// 分叉）：当前线程有序条目 id 全表＋在底事实
    func feedAwayUnread() {
        awayUnread.ingest(
            entryIDs: currentThread?.sortedEntries.map(\.id) ?? [],
            isAtBottom: isAtBottomForUnread
        )
    }
    /// 演示模式自动开流只跑一次（演示态展示流式效果用）
    @State var demoStreamStarted = false
    /// 0.2.1 附件与键盘：待发附件、三种选择器开关、输入焦点
    @State var attachments: [PendingAttachment] = []
    @State var attachmentIntakeVersion = UUID()
    @State var pendingAttachmentLoads = 0
    func invalidateAttachmentIntake() {
        attachmentIntakeVersion = UUID()
        pendingAttachmentLoads = 0
    }
    private func loadForDraft(_ action: @escaping @MainActor () async -> Void) {
        let version = attachmentIntakeVersion
        let owner = appState.accountGeneration
        let id = currentThreadID
        pendingAttachmentLoads += 1
        Task { @MainActor in
            defer {
                if version == attachmentIntakeVersion { pendingAttachmentLoads -= 1 }
            }
            guard version == attachmentIntakeVersion, id == currentThreadID,
                  owner == appState.accountGeneration else { return }
            await action()
        }
    }
    private var attachmentOwner: String {
        [appState.accountGeneration.uuidString, currentThreadID?.uuidString ?? "",
         attachmentIntakeVersion.uuidString].joined(separator: "/")
    }
    /// 基础止血包（P4）：待发附件按线程分格暂存——
    /// attachments 只持当前线程的工作集，切线程时整
    /// 格存回/取出（Core ThreadBoundStash），附件不
    /// 许再跟着人串到别的会话里呈现或被发送
    @State var attachmentStash =
        ThreadBoundStash<[PendingAttachment]>()
    /// 落地态（当前无线程）附件格的固定键：落地页选
    /// 的附件不属任何会话，用本键单独收纳、回到落地
    /// 态时原样恢复，不与任何真线程 id 相撞
    static let landingAttachmentStashID =
        UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    /// 基础止血包（P1）：上传失败轮次的文件载荷暂存
    /// （条目 id → 载荷）——失败条目点重发时补传这批
    /// 文件；同一次运行内的快速通道，进程级持久真
    /// 源是 §237 的磁盘暂存（stagedSendStore）——本
    /// 格未命中时按条目 id 回磁盘重建，进程被杀后
    /// 重发不许退化成纯文本（条目已落盘的远端路径
    /// 在场时优先走路径、两格都不经）
    @State var failedFilePayloads:
        [UUID: [(name: String, data: Data)]] = [:]
    /// §407（预排版步骤 1·预定高）：本会话亲手发
    /// 出的条目 id 集（send/编辑重发两处登记）——
    /// nativeEntryRow 对集内用户行在入列首趟就地
    /// 同步量测（measureNow），入列即确定终态高、
    /// 不走「兜底 120→后台回填换高」的临界路；
    /// 历史行不入集（冷开长会话全表同步量测会把
    /// 成本压回主线程、正是量测台要避的）。集随
    /// 视图生命周期、量级＝本会话发送数
    @State var sessionSentEntryIDs:
        Set<UUID> = []
    /// §237（基础正解批 P1）：待发文件载荷的持久暂
    /// 存口——发送起手即按条目 id 落盘（文件名＋字节
    /// ＋清单原子换入），失败/待发重发时凭条目 id 重
    /// 建；上传全成并写回远端路径后删除
    private static let sharedStagedSendStore = StagedSendAttachmentStore.defaultStore()
    var stagedSendStore: StagedSendAttachmentStore { Self.sharedStagedSendStore }
    /// 发送失败机制包：退避/等待门唤醒钟——退避只
    /// 有闸没有钟是弱环 B3（到点靠偶然触发），本钟
    /// 由提交泵在判退避/停泊时排下、到期踢泵续发。
    /// 按线程分槽（同线程只留最早一记）：旧单槽全
    /// 局只记一记，多会话同时停泊时其余线程的钟被
    /// 丢弃、无限「等待发送」
    var outboxWakeTasks: [UUID: Task<Void, Never>] {
        get { engine.outboxWakeTasks } nonmutating set { engine.outboxWakeTasks = newValue }
    }
    var outboxWakeAts: [UUID: Date] {
        get { engine.outboxWakeAts } nonmutating set { engine.outboxWakeAts = newValue }
    }
    /// 发送失败机制包：App 启动排空发件箱的一次性
    /// 标记——触发源正确集合（语义 4）里「进/切线
    /// 程」只许对账、不许触发提交轴重投，drain 只
    /// 在启动首拍与回前台/网络恢复走
    @State var launchDrainedThreadIDs: Set<UUID> = []
    @State var outgoingFileUploads: [UUID: OutgoingFileUpload] = [:]
    /// 修法 A：乐观附件快照——发送时立即缓存附件数据
    /// 到本地字典，绕过 SwiftData 刷新竞态，保证附件
    /// 立即显示；发送完成（状态变为 .delivered）后清
    /// 除快照，恢复使用持久化数据
    @State var optimisticAttachments: [UUID: [Data]] = [:]
    /// 聊天可靠性包：发送准备失败被保留的待发条目，
    /// 其附件在同一次运行内按条目 id 暂存供点按重
    /// 发；§237 起发送起手已同步落磁盘暂存，进程重
    /// 启后本格为空时由 resendPending 回磁盘重建文
    /// 件载荷（图片仍走条目本体落盘数据），不再退
    /// 化为纯文本
    @State var pendingResendAttachments:
        [UUID: [PendingAttachment]] = [:]
    // 0.36.23 起选图多选（用户 03:02 点题）：绑数
    // 组、一次可选多张；旧单 PhotosPickerItem 绑定
    // 天然单选，数据侧 attachments 本就支持多个
    @State var photoItems: [PhotosPickerItem] = []
    @State var showPhotoPicker = false
    @State var showCamera = false
    // §147 附件面板改版：「+」改开底部附件面板
    // sheet（旧浮窗小卡 Menu 退役）；视频走独立
    // PhotosUI 选图器（视频过滤、与图片选图器分开
    // 两套绑定，互不串扰）
    @State var showAttachPanel = false
    /// §317：面板行动作的收起后接力槽——afterAttach-
    /// PanelDismiss 只登记、sheet 的 onDismiss（收起
    /// 真完成信号）才执行（废 §147 固定 450ms 睡眠
    /// 竞速，见 afterAttachPanelDismiss 注）
    @State var attachPanelPendingAction:
        (() -> Void)?
    /// 附件面板窗口级呈现宿主（2026-12-05 层级修复
    /// 线）：覆盖层改托管独立窗口、罩全屏含底栏（定
    /// 因与口径见 AttachmentPanelView 的 Attach-
    /// mentPanelWindowHost 头注）；本页首现时安装、
    /// 呈现边沿开窗触摸、收起真完成点先关窗触摸再
    /// 走原 onDismiss 两件事
    @State private var attachPanelWindowHost =
        AttachmentPanelWindowHost()
    /// §317：文件选择器状态旗——与相机行 showCamera
    /// 同制，DocumentPickerView（representable）经
    /// fullScreenCover 由框架排队呈现（命令式文件桥
    /// 退役，见 DocumentPickerView 头注）
    @State var showDocumentPicker = false
    // §303（A-08 收口）：面板定高改走呈现控制器
    // custom detent 单源求解（见 sheet 本体注），
    // §152 的内容实测高状态与 §154 的宿主真高回
    // 写随量测回路一并退役、本页不再持有任何面
    // 板高度状态
    // §186（2026-11-12，承载换代）：输入舱顶→窗口底
    // 距离的实测回报（ComposerGuideHost 在布局拍回
    // 写）——消息列表底 contentMargins ＝本值＋
    // spacingS（§176 单点边距的现行落点，见列表侧
    // 注）。首报到达前以 168 兜底（现行形态静止总量
    // 的同档近似：坞 83＋舱高约 77＋边距 8），host
    // 首个布局拍即以实测覆盖、不留陈值
    /// 键盘几何单一快照（键盘整包 R1，2026-11-13；
    /// 值类型在 Core KeyboardGeometrySnapshot）：
    /// 列表底留位与坞显隐自此只读本快照——键盘顶
    /// 与动画参数由键盘通知在事件拍直写（见 mes-
    /// sageList 的 WillChangeFrame 订阅），栈高/坞
    /// 顶由 ComposerGuideHost 的离散回报喂入，窗
    /// 口高随本页根几何同步。种子（874/791/105）
    /// 与 composerBottomSpace 的 168 同纪律：本机
    /// 型同档近似、首个布局拍即被实测覆盖。
    /// composerBottomSpace 自此降级：只余 A3 流式
    /// 跟随的结算拍触发与诊断读数两职，不再进留
    /// 位公式（D2：回报链退出控制环）
    @State var kbSnapshot = KeyboardGeometrySnapshot(
        windowHeight: 874, dockTopInWindow: 791,
        pocketHeight: 105
    )
    /// R1（修正）：键盘帧更新包的收件槽——由当前
    /// 在场面的控制器（唯一解析点）在键盘事件拍
    /// 直写（帧顶已转窗口坐标），本页 onChange
    /// 以其动画参数原值整包写进快照（见 body 根的
    /// onChange(kbFrameUpdate)）。解析点按面收口：
    /// 旧面/gen3 面＝ComposerGuideHost 控制器，
    /// 原生面＝ChatRootViewController（§302 同源
    /// 收口）——三面互斥在场、同一时刻只有一个解
    /// 析点在写，快照本体恒一份。首版由本页 .onRe-
    /// ceive 自行解析通知：屏幕坐标原值与快照窗口
    /// 坐标不重合、锚恒偏——解析自此不归本页
    @State var kbFrameUpdate: KeyboardFrameUpdate?
    /// §195：窗口顶安全区回落值（62pt，本机型不变量）——只在首拍前
    /// 顶簇底缘未量得时用（nativeFedTopInset 回落口径：本值＋顶簇实高）。
    /// 本值全仓只读、从无回写：§195 旧注称 ComposerGuideHost 布局拍回写
    /// 已失实（全仓无写点、无绑定透传；同页 topBarHeight 有 TopBarGuideHost
    /// 活回写，本值没有）。将来要接实测时改回 @State＋接回写，勿改字面量。
    static let windowTopSafeInset: CGFloat = 62
    /// §195：顶簇实高（TopBarGuideHost 回写；种子
    /// 60＝顶栏单行高、进展胶囊出现/消失随实测跟进）
    @State var topBarHeight: CGFloat = 60
    /// 顶部边缘效果的注册高度，由侧栏按钮行回报。
    @State var topBandHeight: CGFloat = 0
    /// §321：顶簇底缘窗口坐标（TopBarGuideHost 以
    /// 活帧 convert 回写；种子 0＝未量得，新面顶
    /// inset 喂入未量得时回落 §195 相加口径、量得
    /// 后认本值单源——列表顶留位与顶簇真实底边
    /// 由构造恒等，不再靠两个独立种子数相加对齐）
    @State var topClusterBottomInWindow: CGFloat = 0
    @State var videoItems: [PhotosPickerItem] = []
    @State var showVideoPicker = false
    // 文件选择自 0.36.31 起走 UIKit 桥 Document-
    // PickerBridge 命令式呈现，不再有 SwiftUI 呈现
    // 状态（旧 showFileImporter 随 .fileImporter
    // 一并退役，见 attachButton「选文件」项）
    /// 0.2.8 拆桥（DESIGN-V4 §12）：焦点不再经 @FocusState
    /// 把关——本状态只是 delegate 回调的观察回写（当前无
    /// 视图据它分支，留作事实通道）；程序化收起/聚焦经
    /// composerFocusHandle 直达文本视图本体
    @State var composerFocusHandle = ComposerFocusHandle()
    /// §213：聊天列表 UIScrollView 本体的交接句柄
    /// （与 composerFocusHandle 同式被动登记匣）：
    /// 列表内容栈的登记锚上行登记本体，两宿主据此
    /// 把滚动边缘效果注册到各自覆盖容器（见
    /// ScrollEdgeRegistration）
    @State var listScrollHandle = ChatListScrollViewHandle()
    @State var nativeHandle = ChatNativeListHandle()

    /// 当前面命令分发（§291 收口；§374.9 步骤 6
    /// 再收口）：旧承载退役后在场面恒为原生面——跟
    /// 随/落定/锚恢复链只经本组分发器下达原生句柄，
    /// 链本体不为承载再分叉（分发器壳保留、调用点
    /// 不动）
    func surfaceScrollToBottom(animated: Bool) {
        nativeHandle.scrollToBottom(animated: animated)
    }

    func surfaceScrollToEntry(
        _ id: UUID, animated: Bool
    ) {
        nativeHandle.scrollToEntry(id, animated: animated)
    }

    /// 搜索落点分发（台账 150）：原生面收敛式落
    /// 点（多次重滚＋漂移容差）
    func surfaceFocusEntry(_ id: UUID) {
        nativeHandle.focusEntry(id)
    }
    /// §503：流式呈现与打字渐显两开关退役（原
    /// §247 回滚口/§494 读口）——呈现定死常开：
    /// 直播行恒走块级增量、入场计划恒启渐显（仍
    /// 服从 Reduce Motion 恒压过）；两键存量值惰
    /// 性不读（Core 侧 ChatStreamingFeature 已删、
    /// 打字动画开关枚举已整删、存量键惰性不读）
    /// 反应浮排开关（DESIGN §343；Core ChatReactions-
    /// FloatingBarFeature 单一事实源，缺省开）：设置
    /// →外观→回复呈现写、本页 messageMenu 读；关＝
    /// 长按回 0.50.80 系统菜单子菜单形态
    @AppStorage(ChatReactionsFloatingBarFeature.defaultsKey)
    var floatingBarEnabled = true
    /// AI 反应开关（DESIGN §432；Core ChatReactions-
    /// AISelfFeature 单一事实源，缺省开）：设置→外
    /// 观→回复呈现写、本页角标判定读；关＝角标只在
    /// 本机隐藏（数据不删、重开全量回来）。翻转经
    /// nativeRowStyleKey 折入行修订，行高预留同步
    /// 失效重算（快照侧同读本键，见 ChatEntry-
    /// HeightSnapshot.aiSelfReactionsEnabled）
    @AppStorage(ChatReactionsAISelfFeature.defaultsKey)
    var aiSelfReactionsEnabled = true
    /// 反应浮排会话（一次长按一份；nil＝无浮排）
    @State var reactionBarSession: ReactionBarSession?
    /// §471 浮排动画三段状态（参数全走 Reaction-
    /// BarMotion＝Exyte 原文）：背景／快照／药丸卡
    /// 分别驱动入场，收起逆序；dismissing 防收起
    /// 途中重入（点按连发不双摘会话）
    @State var reactionBarBgShown = false
    @State var reactionBarSnapshotShown = false
    @State var reactionBarChromeShown = false
    @State var reactionBarDismissing = false
    @State var streamSettleMap = StreamingSettleMap()
    /// P2：对话内查找独立控制器（取代原 6 个零散 @State 查找字段）
    @State var findController = ChatFindController()
    /// §503：查找栏自己的焦点句柄（打开即聚焦、键盘升起）
    /// 锚点点亮的条目 id（§165）：点达锚定行时置位，
    /// 行底色以 DesignTokens.cardSurface 点亮、2.5 秒后清
    /// （沿 §123 枢纽聚焦同手法）；消费锚点请求的
    /// Task 持有清零，不叠加多行点亮
    @State var anchorHighlightEntryID: UUID?
    /// 台账 161：搜索落点窗口猎取的在飞令牌——新猎
    /// 取置新令牌、旧猎取据令牌作废（与线程切换守
    /// 卫叠用，防迟到的窗口落进别的线程）
    @State var searchHuntToken: ChatFocusRequest?
    /// 台账 148：NEW 未读分界线的水位店与本次观看
    /// 的定格锚——打开线程时以水位解析一次锚（见
    /// refreshUnreadAnchor）、随即推进水位，锚在
    /// 本次观看内不动、新消息到达不移位
    @State var readMarkStore = ThreadReadMarkStore()
    /// 图片和助手文件牌依赖服务端目录回读结果。
    /// 读取共享可观察 Store，让回读完成后原生消息行重新装配。
    @State var fileMetadataStore = FileMetadataStore.shared
    @State var deliveryStore = DeliveryStore.shared
    @State var unreadAnchorEntryID: UUID?
    /// 0.4.0（§3.4）：服务端会话导入进行中的 id（防重复
    /// 触发并发导入同一条会话）
    @State var importRequestID = UUID()
    @State var importingSessionID: String?
    /// §237（基础正解批 P6）：分页导入已落盘条数——
    /// 等待卡据实显示（第一页落盘后即从首屏切换走、
    /// 本数只在首屏前短暂在场），不许整表载入后才
    /// 有第一个数字
    @State var importingLoadedCount: Int?
    /// 基础止血包（P6）：导入失败的重试上下文（会话
    /// id＋频道出处）——输入舱上方留一条重试行，点按
    /// 以原出处重走导入；导入成功/发起新导入/用户关
    /// 掉即清
    @State var importRetryContext:
        (sessionID: String, channelID: String?)?
    /// §331（根治版包 2）：历史回补/种子同步的在飞
    /// 任务登记（按线程 id）——同线程同时只许一轮，
    /// 调度入口先查登记再起任务，落定自动注销
    @State var historyBackfillTasks:
        [UUID: Task<Void, Never>] = [:]
    @State var seedSyncTasks:
        [UUID: Task<Void, Never>] = [:]
    /// 轻量增量尾对账任务与节流时间戳（防同线程并发/高频重复拉取）
    @State var tailSyncTasks:
        [UUID: Task<Void, Never>] = [:]
    @State var lastTailSyncAt: [UUID: Date] = [:]
    /// （showSessionInfo 已于 0.20.0 第五条随会话名次
    /// 行一并拆除：聊天页不再有会话详情入口，管理页
    /// ServerSessionRow 承接）
    /// 0.4.1：长按「回复」待发送的引用（值快照，不持
    /// SwiftData 对象）；发送/取消/切换线程时清除
    @State var pendingQuote: MessageQuote?
    /// 0.7.0（M4 分流动作）：「在旁聊里接着问」的引用种子
    /// 暂存——新建旁聊的线程切换会触发 onChange 清引用，
    /// 种子经此暂存一道、切换落定后转入 pendingQuote
    @State var pendingForkQuote: MessageQuote?
    /// 0.7.0：当前待发送引用是否为分流种子（引用条文案分流）
    @State var pendingQuoteIsFork = false
    /// D3（DESIGN §352）：编辑已发消息的武装态——只
    /// 钉目标条目 id＋服务端行 id；target 起条目名
    /// 单在发送时刻按 sortedEntries 现算（Rewind-
    /// TurnSlicing 单点切分），不在此持名单防过期
    @State var editSentTarget: EditSentTarget?
    /// §414（修复包一·路三）：未发送条目原位编辑的
    /// 武装目标——editUnsentEntry 只装载发送舱并记
    /// 目标 id、不删原条目；send() 在目标所在线程
    /// 发送时把新内容写回原条目本体再走发件箱重
    /// 发口（performUnsentEditSend）
    @State var unsentEditTargetID: UUID?
    /// 武装时文件面是否由发送舱完整代表：文件载
    /// 荷可回载（或条目本无远端文件）为 true；文
    /// 件已上传、载荷不在本机而远端路径在场时为
    /// false——该形态下文件面不归编辑管辖、远端
    /// 路径原样保留
    @State var unsentEditFilesRepresented = false
    @State var unsentEditFileIDs: [UUID] = []
    /// D3 破坏性确认的待发稿快照：非末轮编辑点发送
    /// 时暂存——确认期间发送舱原样不动，确认后经
    /// performEditSend 发出、取消即弃
    @State var pendingEditSend: EditSendDraft?
    /// D3/D2 乐观隐藏集（仅显示层，renderPlan 消
    /// 费）：rewind 在飞期间 target 起条目（D3）/
    /// 本轮助手段（D2）不呈现，存储一字不动；成→
    /// 真删后清空、败→直接清空全复原
    @State var rewindHiddenEntryIDs: Set<UUID> = []
    /// D3/D2 的 rewind 驱动任务（发送管线另管
    /// sendTask，本任务只辖 rewind 段与回滚）
    @State var rewindTask: Task<Void, Never>?
    /// §208：动态讨论的待发送引用（FeedPostQuote 值
    /// 快照）——与 pendingQuote 共用发送舱同一引用
    /// 槽位：至多一个在场，后入覆盖先入。同守引用
    /// 生命周期：发送/点 ✕/切换线程即清，永不落盘、
    /// 不进草稿账。
    /// §210 改挂：真身在 AppState.pendingFeedQuotes-
    /// ByThread 按线程寻址，本处只是当前线程的派生
    /// 读写视图（读写点全数沿用：槽位呈现/✕/begin-
    /// Reply 挤掉/send 快照与失败回滚）——状态不再
    /// 是视图本地 @State，视图重建/重现不丢、切线
    /// 程由 onChange 按离开线程定点作废（见该处）
    var pendingFeedQuote: FeedPostQuote? {
        get {
            currentThreadID.flatMap {
                appState.pendingQuotes.feedQuotesByThread[$0]
            }
        }
        nonmutating set {
            guard let currentThreadID else { return }
            if let newValue {
                appState.pendingQuotes.feedQuotesByThread[currentThreadID] =
                    newValue
            } else {
                appState.pendingQuotes.feedQuotesByThread
                    .removeValue(forKey: currentThreadID)
            }
        }
    }
    /// §219：点子／文件待发引用（SourceQuote 统一载
    /// 荷的 .idea／.file 两族）——与 pendingFeedQuote
    /// 同型：真身在 AppState.pendingSourceQuotesBy-
    /// Thread 按线程寻址，本处是当前线程的派生读写
    /// 视图（槽位呈现/✕/beginReply 挤掉/send 快照与
    /// 失败回滚读写点沿用）。与消息引用、动态引用
    /// 共用发送舱同一槽位：至多一个在场、后入覆盖
    /// （跨族覆盖经两处呈现侧收口函数交叉清理两表
    /// 兑现，见 applyPendingFeedQuoteIfNeeded 与
    /// applyPendingSourceQuoteIfNeeded）
    var pendingSourceQuote: SourceQuote? {
        get {
            currentThreadID.flatMap {
                appState.pendingQuotes.sourceQuotesByThread[$0]
            }
        }
        nonmutating set {
            guard let currentThreadID else { return }
            if let newValue {
                appState.pendingQuotes.sourceQuotesByThread[currentThreadID] =
                    newValue
            } else {
                appState.pendingQuotes.sourceQuotesByThread
                    .removeValue(forKey: currentThreadID)
            }
        }
    }
    /// 0.7.0（M1 轻保活）：列表首个可见条目 id（滚动锚
    /// 记录用，由 onScrollTargetVisibilityChange 回写）
    @State var topVisibleEntryID: UUID?
    /// 0.4.1：长按「选择」的纯文本 sheet 载荷
    @State var selectionPayload: SelectionPayload?
    /// §330：原生面 UIKit 行菜单「分享」的分享单
    /// 状态口（见 MessageSharePayload）
    @State var messageSharePayload: MessageSharePayload?
    /// §152 的选区在场记账已迁 ChatRowStateLedger
    /// （141/142 根治：选区永不进 @State/行修订，
    /// 见 noteTextSelection 与账本注）
    /// 0.8.0（P1 富内容）：图片全屏查看与文件 QuickLook
    /// 预览的呈现载荷；流式工具卡列（累积完成即入列、
    /// 本轮收尾落盘，见 reconcileRun）
    @State var imageViewerSession: ImageViewerSession?
    /// 单图快看（Stringers B32 变形查看器）：单图点按走它，多图仍走图库会话
    @State private var imageZoomItem: ImageZoomItem?
    /// 快看变形进度（0→1）：根内容据此同步模糊＋后退（参考背景 blur 14·pc／scale 1−0.07·pc）
    @State private var imageZoomProgress: CGFloat = 0
    /// §125：文件牌点开统一进中间页（FileOpenView
    /// sheet），旧「点牌直达 QL（filePreviewItem）/
    /// 不可预览直落分享单（fileShareItem）」两件套呈
    /// 现状态退役——分享单改由中间页内的动作触发
    @State var fileOpenTarget: FileOpenTarget?
    /// §452.6：聊天侧 QuickLook 直达呈示项
    @State var chatQuickLookItem: ChatQuickLookItem?
    /// §452.6：聊天侧兜底页呈示目标
    @State var chatFallbackTarget: FileOpenTarget?
    /// 直播轮的唯一容器（2026-12-05 有序部件重构）：
    /// 一轮一有序部件数组＋已发布正文快照，全部在
    /// `ChatLiveTurnStore` 里；旧段装配/工具卡数组/
    /// 落定序标记三本账整类退役
    var liveTurnStore: ChatLiveTurnStore {
        get { engine.foregroundStore }
        nonmutating set { engine.foregroundStore = newValue }
    }

    var processVisibility: ChatProcessVisibility {
        appState.isDemo ? ChatProcessVisibility(showReasoning: true) : appState.chatProcessVisibility
    }

    var ownsLiveRows: Bool {
        engine.ownsPresentation(threadID: currentThreadID)
    }
    /// 上屏高度桶（P2-4）：每次发布只把桶号算一遍，
    /// 桶变才抬行修订；-1＝尚无发布（首包必抬）
    @State var livePublishedBucket = -1
    @State var resumingQueues = Set<UUID>()

    /// 直播口径的「现在」：整轮同源，行耗时与相位都读它
    static var liveNow: TimeInterval {
        Date().timeIntervalSinceReferenceDate
    }

    /// 0.2.7：发送舱玻璃直接施加在行本体上，0.2.4–0.2.6 的
    /// GlassEffectContainer＋union 撤销（§11：容器在新承载
    /// 下不再承担布局，且 Session 219 忌玻璃叠玻璃）
    /// 发送舱实测高（0.3.5，§20）：由卡层（composer-
    /// Card，0.36.19 前为 composerRow）的 onGeometry-
    /// Change 在布局周期内回写，只喂玻璃圆角的连续半
    /// 径函数（ComposerLayout.cornerRadius）。0.36.19
    /// 起量整卡高（引用块并入后计入舱高）
    /// 0.2.6–0.3.4 的离散形态状态 composerMultiline 已
    /// 撤销——它由 Layout 内异步回写、滞后布局一拍，是
    /// 0.3.4 真机回车重影的定因（见 §20.1）
    @State var composerCapsuleHeight: CGFloat = 46
    // （0.6.1 删残：composerBarHeight 随底缘 E11 带删
    // 除失去唯一消费者——它当年由 bottomBar 实测回写
    // 只喂带长计算，带删后状态与回写一并撤）
    // （0.3.8 删残：tabBarZone 本地副本随抽屉钉底删除——
    // 它唯一的用途是抽屉面板底部占位，第 22 条已废）

    /// 当前线程（0.27.0 硬化）：只认 currentThreadID
    /// 精确命中（Core CurrentThreadResolution）——旧
    /// 「失配静默回落最近活跃线程」就此删除：显示与
    /// 发送落点不许悄悄换到另一条线程，失配即空态、
    /// 发送在 ensureThread 处显式报错
    var currentThread: ChatThread? {
        guard let currentThreadID else { return nil }
        return threadByLocalID(currentThreadID)
    }

    func threadByLocalID(_ id: UUID) -> ChatThread? {
        if let recent = threads.first(where: { $0.id == id }) { return recent }
        var query = FetchDescriptor<ChatThread>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        return try? modelContext.fetch(query).first
    }

    /// 0.7.0：当前线程是否钦定主线——回告卡入线判定
    /// （判定纯函数在 Core；0.7.0 起同用此口径的标题行
    /// 「旁聊」标识已于 0.19.0 随用户点名删除）
    var isCurrentMainThread: Bool {
        guard let thread = currentThread,
              let mainID = appState.sessionLedger.mainThreadID else { return false }
        return SideChatClassifier.zone(localThreadID: thread.id, mainThreadID: mainID) == .main
    }

    /// 在飞判定单源（2026-12-12 先生亲审④）：
    /// 旧在飞文本变量只赋空/nil 却被停止路径当半截
    /// 正文读、已见字消失，整删；在飞只认轮身份
    /// （activeRunThreadID）与驱动旗（isDrivingRun，
    /// 演示流/消费环），正文真值在 liveTurnStore
    var isStreaming: Bool {
        // 忙碌单源（内核2期）：账本在飞即忙；演示流
        // 无账本，以驱动旗为唯一例外
        if appState.isDemo { return isDrivingRun }
        guard let currentThreadID else { return false }
        return engine.isBusy(threadID: currentThreadID)
    }

    // MARK: - §158 隐藏服务商（§449 迁中枢选择面）

    /// （分流/确认/落账三件已随顶栏选择面退役整套
    /// 迁入 AgentHubView 的中枢选择面——全 App 只
    /// 剩那一处，口径逐字不变，见 DESIGN §449.2）

    /// 本会话模型账的取键入参（§227 账合一派生）：
    /// 胶囊读/写与枢纽共用 Core SessionModelAccount
    /// 一条派生链——线程实际绑定优先，钦定主线未绑
    /// 定时回落 SideChatStore 的钦定 id（派生缓存、
    /// 非独立事实源）；不许再在各面内联拼这条回落链
    var currentModelAccountIDs:
        (serverSessionID: String?, threadID: UUID?)
    {
        let thread = currentThread
        return SessionModelAccount.accountIDs(
            threadServerSessionID: thread?.serverSessionID,
            threadID: thread?.id,
            isMainThread: thread != nil
                && thread?.id == appState.sessionLedger.mainThreadID,
            mainServerSessionID: appState.sessionLedger.mainServerSessionID
        )
    }

    /// 本会话的执行选择（§153 B2）：顶栏触发器、发送
    /// 链、枢纽模型区共用此一口——显示与执行同源。
    /// 会话键：线程的服务端会话 id 优先（主线读
    /// SideChatStore 的主线 id），未链接时线程 id，
    /// 无线程（空态）落主线缺省键
    var currentChoice: ChatModelChoice {
        let ids = currentModelAccountIDs
        return appState.sessionModelChoice(
            serverSessionID: ids.serverSessionID,
            threadID: ids.threadID
        )
    }

    /// 本会话选择的写入（§153）：与 currentChoice 同键
    func selectCurrentChoice(_ choice: ChatModelChoice) {
        let ids = currentModelAccountIDs
        appState.selectSessionModel(
            choice, serverSessionID: ids.serverSessionID,
            threadID: ids.threadID
        )
    }

    /// 顶栏展示的模型名（§153 B4）：恒为本会话实际执
    /// 行值的显示名——别名先经单源归一（canonicalID）
    /// 再取名单源显示名，与逐请求发出的模型同物同名；
    /// 服务端默认（defaultModel）是设置页管理面口径，
    /// 不冒充本会话执行值
    var displayModelName: String {
        let model = currentChoice.model
        return ModelDisplayNames.displayName(for: model) ?? model
    }

    var body: some View {
        chatScaffold
        // D3 编辑非末轮的破坏性确认（DESIGN §352）：N 轮实
        // 算、文案明示不可恢复；取消回编辑态、发送舱一字
        // 不动。2026-12-06 曾走居中缩放模糊弹窗，314 实测
        // 巨卡误用后回系统 alert；挂在 body 层，不在输入舱子树里
        .confirmAlert(
            isPresented: Binding(
                get: { pendingEditSend != nil },
                set: { if !$0 { pendingEditSend = nil } }
            ),
            title: "编辑这条消息？",
            message: editSendConfirmMessage,
            actionTitle: "发送并删除之后"
        ) {
            if let draft = pendingEditSend,
               let target = editSentTarget {
                withChatBudget { performEditSend(draft: draft, target: target) }
            }
            pendingEditSend = nil
        }
        .blurScaleAlert(Text("发送已暂停"), isPresented: Binding(get: { budgetNotice != nil }, set: { if !$0 { budgetNotice = nil } })) {
            Button("返回对话", role: .cancel) {}
        } message: { Text(budgetNotice ?? "") }
        .onAppear {
            bindChatEngine()
            engine.setSceneActive(scenePhase == .active)
            handleChatAppear()
            handleSnapshotObligations()
        }
        .onChange(of: threads.map(\.id)) { _, _ in
            bindChatEngine()
            engine.setSceneActive(scenePhase == .active)
        }
        .task {
            await startDemoStreamIfNeeded()
        }
        // 机制还原（2.22.1/268）：状况口独立轮询——
        // 服务端状况是本体实时投影，别处 run 随时起
        // 落，不许再搭总览快照的车（快照不变就永远
        // 旧值）；本页在场期间 15 秒一拉，离场自停
        .task {
            while !Task.isCancelled {
                await appState.refreshAgentStatus()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        // §232：乐观删除启动续跑——盘上待删队列逐
        // 条重演隐藏并重跑后台删除（进程被杀/重启
        // 的兜底；已落定条经回查自然收口，续跑失败
        // 同样恢复＋提醒）。协调器内在飞去重＋队列
        // 排空后为空操作，重复触发无副作用
        .task {
            appState.sessionDeletions.resumePending(
                appState: appState, modelContext: modelContext
            )
        }
        // §232：乐观删除最终失败的恢复提醒——协调
        // 器置位即经聊天页提示条呈现（重要档），消
        // 费后清位防重报（冷启动已置位者亦在此消费）
        .onChange(
            of: appState.sessionDeletionFailureNotice
        ) { _, notice in
            if let notice {
                if !noticePresentation.isPresenting {
                    // OB-I3（§391）：删除失败是需要人知
                    // 道的失败——常驻、手关才退场
                    showNotice(notice, tier: .persistent)
                }
                appState.consumeSessionDeletionFailureNotice()
            }
        }
        .task {
            await appState.refreshModelCatalog()
            await refreshMentionRosterIfNeeded()
        }
        // §237 P1：待发暂存清扫——条目已删除的暂存目
        // 录随聊天页首启清掉，防只进不出积压；仍在
        // 的条目（含失败/待发待重发）一律保留。归属
        // 核对（2026-12-12 先生亲审②）：validIDs 必须
        // 是本地库全量条目——threads 是最近 200 会话
        // 名单，拿它清共享暂存目录会误删旧会话/别账
        // 号条目的暂存；不在名单≠可删。全量取不到
        // （fetch 失败）整趟不清，保数据优先
        .task {
            let store = stagedSendStore
            let cutoff = Date().addingTimeInterval(-60)
            let hasFiles = await Task.detached(priority: .utility) {
                (try? FileManager.default.contentsOfDirectory(atPath: store.rootURL.path).isEmpty) == false
            }.value
            guard hasFiles, !Task.isCancelled else { return }
            var query = FetchDescriptor<ChatEntry>()
            query.propertiesToFetch = [\.id]
            guard let all = try? modelContext.fetch(query) else { return }
            let valid = Set(all.map(\.id))
            Task.detached(priority: .utility) {
                try? store.prune(keeping: valid, modifiedBefore: cutoff)
            }
        }
        // 身份名全局解析（0.6.1）：聊天页是默认格、首
        // 先出现，在此触发一次（AppState 内幂等）；胶
        // 囊/抽屉/活动页三处显示名共用解析结果
        .task {
            await appState.resolveIdentityNameIfNeeded()
        }
        .modifier(HermesVaultPresenter(gateway: appState.gatewaySync, storedID: vaultStoredID,
                                       selected: $vaultSelection))
        .sheet(isPresented: $showPendingApprovalSheet, onDismiss: { SheetCoordinator.shared.dismiss(.pendingApproval) }) {
            PendingApprovalSheetView(store: appState.sharedHubStore())
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(item: $activeCloudTakeover) { target in
            CloudComputerTakeoverSheet(
                target: target,
                onHandBackWithContext: { summary in
                    input = summary
                    send()
                }
            )
        }

        .sheet(isPresented: $showContextMeterSheet, onDismiss: { SheetCoordinator.shared.dismiss(.contextMeter) }) {
            ContextMeterSheet(
                modelName: displayModelName,
                entries: currentThread?.sortedEntries ?? []
            ) { focusTopic in
                if let focusTopic, !focusTopic.isEmpty {
                    input = "/compress \(focusTopic)"
                } else {
                    input = "/compress"
                }
                send()
            }
        }
        .sheet(isPresented: $showCheckpointHistorySheet, onDismiss: { SheetCoordinator.shared.dismiss(.checkpointHistory) }) {
            CheckpointHistorySheet(entries: currentThread?.sortedEntries ?? []) { cmd in
                input = cmd
                send()
            }
        }
        .sheet(isPresented: $showSessionExportSheet, onDismiss: { SheetCoordinator.shared.dismiss(.sessionExport) }) {
            SessionExportHandoffSheet(
                threadTitle: currentThread?.title ?? "当前对话",
                entries: currentThread?.sortedEntries ?? []
            ) { cmd in
                input = cmd
                send()
            }
        }
        .sheet(isPresented: $showInteractivePreviewSheet, onDismiss: { SheetCoordinator.shared.dismiss(.interactivePreview) }) {
            InteractivePreviewAnnotationSheet(targets: []) { feedback in
                input = feedback
                send()
            }
        }
        // 0.36.6：语音输入权限预备页（问前先讲用途，
        // 续编 S1–S4；点麦克风且权限未定时才出现）
        .blurScaleSheet(isPresented: $dictation.showPrep) {
            DictationPrepSheet(controller: dictation)
        }
    }

    /// body 链前段（基视图＋首启 task 群）抽为
    /// 独立属性：整链单表达式令类型检查器超时
    /// （CI 三轮实证 2026-11-20），拆段各自求解；
    /// 修饰顺序与语义逐字不变
    /// 聊天主面底（纸底＋潮汐背景）：自 chatScaffold 抽出——
    /// 整段单表达式令类型检查器超时（315 构建实证），拆段各自求解；
    /// 修饰顺序与语义逐字不变
    private var chatSurfaceBackground: some View {
        DesignTokens.pageBackground
            .ignoresSafeArea()
    }

    var chatScaffold: some View {
        chatScaffoldMid
        // 0.4.1：引用是发送舱的临时态，切换线程即作废，
        // 不许跨线程带过去；0.7.0 两处增补——草稿轻保活
        // （M1）与分流种子转入（M4），见下
        .onChange(of: composerStore.sendFlight.confirmedMessage.map(ObjectIdentifier.init), initial: true) { _, _ in
            composerStore.sendFlight.startReceiptIfConfirmed(reduceMotion: reduceMotion)
        }
        .onChange(of: currentThreadID) { oldID, newID in
            // 回复完成通知：在看哪轮以此为准（对账路共用）
            ReplyCompletedNotifier.viewingThreadID = newID
            if oldID != nil { composerStore.sendFlight.leaveConversation() }
            handleCurrentThreadChange(oldID: oldID, newID: newID)
        }
        // 链接预览 300ms 防抖已下沉至孤立叶子视图 ChatStandardComposerRowView，
        // 避免按键在 ChatView 根层建立对 input 的依赖。
        // 0.4.5：消费抽屉的线程选择（DrawerView 点行/
        // 新建时置位；与 pendingChatSessionID 同模式：
        // 消费即清零，防重入）
        .onChange(of: appState.router.drawerThreadSelection) { _, id in
            if let id {
                appState.router.drawerThreadSelection = nil
                importRequestID = UUID()
                importingSessionID = nil
                importingLoadedCount = nil
                currentThreadID = id
            }
        }
        // §210：待发引用表变化（讨论写入/发送消费/
        // ✕ 摘除都经此表）时，若当前线程名下有引用
        // 在场就收口呈现侧动作——人已在目标线程内
        // 时写入即聚焦，不等切换事件（§208 种子制的
        // 本处理已随种子退役）
        .onChange(of: appState.pendingQuotes.feedQuotesByThread) { _, _ in
            applyPendingFeedQuoteIfNeeded()
        }
        // §219：点子／文件待发引用表变化时同式收口
        // （点子/文件写入都经此表）——人已在目标线程
        // 内时写入即聚焦，不等切换事件
        .onChange(of: appState.pendingQuotes.sourceQuotesByThread) { _, _ in
            applyPendingSourceQuoteIfNeeded()
        }
        // 0.4.5：抽屉删掉的正是当前线程时置空（计算属
        // 性随之落到最近线程，与旧版 deleteThread 内
        // 直改 currentThreadID 的语义一致）
        .onChange(of: appState.router.drawerDeletedThreadID) { _, id in
            if let id {
                appState.router.drawerDeletedThreadID = nil
                // 0.7.0：被删线程的草稿与滚动锚一并清掉，
                // 不在轻保活账上留死键
                appState.sideChats.setDraft("", for: id)
                appState.sideChats.setScrollAnchor(nil, for: id)
                // 基础止血包（P4）：附件格同清死键
                attachmentStash.remove(for: id)
                if id == currentThreadID {
                    currentThreadID = nil
                }
            }
        }
    }

    // MARK: - 主面（0.2.6 承载换代：发送区回到布局流）


    /// 顶簇宿主 overlay（同上拆分）
    @ViewBuilder
    var topBarHostOverlay: some View {
        TopBarGuideHost(
            barHeight: $topBarHeight,
            barBottom: $topClusterBottomInWindow,
            bandHeight: topBandHeight,
            scrollHandle: listScrollHandle
        ) {
            AnyView(topBarCluster)
        }
    }

    /// 布局结束后回写按钮行的下沿，避免在布局中触发状态更新。
    func reportTopBandHeight(_ height: CGFloat) {
        DispatchQueue.main.async {
            if abs(topBandHeight - height) > 0.5 {
                topBandHeight = height
            }
        }
    }

    /// 顶部悬浮液态玻璃胶囊 Toast + 常驻网关鉴权修复条（阻断级鉴权异常绝不 5 秒自消）
    @ViewBuilder
    var floatingToastOverlay: some View {
        VStack(spacing: OneDayMetrics.spacingXS) {
            if let gatewayIssue = appState.gatewayAuthIssueMessage {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(DesignTokens.listRowDetail.weight(.semibold))
                        .foregroundStyle(DesignTokens.danger)
                    Text(gatewayIssue)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(appState.hasSavedPassword ? "重新登录" : "输入密码") {
                        Haptics.selection()
                        Task {
                            if await appState.verifyGatewayReadinessIfNeeded(force: true) {
                                showNotice(PasswordAuthority.autoRecoveredNotice(
                                    hasSavedPassword: appState.hasSavedPassword
                                ))
                                drainOutboxIfNeeded()
                                return
                            }
                            // 密码模式也要能进服务器页重输密码；无密码同理
                            appState.router.pendingSettingsRoute = .serverDetail
                            appState.router.settingsSheetRequested = true
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.accent)
                    Button("去修复") {
                        Haptics.selection()
                        appState.router.pendingSettingsRoute = .serverDetail
                        appState.router.settingsSheetRequested = true
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.danger)
                }
                .padding(.horizontal, OneDayMetrics.spacingM)
                .padding(.vertical, OneDayMetrics.spacingS)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
                        .strokeBorder(DesignTokens.danger.opacity(0.35), lineWidth: 1)
                }
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let errorMessage, appState.gatewayAuthIssueMessage == nil {
                FloatingToastView(
                    message: errorMessage,
                    tone: .error,
                    onDismiss: { self.errorMessage = nil }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            } else if let notice = noticePresentation.current {
                FloatingToastView(
                    message: notice.text,
                    tone: .info,
                    actionTitle: notice.action == .undo
                        ? L10n.string("撤销") : nil,
                    onAction: notice.action == .undo
                        ? { undoLastChatChange() } : nil,
                    onDismiss: { dismissNotice() }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, nativeFedTopInset + 6)
        // 横幅一出现立刻静默自愈一次（会话 refresh → 密码重登），成功则自动消条并重发
        .task(id: appState.gatewayAuthIssueMessage) {
            guard appState.gatewayAuthIssueMessage != nil else { return }
            if await appState.refreshGatewayAPIKeySilentlyIfPossible() != nil {
                drainOutboxIfNeeded()
            }
        }
        .task(id: errorMessage) {
            guard let currentError = errorMessage else { return }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, errorMessage == currentError else { return }
            errorMessage = nil
        }
        .animation(
            reduceMotion ? .default : .snappy(duration: 0.25),
            value: appState.gatewayAuthIssueMessage ?? errorMessage ?? noticePresentation.current?.text
        )
    }

    /// §321：新面列表顶 inset 喂入——量得顶簇底缘
    /// （窗口坐标）即认本值（列表视图同在窗口系
    /// 全幅、原点同源）；未量得（首拍前）回落
    /// §195 相加口径（窗口顶安全区实测＋顶簇实
    /// 高），量级同档、无悬空帧
    var nativeFedTopInset: CGFloat {
        topClusterBottomInWindow > 0
            ? topClusterBottomInWindow
            : Self.windowTopSafeInset + topBarHeight
    }

    /// §251 预热条目组装（§257 起自 .task 链抽为
    /// 独立函数：承载分叉后视图链更重，内联多语句
    /// 闭包在链上触发类型检查超时；组装口径与原内
    /// 联版逐字一致——用户条目直取原文、助手条目
    /// 过工具/留痕/回响/审批四闸后取摘记文本）
    func preheatEntries(
        for thread: ChatThread
    ) -> [LayoutProductService.PreheatEntry] {
        thread.sortedEntries.suffix(200).reversed().compactMap { entry in
            if entry.role == "user" {
                return LayoutProductService.PreheatEntry(
                    entryID: entry.id,
                    renderedText: entry.content,
                    isUser: true
                )
            }
            guard entry.role == "assistant",
                  entry.toolCard == nil,
                  entry.traceKey == nil,
                  entry.echoKey == nil,
                  entry.approvalKey == nil
            else { return nil }
            // §335：预热文本改与呈现/量测同文——
            // displayText 单源助手＋活读存在性（与
            // 气泡 body 同源同拍）；旧 media 摘记
            // 文本口径作废（有确证摘行时与呈现分
            // 家、产物永远查不中）
            let scans = EntryScanMemo.scans(
                entryID: entry.id,
                content: entry.content,
                remoteImagePaths: entry.remoteImagePaths
            )
            return LayoutProductService.PreheatEntry(
                entryID: entry.id,
                renderedText: ChatNativeRowHeightComposer
                    .assistantDisplayText(
                        entryID: entry.id, scans: scans
                    ) {
                        FileMetadataStore.shared
                            .existence(for: $0) == .exists
                    },
                isUser: false
            )
        }
    }


    /// chatScaffold 前段（基视图＋背景＋载入遮罩＋挂载期生命周期）：
    /// 自 chatScaffold 抽出——整段单表达式令类型检查器超时
    /// （315 构建实证），拆段各自求解；修饰顺序与语义逐字不变
    private var chatScaffoldBase: some View {
        // 0.4.5（§30）：抽屉覆盖层退役——抽屉承载已提
        // 到壳层（ContentView 根的推式结构），本页只剩
        // 聊天主面本体；旧结构里的 GeometryReader/ZStack
        // /drawerOverlay 与「开抽屉藏底栏」的 toolbar-
        // Visibility 绑定（0.4.1 第 8 修）一并撤销：推
        // 式下底栏坞是页卡的一部分、随卡同走，不需要
        // 也不应该再隐藏（口径变化见 §30）
        chatSurface
        .background {
            chatSurfaceBackground
        }
        // 基础止血包（P6）：服务端会话导入的等待呈现
        // ——旧口径 importingSessionID 只作防重入闸、
        // 无任何视图消费，导入期间页面零反馈（停在
        // 旧对话干等、弱网像点不动）；导入中挂一张安
        // 静的载入卡（不挡操作、尺寸恒定）
        .overlay {
            if importingSessionID != nil {
                importingOverlay
                    .transition(.opacity)
            }
        }
        // 2026-12-05（层级修复线）：附件面板覆盖层改
        // 托管窗口级宿主——原动画线挂本脚手架
        // .overlay，覆盖层被聊天页帧封顶、层级上够不
        // 到 TabView 原生底栏（面板收底于底栏之上、
        // 压暗不到底栏，先生 305 真机截图点名；定因
        // 与口径见 AttachmentPanelWindowHost 头注）。
        // 覆盖层本体与五条动作接线逐字不变；本页首
        // 现安装（其开关动画由自身 onChange 驱动，须
        // 在呈现旗翻转前已在活层级里）、呈现边沿亮
        // 窗；收起真完成点承接原 sheet onDismiss 两
        // 件事（登记动作执行 §317＋锚重解析 台账
        // 182），先关窗触摸再执行——后续呈现在主窗
        // 升起，不被本窗触摸压住
        .onAppear {
            attachPanelWindowHost.install(
                rootView: AnyView(
                    AttachmentPanelOverlay(
                        isPresented: $showAttachPanel,
                        onCamera: {
                            afterAttachPanelDismiss { showCamera = true }
                        },
                        onConfirmPhotos: { assetIDs in
                            showAttachPanel = false
                            loadForDraft { await loadStripPhotos(assetIDs: assetIDs) }
                        },
                        onViewAll: {
                            afterAttachPanelDismiss { showPhotoPicker = true }
                        },
                        onAddFile: {
                            afterAttachPanelDismiss {
                                showDocumentPicker = true
                            }
                        },
                        onAddVideo: {
                            afterAttachPanelDismiss { showVideoPicker = true }
                        },
                        onDismissed: {
                            attachPanelWindowHost.hide()
                            // §317：收起真完成信号——登记的面板
                            // 行动作在此刻才执行，呈现型动作不再
                            // 与收起动画竞速
                            let action = attachPanelPendingAction
                            attachPanelPendingAction = nil
                            action?()
                            // 台账 182：面板收起真完成点——原生面
                            // 静息锚离散重解析
                            nativeHandle.reresolveAnchorsAfterPresentation()
                        }
                    )
                )
            )
        }
    }


    /// 线程切换收口：自 chatScaffold 的 onChange(currentThreadID) 抽出——
    /// 整段单表达式令类型检查器超时（315 构建实证），拆段各自求解；逻辑逐字不变
    private func handleCurrentThreadChange(oldID: UUID?, newID: UUID?) {
        engine.focusThread(newID)
        if oldID != newID {
            rowStateLedger.resetProcessReaders()
            invalidateAttachmentIntake()
            if oldID != nil { dismissNotice() }
            livePartialEntryIDs.removeAll()
            livePublishedBucket = -1
        }
        // D3/D2（DESIGN §352；0.50.88 自根链迁入本处）：
        // 编辑武装与乐观隐藏是当前线程临时态，切线程即作废
        editSentTarget = nil
        pendingEditSend = nil
        rewindHiddenEntryIDs = []
        // 0.30.0（落点记忆）：当前线程恒落盘——冷启/
        // 视图重建时由 ChatLandingResolution 恢复上
        // 次对话（页签不与主线绑定）；这是全仓唯一
        // 写入点，置空（删当前线程）即清记录
        appState.sideChats.setLastThreadID(newID)
        // 台账 148：切入线程即解析一次未读分界锚
        // 并推进水位（锚定格本次观看，见 refresh-
        // UnreadAnchor）
        if oldID != newID {
            refreshUnreadAnchor()
        }
        // 0.7.0（M1 轻保活）：切走前把输入框草稿存回
        // 旁聊状态、切入后恢复目标线程的草稿（发送后
        // 的空串存回即删草稿）；线程已被删的切走不回
        // 存（threads 名单已无此 id，防死键残留）
        if let oldID, oldID != newID,
           threadByLocalID(oldID) != nil {
            appState.sideChats.setDraft(input, for: oldID)
        }
        input = newID.flatMap { appState.sideChats.draft(for: $0) } ?? ""
        consumeGoalTaskHandoffIfNeeded()
        // 基础止血包（P4）：待发附件随线程分格——
        // 切走前把工作集存回旧线程格（旧线程已删
        // 则整格丢弃，与草稿死键纪律一致；无线程
        // 的落地态用落地格收纳），切入后取目标线
        // 程格作新工作集；附件从此只在所属会话里
        // 呈现与发送，不再串带
        if oldID != newID {
            if let oldID {
                if threadByLocalID(oldID) != nil {
                    attachmentStash.store(attachments, for: oldID)
                }
            } else {
                attachmentStash.store(
                    attachments, for: Self.landingAttachmentStashID
                )
            }
            attachments = attachmentStash.take(
                for: newID ?? Self.landingAttachmentStashID
            ) ?? []
        }
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if oldID == nil, newID != nil, arguments.contains("-odDemoMode"), arguments.contains("-odComposerPhotoFixture") {
            let size = CGSize(width: 32, height: 32)
            let jpeg = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.9) { ctx in
                UIColor.systemBlue.setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
            }
            attachments = [PendingAttachment(kind: .image(jpeg))]
        }
        #endif
        // §210：离开的线程名下若有待发动态引用，
        // 在此定点作废（规格 §3.3：切换线程即清）
        // ——只清离开者；新落点线程名下的待发引用
        // 由派生呈现自动接上，不再被本次清理追毁
        // （§208 种子制下清理是全局的、落位后任一
        // 再变更即误杀，定因见 §210 报告）
        if let oldID, oldID != newID {
            appState.pendingQuotes.feedQuotesByThread
                .removeValue(forKey: oldID)
            // §219：点子／文件待发引用同律定点作废
            appState.pendingQuotes.sourceQuotesByThread
                .removeValue(forKey: oldID)
        }
        // 0.7.0（M4）：分流种子经 pendingForkQuote 暂存
        // 穿过本次清理、转入新旁聊的待发送引用
        if let fork = pendingForkQuote {
            pendingQuote = fork
            pendingForkQuote = nil
            pendingQuoteIsFork = true
        } else {
            pendingQuote = nil
            pendingQuoteIsFork = false
        }
        // §210：落点线程名下有待发动态引用时，收
        // 口呈现侧动作（挤掉消息引用＋聚焦）；引
        // 用本体已在 AppState 表内、呈现是派生，
        // 无「消费」一说（见 applyPendingFeedQuote-
        // IfNeeded）
        applyPendingFeedQuoteIfNeeded()
        // §219：点子／文件待发引用同式收口（落点线
        // 程名下有引用在场时挤掉消息引用＋聚焦）
        applyPendingSourceQuoteIfNeeded()
        // 0.36.7（频道规格 §10.3）：当前线程同步为
        // 抽屉当前对象引用——落点解析/抽屉改道/新
        // 建/导入最终都汇到 currentThreadID 变更、
        // 在此一处派生，抽屉胶囊只问单一政策
        // （DrawerSelectionPolicy）；0.4.5 的
        // activeThreadID 回写退役。0.36.29：派生
        // 改经 syncDrawerObjectFromCurrentThread
        // （频道出处优先于线程派生，见该函数注）
        syncDrawerObjectFromCurrentThread()
    }


    /// chatScaffold 中段（键盘帧跟随＋枢纽请求＋呈示面群）：
    /// 自 chatScaffold 抽出——整段单表达式令类型检查器超时
    /// （315 构建实证），拆段各自求解；修饰顺序与语义逐字不变
    /// chatScaffold 中段前半（挂载期生命周期收尾＋键盘帧跟随＋枢纽请求）：
    /// 自 chatScaffoldMid 抽出——整段单表达式令类型检查器超时
    /// （315 构建实证），拆段各自求解；修饰顺序与语义逐字不变
    private var chatScaffoldMidA: some View {
        chatScaffoldBase
        .onChange(of: showAttachPanel) { _, presented in
            // 呈现边沿开窗触摸；收起边沿不在此关——面
            // 板还在窗内走退场动画，关窗触摸在真完成
            // 点（见上 onDismissed）。呈现侧锚重解析由
            // 下方既有同旗 onChange 分工承接、本处不重复
            if presented {
                attachPanelWindowHost.show()
            }
        }
        .onDisappear {
            // 宿主消失兜底：关窗触摸（孤儿窗以禁触摸
            // 态留置、不挡任何操作）；面板若开着静默
            // 收旗——待登记动作只在正常收起完成点执行，
            // 宿主已不在场时不补跑（与旧挂点随宿主同灭
            // 的语义一致）
            attachPanelPendingAction = nil
            if showAttachPanel { showAttachPanel = false }
            attachPanelWindowHost.hide()
        }
        // R1（修正）：键盘帧更新包到达即整包入快照
        // ——动画以通知参数原值推进（曲线映射见
        // keyboardSnapshotAnimation）；快照的窗口
        // 高由宿主回报喂入（window.bounds 真值），
        // 本页根几何高是页内可用高、不是窗口高，
        // 不许再喂（首版误喂 729≠874、留位整体偏
        // 移，验收轮实测坐实）
        .onChange(of: kbFrameUpdate) { _, update in
            guard let update else { return }
            withAnimation(
                keyboardSnapshotAnimation(
                    duration: update.duration,
                    curveRaw: update.curveRawValue
                )
            ) {
                kbSnapshot.keyboardTopInWindow =
                    update.topInWindow
                kbSnapshot.animationDuration =
                    update.duration
                kbSnapshot.animationCurveRawValue =
                    update.curveRawValue
            }
        }
        // 0.19.0：抽屉「枢纽」导航行的开枢纽请求通道
        //（AppState.router.hubOpenRequested 置位—消费—清零，
        // 与 cronCreateRequested 同式）：抽屉先切聊天格
        // 再置位，本页在场消费、开枢纽 sheet
        .onChange(of: appState.router.hubOpenRequested, initial: true) { _, requested in
            if requested {
                appState.router.hubOpenRequested = false
                presentHub()
            }
        }
    }


    private var chatScaffoldMid: some View {
        chatScaffoldMidA
        // 0.4.1：「选择」纯文本 sheet（长按菜单发起，
        // 选型见 DESIGN-V4 §26）
        .sheet(item: $selectionPayload) { payload in
            SelectableTextSheet(text: payload.text)
        }
        // §330：原生面 UIKit 行菜单「分享」的系统
        // 分享单（与「选择」sheet 同排）
        .sheet(item: $messageSharePayload) { payload in
            MessageShareSheet(text: payload.text)
        }
        // D3 破坏性确认与线程作废纪律（DESIGN §352）
        // 0.50.88 迁位：确认框改挂 bottomBar 子树、作废
        // 三行并入下方既有 currentThreadID 处理器——本
        // 根链不再为 D3 多裹两层类型（真机启动崩溃热修，
        // 见 DESIGN §354）
        // （§449 退役：顶栏模型选择面 sheet 随顶栏
        // 模型胶囊整件删除——选择面唯一宿主改中枢
        // 页内 modelEntryRow 的 sheet，见 AgentHub-
        // View）
        // 0.8.0（P1）：图片点开全屏查看（本地图与历史
        // 服务端图共用一个查看器）；文件牌点开走系统
        // QuickLook（字节先经文件下载通道落临时目录）
        // 0.36.4：查看器换代——集合载荷（同线程图片序、
        // 可翻页）＋ImageViewerView 双态；呈现承载走
        // UIKit zoom 转场（本页无导航栈，见 Zoom-
        // TransitionCover 注）
        .blur(radius: 14 * imageZoomProgress)
        .scaleEffect(1 - 0.07 * imageZoomProgress)
        .overlay {
            if let item = imageZoomItem {
                ImageZoomViewer(
                    image: item.image,
                    sourceRect: item.sourceRect,
                    imageLabel: item.accessibilityLabel,
                    closeLabel: L10n.string("关闭"),
                    zoomHint: L10n.string("双击放大，再次双击还原"),
                    progressBinding: $imageZoomProgress,
                    onDismiss: { imageZoomItem = nil }
                )
            }
        }
        .fullScreenCover(item: $imageViewerSession) { session in
            // §247.2 试点：起始页条目 id 作 zoom 源键，
            // 消息流图片两主面已挂 ZoomSourceAnchor
            ZoomTransitionCover(
                sourceID: session.items.indices.contains(
                    session.initialIndex
                )
                    ? session.items[session.initialIndex].id
                    : nil
            ) {
                ImageViewerView(
                    items: session.items,
                    initialIndex: session.initialIndex
                )
            }
        }
        // 原生上下文菜单＋顶部玻璃反应条已迁入 ChatNativeList（UICollectionView
        // 原生 UIContextMenuInteraction + UITargetedPreview），不再弹全屏 cover
        // §125：文件打开页（中间页）——聊天侧点牌的
        // 唯一落点（图片仍走上方全屏查看器、不经此页）
        // §129 落点、§219 改通道：失败页「让智能体重
        // 新发」改走引用槽位——文件引用挂进当前线程
        // 发送舱（FileOpenView 回的是 FileQuote 值、
        // 不再是整段机器文直写 input），发不发由用户
        // 点发送为准；宿主不在的落点见 FileOpenView
        // §452.6：聊天侧 QuickLook 直达（全屏，QL 自
        // 带分享出口）与兜底页两呈示面，与下方中间页
        // sheet 分工：中间页只剩文件引用块重开一途
        .fullScreenCover(item: $chatQuickLookItem) { item in
            NavigationStack {
                QuickLookPreview(url: item.url)
                    .ignoresSafeArea()
                    .navigationTitle(item.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                chatQuickLookItem = nil
                            }
                        }
                    }
            }
            .fullscreenPopBridge()
        }
        .sheet(item: $chatFallbackTarget) { target in
            FileFallbackView(target: target)
        }
        .sheet(item: $fileOpenTarget) { target in
            FileOpenView(
                target: target, origin: .conversation,
                onRequestResend: { quote in
                    fileOpenTarget = nil
                    if currentThreadID != nil {
                        // 引用槽位单一在场：文件引用入
                        // 槽即挤掉消息引用与动态引用
                        // （后入覆盖，与呈现侧收口同律）；
                        // 线程在场守卫沿 §129
                        pendingSourceQuote = .file(quote)
                        pendingQuote = nil
                        pendingQuoteIsFork = false
                        pendingFeedQuote = nil
                        composerFocusHandle.focus()
                    }
                }
            )
            .presentationDetents([.large])
        }
    }


    /// 聊天主面（§257 承载分叉）：列表面按特性开关
    /// 二选一（开＝carrierListSurface 新承载／关＝
    /// legacyListSurface 旧承载），下方页面级修饰
    /// 链（背景/坞显隐/选图器/附件面板/生命周期/
    /// 数据刷新）两承载共享、不因分叉而异——两承
    /// 载的页面行为差只许出在列表与回底钮两处承载
    /// 本身
    var chatSurface: some View {
        chatSurfaceLifecycle(
            chatSurfacePresentation(
                Group {
                    nativeListSurface
                }
                // §185：背景层穿到屏幕四边——上下栏纯色块修
                // 复，页面背景单独忽略安全区铺满整屏，栏下内
                // 容能流到位时边缘即由滚动效果化开
                .background {
                    // 台账 179（§391）：背景走个性化读口
                    // ——默认档与 chatSurface 逐值相同，
                    // 改选只动本层（抽屉等共用 chatSur-
                    // face 的面不跟随）
                    // §503：背景呈现走单源面（底色现
                    // 读＋图案档叠绘）——与外观页预
                    // 览同一消费面，改选同刻同变
                    DesignTokens.chatBackground
                        .ignoresSafeArea()
                }
                // 打字时保留实际标签栏，让系统键盘覆盖屏幕底部。
                // 键盘收起后由当前导航页决定栏的可见性。
                .toolbar(
                    kbSnapshot.isKeyboardUp ? .visible : .automatic,
                    for: .tabBar
                )
                // 2026-12（红测定因）：包住底栏的白矩形是
                // 系统栏自铺的玻璃底板，不来自 TabView 背
                // 景（给 TabView 涂红也看不见）。iOS 18 起
                // 的 toolbarBackgroundVisibility 是这条板
                // 的关闭口——只在聊天页隐藏，其余页原样。
                .toolbarBackgroundVisibility(
                    .hidden,
                    for: .tabBar
                )
            )
        )
    }

    /// §373 结构性减深：chatSurface 修饰链中段
    /// （选择器/呈现/锚点组）——自原单表达式链拆
    /// 出的泛型辅助段：自成不透明返回类型、链深与
    /// chatSurface 本体分开求值（§373.3）；修饰顺
    /// 序、值与闭包逐字沿原链，本段只搬不改
    func chatSurfacePresentation<Content: View>(
        _ content: Content
    ) -> some View {
        content
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $photoItems,
            maxSelectionCount: max(1, AttachmentPanel.maxAttachments - attachments.count),
            matching: .images
        )
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            // 先清空再异步加载：清空触发的空数组回调
            // 被上面的 guard 挡下，防 onChange 重入
            photoItems = []
            loadForDraft { await loadPickedPhotos(items) }
        }
        // §152：视频选图器（面板「添加视频」开；视频
        // 过滤、入条走文件路——视频是文件不是多模态
        // 图片 part，命名与大小闸走 Core/FileIntake）
        .photosPicker(
            isPresented: $showVideoPicker,
            selection: $videoItems,
            maxSelectionCount: max(1, AttachmentPanel.maxAttachments - attachments.count),
            matching: .videos
        )
        .onChange(of: videoItems) { _, items in
            guard !items.isEmpty else { return }
            videoItems = []
            loadForDraft { await loadPickedVideos(items) }
        }
        // §147／§317 呈现契约（沿革收口，2026-12-05
        // 动画线）：附件面板原为系统 sheet——面板内
        // 各动作先收面板、收起真完成点才执行登记动
        // 作（afterAttachPanelDismiss 登记、原
        // onDismiss 执行，§317 定案）；§303 custom
        // detent、§327 系统档位、D5 .height() 贴合
        // 档三代定高沿革随呈现换代整批退役。2026-12
        // -05 起改覆盖层呈现（AttachmentPanelOver-
        // lay，挂 chatScaffold 上方）：参照附件面板
        // 出现动画经录屏逐帧量测为临界阻尼弹簧
        // （response 0.35／ζ 1.0、零过冲）＋同曲线
        // 压暗与照片条淡入，系统 sheet 曲线不可定制
        // 故换自有呈现；收起真完成点由覆盖层完成回
        // 调承接原 onDismiss 两件事，面板本体与五
        // 条动作接线在覆盖层挂载点
        // 0.36.31（件二）：.fileImporter 已删——侧载
        // 设备类上其 coordinator 会死在被拆的呈现上
        // 下文里、点「打开」无反应（诊断 file-picker-
        // batch-diagnosis-20261111 定案）。文件选择先
        // 走命令式桥、§317 再换代为 DocumentPicker-
        // View 状态旗排队呈现（见下 fullScreenCover
        // 与 DocumentPickerView 头注），结果直喂
        // loadPickedFiles，不经本链
        .fullScreenCover(isPresented: $showDocumentPicker) {
            DocumentPickerView(
                onPick: { urls in
                    showDocumentPicker = false
                    loadPickedFiles(urls: urls)
                },
                onCancel: { showDocumentPicker = false }
            )
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker(
                onImage: { data in
                    showCamera = false
                    appendImage(data)
                },
                onCancel: { showCamera = false }
            )
            .ignoresSafeArea()
        }
        // 台账 182：其余覆盖层（照片/视频选择器、文
        // 件选择器、相机）的呈现与收起两边沿同走离
        // 散重解析——呈现型覆盖层无 onDismiss 口，
        // 以呈现旗两边沿为完成点（与附件面板
        // onDismiss 同列触发点）
        .onChange(of: showPhotoPicker) { _, _ in
            nativeHandle.reresolveAnchorsAfterPresentation()
        }
        .onChange(of: showVideoPicker) { _, _ in
            nativeHandle.reresolveAnchorsAfterPresentation()
        }
        .onChange(of: showDocumentPicker) { _, _ in
            nativeHandle.reresolveAnchorsAfterPresentation()
        }
        .onChange(of: showCamera) { _, _ in
            nativeHandle.reresolveAnchorsAfterPresentation()
        }
        .onChange(of: showAttachPanel) { _, presented in
            // 面板呈现边沿（收起边沿由上方 onDismiss
            // 真完成点承担，此处只补呈现侧）
            if presented {
                nativeHandle.reresolveAnchorsAfterPresentation()
            }
        }
        // 0.4.0（§3.4）：消费待续聊会话（四处入口经
        // AppState.router.pendingChatSessionID 置位、ContentView
        // 切聊天格，本页导入历史后进聊天续聊）
        .onChange(of: appState.router.pendingChatSessionID) { _, id in
            if let id {
                Task { await consumePendingChatSession(id) }
            }
        }
        .onChange(of: appState.router.pendingFirstWowOnboarding) { _, requested in
            if requested {
                Task { await consumePendingFirstWowOnboarding() }
            }
        }
        // §165（锚点包）：点达原对话的锚定行——枢纽记
        // 录行/通知回执置位 approvalAnchorRequest，本
        // 页消费：切线程（与抽屉切线同字段）→等条目
        // 进渲染→滚动定位＋点亮→清零；目标线程/条目
        // 找不到如实落空（不滚、不亮），不许假定位
        .onChange(of: appState.router.approvalAnchorRequest?.threadID) {
            _, _ in
            consumeApprovalAnchorRequest()
        }
        .onAppear {
            consumeGoalTaskHandoffIfNeeded()
            consumeApprovalAnchorRequest()
            // §210：待发引用的呈现侧收口兜底——本页重
            // 现时当前线程名下有引用在场就补收口（挤
            // 掉消息引用＋聚焦）。§208 此处原为种子兜
            // 底消费；改挂派生后引用本体不依赖消费、
            // 视图重现自动呈现，此处只补呈现侧动作
            applyPendingFeedQuoteIfNeeded()
            // §165（锚点包）：物化回调接线（幂等赋值；
            // 全 App 只有聊天页持有 modelContext 落盘
            // 面，与枢纽经 AgentHubView 注入审批终态回
            // 调的分工同构）——store 每次审批刷新成功
            // 后经它落锚定条目
            let hubStore = appState.sharedHubStore()
            if hubStore.onAnchorDataRefreshed == nil {
                hubStore.onAnchorDataRefreshed = {
                    ApprovalAnchorMaterialization.run(
                        store: hubStore, context: modelContext
                    )
                }
            }
        }
    }

    /// §373 结构性减深：chatSurface 修饰链尾段
    /// （生命周期/落定组）——同上拆分；§371 的
    /// drawerPresented 处理器仍在本段链尾（.task
    /// 之后），落点口径与 §371 钉测不变
    func chatSurfaceLifecycle<Content: View>(
        _ content: Content
    ) -> some View {
        content
        // 0.31.0 恢复链（取代 0.20.0）：生成与连接分
        // 家后切后台什么都不用记——events 流断了就是
        // 结果未知，run 在服务端照常跑完；要做的只有
        // 回前台/进线程时消费持久账本续对账（resume-
        // RunIfNeeded，无账本即空转返回）
        .onChange(of: scenePhase) { _, phase in
            engine.setSceneActive(phase == .active)
            // 基础止血包（P3）：离开活动态先把当前输入
            // 存回当前线程草稿——旧口径只有切线程一刻
            // 落盘，切后台接电话、进程被系统杀掉（都
            // 不触发切线程）时打了一半的字就此丢失；
            // 落盘判定走 Core DraftSavePolicy（有当前
            // 线程且线程仍在名单内才存，防死键）
            if phase != .active, let id = currentThreadID,
               DraftSavePolicy.shouldSaveOnLeavingActive(
                   hasCurrentThread: true,
                   threadStillExists: threadByLocalID(id) != nil
               ) {
                appState.sideChats.setDraft(input, for: id)
            }
            if phase == .active {
                ReplyCompletedNotifier.viewingThreadID = currentThreadID
                // 回前台不探钥（bootstrap 探钥链整删）：
                // 连接层 reconnectNow 拨号、票据步
                // 401→refresh 自愈
                // 身份面同拍刷新（2026-12-02）：回前台人
                // 在聊天页时名字/头像跟一拍——旧口径只靠
                // App 级编排（connected 守卫＋30 秒节
                // 流），守卫未过或节流窗内这一拍无人补，
                // 服务端刚换的头像要等下个触发点才进聊
                // 天页（用户实报方向 B 的触发断点）
                Task { await appState.refreshIdentitySurfaces() }
                if let thread = currentThread,
                   appState.runLedger.entry(forThreadID: thread.id) != nil || isDrivingRun {
                    Task { await engine.resumeRunIfNeeded() }
                }
                syncTailIfIdle()
                if currentThread?.entries.contains(where: { isOutboxEntry($0) }) == true {
                    Task { drainOutboxIfNeeded() }
                }
                if appState.isDemo {
                    Task { await appState.sharedHubStore().refreshApprovalForChat() }
                }
            } else if phase == .background {
                ReplyCompletedNotifier.viewingThreadID = nil
                // 0.36.15：退后台弃置已备分析器——不在
                // 后台占着系统语音资源；录音中的分析器
                // 不在此列（走中断/收尾原有路径）
                dictation.suspendPreheat()
            }
        }
        // 0.36.20（§86.4）：网络路径恢复/切换即刻续对
        // 账——与回前台同一入口（resumeRunIfNeeded），
        // 路径信号只做触发器、不预判成败
        .onChange(of: appState.networkPathEpoch) {
            Task { await engine.resumeRunIfNeeded() }
            syncTailIfIdle(force: true)
            // 台账 154（DESIGN §336）：网络恢复同拍
            // 排发件箱——离线失败条目的主复活点
            Task { drainOutboxIfNeeded() }
        }
        // 凭据恢复事件总线：重登 / 设置页更新密钥 / 401 自动换票成功后，
        // 立即解锁本线程排空配额并自动踢动提交泵，把之前卡在灰色时钟的消息自动发出去
        .onChange(of: appState.credentialsRecoveredEpoch) {
            launchDrainedThreadIDs.removeAll()
            drainOutboxIfNeeded()
        }
        // publish 恢复信号（onReady 接线）：连接一
        // 恢复即踢泵续发停泊条目，不等固定钟
        .onChange(of: appState.gatewayReadyEpoch) {
            launchDrainedThreadIDs.removeAll()
            drainOutboxIfNeeded()
        }
        // 快照回读义务（内核4期）：补帧截断的会话标
        // 未同步并排历史回补，拉齐才清
        .onChange(of: appState.gatewaySnapshotEpoch) {
            handleSnapshotObligations()
        }
        // 0.36.21：生成结束（流式下降沿）刷新待批——
        // 写入恰在这轮生成里被暂存的概率最高，静默刷
        // 新把新卡顶到流末尾
        // 2026-11-13（P2 真机判红修复）：同沿补刷留痕
        // 回响——AI 自开旁聊恰发生在本轮生成里，旧口
        // 径回响只在进页/切线程时拉取，用户守在主线
        // 等回复时流尾不出卡（工具调用卡＋文字回复之
        // 外无点达入口，与真机截图合）；与待批同点同
        // 静默口径，拉取失败保留旧卡（见 refreshEcho-
        // Traces 注）
        .onChange(of: appState.liveActivityPhrase) { _, phrase in
            // P0-3：胶囊短词同步灵动岛／锁屏
            guard let phrase, !phrase.isEmpty, ownsLiveRows,
                  let owner = activeRunUserEntryID else { return }
            Task {
                guard ownsLiveRows, activeRunUserEntryID == owner, appState.liveActivityPhrase == phrase else { return }
                await RunLiveActivityCenter.shared.update(
                    phase: phrase.contains("需要批准")
                        ? .approval : (visibleRunEntry?.admissionStatus == .queued ? .preparing : .generating),
                    statusPhrase: phrase
                )
            }
        }
        .onChange(of: isStreaming) { wasStreaming, nowStreaming in
            if !wasStreaming && nowStreaming, ownsLiveRows, let owner = activeRunUserEntryID {
                // §385（总表 163）：流式上升沿——实时
                // 活动切「生成中」阶段，并带上当前短词
                Task {
                    guard ownsLiveRows, activeRunUserEntryID == owner else { return }
                    let waiting = visibleRunEntry
                    let phrase = appState.liveActivityPhrase ?? waiting?.awaitingResponseText ?? L10n.string("处理中")
                    await RunLiveActivityCenter.shared.update(
                        phase: waiting?.admissionStatus == .queued ? .preparing : .generating,
                        statusPhrase: phrase
                    )
                }
            }
            if wasStreaming && !nowStreaming {
                // 0.43.0（A11Y-S6）：VO 运行时播报生成
                // 完成——同一下降沿、同等静默（VO 关时
                // 无声，见 A11yAnnouncer）
                A11yAnnouncer.generationCompleted()
                if appState.isDemo {
                    Task { await appState.sharedHubStore().refreshApprovalForChat() }
                }
                syncTailIfIdle(force: true)
                // 发送失败机制包（语义 4）：落定同沿
                // 的 drain 删除——它是死循环的自激触
                // 发源（落定失败→下降沿→drain 踢泵→
                // 重投→再落定失败）；触发源只剩用户
                // 手点、网络恢复、回前台、退避唤醒钟
            }
        }
        // 0.36.15：离开聊天页关预热总闸并弃置产物
        .onDisappear {
            dictation.disarmPreheat()
            // H2-a：离开页面停播（施工图 3.3 播放态
            // 管理口径）
            SpeechPlayer.shared.stop()
        }
        // H2-a：朗读态呈现——失败经既有通知口给人话
        // （一次，不许静默吞）；开始播放给 Voice-
        // Over 一句播报（VO 关时无声，同 A11y 口径）
        .onChange(of: SpeechPlayer.shared.machine.state) {
            _, newState in
            switch newState {
            case .failed(_, let message):
                showNotice(message, tier: .persistent)
            case .playing:
                A11yAnnouncer.announce(
                    L10n.string("正在朗读")
                )
            case .idle, .requesting, .paused:
                break
            }
        }
        .task {
            guard !didRepairHistoricalUserRows else { return }
            await Task.yield()
            let imageRows = FetchDescriptor<ChatEntry>(predicate: #Predicate {
                $0.role == "user" && ($0.content.contains("[screenshot") || $0.content.contains("[image]"))
            })
            let steerRows = FetchDescriptor<ChatEntry>(predicate: #Predicate {
                $0.turnPartRole == "steer" && $0.content.contains("[OUT-OF-BAND USER MESSAGE")
            })
            guard let imageEntries = try? modelContext.fetch(imageRows),
                  let steerEntries = try? modelContext.fetch(steerRows) else { return }
            let entries = imageEntries + steerEntries
            var images: [UUID: ChatThread] = [:]
            var steers: [UUID: ChatThread] = [:]
            for entry in entries {
                guard let thread = entry.thread else { continue }
                if entry.turnPartRole == "steer" { steers[thread.id] = thread }
                if entry.content.contains("[screenshot") || entry.content.contains("[image]") {
                    images[thread.id] = thread
                }
            }
            for thread in steers.values {
                if SessionHistoryInserter.repairCachedSteers(in: thread, context: modelContext) > 0 {
                    try? modelContext.save()
                }
            }
            for thread in images.values {
                SessionHistoryInserter.repairUserImageRows(in: thread, context: modelContext)
            }
            didRepairHistoricalUserRows = true
        }
        .task(id: currentThreadID) {
            // 新建空白本地会话（尚无服务端会话 ID 且无任何条目）直接短路：
            // 无需走恢复、发件箱排空、审批/回响拉取、尾对账或预排版，彻底消除新建切页卡顿。
            if let thread = currentThread,
               thread.serverSessionID == nil,
               thread.entries.isEmpty {
                if let activeRunThreadID, activeRunThreadID != thread.id { await engine.resumeRunIfNeeded() }
                return
            }
            let openingID = currentThreadID
            await engine.resumeRunIfNeeded()
            guard !Task.isCancelled, openingID == currentThreadID else { return }
            // 台账 154（DESIGN §336）：进/切对话排本
            // 线程发件箱。发送失败机制包（语义 4）：
            // 收敛为每线程每会话一次——旧口径每次触
            // 发都全量 drain（触发源之一），积压续发
            // 改由提交泵＋唤醒钟＋网络/前台事件驱动。
            // 一次性按线程 id 记账且只在真有当前线程
            // 时落记：挂载初期视图先以无线程态触发过
            // 一次 .task，无线程的空触发不许把额度耗
            // 掉（钉测实证：额度被空触发吃掉后线程打
            // 开再不 drain、泵永不启动）
            // 会话恢复和 WS 就绪事件都会重新唤醒发件箱。
            if let thread = currentThread, appState.hasDashboardAuth,
               launchDrainedThreadIDs.insert(thread.id).inserted {
                drainOutboxIfNeeded()
            }
            // Live tool approvals arrive through this session's request stream.
            if appState.isDemo { await appState.sharedHubStore().refreshApprovalForChat() }
            // P2 会话包：进/切对话刷新留痕回响（不走
            // 推送——P0 审计口径；§229 起拉成即物化
            // 为真条目；生成落定沿另有一次补刷，见
            // isStreaming 下降沿注）
            guard !Task.isCancelled, openingID == currentThreadID else { return }
            syncTailIfIdle()
            // §251（换代包 2）：排版产物预热——进/切
            // 线程时对已载条目在后台预产产物。文本宽走
            // LayoutProductService.textWidth 单源（§263：
            // 用户泡旧账 W−76、助手正文屏宽×文宽占屏
            // 比，与气泡几何同账）；助手文本§335 起改
            // 走 displayText 单源（preheatEntries 内以
            // 活读存在性派生、与呈现/量测同文）——旧
            // media 摘记文本口径作废：彼时产物与呈现
            // 在有确证摘行时分家、呈现查不中产物；
            // §335 起产物是呈现与预计算的共同单源
            if let thread = currentThread {
                LayoutProductService.shared.preheat(
                    entries: preheatEntries(for: thread),
                    screenWidth: UIScreen.main.bounds.width,
                    style: LayoutStyleContext(
                        sizeCategory:
                            dynamicTypeSize.contentSizeCategory,
                        boldText: UIAccessibility
                            .isBoldTextEnabled
                    )
                )
            }
        }
        // §366：抽屉开合翻转→运动窗终点记入原生面
        // 句柄（弹簧 response＋落定余量 0.08）：落定
        // 拍在窗内冻结施工、窗末合并一拍。信号只写
        // 记账——抽屉执行本体在壳层容器、本页不参
        // 与；跟手拖拽期不翻转本值、不在本窗覆盖内
        // （进度事实只在容器桥，§366.4 登记）
        // §371：本处理器原挂 chatScaffold 根链——
        // 0.50.92 真机启动闪退定罪即此层根链包裹
        // （§354 同病），迁至 chatSurface 子树链
        // 尾：包裹面自整棵 scaffold 缩为本子树，
        // 观察值／写入式／触发时机一字不变
        // （chatSurface 是 scaffold 唯一内容、三
        // 承载同在本面 Group 内，覆盖面等价）
        .onChange(of: appState.router.drawerPresented) { _, _ in
            nativeHandle.drawerMotionDeadline =
                CACurrentMediaTime()
                + CFTimeInterval(DrawerSpringTiming.response)
                + 0.08
        }
        .onChange(of: appState.tabRetapTick) { _, _ in
            guard appState.tabRetapTarget == .chat else { return }
            Haptics.selection()
            scrollToBottom(animated: true)
        }
    }

    /// （顶部渐隐带 topFade 已于 0.4.0 删除，审计 §1.1／
    /// §6.1：自加实色渐变带是「白底上边缘模糊不可感」的
    /// 疑因之一——自绘带就此定版、不再恢复。顶缘朦胧的
    /// 现行承担者只此一家：系统 .soft 顶缘效果——原生
    /// 列表 ChatNativeList 在 viewDidLoad 给 topEdge-
    /// Effect 设 .soft 样式（与底缘同式），状态栏带由
    /// 该效果直渲、顶簇带由 §213 注册的 interaction
    /// （TopBarGuideHost）引同一效果渲染。本注旧文称
    /// 删带后由系统效果「单独承担」，但列表侧曾另有一
    /// 行以「改由本页自适应渐隐带承载」为由把该效果
    /// isHidden 关掉、而那条渐隐带从未实现——两注互
    /// 推、顶缘朦胧缺位，2026-12-02 已对账修复；后人不
    /// 许再以「由对方承载」为由关停本效果或虚设渐隐
    /// 带。顶栏收编系统通道与玻璃换装归二期材质批）

    /// 组装聊天输入区。列表控制器按实测高度定位输入区，随键盘移动，
    /// 并将宿主绑定到消息列表的系统底部边缘效果。
    func bottomBar(
        showsArrowRow: Bool,
        onScrollToBottom: @escaping () -> Void
    ) -> some View {
        ChatBottomBarView(
            showsArrowRow: showsArrowRow,
            onScrollToBottom: onScrollToBottom,
            importRetryBarView: importRetryContext.map {
                AnyView(importRetryBar($0))
            },
            importRetrySessionID: importRetryContext?.sessionID,
            queueNoticeView: stagedSendsBar,
            // 大厂悬浮胶囊 Toast 已迁至顶部 overlay，底部输入栏不再插入提示横幅（彻底消除输入框跳动）
            errorBannerView: nil,
            errorMessageValue: nil,
            noticeBarView: nil,
            noticeID: nil,
            showsBackToBottomButton: showsBackToBottomButton,
            scrollToBottomButtonView:
                showsArrowRow && showsBackToBottomButton
                ? AnyView(
                    scrollToBottomButton(action: onScrollToBottom)
                ) : nil,
            speechBarVisible: SpeechPlayer.shared.machine
                .showsPlaybackBar,
            speechPlaybackBarView: SpeechPlayer.shared.machine
                .showsPlaybackBar
                ? AnyView(speechPlaybackBar) : nil,
            promptThreadID: currentThreadID,
            vaultBanner: vaultBanner,
            approvalZoneVisible: ChatApprovalZone.hasVisibleContent(
                store: appState.sharedHubStore(),
                anchoredRecordIDs: currentThreadAnchoredIDs,
                currentServerSessionID: currentThread?.serverSessionID
            ),
            approvalZoneView: ChatApprovalZone.hasVisibleContent(
                store: appState.sharedHubStore(),
                anchoredRecordIDs: currentThreadAnchoredIDs,
                currentServerSessionID: currentThread?.serverSessionID
            )
                ? AnyView(
                    ChatApprovalZone(
                        store: appState.sharedHubStore(),
                        anchoredRecordIDs: currentThreadAnchoredIDs,
                        currentServerSessionID: currentThread?.serverSessionID,
                        ledger: rowStateLedger,
                        onOpenOtherThreadSheet: {
                            presentQuickSheet(.approval)
                        }
                    )
                )
                : nil,
            slashCommandPaletteSlot: AnyView(
                ChatSlashMentionPaletteSlot(
                    composerStore: composerStore,
                    activeResidents: residentSubagents.activeAgents(in: currentThread?.id.uuidString),
                    isLoadingMentionRoster: isLoadingMentionRoster,
                    mentionProfilesProvider: {
                        mergedMentionProfiles(for: currentThread?.id.uuidString)
                    },
                    onSlashCommand: { item in
                        switch item.id {
                        case "close":
                            input = "/close "
                            composerFocusHandle.focusAtEnd()
                        case "branch":
                            input = ""
                            forkCurrentSession()
                        case "context":
                            input = ""
                            presentQuickSheet(.context)
                        case "rollback":
                            input = ""
                            presentQuickSheet(.checkpoint)
                        case "export", "handoff":
                            input = ""
                            presentQuickSheet(.export)
                        case "preview":
                            input = ""
                            presentQuickSheet(.preview)
                        case "retry":
                            input = ""
                            retryLastAnswer()
                        default:
                            input = item.insertText
                            composerFocusHandle.focusAtEnd()
                        }
                    },
                    onFocusAtEnd: {
                        composerFocusHandle.focusAtEnd()
                    },
                    onDismissResident: { agent in
                        residentSubagents.dismiss(id: agent.id)
                        showNotice("已关闭常驻分身 @\(agent.name)")
                    },
                )
            ),
            // 直播舱：只在有「必须动手」的内容时出现——
            // 审批 / 澄清 / 分身·待办卡。
            // 「回复中」归顶栏胶囊；停止归发送键变形；
            // 后台 CLI 步骤不再占输入框上方（大厂口径）。
            liveRunDockVisible: hasLiveRunDock,
            liveRunDockView: {
                guard hasLiveRunDock else { return nil }
                let entry = visibleRunEntry
                let activeRunID = entry?.runID
                let owner = appState.accountGeneration
                return AnyView(
                    ChatLiveRunDockView(
                        interactiveCards: userFacingInteractiveCards,
                        pendingApproval: activeRunApproval,
                        approvalSubmitting: appState.hubLiveToolApprovals.contains { $0.sessionID == entry?.sessionID && $0.runID == activeRunID && $0.id == activeRunApproval?.requestID && appState.runLedger.approvalSubmissions.contains($0.runRequestKey) },
                        pendingClarify: visibleClarify,
                        clarifySubmitting: appState.runLedger.clarifySubmissions.contains(entry?.userEntryID ?? ""),
                        onRespondApproval: { prompt, choice in
                            guard owner == appState.accountGeneration, visibleRunEntry?.userEntryID == entry?.userEntryID else { return }
                            if let activeRunID {
                                respondActiveRunApproval(
                                    runID: activeRunID,
                                    prompt: prompt,
                                    choice: choice
                                )
                            }
                        },
                        onRespondClarify: { prompt, answer in
                            guard owner == appState.accountGeneration, visibleRunEntry?.userEntryID == entry?.userEntryID else { return }
                            if let activeRunID {
                                respondActiveRunClarify(
                                    runID: activeRunID,
                                    prompt: prompt,
                                    answer: answer
                                )
                            }
                        },
                        onTakeover: { target in
                            guard owner == appState.accountGeneration,
                                  visibleRunEntry?.userEntryID == entry?.userEntryID else { return }
                            activeCloudTakeover = target
                        }
                    ).id([owner.uuidString, entry?.userEntryID ?? "", visibleClarify?.serverRequestID ?? "",
                          visibleClarify?.requestID ?? "", visibleClarify?.question ?? ""])
                )
            }(),
            dictation: dictation,
            dictationFailureBarView: dictation.failure.map {
                AnyView(
                    dictationFailureBar($0)
                        .padding(.bottom, OneDayMetrics.spacingS)
                )
            },
            dictationNoticeBarView: dictation.notice.map {
                AnyView(
                    dictationNoticeBar($0)
                        .padding(.bottom, OneDayMetrics.spacingS)
                )
            },
            editBannerArmed: editSentTarget != nil,
            onCancelEditSent: cancelEditSent,
            quoteBarView: pendingQuote.map {
                AnyView(quoteBar($0))
            },
            feedQuoteBarView: pendingFeedQuote.map {
                AnyView(feedQuoteBar($0))
            },
            sourceQuoteBarView: pendingSourceQuote.map {
                AnyView(sourceQuoteBar($0))
            },
            attachmentsCount: attachments.count,
            attachmentsStripView: attachments.isEmpty
                ? nil : AnyView(attachmentsStrip),
            linkPreviewMetadata: linkPreviewProvider.metadata,
            onRemoveLinkPreview: { linkPreviewProvider.clear() },
            quoteSlotOccupied: pendingQuote != nil
                || pendingFeedQuote != nil
                || pendingSourceQuote != nil,
            composerRowView: AnyView(composerRow),
            composerShape: composerShape,
            onComposerTap: { composerFocusHandle.focus() },
            composerCapsuleHeight: $composerCapsuleHeight
        )
        .onChange(of: errorMessage) { _, newValue in
            // G-03（§389）：横幅详情/时刻与
            // errorMessage 同生命周期——字面赋值点
            // （未走 presentError）在此补记出现时
            // 刻；presentError 同点已记者不覆写；
            // 清空时详情/时刻/展开态一并清，不许
            // 上一条的详情残挂到下一条上
            if newValue != nil {
                if errorOccurredAt == nil {
                    errorOccurredAt = Date()
                }
                if let detail = errorDetail {
                    ChatDiagTrace.record("错误详情：\(detail)")
                }
            } else {
                errorDetail = nil
                errorOccurredAt = nil
                errorDetailExpanded = false
            }
        }
    }

    /// body 的 onAppear 闭包体（整段抽出为方法：
    /// 巨链上只留一行调用——闭包内联百行语句曾
    /// 令类型检查器在链上超时，CI 实证 2026-11-20）
    func handleChatAppear() {
        // 进对话即跟一次身份名（AI 可能已在工作区改
        // 过 SOUL／IDENTITY，胶囊不能还挂旧名）
        Task { await appState.refreshIdentitySurfaces(force: true) }
        // H2-a：进对话页刷新朗读可用性（节流在播
        // 放器内；拉不到保持未知、菜单先按未确认
        // 处理，不造假）
        SpeechPlayer.shared.refreshAvailabilityOnAppear(
            appState: appState
        )
        // 0.36.6：语音控制器回调接线——识别文本回
        // 写 input（落稿后即普通草稿、可改可发）；
        // 预备页选键盘听写时聚焦输入框
        dictation.onTextChange = { text, _ in
            if !text.isEmpty, case .playing = SpeechPlayer.shared.machine.state {
                SpeechPlayer.shared.stop()
            }
            input = text
        }
        // 0.36.17：听写发送钮——控制器保证先落稿
        // 回写 input、后触发本回调，本处只管走正
        // 常发送路（send 自带空文/在飞守卫）
        dictation.onSendRequest = {
            send()
        }
        dictation.onUseKeyboardDictation = {
            composerFocusHandle.focus()
        }
        // 按需启动听写，避免后台预热占用资源
        // 0.7.0（D1 主线钦定）：先落钦定——存量钦定且
        // 线程还在则沿用，否则新建本地主线并钦定。
        // （0.30.0 注：0.7.0 的「冷启落点永远先落主
        // 线」已被用户 12:56 录屏纠正作废——落点改
        // 走下方 ChatLandingResolution 恢复上次线
        // 程，本步只保证钦定主线存在、供解析兜底）
        let mainID = ensureMainThread()
        // 0.4.5：同理补消费抽屉线程选择（从其他格开
        // 抽屉选线程切过来时，本页可能尚未挂载、
        // onChange 不重放）
        if let id = appState.router.drawerThreadSelection {
            appState.router.drawerThreadSelection = nil
            currentThreadID = id
        } else if appState.router.pendingChatSessionID == nil {
            // 0.30.0（用户 12:56 录屏点名 Muse 模
            // 型，取代 0.7.0「冷启永远先落主线」）：
            // 落点走 Core ChatLandingResolution——
            // 进程内已在某线程（页签切回）保持、冷
            // 启恢复上次线程、记录失效回主线；显式
            // 回主线只剩抽屉「主线聊天」行一个入口
            switch ChatLandingResolution.landing(
                currentID: currentThreadID,
                lastThreadID: appState.sideChats.lastThreadID,
                existingIDs: threads.map(\.id) + [currentThreadID, appState.sideChats.lastThreadID, mainID]
                    .compactMap { $0 }.filter { threadByLocalID($0) != nil },
                mainThreadID: mainID
            ) {
            case .keep(let id), .restore(let id), .main(let id):
                if currentThreadID != id {
                    currentThreadID = id
                }
            case .none:
                // 当前/上次/主线均不在名单（钦定失败
                // 的极端情形）：沿旧兜底落第一条
                if currentThread == nil {
                    currentThreadID = threads.first?.id
                }
            }
        }
        // 0.36.7：当前线程初始同步为抽屉当前对象
        // 引用（口径同 currentThreadID 变更点；
        // 0.36.29 改经同一同步函数、含频道出处）
        syncDrawerObjectFromCurrentThread()
        consumeGoalTaskHandoffIfNeeded()
        // 台账 148：首现线程同口径解析未读分界锚
        // （onChange 只管其后的切换）
        refreshUnreadAnchor()
        // 本页首次出现时若已有待续聊会话（如从其他格
        // 首次切入），onChange 可能先于挂载发生、在此补消费
        if let id = appState.router.pendingChatSessionID {
            Task { await consumePendingChatSession(id) }
        }
        if appState.router.pendingFirstWowOnboarding {
            Task { await consumePendingFirstWowOnboarding() }
        }
        // 双面联合探活：进聊天页先轻验对话网关（若旧钥匙 401 且有密码会自动静默换票）
        Task { await appState.verifyGatewayReadinessIfNeeded() }
        // 0.27.0：主线链接预热（未链才走；失败原因
        // 落 SideChatStore 设置页可见、发送前还会
        // 再试——旧「失败静默」口径已作废）
        Task { await ensureMainLink() }
        // 恢复失败通知可能在本页出现前已经置位。
        if let deletionNotice =
            appState.sessionDeletionFailureNotice {
            if !noticePresentation.isPresenting {
                showNotice(deletionNotice, tier: .persistent)
            }
            appState.consumeSessionDeletionFailureNotice()
        }
    }

    /// 朗读播放条（台账 183；D1 台账 5 补暂停/继
    /// 续）：形态沿本页条族画法（发丝线＋pageBG＋
    /// gutter 横距，与 noticeBar 同族）；参照
    /// OpenBot voice-call-bar「声音正在出声时、控
    /// 制面就长在输入舱上」——文案（Core 派生）＋
    /// 主钮＋停止次钮常驻可见。主钮随状态机态切
    /// 换：播放中＝暂停、已暂停＝继续（引擎 pause/
    /// play 保断点）；请求中尚无音频实例、无可暂
    /// 停之物，主钮不显、只留停止。停止走 Speech-
    /// Player.stop() 既有出口（与离页/发送/听写共
    /// 用同一停因口）。分工裁定（D1 对位表）：暂
    /// 停/继续只住本条，长按菜单的朗读项保持朗读/
    /// 停止朗读二义，不加第三义
    var speechPlaybackBar: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Image(systemName: MessageActionSymbols.speak)
                .font(.system(size: FrameworkIcon.actionGlyphSize, weight: .medium))
                .foregroundStyle(DesignTokens.accent)
                .accessibilityHidden(true)
            Text(
                SpeechPlayer.shared.machine
                    .playbackBarText ?? ""
            )
            .font(.subheadline.weight(.medium))
            .foregroundStyle(DesignTokens.primaryText)
            .lineLimit(1)
            Spacer(minLength: OneDayMetrics.spacingS)
            switch SpeechPlayer.shared.machine.state {
            case .playing:
                speechBarButton(
                    symbol: MessageActionSymbols.speakPause,
                    title: "暂停", label: "暂停朗读",
                    style: DesignTokens.primaryText
                ) { SpeechPlayer.shared.pause() }
            case .paused:
                speechBarButton(
                    symbol: MessageActionSymbols.speakResume,
                    title: "继续", label: "继续朗读",
                    style: DesignTokens.primaryText
                ) { SpeechPlayer.shared.resume() }
            case .requesting, .idle, .failed:
                EmptyView()
            }
            speechBarButton(
                symbol: MessageActionSymbols.speakStop,
                title: "停止", label: "停止朗读",
                style: DesignTokens.secondaryText
            ) { SpeechPlayer.shared.stop() }
        }
        .padding(.horizontal, OneDayMetrics.spacingM)
        .frame(height: 40)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .padding(.bottom, OneDayMetrics.spacingS)
    }

    /// 播放条按钮画法（D1：主钮/停止钮同族单源）：
    /// 图标＋文案横排，命中域 44（条族审计口径）——
    /// 字形行高不变、命中纵向撑满条高
    func speechBarButton(
        symbol: String, title: String, label: String,
        style: some ShapeStyle, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: OneDayMetrics.spacingXS) {
                Image(systemName: symbol)
                    .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .regular))
                Text(title)
                    .font(.subheadline)
            }
            .foregroundStyle(style)
            .frame(minHeight: OneDayMetrics.minTapTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .buttonStyle(.odPressable)
    }

    /// 回到底部圆钮（0.2.4 曾换原生玻璃；0.3.8 第 28 条
    /// 浮件统一白浮纸——圆钮全体同画法；外壳结构包
    /// §178：本体材质由白浮纸改回系统玻璃
    /// .glassEffect(.regular)——与顶栏圆钮（本文件
    /// 1076/1122）同画法，属材质换代、与边缘溶化带
    /// 样式无关；34 视觉盘/44 命中域/角标层全不动）
    /// 回底按钮采用系统圆形玻璃，未读数另挂角标。
    /// 0.41.0（收口批）：离底未读角标——计数出自 Core
    /// AwayUnreadCounter（displayText 封顶 99+），挂视
    /// 觉盘右上；点钮即清零（回底的 ingest 随后以在底
    /// 事实复核、水位推进，不双计）
    func scrollToBottomButton(
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.selection()
            action()
            awayUnread.reset()
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .semibold))
                .foregroundStyle(DesignTokens.sheetBackground)
                .frame(width: 34, height: 34)
                .background(DesignTokens.primaryText, in: Circle())
                .overlay(alignment: .topTrailing) {
                    if let badge = awayUnread.displayText {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            // 第 85 条（BC-1）：角标改走主钮
                            // 正道配对 primaryPale＋onPrimary
                            // （旧白字压 primaryFill 暗档 2.33）
                            .foregroundStyle(DesignTokens.onAccent)
                            .padding(.horizontal, OneDayMetrics.spacingXS)
                            .frame(minWidth: 17, minHeight: 17)
                            .background(
                                DesignTokens.cardSurface, in: Capsule()
                            )
                            .offset(x: 5, y: -5)
                            .accessibilityHidden(true)
                    }
                }
                // 0.23.0（命中域审计）：视觉盘 34 不变、
                // 命中域外扩 44（与顶栏圆钮同口径）
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel(
            awayUnread.count > 0
                ? "回到底部，\(awayUnread.count) 条新消息"
                : "回到底部"
        )
    }

    // MARK: - 新承载（§257 换代包 3）


    // MARK: - 原生重建面（§291 R1）

    /// 原生面列表：根容器（ChatNativeListView，
    /// R2 起输入舱收编入容器子托管、落位 §302
    /// 起回 §194 通知帧顶常量形态）＋顶簇宿主 overlay
    /// （§195 不变）＋跟随处理链（与 gen3 面同一
    /// 条链——链内命令经 surface* 分发器派生到当
    /// 前面，见各共享函数）。页面级修饰在
    /// chatSurface 链上共享，本面只管列表本体与回
    /// 底钮浮层
    private var processViewportHeight: CGFloat {
        max(0, nativeHandle.containerHeight - nativeFedTopInset - nativeHandle.bottomInset)
    }

    var nativeListSurface: some View {
        // §331：量测台发布代次入 body 依赖——后台
        // 量测回填缓存后 bump、本面以确定高重喂
        _ = rowMeasureDesk.publishedRevision
        let fedRows = nativeRows()
        return ChatNativeListView(
            rows: fedRows,
            // §374 步骤 2 转正：开关开时本趟变更集
            // （nativeRows 内追踪器 ingest 刚产出、
            // 存 lastChangeSet）一并交付控制器走
            // applyChanges；关时 nil、旧路 apply
            changeSet: chatListIncrementalEnabled
                ? feedChangeTracker.lastChangeSet
                : nil,
            layout: ChatNativeLayout(
                horizontalPadding: OneDayMetrics.chatMessageGutter,
                topPadding: OneDayMetrics.spacingM,
                bottomPadding: OneDayMetrics.spacingS,
                rowSpacing: OneDayMetrics.chatTurnGap,
                arrowTrailing: OneDayMetrics.spacingM,
                arrowGapAboveComposer: 8,
                arrowSize: OneDayMetrics.minTapTarget
            ),
            // 喂入（§293 R2 收口）：顶留位＝窗口顶
            // 安全区实测＋顶簇实高（§195 记账不
            // 变）；底侧不再喂数——舱内容本体交容
            // 器子托管（落位由容器内 §302 通知帧
            // 顶常量驱动），底 inset 由容器以舱实
            // 测帧派生。§194 快照（kbSnapshot）自
            // §302 起在本面同源供数：容器内同一通
            // 知解析点经 keyboardFrame 绑定喂本页
            // kbFrameUpdate（与旧面 ComposerGuide-
            // Host 同一口径、同一份快照）——R2 期
            // 「快照与本面脱钩」就此收口（定因 K2）
            // §321：顶留位改认顶簇底缘实测单源
            // （nativeFedTopInset：量得即认顶簇在窗
            // 口里的真实底边、未量得回落上方 §195
            // 相加口径）——治 .65 真机录屏「列表顶
            // 部滑到浮动顶栏下被遮」：旧相加口径的
            // 两个种子数在本面无同源实测兜底（顶安
            // 全区种子在本面无回写者），与顶簇真实
            // 底边可差一整段安全区量级
            topInset: nativeFedTopInset,
            bottomMargin: OneDayMetrics.spacingM,
            composerView: AnyView(
                bottomBar(
                    showsArrowRow: false,
                    onScrollToBottom: {
                        scrollToBottom(
                            animated: true
                        )
                    }
                )
            ),
            keyboardFrame: $kbFrameUpdate,
            arrowView: surfaceArrowView,
            handle: nativeHandle,
            callbacks: nativeCallbacks,
            edgeScrollHandle: listScrollHandle,
            // 台账 190②：就地量测口——布局提供者
            // 对将入视口的临界行经此同步取确定高
            // （量测台 measureNow，单行毫秒级）
            exactHeightProvider: { rowKey in
                rowMeasureDesk.measureNow(rowKey: rowKey)
            }
        )
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.thinMaterial)
                .frame(height: nativeFedTopInset)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black, location: 0.43),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea(edges: [.top, .bottom])
        .overlay { topBarHostOverlay }
        .overlay(alignment: .top) { floatingToastOverlay }
        .onChange(of: currentThread?.entries.count) { _, _ in
            applyBottomProximity(
                distance: bottomDistanceRecorder.latest
            )
            // 位置由列表在布局变化前采集，避免落定后用上一拍的距离抢回滚动。
            feedAwayUnread()
        }
        .onChange(of: sendPinToken) { _, _ in
            // noteOwnSend 只取末条 id 立水位：线性取最新
            // 条目即可，不在发送帧再整表排序（2026-12-06）
            let newest = currentThread?.entries.max {
                $0.createdAt < $1.createdAt
            }
            awayUnread.noteOwnSend(
                entryIDs: newest.map { [$0.id] } ?? []
            )
            isNearBottom = BottomFollowPolicy.nearBottomAfterOwnSend()
            scrollToBottom(animated: false)
        }
        .onChange(of: currentThreadID) { oldID, newID in
            handleThreadSwitch(oldID: oldID, newID: newID)
        }
        // 主题换色一次失效（320）：nativeRowStyleKey 是主题＋
        // 覆盖＋字号的指纹，主题一变即变——不等滚动/新消息触
        // 发重配，直接令控制器一次失效全部可见行（滚动冻结
        // 不拦纯换色，见 invalidateThemeNow）。
        .onChange(of: nativeRowStyleKey) { _, _ in
            nativeHandle.invalidateThemeNow()
        }
        // §293（R2／H8）→§302：本面在 ChatView 侧
        // 仍不订阅键盘通知、不走键盘锚定挂账链
        // （anchorToBottomAfterKeyboardCarrier 一
        // 族是 §194 时代的补偿机制）——键盘升降
        // 的跟随由容器内通知链承接：容器自持订阅
        // 以帧顶常量驱动舱帧（§302 回 §194 形
        // 态）→容器布局拍逐帧对账 inset→在底同拍
        // 钉底（ChatRootViewController viewDid-
        // LayoutSubviews）。快照供数同出容器内解
        // 析点（keyboardFrame 绑定，见上方喂入
        // 注），本页根 onChange(kbFrameUpdate) 整
        // 包入快照与旧面共用、不分面。gen3 面同
        // 链照旧（其订阅在 gen3 面内）
        // §503：聊天文字大小档的环境覆盖（与量测 facets
        // 同读 dynamicTypeSize 计算口、单源不分叉）
        .dynamicTypeSize(dynamicTypeSize)
    }

    /// 原生面回调：与 carrierCallbacks 同式——几何
    /// 读数先同步进引用匣、判定推下一拍；读数源换
    /// 原生句柄
    var nativeCallbacks: ChatNativeListCallbacks {
        let owner = currentThreadID
        return ChatNativeListCallbacks(
            onScrollGeometry: {
                bottomDistanceRecorder.latest =
                    nativeHandle.latestDistance
                bottomDistanceRecorder.contentEndVisible =
                    nativeHandle.contentEndVisible
                bottomDistanceRecorder.containerHeight =
                    nativeHandle.containerHeight
                bottomDistanceRecorder.bottomInset =
                    nativeHandle.bottomInset
                DispatchQueue.main.async {
                    guard owner == currentThreadID else { return }
                    applyBottomProximity(
                        distance: bottomDistanceRecorder.latest
                    )
                    evaluateSettleOnEvent()
                }
            },
            onTopVisibleEntry: { entryID in
                // 台账 190①：顶可见行锚同步报量测
                // 台（方向感知投单的输入；只记账、
                // 不触发重渲，与本回调的几何读数同
                // 纪律）；行键与 nativeEntryRow 同源
                if let entryID {
                    rowMeasureDesk.noteTopVisible(
                        rowKey: timelineRowKey(for: entryID)
                    )
                }
                DispatchQueue.main.async {
                    guard owner == currentThreadID else { return }
                    if topVisibleEntryID != entryID {
                        topVisibleEntryID = entryID
                    }
                }
            },
            onBlankTap: {
                composerFocusHandle.dismiss()
            },
            threadID: owner,
            initialAnchor: { owner.map { threadAnchor($0) } ?? .bottom },
            onDragBegin: { cancelPendingScroll() }
        )
    }


    /// 容器 overlay 回底钮的视图供给：显隐与角标与
    /// 旧承载同一派生（showsBackToBottomButton＋
    /// AwayUnreadCounter），钮本体与旧承载共用同一
    /// 构建（scrollToBottomButton），只有承载与动
    /// 作口换
    var surfaceArrowView: AnyView? {
        guard showsBackToBottomButton else { return nil }
        return AnyView(
            scrollToBottomButton(action: {
                scrollToBottom(animated: true)
            })
        )
    }


    // MARK: 新承载行构建


    // MARK: 原生面行构建（§291 R1）

    /// 原生面行集组装：落定行全集与 carrierRows()
    /// 同源同序（渲染计划条目/工具组→直播区→回
    /// 告卡→审批区→空状态）。直播区自 R2 起逐项
    /// 入快照（§293，见 nativeLiveRow）；R1 期曾
    /// 整段一块以 live-zone 不透明 item 喂入，该
    /// 形态自此退役。§325 起修订值口径换结构化
    /// 派生（条目快照/卡与通知编码本体/锚定集本
    /// 体逐值入账），不再复用 gen3 的版本与估算
    func nativeRows() -> [ChatNativeRow] {
        _ = fileMetadataStore.existenceByPath.count
        _ = deliveryStore.metaResults.count
        _ = deliveryStore.metaRevision
        // 卡顿探针（2026-11-20）：每趟喂入耗时＋行
        // 构建/复用数——只记账、无行为影响
        let probeToken = ChatLagProbe.beginFeedPass()
        let probeBuildBase = nativeRowMemo.buildCount
        let probeReuseBase = nativeRowMemo.reuseCount
        defer {
            #if DEBUG
            if let id = currentThreadID { ChatLagProbe.reachedNavigation("thread-\(id)", metric: "thread-rows-ready") }
            #endif
            ChatLagProbe.endFeedPass(
                probeToken,
                built: nativeRowMemo.buildCount
                    - probeBuildBase,
                reused: nativeRowMemo.reuseCount
                    - probeReuseBase,
                streaming: isStreaming
            )
        }
        var rows: [ChatNativeRow] = []
        // §329：行高合成器（每趟行构建现建——环境
        // 口径[字阶/粗体/屏宽]与本趟同值；账本为
        // 本视图 @State、跨趟同实例）
        let composer = ChatNativeRowHeightComposer(
            screenWidth: UIScreen.main.bounds.width,
            horizontalPadding: OneDayMetrics.chatMessageGutter,
            sizeCategory: dynamicTypeSize
                .contentSizeCategory,
            boldText: environment.legibilityWeight == .bold,
            displayScale: UIScreen.main.scale,
            ledger: rowStateLedger,
            hubStore: appState.sharedHubStore(),
            turnState: appState.turnState,
            agentDisplayName: appState.agentDisplayName,
            emptyStateAvatarSize: avatarTier
                .emptyStatePointSize
        )
        // 样式键每趟只算一份（旧形态逐行重算）：行
        // 修订与备忘戳共用本值
        let styleKey = nativeRowStyleKey
        // §362：本趟在席条目集（行构建备忘趟末清账用）
        var seenEntryIDs: Set<UUID> = []
        var previousGapInput: ChatRowGapInput?
        var nextTurnIndex: Int?
        let waiting = currentThreadID.flatMap {
            ChatEngine.awaitingResponse(threadID: $0, entries: appState.runLedger.entries)
        }
        let displayedOwner = ownsLiveRows ? activeRunUserEntryID : waiting?.userEntryID
        var liveCorrections: [(id: UUID, timestamp: TimeInterval)] = []
        if let thread = currentThread {
            let plan = renderPlan(for: thread)
            func gapInput(_ item: EntryRenderItem) -> ChatRowGapInput? {
                guard case .entry(let entry) = item else { return nil }
                return ChatRowGapInput(
                    role: entry.role,
                    isPlainBubble: entry.toolCardData == nil && !entry.isSystemAnchored
                        && entry.content.contains { !$0.isWhitespace },
                    hasDivider: plan.dividers[entry.id] != nil || entry.id == unreadAnchorEntryID
                )
            }
            let projection = displayedTurnProjection(for: thread, plan: plan)
            let turnSteps = projection.steps
            let visibleItems = projection.covered.isEmpty ? plan.items
                : plan.items.filter { !projection.covered.contains($0.id) }
            let inputs = visibleItems.map(gapInput)
            let liveInput: ChatRowGapInput? = ownsLiveRows
                && (liveTurnStore.hasPublishedText || !liveTurnStore.sealedTextSegments.isEmpty)
                && !hasPersistedOpenAssistantPartial()
                ? .init(role: "assistant", isPlainBubble: true, hasDivider: false) : nil
            var lastUserEntryID: UUID?
            for (index, item) in visibleItems.enumerated() {
                switch item {
                case .entry(let entry):
                    seenEntryIDs.insert(entry.id)
                    if entry.startsChatTurn {
                        if nextTurnIndex == nil, let displayedOwner, lastUserEntryID?.uuidString == displayedOwner {
                            nextTurnIndex = rows.count
                        }
                        lastUserEntryID = entry.id
                    } else if entry.role == "user", entry.turnPartRole == "steer",
                              let token = activeRunUserEntryID,
                              (entry.turnOwnerID ?? lastUserEntryID)?.uuidString == token {
                        liveCorrections.append((entry.id, entry.createdAt.timeIntervalSinceReferenceDate))
                    }
                    guard let gapInput = inputs[index] else { continue }
                    let next = index + 1 < inputs.count ? inputs[index + 1] : liveInput
                    let joinsBelow = next.map { ChatRowGrouping.gapKind(previous: gapInput, current: $0) == .group } ?? false
                    let gapKind = ChatRowGrouping.gapKind(
                        previous: previousGapInput,
                        current: gapInput
                    )
                    previousGapInput = gapInput
                    if ownsLiveRows, livePartialEntryIDs.contains(entry.id) {
                        if isRestoredAnswerText(entry), liveTurnStore.hasPublishedText { continue }
                        if entry.turnPartRole == "partialThought", !liveTurnStore.structureParts.isEmpty { continue }
                        if entry.turnPartRole == "partialFile",
                           let blocks = MessageBlockCodec.decodeEnvelope(entry.content),
                           blocks.contains(where: { block in
                               guard case .file(let file) = block else { return false }
                               return liveTurnStore.turnParts.fileParts.contains { $0.fileID == file.fileID }
                           }) { continue }
                    }
                    if let summary = turnSteps[entry.id] {
                        rows.append(turnStepsRow(summary, styleKey: styleKey, composer: composer))
                    }
                    if let joined = projection.joinedText[entry.id] {
                        rows.append(joinedAssistantRow(
                            entry, text: joined, memberIDs: projection.members[entry.id] ?? [],
                            composer: composer, styleKey: styleKey,
                            gapKind: gapKind, joinsBelow: joinsBelow,
                            belowProcess: turnSteps[entry.id] != nil))
                        continue
                    }
                    rows.append(nativeEntryRow(
                        entry,
                        dividerText: plan.dividers[entry.id],
                        sources: plan.sources[entry.id] ?? [],
                        optionsCard: optionsCardHeightInput(
                            for: entry, in: thread
                        ),
                        composer: composer,
                        styleKey: styleKey,
                        gapKind: gapKind, joinsBelow: joinsBelow,
                        belowProcess: turnSteps[entry.id] != nil
                    ))
                case .traceGroup(let entries):
                    previousGapInput = nil
                    for entry in entries {
                        seenEntryIDs.insert(entry.id)
                    }
                    for entry in entries {
                        if let summary = turnSteps[entry.id] {
                            rows.append(turnStepsRow(summary, styleKey: styleKey, composer: composer))
                        }
                    }
                }
            }
        }
        // 待发状态由本条气泡呈现。只有本会话拥有的轮次可以读取直播数据。
        if ownsLiveRows {
            var liveRows = liveStreamingRows(composer: composer, styleKey: styleKey)
            if !liveTurnStore.turnParts.isSettled,
               !liveTurnStore.hasOpenPublishedText,
               let activity = agentActivity() {
                let row = liveActivityRow(activity, styleKey: styleKey, composer: composer)
                if !liveRows.contains(where: { $0.key == row.key }) { liveRows.append(row) }
            }
            // A restored partial and the live process share a key. Prefer the
            // live row without removing a different turn's history.
            for row in liveRows where row.key.hasPrefix("thinking-") {
                if let old = rows.firstIndex(where: { $0.key == row.key }) {
                    rows.remove(at: old)
                    if let index = nextTurnIndex, old < index { nextTurnIndex = index - 1 }
                }
            }
            // Preserve already closed segments above the correction. The open
            // answer follows all accepted corrections and precedes queued turns.
            var remaining = liveRows[...]
            for correction in liveCorrections {
                guard let index = rows.firstIndex(where: { $0.represents(correction.id) }) else { continue }
                let earlier = remaining.prefix { ($0.completedSegmentAt ?? .infinity) <= correction.timestamp }
                if !earlier.isEmpty {
                    rows.insert(contentsOf: Self.groupedLiveRows(earlier), at: index)
                    if let end = nextTurnIndex { nextTurnIndex = end + earlier.count }
                    remaining = remaining.dropFirst(earlier.count)
                }
            }
            rows.insert(contentsOf: Self.groupedLiveRows(remaining), at: nextTurnIndex ?? rows.count)
        } else if let waiting, let id = UUID(uuidString: waiting.userEntryID),
                  seenEntryIDs.contains(id), !settledStepsAlreadyVisible(token: waiting.userEntryID) {
            let key = Self.thinkingRowKey(token: waiting.userEntryID)
            if !rows.contains(where: { $0.key == key }) {
                var revision = ChatNativeRowRevision()
                revision.addText(styleKey)
                revision.addText("awaiting-response")
                let label = waiting.awaitingResponseText
                revision.addText(label)
                let row = ChatNativeRow(
                    key: key, entryID: nil, revision: revision,
                    height: OneDayMetrics.minTapTarget, heightIsProvisional: true,
                    gapBefore: OneDayMetrics.chatGroupGap, makeView: {
                        AnyView(ProcessDisclosureHeader(
                            title: label, meta: nil, expanded: false,
                            onToggle: nil, processing: true
                        ).accessibilityIdentifier("chat.awaitingResponse"))
                    })
                rows.insert(row, at: nextTurnIndex ?? rows.count)
            }
        }
        if ChatEmptyState.shows(
            threadIsNil: currentThread == nil,
            entryCount: currentThread?.entries.count ?? 0,
            isStreaming: isStreaming
        ) {
            let currentStarters = StarterSuggestionsAssembly.currentSuggestions(
                appState: appState,
                explorationSeed: starterExplorationSeed
            )
            var emptyRevision = ChatNativeRowRevision()
            emptyRevision.addText(styleKey)
            emptyRevision.addCount(starterExplorationSeed)
            for item in currentStarters {
                emptyRevision.addText(item.key)
                emptyRevision.addText(item.title)
                emptyRevision.addText(item.subtitle)
            }
            if input.isEmpty {
                rows.append(
                    ChatNativeRow(
                        key: "empty-suggestions",
                        entryID: nil,
                        revision: emptyRevision,
                        height: composer.emptySuggestionsHeight(suggestions: currentStarters.map { ($0.title, $0.subtitle) }),
                        makeView: { AnyView(emptyStateSuggestions) }
                    )
                )
            }
            if showsModelSetupCard {
                rows.append(
                    ChatNativeRow(
                        key: "empty-modelsetup",
                        entryID: nil,
                        revision: emptyRevision,
                        height: composer.modelSetupCardHeight(),
                        makeView: {
                            AnyView(
                                modelSetupCard.padding(
                                    .top, OneDayMetrics.spacingL
                                )
                            )
                        }
                    )
                )
            }
        }
        // 治本优化：styleKey 已在各行构造点直接折入 revision（条目/工具组/回告/空态/直播），
        // 彻底删除旧的 O(N) `rows.map` 全表克隆循环，保住 nativeRowMemo 零分配复用红利。
        // §331：本趟收集的量测工单统一投递（逆序
        // ——最新行先量先就绪）
        rowMeasureDesk.flushCollected()
        // 行描述备忘趟末清账：只留本趟在席行键
        nativeRowMemo.prune(
            keeping: Set(rows.map(\.key))
        )
        // §362：行构建备忘同趟清账（只留在席条目）
        rowBuildMemo.prune(keeping: seenEntryIDs)
        // §374 影子比对（开关开时）：新路变更集与
        // 旧路修订差集逐趟对账入影子账；喂入仍走
        // 本行数组旧路、控制器一行不动
        if chatListIncrementalEnabled {
            feedChangeTracker.ingest(rows: rows)
        }
        return rows
    }

    /// 原生面条目行：与 carrierEntryRow 同键（落
    /// 定映射命中沿用流式行键），只换行描述类型。
    /// §325（B 档）：单渲染路径——全体落定行统一
    /// 托管（R3 散文规格/原生 cell 退役，资格判定
    /// nativeProseSpec 整件删除）；修订值由条目模
    /// 型全字段快照结构化派生（ChatNativeRowRevi-
    /// sion.entry 单点），环境侧输入（分隔/点亮/
    /// 选区/样式键）同列入账——不再有手折版本哈
    /// 希与产物层行高估算
    func nativeEntryRow(
        _ entry: ChatEntry, dividerText: String?,
        sources: [MessageSource],
        optionsCard: OptionsCardHeightInput? = nil,
        composer: ChatNativeRowHeightComposer,
        styleKey: String,
        gapKind: ChatRowGapKind = .turn, joinsBelow: Bool = false,
        belowProcess: Bool = false
    ) -> ChatNativeRow {
        let key = timelineRowKey(for: entry.id)
        // 台账 148：NEW 分界线只挂未读锚条目（本次
        // 观看定格，见 refreshUnreadAnchor）
        let showsUnread = entry.id == unreadAnchorEntryID
        // History also has stream-prefixed keys. Only a real handoff keeps
        // its SwiftUI Markdown renderer and the live measurement contract.
        let streamed = entry.role == "assistant" && streamSettleMap.rowKey(for: entry.id) != nil
        var plainHandoff = false
        // 2026-11-20 卡顿修复包：修订基段每趟只建
        // 一遍——量测键与行修订共用同一基段（旧形
        // 态两路各建一份全量快照、是每遍双构建的
        // 一半）；行修订＝基段＋点亮/样式键尾段
        // §362：基段走行构建增量备忘——快照验证命
        // 中直取账面前缀（未变行免全文哈希）；Prod-
        // ucts 穿线给下方备忘键组装（facet 扫描派
        // 生同账），本趟本行只验证一次
        let buildProducts = rowBuildMemo.products(for: entry)
        var baseRevision = rowBuildMemo.baseRevision(
            products: buildProducts,
            dividerText: dividerText,
            showsUnreadDivider: showsUnread
        )
        let pendingFiles = outgoingFileUpload(for: entry)?.files ?? []
        if entry.role == "user" {
            baseRevision.addFlag(Self.isOutboxWaitingState(entry.sendState))
            for file in pendingFiles {
                baseRevision.addText(file.name)
                baseRevision.addCount(file.size)
            }
        }
        // D4 (§349): the source set folds into the
        // shared base revision -- the measure key and
        // the row revision share this base, so a
        // changed source set re-keys both the measure
        // job and the row description in the same pass
        for source in sources {
            baseRevision.addText(source.url)
            baseRevision.addText(source.title)
        }
        // 文件/图片存在性回读结果折入 baseRevision，确保
        // 即使回读前后行高恰好不变，UICollectionView 也会
        // 同步 reconfigure 该 cell 刷新图片或文件牌呈现。
        var existencePaths = Set(entry.remoteImagePaths)
        for rawPath in entry.remoteFilePaths {
            existencePaths.insert(
                FileLineAnchor.split(pathWithAnchor: rawPath).path
            )
        }
        if entry.role != "user", entry.traceKey == nil, entry.echoKey == nil {
            let scans = EntryScanMemo.scans(
                entryID: entry.id,
                content: entry.content,
                remoteImagePaths: entry.remoteImagePaths
            )
            existencePaths.formUnion(scans.inlineCandidates.map(\.path))
            existencePaths.formUnion(scans.standalonePaths)
            if let wholePathRef = FileRefDetector.wholeMessagePath(in: scans.text) {
                existencePaths.insert(wholePathRef.path)
            }
        }
        for path in existencePaths.sorted() {
            let code: String
            switch fileMetadataStore.existence(for: path) {
            case .exists: code = "e"
            case .missing: code = "m"
            case .unverified: code = "u"
            case nil: code = "-"
            }
            baseRevision.addText("\(path):\(code)")
        }
        if entry.role != "user", entry.traceKey == nil, entry.echoKey == nil {
            let assistantScans = EntryScanMemo.scans(
                entryID: entry.id,
                content: entry.content,
                remoteImagePaths: entry.remoteImagePaths
            )
            if streamed {
                // Reuse the row's existing scan so ordinary Markdown links,
                // lists and code blocks keep their live height too. A real
                // attachment, citation or control needs its own measurement.
                plainHandoff = !showsUnread && dividerText == nil && sources.isEmpty
                    && optionsCard == nil && entry.reactions.isEmpty
                    && reactionBarSession?.entryID != entry.id && entry.remoteImagePaths.isEmpty
                    && entry.remoteFilePaths.isEmpty && entry.imageData == nil && entry.imageDatasData == nil
                    && entry.toolCardData == nil && !entry.isSystemAnchored && !entry.content.isEmpty
                    && assistantScans.text == entry.content && assistantScans.envelopeFiles == nil
                    && assistantScans.cards.isEmpty && assistantScans.inlineCandidates.isEmpty
                    && assistantScans.deliveryIDs.isEmpty && assistantScans.cloudComputer.targets.isEmpty
                    && !entry.content.contains("![")
                    && (!entry.content.contains("/") || (
                        FileRefDetector.wholeMessagePath(in: entry.content) == nil
                            && FileRefDetector.detectStandaloneAnchored(in: entry.content, excluding: []).isEmpty))
            }
            for deliveryID in assistantScans.deliveryIDs {
                switch deliveryStore.metaResult(for: deliveryID) {
                case .loaded(let meta):
                    baseRevision.addText("dlv:\(deliveryID):\(meta.status.rawValue):\(meta.kind):\(meta.path)")
                case .notFound:
                    baseRevision.addText("dlv:\(deliveryID):nf")
                case .failed(let message):
                    baseRevision.addText("dlv:\(deliveryID):err:\(message)")
                case nil:
                    baseRevision.addText("dlv:\(deliveryID):-")
                }
            }
        }

        // §331：行高先查整行备忘（命中＝确定高）；
        // 未命中投量测台后台预排版、当趟用上次高/
        // 兜底高，回填后经发布代次以确定高重喂
        let memoKey = composer.entryMemoKey(
            baseRevision: baseRevision, entry: entry,
            buildProducts: buildProducts,
            optionsCard: optionsCard
        )
        let resolved = rowMeasureDesk.resolve(
            memoKey: memoKey, rowKey: key,
            fallback: ChatNativeRowHeightComposer
                .fallbackHeight
        )
        if resolved.needsJob && !plainHandoff {
            rowMeasureDesk.collect(
                composer.makeEntryMeasureJob(
                    for: entry,
                    dividerText: dividerText,
                    showsUnreadDivider: showsUnread,
                    sources: sources,
                    optionsCard: optionsCard,
                    pendingFileNames: pendingFiles.map(\.name),
                    memoKey: memoKey, rowKey: key
                )
            )
        }
        // §407（预排版步骤 1·预定高）：本会话刚发
        // 出的用户行不等后台回填——工单已收集/在飞
        // 时就地同步量测（measureNow 同口：单行毫
        // 秒级、与量测台同源同值），入列即确定终
        // 态高；台上无单可量（极端时序）时回落既有
        // 预计算/兜底口径。作用域只限本会话新行：
        // 历史行同步量测会把成本压回主线程、正是
        // 量测台要避的，故不扩围
        var feedIsExact = resolved.isExact
        var urgentHeight: CGFloat? = nil
        let isDelegationReceipt = AsyncDelegationCallbackParser.receipt(
            role: entry.role, content: entry.content
        ) != nil
        let isRichInlineCard = entry.toolCard != nil || isDelegationReceipt
            || (entry.role == "assistant" && entry.content.first == "{" && entry.content.contains("\"content_blocks\""))
            || (entry.role == "user" && AsyncDelegationCallbackParser.isSystemCallback(entry.content))
        if !resolved.isExact,
           (isRichInlineCard || (entry.role == "user" && sessionSentEntryIDs.contains(entry.id))) {
            urgentHeight = rowMeasureDesk.measureNow(
                rowKey: key
            )
            if urgentHeight != nil {
                feedIsExact = true
            }
        }
        let highlighted = entry.id == anchorHighlightEntryID || entry.id == findController.highlightEntryID
        var feedHeight = resolved.height
        if plainHandoff {
            feedHeight = composer.markdownHeight(entry.content, wide: false) + OneDayMetrics.bubblePaddingV * 2
            feedIsExact = true
        } else if let urgentHeight {
            feedHeight = urgentHeight
        } else if !resolved.isExact, !isRichInlineCard,
           let product = entryLayoutProduct(entry),
           let precomputed = composer
            .precomputedEntryHeight(
                for: entry, dividerText: dividerText,
                showsUnreadDivider: showsUnread,
                sources: sources,
                optionsCard: optionsCard,
                product: product
            ) {
            feedHeight = precomputed
        } else if !resolved.isExact, isRichInlineCard {
            // 卡片本体保持紧凑固定高（详情走独立 Sheet），兜底高度与紧凑态对齐，避免底部大段空白
            feedHeight = isDelegationReceipt ? AsyncDelegationCallbackParser.receiptHeight : max(feedHeight, 136)
        }
        let latest = composerStore.sendFlight.latestMessage
        let flightMessage = latest?.id == entry.id && !entry.sendFailed && entry.sendState != .failed
            && !entry.isVaultReceipt ? latest : nil
        if flightMessage != nil {
            feedHeight += SendFlightMessage.receiptHeight + SendFlightMessage.spacing
        }
        // 行描述备忘戳：构建输入全量（量测键含修订
        // 基段摘要＋facet 摘要＋环境指纹；落定高；
        // 点亮；样式键）——戳不变整行复用上趟描述，
        // makeView/行菜单（含 plainText 提取）只在
        // 戳变时重建。戳内高用最终喂入高（§335：
        // 预计算值变即戳变、行描述随之重建）
        // §503：查找着色口同折入戳——命中行带查询
        // 字面、非命中行恒 "-"，查询/命中集一变命
        // 中行戳变重建（着色增减的唯一失效路）
        let findHL = findHighlightQuery(for: entry.id)
        // 间距档折入行描述戳（2026-12-02 组间距
        // 包）：前距由邻行决定、不入量测键（高与距
        // 无关）——只入描述戳，邻行增删致档位翻转
        // 时本行描述重建、布局匣间距账随之对账
        let joins = ChatBubbleJoins(above: gapKind == .group, below: joinsBelow)
        let stamp = "\(memoKey)|\(feedHeight)|\(joinsBelow)"
            + "|\(highlighted ? "1" : "0")|\(styleKey)"
            + "|F:\(findHL ?? "-")"
            + "|G:\(gapKind == .group ? "g" : "t")|\(belowProcess)|\(streamed)|\(plainHandoff)"
            // 纸飞机回执呈现段（2026-12-12 362 复
            // 查）：发送状态/宽限唤醒变即重建本行，
            // 排队→发送中→已送达文案不许被备忘戳冻住
            + "|P:\(flightMessage == nil ? "-" : "\(entry.sendState?.rawValue ?? "nil")/\(sendingLabelWakeEpoch)")"
        // §374 影子记账（开关开时）：本行验证基入
        // 追踪器账——快照取本趟已验证的 Products
        // （本行只验证一次的穿线纪律不变）、环境
        // 尾段与喂入高取本行现值；关时零记账
        if chatListIncrementalEnabled {
            feedChangeTracker.noteEntryBasis(
                ChatFeedEntryBasis(
                    entryID: entry.id,
                    snapshot: buildProducts.snapshot,
                    dividerText: dividerText,
                    showsUnreadDivider: showsUnread,
                    sources: sources,
                    highlighted: highlighted,
                    styleKey: styleKey,
                    joins: joins,
                    feedHeight: feedHeight,
                    heightIsProvisional: !feedIsExact
                )
            )
        }
        return nativeRowMemo.row(key: key, stamp: stamp) {
            var revision = baseRevision
            revision.addFlag(highlighted)
            revision.addText(styleKey)
            revision.addText(findHL.map { "find:\($0)" })
            let menuEnabled = !entry.content.isEmpty
                || !entry.allImageDatas.isEmpty
                || !entry.remoteImagePaths.isEmpty
                || !entry.remoteFilePaths.isEmpty || !pendingFiles.isEmpty
            revision.addFlag(flightMessage != nil)
            revision.addFlag(joins.above)
            revision.addFlag(joins.below)
            return ChatNativeRow(
                key: key,
                entryID: entry.id,
                revision: revision,
                height: feedHeight,
                // 台账 190②：非确定高（未量测/上次
                // 高顶替）标临界——布局提供者对将入
                // 视口的临界行就地量测给确定高
                heightIsProvisional: !feedIsExact,
                // 同组小距覆盖（2026-12-02 组间距
                // 包）：turn 档传 nil＝布局匣默认轮
                // 间距，间距值单源在 OneDayMetrics
                gapBefore: ChatNativeRow.bubbleGap(joined: joins.above, belowProcess: belowProcess),
                streamBubble: plainHandoff ? .init(text: entry.content, style: styleKey) : nil,
                makeProse: {
                    guard !streamed, flightMessage == nil else { return nil }
                    var prosePayload = nativeProsePayload(
                        for: entry,
                        dividerText: dividerText,
                        showsUnreadDivider: showsUnread,
                        sources: sources,
                        optionsCard: optionsCard,
                        highlighted: highlighted,
                        findHL: findHL
                    )
                    prosePayload?.joins = joins
                    return prosePayload
                },
                makeContextMenuData: menuEnabled && !isDelegationReceipt ? { actionSheetData(for: entry) } : nil,
                contextMenuAlignsTrailing: entry.role == "user" && !AsyncDelegationCallbackParser.isSystemCallback(entry.content),
                makeView: {
                    AnyView(
                        entryRowContent(
                            entry, dividerText: dividerText,
                            showsUnreadDivider: showsUnread,
                            sources: sources, flightMessage: flightMessage
                        ).environment(\.chatBubbleJoins, joins)
                    )
                }
            )
        }
    }

    /// 纯 UIKit 原生散文快路径资格判定与载荷拼装：
    /// 标准纯文本用户消息与单段散文助手回复（~85–90% 对话行）直出 NSAttributedString + 几何参数，
    /// 由 ChatNativeHostingCell 内纯 UIKit TextKit 2 渲染，彻底零 UIHostingController / SwiftUI 开销。
    private func nativeProsePayload(
        for entry: ChatEntry,
        dividerText: String?,
        showsUnreadDivider: Bool,
        sources: [MessageSource],
        optionsCard: OptionsCardHeightInput?,
        highlighted: Bool,
        findHL: String?
    ) -> ChatNativeProsePayload? {
        guard !showsUnreadDivider,
              sources.isEmpty,
              optionsCard == nil,
              reactionBarSession?.entryID != entry.id,
              entry.reactions.isEmpty,
              entry.toolCard == nil,
              entry.traceKey == nil,
              entry.echoKey == nil,
              entry.approvalKey == nil
        else { return nil }

        let category = dynamicTypeSize.contentSizeCategory
        let isBold = environment.legibilityWeight == .bold
        let baseFont = InlineTextFonts.baseFont(
            textStyle: .body, category: category, boldText: isBold
        )
        let dividerFont = UIFont.preferredFont(
            forTextStyle: .footnote,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category)
        )
        let resolveColor: (Color) -> UIColor = { color in
            UIColor(cgColor: color.resolve(in: environment).cgColor)
        }
        let linkColor = resolveColor(DesignTokens.accent)
        let dividerTextColor = resolveColor(DesignTokens.secondaryText)
        let highlightBg: UIColor? = highlighted ? resolveColor(DesignTokens.cardSurface) : nil
        let applyFind: (NSAttributedString) -> NSAttributedString = { base in
            guard let query = findHL else { return base }
            let isCurrent = entry.id == findController.session.currentMatchID
            let color = resolveColor(isCurrent ? DesignTokens.findMatchCurrent : DesignTokens.findMatchOther)
            return SelectableInlineText.applyingFindHighlight(to: base, query: query, color: color)
        }

        if entry.role == "user" {
            let body = entry.historyDisplayContent
            guard !body.isEmpty,
                  entry.quote == nil,
                  entry.sourceQuote == nil,
                  (optimisticAttachments[entry.id] ?? entry.allImageDatas).isEmpty,
                  entry.remoteImagePaths.isEmpty,
                  entry.remoteFilePaths.isEmpty,
                  outgoingFileUpload(for: entry) == nil,
                  !entry.sendFailed,
                  !AsyncDelegationCallbackParser.isSystemCallback(entry.content)
            else { return nil }

            let rawAttributed: NSAttributedString
            if body == entry.content, let prebuilt = entrySegmentProducts(entry)?[0] {
                rawAttributed = prebuilt
            } else {
                let para = InlineTextParagraph(
                    runs: TextShaping.shapeRuns(InlineRunBuilder.plainRuns(body))
                )
                rawAttributed = SelectableInlineText.build(
                    paragraphs: [para],
                    baseFont: baseFont,
                    overrideFont: { style in
                        InlineTextFonts.baseFont(
                            textStyle: style, category: category, boldText: isBold
                        )
                    },
                    textColor: DesignTokens.UI.userBubbleText,
                    dimmedColor: DesignTokens.UI.secondaryText,
                )
            }
            let entryID = entry.id
            return ChatNativeProsePayload(
                isUser: true,
                attributedText: applyFind(IvoryTideTranscript.restyled(rawAttributed, isUser: true)),
                dividerText: dividerText,
                bubbleFillColor: DesignTokens.UI.userBubbleFill,
                linkColor: linkColor,
                dividerTextColor: dividerTextColor,
                dividerFont: dividerFont,
                bubbleCornerRadius: OneDayMetrics.bubbleCorner,
                bubblePaddingH: OneDayMetrics.bubblePaddingH,
                bubblePaddingV: OneDayMetrics.bubblePaddingV,
                bubbleSpacingBelowDivider: OneDayMetrics.spacingS,
                bubbleOpacity: CGFloat(Self.userBubbleOpacity(
                    isWaitingOutbox: Self.isOutboxWaitingState(entry.sendState)
                )),
                highlightBackgroundColor: highlightBg,
                highlightCornerRadius: OneDayMetrics.containerCorner,
                onSelectionChange: { active in
                    noteTextSelection(entryID: entryID, active: active)
                },
                onOpenURL: { url in
                    openURL(url)
                },
                onSwipeReply: {
                    beginReply(to: entry)
                }
            )
        }

        // 322（2026-12-06）：同一轮 AI 一种样式——
        // 思考由落定折叠行（settledFoldRow，锚在本条目）
        // 单独呈现，不在正文本行里；带 reasoning 的首段
        // 旁白此前因此守门被 native 快路径拒收、跌回
        // SwiftUI assistantBubble（Palette.bubbleFill 淡
        // 紫底），与末段正文（native .clear 裸字）同轮
        // 两种底色。删此守门后首段旁白与末段正文同走
        // native 裸字路（ChatGPT：助手正文一律裸字）。
        guard entry.role == "assistant",
              entry.remoteImagePaths.isEmpty,
              !entry.content.contains("![")
        else { return nil }

        let scans = EntryScanMemo.scans(
            entryID: entry.id,
            content: entry.content,
            remoteImagePaths: entry.remoteImagePaths
        )
        guard scans.envelopeFiles == nil, scans.cards.isEmpty,
              scans.inlineCandidates.isEmpty,
              scans.deliveryIDs.isEmpty,
              scans.cloudComputer.targets.isEmpty,
              FileRefDetector.wholeMessagePath(in: scans.text) == nil,
              FileRefDetector.detectStandaloneAnchored(in: entry.content, excluding: []).isEmpty
        else { return nil }

        let displayText = scans.text
        guard !displayText.isEmpty else { return nil }
        let blocks = MarkdownParser.parse(displayText)
        let segments = MarkdownMessageAssembler.segments(from: blocks)
        guard segments.count == 1,
              case .prose(let paragraphs) = segments[0]
        else { return nil }

        let rawAttributed: NSAttributedString
        if let prebuilt = entrySegmentProducts(entry)?[0] {
            rawAttributed = prebuilt
        } else {
            rawAttributed = SelectableInlineText.build(
                paragraphs: MarkdownText.proseParagraphs(paragraphs),
                baseFont: baseFont,
                overrideFont: { style in
                    InlineTextFonts.baseFont(
                        textStyle: style, category: category, boldText: isBold
                    )
                },
                textColor: DesignTokens.UI.aiMessageText,
                dimmedColor: DesignTokens.UI.secondaryText,
            )
        }
        let entryID = entry.id
        return ChatNativeProsePayload(
            isUser: false,
            attributedText: applyFind(IvoryTideTranscript.restyled(rawAttributed, isUser: false)),
            dividerText: dividerText,
            // 323（第 3 件，最终口径）：正文全程独立成泡、泡色走主题——AI 泡底
            // 用主题 aiCard（DesignTokens.UI.aiMessageBackground），不再 .clear
            // 裸字；圆角与内边距走气泡单源。
            bubbleFillColor: DesignTokens.UI.aiMessageBackground,
            linkColor: linkColor,
            dividerTextColor: dividerTextColor,
            dividerFont: dividerFont,
            bubbleCornerRadius: OneDayMetrics.assistantBubbleCorner,
            bubblePaddingH: OneDayMetrics.bubblePaddingH,
            bubblePaddingV: OneDayMetrics.bubblePaddingV,
            bubbleSpacingBelowDivider: OneDayMetrics.spacingS,
            bubbleOpacity: 1.0,
            highlightBackgroundColor: highlightBg,
            highlightCornerRadius: OneDayMetrics.containerCorner,
            onSelectionChange: { active in
                noteTextSelection(entryID: entryID, active: active)
            },
            onOpenURL: { url in
                openURL(url)
            },
            onSwipeReply: {
                beginReply(to: entry)
            }
        )
    }

    /// 条目菜单数据（台账 187 立制；台账 200 拆
    /// 换后供系统上下文菜单）：与旧 nativeRow-
    /// ContextMenu 同门控同动作——动作闭包逐项复
    /// 用既有入口（beginReply/forkToSideChat/朗
    /// 读求值）；选择/分享再呈一层 sheet、经一拍
    /// 主队列延后避开菜单收起竞态；反应排数据
    /// （canReact/现反应）以呈现时刻的条目状态
    /// 为准
    func actionSheetData(
        for entry: ChatEntry, answerText: String? = nil
    ) -> ChatRowActionSheetData {
        let text = answerText ?? plainText(for: entry)
        // 台账 154（DESIGN §336）：发件箱条目的动作
        // 面换发件箱项集——三项闭包只对未发送条目注
        // 入（判定走 isOutboxEntry 单点），落定条目
        // 恒 nil、项集逐项旧样。编辑/撤回经 defer-
        // SheetAction 等本面关净后再执行（编辑要抢
        // 输入舱焦点、撤回要删本行，都不许与关面动
        // 画同拍打架）
        let inOutbox = isOutboxEntry(entry)
        return ChatRowActionSheetData(
            plainText: text,
            isOutbox: inOutbox,
            canReact: entry.canReact,
            ownEmoji: MessageReactions.ownEmoji(
                in: entry.reactions
            ),
            onPickReaction: { emoji in
                toggleReaction(emoji, for: entry)
            },
            onReply: {
                Haptics.selection()
                beginReply(to: entry)
            },
            onFork: {
                forkToSideChat(from: entry)
            },
            onSelect: {
                // 台账 200 拆换：自绘面退役后无 sheet
                // 可等——菜单收起与再呈 sheet 的竞态
                // 以一拍主队列延后避开（原 defer-
                // SheetAction 的意图保留、承载删除）
                DispatchQueue.main.async {
                    selectionPayload = SelectionPayload(
                        text: text
                    )
                }
            },
            onShare: {
                DispatchQueue.main.async {
                    messageSharePayload = MessageSharePayload(
                        text: text
                    )
                }
            },
            onResend: canManuallyRetryOutboxEntry(entry) ? {
                resumeOutboxEntry(entry)
            } : nil,
            onEditUnsent: inOutbox ? {
                // 合流对账（154×200）：deferSheetAction
                // 已随自绘面退役删除，与上文选择/分享同
                // 口径改一拍主队列延后（意图保留）
                DispatchQueue.main.async {
                    editUnsentEntry(entry)
                }
            } : nil,
            onWithdrawUnsent: inOutbox ? {
                DispatchQueue.main.async {
                    withdrawUnsentEntry(entry)
                }
            } : nil,
            onWithdrawAccepted: acceptedWithdrawAvailable(
                for: entry
            ) ? {
                DispatchQueue.main.async {
                    withdrawAcceptedEntry(entry)
                }
            } : nil,
            onEditSent: editSentAvailable(for: entry) ? {
                DispatchQueue.main.async {
                    editSentEntry(entry)
                }
            } : nil,
            onRegenerate: regenerateAvailable(for: entry) ? {
                DispatchQueue.main.async {
                    regenerateLastTurn(from: entry)
                }
            } : nil,
            makeSpeakItem: {
                speakMenuItem(for: entry)
            }
        )
    }

    /// D3 入口在否（DESIGN §352）：条目级谓词
    /// （canEditSent）＋线程级条件在呈现时刻一并求
    /// 值——已绑服务端会话（rewind 有的放矢）、当
    /// 前线程、无在飞 run/流式
    func editSentAvailable(for entry: ChatEntry) -> Bool {
        guard entry.canEditSent,
              let thread = entry.thread,
              thread.id == currentThreadID,
              thread.serverSessionID != nil,
              !isStreaming, !isDrivingRun,
              appState.runLedger.entry(forThreadID: thread.id)
                == nil
        else { return false }
        return true
    }

    /// D2 入口在否（DESIGN §352）：本条即本线程最
    /// 后一条已落定助手条目、且其轮可切分（user
    /// 行已钉桩），线程级条件同 D3
    func regenerateAvailable(
        for entry: ChatEntry
    ) -> Bool {
        guard entry.canRegenerateCandidate,
              let thread = entry.thread,
              thread.id == currentThreadID,
              thread.serverSessionID != nil,
              !isStreaming, !isDrivingRun,
              appState.runLedger.entry(forThreadID: thread.id)
                == nil
        else { return false }
        let entries = thread.sortedEntries
        guard RewindTurnSlicing.lastSettledAssistant(
                  in: entries
              )?.id == entry.id,
              RewindTurnSlicing.regenerationTurn(
                  assistant: entry.id, in: entries
              ) != nil
        else { return false }
        return true
    }

    /// D3 确认弹窗正文（DESIGN §352 §五）：N＝将被
    /// 删除的轮数、呈现时刻实算
    var editSendConfirmMessage: String {
        let rounds = editSentTarget.flatMap { target in
            currentThread.map {
                RewindTurnSlicing.roundsAfter(
                    target: target.entryID,
                    in: $0.sortedEntries
                )
            }
        } ?? 0
        return "发送后，这条之后的所有对话（共 \(rounds) 轮）都会被删除，包括其中的图片和文件。删掉的内容无法恢复。"
    }

    /// 编辑已发消息（D3，DESIGN §352）：内容回收进
    /// 发送舱＋武装编辑态——与 editUnsentEntry 的
    /// 差别只在原条目去留：已发条目是服务端历史的
    /// 一行，回收时一字不动（不删、不改显），删除
    /// 只发生在发送时 rewind 成功之后。守卫同未发
    /// 编辑口径（发送舱占用先拦、run 在飞先拦）
    func editSentEntry(_ entry: ChatEntry) {
        guard entry.canEditSent,
              let rowID = entry.serverRowID,
              let thread = entry.thread,
              thread.id == currentThreadID,
              thread.serverSessionID != nil,
              !isStreaming, !isDrivingRun
        else { return }
        guard appState.runLedger.entry(
            forThreadID: thread.id
        ) == nil else {
            showNotice(ledgerBusyNotice(threadID: thread.id))
            return
        }
        guard input.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              attachments.isEmpty, pendingQuote == nil,
              pendingFeedQuote == nil,
              pendingSourceQuote == nil
        else {
            showNotice("输入框里还有没发完的内容，先发掉或清空，再来编辑这条。")
            return
        }
        // 回收：正文/图片/引用走未发编辑同款口；文
        // 件无本地字节可回收（落定轮次的暂存已
        // 清），发送时凭 target 的 remoteFilePaths
        // 预置路径随行（见 performEditSend）
        input = entry.content
        attachments = entry.allImageDatas.map {
            PendingAttachment(kind: .image($0))
        }
        pendingQuote = entry.quote
        switch entry.sourceQuote {
        case .feed(let feedQuote):
            pendingFeedQuote = feedQuote
        case .idea, .file, .goal:
            pendingSourceQuote = entry.sourceQuote
        case nil:
            break
        }
        editSentTarget = EditSentTarget(
            entryID: entry.id, rowID: rowID
        )
        composerFocusHandle.focus()
    }

    /// 解除编辑态（横幅 ✕）：回收稿只是副本、原条
    /// 目在列表里一字未动，清舱无损、无副作用
    func cancelEditSent() {
        editSentTarget = nil
        invalidateAttachmentIntake()
        input = ""
        attachments = []
        pendingQuote = nil
        pendingFeedQuote = nil
        pendingSourceQuote = nil
    }

    /// D3 发送段（DESIGN §352）：待发条目落盘→乐
    /// 观隐藏 target 起条目→rewind→成功真删旧段
    /// 并汇入既有发送管线（launchTurn，幂等键由
    /// performSubmit 现铸）；失败全回滚——服务端未动
    /// （rewind 未成）、用户改过的字回填发送舱一
    /// 字不丢。rewind 成功后禁止回滚：其后失败走
    /// 既有失败标记＋重发链（不再重复 rewind）
    func performEditSend(
        draft: EditSendDraft, target: EditSentTarget
    ) {
        guard let thread = currentThread,
              let targetEntry = thread.sortedEntries.first(
                  where: { $0.id == target.entryID }
              ),
              let sessionID = thread.serverSessionID
        else {
            editSentTarget = nil
            return
        }
        guard editSentTarget?.entryID == target.entryID,
              input.trimmingCharacters(in: .whitespacesAndNewlines) == draft.text,
              attachments.map(\.id) == draft.attachments.map(\.id),
              pendingQuote == draft.quote, pendingFeedQuote == draft.feedQuote,
              pendingSourceQuote == draft.sourceQuote,
              pendingAttachmentLoads == 0,
              appState.runLedger.entry(forThreadID: thread.id) == nil,
              !engine.submitPumpThreads.contains(thread.id),
              engine.rewindingThreads.insert(thread.id).inserted else {
            showNotice("会话或草稿有变化，请确认后再发。")
            return
        }
        let owner = appState.accountGeneration
        let threadID = thread.id
        let version = attachmentIntakeVersion
        SpeechPlayer.shared.stop()
        appState.sideChats.setDraft(input, for: threadID)
        errorMessage = nil
        dismissNotice()
        let combinedSourceQuote = draft.sourceQuote
            ?? draft.feedQuote.map(SourceQuote.feed)
        let entries = thread.sortedEntries
        let tail = RewindTurnSlicing.tail(
            from: target.entryID, in: entries
        )
        let predecessor = RewindTurnSlicing
            .predecessorRowID(
                before: target.entryID, in: entries
            )
        let imageDatas = draft.attachments.compactMap(
            \.imageData
        )
        let filePayloads = draft.attachments.compactMap(
            \.filePayload
        )
        sendFrameStartedAt = Date()
        sendFrameRestickLogged = false
        // 服务端回退确认前不创建可派发消息。失败时保留当前编辑内容。
        let presetFilePaths = targetEntry.remoteFilePaths
        rewindTask = Task {
            defer {
                engine.rewindingThreads.remove(threadID)
                if owner == appState.accountGeneration, thread.modelContext != nil {
                    engine.kickPump(thread: thread)
                }
            }
            do {
                _ = try await appState.performAdmin {
                    client, config in
                    try await client.rewindSession(
                        config: config, id: sessionID,
                        targetMessageID: target.rowID,
                        predecessorRowID: predecessor
                    )
                }
            } catch {
                guard owner == appState.accountGeneration, currentThreadID == threadID else { return }
                showNotice(rewindFailureCopy(
                    error,
                    invalidTarget: "这条消息太早了，没法再编辑。",
                    conflict: "对话刚刚有新变化，这次编辑没生效，原来的对话没有动。再试一次就行。",
                    fallback: "这次编辑没生效，原来的对话没有动。再试一次就行。"
                ), tier: .persistent)
                Haptics.error()
                return
            }
            guard owner == appState.accountGeneration, thread.modelContext != nil,
                  thread.serverSessionID == sessionID else { return }
            let newEntry = ChatEntry(
                role: "user", content: draft.text, thread: thread,
                imageData: imageDatas.first,
                imageDatas: imageDatas,
                quote: draft.quote,
                sourceQuote: combinedSourceQuote
            )
            newEntry.turnOwnerID = newEntry.id
            newEntry.setPendingFiles(filePayloads.count, retaining: presetFilePaths)
            rememberOutgoingFiles(filePayloads, for: newEntry.id)
            modelContext.insert(newEntry)
            sessionSentEntryIDs.insert(newEntry.id)
            if currentThreadID == threadID {
                composerStore.sendFlight.launch(entry: newEntry, reduceMotion: reduceMotion)
                Haptics.impact(.light)
            }
            thread.updatedAt = Date()
            newEntry.markSendState(.queued, in: modelContext, save: false)
            if !filePayloads.isEmpty {
                stagedSendStore.stageDetached(
                    entryID: newEntry.id,
                    payloads: filePayloads.map {
                        StagedSendPayload(
                            name: $0.name, data: $0.data
                        )
                    }
                )
            }
            for entry in tail {
                BusyModeStore.clearPreviousDeliveryMarker(entry.id)
                modelContext.delete(entry)
            }
            do {
                try modelContext.save()
            } catch {
                if currentThreadID == threadID { showNotice("编辑保存失败，请检查本机存储空间。", tier: .persistent) }
                newEntry.markSendState(.failed, in: modelContext, save: false)
                appState.turnState.setFailureKind(entryID: newEntry.id, kind: .prepareFailed)
                return
            }
            if currentThreadID == threadID, editSentTarget?.entryID == target.entryID {
                if version == attachmentIntakeVersion,
                   input.trimmingCharacters(in: .whitespacesAndNewlines) == draft.text,
                   attachments.map(\.id) == draft.attachments.map(\.id),
                   pendingQuote == draft.quote, pendingFeedQuote == draft.feedQuote,
                   pendingSourceQuote == draft.sourceQuote {
                    cancelEditSent()
                    appState.sideChats.setDraft("", for: threadID)
                } else {
                    editSentTarget = nil
                }
            } else if currentThreadID != threadID,
                      appState.sideChats.draft(for: threadID)?.trimmingCharacters(in: .whitespacesAndNewlines) == draft.text {
                appState.sideChats.setDraft("", for: threadID)
                if let old = attachmentStash.take(for: threadID), old.map(\.id) != draft.attachments.map(\.id) {
                    attachmentStash.store(old, for: threadID)
                }
            }
            let seedSnapshot = thread.sortedEntries
                .filter {
                    !$0.isPendingSend && !$0.isVaultReceipt && $0.id != newEntry.id
                }
                .map {
                    SeedEntry(
                        role: $0.role, content: $0.content,
                        timestamp: $0.createdAt
                            .timeIntervalSince1970
                    )
                }
            let context = outgoingContext(
                of: thread, tailEntry: newEntry,
                text: draft.text, quote: draft.quote,
                sourceQuote: combinedSourceQuote
            )
            launchTurn(
                thread: thread, userEntry: newEntry,
                text: draft.text,
                filePayloads: filePayloads,
                presetFilePaths: presetFilePaths,
                seedSnapshot: seedSnapshot, context: context
            )
        }
    }

    /// H3 Retry 入口（/retry，与 /rewind 同在斜杠
    /// 面板）：对本线程最后一条可重新生成的助手
    /// 条目走既有 regenerateLastTurn；无可生成条
    /// 目时提示一句，不静默。
    func retryLastAnswer() {
        guard let thread = currentThread,
              let assistant = RewindTurnSlicing.lastSettledAssistant(
                  in: thread.sortedEntries
              )
        else {
            showNotice(L10n.string("没有可以重新生成的回答。"))
            return
        }
        regenerateLastTurn(from: assistant)
    }

    /// 重新生成（D2，DESIGN §352）：一键、不确
    /// 认、不进发送舱——乐观隐藏本轮助手段→
    /// rewind 到本轮 user 行→成功真删助手段、以
    /// 原输入重提（新轮整段替换旧段）；失败显示
    /// 复原＋人话，服务端零残留
    func regenerateLastTurn(
        from assistantEntry: ChatEntry
    ) {
        withChatBudget { regenerateAfterBudgetCheck(from: assistantEntry) }
    }

    private func regenerateAfterBudgetCheck(from assistantEntry: ChatEntry) {
        guard assistantEntry.canRegenerateCandidate,
              let thread = assistantEntry.thread,
              thread.id == currentThreadID,
              let sessionID = thread.serverSessionID,
              !isStreaming, !isDrivingRun
        else { return }
        guard appState.runLedger.entry(
            forThreadID: thread.id
        ) == nil else {
            showNotice(ledgerBusyNotice(threadID: thread.id))
            Task { await engine.resumeRunIfNeeded() }
            return
        }
        let entries = thread.sortedEntries
        guard let turn = RewindTurnSlicing.regenerationTurn(
                  assistant: assistantEntry.id, in: entries
              ),
              let targetRowID = turn.user.serverRowID
        else { return }
        let userEntry = turn.user
        let segment = turn.segment
        let predecessor = RewindTurnSlicing
            .predecessorRowID(
                before: userEntry.id, in: entries
            )
        errorMessage = nil
        dismissNotice()
        sendFrameStartedAt = Date()
        sendFrameRestickLogged = false
        guard !engine.submitPumpThreads.contains(thread.id),
              engine.rewindingThreads.insert(thread.id).inserted else {
            showNotice("正在更新这段对话，请稍后再试。")
            return
        }
        let owner = appState.accountGeneration
        let threadID = thread.id
        rewindHiddenEntryIDs = Set(segment.map(\.id))
        rewindTask = Task {
            defer {
                engine.rewindingThreads.remove(threadID)
                if owner == appState.accountGeneration, thread.modelContext != nil {
                    engine.kickPump(thread: thread)
                }
            }
            do {
                _ = try await appState.performAdmin {
                    client, config in
                    try await client.rewindSession(
                        config: config, id: sessionID,
                        targetMessageID: targetRowID,
                        predecessorRowID: predecessor
                    )
                }
            } catch {
                guard owner == appState.accountGeneration, currentThreadID == threadID else { return }
                rewindHiddenEntryIDs = []
                showNotice(rewindFailureCopy(
                    error,
                    invalidTarget: "重新生成没成功，原来的回答没有动。再试一次就行。",
                    conflict: "重新生成没成功，原来的回答没有动。再试一次就行。",
                    fallback: "重新生成没成功，原来的回答没有动。再试一次就行。"
                ), tier: .persistent)
                Haptics.error()
                return
            }
            // rewind 已成：助手段真删、user 条目原位
            // 保留。此后禁止回滚——先给 user 条目预
            // 置失败标记作崩溃守卫（rewind 成功至新
            // 轮落定之间被杀：重启后 .failed 走手点
            // 重发链、.queued 走发件箱自动接管，两
            // 路都不重复 rewind），随即按 resend-
            // FailedEntry 同式清标记进队列态、由
            // launchTurn 接管推进
            guard owner == appState.accountGeneration, thread.modelContext != nil,
                  thread.serverSessionID == sessionID else { return }
            for entry in segment {
                BusyModeStore.clearPreviousDeliveryMarker(entry.id)
                modelContext.delete(entry)
            }
            userEntry.clientMessageID = UUID().uuidString
            userEntry.markSendState(.failed, in: modelContext)
            userEntry.sendFailed = false
            userEntry.markSendState(.queued, in: modelContext)
            if currentThreadID == threadID { rewindHiddenEntryIDs = [] }
            let filePayloads = failedFilePayloads[userEntry.id] ?? []
            let seedSnapshot = Self.seedEntries(of: thread, excluding: userEntry.id)
            launchTurn(
                thread: thread, userEntry: userEntry,
                text: userEntry.content,
                filePayloads: filePayloads,
                presetFilePaths: userEntry.remoteFilePaths,
                seedSnapshot: seedSnapshot,
                context: outgoingContext(
                    of: thread, tailEntry: userEntry,
                    text: userEntry.content,
                    quote: userEntry.quote,
                    sourceQuote: userEntry.sourceQuote
                )
            )
        }
    }

    /// rewind 失败的人话分流（DESIGN §352 §五）：
    /// 定性两类走调用方专属句（D3/D2 各一份），其
    /// 余走 HermesError 人话体系（登录/服务异常/
    /// busy 各归其类），不露英文码与状态数
    func rewindFailureCopy(
        _ error: Error, invalidTarget: String,
        conflict: String, fallback: String
    ) -> String {
        if let rewindError = error as? RewindError {
            switch rewindError {
            case .invalidTarget:
                return invalidTarget
            case .conflictExhausted:
                return conflict
            }
        }
        if let hermesError = error as? HermesError {
            if case .unexpectedStatus(_, let status) = hermesError, status == 404 {
                return L10n.string(
                    "当前服务器还不支持回退编辑，对话未改动。请升级 Hermes 后再试。"
                )
            }
            return hermesError.userMessage
        }
        return fallback
    }

    /// 点反应（台账 187，toggle 单点）：点自己已点
    /// 的 emoji＝撤回、点别的＝替换/新点——与服务端
    /// Tapback 同点取消同构；写口只有 applyReaction
    func toggleReaction(
        _ emoji: String, for entry: ChatEntry
    ) {
        let own = MessageReactions.ownEmoji(
            in: entry.reactions
        )
        applyReaction(own == emoji ? nil : emoji, for: entry)
    }

    /// 反应通过 Dashboard 工作区文件同步，失败仅回滚发起这次操作的账号和消息。
    func applyReaction(
        _ emoji: String?, for entry: ChatEntry
    ) {
        guard entry.canReact,
              let rowID = entry.serverRowID,
              let sessionID = entry.thread?.serverSessionID
                ?? currentThread?.serverSessionID,
              appState.config != nil, appState.hasDashboardAuth
        else { return }
        let generation = appState.accountGeneration
        let previous = entry.reactions
        entry.applyReactions(
            MessageReactions.applying(
                own: emoji, to: previous,
                at: Date().timeIntervalSince1970
            )
        )
        let optimistic = entry.reactions
        try? modelContext.save()
        Task { @MainActor in
            guard generation == appState.accountGeneration else { return }
            do {
                let update: ReactionUpdate = try await appState.performAdmin {
                    client, config in
                    if let emoji {
                        return try await client.setReaction(
                            config: config,
                            sessionID: sessionID, rowID: rowID,
                            emoji: emoji
                        )
                    }
                    return try await client.clearReaction(
                        config: config,
                        sessionID: sessionID, rowID: rowID
                    )
                }
                guard generation == appState.accountGeneration, entry.reactions == optimistic else { return }
                entry.applyReactions(update.reactions)
                try? modelContext.save()
            } catch let error as HermesError {
                guard generation == appState.accountGeneration, entry.reactions == optimistic else { return }
                entry.applyReactions(previous)
                try? modelContext.save()
                showNotice(error.userMessage, tier: .persistent)
            } catch {
                guard generation == appState.accountGeneration, entry.reactions == optimistic else { return }
                entry.applyReactions(previous)
                try? modelContext.save()
                showNotice(
                    L10n.string("反应没发出去，请稍后再试。"),
                    tier: .persistent
                )
            }
        }
    }

    /// 朗读菜单项（H2-a，台账 159）：双承载共用的
    /// 门控与求值——只给助手落定回复（工具卡/回响/
    /// 锚定条目不是助手发言，用户消息不在此列），
    /// 可用性已被实调证伪（未开通）时不出项（施工
    /// 图失败降级表）；标题/图符按求值时刻的播放
    /// 态（原生面＝呈现时刻、SwiftUI 面＝body 时刻）
    func speakMenuItem(
        for entry: ChatEntry
    ) -> ChatRowSpeakItem? {
        return nil
        let player = SpeechPlayer.shared
        guard player.availability != .unavailable
        else { return nil }
        let entryID = entry.id
        let content = entry.content
        return ChatRowSpeakItem(
            title: player.machine.menuTitle(for: entryID),
            systemImage: player.machine.isActive(
                entryID: entryID
            ) ? MessageActionSymbols.speakStop
                : MessageActionSymbols.speak,
            action: {
                player.toggle(
                    entryID: entryID, content: content,
                    appState: appState
                )
            }
        )
    }

    /// 行样式键（§325 前身为 R3 散文拼装键）：与
    /// SelectableInlineText 的拼装缓存键同因子
    /// （字阶/字号档/粗体/前景与次级墨的解析
    /// 值）——环境一变键即变、行修订值随之翻新、
    /// 托管行原位重渲
    var nativeRowStyleKey: String {
        func components(_ color: Color) -> String {
            color.resolve(in: environment).cgColor
                .components?
                .map { "\($0)" }.joined(separator: ",")
                ?? ""
        }
        return [
            dynamicTypeSize.contentSizeCategory.rawValue,
            environment.legibilityWeight == .bold
                ? "b" : "r",
            components(DesignTokens.primaryText),
            components(DesignTokens.aiMessageText),
            components(DesignTokens.secondaryText),
            components(DesignTokens.userBubbleText),
            components(DesignTokens.userBubbleFill),
            components(DesignTokens.aiMessageBackground),
            components(DesignTokens.pageBackground),
            components(DesignTokens.accent),
            appearanceModeRaw,
            bubbleStyleRaw,
            chatThemeID ?? ChatThemes.defaultID,
            "\(userBubbleOverrideRaw)",
            "\(aiBubbleOverrideRaw)",
            "\(bgColorOverrideRaw)",
            "\(textColorOverrideRaw)",
            "\(aiTextColorOverrideRaw)",
            aiSelfReactionsEnabled ? "ai1" : "ai0",
        ].joined(separator: "|")
    }

    /// Group only adjacent bubbles after splitting around user corrections.
    /// This keeps the corner shape and spacing stable as the answer lands.
    static func groupedLiveRows(_ rows: ArraySlice<ChatNativeRow>) -> [ChatNativeRow] {
        rows.indices.map { index in
            let row = rows[index]
            guard row.entryID == nil, let bubble = row.streamBubble else { return row }
            let previous = index > rows.startIndex ? rows[index - 1] : nil
            let joins = ChatBubbleJoins(
                above: previous?.streamBubble != nil,
                below: index + 1 < rows.endIndex && rows[index + 1].streamBubble != nil)
            let gap = ChatNativeRow.bubbleGap(
                joined: joins.above, belowProcess: previous?.key.hasPrefix("thinking-") == true)
            guard joins.above || joins.below || gap != row.gapBefore else { return row }
            var revision = row.revision
            revision.addFlag(joins.above)
            revision.addFlag(joins.below)
            return ChatNativeRow(
                key: row.key, entryID: nil, revision: revision, height: row.height,
                heightIsProvisional: row.heightIsProvisional, gapBefore: gap,
                completedSegmentAt: row.completedSegmentAt, streamBubble: bubble,
                makeView: { AnyView(row.makeView().environment(\.chatBubbleJoins, joins)) })
        }
    }

    /// A streaming text part owns its cell and keeps that identity when it closes.
    func liveStreamingRows(
        composer: ChatNativeRowHeightComposer, styleKey: String
    ) -> [ChatNativeRow] {
        let store = liveTurnStore
        _ = store.cardGeneration
        let visibleTextIDs = store.visibleTextPartIDs
            .union(store.publishedCardsSnapshot.keys)
        _ = store.structureGeneration
        _ = store.summaryGeneration
        let streamKey = liveStreamRowKey()
        let hasRestoredText = hasPersistedOpenAssistantPartial()
        let parts = store.structureParts
        let token = activeRunUserEntryID
        // 单一 RowBuilder（内核 3 期）：直播组装只经
        // ChatRowBuilder，部件正文以已发布快照为准喂入。
        var builderParts = parts
        for index in builderParts.indices
        where builderParts[index].kind.isText {
            if let published = store.publishedSegmentsSnapshot[
                builderParts[index].id
            ] {
                builderParts[index].text = published
            }
        }
        let descriptors = ChatRowBuilder.rows(
            parts: builderParts, token: token ?? streamKey,
            phase: .live, visibility: processVisibility
        )
        let partByID = Dictionary(
            uniqueKeysWithValues: parts.map { ($0.id, $0) }
        )
        var rows: [ChatNativeRow] = []
        // The builder can put the process after a narration. Place it first
        // before calculating the same adjacent-bubble gaps used on landing.
        if let token, !settledStepsAlreadyVisible(token: token),
           let summary = descriptors.lazy.compactMap(\.processSummary).first,
           summary.steps.contains(where: { $0.kind == .progress || !$0.text.isEmpty }) {
            rows.append(liveActivityRow(.thinking, styleKey: styleKey, composer: composer,
                                        existingSummary: summary))
        }
        for descriptor in descriptors {
            switch descriptor {
            case .process, .activity:
                continue
            case .text(let partIDs, _, _):
                guard !hasRestoredText else { continue }
                let visibleIDs = partIDs.filter {
                    visibleTextIDs.contains($0)
                }
                guard let firstID = visibleIDs.first else { continue }
                let texts = visibleIDs.compactMap { id in
                    store.publishedSegmentsSnapshot[id]
                        ?? (store.publishedCardsSnapshot[id] != nil
                            ? "" : nil)
                }
                guard texts.count == visibleIDs.count else { continue }
                let text = texts.filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
                let isOpen = visibleIDs.contains {
                    partByID[$0]?.isOpen == true
                }
                let key = "\(streamKey)-\(firstID)"
                var revision = ChatNativeRowRevision()
                revision.addText(styleKey)
                revision.addFlag(isOpen)
                revision.addFlag(text.isEmpty)
                let textHeight: CGFloat
                if isOpen {
                    // The mounted host observes the changing text. Rebind it
                    // only if a new store or a different group owns this row.
                    revision.addCount(ObjectIdentifier(store).hashValue)
                    revision.addText(visibleIDs.joined(separator: "|"))
                    revision.addCount(livePublishedBucket)
                    textHeight = StreamingLiveText.estimatedHeight(
                        for: text, composer: composer
                    )
                } else {
                    revision.addText(text)
                    textHeight = composer.markdownHeight(
                        text, wide: false
                    )
                }
                let liveCards = visibleIDs.flatMap {
                    store.publishedCardsSnapshot[$0] ?? []
                }
                if !liveCards.isEmpty {
                    revision.addCount(store.cardGeneration)
                    revision.addText(
                        liveCards.map(\.id).joined(separator: ",")
                    )
                }
                let cardsHeight = liveCards.reduce(CGFloat(0)) {
                    $0 + CardFenceLayout.estimatedHeight(for: $1)
                        + OneDayMetrics.spacingS
                }
                let height = text.isEmpty
                    ? max(0, cardsHeight - OneDayMetrics.spacingS)
                    : textHeight + OneDayMetrics.bubblePaddingV * 2 + cardsHeight
                rowMeasureDesk.noteSeamHeight(
                    rowKey: key, height: height
                )
                rows.append(ChatNativeRow(
                    key: key, entryID: nil, revision: revision,
                    height: height, heightIsProvisional: true,
                    completedSegmentAt: isOpen ? nil : visibleIDs.compactMap { partByID[$0]?.endedAt }.max(),
                    streamBubble: text.isEmpty ? nil : .init(text: text, style: styleKey),
                    makeView: {
                        AnyView(VStack(
                            alignment: .leading,
                            spacing: OneDayMetrics.spacingS
                        ) {
                            if !text.isEmpty {
                                assistantBubble {
                                    if isOpen {
                                        StreamingLiveStoreView(store: store, partIDs: visibleIDs)
                                    } else {
                                        MarkdownText(text)
                                    }
                                }
                            }
                            if !liveCards.isEmpty {
                                CardFenceStack(
                                    cards: liveCards,
                                    onOpenImage: { meta in openDeliveryFile(meta) },
                                    onOpenFile: { meta in
                                        openDeliveryFile(meta)
                                    },
                                    onOpenURL: { url in
                                        UIApplication.shared.open(url)
                                    },
                                    onPreviewFile: { url, name in
                                        chatQuickLookItem = ChatQuickLookItem(
                                            url: url, name: name)
                                    },
                                    onChoose: { [threadID = currentThread?.id] text in
                                        insertCardChoice(text, in: threadID)
                                    }
                                )
                            }
                        })
                    }
                ))
            case .file(let partID):
                guard let part = partByID[partID],
                      let file = part.file else { continue }
                var revision = ChatNativeRowRevision()
                revision.addText(styleKey)
                revision.addText(file.fileName)
                rows.append(ChatNativeRow(
                    key: "\(streamKey)-\(part.id)", entryID: nil,
                    revision: revision,
                    height: FilePartCardView.estimatedHeight
                        + OneDayMetrics.bubblePaddingV * 2,
                    heightIsProvisional: true,
                    completedSegmentAt: part.endedAt,
                    makeView: {
                        AnyView(assistantBubble {
                            FilePartCardView(part: file) { url in
                                chatQuickLookItem = ChatQuickLookItem(url: url, name: file.fileName)
                            }
                        })
                    }
                ))
            }
        }
        return rows
    }

    struct TurnStepsSummary {
        let key: String
        let steps: [ProcessInlineStep]
        let seconds: Double?
        let oneLine: ReasoningPresentation.OneLine

        init(_ summary: ChatProcessSummary) {
            key = summary.key
            steps = ProcessInlineStep.steps(from: summary)
                .filter { $0.kind != .thought || !$0.text.isEmpty }
            seconds = summary.seconds
            oneLine = summary.oneLine
        }
    }

    private func settledStepsAlreadyVisible(token: String) -> Bool {
        currentThread?.entries.contains {
            $0.turnOwnerID?.uuidString == token && $0.turnPartRole == "answer"
        } == true
    }

    /// 思考折叠行（2026-12-12 先生真机返工）：无
    /// 图标、只留文案＋展开指示，点击行内展开过程
    /// 详情；旧形态（brain 图标＋底部 sheet）整删。
    private func toggleProcessRow(_ key: String, expanding: Bool) {
        let animated = !UIAccessibility.isReduceMotionEnabled && !UIAccessibility.isVoiceOverRunning
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
        nativeHandle.prepareProcessDisclosure(for: key, animated: animated, expanding: expanding)
        rowStateLedger.setExpansion(expanding, for: key)
    }

    func turnStepsRow(
        _ summary: TurnStepsSummary, styleKey: String, live: Bool = false,
        composer: ChatNativeRowHeightComposer
    ) -> ChatNativeRow {
        let expanded = !summary.steps.isEmpty && rowStateLedger.expansionOverride(for: summary.key) == true
        let reader = expanded ? rowStateLedger.processReader(for: summary.key) : nil
        var revision = ChatNativeRowRevision()
        revision.addText(styleKey)
        revision.addFlag(live)
        revision.addFlag(expanded)
        revision.addReal(summary.seconds)
        for step in summary.steps {
            revision.addText(step.id)
            revision.addFlag(step.failed)
            if expanded {
                revision.addText(step.text)
                revision.addText(step.detail)
            }
        }
        let oneLine = summary.oneLine
        revision.addText(oneLine.title)
        revision.addText(oneLine.meta)
        let viewport = processViewportHeight
        let height = OneDayMetrics.minTapTarget + (expanded
            ? OneDayMetrics.spacingXS + composer.processInlineContentHeight(
                steps: summary.steps, viewportHeight: viewport)
            : 0)
        return ChatNativeRow(
            key: summary.key, entryID: nil,
            memberIDs: Set(summary.steps.compactMap { UUID(uuidString: $0.id) }),
            revision: revision,
            height: height, heightIsProvisional: true,
            gapBefore: OneDayMetrics.chatGroupGap,
            makeView: {
                AnyView(VStack(
                    alignment: .leading,
                    spacing: expanded ? OneDayMetrics.spacingXS : 0
                ) {
                    ProcessDisclosureHeader(
                        title: oneLine.title, meta: oneLine.meta, expanded: expanded,
                        onToggle: summary.steps.isEmpty ? nil : {
                            toggleProcessRow(summary.key, expanding: !expanded)
                        },
                        failed: summary.steps.contains { $0.failed }
                    )
                    .accessibilityIdentifier("chat.turnSteps")
                    if expanded {
                        ProcessInlineContentView(
                            steps: summary.steps,
                            emptyText: L10n.string("思考中"),
                            followLive: live, initialViewportHeight: viewport
                        )
                        .environment(\.processInlineReader, reader)
                        .transition(.opacity)
                    }
                })
            }
        )
    }

    /// Only plain text is combined. Keep the terminal entry addressable and
    /// copy/share the entire visible answer without mutating SwiftData rows.
    func joinedAssistantRow(
        _ entry: ChatEntry, text: String, memberIDs: Set<UUID>, composer: ChatNativeRowHeightComposer,
        styleKey: String, gapKind: ChatRowGapKind, joinsBelow: Bool, belowProcess: Bool = false
    ) -> ChatNativeRow {
        let key = timelineRowKey(for: entry.id)
        let joins = ChatBubbleJoins(above: gapKind == .group, below: joinsBelow)
        var revision = ChatNativeRowRevision()
        revision.addText(styleKey)
        revision.addText(text)
        revision.addFlag(joins.above)
        revision.addFlag(joins.below)
        let height = composer.markdownHeight(text, wide: false) + OneDayMetrics.bubblePaddingV * 2
        rowMeasureDesk.noteSeamHeight(rowKey: key, height: height)
        return ChatNativeRow(
            key: key, entryID: entry.id, memberIDs: memberIDs, revision: revision, height: height,
            heightIsProvisional: true,
            gapBefore: ChatNativeRow.bubbleGap(joined: joins.above, belowProcess: belowProcess),
            streamBubble: streamSettleMap.rowKey(for: entry.id) == nil ? nil : .init(text: text, style: styleKey),
            makeContextMenuData: { actionSheetData(for: entry, answerText: text) },
            makeView: {
                AnyView(assistantBubble(menuEntry: entry) {
                    MarkdownText(text, onSelectionChange: { active in
                        noteTextSelection(entryID: entry.id, active: active)
                    }, allowsDirectSelection: false)
                }.environment(\.chatBubbleJoins, joins))
            })
    }

    // Settlement must use the same joining, folding and anchor exceptions as the list.
    func displayedTurnProjection(
        for thread: ChatThread,
        plan: (dividers: [UUID: String], items: [EntryRenderItem], sources: [UUID: [MessageSource]])
    ) -> SettledTurnProjection {
        Self.settledTurnProjection(
            plan.items, visibility: processVisibility
        ) { entry in
            plan.dividers[entry.id] != nil || plan.sources[entry.id]?.isEmpty == false
                || entry.id == unreadAnchorEntryID || entry.id == anchorHighlightEntryID
                || entry.id == findController.highlightEntryID || findHighlightQuery(for: entry.id) != nil
                || optionsCardHeightInput(for: entry, in: thread) != nil
        }
    }

    struct SettledTurnProjection {
        var steps: [UUID: TurnStepsSummary] = [:]
        var joinedText: [UUID: String] = [:]
        var members: [UUID: Set<UUID>] = [:]
        var covered = Set<UUID>()

        func visibleLandedIDs(_ landed: [UUID], in items: [EntryRenderItem]) -> [UUID] {
            let candidates = Set(landed)
            return items.map(\.id).filter { candidates.contains($0) && !covered.contains($0) }
        }
    }

    /// 落定/历史过程行（内核 3 期单一 RowBuilder）：
    /// 条目先映射成与直播同一部件模型，组装只经
    /// ChatRowBuilder——半截条目同样出思考行（不撤
    /// 行）、旁白是气泡不入步、vault 轮认 turnOwnerID
    /// 轮界不串轮、纯思考秒数认思考区间不认墙钟。
    @MainActor
    static func settledTurnSteps(
        _ items: [EntryRenderItem], visibility: ChatProcessVisibility = .init()
    ) -> [UUID: TurnStepsSummary] {
        settledTurnProjection(items, visibility: visibility).steps
    }

    @MainActor
    static func settledTurnProjection(
        _ items: [EntryRenderItem], visibility: ChatProcessVisibility = .init(),
        keepStandalone: (ChatEntry) -> Bool = { _ in false }
    ) -> SettledTurnProjection {
        var result = SettledTurnProjection()
        var root: ChatEntry?
        var ownerID: UUID?
        var anchor: UUID?
        var answer: ChatEntry?
        var lastText: ChatEntry?
        var parts: [TurnPart] = []
        var seenTools: Set<String> = []
        var textEntries: [ChatEntry] = []

        func flush() {
            defer {
                anchor = nil
                answer = nil
                lastText = nil
                parts.removeAll(keepingCapacity: true)
                seenTools.removeAll(keepingCapacity: true)
                textEntries.removeAll(keepingCapacity: true)
            }
            // Keep the mutable SwiftData entry out of the nil-coalescing autoclosures.
            let lastTextID = lastText?.id
            let lastTextDate = lastText?.createdAt
            guard let rowID = answer?.id ?? lastTextID ?? anchor else { return }
            let end = answer?.createdAt ?? lastTextDate
            let turnSeconds = root.flatMap { start in
                end.map {
                    max(0, $0.timeIntervalSince(start.createdAt))
                }
            }
            // Imported history often has no local "answer" tag. Infer the last
            // assistant text only when this turn has an actual user boundary.
            if answer == nil, root != nil, let lastText, lastText.turnPartRole == nil,
               parts.last?.id == lastText.id.uuidString {
                parts[parts.count - 1].kind = .final
            }
            var standalone = Set<String>()
            if textEntries.count > 1 {
                for entry in textEntries {
                    // A row with its own control, media, citation, reaction, link,
                    // selection or search anchor must keep its original identity.
                    if (ownerID == nil && root == nil)
                        || entry.turnPartRole?.hasPrefix("partial") == true
                        || entry.reactionsData != nil || entry.imageData != nil || entry.imageDatasData != nil
                        || entry.remoteImagePathsData != nil || entry.remoteFilePathsData != nil
                        || entry.content.rangeOfCharacter(from: CharacterSet(charactersIn: "`[<{/")) != nil
                        || (entry.content.contains("|") && entry.content.contains("---"))
                        || keepStandalone(entry) {
                        standalone.insert(entry.id.uuidString)
                    }
                }
            }
            let descriptors = ChatRowBuilder.rows(
                parts: parts,
                token: ownerID?.uuidString ?? root?.id.uuidString
                    ?? rowID.uuidString,
                phase: .settled, turnSeconds: turnSeconds, visibility: visibility,
                keepingTextIDs: standalone
            )
            // Keep the disclosure above the same first visible assistant bubble
            // as in the live list, even when a tool separates two text bubbles.
            // Imported entries without a trustworthy owner can contain several
            // independent answers. Keep their process beside its original answer.
            let firstBubbleID = descriptors.lazy.compactMap { descriptor -> UUID? in
                guard case let .text(ids, _, _) = descriptor else { return nil }
                return ids.last.flatMap(UUID.init(uuidString:))
            }.first
            let processAnchor: UUID
            if let firstBubbleID, let ownerID,
               textEntries.first(where: { $0.id == firstBubbleID })?.turnOwnerID == ownerID {
                processAnchor = firstBubbleID
            } else {
                processAnchor = rowID
            }
            for descriptor in descriptors {
                if let summary = descriptor.processSummary {
                    result.steps[processAnchor] = TurnStepsSummary(summary)
                    for step in summary.steps where step.kind == .progress && step.toolName == nil {
                        if let id = UUID(uuidString: step.id), textEntries.contains(where: { $0.id == id }) {
                            result.covered.insert(id)
                        }
                    }
                }
                if case let .text(ids, text, _) = descriptor, ids.count > 1,
                   let last = ids.last.flatMap(UUID.init(uuidString:)) {
                    result.joinedText[last] = text
                    let members = Set(ids.dropLast().compactMap(UUID.init(uuidString:)))
                    result.members[last] = members
                    result.covered.formUnion(members)
                }
            }
        }

        func noteOwner(_ entry: ChatEntry) {
            guard let owner = entry.turnOwnerID else { return }
            if let current = ownerID, current != owner {
                flush()
                root = nil
            }
            ownerID = owner
        }

        for item in items {
            switch item {
            case .entry(let entry):
                if entry.startsChatTurn {
                    flush()
                    root = entry
                    ownerID = entry.id
                    continue
                }
                noteOwner(entry)
                guard entry.role == "assistant",
                      !entry.isSystemAnchored,
                      entry.toolCardData == nil else {
                    // Interactive cards and steer messages are not turn boundaries,
                    // but text on opposite sides must not be joined across them.
                    parts.append(TurnPart(id: entry.id.uuidString, kind: .interactive,
                                          status: .completed, startedAt: entry.createdAt.timeIntervalSinceReferenceDate))
                    continue
                }
                let start = entry.createdAt
                    .timeIntervalSinceReferenceDate
                if let thought = entry.reasoning,
                   !thought.trimmingCharacters(
                       in: .whitespacesAndNewlines
                   ).isEmpty {
                    parts.append(TurnPart(
                        id: "reasoning-\(entry.id)",
                        kind: .thinking, status: .completed,
                        text: thought, startedAt: start,
                        endedAt: entry.reasoningSeconds.map {
                            start + $0
                        }
                    ))
                    if anchor == nil { anchor = entry.id }
                } else if let seconds = entry.reasoningSeconds {
                    parts.append(TurnPart(
                        id: "reasoning-\(entry.id)",
                        kind: .thinking, status: .completed,
                        startedAt: start, endedAt: start + seconds
                    ))
                    if anchor == nil { anchor = entry.id }
                }
                if entry.content.contains(where: { !$0.isWhitespace }) {
                    textEntries.append(entry)
                    lastText = entry
                    if entry.turnPartRole == "answer" {
                        answer = entry
                    }
                    parts.append(TurnPart(
                        id: entry.id.uuidString,
                        kind: entry.turnPartRole == "answer"
                            ? .final : .narration,
                        status: .completed, text: entry.content,
                        sourceID: entry.id.uuidString,
                        startedAt: start, endedAt: start
                    ))
                } else if entry.remoteImagePathsData != nil || entry.remoteFilePathsData != nil
                            || entry.imageData != nil || entry.imageDatasData != nil {
                    parts.append(TurnPart(id: entry.id.uuidString, kind: .file,
                                          status: .completed, startedAt: start, endedAt: start))
                }
            case .traceGroup(let entries):
                for entry in entries {
                    noteOwner(entry)
                    if anchor == nil { anchor = entry.id }
                    if let card = entry.toolCard,
                       !seenTools.insert(card.id).inserted {
                        continue
                    }
                    let start = entry.createdAt
                        .timeIntervalSinceReferenceDate
                    if let thought = entry.reasoning,
                       !thought.trimmingCharacters(
                           in: .whitespacesAndNewlines
                       ).isEmpty {
                        parts.append(TurnPart(
                            id: "reasoning-\(entry.id)",
                            kind: .thinking, status: .completed,
                            text: thought, startedAt: start,
                            endedAt: entry.reasoningSeconds.map {
                                start + $0
                            }
                        ))
                    } else if let seconds = entry.reasoningSeconds {
                        parts.append(TurnPart(
                            id: "reasoning-\(entry.id)", kind: .thinking, status: .completed,
                            startedAt: start, endedAt: start + seconds))
                    }
                    parts.append(TurnPart(
                        id: entry.id.uuidString, kind: .tool,
                        status: entry.toolCard?.resultFailed == true
                            ? .failed : .completed,
                        toolID: entry.toolCard?.id,
                        toolName: entry.toolCard?.toolName,
                        toolTitle: entry.toolCard?.title
                            ?? entry.traceEcho?.headline
                            ?? entry.content,
                        toolSummary: entry.toolCard?.summary
                            ?? entry.traceEcho?.outcome,
                        sourceID: entry.id.uuidString,
                        startedAt: start, endedAt: start
                    ))
                }
            }
        }
        flush()
        return result
    }

    /// 思考行键（等待行/直播/落定共用 ChatRowBuilder
    /// 单派生，展开只记一本账）
    static func thinkingRowKey(token: String) -> String {
        ChatRowBuilder.processKey(token: token)
    }

    func isRestoredAnswerText(_ entry: ChatEntry) -> Bool {
        entry.role == "assistant" && entry.turnPartRole != "partialFile" && entry.turnPartRole != "partialThought" && entry.toolCardData == nil
            && livePartialEntryIDs.contains(entry.id)
    }

    func hasPersistedOpenAssistantPartial() -> Bool {
        guard !livePartialEntryIDs.isEmpty,
              let thread = currentThread
        else { return false }
        return !liveTurnStore.hasPublishedText && thread.entries.contains(where: isRestoredAnswerText)
    }

    /// 本轮流式行键：账本在席取本轮用户条目 id
    /// 派生（与 applySettledTurn 落定登记同源同
    /// 值）；账本缺位（演示种子轮等）回落线程键
    /// （StreamingRowIdentity 既有回落口径）
    func liveStreamRowKey() -> String {
        if let activeRunUserEntryID, activeRunThreadID == currentThreadID {
            return StreamingRowIdentity.streamRowKey(userEntryID: activeRunUserEntryID)
        }
        let ledger = currentThreadID
            .flatMap {
                appState.runLedger.entry(forThreadID: $0)
            }
        if let ledger {
            return StreamingRowIdentity.streamRowKey(
                userEntryID: ledger.userEntryID
            )
        }
        if let threadID = currentThread?.id {
            return StreamingRowIdentity
                .fallbackStreamRowKey(threadID: threadID)
        }
        return "stream-live"
    }

    // MARK: - §494 发布接线（流式状态隔离治本改造）

    /// 流式高度桶步长（字）：桶保留（整表布局失效
    /// 成本仍在，不逐拍同步），步长 2026-12-02 流
    /// 式体感小修由 40 降到 8——40 字≈2 行一跳是
    /// 「一坨一坨」主犯（调查报告 20261202）；限宽
    /// 行宽约 16 字/行，8 字≈半行，行高至多滞后
    /// 半行同步、不再整行阶梯跳
    private static let liveHeightBucketStep = 8

    /// 流式高度桶：仅当换行数或字符跨桶步长阶梯
    /// 变化时才通知集合视图更新尾行高度，避免每
    /// 个 token 都触发整表布局失效。
    private static func liveHeightBucket(_ text: String) -> Int {
        let newlines = text.reduce(into: 0) { count, ch in
            if ch == "\n" { count += 1 }
        }
        return newlines + (text.count / Self.liveHeightBucketStep)
    }

    func offerStreamPublish() {
        liveTurnStore.publish(now: Date().timeIntervalSince1970)
    }

    func tickStreamPublish() {
        liveTurnStore.publish(now: Date().timeIntervalSince1970, tick: true)
    }

    func flushStreamPublish() {
        liveTurnStore.publish(now: Date().timeIntervalSince1970, flush: true)
        livePublishedBucket = Self.liveHeightBucket(liveTurnStore.publishedText)
    }

    func resetStreamPresentation() {
        liveTurnStore.reset()
        livePublishedBucket = -1
    }

    func liveActivityRow(
        _ activity: AgentActivity, styleKey: String,
        composer: ChatNativeRowHeightComposer, existingSummary: ChatProcessSummary? = nil
    ) -> ChatNativeRow {
        let summary = existingSummary ?? ChatRowBuilder.processSummary(
            parts: liveTurnStore.structureParts,
            token: activeRunUserEntryID ?? liveStreamRowKey(),
            phase: .live, visibility: processVisibility
        )
        let key = summary?.key ?? Self.thinkingRowKey(
            token: activeRunUserEntryID ?? liveStreamRowKey()
        )
        let steps = ProcessInlineStep.steps(from: summary)
            .filter { $0.kind != .thought || !$0.text.isEmpty }
        let expanded = !steps.isEmpty && rowStateLedger.expansionOverride(for: key) == true
        var revision = ChatNativeRowRevision()
        revision.addText(styleKey)
        revision.addFlag(expanded)
        let flags = processVisibility
        let showTool = flags.showToolProgress && liveTurnStore.structureParts.contains {
            $0.kind == .tool && $0.isOpen && !ChatRowBuilder.isSilentTool($0.toolName)
        }
        let store = liveTurnStore
        let responding = store.hasOpenPublishedText && !showTool
        let showThinking = flags.showReasoning && store.structureParts.contains { $0.kind == .thinking && $0.isOpen }
        // Replayed open parts do not prove that the server is still executing them.
        let confirmedLive: Bool
        switch runMachine.phase {
        case .reconciling, .unknown, .generating(stopping: true): confirmedLive = false
        default: confirmedLive = true
        }
        let showsActivity = confirmedLive && activity.isThinkingPhase && !responding && (showTool || showThinking)
        let waitingBetweenSteps = runMachine.phase == .generating(stopping: false)
            && activity.isThinkingPhase && !responding && !showsActivity
            && !steps.isEmpty && !store.turnParts.isSettled
            && activeRunApproval == nil && visibleClarify == nil
        let processing = (activity.isThinkingPhase || activity == .queued) && !responding && !showsActivity
            && steps.isEmpty && !store.turnParts.isSettled
        let label: String
        if !showsActivity, !steps.isEmpty, let summary {
            label = [summary.oneLine.title, summary.oneLine.meta].compactMap { $0 }.joined(separator: " · ")
        } else {
            label = activity.isThinkingPhase && !showsActivity
                ? L10n.string("处理中") : Self.activityPhaseLabel(activity)
        }
        let began = reasoningStartedAt ?? steps.compactMap(\.at).min()
        let reader = expanded ? rowStateLedger.processReader(for: key) : nil
        revision.addCount(ObjectIdentifier(store).hashValue)
        revision.addReal(began?.timeIntervalSinceReferenceDate)
        revision.addFlag(showsActivity)
        revision.addFlag(processing)
        revision.addFlag(waitingBetweenSteps)
        revision.addFlag(flags.showToolProgress)
        revision.addFlag(flags.showReasoning)
        revision.addText(label)
        revision.addCount(steps.count)
        if expanded {
            for step in steps {
                revision.addText(step.id)
                revision.addText(step.text)
                revision.addText(step.detail)
                revision.addFlag(step.failed)
            }
        }
        let viewport = processViewportHeight
        let height = OneDayMetrics.minTapTarget + (expanded
            ? OneDayMetrics.spacingXS + composer.processInlineContentHeight(
                steps: steps, viewportHeight: viewport)
            : 0)
        return ChatNativeRow(
            key: key, entryID: nil, revision: revision,
            height: height, heightIsProvisional: true,
            gapBefore: OneDayMetrics.chatGroupGap,
            completedSegmentAt: steps.isEmpty ? nil : began?.timeIntervalSinceReferenceDate,
            makeView: {
                AnyView(ChatLiveActivityFooter(
                    store: store, agentName: appState.agentDisplayName,
                    phaseLabel: label, showsActivity: showsActivity,
                    expanded: expanded, steps: steps,
                    onToggle: steps.isEmpty ? nil : {
                        toggleProcessRow(key, expanding: !expanded)
                    },
                    startedAt: began,
                    showToolProgress: flags.showToolProgress,
                    processing: processing,
                    waitingBetweenSteps: waitingBetweenSteps,
                    initialViewportHeight: viewport
                ).environment(\.processInlineReader, reader))
            }
        )
    }

    /// 活动行相位词（文案派生的第三级）：思考相位给
    /// 「思考中…」——不带秒数（主流不放逐秒数字，二
    /// 修件 5）；其余相位沿用 AgentActivity 既有文案
    static func activityPhaseLabel(
        _ activity: AgentActivity?
    ) -> String {
        switch activity {
        case .thinking:
            return "思考中"
        default:
            return activity?.label ?? ""
        }
    }

    /// 发送呈现口径（OpenBot 对齐）：气泡侧不挂任何
    /// 状态标记——排队由泡体浅色表达、状态由泡下文字
    /// 行表达、失败由失败行表达；此处只余分类谓词
    static func isOutboxWaitingState(_ state: ChatSendState?) -> Bool {
        state == .pending || state == .queued
            || state == .uploading || state == .linking
    }

    /// 共用呈现判定接线（2026-12-12 362 复
    /// 查）：纸飞机/顶栏/活动行同读 Core
    /// SendingLabelPolicy.presentationLabel。
    /// .sending 的 elapsed 按本次投递开始算（无
    /// 记录＝上进程遗留真投递，按已满宽限报）；
    /// 其余相位按调用方给的本次上屏/起飞秒数
    /// 算。生成信号只认属于本条的（在飞轮 user
    /// 条目＝本条且思考/部件/正文已到），前轮生
    /// 成不压本条排队文案
    func sendPresentationLabel(
        for entry: ChatEntry, phaseElapsed: TimeInterval = 0
    ) -> String? {
        _ = sendingLabelWakeEpoch
        let elapsed: TimeInterval
        if entry.sendState == .sending {
            elapsed = sendDeliveryStartedAt[entry.id].map {
                Date().timeIntervalSince($0)
            } ?? SendingLabelPolicy.graceSeconds
        } else {
            elapsed = phaseElapsed
        }
        let generation = activeRunUserEntryID
            == entry.id.uuidString
            && (reasoningStartedAt != nil
                || !liveTurnStore.structureParts.isEmpty
                || !liveTurnStore.currentText.isEmpty)
        return SendingLabelPolicy.presentationLabel(
            state: entry.sendState, elapsed: elapsed,
            hasGenerationSignal: generation)
    }

    static func outboxWaitingStatusText(for state: ChatSendState?) -> String {
        switch state {
        case .uploading: return "正在上传附件"
        case .linking: return "正在准备附件"
        default: return "等待发送"
        }
    }

    /// 用户泡体透明度：仅排队/上传/链接准备时降至 0.55，
    /// 正常发送乐观态保持 1.0；失败回全色（由失败行接）
    static func userBubbleOpacity(isWaitingOutbox: Bool) -> Double {
        isWaitingOutbox ? 0.55 : 1
    }

    // 2026-12-04 活动行统一：原「首段正文前三点占位」
    // （PlaceholderVisual／placeholderVisual／live-
    // PlaceholderContent）随泡下状态行一并退役——
    // 生成前的状态由列表尾部活动行承载（头像＋
    // 「正在思考…」），不再是助手侧的独立气泡。
    // 行高常量 livePlaceholderHeight 保留供旧钉测，
    // 呈现侧改读 outboxActivityRowHeight

    /// 文件牌组估算高（§320）：托管行用户泡下方
    /// FileChip 卡组的占位高。几何与 FileChip 本
    /// 体同源：卡高＝纵内边距 10×2＋max(图标盒
    /// 40, 名列高)；名列＝名行数×正文规格行高＋
    /// spacingXS＋副行 caption 规格行高；名行数
    /// 按文件名以 .body semibold 实测宽对牌内文
    /// 宽折算（至多 2 行，与本体 lineLimit 同
    /// 顶）；组高＝Σ卡高＋牌间 spacingXS×(n−1)，
    /// 上方有正文泡或图片行时另加行内 spacingS
    /// 一段。牌宽随气泡宽（屏宽−bubbleSide-
    /// Inset），牌内文宽再减左内边距 spacingSM、
    /// 图标盒 40 与其后 spacingSM、右侧「···」
    /// 钮 44。本估算只作量实到达前的占位（同
    /// provisionalRowHeight 纪律：产物/量实到达
    /// 即被覆盖，不冒充量实）
    func fileChipStackEstimate(
        for entry: ChatEntry, style: LayoutStyleContext
    ) -> CGFloat {
        let paths = entry.remoteFilePaths
        guard !paths.isEmpty else { return 0 }
        let bodyLine = InlineTextFonts.specLineHeight(
            textStyle: .body,
            category: style.sizeCategory,
            boldText: style.boldText
        )
        let captionLine = InlineTextFonts.specLineHeight(
            textStyle: .caption1,
            category: style.sizeCategory,
            boldText: style.boldText
        )
        let chipWidth = OneDayMetrics.userBubbleMaxWidth(
            contentWidth: UIScreen.main.bounds.width - 2 * OneDayMetrics.chatMessageGutter
        )
        let nameColumnWidth = max(
            1,
            chipWidth - OneDayMetrics.spacingSM - 40
                - OneDayMetrics.spacingSM - 44
        )
        let nameFont = UIFont.systemFont(
            ofSize: UIFont.preferredFont(
                forTextStyle: .body,
                compatibleWith: UITraitCollection(
                    preferredContentSizeCategory:
                        style.sizeCategory
                )
            ).pointSize,
            weight: .semibold
        )
        var total: CGFloat = 0
        for (index, rawPath) in paths.enumerated() {
            let path = FileLineAnchor.split(pathWithAnchor: rawPath).path
            if FileSendAssembly.catalogPart(for: path) != nil {
                total += FilePartCardView.estimatedHeight
                if index > 0 { total += OneDayMetrics.spacingXS }
                continue
            }
            let name = (path as NSString).lastPathComponent
            let measured = (name as NSString).size(
                withAttributes: [.font: nameFont]
            ).width
            let lines = min(
                2,
                max(1, Int(ceil(measured / nameColumnWidth)))
            )
            let column = max(
                40,
                CGFloat(lines) * bodyLine
                    + OneDayMetrics.spacingXS + captionLine
            )
            total += 20 + column
            if index > 0 { total += OneDayMetrics.spacingXS }
        }
        if !entry.content.isEmpty
            || !entry.remoteImagePaths.isEmpty {
            total += OneDayMetrics.spacingS
        }
        return total
    }

    /// 产物缓存同步直读（键与服务/预热同构：条目
    /// id×内容哈希×宽×样式键）——只读不产，产归
    /// 预热与服务异步路
    func cachedLayoutProduct(
        entryID: UUID,
        renderedText: String,
        width: CGFloat,
        style: LayoutStyleContext
    ) -> LayoutProduct? {
        guard !renderedText.isEmpty, width > 0 else {
            return nil
        }
        let key = LayoutProductKey(
            entryID: entryID,
            content: renderedText,
            width: Double(width),
            style: style.coreKey
        )
        return LayoutProductStore.cache.product(for: key)
    }

    /// 条目排版产物（台账 190 留账②·§335）：呈现
    /// 与预计算共用的查口——按键同步直读产物账
    /// （查键与生产方逐字同构：条目 id×呈现文本×
    /// LayoutProductService.textWidth 单源宽×当前
    /// 环境样式快照）；未命中回 nil（呈现走 §168
    /// 回落、预计算让位旧口径），产物由预热/量测
    /// 副产随后补齐、下趟重喂自然命中
    func entryLayoutProduct(
        _ entry: ChatEntry
    ) -> LayoutProduct? {
        let style = LayoutStyleContext(
            sizeCategory:
                dynamicTypeSize.contentSizeCategory,
            boldText: UIAccessibility.isBoldTextEnabled
        )
        let screenWidth = UIScreen.main.bounds.width
        if entry.role == "user" {
            return cachedLayoutProduct(
                entryID: entry.id,
                renderedText: entry.content,
                width: LayoutProductService.textWidth(
                    isUser: true, screenWidth: screenWidth
                ),
                style: style
            )
        }
        guard entry.role == "assistant",
              entry.toolCard == nil,
              entry.traceKey == nil,
              entry.echoKey == nil,
              entry.approvalKey == nil
        else { return nil }
        let scans = EntryScanMemo.scans(
            entryID: entry.id,
            content: entry.content,
            remoteImagePaths: entry.remoteImagePaths
        )
        let renderedText = ChatNativeRowHeightComposer
            .assistantDisplayText(
                entryID: entry.id, scans: scans
            ) {
                FileMetadataStore.shared
                    .existence(for: $0) == .exists
            }
        return cachedLayoutProduct(
            entryID: entry.id,
            renderedText: renderedText,
            width: LayoutProductService.textWidth(
                isUser: false, screenWidth: screenWidth,
                assistantText: renderedText
            ),
            style: style
        )
    }

    /// 条目产物段串（§335 呈现注入）：命中回段下
    /// 标→属性串表供 MarkdownText/Selectable-
    /// InlineText 直贴；未命中回 nil
    func entrySegmentProducts(
        _ entry: ChatEntry
    ) -> [Int: NSAttributedString]? {
        guard let product = entryLayoutProduct(entry)
        else { return nil }
        let strings = product
            .presentationSegmentStrings()
        return strings.isEmpty ? nil : strings
    }

    /// 暂定整行高（产物未就绪时）：按文本长度粗估
    /// 行数（每行约 18 字、CJK/英文混排中位口
    /// 径）——只决定未量实行在滚动几何中的占位，
    /// 产物/量实到达即被覆盖，不冒充量实
    func provisionalRowHeight(
        for entry: ChatEntry, lineFloor: CGFloat
    ) -> CGFloat {
        let chars = max(entry.content.count, 1)
        let lines = min(
            40, max(1, Int(ceil(Double(chars) / 18.0)))
        )
        return CGFloat(lines) * lineFloor
            + OneDayMetrics.bubblePaddingV * 2
    }

    // MARK: - 消息列表

    /// NEW 未读分界锚解析（台账 148）：打开/切入线
    /// 程时执行一次——以持久水位经 Core Unread-
    /// Divider 解析锚（第一条未读消息），随即把水
    /// 位推进到当前末条：锚在本次观看内定格（新消
    /// 息到达不移位、只演一次），下次打开水位已在
    /// 末条、无锚不画线。无线程/空线程只清锚
    func refreshUnreadAnchor() {
        guard let thread = currentThread else {
            unreadAnchorEntryID = nil
            return
        }
        let entries = thread.sortedEntries
        unreadAnchorEntryID = UnreadDivider.anchorEntryID(
            entries: entries.map {
                UnreadDivider.EntryStub(
                    id: $0.id, role: $0.role,
                    createdAt: $0.createdAt,
                    isToolCard: $0.toolCard != nil
                )
            },
            watermark: readMarkStore.watermark(for: thread.id)
        )
        if let last = entries.last {
            readMarkStore.advance(
                for: thread.id, entryID: last.id,
                date: last.createdAt
            )
        }
    }

    /// 时间分隔条落点（0.30.0，Core ChatTimeline）：只
    /// 对会话条目走查——工具卡条目（toolCard 非 nil）
    /// 不单独占分隔、也不重置锚点，以其所属回合的会
    /// 话条目时间为准；返回 条目 id → 分隔条文案
    func timelineDividers(
        for entries: [ChatEntry]
    ) -> [UUID: String] {
        let conversational = entries.filter { $0.toolCard == nil }
        let indices = ChatTimeline.dividerIndices(
            dates: conversational.map(\.createdAt)
        )
        var result: [UUID: String] = [:]
        let now = Date()
        for index in indices {
            let entry = conversational[index]
            result[entry.id] = ChatTimeline.dividerText(
                for: entry.createdAt, now: now
            )
        }
        return result
    }

    /// NEW 未读分界线（台账 148）：挂在未读锚条目
    /// 的气泡上方、时间分隔条之下；入场只演一次
    /// （账本记账、键由 ChatRowStateKeys 单点派生，
    /// 节拍与形态见 ChatUnreadDividerView）
    func unreadDivider(for entry: ChatEntry) -> some View {
        let key = ChatRowStateKeys.unreadDivider(entry.id)
        return ChatUnreadDividerView(
            arrived: rowStateLedger.hasAnimatedUnreadDivider(
                forKey: key
            ),
            onArrive: { [rowStateLedger] in
                rowStateLedger.markUnreadDividerAnimated(
                    forKey: key
                )
            }
        )
    }

    /// 时间分隔条（0.30.0，微信式素字）：居中、Foot-
    /// note 级（meta 角色）灰字、无气泡无底色块；文
    /// 案与落点全由 Core ChatTimeline 计算、本视图
    /// 只渲染
    func timelineDivider(_ text: String) -> some View {
        Text(text)
            .font(.meta)
            .foregroundStyle(DesignTokens.secondaryText)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityLabel("时间 \(text)")
    }

    // MARK: - 工具卡成组与直播区（0.36.10，诊断 D3-8/D3-10）

    /// 落定条目渲染计划（§449.9 起）：工具条目不进
    /// 本计划——活动呈现归页头胶囊活动行/直播占位
    /// 行，流内不再有工具卡（组卡形态随之退役）；时
    /// 间分隔走查只认会话条目、与本计划无关（映射在
    /// timelineDividers 独立计算）
    enum EntryRenderItem: Identifiable {
        case entry(ChatEntry)
        case traceGroup([ChatEntry])

        var id: UUID {
            switch self {
            case .entry(let entry): return entry.id
            case .traceGroup(let entries): return entries.first?.id ?? UUID()
            }
        }
    }

    /// 对话流内仅保留「要用户动手」的结构化卡。
    /// CLI / 代码执行是后台工具，大厂口径（§449.9、
    /// OpenBot 活动行）只进页头胶囊活动短语，不铺
    /// 满时间线——否则就是「攒一堆终端卡再发」。
    func isInlineInteractiveToolCard(_ entry: ChatEntry) -> Bool {
        guard let card = entry.toolCard else { return false }
        return Self.isUserFacingInteractiveToolCard(card)
    }

    /// 落盘工具卡所属轮次是否已终局（状态残留实锤
    /// 二）：本条还在直播 partial 集、或其轮主正是
    /// 当前在飞 run 的用户条目＝未终局；其余落盘卡
    /// 的轮次早已落定/中断，result=nil 须标已结束
    /// 无结果，不许在历史里永久转圈冒充进行中
    func toolCardTurnFinal(_ entry: ChatEntry) -> Bool {
        if livePartialEntryIDs.contains(entry.id) { return false }
        if activeRunThreadID == currentThreadID,
           let owner = entry.turnOwnerID,
           owner.uuidString == activeRunUserEntryID {
            return false
        }
        return true
    }

    static func isUserFacingInteractiveToolCard(_ card: ToolCard) -> Bool {
        GoalToolReceipt(card: card) != nil || TodoChecklistParser.parse(from: card) != nil
            || ClarifyPromptParser.parse(from: card) != nil
            || SubagentDelegationParser.parse(from: card) != nil
            || CloudComputerActionParser.parse(from: card) != nil
            || MCPElicitationParser.parse(from: card) != nil
    }

    /// 直播舱只挂需要用户看/点的卡；terminal/code 不进舱
    var userFacingInteractiveCards: [ToolCard] {
        // 云电脑／浏览器系：同轮只留最新一张接管卡，
        // 避免并行 navigate/screenshot/act 刷出三张。
        guard ownsLiveRows else { return [] }
        return Self.coalescedInteractiveToolCards(
            liveTurnStore.toolCards.filter(Self.isUserFacingInteractiveToolCard)
        )
    }

    /// 连续云电脑工具卡合流：只保留每段的最后一张。
    static func coalescedInteractiveToolCards(
        _ cards: [ToolCard]
    ) -> [ToolCard] {
        var result: [ToolCard] = []
        var pendingCloud: ToolCard?
        func flushCloud() {
            if let pendingCloud {
                result.append(pendingCloud)
            }
            pendingCloud = nil
        }
        for card in cards {
            if CloudComputerActionParser.isCloudComputerTool(card)
                || CloudComputerActionParser.parse(from: card) != nil
            {
                pendingCloud = card
            } else {
                flushCloud()
                result.append(card)
            }
        }
        flushCloud()
        return result
    }

    var currentThreadAnchoredIDs: Set<String> {
        guard let entries = currentThread?.entries else { return [] }
        return ApprovalAnchor.anchoredRecordIDs(
            keys: entries.compactMap { $0.approvalKey }
        )
    }

    func isHiddenReadOnlyTraceEntry(_ entry: ChatEntry) -> Bool {
        let snapshot = entry.traceEcho
        let headline = snapshot?.headline ?? entry.content
        let outcome = snapshot?.outcome ?? ""
        let label = snapshot?.targetLabel ?? ""
        let blob = "\(headline)\n\(outcome)\n\(label)\n\(entry.content)"

        // 头像仓 / preset 目录对账：成败都不进时间线
        // （存量「做了 N 件事」里那堆 yiriban-* 即此类）
        if blob.contains("预置头像")
            || blob.localizedCaseInsensitiveContains("presetId")
            || blob.localizedCaseInsensitiveContains("preset_id")
            || (blob.contains("不在目录")
                && (blob.contains("头像")
                    || blob.localizedCaseInsensitiveContains("avatar"))) {
            return true
        }
        // 未登记动作回落「做了一件事」：无用人话，聊天
        // 时间线不该堆基建对账。登记过的失败（如建旁聊）
        // 仍有专属短句，不受此条影响。
        if headline.contains("做了一件事") {
            return true
        }

        guard let snapshot, !snapshot.isFailed else { return false }
        return headline.contains("查看了目标列表")
            || outcome.contains("资源库")
            || headline.contains("检查了资源库")
    }

    func entryRenderItems(
        for entries: [ChatEntry]
    ) -> [EntryRenderItem] {
        // 同轮连续的留痕/工具活动条目折叠为单行安静活动行，避免刷屏
        var result: [EntryRenderItem] = []
        var traceBuffer: [ChatEntry] = []
        func flushTraces() {
            guard !traceBuffer.isEmpty else { return }
            result.append(.traceGroup(traceBuffer))
            traceBuffer.removeAll(keepingCapacity: true)
        }
        var pendingCloudEntry: ChatEntry?
        func flushCloudEntry() {
            if let pendingCloudEntry {
                result.append(.entry(pendingCloudEntry))
            }
            pendingCloudEntry = nil
        }
        for entry in entries {
            if entry.traceKey != nil || (entry.toolCard != nil && !isInlineInteractiveToolCard(entry)) {
                if isHiddenReadOnlyTraceEntry(entry) {
                    continue
                }
                flushCloudEntry()
                traceBuffer.append(entry)
            } else if let card = entry.toolCard,
                      CloudComputerActionParser.parse(from: card) != nil {
                // 同轮连续接管卡只留最后一张（大厂单浏览器面）
                flushTraces()
                pendingCloudEntry = entry
            } else {
                flushTraces()
                flushCloudEntry()
                result.append(.entry(entry))
            }
        }
        flushTraces()
        flushCloudEntry()
        return result
    }

    /// 渲染计划缓存（§135 B 案）：存上轮的分隔映射
    /// 与成组计划及命中键——引用型纯记账，不参与呈
    /// 现判定；键（Core ChatRenderPlanKey）由条目集
    /// 投影（id／工具卡数据有无／createdAt）＋线程
    /// ＋当日零点构成，任一失效条件变化即键变、计
    /// 划重算
    private final class RenderPlanCache {
        var key: ChatRenderPlanKey?
        /// D3/D2 乐观隐藏集戳（DESIGN §352）：与
        /// key 并列比对，隐藏集变化即计划失效
        var hiddenStamp: Set<UUID> = []
        /// 时间线工具过滤代数：terminal/code 退出
        /// 主对话后必须抬一代，否则旧缓存仍把 CLI
        /// 卡喂进 nativeRows
        var toolFilterGeneration: Int = 0
        var dividers: [UUID: String] = [:]
        var items: [EntryRenderItem] = []
        var answerKeys: [UUID: String] = [:]
        var sources: [UUID: [MessageSource]] = [:]
    }

    /// 与 isUserFacingInteractiveToolCard / 回响噪声隐藏同步抬升
    private static let timelineToolFilterGeneration = 5

    static func orderedTimelineEntries(_ entries: [ChatEntry]) -> [ChatEntry] {
        let ordered = ChatTimelineOrder.grouped(
            entries, id: { $0.id }, owner: { $0.turnOwnerID }, startsTurn: { $0.startsChatTurn },
            isSteer: { $0.role == "user" && $0.turnPartRole == "steer" },
            isAnswer: { $0.role == "assistant" && $0.answerRowKey != nil }
        )
        // Older caches may contain the same tool from both the live turn and
        // history. Collapse only plain copies inside the same turn. No data
        // is deleted and a call ID reused in a different turn stays visible.
        struct Call: Hashable { let owner: UUID; let name: String; let id: String }
        var root: UUID?
        var kept: [Call: (index: Int, quality: Int)] = [:]
        var result: [ChatEntry] = []
        result.reserveCapacity(ordered.count)
        for item in ordered {
            if item.startsChatTurn { root = item.id }
            guard item.role == "tool", item.traceKey == nil, item.approvalKey == nil,
                  let owner = item.turnOwnerID ?? root, let card = item.toolCard, !card.id.isEmpty else {
                result.append(item)
                continue
            }
            let call = Call(owner: owner, name: card.toolName, id: card.id)
            let quality = (card.resultFailed ? 8 : 0) + (card.result == nil ? 0 : 4)
                + (item.reasoning?.isEmpty == false ? 2 : 0) + (card.arguments == nil ? 0 : 1)
            if let original = kept[call] {
                if quality > original.quality {
                    result[original.index] = item
                    kept[call] = (original.index, quality)
                }
            } else {
                kept[call] = (result.count, quality)
                result.append(item)
            }
        }
        return result
    }

    /// 本帧渲染计划：先按键查缓存，未命中才走全量
    /// （sortedEntries 排序＋timelineDividers＋entry-
    /// RenderItems 三件一并缓存——只缓存其一、另一
    /// 件每帧现算等于没减负）。键的投影取 thread.
    /// entries 原始集（未排序）：投影不解码、不排序，
    /// 键内自带定序（见 Core make）
    func renderPlan(
        for thread: ChatThread
    ) -> (
        dividers: [UUID: String], items: [EntryRenderItem],
        sources: [UUID: [MessageSource]]
    ) {
        let key = ChatRenderPlanKey.make(
            threadID: thread.id,
            entries: thread.entries.map {
                ChatRenderPlanKey.EntryStub(
                    id: $0.id,
                    hasToolCardData: $0.toolCardData != nil,
                    createdAt: $0.createdAt, serverRowID: $0.serverRowID, owner: $0.turnOwnerID,
                    partRole: $0.turnPartRole, startsTurn: $0.startsChatTurn
                )
            },
            dayStamp: Calendar.current.startOfDay(for: Date())
        )
        if renderPlanCache.key == key,
           renderPlanCache.hiddenStamp == rewindHiddenEntryIDs,
           renderPlanCache.toolFilterGeneration
               == Self.timelineToolFilterGeneration {
            return (
                renderPlanCache.dividers, renderPlanCache.items,
                renderPlanCache.sources
            )
        }
        // D3/D2（DESIGN §352）：乐观隐藏集只在本计
        // 划层过滤（存储一字不动）；隐藏集入缓存戳
        // 比对，集变即计划重算、不许吃旧计划
        // 凭据回执条目同理只在本计划层过滤（存储与
        // 服务端记录一字不动）：回执是给模型的真
        // user 轮、照常发送与进上下文，但不上屏成
        // 气泡——用户可见回执只有密码卡自身的状态卡
        let visible = thread.sortedEntries.filter {
            !rewindHiddenEntryIDs.contains($0.id)
                && !$0.isVaultReceipt
        }
        let sorted = Self.orderedTimelineEntries(visible)
        var claimed = Set<String>()
        renderPlanCache.answerKeys.removeAll(keepingCapacity: true)
        for entry in sorted.reversed() {
            guard let key = entry.answerRowKey else { continue }
            renderPlanCache.answerKeys[entry.id] = claimed.insert(key).inserted ? key : "entry-\(entry.id.uuidString)"
        }
        let dividers = timelineDividers(for: sorted)
        let items = entryRenderItems(for: sorted)
        // D4 (§349): turn-level source aggregation,
        // derived in the same pass as dividers/items
        // -- entries map to segments (user = turn
        // boundary, tool entries carry their card,
        // finalized assistant entries receive), the
        // result is keyed back by entry id. Derived
        // only, never persisted: the tool rows' raw
        // payloads stay the single source of truth,
        // so history replay gains strips for free
        let segments = sorted.map {
            entry -> TurnSourceAggregation.SegmentItem in
            if entry.startsChatTurn {
                return .init(kind: .userMessage)
            }
            if let card = entry.toolCard {
                return .init(kind: .toolCard, card: card)
            }
            if entry.role == "assistant",
               entry.echoKey == nil,
               entry.approvalKey == nil,
               entry.traceKey == nil,
               !entry.content.trimmingCharacters(
                   in: .whitespacesAndNewlines
               ).isEmpty {
                return .init(kind: .assistantMessage)
            }
            return .init(kind: .other)
        }
        var sources: [UUID: [MessageSource]] = [:]
        for (index, list) in TurnSourceAggregation
            .sourcesByAssistantIndex(items: segments) {
            sources[sorted[index].id] = list
        }
        renderPlanCache.key = key
        renderPlanCache.hiddenStamp = rewindHiddenEntryIDs
        renderPlanCache.toolFilterGeneration =
            Self.timelineToolFilterGeneration
        renderPlanCache.dividers = dividers
        renderPlanCache.items = items
        renderPlanCache.sources = sources
        return (dividers, items, sources)
    }

    /// 在底判定单一派生点（§135 几何单源；键盘整
    /// 包 R2 定版，2026-11-13）：一切 isNearBottom
    /// 的重算只许经此一处，判定口径收进 Core
    /// BottomArrowVisibility——尾条在屏（事实）∨
    /// 距底 ≤7pt → 在底；距底 ≥176pt → 离底；中
    /// 段保持上一判定。旧口径（几何迟滞带 ≤96 进
    /// ＋事实覆盖）退役：96 进带喂的是估算总高、带
    /// 内误判正是症②（末条全文在屏而箭头不消）的
    /// 公式面。事实信号的单向性不变（只证在底、
    /// 不反证离底，原理见 Core BottomFactCalibra-
    /// tion 注）。消费方同源：滚动几何回调逐帧、
    /// 落定评估的校准收官。写加等值守卫，同值不
    /// 重算
    func applyBottomProximity(distance: CGFloat) {
        let calibrated = BottomArrowVisibility.isNearBottom(
            distance: distance,
            contentEndVisible: bottomDistanceRecorder
                .contentEndVisible,
            wasNearBottom: isNearBottom
        )
        if calibrated != isNearBottom {
            isNearBottom = calibrated
        }
    }

    /// 键盘动画参数的 SwiftUI 映射（R1）：时长取
    /// 通知原值；曲线 raw 0/1/2/3 依次对应 ease-
    /// InOut/easeIn/easeOut/linear，键盘自家曲线
    /// （raw 7）无公开 SwiftUI 等价、以 easeInOut
    /// 近似——视觉主导是舱本体的 UIView 动画（真
    /// 曲线、§194），留位侧的曲线差只在动画中段
    /// 产生亚帧级间距差、落定帧两路同值归零
    func keyboardSnapshotAnimation(
        duration: TimeInterval, curveRaw: Int
    ) -> Animation {
        switch curveRaw {
        case 1: return .easeIn(duration: duration)
        case 2: return .easeOut(duration: duration)
        case 3: return .linear(duration: duration)
        default: return .easeInOut(duration: duration)
        }
    }




    // 新承载跟随链（scrollToBottom / performScrollToBottom / evaluateSettle* / handleThreadSwitch / restoreThreadPosition / firstFrameSettle / closeSettleWatch）已拆离至 ChatView+ScrollFollow.swift
    // 对话内查找逻辑已拆离至 ChatView+HeaderAndActions.swift（Batch 5 #53）


    /// 审批锚定行（§165，规格 §4.3）：锚定条目按记录
    /// 在桥两集的现态出三形态——待批＝与流末尾区同一
    /// 张完整卡（共用 ChatApprovalCard、同一裁决路
    /// 径）；已决＝结论行（与枢纽历史行同句式：结论
    /// 图标＋标题＋结果措辞＋按规则后缀）；两处皆无
    /// 且缺席满两轮＝「已失效」灰行（标题取物化时落
    /// 盘的快照）。呈现判定全走 Core（rowState＋store
    /// 的缺席计数），本视图只渲染
    @ViewBuilder
    func approvalAnchorRow(_ entry: ChatEntry) -> some View {
        let store = appState.sharedHubStore()
        let recordID = ApprovalAnchor.recordID(
            fromKey: entry.approvalKey ?? ""
        ) ?? ""
        switch store.anchorRowState(recordID: recordID) {
        case .pending:
            // Bug3 修复：待批审批不在消息流内渲染，只出
            // 现在输入栏上方停靠卡（ChatApprovalZone）；
            // 消息流内只留已决汇总行，不再有可点按的待批
            // 卡片（2026-11-26 用户截图定版）
            EmptyView()
        case .decided(let item):
            HStack(spacing: OneDayMetrics.spacingXS) {
                Image(systemName: item.isApproved
                    ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(item.isApproved
                        ? DesignTokens.success : DesignTokens.danger)
                Text(item.headline)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
                Text("·")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                Text(item.isRuleApproved
                    ? L10n.string("已按规则放行")
                    : item.decisionLabel)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, OneDayMetrics.spacingXS)
        case .stale:
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(DesignTokens.tertiaryText)
                Text(entry.content)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
                Spacer()
                Text("已失效")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .padding(.horizontal, OneDayMetrics.spacingM)
            .padding(.vertical, OneDayMetrics.spacingS)
            .accessibilityElement(children: .combine)
        case .loading:
            // 审批数据还没拉到：行位占住、只给转圈，不
            // 提前判待批/已决/失效中的任何一种
            HStack(spacing: OneDayMetrics.spacingS) {
                ProgressView()
                Text(entry.content)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, OneDayMetrics.spacingM)
            .padding(.vertical, OneDayMetrics.spacingS)
        }
    }

    /// 锚点点达消费（§165）：请求在位时执行一次并清
    /// 零——切到目标线程后等一拍让条目进渲染，再滚
    /// 动定位＋点亮；目标条目不在该线程里（数据已变）
    /// 如实落空：停在该线程顶部附近、不滚不亮。请求
    /// 无键（threadOnly）只切线程
    func consumeApprovalAnchorRequest() {
        guard let request = appState.router.approvalAnchorRequest
        else { return }
        appState.router.approvalAnchorRequest = nil
        cancelSearchFocus()
        if appState.router.drawerThreadSelection != request.threadID {
            appState.router.drawerThreadSelection = request.threadID
        }
        guard let key = request.approvalKey,
              let thread = threads.first(
                  where: { $0.id == request.threadID }
              ),
              let entry = thread.entries.first(
                  where: { $0.approvalKey == key }
              )
        else { return }
        let token = beginFocusRequest(for: request.threadID)
        landSearchFocus(on: entry.id, token: token)
    }

    /// 目标委派回响行（§123 H1）：居中安静一行——小
    /// 图标＋事实正文＋时刻；不带气泡底、不挂长按菜单
    /// （它不是谁发的言）。入口四问备注：入口＝目标详
    /// 情「安排一件事」绑定的线程本身；形态与聊天流里
    /// 的系统性提示同族（居中、次级色），不新建视觉件
    func echoRow(_ entry: ChatEntry) -> some View {
        HStack(spacing: OneDayMetrics.spacingXS) {
            Image(systemName: "flag.checkered")
                .font(.system(size: FrameworkIcon.tinyGlyphSize))
                .foregroundStyle(DesignTokens.secondaryText)
                .accessibilityHidden(true)
            Text(entry.content)
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .multilineTextAlignment(.center)
            Text(entry.createdAt, format: .dateTime.hour().minute())
                .font(.caption2)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, OneDayMetrics.spacingXS)
        .accessibilityElement(children: .combine)
    }

    /// 留痕回响行（§229 物化归位）：流内紧凑形态——
    /// 主句一行＋对象行（会话类可点达、整行点达走既
    /// 有续聊通道）＋结果行（失败原文照上、danger
    /// 色，P0 契约：失败与成功同级、不折叠）。数据
    /// 读条目自带快照（entry.traceEcho，落盘时定
    /// 格），快照缺失降级为 content 主句一行。几何
    /// 承旧回响卡同族（surface 底＋hairline 边＋
    /// containerCorner），只收紧内距与字阶——它现
    /// 在是消息流里的一条，不再是流尾大卡
    func traceEchoRow(_ entry: ChatEntry) -> some View {
        let snapshot = entry.traceEcho
        let isFailed = snapshot?.isFailed ?? false
        let openableSessionID = snapshot?.openableSessionID
        let row = HStack(
            alignment: .top, spacing: OneDayMetrics.spacingS
        ) {
            Image(systemName: "wrench.and.screwdriver")
                .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .regular))
                .foregroundStyle(
                    isFailed ? DesignTokens.danger
                        : DesignTokens.secondaryText
                )
                .accessibilityHidden(true)
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingMicro
            ) {
                Text(snapshot?.headline ?? entry.content)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.primaryText)
                if let label = snapshot?.targetLabel,
                   !label.isEmpty {
                    HStack(spacing: OneDayMetrics.spacingMicro) {
                        Text(label)
                            .font(.footnote)
                            .foregroundStyle(
                                openableSessionID != nil
                                    ? DesignTokens.accent
                                    : DesignTokens.secondaryText
                            )
                            .lineLimit(1)
                        if openableSessionID != nil {
                            Image(systemName: "chevron.right")
                                .font(
                                    .system(size: FrameworkIcon.badgeGlyphSize, weight: .semibold)
                                )
                                .foregroundStyle(DesignTokens.accent)
                                .accessibilityHidden(true)
                        }
                    }
                }
                if let outcome = snapshot?.outcome,
                   !outcome.isEmpty {
                    Text(outcome)
                        .font(.footnote)
                        .foregroundStyle(
                            isFailed ? DesignTokens.danger
                                : DesignTokens.secondaryText
                        )
                        .lineLimit(isFailed ? 4 : 3)
                }
            }
            Spacer(minLength: 0)
            Text(traceEchoTimeText(entry.createdAt))
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .padding(.horizontal, OneDayMetrics.spacingM)
        .padding(.vertical, OneDayMetrics.spacingS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(
                cornerRadius: OneDayMetrics.containerCorner)
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: OneDayMetrics.containerCorner
            )
            .strokeBorder(
                isFailed ? DesignTokens.danger : DesignTokens.separator,
                lineWidth: 1
            )
        }
        .contentShape(Rectangle())
        // 点达：整行可点（承旧回响卡同手法），仅会话
        // 类目标接出口；点不达的行无动作、不装可点
        .accessibilityElement(children: .combine)
        // §379：点达行迁原生 Button（原点按手势＋自研
        // 按压修饰退役）；无会话目标的行保持纯展示——
        // 无动作不装可点、连反馈也不给（原 enabled 旗
        // 语义逐字保留）
        return Group {
            if let openableSessionID {
                Button {
                    openEchoSession(openableSessionID)
                } label: {
                    row
                }
                .accessibilityLabel(L10n.string("刷新"))
                .buttonStyle(.odPressable)
            } else {
                row
            }
        }
    }

    /// 回响行时间要素：今天只给时刻、跨日带月日（与
    /// 旧回响卡同口径；时刻取条目 createdAt——§229
    /// 起它就是事件时间本身，不再是另一处存的时间）
    func traceEchoTimeText(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(.dateTime.hour().minute())
        }
        return date.formatted(
            .dateTime.month().day().hour().minute())
    }

    /// 回响点达出口（承旧回响卡 onOpenSession 口
    /// 径）：已在本会话里点指向自己的回响不重复导
    /// 入；其余置位待续聊 id，由本页既有消费口导
    /// 入/切换（与管理页/频道页同路）
    func openEchoSession(_ sessionID: String) {
        if sessionID != currentThread?.serverSessionID {
            appState.router.pendingChatSessionID = sessionID
        }
    }

    /// 空态建议条段（§457 起为空态唯一构成）：§455 起建
    /// 议不再写死——StarterSuggestionsAssembly 以当
    /// 下已同步真数据（待批/目标/定时/资源库）现算
    /// 现排，凑不出才回落 EmptyChatSuggestions 冷启
    /// 池；点按即发送（走现行 send() 全链，不另建发
    /// 送路），点过即记账、短期内不重复出
    @ViewBuilder
    var emptyStateSuggestions: some View {
        // 322 空态重做（2026-12-06，对齐 ChatGPT／Claude
        // 手机端空态，抄形态不抄色）：
        // · 建议＝标题＋副标两行卡片，无三钮胶囊（＋／波
        //   形／× 在空态下皆无存在理由，见交卷论证）、无
        //   「换一批」（大厂建议无刷新控件，随新对话换）；
        // · 字阶走系统字阶：标题 .headline（17）／副标
        //   .subheadline（15）／引导 .footnote（13），
        //   不手写 pt；标题单行、不断句中截断；
        // · 全页只剩输入框发送钮一个墨色实心圆。
        let suggestions = StarterSuggestionsAssembly.currentSuggestions(
            appState: appState,
            explorationSeed: starterExplorationSeed
        )
        VStack(alignment: .leading, spacing: DesignTokens.promptGap) {
            ForEach(suggestions) { suggestion in
                Button {
                    Haptics.selection()
                    StarterSuggestionsAssembly.markUsed(suggestion)
                    switch suggestion.destination {
                    case .chat:
                        input = suggestion.text
                        composerFocusHandle.focusAtEnd()
                    case .idea(let id):
                        appState.router.ideaOpenRequest = id
                        appState.router.mainTabSwitchRequest = .ideas
                    case .session(let id):
                        openEchoSession(id)
                    case .goal(let id):
                        appState.router.goalOpenRequest = id
                        appState.router.mainTabSwitchRequest = .goals
                    case .approvals:
                        appState.router.requestHubDestination(.approvalHome)
                        appState.router.hubOpenRequested = true
                    }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: suggestion.symbol.isEmpty ? "sparkles" : suggestion.symbol)
                            .font(.system(size: DesignTokens.iconRegular, weight: .semibold))
                            .foregroundStyle(DesignTokens.accent)
                            .frame(width: 22, alignment: .center)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.string(suggestion.title))
                                .font(.headline)
                                .foregroundStyle(DesignTokens.primaryText)
                                .multilineTextAlignment(.leading)
                                .a11yLineLimit(1, ax: 2)
                            if !suggestion.subtitle.isEmpty {
                                Text(L10n.string(suggestion.subtitle))
                                    .font(.subheadline)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(IvoryPressButtonStyle())
                .contextMenu {
                    Button {
                        input = suggestion.text
                        send()
                    } label: {
                        Label("直接发送", systemImage: "paperplane")
                    }
                    Button(role: .destructive) {
                        Haptics.light()
                        StarterSuggestionsAssembly.markDismissed(suggestion)
                        starterExplorationSeed += 1
                    } label: {
                        Label("不感兴趣", systemImage: "hand.thumbsdown")
                    }
                }
            }
            Text(L10n.string("Or just start talking. I'll keep the thread."))
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .padding(.top, 8)
        }
        .padding(.horizontal, DesignTokens.pageMargin)
        .padding(.top, 34)
        .onAppear {
            StarterSuggestionsAssembly.recordImpressions(suggestions)
        }
    }



    /// 条目行内容（§257 起两承载共用同一构建，防两
    /// 承载行内容分叉）：分隔条（有则）＋气泡本体，
    /// §165 锚点点亮底色同在此处——旧承载挂 Lazy-
    /// VStack、新承载托管进容器 cell，行内容只有
    /// 本一处出处
    @ViewBuilder
    func entryRowContent(
        _ entry: ChatEntry, dividerText: String?,
        showsUnreadDivider: Bool = false,
        sources: [MessageSource] = [],
        flightMessage: SendFlightMessage? = nil
    ) -> some View {
        VStack(
            alignment: .leading,
            spacing: OneDayMetrics.spacingS
        ) {
            if let dividerText {
                timelineDivider(dividerText)
            }
            if showsUnreadDivider {
                unreadDivider(for: entry)
            }
            // §471（病二）：本条浮排在场期间原泡摘
            // 除——快照在原位独呈，杜绝「原泡压暗＋
            // 复刻盖上」的双份叠印（Exyte 本体抽出
            // 语义的过渡实现：几何/命中不动、只摘
            // 渲染）。快照走 bubble(entry) 直调、不
            // 经本行构建，不受此摘除影响
            Group {
                if let flightMessage {
                    SendFlightBubble(
                        message: flightMessage,
                        confirmed: entry.sendState == .accepted
                            || entry.sendState == .delivered,
                        presentationLabel: sendPresentationLabel(
                            for: entry,
                            phaseElapsed: flightMessage
                                .launchElapsedSeconds),
                        onPresentationWake: {
                            sendingLabelWakeEpoch += 1
                        }
                    ) {
                        bubble(entry)
                    }
                } else {
                    bubble(entry)
                }
            }
                .opacity(
                    reactionBarSession?.entryID == entry.id
                        ? 0 : 1
                )
            if !sources.isEmpty {
                // D4 (§349): the source strip is a
                // sibling slot of the bubble, not part
                // of bubble() itself (the floating-bar
                // snapshot replays bubble geometry; the
                // strip must not enter it). The slot gap
                // is this VStack's spacingS, matching
                // the composer's sourceStripSlot. No
                // messageMenu here: the strip is a
                // disclosure/link control; the menu
                // surface stays on the bubble chrome
                MessageSourceStripView(
                    sources: sources,
                    expansionKey: ChatRowStateKeys
                        .sourcesEntry(entry.id),
                    ledger: rowStateLedger
                )
            }
        }
        // §165：锚点点亮——点达请求命中的锚定行以
        // primaryTint 底色点亮（沿 §123 枢纽聚焦同
        // 手法），消费侧 2.5 秒后清
        .background(
            entry.id == anchorHighlightEntryID || entry.id == findController.highlightEntryID
                ? DesignTokens.cardSurface
                : Color.clear,
            in: RoundedRectangle(
                cornerRadius: OneDayMetrics.containerCorner
            )
        )
    }

    /// A completed send has no permanent status row. Keep recovery actions
    /// next to the failed message, including after switching conversations.
    @ViewBuilder
    func failedStatusRow(
        for entry: ChatEntry
    ) -> some View {
        let kind = appState.turnState
            .record(for: entry.id)?.lastFailureKind ?? .unknown
        let copy = SendFailureCopy.message(kind: kind)
        let inOutbox = isOutboxEntry(entry)
        let confirmed = Self.confirmedRunFailure(entry, kind: kind)
        HStack(spacing: OneDayMetrics.spacingS) {
            if confirmed {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.accent)
                    .accessibilityLabel("已发送")
            }
            Text(copy)
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
                .multilineTextAlignment(.trailing)
            if inOutbox || confirmed {
                Button {
                    forceRetryOutboxEntry(entry)
                } label: {
                    Text("重新发送")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
            if inOutbox {
                Button {
                    forceCancelOutboxEntry(entry)
                } label: {
                    Text("取消")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.danger)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.top, OneDayMetrics.spacingMicro)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
    }

    /// 回合活动状态：发送和思考期间显示状态行，正文
    /// 开始后由回答气泡承载输出；落定后再显示思考摘要。
    enum AgentActivity: Equatable {
        case sending
        case queued
        case thinking
        case outbox(String)

        var label: String {
            switch self {
            case .sending: return "发送中"
            case .queued: return L10n.string("排队中")
            case .thinking: return "思考中"
            case .outbox(let text): return text
            }
        }

        /// 思考相位为生成主相位（活动行文案派生据此
        /// 选微光与相位词），其余相位为等待类
        var isThinkingPhase: Bool { self == .thinking }
    }

    /// 无在飞事实时返回 nil，头部不出现。
    /// 2026-12-04 修正：「发送中」只认**最后一条用户
    /// 消息**且必须真在飞——旧实现扫全线程 any
    /// `.sending`，历史里中断/未落定的回合会一直冒
    /// 充当前回合，静置时也挂着「发送中…」
    func agentActivity() -> AgentActivity? {
        guard let thread = currentThread else { return nil }
        let message: ChatEntry?
        if activeRunThreadID == thread.id, let token = activeRunUserEntryID {
            message = thread.entries.first { $0.id.uuidString == token }
        } else {
            message = preparingSend?.thread?.id == thread.id ? preparingSend : nil
        }
        guard let lastUser = message else { return nil }
        // 排队/上传/准备附件：仍只认最后一条
        if !lastUser.sendFailed,
           Self.isOutboxWaitingState(lastUser.sendState) {
            return .outbox(outboxActivityLabel(for: lastUser))
        }
        // 相位只在真在飞时接（sendTask 起手至落定／
        // 对账恢复的在飞形态）；在飞属别线程时本页
        // 不报状态（切会话不串行）
        guard ownsLiveRows
        else {
            return nil
        }
        // 生成信号恒压过发送中（2026-12-12 发送慢
        // 专题放大器修复）：思考已起/部件已到/正文
        // 在流＝服务端已受理在跑，条目状态或相位再
        // 卡「发送中」文案也不许撒谎——旧实现
        // .sending 判定排在生成信号之前且信号算了
        // 没用（死变量），正文在流仍恒报发送中
        let hasGenerationSignal =
            reasoningStartedAt != nil
            || !liveTurnStore.structureParts.isEmpty
            || !liveTurnStore.currentText.isEmpty
        if hasGenerationSignal { return .thinking }
        if let waiting = ChatEngine.awaitingResponse(threadID: thread.id, entries: appState.runLedger.entries),
           waiting.userEntryID == lastUser.id.uuidString {
            if waiting.admissionStatus == .queued { return .queued }
            if lastUser.sendState == .accepted { return .thinking }
        }
        // 「发送中」标 2 秒宽限才亮（HQ 两件套，
        // SendingLabelPolicy）：宽限内活动行不亮
        // 发送中，受理回执先到即全程看不见；满宽
        // 限仍未受理才亮（2.05s 唤醒重算）
        let sendingLabelVisible =
            sendPresentationLabel(for: lastUser) == "发送中"
        if lastUser.sendState == .sending {
            return sendingLabelVisible ? .sending : nil
        }
        // 同步类文案已删（2026-12-12 先生令：常动焦虑），
        // 旧实现里 runMachine.phase 停在 reconciling/unknown
        // 就一直报同步，哪怕思考计时已经在跑、正文已经在
        // 流——对账/未知相位统一报思考折叠行动态文案。
        // 与 OpenBot 同序：有内容信号就压过协调态
        switch runMachine.phase {
        case .submitting:
            return sendingLabelVisible ? .sending : nil
        case .generating(stopping: false):
            return .thinking
        case .reconciling, .unknown:
            return .thinking
        default:
            return nil
        }
    }

    /// 与 OpenBot 同序：前有失败未清时，后续条目只
    /// 是排队、不该再报「等待发送」——文案改报排队
    /// 成因；323 改：只有退避中的失败条才算“挡路”，
    /// 钉死头已被泵跳过、不再报等待
    func outboxActivityLabel(for entry: ChatEntry) -> String {
        let heldByFailed = currentThread?.entries.contains { other in
            guard other.role == "user", other.sendFailed,
                  other.createdAt < entry.createdAt else {
                return false
            }
            let record = appState.turnState.record(for: other.id)
            if case .backoff = TurnRetryPolicy.decision(
                state: other.sendState, record: record, now: Date()
            ) {
                return true
            }
            return false
        } ?? false
        return heldByFailed
            ? "等待上一条失败消息处理"
            : Self.outboxWaitingStatusText(for: entry.sendState)
    }

    /// 回合头（与思考摘要头同一视觉语言：
    /// captionText＋次级色）。思考呈现走 HQ 状态机
    /// ReasoningPresentation（waitingWords/oneLine）
    @ViewBuilder
    func bubble(_ entry: ChatEntry, inAnswerSection: Bool = false) -> some View {
        if entry.traceKey != nil {
            // §229（回响物化归位）：留痕回响条目——流
            // 内紧凑回响行，不是气泡、不冒充任何一方
            // 发言（回响是 App 按桥侧留痕真源落的事实
            // 记录，见 TraceEchoMaterialization）
            traceEchoRow(entry)
        } else if entry.approvalKey != nil {
            // §165（锚点包）：审批锚定条目——按记录在
            // 桥两集里的现态渲染（待批卡或已决回执），状态
            // 判定走 Core ApprovalAnchor.rowState 单源；
            // 不是气泡、不冒充任何一方发言
            approvalAnchorRow(entry)
        } else if entry.echoKey != nil {
            // §123（H1）：目标委派回响条目——居中通知
            // 行，不是气泡、不冒充任何一方发言（回响
            // 是 App 按真源落的事实记录，见 GoalEcho）
            echoRow(entry)
        } else if let card = entry.toolCard {
            // 普通工具（含 CLI / 代码执行）归页头胶囊；
            // 对话流只渲染要用户动手的结构化卡
            if let receipt = GoalToolReceipt(card: card) {
                Button {
                    Task {
                        let goals = appState.sharedGoalsStore()
                        if let board = receipt.board { await goals.selectBoard(board, appState: appState) }
                        await goals.load(appState: appState)
                        appState.router.goalOpenRequest = receipt.taskID
                        appState.router.mainTabSwitchRequest = .goals
                    }
                } label: {
                    HStack {
                        Label(receipt.title, systemImage: "checklist")
                        Spacer()
                        Text("查看任务")
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if let todoItems = TodoChecklistParser.parse(from: card) {
                TodoChecklistCardView(items: todoItems)
            } else if let clarifyPrompt = ClarifyPromptParser.parse(from: card) {
                ClarifyPromptCardView(prompt: clarifyPrompt) { choice in
                    input = choice
                    send()
                }
            } else if let subagentCard = SubagentDelegationParser.parse(
                from: card, turnFinal: toolCardTurnFinal(entry)
            ) {
                SubagentDelegationCardView(card: subagentCard)
            } else if let cloudCard = CloudComputerActionParser.parse(
                from: card, turnFinal: toolCardTurnFinal(entry)
            ) {
                CloudComputerActionCardView(card: cloudCard) { target in
                    activeCloudTakeover = target
                }.id(card.id)
            } else if let elicitation = MCPElicitationParser.parse(from: card) {
                MCPElicitationCardView(prompt: elicitation) { responseText in
                    input = responseText
                    send()
                }
            } else {
                EmptyView()
            }
        } else if let receipt = AsyncDelegationCallbackParser.receipt(role: entry.role, content: entry.content) {
            AsyncDelegationReceiptView(text: receipt)
        } else if entry.role == "user",
                  let delegationCallback = AsyncDelegationCallbackParser.parse(from: entry.content) {
            AsyncDelegationResultCardView(
                data: delegationCallback,
                onPinAsResident: {
                    if let threadID = currentThread?.id {
                        let fallbackName = delegationCallback.batchID.map { "分身_\($0.suffix(4))" } ?? "专属分身"
                        let agent = residentSubagents.enlist(
                            name: fallbackName,
                            roleSummary: "后台委派转常驻协作分身",
                            model: delegationCallback.modelName,
                            in: threadID.uuidString
                        )
                        Haptics.success()
                        showNotice("已将 @\(agent.name) 设为常驻分身，随时可 @ 派活或点击卡片关闭")
                    }
                }
            )
        } else if entry.role == "user" {
            let rowWidth = UIScreen.main.bounds.width - 2 * OneDayMetrics.chatMessageGutter
            HStack(spacing: 0) {
                Spacer(minLength: rowWidth - OneDayMetrics.userBubbleMaxWidth(contentWidth: rowWidth))
                VStack(alignment: .trailing, spacing: OneDayMetrics.spacingXS) {
                    if let quote = entry.quote {
                        // §265（S3）：引用块是纯 Text 铬
                        // 件（无文本交互）——整行菜单挂载
                        // 面之一（源引用块含可点按钮、不
                        // 在此列，见 §265 报告登记）
                        quoteBlock(quote)
                            .modifier(messageMenu(for: entry))
                    } else if let sourceQuote = entry.sourceQuote {
                        sourceQuoteBlock(sourceQuote)
                    }
                    // §152：本地图走全集（allImage-
                    // Datas）成行——多图并排同高、单
                    // 图与旧单图块同形（卡尺寸同出
                    // rowCardSizes、单张逐字等于
                    // cardSize，卡体抽共用函数
                    // localImageCard）；旧单槽
                    // imageData 只取首图的呈现口径
                    // 随单槽落盘一并作废（见 Chat-
                    // Entry.imageDatasData）
                    // 修法 A：优先使用乐观快照，快照缺失
                    // 时才回落到持久化数据，绕过 SwiftData
                    // 刷新竞态
                    let localImageDatas = optimisticAttachments[entry.id] ?? entry.allImageDatas
                    if !localImageDatas.isEmpty {
                        // §265（S3）：图片行是铬件——整
                        // 行菜单挂载面之一
                        localImageRow(localImageDatas, entry: entry)
                            .modifier(messageMenu(for: entry))
                    }
                    // 0.8.0（P1）：历史导入的服务端图片
                    // （标记路径）——缩略经文件下载通道
                    // 取回，点开同一个全屏查看器
                    ForEach(entry.additionalRemoteImages(local: localImageDatas), id: \.self) { path in
                        // §130：卡形由 ServerRemoteImage
                        // 本体承载（radiusCard），此处不再
                        // 外挂裁形（旧 spacingM 双重裁角）
                        Button {
                            openImageViewer(
                                ChatImageViewerItem(
                                    source: .remotePath(path)
                                )
                            )
                        } label: {
                            ServerRemoteImage(path: path)
                                // §247.2 试点：同位挂 zoom 源
                                // 锚点（点开大图自此图长出）
                                .overlay {
                                    ZoomSourceAnchor(
                                        sourceID: ChatImageViewerItem(
                                            source: .remotePath(path)
                                        ).id
                                    )
                                    .frame(
                                        maxWidth: .infinity,
                                        maxHeight: .infinity
                                    )
                                    .allowsHitTesting(false)
                                }
                        }
                        .buttonStyle(.odPressable)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            A11yText.imageLabel(
                                fileName: (path as NSString)
                                    .lastPathComponent
                            )
                        )
                        .accessibilityHint(L10n.string("查看大图"))
                            // §265（S3）：图片卡是铬件——
                            // 整行菜单挂载面之一
                            .modifier(messageMenu(for: entry))
                    }
                    let userBody = entry.historyDisplayContent
                    if !userBody.isEmpty {
                        // 条 8（§14）：段落渲染前过断行整形
                        // （尾行孤字防护，TextShaping 纯函数）
                        // §152：正文改走 SelectableInline-
                        // Text 原地可选（plainRuns 不解析
                        // markdown、原文逐字呈现，与旧裸
                        // Text 一致）；字阶角色与旧口径同
                        // ——0.3.8 第 29 条 .callout 基准
                        // （0.4.4 定 16）由 textStyle 承
                        // 担、0.26.0 主题泡字色由 fore-
                        // ground 承担（默认行浅档与
                        // bodyInk 同值、暗档见 Palette 注）
                        // §263：字阶随正文单源升 .body
                        // （用户/助手同档，见 LayoutStyle-
                        // Context.coreKey 注）
                        AssistantProseLayout(maxWidth: OneDayMetrics.userBubbleMaxWidth(contentWidth: rowWidth)) {
                            SelectableInlineText(
                                paragraphs: [
                                    // §271：整形后移 run 层
                                    // （plainRuns 不解析、整形
                                    // 只在产出 run 上施加尾行
                                    // 绑定；数字串内部不插符、
                                    // 检测令牌不断裂）
                                    InlineTextParagraph(
                                        runs: TextShaping.shapeRuns(
                                            InlineRunBuilder.plainRuns(
                                                userBody
                                            )
                                        )
                                    )
                                ],
                                textStyle: .body,
                                foreground: DesignTokens.userBubbleText,
                                linkColor: DesignTokens.userBubbleText,
                                onSelectionChange: { active in
                                    noteTextSelection(
                                        entryID: entry.id, active: active
                                    )
                                },
                                // 正文双击选词交给 UITextView，长按归消息菜单。
                                allowsDirectSelection: false,
                                // §335：用户正文产物段串直
                                // 贴（产物 plain 段与本段同
                                // 源同式——同整形拼装 §271、
                                // 同前景令牌）；未命中走
                                // §168 拼装回落
                                prebuiltAttributed:
                                    entrySegmentProducts(entry)?[0],
                                // §503：查找着色（命中行正
                                // 文命中词加底；非命中行 nil）
                                // 2026-11-27：两档强调——当前
                                // 命中强背景、其他命中弱背景
                                searchHighlightQuery:
                                    findHighlightQuery(for: entry.id),
                                searchIsCurrentMatch:
                                    entry.id == findController.session.currentMatchID
                            )
                                .padding(.horizontal, OneDayMetrics.bubblePaddingH)
                                .padding(.vertical, OneDayMetrics.bubblePaddingV)
                        }
                            .background {
                                // 0.3.4 去染色（§19 变/不变表）：
                                // 用户气泡是表面容器、归中性，
                                // primaryTint 染色撤销
                                // 0.3.8 第 26 条：纯白 #FFFFFF
                                // 在 #FCFCFC 底上等于无气泡——
                                // 换中性浅灰 userBubbleFill，与
                                // 助手泡同家族拉开深浅、恒中性
                                // §265（换代包 5·S3）：整行菜单
                                // 挂载面下移到本背景层（气泡背
                                // 景＋内边距带）——背景层不是文
                                // 本视图的祖先，长按文本归
                                // UITextView 原生选字＋编辑菜
                                // 单；长按落在背景/边距带上仍
                                // 出整行菜单（DESIGN §265）
                                ChatBubbleBackground(user: true)
                            }
                            // §414 增补（断网规格 5.3）：未
                            // 确认发送的泡体浅色态——谓词
                            // isUnconfirmedSend 在途时整泡
                            // （字色与填充同体）降至 0.45，
                            // 服务端确认（delivered/落定）
                            // 后 0.2s 过渡回全色（Muse 形
                            // 态）；只改呈现不改几何——行
                            // 高合成器不感知颜色，翻转前后
                            // 行高逐值不变（§407 钉测把守）
                            .opacity(Self.userBubbleOpacity(
                                isWaitingOutbox:
                                    Self.isOutboxWaitingState(entry.sendState)
                            ))
                            .animation(
                                .easeInOut(duration: 0.2),
                                value: Self.isOutboxWaitingState(entry.sendState)
                            )
                            .modifier(messageMenu(for: entry))
                    }
                    outgoingFileCards(for: entry)
                    if entry.sendFailed {
                        failedStatusRow(for: entry)
                    }
                }
                // §265（S3）：整行菜单自此不在行根挂载
                // （旧挂法罩住文本面、长按文本先出整行
                // 菜单——已下移到各铬件面，见上）
                // 台账 187：反应 pill 压气泡底角·朝中线
                // 侧（用户行左下，§334 正名），半身悬出
                // ——悬出净深由行高合成器的 reactionReserve
                // 同步预留（ChatReactionMetrics 单源）
                .overlay(alignment: .bottomLeading) {
                    reactionChrome(for: entry)
                        .offset(
                            x: ChatReactionMetrics.cornerInset,
                            y: ChatReactionMetrics.hangDepth
                        )
                }
                .modifier(swipeReply(for: entry))
            }
        } else {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                // §152：登记交付标记先拆（Core 纯函
                // 数）——文件围栏卡独立行
                // 从正文摘除、走下方交付项呈现（按
                // 号取登记 meta 渲染，见 Delivery-
                // Views）；裸路径兜底（§129/§136）
                // 只管拆剩的正文，两层不打架
                // §199：本组派生扫描改条目级备忘（Core
                // EntryScanMemo，键＝条目 id×内容哈希）
                // ——同内容第二遍起零重扫、产出与逐遍
                // 现算逐字相等；各扫描的口径仍以其各
                // 自来源注（§152/§136/§143/§154）为准
                let scans = EntryScanMemo.scans(
                    entryID: entry.id,
                    content: entry.content,
                    remoteImagePaths: entry.remoteImagePaths
                )
                // 文件部件（2026-12-06 文件发送）：整条
                // 内容是 content_blocks 信封时，file 块
                // 走文件卡、text 块走正文；旧纯文本不进
                // 此口（decodeEnvelope 只认信封）
                let envelopeBlocks = scans.envelopeFiles == nil ? MessageBlockCodec.decodeEnvelope(entry.content) : nil
                let fileBlocks = scans.envelopeFiles ?? []
                let envelopeText: String? = envelopeBlocks.map {
                    $0.compactMap {
                        guard case .text(let text) = $0 else { return nil }
                        return text
                    }.joined(separator: "\n\n")
                }
                // 卡片围栏已在 EntryScanMemo 拆分：
                // scans.cards 原生渲染、scans.text 为
                // 摘除围栏后的正文（旧标记原文降级
                // 纯文本，不再解析）
                // 聊天可靠性包（2026-11-13）：整条消息
                // 就是一条裸路径（形态判定在 Core
                // wholeMessagePath）——那是 AI 把文件
                // 当整条回复交付（实案：只回 /opt/
                // data/cache/scratch/avatar_small.
                // png、两次）。此形态不走 §129/§143
                // 的存在性门降级路（门一失败路径就原
                // 样躺回正文、用户读作「还是目录」）：
                // 路径行无条件从正文摘除、改走下方附
                // 件区直取字节——图片走 ServerRemote-
                // Image（自带加载/失败占位卡）、文件
                // 走 BarePathFileCard（确证不在出失效
                // 卡）；两处候选集里同步排除它、不重
                // 复成牌。多行正文里的路径提及仍归
                // §129/§143，本口只认整条消息
                let wholePathRef = FileRefDetector
                    .wholeMessagePath(in: scans.text)
                // §143：裸路径图片内联——独立成行/段内
                // 单独成词的图片路径（形态判定在
                // Core）不再降为文件牌：走下方图片行
                // 出图（AssistantMediaImage 的存在性
                // 门把关，未确证不出图、查无不露牌）；
                // 独立成行且已确证存在的，把路径行从
                // 气泡正文摘除（只剩图、不剩生路径一
                // 行）；未确证/查无的正文维持原样纯文
                // 本（§129 降级口径，内容不消失）
                let inlineImages = scans.inlineCandidates
                    .filter { $0.path != wholePathRef?.path }
                // §199：摘行扫描同走备忘——摘行集由存
                // 在性派生、签名入键，存在性翻转即重
                // 算，语义与逐遍现算恒等
                let textAfterCards = scans.text
                // 信封条目：正文只读信封里的 text 块
                let displayText = envelopeText ?? EntryScanMemo.displayText(
                    entryID: entry.id,
                    mediaText: textAfterCards,
                    stripPaths: Set(
                            inlineImages.filter {
                                $0.isStandaloneLine
                                    && FileMetadataStore.shared
                                        .existence(for: $0.path)
                                        == .exists
                            }.map(\.path)
                        ).union(
                            // 可靠性包：整条裸路径无条件
                            // 摘行——附件区直取字节接管
                            // 呈现（含取不到时的失效
                            // 态），正文永不退回生路径
                            wholePathRef.map { [$0.path] } ?? []
                        )
                    )
                // 0.8.0（P1）：助手消息的服务端图片（历
                // 史导入形态）与用户侧同口径：缩略＋点开
                // 全屏
                ForEach(entry.remoteImagePaths, id: \.self) { path in
                    // §130：卡形由 ServerRemoteImage
                    // 本体承载（radiusCard），此处不再
                    // 外挂裁形（旧 spacingM 双重裁角）
                    Button {
                        openImageViewer(
                            ChatImageViewerItem(
                                source: .remotePath(path)
                            )
                        )
                    } label: {
                        ServerRemoteImage(path: path)
                    }
                    .buttonStyle(.odPressable)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        A11yText.imageLabel(
                            fileName: (path as NSString)
                                .lastPathComponent
                        )
                    )
                    .accessibilityHint(L10n.string("查看大图"))
                }
                // §143：裸路径图片行——与 MEDIA 行同
                // 形态（AssistantMediaImage §130 定高
                // 卡），存在性门在视图本体
                ForEach(inlineImages, id: \.path) { ref in
                    // §265（S3）：图片卡是铬件——整行菜单
                    // 挂载面之一
                    AssistantMediaImage(path: ref.path) {
                        openImageViewer(
                            ChatImageViewerItem(
                                source: .remotePath(ref.path)
                            )
                        )
                    }
                    .modifier(messageMenu(for: entry))
                }
                // 文件部件（2026-12-06）：信封里的 file
                // 块按引用成卡（名＋大小＋下载），点开已
                // 下载文件走 QuickLook（与 presentChat-
                // FileRoute 同口径：QL 认则预览）
                ForEach(fileBlocks, id: \.fileID) { part in
                    // §265（S3）：文件卡是铬件——整行菜单
                    // 挂载面之一
                    FilePartCardView(part: part) { url in
                        chatQuickLookItem = ChatQuickLookItem(
                            url: url, name: part.fileName
                        )
                    }
                    .modifier(messageMenu(for: entry))
                }
                // 云电脑实时预览卡：拦截操作网址，点进全屏接管
                ForEach(scans.cloudComputer.targets) { target in
                    CloudComputerChatPreviewCard(target: target) {
                        activeCloudTakeover = target
                    }
                    .modifier(messageMenu(for: entry))
                }

                // 聊天可靠性包：整条裸路径的附件区——
                // 呈现与 remoteImagePaths 行同口径（图
                // 片 ServerRemoteImage 定高卡＋点开查
                // 看器，加载失败自带诚实占位卡；文件
                // BarePathFileCard，确证不在出失效
                // 卡）；正文已在上方无条件摘行，这里
                // 是这条消息唯一的呈现
                if let wholePathRef {
                    if FileRefDetector.isImagePath(
                        wholePathRef.path
                    ) {
                        Button {
                            openImageViewer(
                                ChatImageViewerItem(
                                    source: .remotePath(
                                        wholePathRef.path
                                    )
                                )
                            )
                        } label: {
                            ServerRemoteImage(path: wholePathRef.path)
                        }
                        .buttonStyle(.odPressable)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(
                            A11yText.imageLabel(
                                fileName: (wholePathRef.path
                                    as NSString)
                                    .lastPathComponent
                            )
                        )
                        .accessibilityHint(L10n.string("查看大图"))
                            // §265（S3）：整条裸路径图卡是
                            // 铬件——整行菜单挂载面之一
                            .modifier(messageMenu(for: entry))
                    } else {
                        // §265（S3）：整条裸路径文件卡是
                        // 铬件——整行菜单挂载面之一
                        BarePathFileCard(path: wholePathRef.path) {
                            openChatFile(
                                wholePathRef.path,
                                anchor: wholePathRef.anchor
                            )
                        }
                        .modifier(messageMenu(for: entry))
                    }
                }
                // 正文只剩标记行被摘空时不渲染空气泡；
                // 无标记的旧消息行为逐字不变。§143：
                // 正文喂摘除已确证独立行图片后的
                // displayText；整条只剩图片/交付项时
                // 同理不渲染空气泡（可靠性包：整条裸
                // 路径已由附件区承接、同入此判据）
                if !displayText.isEmpty
                    || (inlineImages.isEmpty
                        && scans.cards.isEmpty
                        && fileBlocks.isEmpty
                        && scans.cloudComputer.targets.isEmpty
                        && wholePathRef == nil) {
                    // 气泡限宽（2026-12-04 统一，用户亲
                    // 点）：取消「宽类」豁免——含代码块/
                    // 表格/行内图的消息此前整条满宽，真机
                    // 上读作「有的限有的不限」。现所有助
                    // 手气泡同读 bubbleMaxWidthFraction，
                    // 呈现／量测／产物宽仍三面同源
                        assistantBubble(
                            menuEntry: entry, inline: inAnswerSection
                        ) {
                            MarkdownText(
                                displayText,
                                onSelectionChange: { active in
                                    noteTextSelection(
                                        entryID: entry.id, active: active
                                    )
                                },
                                segmentProducts:
                                    entrySegmentProducts(entry),
                                allowsDirectSelection: false,
                                searchHighlightQuery:
                                    findHighlightQuery(for: entry.id),
                                searchIsCurrentMatch:
                                    entry.id == findController.session.currentMatchID,
                                onOpenImageGallery: { imageViewerSession = $0 }
                            )
                        }
                }
                // 0.8.0（P1）：正文里的服务端文件路径出
                // 文件牌（探测纯函数在 Core，标记图片路
                // 径已由上面的图片行承接、此处排除）；
                // §125 起点开落文件打开页中间页，图片
                // 扩展名仍直接进图片查看器
                // §125：锚点感知探测——路径带 `#L12-
                // L20` 时牌透传锚点，打开页进阅读页
                // 定位高亮（仅 text 类消费）
                // §129：成牌收紧——改走 detectStand-
                // aloneAnchored（只有单独成行的路径才
                // 成牌、且须在下载根内；行内提及的拟
                // 议/举例路径一律纯文本），呈现走
                // AssistantFileChip 的存在性门（校验
                // 确证存在才出牌，查无此文件降纯文
                // 本；诊断 file-ref-404-diagnosis-
                // 20261111：旧口径约 38% 助手侧牌点
                // 开必 404）
                // §136：MEDIA: 图片路径已由图片行承
                // 接，一并排除、不再重复成文件牌
                // §143：裸路径图片候选同理排除——图
                // 片永不降为文件卡（查无此图时正文纯
                // 文本就是它的降级形态）
                // 信封条目不跑裸路径探测（JSON 里的
                // download_url 不是用户写的路径行）
                let fileRefs = envelopeBlocks == nil && scans.envelopeFiles == nil
                    ? FileRefDetector.detectStandaloneAnchored(
                        in: entry.content,
                        excluding: entry.remoteImagePaths
                            + inlineImages.map(\.path)
                            + (wholePathRef.map { [$0.path] } ?? [])
                    )
                    : []
                if !fileRefs.isEmpty {
                    VStack(
                        alignment: .leading,
                        spacing: OneDayMetrics.spacingXS
                    ) {
                        ForEach(fileRefs, id: \.path) { ref in
                            AssistantFileChip(path: ref.path) {
                                openChatFile(
                                    ref.path, anchor: ref.anchor
                                )
                            }
                        }
                    }
                    // §265（S3）：文件牌组是铬件——整行
                    // 菜单挂载面之一
                    .modifier(messageMenu(for: entry))
                }
                // 卡片围栏原生渲染（直播/历史同路；
                // file 卡带 delivery_id 走登记交付项）
                if !scans.cards.isEmpty {
                    CardFenceStack(
                        cards: scans.cards,
                        onOpenImage: { meta in openDeliveryFile(meta) },
                        onOpenFile: { meta in
                            openDeliveryFile(meta)
                        },
                        onOpenURL: { url in
                            UIApplication.shared.open(url)
                        },
                        onPreviewFile: { url, name in
                            chatQuickLookItem = ChatQuickLookItem(
                                url: url, name: name)
                        },
                        onChoose: { [threadID = currentThread?.id] text in
                            insertCardChoice(text, in: threadID)
                        }
                    )
                    .modifier(messageMenu(for: entry))
                }
                // §441：选择框挂气泡下方随行滚动（与
                // 审批卡的输入栏上方固定面分工不同）；
                // 无卡/非尾位/演示态恒不出（状态派生
                // 见 optionsCardState），行高由合成器
                // optionsCardSlot 同值预留
                optionsCard(for: entry)
            }
            // §265（S3）：整行菜单自此不在行根挂载（已
            // 下移到气泡背景层与各铬件面，见上）
            // 台账 187：反应 pill 压气泡底角·朝中线
            // 侧（AI 行右下，§334 正名），余口径同用户支
            .overlay(alignment: .bottomTrailing) {
                reactionChrome(for: entry)
                    .offset(
                        x: -ChatReactionMetrics.cornerInset,
                        y: ChatReactionMetrics.hangDepth
                    )
            }
            .modifier(swipeReply(for: entry))
        }
    }

    /// 选择框状态派生（§441）：覆盖层卡与本条目
    /// 钉桩对上才有资格，再按线程尾位/在飞/演示
    /// 态过 Core 纯派生（OptionsCardLogic）
    func optionsCardState(
        for entry: ChatEntry, in thread: ChatThread
    ) -> OptionsCardState {
        guard let card = appState.optionsOverlay
                .card(for: thread.id),
              entry.serverRowID == card.serverRowID
        else { return .hidden }
        let entries = thread.sortedEntries
        let isTail = entries.last(where: {
            $0.role == "assistant" && $0.toolCard == nil
        })?.id == entry.id
        let hasUserAfter: Bool = {
            guard let index = entries.firstIndex(
                where: { $0.id == entry.id }
            ) else { return false }
            return entries[(index + 1)...].contains {
                $0.role == "user"
            }
        }()
        return OptionsCardLogic.state(
            card: card,
            isTailAssistant: isTail,
            hasUserAfter: hasUserAfter,
            runInFlight: isStreaming || isDrivingRun,
            isDemo: appState.isDemo
        )
    }

    /// 选择框行高输入（§441）：状态非 hidden 才成
    /// facet（行高合成器 optionsCardSlot 消费）
    func optionsCardHeightInput(
        for entry: ChatEntry, in thread: ChatThread
    ) -> OptionsCardHeightInput? {
        let state = optionsCardState(for: entry, in: thread)
        guard state != .hidden,
              let card = appState.optionsOverlay
                .card(for: thread.id)
        else { return nil }
        return OptionsCardHeightInput(
            state: state,
            optionCount: card.options.options.count
        )
    }

    /// 选择框呈现（§441）：状态 hidden 恒不出行
    @ViewBuilder
    func optionsCard(for entry: ChatEntry) -> some View {
        if let thread = currentThread {
            let state = optionsCardState(
                for: entry, in: thread
            )
            if state != .hidden,
               let card = appState.optionsOverlay
                .card(for: thread.id) {
                OptionsCardView(
                    state: state,
                    options: card.options.options,
                    onSelect: { option in
                        sendOption(option, in: thread)
                    }
                )
            }
        }
    }

    /// 点选即发（§441）：点任一项＝把该项 sendText
    /// 经既有发送链发出（与键盘发送同路、含 §419
    /// drain 排队）；编辑态/引用/附件在席时忽略点
    /// 选（卡保持 live），不许借道改掉用户正在编
    /// 的发送。点选即消费：先记已选（卡收起为回
    /// 执行），发送失败走 §414 发件箱原位重试、
    /// 卡不复活防双发
    func sendOption(
        _ option: MessageOption, in thread: ChatThread
    ) {
        guard unsentEditTargetID == nil else { return }
        input = option.sendText
        composerFocusHandle.focusAtEnd()
    }

    /// 反应铬件（台账 187＋§432 分工）：镜像非空才
    /// 在场——构建时同步已知（导入/回补/乐观写都
    /// 先落镜像），无异步翻转。按 author 分型两
    /// 面：自己的段走 pill（点段＝撤回，apply-
    /// Reaction 单写口），助手的段走气泡角小角标
    /// （AgentReactionBadgeView，在场判定 Core
    /// AISelfReactionDecision 单点——开关关即不
    /// 在场），两面同角并排、永不合并。视图本体
    /// 在 ChatReactionViews（用户/助手两支共用一
    /// 份形态与挂载几何）
    @ViewBuilder
    func reactionChrome(for entry: ChatEntry) -> some View {
        let own = MessageReactions.ownReactions(
            in: entry.reactions
        )
        let badge = AISelfReactionDecision.badgeEmoji(
            reactions: entry.reactions,
            featureEnabled: aiSelfReactionsEnabled
        )
        if !own.isEmpty || badge != nil {
            HStack(spacing: 6) {
                if !own.isEmpty {
                    ReactionPillView(
                        reactions: own,
                        onClearOwn: {
                            applyReaction(nil, for: entry)
                        }
                    )
                }
                if let badge {
                    AgentReactionBadgeView(emoji: badge)
                }
            }
        }
    }

    func rememberOutgoingFiles(_ payloads: [(name: String, data: Data)], for entryID: UUID) {
        let files = payloads.map { OutgoingFileUpload.File(name: $0.name, size: $0.data.count) }
        outgoingFileUploads[entryID] = files.isEmpty ? nil : OutgoingFileUpload(files: files)
    }

    func outgoingFileUpload(for entry: ChatEntry) -> OutgoingFileUpload? {
        guard entry.role == "user", entry.remoteFilePaths.isEmpty || entry.pendingFileCount > 0 else { return nil }
        if let upload = outgoingFileUploads[entry.id] { return upload }
        guard Self.isOutboxWaitingState(entry.sendState) || entry.sendFailed,
              let records = try? stagedSendStore.manifest(entryID: entry.id),
              !records.isEmpty else { return nil }
        return OutgoingFileUpload(files: records.map { .init(name: $0.fileName, size: $0.byteCount) })
    }

    @ViewBuilder
    private func outgoingFileCards(for entry: ChatEntry) -> some View {
        let paths = entry.remoteFilePaths
        let upload = outgoingFileUpload(for: entry)
        let count = (upload?.files.count ?? 0) + paths.count
        if count > 0 {
            VStack(alignment: .trailing, spacing: OneDayMetrics.spacingXS) {
                ForEach(0..<count, id: \.self) { index in
                    if let upload, index >= paths.count {
                        let fileIndex = index - paths.count
                        FileChip(
                            path: upload.files[fileIndex].name,
                            pendingUpload: .init(upload: upload, index: fileIndex, sendState: entry.sendState)
                        ) {}
                    } else {
                        let file = FileLineAnchor.split(pathWithAnchor: paths[index])
                        if let part = FileSendAssembly.catalogPart(for: file.path, size: fileMetadataStore.metadata(for: file.path)?.size) {
                            FilePartCardView(part: part) { url in
                                chatQuickLookItem = ChatQuickLookItem(url: url, name: part.fileName)
                            }
                        } else {
                            FileChip(path: file.path) {
                                openChatFile(file.path, anchor: file.anchor)
                            }
                        }
                    }
                }
            }
            .modifier(messageMenu(for: entry))
        }
    }

    /// 本地图成行（§152）：一条消息的全部本地图并
    /// 排成一行、每张一张 §130 固定高卡——对齐
    /// Muse 多图用户消息形态（并排、同高，用户
    /// 19:11 截图点题）。卡尺寸走 Core ChatImage-
    /// Sizing.rowCardSizes（成行收窄口径单源、钉
    /// 测覆盖）；解码失败的单张不出卡（与旧单图块
    /// 的 UIImage(data:) 守卫同口径），其余照显
    func localImageRow(
        _ datas: [Data], entry: ChatEntry
    ) -> some View {
        // §199：解码改走本地图解码口（§418 起为
        // LocalImageStore：同条目同图序只解一次、命
        // 中直取）；解码失败单张不出卡的旧口径不变
        // （坏图不入缓存）
        let pairs: [(data: Data, image: UIImage)] =
            datas.enumerated().compactMap { index, data in
                guard let image = LocalImageStore.shared
                    .image(
                        entryID: entry.id, index: index,
                        data: data
                    )
                else { return nil }
                return (data: data, image: image)
            }
        let cardSizes = ChatImageSizing.rowCardSizes(
            for: pairs.map { $0.image.size },
            spacing: OneDayMetrics.spacingS
        )
        return HStack(spacing: OneDayMetrics.spacingS) {
            ForEach(
                Array(zip(pairs, cardSizes).enumerated()),
                id: \.offset
            ) { _, item in
                localImageCard(
                    data: item.0.data, image: item.0.image,
                    cardSize: item.1, entry: entry
                )
            }
        }
    }

    /// 本地图单卡（§130 固定高卡体，§152 自气泡内
    /// 联块抽出、单图与多图成行共用）：卡高恒定
    /// 190、卡宽由调用方经 rowCardSizes 给定（单
    /// 图时等于 cardSize），图居中完整显示不裁
    /// 切、图窄于卡时两侧露 bubbleFill 底；点开
    /// 查看器（0.36.4 集合载荷、同线程可翻页）
    func localImageCard(
        data: Data, image: UIImage, cardSize: CGSize,
        entry: ChatEntry
    ) -> some View {
        let fittedSize = ChatImageSizing.fittedSize(
            for: image.size, in: cardSize
        )
        return Button {
            openImageViewer(
                ChatImageViewerItem(source: .data(data))
            )
        } label: {
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .frame(
                        width: fittedSize.width,
                        height: fittedSize.height
                    )

            }
            .frame(width: cardSize.width, height: cardSize.height)
            .background(
                DesignTokens.cardSurface,
                in: RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard
                )
            )
            .clipShape(
                RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard
                )
            )
            // §247.2 同位缩放源，关闭查看器回到当前图卡。
            .overlay {
                ZoomSourceAnchor(sourceID: ChatImageViewerItem(source: .data(data)).id)
                    .allowsHitTesting(false)
            }
            // §247.2 试点：同位挂 zoom 源锚点（点开大图
            // 自此卡长出）
            .overlay {
                ZoomSourceAnchor(
                    sourceID: ChatImageViewerItem(
                        source: .data(data)
                    ).id
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }
        }
        .buttonStyle(.odPressable)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            A11yText.imageLabel(sentAt: entry.createdAt)
        )
        .accessibilityHint(L10n.string("查看大图"))
    }

    /// 打开图片查看器（0.36.4）：集合＝同线程全部图
    /// 片（本地图 allImageDatas 全集＋远端图 remote-
    /// ImagePaths，按消息时间序、工具卡不占位）；
    /// 点中项不在集合内（如正文文件牌探测出的图）
    /// 时回落单图集合，不假装它在会话图片序里
    func openImageViewer(_ item: ChatImageViewerItem) {
        var collected: [ChatImageViewerItem] = []
        if let thread = currentThread {
            for entry in thread.sortedEntries
            where entry.toolCard == nil {
                // §152：本地图按全集逐张入集合
                // （旧口径只取 imageData 首图，多
                // 图消息在查看器里同样丢张）
                for data in entry.allImageDatas {
                    collected.append(
                        ChatImageViewerItem(source: .data(data))
                    )
                }
                for path in entry.additionalRemoteImages(local: entry.allImageDatas) {
                    collected.append(
                        ChatImageViewerItem(source: .remotePath(path))
                    )
                }
            }
        }
        // 单图快看：整条线程只有这一张图时走 Stringers 变形查看器；
        // 多图仍走图库会话（翻页不丢）。取不到图回落图库。
        if collected.count == 1, let only = collected.first {
            let sourceRect = ZoomSourceRegistry.shared.view(for: only.id)
                .map { $0.convert($0.bounds, to: nil) }
            Task {
                if let image = await ImageZoomResolver.resolve(item: only, appState: appState) {
                    await MainActor.run {
                        imageZoomItem = ImageZoomItem(
                            image: image, sourceRect: sourceRect,
                            accessibilityLabel: ImageZoomResolver.label(for: only)
                        )
                    }
                } else {
                    await MainActor.run {
                        imageViewerSession = ImageViewerSession(items: [only], initialIndex: 0)
                    }
                }
            }
            return
        }
        if let index = collected.firstIndex(of: item) {
            imageViewerSession = ImageViewerSession(
                items: collected, initialIndex: index
            )
        } else {
            imageViewerSession = ImageViewerSession(
                items: [item], initialIndex: 0
            )
        }
    }

    /// 文件牌点开（§125 改道）：图片仍直达全屏图片
    /// 查看器（不经中间页，用户认可口径）；非法路径
    /// 仍走 §121 五分 notice 即时拦；其余一律落文件
    /// 打开页（FileOpenView 中间页）——文件头/主钮/
    /// 下载进度/失败态都在页内，取代旧「点牌静默下
    /// 载→直达 QL 或分享单」。§121 的 QL 资格门与五
    /// 分文案机制不变、落点升级进中间页（见 DESIGN
    /// §125 修订声明）
    func openDeliveryFile(_ meta: BridgeDelivery) {
        guard let path = DeliveryResourceClient.workspacePath(for: meta) else {
            showNotice(AssistantDeliveryItem.notFoundText(for: meta.id))
            return
        }
        if meta.kind == "image" || FileRefDetector.isImagePath(path) {
            openImageViewer(
                ChatImageViewerItem(source: .remotePath(path))
            )
            return
        }
        let target = FileOpenTarget(path: path, anchor: nil)
        if FileOpenRoute.resolve(target: target) == .locked {
            chatFallbackTarget = target
            return
        }
        if let localURL = ChatFileStore.shared.localURL(for: path) {
            presentChatFileRoute(target, localURL: localURL)
            return
        }
        let client = DeliveryResourceClient(appState: appState)
        Task {
            if let data = await DeliveryStore.shared.content(
                id: meta.id, client: client, appState: appState
            ) {
                guard client.isCurrent else { return }
                let cacheURL = ChatFileStore.cacheURL(for: path)
                do {
                    try FileManager.default.createDirectory(
                        at: cacheURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try data.write(to: cacheURL, options: .atomic)
                    presentChatFileRoute(target, localURL: cacheURL)
                    return
                } catch {}
            }
            guard client.isCurrent else { return }
            openChatFile(path)
        }
    }

    func openChatFile(
        _ path: String, anchor: FileLineAnchor? = nil
    ) {
        if FileRefDetector.isImagePath(path) {
            openImageViewer(
                ChatImageViewerItem(source: .remotePath(path))
            )
            return
        }
        if FileOpenFailure.isInvalidPath(path) {
            showNotice(
                FileOpenFailure.invalidPath.message(),
                tier: .persistent
            )
            return
        }
        // §452.6：聊天侧两路直达——可预览走 QuickLook
        // 全屏、不可预览走兜底页，不再经 FileOpenView
        // 中间页（§125 两段式仅文件页侧与引用块重开
        // 保留）；未落盘的先经 ChatFileStore 下载
        // （卡面同源状态），失败落兜底页由其主按钮
        // 承接重试；敏感文件直达兜底页锁定变体
        let target = FileOpenTarget(path: path, anchor: anchor)
        if FileOpenRoute.resolve(target: target) == .locked {
            chatFallbackTarget = target
            return
        }
        if let localURL = ChatFileStore.shared
            .localURL(for: path) {
            presentChatFileRoute(target, localURL: localURL)
            return
        }
        Task {
            do {
                let url = try await ChatFileStore.shared
                    .download(path: path, appState: appState)
                presentChatFileRoute(target, localURL: url)
            } catch {
                chatFallbackTarget = target
            }
        }
    }



    /// 路由呈示（§452.6）：FileOpenRoute 单源判定；
    /// QL 资格以本地文件 canPreview 实测为准——判
    /// quickLook 而 QL 不认、或判 infoOnly 而 QL 能
    /// 认（未知格式），都按实测改道，不按扩展名硬判
    func presentChatFileRoute(
        _ target: FileOpenTarget, localURL: URL
    ) {
        let qlOK = QLPreviewController.canPreview(
            localURL as NSURL
        )
        switch FileOpenRoute.resolve(target: target) {
        case .imageViewer:
            openImageViewer(
                ChatImageViewerItem(source: .remotePath(target.path))
            )
        case .quickLook:
            if qlOK {
                chatQuickLookItem = ChatQuickLookItem(
                    url: localURL, name: target.name
                )
            } else {
                chatFallbackTarget = target
            }
        case .infoOnly:
            if qlOK {
                chatQuickLookItem = ChatQuickLookItem(
                    url: localURL, name: target.name
                )
            } else {
                chatFallbackTarget = target
            }
        case .saveOnly, .locked:
            chatFallbackTarget = target
        }
    }

    /// 长按菜单的文本口径（0.4.1）：助手消息剥 Markdown
    /// 标记符号成可读文本（MessagePlainText 纯函数），
    /// 用户消息原文即纯文本
    func plainText(for entry: ChatEntry) -> String {
        // §199：助手侧走条目级备忘（同内容不重剥，
        // Core EntryScanMemo）；用户侧原文直用不变
        entry.role == "assistant"
            ? EntryScanMemo.plainText(
                entryID: entry.id, content: entry.content
            )
            : entry.content
    }

    /// 回复动作（0.4.1 长按菜单立制，0.36.19 起右滑引
    /// 用共用同一入口——两路触发的落点逐字一致：设待
    /// 发送引用、清分流种子标、聚焦输入舱）
    func beginReply(to entry: ChatEntry) {
        pendingQuote = MessageQuote(
            role: entry.role, content: entry.content
        )
        pendingQuoteIsFork = false
        // §208：引用槽位单一在场——消息引用入槽即
        // 挤掉动态引用（后入覆盖，与讨论写入同律）
        pendingFeedQuote = nil
        // §219：点子／文件引用同槽同律、一并挤掉
        pendingSourceQuote = nil
        composerFocusHandle.focus()
    }

    /// §210：待发动态引用的呈现侧收口——当前线程名
    /// 下有引用在场（AppState 表派生）时：挤掉消息
    /// 引用（槽位单一在场、后入覆盖，与 beginReply
    /// 对动态引用的挤掉同律）、聚焦输入舱（讨论进
    /// 来即可直接打字）。引用本体不在此搬动：它已
    /// 按线程寻址存于 AppState，呈现是派生——§208
    /// 的种子消费（tryApplyFeedSeed）至此退役
    func applyPendingFeedQuoteIfNeeded() {
        guard pendingFeedQuote != nil else { return }
        pendingQuote = nil
        pendingQuoteIsFork = false
        // §219：槽位单一在场、后入覆盖跨族同律——动
        // 态引用在场收口时，同线程的点子／文件待发引
        // 用一并让位（两表分存、互斥靠收口交叉清理）
        if let currentThreadID {
            appState.pendingQuotes.sourceQuotesByThread
                .removeValue(forKey: currentThreadID)
        }
        composerFocusHandle.focus()
    }

    /// §219：待发点子／文件引用的呈现侧收口——与
    /// applyPendingFeedQuoteIfNeeded 同式：当前线程
    /// 名下有引用在场时挤掉消息引用、让位同线程的
    /// 动态待发引用（后入覆盖）、聚焦输入舱。引用
    /// 本体已按线程寻址存于 AppState，呈现是派生
    func applyPendingSourceQuoteIfNeeded() {
        guard pendingSourceQuote != nil else { return }
        pendingQuote = nil
        pendingQuoteIsFork = false
        pendingFeedQuote = nil
        composerFocusHandle.focus()
    }

    /// §152 选区在场记账（141/142 根治后形态）：
    /// 正文文本块（SelectableInlineText）经 onSe-
    /// lectionChange 回报——记账只落 ChatRowState-
    /// Ledger（永不进 @State：@State 写触发 body
    /// 重算、旧制还把选区折进行修订，选区一形成
    /// 该行即被重配换代、文本视图本体被拆，选区/
    /// 编辑菜单当场被冲——141/142 的共同病根）。
    /// 两个消费方都在事件时刻直读账本/句柄，不经
    /// 渲染管线：①右滑引用在 pan 回调时刻查账本
    /// 停用（SwipeReplyModifier.isSuppressed）；
    /// ②原生面把选区行键同步给句柄，控制器分流
    /// 据此暂存该行重配（选区清账后 flush）。消选
    /// 延迟 350ms 清账在账本内（防同条换块选字时
    /// 旧块消选先于新块报选到达、把保护误清）
    func noteTextSelection(entryID: UUID, active: Bool) {
        rowStateLedger.noteTextSelection(
            entryID: entryID, active: active,
            onProtectionEnded: { [nativeHandle] in
                nativeHandle.selectionActiveRowKey = nil
                nativeHandle.noteSelectionProtectionEnded()
            }
        )
        if active {
            nativeHandle.selectionActiveRowKey = timelineRowKey(for: entryID)
        }
    }

    private func timelineRowKey(for entryID: UUID) -> String {
        streamSettleMap.rowKey(for: entryID) ?? renderPlanCache.answerKeys[entryID] ?? "entry-\(entryID.uuidString)"
    }

    /// 反应浮排呈现场（DESIGN §343）：挂钩自长按挂
    /// 载点回调用——呈现时刻组装菜单数据（与系统菜
    /// 单同一 actionSheetData 单源）、记挂载帧作快
    /// 照原位对齐原点
    func presentReactionBar(
        for entry: ChatEntry, frame: CGRect
    ) {
        // 选字在场让行（§152 同口径：选区优先、浮
        // 排不抢本行正在进行的选字）
        guard rowStateLedger.textSelectionEntryID != entry.id
        else { return }
        // §471：动画三段状态复位（入场由 overlay 的
        // onAppear 按 ReactionBarMotion 时序推进）
        reactionBarBgShown = false
        reactionBarSnapshotShown = false
        reactionBarChromeShown = false
        reactionBarDismissing = false
        reactionBarSession = ReactionBarSession(
            entryID: entry.id,
            data: actionSheetData(for: entry),
            sourceFrame: frame,
            alignsTrailing: entry.role == "user" && !AsyncDelegationCallbackParser.isSystemCallback(entry.content)
        )
    }

    /// §471 浮排入场时序（Exyte 三段：背景与快照
    /// 同拍起、药丸/卡延迟 0.33D 后以 bouncy 入
    /// 场）：各段独立 withAnimation、各用各的曲线
    /// （ReactionBarMotion），同一时钟不混曲线
    func beginReactionBarEntrance() {
        withAnimation(ReactionBarMotion.backgroundIn) {
            reactionBarBgShown = true
        }
        withAnimation(ReactionBarMotion.messageIn) {
            reactionBarSnapshotShown = true
        }
        Task { @MainActor in
            try? await Task.sleep(
                for: .seconds(ReactionBarMotion.stageDelay)
            )
            guard reactionBarSession != nil,
                  !reactionBarDismissing else { return }
            withAnimation(ReactionBarMotion.chromeIn) {
                reactionBarChromeShown = true
            }
        }
    }

    /// §471 浮排收起（全 overlay 内收起路单点）：
    /// 药丸/卡/快照先以 snappy(0.2) 退场、背景延
    /// 迟 0.33D 后 easeOut 淡出，全程走完才摘会
    /// 话——不再 session=nil 整组瞬时消失。投递
    /// 路（pick/pickAction 成功后）同走本路
    func dismissReactionBar() {
        guard reactionBarSession != nil,
              !reactionBarDismissing else { return }
        reactionBarDismissing = true
        withAnimation(ReactionBarMotion.chromeOut) {
            reactionBarChromeShown = false
            reactionBarSnapshotShown = false
        }
        withAnimation(ReactionBarMotion.backgroundOut) {
            reactionBarBgShown = false
        }
        Task { @MainActor in
            try? await Task.sleep(
                for: .seconds(ReactionBarMotion.dismissalTotal)
            )
            reactionBarSession = nil
            reactionBarDismissing = false
        }
    }

    /// 浮排 overlay（DESIGN §343／§346／§440）：
    /// 一次呈现三层——压暗＋原消息快照＋药丸排在
    /// 上＋动作卡在下，定位全走 ReactionBar-
    /// Placement.layout 的整摞契约（§440：药丸贴
    /// 带上、卡贴带下、整摞平移进安全区视口）。
    /// 快照＝bubble 本体活复刻（allowsHitTesting
    /// 关、渲染走原单源不另抄样式），按可见带钳
    /// 高、裁切边渐隐，落位走 layout 的
    /// snapshotPlacementY；点快照/点空白/在压暗
    /// 区拖动（滚动意图）同路收起（§440 补拖动
    /// 路——点外即散不分轻点还是拖动）
    /// §471（病二）：背景改 Exyte 双层——.ultra-
    /// ThinMaterial 虚化＋.primary.opacity(0.1)
    /// 压暗（代原 DesignTokens.scrimBlack 0.32 单层平压）；原
    /// 泡由 entryRowContent 在浮排期间摘除
    /// （opacity 0），快照原位独呈、不再双份叠印
    /// §471（病三）：入/出场全走 ReactionBar-
    /// Motion 时钟（背景/快照/药丸卡三段状态），
    /// 收起一律经 dismissReactionBar 逆序退场
    @ViewBuilder
    func reactionBarOverlay(
        _ session: ReactionBarSession
    ) -> some View {
        GeometryReader { screen in
            let frame = session.sourceFrame
            // §440：视口 insets 走 key window 实读单
            // 源——根 GeometryReader 挂 ignoresSafe-
            // Area（保全屏坐标原点、快照与原消息同
            // 系）时其 safeAreaInsets 恒为零，旧写法
            // 视口因此退化成全屏（H0 定因）；反之摘
            // 掉根修饰又会把整个浮层坐标原点压进安
            // 全区（实测整摞下移 62、快照与原消息
            // 错位）。两头都不行：原点归全屏、insets
            // 归 window，两量分开取
            let insets = Self.keyWindowSafeAreaInsets
            let viewport = CGRect(
                x: insets.leading,
                y: insets.top,
                width: screen.size.width
                    - insets.leading - insets.trailing,
                height: screen.size.height
                    - insets.top - insets.bottom
            )
            let items = session.data.actionItems()
            let layout = ReactionBarPlacement.layout(
                sourceFrame: frame,
                alignsTrailing: session.alignsTrailing,
                viewport: viewport,
                itemCount: items.count
            )
            ZStack(alignment: .topLeading) {
                // §471 病二背景双层（Exyte 原文参数）：
                // 材料虚化＋主色 10% 压暗；整体随
                // reactionBarBgShown 淡入/淡出
                ZStack {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                    Rectangle()
                        .fill(Color.primary.opacity(0.1))
                }
                .ignoresSafeArea()
                .opacity(reactionBarBgShown ? 1 : 0)
                .contentShape(Rectangle())
                .onTapGesture {
                    dismissReactionBar()
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { _ in
                            dismissReactionBar()
                        }
                )
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(
                    L10n.string("关闭")
                )
                .accessibilityAction {
                    dismissReactionBar()
                }
                if let entry = currentThread?.sortedEntries
                    .first(where: { $0.id == session.entryID }) {
                    reactionSnapshot(
                        entry, frame: frame, layout: layout
                    )
                    Color.clear
                        .frame(
                            width: layout.snapshotVisibleRect.width,
                            height: layout.snapshotVisibleRect.height
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            dismissReactionBar()
                        }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { _ in
                                    dismissReactionBar()
                                }
                        )
                        .offset(
                            x: layout.snapshotVisibleRect.minX,
                            y: layout.snapshotPlacementY
                        )
                }
                ReactionFloatingBarView(
                    ownEmoji: session.data.ownEmoji
                ) { emoji in
                    if session.pick(emoji) {
                        dismissReactionBar()
                    }
                }
                // §471 病三：药丸随 chrome 段入场
                // （bouncy＋下移 8pt 回位＋淡入），
                // 收起同段逆放
                .opacity(reactionBarChromeShown ? 1 : 0)
                .offset(
                    x: layout.barOrigin.x,
                    y: layout.barOrigin.y
                        + (reactionBarChromeShown ? 0 : 8)
                )
                ReactionActionCardView(items: items) { item in
                    if session.pickAction(item) {
                        dismissReactionBar()
                    }
                }
                .frame(
                    width: layout.cardSize.width,
                    height: layout.cardSize.height
                )
                // §471 病三：动作卡随 chrome 段入场
                // （与药丸同一 bouncy 时钟）
                .opacity(reactionBarChromeShown ? 1 : 0)
                .offset(
                    x: layout.cardOrigin.x,
                    y: layout.cardOrigin.y
                        + (reactionBarChromeShown ? 0 : 8)
                )
            }
            .frame(
                width: screen.size.width,
                height: screen.size.height
            )
        }
        .ignoresSafeArea()
        .onAppear { beginReactionBarEntrance() }
    }

    /// §440：key window 的安全区 insets（浮排视口
    /// 单源）。取路＝connectedScenes→keyWindow；
    /// 浮排根
    /// GeometryReader 的 safeAreaInsets 因根挂
    /// ignoresSafeArea 恒为零、不可作数
    static var keyWindowSafeAreaInsets: EdgeInsets {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        let keyWindow = windows.first { $0.isKeyWindow }
            ?? windows.first
        let ui = keyWindow?.safeAreaInsets ?? .zero
        return EdgeInsets(
            top: ui.top,
            leading: ui.left,
            bottom: ui.bottom,
            trailing: ui.right
        )
    }

    /// 浮排快照（DESIGN §346）：无裁切＝原位全帧
    /// 复刻（与第一步同路）；有裁切＝可见带容器内
    /// 按原帧偏移、clipped＋裁切边渐隐 mask。可见
    /// 带高 0（极端贴边行）整快照不出
    @ViewBuilder
    func reactionSnapshot(
        _ entry: ChatEntry,
        frame: CGRect,
        layout: ReactionBarLayout
    ) -> some View {
        let visible = layout.snapshotVisibleRect
        if visible.height > 0 {
            if layout.clipsTop || layout.clipsBottom {
                bubble(entry)
                    .frame(
                        width: frame.width,
                        alignment: .topLeading
                    )
                    .allowsHitTesting(false)
                    .shadow(
                        color: DesignTokens.scrimBlack.opacity(0.22),
                        radius: 16, y: 6
                    )
                    // §471 病三：就位动画——快照自原
                    // 位 1.0 升至抬起 1.02（Exyte
                    // messageIn easeInOut 0.4 驱动
                    // reactionBarSnapshotShown），兼
                    // 作长按识别时刻的按下反馈
                    .scaleEffect(
                        reactionBarSnapshotShown ? 1.02 : 1.0
                    )
                    .opacity(reactionBarSnapshotShown ? 1 : 0)
                    .offset(y: frame.minY - visible.minY)
                    .frame(
                        width: visible.width,
                        height: visible.height,
                        alignment: .topLeading
                    )
                    .clipped()
                    .mask(snapshotFadeMask(layout))
                    .offset(
                        x: visible.minX,
                        y: layout.snapshotPlacementY
                    )
            } else {
                bubble(entry)
                    .frame(
                        width: frame.width,
                        alignment: .topLeading
                    )
                    .allowsHitTesting(false)
                    .shadow(
                        color: DesignTokens.scrimBlack.opacity(0.22),
                        radius: 16, y: 6
                    )
                    // §471 病三：就位动画（同裁切支）
                    .scaleEffect(
                        reactionBarSnapshotShown ? 1.02 : 1.0
                    )
                    .opacity(reactionBarSnapshotShown ? 1 : 0)
                    .offset(
                        x: frame.minX,
                        y: layout.snapshotPlacementY
                    )
            }
        }
    }

    /// 快照裁切边渐隐 mask（DESIGN §346）：仅裁切
    /// 边生效——28pt 线性淡出（带高不足时按比收
    /// 窄），未裁切边实色直通
    func snapshotFadeMask(
        _ layout: ReactionBarLayout
    ) -> LinearGradient {
        let height = layout.snapshotVisibleRect.height
        let fade = height > 56 ? 28 / height : 0.25
        var stops: [Gradient.Stop] = [
            .init(
                color: layout.clipsTop ? .clear : DesignTokens.scrimBlack,
                location: 0
            ),
        ]
        if layout.clipsTop {
            stops.append(
                .init(color: DesignTokens.scrimBlack, location: fade)
            )
        }
        if layout.clipsBottom {
            stops.append(
                .init(color: DesignTokens.scrimBlack, location: 1 - fade)
            )
        }
        stops.append(
            .init(
                color: layout.clipsBottom ? .clear : DesignTokens.scrimBlack,
                location: 1
            )
        )
        return LinearGradient(
            stops: stops,
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// 气泡长按动作面挂载（0.4.1 立制；台账 187 换
    /// 代）：门控与原生面同口径（台账 186——纯图片
    /// 条目同挂、长按没反应的旧口径已废；文本依赖
    /// 项在面内按 plainText 有无组装）
    /// §265（S3）：本修饰符只许挂非文本面（气泡背景
    /// 层与铬件），挂载点清单见 DESIGN §265；长按
    /// 只置呈现状态，动作集在呈现时刻组装（action-
    /// SheetData），两面同开系统上下文菜单
    /// 原生列表的菜单由 ChatNativeList collection-view
    /// delegate 提供；正文触点归 UITextView 原生选区，
    /// 气泡边距与附件铬件仍走行菜单。此修饰符在原生
    /// 列表面关闭，保留给回退承载。
    func messageMenu(for entry: ChatEntry) -> MessageMenuModifier {
        // 长按上下文菜单已收归 ChatNativeList 原生 UICollectionView Context Menu，
        // 此处关闭行内 SwiftUI 抢跑手势，避免双菜单竞争
        MessageMenuModifier(
            isUserBubble: entry.role == "user", isEnabled: false,
            floatingBarHook: nil,
            menuSuppressed: false,
            makeData: { actionSheetData(for: entry) }
        )
    }

    /// 右滑引用挂载（0.36.19，§84.3）：与长按菜单同门
    /// 控（纯图片消息不挂）——自己与对方的消息都可滑，
    /// 触发走 beginReply 同一入口；与长按菜单并存不
    /// 互斥（长按是静止按压、右滑是横向拖动，形态不
    /// 重叠）
    func swipeReply(for entry: ChatEntry) -> SwipeReplyModifier {
        SwipeReplyModifier(
            // §152 的选区停用自 141/142 根治起不再
            // 走 isEnabled（结构翻转＝行重渲染＝原
            // 生面托管换代、冲选区）：改经 isSup-
            // pressed 在 pan 回调时刻直读账本停用
            // （选字优先，DESIGN §152.3 第 4 条）；
            // isEnabled 只余「空文本不挂」的稳定口径
            isEnabled: !entry.content.isEmpty,
            isSuppressed: { [rowStateLedger] in
                rowStateLedger.textSelectionEntryID
                    == entry.id
            },
            onReply: {
                beginReply(to: entry)
            }
        )
    }

    /// 分流动作（0.7.0，M4 超越位）：以这条消息为引用种
    /// 子新建一条旁聊并切过去——原线程上下文不带过去，
    /// 种子经 pendingForkQuote 穿过切换时的引用清理转入
    /// 新旁聊待发送引用（见 body 的 onChange）；新旁聊标
    /// 题走既有首句派生（send() 的「新会话」定题）
    func forkToSideChat(from entry: ChatEntry) {
        let thread = ChatThread()
        modelContext.insert(thread)
        try? modelContext.save()
        pendingForkQuote = MessageQuote(
            role: entry.role, content: entry.content
        )
        currentThreadID = thread.id
        composerFocusHandle.focus()
    }

    /// 已发送消息顶部的引用块（0.4.1）：小字、次级色、
    /// 左细线——只作回指，不抢正文层级；摘要与引用条
    /// 共用 MessageQuote.summary 同一口径
    func quoteBlock(_ quote: MessageQuote) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Rectangle()
                .fill(DesignTokens.tertiaryText)
                .frame(width: 2)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                // 0.36.22：引用标签的助手称呼跟随档案名
                Text(MessageQuote.speakerName(
                    for: quote.role,
                    assistantName: appState.agentDisplayName
                ))
                    // 0.4.1 第 9 修：引用块在消息流内、
                    // 其标签同守 regular 基准（旧 caption2
                    // semibold 撤销，层级靠色与字号）
                    // 0.23.0（审计 G6）：caption2（11）退
                    // 出文字位，升 caption 档（12）——说话
                    // 人名签属微标签，与总览微标签同组登记
                    // （§50），不走 badgeOnly 角色
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                Text(quote.preview(maxLength: 80))
                    .font(.caption)
                    // 0.4.4（§29）：摘要是被引的正文本
                    // 身、墨随正文换 bodyInk；说话人名
                    // 是标签、仍 inkSecondary（层级靠字
                    // 号＋左细线＋底垫，不靠墨深）
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(2)
            }
        }
        .padding(OneDayMetrics.spacingS)
        .background(
            DesignTokens.fieldFill,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
        )
    }

    /// 已发送消息顶部的动态引用块（§208）：几何与
    /// quoteBlock 同（左细线＋底垫＋小字），内容＝帖
    /// 标题行＋正文摘要一行；整块可点回跳动态原帖
    /// （feedOpenPostRequest 置位＋切动态格，FeedView
    /// 消费定位；帖已不在时 FeedView 给诚实提示，
    /// 本块快照内容不受影响仍可读）
    func feedQuoteBlock(_ quote: FeedPostQuote) -> some View {
        Button {
            appState.router.feedOpenPostRequest = quote.postID
            appState.router.mainTabSwitchRequest = .feed
        } label: {
            HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
                Rectangle()
                    .fill(DesignTokens.tertiaryText)
                    .frame(width: 2)
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                    Text(quote.mark.isEmpty
                        ? quote.title
                        : "\(quote.mark) \(quote.title)")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                    Text(MessageQuote(role: "assistant", content: quote.body).preview(maxLength: 80))
                        .font(.caption)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                }
            }
            .padding(OneDayMetrics.spacingS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DesignTokens.fieldFill,
                in: RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("回到动态原帖")
    }

    /// 已发送消息顶部的来源引用块分发（§219）：
    /// 三族共用消息行槽位，按族渲染各自块形态
    /// （几何同源：左细线＋底垫＋小字两行）
    @ViewBuilder
    func sourceQuoteBlock(
        _ quote: SourceQuote
    ) -> some View {
        switch quote {
        case .feed(let feedQuote):
            feedQuoteBlock(feedQuote)
        case .idea(let ideaQuote):
            ideaQuoteBlock(ideaQuote)
        case .file(let fileQuote):
            fileQuoteBlock(fileQuote)
        case .goal(let goalQuote):
            goalQuoteBlock(goalQuote)
        }
    }

    /// 已发送消息顶部的点子引用块（§219）：几何与
    /// feedQuoteBlock 同，内容＝点子标题行＋载荷摘
    /// 要一行；整块可点回跳点子详情（ideaOpen-
    /// Request 置位＋切点子格，IdeasView 消费定位；
    /// 点子已不在时 IdeasView 给诚实提示，本块快
    /// 照内容不受影响仍可读）
    func ideaQuoteBlock(_ quote: IdeaQuote) -> some View {
        Button {
            appState.router.ideaOpenRequest = quote.ideaID
            appState.router.mainTabSwitchRequest = .ideas
        } label: {
            HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
                Rectangle()
                    .fill(DesignTokens.tertiaryText)
                    .frame(width: 2)
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                    Text(quote.mark.isEmpty
                        ? quote.title
                        : "\(quote.mark) \(quote.title)")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                    Text(MessageQuote(role: "assistant", content: quote.body).preview(maxLength: 80))
                        .font(.caption)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                }
            }
            .padding(OneDayMetrics.spacingS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DesignTokens.fieldFill,
                in: RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("回到点子")
    }

    /// 已发送消息顶部的文件引用块（§219）：几何同
    /// 族，内容＝文件名行＋原路径摘要一行；整块可
    /// 点以快照路径直接重开文件页（fileOpenTarget
    /// 既有通道，不切格）；文件已被移走时文件页本
    /// 身如实呈现打不开，不在此假装
    func fileQuoteBlock(_ quote: FileQuote) -> some View {
        Button {
            fileOpenTarget = quote.target
        } label: {
            HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
                Rectangle()
                    .fill(DesignTokens.tertiaryText)
                    .frame(width: 2)
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                    Text(quote.name)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                    Text(quote.summary(maxLength: 80))
                        .font(.caption)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                }
            }
            .padding(OneDayMetrics.spacingS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DesignTokens.fieldFill,
                in: RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开文件")
    }

    /// 已发送消息顶部的目标创建引用块（§238）：几何
    /// 同族，内容＝「新建目标：类名」行＋介绍首句摘
    /// 要一行；整块可点回目标格（目标在对话里聊定后
    /// 由智能体落桥、出现在目标页；还没聊定时目标页
    /// 自然还没有它，本块快照内容不受影响仍可读）
    func goalQuoteBlock(_ quote: GoalQuote) -> some View {
        Button {
            appState.router.mainTabSwitchRequest = .goals
        } label: {
            HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
                Rectangle()
                    .fill(DesignTokens.tertiaryText)
                    .frame(width: 2)
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                    Text(quote.title)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                    Text(quote.summary(maxLength: 80))
                        .font(.caption)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                }
            }
            .padding(OneDayMetrics.spacingS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DesignTokens.fieldFill,
                in: RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("回到目标")
    }

    /// 助手正文承载（§321 起沿革）：§321 无气泡裸
    /// 排→§334（台账 191）恢复底色成泡（双边都有
    /// 泡）→**§503 五度改判（2026-11-24 用户 18:36
    /// 终裁）：改 Muse 式全宽底衬卡**——卡缘对齐
    /// 自家 pageGutter（行容器既有内距、卡满行宽）、
    /// 卡面走 Palette.bubbleFill（主题整包 aiCard
    /// 行：默认 #E9EAEC/#2C2C2E＝Muse 本 App 实测
    /// ＋在册暗值）；§263 的窄列几何（左缘占屏比/
    /// 文宽占屏比/侧让位）整套退役，文宽单源改
    /// OneDayMetrics.assistantTextWidth（屏宽−2×
    /// pageGutter−2×内距，@402＝330）。卡内距维持
    /// 16/13、圆角走 assistantBubbleCorner（圆角参
    /// 数辖区）；落定行传 menuEntry 后，正文触点归
    /// UITextView 原生选区、气泡边距触点归行菜单；流式
    /// 卡不传 menuEntry。进卡＝正文/引
    /// 用/代码块/表格（沿 §334 归属）；推理块/工
    /// 具卡/图片/文件牌/交付项维持泡外独立承载、
    /// 层级秩序不动。按段拆分（splitBubbles）时一
    /// 段一卡、卡与卡仍走行间 H1 均匀距——per-pair
    /// 紧凑距须改列表布局匣间距模型、属列表引擎领
    /// 地，本包明示缺件登记 §503（卡同宽同色成组
    /// 衔接先行）
    /// 宽度口径（2026-12-04 气泡限宽统一，用户
    /// 亲点）：取消 2026-12-02 的「宽类」二分
    /// ——含代码块/表格/行内图的消息不再走满
    /// 宽卡，全部落定气泡与流式直播卡同读
    /// bubbleMaxWidthFraction（当前 88%）：最大
    /// 宽度＝对话区可用宽度×比例、短内容按内容
    /// 贴合收缩、左对齐右侧留白。呈现／量测
    /// （ChatNativeRowHeight）／产物宽（Layout-
    /// ProductService.textWidth）三面同值，换装
    /// 不跳变。内边距/圆角/卡面令牌不变、不借机
    /// 改风格
    func assistantBubble<Content: View>(
        menuEntry: ChatEntry? = nil, inline: Bool = false,
        @ViewBuilder _ content: () -> Content
    ) -> some View {
        if inline, let menuEntry { return AnyView(content().modifier(messageMenu(for: menuEntry))) }
        let padded = content()
            .padding(.horizontal, OneDayMetrics.bubblePaddingH)
            .padding(.vertical, OneDayMetrics.bubblePaddingV)
        // 2026-12-04 气泡限宽统一：此前按「宽类」
        // 二分，含代码块/表格/行内图的消息走
        // .frame(maxWidth: .infinity) 满宽，纯正文
        // 才封顶——真机上表现为「有的限有的不
        // 限」。用户亲点改单一封顶：呈现、量测、
        // 产物宽三面同读 bubbleMaxWidthFraction，
        // 不再有满宽支路
        let framed = AnyView(
            AssistantProseLayout(maxWidth: OneDayMetrics.assistantBubbleMaxWidth(
                screenWidth: UIScreen.main.bounds.width
            )) { padded }
        )
        let base = framed
            .background {
                ChatBubbleBackground(user: false)
            }
        if let menuEntry {
            return AnyView(base.modifier(messageMenu(for: menuEntry)))
        } else {
            return AnyView(base)
        }
    }

    /// 空闲时对账当前会话，避免重连和网络抖动造成尾部正文缺失。
    func syncTailIfIdle(force: Bool = false) {
        guard let thread = currentThread,
              !isStreaming, !isDrivingRun,
              appState.runLedger.entry(forThreadID: thread.id) == nil,
              let sessionID = thread.serverSessionID,
              !sessionID.isEmpty,
              !SideChatLink.isMergeBucket(sessionID),
              appState.config != nil,
              tailSyncTasks[thread.id] == nil
        else { return }
        if !force, let last = lastTailSyncAt[thread.id],
           Date().timeIntervalSince(last) < 25 {
            return
        }
        // 在飞登记与 App 级拉尾共用一本（AppState.
        // beginTailSync）：App 级正在拉本线程时本
        // 口跳过——同一线程同时只许一轮尾对账
        // （SessionHistoryBackfiller 防重入契约）
        let threadID = thread.id
        let owner = appState.accountGeneration
        guard let target = SessionHistoryTarget(appState: appState, thread: thread, context: modelContext),
              appState.beginTailSync(threadID) else { return }
        lastTailSyncAt[threadID] = Date()
        tailSyncTasks[threadID] = Task {
            defer {
                tailSyncTasks[threadID] = nil
                if appState.accountGeneration == owner { appState.endTailSync(threadID) }
            }
            guard target.isCurrent else { return }
            let backfiller = SessionHistoryBackfiller(appState: appState)
            _ = await backfiller.syncTail(
                thread: thread, context: modelContext
            )
        }
    }

    // MARK: - 输入与错误

    /// 导入等待卡（基础止血包 P6）：菊花＋一行人话，
    /// 居中偏上、卡面沿既有表面件（surface＋hairline
    /// 描边，与引导卡同族）；不挡操作（allowsHit-
    /// Testing false）——导入防重入由 importing-
    /// SessionID 闸自理，呈现只管让人知道在动
    var importingOverlay: some View {
        VStack(spacing: OneDayMetrics.spacingS) {
            ProgressView()
            Text(L10n.string("正在载入这段对话…"))
                .font(.callout)
                .foregroundStyle(DesignTokens.secondaryText)
            // §237 P6：分页导入的已落盘计数——首批
            // 到手即有数字，不等全量
            if let loaded = importingLoadedCount, loaded > 0 {
                Text("已载入 \(loaded) 条")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .monospacedDigit()
            }
        }
        .padding(OneDayMetrics.spacingL)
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
        .frame(
            maxWidth: .infinity, maxHeight: .infinity,
            alignment: .top
        )
        .padding(.top, 140)  // §507 登记保留：导入等待卡顶部落位（全屏顶对齐下推、避顶栏簇、居中偏上），无等值令牌不改值
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.string("正在载入这段对话"))
    }

    /// History backfill is passive. Only surface an actual queue that affects
    /// delivery in the selected conversation. A nil view occupies no stack slot.
    var stagedSendsBar: AnyView? {
        guard let thread = currentThread else { return nil }
        let held = thread.serverSessionID.map { sessionID in
            appState.runLedger.entries(forThreadID: thread.id).contains {
                $0.queueHeld && $0.sessionID == sessionID
            }
        } ?? false
        switch ComposerQueueNotice.visible(held: held, ready: appState.gatewaySync.isReady,
                                           entries: thread.entries) {
        case .paused:
            return AnyView(HStack(spacing: OneDayMetrics.spacingS) {
                Label("队列已暂停", systemImage: "pause.circle")
                    .foregroundStyle(DesignTokens.pageHint)
                Spacer()
                Button("继续队列", action: resumeHeldQueue)
                    .disabled(resumingQueues.contains(thread.id) || !appState.gatewaySync.isReady)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("chat.resumeQueue")
            }
            .font(.footnote)
            .padding(.horizontal, OneDayMetrics.pageGutter))
        case .reconnecting(let waiting):
            return AnyView(HStack(spacing: OneDayMetrics.spacingS) {
                ProgressView().controlSize(.small)
                Text("正在重连，\(waiting) 条消息将在连接恢复后发送")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.pageHint)
                Spacer()
            }
            .padding(.horizontal, OneDayMetrics.pageGutter))
        case nil:
            return nil
        }
    }

    func importRetryBar(
        _ context: (sessionID: String, channelID: String?)
    ) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(DesignTokens.separator)
                .frame(height: 1)
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: "arrow.clockwise.circle")
                    .font(.system(size: FrameworkIcon.actionGlyphSize))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .accessibilityHidden(true)
                Text("这段对话没能载入")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
                Button {
                    importRetryContext = nil
                    Task {
                        await runImport(
                            sessionID: context.sessionID,
                            channelID: context.channelID
                        )
                    }
                } label: {
                    Text("重试")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(DesignTokens.accent)
                        .frame(minHeight: OneDayMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
                Button {
                    importRetryContext = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .regular))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(
                            width: OneDayMetrics.minTapTarget,
                            height: OneDayMetrics.minTapTarget
                        )
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("关闭")
                .buttonStyle(.odPressable)
            }
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.vertical, OneDayMetrics.spacingS)
        }
        .background(DesignTokens.pageBackground)
    }

    /// G-03 错误横幅赋值口（§389）：HermesError 驱
    /// 动的失败一律走此口——主文案＝userMessage
    /// （人话、无状态码/子系统名）、详情＝
    /// diagnosticDetail（技术原文只许在此，缺省
    /// nil 时横幅不显详情钮）、时刻＝当下。字面文
    /// 案赋值点不走此口（本就人话、无技术原文可
    /// 收），其时刻由组装口 onChange 补记。
    /// 发送失败机制包补同文去抖：同文案同详情已在
    /// 席时不刷新时刻不重建——旧口径无条件覆写，
    /// 失败环里横幅以失败周期整条重建（录屏叠字
    /// 的呈现一环）
    func presentError(_ error: HermesError) {
        if errorMessage == error.userMessage,
           errorDetail == error.diagnosticDetail {
            return
        }
        errorMessage = error.userMessage
        errorDetail = error.diagnosticDetail
        errorOccurredAt = Date()
        errorDetailExpanded = false
    }

    /// 发送失败呈现投影（发送失败机制包·语义 5，
    /// 单一数据源）：发送链的失败呈现只许走本口，
    /// 投影规则只认成因 kind——全局状况（kind.
    /// presentsGlobally：凭据失效/服务不可用）进横
    /// 幅（无重发钮、无单条指向）；单条失败不进横
    /// 幅：行内叹号（状态投影）＋一条常驻小提示承
    /// 载文案（单槽换代、不叠字）。旧形态是调用点
    /// 各自直写 errorMessage＋横幅单槽指向最近失败
    /// 条（B6：连环失败时重发钮指错条），呈现与成
    /// 因两本账
    func presentSendFailure(
        kind: SendFailureKind,
        message: String? = nil,
        detail: String? = nil,
        threadID: UUID? = nil
    ) {
        if let threadID, currentThreadID != threadID, !kind.presentsGlobally { return }
        let copy = message ?? SendFailureCopy.message(kind: kind)
        if kind.presentsGlobally {
            if kind == .authRejected, appState.gatewayAuthIssueMessage != nil { return }
            if errorMessage == copy, errorDetail == detail {
                return
            }
            errorMessage = copy
            errorDetail = detail
            errorOccurredAt = Date()
            errorDetailExpanded = false
        } else if let message, !message.isEmpty {
            // 通用失败和重试入口已经在原气泡下。仅补充有操作价值的信息，
            // 不把网关原始响应、会话 ID 或诊断信息拼进提示。
            showNotice(message, tier: .extended)
        }
    }

    /// 错误横幅（发送失败机制包·语义 5 后形态）：
    /// 只投影全局状况——无「重新发送」动作位（单
    /// 条失败的恢复只在条目行内，旧横幅重发钮指向
    /// 最近失败条、连环失败时指错条，B6 退役）
    func errorBanner(
        _ message: String
    ) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(DesignTokens.separator)
                .frame(height: 1)
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: FrameworkIcon.actionGlyphSize))
                    .foregroundStyle(DesignTokens.danger)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.primaryText)
                    // G-03 恢复三件之时间戳（§389）：本
                    // 条错误的发生时刻小字在位，只报时
                    // 刻不报技术细节
                    if let errorOccurredAt {
                        Text(errorOccurredAt, style: .time)
                            .font(.caption2)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                Spacer()
                // G-03 恢复三件之详情（§389）：技术原
                // 文（状态码/接口名/错误码）只许在展
                // 开区出现，主文案永不带；无详情的错
                // 误不显此钮
                if errorDetail != nil {
                    Button {
                        errorDetailExpanded.toggle()
                    } label: {
                        Text("详情")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DesignTokens.accent)
                            .frame(
                                minHeight: OneDayMetrics.minTapTarget
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.odPressable)
                    .accessibilityLabel("错误详情")
                }
                Button {
                    errorMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .regular))
                        .foregroundStyle(DesignTokens.secondaryText)
                        // 0.23.0（命中域审计）：字形不变、命
                        // 中域外扩 44（条高随之由内容撑至 44）
                        .frame(
                            width: OneDayMetrics.minTapTarget,
                            height: OneDayMetrics.minTapTarget
                        )
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("关闭")
                .buttonStyle(.odPressable)
            }
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.vertical, OneDayMetrics.spacingS)
            if errorDetailExpanded, let errorDetail {
                Text(errorDetail)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, OneDayMetrics.pageGutter)
                    .padding(.bottom, OneDayMetrics.spacingS)
            }
        }
        .background(DesignTokens.pageBackground)
    }

    /// 账本忙碌提示的 runID 分型（§414 增补，断网
    /// 规格 5.1 连带修正）：账本在席但 run 从未确
    /// 立（runID == nil）时不许说「还在生成中」——
    /// 那条根本没发出去；五处守卫提示（编辑已发
    /// 送/重新生成/失败重发/待发重发/编辑未发送）
    /// 共用本口，不许各写一份
    func ledgerBusyNotice(threadID: UUID) -> String {
        if let entry = appState.runLedger.entry(
            forThreadID: threadID
        ), entry.runID == nil {
            return "上一条还没发送出去。恢复连接后会自动重试，你也可以编辑或取消。"
        }
        return "上一条还在处理，稍等片刻就能继续发送。"
    }

    /// 提示条赋值唯一口（§140 提示纪律第 3 条）：带档
    /// 位赋值即起自清计时（中性 5s／重要 8s，档位秒
    /// 数在 Core ChatNoticeTier）；常驻档（失败类，
    /// OB-I3/§391）不起计时、只许手关。换代先取消旧
    /// 计时，自清只清自己那一代（Core expire 代号判
    /// 定），手关后旧计时到期不复活。计时模式沿听写
    /// 提示行先例（DictationController.showNotice）
    func showNotice(
        _ text: String, tier: ChatNoticeTier = .brief,
        action: ChatNoticeAction? = nil
    ) {
        let item = ChatNotice(text: text, tier: tier, action: action)
        if let current = noticePresentation.current {
            // 不让重复回执延长计时，也不让普通消息挤掉错误或撤销入口。
            if current.text == item.text, current.tier == tier, action == nil { return }
            if tier == .brief, action == nil,
               current.tier == .persistent || current.action != nil { return }
        }
        noticePresentation.present(item)
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        if let seconds = item.tier.autoDismissSeconds {
            noticeDismissTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                noticePresentation.expire(id: item.id)
            }
        }
    }

    /// 提示条关闭唯一口（✕／发送起手）：即清并废掉
    /// 在途计时，防自清把已关条的后续状态搅乱
    func dismissNotice() {
        noticeDismissTask?.cancel()
        noticeDismissTask = nil
        noticePresentation.dismiss()
    }

    /// H3 系统 Undo 栈顶组名：删条组以此命名，
    /// 撤销时按名核对——栈顶不是本组就不撤，防
    /// 中间插入的其它写操作被错撤。
    static let withdrawUndoActionName = "撤回发送"

    /// H3：给共享 ModelContext 挂 UndoManager
    /// （只挂一次），此后经该 context 的本地删
    /// 改可撤销；不碰服务端已落定数据。
    func ensureChatUndoManager() {
        guard modelContext.undoManager == nil else { return }
        chatUndoManager.levelsOfUndo = 20
        modelContext.undoManager = chatUndoManager
    }

    /// H3：提示条「撤销」钮的唯一出口。只撤栈顶
    /// 是「撤回发送」组的情形；否则报无法撤销、
    /// 不动栈。
    func undoLastChatChange() {
        guard let undoManager = modelContext.undoManager,
              undoManager.canUndo,
              undoManager.undoActionName
                == Self.withdrawUndoActionName
        else {
            showNotice(L10n.string("这条已无法撤销。"))
            return
        }
        undoManager.undo()
        try? modelContext.save()
        dismissNotice()
    }

    func noticeBar(_ message: String) -> some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(DesignTokens.separator)
                .frame(height: 1)
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: "info.circle")
                    .font(.system(size: FrameworkIcon.actionGlyphSize))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .accessibilityHidden(true)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
                Spacer()
                Button {
                    dismissNotice()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .regular))
                        .foregroundStyle(DesignTokens.secondaryText)
                        // 0.23.0（命中域审计）：字形不变、命
                        // 中域外扩 44（条高随之由内容撑至 44）
                        .frame(
                            width: OneDayMetrics.minTapTarget,
                            height: OneDayMetrics.minTapTarget
                        )
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("关闭")
                .buttonStyle(.odPressable)
            }
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.vertical, OneDayMetrics.spacingS)
        }
        .background(DesignTokens.pageBackground)
    }

    // MARK: - 输入区（0.2.2 定版：＋键与发送键同径 36pt 圆形；
    // 0.2.5 去嵌套与右端状态机，见 trailingControl）

    var canSend: Bool {
        !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !attachments.isEmpty
    }

    /// 发送舱（0.2.4 定形，DESIGN-V4 §8；承载沿革见 §10/§11）：
    /// 一颗完整的系统玻璃胶囊——＋键裸符号坐在胶囊内左、右端
    /// 状态机在胶囊内右；附件条在胶囊上方、实色小件，不入玻璃。
    /// 对位规格（0.2.8 改基数，§12.3）：正文行高实测 20.37
    /// （0.2.9 校准，§13.2）＋文本纵向边距 10＝文本侧约 30，
    /// 与 30pt 两键在 HStack(.bottom) 里同高（中心重合）；
    /// 多行时两键底边与 field 底边齐平，锚在最后一行。胶囊
    /// 单行总高＝30＋行纵向边距 16＝46.37（算术归 Composer-
    /// Layout 单一口径）。
    /// 0.2.7 高度权威换代（§11）：纵向 TextField 换自量高
    /// UITextView（ComposerTextView），高度只由文本布局决定；
    /// 玻璃改裸 glassEffect 施加在行本体（容器/union 撤销）。
    /// 形状（0.3.5 改定，§20）：圆角半径＝胶囊实测高
    /// 的连续函数（单行与 Capsule 几何等价、多行封顶
    /// composerCorner）；旧「单行 Capsule／多行固定圆
    /// 角矩形」的离散两态已废——它滞后布局一拍出重影。
    var composerShape: AnyShape {
        AnyShape(RoundedRectangle(
            cornerRadius: ComposerLayout.cornerRadius(
                forCapsuleHeight: composerCapsuleHeight,
                cap: OneDayMetrics.composerCorner
            ),
            style: .continuous
        ))
    }

    /// 语音失败行（0.36.6）：左警示图标＋三段式文案
    /// ＋右端 ✕；权限类多一个「去设置」文字动作
    func dictationFailureBar(
        _ failure: DictationFailure
    ) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: FrameworkIcon.inlineGlyphSize))
                .foregroundStyle(DesignTokens.warning)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(dictationFailureMessage(failure))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.primaryText)
            }
            Spacer(minLength: 0)
            if failure == .permissionDenied {
                Button("去设置") {
                    if let url = URL(
                        string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.accent)
                .buttonStyle(.odPressable)
            }
            Button {
                dictation.clearFailure()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: FrameworkIcon.tinyGlyphSize, weight: .semibold))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(width: 24, height: 24)
                    // 第 83 条（命中域收口）：视觉 24 不变、
                    // 命中域外扩 44（与同文件回告卡 ✕ 同款
                    // 两层帧）；负内边距抵消外扩、失败条的
                    // 行高布局不动
                    .frame(
                        width: OneDayMetrics.minTapTarget,
                        height: OneDayMetrics.minTapTarget
                    )
                    .contentShape(Rectangle())
                    .padding(-(OneDayMetrics.minTapTarget - 24) / 2)
            }
            .buttonStyle(.odPressable)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, OneDayMetrics.spacingS)
        .background(
            DesignTokens.fieldFill,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
        )
    }

    /// 语音到限提示行（0.36.6）：非失败类告知（已自
    /// 动落稿保内容），控制器 5 秒后自清
    func dictationNoticeBar(_ notice: String) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: FrameworkIcon.inlineGlyphSize))
                .foregroundStyle(DesignTokens.secondaryText)
                .padding(.top, 1)
            Text(notice)
                .font(.caption)
                .foregroundStyle(DesignTokens.primaryText)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, OneDayMetrics.spacingS)
        .background(
            DesignTokens.fieldFill,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
        )
    }

    /// 引用块（0.4.1 立制、0.36.19 入舱改形，§84）：输
    /// 入舱卡内的上段——左细线＋两行（正在回复 X／摘
    /// 要一行截断）＋右上 ✕ 取消，下接发丝分隔线与输
    /// 入行（见 composerCard）。0.4.1–0.36.18 它是输入
    /// 舱外一张带 fieldFill 底垫的独立浮卡；入舱后底
    /// 垫撤销（卡面即玻璃，不卡上叠卡），✕ 自右中改
    /// 右上贴首行。发送后由 send() 清除、点 ✕ 即时清
    /// 除、切换线程经 onChange 清除（见 body）
    private func cancelQuoteButton(_ cancel: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            cancel()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: FrameworkIcon.miniGlyphSize, weight: .semibold))
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel("取消引用")
    }

    func quoteBar(_ quote: MessageQuote) -> some View {
        HStack(spacing: 8) {
            Image(systemName: MessageActionSymbols.reply)
                .font(DesignTokens.calloutText)
                .accessibilityHidden(true)
            Text(pendingQuoteIsFork ? AttributedString("在旁聊里接着问：") + quote.preview() : quote.preview())
                .font(.subheadline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            cancelQuoteButton {
                pendingQuote = nil
                pendingQuoteIsFork = false
            }
        }
        .foregroundStyle(DesignTokens.secondaryText)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.top, 8)
    }

    /// 发送舱的动态引用条（§208）：与 quoteBar 同
    /// 槽位同几何（左轨＋两行＋右上 ✕，视觉 28、命
    /// 中域 44），内容换帖面：首行＝行首标识＋帖标
    /// 题（一行截断，不挂「正在回复」式标签行——帖
    /// 不是某人的消息）、次行＝来源行＋正文摘要一
    /// 行；有图帖右端带小缩略图（feed 变体与消息
    /// 引用条唯一的形态差，图加载失败整块不显、不
    /// 占位）。点 ✕ 即清、无任何落盘
    func feedQuoteBar(_ quote: FeedPostQuote) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Rectangle()
                .fill(DesignTokens.tertiaryText)
                .frame(width: 2, height: 30)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(quote.mark.isEmpty
                    ? quote.title
                    : "\(quote.mark) \(quote.title)")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Text(feedQuoteSecondLine(quote))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let imageURL = quote.imageURL,
               let url = URL(string: imageURL) {
                // §418：取图换 Nuke LazyImage（统一管
                // 线）；失败整块不显、不占位的旧口径由
                // success-only 闭包等价实现；.id(url) 保
                // 引用切换时换图（LazyImage 不随请求自变）
                LazyImage(
                    request: RemoteImageRequestFactory
                        .publicRequest(
                            url: url, longEdgeCap: 160)
                ) { state in
                    if let image = state.image {
                        image
                            .resizable()
                            .scaledToFill()
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(
                                cornerRadius: OneDayMetrics.codeCorner
                            ))
                    }
                }
                .pipeline(OneDayImagePipelines.remote)
                .id(url)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            }
            cancelQuoteButton {
                pendingFeedQuote = nil
            }
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, OneDayMetrics.spacingS)
    }

    /// 动态引用条次行（§208）：来源行＋正文摘要以
    /// 「·」相连，任一为空只显另一个（来源缺失不编
    /// 造、正文为空只报来源）
    func feedQuoteSecondLine(_ quote: FeedPostQuote) -> AttributedString {
        let summary = MessageQuote(role: "assistant", content: quote.body).preview()
        guard !quote.sourceLine.isEmpty else { return summary }
        guard !summary.characters.isEmpty else { return AttributedString(quote.sourceLine) }
        return AttributedString(quote.sourceLine + " · ") + summary
    }

    /// 发送舱的来源引用条分发（§219；§238 增目标
    /// 族）：点子／文件／目标三族共用本槽位，按族渲
    /// 染各自条形态（几何同源：左轨＋两行＋右上
    /// ✕）。feed 族沿既有 feedQuoteBar 在上一分支
    /// 渲染，本分发只在其余三族在场时被走到（.feed
    /// 分支为枚举完备性保留、同渲染）
    @ViewBuilder
    func sourceQuoteBar(
        _ quote: SourceQuote
    ) -> some View {
        switch quote {
        case .feed(let feedQuote):
            feedQuoteBar(feedQuote)
        case .idea(let ideaQuote):
            ideaQuoteBar(ideaQuote)
        case .file(let fileQuote):
            fileQuoteBar(fileQuote)
        case .goal(let goalQuote):
            goalQuoteBar(goalQuote)
        }
    }

    /// 发送舱的点子引用条（§219）：与 feedQuoteBar
    /// 同槽位同几何（左轨＋两行＋右上 ✕，视觉 28、
    /// 命中域 44），内容换点子面：首行＝行首标识＋
    /// 点子标题（一行截断）、次行＝载荷摘要一行
    /// （载荷为空即空行、与 feed 条次行同口径，不
    /// 编占位文）。点 ✕ 即清、无任何落盘
    func ideaQuoteBar(_ quote: IdeaQuote) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Rectangle()
                .fill(DesignTokens.tertiaryText)
                .frame(width: 2, height: 30)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(quote.mark.isEmpty
                    ? quote.title
                    : "\(quote.mark) \(quote.title)")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Text(MessageQuote(role: "assistant", content: quote.body).preview())
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            cancelQuoteButton {
                pendingSourceQuote = nil
            }
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, OneDayMetrics.spacingS)
    }

    /// 发送舱的文件引用条（§219）：同槽位同几何，
    /// 内容换文件面：首行＝文件名（一行截断）、次
    /// 行＝服务端原路径摘要一行。点 ✕ 即清、无任
    /// 何落盘
    func fileQuoteBar(_ quote: FileQuote) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Rectangle()
                .fill(DesignTokens.tertiaryText)
                .frame(width: 2, height: 30)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(quote.name)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Text(quote.summary())
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            cancelQuoteButton {
                pendingSourceQuote = nil
            }
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, OneDayMetrics.spacingS)
    }

    /// 发送舱的目标创建引用条（§238）：同槽位同几
    /// 何，内容换目标面：首行＝「新建目标：类名」、
    /// 次行＝介绍首句摘要一行。点 ✕ 即清、无任何
    /// 落盘
    func goalQuoteBar(_ quote: GoalQuote) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Rectangle()
                .fill(DesignTokens.tertiaryText)
                .frame(width: 2, height: 30)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(quote.title)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Text(quote.summary())
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            cancelQuoteButton {
                pendingSourceQuote = nil
            }
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, OneDayMetrics.spacingS)
    }

    /// 发送舱内容（0.3.3 上文下钮，DESIGN-V4 §18）：自研
    /// Layout 排三件子视图（＋键／文本／右端状态机）——
    /// 单行形态与旧 HStack 几何逐项等价（总高 46、两键
    /// 夹文字、全部底对齐，0.2.8 定版尺寸不动）；多行形
    /// 态文字区全宽在上随行生长、按钮行钉在胶囊底部行
    /// （学 Muse/ChatGPT 本体与 Exyte/Stream Composer
    /// 的成熟结构）。形态判据恒以窄宽量测为准、只活在
    /// Layout 内部决定子视图落位，不外泄为视图状态；
    /// 玻璃形状不读形态、只读实测高的连续半径（0.3.5，
    /// §20）；Layout 保持子视图身份，形态切换不重建
    /// UITextView、焦点不丢。高度全走
    /// ComposerLayout.capsuleHeight(narrow:full:) 纯函数
    /// 发送舱行总装（0.36.6 分流）：录音态（准备中/
    /// 录音中/收尾）由 DictationBar 占住同一玻璃胶囊
    /// （0.36.17 起只剩控制行，录时零文字），其余时候
    /// 是标准三件行；玻璃与实测高回写挂在卡层，两态
    /// 共用（见 composerCard 的 glassEffect 施加点）
    var composerRow: some View {
        Group {
            if dictation.isActive {
                // 0.36.17 改判：录音条只剩控制行（废弃
                // ／音波＋计时／停／发送），不再带文本
                // 视图——文本只在落稿时经 onTextChange
                // 一次性回写 input
                DictationBar(
                    controller: dictation,
                    reduceMotion: reduceMotion
                )
            } else {
                standardComposerRow
            }
        }
        // 实测高回写已上移到 composerCard 卡层（0.36.19，
        // §84：整卡实测、引用块计入舱高）
    }

    var standardComposerRow: some View {
        ChatStandardComposerRowView(
            composerStore: composerStore,
            hasAttachments: !attachments.isEmpty,
            checkingBudget: checkingBudget,
            isStreaming: isStreaming,
            isBusy: isStreaming
                || (activeRunThreadID != nil
                    && activeRunThreadID == currentThread?.id)
                || !(currentThread.map {
                    appState.runLedger.entries(forThreadID: $0.id)
                } ?? []).isEmpty,
            canSteer: BusySendPolicy.eligibleRunID(
                ready: appState.gatewaySync.isReady && visibleClarify == nil,
                run: visibleRunEntry) != nil,
            focusHandle: composerFocusHandle,
            linkPreviewProvider: linkPreviewProvider,
            attachButtonView: AnyView(attachButton),
            onFocusChange: { _ in },
            onSend: { send() },
            onSendWithMode: { mode in
                send(mode: mode)
            },
            onStop: { engine.requestRunStop() },
            onMicTap: { currentDraft in
                composerFocusHandle.dismiss()
                SpeechPlayer.shared.stop()
                dictation.handleMicTap(baseDraft: currentDraft)
            }
        )
    }

/// 发送舱布局（0.3.3 上文下钮）：子视图序固定为
/// [＋键, 文本, 右端状态机]。几何全读 ComposerLayout
/// 常数（行边距 8、字段边距 8/5、键 30），与
/// horizontalChrome 的扣减表逐项同源：
/// - 单行（总高 46，与旧 HStack(.bottom) 逐项等价）：
///   ＋键 x=行左+8、底对齐；文本 x=行左+54、宽=行宽
///   −108（≡容器宽−132 的窄宽）、底距 13（行边距 8＋
///   字段纵距 5）；右键右贴、底对齐
/// - 多行：文本 x=行左+16、宽=行宽−32（≡容器宽−56
///   的全宽）、顶距 13；按钮行钉底（y=总高−8−30）；
///   文本底与按钮行顶之间 9（字段纵距 5＋行距 4），
///   总高与 capsuleHeight 的分解逐项对上
/// 形态判据恒以窄宽量测走 isMultiline、总高走
/// capsuleHeight(narrow:full:)；形态只活在布局内部
/// （0.3.5 起不再回写任何视图状态，§20.1）；Layout 保
/// 持子视图身份，切换不重建 UITextView、焦点不丢
struct ComposerBarLayout: Layout {
    // 0.3.5（§20.1）：形态回写通道（onModeChange＋
    // Cache＋主队列异步派发）整条撤销——异步回写滞后
    // 布局一拍，是回车重影的合谋者

    let draft: String

    /// 当前字号档（0.43.0，A11Y-D1）：由 ChatView 从
    /// 环境注入——Layout 协议无环境直读口，档位经
    /// 本属性显式贯穿量测链，与文本视图 trait 档同
    /// 源；档位变更即值变更、布局自然重算
    var contentSizeCategory: UIContentSizeCategory = .large

    func metrics(rowWidth: CGFloat) -> (
        multiline: Bool, textWidth: CGFloat, textHeight: CGFloat,
        totalHeight: CGFloat
    ) {
        let containerWidth = rowWidth + ComposerLayout.inputBarChrome
        let narrowWidth = ComposerLayout.textWidth(forContainerWidth: containerWidth)
        let narrowHeight = ComposerTextMetrics.textHeight(
            for: draft, width: narrowWidth, category: contentSizeCategory
        )
        let multiline = ComposerLayout.isMultiline(
            measured: narrowHeight, category: contentSizeCategory
        )
        let textWidth = ComposerLayout.textWidth(
            forContainerWidth: containerWidth, multiline: multiline
        )
        let measuredHeight = multiline
            ? ComposerTextMetrics.textHeight(
                for: draft, width: textWidth, category: contentSizeCategory
            )
            : narrowHeight
        return (
            multiline: multiline,
            textWidth: textWidth,
            textHeight: ComposerLayout.cappedTextHeight(
                measured: measuredHeight, category: contentSizeCategory
            ),
            totalHeight: ComposerLayout.capsuleHeight(
                narrowMeasured: narrowHeight, fullMeasured: measuredHeight,
                category: contentSizeCategory
            )
        )
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Void
    ) -> CGSize {
        let rowWidth = proposal.width ?? 0
        let m = metrics(rowWidth: rowWidth)
        return CGSize(width: rowWidth, height: m.totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Void
    ) {
        let m = metrics(rowWidth: bounds.width)
        let pad: CGFloat = 8
        let btn = ComposerLayout.buttonHeight
        let textInset = pad + ComposerLayout.textVerticalInsets / 2 // 13
        let textProposal = ProposedViewSize(width: m.textWidth, height: m.textHeight)
        if m.multiline {
            subviews[1].place(
                at: CGPoint(x: bounds.minX + pad + 8, y: bounds.minY + textInset),
                proposal: textProposal
            )
            let rowY = bounds.maxY - pad - btn
            subviews[0].place(
                at: CGPoint(x: bounds.minX + pad, y: rowY),
                proposal: ProposedViewSize(width: btn, height: btn)
            )
            subviews[2].place(
                at: CGPoint(x: bounds.maxX - pad - btn, y: rowY),
                proposal: ProposedViewSize(width: btn, height: btn)
            )
        } else {
            subviews[1].place(
                at: CGPoint(
                    x: bounds.minX + pad + btn + pad + 8,
                    y: bounds.maxY - textInset - m.textHeight
                ),
                proposal: textProposal
            )
            subviews[0].place(
                at: CGPoint(
                    x: bounds.minX + pad, y: bounds.maxY - pad - btn
                ),
                proposal: ProposedViewSize(width: btn, height: btn)
            )
            subviews[2].place(
                at: CGPoint(
                    x: bounds.maxX - pad - btn, y: bounds.maxY - pad - btn
                ),
                proposal: ProposedViewSize(width: btn, height: btn)
            )
        }
    }
}

    /// 发送舱右端状态机（0.2.5，对照 Muse 输入区）：胶囊内
    /// 的元素都是裸符号或单一小圆盘，不套圈不描边。
    /// §446（用户 2026-11-24 亲裁）单槽位按内容切换：
    /// - 有可发送内容（文字或附件）：发送箭头（流式中
    ///   点按走 §419 排队落位）
    /// - 流式中且空输入：停止键（0.31.0 起走
    ///   requestRunStop 真取消）
    /// - 空输入：裸麦克风符号占位（无圆盘底、无描边）
    var trailingState: ComposerTrailingState {
        ComposerTrailingState.resolve(
            isStreaming: isStreaming, canSend: canSend
        )
    }

    var trailingControl: some View {
        ZStack {
            if trailingState.isDiscKey {
                sendStopButton
                    .transition(.opacity)
            } else {
                micButton
                    .transition(.opacity)
            }
        }
        .animation(
            MotionTokens.resolved(
                MotionTokens.swap, reduceMotion: reduceMotion
            ),
            value: trailingState
        )
    }

    /// 发送↔停止变形键（0.3.0 动效包，animated-icons 技
    /// 能规则 1 的原生等价——白名单位置）：两态在同一按
    /// 钮内以 SF Symbol replace 过渡形变切换，不再是两
    /// 个按钮硬切；系统「减少动态效果」开启时符号过渡
    /// 自动降级。圆盘与字号口径沿旧两键（直径
    /// ComposerLayout.buttonHeight、停止 12/发送 13）
    var sendStopButton: some View {
        // §446：圆盘键语义由 trailingState 裁决，
        // 不再直读 isStreaming——.stop 态出停止；
        // .send 态出发送（流式中有字时点按走 §419
        // 排队落位）；符号形变仍在本键内走
        // symbolEffect（0.3.0 口径不变）
        let isStopDisc = trailingState == .stop
        return Button {
            trailingState.activateDisc(onSend: { send()
 }, onStop: { engine.requestRunStop() })
        } label: {
            Image(systemName: isStopDisc ? "stop.fill" : "arrow.up")
                .font(.system(size: isStopDisc ? FrameworkIcon.miniGlyphSize : FrameworkIcon.smallGlyphSize, weight: .bold))
                // 0.6.1：发送钮改 OpenMuse 原貌——浅蓝圆
                // primaryPale＋深墨箭头 onPrimary（chat.tsx:
                // 985/996），取代旧深蓝圆＋白箭头
                .foregroundStyle(DesignTokens.onAccent)
                .frame(
                    width: ComposerLayout.buttonHeight,
                    height: ComposerLayout.buttonHeight
                )
                .background(DesignTokens.cardSurface, in: Circle())
                .contentTransition(.symbolEffect(.replace))
                // 第 83 条（命中域收口）：视觉盘 30 不变、
                // 命中域外扩 44（与顶栏圆钮同口径）；负内
                // 边距抵消外扩、布局仍按 30 走（Composer-
                // BarLayout 的量测口径不动）
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
                .padding(
                    -(OneDayMetrics.minTapTarget
                        - ComposerLayout.buttonHeight) / 2
                )
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel(isStopDisc ? "停止生成" : "发送")
    }

    /// （旧发送/停止两键已合并为 sendStopButton 变形键，见上。）

    /// 语音输入入口（0.2.5 占位 → 0.36.6 接入，§71）：
    /// 裸麦克风符号——无圆盘底、无描边，与 Muse 空输
    /// 入态的右端形态一致（形态自 0.2.5 未动）。点按
    /// 先收键盘、再交语音控制器走权限门/开录（点按切
    /// 换、非按住；录音中本键被录音条取代不再出现）
    var micButton: some View {
        Button {
            composerFocusHandle.dismiss()
            // H2-a：开始听写即停朗读（施工图 3.3——
            // 录音与出声共用音频会话，先停后录）
            SpeechPlayer.shared.stop()
            dictation.handleMicTap(baseDraft: input)
        } label: {
            Image(systemName: "mic")
                // 0.3.8 第 32 条：字形 16→15（笔画约 2.5→
                // 1.8pt 目标），数值走 FrameworkIcon 令牌
                .font(.system(
                    size: FrameworkIcon.composerGlyphSize,
                    weight: .regular
                ))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(
                    width: ComposerLayout.buttonHeight,
                    height: ComposerLayout.buttonHeight
                )
                // 第 83 条（命中域收口）：字形不变、命中
                // 域外扩 44（外层矩形取代旧 30 圆命中形）；
                // 负内边距抵消外扩、布局仍按 30 走
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
                .padding(
                    -(OneDayMetrics.minTapTarget
                        - ComposerLayout.buttonHeight) / 2
                )
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel("语音输入")
    }

    var attachButton: some View {
        // §147 改版：点「+」开底部附件面板 sheet（资
        // 源库照片条＋添加文件/视频动作行，见 Attach-
        // mentPanelView；§152 修订照片条多选＋定高贴
        // 内容）；旧浮窗小卡 Menu（三行：拍
        // 照/相册选图/选文件）整套退役——三条路全部
        // 由面板承接（相机格/查看全部选图器/添加文件
        // 行走 DocumentPickerView，§317 状态旗呈现）
        Button {
            // 2026-12-05（动画线）：覆盖层呈现下先收
            // 键盘再升面板——覆盖层位于键盘窗口之下，
            // 键盘竖着时面板会被盖住；参照家族点「＋」
            // 亦是键盘与面板互换
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil, from: nil, for: nil
            )
            showAttachPanel = true
        } label: {
            // 0.2.5：裸符号——撤掉 0.2.4 的玻璃圆外圈与 union
            // 融合（胶囊玻璃里再套一圈圆是嵌套毛病）；＋号
            // 直接坐在发送舱胶囊的玻璃里，与 Muse 一致
            Image(systemName: "plus")
                // 0.3.8 第 32 条：与麦克风同档 15（笔画目标
                // 约 1.8pt），FrameworkIcon.composerGlyphSize
                .font(.system(
                    size: FrameworkIcon.composerGlyphSize,
                    weight: .regular
                ))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(
                    width: ComposerLayout.buttonHeight,
                    height: ComposerLayout.buttonHeight
                )
                // 第 83 条（命中域收口）：字形不变、命中
                // 域外扩 44（外层矩形取代旧 30 圆命中形）；
                // 负内边距抵消外扩、布局仍按 30 走
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
                .padding(
                    -(OneDayMetrics.minTapTarget
                        - ComposerLayout.buttonHeight) / 2
                )
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel("添加附件")
    }

    /// §147→§317：附件面板内动作的统一收尾——登记
    /// 动作并收面板，动作由 sheet 的 onDismiss 在收
    /// 起动画真完成后执行（呈现点见 chatSurface 的
    /// sheet 注）。旧形态（§147）写死睡 450ms 猜收
    /// 起完成：iOS 26 sheet 收起时长非常量，睡醒时
    /// 收起未完、对 dismissing 中的 VC 调 present
    /// 被 UIKit 静默丢弃——「添加文件」面板收了选
    /// 择器永不来（诊断 attach-noresponse-diagno-
    /// sis-20261117 定案，病自 0.36.31 换桥即在）。
    /// 相机/选图两行同走本口：其 SwiftUI 状态旗原靠
    /// 框架排队呈现，改由完成信号驱动时序更确凿、
    /// 行为不变
    func afterAttachPanelDismiss(
        _ action: @escaping () -> Void
    ) {
        attachPanelPendingAction = action
        showAttachPanel = false
    }

    /// 待发附件条：图片出缩略图、文件出名牌，都可单独
    /// 移除。0.36.31（件一，P-13 第六轮结构换代）：
    /// 本体自 ScrollView＋HStack 换为 Attachment-
    /// FlowLayout 筹码流式行（OpenMuse 式）——左
    /// 起逐个排、放不下换行、不滚动。五轮补丁（条
    /// 内 frame／调用点 claim／移出量测层／包装栈
    /// frame／包装栈 alignment）全灭于 ScrollView
    /// 的量测与对齐纠缠，本轮整类退役该结构：Lay-
    /// out 协议下筹码按理想尺寸自定位、左缘即条左
    /// 缘，无滚动轴、无内容宽收缩、无栈对齐可乘之
    /// 机。横向内边距 spacingSM（与卡内引用块/分
    /// 隔线同一起点）、纵向 spacingXS 沿旧条口径
    var attachmentsStrip: some View {
        AttachmentFlowLayout(
            horizontalSpacing: OneDayMetrics.spacingS,
            verticalSpacing: OneDayMetrics.spacingSM
        ) {
            ForEach(attachments) { attachment in
                attachmentChip(attachment)
            }
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, OneDayMetrics.spacingXS)
    }

    @ViewBuilder
    func attachmentChip(_ attachment: PendingAttachment) -> some View {
        ZStack(alignment: .topTrailing) {
            switch attachment.kind {
            case .image(let data):
                AsyncDecodedImageFillView(
                    data: data,
                    cacheKey: "pending-att:\(attachment.id.uuidString)",
                    maxPixelSize: 162
                )
                .frame(width: 54, height: 54)
                .clipShape(
                    RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
                )
            case .file(let name, let data):
                HStack(spacing: OneDayMetrics.spacingS) {
                    // §125：待发筹码图标与文件卡/打开页
                    // 同源（FileIconBox 类型表）——不再
                    // 一律通用 doc 字形
                    FileIconBox(name: name, size: 36)
                    // 0.46.1 扩围 D：待发牌补大小（此前
                    // 只有名＋可删、大小缺位）——名主行、
                    // 大小副行，与文件页 ByteCountFormatter
                    // .file 同制
                    VStack(alignment: .leading, spacing: 0) {
                        Text(name)
                            .font(.callout)
                            .foregroundStyle(DesignTokens.primaryText)
                            .lineLimit(1)
                            .frame(
                                maxWidth: 140, alignment: .leading
                            )
                        Text(
                            ByteCountFormatter.string(
                                fromByteCount: Int64(data.count),
                                countStyle: .file
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                    }
                }
                .padding(.horizontal, OneDayMetrics.spacingSM)
                // 0.43.0（A11Y-D3）：定高改最小高——默认
                // 档内容高 54 不变，大字档下文件名行随
                // 字号长高、不被 54 硬顶截断（本包唯一
                // 固定高改动，视觉数值变更清单已记）
                .frame(minHeight: 54)
                .background(
                    DesignTokens.pageBackground,
                    in: RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
                )
                // 0.4.0（§1.1 Elevation 整表废止）：附件牌
                // 的手搓阴影随表退役，系统层级自理
            }
            Button {
                attachments.removeAll { $0.id == attachment.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: FrameworkIcon.fileGlyphSize))
                    .foregroundStyle(DesignTokens.tertiaryText, DesignTokens.pageBackground)
                    // 0.23.0（命中域审计）：命中域外扩 44；
                    // offset 补偿 13.5 使字形中心与旧 17 帧
                    // 时同位（视觉零位移、只扩命中）
                    .frame(
                        width: OneDayMetrics.minTapTarget,
                        height: OneDayMetrics.minTapTarget
                    )
                    .contentShape(Rectangle())
            }
            .offset(x: 18.5, y: -18.5)
            .accessibilityLabel("移除附件")
        }
    }

    /// 附件筹码流式布局（0.36.31 件一）：左到右逐个
    /// 排筹码、一行放不下换行，行高取该行最高筹码。
    /// 排布算法与词元流排布同构
    /// （sizeThatFits 与 placeSubviews 共用一份
    /// arrange，尺寸与落位不打架）；与词元流排布的
    /// 差别只在间距双值（横向/行距分开）与宽度口径
    /// （认父级提议满宽——条在包装栈 .leading 下本
    /// 就满宽，左起由排布本身保证，不靠任何对齐修
    /// 饰）。筹码一律按理想尺寸落位（图片 54×54、
    /// 文件名牌自然宽），落位提议 .unspecified 与
    /// 旧 HStack 口径一致
    struct AttachmentFlowLayout: Layout {
        /// 筹码横向间距（与旧 HStack spacing 同值）
        var horizontalSpacing: CGFloat = OneDayMetrics.spacingS
        /// 换行后的行距
        var verticalSpacing: CGFloat = OneDayMetrics.spacingSM

        private func arrange(
            subviews: Subviews, width: CGFloat
        ) -> (size: CGSize, origins: [CGPoint]) {
            var origins: [CGPoint] = []
            var x: CGFloat = 0
            var y: CGFloat = 0
            var lineHeight: CGFloat = 0
            var maxX: CGFloat = 0
            for subview in subviews {
                let size = subview.sizeThatFits(.unspecified)
                if x > 0, x + size.width > width {
                    x = 0
                    y += lineHeight + verticalSpacing
                    lineHeight = 0
                }
                origins.append(CGPoint(x: x, y: y))
                lineHeight = max(lineHeight, size.height)
                x += size.width
                maxX = max(maxX, x)
                x += horizontalSpacing
            }
            return (
                CGSize(width: maxX, height: y + lineHeight), origins
            )
        }

        func sizeThatFits(
            proposal: ProposedViewSize,
            subviews: Subviews,
            cache: inout ()
        ) -> CGSize {
            let arranged = arrange(
                subviews: subviews,
                width: proposal.width ?? .greatestFiniteMagnitude
            )
            // 宽度认父级提议（满宽）；提议未定宽时回
            // 落内容宽（全部筹码单行排开的自然宽）
            return CGSize(
                width: proposal.width ?? arranged.size.width,
                height: arranged.size.height
            )
        }

        func placeSubviews(
            in bounds: CGRect,
            proposal: ProposedViewSize,
            subviews: Subviews,
            cache: inout ()
        ) {
            let result = arrange(subviews: subviews, width: bounds.width)
            for (index, subview) in subviews.enumerated() {
                let origin = result.origins[index]
                subview.place(
                    at: CGPoint(
                        x: bounds.minX + origin.x,
                        y: bounds.minY + origin.y
                    ),
                    proposal: .unspecified
                )
            }
        }
    }

    // MARK: - 附件接入

    /// 图片统一转 JPEG 再入列：data URL 的 mime 恒为
    /// image/jpeg，多模态编码不说谎。相机路与相册
    /// 路同闸：转码后字节过 20MB 大小闸＋16 件件
    /// 数闸，超限明示不入列（此前相机图无闸直入）
    func appendImage(_ rawData: Data) {
        let payload: Data
        if let image = UIImage(data: rawData), let jpeg = image.jpegData(compressionQuality: 0.85) {
            payload = jpeg
        } else {
            payload = rawData
        }
        guard AttachmentPanel.photoFits(byteCount: payload.count) else {
            showNotice(
                AttachmentPanel.cameraOversizedNotice,
                tier: .persistent
            )
            return
        }
        let capacity = AttachmentPanel.intakeCapacity(
            existingCount: attachments.count, incomingCount: 1
        )
        guard capacity.accepted == 1 else {
            if let notice = AttachmentPanel.overLimitNotice(
                rejectedCount: capacity.rejected
            ) {
                showNotice(notice, tier: .persistent)
            }
            return
        }
        attachments.append(PendingAttachment(kind: .image(payload)))
    }

    /// 多选批量加载（0.36.23）：按用户点选顺序逐个
    /// 载入并 append，顺序不乱序；单张超 20MB 只报
    /// 不收、不影响其余，超限张数汇总一条 notice
    /// 明示（图片闸独立于文件路：图片走多模态 parts
    /// 内嵌发送、不经文件上传契约，0.36.31 文件闸
    /// 抬 100MB 不牵动本闸）
    func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        let owner = attachmentOwner
        var dataList: [Data?] = []
        for item in items {
            dataList.append(
                try? await item.loadTransferable(type: Data.self)
            )
        }
        guard owner == attachmentOwner else { return }
        await ingestPhotoDataAsync(dataList)
    }

    /// 后台转码图片入条共用口：把高像素 HEIC/PNG 解码与 JPEG 重编码迁至后台线程，
    /// 避免多选照片时阻塞主线程 0.5–1s，同时保持原顺序、20MB 大小闸与汇总 notice。
    func ingestPhotoDataAsync(_ dataList: [Data?]) async {
        let owner = attachmentOwner
        var oversized = 0
        var failed = 0
        var validRaw: [Data] = []
        for data in dataList {
            guard let data else {
                failed += 1
                continue
            }
            guard AttachmentPanel.photoFits(byteCount: data.count) else {
                oversized += 1
                continue
            }
            validRaw.append(data)
        }
        // 件数闸（16，对齐 HQ）：按序入到上限，超限
        // 部分不转码、不入列，计数汇总明示
        let capacity = AttachmentPanel.intakeCapacity(
            existingCount: attachments.count,
            incomingCount: validRaw.count
        )
        var rejected = capacity.rejected
        let acceptedRaw = Array(validRaw.prefix(capacity.accepted))
        if !acceptedRaw.isEmpty {
            let encoded: [Data] = await Task.detached(priority: .userInitiated) {
                acceptedRaw.map { raw in
                    if let image = UIImage(data: raw),
                       let jpeg = image.jpegData(compressionQuality: 0.85) {
                        return jpeg
                    }
                    return raw
                }
            }.value
            guard owner == attachmentOwner else { return }
            for jpeg in encoded {
                guard attachments.count < AttachmentPanel.maxAttachments else {
                    rejected += 1
                    continue
                }
                guard AttachmentPanel.photoFits(byteCount: jpeg.count) else {
                    oversized += 1
                    continue
                }
                attachments.append(PendingAttachment(kind: .image(jpeg)))
            }
        }
        let notices = [
            AttachmentPanel.oversizedPhotosNotice(count: oversized),
            AttachmentPanel.failedPhotosNotice(count: failed),
            AttachmentPanel.overLimitNotice(
                rejectedCount: rejected),
        ].compactMap { $0 }
        if !notices.isEmpty {
            showNotice(notices.joined(), tier: .persistent)
        }
    }

    /// 图片入条共用口（保留同步签名兼容既有调用方）
    func ingestPhotoData(_ dataList: [Data?]) {
        loadForDraft { await ingestPhotoDataAsync(dataList) }
    }

    /// 附件面板照片取数（§147 立、§152 改多选批量）
    func loadStripPhotos(assetIDs: [String]) async {
        let owner = attachmentOwner
        var dataList: [Data?] = []
        for assetID in assetIDs {
            dataList.append(await loadStripPhotoData(assetID: assetID))
        }
        guard owner == attachmentOwner else { return }
        await ingestPhotoDataAsync(dataList)
    }

    /// 单张取数本体（§147 原 loadStripPhoto 的取数
    /// 段）：资产已删/取不到回 nil，计数与出声归批
    /// 量汇入口，不在此自报
    func loadStripPhotoData(assetID: String) async -> Data? {
        let result = PHAsset.fetchAssets(
            withLocalIdentifiers: [assetID], options: nil
        )
        guard let asset = result.firstObject else {
            return nil
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImageDataAndOrientation(
                for: asset, options: options
            ) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }

    /// 选视频入条（§152）：视频是文件不是图片 part
    /// ——以文件形态入条（名由 Core 拼装、大小走
    /// FileIntake 同闸、被拒点名汇总），后续上传与
    /// 发送拼装与普通文件完全同路
    func loadPickedVideos(_ items: [PhotosPickerItem]) async {
        let owner = attachmentOwner
        var oversized: [String] = []
        var unreadable: [String] = []
        var overLimit = 0
        for item in items {
            guard owner == attachmentOwner else { return }
            // 件数闸先行：已满 16 件不再读数据入列
            guard attachments.count
                < AttachmentPanel.maxAttachments else {
                overLimit += 1
                continue
            }
            let name = AttachmentPanel.videoFileName(
                preferredExtension: item.supportedContentTypes
                    .first?.preferredFilenameExtension
            )
            guard let video = try? await item.loadTransferable(
                type: ChatPickedMovie.self
            ) else {
                unreadable.append(name)
                continue
            }
            guard owner == attachmentOwner else { return }
            guard attachments.count < AttachmentPanel.maxAttachments else {
                overLimit += 1
                continue
            }
            guard let data = video.data else {
                oversized.append(name)
                continue
            }
            attachments.append(
                PendingAttachment(kind: .file(name: name, data: data))
            )
        }
        guard owner == attachmentOwner else { return }
        let notices = [
            FileIntake.rejectionNotice(
                oversized: oversized, unreadable: unreadable
            ),
            AttachmentPanel.overLimitNotice(rejectedCount: overLimit),
        ].compactMap { $0 }
        if !notices.isEmpty {
            showNotice(notices.joined(), tier: .persistent)
        }
    }

    /// 选文件回调（§410 改异步）：读盘＋转码整段下主
    /// 线程——旧链在选择器回调里同步直读，点「确定」即
    /// 冻界面到读完为止；现后台读完再回主线入条与汇总
    /// 提示，名单/文案/入条顺序与旧链逐字一致
    func loadPickedFiles(urls: [URL]) {
        guard !urls.isEmpty else { return }
        loadForDraft {
            let owner = attachmentOwner
            let limit = max(0, AttachmentPanel.maxAttachments - attachments.count)
            let outcome = await Self.loadPickedFilesDetached(
                urls: Array(urls.prefix(limit))
            )
            guard owner == attachmentOwner else { return }
            // 件数闸（16，对齐 HQ）：按序入到上限，
            // 超限计数汇总明示，不静默丢
            let capacity = AttachmentPanel.intakeCapacity(
                existingCount: attachments.count,
                incomingCount: outcome.accepted.count
            )
            let included = Array(
                outcome.accepted.prefix(capacity.accepted))
            for file in included {
                attachments.append(
                    PendingAttachment(
                        kind: .file(name: file.name, data: file.data)
                    )
                )
            }
            if !outcome.unreadable.isEmpty {
                ChatDiagTrace.record(
                    "选文件读取失败 \(outcome.unreadable.count) 个："
                        + outcome.unreadable.joined(separator: "、")
                )
            }
            let summaries = [
                FileIntake.rejectionNotice(
                    oversized: outcome.oversized,
                    unreadable: outcome.unreadable
                ),
                FileIntake.transcodeNotice(
                    transcoded: outcome.transcoded,
                    undecodable: outcome.undecodable
                ),
                AttachmentPanel.overLimitNotice(
                    rejectedCount: capacity.rejected + max(0, urls.count - limit)),
            ].compactMap { $0 }
            if !summaries.isEmpty {
                showNotice(summaries.joined(), tier: .persistent)
            }
        }
    }

    /// §410：选文件读盘段的离主线程入口（钉测与生产共
    /// 用）：独立任务里跑同步本体，主线只收汇总产物
    static func loadPickedFilesDetached(
        urls: [URL]
    ) async -> PickedFilesLoadOutcome {
        await Task.detached(priority: .userInitiated) {
            Self.loadPickedFilesSync(urls: urls)
        }.value
    }

    /// 文件接入（0.36.31 件二＋件三重写）：入参自
    /// DocumentPickerView（asCopy 副本 URL，落在
    /// App 容器内——旧 .fileImporter 路的安全作用
    /// 域起停配对随之退役，本函数直读）。
    /// 逐个先查 fileSize 再读数据：超限不整份读入
    /// 内存（旧链先读 82.8MB 才判闸）；被拒文件
    /// （超限/读失败）由 Core FileIntake 汇总点名
    /// 一条 notice，不再逐个写、后写覆盖先写只剩
    /// 最后一个名。大小闸 20MB → 100MB 与服务端
    /// 托管上传契约对齐（file-upload-contract-
    /// 20261111：解码后上限 100MiB）。出口有声口
    /// 径（P-18）保留：空数组明示、读失败点名汇总
    /// 并落诊断面
    /// §410：本函数是同步本体，只在后台任务里跑
    /// （loadPickedFilesDetached），主线不直调
    /// §410 接管修：nonisolated——纯函数（读盘＋
    /// FileIntake＋组汇总产物），ChatView 的 actor
    /// 隔离会让独立任务里的调用无法过编译
    nonisolated static func loadPickedFilesSync(
        urls: [URL]
    ) -> PickedFilesLoadOutcome {
        var outcome = PickedFilesLoadOutcome()
        for url in urls {
            let name = url.lastPathComponent
            let declaredSize = (try? url.resourceValues(
                forKeys: [.fileSizeKey]
            ))?.fileSize
            if FileIntake.sizeVerdict(declaredSize: declaredSize)
                == .tooLarge {
                outcome.oversized.append(name)
                continue
            }
            guard let data = try? Data(contentsOf: url) else {
                outcome.unreadable.append(name)
                continue
            }
            // 编码归一（0.46.1 扩围 C）：文本类旧编码
            // （GBK 族）先转 UTF-8 再入条——网关按
            // UTF-8 硬读、原样上传会在服务端解码失败
            // 智能体读不到；转码后的字节才是上传载荷，
            // 手机上的原文件不动
            let upload = FileIntake.transcodedForUpload(
                fileName: name, data: data
            )
            // 大小查不到（.unknownSize）时以实读字节
            // 兜底二次判，同闸值；判的是转码后的最终
            // 载荷（GBK→UTF-8 中文每字 2B 变 3B 会变大）
            guard !FileIntake.isOversized(byteCount: upload.data.count)
            else {
                outcome.oversized.append(name)
                continue
            }
            // 转码账只记真入条的：被大小闸拒掉的文件
            // 不进转码提示名单，免得两份名单对不上
            switch upload.outcome {
            case .transcoded: outcome.transcoded.append(name)
            case .undecodable: outcome.undecodable.append(name)
            case .unchanged: break
            }
            outcome.accepted.append(
                PickedFilePayload(name: name, data: upload.data)
            )
        }
        return outcome
    }

    // （会话抽屉本体已于 0.4.5 迁至 DrawerView.swift、
    // 承载提到壳层 ContentView，见 DESIGN-V4 §30；
    // 本页只经 AppState 通道与抽屉互通）

    // MARK: - 发送

    /// 发送落点解析（0.27.0 硬化，与 currentThread
    /// 同口径）：命中用现线程；从未选过（current-
    /// ThreadID 为 nil）新建——正常首启路径；id 已
    /// 选但线程不存在＝定位失败，置可见错误并返
    /// nil，调用方整轮不发——不许再回落最近线程把
    /// 消息写进别人的对话
    func ensureThread() -> ChatThread? {
        if let currentThread { return currentThread }
        switch CurrentThreadResolution.ensureDecision(
            currentID: currentThreadID, existingIDs: threads.map(\.id)
        ) {
        case .useExisting:
            return currentThread
        case .createFresh:
            let thread = ChatThread()
            modelContext.insert(thread)
            currentThreadID = thread.id
            return thread
        case .mismatch:
            errorMessage = L10n.string("当前会话定位失败：界面选中的会话在本地已不存在，本条未发送。请从抽屉重新打开会话。")
            return nil
        }
    }

    func newThread() {
        let thread = ChatThread()
        modelContext.insert(thread)
        try? modelContext.save()
        currentThreadID = thread.id
    }

}
