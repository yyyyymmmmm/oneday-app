import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

// MARK: - 侧滑快捷操作弹性行（Swipe-to-Action Spring Row）
//
// 参考实现：stringers.io「E18 · Swipe-to-Action Spring Row」
// （swipe-to-action-spring-row.swift，真机 60fps 实录）。
// 全 App 统一取代系统 .swipeActions（2026-12-06）：
// - 拖到 open 止点前 1:1 跟手，之后橡皮筋 ×0.5，反向 ×0.15；
// - 动作胶囊由正圆长出，宽过 0.6 基宽后渐显文字，超拉继续拉伸；
// - 松手 >72pt 弹到 open（spring 0.36/0.80），否则回弹关闭
//   （spring 0.36/0.84）；
// - 点动作：带 doneTitle 的动作「涨满整行」（spring 0.40/0.86）
//   ＋完成文案，0.34s 后执行（参考 commit→collapse 间隔）；
//   不带的（需二次确认的删除等）回弹关闭后执行；
// - 点开着的行本体＝关闭。
// 几何、橡皮筋、胶囊公式逐值照抄参考（SpringSwipeGeometry /
// SpringSwipePill）；参考只有尾侧，首侧为镜像。
// 减少动态效果：拖拽仍跟手，回弹/涨满改 0.2s easeOut。
// 无障碍：每个动作同挂 accessibilityAction（系统左滑同等可达）。

/// 参考实现的动作配色（逐值保留）：归档蓝 #2F6BFF、删除橙红 #FF5533。
/// 单独成组而不改用主题色——侧滑动作是「破坏性/收纳性」的强语义色，
/// 跟随主题会削弱它的警示功能，也与参考实录不一致。
enum SpringSwipePalette {
    static let archive = Color(.sRGB, red: 47.0 / 255, green: 107.0 / 255, blue: 255.0 / 255, opacity: 1)
    static let delete = Color(.sRGB, red: 255.0 / 255, green: 85.0 / 255, blue: 51.0 / 255, opacity: 1)
}

/// 一个侧滑动作
struct SpringSwipeAction: Identifiable {
    let id: String
    var title: String
    var systemImage: String
    var tint: Color
    /// 涨满后显示的完成文案（如「已归档」）；nil＝不涨满、
    /// 回弹关闭后再执行（适合会弹二次确认的动作）
    var doneTitle: String?
    var isEnabled: Bool
    var action: () -> Void

    init(
        _ title: String,
        systemImage: String,
        tint: Color = DesignTokens.accent,
        doneTitle: String? = nil,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.id = title
        self.title = L10n.string(title)
        self.systemImage = systemImage
        self.tint = tint
        self.doneTitle = doneTitle.map { L10n.string($0) }
        self.isEnabled = isEnabled
        self.action = action
    }

