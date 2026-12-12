import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import WebKit

/// 云电脑全屏接管：实时流（厂商 WebView）＋免登直控
/// （截图／POST /act）双轨。纯原生重构误删 ComputerFaceView
/// 后本能力断档，本文件自 e3fdbc11 恢复可操作闭环。

// MARK: - 聊天页浏览器接管卡（对标 OpenBot：头 + 大预览 + 通栏接管）

/// 聊天流内联云电脑实时预览卡：
/// 「浏览器 / 需要你完成」头、桌面缩略预览、底栏通栏「接管」。
struct CloudComputerChatPreviewCard: View {
    let target: CloudComputerTarget
    let onTakeover: () -> Void

    @Environment(AppState.self) private var appState
    @State private var store = BoxBridgeStore()
    @State private var previewExpanded = false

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
                        .foregroundStyle(DesignTokens.primaryText)
                    Text(needsUserAction ? "需要你完成" : statusSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(action: onTakeover) {
                    Text("接管")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(DesignTokens.pageBackground, in: Capsule())
                }
                .buttonStyle(.odPressable)
                .accessibilityLabel(L10n.string("接管云电脑"))
                Button { previewExpanded.toggle() } label: {
                    Image(systemName: previewExpanded ? "chevron.up" : "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(previewExpanded ? L10n.string("收起桌面预览") : L10n.string("展开桌面预览"))
            }

            if previewExpanded {
                CloudComputerPreviewPane {
                    previewPane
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
        .task(id: target.id) {
            await store.refreshStatus(appState: appState)
            if store.status?.isRunning == true {
                await store.refreshScreenshot(appState: appState)
            }
        }
    }

    private var needsUserAction: Bool {
        // 大厂口径：预览卡默认报页面状态；「需要你完成」
        // 只在真有登录/人机语义时由工具卡路径给出，
        // 这里不因「有截图」就催接管。
        false
    }

    private var statusSubtitle: String {
        if store.status?.isRunning == false {
            return "云电脑休眠中"
        }
        if let page = store.status?.page ?? store.status?.lastKnownPage,
           !page.titleText.isEmpty {
            return page.titleText
        }
        return "实时画面"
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
                    ProgressView().tint(DesignTokens.onAccent)
                } else {
                    Image(systemName: "desktopcomputer")
                        .font(DesignTokens.titleText.weight(.light))
                        .foregroundStyle(DesignTokens.onAccent.opacity(0.85))
                }
                Text(
                    store.status?.isRunning == false
                        ? "休眠中 · 点接管唤醒"
                        : "加载桌面预览…"
                )
                .font(.caption)
                .foregroundStyle(DesignTokens.onAccent.opacity(0.75))
            }
        }
    }
}

/// 云电脑截图和占位内容共用的预览区域。
struct CloudComputerPreviewPane<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            Color(white: 0.09)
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

// MARK: - 全屏沉浸式云电脑接管页（实时流 + 免登直控双模 + 横屏 + 交还给 AI 闭环）

