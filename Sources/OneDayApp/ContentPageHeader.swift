import OneDayCore
import OneDayDesign
import SwiftUI

/// Primary navigation shared by the five tabs. The centered identity has its own
/// layout column so changing a trailing action never shifts the avatar.
struct MainTabHeader<Identity: View, Trailing: View>: View {
    @Environment(AppState.self) private var appState
    var onControlsHeightChange: ((CGFloat) -> Void)? = nil
    @ViewBuilder var identity: Identity
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ZStack(alignment: .top) {
            identity
            HStack(alignment: .top, spacing: 0) {
                PageHeaderCircleButton(
                    symbol: "line.3.horizontal",
                    label: appState.hasUnreadSideChats ? "会话列表，有未读回复" : "会话列表",
                    showUnreadDot: appState.hasUnreadSideChats
                ) {
                    appState.router.drawerPresented = true
                }
                .accessibilityIdentifier("drawer.open")
                Spacer(minLength: OneDayMetrics.spacingS)
                trailing
            }
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .onGeometryChange(for: CGFloat.self) { proxy in
                OneDayMetrics.spacingS + proxy.size.height
            } action: { _, height in
                onControlsHeightChange?(height)
            }
        }
        .padding(.vertical, OneDayMetrics.spacingS)
    }
}

struct ContentPageHeader<Trailing: View>: View {
    @Environment(AppState.self) private var appState
    @Namespace private var hubZoomNamespace
    let title: LocalizedStringKey
    @Binding var showHub: Bool
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MainTabHeader {
                HubIdentityCapsule(
                    displayName: appState.agentDisplayName,
                    avatar: appState.agentAvatarImage,
                    characterPresetID: appState.agentCharacterPresetID,
                    avatarRevision: appState.agentProfileStore.revision,
                    pendingActionCount: appState.hubPendingActionCount,
                    liveActivityPhrase: appState.capsuleActivityPhrase,
                    hubZoomNamespace: hubZoomNamespace,
                    onOpenHub: { showHub = true }
                )
            } trailing: {
                trailing
            }
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(DesignTokens.primaryText)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.bottom, OneDayMetrics.spacingXS)
        }
        .hubCover(isPresented: $showHub, namespace: hubZoomNamespace) { AgentHubView() }
    }
}

/// A header action's glyph and tap target, with the background supplied by its host.
struct PageHeaderActionGlyph: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: HeaderButtonSpec.glyphPointSize, weight: .regular))
            .foregroundStyle(DesignTokens.primaryText)
            .frame(width: HeaderButtonSpec.diameter, height: HeaderButtonSpec.diameter)
            .contentShape(Rectangle())
    }
}

/// 页头圆盘视觉（单源）：系统玻璃盘＋字形＋命中域
/// （与聊天顶栏侧栏按钮共用 HeaderButtonSpec）
struct PageHeaderCircleGlyph: View {
    let symbol: String
    var showUnreadDot: Bool = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            PageHeaderActionGlyph(symbol: symbol)
                .glassEffect(.regular, in: Circle())
            if showUnreadDot {
                Circle()
                    .fill(DesignTokens.accent)
                    .frame(width: 8, height: 8)
                    .overlay {
                        Circle()
                            .stroke(DesignTokens.pageBackground, lineWidth: 1.5)
                    }
                    .offset(x: -1, y: 1)
                    .accessibilityHidden(true)
            }
        }
        .frame(
            width: OneDayMetrics.minTapTarget,
            height: OneDayMetrics.minTapTarget
        )
        .contentShape(Rectangle())
    }
}

/// 页头圆钮
struct PageHeaderCircleButton: View {
    @Environment(\.locale) private var locale
    let symbol: String
    let label: String
    var showUnreadDot: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PageHeaderCircleGlyph(symbol: symbol, showUnreadDot: showUnreadDot)
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel(L10n.string(label, locale: locale))
    }
}
