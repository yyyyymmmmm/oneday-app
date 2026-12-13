import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 枢纽页分段沿革：§217 七段收四段（活动/定时/
/// 浏览器/身份，任务/审核/监测并入活动段）；
/// §434（2026-11-24，用户亲裁）分格改注册表驱动
/// ——写死枚举 HubSegment 整段退役，格集由 Core
/// HubSegmentRegistry 按真回读输入裁决（工作/
/// 审核/电脑/身份四格登记，有真能力才长
/// 格），段 id/标题/图标单源在 HubSegmentID。
/// 定时并入工作格作「预定任务」折叠节（HubLed-
/// gerSection 内），审核格转正（HubAuditSec-
/// tion），浏览器格正名为电脑格（本体仍是
/// BrowserFaceView，云电脑通道）。

/// 中枢「选择模型」入口的注入包（§434）：宿主
/// （ChatView）把本会话模型账（分组/当前选择/
/// 落账回调）整包注入——选择器本体 ChatModel-
/// PickerView 同组件同数据源复用（§153），枢纽
/// 不另造一套；未注入时入口不出（测试装配台等
/// 无会话上下文的宿主不假装有模型可换）。
/// §名下状态行（2026-11-27）：增 onTap 回调——
/// 身份段模型按钮点按时触发（宿主传开面动作）
struct HubModelEntry {
    let current: () -> ChatModelChoice
    /// 当前模型触发标签（宿主按 ModelDisplay-
    /// Names 同源派生，行尾展示）
    var currentLabel: String { ModelDisplayNames.triggerLabel(for: current().model) }
    let onSelect: (ChatModelChoice) -> Void
    /// 点按入口回调（§名下状态行）：身份段模型
    /// 按钮点按时触发，宿主传 `{ showModelPicker = true }`
    let onTap: () -> Void
    var followsDefault: () -> Bool = { false }
    var followDefault: (() -> Void)?
}

/// 聊天中枢集中展示智能体状态、待处理请求和工作记录。具体入口由当前会话和服务器能力决定。
struct AgentHubView: View {
    /// 审批终态回调（活动格据此刷新总览桥角标）
    var onApprovalChanged: (() -> Void)? = nil
    /// 选择模型入口注入（§434）：宿主给齐才出入口
    var modelEntry: HubModelEntry? = nil
    /// 卡片呈现关闭接缝（§502）：宿主（HubCard-
    /// Host）给齐时，✕ 与下钻关页走宿主飞出动画；
    /// 未给时回退系统 dismiss（其余四面 push 入口
    /// 与标准呈现照旧）
    var onCardClose: (() -> Void)? = nil

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var segmentNamespace

    /// 共享 store 同步直取（§449 第 4 条）：本体是
    /// AppState 的同步单例（0.36.21 起）——body 求
    /// 值即在手、内容首帧直出。旧 @State 可空＋.task
    /// 内赋值（且排在网络调用之后）令整页先转圈，
    /// 连同 body 的 nil 闸整段退役
    private var hubStore: AgentHubStore {
        appState.sharedHubStore()
    }
    @State private var segment: HubSegmentID = .work
    /// 分格注册表输入（§434）：初值＝连通＋本地通
    /// 道状态（Box 钥匙在位可同步判），其余回读旗
    /// 在开页任务回读后刷新——格集随真回读生长，
    /// 不在视图层写死
    @State private var segmentInputs: HubSegmentInputs =
        AgentHubView.initialSegmentInputs()
    /// 模型选择面（§434 入口点开，与聊天页同组件）
    @State private var showModelPicker = false
    /// 隐藏服务商待确认（§449 自顶栏选择面迁入，
    /// §158 口径不变）：点隐藏的组正是服务端当前
    /// 默认所在组时先弹后果确认，确认后才落账
    /// 隐藏服务商后的可撤销通知（287 件六）：(组键,
    /// 组名)；5 秒自清，点「撤销」即恢复该组
    @State private var hideUndo: (key: String, name: String)?
    /// 头像/名称编辑面（0.36.22 档案菜单两项）
    @State private var showAvatarEditor = false
    @State private var showNameEditor = false

