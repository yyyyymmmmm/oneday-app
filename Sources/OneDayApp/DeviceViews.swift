import EventKit
import EventKitUI
import OneDayCore
import OneDayDesign
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 本机连接器详情页组（0.34.0 批一，设计档 §6.2 通
/// 用骨架）：状态头 → 内容区（逐件形态）。被拒/
/// 未授权时内容区换降级说明、不留空白页；每次进
/// 页重读系统权限（不缓存上次的绿）。0.36.18 起
/// 记录型五件的状态头只剩领头段（大图标＋名称＋
/// 一句副题）——权限开关/状态字/日志在同步区
/// （DeviceSyncViews），授权区、通道状态区与页尾
/// 口径脚注整组退役；健康/家庭保持原双层状态头
/// （权限开关＋允许调用＋通道状态）不动。
/// 0.36.3（详情页语法重做，用户 18:05 点名）：状
/// 态头按五段式模板重排——瓷砖＋名称＋一句话能力
/// 领头（居中）、系统权限行带可操作控件（S4）、
/// 开关副文压一行、门面口径下沉节脚注；三页撤
/// .navigationTitle 居中标题、内容领头。
///
/// 诚实边界（本版）：设备会话在线只说明手机侧通道
/// 活着；Hermes 侧工具门面注册留收官窗口——状态头
/// 与总览页都明说「智能体实际调用待服务器侧开通」，
/// 不许写成已可调用。

/// Color(hex:) 单源已迁至 OneDayDesign/Palette.swift（public），
/// 本文件留指引不留第二份定义（两模块同签名会歧义）。

// MARK: - 设备五件图标（0.36.5，宪法 §4 修订）
// 0.36.0 的「白底＋SF 字形」瓷砖退役：宪法 §4 已
// 于 2026-11-10 19:19 经用户批准修订——指称具体
// 苹果系统应用时按官方构图自绘复刻（§4 第三源
// (a)、禁仿绘的唯一例外）。五件全部代码矢量自
// 绘，构图与色值以官方商店 artwork 设计期采样对
// 版（采样值见调研报告 apple-app-icons-research
// §5 与本轮像素实测）；商店原图只作对版、禁入
// 包。台账 D 节按「自绘复刻」如实登记。
// 健康一件与调研旧口径有出入：现行官方图为粉红
// 渐变心、心内无白色心电折线（像素实测无折线、
// 两条独立检索描述同此）——按现行官方图画渐变
// 心、不画折线；旧口径「红心＋白折线」是经典款
// 印象，若真机主屏幕为经典款再按实拍改。

