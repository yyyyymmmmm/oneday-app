import LinkPresentation
import Observation
import OneDayDesign
import OneDayCore
import SwiftUI

/// 输入框草稿独立状态容器（P0 流畅度根治）：
/// 把高频变化的草稿文本从 11,000 行 `ChatView` 的 `@State` 中彻底剥离。
/// 只有直接读取 `composerStore.text` 的叶子子视图（输入行、斜杠/@ 面板）
/// 会在按键时重绘；`ChatView.body`、消息列表与 `feedChangeTracker` 零触发。
@MainActor
@Observable
final class ChatComposerStore {
    var text: String = ""
    let sendFlight = SendFlightDirector()
    var suggestedAccess: DeviceSourceID?

    /// 复用输入行的防抖，只识别明确询问。此处不访问设备、不改变授权。
    func updateAccessSuggestion(for settledDraft: String) {
        guard text == settledDraft, !text.isEmpty, text.utf8.count <= 240 else { return }
        let intent = ClientDeviceContextInjector.detectIntent(in: text)
        if intent.calendar { suggestedAccess = .calendar }
        else if intent.reminders { suggestedAccess = .reminders }
        else if intent.location { suggestedAccess = .location }
        else if suggestedAccess != nil { suggestedAccess = nil }
    }
}

/// 孤立的斜杠命令 / @提及 / 常驻分身面板槽位：
/// 内部直接观察 `composerStore.text`，不让 `ChatView.bottomBar` 读取输入文本。
struct ChatSlashMentionPaletteSlot: View {
    let composerStore: ChatComposerStore
    let accessApp: AppState?
    let activeResidents: [ResidentSubagent]
    let isLoadingMentionRoster: Bool
    let mentionProfilesProvider: () -> [ProfileItem]
    let onSlashCommand: (HermesSlashCommand) -> Void
    let onFocusAtEnd: () -> Void
    let onDismissResident: (ResidentSubagent) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let draft = composerStore.text
        let matched = HermesSlashCommand.matching(for: draft)
        let mention = matched.isEmpty ? ChatMentionQuery.activeQuery(in: draft) : nil
        let isVisible = !matched.isEmpty || mention != nil || !activeResidents.isEmpty

