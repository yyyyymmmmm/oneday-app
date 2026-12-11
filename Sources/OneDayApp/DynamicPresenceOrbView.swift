import OneDayDesign
import SwiftUI
import OneDayCore

/// 3 款天体动态头像（太阳 · 月亮 · 星星）：
/// - 白天模式（浅色外观）：完全透明底 + 暖阳金黄动态矢量图形（无黑底、无深色圆壳，清爽通透）；
/// - 夜间模式（深色外观）：同一套 3 款天体形状自动切为夜光态（透明底 + 柔光天体）；
/// - 完整支持 6 种任务状态动效（idle / connecting / working / creating / waiting / milestone）与 Reduce Motion。
enum PresenceOrbPalette: String, CaseIterable, Sendable, Hashable {
    /// 昼夜自动（默认）：浅色模式显示太阳、深色模式自动切换月亮
    case auto
    /// 太阳（曜阳）：8 道圆润日芒公转 + 日核暖光呼吸
    case sun
    /// 月亮（静月）：弯月潮汐微摇 + 双伴星交替闪烁
    case moon
    /// 星星（启明）：四角星芒呼吸/自转 + 对角辅星脉冲
    case star

    static func resolve(presetID: String?) -> PresenceOrbPalette {
        switch presetID {
        case nil, "yiriban", "yiriban-auto":
            return .auto
        case "yiriban-sun":
            return .sun
        case "yiriban-moon", "yiriban-sleep", "yiriban-work":
            return .moon
        case "yiriban-star", "yiriban-focus", "yiriban-travel":
            return .star
        default:
            return .auto
        }
    }

    var title: String {
        switch self {
        case .auto: return "昼夜自动"
        case .sun: return "太阳"
        case .moon: return "月亮"
        case .star: return "星星"
        }
    }

    var motionCaption: String {
        switch self {
        case .auto: return "浅色太阳 · 深色月亮"
        case .sun: return "日芒公转 · 浅深适配"
        case .moon: return "潮汐微摇 · 浅深适配"
        case .star: return "星芒呼吸 · 浅深适配"
        }
    }

    /// 环境光晕基色（白天暖金、夜间深蓝光晕由视图按 colorScheme 分流）
    var primaryGlow: Color {
        switch self {
        case .auto, .sun: return DesignTokens.celestialGold // 天象金（浅暖阳／暗亮金）
        case .moon: return DesignTokens.celestialGold // 天象金（浅暖阳／暗亮金）
        case .star: return DesignTokens.celestialGold // 天象金（浅暖阳／暗亮金）
        }
    }

    var nightGlow: Color {
        switch self {
        case .auto, .moon: return Color(red: 0.149, green: 0.435, blue: 0.910)
        case .sun: return DesignTokens.accent // Ivory Tide 强调蓝
        case .star: return Color(red: 0.094, green: 0.451, blue: 0.961)
        }
    }

    var rimHighlight: Color {
        switch self {
        case .auto, .moon: return Color(red: 0.725, green: 0.859, blue: 1.000)
        case .sun: return Color(red: 1.000, green: 0.847, blue: 0.380)
        case .star: return Color(red: 0.690, green: 0.863, blue: 1.000)
        }
    }
}

