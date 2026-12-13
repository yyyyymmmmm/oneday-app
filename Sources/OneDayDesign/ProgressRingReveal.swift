import SwiftUI

/// ProgressRingReveal — 轻量确定性进度环（一次揭示，不循环）。
///
/// 编排参数取自 Stringers 参考实现 Particle Ring Score Reveal
/// （https://stringers.io/motion/code/swiftui/particle-ring-score-reveal.swift；
/// 全文留档 ~/workspace/progress-ring-20261206/ref.swift，实录逐帧已核）：
/// 只取它的“环揭晓”编排——环扫窗口与数字滚动窗口的相对时序、缓动、
/// 模糊/缩放与几何比例；不移植 5.3333s 循环、罐子 JarShape、38 颗微粒、
/// Metal 光球 Orb（demo 装饰，与目标完成度无关）。
/// 颜色抄形不抄色：环用简报指定的 Ivory 强调蓝，完成态走 success 绿，
/// 不用参考的红黄橙微粒配色。
///
/// 参数对照见 ~/workspace/progress-ring-20261206/PARAMS.md。
public struct ProgressRingReveal: View {
    /// 真实完成度 0...1（目标完成度是真实数值，不是循环 demo）。
    public var progress: Double
    /// 外框边长；环外径贴合该边长。
    public var size: CGFloat
    /// 环线宽；默认按参考比例 size * 0.122。
    public var lineWidth: CGFloat?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var startDate: Date?
    @State private var finished = false

    // MARK: 参考时间轴（相对量；参考绝对值见 PARAMS.md）
    /// 环扫时长：参考 merge 1.45→2.05 ＝ 0.60s（sstep 缓动）。
    private static let ringDuration: Double = 0.60
    /// 数字滚动起点：参考 numA 2.60 相对 mergeA 1.45 ＝ 1.15s
    ///（环扫 0.60s ＋ 窗口间隔 0.55s，与参考相对时序一致）。
    private static let numberStart: Double = 1.15
    /// 数字滚动时长：参考 num 2.60→3.45 ＝ 0.85s。
    private static let numberDuration: Double = 0.85
    /// 总时长：1.15 ＋ 0.85 ＝ 2.00s。
    private static let totalDuration: Double = 2.00

    private var clampedProgress: Double { min(1, max(0, progress)) }
    private var percent: Int { Int((clampedProgress * 100).rounded()) }
    private var isComplete: Bool { clampedProgress >= 1 }

    // MARK: 参考几何（W 为参考场景宽；本组件以外框边长 size 为准换算）
    /// 参考 ringR 0.245W；外径 0.558W → 换算 0.439 * size。
    private var ringRadius: CGFloat { size * 0.439 }
    /// 参考 ringThick 0.068W → 换算 0.122 * size。
    private var resolvedLineWidth: CGFloat { lineWidth ?? size * 0.122 }
    /// 参考字号 W*0.205 → 换算 0.367 * size。
    private var fontSize: CGFloat { size * 0.367 }

    // MARK: 颜色（简报指定值；动态色写法同 Palette.omColor）
    /// Ivory 强调蓝：浅 #4176E6 / 深 #7AAAFF。
    private static let ringBlue = DesignTokens.accent
    /// 完成态 success：#22C55E。
    private static let ringGreen = DesignTokens.success

    public init(progress: Double, size: CGFloat, lineWidth: CGFloat? = nil) {
        self.progress = progress
        self.size = size
        self.lineWidth = lineWidth
    }

    public var body: some View {
        if reduceMotion || finished {
            finalView
        } else {
            TimelineView(.animation) { context in
                ringAndNumber(
                    ringPhase: ringPhase(at: elapsed(at: context.date)),
                    numberPhase: numberPhase(at: elapsed(at: context.date))
                )
            }
            .task {
                startDate = Date()
                try? await Task.sleep(for: .seconds(Self.totalDuration))
                finished = true
            }
        }
    }

    /// 终态：环扫满、数字落定（减弱动效与揭示结束后均走此态）。
    private var finalView: some View {
        ringAndNumber(ringPhase: 1, numberPhase: 1)
    }

    private func elapsed(at date: Date) -> Double {
        guard let startDate else { return 0 }
        return date.timeIntervalSince(startDate)
    }

    /// 环扫相位：参考 merge 窗的 sstep 缓动。
    private func ringPhase(at t: Double) -> Double {
        progressRingSstep(0, Self.ringDuration, t)
    }

    /// 数字滚动相位 0...1（未到窗口为 0）。
    private func numberPhase(at t: Double) -> Double {
        progressRingClamp01((t - Self.numberStart) / Self.numberDuration)
    }

    private func ringAndNumber(
        ringPhase: Double, numberPhase: Double
    ) -> some View {
        // 参考数字缓动 e = 1-(1-np)^3.2；数字 0→目标百分比。
        let e = 1 - pow(1 - numberPhase, 3.2)
        let value = Int((clampedProgress * 100 * e).rounded())
        // 参考数字清晰度：sharp = sstep(0.25, 1.0, np)，
        // blur (1-sharp)*11；缩放 0.86→1.0（sstep(0,1,np)）。
        let sharp = progressRingSstep(0.25, 1.0, numberPhase)
        let scale = progressRingLerp(
            0.86, 1.0, progressRingSstep(0, 1, numberPhase)
        )
        return ZStack {
            Circle()
                .stroke(DesignTokens.tertiaryBackground, lineWidth: resolvedLineWidth)
            Circle()
                .trim(from: 0, to: clampedProgress * ringPhase)
                .stroke(
                    isComplete ? Self.ringGreen : Self.ringBlue,
                    style: StrokeStyle(
                        lineWidth: resolvedLineWidth, lineCap: .round
                    )
                )
                .rotationEffect(.degrees(-90))
            Text("\(value)")
                .font(
                    .system(
                        size: fontSize, weight: .semibold, design: .default
                    ).monospacedDigit()
                )
                .foregroundStyle(DesignTokens.primaryText)
                .blur(radius: (1 - sharp) * 11)
                .scaleEffect(scale)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            String(localized: "目标完成度：\(percentText)")
        )
    }

    /// 无障碍标签报最终百分比（如“目标完成度：65%”），揭示
    /// 过程中不跟随逐帧数字跳动。
    private var percentText: String { "\(percent)%" }
}

// MARK: - 参考同款小函数（与 ref.swift 的 clamp01/sstep/lerp 同式，
// 本模块内加前缀，避免与 OneDayApp 登录环的全局同名函数冲突）

@inline(__always) private func progressRingClamp01(_ x: Double) -> Double {
    min(1, max(0, x))
}

@inline(__always) private func progressRingSstep(
    _ a: Double, _ b: Double, _ x: Double
) -> Double {
    let t = progressRingClamp01((x - a) / (b - a))
    return t * t * (3 - 2 * t)
}

@inline(__always) private func progressRingLerp(
    _ a: Double, _ b: Double, _ t: Double
) -> Double {
    a + (b - a) * t
}
