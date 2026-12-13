import Combine
import OneDayCore
import OneDayDesign
import SwiftUI

/// The reader sits directly on the chat background, including custom page colors.
private func processText(_ contrast: ColorSchemeContrast) -> Color {
    contrast == .increased ? DesignTokens.pageText : DesignTokens.pageHint
}

/// 过程折叠 chevron（2026-12-06）：单一「›」随展开
/// 旋转 90° 朝下，与 iOS 原生 DisclosureGroup／ChatGPT
/// 同式——旧形态在 chevron.right／chevron.down 两个
/// 符号间硬切，展开收起时箭头瞬跳、不跟行高动画
struct ProcessDisclosureChevron: View {
    let expanded: Bool
    @Environment(\.layoutDirection) private var direction
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(processText(contrast))
            .rotationEffect(.degrees(expanded ? 90 : direction == .rightToLeft ? 180 : 0))
            .accessibilityHidden(true)
    }
}

/// 过程一步：思考段、工具步或旁白段。直播与落定
/// 同从有序部件派生（2026-12-05 有序部件重构）——
/// 322：正文段永不进折叠，旁白段各成一泡；折叠
/// 只放服务端摘要（思考原文移出）＋工具步。
struct ProcessInlineStep: Identifiable {
    enum Kind {
        case thought
        case progress
    }

    let id: String
    let kind: Kind
    let text: String
    let detail: String?
    let at: Date?
    /// 工具步小图标（按工具类别；思考/旁白为 nil）
    var symbol: String? = nil
    /// 工具步失败（HQ oneLine meta 红字计数源）
    var failed: Bool = false

    /// 工具类别 → SF Symbol（DeepSeek「搜索到 N 个网页」
    /// 放大镜、「已浏览」文档同式）
    static func symbol(forToolName name: String?) -> String {
        switch ToolCardClassifier.category(forToolName: name ?? "") {
        case .search: return "magnifyingglass"
        case .browser: return "doc.text"
        case .file: return "doc"
        case .terminal: return "terminal"
        case .memory: return "bookmark"
        case .vision: return "eye"
        case .desktop: return "desktopcomputer"
        default: return "puzzlepiece.extension"
        }
    }

    init(
        id: String, kind: Kind, text: String, detail: String?,
        at: Date?, symbol: String? = nil, failed: Bool = false
    ) {
        self.id = id; self.kind = kind; self.text = text
        self.detail = detail; self.at = at
        self.symbol = symbol; self.failed = failed
    }

    /// Core 单一 RowBuilder 步 → 呈现步（组装决定
    /// 只在 ChatRowBuilder，此处只补图标与本地化细节）。
    init(_ step: ChatProcessStep) {
        self.init(
            id: step.id,
            kind: step.kind == .thought ? .thought : .progress,
            text: step.text,
            detail: step.failed
                ? Self.toolDetail(
                    Self.stripFailedMark(step.detail),
                    failed: true
                )
                : step.detail,
            at: Date(
                timeIntervalSinceReferenceDate: step.at
            ),
            symbol: step.kind == .progress && step.toolName != nil
                ? Self.symbol(forToolName: step.toolName) : nil,
            failed: step.failed
        )
    }

    static func steps(
        from summary: ChatProcessSummary?
    ) -> [ProcessInlineStep] {
        summary?.steps.map(ProcessInlineStep.init) ?? []
    }

    static func stripFailedMark(_ detail: String?) -> String? {
        guard let detail else { return nil }
        let cleaned = detail
            .replacingOccurrences(of: " · 未成功", with: "")
            .replacingOccurrences(of: "未成功", with: "")
        return cleaned.isEmpty ? nil : cleaned
    }

    static func toolDetail(_ summary: String?, failed: Bool) -> String? {
        guard failed else { return summary }
        let message = L10n.string("未成功")
        guard let summary, !summary.isEmpty else { return message }
        return "\(summary) · \(message)"
    }
}

/// 公开思考内容和工具共用一个原位阅读区。高度随文字、字号和可用空间变化。
struct ProcessInlineContentView: View {
    let steps: [ProcessInlineStep]
    let emptyText: String
    var followLive: Bool = false
    var initialViewportHeight: CGFloat = 0

    @Environment(\.processInlineReader) private var storedReader
    @Environment(\.activeProcessStepIDs) private var activeStepIDs
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var localReader = ProcessInlineReadingState()
    @State private var availableHeight: CGFloat = 0