/// 大厂级昼夜自适应天体动态头像组件（太阳 · 月亮 · 星星）：
/// - 白天模式（`colorScheme == .light`）：背景完全透明，3 款天体均以明亮暖金黄动态图形呈现；
/// - 夜间模式（`colorScheme == .dark`）：自动切换为夜光天体（透明底），形状与动效完全一致。
struct DynamicPresenceOrbView: View {
    let diameter: CGFloat
    var motion: BotAvatarMotionState = .idle
    var palette: PresenceOrbPalette = .auto

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.avatarStaticFrame) private var avatarStaticFrame
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppearanceStorageKeys.appearanceMode)
    private var appearanceModeRaw = AppearanceMode.system.rawValue

    @State private var breathePhase = false
    @State private var orbitPhase = false
    @State private var twinklePhase = false
    @State private var ripplePhase = false

    /// 用户选了浅色或深色时立刻按选择走，不等窗口 trait 追上。
    private var isNight: Bool {
        switch AppearanceMode(rawValue: appearanceModeRaw) ?? .system {
        case .dark: return true
        case .light: return false
        case .system: return colorScheme == .dark
        }
    }

    /// 昼夜自动模式下：浅色呈现太阳，深色自动切换为月亮。
    private var effectivePalette: PresenceOrbPalette {
        if palette == .auto {
            return isNight ? .moon : .sun
        }
        return palette
    }

    /// 光晕色：单套强调色（系统蓝）向白掺合；day 参数保留调用点兼容，
    /// 强调色本身随外观自动适配，不再按昼夜取两档。
    private func tone(day: Bool, white: Double) -> Color {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(DesignTokens.accent).getRed(&r, green: &g, blue: &b, alpha: &a)
        let t = min(1, max(0, white))
        return Color(
            red: Double(r) + (1 - Double(r)) * t,
            green: Double(g) + (1 - Double(g)) * t,
            blue: Double(b) + (1 - Double(b)) * t
        )
    }

    /// Single stroke color with enough contrast against both light and dark pages.
    private var outlineColor: Color {
        if effectivePalette == .moon {
            return isNight ? Color(red: 0.74, green: 0.85, blue: 1.0)
                : Color(red: 0.30, green: 0.42, blue: 0.56)
        }
        return isNight ? Color(red: 1.0, green: 0.81, blue: 0.41)
            : Color(red: 0.66, green: 0.43, blue: 0.12)
    }

    private var activeRim: Color {
        switch motion {
        case .waiting:
            return Color(red: 0.984, green: 0.749, blue: 0.141)
        case .milestone:
            return Color(red: 0.204, green: 0.827, blue: 0.600)
        default:
            return tone(day: !isNight, white: 0.35)
        }
    }

    private var breathDuration: Double {
        switch motion {
        case .idle: return 3.4
        case .connecting: return 1.7
        case .working: return 1.25
        case .creating: return 1.1
        case .waiting: return 1.65
        case .milestone: return 0.9
        }
    }

    private var orbitDuration: Double {
        switch motion {
        case .idle: return 22.0
        case .connecting: return 3.2
        case .working: return 2.4
        case .creating: return 2.8
        case .waiting: return 6.0
        case .milestone: return 1.8
        }
    }

    var body: some View {
        ZStack {
            if motion == .connecting || motion == .creating || motion == .waiting {
                Circle()
                    .strokeBorder(activeRim.opacity(0.42), lineWidth: max(1, diameter * 0.018))
                    .scaleEffect(ripplePhase ? 1.05 : 0.90)
                    .opacity(ripplePhase ? 0.2 : 0.8)
                    .animation(reduceMotion ? nil : .easeOut(duration: 1.5).repeatForever(autoreverses: true), value: ripplePhase)
            }
            celestialHero
                .scaleEffect(breathePhase ? 1.025 : 0.975)
                .animation(reduceMotion ? nil : .easeInOut(duration: breathDuration).repeatForever(autoreverses: true), value: breathePhase)
        }
        .frame(width: diameter, height: diameter)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: isNight)
        .onAppear { startAnimations() }
        .onChange(of: motion) { _, _ in restartAnimations() }
        .onChange(of: palette) { _, _ in restartAnimations() }
        .onChange(of: reduceMotion) { _, _ in restartAnimations() }
        .onChange(of: colorScheme) { _, _ in restartAnimations() }
        .onChange(of: appearanceModeRaw) { _, _ in restartAnimations() }
        .accessibilityLabel(accessibilityStateLabel)
    }

    @ViewBuilder
    private var celestialHero: some View {
        let width = max(1, diameter * 0.038)
        let stroke = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        switch effectivePalette {
        case .auto, .sun:
            ZStack {
                Circle()
                    .strokeBorder(outlineColor, lineWidth: width)
                    .frame(width: diameter * 0.37, height: diameter * 0.37)
                ForEach(0..<8, id: \.self) { index in
                    Capsule()
                        .fill(outlineColor)
                        .frame(width: width, height: diameter * 0.114)
                        .offset(y: -diameter * 0.31)
                        .rotationEffect(.degrees(Double(index) * 45))
                }
            }
            .rotationEffect(.degrees(orbitPhase ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: orbitDuration).repeatForever(autoreverses: false), value: orbitPhase)
        case .moon:
            ZStack {
                Image(systemName: "moon")
                    .resizable()
                    .scaledToFit()
                    .frame(width: diameter * 0.59, height: diameter * 0.59)
                    .foregroundStyle(outlineColor)
                    .rotationEffect(.degrees(breathePhase ? 4 : -4))
                satelliteStar
                    .offset(x: diameter * 0.20, y: -diameter * 0.19)
            }
        case .star:
            ZStack {
                FourPointStarShape()
                    .stroke(outlineColor, style: stroke)
                    .frame(width: diameter * 0.54, height: diameter * 0.59)
                    .rotationEffect(.degrees(breathePhase ? 4 : -4))
                satelliteStar
                    .offset(x: diameter * 0.26, y: -diameter * 0.24)
            }
        }
    }

    private var satelliteStar: some View {
        FourPointStarShape()
            .stroke(outlineColor, style: StrokeStyle(lineWidth: max(0.7, diameter * 0.019), lineJoin: .round))
            .frame(width: diameter * 0.14, height: diameter * 0.14)
            .opacity(twinklePhase ? 1.0 : 0.62)
            .animation(reduceMotion ? nil : .easeInOut(duration: breathDuration).repeatForever(autoreverses: true), value: twinklePhase)
    }

    private var accessibilityStateLabel: String {
        switch motion {
        case .idle: return L10n.string("智能体待命")
        case .connecting: return L10n.string("正在连接")
        case .working: return L10n.string("正在处理任务")
        case .creating: return L10n.string("正在生成内容")
        case .waiting: return L10n.string("等待确认")
        case .milestone: return L10n.string("任务已完成")
        }
    }

    private func startAnimations() {
        // 静帧场合（设置预览）：四相位恒初始值、不挂动画
        guard !avatarStaticFrame else {
            breathePhase = false
            orbitPhase = false
            twinklePhase = false
            ripplePhase = false
            return
        }
        guard !reduceMotion else {
            breathePhase = false
            orbitPhase = false
            twinklePhase = false
            ripplePhase = false
            return
        }
        if !breathePhase { breathePhase = true }
        if !orbitPhase { orbitPhase = true }
        if !twinklePhase { twinklePhase = true }
        if !ripplePhase { ripplePhase = true }
    }

    private func restartAnimations() {
        breathePhase = false
        orbitPhase = false
        twinklePhase = false
        ripplePhase = false
        guard !avatarStaticFrame, !reduceMotion else { return }
        DispatchQueue.main.async {
            breathePhase = true
            orbitPhase = true
            twinklePhase = true
            ripplePhase = true
        }
    }
}

// MARK: - 矢量天体几何（四角星芒 + 饱满新月）

private struct FourPointStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let cx = rect.midX
        let cy = rect.midY
        let pinch: CGFloat = 0.22

        var path = Path()
        path.move(to: CGPoint(x: cx, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: cy),
            control: CGPoint(x: cx + w * pinch * 0.45, y: cy - h * pinch * 0.45)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx, y: rect.maxY),
            control: CGPoint(x: cx + w * pinch * 0.45, y: cy + h * pinch * 0.45)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.minX, y: cy),
            control: CGPoint(x: cx - w * pinch * 0.45, y: cy + h * pinch * 0.45)
        )
        path.addQuadCurve(
            to: CGPoint(x: cx, y: rect.minY),
            control: CGPoint(x: cx - w * pinch * 0.45, y: cy - h * pinch * 0.45)
        )
        path.closeSubpath()
        return path
    }
}
