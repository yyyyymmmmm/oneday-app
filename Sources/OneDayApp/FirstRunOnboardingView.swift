import OneDayCore
import OneDayDesign
import SwiftUI

/// 首次登录渐进式激活漏斗（Model-First + Permission Priming）：
/// 1. 第 1 步前置模型配置与连通实测；
/// 2. 第 2–6 步逐项权限预热，随时可跳过；
/// 3. 收尾直接进聊天，「初次见面」首轮走现行发送链生成
///    （旧 chat completions 预热链已随死代码清仓删除）。
struct FirstRunOnboardingView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    let onFinish: (_ shouldLaunchFirstWowChat: Bool) -> Void

    @State private var machine = FirstRunOnboardingMachine()
    @State private var permissionStates: [DeviceSourceID: DevicePermissionState] = [:]
    /// 通知步的权限状态单存：通知是 App 自身推送权
    /// 限、不是设备数据源（旧 .notifications 数据源
    /// 已于 2026-12-02 删除），不进 permissionStates
    @State private var notificationPermissionState: DevicePermissionState = .notDetermined
    @State private var isRequestingPermission = false
    /// 刚授权成功时的瞬时绿色对勾庆祝态
    @State private var justGrantedStep: FirstRunStep?
    /// 英雄徽章弹跳触发计数
    @State private var heroBounceTick = 0
    /// 柔和呼吸光晕开关
    @State private var haloBreathing = false

    // 模型配置与探活状态
    @State private var modelStore = ModelManagementStore()
    @State private var showProviderEditor = false
    @State private var isTestingModel = false
    @State private var hasAutoProbedModel = false
    @State private var modelTestOutcome: ProviderConnectionOutcome?
    @State private var modelVerifiedOK = false

    /// 品牌强调色（Ivory Tide 2026-12-06 配色统一：强调蓝 #4176E6／暗 #7AAAFF）
    private static let brandAccent = DesignTokens.accent
    private static let emeraldAccent = DesignTokens.success // Ivory Tide 2026-12-06：成功绿收进语义色（原 #10B981）

    private var agentName: String {
        let name = appState.agentDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Hermes" : name
    }

    private var hasConfiguredModels: Bool {
        !appState.availableModels.isEmpty
            || modelStore.userProviders.contains(where: { !$0.models.isEmpty })
            || (modelStore.defaultAssignment?.model?.isEmpty == false)
            || (modelStore.currentModel?.isEmpty == false)
    }

    /// 检测是否已经同步了用户在网页端/服务端配置好的模型
    private var syncedProviderTitle: String? {
        switch modelStore.defaultAssignment?.owner {
        case .named(let name):
            return name
        case .other(let slug) where slug != "auto":
            return slug
        default:
            return modelStore.userProviders.first?.name
        }
    }

    private var activeModelDisplayName: String? {
        if let model = modelStore.defaultAssignment?.model, !model.isEmpty {
            return model
        }
        if let model = modelStore.currentModel, !model.isEmpty {
            return model
        }
        if let firstProviderModel = modelStore.userProviders.last?.models.first {
            return firstProviderModel
        }
        return appState.availableModels.first
    }

    var body: some View {
        Group {
                VStack(spacing: 0) {
                    topProgressHeader
                        .padding(.top, OneDayMetrics.spacingXS)

                    ScrollView {
                        VStack(spacing: OneDayMetrics.spacingL) {
                            if machine.currentStep.isPermissionStep {
                                permissionStepContent(machine.currentStep)
                                    .id(machine.currentStep.id)
                                    .transition(.opacity)
                            } else {
                                modelSetupStepContent
                                    .id(FirstRunStep.modelSetup.id)
                                    .transition(.opacity)
                            }
                        }
                        .padding(.top, OneDayMetrics.spacingL)
                        .padding(.bottom, OneDayMetrics.spacingXL)
                    }
                    .scrollIndicators(.hidden)

                    bottomActionDock
                        .padding(.top, OneDayMetrics.spacingS)
                        .padding(.bottom, OneDayMetrics.spacingL)
                }
        }
        .background { IvoryMistCanvas() }
        .pageSelectionMotion(machine.currentIndex)
        .onAppear {
            if !reduceMotion {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    haloBreathing = true
                }
            }
        }
        .task {
            await refreshAllPermissionStates()
            await modelStore.load(appState: appState)
            if machine.currentStep == .modelSetup, !hasAutoProbedModel {
                hasAutoProbedModel = true
                if hasConfiguredModels {
                    await runLiveModelTest(silentHaptics: true)
                }
            }
        }
        .onChange(of: machine.currentStep) { _, _ in
            heroBounceTick += 1
        }
        .sheet(isPresented: $showProviderEditor) {
            ProviderEditorView(store: modelStore, makeDefaultOnAdd: !hasConfiguredModels) { added in
                guard added else { return }
                Task {
                    await modelStore.load(appState: appState, forceCatalog: true)
                    await runLiveModelTest(silentHaptics: false)
                }
            }
        }
    }

    // MARK: - 顶部：返回 + 步数 + 分段胶囊进度条

    private var topProgressHeader: some View {
        VStack(spacing: OneDayMetrics.spacingS) {
            HStack(spacing: OneDayMetrics.spacingS) {
                if machine.currentIndex > 0 {
                    Button {
                        Haptics.light()
                        machine.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(DesignTokens.listRowDetail.weight(.semibold))
                            .foregroundStyle(DesignTokens.secondaryText)
                            .frame(
                                width: OneDayMetrics.minTapTarget,
                                height: OneDayMetrics.minTapTarget
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.odPressable)
                    .accessibilityLabel(L10n.string("上一步"))
                } else {
                    Color.clear
                        .frame(
                            width: OneDayMetrics.minTapTarget,
                            height: OneDayMetrics.minTapTarget
                        )
                }

                Spacer(minLength: 0)

                Text(L10n.format(
                    "第 %lld 步 · 共 %lld 步",
                    Int64(machine.currentIndex + 1),
                    Int64(machine.steps.count)
                ))
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)

                Spacer(minLength: 0)

                if machine.currentStep.isPermissionStep {
                    Button {
                        Haptics.selection()
                        finishOnboarding()
                    } label: {
                        Text("跳过权限")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DesignTokens.secondaryText)
                            .frame(minHeight: OneDayMetrics.minTapTarget)
                    }
                    .buttonStyle(.odPressable)
                } else {
                    Color.clear
                        .frame(
                            width: OneDayMetrics.minTapTarget,
                            height: OneDayMetrics.minTapTarget
                        )
                }
            }

            // 分段胶囊进度条
            HStack(spacing: 6) {
                ForEach(Array(machine.steps.enumerated()), id: \.element.id) { idx, _ in
                    let isCompleted = idx < machine.currentIndex
                    let isCurrent = idx == machine.currentIndex
                    Capsule(style: .continuous)
                        .fill(
                            isCompleted || isCurrent
                                ? Self.brandAccent.opacity(isCurrent ? 1.0 : 0.55)
                                : DesignTokens.primaryText.opacity(colorScheme == .dark ? 0.14 : 0.08)
                        )
                        .frame(height: isCurrent ? 5.5 : 4.5)
                        .animation(
                            MotionTokens.resolved(
                                .spring(response: 0.36, dampingFraction: 0.82),
                                reduceMotion: reduceMotion
                            ),
                            value: machine.currentIndex
                        )
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.format("引导进度 %@", machine.stepCounterText))
        }
    }

    // MARK: - 权限预热单步页（第 2–6 步）

    private func permissionStepContent(_ step: FirstRunStep) -> some View {
        let state = currentPermissionState(for: step)
        let showingGrantedCelebration = (justGrantedStep == step) || state.isUsable

        return VStack(spacing: OneDayMetrics.spacingL) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                (showingGrantedCelebration ? DesignTokens.success : Self.brandAccent)
                                    .opacity(colorScheme == .dark ? 0.24 : 0.18),
                                Color.clear,
                            ],
                            center: .center,
                            startRadius: 8,
                            endRadius: 68
                        )
                    )
                    .frame(width: 136, height: 136)
                    .scaleEffect(haloBreathing && !reduceMotion ? 1.08 : 0.96)
                    .animation(
                        reduceMotion
                            ? nil
                            : .easeInOut(duration: 2.6).repeatForever(autoreverses: true),
                        value: haloBreathing
                    )
                    .accessibilityHidden(true)

                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(
                            DesignTokens.pageBackground.opacity(colorScheme == .dark ? 0.85 : 0.96)
                        )
                        .frame(width: 78, height: 78)
                        .shadow(
                            color: (showingGrantedCelebration ? DesignTokens.success : Self.brandAccent)
                                .opacity(colorScheme == .dark ? 0.18 : 0.14),
                            radius: 16,
                            y: 6
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .strokeBorder(
                                    (showingGrantedCelebration ? DesignTokens.success : Self.brandAccent)
                                        .opacity(0.22),
                                    lineWidth: 1
                                )
                        }

                    Image(systemName: showingGrantedCelebration ? "checkmark" : step.symbol)
                        .font(DesignTokens.largeTitleBase.weight(showingGrantedCelebration ? .semibold : .regular))
                        .foregroundStyle(showingGrantedCelebration ? Self.emeraldAccent : Self.brandAccent)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: heroBounceTick)
                }
            }
            .frame(height: 122)

            VStack(spacing: OneDayMetrics.spacingS) {
                HStack(spacing: 8) {
                    Text(step.title())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Self.brandAccent)
                    permissionStatusPill(state, celebrated: justGrantedStep == step)
                }

                Text(step.headline(agentName: agentName))
                    .font(.title2.weight(.bold))
                    .tracking(-0.4)
                    .foregroundStyle(DesignTokens.primaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(step.detail())
                    .font(.callout)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, OneDayMetrics.spacingS)
            }

            VStack(spacing: 0) {
                let benefits = step.benefits()
                ForEach(Array(benefits.enumerated()), id: \.offset) { index, item in
                    if index > 0 {
                        GroupDivider()
                    }
                    HStack(alignment: .top, spacing: OneDayMetrics.spacingM) {
                        Image(systemName: item.symbol)
                            .font(DesignTokens.calloutText)
                            .foregroundStyle(Self.brandAccent)
                            .frame(width: 26, height: 26)
                            .background(
                                Self.brandAccent.opacity(colorScheme == .dark ? 0.16 : 0.09),
                                in: Circle()
                            )
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(DesignTokens.primaryText)
                            Text(item.detail)
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, OneDayMetrics.spacingM)
                    .padding(.vertical, 14)
                }
            }
            .background(
                DesignTokens.pageBackground.opacity(colorScheme == .dark ? 0.72 : 0.94),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func permissionStatusPill(_ state: DevicePermissionState, celebrated: Bool) -> some View {
        if celebrated || state.isUsable {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.circle.fill")
                    .font(DesignTokens.captionSmall)
                Text(celebrated ? "已开启，记住了" : "已开启")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Self.emeraldAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(DesignTokens.success.opacity(0.14), in: Capsule())
            .transition(.scale.combined(with: .opacity))
        } else if state == .denied || state == .restricted {
            Text("系统未开启")
                .font(.caption2.weight(.medium))
                .foregroundStyle(DesignTokens.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(DesignTokens.primaryText.opacity(0.06), in: Capsule())
        }
    }

    // MARK: - 第 1 步：模型配置与连通性实测（State-Aware 自动同步网页端配置）

    private var modelSetupStepContent: some View {
        VStack(spacing: OneDayMetrics.spacingL) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                (modelVerifiedOK ? DesignTokens.success : Self.brandAccent)
                                    .opacity(colorScheme == .dark ? 0.24 : 0.18),
                                Color.clear,
                            ],
                            center: .center,
                            startRadius: 8,
                            endRadius: 68
                        )
                    )
                    .frame(width: 136, height: 136)
                    .scaleEffect(haloBreathing && !reduceMotion ? 1.08 : 0.96)
                    .animation(
                        reduceMotion
                            ? nil
                            : .easeInOut(duration: 2.6).repeatForever(autoreverses: true),
                        value: haloBreathing
                    )
                    .accessibilityHidden(true)

                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(DesignTokens.pageBackground.opacity(colorScheme == .dark ? 0.85 : 0.96))
                        .frame(width: 78, height: 78)
                        .shadow(
                            color: (modelVerifiedOK ? DesignTokens.success : Self.brandAccent)
                                .opacity(colorScheme == .dark ? 0.18 : 0.14),
                            radius: 16,
                            y: 6
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .strokeBorder(
                                    (modelVerifiedOK ? DesignTokens.success : Self.brandAccent)
                                        .opacity(0.22),
                                    lineWidth: 1
                                )
                        }

                    Image(systemName: modelVerifiedOK ? "checkmark.seal.fill" : "cpu")
                        .font(DesignTokens.largeTitleBase)
                        .foregroundStyle(modelVerifiedOK ? Self.emeraldAccent : Self.brandAccent)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: heroBounceTick)
                }
            }
            .frame(height: 122)

            VStack(spacing: OneDayMetrics.spacingS) {
                Text("第 1 步 · 大脑模型")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.brandAccent)

                Text(FirstRunStep.modelSetup.headline(agentName: agentName))
                    .font(.title2.weight(.bold))
                    .tracking(-0.4)
                    .foregroundStyle(DesignTokens.primaryText)
                    .multilineTextAlignment(.center)

                Text("如果已在网页端配好模型会自动沿用；也可以现在添加自己的服务商，新配好会自动设为默认。")
                    .font(.callout)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .padding(.horizontal, OneDayMetrics.spacingS)
            }

            // 模型状态与实测卡
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Image(
                        systemName: modelVerifiedOK
                            ? "checkmark.circle.fill"
                            : (hasConfiguredModels ? "sparkles" : "exclamationmark.circle")
                    )
                    .font(DesignTokens.listRowTitle.weight(.medium))
                    .foregroundStyle(
                        modelVerifiedOK
                            ? Self.emeraldAccent
                            : (hasConfiguredModels ? Self.brandAccent : DesignTokens.secondaryText)
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            modelVerifiedOK
                                ? "已同步服务端模型 · 连接畅通"
                                : (hasConfiguredModels ? "已检测到服务端模型" : "尚未配置对话模型")
                        )
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)

                        if let activeModelDisplayName {
                            let prefix = syncedProviderTitle.map { "\($0) · " } ?? ""
                            Text("\(prefix)\(activeModelDisplayName)")
                                .font(.footnote.monospaced())
                                .foregroundStyle(DesignTokens.secondaryText)
                                .lineLimit(1)
                        } else {
                            Text("添加一家 OpenAI 兼容服务商并填好 API Key 即可。")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    Spacer(minLength: 0)
                    if modelStore.isLoading || isTestingModel {
                        ProgressView().controlSize(.small)
                    }
                }

                if let outcome = modelTestOutcome {
                    GroupDivider()
                    HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
                        Image(systemName: modelVerifiedOK ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(DesignTokens.listRowDetail)
                            .foregroundStyle(modelVerifiedOK ? Self.emeraldAccent : DesignTokens.danger)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(outcome.headline())
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(DesignTokens.primaryText)
                            if let advice = outcome.advice(), !advice.isEmpty {
                                Text(advice)
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                    }
                }

                GroupDivider()

                HStack(spacing: OneDayMetrics.spacingS) {
                    Button {
                        Haptics.selection()
                        showProviderEditor = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle")
                                .font(DesignTokens.listRowDetail.weight(.medium))
                            Text(hasConfiguredModels ? "更换 / 添加服务商" : "配置服务商与密钥")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(Self.brandAccent)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: OneDayMetrics.minTapTarget)
                        .background(
                            Self.brandAccent.opacity(colorScheme == .dark ? 0.16 : 0.10),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.odPressable)

                    if hasConfiguredModels {
                        Button {
                            Haptics.selection()
                            Task { await runLiveModelTest(silentHaptics: false) }
                        } label: {
                            HStack(spacing: 6) {
                                if isTestingModel {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "bolt.horizontal")
                                        .font(DesignTokens.listRowDetail.weight(.medium))
                                }
                                Text(isTestingModel ? "测通中…" : "重新测试")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(DesignTokens.primaryText)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: OneDayMetrics.minTapTarget)
                            .background(
                                DesignTokens.primaryText.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                        }
                        .disabled(isTestingModel)
                        .buttonStyle(.odPressable)
                    }
                }
            }
            .padding(OneDayMetrics.spacingM)
            .background(
                DesignTokens.pageBackground.opacity(colorScheme == .dark ? 0.72 : 0.94),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 底部主次操作区

    private var bottomActionDock: some View {
        VStack(spacing: OneDayMetrics.spacingXS) {
            if machine.currentStep.isPermissionStep {
                let step = machine.currentStep
                let state = currentPermissionState(for: step)
                Button {
                    Task { await handlePermissionPrimaryTap(for: step) }
                } label: {
                    HStack(spacing: 8) {
                        if isRequestingPermission {
                            ProgressView()
                                .tint(DesignTokens.onAccent)
                                .controlSize(.small)
                        }
                        Text(
                            machine.isLastStep && state.isUsable
                                ? "完成设置，见见 \(agentName)"
                                : step.primaryButtonTitle(permissionState: state)
                        )
                        .font(.body.weight(.semibold))
                        .foregroundStyle(DesignTokens.onAccent)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(isRequestingPermission)
                .buttonStyle(.odPrimary)

                if !state.isUsable && state != .denied && state != .restricted {
                    Button {
                        Haptics.selection()
                        advanceStep()
                    } label: {
                        Text(machine.isLastStep ? "跳过，直接见 \(agentName)" : "先跳过这一项")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(DesignTokens.secondaryText)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: OneDayMetrics.minTapTarget)
                    }
                    .disabled(isRequestingPermission)
                    .buttonStyle(.odPressable)
                }
            } else {
                // 第 1 步（模型配置）主按钮：测通后直接推进到权限预热
                Button {
                    Task { await handleModelContinueTap() }
                } label: {
                    HStack(spacing: 8) {
                        if isTestingModel {
                            ProgressView()
                                .tint(DesignTokens.onAccent)
                                .controlSize(.small)
                        }
                        Text(
                            hasConfiguredModels
                                ? (modelVerifiedOK ? "使用当前模型，下一步" : "测通并继续")
                                : "去配置模型"
                        )
                        .font(.body.weight(.semibold))
                        .foregroundStyle(DesignTokens.onAccent)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(isTestingModel)
                .buttonStyle(.odPrimary)

                Button {
                    Haptics.selection()
                    advanceStep()
                } label: {
                    Text(hasConfiguredModels ? "暂不测试，先看权限" : "稍后再配，先看权限")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: OneDayMetrics.minTapTarget)
                }
                .disabled(isTestingModel)
                .buttonStyle(.odPressable)
            }
        }
    }

    // MARK: - 交互、测通与后台预热逻辑

    private func currentPermissionState(for step: FirstRunStep) -> DevicePermissionState {
        if step == .notifications { return notificationPermissionState }
        guard let source = step.deviceSourceID else { return .notApplicable }
        return permissionStates[source] ?? .notDetermined
    }

    private func refreshAllPermissionStates() async {
        permissionStates = DevicePermissions.currentStates()
        notificationPermissionState = await NotificationPermissionGate.currentState()
    }

    private func handlePermissionPrimaryTap(for step: FirstRunStep) async {
        guard !isRequestingPermission else { return }
        // 通知步无数据源：走 App 自身推送权限口
        if step != .notifications, step.deviceSourceID == nil {
            advanceStep()
            return
        }
        let before = currentPermissionState(for: step)
        if before == .notDetermined {
            Haptics.light()
            isRequestingPermission = true
            defer { isRequestingPermission = false }
            let after: DevicePermissionState
            if step == .notifications {
                after = await NotificationPermissionGate.requestAccess()
                notificationPermissionState = after
            } else if let source = step.deviceSourceID {
                after = await DevicePermissions.requestAccess(for: source)
                permissionStates[source] = after
            } else {
                after = before
            }
            if after.isUsable {
                Haptics.success()
                withAnimation(MotionTokens.resolved(.snappy(duration: 0.25), reduceMotion: reduceMotion)) {
                    justGrantedStep = step
                    heroBounceTick += 1
                }
                if !reduceMotion {
                    try? await Task.sleep(for: .milliseconds(420))
                }
                justGrantedStep = nil
            } else {
                Haptics.selection()
                if !reduceMotion {
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            advanceStep()
        } else {
            Haptics.selection()
            advanceStep()
        }
    }

    private func advanceStep() {
        if !machine.advance() {
            finishOnboarding()
        }
    }

    /// 引导收尾：直接进聊天，首轮问候走现行发送链。
    private func finishOnboarding() {
        Haptics.success()
        onFinish(hasConfiguredModels)
    }

    private func handleModelContinueTap() async {
        guard hasConfiguredModels else {
            Haptics.selection()
            showProviderEditor = true
            return
        }
        if modelVerifiedOK {
            Haptics.selection()
            advanceStep()
            return
        }
        await runLiveModelTest(silentHaptics: false)
        if modelVerifiedOK {
            if !reduceMotion {
                try? await Task.sleep(for: .milliseconds(280))
            }
            advanceStep()
        }
    }

    private func runLiveModelTest(silentHaptics: Bool) async {
        guard !isTestingModel else { return }
        isTestingModel = true
        defer { isTestingModel = false }

        let outcome: ProviderConnectionOutcome
        if case .named(let providerName) = modelStore.defaultAssignment?.owner,
           let entry = modelStore.userProviders.first(where: { $0.name == providerName }) {
            outcome = await modelStore.testConnection(entry: entry, appState: appState)
        } else if let newestProvider = modelStore.userProviders.last,
                  modelStore.defaultAssignment?.owner != .gateway {
            outcome = await modelStore.testConnection(entry: newestProvider, appState: appState)
        } else if !appState.availableModels.isEmpty {
            outcome = await modelStore.testMainEndpoint(appState: appState)
        } else if let firstUserProvider = modelStore.userProviders.first {
            outcome = await modelStore.testConnection(entry: firstUserProvider, appState: appState)
        } else {
            outcome = await modelStore.testMainEndpoint(appState: appState)
        }

        withAnimation(MotionTokens.resolved(.snappy(duration: 0.25), reduceMotion: reduceMotion)) {
            modelTestOutcome = outcome
            if case .connected = outcome {
                modelVerifiedOK = true
                heroBounceTick += 1
            } else {
                modelVerifiedOK = false
            }
        }
        if !silentHaptics {
            if modelVerifiedOK {
                Haptics.success()
            } else {
                Haptics.error()
            }
        }
    }
}

/// 首屏雾面底：GhostMistCanvas 的 Ivory 平替（Ghost 退役后原件已删；
/// 纸底＋聆听蓝径向雾，与 Ivory Tide 潮汐色同源，形态与原件一致）。
private struct IvoryMistCanvas: View {
    var body: some View {
        ZStack {
            DesignTokens.pageBackground
            RadialGradient(
                colors: [DesignTokens.tideListeningCrest, DesignTokens.tideListeningCrest.opacity(0)],
                center: UnitPoint(x: 0.5, y: 0.38),
                startRadius: 0,
                endRadius: 330
            )
        }
        .ignoresSafeArea()
    }
}
