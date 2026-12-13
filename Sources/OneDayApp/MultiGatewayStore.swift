import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// 已保存的 Hermes 网关实例配置（支持多网关实例管理与一键热切换）。
struct SavedGatewayInstance: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var name: String
    var serverAddress: String
    var apiKey: String
    var username: String? = nil
    var note: String = ""
    var lastConnectedAt: Date?

    var accountID: String? {
        guard var config = ServerConfig(rawInput: serverAddress) else { return nil }
        config.username = username
        return config.localAccountID(gatewayKey: apiKey)
    }
}

/// 多网关实例本地仓（自动同步记录当前已连接网关，支持新增、编辑、删除与一键切换）。
@MainActor
@Observable
final class MultiGatewayStore {
    static let shared = MultiGatewayStore()

    static let storageKey = "oneday.multi.gateway.instances.v1"

    var instances: [SavedGatewayInstance] = []

    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        load()
    }

    /// 记录当前网关（鉴权横扫 S5）：密码会话的 AT 不是
    /// 长期 apiKey，绝不落盘进 savedGateway.*，更不许
    /// 覆盖实例原有真网关钥——密码模式（有密码会话或
    /// config 带 username）只记地址＋username、apiKey
    /// 留空/保旧；仅密钥模式才记录 apiKey。存量已被
    /// AT 污染的实例（apiKey 与当前 AT 全等）顺手清掉，
    /// 防日后 switchTo 拿旧 AT 当直连钥。
    func ensureCurrentRecorded(
        config: ServerConfig?, apiKey: String?,
        isPasswordSession: Bool = false
    ) {
        guard let config else { return }
        let normalized = config.baseString
        let username = config.username?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let recordedUsername = (username?.isEmpty == false) ? username : nil
        let passwordMode = isPasswordSession || recordedUsername != nil
        let key = passwordMode ? "" : (apiKey ?? "")
        var ownerConfig = config
        ownerConfig.username = recordedUsername
        let owner = ownerConfig.localAccountID(gatewayKey: key)
        // 密码模式属主按 username 计（无 username 时按
        // 空钥计），与存量实例的 accountID 口径可能不
        // 一致——再按地址＋username 兜底匹配，防每轮
        // 刷新 AT 都新增一条重复实例
        let idx = instances.firstIndex(where: { $0.accountID == owner })
            ?? instances.firstIndex(where: { item in
                passwordMode
                    && item.username == recordedUsername
                    && (ServerConfig(rawInput: item.serverAddress)?.baseString
                        ?? item.serverAddress) == normalized
            })
        if let idx {
            instances[idx].lastConnectedAt = Date()
            if let recordedUsername {
                instances[idx].username = recordedUsername
            }
            if isPasswordSession, let apiKey, !apiKey.isEmpty,
               instances[idx].apiKey == apiKey {
                instances[idx].apiKey = ""
            } else if !passwordMode, let apiKey, !apiKey.isEmpty {
                instances[idx].apiKey = apiKey
            }
        } else {
            instances.insert(
                SavedGatewayInstance(
                    name: config.host,
                    serverAddress: normalized,
                    apiKey: key,
                    username: recordedUsername,
                    note: "当前主网关",
                    lastConnectedAt: Date()
                ),
                at: 0
            )
        }
        save()
    }

    @discardableResult
    func upsert(_ instance: SavedGatewayInstance) -> Bool {
        let previous = instances
        if let idx = instances.firstIndex(where: { $0.id == instance.id }) {
            instances[idx] = instance
        } else {
            instances.append(instance)
        }
        guard save() else { instances = previous; return false }
        return true
    }

    func delete(id: UUID) {
        instances.removeAll { $0.id == id }
        if save(), defaults != nil { KeychainStore.delete(account: Self.keyName(id)) }
    }

    private func load() {
        guard let data = defaults?.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([SavedGatewayInstance].self, from: data) else { return }
        let needsMigration = decoded.contains { !$0.apiKey.isEmpty }
        instances = decoded.map { saved in
            var item = saved
            if item.apiKey.isEmpty { item.apiKey = KeychainStore.read(account: Self.keyName(item.id)) ?? "" }
            return item
        }
        if needsMigration { save() }
    }

    private static func keyName(_ id: UUID) -> String { "savedGateway." + id.uuidString }

    /// Verify each legacy key in Keychain before replacing the old metadata archive.
    @discardableResult
    private func save() -> Bool {
        guard let defaults else { return true }
        var metadata = instances
        for index in metadata.indices {
            let item = metadata[index]
            if !item.apiKey.isEmpty {
                let name = Self.keyName(item.id)
                if KeychainStore.read(account: name) != item.apiKey {
                    KeychainStore.save(item.apiKey, account: name)
                    guard KeychainStore.read(account: name) == item.apiKey else { return false }
                }
            } else {
                // 钥已清（AT 污染清理/用户清空）：钥匙串
                // 残项同批删净，防下次 load 把旧钥复活
                KeychainStore.delete(account: Self.keyName(item.id))
            }
            metadata[index].apiKey = ""
        }
        guard let data = try? JSONEncoder().encode(metadata) else { return false }
        defaults.set(data, forKey: Self.storageKey)
        return true
    }
}

