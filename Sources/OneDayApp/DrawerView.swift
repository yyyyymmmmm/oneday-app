import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 抽屉使用实色面板，名单在底部玻璃控件下滚动。
/// 0.19.0 照 Muse 本体侧边栏重构，
/// 当日两轮口径（用户 2026-11-09 22:26 首令＋22:45
/// 纠正，现行以纠正为准）：
///
/// - 结构：顶部名字头（28 bold）→导航行组（对样板
///   「选项卡」：主线聊天／动态／点子／目标／文件，
///   点行即达并关抽屉）→发丝线→「管理全部对话」一
///   行→发丝线→**「旁聊」区：只列用户本人在 App 里
///   开的旁聊**（平铺、最近时间倒序、无分组字、无
///   每行角标，点行进该会话续聊）。（订正：管理行
///   已于管理收口包补件整行删除——入口挪设置页
///   「全部对话」行，用户 2026-11-13 18:57 拍板；
///   现行结构＝导航行组→发丝线→频道区→旁聊区，
///   抽屉内无任何进全部对话页的路径）
/// - 22:45 纠正的要害：要撤的只是「其他的对话」——
///   Hermes 内部 worker/kanban 会话、验收测试会
///   话、微信/TG 等外部平台通道进来的会话；本人开
///   的旁聊（如「你好」）必须留。过滤落法（实查依
///   据见 OneDayCore.DrawerSideChatFilter 文件注：
///   生产 28 条会话逐条分类在 DESIGN-V4 §46）：抽
///   屉名单本体收敛为**本地线程**（用户在 App 里新
///   建的旁聊恒为本地线程、serverSessionID 恒 nil，
///   服务端名单整类不单独成行即无误伤）；本地线程
///   若关联了服务端会话，其来源再过 Core 过滤一
///   道（kanban/平台源即便被点开导入过也不显示）。
///   撤除面：旧「站内」分区字、「今天」等时间分组
///   字、每行「旁聊」角标、旧「主线」分区头与主线
///   行（导航组「主线聊天」行已覆盖）、契约文案、
///   服务端独立行、已归档区（归档归管理页）。
/// - 服务端会话与本地线程的数据本体（SideChat-
///   Store/AllConversationsStore/ServerSessionRow）
///   不动：管理页全量可用如旧；本面开抽屉只拉一路
///   服务端会话取 source 映射作过滤判定（拉不到时
///   映射为空、本地行恒放行，不因服务端不可达藏
///   掉本人旁聊）。
/// - 底条三件套保留（齿轮圆钮＋搜索胶囊＋新聊圆
///   钮）：搜索＝本地过滤旁聊区（标题＋条目内容，
///   与 0.18.0 抽屉搜索同口径；22:26 首令的「跳管
///   理页聚焦」随 22:45 纠正作废）；下边距固定 4
///   （0.19.0 拆双计，见 drawerBottomBar 注）。
/// - 0.6.1 曾以「与底栏逐项重复」删过同类导航组；
///   0.19.0 用户对着 Muse 样板亲口改令立导航组，
///   新令覆盖旧裁决，此注为据。
/// - 0.36.29（频道规格 §3）：管理行与旁聊区之间插
///   「频道」区（一期只有 Hermes 一行，分类后频道
///   会话 ≥1 才整区显示、空态整区收起）；数据源复
///   用开抽屉既有那一路拉取现算 Core 分类，不新增
///   拉取；频道行不给计数徽标（口径见 drawerChannel-
///   Row 注）。
/// - §198（抽屉包）三题：①频道显行闸改全量同源——
///   计数改读共享全量目录（原 ServerSessionCatalog、
///   第 90 条收尾后归 SessionLedger 本体，与全部
///   对话页频道段同份可见集），0.36.29 的窗
///   口共用口径退役（该闸已于频道扩展一期整体退
///   役，见 sectionGates 注）；
///   ②管理行并入选项卡组作第六行＋新建分区管理面
///   （设置→侧边栏，四区显隐账）；③分割线统一口
///   径 R1–R10（线属边界、挂下行组头、与折叠态无
///   关），结构见 drawerNavList 注、账本见 DESIGN
///   §198。（②订正：管理行已于管理收口包补件整行
///   迁出、显隐账收三区——见文件头结构条订正注）
/// - 2026-11-13（P2 真机判红修复）：旁聊区行源扩
///   一路——AI 经伴生门面在 App 里替用户开的旁聊
///   （R3b 出生证明 oneday-ai-，服务端建、无本地
///   线程）在 0.50.28 只进了全部对话页「我的对话」
///   段（分类 .mine 全仓只有管理页消费），抽屉纯本
///   地线程行源永不显、用户找不到。本版起旁聊区并
///   入 Core DrawerUnadoptedSideChats 现算的未收养
///   行（分类 .mine 且未关联本地线程者，与本地行
///   同区平铺、时间倒序），点行走既有续聊通道导入
///   收养、收养后本地行接管。22:45 纠正口径不变：
///   要撤的仍只是「其他的对话」（worker/kanban/
///   平台源不进本区——它们分类上就不是 .mine）。
/// - 频道扩展一期（2026-11-13）：频道区改恒显清
///   单（Hermes＋Telegram＋微信冻结行，注册表
///   drawerList）——成员内容闸退役、整区只认显隐
///   账；未配对行带状态小字＋chevron（本区唯一带
///   chevron 的行形态），状态来自伴生频道桥回读
///   （ChannelStatusStore），读不到不猜、行尾留空。
/// - 抽屉由 UIKit 宿主承载。身份行固定在顶部，名单占满其余空间；
///   搜索和操作按钮通过名单的底部安全区栏定位。
/// - 结构归位第二批（2026-11-20，用户亲批结构纲
///   要 D0-1/D1-1/D2-1）：名单结构改定为——主线
///   行（独立行、动作沿旧）→「旁聊」分区（升 L1
///   顶点）→「频道」分区（降 L2）→「全部对话」
///   收尾行（全量列表一级入口、经路由旗根级呈
///   现）。旧「选项卡」分区整组退役（四行与底栏
///   同目的地双挂收口，TabView 一处当家）；分区
///   显隐账消费退役（两区恒在场、折叠保留），跨
///   页可见性管理元层级自本面剥离。详见
///   drawerNavList 注
/// - 台账 194（2026-11-21）：用户真机点题后改
///   判——「选项卡」分区恢复（四行回收＋主线行
///   归组）、次序回「选项卡→频道→旁聊」、「全
///   部对话」迁入选项卡组作第六行；显隐账退役
///   不恢复、192 视觉值不动。详见 drawerNavList
///   注⑤
struct DrawerView: View {
    /// 面板宽＝容器量测给（§313：第 78 条 D2 录屏实
    /// 测 0.75×容器宽、无上限，单源 DrawerCard-
    /// Geometry.travel；旧口径 0.79×屏宽/上限 400 作废）
    let width: CGFloat
    /// 当前底栏格（壳层回写，导航行选中垫用）
    let currentTab: ContentView.MainTab
    /// 导航点按 → 切换底栏格（ContentView 注入）
    var onSelectTab: (ContentView.MainTab) -> Void
    /// 关抽屉（壳层执行：弹簧归位＋状态回写）
    var onClose: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 字号档（§157）：会话行在大字体（AX）档改标题/
    /// 时间上下排列，判定只读本环境，不另设开关
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 减透明环境量原供面板底回退裁决读（0.23.0）；
    /// §318 面板底改恒实色后本面再无消费方，声明
    /// 随回退分支一并退役（TransparencyFallback
    /// 本体在 Core 保留、他面仍可用）
    @Query(ChatThreadQueries.recent(limit: 200))
    private var threads: [ChatThread]
    /// 底条搜索词（本地过滤旁聊区，22:45 纠正后恢复
    /// 0.18.0 抽屉搜索口径）
    @State private var drawerQuery = ""
    @State private var ftsHits: [SessionSearchHit] = []
    @State private var isSearchingFTS = false
    @State private var ftsSearchTask: Task<Void, Never>?
    /// 本地旁聊行重命名（长按四件之一，0.18.0 沿革）
    @State private var renamingThread: ChatThread?
    @State private var renameText = ""
    /// 删除二次确认的待删线程（0.50.30：真删不可恢
    /// 复，确认门与管理面 ServerSessionRow 同口径）
    @State private var pendingDeleteThread: ChatThread?
    /// 归档/置顶回写服务端未落定的人话原因（§233：
    /// 本地呈现已恢复原状，原因弹报，与删除同式；
    /// 删除失败原因位已随 §232 乐观删除退役——失
    /// 败走恢复＋提醒，不再有本位）
    @State private var archiveFailureReason: String?
    @State private var pinFailureReason: String?
    /// 页头名字字号（2026-11-22 抽屉量测对齐包 C
    /// 项）：基准 24pt bold 对齐 Muse 量测，经
    /// ScaledMetric 相对 title2 样式缩放——Dynamic
    /// Type 缩放保住、不钉死字号（规格与沿革见
    /// TypeRole.drawerTitle 头注）；本面唯一消费点
    @ScaledMetric(relativeTo: .title2)
    private var drawerNamePointSize: CGFloat = 24
    /// 分区折叠账（§158）：按区持久化（Core
    /// SectionCollapseState 唯一口径，键见
    /// DrawerSectionKey），杀 App 重进保持
    @AppStorage(SectionCollapseStorageKeys.drawerSections)
    private var drawerCollapseData: Data = Data()
    /// 分区显隐账消费已退役（结构归位第二批，
    /// 2026-11-20，纲要 D1-1）：本面不再读 Section-
    /// VisibilityState——跨页可见性管理元层级自导
    /// 航面剥离、两区恒在场。账本本体与设置→侧边
    /// 栏管理面的退役归第一批对接（见本包交卷）

