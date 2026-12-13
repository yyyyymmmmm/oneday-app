import OneDayCore
import OneDayDesign
import SwiftUI

/// 托管桌面与 SSH 主机共用同一份档案清单。仅用户主动选择时修改终端配置。
struct ComputerSelectionConfirmation: ViewModifier {
    let store: ConnectionsStore
    @Binding var pendingID: String?
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content.confirmationDialog("切换中枢电脑？", isPresented: Binding(
            get: { pendingID != nil }, set: { if !$0 { pendingID = nil } }
        ), titleVisibility: .visible, presenting: pendingID) { id in
            Button("确认切换") { Task { await store.selectHost(id: id, appState: appState) } }
            Button("取消", role: .cancel) {}
        } message: { id in
            let target = store.connections.first { $0.id == id }
            let name = target?.name ?? L10n.string("Hermes 宿主机")
            if let target, HubActiveComputer.isSSH(target), let meta = target.meta {
                Text(L10n.format(
                    "设为「%@」将修改整个 Hermes 档案的终端配置，其他会话也可能受影响。请核对 %@@%@，端口 %lld。已有会话可能需要重新打开。",
                    name, meta.username ?? "", meta.host ?? "", Int64(meta.port ?? 22)
                ))
            } else {
                Text(L10n.format("切换至「%@」。如果正在使用有天绑定的 SSH 主机，Hermes 将恢复本地终端。此更改影响整个档案。", name))
            }
        }
    }
}

struct CloudComputerListView: View {
    @Environment(AppState.self) private var appState
    @State private var store = ConnectionsStore()
    @State private var showAddSheet = false
    @State private var activeTakeoverTarget: CloudComputerTarget?
    private var hubComputerID: String { store.selectedID }
    @State private var pendingChoice: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingXL) {
                hostSection
                remoteSection
                if let notice = store.warning ?? store.notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.pageHint)
                }
                if store.isWriting {
                    ProgressView("正在保存电脑设置…")
                        .foregroundStyle(DesignTokens.pageHint)
                        .tint(DesignTokens.pageText)
                }
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.vertical, OneDayMetrics.spacingL)
            .frame(maxWidth: .infinity)
        }
        .background(DesignTokens.pageBackground)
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
                .accessibilityIdentifier("cloud.add")
                .disabled(store.isLoading || store.isWriting)
            }
        }
        .refreshable {
            await store.load(appState: appState)
        }
        .task(id: ConnectionsStore.account(appState)) {
            await store.load(appState: appState)
        }
        .modifier(ComputerSelectionConfirmation(store: store, pendingID: $pendingChoice))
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

    private var hostSection: some View {
        let isSelected = HubActiveComputer.isNativeHost(hubComputerID)
        let isConnected = appState.phase == .connected
        return VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
            sectionTitle(L10n.string(isSelected ? "当前中枢电脑" : "内置电脑"))
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    Image(systemName: "desktopcomputer")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(DesignTokens.settingsText)
                        .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget)
                        .background(DesignTokens.settingsText.opacity(0.06), in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                        Text("Hermes 宿主机")
                            .font(.headline)
                            .foregroundStyle(DesignTokens.settingsText)
                        ComputerStatusLine(
                            text: L10n.string(isConnected ? "服务器已连接" : "服务器未连接"),
                            tint: isConnected ? DesignTokens.successText : DesignTokens.settingsHint
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                NavigationLink {
                    NativeDisplayAndEventsView()
                } label: {
                    Label("打开桌面", systemImage: "arrow.up.right")
                }
                .primaryAction(isLoading: false, compact: true)
                .accessibilityIdentifier("cloud.host.desktop")
                if !isSelected {
                    Button {
                        Haptics.selection()
                        pendingChoice = HubActiveComputer.nativeHostID
                    } label: {
                        Text("设为中枢电脑")
                            .foregroundStyle(DesignTokens.pageText)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.odSecondary)
                    .disabled(store.isWriting || store.isLoading)
                }
            }
            .padding(OneDayMetrics.spacingM)
            .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.spacingL))
            VStack(spacing: 0) {
                NavigationLink {
                    WorkspaceFilesBrowserView()
                } label: {
                    hostShortcut("工作区文件", symbol: "folder")
                }
                Divider()
                NavigationLink {
                    HostPTYTerminalView()
                } label: {
                    hostShortcut("Hermes 终端会话", symbol: "terminal")
                }
            }
            .buttonStyle(.odPressable)
        }
    }

    private var remoteSection: some View {
        let computers = store.cloudComputers
        return VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            sectionTitle(L10n.string("远程主机"))
            if store.isLoading && computers.isEmpty {
                ProgressView("正在读取远程主机列表…")
                    .foregroundStyle(DesignTokens.pageHint)
                    .tint(DesignTokens.pageText)
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
            } else if !appState.isDemo, let error = store.loadError, computers.isEmpty {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.pageHint)
                Button { Task { await store.load(appState: appState) } } label: {
                    Text("重试").foregroundStyle(DesignTokens.pageText)
                }
                .buttonStyle(.odSecondary)
            } else if computers.isEmpty {
                Text("还没有添加远程主机")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.pageHint)
            } else {
                VStack(spacing: 0) {
                    ForEach(computers) { connection in
                        if connection.id != computers.first?.id { Divider() }
                        NavigationLink {
                            CloudComputerDetailView(store: store, connectionID: connection.id) { target in
                                activeTakeoverTarget = target
                            }
                        } label: {
                            HStack {
                                ComputerSummaryRow(connection: connection, isHub: connection.id == hubComputerID)
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DesignTokens.settingsHint)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: OneDayMetrics.settingsRowHeight)
                            .contentShape(Rectangle())
                        }
                    }
                }
                .buttonStyle(.odPressable)
                .padding(.horizontal, OneDayMetrics.spacingM)
                .padding(.vertical, OneDayMetrics.spacingS)
                .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.spacingL))
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(DesignTokens.pageText)
            .accessibilityAddTraits(.isHeader)
    }

    private func hostShortcut(_ title: LocalizedStringKey, symbol: String) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Image(systemName: symbol)
                .frame(width: OneDayMetrics.spacingL)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline)
            Spacer(minLength: OneDayMetrics.spacingS)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.pageHint)
                .accessibilityHidden(true)
        }
        .foregroundStyle(DesignTokens.pageText)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
        .contentShape(Rectangle())
    }
}

