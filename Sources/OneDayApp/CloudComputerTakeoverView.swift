import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import WebKit

/// 云电脑全屏接管：实时流（厂商 WebView）＋直接操作
/// （截图／POST /act）双轨。纯原生重构误删 ComputerFaceView
/// 后本能力断档，本文件自 e3fdbc11 恢复可操作闭环。

// MARK: - 聊天页浏览器接管卡（对标 OpenBot：头 + 大预览 + 通栏接管）

private struct BoxLookup: Equatable {
    let target: CloudComputerTarget
    let account: String?
}

/// 聊天流内联云电脑实时预览卡：
/// 「浏览器 / 需要你完成」头、桌面缩略预览、底栏通栏「接管」。
struct CloudComputerChatPreviewCard: View {
    let target: CloudComputerTarget
    let onTakeover: () -> Void

    @Environment(AppState.self) private var appState
    @State private var store = BoxBridgeStore()
    @State private var previewExpanded = false
    @State private var checked: BoxLookup?

    private var lookup: BoxLookup { .init(target: target, account: ConnectionsStore.account(appState)) }
    private var matches: Bool {
        checked == lookup && lookup.account != nil && target.matchesBox(store.status)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(DesignTokens.cardSurface)
                    Image(systemName: "globe")
                        .font(DesignTokens.calloutText.weight(.semibold))
                        .foregroundStyle(DesignTokens.warning)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text("浏览器")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(DesignTokens.pageText)
                    Text(statusSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.pageHint)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button { if matches { onTakeover() } } label: {
                    Text("接管")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.pageText)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(DesignTokens.pageBackground, in: Capsule())
                }
                .buttonStyle(.odPressable)
                .disabled(!matches)
                .accessibilityLabel(L10n.string("接管云电脑"))
                Button { previewExpanded.toggle() } label: {
                    Image(systemName: previewExpanded ? "chevron.up" : "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.pageHint)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .disabled(!matches)
                .accessibilityLabel(previewExpanded ? L10n.string("收起桌面预览") : L10n.string("展开桌面预览"))
            }

            if previewExpanded && matches {
                CloudComputerPreviewPane {
                    previewPane
                }
                .task(id: lookup) {
                    let expected = lookup
                    await store.refreshStatus(appState: appState)
                    guard !Task.isCancelled, lookup == expected, matches, store.status?.isRunning == true else { return }
                    await store.refreshScreenshot(appState: appState)
                }
            }
        }
        .padding(12)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
        }
        .task(id: lookup) {
            let expected = lookup
            checked = nil
            previewExpanded = false
            if expected.account != nil { await store.refreshStatus(appState: appState) }
            guard !Task.isCancelled, lookup == expected else { return }
            checked = expected
        }
    }

    private var statusSubtitle: String {
        guard checked == lookup else { return L10n.string("正在核对云电脑…") }
        guard store.status != nil else { return L10n.string("暂时无法核实云电脑") }
        guard matches else { return L10n.string("与当前云电脑不匹配") }
        if store.status?.isRunning == false {
            return L10n.string("云电脑休眠中")
        }
        if let page = store.status?.page,
           !page.titleText.isEmpty {
            return page.titleText
        }
        return L10n.string("实时画面")
    }

    @ViewBuilder
    private var previewPane: some View {
        if let data = store.screenshot?.imageData,
           let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        } else {
            VStack(spacing: 8) {
                if store.screenshotLoading {
                    ProgressView().tint(DesignTokens.onMedia)
                } else {
                    Image(systemName: "desktopcomputer")
                        .font(DesignTokens.titleText.weight(.light))
                        .foregroundStyle(DesignTokens.onMedia.opacity(0.85))
                }
                Text(L10n.string(store.status?.isRunning == false
                    ? "休眠中 · 点接管唤醒" : "加载桌面预览…"))
                .font(.caption)
                .foregroundStyle(DesignTokens.onMedia.opacity(0.75))
            }
        }
    }
}

/// 云电脑截图和占位内容共用的预览区域。
struct CloudComputerPreviewPane<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            DesignTokens.scrimBlack
            content
        }
        .frame(height: 180)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DesignTokens.separator, lineWidth: 0.5)
        }
    }
}