    var body: some View {
        // F2（手感快速项，2026-11-23）：账本派生一趟
        // 算清、同源下传——记录合并、标题字典、合并
        // 行集在本趟各算一次（旧形态：行集与逐行标
        // 题解析各自重跑合并、标题逐行线性扫描，整
        // 趟 O(N²)，审计实测 500 条约 9.9ms）；账本
        // 一变本趟必重算——字典不跨趟存活、不显旧名
        let records = ledgerRecords
        let titles = LedgerProjection.titleByLocalThreadID(
            records
        )
        let rows = makeSideRows(records: records)
        // 固定页头，列表占满剩余高度，短名单与搜索空态的底栏也贴底。
        return VStack(spacing: 0) {
            drawerIdentityRow

            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    if isSearching {
                        drawerSearchList(rows: rows, titles: titles)
                    } else {
                        drawerNavList(rows: rows, titles: titles)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentMargins(
                .bottom, OneDayMetrics.spacingS, for: .scrollContent
            )
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                drawerBottomBar
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        // 面板遮住后方聊天页；底栏玻璃采样的是抽屉自己的名单。
        .background {
            drawerBackdrop
                .ignoresSafeArea(edges: [.top, .bottom])
        }
        .blurScaleAlert(Text(L10n.string("重命名会话")), isPresented: Binding(
            get: { renamingThread != nil },
            set: { if !$0 { renamingThread = nil } }
        )) {
            TextField(L10n.string("会话标题"), text: $renameText)
            Button(L10n.string("取消"), role: .cancel) {
                renamingThread = nil
            }
            Button("保存") {
                commitRenameThread()
            }
        }
        // 删除二次确认（287 件六归一）：全 App 统一
        // 系统 .alert 与统一文案；确认后走真删流（服
        // 务端先行、回查落定才删本地），失败走下方
        // alert 显形
        .confirmAlert(
            isPresented: Binding(
                get: { pendingDeleteThread != nil },
                set: { if !$0 { pendingDeleteThread = nil } }
            ),
            title: L10n.string("删除这个旁聊？"),
            message: L10n.string("这会永久删除聊天及其消息。此操作无法撤销。"),
            actionTitle: L10n.string("删除")
        ) {
            if let thread = pendingDeleteThread {
                pendingDeleteThread = nil
                performDeleteThread(thread)
            }
        }
        .blurScaleAlert(Text(L10n.string("没改成")), isPresented: Binding(
            get: { archiveFailureReason != nil },
            set: { if !$0 { archiveFailureReason = nil } }
        )) {
            Button(L10n.string("好"), role: .cancel) {
                archiveFailureReason = nil
            }
        } message: {
            Text(archiveFailureReason ?? "")
        }
        .blurScaleAlert(Text(L10n.string("没改成")), isPresented: Binding(
            get: { pinFailureReason != nil },
            set: { if !$0 { pinFailureReason = nil } }
        )) {
            Button(L10n.string("好"), role: .cancel) {
                pinFailureReason = nil
            }
        } message: {
            Text(pinFailureReason ?? "")
        }
        // 身份编辑页呈现已随页头改版撤出本面（2026-
        // 11-22 抽屉量测对齐包 B 项）：编辑入口归中
        // 枢身份行档案菜单与设置·身份详情两处既有家
        // （编辑页本体 AgentAvatarEditors 不动）
        // §162 状态呈现收敛：关抽屉（开→关一沿，Core
        // DrawerSearchPolicy 裁决）即复位搜索词——旧
        // 行为词残留到下次打开、入口直接落在上次的
        // 过滤态，与「重开呈默认态」不是一个状态；
        // 收敛后入口状态只许一个（全量名单＋空框）
        .onChange(of: appState.router.drawerPresented) { wasPresented, presented in
            if !presented, DrawerSearchPolicy.shouldResetQuery(
                wasPresented: wasPresented, isPresented: presented
            ) {
                drawerQuery = ""
                ftsHits = []
                ftsSearchTask?.cancel()
            }
        }
        .onChange(of: drawerQuery) { _, newValue in
            scheduleFTSSearch(query: newValue)
        }
        // §365 D2：开抽屉的账本可见段刷新（第 67 条
        // 包一：source/标题改读账本记录列）＋身份重拉
        // 的触发点，自语义翻转拍迁到开落定拍——旧形
        // 态两路在翻转即发、完成发布正落在 0.27s 动
        // 画窗内，名单/页头在滑动途中重渲染（调研
        // D2）；落定后落写与成熟做法「打开零数据工
        // 作、落定才应用」同构。新鲜度口径不变：名
        // 单本体是本地 @Query（开帧即现行数据）、身
        // 份重拉仍每次打开必发（节流在 AppState
        // 内），不许显旧身份不破
        // §370 补：名单一路自此先过账本新鲜度门
        // （60s）——落定触发点不变、只是新鲜时零请
        // 求；身份一路口径不变（自有 30s 节流、不入
        // 本门）
        .onChange(of: appState.router.drawerOpenSettledCount) {
            Task { await loadDrawerDataIfNeeded() }
            // 身份呈现跟随（末写胜包）：抽屉页头就
            // 是名字与头像——每次打开重拉（节流在
            // AppState 内），不许显服务器已改掉的旧
            // 身份
            Task { await appState.refreshIdentitySurfaces() }
        }
        // 0.7.1（裁决 §3.5 S5 预挂载）：壳层在左缘触摸
        // 按下时即挂载本面抢建树——本面出现即补拉一
        // 次作预取（本地名单由 @Query 随挂载自动建
        // 树），语义打开时仍走上方 onChange 的拉取
        .onAppear {
            if !appState.sessionLedger.hasLoaded {
                Task { await loadDrawerDataIfNeeded() }
            }
        }
        // 0.21.0 标题回流触发点补环：App 回前台重拉
        // （切后台期间服务端标题可能已升级；此前注
        // 释自称「开抽屉/回前台」实则只有开抽屉一
        // 路，本版坐实）
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, appState.router.drawerPresented {
                Task { await loadDrawerDataIfNeeded() }
            }
        }
        // 0.21.0：已链接旁聊一轮落地后的刷新令牌
        // （完成即时＋6 秒延迟，见 AppState）——抽屉
        // 挂载期间标题实时跟上，未挂载时下次 onAppear
        // /开抽屉的既有拉取兜底
        .onChange(of: appState.drawerRefreshTick) {
            Task { await loadDrawerData() }
        }
    }

    /// 抽屉底（§318，2026-11-17 用户拍板改实色）：
    /// 恒 DesignTokens.chatBackground 不透明实色（浅
    /// #FCFCFC／深灰 0x141416——2026-12-05 深色
    /// 分层修复后随 chatSurface 单源），全幅盖
    /// 严、零透出——
    /// 0.36.3 thinMaterial 半透定案与减透明回退分
    /// 支一并退役（定案变更出处见 body 背景注）。
    /// 本色即旧实板与回退分支一直用的同档，面板与
    /// 聊天表面同锚
    private var drawerBackdrop: some View {
        DesignTokens.chatBackground
    }

    /// 抽屉数据刷新（第 67 条包一收编）：旧形态本面
    /// 自拉第一页建 source/标题映射（0.19.0/0.20.0）
    /// ＋目录冷补拉一路；自此只触发账本可见段刷新
    /// ——拉取全 App 只剩账本一处发起源，source/标
    /// 题改读记录列（全量名单、不再限第一页窗口）
    private func loadDrawerData() async {
        await appState.sessionLedger.refreshVisible(
            appState: appState, localThreads: threads
        )
    }

    /// 读触发路（§370）：落定/回前台/预挂载先过账
    /// 本新鲜度门——TTL 内重复打开零请求、新鲜时
    /// 直接用已载名单；强制路（刷新令牌、行操作
    /// onChanged）仍走上方 loadDrawerData 直拉
    private func loadDrawerDataIfNeeded() async {
        await appState.sessionLedger.refreshVisibleIfNeeded(
            appState: appState, localThreads: threads
        )
    }

    /// 旁聊行显示名（0.20.0 第三条口径不变、数据源
    /// 换账本）：记录标题列即 DrawerThreadTitle 解
    /// 析结果（手改名＞服务端 AI 标题＞本地派生快
    /// 照，合并时以全量名单算）；记录缺失（线程未
    /// 注入本轮合并）回落本地标题
    private func drawerDisplayTitle(for thread: ChatThread) -> String {
        // F2（手感快速项，2026-11-23）：标题解析改字
        // 典直达——旧形态逐行 first(where:) 线性扫
        // 描记录表（名单派生 O(N²) 本体）；现一趟建
        // 字典（LedgerProjection.titleByLocal-
        // ThreadID、首个命中优先）＋O(1) 查，语义逐
        // 字不变（记录缺失回落本地标题）。本式只剩
        // 动作路径（改名预填／删除执行）调用，手势
        // 频次、现建一趟与旧单次调用同级
        LedgerProjection.titleByLocalThreadID(ledgerRecords)[
            thread.id
        ] ?? thread.title
    }

    /// 呈现路径版（F2）：字典由 body 一趟建成下传
    /// （见 body 头注），行渲染只查不建
    private func drawerDisplayTitle(
        for thread: ChatThread,
        titles: [UUID: String]
    ) -> String {
        titles[thread.id] ?? thread.title
    }

    /// 页头（§157 第一批①立、2026-11-22 抽屉量测
    /// 对齐包 B/C 项改版）：只留名字大标题——去头
    /// 像 44 与铅笔钮，与 Muse 抽屉图 1/2 同形态
    /// （用户 2026-11-21 亲定的抽屉三差①在本包落
    /// 地）；名字字号按 C 项落 24 基准可缩放（见
    /// drawerNamePointSize 注）。身份编辑入口不丢
    /// 失：中枢身份行档案菜单（AgentHubView，同两
    /// 项：更换虚拟形象/编辑名称）与设置·身份详情
    /// （IdentityDetailView）两处既有家都在，编辑
    /// 页本体（AgentAvatarEditors）三处共用、本包
    /// 不动；本面旧 Menu＋两张 sheet 呈现随改版退
    /// 役。名字读 AppState 单一出口（档案覆盖→
    /// soul 名），与全 App 露脸面同源。
    /// 栏高算式：顶 spacingSM 12＋题行高（24 bold
    /// 行高 29）＋底 spacingS 8＝49——顶注册栏高自
    /// 此 49（旧身份行形态 56 的恒等沿革见 body
    /// D3 订正注）；名字墨顶距安全区顶实算 ≈15.4
    /// （12＋(29−22)/2），对 Muse 量测 13.7 差
    /// +1.7、在 ±2 归一线内
    private var drawerIdentityRow: some View {
        Text(appState.agentDisplayName)
            .font(.system(size: drawerNamePointSize, weight: .bold))
            .foregroundStyle(DesignTokens.primaryText)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, OneDayMetrics.drawerInset)
            .padding(.top, OneDayMetrics.spacingSM)
            .padding(.bottom, OneDayMetrics.spacingS)
    }

