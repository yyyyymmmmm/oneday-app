import OneDayDesign
import SwiftUI

/// 只有活动状态使用光带。原文负责排版和朗读，叠层不参与行高计算。
struct LiveShimmerText: View {
    let text: String
    var bandColor: Color = DesignTokens.pageText
    var lineLimit: Int? = 1
    var tint: Color = DesignTokens.accent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: some View {
        Text(verbatim: text).lineLimit(lineLimit)
    }

    var body: some View {
        frame(at: nil, reduceMotion: reduceMotion)
    }

    /// 指定时刻时只绘制一帧，可在不运行时钟的情况下校验相位与排版。
    func frame(at time: TimeInterval?, reduceMotion: Bool) -> some View {
        label.overlay {
            if !reduceMotion {
                LiveTextBand(ink: bandColor, tint: tint, time: time)
                    .mask { label }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// 时间轴只重绘字形内的渐变。标题计时、展开或行复用都沿用同一相位。
private struct LiveTextBand: View {
    let ink: Color
    let tint: Color
    let time: TimeInterval?
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        Group {
            if let time {
                gradient(at: time)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tick in
                    gradient(at: tick.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .transaction { $0.animation = nil }
    }

    private func gradient(at instant: TimeInterval) -> LinearGradient {
        // 工具可能只在屏幕上停留一帧。让光带在字形内往返，任意时刻加入都不会从字外起步。
        let phase = instant.truncatingRemainder(dividingBy: 2) * .pi
        let radius: CGFloat = 0.39
        let offset = CGFloat(sin(phase)) * 0.32
        let center: CGFloat = direction == .rightToLeft ? 0.5 + offset : 0.5 - offset
        // 在主题色中混入正文色，避免自定义强调色过浅冲淡文字。
        let wing = tint.mix(with: ink, by: 0.35)
        return LinearGradient(
            stops: [
                .init(color: wing.opacity(0), location: 0),
                .init(color: wing, location: 0.28),
                .init(color: ink, location: 0.46),
                .init(color: ink, location: 0.54),
                .init(color: wing, location: 0.72),
                .init(color: wing.opacity(0), location: 1)
            ],
            startPoint: UnitPoint(x: center - radius, y: 0.5),
            endPoint: UnitPoint(x: center + radius, y: 0.5)
        )
    }
}