struct DeviceAppIconView: View {
    let source: DeviceSourceID
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            baseColor
            artwork
        }
        .frame(width: size, height: size)
        .clipShape(iconShape)
        .overlay {
            iconShape.strokeBorder(DesignTokens.separator, lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }

    private var iconShape: RoundedRectangle {
        RoundedRectangle(
            cornerRadius: size * 0.26, style: .continuous
        )
    }

    private var baseColor: Color {
        // 三件皆白底（图标是固定 artwork、深浅模式
        // 同值，与真实应用图标同理）
        return DesignTokens.highlightWhite
    }

    @ViewBuilder
    private var artwork: some View {
        switch source {
        case .calendar: calendarArtwork
        case .reminders: remindersArtwork
        case .location: locationArtwork
        }
    }






    // 日常面五件（设备扩容批四）：同样无对应的系统
    // 应用图标可复刻（定位/媒体库虽有系统应用，这
    // 里的条目是「能力」不是那个应用本身），沿批三
    // 自绘语汇——彩色圆角底＋白色 SF 字形
    private var locationArtwork: some View {
        glyphArtwork(
            colorHex: DesignTokens.tileLocationHex, symbol: "location.fill",
            scale: 0.42
        )
    }





    /// 彩底白字形瓷砖（批二通知/打开目标同款构图，
    /// 批三五件共用一个构造、不许各画一份走样）
    private func glyphArtwork(
        colorHex: UInt32, symbol: String, scale: CGFloat
    ) -> some View {
        ZStack {
            RoundedRectangle(
                cornerRadius: size * 0.22, style: .continuous
            )
            .fill(Color(hex: colorHex))
            .frame(width: size * 0.78, height: size * 0.78)
            Image(systemName: symbol)
                .font(.system(size: size * scale))
                .foregroundStyle(DesignTokens.onAccent)
        }
        .frame(width: size, height: size)
    }




    // 日历：白底＋红色星期（上部）＋黑色大日期，
    // 且是动态真实日期——TimelineView 每日刷新，
    // 星期/日期取渲染当日（与系统日历图标同理）
    private var calendarArtwork: some View {
        TimelineView(
            .periodic(
                from: Calendar.current.startOfDay(for: .now),
                by: 24 * 60 * 60
            )
        ) { context in
            VStack(spacing: 0) {
                Text(weekdayText(context.date))
                    .font(.system(size: size * 0.19, weight: .semibold))
                    .foregroundStyle(DesignTokens.danger)
                    .padding(.top, size * 0.08)
                Text(dayText(context.date))
                    .font(.system(size: size * 0.5, weight: .light))
                    .foregroundStyle(DesignTokens.scrimBlack)
            }
            .frame(width: size, height: size, alignment: .top)
        }
    }

    private static let weekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEE")
        return formatter
    }()

    private func weekdayText(_ date: Date) -> String {
        Self.weekdayFormatter.string(from: date)
    }

    private func dayText(_ date: Date) -> String {
        let day = Calendar.current.component(.day, from: date)
        return String(day)
    }

    // 提醒事项：白底三行——圆点自上而下蓝（采样
    // ≈ #0195FF）/红 #FF3B30/橙 #FF9500＋浅灰
    // 横线（圆点取实心，官方图的玻璃环光泽省）
    private var remindersArtwork: some View {
        let rows: [(y: CGFloat, color: Color)] = [
            (0.28, DesignTokens.accent),
            (0.50, DesignTokens.danger),
            (0.72, DesignTokens.warning),
        ]
        return ZStack {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                Circle()
                    .fill(row.color)
                    .frame(width: size * 0.16, height: size * 0.16)
                    .position(x: size * 0.24, y: size * row.y)
                RoundedRectangle(cornerRadius: size * 0.04)
                    .fill(DesignTokens.separator)
                    .frame(width: size * 0.40, height: size * 0.075)
                    .position(x: size * 0.61, y: size * row.y)
            }
        }
        .frame(width: size, height: size)
    }




    /// 文件夹后板（100×100 设计盒：左上凸耳＋主体）
    private func folderBackPath(in rect: CGRect) -> Path {
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(
                x: rect.minX + x / 100 * rect.width,
                y: rect.minY + y / 100 * rect.height
            )
        }
        var path = Path()
        path.move(to: pt(8, 80))
        path.addLine(to: pt(8, 28))
        path.addLine(to: pt(42, 28))
        path.addLine(to: pt(50, 38))
        path.addLine(to: pt(92, 38))
        path.addLine(to: pt(92, 80))
        path.closeSubpath()
        return path
    }

    /// 文件夹前盖（100×100 设计盒：上宽下窄的梯形）
    private func folderFrontPath(in rect: CGRect) -> Path {
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(
                x: rect.minX + x / 100 * rect.width,
                y: rect.minY + y / 100 * rect.height
            )
        }
        var path = Path()
        path.move(to: pt(4, 46))
        path.addLine(to: pt(96, 46))
        path.addLine(to: pt(89, 84))
        path.addLine(to: pt(11, 84))
        path.closeSubpath()
        return path
    }
}

// MARK: - 状态头（五件共用）

struct DeviceStatusHeader: View {
    @Environment(AppState.self) private var appState
    let source: DeviceSourceID

    private var controller: DeviceSessionController { appState.deviceSession }
    private var descriptor: DeviceSourceDescriptor {
        DeviceSourceDirectory.descriptor(source)
    }
    private var permission: DevicePermissionState {
        controller.permissions[source] ?? .notDetermined
    }
    /// 五件记录型数据集走「权限即同步」终形态
    /// （0.36.18）：状态头只出领头段；健康/家庭不
    /// 在此列、保持原双层呈现不动
    private var syncDataset: DeviceSyncDataset? {
        DeviceSyncDataset.fromSource(source)
    }

    /// 通道脚注（0.36.10，只剩健康/家庭用）：只由
    /// 本地可验事实拼——系统权限、调用开关、设备
    /// 会话在线三件，与目录行状态字同源同口径，不
    /// 许再出现 App 验不了的服务端状态宣称
    private var supportsNativeContextInjection: Bool {
        source == .location || source == .calendar || source == .reminders
    }

    private var channelNote: String {
        guard permission.isUsable else {
            return "系统权限未开：首次在聊天中问到相关内容时，有天会按需自动向你申请，或在此直接开启。"
        }
        guard controller.agentCallEnabled[source] ?? false else {
            return "「允许智能体调用」开关已关：聊天发送时不会读取或附带本项数据。"
        }
        if supportsNativeContextInjection {
            return "单一权限真源已就绪：聊天中问到附近、天气、路线、日程或提醒时，有天会自动附带本机实时上下文，无需额外设备桥。"
        }
        if controller.sessionOnline {
            return "设备会话在线：智能体发来调用时，这台手机现读现回。"
        }
        return "纯原生 Hermes 模式下本项仅用于 App 内本地查看与操作。"
    }

