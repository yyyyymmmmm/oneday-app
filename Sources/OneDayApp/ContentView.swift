import OneDayCore
import OneDayDesign
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 底部四格（0.6.0 五格 IA 起，聊天／活动／点子／目标
/// ／应用；**0.17.0 真机五修⑤改四格**：活动格撤销——
/// 枢纽（AgentHubView .activity 四段）改由聊天页身份
/// 胶囊点开 sheet 呈现（用户 2026-11-09 19:51 点名），
/// 总览/文件/设置仍收进应用格内页面）。
/// 底栏沿革：0.2.4 回归原生 TabView → 0.3.1 换 Tab(value:)
/// ＋Label 直渲 → 0.3.8 按当时裁决隐藏原生栏、叠自绘
/// FloatingTabBar → **0.4.0 拆自绘、回原生（审计 §3.2）**：
/// 自绘前提「原生选中垫宽约 98pt 改不了」已被 Muse 本体
/// 截图证伪（它用的就是 iOS 26 原生玻璃坞）；呈现全交
/// 系统——Liquid Glass 坞、选中态、滚动最小化、键盘联
/// 动都是系统行为（WWDC25-323）。符号源仍是 OneDayCore
/// .TabBarSymbols（原生 Tab 的 Label 直接取用，§1.2
/// #28 数据保留）；Label 标题随栏进系统排布（0.3.1 礼
/// 记同款口径）。0.4.1 底栏向 Muse 本体靠：①根 .tint
/// 由系统默认蓝改 .primary 单色（去蓝）；②开 .tabBar-
/// MinimizeBehavior(.onScrollDown) 滚动收起；③图标变体
/// 锁 0.4.3 改挂 TabView 根环境（§28.9）；**0.4.5 换路
/// 线：符号本体换线条画法符号＋墨迹密度量测把关，变
/// 体锁只作第二道防线（§30）**。
/// 深链口径：AgentRoute / SettingsRoute 落点仍是设置格；
/// 服务端会话续聊（§3.4）经 pendingChatSessionID 切聊天格。
///
/// 抽屉壳层（0.4.5，§30；取代 0.1.3–0.4.4 的覆盖式）：
/// 用户 2026-11-09 11:37 发 Muse 本体录屏点名「侧边栏
/// 是推不是盖」——抽屉承载自此在本根：底层是抽屉面
/// （DrawerView），上层是整个应用表面（TabView）做成一
/// 张可变换页卡，单一进度驱动四件事：位移（推开量＝屏
/// 宽 79%、录屏逐帧量测）、缩放（→0.96、顶锚：顶部地
/// 标纵向不动、卡底升到屏高约 96%）、四角圆角（→28pt）、
/// 左缘柔影；抽屉面与页卡刚性联动（偏移恒差一个推开
/// 量——录屏地标拟合：抽屉内容与页卡同速同距、无视差）。
/// 0.4.1 第 8 修「开抽屉藏底栏」撤销：底栏坞是页卡的
/// 一部分、随卡同走，不再隐藏（toolbarVisibility 绑定
/// 随 ChatView 覆盖层一并拆除）。手势：左缘热区右滑
/// 开、开态拖页卡/抽屉面跟手关、点露出窄条关，松手按
/// 预测位移吸附；动画走条 9 定版 dragSpring（与录屏
/// 约 0.35s 级减速吸附同档）。开抽屉必先收键盘。
///
/// 抽屉选型结论（0.6.1，用户令原生优先复核）：系统无
/// 等价物，保留自研推式——NavigationSplitView 在
/// iPhone 紧凑宽下塌缩为导航栈推送（侧栏变成一页被
/// push 进栈），不是「底层名单＋表面页卡同速推出」的
/// 抽屉形态；TabView 的 .tabViewStyle(.sidebarAdapt-
/// able) 只在 iPad/大屏把底栏变侧栏、iPhone 上仍是底
/// 栏、不产抽屉。Muse 式 peek 推抽屉在 iPhone 上无系
/// 统原语可平替（例外 E3 既有裁定），故按「修净缺陷
/// 不换容器」办：底层按需挂载（本文件 body）、抽屉
/// 两端改实色固定条（DrawerView 0.6.1）、三页底部自
/// 绘绘制层全拆（ChatView/DrawerView 0.6.1）
///
/// **0.7.1 壳层重构（chrome 裁决全案，档 chrome-**
/// **research-20261109.md §3.3/§3.5，用户 16:15 批**
/// **准）**：壳层状态与变换整体下沉到本文件下方的
/// DrawerShell 包装层，要点四条——①TabView 不再被
/// GeometryReader 包裹（0.6.1 量测坐实其扰动安全区
/// 传递、底栏贴底，§1.4）：推开量改由壳层在卡层以
/// 外以 onGeometryChange 量测，TabView 回归正常安
/// 全区链；②位移改单一事实源 drawerOffset（S1，
/// bool＋delta 双状态退役，纯逻辑在 OneDayCore.
/// DrawerMotion 并有单测）；③挂载改预挂载/迟卸载
/// （S5，取代 0.6.1 的按需挂载——其起步帧建树卡顿
/// 与关抽屉瞬间名单整幅消失见 §1.5-4）；④归位弹簧
/// 换 MotionTokens.drawerSpring（S7），手势按 S2
/// 方向锁定＋S6 吸附判定执行。本层只剩选格状态、
/// 总览桥轮询与跨格深链对账。
///
/// **0.17.0 壳层再换代（真机五修①，用户 2026-11-09**
/// **19:51 点名「底部导航栏下面被盖住一点」，修法以**
/// **全网调研 ios26-tabbar-topbar-issues 报告 Q1/Q4**
/// **为准绳）**：推式页卡**退役**——TabView 被页卡变
/// 换（顶锚 scale＋offset）整体承载正是底栏下沉、标
/// 签压进 home indicator 区、坞下沿出画的病根（0.6.1
/// 已坐实「外层包裹扰动 TabView 安全区」、当时只拆了
/// GeometryReader 一层）。新结构：TabView 回归**根级
/// 安放、零变换零偏移**（壳层不给它加任何 modifier），
/// 抽屉改**覆盖形态**（调研结构 A）：抽屉面＋整屏蒙
/// 层自左滑入盖在静止的内容之上，分离感由蒙层
/// （DrawerMotion.scrimOpacity）承担；推式视觉让位于
/// 底栏落位正确（简报取舍口径：底栏落位＋抽屉可用优
/// 先）。位移三件（S1 单一事实源/S2 方向锁定跟手/S6
/// 吸附）、S5 预挂载迟卸载、S7 弹簧桥接全部保留、只
/// 换承载关系。附带：.tabBarMinimizeBehavior 由
/// .onScrollDown 改 .never（0.4.1 为学 Muse 加的收起
/// 行为、用户已下令去掉；调研 Q2 证实最小化只剩单图
/// 标胶囊是该行为的设计结果、非 bug）。
///
/// **0.19.0 抽屉重构（真机五条·二轮，用户 2026-11-09**
/// **22:26 点名＋22:45 纠正）**：抽屉照 Muse 本体侧
/// 边栏重构（名字头＋「选项卡」导航行组＋管理行＋
/// 「旁聊」区只列本人在 App 里开的旁聊，详见
/// DrawerView 文件头）；本层随之退役的只有壳层的窗
/// 口底 inset 量测与 DrawerView 的 bottomSafeInset
/// 入参（底条拆双计改 safeAreaBar 系统定位＋固定小
/// 间距，定因见 DrawerView 底条注）。
///
/// **§156 抽屉容器换 UIKit（用户 2026-11-11 20:58
/// 亲递方案定调）**：0.17.0 的 SwiftUI 覆盖式
/// DrawerShell 整套退役——新容器 DrawerContainer
/// （DrawerContainerView.swift）以 UIKit 承载两个
/// 长期存在的 UIHostingController：底层抽屉静止、
/// 前景完整主页面整体右移露出侧栏（推式回归，但
/// 变换只落在容器自有 UIView 上、TabView 在宿主内
/// 仍零修饰根级安放，0.4.5 推式页卡承载 TabView 本
/// 人的下沉病不复活）；圆角 28＋柔影、强黑蒙层退
/// 役、第一版不缩放。位移三件与弹簧口径全部沿用
/// （DrawerMotion 纯逻辑＋DrawerSpringTiming 换算
/// MotionTokens.drawerSpring），本层只剩 presented
/// 入参对账（appState.router.drawerPresented 在 body 读出
/// 喂桥、观察成立）。三轮验收与行为差异清单见
/// DESIGN §156。
struct ContentView: View {
    /// 底栏格（0.17.0 起四格：活动格已撤销、枢纽走聊
    /// 天页胶囊 sheet，见文件头 0.17.0 注）
    /// 原版 5 格大厂底栏（对话 · 动态 · 点子 · 目标 · 资源库），
    /// 底层全部由官方原生 Hermes /api/files 与 /api/sessions 驱动，零服务端补丁。
    enum MainTab: Hashable {
        case chat
        case feed
        case ideas
        case goals
        case files