// MARK: - 全屏沉浸式云电脑接管页（实时流 + 直接操作双模 + 横屏 + 交还给 AI 闭环）

struct CloudComputerTakeoverSheet: View {
    let target: CloudComputerTarget
    @State var store: BoxBridgeStore
    let onHandBackToAI: (() -> Void)?
    let onHandBackWithContext: ((String) -> Void)?

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    enum ControlMode: String, CaseIterable, Identifiable {
        case liveStream = "实时画面"
        case directControl = "直接操作"
        var id: String { rawValue }
    }

    @State private var mode: ControlMode = .liveStream
    @State private var isLandscape = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var isRightClickMode = false
    @State private var urlInput = ""
    @State private var textInput = ""
    @State private var showKeyboardBar = false
    @State private var webViewReloadToken = UUID()
    @State private var webViewLoading = false
    @State private var webViewError: String?
    @State private var handingBack = false
    @State private var clipboardFeedback: String?

    init(
        target: CloudComputerTarget,
        store: BoxBridgeStore? = nil,
        onHandBackToAI: (() -> Void)? = nil,
        onHandBackWithContext: ((String) -> Void)? = nil
    ) {
        self.target = target
        _store = State(initialValue: store ?? BoxBridgeStore())
        self.onHandBackToAI = onHandBackToAI
        self.onHandBackWithContext = onHandBackWithContext
    }

    @State private var checked: BoxLookup?
    private var lookup: BoxLookup { .init(target: target, account: ConnectionsStore.account(appState)) }
    private var matchesDesktop: Bool {
        target.matchesBox(store.status) && (store.liveStreamURL == nil || target.acceptsLiveURL(store.liveStreamURL))
    }
    private var canOperate: Bool {
        checked == lookup && lookup.account != nil && store.takeover && matchesDesktop
    }

    private var resolvedLiveURL: URL? {
        guard canOperate else { return nil }
        return target.confirmedLiveURL(status: store.status, ticket: store.liveStreamURL)
    }

    private func verifyTarget() async {
        let expected = lookup
        checked = nil
        if expected.account != nil { await store.refreshStatus(appState: appState) }
        guard !Task.isCancelled, expected == lookup else { return }
        guard expected.account != nil, target.matchesBox(store.status) else {
            checked = expected
            return
        }
        store.takeover = true
        appState.boxTakeoverActive = true
        await store.refreshLiveStreamURL(appState: appState)
        guard !Task.isCancelled, expected == lookup else { return }
        checked = expected
        guard canOperate else { return }
        if resolvedLiveURL == nil { mode = .directControl }
        if mode == .directControl { await refreshScreenshot() }
    }

    private func refreshScreenshot() async {
        guard canOperate else { return }
        await store.refreshScreenshot(appState: appState)
    }

    private func perform(_ request: BoxActRequest) async {
        guard canOperate else { return }
        await store.perform(appState: appState, request)
    }

    var body: some View {
        ZStack {
            DesignTokens.scrimBlack.ignoresSafeArea()
            if canOperate {
                VStack(spacing: 0) {
                    topHUD
                    if mode == .liveStream {
                        liveStreamSurface
                    } else {
                        directControlSurface
                    }
                }
            } else {
                VStack(spacing: 16) {
                    if checked != lookup {
                        ProgressView("正在核对云电脑…")
                    } else if store.status == nil {
                        Text("暂时无法核实云电脑，请检查连接后重试。")
                    } else {
                        Text("当前云电脑与请求不匹配，已停止接管。")
                    }
                    Button("关闭") { dismiss() }.buttonStyle(.bordered)
                }
                .padding()
                .multilineTextAlignment(.center)
                .foregroundStyle(DesignTokens.onMedia)
                .tint(DesignTokens.onMedia)
            }
        }
        // This full-screen canvas stays black in every theme. Keep system
        // controls and the status bar readable on the same surface.
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(true)
        .onChange(of: ConnectionsStore.account(appState)) { _, _ in dismiss() }
        .statusBarHidden(isLandscape)
        .onChange(of: matchesDesktop) { _, matches in
            if store.takeover && !matches {
                store.takeover = false
                appState.boxTakeoverActive = false
            }
        }
        .onDisappear {
            store.takeover = false
            appState.boxTakeoverActive = false
            if isLandscape {
                setOrientation(.portrait)
            }
        }
        .task(id: target) { await verifyTarget() }
    }

