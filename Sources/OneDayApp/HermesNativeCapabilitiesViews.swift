import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

// MARK: - 1. 服务商 OAuth 登录、Nous Portal 与密钥一键验证

struct ProviderOAuthPortalView: View {
    let provider: OAuthProviderItem
    var onChange: () async -> Void
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.openURL) private var openURL
    @State private var updated: OAuthProviderItem?
    @State private var portal: NousPortalStatus?
    @State private var session: OAuthSessionResponse?
    @State private var manualCode = ""
    @State private var loading = false
    @State private var confirmingDisconnect = false
    @State private var errorMessage: String?
    private var account: OAuthProviderItem { updated ?? provider }

    var body: some View {
        List {
            Section {
                LabeledContent {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        Image(systemName: account.connected ? "checkmark.circle.fill" : "circle")
                            .accessibilityHidden(true)
                        Text(account.connected ? L10n.string("已授权") : L10n.string("尚未授权"))
                    }
                    .font(.rowSubtitle)
                    .foregroundStyle(account.connected ? DesignTokens.successText : DesignTokens.secondaryText)
                } label: { Text("账号状态").font(.rowTitleL) }
                .settingsSeparatorToIconEdge()
                if let identity = account.account {
                    LabeledContent {
                        Text(identity).font(.rowSubtitle).foregroundStyle(DesignTokens.secondaryText)
                    } label: { Text("账号").font(.rowTitleL) }
                    .settingsSeparatorToIconEdge()
                }
                if let session {
                    if let code = session.userCode {
                        LabeledContent("设备验证码") {
                            Button {
                                UIPasteboard.general.string = code
                                Haptics.selection()
                            } label: {
                                Label(code, systemImage: "doc.on.doc").font(.headline.monospaced())
                            }
                            .accessibilityLabel("复制设备验证码 \(code)")
                            .frame(minHeight: 44)
                        }
                    }
                    if let url = authorizationURL(session) {
                        Link(destination: url) { Label("打开服务商授权页", systemImage: "safari") }
                    }
                    if account.flowType == "pkce" {
                        TextField("粘贴授权回调", text: $manualCode)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("提交授权码") { Task { await submit(session) } }
                            .disabled(loading || manualCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Label("等待服务商确认", systemImage: "clock")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("取消本次授权", role: .cancel) { Task { await cancel(session) } }.disabled(loading)
                } else if account.connected {
                    if account.disconnectable {
                        Button("断开账号", role: .destructive) { confirmingDisconnect = true }
                    }
                } else if account.flowType == "external" {
                    Text("在 Hermes 服务器完成登录后，刷新账号状态。").font(.subheadline)
                    if let command = account.cliCommand {
                        Text(command).font(.body.monospaced()).textSelection(.enabled)
                    }
                    Button("刷新账号状态") { Task { await refresh(); await onChange() } }
                } else {
                    Button { Task { await start() } } label: {
                        Label("前往服务商授权", systemImage: "arrow.up.right.square")
                    }.disabled(loading)
                }
                if loading { ProgressView() }
            } footer: {
                if !account.connected && account.flowType != "external" {
                    Text("在服务商页面确认账号和授权范围，完成后返回 OneDay。")
                }
            }
            .settingsSectionRows(settingsRowSurface)
            if account.connected, let group = appState.chatModelGroups.first(where: {
                $0.choices.contains { $0.providerField == account.id }
            }) {
                Section {
                    ForEach(group.choices) { choice in
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            Text(choice.model).font(.rowTitleL).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: OneDayMetrics.spacingS)
                            if choice.isDefault {
                                Text("默认").font(.rowSubtitle).foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                        .settingsSeparatorToIconEdge()
                    }
                } header: { SettingsSectionHeader(L10n.string("账号模型目录")) }
                .settingsSectionRows(settingsRowSurface)
            }
            if account.id == "nous" { portalSection }
            if let errorMessage {
                Section { InlineError(errorMessage) }
                    .settingsSectionRows(settingsRowSurface)
            }
        }
        .settingsListLayout(minimumRowHeight: OneDayMetrics.settingsNavigationRowHeight)
        .navigationTitle(account.displayName)
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    ProviderBrandMark(id: account.id, fallback: "person.crop.circle", size: 20)
                    Text(account.displayName).font(.headline)
                }
                .accessibilityAddTraits(.isHeader)
            }
        }
        .task { await refresh() }
        .refreshable { await refresh(); await onChange() }
        .task(id: session?.sessionID) { if let session { await poll(session) } }
        .confirmationDialog("断开这个账号？", isPresented: $confirmingDisconnect) {
            Button("断开账号", role: .destructive) { Task { await disconnect() } }
        } message: { Text("通过这个账号调用模型的对话将需要重新授权。") }
    }

    private func authorizationURL(_ session: OAuthSessionResponse) -> URL? {
        guard let raw = session.authURL ?? session.verificationURI,
              let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil
        else { return nil }
        return url
    }

    private func refresh() async {
        guard !appState.isDemo else { return }
        do {
            let items = try await appState.performAdmin { client, config in
                try await client.oauthProviders(config: config)
            }
            updated = items.first { $0.id == provider.id }
            if provider.id == "nous" {
                portal = try await appState.performAdmin { client, config in
                    try await client.nousPortalStatus(config: config)
                }
            }
        } catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
    }

    private func start() async {
        guard !loading, session == nil else { return }
        loading = true
        defer { loading = false }
        errorMessage = nil
        do {
            let next = try await appState.performAdmin { client, config in
                try await client.startOAuthLogin(config: config, providerID: provider.id)
            }
            guard next.sessionID != nil, let url = authorizationURL(next) else {
                errorMessage = L10n.string("服务商未返回有效的授权链接，请重试。")
                return
            }
            manualCode = ""
            session = next
            openURL(url)
        } catch { errorMessage = error.localizedDescription }
    }

    private func poll(_ pending: OAuthSessionResponse) async {
        guard let id = pending.sessionID else { return }
        let deadline = Date().addingTimeInterval(Double(pending.expiresIn))
        while Date() < deadline {
            do { try await Task.sleep(for: .seconds(pending.pollInterval)) } catch { return }
            guard session?.sessionID == id else { return }
            do {
                let state = try await appState.performAdmin { client, config in
                    try await client.pollOAuthSession(config: config, providerID: provider.id, sessionID: id)
                }
                guard !Task.isCancelled, session?.sessionID == id else { return }
                if state.connected {
                    await completed()
                    return
                }
                if state.status != "pending" || state.error != nil {
                    errorMessage = state.error ?? L10n.string("授权已结束，请重新发起。")
                    session = nil
                    return
                }
                errorMessage = nil
            } catch {
                if Task.isCancelled { return }
                errorMessage = error.localizedDescription
            }
        }
        guard session?.sessionID == id else { return }
        errorMessage = L10n.string("授权已过期，请重新发起。")
        session = nil
    }

    private func completed() async {
        // Keep the polling task alive until both account and model readbacks finish.
        errorMessage = nil
        await refresh()
        await onChange()
        manualCode = ""
        session = nil
    }

    private func submit(_ pending: OAuthSessionResponse) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let state = try await appState.performAdmin { client, config in
                try await client.submitOAuthCode(config: config, providerID: provider.id,
                    sessionID: pending.sessionID, code: manualCode.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if state.connected { await completed() } else { errorMessage = state.error }
        } catch { errorMessage = error.localizedDescription }
    }

    private func cancel(_ pending: OAuthSessionResponse) async {
        guard let id = pending.sessionID else { return }
        loading = true
        defer { loading = false }
        do {
            try await appState.performAdmin { client, config in try await client.cancelOAuthSession(config: config, sessionID: id) }
            session = nil
            manualCode = ""
            errorMessage = nil
        } catch { errorMessage = error.localizedDescription }
    }

    private func disconnect() async {
        loading = true
        defer { loading = false }
        do {
            try await appState.performAdmin { client, config in try await client.disconnectOAuthProvider(config: config, providerID: provider.id) }
            await completed()
        } catch { errorMessage = error.localizedDescription }
    }

    private var portalSection: some View {
        Section {
            if loading && portal == nil {
                SettingsInlineLoadingRow(message: "正在读取 Nous Portal 状态…")
            } else if let portal {
                SettingsValueRow(
                    symbol: "sparkles",
                    tint: DesignTokens.accent,
                    title: "登录状态",
                    value: portal.loggedIn ? "已登录" : "未登录"
                )
                if let email = portal.email, !email.isEmpty {
                    SettingsValueRow(symbol: "envelope", tint: DesignTokens.accent, title: "账号", value: email)
                }
                if let plan = portal.plan, !plan.isEmpty {
                    SettingsValueRow(symbol: "crown", tint: DesignTokens.accent, title: "套餐", value: plan)
                }
                if let provider = portal.provider, !provider.isEmpty {
                    SettingsValueRow(symbol: "cpu", tint: DesignTokens.accent, title: "当前推理源", value: provider)
                }
                if !portal.toolRoutes.isEmpty {
                    DisclosureGroup("工具网关路由（\(portal.toolRoutes.count)）") {
                        ForEach(portal.toolRoutes.keys.sorted(), id: \.self) { tool in
                            LabeledContent(tool, value: portal.toolRoutes[tool] ?? "—")
                                .font(.footnote)
                        }
                    }
                    .font(.rowTitleL)
                }
            } else {
                Text("暂未读取到 Nous Portal 信息，下拉可刷新。")
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        } header: {
            SettingsSectionHeader("Nous Portal")
        }
        .settingsSectionRows(settingsRowSurface)
    }

}

