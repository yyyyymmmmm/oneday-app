import Combine
import OneDayCore
import OneDayDesign
import SwiftUI

/// OneDay 插件代装 UI（治本·插件安装线 C，落点②④）：
/// 骨架抄 HQ（主动探测＋一键代装＋四步进度＋关页不中断），
/// 同意页抄 bighelp（两步复核：第一击只展开复核，第二击才装），
/// 呈现守 docs/DESIGN-PRINCIPLES.md（内容优先、近无色、
/// 层级靠空间不用边框、每卡一件事、动效慢淡）。
/// 核心逻辑在 B 线 OneDayPluginSetup.swift（OneDayPluginSetupStore），
/// 本文件只做呈现与入口，不碰安装实现。
///
/// store 生命周期独立于 sheet：三处入口（设置顶部行、动态空态、
/// 点子空态）共用本 session 持有的同一份 store，关掉 sheet
/// 安装照常进行，回来打开续看进度（HQ 同款）。

@MainActor
final class OneDayPluginSetupSession: ObservableObject {
    static let shared = OneDayPluginSetupSession()

    let store = OneDayPluginSetupStore()

    enum Mode {
        case install
        case update
        case enable
    }

    /// 本轮代装是否已由用户确认启动（关 sheet 不清，
    /// 回来续看进度/失败；成功关页后才清）
    @Published var hasStarted = false
    @Published var mode: Mode = .install
    /// 失败时停在哪一步（phase 只报 failed 不报步号，
    /// 由 sheet 观察 phase 变化时记下，跨 sheet 保留）
    var lastStepIndex = 0
    private var lastProbeAt: Date?
    private var storeCancellable: AnyCancellable?

    private init() {
        // store 的状态变化转发到 session，入口行/空态/
        // sheet 三处观察 session 一处即可跟随刷新
        storeCancellable = store.objectWillChange.sink { [weak self] _ in
            // store 是 @MainActor，发布必在主线程
            MainActor.assumeIsolated {
                self?.objectWillChange.send()
            }
        }
    }

    // MARK: - 状态派生（只读 store，不自存第二份真相）

    var isBusy: Bool {
        switch store.phase {
        case .checking, .installing, .restarting, .verifying:
            return true
        default:
            return false
        }
    }

    var isFailed: Bool {
        if case .failed = store.phase { return true }
        return false
    }

    var isDone: Bool {
        if case .done = store.phase { return true }
        return false
    }

    var isReady: Bool {
        if case .ready = store.state { return true }
        return false
    }

    private var isUnknown: Bool {
        if case .unknown = store.state { return true }
        return false
    }

    /// 需要用户出手的状态：未装/待更新/已装未启用，
    /// 或本轮代装进行中/已失败（入口行与空态共用此判据）
    var needsAttention: Bool {
        switch store.state {
        case .notInstalled, .installedDisabled, .updateAvailable:
            return true
        default:
            return hasStarted && (isBusy || isFailed)
        }
    }

    /// 当前进行到第几步（0 起）：检查→安装/启用/更新→重启→确认
    var currentStepIndex: Int {
        switch store.phase {
        case .checking: return 0
        case .installing: return 1
        case .restarting: return 2
        case .verifying: return 3
        case .done: return 4
        case .failed: return lastStepIndex
        default: return 0
        }
    }

    var stepTitles: [String] {
        let action: String
        switch mode {
        case .install: action = "安装 OneDay 插件"
        case .update: action = "更新 OneDay 插件"
        case .enable: action = "启用 OneDay 插件"
        }
        return ["检查你的 Hermes", action, "重启 Hermes", "确认插件已生效"]
    }

    // MARK: - 入口行文案（安静一行，文案是主角）

    var entryTitle: String {
        if hasStarted, isBusy {
            switch mode {
            case .install: return "正在安装 OneDay 插件…"
            case .update: return "正在更新 OneDay 插件…"
            case .enable: return "正在启用 OneDay 插件…"
            }
        }
        if hasStarted, isFailed {
            switch mode {
            case .install: return "插件安装没完成"
            case .update: return "插件更新没完成"
            case .enable: return "插件启用没完成"
            }
        }
        switch store.state {
        case .notInstalled:
            return "OneDay 插件还没安装"
        case .installedDisabled:
            return "OneDay 插件还没启用"
        case .updateAvailable:
            return "OneDay 插件有新版本"
        default:
            return "OneDay 插件"
        }
    }