    // MARK: - 导航主体（0.19.0）

    /// 导航组＋旁聊区：对 Muse 样板的结构——导航
    /// 五行管导航，其下发丝线＋「旁聊」区（本人旁
    /// 聊平铺，见旁聊区注）；（0.19.0 曾有「管理全
    /// 部对话」一行夹在导航组与旁聊区之间，§198 并
    /// 入选项卡组作第六行；已于管理收口包补件整行
    /// 迁出——入口挪设置页「全部对话」行，用户
    /// 2026-11-13 18:57 拍板，本面不再有进全部对
    /// 话页的路径）
    /// 名单结构（结构归位第二批，2026-11-20，纲要
    /// D0-1/D1-1/D2-1）：自上而下＝主线行→「旁聊」
    /// 分区（会话列表，本面顶点）→「频道」分区→
    /// 「全部对话」收尾行。逐项口径：
    /// ①旧「选项卡」分区整组退役——动态／点子／目
    /// 标／资源库四行与前景 TabView 同目的地双挂
    /// （D0-1、原则 2），收口后五个格只在底栏一处
    /// 当家。其中「主线聊天」行语义不是切格而是回
    /// 主线线程（底栏格不承担回主线语义，见主线行
    /// 注），故以独立行形态留在名单顶部、动作与旧
    /// 行一字不变，不随组退役。
    /// ②分区次序对调：旁聊（会话列表）升 L1 顶点、
    /// 频道降 L2（纲要抽屉目标树）；旧序「频道插在
    /// 选项卡与旁聊之间」随选项卡组退役一并作废。
    /// ③分区显隐账退役：本面不再读 SectionVisibi-
    /// lityState、sectionGates 合成整件退役——两区
    /// 恒在场（频道恒显清单、旁聊空时留弱字行），
    /// 「配置我自己」的跨页可见性管理元层级自导航
    /// 面剥离（D1-1、原则 2 的管理面收口）；折叠账
    /// 保留（纲要明定折叠保留）。设置→侧边栏管理
    /// 面与 Core 显隐账本体的退役归第一批对接（见
    /// 本包交卷对接点），本面先断消费。
    /// ④分割线沿 R1–R10 旧口径：线恒挂下行分区组
    /// 头上方、与折叠态无关（R2/R6）；首行（主线
    /// 行）无顶线（R8）；「全部对话」收尾行上方挂
    /// 线与分区边界同式；不渲染的区连线退场（R7）
    /// 在本面已无适用对象（两区恒在场）
    /// ⑤台账 194（2026-11-21 用户 08:15 真机点题
    /// 「顺序不对、点子/动态/目标/资源库不见了、
    /// 全部对话/主聊没有归类」＋同日 00:39「抽屉
    /// 学 Muse 样板全部、含布局」令）：①的整组
    /// 退役与②的次序对调就此改判——「选项卡」分
    /// 区恢复（组头＋主线聊天／动态／点子／目标／
    /// 资源库四行，行本体逐字回收退役前装配），
    /// 次序回旧序「选项卡→频道→旁聊」（与样板同
    /// 序）；「全部对话」收尾行迁入选项卡组作第
    /// 六行归类（D2-1 一级入口语义与路由旗动作不
    /// 变、只迁装配位置，§198 第六行先例同位）。
    /// ③显隐账退役不恢复（三区恒在场、折叠账保
    /// 留）；④分割线口径不变、线随次序改挂频道／
    /// 旁聊组头上方。192 视觉量测值全保留、本条
    /// 只动内容装配；装配回归钉见 DrawerIAAssem-
    /// blyUITests（UI 测试——进程内单测环境 AX 树
    /// 不填充、本仓已有实证）
    private func drawerNavList(
        rows: [DrawerSideRow], titles: [UUID: String]
    ) -> some View {
        // 大厂标准懒加载：仅实例化首屏可见行，消除侧边栏打开首帧 O(N) 建树卡顿
        LazyVStack(alignment: .leading, spacing: 0) {
            drawerTabSection
            // 频道区已迁设置「消息通道」——抽屉只留
            // 会话切换（选项卡 → 旁聊）
            drawerDivider
                .padding(.top, OneDayMetrics.spacingS)
            drawerSideSection(rows: rows, titles: titles)
            Color.clear
                .frame(height: OneDayMetrics.spacingL)
        }
        .padding(.top, OneDayMetrics.spacingS)
    }

    /// 「选项卡」分区（台账 194 恢复）：组头＋五行
    /// ——主线聊天／动态／点子／目标／资源库。四导
    /// 航行与主线行本体逐字沿退役前装配
    /// （fc93ea8^ 回收，动作与选中政策一字未改）。
    /// 2026-12-05 清理线（用户改判）：第六行「全
    /// 部对话」整行撤下——侧栏不再展示全量会话列
    /// 表入口，收口到设置页「全部对话」行独占
    /// （SettingsCatalog serverSessions 条目深链直
    /// 达全部对话页本体）；本组自此五行。
    /// 折叠走既有折叠账 navigation 键、组头走
    /// drawerCollapsibleHeader 既有口径（192 视觉值
    /// 随件自带：stateText 尾件＋块高 36＋样板头墨）
    @ViewBuilder
    private var drawerTabSection: some View {
        drawerCollapsibleHeader(L10n.string("选项卡"), key: DrawerSectionKey.navigation
        )
        drawerCollapsibleContent(
            collapsed: drawerSectionCollapsed(
                DrawerSectionKey.navigation
            )
        ) {
            drawerMainThreadRow
            drawerNavRow(
                symbol: TabBarSymbols.feed.normal,
                title: L10n.string("动态"),
                selected: drawerSelection == .surface(.feed)
            ) {
                onClose()
                onSelectTab(.feed)
            }
            drawerNavRow(
                symbol: TabBarSymbols.ideas.normal,
                title: L10n.string("点子"),
                selected: drawerSelection == .surface(.ideas)
            ) {
                onClose()
                onSelectTab(.ideas)
            }
            drawerNavRow(
                symbol: TabBarSymbols.goals.normal,
                title: L10n.string("目标"),
                selected: drawerSelection == .surface(.goals)
            ) {
                onClose()
                onSelectTab(.goals)
            }
            drawerNavRow(
                symbol: TabBarSymbols.files.normal,
                title: L10n.string("资源库"),
                selected: drawerSelection == .surface(.files)
            ) {
                onClose()
                onSelectTab(.files)
            }
        }
    }