        // 兼容别名
        static let agents: MainTab = .goals
        static let automation: MainTab = .feed
    }

    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @Observable final class TabSelection {
        var value: MainTab = .chat
    }
    @State private var tabSelection = TabSelection()
    /// 底栏 morph 引擎（Stringers 参考落点）：持有五格弹簧状态，
    /// 由下方 onChange(of: selection)／onAppear 驱动选中、由点按
    /// 绑定驱动按压脉冲；图标侧经 TabBarMorphIcon 逐帧读取。
    /// 原生 TabView 结构不动。
    @State private var tabBarMorphEngine = TabBarMorphEngine()
    private var selection: MainTab {
        get { tabSelection.value }
        nonmutating set { tabSelection.value = newValue }
    }
    /// 总览桥状态（0.6.0）：壳层持有，聊天页顶栏与枢纽
    /// sheet 共同消费；前台 30 秒轮询由下方 scenePhase 驱动
    @State private var overviewStore = OverviewBridgeStore()
    /// 动态未读角标已整套撤下（§126，用户 2026-11-11
    /// 拍板「动态不要提醒」）：0.38.0 的壳层 feedUnread
    /// 状态与动态角标轮询退役；已读账本（readAt/回写）
    /// 保留在 FeedStore/桥侧静默运行，只停提醒面、
    /// 不停账本。§177（用户 2026-11-12 亲定点子不要
    /// 待阅呈现）：§123 M3 点子底栏角标随之整套退役
    /// ——角标轮询、AppState 水位与 .badge 一并下线，
    /// 本客户端不再为任何角标取数（合并对账见
    /// DESIGN §126.10 与 §177）
    /// 「全部对话」页呈现（0.18.0，A.3）：全屏页自带
    /// 导航栈呈现。入口沿革：0.18.0 起由抽屉「管理
    /// 全部对话」行置位；管理收口包补件改由设置页
    /// 「全部对话」行经 AfterSettings 链置位（用户
    /// 2026-11-13 18:57 拍板「挪进设置页、抽屉不再
    /// 放」），呈现路本体（本旗＋下方 cover 装配）
    /// 自始至终未变。结构归位第二批（2026-11-20，
    /// 纲要 D2-1，用户亲批逐页归位、新令覆盖 11-13
    /// 旧拍板）：入口升一级——抽屉名单收尾行「全部
    /// 对话」经 allConversationsRequested 直置本旗
    /// （消费点见 body）。设置行入口与 AfterSettings
    /// 链已于归位合流（2026-11-20）摘除：列表只住一
    /// 级面（纲要终局），设置页不再设第二扇门
    /// 台账 199（2026-11-21，用户裁）补记：设置
    /// 「服务端会话」行改深链经本旗直达本页（旧设
    /// 置内名单页已删、名单实现只剩本页一份，设置
    /// 行只是深链不是第二扇门）；置位时设置 sheet
    /// 还在场，AfterSettings 序随之复活——消费点
    /// 先收设置、下方暂存旗落位，sheet onDismiss
    /// 后再升全屏页（见 body 的 sheet 装配）
    @State private var showAllConversations = false
    /// 设置行深链的 AfterSettings 暂存（台账 199）
    @State private var allConversationsAfterSettings = false
    /// 频道页呈现（0.36.29，频道规格 §4.1；2026-11
    /// -13 频道一期扩为按频道 id 路由）：抽屉频道行
    /// 置位，全屏页承载与管理页同通道（本层
    /// fullScreenCover）；Hermes 走 HermesChannel-
    /// View，平台频道走 ChannelEntryView（内部分发
    /// 频道页/配对引导页）；管理页频道段的同名行走
    /// 管理页内部呈现，目的地是同一个 HermesChannel-
    /// View，不许两套频道页
    @State private var channelRoute: ChannelRoute?