        Group {
            if !matched.isEmpty {
                ChatSlashCommandPaletteView(commands: matched, onSelect: onSlashCommand)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let mention {
                ChatMentionPaletteView(
                    query: mention.keyword,
                    profiles: mentionProfilesProvider(),
                    isLoading: isLoadingMentionRoster,
                    onSelect: { token in
                        composerStore.text = ChatMentionQuery.applyingMention(token, to: composerStore.text)
                        onFocusAtEnd()
                    },
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if !activeResidents.isEmpty {
                ResidentSubagentBarView(
                    agents: activeResidents,
                    onTapMention: { agent in
                        composerStore.text = ChatMentionQuery.applyingMention(agent.name, to: composerStore.text)
                        onFocusAtEnd()
                    },
                    onDismiss: onDismissResident,
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let accessApp, let source = composerStore.suggestedAccess, !draft.isEmpty {
                DeviceAccessSuggestion(appState: accessApp, source: source) {
                    composerStore.suggestedAccess = nil
                }
                .id(accessApp.accountGeneration)
            }
        }
        .animation(
            MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion),
            value: isVisible
        )
    }
}

/// 孤立的标准输入行（＋键 / ComposerTextView / 右端发送·停止·语音状态机）：
/// 内部直接观察 `composerStore.text` 并承载 300ms 链接预览防抖，
/// 确保每次按键只重算这一小块叶子视图。
struct ChatStandardComposerRowView: View {
    @Bindable var composerStore: ChatComposerStore
    let hasAttachments: Bool
    let checkingBudget: Bool
    let isStreaming: Bool
    /// 本线程有未落定轮次（思考/工具/出字任一阶段）：
    /// 长按模式菜单与忙时无障碍标签认它，不认 isStreaming
    /// （已出字才真，思考阶段也可选择引导/排队）
    var isBusy: Bool = false
    var canSteer: Bool = false
    let focusHandle: ComposerFocusHandle
    let linkPreviewProvider: LinkPreviewProvider
    let attachButtonView: AnyView
    let onFocusChange: (Bool) -> Void
    let onSend: () -> Void
    var onSendWithMode: ((BusyInputMode) -> Void)? = nil
    let onStop: () -> Void
    let onMicTap: (String) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var linkPreviewDebounceTask: Task<Void, Never>?
    @State private var charge: CGFloat = 0
    @GestureState private var pullDistance: CGFloat = 0
    private var sendFlight: SendFlightDirector { composerStore.sendFlight }

    private var canPickMode: Bool {
        isBusy && canSteer && BusySendPolicy.isPlainText(composerStore.text, hasAttachments: hasAttachments)
    }

    private var canSend: Bool {
        !composerStore.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || hasAttachments
    }

    private var trailingState: ComposerTrailingState {
        ComposerTrailingState.resolve(isStreaming: isStreaming, canSend: canSend)
    }

    var body: some View {
        ChatView.ComposerBarLayout(
            draft: composerStore.text,
            contentSizeCategory: dynamicTypeSize.contentSizeCategory
        ) {
            attachButtonView
            ComposerTextView(
                text: $composerStore.text,
                focusHandle: focusHandle,
                onFocusChange: onFocusChange,
                caretColor: UIColor(DesignTokens.accent),
                onHardwareReturn: { command in
                    guard canSend, !checkingBudget else { return }
                    if command, canPickMode, let onSendWithMode {
                        onSendWithMode(.queue)
                    } else {
                        onSend()
                    }
                }
            )
            trailingControl
        }
        // 为右上航线留出屏内空间，三个操作沿用同一槽位，发送后不会横跳。
        .padding(.trailing, 20)
        // 容器高硬钳：输入行容器不许越过胶囊硬上限
        // （与量测层内容封顶构成双钳；引用/附件条在
        // 卡层另计，不在此钳内）。
        .frame(maxHeight: ComposerLayout.maxCapsuleHeight(
            for: dynamicTypeSize.contentSizeCategory))
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: composerStore.text) { _, newValue in
            linkPreviewDebounceTask?.cancel()
            if composerStore.suggestedAccess != nil { composerStore.suggestedAccess = nil }
            linkPreviewDebounceTask = Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                linkPreviewProvider.detectAndFetch(from: newValue)
                composerStore.updateAccessSuggestion(for: newValue)
            }
        }
        .onDisappear {
            linkPreviewDebounceTask?.cancel()
            sendFlight.reset()
        }
        .onChange(of: canSend) { _, armed in
            if armed { sendFlight.reset() }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { sendFlight.reset() }
        }
    }

    /// 空输入出麦克风；有字出发送；生成中且空输入出停止。
    /// 单槽位切换，宽度不变。
    private var trailingControl: some View {
        let showStop = trailingState == .stop
        let showPlane = canSend || sendFlight.stage != .ready
        let pull = charge * (1 + min(pullDistance / 70, 1) * 0.9)
        return ZStack {
            // 与命中层分开，清稿、打开菜单或切换麦克风均不重建飞行图层。
            SendPaperPlaneGlyph(stage: sendFlight.stage, charge: pull, flight: sendFlight.flight,
                                armed: canSend)
                .opacity(showPlane && !checkingBudget ? 1 : 0)
                .animation(reduceMotion ? nil : SendFlightMotion.dock, value: showPlane)
                .zIndex(1)
            if canSend {
                sendButton
            } else if showStop {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: FrameworkIcon.miniGlyphSize, weight: .bold))
                        .foregroundStyle(DesignTokens.onAccent)
                        .frame(width: ComposerLayout.buttonHeight, height: ComposerLayout.buttonHeight)
                        .background(DesignTokens.accent, in: Circle())
                        .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
                .accessibilityLabel("停止生成")
            } else {
                micButton
            }
        }
        .frame(width: ComposerLayout.buttonHeight, height: ComposerLayout.buttonHeight)
    }

    /// 长按只覆盖本条消息。停止独立于发送方式。
    @ViewBuilder
    private var sendButton: some View {
        if canPickMode, let onSendWithMode {
            sendButtonCore
                .contextMenu {
                    Button {
                        onSendWithMode(.steer)
                    } label: {
                        Label("引导当前回复", systemImage: "arrow.turn.down.right")
                    }
                    .accessibilityIdentifier("composer.send.steer")
                    Button {
                        onSendWithMode(.queue)
                    } label: {
                        Label("排队发送", systemImage: "text.line.last.and.arrowtriangle.forward")
                    }
                    .accessibilityIdentifier("composer.send.queue")
                } preview: {
                    SendPaperPlaneGlyph(stage: .ready, charge: 0, flight: 0, armed: true)
                }
        } else {
            sendButtonCore
        }
    }

    // 由 Button 自己决定抬手是否触发。拖离按钮只释放按压动画，不提交消息。
    private struct PlanePressStyle: ButtonStyle {
        @Binding var charge: CGFloat
        let reduceMotion: Bool

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .onChange(of: configuration.isPressed) { _, pressed in
                    guard !reduceMotion else { charge = 0; return }
                    withAnimation(pressed ? SendFlightMotion.press : SendFlightMotion.chargeRelease) {
                        charge = pressed ? 1 : 0
                    }
                }
                .onDisappear { charge = 0 }
        }
    }

    private var sendButtonCore: some View {
        Button(action: onSend) {
            ZStack {
                Color.clear
                if checkingBudget {
                    ProgressView().controlSize(.small)
                        .tint(.white)
                        .frame(width: 36, height: 36)
                        .background(SendFlightPalette.idlePlate, in: Circle())
                }
            }
            .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlanePressStyle(charge: $charge, reduceMotion: reduceMotion))
        .simultaneousGesture(
            DragGesture(minimumDistance: 3).updating($pullDistance) { value, distance, _ in
                distance = hypot(value.translation.width, value.translation.height)
            }
        )
        .disabled(checkingBudget)
        .accessibilityLabel(
            checkingBudget ? "正在核对预算"
                : isBusy
                    ? (canPickMode ? "引导当前回复" : "排队发送")
                : "发送"
        )
    }

    private var micButton: some View {
        Button {
            onMicTap(composerStore.text)
        } label: {
            Image(systemName: "mic")
                .font(.system(
                    size: FrameworkIcon.composerGlyphSize,
                    weight: .regular
                ))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(
                    width: ComposerLayout.buttonHeight,
                    height: ComposerLayout.buttonHeight
                )
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
                .padding(
                    -(OneDayMetrics.minTapTarget - ComposerLayout.buttonHeight) / 2
                )
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel("语音输入")
    }
}

