import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

struct ProviderCredentialPoolView: View {
    @Environment(AppState.self) private var appState
    @State private var loadedPool: [CredentialPoolProviderGroup]?
    private var poolGroups: [CredentialPoolProviderGroup] { loadedPool ?? [] }
    @State private var loadID: UUID?
    @State private var errorText: String?
    @State private var showAddPoolKeySheet = false
    var body: some View {
        List {
            credentialPoolContent
            if let errorText { Section { InlineError(errorText) } }
        }
        .settingsListLayout()
        .navigationTitle("多 Key 凭据池")
        .modifier(SettingsDetailTitle())
        .toolbar {
            Button { showAddPoolKeySheet = true } label: {
                Label("添加凭据池密钥", systemImage: "plus")
            }
        }
        .refreshable { await loadAll() }
        .task { await loadAll() }
        .sheet(isPresented: $showAddPoolKeySheet) {
            AddCredentialPoolKeySheet { await loadAll() }
                .presentationDetents([.medium, .large])
        }
    }

    @ViewBuilder
    private var credentialPoolContent: some View {
        if loadedPool == nil && errorText == nil {
            Section {
                HStack {
                    ProgressView()
                    Text("正在加载凭据池…")
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .listRowBackground(DesignTokens.rowBackground)
        } else if loadedPool?.isEmpty == true {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("凭据池为空")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Text("为同一模型供应商添加多把 API Key，Hermes 将自动切换与故障转移，降低限流风险。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(DesignTokens.rowBackground)
        } else {
            ForEach(poolGroups) { group in
                Section {
                    ForEach(group.entries) { entry in
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            SettingsRowIcon(symbol: "key.radiowaves.forward.fill", color: DesignTokens.systemPurple)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(entry.label)
                                        .font(.rowTitleL)
                                        .foregroundStyle(DesignTokens.primaryText)
                                    Text("#\(entry.index)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                                Text(entry.tokenPreview.isEmpty ? entry.authType : entry.tokenPreview)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(DesignTokens.secondaryText)
                                Text("已调用 \(entry.requestCount) 次 · 来源 \(entry.source)")
                                    .font(.caption2)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                            Spacer()
                            if let status = entry.lastStatus, !status.isEmpty {
                                SettingsStatusPill(
                                    text: status,
                                    tone: status.lowercased().contains("ok") ? .healthy : .warning
                                )
                            }
                        }
                        .springSwipeActions(trailing: [
                            .destructive(L10n.string("移除"), doneTitle: L10n.string("已移除")) {
                                Task { await deletePoolEntry(provider: group.provider, index: entry.index) }
                            },
                        ])
                    }
                } header: {
                    SettingsSectionHeader(group.provider.uppercased())
                }
                .listRowBackground(DesignTokens.rowBackground)
            }
        }
    }

    private func loadAll() async {
        let id = UUID()
        loadID = id

        do {
            let pool = try await appState.performAdmin { client, config in
                try await client.credentialPool(config: config)
            }
            guard !Task.isCancelled, loadID == id else { return }
            loadedPool = pool
            errorText = nil
        } catch {
            guard !Task.isCancelled, loadID == id else { return }
            errorText = error.localizedDescription
        }
    }

    private func deletePoolEntry(provider: String, index: Int) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteCredentialPoolEntry(config: config, provider: provider, index: index)
            }
            Haptics.success()
            await loadAll()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct AddCredentialPoolKeySheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let onSaved: () async -> Void

    @State private var provider = "openai"
    @State private var label = ""
    @State private var apiKey = ""
    @State private var saving = false
    @State private var errorText: String?

    private let commonProviders = ["openai", "anthropic", "openrouter", "deepseek", "google", "xai"]

    var body: some View {
        NavigationStack {
            Form {
                Section("供应商") {
                    TextField("供应商标识（如 openai / openrouter）", text: $provider)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .settingsFieldLabel("供应商标识")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(commonProviders, id: \.self) { slug in
                                Button(slug) {
                                    provider = slug
                                    Haptics.selection()
                                }
                                .font(.caption)
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                }

                Section("密钥详情") {
                    TextField("备注名（如 主账号 Key 2，可选）", text: $label)
                        .settingsFieldLabel("备注名")
                    SecureField("API Key", text: $apiKey)
                }

                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.danger)
                    }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .settingsFormLayout()
            .navigationTitle("添加凭据池密钥")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string(saving ? "添加中…" : "添加")) {
                        Task { await save() }
                    }
                    .disabled(
                        provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || saving
                    )
                }
            }
        }
    }

    private func save() async {
        guard !saving else { return }
        saving = true
        errorText = nil
        defer { saving = false }

        do {
            try await appState.performAdmin { client, config in
                try await client.addCredentialPoolEntry(
                    config: config,
                    provider: provider.trimmingCharacters(in: .whitespacesAndNewlines),
                    apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                    label: label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : label.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            Haptics.success()
            await onSaved()
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