/// 嵌入 `ServerDetailView` 的多网关实例切换分组。
struct MultiGatewaySection: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    let store: MultiGatewayStore
    let onAdd: () -> Void
    let onSelect: (SavedGatewayInstance) -> Void

    @State private var switchError: String?

    var body: some View {
        Section {
            ForEach(store.instances) { item in
                let isActive = item.accountID == appState.chatAccountID
                Button {
                    if !isActive {
                        switchTo(item)
                    }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                                .lineLimit(1)
                            Text(item.username.map { "\($0) · \(item.serverAddress)" } ?? item.serverAddress)
                                .font(.caption.monospaced())
                                .foregroundStyle(DesignTokens.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: OneDayMetrics.spacingS)
                        if isActive {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(DesignTokens.accent)
                        }
                    }
                    .padding(.vertical, 8)
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("server.saved.\(item.id.uuidString)")
                .springSwipeActions(trailing: [
                    .destructive(doneTitle: "已删除", isEnabled: !isActive) {
                        store.delete(id: item.id)
                        Haptics.selection()
                    },
                ])
            }

            Button {
                Haptics.impact(.soft)
                onAdd()
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    Image(systemName: "plus")
                        .font(DesignTokens.calloutText.weight(.medium))
                        .foregroundStyle(DesignTokens.accent)
                    Text("添加服务器")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.accent)
                }
                .frame(maxWidth: .infinity, minHeight: OneDayMetrics.settingsRowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.settingsRow)
        } header: {
            SettingsSectionHeader(L10n.string("已保存的服务器"))
        } footer: {
            if let switchError {
                Text(switchError)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.danger)
            }
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
        .onAppear {
            guard !appState.isDemo else { return }
            store.ensureCurrentRecorded(
                config: appState.config, apiKey: appState.apiKey,
                isPasswordSession: appState.hasDashboardAuth
            )
        }
    }

    private func switchTo(_ item: SavedGatewayInstance) {
        switchError = nil
        guard ServerConfig(rawInput: item.serverAddress) != nil else {
            switchError = L10n.string("服务器地址无效")
            Haptics.error()
            return
        }
        onSelect(item)
    }
}

/// The fields belong to the presented view so keyboard changes don't rebuild the presenter.
struct SavedGatewayLoginView: View {
    let server: SavedGatewayInstance
    let signIn: (ServerConfig, String, String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var username: String
    @State private var password = ""
    @State private var isSigningIn = false
    @State private var errorMessage: String?

    init(
        server: SavedGatewayInstance,
        signIn: @escaping (ServerConfig, String, String) async throws -> Void
    ) {
        self.server = server
        self.signIn = signIn
        _username = State(initialValue: server.username ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(server.serverAddress)
                        .foregroundStyle(DesignTokens.secondaryText)
                    TextField("用户名", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("server.login.username")
                        .settingsFieldLabel("用户名")
                    SecureField("密码", text: $password)
                        .accessibilityIdentifier("server.login.password")
                        .settingsFieldLabel("密码")
                    if isSigningIn {
                        ProgressView("正在连接…")
                    }
                } footer: {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(DesignTokens.danger)
                    }
                }
                .disabled(isSigningIn)
            }
            .settingsFormLayout()
            .navigationTitle("登录 Dashboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        password = ""
                        dismiss()
                    }
                    .disabled(isSigningIn)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("登录") { Task { await submit() } }
                        .disabled(isSigningIn || trimmedUsername.isEmpty || password.isEmpty)
                }
            }
        }
        .interactiveDismissDisabled(isSigningIn)
    }

    private var trimmedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit() async {
        let name = trimmedUsername
        guard !isSigningIn, !name.isEmpty, !password.isEmpty,
              let config = ServerConfig(rawInput: server.serverAddress) else { return }

        isSigningIn = true
        errorMessage = nil
        defer { isSigningIn = false }
        do {
            try await signIn(config, name, password)
            Haptics.success()
            dismiss()
        } catch {
            errorMessage = (error as? OnboardingFailure)?.advice() ?? error.localizedDescription
            Haptics.error()
        }
    }
}

/// Adds a bookmark. Selecting it later opens the Dashboard sign-in flow.
struct AddSavedGatewayView: View {
    let store: MultiGatewayStore

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var note = ""
    @State private var saveError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称（如：家庭 Mac / 东京 VPS）", text: $name)
                        .settingsFieldLabel("名称")
                    ServerAddressInput(text: $address)
                        .accessibilityIdentifier("server.add.address")
                        .settingsFieldLabel("\(ServerAddressInput.label(for: address))")
                    TextField("备注（可选）", text: $note)
                        .settingsFieldLabel("备注")
                } header: {
                    Text("服务器信息")
                } footer: {
                    if let saveError {
                        Text(saveError).foregroundStyle(DesignTokens.danger)
                    } else {
                        Text("保存后，可从服务器列表选择并登录。")
                    }
                }
            }
            .settingsFormLayout()
            .navigationTitle("添加服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save)
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onChange(of: address) { _, _ in saveError = nil }
        }
    }

    private func save() {
        guard let config = ServerConfig(rawInput: address) else {
            saveError = L10n.string("服务器地址看起来不对，检查一下再试。")
            Haptics.error()
            return
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let instance = SavedGatewayInstance(
            name: trimmedName.isEmpty ? config.host : trimmedName,
            serverAddress: config.baseString,
            apiKey: "",
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard store.upsert(instance) else {
            saveError = L10n.string("无法保存服务器，请重试。")
            Haptics.error()
            return
        }

        Haptics.success()
        dismiss()
    }
}
