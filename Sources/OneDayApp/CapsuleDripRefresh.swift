import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

// MARK: - 胶囊底部液态水滴下拉刷新
//
// 参考：stringers Island Drip（Dynamic Island Liquid Drip Refresh），
// 源码与 60fps 实录已拉取核对（workspace/drip-refresh-20261206/，
// 实录 600×376 / 600fps / 5.31s，与参考 period 5.5s 同环）。
//
// 落点改动（先生定）：不从系统灵动岛下，改从顶部身份胶囊底部下来；
// 2026-12-06 15:30 先生再定：锚点为顶栏中间的「天天」身份胶囊正下方
// （居中，overlay 实测页宽一半），旧左簇预估 70 作废；系统灵动岛不动。
//
// 搬运口径：水滴本体物理全搬（拉伸、脱落、阻尼回落、吸回、果冻、
// 转圈、触感）；演示专用的整机取景／镜头推近／纸面点阵／内容位移
// 不搬——聊天列表由系统回弹接管，水滴脱落后独立悬在胶囊下方自转，
// 不依赖列表 contentOffset。胶囊果冻改由墨滴线在胶囊本体上做，
// 本线只做断颈残余（nub）与水滴收尾缩放。
//
// 接线：聊天列表（UIScrollView，经 ChatListScrollViewHandle），
// 顶到头后下拉触发；刷新动作＝总览桥同步（OverviewBridgeStore.refresh，
// 与中枢审批回调同口）。动态流已有原生 .refreshable，不重复接。
// 文案四语入 Localizable.xcstrings（下拉刷新／松开刷新／正在刷新…／已更新）。

// MARK: - 锚点
//
// 横向锚点：身份胶囊居中（ContentPageHeader 以 maxWidth 居中
// HubIdentityCapsule），水滴自顶栏中间的「天天」身份胶囊正下方垂下，
// 锚点 X 取 overlay 实测页宽一半（CapsuleDripOverlay 内按
// GeometryReader 现算，见下）。旧共享常量 capsuleCenterX＝70
// （左簇预估，2026-12-06 15:30 先生截图定为错位）已退役。
// 纵向底缘 Y 仍由各页实测回写（topHeaderBottomY）。

// MARK: - 参考参数（逐字照搬，坐标系换成窗口系）

private enum DripK {
    static let pullDenominator: Double = 170      // 下拉像素 → 拉伸量
    static let pullGain: Double = 1.3             // 饱和增益
    static let pullDecay: Double = 1.15           // 饱和指数
    static let pullMax: Double = 1.25             // 拉伸上限
    static let triggerThreshold: Double = 0.6     // 松手触发阈值
    static let retractDuration: Double = 0.45     // 回缩时长
    static let retractDecay: Double = 11          // 回缩阻尼 exp(-11t)
    static let retractFreq: Double = 9            // 回缩振荡 cos(9t)
    static let hangReach: Double = 31             // 悬垂距离系数
    static let hangReachPow: Double = 1.2
    static let hangRadiusBase: Double = 8         // 悬垂半径基数
    static let hangRadiusGain: Double = 3
    static let restGap: Double = 46               // 脱落后静息点：胶囊底缘＋46
    static let restRadius: Double = 16
    static let fallDamping: Double = 8.5          // 下落阻尼
    static let fallFreq: Double = 17.0            // 下落振荡
    static let riseDuration: Double = 0.5         // 吸回时长
    static let riseBackC1: Double = 1.9           // 吸回 back 缓动 c1
    static let neckMax: Double = 17               // 颈桥最长
    static let gooBlur: Double = 5.5              // 液态融合模糊
    static let gooThreshold: Double = 0.5         // 液态融合阈值
    static let spinnerRadius: Double = 6.7        // 转圈半径系数
    static let spinnerWidth: Double = 2.35        // 转圈线宽系数
    static let spinnerTurnsPerCycle: Double = 2   // 转圈：每 1.71s 两圈
    static let spinnerCycle: Double = 1.71
    static let spinnerBreathePeriod: Double = 0.95
    static let minSpinnerSeconds: Double = 1.0    // 最短转圈（防闪烁）
    static let mergeJellyDecay: Double = 6.2      // 合并果冻衰减
    static let mergeJellyFreq: Double = 19        // 合并果冻频率
}

