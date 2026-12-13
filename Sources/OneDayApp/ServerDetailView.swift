import OneDayDesign
import OneDayCore
import SwiftUI

extension GatewayRecovery {
    var symbol: String {
        switch self {
        case .offline: "wifi.slash"
        case .signIn: "person.crop.circle.badge.exclamationmark"
        case .unsupported: "exclamationmark.triangle"
        case .retrying: "arrow.triangle.2.circlepath"
        case .none: "server.rack"
        }
    }

    var message: String {
        switch self {
        case .offline: L10n.string("等待网络恢复")
        case .signIn: L10n.string("登录已失效")
        case .unsupported: L10n.string("服务器未启用新版会话协议")
        case .retrying: L10n.string("正在重新连接服务器")
        case .none: ""
        }
    }
}

/// Only the retry label ticks. VoiceOver reads a stable description instead of
/// announcing a new countdown value every second.
struct GatewayRecoveryText: View {
    let recovery: GatewayRecovery

    var body: some View {
        if case .retrying(.some) = recovery {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let seconds = recovery.retrySeconds(at: context.date)
                Text(seconds > 0
                    ? L10n.format("服务器连接中断，%lld 秒后重试", Int64(seconds))
                    : recovery.message)
                    .monospacedDigit()
            }
            .accessibilityLabel(L10n.string("服务器连接中断，将自动重试"))
        } else {
            Text(recovery.message)
        }
    }
}

