import OneDayCore
import OneDayDesign
import SwiftUI

/// 枢纽页电脑段：默认直连当前 Hermes 宿主机（原生 `/api/display/ws` 桌面流 + `/api/fs/*` 文件 + `/api/pty` 终端），
/// 同时支持一键切换「设置 → 云电脑与远程主机」中登记的托管云电脑（Simular Box）或 VPS/SSH 主机。
struct HubBrowserSection: View {
    private enum Pane: String, CaseIterable, Identifiable {
        case desktop = "桌面"
        case files = "文件"
        case terminal = "终端"
        var id: String { rawValue }

        var systemImage: String {
            switch self {
            case .desktop: return "desktopcomputer"
            case .files: return "folder"
            case .terminal: return "terminal"
            }
        }
    }

    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var pane: Pane = .desktop
    @State private var boxStore = BoxBridgeStore()
    @State private var connectionsStore = ConnectionsStore()
    @State private var pendingChoice: String?
    private var activeComputerID: String { connectionsStore.selectedID }

    private var computers: [ComputerConnection] {
        connectionsStore.cloudComputers
    }

    private var selectedComputer: ComputerConnection? {
        HubActiveComputer.resolve(
            preferredID: activeComputerID, from: computers
        )
    }

    private var isNativeHostSelected: Bool {
        HubActiveComputer.isNativeHost(activeComputerID)
    }