    /// 主线行（旧「选项卡」组首行；第二批随组退役
    /// 迁出作独立行、台账 194 随组恢复归组，动作沿
    /// 革见旧行注）：本行是显式回主线的唯一入口——经线
    /// 程选择通道直切钦定主线（ChatView 消费切换、
    /// 并经落点记忆落盘）；底部页签本身不承担回主
    /// 线语义（点页签回上次对话，见 ChatLanding-
    /// Resolution）。钦定尚未落定时只切页签，
    /// ChatView 落点解析会以主线兜底
    private var drawerMainThreadRow: some View {
        let mainID = appState.sessionLedger.mainThreadID
        let isSelected = drawerSelection == .main
        let isRunning = mainID.map { appState.isThreadRunning($0) } ?? false
        let hasUnread = !isSelected && (mainID.map { appState.isThreadUnread($0) } ?? false)
        return drawerNavRow(
            symbol: TabBarSymbols.chat.normal,
            title: L10n.string("主线聊天"),
            // 0.36.7：本行在单一政策里是主线会话的
            // 代表行——只有「正在看主线」时带胶囊，
            // 不再是「人在聊天表面」的指示（§10.2）
            selected: isSelected,
            isRunning: isRunning,
            hasUnread: hasUnread
        ) {
            // 台账 147：延迟导航待办在位时整下忽
            // 略（OB 连点口径——关抽屉途中第二下
            // 点按不重复跳页、首个待办为准）
            guard !appState.router.hasPendingDrawerNavigation
            else { return }
            onClose()
            if let mainID {
                appState.markThreadRead(mainID)
                appState.router.stageDrawerThreadSelection(mainID)
            } else {
                onSelectTab(.chat)
            }
            // 0.36.7（§10.3 置位纪律）：导航动作显
            // 式写当前对象引用，胶囊随点按即归主线
            // 0.36.29：回主线即离频道出处（§10.3
            // 置位点清零），防残留出处把后续同步带
            // 回 .channel
            appState.router.channelViewingOrigin = nil
            appState.router.currentDrawerObject = .main
        }
    }

    // MARK: - 频道区（0.36.29，频道规格 §3）

    /// 分区渲染合成（§198）已退役（结构归位第二
    /// 批，2026-11-20，纲要 D1-1）：显隐账是合成的
    /// 唯一输入、账退役则合成无物可合——两区恒在
    /// 场，呈现不再经任何闸。Core DrawerSection-
    /// Gates 与 SectionVisibilityState 本体随设
    /// 置→侧边栏管理面一并归第一批对接退役，本面
    /// 只断消费、不动 Core

    // MARK: - 旁聊区（0.19.0 返工，22:45 纠正口径）