    /// 破坏性动作（参考 ember 红橙 → 项目 DesignTokens.danger）
    static func destructive(
        _ title: String = "删除",
        systemImage: String = "trash.fill",
        doneTitle: String? = nil,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> SpringSwipeAction {
        SpringSwipeAction(
            title, systemImage: systemImage, tint: SpringSwipePalette.delete,
            doneTitle: doneTitle, isEnabled: isEnabled, action: action
        )
    }

    /// 收纳类动作（参考 Archive 蓝）
    static func archive(
        _ title: String = "归档",
        systemImage: String = "archivebox.fill",
        doneTitle: String? = nil,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> SpringSwipeAction {
        SpringSwipeAction(
            title, systemImage: systemImage, tint: SpringSwipePalette.archive,
            doneTitle: doneTitle, isEnabled: isEnabled, action: action
        )
    }
}

extension View {
    /// 弹性侧滑：trailing＝左滑露出（右侧），leading＝右滑露出。
    /// 松手只决定开合，点胶囊执行该项操作。
    func springSwipeActions(
        leading: [SpringSwipeAction] = [],
        trailing: [SpringSwipeAction] = []
    ) -> some View {
        modifier(SpringSwipeRowModifier(
            leading: leading.filter(\.isEnabled),
            trailing: trailing.filter(\.isEnabled)
        ))
    }
}

// MARK: - 参考参数（逐值照抄）

enum SpringSwipeMotion {
    static let open = Animation.spring(response: 0.36, dampingFraction: 0.80)
    static let close = Animation.spring(response: 0.36, dampingFraction: 0.84)
    static let commit = Animation.spring(response: 0.40, dampingFraction: 0.86)
    /// commit→collapse（参考 Score.collapse − Score.commit）
    static let commitToAction: Double = 2.20 - 1.86
    /// 松手打开阈值（参考 dragEnd v > 72）
    static let openThreshold: CGFloat = 72
    static let fold = Animation.spring(response: 0.42, dampingFraction: 0.84)
    static let feedback = Animation.spring(response: 0.36, dampingFraction: 0.86)

    // Cubic Hermite smoothstep from the E18 score.
    static func smooth(duration: Double) -> Animation {
        .timingCurve(1.0 / 3, 0, 2.0 / 3, 1, duration: duration)
    }
}

/// Keeps rows hidden while deletion can be undone or is being saved.
@MainActor
@Observable
final class SpringSwipeRemoval {
    private struct Pending {
        let id: String
        let delete: @MainActor () async -> Void
    }

    private var pending: [Pending] = []
    private var saving: Set<String> = []
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var writer: Task<Void, Never>?

    var canUndo: Bool { !pending.isEmpty }
    var hiddenIDs: Set<String> { saving.union(pending.map(\.id)) }

    func stage(id: String, delete: @escaping @MainActor () async -> Void) {
        guard !hiddenIDs.contains(id) else { return }
        pending.append(Pending(id: id, delete: delete))
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.commit()
        }
    }

    func undo(animated: Bool) {
        timer?.cancel()
        timer = nil
        withAnimation(animated ? SpringSwipeMotion.fold : nil) {
            pending.removeAll()
        }
    }

    private func commit() {
        let batch = pending
        saving.formUnion(batch.map(\.id))
        pending.removeAll()
        timer = nil
        let previous = writer
        writer = Task { [self] in
            await previous?.value
            for removal in batch {
                await removal.delete()
                saving.remove(removal.id)
            }
        }
    }
}

struct SpringSwipeUndoBar: View {
    var title: LocalizedStringKey = "已删除"
    let undo: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 0)
            Button(action: undo) {
                Text("撤销")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6)
                    .background(.quaternary, in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(SpringSwipePressStyle(scale: 0.95, releaseDuration: 0.12))
            .accessibilityIdentifier("springSwipe.undo")
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(DesignTokens.primaryText)
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(DesignTokens.separator)
                .frame(height: 0.5)
                .padding(.horizontal, OneDayMetrics.pageGutter)
        }
        .background(DesignTokens.pageBackground)
        .transition(.modifier(
            active: SpringSwipeUndoTransition(progress: 0),
            identity: SpringSwipeUndoTransition(progress: 1)
        ).animation(reduceMotion ? nil : SpringSwipeMotion.feedback.delay(0.02)))
    }
}

private struct SpringSwipeUndoTransition: AnimatableModifier {
    nonisolated var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let fraction = SpringSwipeGeometry.clamp01(progress)
        content
            .opacity(SpringSwipeGeometry.smooth(fraction * 1.6 - 0.6))
            .offset(y: 6 * (1 - fraction))
            .blur(radius: 8 * fraction * (1 - fraction))
    }
}

enum SpringSwipeGeometry {
    static let pillH: CGFloat = 44
    static let gap: CGFloat = 6
    /// pills ↔ 行缘
    static let edge: CGFloat = 10
    /// pills ↔ 滑动面
    static let lead: CGFloat = 8
    /// 胶囊内：图标 12.5、图文距 5、文字 13.5 semibold；左右内距
    /// 按参考 Archive 胶囊 86pt 反推（≈9pt/侧）
    static let iconSize: CGFloat = 12.5
    static let labelSize: CGFloat = 13.5
    static let inner: CGFloat = 18

