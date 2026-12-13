import OneDayCore
import OneDayDesign
import SwiftUI

/// 连接自检面：客户端秒级只读探活（统一 iOS 26 Hero 摘要卡，不再嵌套二级子页）
struct ConnectionSelfCheckView: View {
    struct Target: Equatable {
        let config: ServerConfig
        let checkSession: Bool
    }

    var target: Target? = nil

    @Environment(AppState.self) private var appState
    @State private var store = ConnectionSelfCheckStore()
    @State private var shareItem: FileShareItem?

    private var resolvedTarget: Target? {
        if let target { return target }
        guard let config = appState.config else { return nil }
        return Target(config: config, checkSession: appState.hasDashboardAuth)
    }

    var body: some View {
        Group {
            if let resolvedTarget {
                checkList(target: resolvedTarget)
            } else {
                ContentUnavailableView(
                    "还没连上服务器",
                    systemImage: "antenna.radiowaves.left.and.right",
                    description: Text(
                        "连上服务器后，这里会逐项显示连接、服务状态与服务器能力的实测结论。"
                    )
                )
            }
        }
        .navigationTitle("连接自检")
        .modifier(SettingsDetailTitle())
    }

    private func checkList(target: Target) -> some View {
        List {
            SettingsHeroCard(
                symbol: "antenna.radiowaves.left.and.right",
                tint: DesignTokens.success,
                title: L10n.string("连接自检"),
                subtitle: store.report.map {
                    L10n.format("上次自检 %@", DisplayDate.dateTime($0.checkedAt))
                } ?? L10n.string("此检查会验证网络连接、网关状态与服务能力。"),
                statusText: L10n.string(store.isRunning ? "自检中…" : (store.report?.overallWord ?? "待检测")),
                statusTone: store.isRunning ? .neutral : ((store.report?.warnCount ?? 0) > 0 ? .warning : (store.report != nil ? .healthy : .neutral))
            )

            if self.target == nil {
                Section {
                    liveConnectionRow
                } header: {
                    SettingsSectionHeader("当前连接")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }

            if let report = store.report {
                ForEach(report.groups) { group in
                    Section {
                        ForEach(group.rows) { row in
                            rowView(row)
                        }
                    } header: {
                        SettingsSectionHeader(group.title)
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }
            } else {
                Section {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        ProgressView()
                        Text("正在自检…")
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .listRowBackground(DesignTokens.rowBackground)
            }

            Section {
                Text("连接自检为客户端秒级只读检查；如需服务端深度审计与备份存档，请返回上一页进入「体检与存档」。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .listRowBackground(Color.clear)
        }
        .settingsListLayout()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                // 2026-12-02 通则：自检结果面补完整导
                // 出口——全组全行（状态/实测值/原因）
                // 写成文件走系统分享；导出不带服务器
                // 地址（report 本就不含，行内值若夹
                // 带 URL 形串由 FeedbackDiagnostic-
                // Snapshot 同道脱敏门逐行清洗）
                Button {
                    if let report = store.report {
                        shareItem = try? FileShareItem.write(
                            data: Data(
                                SelfCheckReportText.make(report).utf8
                            ),
                            name: "connection-self-check.txt"
                        )
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(store.report == nil)
                .accessibilityLabel("导出自检报告")
                Button("重新自检") {
                    Task { await runNow(target: target) }
                }
                .disabled(store.isRunning)
            }
        }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
        .task {
            if store.report == nil {
                await runNow(target: target)
            }
        }
        .refreshable {
            await runNow(target: target)
        }
    }

    private var liveConnectionRow: some View {
        let status = appState.connectionStatus
        return HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Circle()
                .fill(liveDotColor(for: status.phase))
                .frame(width: 9, height: 9)
                .padding(.top, 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(L10n.string(status.phaseWord))
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                if let detail = status.detailText {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, OneDayMetrics.spacingXS)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            [status.phaseWord, status.detailText]
                .compactMap { $0 }
                .joined(separator: "，")
        )
    }

    private func liveDotColor(for phase: ConnectionPhase) -> Color {
        switch phase {
        case .online: return DesignTokens.success
        case .retrying, .offline: return DesignTokens.warning
        case .probing, .notConnected: return DesignTokens.tertiaryText
        }
    }

    private func runNow(target: Target) async {
        if target.checkSession, target.config == appState.config {
            await store.run(client: appState.client, config: target.config) {
                try await appState.validateDashboardSession()
            }
        } else {
            await store.run(client: appState.client, config: target.config)
        }
    }

    private func rowView(_ row: SelfCheckRow) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Circle()
                .fill(dotColor(for: row.status))
                .frame(width: 9, height: 9)
                .padding(.top, 6)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.string(row.title))
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                    if let value = row.value {
                        Text(value)
                            .font(.rowSubtitle)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .multilineTextAlignment(.trailing)
                    }
                }
                Text(detailText(for: row))
                    .font(.footnote)
                    .foregroundStyle(detailColor(for: row.status))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, OneDayMetrics.spacingXS)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText(for: row))
    }

    private func detailText(for row: SelfCheckRow) -> String {
        let status = L10n.string(row.status.word)
        guard let reason = row.reason else { return status }
        return "\(status) · \(L10n.string(reason))"
    }

    private func accessibilityText(for row: SelfCheckRow) -> String {
        var parts = [L10n.string(row.title), L10n.string(row.status.word)]
        if let value = row.value { parts.append(value) }
        if let reason = row.reason { parts.append(L10n.string(reason)) }
        return parts.formatted(.list(type: .and).locale(AppLocale.uiLocale))
    }

    private func dotColor(for status: SelfCheckRowStatus) -> Color {
        switch status {
        case .ok: return DesignTokens.success
        case .warn: return DesignTokens.warning
        case .off: return DesignTokens.secondaryText.opacity(0.55)
        case .unprobed: return DesignTokens.secondaryText.opacity(0.3)
        }
    }

    private func detailColor(for status: SelfCheckRowStatus) -> Color {
        switch status {
        case .ok: return DesignTokens.successText
        case .warn: return DesignTokens.warningText
        case .off, .unprobed: return DesignTokens.secondaryText
        }
    }
}

/// 自检报告全文组装（导出口与钉测共用单源）：全组
/// 全行——标题/状态/实测值/原因齐全，逐行过反馈同
/// 道脱敏门（行内值夹带 "://" 或 "@" 形串整词抹除）
enum SelfCheckReportText {
    static func make(_ report: SelfCheckReport) -> String {
        var lines = [
            L10n.string("有天连接自检报告"),
            "结论：\(report.overallWord)",
            "",
        ]
        for group in report.groups {
            lines.append("◆ \(group.title)")
            for row in group.rows {
                var line = "\(row.title)：\(row.status.word)"
                if let value = row.value {
                    line += " · \(value)"
                }
                if let reason = row.reason {
                    line += " · \(reason)"
                }
                lines.append(line)
            }
            lines.append("")
        }
        return lines
            .map { FeedbackDiagnosticSnapshot.scrub($0) }
            .joined(separator: "\n")
    }
}
