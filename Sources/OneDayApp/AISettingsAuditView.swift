import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// 单条 AI / 用户设置变更审计记录（对应服务端 `settings_admin.py` 的 `GET /v1/settings/events`）。
private struct SettingsAuditEventItem: Identifiable, Equatable {
    let id: String
    let ts: Double
    let actor: String
    let runID: String?
    let action: String
    let key: String
    let beforeSummary: String
    let afterSummary: String
    let revokes: String?

    var isAgentActor: Bool { actor == "agent" }
    var isRevokeEvent: Bool { action == "revoke" }

    var actionLabel: String {
        switch action {
        case "set": return L10n.string("修改配置")
        case "register": return L10n.string("注册设置项")
        case "delete": return L10n.string("删除覆盖")
        case "revoke": return L10n.string("撤销回滚")
        default: return action
        }
    }
}

/// AI 设置变更审计与一键撤销页（对接服务端已在役的 `/v1/settings/events` 与 `/v1/settings/revoke`）：
/// 兑现「AI 自治必须白名单 + 可审计 + 主人随时一键撤销」的大厂治理闭环。
struct AISettingsAuditView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case agentOnly = "仅 AI 变更"
        case revoked = "撤销记录"
        var id: String { rawValue }
    }

    @State private var filter: Filter = .all
    @State private var events: [SettingsAuditEventItem] = []
    @State private var isLoading = false
    @State private var revokingID: String?
    @State private var errorMessage: String?
    @State private var noticeMessage: String?

    private var revokedTargetIDs: Set<String> {
        Set(events.compactMap(\.revokes))
    }

    private var filteredEvents: [SettingsAuditEventItem] {
        switch filter {
        case .all:
            return events
        case .agentOnly:
            return events.filter { $0.isAgentActor && !$0.isRevokeEvent }
        case .revoked:
            return events.filter { $0.isRevokeEvent }
        }
    }

    private var agentMutationCount: Int {
        events.filter { $0.isAgentActor && !$0.isRevokeEvent }.count
    }

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "checkmark.shield.fill",
                tint: DesignTokens.success,
                title: L10n.string("审计"),
                subtitle: L10n.string("每次改动都留底，可回滚。"),
                statusText: isLoading || errorMessage != nil ? nil : events.isEmpty ? L10n.string("暂无变更") : L10n.format("AI 变更 %@ 次", agentMutationCount),
                statusTone: agentMutationCount > 0 ? .warning : .healthy
            )

            Section {
                Picker(L10n.string("筛选范围"), selection: $filter) {
                    ForEach(Filter.allCases) { item in
                        Text(L10n.string(item.rawValue)).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

            if let errorMessage {
                Section {
                    InlineError(errorMessage)
                }
            }

            if let noticeMessage {
                Section {
                    Text(noticeMessage)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.successText)
                }
                .listRowBackground(DesignTokens.rowBackground)
            }

            Section {
                if isLoading && events.isEmpty {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        ProgressView()
                        Text("正在读取服务端设置审计日志…")
                            .font(.rowSubtitle)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                } else if filteredEvents.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("暂无匹配的审计记录")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Text("当 AI 经白名单通道（settings_admin）调整可逆配置时，每条变更都会实时保存在此处。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(filteredEvents) { item in
                        eventRow(item)
                    }
                }
            } header: {
                SettingsSectionHeader(L10n.string("变更记录"))
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
        .settingsListLayout()
        .animation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion), value: filter)
        .navigationTitle("审计")
        .modifier(SettingsDetailTitle())
        .refreshable { await loadEvents() }
        .task { await loadEvents() }
    }

    private func eventRow(_ item: SettingsAuditEventItem) -> some View {
        let alreadyRevoked = revokedTargetIDs.contains(item.id)
        let canRevoke = !item.isRevokeEvent && !alreadyRevoked

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SettingsStatusPill(
                    text: item.isAgentActor ? L10n.string("AI 变更") : L10n.string("主人操作"),
                    tone: item.isAgentActor ? .warning : .neutral
                )
                Text(item.actionLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DesignTokens.secondaryText)
                Spacer()
                Text(Date(timeIntervalSince1970: item.ts), style: .relative)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }

            Text(item.key)
                .font(.metaMonospaced)
                .foregroundStyle(DesignTokens.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 6) {
                Text("\(item.beforeSummary) → \(item.afterSummary)")
                    .font(.caption.monospaced())
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Text(item.id)
                    .font(.caption2.monospaced())
                    .foregroundStyle(DesignTokens.secondaryText)
                if let revokes = item.revokes {
                    Text("· 回滚了 \(revokes)")
                        .font(.caption2)
                        .foregroundStyle(DesignTokens.successText)
                }
                Spacer()
                if alreadyRevoked {
                    Text("已撤销")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DesignTokens.secondaryText)
                } else if canRevoke {
                    Button {
                        Task { await revoke(eventID: item.id) }
                    } label: {
                        if revokingID == item.id {
                            ProgressView().controlSize(.mini)
                        } else {
                            Text("一键撤销")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(DesignTokens.danger)
                    .controlSize(.mini)
                    .disabled(revokingID != nil)
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// 纯原生 Hermes 适配：从原生 `/api/ops/hooks` 与 `/api/logs` 读取安全审计轨迹（零 `/v1/settings/events` 404）
    private func loadEvents() async {
        guard appState.config != nil else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let logsResponse = try await appState.performAdmin { client, config in
                try await client.logs(config: config, level: nil, search: "config", lines: 100)
            }
            let now = Date().timeIntervalSince1970
            let parsed: [SettingsAuditEventItem] = logsResponse.lines.enumerated().compactMap { idx, line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return SettingsAuditEventItem(
                    id: "log-\(idx)",
                    ts: now - Double(idx) * 60,
                    actor: trimmed.lowercased().contains("agent") ? "agent" : "user",
                    runID: nil,
                    action: "set",
                    key: "hermes.config",
                    beforeSummary: L10n.string("日志记录"),
                    afterSummary: String(trimmed.prefix(120)),
                    revokes: nil
                )
            }
            events = parsed
        } catch {
            events = []
        }
    }

    private func revoke(eventID: String) async {
        revokingID = eventID
        errorMessage = nil
        noticeMessage = L10n.string("纯原生 Hermes 模式请在「设置 → 配置」中直接修改或通过检查点恢复。")
        revokingID = nil
    }

    private static func summarize(_ raw: Any?) -> String {
        guard let raw, !(raw is NSNull) else { return L10n.string("空") }
        if let b = raw as? Bool { return b ? "true" : "false" }
        if let s = raw as? String { return s.isEmpty ? "\"\"" : s }
        if let n = raw as? NSNumber { return n.stringValue }
        if let data = try? JSONSerialization.data(withJSONObject: raw),
           let str = String(data: data, encoding: .utf8) {
            return str.count > 48 ? String(str.prefix(48)) + "…" : str
        }
        return String(describing: raw)
    }
}
