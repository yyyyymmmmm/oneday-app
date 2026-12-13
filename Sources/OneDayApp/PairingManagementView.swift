import OneDayCore
import OneDayDesign
import SwiftUI

/// 平台用户配对（H5，台账 35，DESIGN §359）：设置
/// → 服务与工作区 → 服务器段「平台用户配对」。管
/// 的是网关消息平台的用户白名单——陌生人在
/// Telegram／WhatsApp 等平台第一次私聊网关时拿到
/// 一次性配对码（1 小时内有效），在这里批准后才
/// 能开始和网关对话；已批准的人可随时撤销。
/// 与同段相邻的「添加设备」是两物：那面管哪台手
/// 机连进来（设备入驻），本面管谁能跟网关说话，
/// 页首说明写死防混。
/// 纪律：批准走申请编号、不经手配对码本体；三写
/// 动作全部回读对账才算生效（PairingStore）；生
/// 产网关暂未接入消息平台时两列恒空——如实空态
/// ＋接入指引，不造样例数据
struct PairingManagementView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @State private var store = PairingStore()
    @State private var revokeTarget: PairingApprovedEntry?
    @State private var showClearConfirm = false

    /// 操作组装：全部走管理面统一通道（401 自动重
    /// 登、终局 sessionExpired），与全 App /api/* 同路
    private var operations: PairingOperations {
        PairingOperations(
            list: {
                try await appState.performAdmin { client, config in
                    try await client.pairingList(config: config)
                }
            },
            approve: { entry in
                try await appState.performAdmin { client, config in
                    try await client.pairingApprove(
                        config: config, platform: entry.platform,
                        requestID: entry.requestID
                    )
                }
            },
            revoke: { entry in
                try await appState.performAdmin { client, config in
                    try await client.pairingRevoke(
                        config: config, platform: entry.platform,
                        userID: entry.userID
                    )
                }
            },
            clearPending: {
                try await appState.performAdmin { client, config in
                    try await client.pairingClearPending(config: config)
                }
            }
        )
    }

    private var serverBase: String? { appState.config?.baseString }

    private var pairingStatusSummary: (text: String, tone: SettingsStatusTone)? {
        guard case .ready(let resp) = store.state else { return nil }
        if !resp.pending.isEmpty {
            return (L10n.format("待批 %lld", resp.pending.count), .warning)
        }
        return (L10n.format("已批 %lld", Int64(resp.approved.count)), resp.approved.isEmpty ? .neutral : .healthy)
    }

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "person.badge.key.fill",
                tint: DesignTokens.accent,
                title: L10n.string("配对"),
                subtitle: L10n.string("审批外部平台的访问。"),
                statusText: pairingStatusSummary?.text,
                statusTone: pairingStatusSummary?.tone ?? .neutral
            )

            if let note = store.note {
                Section {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(
                            store.noteIsProblem
                                ? DesignTokens.danger : DesignTokens.settingsHint
                        )
                }
                .listRowBackground(settingsRowSurface)
                .listRowInsets(settingsRowInsets)
            }

            content
        }
        .settingsListLayout()
        .tint(DesignTokens.accent)
        .navigationTitle("配对")
        .modifier(SettingsDetailTitle())
        .task {
            await store.load(
                operations: operations, serverBase: serverBase
            )
        }
        .refreshable {
            await store.load(
                operations: operations, serverBase: serverBase
            )
        }
        .confirmAlert(
            isPresented: Binding(
                get: { revokeTarget != nil },
                set: { if !$0 { revokeTarget = nil } }
            ),
            title: L10n.string("撤销这个用户的批准？"),
            message: revokeTarget.map {
                L10n.format(
                    "撤销后，%@ 将不能再和网关对话，需要重新申请配对。",
                    $0.userName.isEmpty ? $0.userID : $0.userName
                )
            },
            actionTitle: L10n.string("撤销")
        ) {
            if let entry = revokeTarget {
                Task {
                    await store.revoke(
                        entry, operations: operations,
                        serverBase: serverBase
                    )
                }
            }
            revokeTarget = nil
        }
        .confirmAlert(
            isPresented: $showClearConfirm,
            title: L10n.string("清空全部待批申请？"),
            message: L10n.string("会清掉所有平台的待批申请（不分平台），已批准的用户不受影响。"),
            actionTitle: L10n.string("清空")
        ) {
            Task {
                await store.clearPending(
                    operations: operations, serverBase: serverBase
                )
            }
        }
    }

    // MARK: - 状态内容

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            Section {
                SettingsInlineLoadingRow(message: L10n.string("正在读取配对清单…"))
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(settingsRowInsets)
        case .notLoggedIn:
            Section {
                SettingsEmptyStateCard(
                    symbol: "person.crop.circle.badge.exclamationmark",
                    title: L10n.string("登录已过期"),
                    message: L10n.string("回到连接页重新登录后，再回来管理配对。"),
                    actionTitle: L10n.string("重试")
                ) {
                    Task { await store.load(operations: operations, serverBase: serverBase) }
                }
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(settingsRowInsets)
        case .failed(let message):
            Section {
                SettingsEmptyStateCard(
                    symbol: "exclamationmark.triangle",
                    title: L10n.string("读取失败"),
                    message: message,
                    actionTitle: L10n.string("重新加载")
                ) {
                    Task { await store.load(operations: operations, serverBase: serverBase) }
                }
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(settingsRowInsets)
        case .ready(let response):
            readyContent(response)
        }
    }

    private var retryRow: some View {
        Button("重试") {
            Task {
                await store.load(
                    operations: operations, serverBase: serverBase
                )
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private func readyContent(_ response: PairingListResponse) -> some View {
        Section {
            DisclosureGroup("统计") {
                SettingsKPIRow(items: [
                    .init(title: L10n.string("待批准"), value: "\(response.pending.count)", valueColor: response.pending.isEmpty ? DesignTokens.settingsText : DesignTokens.warningText),
                    .init(title: L10n.string("已批准"), value: "\(response.approved.count)", valueColor: DesignTokens.successText),
                ])
            }
        }
        .listRowBackground(settingsRowSurface)
        .listRowInsets(settingsRowInsets)

        if response.pending.isEmpty && response.approved.isEmpty {
            Section {
                SettingsEmptyStateCard(
                    symbol: "person.badge.key",
                    title: L10n.string("暂无消息平台配对记录"),
                    message: L10n.string("在「消息渠道」接入 Telegram、WhatsApp 或飞书后，陌生用户首次私聊的申请会出现在这里。")
                )
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(settingsRowInsets)
        } else {
            Section {
                if response.pending.isEmpty {
                    Text("暂无待批申请。")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.settingsHint)
                }
                ForEach(response.pending) { entry in
                    pendingRow(entry)
                }
            } header: {
                sectionHeader("待批准")
            }
            .listRowBackground(settingsRowSurface)
            .listRowInsets(settingsRowInsets)

            if !response.approved.isEmpty {
                Section {
                    ForEach(response.approved) { entry in
                        approvedRow(entry)
                    }
                } header: {
                    sectionHeader("已批准")
                }
                .listRowBackground(settingsRowSurface)
                .listRowInsets(settingsRowInsets)
            }

            if !response.pending.isEmpty {
                Section {
                    Button("清空全部待批申请", role: .destructive) {
                        showClearConfirm = true
                    }
                    .font(.rowSubtitle)
                    .disabled(store.isClearing)
                }
                .listRowBackground(settingsRowSurface)
                .listRowInsets(settingsRowInsets)
            }
        }
    }

    // MARK: - 行

    private func pendingRow(_ entry: PairingPendingEntry) -> some View {
        HStack(
            alignment: .top, spacing: OneDayMetrics.spacingS
        ) {
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingMicro
            ) {
                Text(entry.userName.isEmpty ? entry.userID : entry.userName)
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.settingsText)
                Text(pendingMeta(entry))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.settingsHint)
                if !entry.canApprove {
                    Text("这条是旧版申请、没有编号，不能在这里批准。")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.warningText)
                }
            }
            Spacer()
            if store.actingIDs.contains(entry.id) {
                ProgressView()
            } else if entry.canApprove {
                Button("批准") {
                    Task {
                        await store.approve(
                            entry, operations: operations,
                            serverBase: serverBase
                        )
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, OneDayMetrics.spacingMicro)
    }

    private func approvedRow(_ entry: PairingApprovedEntry) -> some View {
        HStack(
            alignment: .top, spacing: OneDayMetrics.spacingS
        ) {
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingMicro
            ) {
                Text(entry.userName.isEmpty ? entry.userID : entry.userName)
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.settingsText)
                Text(approvedMeta(entry))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.settingsHint)
            }
            Spacer()
            if store.actingIDs.contains(entry.id) {
                ProgressView()
            } else {
                Button("撤销", role: .destructive) {
                    revokeTarget = entry
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, OneDayMetrics.spacingMicro)
    }

    // MARK: - 呈现派生

    private func pendingMeta(_ entry: PairingPendingEntry) -> String {
        var parts = [Self.platformDisplayName(entry.platform)]
        if !entry.userName.isEmpty {
            parts.append(entry.userID)
        }
        parts.append(Self.ageText(entry.ageMinutes))
        return parts.joined(separator: " · ")
    }

    private func approvedMeta(_ entry: PairingApprovedEntry) -> String {
        var parts = [Self.platformDisplayName(entry.platform)]
        if !entry.userName.isEmpty {
            parts.append(entry.userID)
        }
        parts.append(Self.approvedAtText(entry.approvedAt))
        return parts.joined(separator: " · ")
    }

    /// 平台名呈现：已知平台给正式名，未知原样显（不猜）
    static func platformDisplayName(_ platform: String) -> String {
        switch platform.lowercased() {
        case "telegram": return "Telegram"
        case "whatsapp": return "WhatsApp"
        case "signal": return "Signal"
        case "discord": return "Discord"
        case "slack": return "Slack"
        case "matrix": return "Matrix"
        case "feishu": return L10n.string("飞书")
        case "dingtalk": return L10n.string("钉钉")
        case "wecom": return L10n.string("企业微信")
        case "email": return L10n.string("邮件")
        case "api_server": return "API"
        default: return platform
        }
    }

    /// 等待时长人话（服务端 age_minutes 现算值，只做
    /// 量级呈现、不编造精确时刻）
    static func ageText(_ minutes: Double) -> String {
        if minutes < 1 { return L10n.string("刚刚申请") }
        if minutes < 60 {
            return L10n.format("等待约 %lld 分钟", Int64(minutes.rounded()))
        }
        let hours = minutes / 60
        if hours < 24 {
            return L10n.format("等待约 %lld 小时", Int64(hours.rounded()))
        }
        return L10n.format("等待约 %lld 天", Int64((hours / 24).rounded()))
    }

    /// 批准时刻呈现：服务端原样字符串——能按 ISO
    /// 解析就格式化，解析不了原样显，缺失显「未记录」
    static func approvedAtText(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return L10n.string("批准时间未记录") }
        if let date = parseISODate(raw) {
            return L10n.format("批准于 %@", DisplayDate.dateTime(date))
        }
        return L10n.format("批准于 %@", raw)
    }

    private static func parseISODate(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [
            .withInternetDateTime, .withFractionalSeconds,
        ]
        if let date = fractional.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    // MARK: - 共用件（与设置域叶子页同式）

    private func sectionHeader(_ title: String) -> some View {
        Text(L10n.string(title))
            .font(.sectionLabel)
            .foregroundStyle(DesignTokens.pageHint)
            .textCase(nil)
    }

    private var settingsRowInsets: EdgeInsets {
        OneDayMetrics.settingsRowInsets
    }
}
