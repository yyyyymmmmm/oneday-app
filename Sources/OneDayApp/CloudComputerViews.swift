import OneDayCore
import OneDayDesign
import SwiftUI

/// 设置页一级入口：云电脑与远程主机管理（大厂统一管理面）
/// 支持三类接入：
/// 1. 托管云电脑（Simular Box 等，API 密钥 + 可选自定义 MCP 地址）
/// 2. 自建 VPS / NAT 主机（Linux & Windows，自定义端口，SSH 密钥/一键生成 Ed25519 公私钥 或 密码）
/// 3. 内网穿透节点（纯内网 NAT 机/家用电脑，一次性配对命令反向回连）
///
/// 与「工具 → 终端后端」（Daytona/Modal/Docker shell）分开：
/// 本页只管可接管／可 SSH 的主机；中枢电脑段跟本页选中的那台。
struct CloudComputerListView: View {
    @Environment(AppState.self) private var appState
    @State private var store = ConnectionsStore()
    @State private var showAddSheet = false
    @State private var activeTakeoverTarget: CloudComputerTarget?
    @AppStorage(HubActiveComputer.storageKey) private var hubComputerID = ""

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "desktopcomputer",
                tint: DesignTokens.accent,
                title: "云电脑",
                subtitle: "内置 Hermes 宿主机与外部远程主机。",
                statusText: appState.config != nil
                    ? "\(configuredCount + 1) 台就绪"
                    : (configuredCount > 0 ? "\(configuredCount) 台就绪" : "未连接"),
                statusTone: (appState.config != nil || configuredCount > 0) ? .healthy : .neutral
            )

            Section {
                NavigationLink {
                    NativeDisplayAndEventsView()
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "display")
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("当前 Hermes 宿主机")
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.primaryText)
                                if HubActiveComputer.isNativeHost(hubComputerID) {
                                    Text("中枢")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(DesignTokens.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(DesignTokens.cardSurface, in: Capsule())
                                }
                            }
                            Text("原生桌面流 (/api/display/ws) 与实时事件")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Spacer()
                        SettingsStatusPill(
                            text: appState.config != nil ? "已连接" : "未连接",
                            tone: appState.config != nil ? .healthy : .neutral
                        )
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
                .springSwipeActions(trailing: [
                    SpringSwipeAction("用于中枢", systemImage: "desktopcomputer", doneTitle: "已用于中枢") {
                        Haptics.selection()
                        hubComputerID = HubActiveComputer.nativeHostID
                    },
                ])

                NavigationLink {
                    WorkspaceFilesBrowserView()
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "folder")
                        Text("宿主机工作区文件")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }

                NavigationLink {
                    HostPTYTerminalView()
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "terminal")
                        Text("Hermes 终端会话")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
            } header: {
                SettingsSectionHeader("内置宿主机（原生直连）")
            } footer: {
                Text("无需配置 Simular Box 密钥；默认作为中枢「电脑」格的桌面、文件与终端来源。")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            if let error = store.loadError, store.cloudComputers.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                        Text(error)
                            .font(.callout)
                            .foregroundStyle(DesignTokens.danger)
                        Button("重试") {
                            Task { await store.load(appState: appState) }
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, OneDayMetrics.spacingXS)
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }

            Section {
                if store.isLoading && store.cloudComputers.isEmpty {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        ProgressView()
                        Text("正在读取远程主机列表…")
                            .font(.callout)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                } else if store.cloudComputers.isEmpty {
                    VStack(spacing: OneDayMetrics.spacingS) {
                        Image(systemName: "desktopcomputer")
                            .font(DesignTokens.largeTitleBase)
                            .foregroundStyle(DesignTokens.tertiaryText)
                        Text("还没有添加云电脑或远程主机")
                            .font(.callout)
                            .foregroundStyle(DesignTokens.secondaryText)
                        Button("添加一台主机") {
                            showAddSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, OneDayMetrics.spacingM)
                } else {
                    ForEach(store.cloudComputers) { connection in
                        NavigationLink {
                            CloudComputerDetailView(
                                store: store,
                                connectionID: connection.id,
                                onOpenTakeover: { target in
                                    activeTakeoverTarget = target
                                }
                            )
                        } label: {
                            computerListRow(connection)
                        }
                        .springSwipeActions(trailing: [
                            SpringSwipeAction("用于中枢", systemImage: "desktopcomputer", doneTitle: "已用于中枢") {
                                Haptics.selection()
                                hubComputerID = connection.id
                            },
                        ])
                    }
                }
            } header: {
                SettingsSectionHeader("已登记主机")
            } footer: {
                Text("托管云电脑支持实时桌面接管；左滑「用于中枢」让中枢电脑段跟这台。终端沙箱（Daytona / Modal 等）在「工具」页。")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)

            Section {
                Button {
                    showAddSheet = true
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        Image(systemName: "plus.circle.fill")
                            .font(DesignTokens.cardTitle)
                            .foregroundStyle(DesignTokens.accent)
                        Text("添加云电脑 / VPS / NAT 机")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
                .buttonStyle(.odPressable)
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        }
        .settingsListLayout()
        .navigationTitle("云电脑")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("添加远程主机")
            }
        }
        .refreshable {
            await store.load(appState: appState)
        }
        .task {
            await store.load(appState: appState)
        }
        .sheet(isPresented: $showAddSheet) {
            AddComputerView(store: store)
        }
        .fullScreenCover(item: $activeTakeoverTarget) { target in
            CloudComputerTakeoverSheet(
                target: target,
                onHandBackToAI: nil
            )
        }
    }

    private var configuredCount: Int {
        store.cloudComputers.filter { $0.configured == true }.count
    }

    private func computerListRow(_ connection: CompanionConnection) -> some View {
        let status = ConnectionStatusWording.evaluate(connection)
        let isHub = connection.id == hubComputerID
            || (hubComputerID.isEmpty
                && HubActiveComputer.resolve(
                    preferredID: "", from: store.cloudComputers
                )?.id == connection.id)
        let iconName: String = {
            switch connection.provider {
            case "simular_box": return "desktopcomputer"
            case "reverse_node": return "point.3.connected.trianglepath.dotted"
            default:
                return connection.meta?.osType == "windows" ? "pc" : "terminal"
            }
        }()
        return HStack(spacing: OneDayMetrics.spacingSM) {
            Image(systemName: iconName)
                .font(DesignTokens.cardTitle.weight(.medium))
                .foregroundStyle(DesignTokens.accent)
                .frame(width: 34, height: 34)
                .background(DesignTokens.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                HStack(spacing: 6) {
                    Text(connection.name)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    if isHub {
                        Text("中枢")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DesignTokens.cardSurface, in: Capsule())
                    }
                }
                HStack(spacing: 6) {
                    Text(connection.providerWording)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                    if let host = connection.meta?.host, !host.isEmpty {
                        let port = connection.meta?.port.map { ":\($0)" } ?? ""
                        Text("· \(host)\(port)")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            SettingsStatusPill(
                text: status.text,
                tone: status.tone == .ok ? .healthy
                    : status.tone == .bad ? .error
                    : status.tone == .pending ? .warning : .neutral
            )
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }
}

/// 云电脑 / 远程主机详情页
struct CloudComputerDetailView: View {
    var store: ConnectionsStore
    let connectionID: String
    var onOpenTakeover: ((CloudComputerTarget) -> Void)? = nil

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @AppStorage(HubActiveComputer.storageKey) private var hubComputerID = ""
    @State private var showCredentialForm = false
    @State private var pendingDisconnect = false
    @State private var pendingDelete = false
    @State private var copiedCommand = false
    /// 接管取数（盒子桥）：连接记录本身没有桌面地址，
    /// 预览和接管使用当前实例 Box 返回的桌面地址。
    @State private var boxStore = BoxBridgeStore()
    @State private var openingTakeover = false

    private var connection: CompanionConnection? {
        store.connections.first { $0.id == connectionID }
    }

    private var canDelete: Bool {
        connectionID != "box"
    }

    var body: some View {
        List {
            if let connection {
                Section {
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                        Text(connection.name)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                        Text(connection.providerWording)
                            .font(.callout)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .padding(.vertical, OneDayMetrics.spacingS)

                    if let meta = connection.meta {
                        if let host = meta.host, !host.isEmpty {
                            let portText = meta.port.map { ":\($0)" } ?? ""
                            LabeledContent("主机地址", value: "\(host)\(portText)")
                        }
                        if let user = meta.username, !user.isEmpty {
                            LabeledContent("用户名", value: user)
                        }
                        if let os = meta.osType, !os.isEmpty {
                            LabeledContent("系统", value: os == "windows" ? "Windows" : "Linux")
                        }
                        if let auth = meta.authType, !auth.isEmpty {
                            LabeledContent("认证方式", value: authLabel(auth))
                        }
                        if let mcp = meta.mcpUrl, !mcp.isEmpty {
                            LabeledContent("MCP 地址", value: mcp)
                        }
                    }
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

                if connection.provider == "simular_box", connection.configured == true {
                    Section {
                        desktopPreviewCard(connection: connection)
                    } header: {
                        SettingsSectionHeader("实时桌面预览")
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }

                Section {
                    let status = ConnectionStatusWording.evaluate(connection)
                    HStack {
                        Text("状态")
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                        Text(status.text)
                            .foregroundStyle(
                                status.tone == .ok ? DesignTokens.successText
                                    : status.tone == .bad ? DesignTokens.danger
                                    : DesignTokens.secondaryText
                            )
                    }
                    if let verify = connection.lastVerify {
                        VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                            Text(verify.ok ? "最近一次测试：连上了" : "最近一次测试：没连上")
                                .font(.callout)
                                .foregroundStyle(DesignTokens.primaryText)
                            Text(verify.detail)
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        .padding(.vertical, OneDayMetrics.spacingMicro)
                    }
                    if let note = connection.note, !note.isEmpty {
                        Text(note)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    if connection.provider == "simular_box", connection.configured == true,
                       let onOpenTakeover {
                        Button {
                            Task {
                                await openTakeover(
                                    connection: connection,
                                    onOpenTakeover: onOpenTakeover
                                )
                            }
                        } label: {
                            if openingTakeover {
                                HStack(spacing: OneDayMetrics.spacingS) {
                                    ProgressView()
                                    Text("正在读取桌面地址…")
                                }
                                .frame(maxWidth: .infinity)
                            } else {
                                Label("打开全屏桌面接管", systemImage: "hand.tap.fill")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.odPrimary)
                        .disabled(openingTakeover)
                    }
                    if hubComputerID != connectionID {
                        Button {
                            Haptics.selection()
                            hubComputerID = connectionID
                            Task { await store.activateSSHHostIfNeeded(id: connectionID, appState: appState) }
                        } label: {
                            Label("设为中枢电脑", systemImage: "checkmark.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Label("中枢电脑正在用这台", systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(DesignTokens.successText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button {
                        Task { await store.verify(id: connectionID, appState: appState) }
                    } label: {
                        Text("测试连接")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } header: {
                    SettingsSectionHeader("连接与控制")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

                if connection.provider == "reverse_node",
                   let pairing = resolvedPairing(
                    store.latestPairings[connectionID]
                   ) {
                    Section {
                        if pairing.stillHasUnresolvedPlaceholder {
                            Text("配对命令未带上你的服务器地址，暂不可用。请确认已连接 Hermes，或重新生成。")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.danger)
                        } else {
                            Text(pairing.recommendedCommand)
                                .font(DesignTokens.codeCaption)
                                .foregroundStyle(DesignTokens.primaryText)
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = pairing.recommendedCommand
                                Haptics.success()
                                copiedCommand = true
                                Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    copiedCommand = false
                                }
                            } label: {
                                Label(
                                    copiedCommand ? "已复制配对命令" : "复制一键配对命令",
                                    systemImage: copiedCommand ? "checkmark" : "doc.on.doc"
                                )
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.odPrimary)
                        }
                    } header: {
                        SettingsSectionHeader("内网穿透配对命令")
                    } footer: {
                        Text("在 NAT / 内网电脑终端运行。命令已写入你当前连接的 Hermes 地址；目标机须能访问该地址。")
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }

                Section {
                    LabeledContent("凭据", value: connection.configured == true ? "已配置" : "未配置")
                    Button {
                        store.resetCredentialPhase()
                        showCredentialForm = true
                    } label: {
                        HStack {
                            Text(connection.configured == true ? "更换凭据" : "配置凭据")
                                .foregroundStyle(DesignTokens.accent)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(DesignTokens.tertiaryText)
                        }
                        .contentShape(Rectangle())
                    }
                } header: {
                    SettingsSectionHeader("凭据与密钥")
                } footer: {
                    Text("云电脑凭据保存在此 Hermes 实例。打开桌面时，App 使用此实例绑定的凭据连接。")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

                Section {
                    Button("断开这台主机", role: .destructive) {
                        pendingDisconnect = true
                    }
                    if canDelete {
                        Button("删除这台主机", role: .destructive) {
                            pendingDelete = true
                        }
                    }
                } footer: {
                    Text(connection.provider == "simular_box"
                        ? "断开会清除本服务端保存的密钥；厂商侧密钥请到厂商控制台吊销。"
                        : "断开或删除会立即清除服务端保存的登录凭据与私钥。")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else {
                Section {
                    Text("这台主机的记录已经不在了。")
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }

            if let notice = store.notice {
                Section {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .listRowBackground(Color.clear)
            }
        }
        .settingsListLayout()
        .navigationTitle("主机详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: connection?.id) {
            guard let connection else { return }
            if connection.provider == "simular_box", connection.configured == true {
                await boxStore.refreshStatus(appState: appState)
                if boxStore.status?.isRunning == true {
                    await boxStore.refreshScreenshot(appState: appState)
                }
            }
        }
        .blurScaleSheet(isPresented: $showCredentialForm) {
            if let connection {
                NavigationStack {
                    Form {
                        Section {
                            CredentialFormView(
                                store: store, connection: connection
                            ) {
                                showCredentialForm = false
                            }
                        } footer: {
                            Text("云电脑凭据保存在此 Hermes 实例。打开桌面时，App 使用此实例绑定的凭据连接。")
                        }
                    }
                    .settingsFormLayout()
                    .navigationTitle("凭据与密钥")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showCredentialForm = false }
                        }
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
        .confirmAlert(
            isPresented: $pendingDisconnect,
            title: "断开这台主机？",
            message: "智能体将不能再使用这台主机，直到重新填写凭据。",
            actionTitle: "断开"
        ) {
            Task { await store.disconnect(id: connectionID, appState: appState) }
        }
        .confirmAlert(
            isPresented: $pendingDelete,
            title: "删除这台主机？",
            message: "将永久删除该主机记录及其保存的密钥或密码。",
            actionTitle: "删除"
        ) {
            Task {
                if await store.deleteComputer(id: connectionID, appState: appState) {
                    dismiss()
                }
            }
        }
    }

    @ViewBuilder
    private func desktopPreviewCard(connection: CompanionConnection) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            if let shot = boxStore.screenshot,
               let data = shot.imageData,
               let uiImage = UIImage(data: data) {
                Button {
                    if let onOpenTakeover {
                        Task {
                            await openTakeover(
                                connection: connection,
                                onOpenTakeover: onOpenTakeover
                            )
                        }
                    }
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .aspectRatio(shot.aspect, contentMode: .fit)
                            .frame(maxWidth: .infinity, maxHeight: 180)
                            .clipShape(RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard, style: .continuous)
                                    .stroke(DesignTokens.separator.opacity(0.4), lineWidth: 0.5)
                            )
                        if let onOpenTakeover {
                            let _ = onOpenTakeover
                            Label("全屏接管", systemImage: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(8)
                        }
                    }
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    Image(systemName: "desktopcomputer")
                        .font(DesignTokens.sectionTitle.weight(.medium))
                        .foregroundStyle(DesignTokens.accent)
                        .frame(width: 40, height: 40)
                        .background(DesignTokens.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(boxStore.hubState.statusLine)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DesignTokens.primaryText)
                        if let status = boxStore.status {
                            Text(status.pageTitleText)
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if boxStore.screenshotLoading {
                        ProgressView()
                    } else {
                        Button("刷新画面") {
                            Task { await boxStore.refreshScreenshot(appState: appState) }
                        }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, OneDayMetrics.spacingXS)
            }
        }
    }

    private func resolvedPairing(
        _ pairing: ReverseNodePairing?
    ) -> ReverseNodePairing? {
        guard let pairing else { return nil }
        guard let base = appState.config?.baseString, !base.isEmpty else {
            return pairing
        }
        return pairing.resolved(serverBase: base)
    }

    private func openTakeover(
        connection: CompanionConnection,
        onOpenTakeover: (CloudComputerTarget) -> Void
    ) async {
        openingTakeover = true
        defer { openingTakeover = false }
        await boxStore.refreshStatus(appState: appState)
        switch boxStore.hubState {
        case .ready(let status):
            onOpenTakeover(CloudComputerTarget(
                id: status.boxId ?? connection.id,
                boxID: status.boxId,
                liveURL: status.viewUrl ?? ""
            ))
        case .notConfigured:
            store.notice = L10n.string(
                "还没在 Hermes 里配置云电脑，请先在本页填写凭据。"
            )
        case .bridgeUnavailable:
            store.notice = L10n.string(
                "云电脑钥匙被拒，请在本页重新填写凭据。"
            )
        case .failed, .loading:
            store.notice = L10n.string("云电脑状态没读出来，请稍后再试。")
        }
    }

    private func authLabel(_ auth: String) -> String {
        switch auth {
        case "ssh_key": return "SSH 密钥"
        case "password": return "密码"
        case "reverse_token": return "反向节点令牌"
        default: return auth
        }
    }
}

/// 凭据表单（托管云电脑 / Linux & Windows VPS / NAT 机 / 内网穿透节点）
struct CredentialFormView: View {
    var store: ConnectionsStore
    let connection: CompanionConnection
    var onVerified: () -> Void

    @Environment(AppState.self) private var appState
    // Simular Box
    @State private var apiKey = ""
    @State private var showApiKey = false
    // VPS / NAT
    @State private var osType = "linux"
    @State private var host = ""
    @State private var portText = "22"
    @State private var username = "root"
    @State private var authType = "ssh_key"
    @State private var privateKey = ""
    @State private var password = ""
    // SSH Keygen
    @State private var keygenReceipt: SSHKeygenReceipt?
    @State private var generatingKey = false
    @State private var copiedKeyCmd = false

    private var isVPS: Bool {
        connection.provider == "vps_ssh" || connection.provider == "vps_agent"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
            if connection.configured == true {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.successText)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已保存加密凭据（••••••••）")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(DesignTokens.primaryText)
                        Text("出于安全考虑不回显明文；下方填写新值并保存即可替换。")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
                .padding(OneDayMetrics.spacingSM)
                .background(DesignTokens.cardSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard, style: .continuous))
            }

            if connection.provider == "reverse_node" {
                Picker("目标系统", selection: $osType) {
                    Text("Linux / macOS").tag("linux")
                    Text("Windows").tag("windows")
                }
                .pickerStyle(.segmented)
                Button {
                    Task { await resetReversePairing() }
                } label: {
                    HStack {
                        Text("重新生成配对命令")
                        Spacer()
                        if store.credentialPhase.isBusy { ProgressView() }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.odPrimary)
                .disabled(store.credentialPhase.isBusy)
            } else if isVPS {
                Picker("系统类型", selection: $osType) {
                    Text("Linux").tag("linux")
                    Text("Windows (OpenSSH)").tag("windows")
                }
                .pickerStyle(.segmented)
                .onChange(of: osType) { _, newOS in
                    if newOS == "windows" {
                        if username == "root" { username = "Administrator" }
                    } else {
                        if username == "Administrator" { username = "root" }
                    }
                }

                TextField("主机 / IP（支持 NAT 域名或 Tailscale 100.x）", text: $host)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .settingsFieldLabel("主机 / IP")
                HStack(spacing: OneDayMetrics.spacingS) {
                    TextField("SSH 端口（默认 22）", text: $portText)
                        .keyboardType(.numberPad)
                        .settingsFieldLabel("SSH 端口")
                        .frame(width: 140)
                    TextField(osType == "windows" ? "用户名（Administrator）" : "用户名（root）", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                if osType == "windows" {
                    Text("纯原生 Hermes 通过标准 SSH 连接 Windows，请确保目标机已开启内置 OpenSSH Server（默认端口 22）。")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                }

                Picker("认证方式", selection: $authType) {
                    Text("SSH 密钥（推荐）").tag("ssh_key")
                    Text("密码").tag("password")
                }
                .pickerStyle(.segmented)

                if authType == "ssh_key" {
                    Button {
                        Task { await generateKeypair() }
                    } label: {
                        HStack {
                            Image(systemName: "key.fill")
                            Text(keygenReceipt == nil ? "一键生成 Ed25519 密钥对（推荐）" : "重新生成密钥对")
                            Spacer()
                            if generatingKey { ProgressView() }
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(generatingKey)

                    if let receipt = keygenReceipt {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("已生成私钥并安全保存在服务端。在你的 VPS/NAT 机执行以下命令写入公钥，再点下方保存测试：")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                            Text(receipt.installCommand)
                                .font(DesignTokens.codeCaption2)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(DesignTokens.fieldFill, in: RoundedRectangle(cornerRadius: 8))
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = receipt.installCommand
                                Haptics.success()
                                copiedKeyCmd = true
                                Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    copiedKeyCmd = false
                                }
                            } label: {
                                Label(copiedKeyCmd ? "已复制公钥写入命令" : "复制公钥写入命令", systemImage: copiedKeyCmd ? "checkmark" : "doc.on.doc")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    Text("或直接粘贴已有 SSH 私钥（可选，留空则使用上面生成的私钥）：")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                    TextEditor(text: $privateKey)
                        .font(DesignTokens.codeCaption)
                        .frame(minHeight: 84, maxHeight: 130)
                        .padding(6)
                        .background(DesignTokens.fieldFill, in: RoundedRectangle(cornerRadius: 8))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } else {
                    SecureField("登录密码", text: $password)
                }

                Button {
                    Task { await submit() }
                } label: {
                    HStack {
                        Text("保存并测试连接")
                        Spacer()
                        if store.credentialPhase.isBusy { ProgressView() }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.odPrimary)
                .disabled(store.credentialPhase.isBusy || !inputReady)
            } else {
                HStack(spacing: OneDayMetrics.spacingS) {
                    if showApiKey {
                        TextField("API 密钥（Simular Box Key）", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .settingsFieldLabel("API 密钥")
                    } else {
                        SecureField("API 密钥（Simular Box Key）", text: $apiKey)
                            .settingsFieldLabel("API 密钥")
                    }
                    Button {
                        showApiKey.toggle()
                    } label: {
                        Image(systemName: showApiKey ? "eye.slash.fill" : "eye.fill")
                            .font(.body)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .accessibilityLabel(L10n.string("显示或隐藏"))
                    .buttonStyle(.plain)
                }
                Button {
                    Task { await submit() }
                } label: {
                    HStack {
                        Text("保存并测试连接")
                        Spacer()
                        if store.credentialPhase.isBusy { ProgressView() }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.odPrimary)
                .disabled(store.credentialPhase.isBusy || !inputReady)
            }

            switch store.credentialPhase {
            case .verified(let detail):
                Text("已连上：\(detail)")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.successText)
            case .failed(let detail):
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.danger)
            case .idle, .submitting:
                EmptyView()
            }
        }
        .padding(.vertical, OneDayMetrics.spacingS)
        .task {
            prefillFromMeta()
        }
    }

    private func prefillFromMeta() {
        if let meta = connection.meta {
            if let h = meta.host, host.isEmpty { host = h }
            if let p = meta.port { portText = "\(p)" }
            if let u = meta.username, !u.isEmpty { username = u }
            if let os = meta.osType, !os.isEmpty { osType = os }
            if let auth = meta.authType, auth == "ssh_key" || auth == "password" { authType = auth }
        }
    }

    private var parsedPort: Int? {
        guard let p = Int(portText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(p) else {
            return nil
        }
        return p
    }

    private var inputReady: Bool {
        if isVPS {
            guard WindowsLoginInput.isValidHost(host),
                  parsedPort != nil,
                  !username.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            if authType == "ssh_key" {
                return !privateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || keygenReceipt != nil
                    || connection.meta?.publicKey != nil
            }
            return !password.isEmpty
        }
        return apiKey.trimmingCharacters(in: .whitespacesAndNewlines).count >= 10
    }

    private func generateKeypair() async {
        generatingKey = true
        defer { generatingKey = false }
        if let receipt = await store.generateSSHKeypair(id: connection.id, appState: appState) {
            keygenReceipt = receipt
            Haptics.success()
        }
    }

    private func resetReversePairing() async {
        await store.submitCredential(
            id: connection.id,
            body: ["osType": .string(osType)],
            appState: appState
        )
        if case .verified = store.credentialPhase {
            onVerified()
        }
    }

    private func submit() async {
        let body: [String: JSONValue]
        if isVPS {
            let port = parsedPort ?? (osType == "windows" && authType == "password" ? 5985 : 22)
            body = ConnectionPayloads.vpsHostCredential(
                host: host.trimmingCharacters(in: .whitespaces),
                port: port,
                username: username.trimmingCharacters(in: .whitespaces),
                osType: osType,
                authType: authType,
                privateKey: authType == "ssh_key" ? privateKey.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                password: authType == "password" ? password : nil
            )
        } else {
            body = ConnectionPayloads.simularCredential(
                apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                mcpUrl: CompanionFrontClient.defaultSimularMCPURL
            )
        }
        await store.submitCredential(
            id: connection.id, body: body, appState: appState
        )
        if case .verified = store.credentialPhase {
            onVerified()
        }
    }
}

/// 添加云电脑 / VPS / NAT 机 / 内网穿透节点向导
struct AddComputerView: View {
    var store: ConnectionsStore

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var provider = "simular_box"
    @State private var osType = "linux"
    @State private var name = ""
    @State private var created: CompanionConnection?
    @State private var isCreating = false
    @State private var problem: String?
    @State private var copiedPairing = false

    var body: some View {
        NavigationStack {
            Form {
                if created == nil {
                    Section {
                        providerRow(
                            value: "simular_box",
                            title: "托管云电脑（Simular Box）",
                            detail: "自带图形桌面与浏览器，填 API 密钥即可在聊天内实时接管"
                        )
                        providerRow(
                            value: "vps_ssh",
                            title: "VPS / NAT 主机（Linux & Windows）",
                            detail: "支持公网 IP、NAT 端口映射，支持 SSH 密钥（推荐）或密码"
                        )
                        providerRow(
                            value: "reverse_node",
                            title: "内网主机（Tailscale / Cloudflare Tunnel → SSH）",
                            detail: "纯原生推荐方案：内网电脑安装 Tailscale 获取固定 100.x IP，再走标准 SSH 接入"
                        )
                    } header: {
                        Text("接入方式")
                    }

                    if provider == "reverse_node" {
                        Section {
                            Text("1. 在内网电脑与 Hermes 宿主机均安装 Tailscale（tailscale.com）并登录同一账号\n2. 在内网电脑开启 SSH 服务，复制它的 100.x.y.z 地址\n3. 点下方「下一步」，直接用该 100.x 地址与一键 Ed25519 密钥接入")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        } header: {
                            Text("内网免公网端口接入指引")
                        }
                    }

                    if provider == "vps_ssh" || provider == "reverse_node" {
                        Section {
                            Picker("操作系统", selection: $osType) {
                                Text("Linux").tag("linux")
                                Text("Windows").tag("windows")
                            }
                            .pickerStyle(.segmented)
                        } header: {
                            Text("系统")
                        }
                    }

                    Section {
                        TextField(namePlaceholder, text: $name)
                    } header: {
                        Text("主机名称")
                    }

                    if let problem {
                        Section {
                            Text(problem)
                                .font(.callout)
                                .foregroundStyle(DesignTokens.danger)
                        }
                    }

                    Section {
                        Button {
                            Task { await create() }
                        } label: {
                            HStack {
                                Text("下一步：配置凭据")
                                Spacer()
                                if isCreating { ProgressView() }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.odPrimary)
                        .disabled(isCreating || name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } else if let created {
                    if created.provider == "reverse_node",
                       let raw = store.latestPairings[created.id] {
                        let pairing = raw.resolved(
                            serverBase: appState.config?.baseString ?? ""
                        )
                        Section {
                            Text("「\(created.name)」已创建。复制下方命令到目标机器终端运行即可自动上线：")
                                .font(.callout)
                                .foregroundStyle(DesignTokens.secondaryText)
                            if pairing.stillHasUnresolvedPlaceholder {
                                Text("配对命令缺少服务器地址，请确认已连接 Hermes 后重试。")
                                    .font(.footnote)
                                    .foregroundStyle(DesignTokens.danger)
                            } else {
                                Text(pairing.recommendedCommand)
                                    .font(DesignTokens.codeCaption)
                                    .textSelection(.enabled)
                                Button {
                                    UIPasteboard.general.string = pairing.recommendedCommand
                                    Haptics.success()
                                    copiedPairing = true
                                } label: {
                                    Label(
                                        copiedPairing ? "已复制命令" : "复制一键配对命令",
                                        systemImage: copiedPairing ? "checkmark" : "doc.on.doc"
                                    )
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.odPrimary)
                            }
                        } header: {
                            Text("配对命令")
                        }
                        Section {
                            Button("完成") { dismiss() }
                        }
                    } else {
                        Section {
                            Text("「\(created.name)」已建好，填写连接凭据并测试连通后即生效。")
                                .font(.callout)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Section {
                            CredentialFormView(
                                store: store, connection: created
                            ) {
                                dismiss()
                            }
                        } header: {
                            Text("凭据与验证")
                        }
                        Section {
                            Button("稍后再填") { dismiss() }
                        }
                    }
                }
            }
            .settingsFormLayout()
            .navigationTitle("添加远程主机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .fullscreenPopBridge()
    }

    private var namePlaceholder: String {
        switch provider {
        case "simular_box": return "主机名（如：我的云电脑）"
        case "reverse_node": return "节点名（如：家里电脑 / 内网 NAT）"
        default: return osType == "windows" ? "主机名（如：香港 Windows VPS）" : "主机名（如：香港 NAT Linux）"
        }
    }

    private func providerRow(
        value: String, title: String, detail: String
    ) -> some View {
        Button {
            provider = value
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(DesignTokens.primaryText)
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                Spacer()
                if provider == value {
                    Image(systemName: "checkmark")
                        .foregroundStyle(DesignTokens.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
    }

    private func create() async {
        isCreating = true
        defer { isCreating = false }
        store.resetCredentialPhase()
        let selectedOS: String? = (provider == "vps_ssh" || provider == "reverse_node") ? osType : nil
        let created = await store.createComputer(
            provider: provider,
            name: name.trimmingCharacters(in: .whitespaces),
            osType: selectedOS,
            appState: appState
        )
        if let created {
            self.created = created
            problem = nil
        } else {
            problem = store.notice ?? "没能加上，请稍后再试。"
        }
    }
}