private struct ComputerStatusLine: View {
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingXS) {
            StatusDot(color: tint)
            Text(text)
                .foregroundStyle(DesignTokens.settingsHint)
        }
        .font(.subheadline)
    }
}

private struct ComputerSummaryRow: View {
    let connection: ComputerConnection
    let isHub: Bool
    var prominent = false

    private var iconName: String {
        switch connection.provider {
        case "simular_box": return "desktopcomputer"
        case "reverse_node": return "point.3.connected.trianglepath.dotted"
        default: return connection.meta?.osType == "windows" ? "pc" : "terminal"
        }
    }

    var body: some View {
        let status = ConnectionStatusWording.evaluate(connection)
        let kind = HubActiveComputer.isSSH(connection) ? L10n.string("SSH 主机") : L10n.string(connection.providerWording)
        let name = connection.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name.isEmpty || (connection.provider == "simular_box" && name == connection.providerWording)
            ? kind : name
        HStack(alignment: .top, spacing: OneDayMetrics.spacingSM) {
            SettingsRowIcon(symbol: iconName)

            VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                Text(title)
                    .font(prominent ? .title2.weight(.semibold) : .rowTitleL)
                    .foregroundStyle(DesignTokens.settingsText)
                if title != kind {
                    Text(kind)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.settingsHint)
                }
                ComputerStatusLine(
                    text: isHub ? L10n.format("%@ · 当前中枢", L10n.string(status.text)) : L10n.string(status.text),
                    tint: status.tone == .ok ? DesignTokens.successText
                        : status.tone == .bad ? DesignTokens.danger
                        : status.tone == .pending ? DesignTokens.warningText : DesignTokens.settingsHint
                )
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: OneDayMetrics.settingsRowHeight, alignment: .leading)
        .padding(.vertical, OneDayMetrics.spacingS)
    }
}

/// 云电脑 / 远程主机详情页
struct CloudComputerDetailView: View {
    var store: ConnectionsStore
    let connectionID: String
    var onOpenTakeover: ((CloudComputerTarget) -> Void)? = nil

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    private var hubComputerID: String { store.selectedID }
    @State private var pendingChoice: String?
    @State private var showCredentialForm = false
    @State private var pendingDisconnect = false
    @State private var pendingDelete = false
    @State private var copiedCommand = false
    /// 接管取数（盒子桥）：连接记录本身没有桌面地址，
    /// 预览和接管使用当前实例 Box 返回的桌面地址。
    @State private var boxStore = BoxBridgeStore()
    @State private var openingTakeover = false
    @State private var verifying = false