    var body: some View {
        Group {
            // 领头段（0.36.3，详情页语法五段式）：
            // 居中大真图标（苹果画法瓷砖 64）→名称→
            // 一句话说明。旧设置式分组头＋居中导航
            // 标题退役（对照授权页参考图）。
            // 0.36.18：记录型五件的副题换成副本口径
            // 一句（Core detailSubtitle）——副本在
            // 哪、谁来查、授权后自动同步，一句说清，
            // 本页不再出现第二段口径文字
            Section {
                VStack(spacing: OneDayMetrics.spacingS) {
                    DeviceAppIconView(source: source, size: 64)
                    Text(descriptor.name)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .multilineTextAlignment(.center)
                    Text(
                        syncDataset != nil
                            ? DeviceSyncPresentation.detailSubtitle
                            : descriptor.blurb
                    )
                    .font(.callout)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, OneDayMetrics.spacingSM)
            }
            .listRowBackground(Color.clear)

            if syncDataset == nil {
                // 健康/家庭（批二）保持原双层呈现不
                // 动：权限开关＋允许调用＋通道状态。
                // 剪贴板/文件（扩容批一）无系统权限：
                // 不画假的「系统权限」行，只剩调用开
                // 关这一个门，卡内一句说清区别
                Section {
                    if permission != .notApplicable {
                        permissionRow
                    }
                    Toggle(isOn: agentCallBinding) {
                        VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                            Text("允许智能体调用")
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                            // 0.36.3：副文压到一行短文案
                            // （capabilityLine），长说明
                            // agentNote 不再成段塞卡
                            Text(descriptor.capabilityLine)
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    if permission == .notApplicable {
                        Text("这一件没有系统权限可开可关：这个开关就是唯一的门，关掉后智能体就读不到、也写不了。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                } header: {
                    headerText("授权与调用")
                }
                .listRowBackground(DesignTokens.rowBackground)

                Section {
                    detailRow(
                        supportsNativeContextInjection ? "连接方式" : "设备会话",
                        supportsNativeContextInjection
                            ? ((permission.isUsable && (controller.agentCallEnabled[source] ?? false)) ? "本机上下文直连 · 已就绪" : "未放行")
                            : (controller.sessionOnline ? "在线" : "仅本机模式")
                    )
                    if let entry = controller.lastCallEntries[source] {
                        detailRow("最近调用", entry.summaryLine)
                        detailRow(
                            "调用时刻",
                            DisplayDate.dateTime(
                                Date(timeIntervalSince1970: entry.at)
                            )
                        )
                        detailRow("调用工具", entry.tool)
                    } else {
                        detailRow("最近调用", "暂无调用记录")
                    }
                    if let error = controller.sessionError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.danger)
                    }
                } header: {
                    headerText("通道状态")
                } footer: {
                    // 0.36.10（判词 3/4 口径统一）：脚
                    // 注由本地可验事实动态拼（channel-
                    // Note），与目录行 DeviceRowStatus
                    // 同源同口径；服务端状态 App 验不
                    // 了、不许写
                    Text(channelNote)
                }
                .listRowBackground(DesignTokens.rowBackground)
            }
            // 记录型五件：本组件到领头段为止——权限
            // 开关、状态字与日志由 DeviceSyncSection
            // 承接，授权区/通道状态区整组退役（用户
            // 00:03 定版：只剩一个开关）
        }
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    /// 系统权限行（0.36.5，用户 19:03 点名改开关
    /// 式控件；0.36.3 的「去开启/去设置」按钮与整
    /// 行点按式退役，S4「权限行须带动作」的口径由
    /// 开关承接）：样式是开关、行为不造假——平台
    /// 实情：应用内关不掉已授出的系统权限。落法：
    /// · 未定：拨开→触发系统权限请求（request-
    ///   Access 走真实授权流并回读状态，开关随真
    ///   实结果落位、不预先假开）；
    /// · 被拒/受限/仅写入：开关呈关态，拨开→跳系
    ///   统设置（系统不再弹请求框，只能去设置开）；
    /// · 已授权/有限：开关呈开态，拨关→跳系统设
    ///   置由用户在系统侧关，App 不假装已关。
    /// 状态文案（permission.label）留在标题右侧如
    /// 实报态。与下方「允许智能体调用」是两个独
    /// 立开关：系统权限（系统层）vs 应用内授权
    /// （续编 S3 双层语义），互不联动、各自落账。
    private var permissionRow: some View {
        Toggle(isOn: permissionBinding) {
            HStack(spacing: OneDayMetrics.spacingSM) {
                permissionTitle
                Text(permission.label)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }

    private var permissionBinding: Binding<Bool> {
        Binding(
            get: { permission.isUsable },
            set: { newValue in
                if newValue {
                    switch permission {
                    case .notDetermined:
                        Task {
                            await controller.requestAccess(for: source)
                        }
                    case .denied, .restricted, .writeOnly:
                        openSystemSettings()
                    case .granted, .limited:
                        break
                    case .notApplicable:
                        // 无系统权限两件不渲染权限行，
                        // 此臂仅为穷尽（不会走到）
                        break
                    }
                } else if permission.isUsable {
                    openSystemSettings()
                }
            }
        )
    }

    private var permissionTitle: some View {
        Text("系统权限")
            .font(.rowTitleL)
            .foregroundStyle(DesignTokens.primaryText)
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private var agentCallBinding: Binding<Bool> {
        Binding(
            get: { controller.agentCallEnabled[source] ?? false },
            set: { controller.setAgentCallEnabled(source, $0) }
        )
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Text(title)
                .font(.rowTitleL)
                .foregroundStyle(DesignTokens.primaryText)
            Spacer(minLength: OneDayMetrics.spacingS)
            Text(value)
                .font(.rowTitleL)
                .foregroundStyle(DesignTokens.secondaryText)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }
}

/// 授权卡相位在总览镜像行上的状态字（§244）
private func permissionCardPhaseLine(
    _ phase: PermissionCardPhase
) -> String {
    switch phase {
    case .primer, .asking: return "等你确认"
    case .blocked: return "还没打开"
    case .parked: return "先放着了"
    case .switchOff: return "差开开关"
    case .resuming: return "正在接着办"
    case .done: return "已办完"
    case .declined: return "已算了"
    case .expired: return "已作废"
    case .failed: return "没办成"
    }
}

private func headerText(_ title: String) -> some View {
    Text(title)
        .font(.sectionLabel)
        .foregroundStyle(DesignTokens.secondaryText)
        .textCase(nil)
}

private let deviceRowInsets = OneDayMetrics.settingsRowInsets

/// 未授权/被拒时的降级说明（内容区替换，不留空白页）
struct DevicePermissionGate: View {
    let source: DeviceSourceID
    let permission: DevicePermissionState

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                Text(gateTitle)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Text(gateMessage)
                    .font(.callout)
                    .foregroundStyle(DesignTokens.secondaryText)
                if source == .calendar, permission == .writeOnly {
                    Text("在系统设置里改成「完全访问」后，这里就能看到安排。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .padding(.vertical, OneDayMetrics.spacingS)
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(deviceRowInsets)
    }

    private var gateTitle: String {
        switch permission {
        case .notDetermined: return "还没有授权"
        case .denied, .restricted: return "系统权限被拒"
        case .writeOnly: return "当前只有写入权限"
        default: return "暂不可用"
        }
    }

    /// 降级说明（0.36.3 瘦身）：一句事实＋一个下
    /// 一步，不成段（续编 S11 空态句式同理）。
    /// 0.36.18：指路对象改成上方那一个权限开关
    /// 批二两件是动作型（设闹钟/发通知），未定文案
    /// 的动词随件走，不许拿「读取」糊弄动作权限
    private var gateVerb: String { "读取" }

    private var gateMessage: String {
        let name = DeviceSourceDirectory.descriptor(source).name
        switch permission {
        case .notDetermined:
            return "打开上方那一个开关，系统会问你是否允许\(gateVerb)\(name)。"
        case .denied, .restricted:
            return "打开上方那一个开关会跳到系统设置，在那里打开\(name)权限后即可。"
        case .writeOnly:
            return "当前只有写入权限，看不到已有安排。"
        default:
            return "当前状态下读不到数据。"
        }
    }
}

/// sheet 内禁用下拉刷新（0.36.5）：详情以 sheet
/// 呈现时下拉手势归 sheet 的交互式关闭——
/// refreshable 在场会先行截走下拉，用户 19:08 点
/// 名的「下拉返回不了」实因在此；push 呈现（设
/// 置页）无此冲突、保留下拉刷新。三页详情共用
struct RefreshableIfEnabled: ViewModifier {
    let enabled: Bool
    // 隔离标注：refreshable 的 action 形参要
    // @Sendable，全局 actor 隔离的函数值可直接转
    // 入；三页的 load 本就跑在 MainActor（视图上
    // 下文），标注只是把既成事实写明
    let action: @MainActor () async -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.refreshable(action: action)
        } else {
            content
        }
    }
}

// MARK: - 日历详情（议程形态，今起 14 天）

/// 议程按日分组（具名结构体承 ForEach 的 Identifiable）
private struct AgendaDayGroup: Identifiable {
    let day: Date
    let events: [DeviceAgendaEvent]
    var id: Date { day }
}

struct CalendarDetailView: View {
    @Environment(AppState.self) private var appState
    /// sheet 呈现标记（0.36.5）：为真时禁下拉刷新、
    /// 下拉归 sheet 关闭；默认 false（push 路径）
    var inSheet: Bool = false
    @State private var days: [AgendaDayGroup] = []
    @State private var showNewEvent = false

    private var controller: DeviceSessionController { appState.deviceSession }
    private var permission: DevicePermissionState {
        controller.permissions[.calendar] ?? .notDetermined
    }

    var body: some View {
        List {
            DeviceStatusHeader(source: .calendar)
            DeviceSyncSection(source: .calendar)
            if permission.isUsable {
                agendaSections
            } else {
                DevicePermissionGate(source: .calendar, permission: permission)
            }
        }
        .settingsListLayout()
        // 0.36.3：撤居中标题，领头段（瓷砖＋名称）即页头
        .toolbar {
            if permission.isUsable {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showNewEvent = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建日程")
                }
            }
        }
        .fullScreenCover(isPresented: $showNewEvent) {
            EventEditView(
                store: controller.dispatcher.events.store
            ) {
                showNewEvent = false
                load()
            }
        }
        .task { load() }
        .modifier(
            RefreshableIfEnabled(enabled: !inSheet) { load() }
        )
    }

    @ViewBuilder
    private var agendaSections: some View {
        if days.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("接下来 14 天没有安排。", systemImage: "calendar")
                }
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(deviceRowInsets)
        }
        ForEach(days) { group in
            Section {
                if group.events.isEmpty {
                    Text("这一天没有安排")
                        .font(.callout)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                ForEach(group.events) { event in
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        Circle()
                            .fill(Color(hex: event.calendarColorHex))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                            Text(event.title)
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                            Text(eventSubline(event))
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
            } header: {
                headerText(dayTitle(group.day))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(deviceRowInsets)
        }
    }

    private func eventSubline(_ event: DeviceAgendaEvent) -> String {
        // 0.42.0：时刻走 DisplayDate 唯一格式器
        var text = event.isAllDay
            ? L10n.string("全天")
            : "\(DisplayDate.timeOnly(event.start)) – \(DisplayDate.timeOnly(event.end))"
        text += " · \(event.calendarName)"
        if let location = event.location, !location.isEmpty {
            text += " · \(location)"
        }
        return text
    }

    private func dayTitle(_ day: Date) -> String {
        // 0.42.0：「M月d日 星期X」走系统格式器字段
        // 拼装（钉界面语言、字段序随语言）；今天/明
        // 天前缀走目录模板
        let calendar = Calendar.current
        let style = Date.FormatStyle(
            locale: AppLocale.uiLocale, calendar: calendar,
            timeZone: calendar.timeZone
        )
        let styled = day.formatted(style.month().day().weekday(.wide))
        if calendar.isDateInToday(day) {
            return L10n.format("今天 · %@", styled)
        }
        if calendar.isDateInTomorrow(day) {
            return L10n.format("明天 · %@", styled)
        }
        return styled
    }

    private func load() {
        guard permission.isUsable else {
            days = []
            return
        }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        let end = calendar.date(byAdding: .day, value: 14, to: start) ?? start
        let events = controller.dispatcher.events.events(from: start, to: end)
        var grouped: [Date: [DeviceAgendaEvent]] = [:]
        for event in events {
            grouped[calendar.startOfDay(for: event.start), default: []]
                .append(event)
        }
        var ordered: [AgendaDayGroup] = grouped
            .map { AgendaDayGroup(day: $0.key, events: $0.value) }
            .sorted { $0.day < $1.day }
        // 「今天」组恒在（没安排也显一行空态，设计档口径）
        if grouped[start] == nil {
            ordered.insert(AgendaDayGroup(day: start, events: []), at: 0)
        }
        days = ordered
    }
}

/// 系统新建日程编辑器（EKEventEditViewController 桥）
private struct EventEditView: UIViewControllerRepresentable {
    let store: EKEventStore
    var onFinish: () -> Void

    func makeUIViewController(
        context: Context
    ) -> EKEventEditViewController {
        let controller = EKEventEditViewController()
        controller.eventStore = store
        controller.editViewDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(
        _ uiViewController: EKEventEditViewController,
        context: Context
    ) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
        func eventEditViewController(
            _ controller: EKEventEditViewController,
            didCompleteWith action: EKEventEditViewAction
        ) {
            onFinish()
        }
    }
}

// MARK: - 提醒详情（按清单分组，未完成在前）

struct RemindersDetailView: View {
    @Environment(AppState.self) private var appState
    /// sheet 呈现标记（0.36.5）：同 CalendarDetailView
    var inSheet: Bool = false
    @State private var items: [DeviceReminderItem] = []
    @State private var showAdd = false
    @State private var actionError: String?

    private var controller: DeviceSessionController { appState.deviceSession }
    private var permission: DevicePermissionState {
        controller.permissions[.reminders] ?? .notDetermined
    }

    private var incomplete: [DeviceReminderItem] {
        items.filter { !$0.isCompleted }
    }

    private var listNames: [String] {
        var seen: [String] = []
        for item in incomplete where !seen.contains(item.listName) {
            seen.append(item.listName)
        }
        return seen
    }

    var body: some View {
        List {
            DeviceStatusHeader(source: .reminders)
            DeviceSyncSection(source: .reminders)
            if permission.isUsable {
                reminderSections
            } else {
                DevicePermissionGate(
                    source: .reminders, permission: permission
                )
            }
            if let actionError {
                Section {
                    Text(actionError)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(deviceRowInsets)
            }
        }
        .settingsListLayout()
        // 0.36.3：撤居中标题，领头段（瓷砖＋名称）即页头
        .toolbar {
            if permission.isUsable {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建提醒")
                }
            }
        }
        .sheet(isPresented: $showAdd) {
            AddReminderView {
                showAdd = false
                Task { await load() }
            }
            .presentationDetents([.medium, .large])
        }
        .task { await load() }
        .modifier(
            RefreshableIfEnabled(enabled: !inSheet) { await load() }
        )
    }

    @ViewBuilder
    private var reminderSections: some View {
        if incomplete.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("没有未完成的提醒。", systemImage: "checklist")
                }
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(deviceRowInsets)
        }
        ForEach(listNames, id: \.self) { listName in
            let group = incomplete.filter { $0.listName == listName }
            Section {
                ForEach(group) { item in
                    reminderRow(item)
                }
            } header: {
                headerText("\(listName) · \(group.count) 项未完成")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(deviceRowInsets)
        }
    }

    private func reminderRow(_ item: DeviceReminderItem) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Button {
                Task { await toggle(item) }
            } label: {
                Image(systemName: "circle")
                    .font(.system(size: FrameworkIcon.tabGlyphSize))
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("勾完成：\(item.title)")
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(item.title)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                if let subline = reminderSubline(item) {
                    Text(subline)
                        .font(.footnote)
                        .foregroundStyle(
                            item.isOverdue ? DesignTokens.danger
                                : DesignTokens.secondaryText
                        )
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }

    private func reminderSubline(_ item: DeviceReminderItem) -> String? {
        guard let due = item.due else { return nil }
        // 0.42.0：日期时刻走 DisplayDate 绝对档；
        // 过期句模板走目录（键「已过期 %lld 天 · %@」
        // 等一组）
        let stamp = DisplayDate.absoluteDateTime(due)
        if item.isOverdue {
            let days = Calendar.current.dateComponents(
                [.day], from: due, to: Date()
            ).day ?? 0
            return days > 0
                ? L10n.format("已过期 %@ 天 · %@", String(days), stamp)
                : L10n.format("已过期 · %@", stamp)
        }
        return stamp
    }

    private func toggle(_ item: DeviceReminderItem) async {
        do {
            _ = try controller.dispatcher.events.setReminderCompleted(
                id: item.id, completed: true
            )
            actionError = nil
        } catch let error as DeviceToolError {
            actionError = error.message
        } catch {
            actionError = "勾完成失败"
        }
        await load()
    }

    private func load() async {
        guard permission.isUsable else {
            items = []
            return
        }
        items = await controller.dispatcher.events.reminderItems()
    }
}

/// 新建提醒小表（本地动作：标题＋可选到期）
private struct AddReminderView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var hasDue = false
    @State private var due = Date().addingTimeInterval(3600)
    @State private var errorLine: String?
    var onDone: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("提醒标题", text: $title)
                Toggle("设到期时间", isOn: $hasDue)
                if hasDue {
                    DatePicker(
                        "到期", selection: $due,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                }
                if let errorLine {
                    Text(errorLine)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                }
            }
            .settingsFormLayout()
            .navigationTitle("新建提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .disabled(
                            title.trimmingCharacters(
                                in: .whitespaces
                            ).isEmpty
                        )
                }
            }
        }
        .fullscreenPopBridge()
    }

    private func save() {
        do {
            try appState.deviceSession.dispatcher.events
                .createReminderSimple(
                    title: title.trimmingCharacters(in: .whitespaces),
                    due: hasDue ? due : nil
                )
            onDone()
            dismiss()
        } catch let error as DeviceToolError {
            errorLine = error.message
        } catch {
            errorLine = "新建失败"
        }
    }
}