    /// 参考 Geo.rubber：1:1 至 open，之后 ×0.5；反向 ×0.15
    static func rubber(_ x: CGFloat, open: CGFloat) -> CGFloat {
        if x < 0 { return x * 0.15 }
        if x <= open { return x }
        return open + (x - open) * 0.5
    }

    static func textWidth(_ s: String, size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        return ceil((s as NSString).size(withAttributes: [.font: font]).width) + 1
    }

    /// 胶囊基宽（参考 archiveW/deleteW 的等价：图标＋距＋文字＋内距）
    static func baseWidth(_ title: String) -> CGFloat {
        max(pillH, iconSize + 5 + textWidth(title, size: labelSize, weight: .semibold) + inner)
    }

    /// open 止点：edge + Σ基宽 + gaps + lead
    static func openStop(_ actions: [SpringSwipeAction]) -> CGFloat {
        guard !actions.isEmpty else { return 0 }
        let widths = actions.map { baseWidth($0.title) }.reduce(0, +)
        return edge + widths + gap * CGFloat(actions.count - 1) + lead
    }

    @inline(__always) static func clamp01(_ x: Double) -> Double { min(max(x, 0), 1) }
    @inline(__always) static func smooth(_ x: Double) -> Double {
        let t = clamp01(x); return t * t * (3 - 2 * t)
    }
}

// MARK: - 全局「同时只开一行」

@MainActor
@Observable
final class SpringSwipeOpenRow {
    static let shared = SpringSwipeOpenRow()
    var id: UUID?
}

// MARK: - 行修饰

private struct SpringSwipeRowModifier: ViewModifier {
    let leading: [SpringSwipeAction]
    let trailing: [SpringSwipeAction]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    @State private var rowID = UUID()
    /// 带号拉开量：>0 尾侧（左滑）、<0 首侧（右滑）
    @State private var reveal: CGFloat = 0
    /// 涨满进度（参考 c）
    @State private var commit: CGFloat = 0
    @State private var committedID: String?
    @State private var dragBase: CGFloat?
    @State private var size: CGSize = .zero

    private var openRow: SpringSwipeOpenRow { .shared }

    func body(content: Content) -> some View {
        if leading.isEmpty && trailing.isEmpty {
            content
        } else {
            track(content)
        }
    }

    private func track(_ content: Content) -> some View {
        SpringSwipeTrack(
            reveal: reveal,
            commit: commit,
            size: size,
            leading: leading,
            trailing: trailing,
            committedID: committedID,
            layoutDirection: layoutDirection,
            content: AnyView(content
                .contentShape(Rectangle())
                .allowsHitTesting(reveal == 0 && commit == 0)
                .overlay {
                    if reveal != 0 {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { if commit == 0 { close() } }
                            .accessibilityHidden(true)
                    }
                }
            ),
            onTapAction: tap
        )
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .contentShape(Rectangle())
        // 手势仲裁走 UIKit（照 SwipeReplyPanBridge 同构）：
        // SwiftUI 的 simultaneousGesture 不取消行内 Button，
        // 松手会被当成点击打开详情（真机报障 2026-12-06）。
        // 方向锁识别器只认横滑，began 即 cancelsTouchesInView
        // 掐掉按钮触摸；竖向判死让给列表滚动。
        .background(
            SpringSwipePanBridge(
                onChanged: panChanged,
                onEnded: panEnded
            )
            .allowsHitTesting(false)
        )
        .clipped()
        .transition(.asymmetric(
            insertion: .modifier(
                active: SpringSwipeRowTransition(progress: 0, restoring: true, direction: layoutDirection),
                identity: SpringSwipeRowTransition(progress: 1, restoring: true, direction: layoutDirection)
            ),
            removal: .modifier(
                active: SpringSwipeRowTransition(progress: 0, restoring: false, direction: layoutDirection),
                identity: SpringSwipeRowTransition(progress: 1, restoring: false, direction: layoutDirection)
            )
        ))
        .onDisappear {
            if openRow.id == rowID { openRow.id = nil }
        }
        .onChange(of: openRow.id) { _, other in
            if other != rowID, reveal != 0, commit == 0 { close() }
        }
        .accessibilityActions {
            ForEach(leading + trailing) { action in
                Button(action.title) { action.action() }
            }
        }
    }