    /// 注册表初值输入：连通先行（枢纽开页即连通
    /// 语境，store 未就绪时内容区本就只显加载态）。
    /// 审核格是锚格（本机审批账真源），不再靠硬编
    /// 码回读旗标假活（假动作扫查 2.1）。
    static func initialSegmentInputs() -> HubSegmentInputs {
        HubSegmentInputs(
            connected: true,
            // 纯原生 Hermes 宿主机默认自带原生桌面流 (/api/display/ws)、工作区文件 (/api/fs/*)
            // 与实时终端 (/api/pty)，不再被旧 Simular Box 密钥门控挡住。
            boxConfigured: true
        )
    }
    /// 分享名片懒生成载荷：点分享按钮时才离屏渲染名片图
    /// 并弹出系统分享面板，不在进页时预渲染
    @State private var shareSheetPayload: HubShareSheetPayload?

    /// 可见段（§434 注册表驱动）：格集＝注册表按
    /// 当前输入的裁决，不再写死全集。锚格＝工作/
    /// 审核/身份，电脑格按通道在位长入
    var availableSegments: [HubSegmentID] {
        HubSegmentRegistry.resolve(segmentInputs)
    }

    /// 有效段集：注册表裁决单源（审核格锚格化后
    /// 不再叠加 store 回读态）
    private func effectiveSegments(
        considering store: AgentHubStore
    ) -> [HubSegmentID] {
        HubSegmentRegistry.resolve(segmentInputs)
    }

    /// 实时审批在审核段处理，历史记录和监测仍在工作段定位。
    static func segment(
        for destination: NotificationDestination
    ) -> HubSegmentID {
        switch destination {
        case .approvalHome:
            return .audit
        case .approvalDecision, .monitorChange, .monitorsHome:
            return .work
        case .approvalAnchor, .approvalThread,
             .feedPost, .feedHome, .session, .none:
            // §165：锚点落点不在枢纽、本函数不被这类
            // 落点调用；防御性回落工作段
            return .work
        }
    }



    /// （根页左缘右滑退出手势 HubEdgeSwipe 已随
    /// §434 退役：中枢呈现由 sheet 改导航 push 后，
    /// 返回归系统交互式 pop 手势——平台原生优先，
    /// 自研边缘手势不与系统手势并存。Core 的
    /// HubEdgeSwipe 阈值件保留备查。）