    var body: some View {
        let line = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith:
            UITraitCollection(preferredContentSizeCategory: typeSize.contentSizeCategory)).lineHeight
        ProcessInlineViewport(
            document: ProcessInlineDocument(steps: steps, emptyText: emptyText, typeSize: typeSize, scheme: scheme, contrast: contrast,
                                             activeStepIDs: followLive && !reduceMotion && !voiceOver ? activeStepIDs : []),
            reader: storedReader ?? localReader, live: followLive,
            reduceMotion: reduceMotion, voiceOver: voiceOver, softenEdges: contrast != .increased && !voiceOver,
            limit: ProcessInlineMetrics.limit(viewport: availableHeight > 0 ? availableHeight : initialViewportHeight, lineHeight: line),
            availableHeight: $availableHeight
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum ProcessInlineMetrics {
    /// A small landscape or keyboard-constrained list needs room for chat.
    /// Larger type gets a larger share, still leaving the outer list usable.
    nonisolated static let latestGutter: CGFloat = 50
    nonisolated static let baseSymbolWidth: CGFloat = 12
    nonisolated static func symbolWidth(for category: UIContentSizeCategory) -> CGFloat {
        UIFontMetrics(forTextStyle: .caption2).scaledValue(for: baseSymbolWidth,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
    }
    nonisolated static func limit(viewport: CGFloat, lineHeight: CGFloat) -> CGFloat {
        let line = max(12, ceil(lineHeight))
        guard viewport.isFinite, viewport > 0 else { return line * 10 }
        let fraction = min(0.58, 0.36 + max(0, line - 18) * 0.009)
        let desired = max(3 * line, viewport * fraction)
        return floor(max(44, min(12 * line, viewport * 0.65, desired)))
    }
}

extension EnvironmentValues {
    @Entry var processInlineReader: ProcessInlineReadingState? = nil
}

/// Owned by the row ledger. Hosting cells may be replaced while the user
/// reads earlier steps. Keep only a position, never any of the step text.
@MainActor
final class ProcessInlineReadingState {
    private(set) var follows = false
    private(set) var offset: CGFloat = 0
    private var live: Bool?
    private var settledAtEnd = false
    private var anchor: (id: String, inset: CGFloat)?

    func configure(live: Bool) {
        guard self.live != live else { return }
        let settling = self.live == true && !live
        self.live = live
        // The settled document can have a different length and step IDs.
        // Retain the reader's edge or anchor until they move or collapse it.
        settledAtEnd = settling && follows
        follows = live
        if settling { return }
        offset = 0
        anchor = nil
    }

    func pause(at y: CGFloat, origins: [String: CGFloat]) {
        follows = false
        settledAtEnd = false
        offset = max(0, y)
        let top = origins.filter { $0.value <= offset + 0.5 }.max { $0.value < $1.value }
        anchor = top.map { ($0.key, offset - $0.value) }
    }

    func resume() {
        follows = live == true
        anchor = nil
    }

    func restoredOffset(origins: [String: CGFloat], maximum: CGFloat) -> CGFloat {
        if settledAtEnd { return maximum }
        let restored = anchor.flatMap { entry in origins[entry.id].map { $0 + entry.inset } }
        return min(maximum, max(0, restored ?? offset))
    }
}

private struct ProcessInlineDocument: Equatable {
    let steps: [ProcessInlineStep]
    let emptyText: String
    let typeSize: DynamicTypeSize
    let scheme: ColorScheme
    let contrast: ColorSchemeContrast
    let activeStepIDs: Set<String>

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.typeSize == rhs.typeSize && lhs.scheme == rhs.scheme && lhs.contrast == rhs.contrast && lhs.emptyText == rhs.emptyText
            && lhs.activeStepIDs == rhs.activeStepIDs
            && lhs.steps.elementsEqual(rhs.steps) { a, b in
                a.id == b.id && a.kind == b.kind && a.text == b.text && a.detail == b.detail
                    && a.symbol == b.symbol && a.failed == b.failed
            }
    }

    private struct Origins: PreferenceKey {
        static var defaultValue: [String: CGFloat] { [:] }
        static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
            value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
        }
    }

    @MainActor func content(onOrigins: @escaping ([String: CGFloat]) -> Void) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
            if steps.isEmpty {
                Text(emptyText).font(.subheadline).foregroundStyle(processText(contrast))
            }
            ForEach(steps) { step in
                ProcessInlineStepBlock(step: step, thoughtAsPlaceholder: step.kind == .thought && step.text.isEmpty)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: Origins.self,
                                value: [step.id: geometry.frame(in: .named("inlineSteps")).minY])
                        }
                    }
            }
        }
        .coordinateSpace(name: "inlineSteps")
        .onPreferenceChange(Origins.self, perform: onOrigins)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        // Put the indent inside the document so a drag in the left margin
        // scrolls the same text as a drag on a paragraph.
        .padding(.leading, OneDayMetrics.bubblePaddingH + OneDayMetrics.spacingSM)
        .textSelection(.enabled)
        .environment(\.dynamicTypeSize, typeSize)
        .environment(\.colorScheme, scheme)
        .environment(\.activeProcessStepIDs, activeStepIDs)
    }
}

