import OneDayDesign
import OneDayCore
import SwiftUI

/// 当前服务器页——密码权威（大厂标准）：
/// 1) 已用密码登录：只显示状态 +「测试」，绝不问密钥、不强迫重输密码
/// 2) 异常：一键用已存密码自动修复；仍失败才展开账号密码
/// 3) 仅「无密码」用户才看到高级密钥覆盖（开发者后门）
struct ServerDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface

    @State private var serverText = ""
    @State private var usernameText = ""
    @State private var passwordText = ""
    @State private var apiKeyText = ""
    @State private var showPasswordReauth = false
    @State private var showAdvancedKeySection = false
    @State private var isSaving = false
    @State private var saveResult: String?
    @State private var saveFailed = false
    @State private var isSavingKey = false
    @State private var keySaveResult: String?
    @State private var keySaveFailed = false
    @State private var isRetesting = false
    @State private var hasRetested = false
    @State private var retestResult: String?
    @State private var retestFailed = false
    @State private var showDisconnectConfirm = false

    private var hasGatewayKey: Bool {
        !((appState.apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var isHealthy: Bool {
        appState.gatewayAuthIssueMessage == nil && hasGatewayKey && !retestFailed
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
            hasGatewayTicket: hasGatewayKey,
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
            hasGatewayTicket: hasGatewayKey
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

            // 密码权威用户永不看见密钥入口；仅无密码的直连用户保留开发者后门
            if !appState.hasSavedPassword {
                Section {
                    DisclosureGroup(isExpanded: $showAdvancedKeySection) {
                        ServerSecretFieldRow(
                            label: "API 密钥",
                            text: $apiKeyText,
                            placeholder: "仅开发者场景"
                        )
                        Button {
                            Haptics.impact(.soft)
                            Task { await saveDirectKey() }
                        } label: {
                            HStack {
                                Text(isSavingKey ? "正在验证…" : "仅使用此密钥保存")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(canSaveDirectKey ? DesignTokens.accent : DesignTokens.tertiaryText)
                                Spacer()
                                if isSavingKey { ProgressView().controlSize(.small) }
                            }
                            .frame(minHeight: 44)
                        }
                        .disabled(!canSaveDirectKey || isSavingKey)
                    } label: {
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            SettingsRowIcon(symbol: "key.horizontal")
                            Text("高级：开发者直连")
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                        }
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    }
                } footer: {
                    if let keySaveResult {
                        Text(keySaveResult)
                            .font(.footnote)
                            .foregroundStyle(keySaveFailed ? DesignTokens.danger : DesignTokens.successText)
                    } else {
                        Text("日常请用上方「验证并同步」输入面板密码；此处仅供无面板账号的自动化场景。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .listRowBackground(settingsRowSurface)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }

            ServerVersionSection()
                .id(appState.accountGeneration)

            MultiGatewaySection { newAddress, newKey in
                serverText = newAddress
                apiKeyText = newKey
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
            // 进页即尝试 cookie 换钥：已登录就不应再逼输密码
            if !hasGatewayKey {
                Task { await autoRepairIfPossible() }
            }
        }
    }

    /// 有 Dashboard cookie 或已存密码时静默修好，成功则收起表单。
    private func autoRepairIfPossible() async {
        if await appState.refreshGatewayAPIKeySilentlyIfPossible() != nil {
            hasRetested = true
            retestFailed = false
            showPasswordReauth = false
            retestResult = "登录已自动恢复。"
            return
        }
        // cookie 冷了且没存密码，才需要用户输入
        if !appState.hasSavedPassword {
            showPasswordReauth = true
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
        // 密码会话下 apiKey 是 AT 镜像，不回填密钥框（S3）
        if apiKeyText.isEmpty, !appState.hasPasswordSession {
            apiKeyText = appState.apiKey ?? ""
        }
    }

    private var canSaveWithPassword: Bool {
        let s = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
        let u = usernameText.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = passwordText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !s.isEmpty && !u.isEmpty && !p.isEmpty && !isSaving
    }

    private var canSaveDirectKey: Bool {
        let s = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
        let k = apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !k.isEmpty else { return false }
        return s != (appState.config?.baseString ?? "")
            || k != (appState.apiKey ?? "")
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
        let pwd = passwordText.trimmingCharacters(in: .whitespacesAndNewlines)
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
            // 密码登录后 apiKey 是 AT，不进密钥框（S3）
            apiKeyText = ""
            // 验证成功后立刻本地复检：登录对接必须完成，否则不算成功
            guard let synced = appState.apiKey, !synced.isEmpty else {
                saveFailed = true
                showPasswordReauth = true
                saveResult = "验证过程异常：登录未完成，请再试一次。"
                Haptics.error()
                return
            }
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

    private func saveDirectKey() async {
        keySaveResult = nil
        guard let config = ServerConfig(rawInput: serverText) else {
            keySaveFailed = true
            keySaveResult = HermesError.invalidServerAddress.userMessage
            Haptics.error()
            return
        }
        let key = apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
        isSavingKey = true
        defer { isSavingKey = false }
        do {
            try await appState.connectDirect(config: config, apiKey: key)
            apiKeyText = appState.apiKey ?? key
            keySaveFailed = false
            hasRetested = true
            retestFailed = false
            keySaveResult = "密钥已保存并校验通过。"
            Haptics.success()
        } catch {
            keySaveFailed = true
            keySaveResult = (error as? HermesError)?.userMessage ?? "保存失败。"
            Haptics.error()
        }
    }

    private func retest() async {
        isRetesting = true
        retestResult = nil
        defer { isRetesting = false }
        do {
            // 先认现有钥（刚验证成功的），通了就成功；不要先 reveal 把自己搞失败
            try await appState.retestConnection()
            retestFailed = false
            hasRetested = true
            showPasswordReauth = false
            retestResult = L10n.string("连接测试通过。")
            Haptics.success()
        } catch {
            retestFailed = true
            hasRetested = true
            if appState.hasSavedPassword || !(appState.apiKey ?? "").isEmpty {
                retestResult = "自动修复未成功。请再点一次测试，或重新输入密码。"
            } else {
                showPasswordReauth = true
                retestResult = "还没登录。请输入面板账号与密码。"
            }
            Haptics.error()
        }
    }
}