    var entrySubtitle: String {
        if hasStarted, isBusy {
            return "点开查看进度，关掉页面也不会中断"
        }
        if hasStarted, isFailed {
            return "点开看看原因和出路"
        }
        switch store.state {
        case .notInstalled:
            return "装上后动态和点子才能用，聊天不受影响"
        case .installedDisabled:
            return "已经装好了，点一下启用"
        case .updateAvailable(let current, let target):
            return "当前 \(current)，可更新到 \(target)"
        default:
            return ""
        }
    }

    // MARK: - 动作（全部转交 B 线 store）

    /// 进页探测（设置/动态/点子任一进页触发，主动提示行即
    /// 首连提示，不强弹）。60 秒内不重复探，状态未知时不节流；
    /// 代装进行中不探，免得打扰进度。
    func probeIfNeeded(config: ServerConfig?, force: Bool = false) async {
        guard let config, !isBusy else { return }
        if !force, !isUnknown, let lastProbeAt,
           Date().timeIntervalSince(lastProbeAt) < 60 {
            return
        }
        lastProbeAt = Date()
        await store.probe(config: config)
    }

    /// 用户第二击确认后启动：按当前状态分派装/更新/启用。
    /// 任务挂在 session 上，不随 sheet 关闭而取消。
    func start(config: ServerConfig?) {
        guard let config else { return }
        hasStarted = true
        lastStepIndex = 0
        switch store.state {
        case .installedDisabled:
            mode = .enable
            Task { await store.enableExisting(config: config) }
        case .updateAvailable:
            mode = .update
            Task { await store.update(config: config) }
        default:
            mode = .install
            Task { await store.install(config: config) }
        }
    }

    /// 失败出路按钮：照 B 线 failure.actionTitle 的语义分派——
    /// 「重新检查」只重新探测（太旧/无权限/扫描拦截/未确认/
    /// 重启慢都不该盲目重装），「重试」按本轮 mode 重跑；
    /// 状态未知/连不上时一律先探测。
    func retry(config: ServerConfig?) {
        guard let config else { return }
        if store.failure?.actionTitle == L10n.string("重新检查") {
            Task { await probeIfNeeded(config: config, force: true) }
            return
        }
        switch store.state {
        case .unknown, .unreachable:
            Task { await probeIfNeeded(config: config, force: true) }
        default:
            hasStarted = true
            lastStepIndex = 0
            switch mode {
            case .install:
                Task { await store.install(config: config) }
            case .update:
                Task { await store.update(config: config) }
            case .enable:
                Task { await store.enableExisting(config: config) }
            }
        }
    }

    /// 打开 sheet 时按状态对齐 mode，让四步预告/标题
    /// 在用户确认前就说对装/更新/启用（进行中不动）
    func syncModeFromState() {
        guard !hasStarted else { return }
        switch store.state {
        case .installedDisabled:
            mode = .enable
        case .updateAvailable:
            mode = .update
        default:
            mode = .install
        }
    }

    /// 成功后关页：清本轮标记，下次打开是就绪态而非旧成功页
    func clearFinishedRound() {
        if isDone {
            hasStarted = false
        }
    }
}

// MARK: - 设置页顶部安静安装行

/// 未装/待更新/未启用/进行中/失败才显（显隐由调用方按
/// session.needsAttention 判），近无色一行，不抢设置页层级。
struct OneDayPluginSetupEntryRow: View {
    @StateObject private var session = OneDayPluginSetupSession.shared
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: OneDayMetrics.spacingSM) {
                Image(systemName: "shippingbox")
                    .font(.body)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(width: OneDayMetrics.settingsIconColumnWidth)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.entryTitle)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Text(session.entrySubtitle)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                Spacer(minLength: OneDayMetrics.spacingS)
                if session.hasStarted, session.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
    }
}

// MARK: - 动态/点子空态（明说插件未装，给一键装按钮）

/// 插件缺席时的空态：不再只写「服务未开通」，
/// 明说插件没装/没启用/待更新，按钮直达同意 sheet。
struct OneDayPluginSetupEmptyState: View {
    @StateObject private var session = OneDayPluginSetupSession.shared
    /// 功能名（「动态」/「点子」）
    let featureName: String
    let onOpenSetup: () -> Void
    let onRetry: () -> Void