    // MARK: 手势回调（UIKit 桥）

    private func panChanged(_ translationX: CGFloat) {
        guard commit == 0 else { return }
        if dragBase == nil {
            dragBase = reveal
            openRow.id = rowID
        }
        // 左滑为尾侧（reveal 正），右滑为首侧（负）
        let dx = layoutDirection == .rightToLeft ? translationX : -translationX
        reveal = rubbered((dragBase ?? 0) + dx)
    }

    private func panEnded() {
        guard dragBase != nil else { return }
        dragBase = nil
        release()
    }

    /// 两侧各自走参考橡皮筋（越过该侧 open ×0.5、该侧无动作 ×0.15）
    private func rubbered(_ x: CGFloat) -> CGFloat {
        if x >= 0 {
            guard !trailing.isEmpty else { return x * 0.15 }
            return SpringSwipeGeometry.rubber(x, open: SpringSwipeGeometry.openStop(trailing))
        } else {
            guard !leading.isEmpty else { return x * 0.15 }
            return -SpringSwipeGeometry.rubber(-x, open: SpringSwipeGeometry.openStop(leading))
        }
    }

    private func release() {
        let side = reveal >= 0 ? trailing : leading
        let open = SpringSwipeGeometry.openStop(side)
        if abs(reveal) > SpringSwipeMotion.openThreshold, !side.isEmpty {
            Haptics.selection()
            withAnimation(anim(SpringSwipeMotion.open)) {
                reveal = reveal >= 0 ? open : -open
            }
        } else {
            close()
        }
    }

    private func close() {
        withAnimation(anim(SpringSwipeMotion.close)) { reveal = 0 }
        if openRow.id == rowID { openRow.id = nil }
    }

    private func anim(_ a: Animation) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : a
    }

    // MARK: 点动作（参考 commit）

    private func tap(_ action: SpringSwipeAction) {
        guard commit == 0 else { return }
        guard action.doneTitle != nil else {
            close()
            action.action()
            return
        }
        Haptics.impact(.light)
        committedID = action.id
        withAnimation(anim(SpringSwipeMotion.commit)) { commit = 1 }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(SpringSwipeMotion.commitToAction))
            withAnimation(reduceMotion ? nil : SpringSwipeMotion.fold, completionCriteria: .removed) {
                action.action()
            } completion: {
                // Keep the filled capsule visible during the outgoing transition.
                withAnimation(anim(SpringSwipeMotion.close), completionCriteria: .removed) {
                    commit = 0
                    reveal = 0
                } completion: {
                    if commit == 0 { committedID = nil }
                }
                if openRow.id == rowID { openRow.id = nil }
            }
        }
    }
}

private struct SpringSwipeRowTransition: AnimatableModifier {
    nonisolated var progress: CGFloat
    let restoring: Bool
    let direction: LayoutDirection

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let fraction = SpringSwipeGeometry.clamp01(progress)
        if restoring {
            let travel = 54 * (1 - SpringSwipeGeometry.smooth(fraction * 1.1))
            content
                .offset(x: direction == .leftToRight ? -travel : travel)
                .opacity(SpringSwipeGeometry.clamp01(fraction * 1.5))
        } else {
            content
                .scaleEffect(x: 1, y: fraction)
                .opacity(1 - SpringSwipeGeometry.smooth((1 - fraction) * 2.6))
        }
    }
}

// MARK: - 轨道层（Animatable：拉开量/涨满逐帧重算几何，同参考纯函数）