    /// 频道路由值（fullScreenCover item 承载）
    private struct ChannelRoute: Identifiable {
        let id: String
    }
    /// 设置 sheet 呈现（0.20.0 第六条）：抽屉齿轮经
    /// AppState.router.settingsSheetRequested 置位、本层消费
    /// 呈现；设置页本体内带大标题＋圆 X 头（照 Muse
    /// 设置页图形态）
    /// 2026-11-13（用户 15:52 亲令）：自抽屉点设置时
    /// 抽屉不再连带收回（齿轮动作已删 onClose，见
    /// DrawerView 底条注）——本 sheet 自根级盖住开着
    /// 的抽屉升起、关闭后原样露出仍开着的抽屉；只有
    /// 设置内「跳走」出口（onRequestChat／
    /// mainTabSwitchRequest／pendingChatSessionID
    /// 三处消费点）才在本层收抽屉，保点达看得见
    @State private var showSettings = false

    var body: some View {
        DrawerContainer(
            selection: Binding(get: { selection }, set: { selection = $0 }),
            presented: appState.router.drawerPresented
        ) {
            // §502 灰底根治：中枢卡拖动时底层处理挂本
            // 体——TabView（底栏同层）经 HubUnderlay-
            // Treatment 按共享进度糊化＋压暗，拖动露
            // 出的是聊天页自己的形态；进度写端在
            // HubCardHost、持有者 AppState 单例一份
            HubUnderlayTreatment(
                progress: appState.hubCardProgress
            ) {
                tabView
                    .environment(overviewStore)
                    // 聊天输入区自行跟随键盘，五项标签栏继续贴屏幕底部。
                    .ignoresSafeArea(.keyboard, edges: selection == .chat ? .bottom : [])
            }
        }
        // 症三定因修复（2026-11-12，探针实证，DESIGN-V4 §189）：桥默
        // 认被 SwiftUI 摆进**安全区矩形**——容器视图
        // 帧 (0,59 402×781)、自身安全区读数为零，底
        // 部 34pt 被排除在容器帧外；从几何上看，内
        // 部坞盘相对宿主底边仍留 21pt，底坞因此多
        // 浮整整一个底安全区（同台对照 55 vs 21，
        // 与真机量测 57±2 同构）。「内部
        // 为何仍留 21pt」是基于几何结果的推断，不
        // 是对 TabView 内部布局档位的直接观测。改
        // 全屏安放后容器帧回全屏、安全区改走系统
        // 传播；顶部与真实输入区的实际落点仍待生
        // 产装配/真机验证，探针替身页的页底预留不
        // 能替代该验证。回归由 TabBarFloatTests 与
        // 生产装配点源码守护共同钉住
        .ignoresSafeArea()
        // 0.36.0（无障碍 A11Y-S3）：粗体文字映射全
        // App 只挂根视图这一处
        .boldTextMapping()
        .fullScreenCover(isPresented: $showAllConversations) {
            AllConversationsView(
                onOpenSession: { id in
                    // 打开会话：关页＋切聊天格＋走既有续
                    // 聊通道（ChatView 消费导入）
                    showAllConversations = false
                    selection = .chat
                    appState.router.pendingChatSessionID = id
                },
                onOpenSearchHit: { hit in
                    // 台账 150：搜索命中打开——同路打开
                    // 会话，另置落点请求（先置摘要/角
                    // 色、后置会话 id，与频道标记同式），
                    // ChatView 消费导入后回找命中消息收
                    // 敛落点
                    showAllConversations = false
                    selection = .chat
                    appState.router.pendingSearchFocusSnippet =
                        hit.snippet
                    appState.router.pendingSearchFocusRole =
                        hit.role
                    appState.router.pendingChatSessionID =
                        hit.sessionID
                },
                onClose: { showAllConversations = false }
            )
        }
        // 消息渠道页（设置「消息渠道」／全部对话入口）：
        // 页内打开会话走关页＋切聊天格＋续聊通道；频
        // 道标记由频道页点行时已置位。按 id 分发——
        // Hermes 走服务器会话页，平台走入口分发器。
        .fullScreenCover(item: $channelRoute) { route in
            if route.id == ChannelRegistry.hermesChannelID {
                HermesChannelView(
                    onOpenSession: { id in
                        channelRoute = nil
                        showSettings = false
                        selection = .chat
                        appState.router.pendingChatSessionID = id
                    },
                    onClose: { channelRoute = nil }
                )
            } else if let descriptor = ChannelRegistry.descriptor(
                for: route.id
            ) {
                ChannelEntryView(
                    channel: descriptor,
                    onOpenSession: { id in
                        channelRoute = nil
                        showSettings = false
                        selection = .chat
                        appState.router.pendingChatSessionID = id
                    },
                    onClose: { channelRoute = nil }
                )
            }
        }
        // 设置「消息渠道」点行 → 根级全屏渠道页
        .onChange(of: appState.router.pendingOpenChannelID) { _, id in
            guard let id else { return }
            appState.router.pendingOpenChannelID = nil
            channelRoute = ChannelRoute(id: id)
        }
        // 0.4.5：抽屉里点选/新建线程 → 落到聊天格
        // （ChatView 侧消费切换；含从其他格开抽屉的情形）
        .onChange(of: appState.router.drawerThreadSelection) { _, id in
            if id != nil { selection = .chat }
        }
        // 0.4.0（§3.4）：任一入口置位待续聊会话 → 切聊天格
        // （ChatView 侧消费导入；已在聊天格时 onChange 同样
        // 触发、由 ChatView 直接消费）
        .onChange(of: appState.router.pendingChatSessionID) { _, id in
            if id != nil {
                selection = .chat
                // 2026-11-13：置位即「现在就去看这个
                // 会话」——落点必须看得见。自抽屉进设
                // 置后，设置内点达会话（总览
                // onOpenChatSession 走 onClose＋本通
                // 道）时抽屉还开着，在此一并收回；其
                // 余置位方（管理页/频道页的
                // onOpenSession、枢纽下钻）触发时抽屉
                // 已由各自行 onClose 收过、或本就关
                // 着，写 false 只是无副作用对账
                appState.router.drawerPresented = false
            }
        }
        // 0.20.0：抽屉齿轮置位设置请求 → 呈现根级设置
        // sheet（0.6.0 的 pendingAppsPage 切格落位通道
        // 随应用格退役删除）
        .onChange(of: appState.router.settingsSheetRequested) { _, requested in
            if requested {
                appState.router.settingsSheetRequested = false
                showSettings = true
            }
        }
        // 结构归位第二批（2026-11-20，纲要 D2-1）：
        // 抽屉名单收尾行「全部对话」置位请求 → 直开
        // 全屏页（抽屉已由行动作先行收回、cover 升起
        // 时名单不在场）。台账 199（2026-11-21）起
        // 置位链两条：抽屉行（直开）与设置「服务端
        // 会话」深链行（设置 sheet 在场时先收设置、
        // 暂存 AfterSettings 旗，onDismiss 后升页）
        .onChange(of: appState.router.allConversationsRequested) { _, requested in
            if requested {
                appState.router.allConversationsRequested = false
                if showSettings {
                    allConversationsAfterSettings = true
                    showSettings = false
                } else {
                    showAllConversations = true
                }
            }
        }
        // 0.29.0：设置内页面置位的切格请求（连接器目
        // 录本机服务详情的「目标/点子」入口）→关设置
        // 并切到目标格，消费后清零
        .onChange(of: appState.router.mainTabSwitchRequest) { _, tab in
            if let tab {
                appState.router.mainTabSwitchRequest = nil
                showSettings = false
                selection = tab
                // 2026-11-13：切格是「跳走」出口——自
                // 抽屉进设置时抽屉还开着，一并收回，
                // 落点格才看得见（口径见 showSettings
                // 声明注）；抽屉本关着时为无副作用对账
                appState.router.drawerPresented = false
            }
        }
        // 设置主页面用原生页式呈现，整张设置导航栈共用。
        .sheet(
            isPresented: $showSettings,
            onDismiss: {
                // 台账 199：设置行深链的 AfterSettings
                // 落点——设置收尽后才升全部对话全屏页
                if allConversationsAfterSettings {
                    allConversationsAfterSettings = false
                    showAllConversations = true
                }
            }
        ) {
            SettingsView(
                onClose: { showSettings = false },
                onRequestChat: {
                    showSettings = false
                    selection = .chat
                    // 2026-11-13：「回聊天」是「跳走」
                    // 出口——自抽屉进设置时抽屉还开着，
                    // 一并收回，聊天面才看得见（口径见
                    // showSettings 声明注）；抽屉本关着
                    // 时为无副作用对账
                    appState.router.drawerPresented = false
                }
            )
            // 设置 sheet 形态（2026-12-05 起，照 OpenBot
            // 设置流实数）：整栈住一张 sheet——单一
            // detent 不随内容长高、grabber
            // 可见、内容滚动优先于 sheet 拖动（参照
            // sheetExpandsWhenScrolledToEdge=false）、
            // 背景变暗不可交互、原生拖拽关闭保留。顶圆
            // 角照参照 iOS 口径归系统（其 28pt 仅
            // Android），不设 presentationCornerRadius。
            // 2026-12-06 改 .large（用户反馈 0.85 太
            // 小）：照 iOS 系统应用／ChatGPT／Telegram
            // 的设置 sheet——满高页式 sheet，底层页
            // 缩后露出卡片层叠，下拉仍可关；iPad 走
            // .page 尺寸而非窄表单
            .blurScaleStage()
            .presentationDetents([.large])
            .presentationSizing(.page)
            .presentationDragIndicator(.visible)
            .presentationContentInteraction(.scrolls)
            .presentationBackgroundInteraction(.disabled)
            .presentationBackground(DesignTokens.pageBackground)
            .tint(DesignTokens.accent)
            .themeRefresh()
        }
        // 0.6.0：总览桥前台轮询（30 秒一轮，OverviewBridge-
        // Store.poll）：以 scenePhase 为 task id——回前台
        // 自动重启、退后台系统自动取消，不学 OpenMuse
        // 的 3 秒轮询
        .task(id: scenePhase) {
            // The shared board subscribes to review changes after this initial read.
            guard scenePhase == .active, !appState.isDemo, appState.config != nil else { return }
            await appState.sharedGoalsStore().loadIfNeeded(appState: appState)
        }
        .task(id: scenePhase) {
            if scenePhase == .active {
                await overviewStore.poll(appState: appState)
            }
        }
        // 0.36.20（§86.2）：业务成功信号一到即把在线判
        // 定清零回写——不等 30 秒轮询，胶囊与事实同拍
        .onChange(of: appState.hermesBusinessSuccessTick) {
            overviewStore.noteBusinessSuccess(appState: appState)
        }
        // 0.36.20（§86.4）：网络路径恢复/切换即刻重探
        // 一轮（触发器语义：只催办、不下结论）
        .onChange(of: appState.networkPathEpoch) {
            Task { await overviewStore.refresh(appState: appState) }
        }
    }

