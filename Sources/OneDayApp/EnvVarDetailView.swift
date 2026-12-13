import OneDayDesign
import OneDayCore
import SwiftUI

/// 密钥详情：说明、当前值（脱敏）、查看明文、改值、删除。
struct EnvVarDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let entry: EnvVarEntry
    var onChange: () -> Void = {}

    @State private var revealed: String?
    @State private var isRevealing = false
    @State private var showEditor = false
    @State private var showDeleteConfirm = false
    @State private var notice: String?

    var body: some View {
        List {
            Section {
                // 键值行走 List 行盒（台账 198 收敛
                // S5 嫌疑页查实：键/类别两行同构造）
                listKeyValueRow("键", value: entry.key)
                if let description = entry.description, !description.isEmpty {
                    Text(description)
                        .font(.callout)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .padding(.vertical, OneDayMetrics.spacingSM)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let category = entry.category, !category.isEmpty {
                    listKeyValueRow("类别", value: ServerLabels.categoryLabel(category))
                }
                valueRow
            } header: {
                SettingsSectionHeader(L10n.string("变量"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            Section {
                actionRow(title: entry.isSet ? "修改值" : "设置值", icon: "pencil.circle") {
                    showEditor = true
                }
                if entry.isSet {
                    actionRow(
                        title: isRevealing ? "拉取中…" : "查看明文",
                        icon: "eye.circle"
                    ) {
                        Task { await reveal() }
                    }

                }
            } header: {
                SettingsSectionHeader(L10n.string("操作"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            if entry.isSet {
                Section {
                    Button("删除", role: .destructive) { showDeleteConfirm = true }
                }
            }

            if let notice {
                Section {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .listRowBackground(DesignTokens.rowBackground)
            }
        }
        .settingsListLayout()
        .navigationTitle(entry.key)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showEditor) {
            EnvVarEditorView(existingKey: entry.key) {
                onChange()
                dismiss()
            }
        }
        .confirmAlert(
            isPresented: $showDeleteConfirm,
            title: L10n.string("删除这个环境变量？"),
            message: L10n.string("依赖它的功能会立即失效；变量目录条目仍在，可随时重新设置。"),
            actionTitle: L10n.string("删除")
        ) {
            Task { await deleteVar() }
        }
    }

    private var valueRow: some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Text("当前值")
                .font(.rowTitleL)
                .foregroundStyle(DesignTokens.primaryText)
            Spacer(minLength: OneDayMetrics.spacingS)
            if let revealed {
                Text(revealed)
                    .font(DesignTokens.codeCaption)
                    .foregroundStyle(DesignTokens.primaryText)
                    .textSelection(.enabled)
                    .lineLimit(2)
            } else {
                Text(entry.isSet ? (entry.redactedValue ?? L10n.string("已设置")) : L10n.string("未设置"))
                    .font(DesignTokens.codeCaption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }


    /// List 行盒下的键值行（台账 198 收敛 S5）：共享
    /// KeyValueRow 是 odGroup 卡内件、自带 spacingM 横
    /// 距；List 行盒横距由 listRowInsets 统一给，故本页
    /// 以同构行件就地呈现，只去卡内横距、行高改
    /// settingsRowHeight
    private func listKeyValueRow(_ label: String, value: String) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Text(L10n.string(label))
                .font(.body)
                .foregroundStyle(DesignTokens.primaryText)
                .lineLimit(1)
            Spacer(minLength: OneDayMetrics.spacingS)
            Text(value)
                .font(.metaMonospaced)
                .tabularDigits()
                .foregroundStyle(DesignTokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
        .contentShape(Rectangle())
    }

    private func actionRow(
        title: String, icon: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: OneDayMetrics.spacingSM) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(width: OneDayMetrics.iconSlot, alignment: .leading)
                    .accessibilityHidden(true)
                Text(L10n.string(title))
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
    }

    private func reveal() async {
        isRevealing = true
        defer { isRevealing = false }
        do {
            revealed = try await appState.performAdmin { client, config in
                try await client.revealEnvVar(config: config, key: entry.key)
            }
        } catch {
            notice = (error as? HermesError)?.userMessage ?? L10n.string("明文拉取失败。")
        }
    }

    private func deleteVar() async {
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteEnvVar(config: config, key: entry.key)
            }
            onChange()
            dismiss()
        } catch {
            notice = (error as? HermesError)?.userMessage ?? L10n.string("删除失败，请稍后再试。")
        }
    }
}