    private var headline: String {
        if session.hasStarted, session.isBusy {
            return session.entryTitle
        }
        if session.hasStarted, session.isFailed {
            return session.entryTitle
        }
        switch session.store.state {
        case .notInstalled:
            return "\(featureName)需要 OneDay 插件"
        case .installedDisabled:
            return "插件已安装，但还没启用"
        case .updateAvailable:
            return "OneDay 插件有新版本"
        default:
            return "\(featureName)需要 OneDay 插件"
        }
    }

    private var detail: String {
        if session.hasStarted, session.isBusy || session.isFailed {
            return session.entrySubtitle
        }
        switch session.store.state {
        case .notInstalled:
            return "你的 Hermes 上还没装 OneDay 插件，装上后\(featureName)会出现在这里。不装也能正常聊天。"
        case .installedDisabled:
            return "插件已经在你的 Hermes 上了，启用后\(featureName)就能用。不启用也能正常聊天。"
        case .updateAvailable(let current, let target):
            return "当前 \(current)，可更新到 \(target)。更新后\(featureName)会恢复正常。"
        default:
            return session.entrySubtitle
        }
    }

    private var actionTitle: String {
        if session.hasStarted, session.isBusy {
            return "查看进度"
        }
        if session.hasStarted, session.isFailed {
            return "看看怎么回事"
        }
        switch session.store.state {
        case .installedDisabled:
            return "启用插件"
        case .updateAvailable:
            return "更新插件"
        default:
            return "安装插件"
        }
    }

    var body: some View {
        ContentUnavailableView {
            Label(headline, systemImage: "shippingbox")
        } description: {
            Text(detail)
        } actions: {
            Button(actionTitle, action: onOpenSetup)
                .buttonStyle(.borderedProminent)
            Button("重新检查", action: onRetry)
                .buttonStyle(.bordered)
        }
    }
}

// MARK: - 同意 sheet（两步复核＋四步进度＋失败出路）

struct OneDayPluginSetupView: View {
    @StateObject private var session = OneDayPluginSetupSession.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 当前服务器配置（照各页现行来源：appState.config）
    let config: ServerConfig?

    /// 两步复核：第一击只展开复核区，第二击才真正装
    @State private var reviewExpanded = false