struct ProviderKeyValidationView: View {
    @Environment(AppState.self) private var appState
    @State private var validateProvider = "openai"
    @State private var validateAPIKey = ""
    @State private var validateBaseURL = ""
    @State private var validating = false
    @State private var validateResult: ProviderValidateResult?
    @State private var errorMessage: String?

    var body: some View {
        List {
            keyValidationSection
            if let errorMessage { Section { InlineError(errorMessage) } }
        }
        .settingsListLayout().navigationTitle("密钥测试").modifier(SettingsDetailTitle())
    }

    private var keyValidationSection: some View {
        Section {
            Picker("服务商", selection: $validateProvider) {
                Text("OpenAI").tag("openai")
                Text("Anthropic").tag("anthropic")
                Text("OpenRouter").tag("openrouter")
                Text("Google Gemini").tag("google")
                Text("DeepSeek").tag("deepseek")
                Text("Nous Portal").tag("nous")
                Text("自定义 / 兼容 OpenAI").tag("custom")
            }
            .font(.rowTitleL)

            SecureField("输入 API Key 实测连通性", text: $validateAPIKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.body.monospaced())

            TextField("可选 Base URL（如 https://api.openai.com/v1）", text: $validateBaseURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .font(.footnote.monospaced())

            SettingsPrimaryCapsuleButton(
                title: validating ? "正在验证…" : "一键验证密钥连通性",
                symbol: "checkmark.shield",
                isLoading: validating,
                isDisabled: validateAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ) {
                Task { await runKeyValidation() }
            }
            .padding(.vertical, 4)

            if let res = validateResult {
                SettingsInlineBanner(
                    symbol: res.valid ? "checkmark.circle.fill" : "xmark.octagon.fill",
                    message: res.modelCount.map { "\(res.message)（目录中有 \($0) 个模型）" } ?? res.message,
                    tone: res.valid ? .healthy : .error
                )
            }
        } header: {
            SettingsSectionHeader("密钥测试")
        }
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func runKeyValidation() async {
        validating = true
        validateResult = nil
        defer { validating = false }
        do {
            let result = try await appState.performAdmin { client, config in
                try await client.validateProviderKey(
                    config: config,
                    provider: validateProvider,
                    apiKey: validateAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
                    baseURL: validateBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            validateResult = result
            if result.valid { Haptics.success() } else { Haptics.error() }
        } catch {
            errorMessage = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
    }
}

// MARK: - 2. Telegram / WhatsApp 向导配对与消息中继

struct MessagingOnboardingRelayView: View {
    @Environment(AppState.self) private var appState

    @State private var pairingMode = 0
    @State private var selectedPlatform = "telegram"
    @State private var telegramBotToken = ""
    @State private var onboardingPlatform: String?
    @State private var onboardingState: MessagingOnboardingState?
    @State private var pollTask: Task<Void, Never>?

    @State private var relay: MessagingRelayResponse?
    @State private var relayPlatform = "telegram"
    @State private var relayLink: MessagingRelayLinkReceipt?
    @State private var busy = false
    @State private var feedback: String?
    @State private var errorText: String?

    var body: some View {
        List {
            if let errorText {
                Section {
                    SettingsInlineBanner(symbol: "exclamationmark.triangle.fill", message: errorText, tone: .error)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            }

            if let feedback {
                Section {
                    SettingsInlineBanner(symbol: "checkmark.circle.fill", message: feedback, tone: .healthy)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            }

            Picker("频道配对", selection: $pairingMode) {
                Text("频道配对").tag(0)
                Text("消息中继").tag(1)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
            if pairingMode == 1 {
                relaySection
            } else if let state = onboardingState, let plat = onboardingPlatform {
                activeOnboardingSection(platform: plat, state: state)
            } else {
                onboardingLaunchSection
            }
        }
        .settingsListLayout()
        .pageSelectionMotion(pairingMode)
        .navigationTitle("频道配对")
        .modifier(SettingsDetailTitle())
        .refreshable { await loadRelay() }
        .task { await loadRelay() }
        .onDisappear { pollTask?.cancel() }
    }

    private var onboardingLaunchSection: some View {
        Section {
            Picker("平台", selection: $selectedPlatform) {
                Text("Telegram").tag("telegram")
                Text("WhatsApp").tag("whatsapp")
            }.disabled(busy)
            if selectedPlatform == "telegram" {
                SecureField("Bot Token（选填）", text: $telegramBotToken)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            Button(selectedPlatform == "telegram" ? "开始 Telegram 配对" : "获取 WhatsApp 配对码") {
                let platform = selectedPlatform
                let token = platform == "telegram" ? telegramBotToken : nil
                Task { await startOnboarding(platform: platform, token: token) }
            }.disabled(busy)
        } header: {
            SettingsSectionHeader("快速配对")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func activeOnboardingSection(platform: String, state: MessagingOnboardingState) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("\(platform.capitalized) 配对会话")
                        .font(.headline)
                    Spacer()
                    SettingsStatusPill(
                        text: state.status,
                        tone: state.status == "ready" || state.status == "paired" ? .healthy : .warning
                    )
                }
                if let qrURL = state.qrDataURL, let image = decodeDataURLImage(qrURL) {
                    HStack {
                        Spacer()
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 196, height: 196)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Spacer()
                    }
                } else if let qrText = state.qrText, !qrText.isEmpty {
                    Text(qrText)
                        .font(.caption.monospaced())
                        .foregroundStyle(DesignTokens.secondaryText)
                        .textSelection(.enabled)
                }
                if let msg = state.message, !msg.isEmpty {
                    Text(msg)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                HStack(spacing: 10) {
                    Button("应用并启用") {
                        Task { await applyOnboarding(platform: platform, pairingID: state.pairingID) }
                    }
                    .buttonStyle(.borderedProminent)
                    Button("取消", role: .destructive) {
                        Task { await cancelOnboarding(platform: platform, pairingID: state.pairingID) }
                    }
                    .buttonStyle(.bordered)
                }
                .font(.footnote.weight(.semibold))
            }
            .padding(.vertical, 6)
        } header: {
            SettingsSectionHeader("配对进度")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private var relaySection: some View {
        Section {
            HStack {
                Picker("目标平台", selection: $relayPlatform) {
                    Text("Telegram").tag("telegram")
                    Text("WhatsApp").tag("whatsapp")
                    Text("Discord").tag("discord")
                    Text("Slack").tag("slack")
                    Text("飞书").tag("feishu")
                    Text("企业微信").tag("wecom")
                }
                .font(.rowTitleL)
                Button("生成绑定码") {
                    Task { await requestRelayLink() }
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            }

            if let link = relayLink {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("绑定码：\(link.code)")
                            .font(.headline.monospaced())
                            .foregroundStyle(DesignTokens.accent)
                        Spacer()
                        Button("复制") {
                            UIPasteboard.general.string = link.code
                            Haptics.success()
                            feedback = "已复制中继绑定码"
                        }
                        .font(.caption.weight(.semibold))
                    }
                    if let inst = link.instructions, !inst.isEmpty {
                        Text(inst)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .padding(.vertical, 4)
            }

            if let accounts = relay?.accounts, !accounts.isEmpty {
                ForEach(accounts) { account in
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "link")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(account.displayName ?? account.platformUserID)
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                            Text("\(account.platform.capitalized) · \(account.platformUserID)")
                                .font(.caption.monospaced())
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Spacer()
                    }
                    .springSwipeActions(trailing: [
                        .destructive("解绑", systemImage: "link.badge.plus", doneTitle: "已解绑") {
                            Task { await unlinkRelay(account) }
                        },
                    ])
                }
            } else {
                Text("暂无已绑定的中继账号。")
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        } header: {
            SettingsSectionHeader("消息中继")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func decodeDataURLImage(_ dataURL: String) -> UIImage? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let b64 = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
    }

    private func startOnboarding(platform: String, token: String?) async {
        busy = true
        errorText = nil
        feedback = nil
        defer { busy = false }
        do {
            let state = try await appState.performAdmin { client, config in
                try await client.startMessagingOnboarding(config: config, platform: platform, botToken: token)
            }
            onboardingPlatform = platform
            onboardingState = state
            pollTask?.cancel()
            pollTask = Task {
                for _ in 0..<40 {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled else { return }
                    if let next = try? await appState.performAdmin({ client, config in
                        try await client.pollMessagingOnboarding(config: config, platform: platform, pairingID: state.pairingID)
                    }) {
                        onboardingState = next
                        if next.status == "paired" || next.status == "ready" || next.status == "completed" {
                            return
                        }
                    }
                }
            }
        } catch {
            errorText = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
    }

    private func applyOnboarding(platform: String, pairingID: String) async {
        do {
            _ = try await appState.performAdmin { client, config in
                try await client.applyMessagingOnboarding(config: config, platform: platform, pairingID: pairingID)
            }
            Haptics.success()
            pollTask?.cancel()
            onboardingState = nil
            onboardingPlatform = nil
            feedback = "\(platform.capitalized) 配对已生效"
        } catch {
            errorText = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
    }

    private func cancelOnboarding(platform: String, pairingID: String) async {
        pollTask?.cancel()
        onboardingState = nil
        onboardingPlatform = nil
        try? await appState.performAdmin { client, config in
            try await client.cancelMessagingOnboarding(config: config, platform: platform, pairingID: pairingID)
        }
    }

    private func loadRelay() async {
        relay = try? await appState.performAdmin { client, config in
            try await client.messagingRelay(config: config)
        }
    }

    private func requestRelayLink() async {
        busy = true
        errorText = nil
        defer { busy = false }
        do {
            relayLink = try await appState.performAdmin { client, config in
                try await client.requestMessagingRelayLink(config: config, platform: relayPlatform)
            }
            Haptics.success()
        } catch {
            errorText = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
    }

    private func unlinkRelay(_ account: MessagingRelayAccount) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.unlinkMessagingRelayAccount(
                    config: config, platform: account.platform, platformUserID: account.platformUserID
                )
            }
            Haptics.success()
            await loadRelay()
        } catch {
            errorText = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
    }
}

// MARK: - 3. 工作区项目浏览与文本文件在线编辑 (/api/chat/workspaces + /api/fs/*)

struct WorkspaceFilesBrowserView: View {
    @Environment(AppState.self) private var appState

    @State private var workspaces: [ChatWorkspaceItem] = []
    @State private var currentPath = ""
    @State private var directoryRequest: UUID?
    @State private var entries: [WorkspaceFSItem] = []
    @State private var errorText: String?

    @State private var editingFile: WorkspaceFSItem?
    @State private var editingContent = ""
    @State private var savingFile = false
    @State private var saveNotice: String?

    var body: some View {
        List {

            if !workspaces.isEmpty {
                Section {
                    ForEach(workspaces) { ws in
                        Button {
                            Task { await openDirectory(ws.path) }
                        } label: {
                            HStack(spacing: OneDayMetrics.spacingSM) {
                                SettingsRowIcon(symbol: ws.isGitRepo ? "arrow.triangle.branch" : "folder")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ws.name)
                                        .font(.rowTitleL)
                                        .foregroundStyle(DesignTokens.primaryText)
                                    Text(ws.path)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(DesignTokens.secondaryText)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                if currentPath == ws.path {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(DesignTokens.accent)
                                }
                            }
                            .frame(minHeight: OneDayMetrics.settingsRowHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.settingsRow)
                    }
                } header: {
                    SettingsSectionHeader("已发现工作区")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }

            Section {
                if !currentPath.isEmpty {
                    HStack {
                        Text(currentPath)
                            .font(.caption.monospaced())
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer()
                        if currentPath != "/" {
                            Button("上一级") {
                                let parent = (currentPath as NSString).deletingLastPathComponent
                                Task { await openDirectory(parent.isEmpty ? "/" : parent) }
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                }
                if currentPath.isEmpty && errorText == nil {
                    SettingsInlineLoadingRow(message: "正在读取目录…")
                } else if !currentPath.isEmpty && entries.isEmpty {
                    Text("当前目录为空。")
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                } else {
                    ForEach(entries) { item in
                        Button {
                            if item.isDirectory {
                                Task { await openDirectory(item.path) }
                            } else {
                                Task { await openFile(item) }
                            }
                        } label: {
                            HStack(spacing: OneDayMetrics.spacingSM) {
                                SettingsRowIcon(symbol: item.isDirectory ? "folder" : "doc.text")
                                Text(item.name)
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.primaryText)
                                    .lineLimit(1)
                                Spacer()
                                if let size = item.sizeBytes, !item.isDirectory {
                                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DesignTokens.tertiaryText)
                            }
                            .frame(minHeight: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.settingsRow)
                    }
                }
            } header: {
                SettingsSectionHeader("目录内容")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
            if let errorText {
                Section {
                    SettingsInlineBanner(symbol: "exclamationmark.triangle.fill", message: errorText, tone: .error)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            }
        }
        .settingsListLayout()
        .navigationTitle("工作区")
        .modifier(SettingsDetailTitle())
        .task { if currentPath.isEmpty { await initialLoad() } }
        .refreshable {
            if currentPath.isEmpty { await initialLoad() } else { await openDirectory(currentPath) }
        }
        .sheet(item: $editingFile) { file in
            NavigationStack {
                VStack(spacing: 0) {
                    if let saveNotice {
                        SettingsInlineBanner(symbol: "checkmark.circle.fill", message: saveNotice, tone: .healthy)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                    }
                    TextEditor(text: $editingContent)
                        .font(DesignTokens.codeFootnote)
                        .padding(12)
                }
                .navigationTitle(file.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { editingFile = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(savingFile ? "保存中…" : "保存") {
                            Task { await saveEditingFile(file) }
                        }
                        .disabled(savingFile)
                    }
                }
            }
            .presentationDetents([.large])
        }
    }

    private func initialLoad() async {
        let request = UUID()
        directoryRequest = request
        if let discovered = try? await appState.performAdmin({ client, config in
            try await client.chatWorkspaces(config: config, scan: true)
        }), !Task.isCancelled, directoryRequest == request { workspaces = discovered }
        let cwd = (try? await appState.performAdmin { client, config in
            try await client.fsDefaultCwd(config: config)
        }) ?? workspaces.first?.path ?? "/"
        guard !Task.isCancelled, directoryRequest == request else { return }
        await openDirectory(cwd)
    }

    private func openDirectory(_ path: String) async {
        let request = UUID()
        directoryRequest = request
        do {
            let resp = try await appState.performAdmin { client, config in
                try await client.fsList(config: config, path: path)
            }
            guard !Task.isCancelled, directoryRequest == request else { return }
            errorText = nil
            currentPath = resp.path.isEmpty ? path : resp.path
            entries = resp.entries.sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        } catch {
            guard !Task.isCancelled, directoryRequest == request else { return }
            errorText = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
    }

    private func openFile(_ item: WorkspaceFSItem) async {
        errorText = nil
        saveNotice = nil
        do {
            let textResp = try await appState.performAdmin { client, config in
                try await client.fsReadText(config: config, path: item.path)
            }
            editingContent = textResp.content
            editingFile = item
        } catch {
            errorText = (error as? HermesError)?.userMessage ?? "无法以文本打开该文件"
        }
    }

    private func saveEditingFile(_ item: WorkspaceFSItem) async {
        savingFile = true
        defer { savingFile = false }
        do {
            try await appState.performAdmin { client, config in
                try await client.fsWriteText(config: config, path: item.path, content: editingContent)
            }
            Haptics.success()
            saveNotice = "已保存到 \(item.path)"
        } catch {
            errorText = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
    }
}

// MARK: - 4. 原生屏幕流 (/api/display/ws) 与实时事件总线 (/api/events)

struct NativeDisplayAndEventsView: View {
    @Environment(AppState.self) private var appState

    @State private var eventBus = HermesRealtimeEventBus.shared
    @State private var displayTicket: HermesNativeDisplayBridge.TicketResult?
    @State private var requestingDisplay = false
    @State private var displayError: String?
    @State private var showFullScreenRFB = false

    var body: some View {
        List {

            Section {
                if let displayError {
                    SettingsInlineBanner(symbol: "exclamationmark.triangle.fill", message: displayError, tone: .error)
                }
                if let ticket = displayTicket {
                    HermesNativeRFBLiveView(wsURL: ticket.displayWSURL)
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(DesignTokens.separator, lineWidth: 0.5)
                        }
                        .padding(.vertical, 4)

                    HStack(spacing: 10) {
                        Button {
                            showFullScreenRFB = true
                        } label: {
                            Label("全屏查看", systemImage: "arrow.up.left.and.arrow.down.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            Task { await requestNativeDisplay() }
                        } label: {
                            Label("重连画面", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                    }
                    .font(.footnote.weight(.semibold))

                    SettingsValueRow(
                        symbol: "antenna.radiowaves.left.and.right",
                        tint: DesignTokens.accent,
                        title: "控制权归属",
                        value: ticket.leaseHolder ?? "观察模式"
                    )
                } else {
                    SettingsPrimaryCapsuleButton(
                        title: requestingDisplay ? "正在连接…" : "连接实时桌面",
                        symbol: "play.display",
                        isLoading: requestingDisplay
                    ) {
                        Task { await requestNativeDisplay() }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                SettingsSectionHeader("实时桌面")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            Section {
                HStack {
                    SettingsRowIcon(symbol: "bolt.horizontal")
                    Text("实时事件")
                        .font(.rowTitleL)
                    Spacer()
                    Button(eventBus.isConnected ? "断开" : "连接") {
                        if eventBus.isConnected {
                            eventBus.disconnect()
                        } else {
                            eventBus.connect(appState: appState)
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)

                if let err = eventBus.lastError, !eventBus.isConnected {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.danger)
                }

                if eventBus.recentEvents.isEmpty {
                    Text("连接后将实时推送服务端任务、工具与状态事件。")
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                } else {
                    ForEach(eventBus.recentEvents.prefix(30)) { event in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(event.topic)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DesignTokens.accent)
                                Spacer()
                                Text(event.timestamp, format: .dateTime.hour().minute().second())
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                            Text(event.summary)
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                SettingsSectionHeader("事件记录")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
        .settingsListLayout()
        .navigationTitle("桌面与事件")
        .modifier(SettingsDetailTitle())
        .fullScreenCover(isPresented: $showFullScreenRFB) {
            NavigationStack {
                Group {
                    if let ticket = displayTicket {
                        HermesNativeRFBLiveView(wsURL: ticket.displayWSURL)
                            .ignoresSafeArea(edges: .bottom)
                    }
                }
                .background(DesignTokens.scrimBlack)
                .navigationTitle("实时桌面")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showFullScreenRFB = false }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("重连") { Task { await requestNativeDisplay() } }
                    }
                }
            }
        }
    }

    private func requestNativeDisplay() async {
        requestingDisplay = true
        displayError = nil
        defer { requestingDisplay = false }
        do {
            let result = try await HermesNativeDisplayBridge.requestDisplayTicket(appState: appState)
            displayTicket = result
            Haptics.success()
        } catch {
            displayError = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
    }
}