    // MARK: 实时流画布（带票据加载态、错误兜底与一键切直接操作）

    @ViewBuilder
    private var liveStreamSurface: some View {
        ZStack {
            if let url = resolvedLiveURL {
                LiveStreamWebView(
                    target: target,
                    url: url,
                    reloadToken: webViewReloadToken,
                    isLoading: $webViewLoading,
                    errorMessage: $webViewError
                )
                .ignoresSafeArea(edges: .bottom)
            } else if store.liveStreamLoading {
                VStack(spacing: 12) {
                    ProgressView().tint(DesignTokens.onMedia)
                    Text("正在连接桌面…")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.onMedia.opacity(0.8))
                }
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(DesignTokens.largeTitleBase)
                        .foregroundStyle(DesignTokens.onMedia.opacity(0.75))
                    Text(store.liveStreamError ?? L10n.string("实时桌面加载失败。"))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.onMedia.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    HStack(spacing: 12) {
                        Button("重试") {
                            Task {
                                guard canOperate else { return }
                                await store.refreshLiveStreamURL(appState: appState)
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(DesignTokens.onMedia)
                        Button("直接操作") {
                            mode = .directControl
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(DesignTokens.accent)
                        .foregroundStyle(DesignTokens.onAccent)
                    }
                }
            }

            if webViewLoading {
                VStack {
                    HStack(spacing: 6) {
                        ProgressView().tint(DesignTokens.onMedia).controlSize(.small)
                        Text("正在加载实时画面…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.onMedia)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(DesignTokens.scrimBlack.opacity(0.72), in: Capsule())
                    .padding(.top, 12)
                    Spacer()
                }
            }

            if let webViewError {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: "wifi.exclamationmark")
                            .foregroundStyle(DesignTokens.warning)
                        Text(webViewError)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.onMedia)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("直接操作") {
                            self.webViewError = nil
                            mode = .directControl
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.onAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(DesignTokens.accent, in: Capsule())
                    }
                    .padding(12)
                    .background(DesignTokens.scrimBlack.opacity(0.88), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
                }
            }
        }
    }

    // MARK: 顶部悬浮控制栏

    private var topHUD: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(DesignTokens.listRowDetail.weight(.semibold))
                    .foregroundStyle(DesignTokens.onMedia)
                    .frame(width: 32, height: 32)
                    .background(DesignTokens.highlightWhite.opacity(0.16), in: Circle())
            }
            .accessibilityLabel("关闭")

