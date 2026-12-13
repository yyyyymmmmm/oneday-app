import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// Hermes 终端会话面（Hermes v0.23.5 `WS /api/pty`）：
/// 经一次性票据拨号进入 `hermes --tui` 终端会话——终端视图本体、连接
/// 状态与重连保留，输入行与操作键行都走既有 PTY 输入通道。
///
/// 语义定案（2026-12-02，用户亲裁）：/api/pty 背后跑的是 `hermes --tui`，
/// 不是裸 shell；裸 shell 端点 /api/host-terminal 在 App 实际连接的面板
/// 面上被服务端面政策关死（dashboard/gateway 两面 host_terminal 均为
/// False），改拨它照样开不了。本页旧造的 shell 家具——直发 shell 命令
/// 的快捷键与整套进程注册表面（经 PTY 打命令再按标记解析输出）——键击
/// 全落进 TUI、无 shell 可接，已整套撤除：本页按 TUI 语义立形，只留
/// TUI 真正需要的操作键（Esc、Ctrl+C、Tab、方向键、Enter）。
///
/// 连接鉴权（2026-12-02 按 v0.23.5 源码定版）：gated 模式下 /api/pty 的升级门
/// （`web_server_chat._ws_gate`）只认一次性票据 `?ticket=`、`?internal=` 与经会话
/// 提供方核验的 `?token=`——面板会话 Cookie 与 Bearer 密钥均不在认可之列，
/// 旧「预热 Cookie 后直连」必被拒（握手 403）。票据走面板会话铸造口
/// `POST /api/auth/ws-ticket`（dashboard_auth/routes.py：无名票、30 秒、单次），
/// 按 `ticket_refusal` 口径无名票可开 socket 名为 pty 的本端点；临拨现铸、不缓存复用。
/// 实时终端连接失败分型（2026-12-02）：铸票失败与票据被拒必须分开说清，
/// 不许再用一句假文案把锅甩给 Nginx——v0.23.5 的 403 来自服务端 WS 升级门，
/// 与反向代理的 Upgrade 透传无关（公网与直连面板两路同拒可证）。
enum PTYTerminalFailure: Equatable, Sendable {
    /// 尚未配置服务器
    case missingConfig
    /// 铸票时面板会话已过期（performAdmin 静默重登亦未能恢复）
    case mintSessionExpired
    /// 铸票请求本身失败（网络不通 / 服务端异常），附人话细节
    case mintFailed(String)
    /// 拨号地址构造失败
    case invalidDialURL
    /// 票已铸出但升级被门拒绝（票过期 / 会话已更换 / 票被拒）
    case ticketRejected
    /// 连接已建立后中断，附人话细节
    case dropped(String)

    /// 给用户看的横幅文案（按真实原因分型）
    var bannerText: String {
        switch self {
        case .missingConfig:
            return L10n.string("请先连接到 Hermes 服务器。")
        case .mintSessionExpired:
            return L10n.string("面板会话已过期，终端票据没铸出来，请重新登录后再试。")
        case .mintFailed(let detail):
            return L10n.format("终端票据铸造失败：%@", detail)
        case .invalidDialURL:
            return L10n.string("无法构造 WS /api/pty 地址。")
        case .ticketRejected:
            return L10n.string("服务器拒绝了终端连接：一次性票据未被接受（可能已过期或面板会话已更换），请点右上角重连——重连会重新铸票。")
        case .dropped(let detail):
            return L10n.format("PTY 连接已断开：%@", detail)
        }
    }
}

/// 实时终端拨号计划（2026-12-02）：纯函数面，供视图连接流程与钉测共用。
enum PTYTerminalDial {
    /// 带票拨号地址：https→wss / http→ws，query 恒含本次现铸的 ticket，
    /// fresh 时附 fresh=1（与服务端 force_fresh 口径一致）。
    static func webSocketURL(config: ServerConfig, ticket: String, fresh: Bool) -> URL? {
        let httpURL = config.endpoint("/api/pty")
        guard var comps = URLComponents(url: httpURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        comps.scheme = (comps.scheme == "https") ? "wss" : "ws"
        var items = [URLQueryItem(name: "ticket", value: ticket)]
        if fresh {
            items.append(URLQueryItem(name: "fresh", value: "1"))
        }
        comps.queryItems = items
        return comps.url
    }

    /// 铸票失败分型：会话过期单列（用户动作是重登），其余归铸造失败并带细节。
    static func mintFailure(for error: Error) -> PTYTerminalFailure {
        if let hermesError = error as? HermesError {
            if case .sessionExpired = hermesError {
                return .mintSessionExpired
            }
            if hermesError.isHTTPUnauthorized {
                return .mintSessionExpired
            }
            return .mintFailed(hermesError.userMessage)
        }
        return .mintFailed(error.localizedDescription)
    }
}

struct HostPTYTerminalView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var outputBuffer = ""
    @State private var inputText = ""
    @State private var connectionState: PTYConnectionState = .disconnected
    @State private var statusBanner: String?
    @State private var socketTask: URLSessionWebSocketTask?
    @State private var receiveTask: Task<Void, Never>?
    @State private var startFresh = false