@inline(__always) private func dripClamp01(_ x: Double) -> Double { min(1, max(0, x)) }
@inline(__always) private func dripLerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
@inline(__always) private func dripSmooth(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = dripClamp01((x - a) / (b - a))
    return t * t * (3 - 2 * t)
}
@inline(__always) private func dripEaseOutCubic(_ x: Double) -> Double {
    let t = 1 - dripClamp01(x)
    return 1 - t * t * t
}

// MARK: - 控制器

/// 水滴状态机。时间驱动：TimelineView 每拍调 tick（读列表 offset、推相位），
/// snapshot(now:) 为纯函数，逐帧算出水滴位置／半径／拉伸／转圈／文案。
@MainActor
final class CapsuleDripController: ObservableObject {
    enum Phase {
        case idle
        case pulling(pull: Double)
        case refreshing(since: Date, taskDone: Bool, minEnd: Date)
        case merging(since: Date, fromPull: Double)
        case retracting(from: Double, t0: Date)
    }

    @Published private(set) var phase: Phase = .idle

    /// 减弱动态：只留文案，不画水滴。
    var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    /// 水滴是否在活动（下拉／刷新／收尾任一非空闲相位）——
    /// 供点子/动态页在水滴指示期间压住提示条的进行中行，免两套提示重叠。
    var isActive: Bool {
        if case .idle = phase { return false }
        return true
    }

    // MARK: 相位推进（每拍调用）

    func tick(now: Date, scrollView: UIScrollView?, onRefresh: @escaping () async -> Void) {
        #if DEBUG
        if demoEnabled {
            tickDemo(now: now, onRefresh: onRefresh)
            return
        }
        #endif
        switch phase {
        case .idle, .pulling:
            tickPull(now: now, scrollView: scrollView, onRefresh: onRefresh)
        case .refreshing(let since, let taskDone, let minEnd):
            if taskDone, now >= minEnd {
                phase = .merging(since: now, fromPull: 1)
                _ = since
            }
        case .merging(let since, _):
            if now.timeIntervalSince(since) > DripK.riseDuration + 0.45 {
                phase = .idle
            }
        case .retracting(_, let t0):
            if now.timeIntervalSince(t0) > DripK.retractDuration {
                phase = .idle
            }
        }
    }

    private func tickPull(now: Date, scrollView: UIScrollView?, onRefresh: @escaping () async -> Void) {
        guard let scrollView else { return }
        // 顶到头后的越界量：offset.y 在顶时＝-adjustedContentInset.top
        let overscroll = -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
        let dragging = scrollView.isDragging
        let pull = pullAmount(overscroll: Double(max(0, overscroll)))
        switch phase {
        case .idle:
            if dragging, overscroll > 0.5 {
                phase = .pulling(pull: pull)
            }
        case .pulling(let current):
            if dragging {
                phase = .pulling(pull: pull)
            } else {
                // 松手：过阈值触发，不到阈值回缩
                if current > DripK.triggerThreshold {
                    triggerRefresh(now: now, onRefresh: onRefresh)
                } else {
                    phase = .retracting(from: current, t0: now)
                }
            }
        default:
            break
        }
    }

    private func triggerRefresh(now: Date, onRefresh: @escaping () async -> Void) {
        phase = .refreshing(since: now, taskDone: false, minEnd: now.addingTimeInterval(DripK.minSpinnerSeconds))
        Haptics.impact(.rigid, intensity: 0.9)
        Task { [weak self] in
            await onRefresh()
            await MainActor.run { [weak self] in
                guard let self else { return }
                if case .refreshing(let since, _, let minEnd) = self.phase {
                    self.phase = .refreshing(since: since, taskDone: true, minEnd: minEnd)
                }
            }
        }
    }

    /// 下拉量 → 拉伸量（参考 dragChanged 原式）。
    func pullAmount(overscroll: Double) -> Double {
        let x = max(0, overscroll) / DripK.pullDenominator
        return min(DripK.pullMax, DripK.pullGain * (1 - exp(-DripK.pullDecay * x)))
    }

    // MARK: DEBUG 演示环（参考 auto 循环，period 5.5s；仅 DEBUG＋启动参数）