private struct SpringSwipeTrack: View, Animatable {
    nonisolated var reveal: CGFloat
    nonisolated var commit: CGFloat
    let size: CGSize
    let leading: [SpringSwipeAction]
    let trailing: [SpringSwipeAction]
    let committedID: String?
    let layoutDirection: LayoutDirection
    let content: AnyView
    let onTapAction: (SpringSwipeAction) -> Void

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(reveal, commit) }
        set { reveal = newValue.first; commit = newValue.second }
    }

    var body: some View {
        let W = max(size.width, 1)
        let trailingSide = reveal >= 0
        let showsOnRight = (layoutDirection == .leftToRight) == trailingSide
        let actions = trailingSide ? trailing : leading
        let r = max(abs(reveal), 0)
        let c = SpringSwipeGeometry.clamp01(Double(commit))
        let open = SpringSwipeGeometry.openStop(actions)
        // 参考 heroRow：滑动面位移与动作轨
        let shift = r + CGFloat(c) * (W - r)
        let left = W - (r + CGFloat(c) * (W - r)) + SpringSwipeGeometry.lead + 2 * CGFloat(c)
        let avail = max(0, W - SpringSwipeGeometry.edge - left)
        let n = CGFloat(max(actions.count, 1))
        let gap = SpringSwipeGeometry.gap * CGFloat(1 - c) * min(1, avail / 60)
        let pillSpan = max(0, avail - gap * (n - 1))
        let bases = actions.map { SpringSwipeGeometry.baseWidth($0.title) }
        let total = max(bases.reduce(0, +), 1)
        let widths: [CGFloat] = actions.indices.map { i in
            let share = bases[i] / total
            let mine = actions[i].id == committedID
            return pillSpan * share * CGFloat(1 - c) + (mine ? pillSpan * CGFloat(c) : 0)
        }
        let sheetOpacity = 1 - 0.42 * min(1, Double(r / max(open, 1)))
        let pillH = min(SpringSwipeGeometry.pillH, max(size.height - 8, 24))

        ZStack {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(sheetOpacity)
                .offset(x: showsOnRight ? -shift : shift)
        }
        .overlay {
            ZStack {
                ForEach(Array(actions.enumerated()), id: \.element.id) { i, action in
                    let before = widths[..<i].reduce(0, +) + gap * CGFloat(i)
                    let x = left + before + widths[i] / 2
                    Button { onTapAction(action) } label: {
                        SpringSwipePill(
                            width: widths[i],
                            base: bases[i],
                            height: pillH,
                            color: action.tint,
                            icon: action.systemImage,
                            label: action.title,
                            doneLabel: action.doneTitle ?? action.title,
                            done: action.id == committedID ? c : 0
                        )
                    }
                    .environment(\.layoutDirection, layoutDirection)
                    .buttonStyle(SpringSwipePressStyle())
                    .accessibilityLabel(Text(verbatim: action.title))
                    .accessibilityIdentifier("springSwipe.action." + action.id)
                    .accessibilityHidden(r <= 4 || commit != 0)
                    .position(
                        x: showsOnRight ? x : W - x,
                        y: size.height / 2
                    )
                    .allowsHitTesting(r > 4 && commit == 0)
                }
            }
            // Positions above are physical coordinates. Mirror only once,
            // while the labels inherit the user's writing direction.
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}

// MARK: - 胶囊（参考 ActionPill，逐式照抄；u＝1）

private struct SpringSwipePill: View {
    let width: CGFloat
    let base: CGFloat
    let height: CGFloat
    let color: Color
    let icon: String
    let label: String
    let doneLabel: String
    let done: Double

    var body: some View {
        let full = height
        let w = max(width, 0)
        let side = min(full, w)                    // 长到高度前一直是正圆
        let k = SpringSwipeGeometry.smooth(Double((w - base * 0.60) / (base * 0.30)))
        let iconIn = SpringSwipeGeometry.smooth(Double((w - 14) / 16))
        let dn = SpringSwipeGeometry.smooth(done * 1.5)
        let labelW = SpringSwipeGeometry.textWidth(
            label, size: SpringSwipeGeometry.labelSize, weight: .semibold
        )

        Capsule(style: .continuous)
            .fill(color)
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(LinearGradient(
                        colors: [DesignTokens.highlightWhite.opacity(0.34), DesignTokens.highlightWhite.opacity(0.04)],
                        startPoint: .top, endPoint: .bottom
                    ), lineWidth: 0.5)
            )
            .frame(width: w, height: side)
            .shadow(color: color.opacity(0.26 * iconIn), radius: 7, x: 0, y: 4)
            .overlay(
                ZStack {
                    HStack(spacing: 5 * CGFloat(k)) {
                        Image(systemName: icon)
                            .font(.system(size: SpringSwipeGeometry.iconSize, weight: .semibold))
                        Text(label)
                            .font(.system(size: SpringSwipeGeometry.labelSize, weight: .semibold))
                            .fixedSize()
                            .frame(width: labelW * CGFloat(k), alignment: .leading)
                            .clipped()
                            .opacity(k)
                    }
                    .opacity(1 - dn)

                    HStack(spacing: 6) {
                        Image(systemName: "checkmark")
                            .font(.system(size: SpringSwipeGeometry.iconSize, weight: .bold))
                        Text(doneLabel)
                            .font(.system(size: SpringSwipeGeometry.labelSize, weight: .semibold))
                            .fixedSize()
                    }
                    .opacity(dn)
                    .scaleEffect(0.94 + 0.06 * dn)
                }
                .foregroundStyle(DesignTokens.onAccent)
                .blur(radius: 1.5 * CGFloat(dn * (1 - dn) * 4))
                .scaleEffect(min(1, side / full) * 0.2 + 0.8)
                .opacity(iconIn)
            )
            .opacity(Double(min(1, w / 12)))
            .contentShape(Capsule())
    }
}

