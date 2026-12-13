import OneDayCore
import OneDayDesign
import SwiftUI

/// Connect a Dashboard account, or explore a local demo without credentials.
struct ConnectView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Page {
        case login, connecting, success, firstRunSetup, help
    }

    private enum StepState {
        case waiting, active, done, failed
    }

    private static let formWidth: CGFloat = 460

    @State private var page: Page = .login
    @State private var helpReturn: Page = .login
    @State private var serverText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var passwordFocused = false
    @State private var formError: String?
    @State private var stepStates: [OnboardingStep: StepState] = [:]
    @State private var failure: OnboardingFailure?
    @State private var hasDefaultModel: Bool?
    @State private var hasSeenIntroduction = false
    @State private var showSelfCheck = false
    @State private var isConnecting = false
    @State private var legalSheet: LegalDocumentView.Kind?
    @State private var showFeedbackSheet = false
    @Namespace private var connectHeroNS

    private var canSubmit: Bool {
        guard !isConnecting,
              !serverText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var body: some View {
        ZStack {
            DesignTokens.pageBackground.ignoresSafeArea()

            ZStack {
                switch page {
                case .login:
                    ScrollViewReader { proxy in
                        ScrollView {
                            loginPage
                                .frame(maxWidth: Self.formWidth)
                                .padding(.horizontal, OneDayMetrics.pageGutter)
                                .padding(.vertical, OneDayMetrics.spacingL)
                        }
                        .defaultScrollAnchor(.center, for: .alignment)
                        .scrollDismissesKeyboard(.interactively)
                        .onChange(of: formError) { _, error in
                            if error != nil { proxy.scrollTo("serverAddress", anchor: .top) }
                        }
                        .onChange(of: passwordFocused) { _, focused in
                            if focused { revealLoginAction(proxy) }
                        }
                        .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { old, new in
                            if passwordFocused && old > new { revealLoginAction(proxy) }
                        }
                    }
                    .transition(.opacity)
                case .connecting:
                    ScrollView {
                        connectingPage
                            .frame(maxWidth: Self.formWidth)
                            .padding(.horizontal, OneDayMetrics.pageGutter)
                            .padding(.vertical, OneDayMetrics.spacingL)
                    }
                    .defaultScrollAnchor(.center, for: .alignment)
                    .transition(.opacity)
                case .success:
                    FirstMeetingView(
                        hasDefaultModel: hasDefaultModel,
                        showIntroduction: !hasSeenIntroduction,
                        configure: {
                            hasSeenIntroduction = true
                            goToPage(.firstRunSetup)
                        }
                    )
                    .transition(.opacity)
                case .firstRunSetup:
                    FirstRunOnboardingView { configured in
                        if configured { hasDefaultModel = true }
                        goToPage(.success)
                    }
                    .padding(.horizontal, OneDayMetrics.pageGutter)
                    .transition(.opacity)
                case .help:
                    ScrollView {
                        helpPage
                            .frame(maxWidth: Self.formWidth)
                            .padding(.horizontal, OneDayMetrics.pageGutter)
                            .padding(.bottom, OneDayMetrics.spacingXL)
                    }
                    .transition(.opacity)
                }
            }
            .pageSelectionMotion(page)
        }
        .onAppear {
            if DemoMode.current == .connectPage {
                serverText = "your-hermes.example.com"
                username = "admin"
                password = "demo-password"
            } else {
                if serverText.isEmpty,
                   let savedBase = appState.config?.baseString
                    ?? appState.lastConnectedBaseURL
                    ?? KeychainStore.read(account: CredentialKey.baseURL),
                   !savedBase.isEmpty {
                    serverText = savedBase
                }
                if username.isEmpty,
                   let stored = appState.config?.username
                    ?? KeychainStore.read(account: CredentialKey.username)
                    ?? appState.lastDashboardUsername,
                   !stored.isEmpty {
                    username = stored
                }
            }
        }
        .sheet(isPresented: $showSelfCheck) {
            NavigationStack {
                ConnectionSelfCheckView(target: selfCheckTarget)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showSelfCheck = false }
                        }
                    }
            }
            .fullscreenPopBridge()
            .presentationDetents([.large])
        }
        .sheet(item: $legalSheet) { kind in
            NavigationStack {
                LegalDocumentView(kind: kind)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { legalSheet = nil }
                        }
                    }
            }
            .fullscreenPopBridge()
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showFeedbackSheet) {
            NavigationStack {
                FeedbackView(initialCategory: .connection, isPresentedModally: true)
            }
            .fullscreenPopBridge()
        }
    }

    private func goToPage(_ next: Page) {
        page = next
    }

    // MARK: - 登录

    private var loginPage: some View {
        VStack(spacing: OneDayMetrics.spacingL) {
            VStack(spacing: OneDayMetrics.spacingS) {
                connectionMark(size: 88)
                Text(L10n.string("有天"))
                    .font(.largeTitle.bold())
                    .foregroundStyle(DesignTokens.pageText)
                    .accessibilityAddTraits(.isHeader)
                Text("使用 Hermes Dashboard 的账号和密码登录。")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.formHint)
            }
            .multilineTextAlignment(.center)

            if let notice = appState.authExpiredNotice, !notice.isEmpty {
                Label(L10n.string(notice), systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(DesignTokens.pageText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            passwordFields
                .disabled(isConnecting)

            VStack(spacing: OneDayMetrics.spacingS) {
                Button("验证并连接", action: submit)
                    .buttonStyle(.odPrimary)
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("connect.submit")
                    .id("loginAction")

                Button {
                    Haptics.selection()
                    appState.enterInteractiveDemo()
                } label: {
                    Text("先体验一下（无需服务器）")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(DesignTokens.linkText)
                        .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
                .disabled(isConnecting)
                .accessibilityIdentifier("connect.tryDemo")
            }

            VStack(spacing: OneDayMetrics.spacingS) {
                if failure != nil {
                    selfCheckButton
                }
                Button {
                    helpReturn = .login
                    goToPage(.help)
                } label: {
                    Label("连接指南", systemImage: "questionmark.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(DesignTokens.pageText)
                        .frame(minHeight: OneDayMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .disabled(isConnecting)
                .buttonStyle(.odPressable)
                .accessibilityLabel(L10n.string("还没有部署或连接遇到问题？查看指南"))
                .accessibilityIdentifier("connect.guide")
                connectLegalConsent
            }
        }
    }

    private func connectionMark(size: CGFloat) -> some View {
        SwallowMark()
            .fill(DesignTokens.linkText.gradient)
            .matchedGeometryEffect(id: "connectMark", in: connectHeroNS)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var connectLegalConsent: some View {
        Text(connectLegalAttributed)
            .font(.caption)
            .foregroundStyle(DesignTokens.formHint)
            .tint(DesignTokens.linkText)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .environment(
                \.openURL,
                OpenURLAction { url in
                    switch url.absoluteString {
                    case "oneday://legal/privacy":
                        legalSheet = .privacy
                        return .handled
                    case "oneday://legal/terms":
                        legalSheet = .terms
                        return .handled
                    default:
                        return .systemAction
                    }
                }
            )
    }

    private var connectLegalAttributed: AttributedString {
        var text = AttributedString(
            L10n.string("连接即表示已阅读并同意")
        )
        text.append(AttributedString(" "))
        var privacy = AttributedString(L10n.string("《隐私政策》"))
        privacy.link = URL(string: "oneday://legal/privacy")
        privacy.foregroundColor = DesignTokens.linkText
        privacy.underlineStyle = .single
        text.append(privacy)
        text.append(AttributedString(L10n.string("与")))
        var terms = AttributedString(L10n.string("《用户协议》"))
        terms.link = URL(string: "oneday://legal/terms")
        terms.foregroundColor = DesignTokens.linkText
        terms.underlineStyle = .single
        text.append(terms)
        return text
    }

    private func revealLoginAction(_ proxy: ScrollViewProxy) {
        withAnimation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion)) {
            proxy.scrollTo("loginAction", anchor: .bottom)
        }
    }

    private var passwordFields: some View {
        VStack(spacing: 0) {
            ServerAddressFieldRow(text: $serverText, errorMessage: formError)
                .onChange(of: serverText) { formError = nil }
                .id("serverAddress")
            GroupDivider(inset: OneDayMetrics.spacingM)
            ServerUsernameFieldRow(text: $username)
            GroupDivider(inset: OneDayMetrics.spacingM)
            ServerSecretFieldRow(
                label: "密码", text: $password, placeholder: "面板登录密码",
                fieldIdentifier: "connect.password", onFocusChange: { passwordFocused = $0 }
            )
            .textContentType(.password)
            .submitLabel(.go)
            .onSubmit { if canSubmit { submit() } }
        }
        .tint(DesignTokens.linkText(on: DesignTokens.settingsSurface))
        .connectionSurface()
    }

    // MARK: - 服务器校验

    @ViewBuilder
    private var connectingPage: some View {
        if let failure {
            failureFace(failure)
        } else {
            VStack(spacing: OneDayMetrics.spacingL) {
                connectionMark(size: 112)
                Text("正在连接服务器")
                    .font(.title.bold())
                    .foregroundStyle(DesignTokens.pageText)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                stepsList
            }
        }
    }

    private var stepsList: some View {
        VStack(spacing: 0) {
            ForEach(OnboardingStep.allCases, id: \.rawValue) { step in
                if step != .addressFormat {
                    GroupDivider(inset: OneDayMetrics.spacingM)
                }
                let state = stepStates[step] ?? .waiting
                HStack(spacing: OneDayMetrics.spacingSM) {
                    stepIcon(state)
                        .frame(width: OneDayMetrics.spacingL)
                        .accessibilityHidden(true)
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: OneDayMetrics.spacingXS))
                        : AnyLayout(HStackLayout(spacing: OneDayMetrics.spacingS))
                    layout {
                        Text(step.label())
                            .font(.body)
                            .foregroundStyle(DesignTokens.settingsText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        switch state {
                        case .done: Text("通过")
                        case .failed: Text("失败")
                        case .active: Text("检查中")
                        case .waiting: EmptyView()
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.formFieldHint)
                }
                .padding(.horizontal, OneDayMetrics.spacingM)
                .padding(.vertical, OneDayMetrics.spacingS)
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .accessibilityElement(children: .combine)
            }
        }
        .connectionSurface()
    }

    @ViewBuilder
    private func stepIcon(_ state: StepState) -> some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(DesignTokens.linkText(on: DesignTokens.settingsSurface))
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(DesignTokens.danger)
        case .active:
            ProgressView().tint(DesignTokens.linkText(on: DesignTokens.settingsSurface))
        case .waiting:
            Image(systemName: "circle")
                .foregroundStyle(DesignTokens.formFieldHint)
        }
    }

    private func failureFace(_ failure: OnboardingFailure) -> some View {
        VStack(spacing: OneDayMetrics.spacingL) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(DesignTokens.danger)
                .accessibilityHidden(true)

            VStack(spacing: OneDayMetrics.spacingSM) {
                Text(failure.headline())
                    .font(.title.bold())
                    .foregroundStyle(DesignTokens.pageText)
                    .accessibilityAddTraits(.isHeader)
                Text(failure.advice())
                    .font(.body)
                    .foregroundStyle(DesignTokens.formHint)
            }
            .multilineTextAlignment(.center)

            // Correcting credentials is more useful than sending the same rejected password again.
            VStack(spacing: OneDayMetrics.spacingS) {
                if failure.kind == .credentialRejected || failure.kind == .rateLimited {
                    editButton.buttonStyle(.odPrimary)
                    retryButton.foregroundStyle(DesignTokens.pageText).buttonStyle(.odPressable)
                } else {
                    retryButton.buttonStyle(.odPrimary)
                    editButton.foregroundStyle(DesignTokens.pageText).buttonStyle(.odPressable)
                }
            }

            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: OneDayMetrics.spacingS))
                : AnyLayout(HStackLayout(spacing: OneDayMetrics.spacingM))
            layout {
                Button {
                    helpReturn = .connecting
                    goToPage(.help)
                } label: {
                    Text("查看连接帮助").frame(minHeight: OneDayMetrics.minTapTarget)
                }
                selfCheckButton
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(DesignTokens.linkText)
            .buttonStyle(.odPressable)
        }
    }

    private var editButton: some View {
        Button { goToPage(.login) } label: {
            Text("修改连接信息").frame(minHeight: OneDayMetrics.minTapTarget)
        }
    }

    private var retryButton: some View {
        Button(action: submit) {
            Text("重新连接").frame(minHeight: OneDayMetrics.minTapTarget)
        }
        .disabled(isConnecting)
    }

    private var selfCheckButton: some View {
        Button {
            showSelfCheck = true
        } label: {
            Text("查看连接自检")
                .font(.callout.weight(.medium))
                .foregroundStyle(DesignTokens.linkText)
                .frame(minHeight: OneDayMetrics.minTapTarget)
        }
        .buttonStyle(.odPressable)
    }

    private var selfCheckTarget: ConnectionSelfCheckView.Target? {
        guard let config = ServerConfig(rawInput: serverText) else {
            return nil
        }
        return ConnectionSelfCheckView.Target(config: config, checkSession: false)
    }

    // MARK: - 连接帮助

    private var helpPage: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingL) {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                Button {
                    goToPage(helpReturn)
                } label: {
                    Label("返回", systemImage: "chevron.backward")
                        .font(.body.weight(.medium))
                        .foregroundStyle(DesignTokens.linkText)
                        .frame(minHeight: OneDayMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
                .accessibilityIdentifier("connect.guide.back")
                Text("连接指南")
                    .font(.largeTitle.bold())
                    .foregroundStyle(DesignTokens.pageText)
                    .accessibilityAddTraits(.isHeader)
            }

            VStack(spacing: 0) {
                helpRow(
                    systemImage: "server.rack", title: "服务器地址",
                    detail: "填写手机能访问的域名或 IP，例如 hermes.example.com 或 192.168.1.8:9119。默认使用 HTTPS。仅支持 HTTP 的服务器需写明 http://。"
                )
                GroupDivider(inset: OneDayMetrics.spacingM)
                helpRow(
                    systemImage: "person.crop.circle", title: "密码登录",
                    detail: "使用 Hermes Dashboard 的账号和密码登录。"
                )
            }
            .connectionSurface()

            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                helpGroupTitle("还没有部署？")
                Text("Hermes 是 Nous Research 开源的个人 AI 智能体，运行在你自己的服务器或 Mac 上。启动 Dashboard 并开启密码登录后，即可回到这里连接。")
                    .font(.callout)
                    .foregroundStyle(DesignTokens.formHint)
                Link(destination: URL(string: "https://github.com/NousResearch/hermes-agent")!) {
                    HStack(spacing: OneDayMetrics.spacingXS) {
                        Text("打开 Hermes 官方仓库")
                        Image(systemName: "arrow.up.forward")
                            .font(.caption)
                            .accessibilityHidden(true)
                    }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DesignTokens.linkText)
                    .frame(minHeight: OneDayMetrics.minTapTarget)
                    .contentShape(Rectangle())
                }
            }

            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                helpGroupTitle("反馈")
                VStack(spacing: 0) {
                    Button {
                        Haptics.selection()
                        showFeedbackSheet = true
                    } label: {
                        helpRow(
                            systemImage: "paperplane", title: "应用内提交反馈",
                            detail: "免登录直达，自动附带脱敏设备与版本信息",
                            indicator: "chevron.right"
                        )
                    }
                    .buttonStyle(.settingsRow)
                    GroupDivider(inset: OneDayMetrics.spacingM)
                    Link(destination: URL(string: "https://github.com/yyyyymmmmm/oneday-app/issues")!) {
                        helpRow(
                            systemImage: "text.bubble", title: "在 GitHub 提交公开议题",
                            detail: "适合开发者追踪开源进展", indicator: "arrow.up.forward"
                        )
                    }
                }
                .connectionSurface()
                Text("请勿在公开议题中粘贴密钥、服务器地址或个人数据。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.formHint)
            }
        }
        .accessibilityAction(.escape) { goToPage(helpReturn) }
    }

    private func helpGroupTitle(_ title: String) -> some View {
        Text(L10n.string(title))
            .font(.headline)
            .foregroundStyle(DesignTokens.pageText)
            .accessibilityAddTraits(.isHeader)
    }

    private func helpRow(
        systemImage: String, title: String, detail: String, indicator: String? = nil
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: OneDayMetrics.spacingSM) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: systemImage)
                    .font(.body)
                    .foregroundStyle(DesignTokens.linkText(on: DesignTokens.settingsSurface))
                    .frame(width: OneDayMetrics.spacingL)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                Text(L10n.string(title))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(DesignTokens.settingsText)
                Text(L10n.string(detail))
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.formFieldHint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let indicator {
                Image(systemName: indicator)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DesignTokens.formFieldHint)
                    .accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(OneDayMetrics.spacingM)
        .contentShape(Rectangle())
    }

    // MARK: - 提交（四步真实检查）

    private func submit() {
        guard !isConnecting else { return }
        formError = nil
        failure = nil
        guard let config = ServerConfig(rawInput: serverText) else {
            formError = OnboardingFailure(
                step: .addressFormat, kind: .invalidAddress
            ).advice()
            if page != .login {
                goToPage(.login)
            }
            Haptics.error()
            return
        }
        let previousServer = appState.lastConnectedBaseURL
        stepStates = [.addressFormat: .done]
        goToPage(.connecting)
        isConnecting = true
        Task {
            defer { isConnecting = false }
            var current: OnboardingStep?
            let onStep: (OnboardingStep) -> Void = { step in
                if let previous = current {
                    stepStates[previous] = .done
                }
                current = step
                stepStates[step] = .active
            }
            do {
                let info = try await appState.connectWithPassword(
                    config: config,
                    username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                    password: password,
                    onStep: onStep
                )
                for step in OnboardingStep.allCases {
                    stepStates[step] = .done
                }
                password = ""
                hasDefaultModel = info.hasDefaultModel
                if FirstRunOnboardingPersistence.shouldOfferSetup(
                    for: config.baseString, previousServer: previousServer
                ) {
                    goToPage(.success)
                } else {
                    Haptics.success()
                    appState.activatePreparedConnection()
                }
            } catch let failureError as OnboardingFailure {
                if let current {
                    stepStates[current] = .failed
                }
                failure = failureError
                Haptics.error()
            } catch {
                if let current {
                    stepStates[current] = .failed
                }
                failure = OnboardingFailure(
                    step: current ?? .serviceInfo, kind: .other
                )
                Haptics.error()
            }
        }
    }
}

private extension View {
    func connectionSurface() -> some View {
        background(
            DesignTokens.settingsSurface,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.fieldCorner, style: .continuous)
        )
    }
}