    #if DEBUG
    private var demoEnabled: Bool { UserDefaults.standard.bool(forKey: "CapsuleDripDemo") }
    private var demoOrigin: Date?
    private var demoFired = false

    private func tickDemo(now: Date, onRefresh: @escaping () async -> Void) {
        let origin = demoOrigin ?? {
            demoOrigin = now
            return now
        }()
        let e = now.timeIntervalSince(origin)
        let cycle = e.truncatingRemainder(dividingBy: 5.5)
        switch phase {
        case .idle:
            if cycle >= 0.45, cycle < 1.3 {
                phase = .pulling(pull: dripSmooth(0, 0.85, cycle - 0.45))
                demoFired = false
            }
        case .pulling(let current):
            if cycle < 1.3 {
                phase = .pulling(pull: dripSmooth(0, 0.85, cycle - 0.45))
            } else if !demoFired {
                demoFired = true
                if current > DripK.triggerThreshold {
                    triggerRefresh(now: now, onRefresh: onRefresh)
                } else {
                    phase = .retracting(from: current, t0: now)
                }
            }
        case .refreshing(let since, let taskDone, let minEnd):
            // 演示：1.5s 后任务完成，走吸回合环
            if !taskDone, now.timeIntervalSince(since) > 1.5 {
                phase = .refreshing(since: since, taskDone: true, minEnd: minEnd)
            } else if taskDone, now >= minEnd {
                phase = .merging(since: now, fromPull: 1)
            }
        case .merging(let since, _):
            if now.timeIntervalSince(since) > DripK.riseDuration + 0.45 {
                phase = .idle
            }
        case .retracting(_, let t0):
            if now.timeIntervalSince(t0) > DripK.retractDuration {
                phase = .idle
            }
        }
    }
    #endif

    // MARK: 逐帧快照（纯函数）

    struct Snapshot {
        var visible: Bool
        var dropY: Double
        var dropR: Double
        var stretch: Double
        var neckK: Double
        var nub: Double
        var spinnerAlpha: Double
        var spinnerStart: Double
        var spinnerSweep: Double
        var mergeScaleX: Double
        var mergeScaleY: Double
        var captionKey: String?
    }