    private enum PTYConnectionState: Equatable {
        case disconnected
        case connecting
        case connected
        case failed(String)

        var label: String {
            switch self {
            case .disconnected: return L10n.string("未连接")
            case .connecting: return L10n.string("连接中")
            case .connected: return L10n.string("已连接")
            case .failed: return L10n.string("连接异常")
            }
        }

        var tone: SettingsStatusTone {
            switch self {
            case .disconnected: return .neutral
            case .connecting: return .warning
            case .connected: return .healthy
            case .failed: return .error
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            terminalCanvas
            operationKeyBar
            inputComposer
        }
        .background(terminalCanvasBG)
        .navigationTitle("Hermes 终端会话")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    if connectionState == .connected {
                        disconnect()
                    } else {
                        connect()
                    }
                } label: {
                    Image(systemName: connectionState == .connected ? "bolt.slash.fill" : "bolt.fill")
                }
                .accessibilityLabel(connectionState == .connected ? "断开终端会话" : "重连终端会话")
                Menu {
                    Toggle("新会话", isOn: $startFresh)
                    Button("清空终端输出") { outputBuffer = ""; Haptics.selection() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("更多操作")
            }
        }
        .onAppear {
            if connectionState == .disconnected {
                connect()
            }
        }
        .onDisappear {
            disconnect()
        }
    }

    // MARK: - 终端深色画布语义色令牌（遵循 OneDayDesign 纪律，消除散落裸色）

    private var terminalCanvasBG: Color { Color(red: 0.08, green: 0.09, blue: 0.11) }
    private var terminalChromeBG: Color { Color(red: 0.05, green: 0.06, blue: 0.08) }
    private var terminalInkPrimary: Color { Color(red: 0.88, green: 0.94, blue: 0.90) }
    private var terminalInkSecondary: Color { Color(red: 0.66, green: 0.70, blue: 0.74) }
    private var terminalKeyFill: Color { Color(red: 0.16, green: 0.18, blue: 0.22) }

    // MARK: - 终端会话视图

