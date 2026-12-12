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
            let name = target?.name ?? "Hermes 宿主机"
            if let target, HubActiveComputer.isSSH(target), let meta = target.meta {
                Text("设为「\(name)」将修改整个 Hermes 档案的终端配置，其他会话也可能受影响。请核对 \(meta.username ?? "")@\(meta.host ?? "")，端口 \(meta.port ?? 22)。已有会话可能需要重新打开。")
            } else {
                Text("切换至「\(name)」。如果正在使用有天绑定的 SSH 主机，Hermes 将恢复本地终端。此更改影响整个档案。")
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
        List {
            SettingsHeroCard(
                symbol: "desktopcomputer",
                tint: DesignTokens.accent,
                title: "云电脑",
                subtitle: "内置 Hermes 宿主机与外部远程主机。",
                statusText: appState.phase == .connected ? "已配置 \(configuredCount) 台外部电脑" : "未连接",
                statusTone: configuredCount > 0 ? .healthy : .neutral
            )
            if let notice = store.warning ?? store.notice {
                Text(notice).font(.footnote).foregroundStyle(DesignTokens.secondaryText)
            }
            if store.isWriting { ProgressView("正在保存电脑设置…") }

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
                            text: appState.phase == .connected ? "已连接" : "未连接",
                            tone: appState.phase == .connected ? .healthy : .neutral
                        )
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
                .springSwipeActions(trailing: [
                    SpringSwipeAction("用于中枢", systemImage: "desktopcomputer", doneTitle: "待确认") {
                        Haptics.selection()
                        pendingChoice = HubActiveComputer.nativeHostID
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
                            SpringSwipeAction("用于中枢", systemImage: "desktopcomputer", doneTitle: "待确认") {
                                Haptics.selection()
                                if connection.configured == true {
                                    pendingChoice = connection.id
                                } else {
                                    store.notice = "请先在主机详情中完成配置。"
                                }
                            },
                        ])
                    }
                }
            } header: {
                SettingsSectionHeader("已登记主机")
            } footer: {
                Text("左滑选择「用于中枢」。托管云电脑支持桌面接管。SSH 供当前档案的终端工具使用。")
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

    private var configuredCount: Int {
        store.cloudComputers.filter { $0.configured == true }.count
    }

    private func computerListRow(_ connection: ComputerConnection) -> some View {
        let status = ConnectionStatusWording.evaluate(connection)
        let isHub = connection.id == hubComputerID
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

    private var connection: ComputerConnection? {
        store.connections.first { $0.id == connectionID }
    }

    private var canDelete: Bool {
        connection?.provider != "simular_box"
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
                            pendingChoice = connectionID
                        } label: {
                            Label("设为中枢电脑", systemImage: "checkmark.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(connection.configured != true || store.isWriting)
                    } else {
                        Label("已选作中枢电脑", systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(DesignTokens.successText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("切回 Hermes 宿主机") {
                            pendingChoice = HubActiveComputer.nativeHostID
                        }
                        .disabled(store.isWriting)
                    }
                    Button {
                        Task { await store.verify(id: connectionID, appState: appState) }
                    } label: {
                        Text(connection.provider == "simular_box" ? "测试连接" : "核对 SSH 配置")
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
                    LabeledContent("凭据", value: connection.configured.map { $0 ? "已配置" : "未配置" } ?? "待核对")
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
                    Text("密钥保存在当前 Hermes 档案。请勿在对话、记忆或工作区中粘贴密钥。")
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
                        : "断开或删除会清除有天托管的 SSH 密钥。旧版保存的文件或密码请在 Hermes 中自行核对并清理。")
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
        .modifier(ComputerSelectionConfirmation(store: store, pendingID: $pendingChoice))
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
        .sheet(isPresented: $showCredentialForm) {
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
                            Text("密钥保存在当前 Hermes 档案。请勿在对话、记忆或工作区中粘贴密钥。")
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
            message: "将解除当前档案的绑定并清除相应密钥。若已选用 SSH 主机，将恢复本地终端。",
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

    @ViewBuilder
    private func desktopPreviewCard(connection: ComputerConnection) -> some View {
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
        connection: ComputerConnection,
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
    let connection: ComputerConnection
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
    @State private var privateKey = ""
    @State private var confirmRegenerate = false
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
                        Text("已保存凭据（••••••••）")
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
                Text("请通过 Tailscale 和 SSH 重新添加这台内网电脑。")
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

                Text("Hermes 使用 SSH 密钥认证。保存配置后，请在目标电脑授权公钥，再设为中枢电脑。")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)

                Group {
                    Button {
                        if keygenReceipt != nil || connection.meta?.publicKey != nil {
                            confirmRegenerate = true
                        } else {
                            Task { await generateKeypair() }
                        }
                    } label: {
                        HStack {
                            Image(systemName: "key.fill")
                            Text(keygenReceipt == nil ? "一键生成 Ed25519 密钥对（推荐）" : "重新生成密钥对")
                            Spacer()
                            if generatingKey { ProgressView() }
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(generatingKey || store.isWriting)
                    .confirmationDialog("替换现有 SSH 密钥？", isPresented: $confirmRegenerate, titleVisibility: .visible) {
                        Button("重新生成", role: .destructive) { Task { await generateKeypair() } }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("原密钥会立即失效，你需要在目标电脑重新安装公钥。")
                    }

                    if let receipt = keygenReceipt {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(osType == "windows" ? "请将下面的公钥加入目标 Windows 用户的 OpenSSH 授权列表。" : "在目标电脑上使用登录账号执行下方命令以安装公钥。")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                            Text(osType == "windows" ? receipt.publicKey : receipt.installCommand)
                                .font(DesignTokens.codeCaption2)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(DesignTokens.fieldFill, in: RoundedRectangle(cornerRadius: 8))
                                .textSelection(.enabled)
                            Button {
                                UIPasteboard.general.string = osType == "windows" ? receipt.publicKey : receipt.installCommand
                                Haptics.success()
                                copiedKeyCmd = true
                                Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    copiedKeyCmd = false
                                }
                            } label: {
                                Label(copiedKeyCmd ? "已复制" : (osType == "windows" ? "复制公钥" : "复制公钥写入命令"), systemImage: copiedKeyCmd ? "checkmark" : "doc.on.doc")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    if keygenReceipt == nil, let saved = connection.meta?.publicKey {
                        Text("已保管 SSH 密钥，可复制公钥到目标电脑。")
                        Text(saved).font(DesignTokens.codeCaption).textSelection(.enabled)
                    }
                    Text("也可粘贴已有的无口令 SSH 私钥。仅在信任当前 Hermes 服务器和网络时使用。")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                    HStack {
                        PasteButton(payloadType: String.self) { values in
                            privateKey = values.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        }
                        if !privateKey.isEmpty {
                            Text("已粘贴私钥")
                            Button("清除") { privateKey = "" }.buttonStyle(.borderless)
                        }
                    }
                    if let note = store.notice, !store.credentialPhase.isBusy {
                        Text(note).font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                    }
                }

                Button {
                    Task { await submit() }
                } label: {
                    HStack {
                        Text("保存 SSH 配置")
                        Spacer()
                        if store.credentialPhase.isBusy { ProgressView() }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.odPrimary)
                .disabled(store.isWriting || generatingKey || store.credentialPhase.isBusy || !inputReady)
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
                Text(detail)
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
        .onDisappear { privateKey = ""; apiKey = "" }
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

/// 添加云电脑 / VPS / NAT 机 / 内网穿透节点向导
struct AddComputerView: View {
    var store: ConnectionsStore

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var provider = "simular_box"
    @State private var osType = "linux"
    @State private var name = ""
    @State private var created: ComputerConnection?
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
                            detail: "支持公网 IP、NAT 端口映射和 SSH 密钥认证"
                        )
                        providerRow(
                            value: "reverse_node",
                            title: "内网主机（Tailscale + SSH）",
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
                            Text("「\(created.name)」已添加，请填写连接信息。SSH 配置保存后可设为中枢电脑。")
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