    func snapshot(at now: Date, capsuleBottomY: Double) -> Snapshot {
        let icy = capsuleBottomY - 18          // 胶囊中心 Y（胶囊设定高 36）
        let rest = capsuleBottomY + DripK.restGap
        let restR = DripK.restRadius
        func hangY(_ q: Double) -> Double { icy + DripK.hangReach * pow(max(q, 0), DripK.hangReachPow) }
        func hangR(_ q: Double) -> Double { DripK.hangRadiusBase + DripK.hangRadiusGain * min(q, 1.2) }

        switch phase {
        case .idle:
            return Snapshot(visible: false, dropY: icy, dropR: 0, stretch: 0, neckK: 0, nub: 0,
                            spinnerAlpha: 0, spinnerStart: 0, spinnerSweep: 0,
                            mergeScaleX: 1, mergeScaleY: 1, captionKey: nil)
        case .pulling(let pull):
            if reduceMotion {
                return Snapshot(visible: true, dropY: capsuleBottomY + 12, dropR: 0, stretch: 0, neckK: 0, nub: 0,
                                spinnerAlpha: 0, spinnerStart: 0, spinnerSweep: 0,
                                mergeScaleX: 1, mergeScaleY: 1,
                                captionKey: pull > DripK.triggerThreshold ? "松开刷新" : "下拉刷新")
            }
            return Snapshot(visible: true, dropY: hangY(pull), dropR: hangR(pull), stretch: 0,
                            neckK: 1, nub: 0, spinnerAlpha: 0, spinnerStart: 0, spinnerSweep: 0,
                            mergeScaleX: 1, mergeScaleY: 1,
                            captionKey: pull > DripK.triggerThreshold ? "松开刷新" : "下拉刷新")
        case .retracting(let from, let t0):
            let dt = now.timeIntervalSince(t0)
            let p = from * exp(-DripK.retractDecay * dt) * cos(DripK.retractFreq * dt)
            return Snapshot(visible: p > 0.02, dropY: hangY(max(0, p)), dropR: hangR(max(0, p)),
                            stretch: 0, neckK: 1, nub: 0, spinnerAlpha: 0, spinnerStart: 0, spinnerSweep: 0,
                            mergeScaleX: 1, mergeScaleY: 1, captionKey: nil)
        case .refreshing(let since, _, _):
            let s = now.timeIntervalSince(since)
            if reduceMotion {
                return Snapshot(visible: true, dropY: capsuleBottomY + 12, dropR: 0, stretch: 0, neckK: 0, nub: 0,
                                spinnerAlpha: 0, spinnerStart: 0, spinnerSweep: 0,
                                mergeScaleX: 1, mergeScaleY: 1, captionKey: "正在刷新…")
            }
            let hang = hangY(1)
            // 下落阻尼（参考 dropY 的 s < riseS 分支，刷新期一直悬在静息点附近）
            let env = exp(-DripK.fallDamping * s) * (cos(DripK.fallFreq * s) + DripK.fallDamping / DripK.fallFreq * sin(DripK.fallFreq * s))
            let dy = rest + (hang - rest) * env
            let vel = (dropYAt(s: s + 0.004, hang: hang, rest: rest, icy: icy) - dy) / 0.004
            let stretch = min(0.26, abs(vel) / 1500)
            let dr = dripLerp(hangR(1), restR, dripSmooth(0, 0.22, s))
            let nub = nubAt(s: s, pStart: 1)
            let (alpha, start, sweep) = spinnerAt(s: s, dr: dr, mergeU: 0)
            return Snapshot(visible: true, dropY: dy, dropR: dr, stretch: stretch,
                            neckK: 0, nub: nub, spinnerAlpha: alpha, spinnerStart: start, spinnerSweep: sweep,
                            mergeScaleX: 1, mergeScaleY: 1, captionKey: "正在刷新…")
        case .merging(let since, _):
            let dt = now.timeIntervalSince(since)
            let u = dripClamp01(dt / DripK.riseDuration)
            // 吸回 back 缓动（参考 dropY 的 rise 分支，c1＝1.9）
            let c1 = DripK.riseBackC1, c3 = c1 + 1
            let back = c3 * u * u * u - c1 * u * u
            let dy = rest + (icy - rest) * back
            let dr = dripLerp(restR, 9, dripSmooth(0.6, 1, u))
            let (alpha, start, sweep) = spinnerAt(s: 99, dr: dr, mergeU: u)
            // 合并果冻：水滴收尾缩放（胶囊本体果冻由墨滴线做）
            let e = exp(-DripK.mergeJellyDecay * dt)
            let sx = 1 + 0.085 * e * sin(DripK.mergeJellyFreq * dt)
            let sy = 1 + 0.11 * e * sin(DripK.mergeJellyFreq * dt + 0.9) * dripSmooth(0, 0.05, dt)
            return Snapshot(visible: u < 1, dropY: dy, dropR: dr, stretch: 0,
                            neckK: 0, nub: 0, spinnerAlpha: alpha, spinnerStart: start, spinnerSweep: sweep,
                            mergeScaleX: sx, mergeScaleY: sy,
                            captionKey: u < 0.8 ? "已更新" : nil)
        }
    }

    /// 参考 dropY 原式（s < riseS 分支与 rise 分支共用）。
    private func dropYAt(s: Double, hang: Double, rest: Double, icy: Double) -> Double {
        if s < 2.45 {
            let env = exp(-DripK.fallDamping * s) * (cos(DripK.fallFreq * s) + DripK.fallDamping / DripK.fallFreq * sin(DripK.fallFreq * s))
            return rest + (hang - rest) * env
        }
        let u = dripClamp01((s - 2.45) / DripK.riseDuration)
        let c1 = DripK.riseBackC1, c3 = c1 + 1
        let back = c3 * u * u * u - c1 * u * u
        return rest + (icy - rest) * back
    }

    /// 断颈残余（参考 nub 原式）。
    private func nubAt(s: Double, pStart: Double) -> Double {
        let t0 = 0.09
        var nub: Double
        if s < t0 { nub = 12 * s / t0 }
        else { nub = max(0, 12 * exp(-13 * (s - t0)) * cos(19 * (s - t0))) }
        return nub * min(1, pStart + 0.4)
    }

