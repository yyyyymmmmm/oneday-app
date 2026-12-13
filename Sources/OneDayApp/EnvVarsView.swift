import OneDayDesign
import OneDayCore
import SwiftUI

/// 安全凭证库（大厂级 iOS 26 标准：顶部 Hero 卡 + 3 列凭证 KPI 统计 + 语义状态胶囊 + 标准空态与加载行）
struct EnvVarsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme

    @State private var entries: [EnvVarEntry] = []
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var showAdd = false
    @State private var searchText = ""

    private var setCount: Int {
        entries.filter(\.isSet).count
    }

    private var unsetCount: Int {
        max(entries.count - setCount, 0)
    }

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "key.fill",
                tint: DesignTokens.warning,
                title: L10n.string("凭证库"),
                subtitle: L10n.string("密钥只放在你的服务器上。"),
                statusText: entries.isEmpty ? nil : L10n.format("已配置 %lld 项", Int64(setCount)),
                statusTone: setCount > 0 ? .healthy : .neutral
            )

            if !entries.isEmpty {
                DisclosureGroup("统计") {
                    SettingsKPIRow(items: [
                        .init(title: L10n.string("全部凭证"), value: "\(entries.count)"),
                        .init(title: L10n.string("已配置"), value: "\(setCount)", valueColor: DesignTokens.successText),
                        .init(title: L10n.string("待补充"), value: "\(unsetCount)", valueColor: unsetCount > 0 ? DesignTokens.secondaryText : DesignTokens.tertiaryText),
                    ])
                }
                .foregroundStyle(DesignTokens.primaryText)
                .listRowBackground(DesignTokens.rowBackground)

                if entryGroups.isEmpty {
                    Section {
                        SettingsEmptyStateCard(
                            symbol: "magnifyingglass",
                            title: L10n.string("没有找到匹配的凭证"),
                            message: L10n.format(
                                "未检索到与「%@」相关的密钥，可尝试更短的关键词或点右上角 + 新增。",
                                searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                            ),
                            actionTitle: L10n.string("清除搜索")
                        ) {
                            searchText = ""
                        }
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                } else {
                    ForEach(
                        Array(entryGroups.enumerated()), id: \.element.label
                    ) { _, group in
                        Section {
                            ForEach(group.items) { entry in
                                NavigationLink {
                                    EnvVarDetailView(entry: entry) {
                                        Task { await load() }
                                    }
                                } label: {
                                    entryRow(entry)
                                }
                            }
                        } header: {
                            SettingsSectionHeader("\(group.label)（\(group.items.count)）")
                        }
                        .listRowBackground(DesignTokens.rowBackground)
                        .listRowInsets(OneDayMetrics.settingsRowInsets)
                    }
                }
            } else if let errorMessage {
                SettingsReloadErrorSection(message: errorMessage) {
                    Task { await load() }
                }
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else {
                Section {
                    SettingsInlineLoadingRow(message: L10n.string("正在读取安全凭证…"))
                }
                .listRowBackground(DesignTokens.rowBackground)
            }
        }
        .settingsListLayout()
        .searchable(text: $searchText, prompt: Text("搜索凭证或密钥"))
        .navigationTitle("凭证库")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.impact(.soft)
                    showAdd = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新增安全凭证")
            }
        }
        .sheet(isPresented: $showAdd) {
            EnvVarEditorView(existingKey: nil) {
                Task { await load() }
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private var entryGroups: [(label: String, items: [EnvVarEntry])] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = needle.isEmpty ? entries : entries.filter { entry in
            entry.key.lowercased().contains(needle)
                || (entry.description?.lowercased().contains(needle) ?? false)
                || (entry.category?.lowercased().contains(needle) ?? false)
        }
        let sorted = filtered.sorted { $0.isSet && !$1.isSet }
        return ServerLabels.grouped(sorted) { $0.category }
    }

    private func entryRow(_ entry: EnvVarEntry) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            SettingsRowIcon(symbol: "key")
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.key)
                    .font(DesignTokens.codeCallout.weight(.medium))
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                if let description = entry.description,
                   !description.isEmpty,
                   ServerLabels.isChineseText(description) {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            if entry.isSet {
                SettingsStatusPill(text: entry.redactedValue ?? L10n.string("已设置"), tone: .healthy)
            } else {
                Text("未设置")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            entries = try await appState.performAdmin { client, config in
                try await client.envVars(config: config)
            }
            errorMessage = nil
        } catch {
            errorMessage = (error as? HermesError)?.userMessage ?? L10n.string("密钥没读出来，可能是网络或服务暂时没响应")
        }
    }
}
