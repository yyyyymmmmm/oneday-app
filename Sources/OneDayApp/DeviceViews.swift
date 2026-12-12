import EventKit
import EventKitUI
import OneDayCore
import OneDayDesign
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// 设备权限总览按能力列出一次。系统访问、天天读取与修改授权分别在详情管理。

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

// MARK: - 本机权限详情

/// 系统访问与当前账号的助手授权相互独立。界面观察既有偏好键，
/// 更改仍统一走控制器和 DevicePreferences，包括关闭读取时撤销修改。
private struct DeviceAccessControls: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage private var readEnabled: Bool
    @AppStorage private var writeEnabled: Bool
    @State private var requesting = false
    let source: DeviceSourceID?
    let tool: String

    init(source: DeviceSourceID?) {
        self.source = source
        let key = source?.rawValue ?? "appearance"
        tool = key
        _readEnabled = AppStorage(wrappedValue: false, DevicePreferences.grantKey(key))
        _writeEnabled = AppStorage(wrappedValue: false, DevicePreferences.grantKey(key + "_write"))
    }

    private var controller: DeviceSessionController { appState.deviceSession }
    private var permission: DevicePermissionState {
        guard let source else { return .notApplicable }
        return controller.permissions[source] ?? .notDetermined
    }

    private func binding(write: Bool) -> Binding<Bool> {
        Binding(get: { write ? writeEnabled : readEnabled }, set: { enabled in
            // 系统访问未授予时不能新增授权，但始终允许用户撤销。
            if enabled, let source, DevicePermissions.currentStates()[source]?.isUsable != true {
                controller.refreshPermissions()
                return
            }
            if write {
                DevicePreferences.setGrant(tool + "_write", enabled)
            } else if let source {
                controller.setAgentCallEnabled(source, enabled)
            } else {
                DevicePreferences.setGrant(tool, enabled)
            }
        })
    }

    private var explanation: String {
        switch permission {
        case .notDetermined: return L10n.string("先允许有天访问，再选择是否向天天开放。")
        case .denied, .restricted: return L10n.string("请先在系统设置中允许有天访问这项数据。")
        case .writeOnly: return L10n.string("在系统设置里改成「完全访问」后，这里就能看到安排。")
        default:
            if let source { return DeviceSourceDirectory.descriptor(source).footnote }
            return L10n.string("只管理有天的外观，不会更改系统外观。")
        }
    }

    var body: some View {
        Section {
            if let source {
                Button {
                    if permission == .notDetermined {
                        guard !requesting else { return }
                        requesting = true
                        Task {
                            defer { requesting = false }
                            await controller.requestAccess(for: source)
                        }
                    } else if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        Text("系统权限")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                        if requesting {
                            ProgressView()
                        } else {
                            Text(permission == .notDetermined ? L10n.string("请求访问") : permission.label)
                                .foregroundStyle(DesignTokens.accent)
                            Image(systemName: "chevron.forward")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
                .disabled(requesting)
                .accessibilityIdentifier("settings.device.\(tool).system")
            }
            Toggle(DeviceGrant.label(tool), isOn: binding(write: false))
                .disabled(!permission.isUsable && !readEnabled)
                .accessibilityIdentifier("settings.device.\(tool).read")
            if readEnabled && DeviceGrant.writes.contains(tool + "_write") {
                Toggle(DeviceGrant.label(tool + "_write"), isOn: binding(write: true))
                    .disabled(!permission.isUsable && !writeEnabled)
                    .accessibilityIdentifier("settings.device.\(tool).write")
            }
        } header: {
            headerText("天天可用的权限")
        } footer: {
            Text(explanation)
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(deviceRowInsets)
        .onAppear { controller.refreshPermissions() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { controller.refreshPermissions() }
        }
    }
}

struct DeviceStatusHeader: View {
    @Environment(AppState.self) private var appState
    let source: DeviceSourceID

    var body: some View {
        let descriptor = DeviceSourceDirectory.descriptor(source)
        Section {
            VStack(spacing: OneDayMetrics.spacingS) {
                DeviceAppIconView(source: source, size: 64)
                Text(descriptor.name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(DesignTokens.primaryText)
                Text(descriptor.blurb)
                    .font(.callout)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, OneDayMetrics.spacingSM)
        }
        .listRowBackground(Color.clear)
        DeviceAccessControls(source: source)
            .id(appState.accountGeneration)
        if let entry = appState.deviceSession.lastCallEntries[source] {
            Section {
                detailRow("最近调用", entry.summaryLine)
                detailRow("调用时刻", DisplayDate.dateTime(Date(timeIntervalSince1970: entry.at)))
                detailRow("调用工具", entry.tool)
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(deviceRowInsets)
        }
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

private func headerText(_ title: String) -> some View {
    Text(title)
        .font(.sectionLabel)
        .foregroundStyle(DesignTokens.secondaryText)
        .textCase(nil)
}

private let deviceRowInsets = OneDayMetrics.settingsRowInsets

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
            if permission.isUsable {
                agendaSections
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
        .task(id: permission) { load() }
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
            if permission.isUsable {
                reminderSections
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
        .task(id: permission) { await load() }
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

// MARK: - 设备与权限总览

struct DevicePermissionsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var grants = Set<String>()

    private var controller: DeviceSessionController { appState.deviceSession }

    private func refresh() {
        controller.refreshPermissions()
        grants = Set(DeviceGrant.available(permissions: controller.permissions))
    }

    private func status(tool: String, source: DeviceSourceID?) -> String {
        if let source {
            if controller.permissionFlow.cards.contains(where: { $0.source == source && !$0.phase.isTerminal }) {
                return L10n.string("等你确认")
            }
            let system = controller.permissions[source] ?? .notDetermined
            if !system.isUsable { return system.label }
        }
        if grants.contains(tool + "_write") { return L10n.string("可读取和修改") }
        return grants.contains(tool) ? L10n.string("可读取") : L10n.string("已关闭")
    }

    var body: some View {
        List {
            Section {
                ForEach(DeviceGrant.tools, id: \.self) { tool in
                    let source = DeviceSourceID(rawValue: tool)
                    let descriptor = source.map { DeviceSourceDirectory.descriptor($0) }
                    NavigationLink {
                        if let source {
                            DeviceDetailDestination(source: source)
                        } else {
                            List {
                                DeviceAccessControls(source: nil)
                                    .id(appState.accountGeneration)
                            }
                            .settingsListLayout()
                            .navigationTitle("外观")
                            .modifier(SettingsDetailTitle())
                        }
                    } label: {
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            SettingsRowIcon(symbol: descriptor?.tileSymbol ?? "circle.lefthalf.filled")
                            Text(descriptor?.name ?? L10n.string("外观"))
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                            Spacer()
                            Text(status(tool: tool, source: source))
                                .font(.footnote)
                                .foregroundStyle(grants.contains(tool) ? DesignTokens.successText : DesignTokens.secondaryText)
                        }
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    }
                    .accessibilityIdentifier("settings.device.\(tool)")
                }
            } footer: {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    Text("仅对当前账号生效。开启后，天天可在聊天中读取对应数据。修改操作需单独开启，关闭读取会一并关闭修改。")
                    Text("本机标识末尾 \(String(DevicePreferences.deviceID.suffix(8)))")
                        .monospacedDigit()
                }
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(deviceRowInsets)
        }
        .settingsListLayout()
        .navigationTitle("设备与权限")
        .modifier(SettingsDetailTitle())
        .onAppear { refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refresh() }
        }
        .onChange(of: appState.accountGeneration) { _, _ in refresh() }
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
                    Text("只查询这一次，不在后台定位。")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(deviceRowInsets)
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
                    if let stamp = object["locatedAt"]?.stringValue,
                       let date = DeviceISO8601.parse(stamp) {
                        ClientDeviceDataProvider.recordResolvedLocation(
                            placeName: placeName, address: address,
                            latitude: lat, longitude: lon, at: date
                        )
                    }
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