/// 当前服务器的 Dashboard 登录与连接测试。
struct ServerDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface

    @State private var serverText = ""
    @State private var usernameText = ""
    @State private var passwordText = ""
    @State private var showPasswordReauth = false
    @State private var isSaving = false
    @State private var saveResult: String?
    @State private var saveFailed = false
    @State private var isRetesting = false
    @State private var retestResult: String?
    @State private var retestFailed = false
    @State private var showDisconnectConfirm = false
    @State private var savedServerSheet: SavedServerSheet?
    @State private var demoGatewayStore = MultiGatewayStore(defaults: nil)

    private enum SavedServerSheet: Identifiable {
        case add
        case login(SavedGatewayInstance)

        var id: String {
            switch self {
            case .add: "add"
            case .login(let server): server.id.uuidString
            }
        }
    }

    private var gatewayStore: MultiGatewayStore {
        appState.isDemo ? demoGatewayStore : .shared
    }

    private var recovery: GatewayRecovery { appState.gatewayRecovery }

    // Only an authentication failure should open credential entry. A network
    // failure alone says nothing about the account or the stored password.
    private var isSignedIn: Bool {
        appState.gatewayAuthIssue != .adminSessionExpired && appState.hasDashboardAuth
    }

    private var heroTone: SettingsStatusTone {
        if recovery == .signIn || recovery == .unsupported { return .error }
        switch appState.currentChatConnection {
        case .connected: return .healthy
        case .demo: return .neutral
        default: return .warning
        }
    }

    private var heroStatusText: String {
        if recovery == .signIn { return L10n.string("需重新登录") }
        if recovery == .offline { return L10n.string("离线") }
        return L10n.string(appState.currentChatConnection.rawValue)
    }

    private var sessionAccountLabel: String {
        PasswordAuthority.sessionAccountLabel(
            username: appState.resolvedDashboardUsername(),
            signedIn: isSignedIn
        )
    }

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "server.rack",
                tint: DesignTokens.secondaryText,
                title: L10n.string("服务器"),
                subtitle: L10n.string("Hermes 服务器"),
                statusText: heroStatusText,
                statusTone: heroTone
            )

            Section {
                if let address = appState.config?.baseString {
                    SettingsValueRow(
                        symbol: "link",
                        tint: DesignTokens.secondaryText,
                        title: L10n.string("服务器地址"),
                        value: address
                    )
                }
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(
                        symbol: isSignedIn
                            ? "checkmark.seal.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    Text(sessionAccountLabel)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)

                if recovery.shouldShowBanner, recovery != .signIn {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: recovery.symbol)
                        GatewayRecoveryText(recovery: recovery)
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        if case .retrying(let due) = recovery {
                            Spacer(minLength: 0)
                            if due != nil {
                                Button("立即重试") {
                                    Haptics.impact(.soft)
                                    appState.retryChatConnection()
                                }
                                .buttonStyle(.borderless)
                                .tint(DesignTokens.accent)
                                .accessibilityIdentifier("server.retryConnection")
                            } else {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }

                Button {
                    Haptics.impact(.soft)
                    Task { await retest() }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "bolt.horizontal.circle")
                        Text(isRetesting ? L10n.string("正在测试连接…") : L10n.string("测试连接"))
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                        if isRetesting {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
                .disabled(isRetesting || recovery == .offline || isSaving)
            } header: {
                SettingsSectionHeader(L10n.string("连接状态"))
            } footer: {
                if let retestResult {
                    Text(retestResult)
                        .font(.footnote)
                        .foregroundStyle(retestFailed ? DesignTokens.danger : DesignTokens.successText)
                }
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            // —— 仅异常或用户主动点开时才要密码 ——
            if !isSignedIn || showPasswordReauth || !appState.hasSavedPassword {
                Section {
                    if !showPasswordReauth, appState.hasSavedPassword, !isSignedIn {
                        Button {
                            Haptics.impact(.soft)
                            Task { await retest() }
                        } label: {
                            HStack {
                                Text("用已存密码自动修复")
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.accent)
                                Spacer()
                            }
                            .frame(minHeight: OneDayMetrics.settingsRowHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.settingsRow)

                        Button {
                            Haptics.impact(.soft)
                            withAnimation(.snappy(duration: 0.25)) {
                                showPasswordReauth = true
                            }
                        } label: {
                            HStack {
                                Text("密码已变更？重新输入")
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.primaryText)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(DesignTokens.captionText.weight(.semibold))
                                    .foregroundStyle(DesignTokens.tertiaryText)
                            }
                            .frame(minHeight: OneDayMetrics.settingsRowHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.settingsRow)
                    } else {
                        ServerAddressFieldRow(text: $serverText)
                        ServerUsernameFieldRow(
                            text: $usernameText,
                            placeholder: "面板登录账号"
                        )
                        ServerSecretFieldRow(
                            label: "登录密码",
                            text: $passwordText,
                            placeholder: "输入面板密码"
                        )
                        SettingsPrimaryCapsuleButton(
                            title: L10n.string(isSaving ? "正在验证…" : "验证并同步"),
                            symbol: "checkmark.shield.fill",
                            isLoading: isSaving,
                            isDisabled: !canSaveWithPassword
                        ) {
                            Task { await saveWithPassword() }
                        }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    }
                } header: {
                    SettingsSectionHeader(L10n.string(isSignedIn ? "更换凭据" : "重新登录"))
                } footer: {
                    if let saveResult {
                        Text(saveResult)
                            .font(.footnote)
                            .foregroundStyle(saveFailed ? DesignTokens.danger : DesignTokens.successText)
                    }
                }
                .listRowBackground(settingsRowSurface)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else {
                Section {
                    Button {
                        Haptics.impact(.soft)
                        withAnimation(.snappy(duration: 0.25)) {
                            showPasswordReauth = true
                        }
                    } label: {
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            SettingsRowIcon(symbol: "key.fill")
                            Text("更换密码")
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(DesignTokens.captionText.weight(.semibold))
                                .foregroundStyle(DesignTokens.tertiaryText)
                        }
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.settingsRow)
                }
                .listRowBackground(settingsRowSurface)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }

            MultiGatewaySection(store: gatewayStore) {
                savedServerSheet = .add
            } onSelect: { server in
                savedServerSheet = .login(server)
            }

            ServerVersionSection()
                .id(appState.accountGeneration)

            Section {
                Button(role: .destructive) {
                    Haptics.impact(.soft)
                    showDisconnectConfirm = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .font(DesignTokens.calloutText.weight(.semibold))
                        Text("断开连接")
                            .font(.rowTitleL.weight(.semibold))
                    }
                    .foregroundStyle(DesignTokens.danger)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .center)
                }
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
        .settingsListLayout()
        .sheet(item: $savedServerSheet) { sheet in
            switch sheet {
            case .add:
                AddSavedGatewayView(store: gatewayStore)
                    .presentationDetents([.medium, .large])
            case .login(let server):
                SavedGatewayLoginView(server: server) { config, username, password in
                    try await switchToSavedServer(server, config: config, username: username, password: password)
                }
                .presentationDetents([.large])
            }
        }
        .confirmAlert(
            isPresented: $showDisconnectConfirm,
            title: L10n.string("断开连接？"),
            message: L10n.string("将清除本机服务器凭据与登录会话。本地聊天记录保留。"),
            actionTitle: L10n.string("断开")
        ) {
            appState.disconnect()
        }
        .navigationTitle("服务器")
        .modifier(SettingsDetailTitle())
        .onAppear {
            hydrateFields()
            if !isSignedIn { showPasswordReauth = true }
        }
    }

    private func switchToSavedServer(
        _ server: SavedGatewayInstance, config: ServerConfig, username: String, password: String
    ) async throws {
        _ = try await appState.connectWithPassword(config: config, username: username, password: password)
        var signedIn = server
        signedIn.username = username
        signedIn.lastConnectedAt = Date()
        _ = gatewayStore.upsert(signedIn)
        appState.activatePreparedConnection()

        serverText = config.baseString
        usernameText = username
        passwordText = ""
        showPasswordReauth = false
        retestResult = nil
        retestFailed = false
        saveResult = L10n.format("已热切换至 %@", config.baseString)
        saveFailed = false
    }

    private func hydrateFields() {
        if serverText.isEmpty {
            serverText = appState.config?.baseString
                ?? KeychainStore.read(account: CredentialKey.baseURL)
                ?? ""
        }
        if usernameText.isEmpty {
            usernameText = appState.resolvedDashboardUsername()
        }
    }

    private var canSaveWithPassword: Bool {
        let s = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = passwordText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !s.isEmpty && !u.isEmpty && !p.isEmpty && !isSaving
    }

    private func saveWithPassword() async {
        saveResult = nil
        guard var config = ServerConfig(rawInput: serverText) else {
            saveFailed = true
            saveResult = HermesError.invalidServerAddress.userMessage
            Haptics.error()
            return
        }
        let user = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
        let pwd = passwordText
        config.username = user
        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await appState.connectWithPassword(
                config: config, username: user, password: pwd
            )
            appState.activatePreparedConnection()
            serverText = config.baseString
            usernameText = user
            passwordText = ""
            saveFailed = false
            retestFailed = false
            retestResult = L10n.string("连接测试通过。")
            showPasswordReauth = false
            saveResult = L10n.string("密码正确，已登录。")
            Haptics.success()
        } catch {
            saveFailed = true
            showPasswordReauth = true
            if let failure = error as? OnboardingFailure {
                saveResult = failure.advice()
            } else {
                saveResult = (error as? HermesError)?.userMessage
                    ?? L10n.string("验证失败，请确认账号密码。")
            }
            Haptics.error()
        }
    }

    private func retest() async {
        guard !isRetesting, !isSaving, recovery != .offline else { return }
        let owner = appState.accountGeneration
        isRetesting = true
        retestResult = nil
        defer { isRetesting = false }
        do {
            try await appState.retestConnection()
            guard owner == appState.accountGeneration else { return }
            appState.retryChatConnection()
            retestFailed = false
            showPasswordReauth = false
            retestResult = L10n.string("服务器和登录验证通过。")
            Haptics.success()
        } catch {
            guard owner == appState.accountGeneration else { return }
            retestFailed = true
            if !isSignedIn {
                showPasswordReauth = true
                retestResult = L10n.string("请重新登录 Hermes Dashboard。")
            } else {
                retestResult = (error as? HermesError)?.userMessage ?? L10n.string("连接测试未通过，请稍后重试。")
            }
            Haptics.error()
        }
    }
}