    /// 转圈环（参考 spinner 原式；刷新期无限续转，合并期收口淡出）。
    private func spinnerAt(s: Double, dr: Double, mergeU: Double) -> (alpha: Double, start: Double, sweep: Double) {
        if s < 0.2 { return (0, -90, 0) }
        let a = s - 0.2
        let k = (dr / DripK.restRadius) * (1 - 0.35 * dripSmooth(0.05, 0.5, mergeU))
        _ = k
        if mergeU > 0 {
            let alpha = 1 - dripSmooth(0.08, 0.5, mergeU)
            return (alpha, -90, 360)
        }
        if a < 0.34 {
            return (1, -90, 360 * dripEaseOutCubic(a / 0.34))
        }
        let w = max(0, a - 0.34 - 0.1)
        let open = dripSmooth(0, 0.28, w)
        let breathe = 0.5 - 0.5 * cos(2 * .pi * w / DripK.spinnerBreathePeriod)
        let frac = 1 - open * (0.26 + 0.24 * breathe)
        let sweep = 360 * frac
        // 持续转：每 1.71s 两圈（参考 spinDur 恒速段）
        let start = -90 + 360 * DripK.spinnerTurnsPerCycle * (w / DripK.spinnerCycle) + (360 - sweep)
        return (1, start, sweep)
    }
}

// MARK: - 渲染