    var body: some View {
        ZStack {
            // 整页底色先行：sheet 升起/退下与内容切换
            // 的空位是页底色而不是系统黑
            // （0.36.27 前此注的「边缘右滑跟手横移」已
            // 随整桥退役作废——新边缘拖不带页面跟手）
            DesignTokens.pageBackground.ignoresSafeArea()
            // 0.36.27（§97 件五）：栈绑回无参——0.36.26
            // 的 path 绑定深度门控已被真机证伪（path
            // 不追踪目标式推入、恒空），整桥退役后栈内
            // 页右滑返回全归系统 pop，不再需要栈深
            // 2026-11-24（手势审计问题二）：栈根挂全
            // 屏 pop 桥——卡内下钻页右滑走全屏 pop；
            // 卡级关卡手势的让行由宿主 HubCardHost
            // 按层级现采深度裁决（H1），path 绑定仍
            // 不复活
            NavigationStack {
                Group {
                    content(hubStore)
                }
                .background(DesignTokens.pageBackground)
                .background { HubRootEdgeReturn(onReturn: closeHub) }
            }
            .fullscreenPopBridge()
        }
        .tint(DesignTokens.accent)
        .onChange(of: appState.router.hubDestinationRequest, initial: true) { _, destination in
            guard let destination else { return }
            appState.router.hubDestinationRequest = nil
            segment = Self.segment(for: destination)
        }
        .sheet(isPresented: $showAvatarEditor) {
            AgentAvatarEditorView()
        }
        .sheet(isPresented: $showNameEditor) {
            AgentNameEditorView(
                initialName: appState.identityName ?? ""
            )
        }
        .sheet(item: $shareSheetPayload) { payload in
            HubShareActivitySheet(items: payload.items)
        }
        .task {
            hubStore.onApprovalChanged = onApprovalChanged
            // 机制还原（2.22.1/268）：进中枢先拉一次
            // 本体实时状况——顶栏胶囊与聊天页同源
            await appState.refreshAgentStatus()
            refreshSegmentInputs()
            // 阶段 1：首屏必需数据并发先行
            async let initial: Void = hubStore.loadInitial()
            async let ledger: Void = appState.sharedLedgerStore()
                .load(appState: appState)
            if hubStore.hasLocalApprovalSource {
                await hubStore.loadApproval(force: true)
            }
            _ = await (initial, ledger)
            refreshSegmentInputs()
            // 阶段 2：非必需后台请求延后到入场弹簧（≈0.38s）结束后再并发拉取
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await appState.refreshIdentitySurfaces(force: true)
            hubStore.syncIdentityNameFromAppState()
            refreshSegmentInputs()
        }
    }

    /// 隐藏请求分流（§158 自 ChatView 顶栏选择面迁
    /// 入、口径逐字不变）：组键取不到不处理；组里
    /// 287 件六：纯切换摘确认——含默认标记的组也直
    /// 接落账隐藏（旧口径对默认组先弹后果确认），改
    /// 走可撤销小通知（与审批卡「总是允许」撤销口
    /// 径同路）。隐藏全程只动本机呈现账（AppState），
    /// 服务端与执行链零触碰
    private func requestHideProviderGroup(_ group: ChatModelGroup) {
        guard let key = ProviderGroupVisibility.groupKey(for: group)
        else { return }
        commitHideProviderGroup(group)
        hideUndo = (key: key, name: group.title)
    }

    private func commitHideProviderGroup(_ group: ChatModelGroup) {
        guard let key = ProviderGroupVisibility.groupKey(for: group)
        else { return }
        appState.hideProviderGroup(key: key)
    }

    /// 段集回落守卫：当前段若被格集落下，回落首
    /// 格不留空段
    private func refreshSegmentInputs() {
        if !availableSegments.contains(segment) {
            segment = availableSegments.first ?? .work
        }
    }

