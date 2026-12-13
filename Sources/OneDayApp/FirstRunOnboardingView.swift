import OneDayCore
import OneDayDesign
import SwiftUI

/// 从欢迎页按需进入。这里只读写模型配置，不请求设备权限，也不切换会话。
struct FirstRunOnboardingView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    let onFinish: (_ configured: Bool) -> Void

    private enum Operation { case load, assign, test }
    @State private var operation: Operation? = .load
    @State private var store = ModelManagementStore()
    @State private var showProviderEditor = false
    @State private var editing: ProviderRegistry.Entry?
    @State private var demoAssignment: MainModelAssignment?
    @State private var outcome: ProviderConnectionOutcome?

    private var target: FirstRunModelTarget? {
        FirstRunModelTarget(
            assignment: store.defaultAssignment ?? demoAssignment,
            configuredModel: store.currentModel,
            providers: store.userProviders
        )
    }

    private var verified: Bool {
        if case .connected = outcome { return true }
        return false
    }

    /// 部分服务商允许使用手填的模型 ID，但不提供模型列表。
    /// 保留回执原文，用户可以明确选择继续，不显示验证成功。
    private var canFinish: Bool {
        verified || (outcome == .connectedNoCatalog && target?.needsAssignment == false)
    }

    private var scrollActions: Bool {
        typeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Button {
                Haptics.selection()
                onFinish(false)
            } label: {
                Label(L10n.string("返回"), systemImage: "chevron.backward")
                    .font(DesignTokens.bodyText.weight(.medium))
                    .foregroundStyle(DesignTokens.primaryText)
                    .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.odPressable)
            .disabled(operation == .assign)
            .accessibilityIdentifier("firstRun.model.back")

            ScrollView {
                VStack(spacing: OneDayMetrics.spacingL) {
                    summary
                    if scrollActions { actions }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, OneDayMetrics.spacingL)
            }
            .scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
            if !scrollActions { actions }
        }
        .task(id: operation) {
            if let operation { await run(operation) }
        }
        .sheet(isPresented: $showProviderEditor) {
            ProviderEditorView(store: store, editing: editing, makeDefaultOnAdd: editing == nil) { saved in
                // 编辑器保存成功前已刷新 store，避免再做一次全量读取。
                if saved {
                    outcome = nil
                    if target?.needsAssignment == false { operation = .test }
                }
            }
        }
    }

    private var summary: some View {
        VStack(spacing: OneDayMetrics.spacingM) {
            Image(systemName: verified ? "checkmark.circle.fill" : "cpu")
                .font(DesignTokens.largeTitleBase.weight(.medium))
                .foregroundStyle(verified ? DesignTokens.success : DesignTokens.accent)
                .padding(OneDayMetrics.spacingL)
                .background(DesignTokens.settingsSurface, in: Circle())
                .accessibilityHidden(true)

            Text(L10n.string("配置模型"))
                .font(DesignTokens.titleText.weight(.bold))
                .foregroundStyle(DesignTokens.primaryText)
                .accessibilityAddTraits(.isHeader)

            if operation != .load {
                if let target {
                    VStack(spacing: OneDayMetrics.spacingXS) {
                        Text(target.provider?.displayName ?? L10n.string("默认模型"))
                            .font(DesignTokens.listRowDetail)
                            .foregroundStyle(DesignTokens.settingsHint)
                        Text(target.model)
                            .font(DesignTokens.listRowTitle)
                            .foregroundStyle(DesignTokens.settingsText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(OneDayMetrics.spacingM)
                    .background(DesignTokens.settingsSurface,
                                in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusPreview))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("firstRun.model.selection")
                } else {
                    Text(store.errorMessage ?? L10n.string("添加服务商并选择模型，就能开始对话。"))
                        .font(DesignTokens.bodyText)
                        .foregroundStyle(DesignTokens.secondaryText)
                }

                if let outcome {
                    Text(outcome.headline())
                        .font(DesignTokens.calloutText.weight(.medium))
                        .foregroundStyle(DesignTokens.primaryText)
                        .accessibilityIdentifier("firstRun.model.result")
                }
            }
        }
        .multilineTextAlignment(.center)
    }

    private var primaryTitle: String {
        if operation == .load { return L10n.string("正在读取…") }
        if operation == .assign { return L10n.string("正在保存…") }
        if operation == .test { return L10n.string("正在测试连接…") }
        guard let target else {
            return store.errorMessage == nil ? L10n.string("添加服务商") : L10n.string("重试")
        }
        if target.needsAssignment { return L10n.string("设为默认") }
        if canFinish { return verified ? L10n.string("完成") : L10n.string("继续") }
        return outcome == nil ? L10n.string("测试连接") : L10n.string("重新测试连接")
    }

    private var actions: some View {
        VStack(spacing: OneDayMetrics.spacingS) {
            Button(primaryTitle) {
                guard operation == nil else { return }
                Haptics.selection()
                if canFinish {
                    onFinish(true)
                } else if let target {
                    operation = target.needsAssignment ? .assign : .test
                } else if store.errorMessage != nil {
                    operation = .load
                } else {
                    openEditor(nil)
                }
            }
            .primaryAction(isLoading: operation != nil)
            .accessibilityIdentifier("firstRun.model.primary")

            if let target, !appState.isDemo {
                Button {
                    Haptics.selection()
                    openEditor(target.provider)
                } label: {
                    Text(target.provider == nil
                        ? [L10n.string("添加服务商"), L10n.string("设为默认")].joined(separator: " · ")
                        : L10n.string("编辑服务商"))
                        .font(DesignTokens.calloutText.weight(.medium))
                        .foregroundStyle(DesignTokens.primaryText)
                        .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
                .disabled(operation != nil)
            }
        }
        .padding(.bottom, OneDayMetrics.spacingM)
    }

    private func openEditor(_ provider: ProviderRegistry.Entry?) {
        editing = provider
        showProviderEditor = true
    }

    private func run(_ job: Operation) async {
        let account = appState.accountGeneration
        defer { operation = nil }
        outcome = nil
        switch job {
        case .load:
            if appState.isDemo {
                demoAssignment = try? await appState.performAdmin { client, config in
                    try await client.mainModelAssignment(config: config, providerNames: [])
                }
            } else {
                await store.load(appState: appState)
            }
            return
        case .assign:
            guard let target, let provider = target.provider else { return }
            store.notice = nil
            await store.setDefaultModel(provider: provider, model: target.model, appState: appState)
            guard !Task.isCancelled, account == appState.accountGeneration else { return }
            guard store.notice == nil, self.target?.needsAssignment == false else {
                outcome = .failed(message: store.notice ?? L10n.string("无法完成检查，请稍后再试。"))
                Haptics.error()
                return
            }
        case .test:
            break
        }
        guard let target, !target.needsAssignment else { return }
        let result: ProviderConnectionOutcome
        if let provider = target.provider {
            result = await store.testConnection(entry: provider, appState: appState)
        } else {
            // 欢迎页尚未切换到 connected，主界面的目录刷新会提前返回。
            // 直接请求 Dashboard，不把旧目录或登录时的候选数当成测试结果。
            do {
                let models = try await appState.performAdmin { client, config in
                    try await client.modelOptions(config: config)
                }
                result = .connected(modelCount: models.count)
            } catch {
                let message = (error as? HermesError)?.userMessage
                    ?? L10n.string("连接测试未通过，请稍后重试。")
                result = .failed(message: message)
            }
        }
        guard !Task.isCancelled, account == appState.accountGeneration else { return }
        outcome = result == .connected(modelCount: 0) ? .connectedNoCatalog : result
        if verified { Haptics.success() }
        if case .failed = outcome { Haptics.error() }
    }
}