/// 胶囊底部水滴 overlay：挂在聊天面 .overlay（顶簇宿主之前，
/// 顶簇画在其上，水滴颈部藏进胶囊底缘之后）。不接命中。
struct CapsuleDripOverlay: View {
    @ObservedObject var controller: CapsuleDripController
    var capsuleBottomY: CGFloat
    var scrollHandle: ChatListScrollViewHandle
    var onRefresh: () async -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 120.0)) { timeline in
            let now = timeline.date
            let snap = controller.snapshot(at: now, capsuleBottomY: Double(capsuleBottomY))
            GeometryReader { proxy in
                // 锚点 X＝本页实测宽一半：身份胶囊居中，水滴自其中央正下方垂下。
                let anchorX = proxy.size.width / 2
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        CapsuleDripRenderer.draw(
                            &ctx, snap: snap,
                            anchorX: Double(anchorX),
                            capsuleBottomY: Double(capsuleBottomY),
                            ink: DesignTokens.primaryText,
                            spinnerColor: colorScheme == .dark ? DesignTokens.scrimBlack : DesignTokens.highlightWhite
                        )
                    }
                    if let key = snap.captionKey, snap.visible {
                        // 文案走 LocalizedStringKey：String 变量直传
                        // Text 不查目录，四语文案（目录已备）才生效。
                        Text(LocalizedStringKey(key))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.secondaryText)
                            .position(
                                x: anchorX,
                                y: snap.dropR > 0 ? snap.dropY + snap.dropR + 18 : capsuleBottomY + 30
                            )
                    }
                }
            }
            .onChange(of: now) { _, newNow in
                controller.tick(now: newNow, scrollView: scrollHandle.scrollView, onRefresh: onRefresh)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

enum CapsuleDripRenderer {
    static func draw(
        _ ctx: inout GraphicsContext,
        snap: CapsuleDripController.Snapshot,
        anchorX: Double,
        capsuleBottomY: Double,
        ink: Color,
        spinnerColor: Color
    ) {
        guard snap.visible, snap.dropR > 0.01 else { return }
        let cx = anchorX
        let dy = snap.dropY
        let dr = snap.dropR
        // 速度拉伸（参考原式）
        let rx = dr * (1 - 0.55 * snap.stretch) * snap.mergeScaleX
        let ry = dr * (1 + snap.stretch) * snap.mergeScaleY
        let iBottom = capsuleBottomY
        let gap = (dy - ry) - iBottom
        let neckK = snap.neckK > 0 ? dripClamp01(1 - max(gap, 0) / DripK.neckMax) : 0

        // 液态融合层：模糊＋阈值，水滴与颈桥融成一滴
        ctx.drawLayer { g in
            g.addFilter(.alphaThreshold(min: DripK.gooThreshold, color: ink))
            g.addFilter(.blur(radius: DripK.gooBlur))
            g.drawLayer { l in
                l.fill(Path(ellipseIn: CGRect(x: cx - rx, y: dy - ry, width: 2 * rx, height: 2 * ry)),
                       with: .color(DesignTokens.scrimBlack))
                if neckK > 0, dy > capsuleBottomY + 1 {
                    let wb = max(1.5, 2 * rx * 0.86 * pow(neckK, 1.25))
                    let wt = wb + 16 * neckK + 4
                    var neck = Path()
                    neck.move(to: CGPoint(x: cx - wt / 2, y: iBottom - 6))
                    neck.addLine(to: CGPoint(x: cx + wt / 2, y: iBottom - 6))
                    neck.addQuadCurve(to: CGPoint(x: cx + wb / 2, y: dy),
                                      control: CGPoint(x: cx + wb / 2, y: iBottom + 2))
                    neck.addLine(to: CGPoint(x: cx - wb / 2, y: dy))
                    neck.addQuadCurve(to: CGPoint(x: cx - wt / 2, y: iBottom - 6),
                                      control: CGPoint(x: cx - wb / 2, y: iBottom + 2))
                    l.fill(neck, with: .color(DesignTokens.scrimBlack))
                }
                if snap.nub > 0.2 {
                    var n = Path()
                    n.move(to: CGPoint(x: cx - 11, y: iBottom - 5))
                    n.addLine(to: CGPoint(x: cx + 11, y: iBottom - 5))
                    n.addQuadCurve(to: CGPoint(x: cx, y: iBottom + snap.nub + 3),
                                   control: CGPoint(x: cx + 2, y: iBottom + 1))
                    n.addQuadCurve(to: CGPoint(x: cx - 11, y: iBottom - 5),
                                   control: CGPoint(x: cx - 2, y: iBottom + 1))
                    l.fill(n, with: .color(DesignTokens.scrimBlack))
                }
            }
        }
        // 清晰本体：轮廓抗锯齿
        ctx.fill(Path(ellipseIn: CGRect(x: cx - rx, y: dy - ry, width: 2 * rx, height: 2 * ry)),
                 with: .color(ink))

        // 转圈环
        if snap.spinnerAlpha > 0.01, snap.spinnerSweep > 1 {
            var c = ctx
            c.opacity = snap.spinnerAlpha
            let k = dr / DripK.restRadius
            let rr = DripK.spinnerRadius * k
            var arc = Path()
            arc.addArc(center: CGPoint(x: cx, y: dy), radius: rr,
                       startAngle: .degrees(snap.spinnerStart),
                       endAngle: .degrees(snap.spinnerStart + snap.spinnerSweep),
                       clockwise: false)
            c.stroke(arc, with: .color(spinnerColor),
                     style: StrokeStyle(lineWidth: DripK.spinnerWidth * k, lineCap: .round))
        }
    }
}

// MARK: - 参考参数对照表
//
// | 项 | 参考值（ink-drop-ref.swift） | 本线落点 |
// | 拉伸 | x＝dy/170；dragP＝min(1.25, 1.3·(1−e^(−1.15x))) | 同式，x＝越界量/170 |
// | 触发 | 松手 dragP＞0.6 | 同值 |
// | 回缩 | p＝from·e^(−11t)·cos(9t)，0.45s | 同式 |
// | 悬垂 | hangY＝icy＋31·q^1.2；hangR＝8＋3·min(q,1.2) | 同式，icy＝胶囊底−18 |
// | 静息 | rest＝岛底＋46，restR＝16 | 同式，岛底＝胶囊底缘 |
// | 下落 | env＝e^(−8.5s)·(cos17s＋8.5/17·sin17s) | 同式 |
// | 吸回 | rise 0.5s，back c1＝1.9 | 同式 |
// | 颈桥 | neckMax 17；wb＝2rx·0.86·neckK^1.25 | 同式 |
// | 液态 | alphaThreshold 0.5＋blur 5.5 | 同值 |
// | 转圈 | r＝6.7k，线宽 2.35k，每 1.71s 两圈，呼吸 0.95s | 同式；刷新期无限续转（参考定长 2.45s 改为任务完成才吸回） |
// | 触感 | rigid 0.9（触发时） | 同值 |
// | 驱动 | TimelineView 120Hz | 同值 |
// | 不搬 | 整机取景／镜头推近／纸面点阵／内容位移／鬼手 | 演示专用，聊天列表由系统回弹接管 |