// MARK: - 设备与权限总览（设置页入口，设计档 §6.3）

/// 设备与权限页（台账 198 收敛 S1 后）：只管本页的
/// 授权/数据切面——等你确认的授权卡镜像、通道状态、
/// 数据同步总览（五件副本状态与删除入口，行点进各
/// 件详情走共用 DeviceDetailDestination）。「你的设
/// 备」名单不在本页复刻：名单正主是连接器页（同一
/// 份 DeviceSourceDirectory 名单数据、详情同源），
/// 本页旧名单段（第二张列表页）已撤除
struct DevicePermissionsView: View {
    @Environment(AppState.self) private var appState
    @State private var showDeleteAllConfirm = false
    @State private var deleteAllNote: String?

    private var controller: DeviceSessionController { appState.deviceSession }

    var body: some View {
        List {
            // §244 P-6 镜像：有授权卡等着时总览页如实
            // 显形（只读镜像，处理在对话里）——不让卡
            // 只活在聊天流里就找不回来
            if controller.permissionFlow.hasVisibleCards {
                Section {
                    ForEach(controller.permissionFlow.cards) { card in
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            Image(
                                systemName: DeviceSourceDirectory
                                    .descriptor(card.source).tileSymbol
                            )
                            .foregroundStyle(DesignTokens.accent)
                            Text(DeviceSourceDirectory.descriptor(card.source).name)
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                            Spacer(minLength: OneDayMetrics.spacingS)
                            Text(permissionCardPhaseLine(card.phase))
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    }
                } header: {
                    headerText("等你确认")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(deviceRowInsets)
            }
            // 纯原生单一权限真源总览（替代已退役的旧设备桥副本同步区）
            Section {
                ForEach([DeviceSourceID.location, .calendar, .reminders], id: \.self) { source in
                    let perm = controller.permissions[source] ?? .notDetermined
                    let allowed = perm.isUsable && (controller.agentCallEnabled[source] ?? false)
                    NavigationLink {
                        DeviceDetailDestination(source: source)
                    } label: {
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            SettingsRowIcon(symbol: DeviceSourceDirectory.descriptor(source).tileSymbol)
                            Text(DeviceSourceDirectory.descriptor(source).name)
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                            Spacer()
                            Text(allowed ? "已就绪" : (perm.isUsable ? "开关已关" : perm.label))
                                .font(.footnote)
                                .foregroundStyle(allowed ? DesignTokens.successText : DesignTokens.secondaryText)
                        }
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    }
                }
            } header: {
                headerText("设备权限")
            } footer: {
                Text("选择一项以管理系统权限和智能体访问。")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(deviceRowInsets)
            Section {
                DeviceConnectCardView()
            } header: {
                headerText("智能体设备工具")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(deviceRowInsets)
        }
        .settingsListLayout()
        .navigationTitle("设备与权限")
        .modifier(SettingsDetailTitle())
        .confirmAlert(
            isPresented: $showDeleteAllConfirm,
            title: "删掉服务器上的全部同步副本？",
            message: "删的是你服务器上的五份副本；手机上的数据、系统权限都不动。删完智能体就查不到这些清单了。",
            actionTitle: "删除"
        ) {
            Task {
                let ok = await appState.deviceSync
                    .deleteAllCopies(config: appState.config)
                deleteAllNote = ok
                    ? "已删除。权限还开着的件，下次打开 App 会自动重新同步回来。"
                    : "没删成，检查服务器连接后再试。"
            }
        }
        .task {
            controller.refreshPermissions()
            await appState.deviceSync.refreshStatus(
                config: appState.config
            )
        }
    }

    private func syncSegment(_ dataset: DeviceSyncDataset) -> String {
        DeviceSyncPresentation.segment(
            dataset: dataset,
            status: appState.deviceSync.statuses[dataset],
            authorized: DeviceSyncControl.agentCanQuery(
                permission: controller.permissions[dataset.sourceID]
                    ?? .notDetermined
            ),
            now: Date()
        )
    }

    // MARK: 健康面（§468，规格 A-1/A-4/A-5）

    /// 健康级取数：时刻以服务端副本回读为准（桥
    /// 状态优先、本地回执兜底，两者同源于桥回执），
    /// 权限以系统现读为准
    private func healthLevel(
        _ dataset: DeviceSyncDataset
    ) -> SyncHealthLevel {
        let sync = appState.deviceSync
        let syncedAt = sync.statuses[dataset]?.syncedAt
            ?? sync.receipts[dataset].map {
                Date(timeIntervalSince1970: $0.syncedAt)
            }
        let permission = controller.permissions[dataset.sourceID]
            ?? .notDetermined
        return DeviceSyncHealth.level(
            syncedAt: syncedAt,
            permissionUsable: permission.isUsable, now: Date()
        )
    }

    private func healthDot(_ dataset: DeviceSyncDataset) -> some View {
        let color: Color = switch healthLevel(dataset) {
        case .green: DesignTokens.success
        case .yellow: DesignTokens.warning
        case .red: DesignTokens.dangerFill
        }
        return Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }

    /// 行尾文案：最近失败的人话原因优先（规格
    /// A-1），没有失败才回状态字
    private func healthLine(_ dataset: DeviceSyncDataset) -> String {
        if let error = appState.deviceSync.lastErrors[dataset],
           !error.isEmpty
        {
            return error
        }
        return syncSegment(dataset)
    }

    private func healthLineColor(
        _ dataset: DeviceSyncDataset
    ) -> Color {
        appState.deviceSync.lastErrors[dataset] != nil
            ? DesignTokens.danger : DesignTokens.secondaryText
    }

    /// 行内「立即同步」（规格 A-4）：只推这一件；
    /// 同步中转圈，完成回读时刻判成败、失败原因
    /// 落本行红字（manualSync 内落账）
    @ViewBuilder
    private func manualSyncButton(
        _ dataset: DeviceSyncDataset
    ) -> some View {
        if appState.deviceSync.isRunning(dataset) {
            ProgressView()
        } else {
            Button {
                Task {
                    await appState.deviceSync.manualSync(
                        dataset, config: appState.config
                    )
                }
            } label: {
                Text("立即同步")
                    .font(.footnote)
            }
            .buttonStyle(.borderless)
        }
    }

}

// MARK: - 定位详情（设备扩容批四）

/// 定位详情：状态头（真系统权限、权限开关终形态）
/// ＋本地试一次区——亲手点一次现读当前位置，把地
/// 名与精度如实显出来（与工具同一条引擎路）。没
/// 有后台定位这回事，文案与名册口径一致
struct LocationDetailView: View {
    @Environment(AppState.self) private var appState
    @State private var note: String?

    private var controller: DeviceSessionController {
        appState.deviceSession
    }
    private var permission: DevicePermissionState {
        controller.permissions[.location] ?? .notDetermined
    }

    var body: some View {
        List {
            DeviceStatusHeader(source: .location)
            if permission.isUsable {
                Section {
                    Button("看看我现在在哪") { locateLocal() }
                    if let note {
                        Text(note)
                            .font(.callout)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                } header: {
                    headerText("在这台手机上试一次")
                } footer: {
                    Text("只现读这一次，不做后台定位、不存位置副本。")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(deviceRowInsets)
            } else {
                DevicePermissionGate(
                    source: .location, permission: permission
                )
            }
        }
        .settingsListLayout()
    }

    private func locateLocal() {
        Task {
            do {
                let result = try await controller.dispatcher
                    .location.currentResult(LocationCurrentArgs())
                if case .object(let object) = result {
                    let placeName = object["placeName"]?.stringValue
                    let address = object["address"]?.stringValue
                    let lat = object["latitude"]?.numberValue
                    let lon = object["longitude"]?.numberValue
                    ClientDeviceContextInjector.recordResolvedLocation(
                        placeName: placeName,
                        address: address,
                        latitude: lat,
                        longitude: lon
                    )
                    let place = placeName ?? address
                    var accuracyText = ""
                    if case .number(let meters)? =
                        object["accuracyMeters"] {
                        accuracyText =
                            "（精度约 \(Int(meters.rounded())) 米）"
                    }
                    note = (place ?? "已读到坐标，但没查到地名")
                        + accuracyText
                }
            } catch let error as DeviceToolError {
                note = error.message
            } catch {
                note = error.localizedDescription
            }
        }
    }
}