    /// MainTab → morph 引擎格 id（与 TabBarSymbols id 同值）。
    private func tabID(for tab: MainTab) -> String {
        switch tab {
        case .chat: return TabBarSymbols.chat.id
        case .feed: return TabBarSymbols.feed.id
        case .ideas: return TabBarSymbols.ideas.id
        case .goals: return TabBarSymbols.goals.id
        case .files: return TabBarSymbols.files.id
        }
    }

    private var tabSelectionBinding: Binding<MainTab> {
        Binding(
            get: { selection },
            set: { newTab in
                if newTab == selection {
                    let target: AppState.TabRetapTarget
                    switch newTab {
                    case .chat: target = .chat
                    case .feed: target = .feed
                    case .ideas: target = .ideas
                    case .goals: target = .goals
                    case .files: target = .files
                    }
                    appState.triggerTabRetap(target)
                    tabBarMorphEngine.pulsePress(tabID(for: newTab))
                } else {
                    #if DEBUG
                    ChatLagProbe.beginNavigation("tab-\(newTab)")
                    #endif
                    selection = newTab
                    tabBarMorphEngine.pulsePress(tabID(for: newTab))
                }
            }
        )
    }

    private var tabView: some View {
        TabView(selection: tabSelectionBinding) {
            // 0.32.0（2A/案甲＋）：.tint(.primary) 从 TabView
            // 根收进各格内容根——底栏条目由宿主以 TabView
            // 本层环境构建（0.4.3 变体锁同理），根 tint 会
            // 把选中段玻璃垫按 .primary 派生成深灰黑（与
            // Muse 同位置的系统默认中性浅灰垫反明度，设
            // 计档横切 B 判因）。内容根各自保留 .primary：
            // 内容区链接/控件强调色与 0.4.1 定案一字不变，
            // 只是深 tint 不再到达栏件；栏件回系统默认
            // 中性着色。设置 sheet/全部对话/抽屉都在
            // TabView 之外、本就不吃这行 tint，不受影响
            // 0.33.1 口径更新：栏件无 tint 的副作用是选
            // 中字形回落系统蓝（用户 16:10 点名）——tint
            // 已改挂 TabView 本层只达栏件（见 tabView 修
            // 饰链 0.33.1 注）；本注「垫按 .primary 派生
            // 成深灰黑」的判因同步更正（垫为中性玻璃透
            // 镜、字形才吃 tint，0.33.0 默认蓝 tint 下垫
            // 仍浅灰为证）
            Tab(value: MainTab.chat) {
                // §434：聊天格包 NavigationStack——中枢
                // 页改导航 push＋系统 zoom 转场的宿主栈
                // （目的地注册在 ChatView 内）；栈只包
                // 本格，其余格与壳层结构不动
                NavigationStack {
                    ChatView(overviewStore: overviewStore)
                    #if DEBUG
                    .onAppear { ChatLagProbe.reachedNavigation("tab-chat", metric: "tab-chat-appear") }
                    #endif
                }
                .fullscreenPopBridge()
                .tint(.primary)
            } label: {
                tabLabel(TabBarSymbols.chat)
            }

            Tab(value: MainTab.feed) {
                FeedView()
                    #if DEBUG
                    .onAppear { ChatLagProbe.reachedNavigation("tab-feed", metric: "tab-feed-appear") }
                    #endif
                    .tint(.primary)
            } label: {
                tabLabel(TabBarSymbols.feed)
            }

            Tab(value: MainTab.ideas) {
                IdeasView()
                    #if DEBUG
                    .onAppear { ChatLagProbe.reachedNavigation("tab-ideas", metric: "tab-ideas-appear") }
                    #endif
                    .tint(.primary)
            } label: {
                tabLabel(TabBarSymbols.ideas)
            }

            Tab(value: MainTab.goals) {
                GoalsView()
                    #if DEBUG
                    .onAppear { ChatLagProbe.reachedNavigation("tab-goals", metric: "tab-goals-appear") }
                    #endif
                    .tint(.primary)
            } label: {
                tabLabel(TabBarSymbols.goals)
            }

            Tab(value: MainTab.files) {
                DeliverablesView()
                    #if DEBUG
                    .onAppear { ChatLagProbe.reachedNavigation("tab-files", metric: "tab-files-appear") }
                    #endif
                    .tint(.primary)
            } label: {
                tabLabel(TabBarSymbols.files)
            }
        }
        // 0.4.0（审计 §1.1）：根 .tint(DesignTokens.primaryText) 与暗色
        // 字重降档 hack 一并删除——tint 回系统默认（强调
        // 色由系统/用户系统设置决定），字重不再做环境级
        // 覆写（正文字重回归语义样式自带，批次 4 收口）
        // 0.4.1（用户点名）：tint 改系统主色单色 .primary
        // （去蓝，见文件头 0.4.1 注）；0.32.0 起作用域
        // 收窄到各格内容根（见上方 Tab 内注），本层不再
        // 挂根 tint
        // 0.33.1（用户 16:10 真机截图点名）：tint 改挂
        // TabView 本层——0.32.0 收窄后栏件失去 tint 来
        // 源、回落系统默认强调蓝（选中字形呈系统蓝、与
        // Muse 深色字形不符）。本层 tint 只达栏件宿主
        // 构建处（内容根各自 .tint(.primary) 同值覆盖、
        // 内容区观感一字不变；设置/抽屉在本层之外不受
        // 影响）。选中垫不随 tint 变色：0.33.0 在默认蓝
        // tint 下真机垫已是中性浅灰——垫是玻璃透镜本
        // 体、字形才吃 tint（与 0.32.0 注里「垫按
        // .primary 派生」的旧判因就此更正：当年的深是
        // 字形＋标签同染的整体观感）。终审以 JJ 并排
        // 为准（垫明度/字形色逐项对 Muse）
        .tint(.primary)
        // 栏底板隐藏后，栏下露出的是 TabView 自己的
        // 背景——必须与当前格内容同一张底，否则栏下
        // 又是一块异色矩形。聊天格铺 ChatBackground-
        // Surface，其余格铺页底。
        .background {
            Group {
                if selection == .chat {
                    DesignTokens.chatBackground
                } else {
                    DesignTokens.pageBackground
                }
            }
            .ignoresSafeArea()
        }
        // 0.17.0（真机五修①附带，用户下令去掉）：滚动
        // 收起退役——0.4.1 为学 Muse 本体加的 .onScroll-
        // Down 最小化（commit 95ab47e）会把底栏缩成左下
        // 角一颗单图标胶囊（调研报告 Q2：该行为的设计
        // 结果、非渲染错误），改 .never 写死、底栏恒在
        .tabBarMinimizeBehavior(.never)
        // 0.4.3（§28.9，用户 11:22 点名）：变体锁改挂
        // 本层——TabView 宿主以**本层环境**构建底栏条
        // 目，0.4.1 把 .symbolVariant(.none) 挂在 Label
        // 字形子树里、宿主构建条目时根本读不到，选中
        // 态仍被系统换成 .fill 变体（11:10 真机截图实
        // 证）。根环境注入 .none 后全格全状态不变体；
        // tabLabel 内的 .symbolVariant(.none) 保留作第
        // 二道锁（单独无效、叠加无冲突）。0.4.5 起符号
        // 本体已换线条画法、本锁降为第二道防线（§30）
        // 0.34.0 更正：本层（TabView 外层）环境在
        // 0.33.1 真机仍判不够——用户 16:32 图证四格全
        // 实心含未选中态；按论坛调研，正解主锁改挂
        // tabLabel 本体（见 tabLabel 内 0.34.0 注），
        // 本行保留不动以保真机判读归因
        .environment(\.symbolVariants, .none)
        // 底栏 morph（Stringers 参考落点）：选中变化驱动弹簧，
        // 图标侧经 TabBarMorphIcon 逐帧取数；原生 TabView 不动。
        .onAppear { tabBarMorphEngine.select(tabID(for: selection)) }
        .onChange(of: selection) { _, newTab in
            tabBarMorphEngine.select(tabID(for: newTab))
        }
    }

