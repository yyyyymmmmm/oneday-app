import OneDayCore
import OneDayDesign
import SwiftUI

/// 通知设置（iOS 26 极简标准：线性无色图标 + 极简标题 + 触感反馈）
struct NotificationSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var permission: DevicePermissionState?
    @State private var requesting = false
    @AppStorage(ReplyNotificationPreferences.key)
    private var replyMode: ReplyNotificationMode = .backgroundOnly
    @AppStorage("notify.category.approval.enabled")
    private var approvalEnabled = true
    @AppStorage("notify.category.runCompleted.enabled")
    private var runCompletedEnabled = true
    @AppStorage("notify.category.failure.enabled")
    private var failureEnabled = true
    @AppStorage("notify.category.system.enabled")
    private var systemEnabled = true
    @AppStorage("notify.category.feedback.enabled") private var feedbackEnabled = true
    @AppStorage(RunLiveActivityCenter.enabledKey)
    private var liveActivityEnabled = true

    var body: some View {
        List {
            if !appState.isDemo, let permission,
               NotificationGuideSegment.action(for: permission) != .continueNext {
                Section {
                    permissionButton(for: NotificationGuideSegment.action(for: permission))
                } header: {
                    SettingsSectionHeader(L10n.string("系统权限"))
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
            Section {
                Picker(selection: $replyMode) {
                    ForEach(ReplyNotificationMode.allCases, id: \.self) { mode in
                        Text(mode.label()).tag(mode)
                    }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "bubble.left")
                        Text(L10n.string("回复完成通知"))
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                    }
                }
                .pickerStyle(.menu)
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .accessibilityLabel(L10n.string("回复完成通知"))
                .accessibilityValue(replyMode.label())
                .accessibilityIdentifier("notifications.replyMode")
                .odSensoryFeedback(.selection, trigger: replyMode)
            } header: {
                SettingsSectionHeader(L10n.string("聊天"))
            } footer: {
                Text("选择「始终」后，查看其他页面时也能看到新回复提示，点按可返回对话。")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            Section {
                categoryToggle(
                    category: .approval,
                    symbol: "checkmark.shield",
                    isOn: $approvalEnabled
                )
                categoryToggle(
                    category: .failure,
                    symbol: "exclamationmark.triangle",
                    isOn: $failureEnabled
                )
            } header: {
                SettingsSectionHeader(L10n.string("需要处理"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
            Section {
                categoryToggle(
                    category: .runCompleted,
                    symbol: "checkmark.circle",
                    isOn: $runCompletedEnabled
                )
                categoryToggle(
                    category: .system,
                    symbol: "gearshape",
                    isOn: $systemEnabled
                )
                categoryToggle(category: .feedback, symbol: "bubble.left.and.bubble.right", isOn: $feedbackEnabled)
            } header: {
                SettingsSectionHeader(L10n.string("状态更新"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            Section {
                Toggle(isOn: $liveActivityEnabled) {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "platter.filled.top.iphone")
                        Text("实时活动")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                    }
                }
                .tint(DesignTokens.accent)
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            } header: {
                SettingsSectionHeader(L10n.string("锁屏与灵动岛"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
            if !appState.isDemo {
                PushReadinessView(store: appState.pushRegistration)
                    .listRowBackground(DesignTokens.rowBackground)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }
        .settingsListLayout()
        .navigationTitle("通知")
        .modifier(SettingsDetailTitle())
        .task(id: scenePhase) {
            guard scenePhase == .active, !appState.isDemo, !requesting else { return }
            let current = await NotificationPermissionGate.currentState()
            guard !Task.isCancelled, !requesting else { return }
            permission = current
        }
        .odSensoryFeedback(.selection, trigger: approvalEnabled)
        .odSensoryFeedback(.selection, trigger: failureEnabled)
        .odSensoryFeedback(.selection, trigger: runCompletedEnabled)
        .odSensoryFeedback(.selection, trigger: systemEnabled)
        .odSensoryFeedback(.selection, trigger: liveActivityEnabled)
    }

    private func permissionButton(for action: PermissionSegmentAction) -> some View {
        Button {
            guard !requesting, !appState.isDemo else { return }
            switch action {
            case .requestOnce:
                requesting = true
                Task {
                    defer { requesting = false }
                    let generation = appState.accountGeneration
                    permission = await NotificationPermissionGate.requestAccess()
                    guard generation == appState.accountGeneration else { return }
                    await appState.pushRegistration.synchronize(appState: appState)
                }
            case .openSettings:
                NotificationPermissionGate.openSystemSettings()
            case .continueNext:
                break
            }
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                SettingsRowIcon(symbol: "bell")
                Text(NotificationGuideSegment.primaryButtonTitle(for: action))
                    .font(.rowTitleL)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: 0)
                if requesting {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.forward")
                        .font(DesignTokens.meta)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        }
        .disabled(requesting)
        .accessibilityIdentifier("notifications.systemAccess")
    }

    private func categoryToggle(
        category: NotificationTier.Category,
        symbol: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: OneDayMetrics.spacingSM) {
                SettingsRowIcon(symbol: symbol)
                Text(category.label())
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
            }
        }
        .tint(DesignTokens.accent)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }
}