private struct SpringSwipePressStyle: ButtonStyle {
    var scale: CGFloat = 0.955
    var releaseDuration: Double = 0.14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .animation(reduceMotion ? nil : SpringSwipeMotion.smooth(duration: configuration.isPressed ? 0.07 : releaseDuration),
                       value: configuration.isPressed)
    }
}

// MARK: - 横滑手势桥（UIKit 方向锁，照 SwipeReplyPanBridge 同构）
//
// 为什么不用 SwiftUI `DragGesture`：行内容多为 Button/NavigationLink，
// `.simultaneousGesture` 只是「同时识别」，不会取消行按钮——横向拖完
// 松手，按钮照常触发，页面被打开（真机报障 2026-12-06）。
// 这里换成 UIKit 识别器：方向锁只认横滑；一旦 began，
// `cancelsTouchesInView` 当场取消行内控件的触摸；纵向判死让列表滚动。

private struct SpringSwipePanBridge: UIViewRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeUIView(context: Context) -> SpringSwipePanHost {
        let view = SpringSwipePanHost()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onChanged = onChanged
        view.onEnded = onEnded
        return view
    }

    func updateUIView(_ uiView: SpringSwipePanHost, context: Context) {
        uiView.onChanged = onChanged
        uiView.onEnded = onEnded
        uiView.installIfNeeded()
    }

    static func dismantleUIView(_ uiView: SpringSwipePanHost, coordinator: ()) {
        uiView.uninstall()
    }
}

/// 行侧滑识别器的 UIKit 宿主：与 SwipeReplyPanBridge 同构——
/// 识别器装在宿主滚动视图（List 的 UITableView/UICollectionView）
/// 上、而非 background 容器的直接父级；滚动视图的纵滚经
/// require(toFail:) 等横滑先失败。根因（2026-12-06 实查）：
/// 旧实现把识别器挂在 background 容器的直接父级上，List
/// 纵滚的 pan 先认出并取消行内触摸，横滑识别器永远等不到
/// began；且无失败依赖、无辖区圈定、无承载换人重装。
final class SpringSwipePanHost: UIView, UIGestureRecognizerDelegate {
    var onChanged: ((CGFloat) -> Void)?
    var onEnded: (() -> Void)?