    /// 底栏标签（0.4.1）：标题随 Label 进栏（原生形态），
    /// 字形锁 outline——.symbolVariant(.none) 禁系统在
    /// 选中态自动替换 .fill 变体（符号表本身 selected≡
    /// normal 是第一道锁、此处是呈现侧第二道锁）
    /// 0.4.3 纠正（§28.9）：第二道锁单独**无效**——底
    /// 栏条目由 TabView 宿主以根环境构建、本子树的环
    /// 境到不了构建处；有效锁在 tabView 的 TabView 根
    /// .environment(\.symbolVariants, .none)，此处保留
    /// 仅作叠加
    /// 0.22.0（用户亲点对标 Muse，视觉审计 T1）：纯图
    /// 标化——Label 走系统 .labelStyle(.iconOnly)（公开
    /// LabelStyle、非自绘借道）：标题文字退出视觉呈现
    /// 但仍留在标签里，VoiceOver 读题不靠它也另有下方
    /// accessibilityLabel 显式钉死四格名，无障碍名实
    /// 不丢。知情登记：HIG tab-bars 推荐带标签，本项是
    /// 用户以 Muse 为参照的知情产品选择（审计 T1 原
    /// 文）；选中段深浅由系统按 tint（.primary 定案）
    /// 派生、无官方单独调浅开关——去标签后段内只剩字
    /// 形，观感随之变浅，tint 不改灰（改灰会连字形一
    /// 起变灰、与 Muse 黑细字形反向）
    /// 0.32.0 口径更新（2A/案甲＋，用户逐条拍板）：上
    /// 句「.primary 定案」作废——根 tint 已收窄至各格
    /// 内容根、栏件回系统默认中性着色（见 tabView 内
    /// 0.32.0 注）；「tint 不改灰」的理由仍成立，故采
    /// 收窄作用域而非改色
    /// §403 口径更新（§382 定因后）：本函数图标已改
    /// 模板图资产（见 icon 处注）；标题/无障碍口径不
    /// 变。符号名（pair.normal）自此只供抽屉名单等栏
    /// 外消费者，底栏呈现与符号身份脱钩。
    private func tabLabel(_ pair: TabSymbolPair) -> some View {
#if ONEDAY_TABBAR_DIAG
        tabLabelBody(pair)
            .background {
                TabBarDiagEnvProbe(tabID: pair.id)
            }
#else
        tabLabelBody(pair)
#endif
    }