private struct ProcessInlineViewport: UIViewControllerRepresentable {
    let document: ProcessInlineDocument
    let reader: ProcessInlineReadingState
    let live: Bool
    let reduceMotion: Bool
    let voiceOver: Bool
    let softenEdges: Bool
    let limit: CGFloat
    @Binding var availableHeight: CGFloat

    func makeUIViewController(context: Context) -> ProcessInlineScrollController {
        let controller = ProcessInlineScrollController()
        updateUIViewController(controller, context: context)
        return controller
    }

    func updateUIViewController(_ controller: ProcessInlineScrollController, context: Context) {
        controller.onAvailableHeight = { [binding = $availableHeight] height in
            if abs(binding.wrappedValue - height) > 0.5 { binding.wrappedValue = height }
        }
        controller.softenEdges = softenEdges
        controller.update(document: document, reader: reader, live: live,
                          reduceMotion: reduceMotion, voiceOver: voiceOver)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController controller: ProcessInlineScrollController,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: min(limit, controller.measuredHeight(width: width)))
    }

    static func dismantleUIViewController(_ controller: ProcessInlineScrollController, coordinator: ()) {
        controller.detach()
    }
}

/// The list owns a new outward drag at a document boundary. UIKit keeps
/// the chosen owner until the finger lifts.
final class ProcessReadingScrollView: UIScrollView {
    func canPan(_ velocity: CGPoint) -> Bool {
        let end = contentSize.height - bounds.height
        guard isScrollEnabled, end > 0.5 else { return false }
        if velocity == .zero { return contentOffset.y > 0.5 && contentOffset.y < end - 0.5 }
        guard abs(velocity.y) > abs(velocity.x) else { return false }
        return velocity.y > 0 ? contentOffset.y > 0.5 : contentOffset.y < end - 0.5
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            var movement = panGestureRecognizer.velocity(in: self)
            let translation = panGestureRecognizer.translation(in: self)
            if abs(movement.y) < 5, abs(translation.y) > abs(translation.x) { movement = translation }
            guard canPan(movement) else { return false }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}


/// A single native scroll surface. The inner hosting controller measures the
/// same stack it displays. Its document is never shortened to a step suffix.
final class ProcessInlineScrollController: UIViewController, UIScrollViewDelegate {
    let scroll = ProcessReadingScrollView()
    private let host = UIHostingController(rootView: AnyView(EmptyView()))
    private let latest = UIButton(type: .system)
    private let positionMark = UIView()
    private let edgeMask = CAGradientLayer()
    var softenEdges = true
    private var document: ProcessInlineDocument?
    private var reader = ProcessInlineReadingState()
    private var live = false
    private var reduceMotion = false
    private var voiceOver = false
    private var positioned = false
    private var interacting = false
    private var layingOut = false
    private var origins: [String: CGFloat] = [:]
    private var fitted: CGSize?
    private var outerObservations: [NSKeyValueObservation] = []
    private weak var outer: UICollectionView?
    private weak var readingOwner: ChatRootViewController?
    private var reportedHeight: CGFloat = 0
    var onAvailableHeight: ((CGFloat) -> Void)?
    private var link: CADisplayLink?
    private var maximum: CGFloat { max(0, scroll.contentSize.height - scroll.bounds.height) }
    private var nearBottom: Bool {
        // A few points of overflow must remain readable even on a very slow drag.
        maximum - scroll.contentOffset.y <= min(8, maximum * 0.12)
    }
    private var touching: Bool { interacting || scroll.isDragging || scroll.isDecelerating }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        scroll.accessibilityIdentifier = "chat.turnSteps.viewport"
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = false
        scroll.isDirectionalLockEnabled = true
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.scrollsToTop = false
        scroll.delegate = self
        view.addSubview(scroll)
        addChild(host)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        scroll.addSubview(host.view)
        host.didMove(toParent: self)
        latest.setImage(UIImage(systemName: "arrow.down"), for: .normal)
        latest.tintColor = DesignTokens.UI.settingsText
        latest.backgroundColor = DesignTokens.UI.settingsSurface
        latest.layer.cornerRadius = 22
        latest.accessibilityIdentifier = "chat.turnSteps.latest"
        latest.accessibilityLabel = L10n.string("回到最新")
        latest.addTarget(self, action: #selector(jumpToLatest), for: .touchUpInside)
        latest.isHidden = true
        view.addSubview(latest)
        positionMark.accessibilityIdentifier = "chat.turnSteps.position"
        positionMark.isUserInteractionEnabled = false
        positionMark.isAccessibilityElement = false
        positionMark.backgroundColor = DesignTokens.UI.pageHint
        positionMark.layer.cornerRadius = 1.5
        positionMark.isHidden = true
        view.addSubview(positionMark)
    }