struct CloudComputerTakeoverSheet: View {
    let target: CloudComputerTarget
    @State var store: BoxBridgeStore
    let onHandBackToAI: (() -> Void)?
    let onHandBackWithContext: ((String) -> Void)?

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    enum ControlMode: String, CaseIterable, Identifiable {
        case liveStream = "实时流"
        case directControl = "免登直控"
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

    private var resolvedLiveURL: URL? {
        if let tokenized = store.liveStreamURL {
            return tokenized
        }
        if !target.liveURL.isEmpty, let u = URL(string: target.liveURL) {
            return u
        }
        if let raw = store.status?.viewUrl, let u = URL(string: raw) {
            return u
        }
        return nil
    }

    var body: some View {
        ZStack {
            DesignTokens.scrimBlack.ignoresSafeArea()
            VStack(spacing: 0) {
                topHUD
                if mode == .liveStream {
                    liveStreamSurface
                } else {
                    directControlSurface
                }
            }
        }
        .interactiveDismissDisabled(true)
        .onChange(of: ConnectionsStore.account(appState)) { _, _ in dismiss() }
        .statusBarHidden(isLandscape)
        .onAppear {
            store.takeover = true
            appState.boxTakeoverActive = true
        }
        .onDisappear {
            store.takeover = false
            appState.boxTakeoverActive = false
            if isLandscape {
                setOrientation(.portrait)
            }
        }
        .task {
            await store.refreshStatus(appState: appState)
            await store.refreshLiveStreamURL(
                appState: appState,
                fallbackRawURL: target.liveURL
            )
            if resolvedLiveURL == nil {
                mode = .directControl
            }
            if mode == .directControl || store.screenshot == nil {
                await store.refreshScreenshot(appState: appState)
            }
        }
    }

    // MARK: 实时流画布（带票据加载态、错误兜底与一键切免登直控）

    @ViewBuilder
    private var liveStreamSurface: some View {
        ZStack {
            if let url = resolvedLiveURL {
                LiveStreamWebView(
                    url: url,
                    reloadToken: webViewReloadToken,
                    isLoading: $webViewLoading,
                    errorMessage: $webViewError
                )
                .ignoresSafeArea(edges: .bottom)
            } else if store.liveStreamLoading {
                VStack(spacing: 12) {
                    ProgressView().tint(DesignTokens.onAccent)
                    Text("正在获取实时桌面票据…")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.onAccent.opacity(0.8))
                }
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(DesignTokens.largeTitleBase)
                        .foregroundStyle(DesignTokens.onAccent.opacity(0.75))
                    Text(store.liveStreamError ?? "当前未获取到实时流地址")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.onAccent.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    HStack(spacing: 12) {
                        Button("重试获取") {
                            Task {
                                await store.refreshLiveStreamURL(
                                    appState: appState,
                                    fallbackRawURL: target.liveURL
                                )
                            }
                        }
                        .buttonStyle(.bordered)
                        .tint(DesignTokens.onAccent)
                        Button("切到免登直控") {
                            mode = .directControl
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }

            if webViewLoading {
                VStack {
                    HStack(spacing: 6) {
                        ProgressView().tint(DesignTokens.onAccent).controlSize(.small)
                        Text("正在加载实时画面…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.onAccent)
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
                            .foregroundStyle(DesignTokens.onAccent)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button("免登直控") {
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
                    .background(Color(white: 0.14).opacity(0.95), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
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
                    .foregroundStyle(DesignTokens.onAccent)
                    .frame(width: 32, height: 32)
                    .background(DesignTokens.highlightWhite.opacity(0.16), in: Circle())
            }
            .accessibilityLabel("关闭")

            Picker("控制模式", selection: $mode) {
                ForEach(ControlMode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 180)
            .colorScheme(.dark)
            .onChange(of: mode) { _, newMode in
                if newMode == .directControl {
                    Task { await store.refreshScreenshot(appState: appState) }
                }
            }

            Spacer(minLength: 4)

            if mode == .liveStream {
                Button {
                    webViewError = nil
                    Task {
                        await store.refreshLiveStreamURL(
                            appState: appState,
                            fallbackRawURL: target.liveURL
                        )
                        webViewReloadToken = UUID()
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(DesignTokens.listRowDetail.weight(.semibold))
                        .foregroundStyle(DesignTokens.onAccent)
                        .frame(width: 32, height: 32)
                        .background(DesignTokens.highlightWhite.opacity(0.16), in: Circle())
                }
                .accessibilityLabel("刷新实时流")
            }

            Button {
                toggleOrientation()
            } label: {
                Image(systemName: isLandscape ? "rectangle.portrait" : "rectangle.landscape")
                    .font(DesignTokens.listRowDetail.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
                    .frame(width: 32, height: 32)
                    .background(DesignTokens.highlightWhite.opacity(0.16), in: Circle())
            }
            .accessibilityLabel(isLandscape ? "切回竖屏" : "切换横屏")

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
                        Text(handingBack ? "交还中" : "交还给天天")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(DesignTokens.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(DesignTokens.success, in: Capsule())
                }
                .disabled(handingBack)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(DesignTokens.scrimBlack.opacity(0.88))
    }

    // MARK: 免登直控面（支持缩放/平移精准坐标映射、单击/双击/右键模式、滚轮、剪贴板粘贴、组合快捷键）

    private var directControlSurface: some View {
        VStack(spacing: 0) {
            ZStack {
                Color(white: 0.08)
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
                            ProgressView().tint(DesignTokens.onAccent)
                            Text("正在连接云电脑画面…")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.onAccent.opacity(0.75))
                        } else {
                            Image(systemName: "desktopcomputer")
                                .font(DesignTokens.largeTitleBase)
                                .foregroundStyle(DesignTokens.onAccent.opacity(0.6))
                            Button("唤醒并获取画面") {
                                Task { await store.refreshScreenshot(appState: appState) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }

                if store.acting {
                    VStack {
                        HStack(spacing: 6) {
                            ProgressView().tint(DesignTokens.onAccent).controlSize(.small)
                            Text("执行中…")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(DesignTokens.onAccent)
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
                            .foregroundStyle(DesignTokens.onAccent)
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
                Text(note)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if showKeyboardBar {
                HStack(spacing: 8) {
                    TextField("输入要打到电脑上的文字或密码", text: $textInput)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.send)
                        .onSubmit { sendTypedText() }
                    Button("发送") { sendTypedText() }
                        .buttonStyle(.borderedProminent)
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
                        Task { await store.perform(appState: appState, .navigate(u)) }
                    }
                    .buttonStyle(.bordered)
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
                        Task { await store.refreshScreenshot(appState: appState) }
                    }
                    dockButton("上滑", icon: "chevron.up") {
                        performCenterScroll(deltaY: -360)
                    }
                    dockButton("下滑", icon: "chevron.down") {
                        performCenterScroll(deltaY: 360)
                    }
                    dockButton("回车", icon: "return") {
                        Task { await store.perform(appState: appState, .key("Enter")) }
                    }
                    dockButton("Tab", icon: "arrow.right.to.line") {
                        Task { await store.perform(appState: appState, .key("Tab")) }
                    }
                    dockButton("退格", icon: "delete.left") {
                        Task { await store.perform(appState: appState, .key("Backspace")) }
                    }
                    dockButton("Esc", icon: "escape") {
                        Task { await store.perform(appState: appState, .key("Escape")) }
                    }
                    dockButton("Ctrl+A", icon: "selection.pin.in.out") {
                        Task { await store.perform(appState: appState, .key("Control+a")) }
                    }
                    dockButton("Ctrl+C", icon: "doc.on.doc") {
                        Task { await store.perform(appState: appState, .key("Control+c")) }
                    }
                    dockButton("Ctrl+V", icon: "clipboard") {
                        Task { await store.perform(appState: appState, .key("Control+v")) }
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
        .background(Color(white: 0.12))
    }

    private func dockButton(
        _ title: String,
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
            .foregroundStyle(DesignTokens.onAccent)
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
            showTransientFeedback("手机剪贴板为空")
            return
        }
        Haptics.impact(.light)
        showTransientFeedback("已发送到云电脑")
        Task { await store.perform(appState: appState, .type(clip)) }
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
        Task { await store.perform(appState: appState, .type(text)) }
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
            await store.perform(appState: appState, req)
        }
    }

    private func performCenterScroll(deltaY: Int) {
        let w = store.screenshot?.width ?? 1024
        let h = store.screenshot?.height ?? 640
        Task {
            await store.perform(
                appState: appState,
                .scroll(x: w / 2, y: h / 2, deltaY: deltaY)
            )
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
        guard !handingBack, onHandBackToAI != nil || onHandBackWithContext != nil,
              let owner = ConnectionsStore.account(appState) else { return }
        handingBack = true
        Task { @MainActor in
            let summary = await store.prepareHandbackSummary(appState: appState)
            guard owner == ConnectionsStore.account(appState), store.takeover else { handingBack = false; return }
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
/// - 支持 `WKUIDelegate` 站内承接 OAuth / `target="_blank"` 弹窗（解决厂商登录页点不动）；
/// - 支持 `WKNavigationDelegate` 回报加载态与失败原因（不再静默黑屏）。
private struct LiveStreamWebView: UIViewRepresentable {
    let url: URL
    let reloadToken: UUID
    @Binding var isLoading: Bool
    @Binding var errorMessage: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(isLoading: $isLoading, errorMessage: $errorMessage)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = context.coordinator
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

    final class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        @Binding var isLoading: Bool
        @Binding var errorMessage: String?
        var lastToken: UUID?
        var lastURL: URL?

        init(isLoading: Binding<Bool>, errorMessage: Binding<String?>) {
            _isLoading = isLoading
            _errorMessage = errorMessage
        }

        // 承接 target="_blank" 或 OAuth 弹窗，直接在当前 WebView 打开避免静默失败
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let reqURL = navigationAction.request.url {
                webView.load(URLRequest(url: reqURL))
            }
            return nil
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
                self.errorMessage = L10n.string("实时流加载失败，可切到「免登直控」直接操作。")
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
                self.errorMessage = L10n.string("实时流连接中断，可重试或切到「免登直控」。")
            }
        }
    }
}
