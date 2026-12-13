import OneDayDesign
import OneDayCore
import SwiftUI

/// 网关状态页（统一原生 iOS 26 List(.insetGrouped) + Hero 摘要卡，
/// 彻底替换旧版手绘 ScrollView + .odGroup() 拼接风格）
struct GatewayView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let owner = ServerStatusOwner(appState)
        GatewayDetails(owner: owner).id(owner)
    }
}

private struct GatewayDetails: View {
    let owner: ServerStatusOwner
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadID = UUID()
    @State private var readingStatus = false
    @State private var status: ServerStatus?
    @State private var systemStats: SystemStats?
    @State private var systemStatsAttempted = false
    @State private var errorMessage: String?
    @State private var pendingAction: String?
    @State private var notice: String?
    @State private var isActing = false
    @State private var migratePlan: GatewayMigratePlan?
    @State private var checkingMigrate = false

    var body: some View {
        List {
            if let status {
                let gateway = ServerLabels.gatewayPresentation(for: status)
                let draining = gateway.draining
                let accepting = gateway.accepting && !readingStatus
                let label = readingStatus ? L10n.string("正在读取…") : gateway.text
                SettingsHeroCard(
                    symbol: "network",
                    tint: accepting ? DesignTokens.success : DesignTokens.warning,
                    title: L10n.string("消息平台网关"),
                    subtitle: L10n.string("管理外部消息平台及宿主机资源。"),
                    statusText: label,
                    statusTone: accepting ? .healthy : .warning
                )
                Text("这里显示外部消息平台的服务状态。应用内聊天的连接状态请查看中枢。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .listRowBackground(Color.clear)

                if let systemStats {
                    Section {
                        SettingsKPIRow(items: [
                            .init(title: "内存", value: systemStats.memory?.percent.map { "\(AdminFormat.count($0))%" } ?? "—"),
                            .init(title: "磁盘", value: systemStats.disk?.percent.map { "\(AdminFormat.count($0))%" } ?? "—"),
                            .init(title: "CPU", value: systemStats.cpuPercent.map { "\(AdminFormat.count($0))%" } ?? "—"),
                        ])
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }

                Section {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "network")
                        Text("运行状态")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                        SettingsStatusPill(
                            text: label,
                            tone: accepting ? .healthy : .warning
                        )
                    }
                    .frame(minHeight: 54)
                    SettingsValueRow(
                        symbol: "tag",
                        tint: DesignTokens.accent,
                        title: "服务端版本",
                        value: status.version.map { "v\($0)" } ?? "—",
                        monospaced: true
                    )
                    if let date = status.releaseDate {
                        SettingsValueRow(
                            symbol: "calendar",
                            tint: DesignTokens.systemIndigo,
                            title: "发布日期",
                            value: date
                        )
                    }
                } header: {
                    SettingsSectionHeader("运行概览")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

                Section {
                    if status.platforms.isEmpty {
                        SettingsEmptyStateCard(
                            symbol: "antenna.radiowaves.left.and.right",
                            title: L10n.string("暂无平台状态"),
                            message: L10n.string("网关里还没有渠道记录。")
                        )
                    } else {
                        ForEach(status.platforms.keys.sorted(), id: \.self) { name in
                            if let platform = status.platforms[name] {
                                HStack(spacing: OneDayMetrics.spacingSM) {
                                    StatusDot(color: DesignTokens.stateColor(platform.state))
                                    Text(ServerLabels.platformName(name))
                                        .font(.rowTitleL)
                                        .foregroundStyle(DesignTokens.primaryText)
                                    Spacer()
                                    Text(ServerLabels.platformState(platform.state))
                                        .font(.footnote.weight(.medium))
                                        .foregroundStyle(DesignTokens.stateTextColor(platform.state))
                                }
                                .frame(minHeight: 50)
                            }
                        }
                    }
                } header: {
                    SettingsSectionHeader("平台连接")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

                Section {
                    if let running = gateway.controlRunning {
                        Button {
                            Haptics.impact(.soft)
                            pendingAction = "restart"
                        } label: {
                            HStack(spacing: OneDayMetrics.spacingSM) {
                                SettingsRowIcon(symbol: "arrow.clockwise")
                                Text("重启网关")
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.primaryText)
                                Spacer()
                                if isActing { ProgressView().controlSize(.small) }
                            }
                            .frame(minHeight: 54)
                        }
                        .disabled(isActing)

                        Button(role: running ? .destructive : nil) {
                            Haptics.impact(.soft)
                            if running {
                                pendingAction = "stop"
                            } else {
                                Task { await perform("start") }
                            }
                        } label: {
                            HStack(spacing: OneDayMetrics.spacingSM) {
                                SettingsRowIcon(
                                    symbol: running ? "stop.circle" : "play.circle",
                                    color: running ? DesignTokens.danger : nil
                                )
                                Text(running ? "停止网关" : "启动网关")
                                    .font(.rowTitleL)
                                    .foregroundStyle(running ? DesignTokens.danger : DesignTokens.primaryText)
                                Spacer()
                                if isActing { ProgressView().controlSize(.small) }
                            }
                            .frame(minHeight: 54)
                        }
                        .disabled(isActing)

                        Button {
                            Haptics.impact(.soft)
                            if draining {
                                Task { await performDrain(cancel: true) }
                            } else {
                                pendingAction = "drain"
                            }
                        } label: {
                            HStack(spacing: OneDayMetrics.spacingSM) {
                                SettingsRowIcon(symbol: "hourglass")
                                Text(draining ? "恢复接收新消息" : "暂停接收新消息")
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.primaryText)
                                Spacer()
                                if isActing { ProgressView().controlSize(.small) }
                            }
                            .frame(minHeight: 54)
                        }
                        .disabled(isActing || !running || (!draining && !accepting))
                    }

                    Button {
                        Haptics.impact(.soft)
                        Task { await checkMigratePlan() }
                    } label: {
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            SettingsRowIcon(symbol: "arrow.triangle.2.circlepath")
                            Text("检查网关配置迁移计划")
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.primaryText)
                            Spacer()
                            if checkingMigrate { ProgressView().controlSize(.small) }
                        }
                        .frame(minHeight: 54)
                    }
                    .disabled(checkingMigrate || isActing)

                    if let plan = migratePlan {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(plan.summary)
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                            if plan.needed {
                                Button("立即执行网关迁移") {
                                    Task { await runGatewayMigrate() }
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DesignTokens.accent)
                                .disabled(isActing)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                } header: {
                    SettingsSectionHeader("控制")
                } footer: {
                    if let notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .disabled(readingStatus || scenePhase != .active || gateway.controlRunning == nil)
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

                NavigationLink {
                    List { systemSection }.settingsListLayout().navigationTitle("系统资源")
                } label: {
                    Label("系统资源", systemImage: "cpu").foregroundStyle(DesignTokens.primaryText)
                }
            } else if let errorMessage {
                SettingsReloadErrorSection(message: errorMessage) {
                    Task { await load() }
                }
            } else {
                Section {
                    SettingsInlineLoadingRow(message: L10n.string("正在读取网关状态…"))
                }
                .listRowBackground(DesignTokens.rowBackground)
            }
        }
        .settingsListLayout()
        .navigationTitle("消息平台网关")
        .modifier(SettingsDetailTitle())
        .refreshable { await load() }
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else {
                pendingAction = nil
                return
            }
            if !isActing { await load(statusOnly: systemStatsAttempted) }
        }
        // 287 件六：余下三态（重启/停止/清认证）走统
        // 一确认封装，标题/正文/动作词/红色都按当前
        // 动作现算（启动已摘确认、不会到这里）
        .confirmAlert(
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }
            ),
            title: dialogTitle,
            message: dialogMessage,
            actionTitle: dialogButton,
            isDestructive: pendingAction == "stop"
                || pendingAction == "clearAuth"
        ) {
            if let action = pendingAction {
                Task { await perform(action) }
            }
            pendingAction = nil
        }
    }

    @ViewBuilder
    private var systemSection: some View {
        Section {
            if let systemStats {
                percentRow("内存", percent: systemStats.memory?.percent, detail: memoryDetail(systemStats))
                percentRow("磁盘", percent: systemStats.disk?.percent, detail: diskDetail(systemStats))
                SettingsValueRow(
                    symbol: "cpu",
                    tint: DesignTokens.systemTeal,
                    title: "CPU",
                    value: systemStats.cpuPercent.map {
                        "\(AdminFormat.count($0))% · \(systemStats.cpuCount ?? 0) 核"
                    } ?? "—"
                )
                SettingsValueRow(
                    symbol: "gauge.medium",
                    tint: DesignTokens.warning,
                    title: "负载",
                    value: systemStats.loadAvg.map {
                        $0.map { AdminFormat.count($0) }.joined(separator: " / ")
                    } ?? "—",
                    monospaced: true
                )
                SettingsValueRow(
                    symbol: "clock",
                    tint: DesignTokens.accent,
                    title: "运行时间",
                    value: systemStats.uptimeSeconds.map(uptimeText) ?? "—"
                )
                SettingsValueRow(
                    symbol: "memorychip",
                    tint: DesignTokens.systemPurple,
                    title: "进程内存",
                    value: systemStats.process?.rss.map(byteText) ?? "—"
                )
                SettingsValueRow(
                    symbol: "desktopcomputer",
                    tint: DesignTokens.tertiaryText,
                    title: "主机",
                    value: systemStats.hostname ?? "—"
                )
                SettingsValueRow(
                    symbol: "gearshape.2",
                    tint: .secondary,
                    title: "系统",
                    value: [systemStats.os, systemStats.arch].compactMap { $0 }.joined(separator: " · ")
                )
            } else {
                Text(systemStatsAttempted ? "系统状态没读到，下拉刷新再试。" : "正在读取系统状态…")
                    .font(.callout)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        } header: {
            SettingsSectionHeader("系统资源")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)

        Section {
            SessionStatsBlock()
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())


    }

    private func percentRow(_ label: String, percent: Double?, detail: String) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            HStack {
                Text(label)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
                Text(detail)
                    .font(DesignTokens.codeCallout)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            DataBar(fraction: (percent ?? 0) / 100, height: 6)
        }
        .padding(.vertical, OneDayMetrics.spacingS)
    }

    private var dialogTitle: String {
        switch pendingAction {
        case "restart": return "重启消息平台网关？"
        case "drain": return "暂停接收新消息？"
        case "stop": return "停止消息平台网关？"
        case "clearAuth": return "清除认证信息？"
        default: return "启动消息平台网关？"
        }
    }

    private var dialogButton: String {
        switch pendingAction {
        case "restart": return "重启"
        case "drain": return "暂停接收"
        case "stop": return "停止"
        case "clearAuth": return "清除"
        default: return "启动"
        }
    }

    private var dialogMessage: String {
        switch pendingAction {
        case "drain":
            return "已接入的外部消息平台将暂停接收新消息，正在处理的消息会继续。"
        case "stop":
            return "停止后，已接入的外部消息平台将暂停收发消息，直到重新启动网关。"
        case "restart":
            return "重启期间，外部消息平台的连接会短暂中断，正在处理的任务可能被打断。"
        case "clearAuth":
            return "将移除本地登录凭据与服务器地址，清除后需要重新登录。"
        default:
            return "启动后，已接入的外部消息平台将恢复收发消息。"
        }
    }

    private func memoryDetail(_ stats: SystemStats) -> String {
        guard let memory = stats.memory,
              let used = memory.used, let total = memory.total else {
            return stats.memory?.percent.map { "\(AdminFormat.count($0))%" } ?? "—"
        }
        return "\(byteText(used)) / \(byteText(total))"
    }

    private func diskDetail(_ stats: SystemStats) -> String {
        guard let disk = stats.disk,
              let used = disk.used, let total = disk.total else {
            return stats.disk?.percent.map { "\(AdminFormat.count($0))%" } ?? "—"
        }
        return "\(byteText(used)) / \(byteText(total))"
    }

    private func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }

    private func uptimeText(_ seconds: Double) -> String {
        let days = Int(seconds) / 86400
        let hours = (Int(seconds) % 86400) / 3600
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        let minutes = (Int(seconds) % 3600) / 60
        return "\(hours) 小时 \(minutes) 分"
    }

    private var currentGateway: ServerLabels.GatewayPresentation? {
        guard owner == ServerStatusOwner(appState), scenePhase == .active,
              !readingStatus, !isActing, let status else { return nil }
        return ServerLabels.gatewayPresentation(for: status)
    }

    private func load(statusOnly: Bool = false) async {
        guard owner == ServerStatusOwner(appState) else { return }
        let token = UUID()
        loadID = token
        readingStatus = true
        pendingAction = nil
        defer { if loadID == token { readingStatus = false } }
        do {
            let fresh = try await appState.performAdmin { client, config in
                try await client.status(config: config)
            }
            guard !Task.isCancelled, loadID == token, owner == ServerStatusOwner(appState) else { return }
            status = fresh
            errorMessage = nil
            readingStatus = false
        } catch {
            guard !Task.isCancelled, loadID == token, owner == ServerStatusOwner(appState) else { return }
            status = nil
            migratePlan = nil
            notice = nil
            errorMessage = (error as? HermesError)?.userMessage ?? L10n.string("网关状态没读出来，可能是网络或服务暂时没响应")
            return
        }
        guard !statusOnly else { return }
        let loadedStats = try? await appState.performAdmin { client, config in
            try await client.systemStats(config: config)
        }
        guard !Task.isCancelled, loadID == token, owner == ServerStatusOwner(appState) else { return }
        systemStats = loadedStats
        systemStatsAttempted = true
    }

    private func perform(_ action: String) async {
        guard let running = currentGateway?.controlRunning else { return }
        if action == "start" && running || action == "stop" && !running { return }
        if action == "drain" {
            await performDrain(cancel: false)
            return
        }
        isActing = true
        defer { isActing = false }

        if action == "clearAuth" {
            appState.localStore.clearCredentials()
            Haptics.success()
            notice = "认证信息已清除。"
            return
        }

        do {
            switch action {
            case "restart":
                try await appState.performAdmin { client, config in
                    try await client.gatewayRestart(config: config)
                }
                notice = "重启指令已发送。"
            case "stop":
                try await appState.performAdmin { client, config in
                    try await client.gatewayStop(config: config)
                }
                notice = "停止指令已发送。"
            case "start":
                try await appState.performAdmin { client, config in
                    try await client.gatewayStart(config: config)
                }
                notice = "启动指令已发送。"
            default: return
            }
            Haptics.success()
            try? await Task.sleep(for: .seconds(3))
            await load()
        } catch {
            // 回执不明（超时/瞬断/5xx）不许只凭本地
            // 结果报失败：指令可能已执行、网关其实
            // 正在重启——回读一次真实状态再定性
            // （审计 9b）
            if ReceiptAmbiguity.isAmbiguous(error) {
                await reconcileGatewayAction(action, originalError: error)
            } else {
                notice = (error as? HermesError)?.userMessage ?? "操作失败，请稍后再试。"
                Haptics.error()
            }
        }
    }

    /// 回读网关真实状态（对账专用轻读，与 load()
    /// 同一状态口；读不到返回 nil＝未确认）
    private func readGatewayStatus() async -> ServerStatus? {
        await load(statusOnly: true)
        guard owner == ServerStatusOwner(appState), !readingStatus, let status,
              ServerLabels.gatewayPresentation(for: status).controlRunning != nil else { return nil }
        return status
    }

    /// 网关动作回执对账（审计 9b）：等动作落稳后
    /// 回读定性——证实已达成按已送达收尾，证实没
    /// 达成才报失败，回读也失败只报未确认
    private func reconcileGatewayAction(
        _ action: String, originalError: Error
    ) async {
        try? await Task.sleep(for: .seconds(3))
        let fresh = await readGatewayStatus()
        let readbackAction: GatewayActionReadback.Action
        let label: String
        switch action {
        case "stop":
            readbackAction = .stop
            label = "停止"
        case "restart":
            readbackAction = .restart
            label = "重启"
        default:
            readbackAction = .start
            label = "启动"
        }
        switch GatewayActionReadback.verdict(
            action: readbackAction, status: fresh
        ) {
        case .delivered:
            notice = "\(label)指令已送达（回读确认）。"
            Haptics.success()
        case .notApplied:
            notice = (originalError as? HermesError)?.userMessage
                ?? "操作失败，请稍后再试。"
            Haptics.error()
        case .unconfirmed:
            notice = "\(label)指令回执未确认，网关状态也没读到，请稍后下拉刷新核对。"
            Haptics.error()
        }
    }

    private func performDrain(cancel: Bool) async {
        guard let gateway = currentGateway, gateway.controlRunning == true,
              cancel ? gateway.draining : gateway.accepting else { return }
        isActing = true
        defer { isActing = false }
        do {
            let res = try await appState.performAdmin { client, config in
                try await client.gatewayDrain(config: config, cancel: cancel)
            }
            notice = res.message ?? (cancel ? "已请求恢复接收新消息。" : "已请求暂停接收新消息，正在处理的消息会继续。")
            try? await Task.sleep(for: .seconds(1))
            Haptics.success()
            await load()
        } catch {
            if ReceiptAmbiguity.isAmbiguous(error) {
                // 排空回执不明：回读状态词定性（审计
                // 9b 同口径）——draining/stopped 为已
                // 受理，running 为没生效，读不到未确认
                let fresh = await readGatewayStatus()
                switch GatewayActionReadback.verdict(
                    action: cancel ? .cancelDrain : .drain, status: fresh
                ) {
                case .delivered:
                    notice = cancel ? "网关已恢复接收新消息。" : "网关已暂停接收新消息。"
                    Haptics.success()
                case .notApplied:
                    notice = (error as? HermesError)?.userMessage ?? error.localizedDescription
                    Haptics.error()
                case .unconfirmed:
                    notice = "操作结果待确认，请稍后下拉刷新网关状态。"
                    Haptics.error()
                }
            } else {
                notice = (error as? HermesError)?.userMessage ?? error.localizedDescription
                Haptics.error()
            }
        }
    }

    private func checkMigratePlan() async {
        guard currentGateway?.controlRunning != nil else { return }
        checkingMigrate = true
        defer { checkingMigrate = false }
        do {
            migratePlan = try await appState.performAdmin { client, config in
                try await client.gatewayMigratePlan(config: config)
            }
        } catch {
            notice = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
    }

    private func runGatewayMigrate() async {
        guard currentGateway?.controlRunning != nil else { return }
        isActing = true
        defer { isActing = false }
        do {
            let res = try await appState.performAdmin { client, config in
                try await client.gatewayMigrate(config: config)
            }
            notice = res.message ?? "网关配置迁移已完成。"
            migratePlan = nil
            Haptics.success()
            await load()
        } catch {
            if ReceiptAmbiguity.isAmbiguous(error) {
                // 迁移回执不明：回读计划定性（审计
                // 9b 同口径）——needed 变 false 即迁
                // 移已落，仍 true 是没落，读不到未确认
                guard owner == ServerStatusOwner(appState) else { return }
                let plan = try? await appState.performAdmin {
                    client, config in
                    try await client.gatewayMigratePlan(config: config)
                }
                if let plan {
                    migratePlan = plan
                    if !plan.needed {
                        notice = "网关配置迁移已完成（回读确认）。"
                        Haptics.success()
                    } else {
                        notice = (error as? HermesError)?.userMessage ?? error.localizedDescription
                        Haptics.error()
                    }
                } else {
                    notice = "迁移回执未确认，计划也没读回来，请稍后重新检查。"
                    Haptics.error()
                }
                await load()
            } else {
                notice = (error as? HermesError)?.userMessage ?? error.localizedDescription
                Haptics.error()
            }
        }
    }
}