    fileprivate func update(document: ProcessInlineDocument, reader: ProcessInlineReadingState,
                            live: Bool, reduceMotion: Bool, voiceOver: Bool) {
        loadViewIfNeeded()
        let newReader = self.reader !== reader
        if newReader || self.live != live {
            stopFollowing()
            if newReader {
                origins = [:]
                interacting = false
            }
            self.reader = reader
            self.live = live
            reader.configure(live: live)
            positioned = false
        }
        self.reduceMotion = reduceMotion
        if voiceOver && reader.follows {
            // A reused controller can already be running VoiceOver when a
            // new turn opens. Never inherit the previous document's offset.
            reader.pause(at: newReader ? 0 : scroll.contentOffset.y, origins: newReader ? [:] : origins)
        }
        self.voiceOver = voiceOver
        if self.document != document {
            self.document = document
            fitted = nil
            host.rootView = AnyView(document.content { [weak self] origins in
                guard let self, origins != self.origins else { return }
                self.origins = origins
                if !self.reader.follows { self.view.setNeedsLayout() }
            })
        }
        view.setNeedsLayout()
    }

    /// Use the same text column for a live, settled or reopened document.
    /// Showing the button never rewraps a line or covers a selected word.
    private func documentWidth(in width: CGFloat) -> CGFloat {
        max(1, width - ProcessInlineMetrics.latestGutter)
    }

    func measuredHeight(width availableWidth: CGFloat) -> CGFloat {
        let width = documentWidth(in: availableWidth)
        if let fitted, fitted.width == width { return fitted.height }
        let natural = host.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        let height = max(1, ceil(natural.height))
        fitted = CGSize(width: width, height: height)
        return height
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.width > 0, view.bounds.height > 0 else { return }
        measureAvailableSpace()
        layingOut = true
        scroll.frame = view.bounds
        let height = measuredHeight(width: view.bounds.width)
        let size = CGSize(width: view.bounds.width, height: height)
        host.view.frame = CGRect(x: 0, y: 0, width: documentWidth(in: size.width), height: height)
        if scroll.contentSize != size { scroll.contentSize = size }
        let overflows = maximum > 0.5
        if scroll.isScrollEnabled != overflows {
            scroll.isScrollEnabled = overflows
            // UIKit may cancel a drag without a deceleration callback when
            // resize, settling or keyboard dismissal makes the document fit.
            if !overflows { interacting = false }
        }
        latest.frame = CGRect(x: max(0, view.bounds.width - 46), y: max(0, view.bounds.height - 46),
                              width: 44, height: 44)
        layingOut = false
        updateEdges()
        guard !touching else { return }
        if reader.follows {
            follow(animated: positioned)
        } else {
            stopFollowing()
            move(to: reader.restoredOffset(origins: origins, maximum: maximum))
        }
        positioned = true
        updateLatest()
    }

