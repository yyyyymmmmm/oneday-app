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
    @AppStorage(HubActiveComputer.storageKey) private var activeComputerID = HubActiveComputer.nativeHostID

    private var computers: [CompanionConnection] {
        connectionsStore.cloudComputers
    }

    private var selectedComputer: CompanionConnection? {
        HubActiveComputer.resolve(
            preferredID: activeComputerID, from: computers
        )
    }

    private var isNativeHostSelected: Bool {
        selectedComputer == nil
    }

    private var selectedSupportsDesktop: Bool {
        guard let selectedComputer else { return true }
        return HubActiveComputer.supportsDesktopTakeover(selectedComputer)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !computers.isEmpty {
                computerPicker
            }
            panePicker
            ZStack(alignment: .top) {
                if isNativeHostSelected {
                    switch pane {
                    case .desktop:
                        NativeDisplayAndEventsView()
                    case .files:
                        WorkspaceFilesBrowserView()
                    case .terminal:
                        HostPTYTerminalView()
                    }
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
                                detail: "远程 SSH 主机请切到「终端」使用实时 PTY 终端，或切回「Hermes 宿主机」浏览工作区文件。"
                            )
                        }
                    case .terminal:
                        if selectedSupportsDesktop {
                            BoxTerminalView()
                        } else {
                            HostPTYTerminalView()
                        }
                    }
                }
            }
            .pageSelectionMotion(pane)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(selectedComputer?.id ?? HubActiveComputer.nativeHostID)
        }
        .task {
            await refreshComputersAndCredentials()
        }
        .onChange(of: activeComputerID) { _, _ in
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
                        Haptics.selection()
                        withAnimation(
                            MotionTokens.resolved(
                                MotionTokens.selectionSpring,
                                reduceMotion: reduceMotion
                            )
                        ) {
                            activeComputerID = computer.id
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(
                                    computer.isActive
                                        ? DesignTokens.success : DesignTokens.tertiaryText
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
                                        selected ? DesignTokens.secondaryText : DesignTokens.tertiaryText
                                    )
                            }
                        }
                        .foregroundStyle(selected ? DesignTokens.primaryText : DesignTokens.secondaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background {
                            if selected {
                                Capsule().fill(DesignTokens.cardSurface)
                            }
                        }
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    selected ? DesignTokens.separator : DesignTokens.separator.opacity(0.5),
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
        let online = appState.config != nil
        return Button {
            guard !selected else { return }
            Haptics.selection()
            withAnimation(
                MotionTokens.resolved(
                    MotionTokens.selectionSpring,
                    reduceMotion: reduceMotion
                )
            ) {
                activeComputerID = HubActiveComputer.nativeHostID
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(online ? DesignTokens.success : DesignTokens.tertiaryText)
                    .frame(width: 7, height: 7)
                Text("Hermes 宿主机")
                    .font(.caption.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
                Image(systemName: "display")
                    .font(.caption2)
                    .foregroundStyle(selected ? DesignTokens.secondaryText : DesignTokens.tertiaryText)
            }
            .foregroundStyle(selected ? DesignTokens.primaryText : DesignTokens.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if selected {
                    Capsule().fill(DesignTokens.cardSurface)
                }
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        selected ? DesignTokens.separator : DesignTokens.separator.opacity(0.5),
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
                        Text(item.rawValue)
                            .font(.caption.weight(selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected ? DesignTokens.primaryText : DesignTokens.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background {
                        if selected {
                            Capsule().fill(DesignTokens.cardSurface)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
                .accessibilityLabel(item.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(DesignTokens.fieldFill, in: Capsule())
        .padding(.horizontal, OneDayMetrics.hubGutter)
        .padding(.bottom, OneDayMetrics.spacingS)
    }

    private var remoteHostDesktopPlaceholder: some View {
        remoteHostCapabilityNote(
            title: "这台是远程 SSH 主机，没有实时桌面",
            detail: "可切回「Hermes 宿主机」查看原生桌面流，或切到「终端」使用实时 PTY。"
        )
    }

    private func remoteHostCapabilityNote(title: String, detail: String) -> some View {
        VStack(spacing: OneDayMetrics.spacingM) {
            Spacer(minLength: 24)
            Image(systemName: "desktopcomputer.trianglebadge.exclamationmark")
                .font(DesignTokens.largeTitleBase.weight(.light))
                .foregroundStyle(DesignTokens.tertiaryText)
            Text(title)
                .font(.headline)
                .foregroundStyle(DesignTokens.primaryText)
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, OneDayMetrics.pageGutter)
            Button {
                Haptics.selection()
                activeComputerID = HubActiveComputer.nativeHostID
                pane = .desktop
            } label: {
                Text("切回「Hermes 宿主机」")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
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
        } else {
            await connectionsStore.activateSSHHostIfNeeded(
                id: resolved.id, appState: appState
            )
        }
    }
}