    private func tabLabelBody(_ pair: TabSymbolPair) -> some View {
        Label {
            Text(L10n.string(pair.title))
        } icon: {
            // §403（§382 B1 落地）：图标脱离 symbol 身
            // 份、改模板图资产——iOS 26 宿主在条目构建
            // 层注入的 fill 变体只作用于活 symbol image
            // （定因 DESIGN §403），普通模板图无从替
            // 换。资产由系统 CoreGlyphs 矢量母版按
            // 24pt light 标定生成（Scripts/make-tab-
            // assets.swift），画布＝符号原布局框、两态
            // 同图；原 L3 的 symbol 专属修饰（symbol-
            // Variant/symbolRenderingMode/.font）随之
            // 退役。结构钉测 TabBarTemplateAsset-
            // StructureTests 把守本处不得回归
            // Image(systemName:)。
            // 底栏 morph（Stringers 参考落点）：选中图标按 sel 弹簧
            // 做弹性位移＋抬升放大，未选中回落；按压走 plusPress。
            // 只包图标本体，Label／标题／无障碍口径不动。
            TabBarMorphIcon(
                engine: tabBarMorphEngine,
                tabID: pair.id,
                accessibilityLabel: L10n.string(pair.title)
            ) {
                if pair.asset.isEmpty {
                    Image(systemName: pair.normal)
                } else {
                    Image(pair.asset)
                }
            }
        }
        .labelStyle(.iconOnly)
        // 0.34.0（底栏填充正解，论坛调研 tabbar-fill-
        // forum-research-20261110.md）：WWDC24 session
        // 10147 官方机制——标签栏宿主对 symbol image
        // 统一自动选 fill 变体、与选中态无关；
        // .symbolVariant(.none) 是累积语义、清不掉宿
        // 主注入的 fill（先前两道锁打错靶子的根因）。
        // 唯一清除法是给 symbolVariants 环境**赋值**
        // .none，且必须罩住标签渲染点：生产库 call-
        // stack/react-native-bottom-tabs 的 noneSymbol-
        // Variant() 正是挂在 TabItem（label 视图）上、
        // 不在 TabView 本体修饰链里。OneDay 此前只试
        // 过 label 内累积修饰与 TabView 外层环境（后者
        // 0.33.1 真机 16:32 图证仍全格实心、判够不着
        // 渲染点）；本版把赋值环境改挂 label 本体为
        // 主锁。TabView 外层环境与 label 内 .symbol-
        // Variant 保留不动（无冲突，且保真机判读归
        // 因：若本版回描边、功劳只可能来自本处新增）。
        // CI 侧无法证伪/证实此项，终审仍以 JJ 真机逐
        // 格对 Muse 为准；本版判死则转备选 B（四字
        // 形导出模板图资产、脱离 symbol 身份）
        // §403 后记：预注册决策树已走完——真机定因判
        // A 案（环境直赋）不足恃、B1 模板资产已落地
        // （见 tabLabel icon 处注），本行自此降为防线
        // 保留（对资产图无作用、对未来混入的 symbol
        // 仍生效），与 TabView 外层 L1 同口径。
        .environment(\.symbolVariants, .none)
        .accessibilityLabel(L10n.string(pair.title))
    }
}