/// 发送区三件独立结构体（§373 结构性减深，2026-11-23）：
/// 原为 ChatView 的内联成员（bottomBar/inputBar/
/// composerCard），其组合类型在 ChatView 单类型内
/// 逐层内联展开——反射类型名实测嵌套深度 52/42/35、
/// 长度 37,379/28,357/25,874 字符；0.50.92/0.50.93
/// 真机启动闪退（§371/§373）定性＝ChatView 视图类
/// 型嵌套总深度贴悬崖，单点迁层只挪元数据递归耗尽
/// 点。本批把三段子树提取为自有 body 的独立 View
/// 结构体：ChatView 侧只余薄组装函数（依赖以值/
/// 绑定/闭包注入、ChatView 构建的子条经 AnyView
/// 擦除边界交付），父级类型表达式中三段各收为一
/// 个具名叶子，元数据实例化按结构体逐个分开求值、
/// 单串深度大幅下降。行为零改动：视图构成、修饰
/// 顺序、动画键、时序与原内联版逐字对应（搬移经
/// 脚本逐段替换＋diff 对账，见 §373.3）。

enum ComposerQueueNotice: Equatable {
    case paused
    case reconnecting(Int)

    @MainActor
    static func visible(held: Bool, ready: Bool, entries: @autoclosure () -> [ChatEntry]) -> Self? {
        if held { return .paused }
        guard !ready else { return nil }
        let count = entries().reduce(into: 0) { count, entry in
            guard entry.role == "user", !entry.sendFailed,
                  entry.sendState == .queued || entry.sendState == .pending,
                  !BusyModeStore.isSteerUnknown(entry.id),
                  !BusyModeStore.hasUnverifiedPreviousDelivery(entry.id) else { return }
            count += 1
        }
        return count == 0 ? nil : .reconnecting(count)
    }
}

/// The native host already tracks the keyboard, dock and top bar. Publish their
/// available span after layout so a prompt never starts a second keyboard animation.
@MainActor @Observable
final class ChatPromptViewport {
    private(set) var height: CGFloat?
    @ObservationIgnored private var pending: CGFloat?

