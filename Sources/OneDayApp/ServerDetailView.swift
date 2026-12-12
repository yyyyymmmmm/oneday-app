import OneDayDesign
import OneDayCore
import SwiftUI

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
    @State private var hasRetested = false
    @State private var retestResult: String?
    @State private var retestFailed = false
    @State private var showDisconnectConfirm = false

    private var isHealthy: Bool {
        appState.gatewayAuthIssueMessage == nil && appState.hasDashboardAuth && !retestFailed
    }

    private var heroTone: SettingsStatusTone {
        if appState.config == nil { return .warning }
        if !isHealthy { return .error }
        if hasRetested { return .healthy }
        return appState.config != nil ? .healthy : .warning
    }

    private var heroStatusText: String {
        PasswordAuthority.statusLabel(
            hasSavedPassword: appState.hasSavedPassword,
            hasGatewayTicket: appState.hasDashboardAuth,
            hasIssue: appState.gatewayAuthIssueMessage != nil,
            retestFailed: retestFailed,
            hasRetested: hasRetested,
            isConfigured: appState.config != nil
        )
    }

    private var sessionAccountLabel: String {
        PasswordAuthority.sessionAccountLabel(
            hasSavedPassword: appState.hasSavedPassword,
            username: appState.resolvedDashboardUsername(),
            healthy: isHealthy,
            hasGatewayTicket: appState.hasDashboardAuth
        )
    }

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "server.rack",
                tint: DesignTokens.secondaryText,
                title: "服务器",
                subtitle: appState.gatewayAuthIssueMessage ?? L10n.string("Hermes 服务器"),
                statusText: heroStatusText,
                statusTone: heroTone
            )

            Section {
                if let address = appState.config?.baseString {
                    SettingsValueRow(
                        symbol: "link",
                        tint: DesignTokens.secondaryText,
                        title: "服务器地址",
                        value: address
                    )
                }
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(
                        symbol: isHealthy
                            ? "checkmark.seal.fill"
                            : "exclamationmark.triangle.fill"
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sessionAccountLabel)
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Text(
                            PasswordAuthority.connectedSubtitle(
                                hasSavedPassword: appState.hasSavedPassword,
                                healthy: isHealthy
                            )
                        )
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)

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
                    .frame(minHeight: 52)
                }
                .disabled(isRetesting)
            } header: {
                SettingsSectionHeader("连接状态")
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
            if !isHealthy || showPasswordReauth || !appState.hasSavedPassword {
                Section {
                    if !showPasswordReauth, appState.hasSavedPassword, !isHealthy {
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
                            title: isSaving ? "正在验证…" : "验证并同步",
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
                    SettingsSectionHeader(isHealthy ? "更换凭据" : "修复连接")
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

            ServerVersionSection()
                .id(appState.accountGeneration)

            MultiGatewaySection { newAddress in
                serverText = newAddress
                usernameText = appState.resolvedDashboardUsername()
                passwordText = ""
                showPasswordReauth = false
                retestResult = nil
                hasRetested = true
                retestFailed = false
                saveResult = "已热切换至 \(newAddress)"
                saveFailed = false
            }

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
        .confirmAlert(
            isPresented: $showDisconnectConfirm,
            title: "断开连接？",
            message: "将清除本机服务器凭据与登录会话。本地聊天记录保留。",
            actionTitle: "断开"
        ) {
            appState.disconnect()
        }
        .navigationTitle("服务器")
        .modifier(SettingsDetailTitle())
        .onAppear {
            hydrateFields()
            if !appState.hasDashboardAuth { showPasswordReauth = true }
        }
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
            hasRetested = true
            retestFailed = false
            retestResult = L10n.string("连接测试通过。")
            showPasswordReauth = false
            saveResult = "密码正确，已登录。"
            Haptics.success()
        } catch {
            saveFailed = true
            showPasswordReauth = true
            if let failure = error as? OnboardingFailure {
                saveResult = failure.advice()
            } else {
                saveResult = (error as? HermesError)?.userMessage
                    ?? "验证失败，请确认账号密码。"
            }
            Haptics.error()
        }
    }

    private func retest() async {
        isRetesting = true
        retestResult = nil
        defer { isRetesting = false }
        do {
            try await appState.retestConnection()
            retestFailed = false
            hasRetested = true
            showPasswordReauth = false
            retestResult = L10n.string("连接测试通过。")
            Haptics.success()
        } catch {
            retestFailed = true
            hasRetested = true
            if appState.gatewayAuthIssueMessage != nil || !appState.hasDashboardAuth {
                showPasswordReauth = true
                retestResult = "请重新登录 Hermes Dashboard。"
            } else {
                retestResult = (error as? HermesError)?.userMessage ?? "连接测试未通过，请稍后重试。"
            }
            Haptics.error()
        }
    }
}