    /// 旁聊区：单个「旁聊」分区头＋平铺行（合并行集
    /// sideRows 活动时间倒序即呈现序——本地线程行与
    /// 未收养服务端行同区平铺，不分组、不置顶分段）；
    /// 空时只留一行弱字提示（不整区消失——让用户知
    /// 道新建入口在哪）
    @ViewBuilder
    private func drawerSideSection(
        rows: [DrawerSideRow], titles: [UUID: String]
    ) -> some View {
        drawerCollapsibleHeader(L10n.string("旁聊"), key: DrawerSectionKey.sideChats)
        drawerCollapsibleContent(
            collapsed: drawerSectionCollapsed(DrawerSectionKey.sideChats)
        ) {
        if rows.isEmpty {
            Text("还没有旁聊")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, OneDayMetrics.drawerInset)
                .padding(.bottom, OneDayMetrics.spacingS)
        } else {
            let grouped = groupSideRowsByTime(rows)
            ForEach(grouped, id: \.bucket) { group in
                Text(group.bucket.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, OneDayMetrics.drawerInset)
                    .padding(.top, OneDayMetrics.spacingS)
                    .padding(.bottom, OneDayMetrics.spacingMicro)
                ForEach(group.rows) { row in
                    drawerSideRowView(row, titles: titles)
                }
            }
        }
        }
    }

    private enum SideTimeBucket: Int, CaseIterable {
        case today = 0
        case last7Days = 1
        case earlier = 2

        var title: String {
            switch self {
            case .today: return L10n.string("今天")
            case .last7Days: return L10n.string("近 7 天")
            case .earlier: return L10n.string("更早")
            }
        }
    }

    private func groupSideRowsByTime(
        _ rows: [DrawerSideRow]
    ) -> [(bucket: SideTimeBucket, rows: [DrawerSideRow])] {
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
        var buckets: [SideTimeBucket: [DrawerSideRow]] = [:]
        for row in rows {
            let date = row.activityAt
            let bucket: SideTimeBucket
            if date >= startOfToday {
                bucket = .today
            } else if date >= sevenDaysAgo {
                bucket = .last7Days
            } else {
                bucket = .earlier
            }
            buckets[bucket, default: []].append(row)
        }
        return SideTimeBucket.allCases.compactMap { bucket in
            guard let items = buckets[bucket], !items.isEmpty else { return nil }
            return (bucket, items)
        }
    }

    /// 搜索态名单：只显命中的旁聊行（导航组与管理行
    /// 隐藏，与 0.18.0 抽屉搜索同行为）；无命中给弱
    /// 字一行，不留空白屏
    @ViewBuilder
    private func drawerSearchList(
        rows: [DrawerSideRow], titles: [UUID: String]
    ) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            // §158：搜索态头走同一折叠件但状态被呈现
            // 层强制为展开（搜到一半不许被折叠挡住）；
            // 点它切换的是同一本账（旁聊区键）
            CollapsibleSectionHeader(
                title: L10n.string("旁聊"),
                isCollapsed: false,
                titleFont: .sectionLabel,
                // 2026-11-21 样板对齐包：与常态分区头
                // 同形态（stateText＋块高 36＋样板头
                // 墨，见 drawerCollapsibleHeader 注）；
                // 搜索态恒展开、尾件自然留空
                trailingStyle: .stateText,
                minHeight: 36,
                onToggle: {
                    toggleDrawerSection(DrawerSectionKey.sideChats)
                }
            )
            .foregroundStyle(DesignTokens.secondaryText)
            .padding(.horizontal, OneDayMetrics.drawerInset)
            if rows.isEmpty {
                Text("没有匹配的旁聊")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, OneDayMetrics.drawerInset)
                    .padding(.bottom, OneDayMetrics.spacingS)
            } else {
                ForEach(rows) { row in
                    drawerSideRowView(row, titles: titles)
                }
            }
            drawerFTSSearchSection
            Color.clear
                .frame(height: OneDayMetrics.spacingL)
        }
        .padding(.top, OneDayMetrics.spacingS)
    }

    @ViewBuilder
    private var drawerFTSSearchSection: some View {
        let needle = DrawerSearchPolicy.normalizedQuery(drawerQuery)
        if !needle.isEmpty {
            drawerDivider
                .padding(.top, OneDayMetrics.spacingS)
            HStack(spacing: 6) {
                Text("FTS5 全文跨会话检索")
                    .font(.sectionLabel)
                    .foregroundStyle(DesignTokens.secondaryText)
                Spacer()
                if isSearchingFTS {
                    ProgressView().controlSize(.mini)
                } else if !ftsHits.isEmpty {
                    Text("\(ftsHits.count) 条命中")
                        .font(.caption2)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .padding(.horizontal, OneDayMetrics.drawerInset)
            .padding(.top, OneDayMetrics.spacingSM)
            .padding(.bottom, OneDayMetrics.spacingXS)

            if ftsHits.isEmpty && !isSearchingFTS {
                Text("云端全文索引暂无更多匹配轮次")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .padding(.horizontal, OneDayMetrics.drawerInset)
                    .padding(.bottom, OneDayMetrics.spacingS)
            } else {
                ForEach(ftsHits) { hit in
                    Button {
                        appState.router.pendingChatSessionID = hit.sessionID
                        onClose()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Image(systemName: "text.magnifyingglass")
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.accent)
                                Text(hit.title?.isEmpty == false ? (hit.title ?? L10n.string("历史会话")) : L10n.string("历史会话"))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(DesignTokens.primaryText)
                                    .lineLimit(1)
                                Spacer()
                                if let count = hit.messageCount {
                                    Text("\(count) 轮")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                            }
                            if let rawSnippet = hit.snippet ?? hit.preview, !rawSnippet.isEmpty {
                                Text(highlightedFTSSnippet(rawSnippet, query: needle))
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.horizontal, OneDayMetrics.spacingSM)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.odPressable)
                    .padding(.horizontal, OneDayMetrics.spacingS)
                }
            }
        }
    }

    private func scheduleFTSSearch(query: String) {
        ftsSearchTask?.cancel()
        let trimmed = DrawerSearchPolicy.normalizedQuery(query)
        guard trimmed.count >= 2 else {
            ftsHits = []
            isSearchingFTS = false
            return
        }
        ftsSearchTask = Task {
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            await MainActor.run { isSearchingFTS = true }
            let results = (try? await appState.performAdmin { client, config in
                try await client.searchSessions(config: config, query: trimmed, limit: 15)
            }) ?? []
            guard !Task.isCancelled else { return }
            await MainActor.run {
                ftsHits = results
                isSearchingFTS = false
            }
        }
    }

    private func highlightedFTSSnippet(_ text: String, query: String) -> AttributedString {
        var attributed = AttributedString(text.replacingOccurrences(of: "\n", with: " "))
        guard !query.isEmpty else { return attributed }
        var searchRange = attributed.startIndex..<attributed.endIndex
        while let range = attributed[searchRange].range(of: query, options: .caseInsensitive) {
            attributed[range].foregroundColor = DesignTokens.accent
            attributed[range].font = .caption.weight(.semibold)
            searchRange = range.upperBound..<attributed.endIndex
        }
        return attributed
    }

    /// 搜索态判定（§162 下沉 Core DrawerSearchPolicy
    /// 单一裁决，口径与 0.18.0 沿革一字不变：修剪后
    /// 非空）
    private var isSearching: Bool {
        DrawerSearchPolicy.isSearching(query: drawerQuery)
    }

    /// 抽屉单一选择（0.36.7，频道规格 §10）：全抽屉
    /// 胶囊只许出自 Core 单一政策——当前表面（壳层
    /// 回写的 currentTab）＋当前对象引用（AppState，
    /// 导航动作与 ChatView 同步置位）两入参，任何行
    /// 不得再私读页签/线程 id 自画胶囊（旧双源即双
    /// 胶囊同框的 bug 本体）。落点派生在 ChatView 同
    /// 步点已完成（引用恒新），此处 landing 传 nil
    private var drawerSelection: DrawerSelection<ContentView.MainTab> {
        DrawerSelectionPolicy.resolve(
            currentTab: currentTab,
            chatTab: .chat,
            currentObject: appState.router.currentDrawerObject,
            landingThreadID: nil,
            mainThreadID: appState.sessionLedger.mainThreadID
        )
    }

    /// 账本合并名单（第 67 条包一）：本面名单的唯
    /// 一输入——@Query 本地线程注入账本、与账本服
    /// 务端段现场合并；行集/排序/标题全读记录列，
    /// 本面不再自拉名单、不再自算行集
    private var ledgerRecords: [SessionRecord] {
        appState.sessionLedger.records(
            appState: appState, localThreads: threads
        )
    }

    private var threadsByID: [UUID: ChatThread] {
        Dictionary(
            uniqueKeysWithValues: threads.map { ($0.id, $0) }
        )
    }

    /// 旁聊区合并行集（账本投影＋本面搜索）：行集
    /// 与合并排序走 LedgerProjection.drawerSideRows
    /// （本地行＋未收养行同区平铺、活动时间倒序）；
    /// 搜索沿旧口径（0.18.0/§162）——本地行按记录
    /// 标题（＝显示名）或任一条目内容、未收养行按
    /// 服务端标题管线（resolvedTitle、素材传 nil
    /// 与旧行同式），不区分大小写
    private func makeSideRows(
        records: [SessionRecord]
    ) -> [DrawerSideRow] {
        let query = DrawerSearchPolicy.normalizedQuery(
            drawerQuery
        )
        let threadMap = threadsByID
        var rows: [DrawerSideRow] = []
        for record in LedgerProjection.drawerSideRows(
            records
        ) {
            if let threadID = record.localThreadID,
               let thread = threadMap[threadID] {
                if !query.isEmpty {
                    let hit = record.title
                        .localizedCaseInsensitiveContains(query)
                        || thread.entries.contains {
                            $0.content
                                .localizedCaseInsensitiveContains(
                                    query
                                )
                        }
                    guard hit else { continue }
                }
                rows.append(.thread(
                    thread,
                    activityAt: record.activityAt ?? thread.updatedAt,
                    isMissingFromServerList: record
                        .isMissingFromServerList))
            } else if let session = record.session {
                if !query.isEmpty {
                    guard session.resolvedTitle(
                        firstUserMessage: nil
                    ).localizedCaseInsensitiveContains(query)
                    else { continue }
                }
                rows.append(.unadopted(session, activityAt: record.activityAt ?? .distantPast))
            }
        }
        return rows
    }


    /// 旁聊区行型（本地线程行／未收养服务端行）：
    /// 两路行源合并呈现的统一行标识（id 带来源前缀
    /// 防撞），版式与点达各走自家分支（见 sideRows
    /// 与 drawerUnadoptedSideRow）
    private enum DrawerSideRow: Identifiable {
        case thread(
            ChatThread, activityAt: Date,
            isMissingFromServerList: Bool)
        case unadopted(ServerSession, activityAt: Date)

        var id: String {
            switch self {
            case .thread(let thread, _, _):
                return "local-\(thread.id.uuidString)"
            case .unadopted(let session, _):
                return "server-\(session.id)"
            }
        }

        var activityAt: Date {
            switch self {
            case .thread(_, let date, _), .unadopted(_, let date):
                return date
            }
        }
    }

    /// 合并行分发：本地行走既有整行（含长按四件），
    /// 未收养行走服务端行（点达收养）
    @ViewBuilder
    private func drawerSideRowView(
        _ row: DrawerSideRow, titles: [UUID: String]
    ) -> some View {
        switch row {
        case .thread(let thread, _, let isMissing):
            drawerSideThreadRow(
                thread, titles: titles,
                isMissingFromServerList: isMissing)
        case .unadopted(let session, _):
            drawerUnadoptedSideRow(session)
        }
    }

    /// 未收养旁聊行（2026-11-13 P2 修复）：与本地行
    /// 同式（标题单件、行高与内距同档；行尾紧凑时
    /// 间已于 2026-11-22 抽屉量测对齐包随本地行同
    /// 批删除）；标题走服务端标题管线（resolved-
    /// Title——AI 给的名字如「爱的定义」直达）。无当前位胶
    /// 囊（当前线程恒为本地线程）；点行＝走既有续聊通道点
    /// 达（pendingChatSessionID 置位，与回响卡/管
    /// 理页/频道页同一路）：ContentView 切聊天格、
    /// ChatView 导入建本地线程即收养——收养后本行
    /// 现算自动消失、由本地行接管（全功能）
    private func drawerUnadoptedSideRow(
        _ session: ServerSession
    ) -> some View {
        ServerSessionRow(
            session: session,
            title: session.resolvedTitle(firstUserMessage: nil),
            onOpen: {
                appState.router.pendingChatSessionID = session.id
                onClose()
            },
            onChanged: { Task { await loadDrawerData() } },
            onDeleteRequested: { session in
                // §232 乐观删除（组版收口）：确认即协
                // 调器起手——目录摘行同拍消失、后台删，
                // 落定物理收口与最终失败恢复＋提醒由
                // 协调器统一走（本行原接的 §223 落定
                // onDeleted 收口钩已随乐观时序退役）
                appState.sessionDeletions.begin(
                    sessionID: session.id,
                    title: session.resolvedTitle(
                        firstUserMessage: nil
                    ),
                    appState: appState,
                    modelContext: modelContext
                )
            },
            deleteMenuTitle: "删除会话"
        ) {
            // 2026-11-22 抽屉量测对齐包：行尾时间删
            // ——与本地行同口径只留标题（用户亲令、
            // 对 Muse 旁聊行只有标题的形态）；旧
            // trailing 时间组与 AX 档上下排列分支随
            // 之退役（标题单件无需分档排向）
            Text(
                session.resolvedTitle(firstUserMessage: nil)
            )
            .font(.drawerRowTitle)
            .foregroundStyle(DesignTokens.primaryText)
            .a11yLineLimit(1, ax: 2)
            .padding(.horizontal, OneDayMetrics.spacingSM)
            .frame(
                maxWidth: .infinity,
                minHeight: OneDayMetrics.drawerRowHeight,
                alignment: .leading
            )
            .contentShape(Rectangle())
        }
        .padding(.horizontal, OneDayMetrics.spacingS)
        .accessibilityIdentifier("drawer.row.side.server.\(session.id)")
    }

    /// 旁聊行（0.17.0 单行形态沿用、0.19.0 返工去角
    /// 标）：标题＋当前位浅灰垫（行尾小字时间已于
    /// 2026-11-22 抽屉量测对齐包整段删除、只剩置
    /// 顶钉，见 label 内注）；点按
    /// 经 drawerThreadSelection 请 ChatView 切换并关
    /// 抽屉（0.4.5 通道化沿革）；长按四件与 0.18.0
    /// 本地行同序（重命名/置顶/归档/删除）——置顶只
    /// 落数据（isPinned），抽屉呈现恒时间序（22:45
    /// 平铺口径），置顶的呈现归管理页等其他面
    /// §157③④：置顶呈现口径变更——抽屉行内补图钉标
    /// 记（排序仍恒时间序、不学管理页的置顶分段）；
    /// 时间改紧凑口径、选中改字重＋浅灰底统一规则、
    /// AX 档标题/时间上下排列，逐项见 label 内注
    /// （时间呈现已于 2026-11-22 整段退役、AX 排
    /// 列随之只剩标题与置顶钉两件，见 label 内注）
    private func drawerSideThreadRow(
        _ thread: ChatThread, titles: [UUID: String],
        isMissingFromServerList: Bool = false
    ) -> some View {
        // 0.36.7：当前位只认单一政策（§10.2）——正在
        // 看这条旁聊时胶囊只归本行、主线聊天行无胶囊
        let isCurrent = drawerSelection == .side(thread.id)
        let isRunning = appState.isThreadRunning(thread.id)
        let hasUnread = !isCurrent && appState.isThreadUnread(thread.id)
        return Button {
            // 台账 147：延迟导航待办在位时整下忽略
            // （OB 连点口径）；切换改经延迟置位口，
            // 关到近闭合才跳页（对象引用仍即时写——
            // 胶囊是抽屉内呈现、随点按即归位）
            guard !appState.router.hasPendingDrawerNavigation
            else { return }
            appState.markThreadRead(thread.id)
            appState.router.stageDrawerThreadSelection(thread.id)
            // 0.36.7（§10.3 置位纪律）：导航动作显式
            // 写当前对象引用
            // 0.36.29（§10.4-⑤）：从旁聊区进入即离频
            // 道出处——哪怕进的是刚从频道收养的同一
            // 条线程，胶囊也随入口归旁聊行，出处必须
            // 在此清零（否则 ChatView 同步会按残留出
            // 处又把引用派生回 .channel）
            appState.router.channelViewingOrigin = nil
            appState.router.currentDrawerObject = .side(thread.id)
            onClose()
        } label: {
            // §157③④：标题与行尾两件先成件、再按字号
            // 档排向——常态横排（标题抢宽、行尾靠右）；
            // AX 大字体档上下排列（标题在上、行尾在其
            // 下左对齐），不再横向互挤
            let title = Text(
                drawerDisplayTitle(for: thread, titles: titles)
            )
                // 0.20.0 字阶：旁聊行题 20 常规（图
                // 中同为 20pt 级、重于导航行半粗一
                // 档之差）；标题走 drawerDisplayTitle
                // 解析（第三条 AI 标题回流）
                // 0.23.0：落字阶角色 rowTitleL（title3，
                // 默认 20 等值，审计 G2/D1）
                // 0.24.0：角色改 Body 17 regular（HIG
                // 落档，见 §51）——本行随角色变
                // §157③：改落抽屉局部角色——常态
                // drawerRowTitle（Body regular、基值与
                // rowTitleL 逐点相同）、当前行 drawer-
                // RowTitleCurrent（semibold）＋浅灰底，
                // 与导航/频道同一套选中规则
                .font(
                    isCurrent
                        ? .drawerRowTitleCurrent
                        : .drawerRowTitle
                )
                .foregroundStyle(DesignTokens.primaryText)
                // 0.43.0（A11Y-D3）：AX 档放宽行数
                .a11yLineLimit(1, ax: 2)
            let trailing = HStack(
                spacing: OneDayMetrics.rowInnerGap
            ) {
                // 内核0期保数据闸：名单外本地会话只标
                // 待核验、照常展示点开，永不因名单被删
                if isMissingFromServerList {
                    Text(L10n.string("待核验"))
                        .font(.caption2)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                // §157④：置顶行给小图钉标——旧口径置
                // 顶只落数据、抽屉呈现无任何标记，用
                // 户在此面无从分辨；本批只补呈现（排
                // 序恒时间序与长按四件本体不动）
                if thread.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(
                            size: FrameworkIcon.badgeGlyphSize,
                            weight: .semibold
                        ))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .accessibilityHidden(true)
                }
                if isRunning {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(DesignTokens.accent)
                        .accessibilityHidden(true)
                } else if hasUnread {
                    Circle()
                        .fill(DesignTokens.accent)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                // 2026-11-22 抽屉量测对齐包：行尾时间
                // 整段删除（用户亲令「对话边没有时
                // 间」、对 Muse 旁聊行只有标题的形
                // 态）——trailing 自此只剩置顶钉一件；
                // compactTimeText 本体不动（服务端副
                // 题等他面同源消费）、排序恒时间序不
                // 变。旧时间呈现沿革（§157④紧凑口径/
                // meta 角色/inkSecondary 对比改档）随
                // 本段退役
            }
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(
                        alignment: .leading,
                        spacing: OneDayMetrics.spacingMicro
                    ) {
                        title
                        trailing
                    }
                } else {
                    HStack(spacing: OneDayMetrics.rowInnerGap) {
                        title
                        Spacer(minLength: OneDayMetrics.spacingS)
                        trailing
                    }
                }
            }
            // §157③：内外边距与导航行对齐（内 spacingSM
            // ／外 spacingS）——选中胶囊左右边界与导航/
            // 频道行同为 8 线、形状同为全圆角 Capsule
            // （2026-11-21 样板对齐包改，见频道行注）；
            // 标题起点仍恒 20（8＋12）不变
            .padding(.horizontal, OneDayMetrics.spacingSM)
            .frame(
                maxWidth: .infinity,
                minHeight: OneDayMetrics.drawerRowHeight,
                alignment: .leading
            )
            .background {
                if isCurrent {
                    // 2026-11-21 样板对齐包：选中垫改全
                    // 圆角 Capsule（口径见频道行注）
                    DesignTokens.selectionSurface
                        .clipShape(Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
        // §157④：图钉是纯视觉标记——置顶状态经 acces-
        // sibilityValue 补播报（标题的内容自读不受
        // 影响）；未置顶行值为空、不出声
        .accessibilityValue(
            [
                thread.isPinned ? L10n.string("已置顶") : nil,
                isMissingFromServerList ? L10n.string("待核验") : nil,
                isRunning ? L10n.string("正在生成") : (hasUnread ? L10n.string("有未读回复") : nil)
            ]
            .compactMap { $0 }
            .joined(separator: "，")
        )
        .drawerRowContextMenu {
            Button {
                beginRenameThread(thread)
            } label: {
                Label(L10n.string("重命名"), systemImage: "pencil")
            }
            Button {
                togglePinThread(thread)
            } label: {
                Label(
                    thread.isPinned ? L10n.string("取消置顶") : L10n.string("置顶"),
                    systemImage: thread.isPinned ? "pin.slash" : "pin"
                )
            }
            Button {
                performArchiveThread(thread)
            } label: {
                Label(L10n.string("归档"), systemImage: "archivebox")
            }
            Button(role: .destructive) {
                pendingDeleteThread = thread
            } label: {
                Label(L10n.string("删除会话"), systemImage: "trash")
            }
        }
        .accessibilityIdentifier(
            "drawer.row.side.local.\(thread.id.uuidString)"
        )
    }

    /// 抽屉置顶（§233 件七）：本地呈现当拍先翻；绑定
    /// 会话过回写闸（SideChatLink.mayWriteThroughTo-
    /// Server）时同步回写服务端 pinned，与全部对话
    /// 页同一账——不再抽屉一份、服务端一份。回写失
    /// 败翻回呈现＋弹原因（在飞期间又被改动则不回滚，
    /// 防覆盖用户的新选择）；无绑定/主线/合并桶维持
    /// 本地账（闸口径）
    private func togglePinThread(_ thread: ChatThread) {
        let target = !thread.isPinned
        thread.isPinned = target
        try? modelContext.save()
        guard let sessionID = thread.serverSessionID,
              SideChatLink.mayWriteThroughToServer(
                  sessionID: sessionID,
                  mainSessionID: appState.sessionLedger
                      .mainServerSessionID
              ) else { return }
        Task {
            let outcome = await ServerSessionActions.setPinned(
                appState: appState, id: sessionID, pinned: target
            )
            if case .failed(let reason) = outcome {
                if thread.isPinned == target {
                    thread.isPinned = !target
                    try? modelContext.save()
                }
                pinFailureReason = reason
            }
        }
    }

    /// 抽屉归档（§233 件六，归档单真相）：行当拍先隐
    /// 藏（本地键自此只是服务端归档态的呈现缓存）；
    /// 绑定会话过回写闸时走 ServerSessionActions.
    /// setArchived 落服务端——与全部对话页同一账，
    /// 服务端是归档真源。回写失败撤缓存键、行恢复＋
    /// 弹原因；读面收敛在全部对话页名单对账（sync-
    /// DrawerArchiveCache）。无绑定/主线/合并桶维持
    /// 本地账（合并桶的服务端归档须走管理页带牵连
    /// 说明的二次确认，抽屉菜单不许绕过）
    private func performArchiveThread(_ thread: ChatThread) {
        appState.sessionLedger.archive(localThreadID: thread.id)
        guard let sessionID = thread.serverSessionID,
              SideChatLink.mayWriteThroughToServer(
                  sessionID: sessionID,
                  mainSessionID: appState.sessionLedger
                      .mainServerSessionID
              ) else { return }
        Task {
            let outcome = await ServerSessionActions.setArchived(
                appState: appState, id: sessionID, archived: true
            )
            if case .failed(let reason) = outcome {
                appState.sessionLedger.unarchive(
                    localThreadID: thread.id
                )
                archiveFailureReason = reason
            }
        }
    }

    private func beginRenameThread(_ thread: ChatThread) {
        // 编辑框预填当前显示名（可能是服务端 AI 标题）
        renameText = drawerDisplayTitle(for: thread)
        renamingThread = thread
    }

    private func commitRenameThread() {
        let title = renameText.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if let thread = renamingThread, !title.isEmpty {
            thread.title = title
            // 0.20.0 第三条补环：本地改名打手改标记——
            // 此后服务端 AI 标题再刷新也不许覆盖此名
            // （DrawerThreadTitle 口径）；此前本地存储
            // 无此标记、回流无从分辨，是标题断环之一
            //
            // §233 对账口径注记（件七，审计 §8 复核后
            // 的明示切割）：此手改名是**本机显示名**，
            // 按既定设计**不回写服务端标题**——它与服
            // 务端标题不是双账：呈现真值由 Drawer-
            // ThreadTitle 单一口径裁决（手改名＞服务端
            // AI 标题＞本地快照），手改标记的职责只是
            // 防 AI 标题回流覆盖用户手改。代价明示：
            // 服务端本体与网页端仍显服务端标题；要改
            // 服务端标题走全部对话页的服务端改名
            // （ServerSessionActions.rename，PATCH＋
            // 回读对账）。此切割与文件置顶的「仅本机」
            // 明示同式，不许后人误当双账事故再「修」
            thread.titleIsManual = true
            try? modelContext.save()
        }
        renamingThread = nil
    }

    /// 删除流（§232 乐观删除，用户 2026-11-14 亲
    /// 定口径，覆盖 0.50.30「服务端先行、回查落定
    /// 才动本地」）：本线程自建的旁聊会话（Core 真
    /// 删闸 mayHardDeleteOnThreadDelete）确认后即
    /// 交 SessionDeletionCoordinator——本地先删
    /// （墓碑＋目录摘行、同拍消失），服务端围栏删
    /// 在后台跑，最终失败自动恢复＋提醒；本面不
    /// 再等服务端、不再弹「没删掉」拦人。其余线
    /// 程（未链接/导入会话/合并桶绑定）维持只删
    /// 本地、服务端零动作；主线线程在本面无删除
    /// 入口（既有保护不动），协调器与真删闸对主
    /// 线会话本体另有双重拦截
    private func performDeleteThread(_ thread: ChatThread) {
        if let linkedSessionID = thread.serverSessionID,
           SideChatLink.mayHardDeleteOnThreadDelete(
               sessionID: linkedSessionID,
               mainSessionID: appState.sessionLedger.mainServerSessionID
           ) {
            appState.sessionDeletions.begin(
                sessionID: linkedSessionID,
                title: drawerDisplayTitle(for: thread),
                appState: appState, modelContext: modelContext
            )
            return
        }
        DeletedSessionCloseout.deleteLocalThread(
            thread, appState: appState, modelContext: modelContext
        )
    }

    /// 分组小标题（0.3.6 立宪）：13–14 号灰标签、左线
    /// 恒 drawerInset 20、上下留白 S/SM——分组就这一
    /// 种形态（0.17.0 补全宽左对齐帧治居中病根）
    private func drawerGroupHeader(_ title: String) -> some View {
        Text(title)
            // 0.20.0 字阶：分区头 15 medium 灰（图中约
            // 15–16pt 小灰字）；旧 .subheadline 让位
            // 0.22.0（审计 G1/D2）：颜色同时间戳换
            // inkSecondary（inkMuted 2.75:1 不达标）
            // 0.23.0：落字阶角色 sectionLabel（subhead-
            // line medium，默认 15 等值，审计 G2/S4）
            // 0.24.0：角色改 Footnote 13 regular（苹果
            // 设置分区头同款形态，HIG 落档见 §51）
            .font(.sectionLabel)
            .foregroundStyle(DesignTokens.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, OneDayMetrics.drawerInset)
            .padding(.top, OneDayMetrics.spacingS)
            .padding(.bottom, OneDayMetrics.spacingSM)
    }

    // MARK: - 分区折叠（§158）

    /// 折叠账读口（Core 唯一判定）：抽屉三区默认展开
    private func drawerSectionCollapsed(_ key: String) -> Bool {
        SectionCollapseState.isCollapsed(
            key: key,
            in: SectionCollapseState.decode(drawerCollapseData),
            defaultCollapsed: false
        )
    }

    private func toggleDrawerSection(_ key: String) {
        withAnimation(
            MotionTokens.resolved(
                MotionTokens.sectionCollapse, reduceMotion: reduceMotion
            )
        ) {
            drawerCollapseData = SectionCollapseState.encode(
                SectionCollapseState.toggled(
                    key: key,
                    in: SectionCollapseState.decode(drawerCollapseData),
                    defaultCollapsed: false
                )
            ) ?? drawerCollapseData
        }
    }


    /// 可折叠分区头：公用件 CollapsibleSectionHeader
    /// 本体（标题角色与旧 drawerGroupHeader 同档
    /// sectionLabel、颜色在本面补——公用件不私定颜
    /// 色），外距 drawerInset 横距＋顶距 S
    /// 2026-11-21 样板对齐包三改：①色 inkSecondary
    /// →drawerSectionInk（样板分组头原值 #9D9DA2、
    /// 代价与口径见该令牌注）；②尾件 chevron→
    /// stateText（折叠出「显示」、展开留空，样板两
    /// 态实测）；③块高 44→36、底距 SM→0——组节奏
    /// 按样板实测重排：展开头墨底→首行 12.2（样板
    /// 10.3、Δ1.9）、折叠头墨顶→线 31.9（32.0）、
    /// 线→次头墨顶 20.2（20.0）、折叠块距 52.0
    /// （52.0），逐项对账见交卷对位表
    private func drawerCollapsibleHeader(
        _ title: String, key: String
    ) -> some View {
        CollapsibleSectionHeader(
            title: title,
            isCollapsed: drawerSectionCollapsed(key),
            titleFont: .sectionLabel,
            trailingStyle: .stateText,
            minHeight: 36,
            onToggle: { toggleDrawerSection(key) }
        )
        .foregroundStyle(DesignTokens.secondaryText)
        .padding(.horizontal, OneDayMetrics.drawerInset)
        .padding(.top, OneDayMetrics.spacingS)
    }

    /// 折叠内容必须是单列：ViewBuilder 的多条导航/会话
    /// 直接放进 GridRow 会成为多个横向 cell，撑宽名单并
    /// 让居中的根内容从左缘溢出。高度折叠仍由原事务承接。
    private func drawerCollapsibleContent<Content: View>(
        collapsed: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        DrawerCollapsibleContent(collapsed: collapsed, content: content)
    }

    /// 导航行（0.19.0，对 Muse 样板「选项卡」行）：单
    /// 行制——SF 符号（与底栏同源 TabBarSymbols，不另
    /// 立第二套符号表）＋标题，选中格浅灰垫（selec-
    /// tionFill 整行圆角垫、标题不变色不加粗），行高
    /// 与 0.17.0 单行会话行同档（47pt 导航行档）
    /// §157②③（用户 21:01 补充方案）：行高改导航簇档
    /// drawerNavRowHeight 54（设计起点、非实测参数，
    /// 把空间让给会话区；仍是 minHeight、大字体随内
    /// 容增长）；标题落抽屉局部角色——常态 drawer-
    /// NavTitle（Body medium，主要导航层级），选中
    /// drawerRowTitleCurrent（semibold 适度加重）＋
    /// 浅灰底，与频道行/会话行同一套选中规则；旧口
    /// 径「选中标题不加粗」随本令让位（仅抽屉内）
    private func drawerNavRow(
        symbol: String, title: String, selected: Bool,
        isRunning: Bool = false, hasUnread: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: OneDayMetrics.spacingSM) {
                Image(systemName: symbol)
                    .font(.system(
                        size: FrameworkIcon.drawerGlyphSize,
                        weight: .regular
                    ))
                    .foregroundStyle(DesignTokens.primaryText)
                    .frame(
                        width: OneDayMetrics.iconSlot,
                        alignment: .center
                    )
                    .accessibilityHidden(true)
                Text(title)
                    .font(
                        selected
                            ? .drawerRowTitleCurrent
                            : .drawerNavTitle
                    )
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isRunning {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(DesignTokens.accent)
                        .accessibilityHidden(true)
                } else if hasUnread {
                    Circle()
                        .fill(DesignTokens.accent)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: OneDayMetrics.drawerNavRowHeight)
            // OpenBot 样式采纳包（2026-11-20）：选中垫
            // 改整行贴边填充（口径同频道行注）
            .padding(.horizontal, OneDayMetrics.drawerInset)
            .background {
                if selected {
                    // 2026-11-21 样板对齐包：选中垫改全
                    // 圆角 Capsule（口径见频道行注）
                    DesignTokens.selectionSurface
                        .clipShape(Capsule())
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel(title)
        // 0.43.0（A11Y-V5）：选中态只靠浅灰垫——补
        // 已选特征，与频道行同式
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// 发丝线（左右留 drawerInset 20）：组间分隔的唯
    /// 一形态（立宪：分组＝灰标签＋发丝线，分隔几何
    /// 全名单只此一种，宪法 §3）
    /// 0.41.0（收口批 P3）：实现收编 GroupDivider 本
    /// 体——旧自绘 Rectangle 高 1pt 是全 App 最后一处
    /// 分隔线私实现；改走 GroupDivider（物理发丝
    /// 1/displayScale），双侧 inset 以 trailingInset
    /// 显式传同值保抽屉段内线几何
    /// 2026-11-21 样板对齐包：线色 separator→drawer-
    /// Hairline（#E3E3E3 样板原值）——separator 的加
    /// 强档是材质面板时代「线不可见」（用户 05:34 点
    /// 题）的对策，§318 面板改实色后前提已变、样板
    /// 本体即此淡色且可辨，理由与数值见 drawer-
    /// Hairline 令牌注；几何（20 线、物理发丝）不动
    private var drawerDivider: some View {
        GroupDivider(
            inset: OneDayMetrics.drawerInset,
            trailingInset: OneDayMetrics.drawerInset,
            color: DesignTokens.separator
        )
    }

    // MARK: - 底条

    /// 底部安全区栏容纳设置、会话搜索和新建按钮，系统为末行留位。
    private var drawerBottomBar: some View {
        // 0.3.8 第 23 条：三件紧凑成组、件间距 8
        // 2026-11-21 样板对齐包：横边距 12→20 回样板
        // 线——面板宽随 travel 0.79 涨到约 317.6 后，
        // 边距 20＋钮 45＋间距 8 的算式恰使搜索胶囊
        // 宽 171.6（样板实测约 172）、两钮中心 42.5/
        // 275.1（样板 41.8/275），三数同归一线；行盒
        // 高走 Core DrawerGeometry.bottomBarRowHeight
        // 52、控件 45 居中（落位口径见该令牌注）
        HStack(spacing: OneDayMetrics.spacingS) {
            drawerRoundButton(
                // 卡 18 纠正 4：左圆钮用独立齿轮 glyph，
                // 与名单设置行（滑杆）、底栏设置格三者不同图
                // 0.20.0：应用格退役、设置改走根级 sheet
                // （ContentView 消费 settingsSheetRequested
                // 呈现新设置页）；0.6.0 的 pendingAppsPage
                // 落位通道随应用格一并退役
                // 2026-11-13（用户 15:52 亲令「侧边栏点
                // 设置的时候，侧边栏不要收回，不然不好
                // 看」）：本钮不再先 onClose()——旧动作
                // 先收抽屉再升设置 sheet、收回动画与设
                // 置升起叠着难看。改只置位请求：设置由
                // ContentView 根级 sheet 盖住整屏升起，
                // 抽屉语义开合一字不动（不收回、无动
                // 画），搜索词/分区折叠/滚动位随之天然
                // 保住，关设置原样回到仍开着的抽屉。抽
                // 屉内其余行（导航/频道/管理/新建/选
                // 会话）的 onClose 收回口径一字不变；
                // 设置内「跳去某格/某会话」的出口在
                // ContentView 消费点收抽屉（点达须看得
                // 见，见彼处三处注）
                systemName: "gearshape",
                label: L10n.string("设置")
            ) {
                appState.router.settingsSheetRequested = true
            }
            HStack(spacing: OneDayMetrics.spacingS) {
                // 2026-11-21 样板对齐包：放大镜字形删
                // ——样板搜索胶囊内实测无图标（胶囊左
                // 内区像素复测无字形墨迹、占位字距胶
                // 囊左缘 17.4pt 即文字本体），只换皮
                // 不换机制：过滤逻辑/清除钮一字不动
                TextField(L10n.string("搜索会话"), text: $drawerQuery)
                    // 0.20.0 字阶：底条搜索字约 18（图中占
                    // 位字量级介于分区头与行题之间）
                    .font(.bodyText)
                    .foregroundStyle(DesignTokens.primaryText)
                if !drawerQuery.isEmpty {
                    Button {
                        drawerQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(DesignTokens.tertiaryText)
                            // 0.23.0（命中域审计）：字形不
                            // 变、命中域外扩 44（胶囊高 45
                            // 可容纳），与文件页 ⋮ 同口径
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("清空搜索")
                    // 0.25.0（动效专包）：清除钮原无按钮样
                    // 式（无按压反馈）——补 .odPressable
                    .buttonStyle(.odPressable)
                }
            }
            // 内距 12→16：占位字左缘距胶囊左 16（样
            // 板实测 17.4、Δ1.4），与去放大镜同批
            .padding(.horizontal, OneDayMetrics.spacingM)
            .frame(height: OneDayMetrics.drawerBarButton)
            .glassEffect(.regular, in: Capsule())
            drawerRoundButton(
                systemName: "square.and.pencil",
                label: L10n.string("新建会话")
            ) {
                // 台账 147：延迟导航待办在位时整下忽
                // 略（不建新线程、不重复跳页）
                if !appState.router.hasPendingDrawerNavigation {
                    createThreadAndClose()
                }
            }
        }
        // 在扩展行高和外边距之前对齐搜索框与圆钮的上沿。
        .background {
            BottomControlBackdrop()
                .padding(.horizontal, -OneDayMetrics.drawerInset)
                .ignoresSafeArea(edges: .bottom)
        }
        .frame(height: DrawerGeometry.bottomBarRowHeight)
        .padding(.horizontal, OneDayMetrics.drawerInset)
        .padding(.top, OneDayMetrics.spacingSM)
        .padding(.bottom, OneDayMetrics.spacingXS)
    }

    private func drawerRoundButton(
        systemName: String, label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                // 0.3.8 第 24 条：齿轮字形与名单同线宽档
                // （17 regular，令牌 drawerBarGlyphSize；
                // 旧 18 无字重渲染偏实）
                .font(.system(
                    size: FrameworkIcon.drawerBarGlyphSize,
                    weight: .regular
                ))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(
                    width: OneDayMetrics.drawerBarButton,
                    height: OneDayMetrics.drawerBarButton
                )
                .glassEffect(.regular.interactive(), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel(label)
    }

    /// 新建会话（无卡顿版）：先触发抽屉关闭动画，再挂入新线程并延迟到
    /// 动画落定后落盘保存，避免同步 SQLite 写盘与双面 @Query 重绘撞在关抽屉首帧。
    private func createThreadAndClose() {
        let thread = ChatThread()
        modelContext.insert(thread)
        appState.router.stageDrawerThreadSelection(thread.id)
        onClose()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            try? modelContext.save()
        }
    }
}

/// 单列折叠布局，独立成件供宿主几何回归测试直接覆盖。
/// 不使用 GridRow；多子视图和 ForEach 都必须纵向堆叠。
///
/// 折叠态无障碍剪枝（UITests 分诊定性 B）：旧形态只把
/// 内容视觉归零（高 0＋clipped＋opacity 0）再挂
/// `.accessibilityHidden`——但宿主是 ScrollView＋
/// LazyVStack，已实体化的行在系统 AX 树里是平铺元素，
/// 祖先的 hidden 标记剪不掉它们，VoiceOver 与自动化
/// 树仍可达（基线 UITest 实证：折叠满 5 秒「动态」仍
/// 在按钮树）。原生 DisclosureGroup 的通行形态是折叠
/// 时内容根本不在层级里，故本件改两段式卸载：折叠动
/// 画期内容保持挂载（高度过渡与旧观感逐字一致），高
/// 度落定归零后整根卸载、AX 树随之剪净；展开时
/// `!collapsed` 在同一动画事务内直接放行内容挂载，
/// 不经状态中转、无跳变。
struct DrawerCollapsibleContent<Content: View>: View {
    var collapsed: Bool
    let content: Content

    /// 折叠动画落定前的挂载保留：折叠开始时仍为 true，
    /// 内容留树里把高度动画跑完；高度归零后置 false 卸
    /// 载。展开一拍即复位 true，为下一轮折叠备好。
    @State private var contentKeptMounted: Bool

    init(collapsed: Bool, @ViewBuilder content: () -> Content) {
        self.collapsed = collapsed
        self.content = content()
        _contentKeptMounted = State(initialValue: !collapsed)
    }

    /// 内容在树条件：展开恒在；折叠仅动画保留期内在。
    private var contentInTree: Bool {
        !collapsed || contentKeptMounted
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if contentInTree {
                content
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: collapsed ? 0 : nil, alignment: .top)
        .clipped()
        .opacity(collapsed ? 0 : 1)
        .allowsHitTesting(!collapsed)
        .accessibilityHidden(collapsed)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { renderedHeight in
            // 折叠高度落定归零＝动画跑完，此刻才卸载内
            // 容；动画中途高度大于零、内容不动，观感与
            // 旧形态一致。归零判定只认折叠态，展开内容
            // 天然高为零时不误卸。
            if collapsed, contentKeptMounted, renderedHeight < 0.5 {
                contentKeptMounted = false
            }
        }
        .onChange(of: collapsed) { _, isCollapsed in
            if !isCollapsed {
                contentKeptMounted = true
            }
        }
    }
}