            Picker("控制模式", selection: $mode) {
                ForEach(ControlMode.allCases) { m in
                    Text(L10n.string(m.rawValue)).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 180)
            .onChange(of: mode) { _, newMode in
                if newMode == .directControl {
                    Task { await refreshScreenshot() }
                }
            }

            Spacer(minLength: 4)

            if mode == .liveStream {
                Button {
                    webViewError = nil
                    Task {
                        guard canOperate else { return }
                        await store.refreshLiveStreamURL(appState: appState)
                        guard canOperate else { return }
                        webViewReloadToken = UUID()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(DesignTokens.listRowDetail.weight(.semibold))
                        .foregroundStyle(DesignTokens.onMedia)
                        .frame(width: 32, height: 32)
                        .background(DesignTokens.highlightWhite.opacity(0.16), in: Circle())
                }
                .accessibilityLabel("刷新画面")
            }

            Button {
                toggleOrientation()
            } label: {
                Image(systemName: isLandscape ? "rectangle.portrait" : "rectangle.landscape")
                    .font(DesignTokens.listRowDetail.weight(.semibold))
                    .foregroundStyle(DesignTokens.onMedia)
                    .frame(width: 32, height: 32)
                    .background(DesignTokens.highlightWhite.opacity(0.16), in: Circle())
            }
            .accessibilityLabel(L10n.string(isLandscape ? "切回竖屏" : "切换横屏"))

            if onHandBackToAI != nil || onHandBackWithContext != nil {
                Button {
                    handBack()
                } label: {
                    HStack(spacing: 4) {
                        if handingBack {
                            ProgressView().tint(DesignTokens.onAccent).controlSize(.mini)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption.weight(.bold))
                        }
                        Text(L10n.string(handingBack ? "交还中" : "交还给天天"))
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(DesignTokens.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(DesignTokens.accent, in: Capsule())
                }
                .disabled(handingBack)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DesignTokens.scrimBlack.opacity(0.88))
    }

    // MARK: 直接操作面（支持缩放/平移精准坐标映射、单击/双击/右键模式、滚轮、剪贴板粘贴、组合快捷键）

    private var directControlSurface: some View {
        VStack(spacing: 0) {
            ZStack {
                DesignTokens.scrimBlack
                if let data = store.screenshot?.imageData,
                   let image = UIImage(data: data) {
                    GeometryReader { proxy in
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .contentShape(Rectangle())
                            .simultaneousGesture(
                                SpatialTapGesture(count: 2).onEnded { value in
                                    performTap(at: value.location, in: proxy.size, doubleClick: true)
                                }
                            )
                            .simultaneousGesture(
                                SpatialTapGesture(count: 1).onEnded { value in
                                    performTap(at: value.location, in: proxy.size, doubleClick: false)
                                }
                            )
                            .scaleEffect(zoomScale)
                            .offset(panOffset)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { value in
                                        zoomScale = min(max(lastZoomScale * value, 1.0), 3.5)
                                        if zoomScale <= 1.02 {
                                            panOffset = .zero
                                            lastPanOffset = .zero
                                        }
                                    }
                                    .onEnded { _ in
                                        lastZoomScale = zoomScale
                                    }
                            )
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 12)
                                    .onChanged { value in
                                        guard zoomScale > 1.05 else { return }
                                        let maxX = proxy.size.width * (zoomScale - 1) / 2
                                        let maxY = proxy.size.height * (zoomScale - 1) / 2
                                        panOffset = CGSize(
                                            width: min(max(lastPanOffset.width + value.translation.width, -maxX), maxX),
                                            height: min(max(lastPanOffset.height + value.translation.height, -maxY), maxY)
                                        )
                                    }
                                    .onEnded { _ in
                                        lastPanOffset = panOffset
                                    }
                            )
                    }
                    .clipped()
                } else {
                    VStack(spacing: 12) {
                        if store.screenshotLoading {
                            ProgressView().tint(DesignTokens.onMedia)
                            Text("正在连接桌面…")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.onMedia.opacity(0.75))
                        } else {
                            Image(systemName: "desktopcomputer")
                                .font(DesignTokens.largeTitleBase)
                                .foregroundStyle(DesignTokens.onMedia.opacity(0.6))
                            Button("唤醒并获取画面") {
                                Task { await refreshScreenshot() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(DesignTokens.accent)
                            .foregroundStyle(DesignTokens.onAccent)
                        }
                    }
                }

                if store.acting {
                    VStack {
                        HStack(spacing: 6) {
                            ProgressView().tint(DesignTokens.onMedia).controlSize(.small)
                            Text("执行中…")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(DesignTokens.onMedia)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(DesignTokens.scrimBlack.opacity(0.7), in: Capsule())
                        .padding(.top, 10)
                        Spacer()
                    }
                } else if let clipboardFeedback {
                    VStack {
                        Text(clipboardFeedback)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.onMedia)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(DesignTokens.scrimBlack.opacity(0.72), in: Capsule())
                            .padding(.top, 10)
                        Spacer()
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            directControlDock
        }
    }

    private var directControlDock: some View {
        VStack(spacing: 8) {
            if let note = store.actNote {
                Label {
                    Text(note).foregroundStyle(DesignTokens.onMedia)
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(DesignTokens.danger)
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if showKeyboardBar {
                HStack(spacing: 8) {
                    TextField("输入文字", text: $textInput)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.send)
                        .onSubmit { sendTypedText() }
                    Button("发送") { sendTypedText() }
                        .buttonStyle(.borderedProminent)
                        .tint(DesignTokens.accent)
                        .foregroundStyle(DesignTokens.onAccent)
                        .disabled(store.acting || textInput.isEmpty)
                }
                HStack(spacing: 8) {
                    TextField("打开网址（如 accounts.google.com）", text: $urlInput)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    Button("前往") {
                        guard let u = BoxAddressText.normalize(urlInput) else { return }
                        urlInput = ""
                        Task { await perform(.navigate(u)) }
                    }
                    .buttonStyle(.bordered)
                    .tint(DesignTokens.onMedia)
                    .disabled(store.acting || urlInput.isEmpty)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    dockButton(
                        showKeyboardBar ? "收起输入" : "输入/网址",
                        icon: "keyboard",
                        active: showKeyboardBar
                    ) {
                        withAnimation(.snappy(duration: 0.2)) {
                            showKeyboardBar.toggle()
                        }
                    }
                    dockButton("粘贴剪贴板", icon: "doc.on.clipboard") {
                        pasteClipboard()
                    }
                    dockButton(
                        isRightClickMode ? "右键中" : "右键",
                        icon: "computermouse.fill",
                        active: isRightClickMode
                    ) {
                        Haptics.selection()
                        isRightClickMode.toggle()
                    }
                    dockButton("刷新", icon: "arrow.clockwise") {
                        Task { await refreshScreenshot() }
                    }
                    dockButton("上滑", icon: "chevron.up") {
                        performCenterScroll(deltaY: -360)
                    }
                    dockButton("下滑", icon: "chevron.down") {
                        performCenterScroll(deltaY: 360)
                    }
                    dockButton("回车", icon: "return") {
                        Task { await perform(.key("Enter")) }
                    }
                    dockButton("Tab", icon: "arrow.right.to.line") {
                        Task { await perform(.key("Tab")) }
                    }
                    dockButton("退格", icon: "delete.left") {
                        Task { await perform(.key("Backspace")) }
                    }
                    dockButton("Esc", icon: "escape") {
                        Task { await perform(.key("Escape")) }
                    }
                    dockButton("Ctrl+A", icon: "selection.pin.in.out") {
                        Task { await perform(.key("Control+a")) }
                    }
                    dockButton("Ctrl+C", icon: "doc.on.doc") {
                        Task { await perform(.key("Control+c")) }
                    }
                    dockButton("Ctrl+V", icon: "clipboard") {
                        Task { await perform(.key("Control+v")) }
                    }
                    if zoomScale > 1.05 {
                        dockButton("重置缩放", icon: "arrow.down.right.and.arrow.up.left") {
                            withAnimation(.snappy(duration: 0.2)) {
                                zoomScale = 1.0
                                lastZoomScale = 1.0
                                panOffset = .zero
                                lastPanOffset = .zero
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(DesignTokens.highlightWhite.opacity(0.12))
    }

    private func dockButton(
        _ title: LocalizedStringKey,
        icon: String,
        active: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(active ? DesignTokens.onAccent : DesignTokens.onMedia)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                active ? DesignTokens.accent : DesignTokens.highlightWhite.opacity(0.14),
                in: Capsule()
            )
        }
        .disabled(store.acting)
    }

    private func pasteClipboard() {
        guard let clip = UIPasteboard.general.string, !clip.isEmpty else {
            showTransientFeedback(L10n.string("手机剪贴板为空"))
            return
        }
        Haptics.impact(.light)
        showTransientFeedback(L10n.string("已发送到云电脑"))
        Task { await perform(.type(clip)) }
    }

    private func showTransientFeedback(_ text: String) {
        withAnimation(.snappy(duration: 0.2)) {
            clipboardFeedback = text
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            if clipboardFeedback == text {
                withAnimation(.easeOut(duration: 0.2)) {
                    clipboardFeedback = nil
                }
            }
        }
    }

    private func sendTypedText() {
        let text = textInput
        guard !text.isEmpty else { return }
        textInput = ""
        Task { await perform(.type(text)) }
    }

    private func performTap(at point: CGPoint, in size: CGSize, doubleClick: Bool) {
        guard let shot = store.screenshot else { return }
        let imageSize = CGSize(width: shot.width, height: shot.height)
        guard let pixel = BoxCoordinateMapper.imagePoint(
            viewPoint: point, container: size, image: imageSize
        ) else { return }
        Haptics.impact(.light)
        let useRightClick = isRightClickMode && !doubleClick
        if useRightClick {
            isRightClickMode = false
        }
        Task {
            let req: BoxActRequest = if useRightClick {
                .rightClick(x: pixel.x, y: pixel.y)
            } else if doubleClick {
                .doubleClick(x: pixel.x, y: pixel.y)
            } else {
                .click(x: pixel.x, y: pixel.y)
            }
            await perform(req)
        }
    }

    private func performCenterScroll(deltaY: Int) {
        let w = store.screenshot?.width ?? 1024
        let h = store.screenshot?.height ?? 640
        Task {
            await perform(.scroll(x: w / 2, y: h / 2, deltaY: deltaY))
        }
    }

    private func toggleOrientation() {
        isLandscape.toggle()
        setOrientation(isLandscape ? .landscapeRight : .portrait)
    }

    private func setOrientation(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }

    private func handBack() {
        guard canOperate, !handingBack, onHandBackToAI != nil || onHandBackWithContext != nil,
              let owner = ConnectionsStore.account(appState) else { return }
        handingBack = true
        Task { @MainActor in
            let summary = await store.prepareHandbackSummary(appState: appState)
            guard owner == ConnectionsStore.account(appState), canOperate else { handingBack = false; return }
            store.takeover = false
            appState.boxTakeoverActive = false
            if isLandscape {
                setOrientation(.portrait)
            }
            handingBack = false
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                guard owner == ConnectionsStore.account(appState) else { return }
                if let onHandBackWithContext {
                    onHandBackWithContext(summary)
                } else {
                    onHandBackToAI?()
                }
            }
        }
    }
}

/// 持久 Cookie 的实时流 WKWebView：
/// - 桌面票据仅可导航到已核验的 Box 实时流，不接管外部跳转或新窗口。
/// - 支持 `WKNavigationDelegate` 回报加载态与失败原因（不再静默黑屏）。
private struct LiveStreamWebView: UIViewRepresentable {
    let target: CloudComputerTarget
    let url: URL
    let reloadToken: UUID
    @Binding var isLoading: Bool
    @Binding var errorMessage: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(target: target, isLoading: $isLoading, errorMessage: $errorMessage)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = UIColor(DesignTokens.scrimBlack)
        webView.scrollView.backgroundColor = UIColor(DesignTokens.scrimBlack)
        webView.allowsBackForwardNavigationGestures = false
        context.coordinator.lastToken = reloadToken
        context.coordinator.lastURL = url
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastToken != reloadToken || context.coordinator.lastURL != url {
            context.coordinator.lastToken = reloadToken
            context.coordinator.lastURL = url
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let target: CloudComputerTarget
        @Binding var isLoading: Bool
        @Binding var errorMessage: String?
        var lastToken: UUID?
        var lastURL: URL?

        init(target: CloudComputerTarget, isLoading: Binding<Bool>, errorMessage: Binding<String?>) {
            self.target = target
            _isLoading = isLoading
            _errorMessage = errorMessage
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let frame = action.targetFrame else { return .cancel }
            guard target.acceptsLiveURL(action.request.url) else {
                if frame.isMainFrame {
                    isLoading = false
                    errorMessage = L10n.string("实时桌面地址与当前云电脑不符。")
                }
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.isLoading = true
                self.errorMessage = nil
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.isLoading = false
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.isLoading = false
                self.errorMessage = L10n.string("实时桌面加载失败。")
            }
        }

        func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
            DispatchQueue.main.async {
                self.isLoading = false
                self.errorMessage = L10n.string("实时桌面连接中断。")
            }
        }
    }
}