    private var headerBar: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            SettingsStatusPill(text: connectionState.label, tone: connectionState.tone)
            if let host = appState.config?.host {
                Text(host)
                    .font(.metaMonospaced)
                    .foregroundStyle(terminalInkSecondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(terminalChromeBG)
    }

    private var terminalCanvas: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if let statusBanner {
                        Text(statusBanner)
                            .font(.metaMonospaced)
                            .foregroundStyle(DesignTokens.warning)
                            .padding(.bottom, 4)
                    }
                    if outputBuffer.isEmpty {
                        Text(connectionState == .connecting
                             ? "正在连接 Hermes 终端会话 (WS /api/pty)…"
                             : "这里是 Hermes 的终端会话：输出实时显示在此处，直接打字即可与它交互，也可用下方操作键发送 Esc、Ctrl+C、方向键等按键。")
                            .font(.metaMonospaced)
                            .foregroundStyle(terminalInkSecondary)
                    } else {
                        Text(outputBuffer)
                            .font(.metaMonospaced)
                            .foregroundStyle(terminalInkPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("pty-bottom-anchor")
                }
                .padding(12)
            }
            .onChange(of: outputBuffer) { _, _ in
                withAnimation(MotionTokens.resolved(MotionTokens.streamIn, reduceMotion: reduceMotion)) {
                    proxy.scrollTo("pty-bottom-anchor", anchor: .bottom)
                }
            }
        }
    }

    /// TUI 操作键行（2026-12-02 改版）：只留终端会话真正需要的按键——
    /// Esc（取消/返回）、Ctrl+C（中断当前生成）、Tab（补全/切换焦点）、
    /// 方向键（移动光标/翻历史）、Enter（确认），全部走既有 PTY 输入通道
    /// 直发控制字节；不再混入任何 shell 命令键。
    private var operationKeyBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                operationKeyButton("Esc") { sendRaw("\u{1B}") }
                operationKeyButton("Ctrl+C") { sendRaw("\u{03}") }
                operationKeyButton("Tab") { sendRaw("\t") }
                operationKeyButton("↑", voiceOverLabel: "上方向键") { sendRaw("\u{1B}[A") }
                operationKeyButton("↓", voiceOverLabel: "下方向键") { sendRaw("\u{1B}[B") }
                operationKeyButton("←", voiceOverLabel: "左方向键") { sendRaw("\u{1B}[D") }
                operationKeyButton("→", voiceOverLabel: "右方向键") { sendRaw("\u{1B}[C") }
                operationKeyButton("Enter") { sendRaw("\r") }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(terminalChromeBG)
    }

    private func operationKeyButton(
        _ title: String,
        voiceOverLabel: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Text(title)
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(terminalInkPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(terminalKeyFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(voiceOverLabel ?? title)
    }

    private var inputComposer: some View {
        HStack(spacing: 8) {
            TextField("输入并回车，发送到终端会话…", text: $inputText)
                .font(.callout.monospaced())
                .foregroundStyle(terminalInkPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(terminalKeyFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onSubmit {
                    submitInput()
                }

            Button {
                submitInput()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(connectionState == .connected ? DesignTokens.accent : DesignTokens.tertiaryText)
            }
            .accessibilityLabel(L10n.string("发送"))
            .disabled(connectionState != .connected)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(terminalChromeBG)
    }

    private func applyFailure(_ failure: PTYTerminalFailure) {
        connectionState = .failed(failure.bannerText)
        statusBanner = failure.bannerText
    }

    private func connect() {
        disconnect()
        guard let config = appState.config else {
            applyFailure(.missingConfig)
            return
        }

        connectionState = .connecting
        statusBanner = nil

        receiveTask = Task {
            // 预热面板会话＋临拨铸票（2026-12-02）：performAdmin 在 401 时静默
            // 重登，铸票口 POST /api/auth/ws-ticket 以会话换一次性票据（30 秒、
            // 单次有效）；票不落任何存储，本次拨号用完即弃，重连必重铸。
            // gated 门只认 ?ticket=；不写 Bearer，cookie
            // 经共享存储可能自动附带但不作鉴权依据。
            let ticket: String
            do {
                ticket = try await appState.performAdmin { client, cfg in
                    try await client.issueWebSocketTicket(config: cfg)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let failure = PTYTerminalDial.mintFailure(for: error)
                await MainActor.run { applyFailure(failure) }
                return
            }
            guard !Task.isCancelled else { return }

            guard let wsURL = PTYTerminalDial.webSocketURL(
                config: config, ticket: ticket, fresh: startFresh
            ) else {
                await MainActor.run { applyFailure(.invalidDialURL) }
                return
            }

            var request = URLRequest(url: wsURL)
            request.timeoutInterval = 30
            let task = OneDayNetworkTransport.shared.standardSession.webSocketTask(with: request)
            await MainActor.run {
                socketTask = task
            }
            task.resume()

            // 发送一次 ping 确认握手真正建立，避免假显示「已连接」
            let handshakeOK: Bool = await withCheckedContinuation { cont in
                task.sendPing { error in
                    cont.resume(returning: error == nil)
                }
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if handshakeOK {
                    connectionState = .connected
                    statusBanner = nil
                } else {
                    // 票已铸出而拨号被拒：按票据被拒分型，不甩锅代理层
                    applyFailure(.ticketRejected)
                }
            }
            if handshakeOK {
                await listenLoop(task: task)
            }
        }
    }

    private func disconnect() {
        receiveTask?.cancel()
        receiveTask = nil
        socketTask?.cancel(with: .normalClosure, reason: nil)
        socketTask = nil
        if connectionState != .disconnected {
            connectionState = .disconnected
        }
    }

    private func listenLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                await MainActor.run {
                    switch message {
                    case .string(let text):
                        appendOutput(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            appendOutput(text)
                        }
                    @unknown default:
                        break
                    }
                }
            } catch {
                await MainActor.run {
                    if !Task.isCancelled {
                        applyFailure(.dropped(error.localizedDescription))
                    }
                }
                break
            }
        }
    }

    private func submitInput() {
        let text = inputText
        inputText = ""
        sendRaw(text + "\r")
    }

    private func sendRaw(_ text: String) {
        guard let task = socketTask else { return }
        task.send(.string(text)) { error in
            if let error {
                Task { @MainActor in
                    statusBanner = L10n.format("发送失败：%@", error.localizedDescription)
                }
            }
        }
    }

    private func appendOutput(_ raw: String) {
        if raw.hasPrefix("{\"type\":\"resume\"") { return }
        let cleaned = stripANSI(raw)
        outputBuffer.append(cleaned)
        if outputBuffer.count > 24_000 {
            outputBuffer = String(outputBuffer.suffix(20_000))
        }
    }

    private func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"\u{001B}\[[0-9;?]*[ -/]*[@-~]"#,
            with: "",
            options: .regularExpression
        )
    }
}