    private var selectedSupportsDesktop: Bool {
        guard let selectedComputer else { return true }
        return HubActiveComputer.supportsDesktopTakeover(selectedComputer)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !computers.isEmpty || !isNativeHostSelected {
                computerPicker.disabled(connectionsStore.isWriting || connectionsStore.isLoading)
            }
            if let note = connectionsStore.loadError ?? connectionsStore.warning ?? connectionsStore.notice {
                Text(note).font(.footnote).foregroundStyle(DesignTokens.pageHint).padding(.horizontal)
            }
            panePicker
            ZStack(alignment: .top) {
                if connectionsStore.isWriting || connectionsStore.isLoading {
                    ProgressView(L10n.string(connectionsStore.isWriting ? "正在切换电脑…" : "正在核对当前电脑…"))
                } else if connectionsStore.loadError != nil {
                    Button("重新读取电脑列表") { Task { await refreshComputersAndCredentials() } }
                } else if isNativeHostSelected {
                    switch pane {
                    case .desktop:
                        NativeDisplayAndEventsView()
                    case .files:
                        WorkspaceFilesBrowserView()
                    case .terminal:
                        HostPTYTerminalView()
                    }
                } else if selectedComputer?.configured != true {
                    remoteHostCapabilityNote(title: "当前电脑不可用", detail: "请在设置中检查绑定状态。")
                } else {
                    switch pane {
                    case .desktop:
                        if selectedSupportsDesktop {
                            BrowserFaceView(
                                store: boxStore,
                                managesLoop: true,
                                showsStatusCard: true
                            )
                        } else {
                            remoteHostDesktopPlaceholder
                        }
                    case .files:
                        if selectedSupportsDesktop {
                            BoxFilesView()
                        } else {
                            remoteHostCapabilityNote(
                                title: "这台主机暂不提供桌面文件浏览",
                                detail: "可在新会话中让天天使用已配置的 SSH 终端工具，或切回宿主机浏览工作区文件。"
                            )
                        }
                    case .terminal:
                        if selectedSupportsDesktop {
                            BoxTerminalView()
                        } else {
                            remoteHostCapabilityNote(title: "SSH 供终端工具使用", detail: "中枢的交互终端属于 Hermes 宿主机。如需操作远程电脑，请在新会话中让天天核对终端目标后继续。")
                        }
                    }
                }
            }
            .pageSelectionMotion(pane)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(selectedComputer?.id ?? HubActiveComputer.nativeHostID)
        }
        .modifier(ComputerSelectionConfirmation(store: connectionsStore, pendingID: $pendingChoice))
        .task(id: ConnectionsStore.account(appState)) {
            boxStore = BoxBridgeStore()
            await refreshComputersAndCredentials()
        }
        .onReceive(NotificationCenter.default.publisher(for: ConnectionsStore.changed)) { event in
            guard let source = event.object as? ConnectionsStore, source !== connectionsStore else { return }
            Task { await refreshComputersAndCredentials() }
        }
    }

    // MARK: - 当前主机选择（始终首位提供内置 Hermes 宿主机）

    private var computerPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                nativeHostChip
                ForEach(computers) { computer in
                    let selected = computer.id == selectedComputer?.id
                    Button {
                        guard !selected else { return }
                        guard computer.configured == true else {
                            connectionsStore.notice = L10n.string("请先在设置中完成这台电脑的配置。")
                            return
                        }
                        Haptics.selection()
                        pendingChoice = computer.id
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(
                                    computer.isActive
                                        ? DesignTokens.success : (selected ? DesignTokens.settingsHint : DesignTokens.pageHint)
                                )
                                .frame(width: 7, height: 7)
                            Text(computer.name.isEmpty
                                 ? computer.providerWording
                                 : computer.name)
                                .font(.caption.weight(selected ? .semibold : .medium))
                                .lineLimit(1)
                            if HubActiveComputer.supportsDesktopTakeover(computer) {
                                Image(systemName: "macwindow")
                                    .font(.caption2)
                                    .foregroundStyle(
                                        selected ? DesignTokens.settingsHint : DesignTokens.pageHint
                                    )
                            }
                        }
                        .foregroundStyle(selected ? DesignTokens.settingsText : DesignTokens.pageHint)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background {
                            if selected {
                                Capsule().fill(DesignTokens.settingsSurface)
                            }
                        }
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    selected ? DesignTokens.accent : DesignTokens.pageHint.opacity(0.35),
                                    lineWidth: 0.75
                                )
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.odPressable)
                    .accessibilityLabel(computer.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, OneDayMetrics.hubGutter)
            .padding(.bottom, OneDayMetrics.spacingXS)
        }
    }

    private var nativeHostChip: some View {
        let selected = isNativeHostSelected
        let online = appState.phase == .connected
        return Button {
            guard !selected else { return }
            Haptics.selection()
            pendingChoice = HubActiveComputer.nativeHostID
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(online ? DesignTokens.success : (selected ? DesignTokens.settingsHint : DesignTokens.pageHint))
                    .frame(width: 7, height: 7)
                Text("Hermes 宿主机")
                    .font(.caption.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
                Image(systemName: "display")
                    .font(.caption2)
                    .foregroundStyle(selected ? DesignTokens.settingsHint : DesignTokens.pageHint)
            }
            .foregroundStyle(selected ? DesignTokens.settingsText : DesignTokens.pageHint)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if selected {
                    Capsule().fill(DesignTokens.settingsSurface)
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        selected ? DesignTokens.accent : DesignTokens.pageHint.opacity(0.35),
                        lineWidth: 0.75
                    )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel("Hermes 宿主机")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var panePicker: some View {
        HStack(spacing: OneDayMetrics.spacingXS) {
            ForEach(Pane.allCases) { item in
                let selected = pane == item
                Button {
                    guard pane != item else { return }
                    Haptics.selection()
                    withAnimation(
                        MotionTokens.resolved(
                            MotionTokens.selectionSpring,
                            reduceMotion: reduceMotion
                        )
                    ) {
                        pane = item
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: item.systemImage)
                            .font(DesignTokens.meta.weight(selected ? .semibold : .regular))
                        Text(L10n.string(item.rawValue))
                            .font(.caption.weight(selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected ? DesignTokens.onAccent : DesignTokens.settingsHint)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if selected {
                            Capsule().fill(DesignTokens.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
                .accessibilityLabel(L10n.string(item.rawValue))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(DesignTokens.settingsSurface, in: Capsule())
        .padding(.horizontal, OneDayMetrics.hubGutter)
        .padding(.bottom, OneDayMetrics.spacingS)
    }

    private var remoteHostDesktopPlaceholder: some View {
        remoteHostCapabilityNote(
            title: "这台是远程 SSH 主机，没有实时桌面",
            detail: "请在新会话中使用远程 SSH 终端工具，或切回宿主机查看桌面。"
        )
    }

    private func remoteHostCapabilityNote(title: String, detail: String) -> some View {
        VStack(spacing: OneDayMetrics.spacingM) {
            Spacer(minLength: 24)
            Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                .font(DesignTokens.largeTitleBase.weight(.light))
                .foregroundStyle(DesignTokens.pageHint)
            Text(L10n.string(title))
                .font(.headline)
                .foregroundStyle(DesignTokens.pageText)
                .multilineTextAlignment(.center)
            Text(L10n.string(detail))
                .font(.footnote)
                .foregroundStyle(DesignTokens.pageHint)
                .multilineTextAlignment(.center)
                .padding(.horizontal, OneDayMetrics.pageGutter)
            Button {
                Haptics.selection()
                pendingChoice = HubActiveComputer.nativeHostID
                pane = .desktop
            } label: {
                Text("切回「Hermes 宿主机」")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(DesignTokens.accent)
            .foregroundStyle(DesignTokens.onAccent)
            .padding(.horizontal, OneDayMetrics.pageGutter)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.pageBackground)
    }

    private func refreshComputersAndCredentials() async {
        await connectionsStore.load(appState: appState)
        guard let resolved = HubActiveComputer.resolve(
            preferredID: activeComputerID, from: computers
        ) else {
            return
        }
        if HubActiveComputer.supportsDesktopTakeover(resolved) {
            await boxStore.refreshStatus(appState: appState)
        }
    }
}