    func update(_ proposed: CGFloat) {
        guard proposed.isFinite, proposed > 0 else { return }
        let next = floor(proposed)
        if pending != nil { pending = next; return }
        guard next != height else { return }
        pending = next
        DispatchQueue.main.async { [weak self] in
            guard let self, let latest = self.pending else { return }
            self.pending = nil
            if self.height != latest { self.height = latest }
        }
    }
}

/// Short prompts take their own height. Longer requests share one scroll area,
/// leaving the composer fixed below and part of the conversation visible above.
private struct ChatPromptShelf<Content: View>: View {
    let composerHeight: CGFloat
    @ViewBuilder let content: Content
    @Environment(ChatPromptViewport.self) private var viewport: ChatPromptViewport?
    @State private var measured: CGFloat?

    var body: some View {
        let room = (viewport?.height ?? 0) - composerHeight - 2 * OneDayMetrics.spacingS
        let limit = max(OneDayMetrics.minTapTarget, floor(room * 0.66))
        ScrollView {
            VStack(spacing: OneDayMetrics.spacingS) {
                content
            }
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { proxy in
                ceil(proxy.size.height)
            } action: { height in
                measured = height
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .frame(height: min(measured ?? OneDayMetrics.minTapTarget, limit))
        .contentShape(Rectangle())
        .accessibilityIdentifier("chat.composer.prompts")
    }
}

/// 发送区整栈（§257 起两承载共用）：条带行＋回底
/// 钮行＋朗读播放条＋输入舱（ChatInputBarView）＋
/// D3 编辑确认框（§352，自 0.50.88 起挂本子树）。
/// 依赖全数由 ChatView.bottomBar 组装函数注入。
struct ChatBottomBarView: View {
    var showsArrowRow: Bool
    var onScrollToBottom: () -> Void
    var importRetryBarView: AnyView?
    var importRetrySessionID: String?
    var queueNoticeView: AnyView?
    var errorBannerView: AnyView?
    var errorMessageValue: String?
    var noticeBarView: AnyView?
    var noticeID: UUID?
    var showsBackToBottomButton: Bool
    var scrollToBottomButtonView: AnyView?
    var speechBarVisible: Bool
    var speechPlaybackBarView: AnyView?
    var promptThreadID: UUID? = nil
    var vaultBanner: AnyView? = nil
    var approvalZoneVisible: Bool = false
    var approvalZoneView: AnyView?
    var slashCommandPaletteVisible: Bool = false
    var slashCommandPaletteView: AnyView? = nil
    var slashCommandPaletteSlot: AnyView? = nil
    var liveRunDockVisible: Bool = false
    var liveRunDockView: AnyView? = nil
    // 输入舱段依赖（透传下两件结构体）
    var dictation: DictationController
    var dictationFailureBarView: AnyView?
    var dictationNoticeBarView: AnyView?
    var editBannerArmed: Bool
    var onCancelEditSent: () -> Void
    var quoteBarView: AnyView?
    var feedQuoteBarView: AnyView?
    var sourceQuoteBarView: AnyView?
    var attachmentsCount: Int
    var attachmentsStripView: AnyView?
    var linkPreviewMetadata: LPLinkMetadata?
    var onRemoveLinkPreview: () -> Void
    var quoteSlotOccupied: Bool
    var composerRowView: AnyView
    var composerShape: AnyShape
    var onComposerTap: () -> Void
    @Binding var composerCapsuleHeight: CGFloat
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    @ViewBuilder private var accessories: some View {
        if let vaultBanner { vaultBanner.padding(.horizontal, 12) }
        if let importRetryBarView {
            importRetryBarView
                .transition(.opacity)
        }
        if let queueNoticeView { queueNoticeView.transition(.opacity) }
        if let errorBannerView {
            errorBannerView
                // 0.25.0（动效专包）：错误/提示条进出
                // 原为无过渡硬入硬出（高度跳变）——补
                // opacity 过渡，高度与淡入同走下方
                // swap 容器动画（单调无过冲，与回到底
                // 部钮同口径）
                .transition(.opacity)
        }
        if let noticeBarView {
            noticeBarView
                .transition(.opacity)
        }
        // 回底钮行（§124 三代落位）：输入舱正上方
        // 一行、右对齐承载——钮底缘与输入舱顶缘之
        // 间只隔本栈 spacingS（既有 gap 口径），整
        // 段随发送区被系统安全区顶起，键盘升/降两
        // 态落位由构造恒成立、零几何推算；命中域
        // 是布局流内的真实帧，恒在宿主 bounds 内
        // （P-20 正案）。显隐由本行的存在承载：行
        // 高（44 命中域）＋间距的变化随下方容器
        // swap 动画与错误/提示条同口径滑动；显隐
        // 抖动的护栏在判定层（迟滞双阈值，0.36.5
        // 钉死；末条事实信号已于 §135 退役、显隐
        // 改几何单源），不靠把钮逐出布局流——三
        // 轮浮层落位病史见 DESIGN §124
        if showsArrowRow, let scrollToBottomButtonView {
            scrollToBottomButtonView
                .frame(maxWidth: .infinity, alignment: .center)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
        // 朗读播放条（台账 183）：输入舱装配的
        // 一员（本栈内、舱正上方一行），非 overlay
        // 野挂——舱高账与落位随栈自洽。显隐/文案
        // 只读 SpeechPlayer 既有可观察面（Core 状
        // 态机派生 showsPlaybackBar/playbackBar-
        // Text），不新开状态通道；手动朗读与自动
        // 朗读同走状态机、同一条出口
        if speechBarVisible, let speechPlaybackBarView {
            speechPlaybackBarView
                .transition(.opacity)
        }
        if approvalZoneVisible, let approvalZoneView {
            approvalZoneView
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .transition(.opacity)
        }
        if let slashCommandPaletteSlot {
            slashCommandPaletteSlot
        } else if slashCommandPaletteVisible, let slashCommandPaletteView {
            slashCommandPaletteView
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        if liveRunDockVisible, let liveRunDockView {
            liveRunDockView
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    var body: some View {
        VStack(spacing: OneDayMetrics.spacingS) {
            if vaultBanner != nil || approvalZoneVisible || liveRunDockVisible {
                ChatPromptShelf(composerHeight: composerCapsuleHeight) { accessories }
                    .id(promptThreadID)
            } else {
                accessories
            }
            ChatInputBarView(
                dictation: dictation,
                dictationFailureBarView: dictationFailureBarView,
                dictationNoticeBarView: dictationNoticeBarView,
                editBannerArmed: editBannerArmed,
                onCancelEditSent: onCancelEditSent,
                quoteBarView: quoteBarView,
                feedQuoteBarView: feedQuoteBarView,
                sourceQuoteBarView: sourceQuoteBarView,
                attachmentsCount: attachmentsCount,
                attachmentsStripView: attachmentsStripView,
                linkPreviewMetadata: linkPreviewMetadata,
                onRemoveLinkPreview: onRemoveLinkPreview,
                quoteSlotOccupied: quoteSlotOccupied,
                composerRowView: composerRowView,
                composerShape: composerShape,
                onComposerTap: onComposerTap,
                composerCapsuleHeight: $composerCapsuleHeight
            )
        }
        .fixedSize(horizontal: false, vertical: true)
        // 辅助条向上占位。父级事务不移动底部输入行；引用、附件和按钮各自在局部过渡。
        .transaction { $0.animation = nil }
        // D3 编辑确认（DESIGN §352）2026-12-06 起改由 ChatView
        // 页面根挂居中缩放模糊弹窗（BlurScaleDialog）——整页
        // 退后须挂在页面根上，输入舱子树里挂不出背景退后
    }
}

/// 输入舱（§176 栈间距归零）：语音失败/提示条
/// （SmoothExpand 两段）＋输入舱卡（ChatComposer-
/// CardView）＋卡帧回报 background。依赖由
/// ChatBottomBarView 透传。
struct ChatInputBarView: View {
    var dictation: DictationController
    var dictationFailureBarView: AnyView?
    var dictationNoticeBarView: AnyView?
    // 卡段依赖（透传 ChatComposerCardView）
    var editBannerArmed: Bool
    var onCancelEditSent: () -> Void
    var quoteBarView: AnyView?
    var feedQuoteBarView: AnyView?
    var sourceQuoteBarView: AnyView?
    var attachmentsCount: Int
    var attachmentsStripView: AnyView?
    var linkPreviewMetadata: LPLinkMetadata?
    var onRemoveLinkPreview: () -> Void
    var quoteSlotOccupied: Bool
    var composerRowView: AnyView
    var composerShape: AnyShape
    var onComposerTap: () -> Void
    @Binding var composerCapsuleHeight: CGFloat

    var body: some View {
        // §176（2026-11-12，气泡间距收口）：栈间距归
        // 零——旧 spacingS 下两层 SmoothExpand 折叠高
        // 为 0 也照收两份间距（16pt，诊断九环第 8
        // 环），且任一条展开时，隐藏的另一层仍在替它
        // 收费（单条展开时条→卡实距 16）。改法：间距
        // 改由展开条自带底边距承载（见两处条注），收
        // 起时随帧高 0 被裁剪、不计费；展开时恒隔
        // spacingS，与旧口径同值
        VStack(spacing: 0) {
            // 0.36.6（§71）：语音失败行与到限提示行——
            // 三段式文案（发生了什么＋影响＋怎么办），
            // 权限被拒在此给「去设置」降级路（续编 S4）
            // §176：底边距长在条本体上——SmoothExpand
            // 的实测高含它、展开帧高含它；收起帧高 0
            // 时一并裁掉（见栈头注）
            SmoothExpand(isExpanded: dictation.failure != nil) {
                if let dictationFailureBarView {
                    dictationFailureBarView
                }
            }
            SmoothExpand(isExpanded: dictation.notice != nil) {
                if let dictationNoticeBarView {
                    dictationNoticeBarView
                }
            }
            // 输入卡使用系统玻璃，消息滑入卡后的柔化由列表底缘负责。
            ChatComposerCardView(
                editBannerArmed: editBannerArmed,
                onCancelEditSent: onCancelEditSent,
                quoteBarView: quoteBarView,
                feedQuoteBarView: feedQuoteBarView,
                sourceQuoteBarView: sourceQuoteBarView,
                attachmentsCount: attachmentsCount,
                attachmentsStripView: attachmentsStripView,
                linkPreviewMetadata: linkPreviewMetadata,
                onRemoveLinkPreview: onRemoveLinkPreview,
                quoteSlotOccupied: quoteSlotOccupied,
                composerRowView: composerRowView,
                composerShape: composerShape,
                onComposerTap: onComposerTap,
                composerCapsuleHeight: $composerCapsuleHeight
            )
                // 背景跨过输入卡到标签栏之间的底部间距。
                .background {
                    BottomControlBackdrop()
                        .padding(.horizontal, -OneDayMetrics.spacingSM)
                        .padding(.bottom, -OneDayMetrics.spacingS)
                }
                // 单独发布输入卡的全局边界，整栈高度由宿主量测。
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: ComposerCardFrameKey.self,
                            value: proxy.frame(in: .global)
                        )
                    }
                }
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        // 0.36.27（§97 件二）：顶 padding 收一档
        // spacingS 8 → spacingXS 4（卡上外距，与列表
        // 底 contentMargins 同步，链总量 32 → 24）
        // §176：顶 padding 归零（本行删除）——气泡→
        // 输入舱卡顶的边距单点归列表底 contentMar-
        // gins 一处（见列表侧 §176 注），本处不再计量
        .padding(.bottom, OneDayMetrics.spacingS)
        // 提议链断环（0.2.5 根因注，§9）：本 VStack 的高度
        // 只认内容，不许把外层提议透传给胶囊
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 输入舱卡（0.36.19 入舱，§84）：玻璃卡的承载层——
/// 待发送引用块（有则显）、待发附件条（有则显）自
/// 上而下各带一条发丝分隔线、输入行（composerRow，
/// 标准行/录音条两态）在下，一张卡。
/// 0.4.1–0.36.18 引用条是输入舱外的一张独立浮卡，
/// 用户 2026-11-11 00:24 点题「一个在输入框里面，
/// 一个在外面」不对——对照 Muse 本体：引用嵌在输
/// 入舱内（引用块在上、分隔线、打字行在下）。
/// 高度核算：舱高＝引用块＋分隔线＋输入行整卡实测
/// （本层的 onGeometryChange 回写喂玻璃圆角连续半
/// 径）；输入行内部的文本量测与 6 行封顶只管文本
/// 域本身（ComposerLayout/ComposerBarLayout 口径
/// 不变），引用块高计入舱高、不挤占打字行数
/// 依赖由 ChatInputBarView 透传（源头 ChatView
/// 组装函数）：引用条/附件条/输入行本体仍由
/// ChatView 构建、经 AnyView 交付；卡内构成与
/// 修饰逐字沿原 composerCard。
struct ChatComposerCardView: View {
    var editBannerArmed: Bool
    var onCancelEditSent: () -> Void
    var quoteBarView: AnyView?
    var feedQuoteBarView: AnyView?
    var sourceQuoteBarView: AnyView?
    var attachmentsCount: Int
    var attachmentsStripView: AnyView?
    var linkPreviewMetadata: LPLinkMetadata?
    var onRemoveLinkPreview: () -> Void
    var quoteSlotOccupied: Bool
    var composerRowView: AnyView
    var composerShape: AnyShape
    var onComposerTap: () -> Void
    @Binding var composerCapsuleHeight: CGFloat

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    private var separator: some View {
        Rectangle().fill(DesignTokens.separator).frame(height: 1)
            .padding(.horizontal, OneDayMetrics.spacingSM)
    }

    private var auxiliaryTransition: AnyTransition {
        .modifier(active: QuoteReveal(progress: 0), identity: QuoteReveal(progress: 1))
    }

    private func revealAnimation(showing: Bool) -> Animation? {
        reduceMotion ? nil : .timingCurve(0.25, 0.10, 0.25, 1.0, duration: showing ? 0.34 : 0.28)
    }

    var body: some View {
        VStack(spacing: 0) {
            // D3（DESIGN §352）：编辑横幅与引用块同
            // 位同式（卡根直接子级＋分隔线同进同
            // 出）——在场即编辑态在武装
            EditSentBannerSlot(
                isArmed: editBannerArmed,
                onCancel: onCancelEditSent
            )
            VStack(spacing: 0) {
                if quoteSlotOccupied {
                    VStack(spacing: 0) {
                        if let quoteBarView {
                            quoteBarView
                        } else if let feedQuoteBarView {
                            feedQuoteBarView
                        } else if let sourceQuoteBarView {
                            sourceQuoteBarView
                        }
                        separator
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(auxiliaryTransition)
                }
            }
            .animation(reduceMotion ? nil : .timingCurve(0.23, 1, 0.32, 1, duration: 0.12), value: quoteSlotOccupied)
            VStack(spacing: 0) {
                if let linkPreviewMetadata {
                    VStack(spacing: 0) {
                        LinkPreviewCardView(metadata: linkPreviewMetadata, onRemove: onRemoveLinkPreview)
                        separator
                    }
                    .transition(auxiliaryTransition)
                }
            }
            .animation(revealAnimation(showing: linkPreviewMetadata != nil), value: linkPreviewMetadata != nil)

            VStack(alignment: .leading, spacing: 0) {
                if let attachmentsStripView {
                    VStack(alignment: .leading, spacing: 0) {
                        attachmentsStripView
                        separator
                    }
                    .transition(auxiliaryTransition)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(revealAnimation(showing: attachmentsCount > 0), value: attachmentsCount)
            composerRowView
        }
        // 点按输入卡的空白区域也要聚焦文本视图，避免只有文字区域能唤起键盘。
        .background {
            Color.clear
                .contentShape(composerShape)
                .onTapGesture {
                    onComposerTap()
                }
        }
        .background { Color.clear.glassEffect(.regular, in: composerShape) }
        // 实测高在布局周期内回写（0.3.5，§20）：只喂玻
        // 璃圆角的连续半径（见 composerShape），高度本
        // 身不经任何动画——形态切换一帧落定。回写点
        // 0.4.1–0.36.18 在 composerRow 上（只量输入行），
        // 0.36.19 起上移卡层量整卡（引用块计入舱高）；
        // 0.2.6–0.3.4 的离散形状动画已整条撤销（理由见
        // standardComposerRow 沿革注）
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { _, newHeight in
            if abs(newHeight - composerCapsuleHeight) > 0.5 {
                composerCapsuleHeight = newHeight
            }
        }
    }
}

/// 内容按完整字号排版，只改变辅助区参与布局的高度。
nonisolated private struct QuoteReveal: ViewModifier, Animatable {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        QuoteRevealLayout(progress: progress) {
            content
        }
        .clipped()
        .opacity(Double(progress))
    }
}

private struct QuoteRevealLayout: Layout {
    let progress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: .init(width: bounds.width, height: nil))
    }
}

/// 输入卡的全局边界。底缘注册使用输入区宿主的实际布局。
struct ComposerCardFrameKey: PreferenceKey {
    static var defaultValue: CGRect { .zero }
    static func reduce(
        value: inout CGRect, nextValue: () -> CGRect
    ) {
        let next = nextValue()
        if next.height > 0 { value = next }
    }
}
