import EventKit
import EventKitUI
import OneDayCore
import OneDayDesign
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// 设备权限总览按能力列出一次。系统访问、天天读取与修改授权分别在详情管理。

// MARK: - 权限图标

private struct DevicePermissionIcon: View {
    let descriptor: DeviceSourceDescriptor?
    var size: CGFloat = 32

    private var symbolColor: Color {
        guard let descriptor else { return DesignTokens.settingsHint }
        return Color(hex: WCAGContrast.automaticText(on: descriptor.tileColorHex))
    }

    private var backgroundColor: Color {
        guard let descriptor else { return DesignTokens.settingsSurface }
        return Color(hex: descriptor.tileColorHex)
    }

    var body: some View {
        Image(systemName: descriptor?.tileSymbol ?? "circle.lefthalf.filled")
            .symbolRenderingMode(.monochrome)
            .font(.system(size: size * 0.53, weight: .medium))
            .foregroundStyle(symbolColor)
            .frame(width: size, height: size)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: size * 0.25))
            .accessibilityHidden(true)
    }
}

/// 聊天里只引导到对应的系统访问和读取开关。用户可以关闭提示或照常发送。
struct DeviceAccessSuggestion: View {
    let appState: AppState
    let source: DeviceSourceID
    let dismiss: () -> Void
    @State private var showingAccess = false

    var body: some View {
        let controller = appState.deviceSession
        let available = controller.permissions[source]?.isUsable == true
            && controller.agentCallEnabled[source] == true
        if !appState.isDemo, appState.phase == .connected, showingAccess || !available {
            let descriptor = DeviceSourceDirectory.descriptor(source)
            HStack(spacing: OneDayMetrics.spacingXS) {
                Button {
                    showingAccess = true
                } label: {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        DevicePermissionIcon(descriptor: descriptor, size: 24)
                        Text(L10n.format("管理%@访问权限", descriptor.name))
                            .font(DesignTokens.listRowDetail.weight(.medium))
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                    }
                    .padding(.leading, OneDayMetrics.spacingSM)
                    .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("composer.device.\(source.rawValue)")
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(DesignTokens.meta.weight(.semibold))
                        .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.string("关闭"))
            }
            .buttonStyle(.odPressable)
            .foregroundStyle(DesignTokens.settingsText)
            .background(DesignTokens.settingsSurface,
                        in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusPreview))
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .sheet(isPresented: $showingAccess) {
                NavigationStack {
                    List {
                        DeviceAccessControls(source: source, showsWriteAccess: false)
                    }
                    .settingsListLayout()
                    .navigationTitle(descriptor.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(L10n.string("完成")) { showingAccess = false }
                        }
                    }
                }
                .environment(appState)
                .presentationDetents([.medium, .large])
            }
        }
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

    private let showsWriteAccess: Bool

    init(source: DeviceSourceID?, showsWriteAccess: Bool = true) {
        self.source = source
        self.showsWriteAccess = showsWriteAccess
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
            if showsWriteAccess && readEnabled && DeviceGrant.writes.contains(tool + "_write") {
                Toggle(DeviceGrant.label(tool + "_write"), isOn: binding(write: true))
                    .disabled(!permission.isUsable && !writeEnabled)
                    .accessibilityIdentifier("settings.device.\(tool).write")
            }
        } header: {
            headerText(L10n.string("天天可用的权限"))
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
                DevicePermissionIcon(descriptor: descriptor, size: 64)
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
                detailRow(
                    "最近调用",
                    entry.succeeded
                        ? L10n.string("最近调用：成功")
                        : L10n.format("最近调用：失败（%@）", entry.errorCode ?? "device_error")
                )
                detailRow("调用时刻", DisplayDate.dateTime(Date(timeIntervalSince1970: entry.at)))
                detailRow("调用工具", entry.tool)
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(deviceRowInsets)
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Text(L10n.string(title))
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
                headerText(
                    L10n.format("%@ · %lld 项未完成", listName, Int64(group.count))
                )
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
            .accessibilityLabel(L10n.format("勾完成：%@", item.title))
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
            actionError = L10n.string(error.message)
        } catch {
            actionError = L10n.string("勾完成失败")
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
            errorLine = L10n.string(error.message)
        } catch {
            errorLine = L10n.string("新建失败")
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
                            DevicePermissionIcon(descriptor: descriptor)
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
                    Text(L10n.format("本机标识末尾 %@", String(DevicePreferences.deviceID.suffix(8))))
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
                    headerText(L10n.string("在这台手机上试一次"))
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
                    let place = placeName ?? address ?? L10n.string("已读到坐标，但没查到地名")
                    if case .number(let meters)? = object["accuracyMeters"] {
                        let rounded = meters.formatted(
                            .number.precision(.fractionLength(0)).locale(AppLocale.uiLocale)
                        )
                        note = L10n.format("%@（精度约 %@ 米）", place, rounded)
                    } else {
                        note = place
                    }
                }
            } catch let error as DeviceToolError {
                note = L10n.string(error.message)
            } catch {
                note = error.localizedDescription
            }
        }
    }
}