    /// The collection view's insets include the composer and keyboard. Ignore
    /// ordinary outer scroll offsets, which change on every drag frame.
    private func measureAvailableSpace() {
        guard let window = view.window else { return }
        var ancestor = view.superview
        while let parent = ancestor, !(parent is UICollectionView) { ancestor = parent.superview }
        let list = ancestor as? UICollectionView
        if outer !== list {
            outer = list
            outerObservations = []
            if let list {
                outerObservations = [
                    list.observe(\.bounds, options: [.old, .new]) { [weak self] _, change in
                        guard change.oldValue?.size != change.newValue?.size else { return }
                        DispatchQueue.main.async { self?.viewIfLoaded?.setNeedsLayout() }
                    },
                    list.observe(\.contentInset) { [weak self] _, _ in
                        DispatchQueue.main.async { self?.viewIfLoaded?.setNeedsLayout() }
                    }
                ]
            }
        }
        let inset = list?.adjustedContentInset ?? window.safeAreaInsets
        let height = floor((list?.bounds.height ?? window.bounds.height) - inset.top - inset.bottom)
        guard height > 0, height != reportedHeight else { return }
        reportedHeight = height
        DispatchQueue.main.async { [weak self] in
            guard let self, height == self.reportedHeight, self.viewIfLoaded?.window != nil else { return }
            self.onAvailableHeight?(height)
        }
    }

    private func move(to y: CGFloat) {
        guard abs(scroll.contentOffset.y - y) > 0.25 else { return }
        scroll.contentOffset.y = y
    }

    /// Fade only an edge with more text beyond it. The last line at the
    /// bottom, short steps and the separate jump control stay fully opaque.
    private func updateEdges() {
        let height = scroll.bounds.height
        // Unlike a transient scroll indicator, the quiet mark distinguishes
        // a full document from a window into a longer one before first touch.
        positionMark.isHidden = maximum <= 0.5 || height < 20
        if !positionMark.isHidden {
            let track = height - 6
            let length = min(track * 0.88, max(16, track * height / scroll.contentSize.height))
            let fraction = min(1, max(0, scroll.contentOffset.y / maximum))
            positionMark.alpha = softenEdges ? 0.48 : 1
            positionMark.frame = CGRect(x: max(0, scroll.bounds.width - 4), y: 3 + (track - length) * fraction,
                                        width: 3, height: length)
        }
        guard softenEdges, maximum > 0.5, height >= 68 else {
            scroll.layer.mask = nil
            return
        }
        let fade = min(12, height * 0.12)
        let top = min(fade, max(0, scroll.contentOffset.y)) / height
        let bottom = min(fade, max(0, maximum - scroll.contentOffset.y)) / height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if scroll.layer.mask !== edgeMask {
            let ink = UIColor.black.cgColor
            let clear = UIColor.clear.cgColor
            edgeMask.colors = [clear, ink, ink, clear]
            scroll.layer.mask = edgeMask
        }
        edgeMask.frame = scroll.bounds
        edgeMask.locations = [0, NSNumber(value: Double(top)), NSNumber(value: Double(1 - bottom)), 1]
        CATransaction.commit()
    }

    private func updateLatest() {
        latest.isHidden = !live || reader.follows || nearBottom || interacting
        let holding = live && !reader.follows && (touching || !nearBottom)
        let owner = holding ? outer?.delegate as? ChatRootViewController : nil
        if owner !== readingOwner {
            readingOwner?.setProcessReading(false, in: scroll)
            readingOwner = owner
            owner?.setProcessReading(true, in: scroll)
        }
    }