    private var connection: ComputerConnection? {
        store.connections.first { $0.id == connectionID }
    }

    private var busy: Bool {
        store.isLoading || store.isWriting || verifying || openingTakeover
    }

    var body: some View {
        List {
            if let connection {
                let managed = HubActiveComputer.supportsDesktopTakeover(connection)
                let ssh = HubActiveComputer.isSSH(connection)
                let isHub = hubComputerID == connectionID
                let configured = connection.configured == true
                Section {
                    ComputerSummaryRow(connection: connection, isHub: isHub, prominent: true)
                }
                .listRowBackground(DesignTokens.settingsSurface)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

                if managed && configured {
                    Section {
                        desktopPreviewCard(connection: connection)
                        if let onOpenTakeover {
                            Button {
                                Task { await openTakeover(connection: connection, onOpenTakeover: onOpenTakeover) }
                            } label: {
                                Label("打开桌面", systemImage: "display")
                            }
                            .primaryAction(isLoading: openingTakeover, compact: true)
                            .disabled(busy || boxStore.hubState == .loading)
                        }
                    } header: {
                        SettingsSectionHeader("实时桌面预览")
                    }
                    .listRowBackground(DesignTokens.settingsSurface)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }

                if !configured {
                    credentialSection(connection)
                }

                if isHub || (configured && (managed || ssh)) {
                    connectionActions(connection)
                }

                if let notice = store.notice ?? connection.lastVerify?.detail {
                    Text(L10n.string(notice))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.pageHint)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if let meta = connection.meta {
                    Section {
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
                    } header: {
                        SettingsSectionHeader("连接信息")
                    }
                    .foregroundStyle(DesignTokens.settingsText, DesignTokens.settingsHint)
                    .listRowBackground(DesignTokens.settingsSurface)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }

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
                                .foregroundStyle(DesignTokens.settingsText)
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
                                    L10n.string(copiedCommand ? "已复制配对命令" : "复制一键配对命令"),
                                    systemImage: copiedCommand ? "checkmark" : "doc.on.doc"
                                )
                            }
                            .primaryAction(isLoading: false, compact: true)
                        }
                    } header: {
                        SettingsSectionHeader("内网穿透配对命令")
                    } footer: {
                        Text("在 NAT / 内网电脑终端运行。命令已写入你当前连接的 Hermes 地址；目标机须能访问该地址。")
                            .foregroundStyle(DesignTokens.pageHint)
                    }
                    .listRowBackground(DesignTokens.settingsSurface)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                }

                if configured {
                    credentialSection(connection)
                }

                Section {
                    // A failed verification can still leave a key on the server.
                    if managed || ssh {
                        Button("断开这台主机", role: .destructive) {
                            pendingDisconnect = true
                        }
                        .disabled(busy)
                    }
                    if !managed {
                        Button("删除这台主机", role: .destructive) {
                            pendingDelete = true
                        }
                        .disabled(busy)
                    }
                } footer: {
                    if managed || ssh {
                        Text(L10n.string(managed
                            ? "断开会清除本服务端保存的密钥；厂商侧密钥请到厂商控制台吊销。"
                            : "断开或删除会清除有天托管的 SSH 密钥。旧版保存的文件或密码请在 Hermes 中自行核对并清理。"))
                            .foregroundStyle(DesignTokens.pageHint)
                    }
                }
                .listRowBackground(DesignTokens.settingsSurface)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else {
                Section {
                    Text("这台主机的记录已经不在了。")
                        .foregroundStyle(DesignTokens.settingsHint)
                }
                .listRowBackground(DesignTokens.settingsSurface)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }
        .settingsListLayout()
        .navigationTitle("主机详情")
        .modifier(ComputerSelectionConfirmation(store: store, pendingID: $pendingChoice))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: connection) {
            // Replacing credentials can change the desktop without changing
            // the inventory ID. Never show the previous binding's screenshot.
            boxStore = BoxBridgeStore()
            guard let connection, HubActiveComputer.supportsDesktopTakeover(connection),
                  connection.configured == true else { return }
            await refreshDesktop()
        }
        .onChange(of: ConnectionsStore.account(appState)) { _, _ in
            showCredentialForm = false
            boxStore = BoxBridgeStore()
            dismiss()
        }
        .sheet(isPresented: $showCredentialForm) {
            if let connection {
                NavigationStack {
                    CredentialFormView(store: store, connection: connection, onVerified: {
                        showCredentialForm = false
                    })
                    .navigationTitle("凭据与密钥")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showCredentialForm = false }
                        }
                    }
                }
            }
        }
        .confirmAlert(
            isPresented: $pendingDisconnect,
            title: "断开这台主机？",
            message: connection?.provider == "simular_box"
                ? "将解除当前档案的托管云电脑绑定，并清除已保存的密钥。"
                : "将解除当前档案的绑定并清除相应密钥。若已选用 SSH 主机，将恢复本地终端。",
            actionTitle: "断开"
        ) {
            Task { await store.disconnect(id: connectionID, appState: appState) }
        }
        .confirmAlert(
            isPresented: $pendingDelete,
            title: "删除这台主机？",
            message: "将删除主机记录及有天托管的密钥。若已选用此电脑，整个档案将恢复本地终端。",
            actionTitle: "删除"
        ) {
            Task {
                if await store.deleteComputer(id: connectionID, appState: appState) {
                    dismiss()
                }
            }
        }
    }

    private func connectionActions(_ connection: ComputerConnection) -> some View {
        let managed = HubActiveComputer.supportsDesktopTakeover(connection)
        let isHub = hubComputerID == connection.id
        return Section {
            Button {
                Haptics.selection()
                pendingChoice = isHub ? HubActiveComputer.nativeHostID : connection.id
            } label: {
                Label(
                    L10n.string(isHub ? "切回 Hermes 宿主机" : "设为中枢电脑"),
                    systemImage: isHub ? "desktopcomputer" : "checkmark.circle"
                )
                .foregroundStyle(DesignTokens.settingsText)
                .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget)
            }
            .buttonStyle(.odPressable)
            .disabled(busy)

            if connection.configured == true, managed || HubActiveComputer.isSSH(connection) {
                Button {
                    guard !busy else { return }
                    verifying = true
                    Task {
                        defer { verifying = false }
                        await store.verify(id: connection.id, appState: appState)
                    }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        if verifying {
                            ProgressView().tint(DesignTokens.settingsText).accessibilityHidden(true)
                        }
                        Text(L10n.string(verifying ? "正在验证…" : managed ? "测试连接" : "核对 SSH 配置"))
                    }
                    .foregroundStyle(DesignTokens.settingsText)
                    .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget)
                }
                .buttonStyle(.odPressable)
                .disabled(busy)
            }
        } header: {
            SettingsSectionHeader("连接操作")
        }
        .listRowBackground(DesignTokens.settingsSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func credentialSection(_ connection: ComputerConnection) -> some View {
        let ssh = HubActiveComputer.isSSH(connection)
        let configured = connection.configured == true
        return Section {
            if ssh && hubComputerID == connection.id {
                Text("请先切回 Hermes 宿主机，再更换 SSH 密钥。")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.settingsHint)
            } else if ssh || HubActiveComputer.supportsDesktopTakeover(connection) {
                if configured {
                    Button(action: editCredentials) {
                        HStack {
                            Text("更换凭据").foregroundStyle(DesignTokens.settingsText)
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(DesignTokens.settingsHint)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.odPressable)
                    .disabled(busy)
                } else {
                    Button("配置凭据", action: editCredentials)
                        .primaryAction(isLoading: false, compact: true)
                        .disabled(busy)
                }
            } else {
                Text("请通过 Tailscale 和 SSH 重新添加这台内网电脑。")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.settingsHint)
            }
        } header: {
            SettingsSectionHeader("凭据与密钥")
        } footer: {
            if let note = connection.note, !note.isEmpty {
                Text(L10n.string(note)).foregroundStyle(DesignTokens.pageHint)
            }
        }
        .listRowBackground(DesignTokens.settingsSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func editCredentials() {
        store.resetCredentialPhase()
        showCredentialForm = true
    }

    private func refreshDesktop(wakeIfNeeded: Bool = false) async {
        let preview = boxStore
        await preview.refreshStatus(appState: appState)
        guard !Task.isCancelled, preview === boxStore,
              let status = preview.status, status.isRunning || wakeIfNeeded else { return }
        await preview.refreshScreenshot(appState: appState)
    }

    private var desktopStatusText: String {
        if boxStore.hubState == .bridgeUnavailable {
            return L10n.string("密钥验证失败，请重新配置凭据。")
        }
        return L10n.string(boxStore.status?.stateText ?? boxStore.hubState.statusLine)
    }

    @ViewBuilder
    private func desktopPreviewCard(connection: ComputerConnection) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            if boxStore.status != nil, let shot = boxStore.screenshot,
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
                        if onOpenTakeover != nil {
                            Label("全屏接管", systemImage: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(DesignTokens.onMedia)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(DesignTokens.scrimBlack.opacity(0.72), in: Capsule())
                                .padding(8)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(onOpenTakeover == nil || busy)
            } else {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    Image(systemName: "desktopcomputer")
                        .font(DesignTokens.sectionTitle.weight(.medium))
                        .foregroundStyle(DesignTokens.accent)
                        .frame(width: 40, height: 40)
                        .background(DesignTokens.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusThumb, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(desktopStatusText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DesignTokens.settingsText)
                        if let status = boxStore.status {
                            Text(status.pageTitleText)
                                .font(.caption)
                                .foregroundStyle(DesignTokens.settingsHint)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if boxStore.screenshotLoading || boxStore.hubState == .loading {
                        ProgressView().tint(DesignTokens.settingsText)
                    } else {
                        let wake = boxStore.status?.isRunning == false
                        Button {
                            Task { await refreshDesktop(wakeIfNeeded: wake) }
                        } label: {
                            Text(L10n.string(wake ? "唤醒并获取画面" : "刷新画面"))
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(DesignTokens.settingsText)
                                .frame(minHeight: OneDayMetrics.minTapTarget)
                        }
                        .buttonStyle(.odPressable)
                        .disabled(busy)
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
        connection: ComputerConnection,
        onOpenTakeover: (CloudComputerTarget) -> Void
    ) async {
        guard !busy, let account = ConnectionsStore.account(appState) else { return }
        openingTakeover = true
        defer { openingTakeover = false }
        let preview = boxStore
        await preview.refreshStatus(appState: appState)
        guard !Task.isCancelled, preview === boxStore, account == ConnectionsStore.account(appState),
              self.connection == connection else { return }
        switch preview.hubState {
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
                "密钥验证失败，请重新配置凭据。"
            )
        case .failed, .loading:
            store.notice = L10n.string("云电脑状态没读出来，请稍后再试。")
        }
    }

    private func authLabel(_ auth: String) -> String {
        switch auth {
        case "ssh_key": return L10n.string("SSH 密钥")
        case "password": return L10n.string("密码")
        case "reverse_token": return L10n.string("反向节点令牌")
        default: return auth
        }
    }
}

/// Both adding and editing a computer use the same margins, surfaces and scrolling.
private struct ComputerFormPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingL) { content() }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.vertical, OneDayMetrics.spacingL)
                .frame(maxWidth: .infinity)
        }
        .background(DesignTokens.pageBackground)
        .foregroundStyle(DesignTokens.pageText)
        .tint(DesignTokens.accent)
        .scrollDismissesKeyboard(.interactively)
    }
}