    private weak var installedScrollView: UIScrollView?
    private var pan: HorizontalSwipePanGestureRecognizer?


    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        installIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        installIfNeeded()
    }

    /// 定位宿主滚动视图并安装（幂等：已装在同一滚动视图上
    /// 直接返回；承载换人时旧识别器随旧视图走、本视图在
    /// 新视图上补装——与 SwipeReplyPanInstallerView 同口径）
    func installIfNeeded() {
        guard let scrollView = findHostingScrollView() else {
            uninstall()
            return
        }
        if installedScrollView === scrollView, pan != nil {
            return
        }
        uninstall()
        let recognizer = HorizontalSwipePanGestureRecognizer(
            target: self, action: #selector(handlePan(_:))
        )
        // began 后取消行内控件触摸——这是修掉「侧滑变点击」的关键
        recognizer.cancelsTouchesInView = true
        recognizer.delaysTouchesEnded = false
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = self
        scrollView.addGestureRecognizer(recognizer)
        // 失败依赖（纵滚让行）：列表纵滚须等本行横滑先失败才开始
        scrollView.panGestureRecognizer.require(toFail: recognizer)
        installedScrollView = scrollView
        pan = recognizer
    }

    func uninstall() {
        if let pan, let installedScrollView {
            installedScrollView.removeGestureRecognizer(pan)
        }
        pan = nil
        installedScrollView = nil
    }

    /// 桥视图是行内容的 background、恒在宿主滚动视图子树内——
    /// ascend 直达（与 SwipeReplyPanInstallerView 同口径）
    private func findHostingScrollView() -> UIScrollView? {
        var ancestor = superview
        while let current = ancestor {
            if let scroll = current as? UIScrollView {
                return scroll
            }
            ancestor = current.superview
        }
        return nil
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            onChanged?(recognizer.translation(in: recognizer.view).x)
        case .ended, .cancelled, .failed:
            if recognizer.state == .ended || recognizer.state == .cancelled {
                onEnded?()
            }
        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate（仲裁）

    /// 辖区圈定：触点起始位置落在本行帧内才接收
    /// （桥视图＝行内容 background、其帧即行帧；
    /// 坐标换算到滚动视图内容系，与触点同系比对）
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        guard let scrollView = installedScrollView else { return false }
        let point = touch.location(in: scrollView)
        let rowFrame = convert(bounds, to: scrollView)
        return rowFrame.contains(point)
    }

    /// 与任何识别器都不同时识别：成败只走方向锁
    /// 与失败依赖两条明路，不留并行含糊面
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }
}

/// 方向锁横滑识别器：began 之前吞掉位移自判方向——
/// 横滑放行（左右都算），竖向当场判死，交还列表滚动
final class HorizontalSwipePanGestureRecognizer: UIPanGestureRecognizer {
    private var startPoint: CGPoint?
    /// 锁距（与参考 DragGesture(minimumDistance: 6) 一致）
    static let lockDistance: CGFloat = 6

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        startPoint = touches.first?.location(in: view)
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible else {
            super.touchesMoved(touches, with: event)
            return
        }
        guard let start = startPoint, let view, let touch = touches.first else {
            super.touchesMoved(touches, with: event)
            return
        }
        let point = touch.location(in: view)
        let dx = point.x - start.x
        let dy = point.y - start.y
        if abs(dx) < Self.lockDistance, abs(dy) < Self.lockDistance { return }
        if abs(dx) > abs(dy) * 1.2 {
            super.touchesMoved(touches, with: event)
        } else {
            state = .failed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible {
            state = .failed
        } else {
            super.touchesEnded(touches, with: event)
        }
        startPoint = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible {
            state = .failed
        } else {
            super.touchesCancelled(touches, with: event)
        }
        startPoint = nil
    }

    override func reset() {
        super.reset()
        startPoint = nil
    }
}