    private func content(_ store: AgentHubStore) -> some View {
        VStack(spacing: 0) {
            header(store)
            if let modelEntry {
                modelEntryRow(modelEntry)
            }
            segmentPicker(store)
            ZStack(alignment: .top) {
                segmentContent(store)
                    .id(segment)
                    .transition(.opacity)
            }
            .pageSelectionMotion(segment)
        }
        // 中枢自绘 hero 页头——根段不许再挂系统
        // navigationTitle（电脑格曾自设标题，
        // 一切段页头就漂了）。下钻详情页自行 .visible。
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: segment) { _, newSegment in
            Task { await loadSegment(newSegment, store: store) }
        }
        .sheet(isPresented: $showModelPicker) {
            if let modelEntry {
                // 同组件同数据源（§153/§434）：分组与
                // 当前选择由宿主注入的本会话模型账。
                // §449（第 2 条连带）：隐藏服务商自顶
                // 栏选择面迁入本面——分流/确认/落账整
                // 套随迁（旧「枢纽不改服务商收纳」口
                // 径由用户删顶栏令覆盖），顶栏侧同名
                // 逻辑已整删、全 App 只剩这一处
                let current = modelEntry.current()
                ChatModelPickerView(
                    groups: appState.pickerModelGroups,
                    current: current,
                    recent: appState.recentChatModels(excluding: current),
                    onSelect: modelEntry.onSelect,
                    followsDefault: modelEntry.followsDefault(),
                    followDefault: modelEntry.followDefault,
                    onHideGroup: { group in
                        requestHideProviderGroup(group)
                    }
                )
                .task { await appState.refreshModelCatalog() }
                .overlay(alignment: .top) {
                    if let undo = hideUndo {
                        FloatingToastView(
                            message: L10n.format("已隐藏「%@」", undo.name),
                            actionTitle: "撤销",
                            onAction: {
                                appState.restoreProviderGroup(
                                    key: undo.key
                                )
                                hideUndo = nil
                            },
                            onDismiss: { hideUndo = nil }
                        )
                        .padding(.top, 8)
                    }
                }
                .task(id: hideUndo?.key) {
                    guard hideUndo != nil else { return }
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { hideUndo = nil }
                }
            }
        }
    }

    private func loadSegment(_ segment: HubSegmentID, store: AgentHubStore) async {
        switch segment {
        case .work:
            break // 工作段自持 LedgerStore（段内 .task 驱动）；审批数据由开枢纽时的强制重拉保鲜（见 body .task）
        case .audit:
            break // 审核段读本机账本＋段内 .task 拉配对，无预拉
        case .computer:
            break // 电脑面自带盒桥轮询（面内 .task 驱动）
        case .identity:
            await store.loadIdentityIfNeeded()
        }
    }

    /// 选择模型紧凑胶囊（居中轻胶囊，避免与下方分段条形成两条大胶囊叠罗汉）
    private func modelEntryRow(_ entry: HubModelEntry) -> some View {
        Button {
            showModelPicker = true
        } label: {
            HStack(spacing: OneDayMetrics.spacingXS) {
                Image(systemName: "sparkles")
                    .font(DesignTokens.meta.weight(.medium))
                    .foregroundStyle(DesignTokens.accent)
                Text(entry.currentLabel)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(DesignTokens.settingsText)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(DesignTokens.captionSmall.weight(.semibold))
                    .foregroundStyle(DesignTokens.settingsHint)
            }
            .padding(.horizontal, OneDayMetrics.spacingSM)
            .frame(height: 34)
            .background(DesignTokens.settingsSurface, in: Capsule())
            .frame(minHeight: OneDayMetrics.minTapTarget)
            .contentShape(Capsule())
        }
        .buttonStyle(.odPressable)
        .padding(.top, OneDayMetrics.spacingXS)
        .accessibilityLabel(L10n.format("选择模型，当前 %@", entry.currentLabel))
    }

    // MARK: - 页头（规格 §2）

    /// 分享圆钮（0.36.22）：内容换代为智能体名片——
    /// 名称＋头像＋服务器域名（仅 host），红线不含任
    /// 何凭据（AgentShareCard）；名片图未渲染就绪时
    /// 回落纯文本名片，按钮永不假装。旧 shareText
    /// （含当前模型、无域名）自此退出分享面
    private func shareButton(_ store: AgentHubStore) -> some View {
        Button {
            // 分享图懒生成：点分享时才离屏渲染名片图，渲染失败回落纯文本
            if let rendered = AgentShareItem.make(
                name: store.displayName,
                host: appState.serverShareHost,
                avatarImage: appState.agentAvatarImage
            ) {
                shareSheetPayload = HubShareSheetPayload(
                    items: [rendered.fileURL]
                )
            } else {
                shareSheetPayload = HubShareSheetPayload(
                    items: [AgentShareCardText.make(
                        name: store.displayName,
                        host: appState.serverShareHost
                    )]
                )
            }
        } label: {
            Image(systemName: "square.and.arrow.up")
                .foregroundStyle(DesignTokens.pageText)
                .frame(width: 36, height: 36)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        // 第 83 条（命中域收口）：玻璃盘 36 不变（样
        // 式按标签帧成盘）、命中域在钮外层外扩 44；
        // 负内边距抵消外扩、页头行布局不动
        .frame(
            width: OneDayMetrics.minTapTarget,
            height: OneDayMetrics.minTapTarget
        )
        .contentShape(Rectangle())
        .padding(-(OneDayMetrics.minTapTarget - 36) / 2)
        .accessibilityLabel("分享智能体名片")
    }

    private func header(_ store: AgentHubStore) -> some View {
        // §434（2026-11-24，用户亲点对位 Muse 身
        // 份页大头态）：页头恢复居中 hero——§344 的
        // 横排紧凑行（44 头像＋名/状态同行、总高
        // ≈118）由本节覆盖：头像 avatarHubHero 档
        // 居中（参照工具采样定值）、名居中（字阶
        // .title 28 bold 不动，HIG Title1 用户定版
        // 口径）、状态行居中；纵向节奏承 §222 hero
        // 口径（头像→名 16、名→状态 8）。§344 的
        // 收紧理由（占高过大）让位于用户本轮明确
        // 的整页对位要求，覆盖关系在此登记
        // §449（第 3/6 条）：钮行改与 hero 同带叠放
        // （ZStack 顶对齐）——§344 的独立成行退役：
        // 钮 44 命中帧顶与头像顶同线，钮心在头像心
        // 上方实得 ≈20.5pt（参照量测 ≈22，见 DESIGN
        // §449.3）
        ZStack(alignment: .top) {

            // 身份 hero（§434）：头像居中＋名居中＋
            // 状态行居中（状态语义与派生不动，仍是
            // statusLine 本体：活动优先、连接兜底）
            VStack(spacing: 0) {
                avatarBlock

                Text(store.displayName)
                    // §477：大名 .title(28) → hubHero-
                    // NameSize 令牌档；§500 订正：令牌
                    // 值 32→25（§477 注记的参照量测
                    // ≈32 系误记，实测 ≈25 bold，见
                    // hub-type-measurement-20261124.md）
                    .font(.system(
                        size: OneDayMetrics.hubHeroNameSize,
                        weight: .bold
                    ))
                    .lineLimit(1)
                    .foregroundStyle(DesignTokens.pageText)
                    .padding(.top, OneDayMetrics.spacingM)

                statusLine(store)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, OneDayMetrics.spacingS)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, OneDayMetrics.hubGutter)

            // 圆钮行（✕ 关闭＋分享名片）：0.36.22 起
            // 两模式统一常驻——整页呈现下活动模式同
            // 样需要显式关闭与分享落点（学 Muse 智
            // 能体页）；0.6.0 的「活动模式撤圆钮行」
            // 口径由整页化覆盖。§449 改同带叠放
            // （§344 独立成行退役，见 header 头注）
            HStack {
                // 页头圆钮（L1，用户定案③：照样板形态、
                // 用系统玻璃原生件拼装）
                Button {
                    closeHub()
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(DesignTokens.pageText)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                // 第 83 条（命中域收口）：玻璃盘 36 不
                // 变（样式按标签帧成盘）、命中域在钮外
                // 层外扩 44；负内边距抵消外扩、页头行
                // 布局不动
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
                .padding(-(OneDayMetrics.minTapTarget - 36) / 2)
                .accessibilityLabel("关闭")
                .accessibilityIdentifier("hub.close")

                Spacer()

                shareButton(store)
            }
            .padding(.horizontal, OneDayMetrics.hubGutter)
        }
        .padding(.top, OneDayMetrics.spacingS)
        .padding(.bottom, OneDayMetrics.spacingS)
    }

    /// 状态行（结构归位包，D4-1）：第一语义＝
    /// 当前活动，连接状态降为兜底（无活动时回落
    /// 现行状态词，§449 起不带点）。§344 起自页头
    /// 抽出独立件、搬入身份行名下
    /// §449.9 增补：本轮工具活动短语（AppState.live-
    /// ActivityPhrase，与聊天页头胶囊第二行同源同
    /// 口径）优先于台账活动行——同一活动两面一词
    /// §477（2026-11-24）：第二级「台账标题顶替」
    /// 整级退役——无工具短语时旧派生拿台账进行中
    /// 条目的标题（会话名＋日期）顶上状态行，与参
    /// 照状态语义不符（审计头号差 2 定因）；自此
    /// 活动语义只许 liveActivityPhrase 单源（与
    /// §474 胶囊线同源收口），无短语即回落状态词，
    /// 不许再起第二套状态源
    private func statusLine(_ store: AgentHubStore) -> some View {
        let phrase = appState.capsuleActivityPhrase
        let replying = ["回复中", "正在撰写回复", "正在回复"].contains(phrase ?? "")
        let connection = store.chatConnection
        let pending = store.needsApproval
        let title = replying ? "正在回复" : phrase ?? (pending ? "需要批准" : connection.rawValue)
        let symbol: String = {
            if phrase != nil, let category = appState.liveToolCategory { return category.symbol }
            if replying { return "keyboard" }
            switch title {
            case "需要批准", "等待确认": return "info.circle.fill"
            case "已连接": return "bolt.circle.fill"
            case "连接中", "重连中": return "arrow.triangle.2.circlepath"
            case "已断开": return "wifi.slash"
            case "暂不可用": return "exclamationmark.circle"
            case "演示模式": return "play.circle"
            case "思考中": return "brain"
            case "等待选择": return "list.bullet"
            case "读取本机数据": return "iphone"
            case "整理结果": return "text.badge.checkmark"
            case "停止中": return "stop.circle"
            case "排队中": return "clock"
            default: return phrase == nil ? "antenna.radiowaves.left.and.right" : "sparkles"
            }
        }()
        let waiting = ["需要批准", "等待确认", "等待选择"].contains(title)
        let ended = ["已完成", "已失败", "已停止", "已取消", "已中断"].contains(title)
        return HStack(spacing: OneDayMetrics.spacingXS) {
            Image(systemName: symbol)
                .modifier(ActivityIconMotion(running: phrase != nil && !waiting && !ended, waiting: waiting))
                .foregroundStyle(symbol == "info.circle.fill" ? DesignTokens.accent :
                                    symbol == "bolt.circle.fill" ? DesignTokens.successText : DesignTokens.pageText)
                .accessibilityHidden(true)
            Group {
                if title == "处理中" {
                    ProcessingStatusLabel(title: L10n.string(title))
                } else {
                    Text(L10n.string(title))
                }
            }
            .foregroundStyle(DesignTokens.pageText).lineLimit(1)
        }
        .font(.body)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hub.connectionStatus")
    }

    /// 头像＋编辑角标（L2，用户定案④打包）：头像
    /// 服务端人设的编辑在身份段
    /// 内的人设编辑面（§155 前旧注「跳 ProfilesView」
    /// 是空跳、已销账）。
    /// 0.36.22（枢纽页对齐包，用户新定案覆盖上段徽章
    /// 口径）：头像改读本地档案（AppState 单一出口：
    /// 预置/符号盘/相册自定义图）；徽章两模式统一改
    /// 档案菜单——「更换虚拟形象」「编辑名称」改的是
    /// 本机档案（AgentProfileStore），不是服务器身份；
    /// 身份段仍在段列里、服务端身份编辑口径不变。
    /// §434（hero 化）：头像升 avatarHubHero 档
    /// （§477 复量改 95）；菜单仍整头像承载——点头像
    /// 任意处出菜单（§344 立的口径不变），铅笔角标
    /// 随头像放大为 26pt 圆（字形等比），Palette.
    /// surface 底＋hairline 描边＋浮件档阴影不变
    private var avatarBlock: some View {
        Menu {
            Button {
                showAvatarEditor = true
            } label: {
                Label("更换虚拟形象", systemImage: "person.crop.circle")
            }
            Button {
                showNameEditor = true
            } label: {
                Label("编辑名称", systemImage: "pencil")
            }
        } label: {
            ZStack(alignment: .bottomTrailing) {
                AgentPresenceAvatar(
                    diameter: OneDayMetrics.avatarHubHero,
                    motion: .idle
                )
                    .overlay {
                        Circle().stroke(DesignTokens.pageHint.opacity(0.3), lineWidth: 0.5)
                    }

                ZStack {
                    Circle().fill(DesignTokens.pageBackground)
                    Circle().stroke(DesignTokens.pageHint.opacity(0.3), lineWidth: 0.5)
                    Image(systemName: "pencil")
                        .font(.system(
                            size: FrameworkIcon.badgeGlyphSize + 4,
                            weight: .bold
                        ))
                        .foregroundStyle(DesignTokens.pageText)
                }
                .frame(width: 26, height: 26)
                // §247.3 档 F 浮件档（阴影两档之一）
                .shadow(
                    color: DesignTokens.shadowBase.opacity(
                        ElevationTokens.floatingOpacity
                    ),
                    radius: ElevationTokens.floatingRadius,
                    y: ElevationTokens.floatingY
                )
            }
            .contentShape(Circle())
        }
        .accessibilityLabel("编辑头像与名称")
    }

    // MARK: - 四段分段控件（§222 胶囊条形态对齐）

    /// 分段条形态（§222，用户 2026-11-14 总评「枢纽页
    /// 和人家的 UI 设计差远了」后的全页对齐）：对 Muse
    /// 智能体页量测——整条胶囊高 ≈48、白面＋发丝描边，
    /// 选中段是浅灰填充胶囊（高 ≈36），图标 ≈22。系统
    /// segmented 与基准恰好反相（灰轨 32 高＋白选胶囊）
    /// 且高度/图标钉死不可调，形态对齐只能自绘；旧
    /// 「原生 segmented 先行」定案（0.36.22）由本节覆
    /// 盖。选中填充取 selectionFill——与 OpenMuse 底栏
    /// 激活项同一填充角色（Palette 本源）。段集/顺序/
    /// 图标走注册表输出（§434：HubSegmentRegistry
    /// 裁决的 HubSegmentID 列，形态本体不变）；
    /// 无障碍与旧 Picker 等价：按钮＋段名标签＋选中
    /// trait（UI 布局探针按标签回落查按钮、兼容）。
    /// 条下 Divider 撤除——基准是留白节奏不是线（宪
    /// 法③的分隔几何收口不在此面回潮）
    private func segmentPicker(
        _ store: AgentHubStore
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingXS) {
            ForEach(effectiveSegments(considering: store)) { item in
                let selected = segment == item
                Button {
                    guard segment != item else { return }
                    Haptics.selection()
                    withAnimation(
                        MotionTokens.resolved(
                            MotionTokens.selectionSpring, reduceMotion: reduceMotion
                        )
                    ) {
                        segment = item
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.systemImage)
                            .font(DesignTokens.listRowDetail.weight(selected ? .semibold : .regular))

                    }
                    .foregroundStyle(selected ? DesignTokens.onAccent : DesignTokens.pageHint)
                    .frame(maxWidth: .infinity)
                    .frame(height: OneDayMetrics.hubSegCapsuleHeight)
                    .background {
                        if selected {
                            Capsule()
                                .fill(DesignTokens.accent)
                                .matchedGeometryEffect(id: "hubSegmentPill", in: segmentNamespace)
                        }
                    }
                    .frame(height: OneDayMetrics.minTapTarget)
                    .contentShape(Rectangle())
                    .padding(
                        .vertical,
                        -(OneDayMetrics.minTapTarget
                            - OneDayMetrics.hubSegCapsuleHeight) / 2
                    )
                }
                .buttonStyle(.odPressable)
                .accessibilityLabel(L10n.string(item.title))
                .accessibilityIdentifier("hub.segment.\(item.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, OneDayMetrics.spacingXS)
        .frame(height: OneDayMetrics.hubSegBarHeight)
        .glassEffect(.regular.tint(DesignTokens.pageBackground.opacity(0.65)), in: Capsule())
        .padding(.horizontal, OneDayMetrics.hubGutter)
        .padding(.top, OneDayMetrics.spacingSM)
        .padding(.bottom, OneDayMetrics.spacingSM)
    }

    /// 关页单点（§502）：卡片宿主在场走飞出动画关
    /// 闭、不在场走系统 dismiss——全页两处关页点
    /// （✕／台账下钻）共用，不许各点自判
    private func closeHub() {
        if let onCardClose {
            onCardClose()
        } else {
            dismiss()
        }
    }

    // MARK: - 段内容

    @ViewBuilder
    private func segmentContent(_ store: AgentHubStore) -> some View {
        switch segment {
        case .work:
            // 工作台账（§95）：段自持 LedgerStore，行
            // 下钻打开会话走既有 pendingChatSessionID
            // 通道，与旧活动行同路（下钻即关页）。
            // §217 起本段兼收任务/审批下钻补齐与监测
            // 合成条目；§434 起定时并入本段作「预定
            // 任务」折叠节（段内自理，见 HubLedger-
            // Section），原定时段整段退役
            HubLedgerSection(hubStore: store, onOpenSession: { sessionID in
                appState.router.pendingChatSessionID = sessionID
                closeHub()
            })
        case .audit:
            // 审核段：待确认工具审批＋配对待批＋近期
            // 已决（说明卡不再当唯一内容）；点工具行
            // 跳回对应对话
            HubAuditSection(onOpenSession: { sessionID in
                appState.router.pendingChatSessionID = sessionID
                closeHub()
            })
        case .computer:
            // 电脑段：桌面／文件／终端三页；页头仍
            // 走中枢 hero，不另挂系统标题
            HubBrowserSection()
        case .identity:
            HubIdentitySection(store: store)
        }
    }
}


/// 系统分段控件会自行绘制浅灰轨道和白色选中块。中枢内的小型筛选器共用
/// 与页签相同的强调色，辅助字号时让系统菜单提供完整标题和选中状态。
struct HubChoiceBar<Value: Hashable>: View {
    let label: LocalizedStringKey
    @Binding var selection: Value
    let choices: [(Value, LocalizedStringKey)]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            Picker(label, selection: $selection) {
                ForEach(choices, id: \.0) { value, title in
                    Text(title).tag(value)
                }
            }
            .pickerStyle(.menu)
            .foregroundStyle(DesignTokens.settingsText)
            .tint(DesignTokens.accent)
            .padding(.horizontal, OneDayMetrics.spacingSM)
            .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusThumb))
        } else {
            HStack(spacing: 0) {
                ForEach(choices, id: \.0) { value, title in
                    let selected = selection == value
                    Button {
                        guard !selected else { return }
                        Haptics.selection()
                        selection = value
                    } label: {
                        Text(title)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(selected ? DesignTokens.onAccent : DesignTokens.settingsText)
                            .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget)
                            .background(selected ? DesignTokens.accent : Color.clear, in: Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(OneDayMetrics.spacingXS)
            .background(DesignTokens.settingsSurface, in: Capsule())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(label))
        }
    }
}

/// 分享名片系统分享单载荷（点分享时懒生成，不在进页预渲染）
private struct HubShareSheetPayload: Identifiable {
    let id = UUID()
    let items: [Any]
}

private struct HubShareActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController, context: Context
    ) {}
}

/// （§502 沿革：hubFullPageChrome 随 push 呈现退役——卡片呈现走 fullScreenCover、覆盖层自带全屏 chrome，藏栏修饰不再需要。）