    private var store: OneDayPluginSetupStore { session.store }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingL) {
                header
                content
            }
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.top, OneDayMetrics.spacingL)
            .padding(.bottom, OneDayMetrics.spacingL)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(DesignTokens.pageBackground)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .onAppear {
            session.syncModeFromState()
        }
        .task {
            // 打开 sheet 时状态还未知/连不上，先探明再给结论
            switch store.state {
            case .unknown, .unreachable:
                await session.probeIfNeeded(config: config, force: true)
            default:
                break
            }
        }
        .onChange(of: session.currentStepIndex) { _, newValue in
            if session.isBusy {
                session.lastStepIndex = newValue
            }
        }
        .onDisappear {
            session.clearFinishedRound()
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.medium))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(
                        width: OneDayMetrics.minTapTarget,
                        height: OneDayMetrics.minTapTarget
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.odPressable)
            .accessibilityLabel("关闭")
        }
    }

    private var title: String {
        if session.hasStarted, session.isDone, session.isReady {
            return "OneDay 插件已就绪"
        }
        if session.hasStarted, session.isBusy || session.isFailed {
            switch session.mode {
            case .install:
                return session.isFailed ? "插件安装没完成" : "正在安装插件"
            case .update:
                return session.isFailed ? "插件更新没完成" : "正在更新插件"
            case .enable:
                return session.isFailed ? "插件启用没完成" : "正在启用插件"
            }
        }
        switch store.state {
        case .ready:
            return "OneDay 插件已就绪"
        case .installedDisabled:
            return "启用 OneDay 插件？"
        case .updateAvailable:
            return "更新 OneDay 插件？"
        default:
            return "安装 OneDay 插件？"
        }
    }

    private var subtitle: String {
        if session.hasStarted, session.isDone, session.isReady {
            return "动态和点子现在可以用了。"
        }
        if session.hasStarted, session.isBusy {
            return "大约一分钟。可以关掉这一页，安装会继续，回来能接着看进度。"
        }
        if session.hasStarted, session.isFailed {
            return "没装上不要紧，聊天不受影响。下面是原因和出路。"
        }
        switch store.state {
        case .ready(let version):
            let base = "版本 \(version)，动态和点子都在用它。"
            if let summary = store.unavailableSummary {
                return base + summary + "。"
            }
            return base
        case .installedDisabled:
            return "插件已经在你的 Hermes 上，只是还没启用。启用后动态和点子就能用。"
        case .updateAvailable(let current, let target):
            return "当前 \(current)，新版本 \(target)。更新后动态和点子照常使用。"
        case .unreachable:
            return "暂时没连上你的 Hermes，先确认它在线。"
        case .unknown:
            return "正在确认你的 Hermes 上装没装插件。"
        case .notInstalled:
            return "动态和点子靠它在你的 Hermes 上工作。装好之前，聊天照常能用。"
        }
    }

    @ViewBuilder
    private var content: some View {
        if config == nil {
            noticeText("还没连上你的服务。先在设置里连上 Hermes，再回来装插件。")
            secondaryButton("知道了") { dismiss() }
        } else if session.hasStarted, session.isDone, session.isReady {
            stepsView
            primaryButton("好") { dismiss() }
        } else if session.hasStarted, session.isFailed, !session.isReady {
            stepsView
            failureView
        } else if session.hasStarted, session.isBusy {
            stepsView
            secondaryButton("先关掉，装好再看") { dismiss() }
        } else {
            switch store.state {
            case .ready:
                primaryButton("好") { dismiss() }
            case .unknown:
                // 探测已出结论但状态未知（如 Hermes 太旧
                // 没有插件管理面）：failure 有文案就摆出来，
                // 不许无限转圈
                if let failure = store.failure {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: OneDayMetrics.spacingS) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(DesignTokens.danger)
                                .accessibilityHidden(true)
                            Text(failure.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DesignTokens.primaryText)
                        }
                        Text(failure.message)
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.secondaryText)
                        if let detail = failure.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.caption.monospaced())
                                .foregroundStyle(DesignTokens.secondaryText)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(OneDayMetrics.spacingL)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner))
                    primaryButton(failure.actionTitle) {
                        Task { await session.probeIfNeeded(config: config, force: true) }
                    }
                } else {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        ProgressView().controlSize(.small)
                        Text("正在检查你的 Hermes…")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                secondaryButton("先不装") { dismiss() }
            case .unreachable(let message):
                noticeText(message)
                primaryButton("重新检查") {
                    Task { await session.probeIfNeeded(config: config, force: true) }
                }
                secondaryButton("先不装") { dismiss() }
            case .installedDisabled:
                // 已装未启用：一键启用，不重装、不走复核
                reviewNotes(
                    versionLine: nil,
                    restartLine: "启用后会重启一次 Hermes，进行中的回复会中断，大约一分钟。"
                )
                primaryButton("启用插件") { session.start(config: config) }
                secondaryButton("先不启用") { dismiss() }
            case .notInstalled:
                consentView(
                    versionLine: "版本 0.2.0",
                    firstTitle: "安装 OneDay 插件",
                    confirmTitle: "确认安装",
                    declineTitle: "先不装"
                )
            case .updateAvailable(_, let target):
                consentView(
                    versionLine: "更新到 \(target)",
                    firstTitle: "更新 OneDay 插件",
                    confirmTitle: "确认更新",
                    declineTitle: "先不更新"
                )
            }
        }
    }

    // MARK: 两步复核（bighelp 同款：第一击展开，第二击执行）

    @ViewBuilder
    private func consentView(
        versionLine: String,
        firstTitle: String,
        confirmTitle: String,
        declineTitle: String
    ) -> some View {
        if reviewExpanded {
            reviewNotes(
                versionLine: versionLine,
                restartLine: "装完会重启一次 Hermes，进行中的回复会中断，大约一分钟。"
            )
            .transition(.opacity)
        } else {
            stepsPreview
        }
        primaryButton(reviewExpanded ? confirmTitle : firstTitle) {
            if reviewExpanded {
                session.start(config: config)
            } else {
                withAnimation(
                    MotionTokens.resolved(
                        .easeInOut(duration: 0.35),
                        reduceMotion: reduceMotion
                    )
                ) {
                    reviewExpanded = true
                }
            }
        }
        secondaryButton(declineTitle) { dismiss() }
    }

    /// 复核区：一件事一卡，层级靠空间，不用边框
    private func reviewNotes(
        versionLine: String?,
        restartLine: String
    ) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingL) {
            if let versionLine {
                reviewRow(
                    symbol: "shippingbox",
                    title: versionLine,
                    detail: "标识 yyyyymmmmm/oneday-app/plugin/oneday，装到你的 Hermes 上，不动你手机里的数据。"
                )
            }
            reviewRow(
                symbol: "checkmark.shield",
                title: "先过安全扫描",
                detail: "Hermes 安装插件前会做安全扫描，被判定危险的代码会被拦下，装不进去。"
            )
            reviewRow(
                symbol: "arrow.clockwise",
                title: "会重启一次 Hermes",
                detail: restartLine
            )
            reviewRow(
                symbol: "bubble.left.and.bubble.right",
                title: "不装也能聊天",
                detail: "插件只管动态和点子。先不装，聊天和其它功能照常。"
            )
        }
        .padding(OneDayMetrics.spacingL)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner))
    }

    private func reviewRow(
        symbol: String,
        title: String,
        detail: String
    ) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingSM) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(width: OneDayMetrics.settingsIconColumnWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
    }

    /// 四步预告（HQ 同款：点之前先知道会发生什么）
    private var stepsPreview: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
            ForEach(Array(session.stepTitles.enumerated()), id: \.offset) { _, step in
                HStack(spacing: OneDayMetrics.spacingSM) {
                    Image(systemName: "circle")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(width: OneDayMetrics.settingsIconColumnWidth)
                        .accessibilityHidden(true)
                    Text(step)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            Text("大约一分钟，全程不用碰终端。")
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
                .padding(.leading, OneDayMetrics.settingsIconColumnWidth + OneDayMetrics.spacingSM)
        }
    }

    // MARK: 四步进度（逐个打勾/转圈，失败停在哪步标哪步）

    private var stepsView: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
            ForEach(Array(session.stepTitles.enumerated()), id: \.offset) { index, step in
                HStack(spacing: OneDayMetrics.spacingSM) {
                    stepIcon(index)
                        .frame(width: OneDayMetrics.settingsIconColumnWidth)
                    Text(step)
                        .font(.subheadline)
                        .foregroundStyle(
                            index <= session.currentStepIndex
                                ? DesignTokens.primaryText
                                : DesignTokens.secondaryText
                        )
                }
            }
        }
        .animation(
            MotionTokens.resolved(
                .easeInOut(duration: 0.35),
                reduceMotion: reduceMotion
            ),
            value: session.currentStepIndex
        )
    }

    @ViewBuilder
    private func stepIcon(_ index: Int) -> some View {
        if session.isFailed, index == session.currentStepIndex {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(DesignTokens.danger)
                .accessibilityLabel("这一步没完成")
        } else if index < session.currentStepIndex || session.isDone {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(DesignTokens.primaryText)
                .accessibilityLabel("已完成")
        } else if index == session.currentStepIndex, session.isBusy {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: "circle")
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
                .accessibilityHidden(true)
        }
    }

    // MARK: 失败（逐情形文案与出路来自 B 线 failure）

    @ViewBuilder
    private var failureView: some View {
        if let failure = store.failure {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(DesignTokens.danger)
                        .accessibilityHidden(true)
                    Text(failure.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                }
                Text(failure.message)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
                if let detail = failure.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(DesignTokens.secondaryText)
                        .textSelection(.enabled)
                }
            }
            .padding(OneDayMetrics.spacingL)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner))
            primaryButton(failure.actionTitle) {
                session.retry(config: config)
            }
        } else {
            noticeText("这一步没完成，原因没读出来。可以重试一次，聊天不受影响。")
            primaryButton("重试") {
                session.retry(config: config)
            }
        }
        secondaryButton("先关掉") { dismiss() }
    }

    // MARK: 小件

    private func noticeText(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(DesignTokens.secondaryText)
    }

    private func primaryButton(
        _ title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .buttonStyle(.odPrimary)
    }

    private func secondaryButton(
        _ title: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
    }
}