private extension View {
    func computerFormSurface() -> some View {
        foregroundStyle(DesignTokens.settingsText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.settingsGroupCorner))
    }
}

/// A hosted desktop needs only its API key. SSH setup is shared by public and private hosts.
struct CredentialFormView: View {
    var store: ConnectionsStore
    let connection: ComputerConnection
    var onSkip: (() -> Void)? = nil
    var onVerified: () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var apiKey = ""
    @State private var osType = "linux"
    @State private var host = ""
    @State private var portText = "22"
    @State private var username = "root"
    @State private var privateKey = ""
    @State private var confirmRegenerate = false
    @State private var keygenReceipt: SSHKeygenReceipt?
    @State private var generatingKey = false
    @State private var copiedKeyCmd = false

    private var isVPS: Bool { connection.provider == "vps_ssh" || connection.provider == "vps_agent" }
    private var isBusy: Bool { generatingKey || store.credentialPhase.isBusy || store.isWriting }

    var body: some View {
        ComputerFormPage {
            header
            if connection.provider == "reverse_node" {
                Text("请通过 Tailscale 和 SSH 重新添加这台内网电脑。")
            } else {
                if isVPS {
                    sshFields
                    sshKeys
                } else {
                    ServerSecretFieldRow(
                        label: "API 密钥", text: $apiKey, placeholder: "输入密钥",
                        fieldIdentifier: "cloud.add.apiKey"
                    )
                    .computerFormSurface()
                    .disabled(isBusy)
                }
                actions
            }
        }
        .task { prefillFromMeta() }
        .onDisappear { privateKey = ""; apiKey = "" }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingSM) {
            Image(systemName: isVPS ? "terminal" : "desktopcomputer")
                .font(.title3.weight(.medium))
                .foregroundStyle(DesignTokens.settingsText)
                .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget)
                .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                Text(isVPS || connection.provider == "reverse_node" ? connection.name : L10n.string("托管云电脑"))
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if connection.configured == true {
                    Text("凭据已保存。提交新值将替换原凭据。")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.formHint)
                } else if connection.provider == "simular_box" {
                    Text("输入 Simular Box 的 API 密钥，保存时会自动测试连接。")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.formHint)
                } else if isVPS {
                    Text("填写 SSH 登录信息，并在目标电脑上授权公钥。")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.formHint)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sshFields: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("系统类型", selection: $osType) {
                Text("Linux").tag("linux")
                Text("Windows").tag("windows")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, OneDayMetrics.spacingM)
            .padding(.top, OneDayMetrics.spacingM)
            .onChange(of: osType) { _, newOS in
                if newOS == "windows", username == "root" { username = "Administrator" }
                if newOS == "linux", username == "Administrator" { username = "root" }
            }
            FieldRow(label: L10n.string("主机地址")) {
                TextField("example.com", text: $host)
                    .keyboardType(.URL)
                    .accessibilityLabel("主机地址")
                    .accessibilityIdentifier("cloud.add.host")
            }
            Divider().padding(.horizontal, OneDayMetrics.spacingM)
            FieldRow(label: L10n.string("用户名")) {
                TextField(verbatimUsername, text: $username).accessibilityLabel("用户名")
            }
            Divider().padding(.horizontal, OneDayMetrics.spacingM)
            FieldRow(label: L10n.string("SSH 端口")) {
                TextField("22", text: $portText)
                    .keyboardType(.numberPad)
                    .accessibilityLabel("SSH 端口")
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .computerFormSurface()
        .disabled(isBusy)
    }

    private var verbatimUsername: String { osType == "windows" ? "Administrator" : "root" }

    private var sshKeys: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
            Text("SSH 密钥").font(.headline).accessibilityAddTraits(.isHeader)
            if osType == "windows" {
                Text("请先在目标电脑上开启 OpenSSH Server。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.formHint)
            }
            Button {
                if keygenReceipt != nil || connection.meta?.publicKey != nil {
                    confirmRegenerate = true
                } else {
                    Task { await generateKeypair() }
                }
            } label: {
                HStack(spacing: OneDayMetrics.spacingS) {
                    if generatingKey { ProgressView() } else { Image(systemName: "key") }
                    Text(L10n.string(keygenReceipt == nil && connection.meta?.publicKey == nil
                        ? "生成 Ed25519 密钥对" : "重新生成密钥对"))
                        .multilineTextAlignment(.center)
                }
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget)
            }
            .buttonStyle(.bordered)
            .disabled(isBusy)
            .confirmationDialog("替换现有 SSH 密钥？", isPresented: $confirmRegenerate, titleVisibility: .visible) {
                Button("重新生成", role: .destructive) { Task { await generateKeypair() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("原密钥会立即失效，你需要在目标电脑重新安装公钥。")
            }

            if let receipt = keygenReceipt {
                Text(L10n.string(osType == "windows" ? "请将下面的公钥加入目标 Windows 用户的 OpenSSH 授权列表。" : "在目标电脑上使用登录账号执行下方命令以安装公钥。"))
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.formHint)
                let value = osType == "windows" ? receipt.publicKey : receipt.installCommand
                Text(value)
                    .font(DesignTokens.codeCaption)
                    .padding(OneDayMetrics.spacingSM)
                    .computerFormSurface()
                    .textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = value
                    Haptics.success()
                    copiedKeyCmd = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedKeyCmd = false
                    }
                } label: {
                    Label(L10n.string(copiedKeyCmd ? "已复制" : (osType == "windows" ? "复制公钥" : "复制公钥写入命令")),
                          systemImage: copiedKeyCmd ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
            } else if let saved = connection.meta?.publicKey {
                Text("已保管 SSH 密钥，可复制公钥到目标电脑。").font(.footnote)
                Text(saved).font(DesignTokens.codeCaption).textSelection(.enabled)
            }

            Text("也可粘贴已有的无口令 SSH 私钥。仅在信任当前 Hermes 服务器和网络时使用。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.formHint)
            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: OneDayMetrics.spacingS))
                : AnyLayout(HStackLayout(spacing: OneDayMetrics.spacingS))
            layout {
                PasteButton(payloadType: String.self) { values in
                    privateKey = values.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
                if !privateKey.isEmpty {
                    Text("已粘贴私钥")
                    Button("清除") { privateKey = "" }.buttonStyle(.borderless)
                }
            }
            .disabled(isBusy)
        }
    }

    private var actions: some View {
        VStack(spacing: OneDayMetrics.spacingS) {
            switch store.credentialPhase {
            case .verified(let detail):
                SettingsInlineBanner(symbol: "checkmark.circle", message: detail, tone: .healthy)
            case .failed(let detail):
                SettingsInlineBanner(symbol: "exclamationmark.circle", message: detail, tone: .error)
            case .idle:
                if let note = store.notice, !generatingKey {
                    Text(note).font(.footnote).foregroundStyle(DesignTokens.formHint)
                }
            case .submitting:
                EmptyView()
            }
            SettingsPrimaryCapsuleButton(
                title: L10n.string(isVPS ? "保存 SSH 配置" : "保存并测试连接"),
                isLoading: store.credentialPhase.isBusy,
                isDisabled: isBusy || !inputReady
            ) {
                Task { await submit() }
            }
            .accessibilityIdentifier("cloud.add.save")
            if let onSkip {
                Button("稍后再填", action: onSkip)
                    .buttonStyle(.plain)
                    .font(.body.weight(.medium))
                    .foregroundStyle(DesignTokens.linkText(on: DesignTokens.pageBackground))
                    .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget)
                    .disabled(isBusy)
            }
            Text("密钥保存在当前 Hermes 档案。请勿在对话、记忆或工作区中粘贴密钥。")
                .font(.footnote)
                .foregroundStyle(DesignTokens.formHint)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, OneDayMetrics.spacingS)
        }
    }

    private func prefillFromMeta() {
        if let meta = connection.meta {
            if let h = meta.host, host.isEmpty { host = h }
            if let p = meta.port { portText = "\(p)" }
            if let u = meta.username, !u.isEmpty { username = u }
            if let os = meta.osType, !os.isEmpty { osType = os }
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
            guard let parsedPort, HubActiveComputer.validTarget(
                host: host.trimmingCharacters(in: .whitespaces), port: parsedPort,
                user: username.trimmingCharacters(in: .whitespaces)
            ) else { return false }
            return !privateKey.isEmpty || keygenReceipt != nil || connection.meta?.publicKey != nil
        }
        return apiKey.trimmingCharacters(in: .whitespacesAndNewlines).count >= 10
    }

    private func generateKeypair() async {
        generatingKey = true
        store.resetCredentialPhase()
        defer { generatingKey = false }
        if let receipt = await store.generateSSHKeypair(id: connection.id, appState: appState) {
            privateKey = ""
            keygenReceipt = receipt
            Haptics.success()
        }
    }

    private func submit() async {
        guard !isBusy, inputReady, !appState.isDemo else { return }
        var body: [String: JSONValue]
        if isVPS {
            guard let parsedPort else { return }
            body = ConnectionPayloads.vpsHostCredential(
                host: host.trimmingCharacters(in: .whitespaces), port: parsedPort,
                username: username.trimmingCharacters(in: .whitespaces), osType: osType,
                authType: "ssh_key", privateKey: privateKey
            )
            if let expected = keygenReceipt?.publicKey ?? connection.meta?.publicKey {
                body["expectedPublicKey"] = .string(expected)
            }
        } else {
            body = ConnectionPayloads.simularCredential(
                apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                mcpUrl: ComputerConnectionsClient.defaultSimularMCPURL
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

/// Choose the connection method before asking for the matching credentials.
struct AddComputerView: View {
    var store: ConnectionsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState
    @State private var provider = "simular_box"
    @State private var name = ""
    @State private var created: ComputerConnection?
    @State private var isCreating = false
    @State private var problem: String?

    private var hosted: Bool { provider == "simular_box" }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Group {
                if let created {
                    CredentialFormView(store: store, connection: created, onSkip: { dismiss() }) {
                        dismiss()
                    }
                } else {
                    providerPage
                }
            }
            .navigationTitle(created == nil ? L10n.string("添加远程主机") : L10n.string("配置凭据"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string(created == nil ? "取消" : "关闭")) { dismiss() }
                        .disabled(isCreating || store.isWriting)
                }
            }
        }
        .interactiveDismissDisabled(isCreating || store.isWriting)
        .fullscreenPopBridge()
    }

    private var providerPage: some View {
        ComputerFormPage {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
                Text("接入方式").font(.headline).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    providerRow(value: "simular_box", symbol: "desktopcomputer",
                                title: "托管云电脑", detail: "通过 Simular Box 使用图形桌面和浏览器。")
                    Divider()
                    providerRow(value: "vps_ssh", symbol: "terminal",
                                title: "SSH 主机", detail: "连接可通过 SSH 访问的 Linux 或 Windows 主机。")
                    Divider()
                    providerRow(value: "reverse_node", symbol: "network",
                                title: "内网电脑", detail: "通过 Tailscale 和 SSH 连接内网电脑。")
                }
                .padding(.horizontal, OneDayMetrics.spacingM)
                .computerFormSurface()
            }
            .disabled(isCreating)
            if !hosted {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
                    FieldRow(label: L10n.string("主机名称")) {
                        TextField(L10n.string(provider == "reverse_node" ? "例如，家里的电脑" : "例如，工作服务器"), text: $name)
                            .accessibilityLabel("主机名称")
                            .accessibilityIdentifier("cloud.add.name")
                            .autocorrectionDisabled()
                    }
                    .computerFormSurface()
                    .disabled(isCreating)
                    if provider == "reverse_node" {
                        Text("在两台电脑上登录同一 Tailscale 网络。开启目标电脑的 SSH 服务，下一步填写它的 100.x 地址。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.formHint)
                    }
                }
            }
            if let problem {
                SettingsInlineBanner(symbol: "exclamationmark.circle", message: problem, tone: .error)
            }
            SettingsPrimaryCapsuleButton(
                title: L10n.string("继续"), isLoading: isCreating,
                isDisabled: store.isWriting || store.isLoading || (!hosted && trimmedName.isEmpty)
            ) {
                Task { await create() }
            }
            .accessibilityIdentifier("cloud.add.next")
        }
    }

    private func providerRow(
        value: String, symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey
    ) -> some View {
        Button {
            if provider != value { Haptics.selection() }
            provider = value
            problem = nil
        } label: {
            HStack(spacing: OneDayMetrics.spacingSM) {
                Image(systemName: symbol)
                    .font(.title3)
                    .frame(width: OneDayMetrics.settingsIconColumnWidth)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                    Text(title).font(.body.weight(.medium))
                    Text(detail).font(.footnote).foregroundStyle(DesignTokens.formFieldHint)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: provider == value ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(provider == value ? DesignTokens.accent : DesignTokens.formFieldHint)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(DesignTokens.settingsText)
            .padding(.vertical, OneDayMetrics.spacingM)
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
        .accessibilityAddTraits(provider == value ? .isSelected : [])
    }

    private func create() async {
        guard !isCreating, hosted || !trimmedName.isEmpty else { return }
        store.resetCredentialPhase()
        problem = nil
        #if DEBUG
        if appState.isDemo, ProcessInfo.processInfo.arguments.contains("-odCloudFormFixture") {
            created = ComputerConnection(
                id: hosted ? "box" : "vps_ssh-demo", kind: "cloud_computer", provider: hosted ? "simular_box" : "vps_ssh",
                name: hosted ? L10n.string("托管云电脑") : trimmedName,
                configured: false, lastVerify: nil, effective: nil, note: nil
            )
            return
        }
        #endif
        guard !appState.isDemo else { problem = L10n.string("请先连接 Hermes。"); return }
        // Each profile already owns exactly one Simular Box record.
        if hosted {
            created = store.cloudComputers.first { $0.provider == "simular_box" }
            if created == nil { problem = store.loadError ?? L10n.string("请等待电脑列表刷新后再试。") }
            return
        }
        isCreating = true
        defer { isCreating = false }
        created = await store.createComputer(provider: provider, name: trimmedName, appState: appState)
        if created == nil { problem = store.notice ?? L10n.string("这台电脑没能加上，请稍后再试。") }
    }
}
