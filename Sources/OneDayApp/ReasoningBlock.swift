import OneDayCore
import OneDayDesign
import SwiftUI

/// 直播状态文案微光（2026-12-05 照参照源码
/// ThinkingTextGradient 移植）：底文案恒在，一道
/// 弱色光带自左向右扫过——周期 2000ms（HQ shimmer 2s）、缓动
/// cubic-bezier(0.25, 0.1, 0.25, 1)、整程不回头
/// （repeat 不反向）；光带行程映射同源：缓动进
/// 度 0–0.18 与 0.82–1 两端停驻、0.18–0.82 扫
/// 过；带形为 3 倍文宽的渐变层（0.3 透明→0.45
/// 全→0.55 全→0.7 透明）。Reduce Motion 时只
/// 出底文案。字阶与底色由调用点环境注入（同头
/// 行口径），本件只定带色与运动
struct LiveShimmerText: View {
    let text: String
    /// 光带色（参照源码的 muted 一档）
    var bandColor: Color
    /// 行数上限（默认 1；活动行思考原文态给 2）
    var lineLimit: Int = 1

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var textWidth: CGFloat = 0

    /// 微光周期（秒，HQ shimmer 周期 2s）
    private static let cycle: Double = 2.0

    var body: some View {
        Text(text)
            .lineLimit(lineLimit)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { textWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, newValue in
                            textWidth = newValue
                        }
                }
            }
            .overlay {
                if textWidth > 0 && !reduceMotion {
                    TimelineView(
                        .periodic(from: .now, by: 1.0 / 30.0)
                    ) { context in
                        Text(text)
                            .lineLimit(lineLimit)
                            .foregroundStyle(bandColor)
                            .mask {
                                bandMask(at: context.date)
                            }
                    }
                }
            }
    }

    /// 光带罩：3 倍文宽渐变层，按源码行程映射平移
    private func bandMask(at date: Date) -> some View {
        let width = textWidth
        let raw = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: Self.cycle) / Self.cycle
        let eased = Self.cubicBezierEase(raw)
        let travel: Double
        if eased <= 0.18 {
            travel = 0
        } else if eased >= 0.82 {
            travel = 1
        } else {
            travel = (eased - 0.18) / 0.64
        }
        return GeometryReader { proxy in
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.3),
                    .init(color: DesignTokens.scrimBlack, location: 0.45),
                    .init(color: DesignTokens.scrimBlack, location: 0.55),
                    .init(color: .clear, location: 0.7),
                ],
                startPoint: .leading, endPoint: .trailing
            )
            .frame(width: width * 3, height: proxy.size.height)
            .offset(x: -2 * width * (1 - travel))
        }
    }

    /// cubic-bezier(0.25, 0.1, 0.25, 1) 求值（参照
    /// 源码 Easing.bezier 同参）：牛顿迭代解 x(t)
    /// ＝x 后取 y(t)
    private static func cubicBezierEase(_ x: Double) -> Double {
        let x1 = 0.25, y1 = 0.1, x2 = 0.25, y2 = 1.0
        func sampleX(_ t: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * x1 + 3 * u * t * t * x2
                + t * t * t
        }
        func sampleY(_ t: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * y1 + 3 * u * t * t * y2
                + t * t * t
        }
        func sampleDX(_ t: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * x1 + 6 * u * t * (x2 - x1)
                + 3 * t * t * (1 - x2)
        }
        var t = x
        for _ in 0..<6 {
            let err = sampleX(t) - x
            if abs(err) < 1e-6 { break }
            let d = sampleDX(t)
            if abs(d) < 1e-6 { break }
            t -= err / d
        }
        return sampleY(min(max(t, 0), 1))
    }
}