    private func follow(animated: Bool) {
        guard reader.follows, !touching else { return }
        if !scroll.isTracking && (!animated || reduceMotion || voiceOver || abs(maximum - scroll.contentOffset.y) < 1) {
            stopFollowing()
            move(to: maximum)
        } else if link == nil {
            let target = DisplayTarget()
            target.owner = self
            let clock = CADisplayLink(target: target, selector: #selector(DisplayTarget.tick(_:)))
            clock.add(to: .main, forMode: .common)
            link = clock
        }
    }

    @MainActor private final class DisplayTarget: NSObject {
        weak var owner: ProcessInlineScrollController?
        @objc func tick(_ clock: CADisplayLink) {
            guard let owner else { clock.invalidate(); return }
            owner.advance(clock)
        }
    }

    private func advance(_ clock: CADisplayLink) {
        guard reader.follows, !touching, view.window != nil else { stopFollowing(); return }
        guard !scroll.isTracking else { return }
        let remaining = maximum - scroll.contentOffset.y
        if abs(remaining) < 1 || reduceMotion || voiceOver {
            move(to: maximum)
            stopFollowing()
            return
        }
        let dt = min(0.05, max(1.0 / 120, clock.targetTimestamp - clock.timestamp))
        move(to: scroll.contentOffset.y + remaining * CGFloat(1 - exp(-dt / 0.04)))
    }

    private func stopFollowing() {
        link?.invalidate()
        link = nil
    }

    @objc private func jumpToLatest() {
        if voiceOver {
            // A deliberate jump is one navigation command. Subsequent
            // announcements must not move the paragraph VoiceOver is reading.
            stopFollowing()
            move(to: maximum)
            reader.pause(at: maximum, origins: origins)
        } else {
            reader.resume()
            follow(animated: true)
        }
        updateLatest()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        interacting = true
        stopFollowing()
        reader.pause(at: scrollView.contentOffset.y, origins: origins)
        updateLatest()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !layingOut else { return }
        updateEdges()
        guard touching || (voiceOver && !reader.follows) else { return }
        reader.pause(at: scrollView.contentOffset.y, origins: origins)
        updateLatest()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { finishDrag() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishDrag() }

    private func finishDrag() {
        interacting = false
        if live && nearBottom && !voiceOver {
            jumpToLatest()
        } else {
            reader.pause(at: scroll.contentOffset.y, origins: origins)
            updateLatest()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        view.setNeedsLayout()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopFollowing()
    }

    func detach() {
        readingOwner?.setProcessReading(false, in: scroll)
        readingOwner = nil
        stopFollowing()
        outerObservations.removeAll()
        onAvailableHeight = nil
        scroll.delegate = nil
    }
}

/// 仅直播中的步骤可用。历史记录和静态正文不继承活动状态。
private extension EnvironmentValues {
    @Entry var activeProcessStepIDs: Set<String> = []
}

/// 摘要按段排版。正文里的短进度语没有工具图标，失败保留文字说明。
struct ProcessInlineStepBlock: View {
    let step: ProcessInlineStep
    var thoughtAsPlaceholder: Bool = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.activeProcessStepIDs) private var activeStepIDs
    @ScaledMetric(relativeTo: .caption2) private var symbolWidth = ProcessInlineMetrics.baseSymbolWidth

    nonisolated static let bulletWidth: CGFloat = 6
    nonisolated static let bulletSpacing: CGFloat = 6

    nonisolated static func paragraphs(_ text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        Group {
            switch step.kind {
            case .thought:
                HStack(alignment: .firstTextBaseline, spacing: Self.bulletSpacing) {
                    Text(verbatim: "•")
                        .frame(width: Self.bulletWidth)
                        .accessibilityHidden(true)
                    if thoughtAsPlaceholder {
                        if activeStepIDs.contains(step.id) {
                            LiveShimmerText(text: L10n.string("思考中"), lineLimit: nil)
                        } else {
                            Text(L10n.string("思考中"))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                            ForEach(Array(Self.paragraphs(step.text).enumerated()), id: \.offset) { _, paragraph in
                                Text(verbatim: paragraph)
                                    .lineSpacing(2)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("chat.thought.text")
                            }
                        }
                    }
                }
            case .progress:
                HStack(alignment: .firstTextBaseline, spacing: OneDayMetrics.spacingS) {
                    if let symbol = step.symbol {
                        Image(systemName: step.failed ? "exclamationmark.circle" : symbol)
                            .font(.caption2)
                            .frame(width: symbolWidth)
                            .symbolEffect(.pulse, options: .nonRepeating.speed(0.8),
                                          isActive: !step.failed && activeStepIDs.contains(step.id))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        if step.symbol != nil && !step.failed && activeStepIDs.contains(step.id) {
                            LiveShimmerText(text: step.text, lineLimit: nil)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(verbatim: step.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let detail = step.detail, !detail.isEmpty {
                            Text(verbatim: detail)
                                .font(.footnote)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.subheadline)
        .foregroundStyle(processText(contrast))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 省略号保留固定空间，活动文字与箭头的排版不跟随点数变化。
struct ProcessingStatusLabel: View {
    let title: String
    var highlightsTitle = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var savingPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    static func dots(at time: TimeInterval) -> String {
        switch Int(floor(time / 0.375)) & 3 {
        case 0: return "."
        case 2: return "..."
        default: return ".."
        }
    }

    var body: some View {
        let running = scenePhase == .active && !reduceMotion && !voiceOver && !savingPower
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if highlightsTitle && running && contrast != .increased {
                LiveShimmerText(text: title, lineLimit: nil)
            } else {
                Text(verbatim: title)
            }
            Text(verbatim: "...").hidden().overlay(alignment: .leading) {
                if running {
                    TimelineView(.periodic(from: .now, by: 0.375)) { tick in
                        Text(verbatim: Self.dots(at: tick.date.timeIntervalSinceReferenceDate))
                            .contentTransition(.identity)
                    }
                } else {
                    Text(verbatim: "...")
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            savingPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}

/// 直播与历史使用相同的触控区域和排版。窄屏或较大的动态字号下，
/// 时长和失败统计可独占下一行，避免挤掉动作名称。
struct ProcessDisclosureHeader: View {
    let title: String
    let meta: String?
    let expanded: Bool
    let onToggle: (() -> Void)?
    var failed: Bool = false
    var shimmer: Color? = nil
    var processing = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize

    private var accessibleTitle: Text {
        Text(verbatim: [title, meta].compactMap { $0 }.joined(separator: "，"))
    }

    var body: some View {
        if let onToggle {
            Button {
                Haptics.selection()
                if reduceMotion || voiceOver || ProcessInfo.processInfo.isLowPowerModeEnabled {
                    onToggle()
                } else {
                    withAnimation(MotionTokens.disclosure) { onToggle() }
                }
            } label: { label }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibleTitle)
            .accessibilityValue(L10n.string(expanded ? "已展开" : "已收起"))
            .accessibilityHint(L10n.string(expanded ? "点按收起思考过程" : "点按展开思考过程"))
        } else {
            label.accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibleTitle)
        }
    }

    private var label: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: OneDayMetrics.spacingXS) {
                words(lines: 1)
                if let meta { metadata("· \(meta)") }
                if onToggle != nil { ProcessDisclosureChevron(expanded: expanded) }
            }
            .fixedSize(horizontal: true, vertical: false)
            HStack(alignment: .firstTextBaseline, spacing: OneDayMetrics.spacingXS) {
                VStack(alignment: .leading, spacing: 2) {
                    words(lines: typeSize.isAccessibilitySize ? 4 : 2)
                    if let meta { metadata(meta) }
                }
                if onToggle != nil { ProcessDisclosureChevron(expanded: expanded) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .foregroundStyle(processText(contrast))
        .padding(.leading, OneDayMetrics.bubblePaddingH)
        .frame(maxWidth: .infinity, minHeight: OneDayMetrics.minTapTarget, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func words(lines: Int) -> some View {
        if processing {
            ProcessingStatusLabel(title: title, highlightsTitle: true).lineLimit(lines)
        } else if let shimmer {
            LiveShimmerText(text: title, bandColor: shimmer, lineLimit: lines)
        } else {
            Text(verbatim: title).lineLimit(lines)
        }
    }

    private func metadata(_ value: String) -> some View {
        Text(verbatim: value)
            .font(.footnote)
            .monospacedDigit()
            .fontWeight(failed ? .semibold : .regular)
            .foregroundStyle(failed ? DesignTokens.pageText : processText(contrast))
            .contentTransition(.identity)
    }
}

/// 生成中若上一步已结束，仅标题提示还在处理。正文开始后保留折叠入口，停止计时和微光。
struct ChatLiveActivityFooter: View {
    let store: ChatLiveTurnStore
    let agentName: String
    let phaseLabel: String
    let showsActivity: Bool
    let expanded: Bool
    let steps: [ProcessInlineStep]
    let onToggle: (() -> Void)?
    var startedAt: Date? = nil
    var elapsedOverride: TimeInterval? = nil
    var showToolProgress: Bool = true
    var processing = false
    /// 当前轮仍在生成，但上一个公开步骤已收尾。只给标题动效。
    var waitingBetweenSteps = false
    var initialViewportHeight: CGFloat = 0

    @State private var appearedAt = Date()
    @State private var savingPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase

    enum Activity: Equatable {
        case hidden, idle, waiting, thinking
        case tool(id: String, phrase: String)

        var running: Bool {
            switch self {
            case .hidden, .idle: return false
            case .waiting, .thinking, .tool: return true
            }
        }

        var toolPhrase: String? {
            if case .tool(_, let phrase) = self { return phrase }
            return nil
        }
    }

    var canExpand: Bool {
        onToggle != nil && steps.contains { step in
            step.text.contains { !$0.isWhitespace } || step.detail?.isEmpty == false
        }
    }

    var activity: Activity {
        guard showsActivity || waitingBetweenSteps else { return .idle }
        // 不观察逐字正文或私有思考增量。
        _ = store.structureGeneration
        _ = store.summaryGeneration
        if store.turnParts.isSettled { return canExpand ? .idle : .hidden }
        if showsActivity, showToolProgress, let tool = store.structureParts.last(where: {
            $0.kind == .tool && $0.isOpen && !ChatRowBuilder.isSilentTool($0.toolName)
        }) {
            return .tool(id: tool.id, phrase: ToolCardClassifier.capsuleStatusPhrase(
                forToolName: tool.toolName ?? "", preview: tool.toolSummary ?? ""
            ))
        }
        if store.hasOpenPublishedText { return canExpand ? .idle : .hidden }
        if showsActivity, store.structureParts.contains(where: { $0.kind == .thinking && $0.isOpen }) {
            return .thinking
        }
        return waitingBetweenSteps ? .waiting : .idle
    }

    /// 并行工具各自按部件 ID 收尾。仅标题跟随最新工具，已完成的行和公开思考正文保持静止。
    func activeStepIDs(for phase: Activity) -> Set<String> {
        guard phase.running, showsActivity, !store.turnParts.isSettled else { return [] }
        return Set(store.structureParts.compactMap { part in
            guard part.isOpen else { return nil }
            switch phase {
            case .thinking where part.kind == .thinking:
                return part.id
            case .tool where part.kind == .tool && showToolProgress && !part.toolFailed
                && !ChatRowBuilder.isSilentTool(part.toolName):
                return part.id
            default: return nil
            }
        })
    }

    private var allowsMotion: Bool {
        scenePhase == .active && !reduceMotion && !voiceOver
            && !savingPower && contrast != .increased && elapsedOverride == nil
    }

    var body: some View {
        let phase = activity
        let open = expanded && canExpand
        if phase != .hidden {
            VStack(alignment: .leading, spacing: open ? OneDayMetrics.spacingXS : 0) {
                // 计时只刷新标题，不重建可滚动的摘要。
                if phase.running, scenePhase == .active, elapsedOverride == nil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        header(phase, now: context.date)
                    }
                } else {
                    header(phase, now: Date())
                }
                if open {
                    ProcessInlineContentView(
                        steps: steps, emptyText: L10n.string("思考中"),
                        followLive: !store.turnParts.isSettled, initialViewportHeight: initialViewportHeight
                    )
                    .environment(\.activeProcessStepIDs, allowsMotion ? activeStepIDs(for: phase) : [])
                    .transition(.opacity)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat.liveActivity")
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                savingPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { savingPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
            }
        }
    }

    private func header(_ phase: Activity, now: Date) -> some View {
        let elapsed = elapsedOverride ?? now.timeIntervalSince(startedAt ?? appearedAt)
        return disclosure(for: phase, elapsed: elapsed, animated: allowsMotion)
            .accessibilityIdentifier(canExpand ? "chat.liveThinkingDisclosure" : "chat.liveActivityLabel")
    }

    func disclosure(for phase: Activity, elapsed: TimeInterval, animated: Bool) -> ProcessDisclosureHeader {
        let title: String
        switch phase {
        case .waiting:
            title = L10n.string("处理中")
        case .thinking, .tool:
            title = ReasoningPresentation.waitingWords(
                agentName: agentName, toolPhrase: phase.toolPhrase,
                hasSteps: steps.contains { $0.kind == .progress }, elapsed: elapsed
            )
        case .hidden, .idle:
            title = phaseLabel
        }
        let timer = phase.running ? ReasoningPresentation.waitingTimer(elapsed: elapsed) : nil
        // 工具强调色可能与自定义背景同色。光带和底字使用同侧、达到文字对比度的颜色。
        let band = DesignTokens.pageText
        let showDots = phase == .waiting || (processing && phase == .idle
            && !store.turnParts.isSettled && !store.hasOpenPublishedText)
        return ProcessDisclosureHeader(
            title: showDots && !animated ? title + "..." : title,
            meta: timer.map { $0.hasPrefix("· ") ? String($0.dropFirst(2)) : $0 },
            expanded: expanded && canExpand,
            onToggle: canExpand ? onToggle : nil,
            shimmer: phase.running && animated ? band : nil,
            processing: showDots && animated
        )
    }
}
