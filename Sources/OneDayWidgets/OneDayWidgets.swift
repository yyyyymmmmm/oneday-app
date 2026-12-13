import ActivityKit
import OneDayCore
import OneDayDesign
import SwiftUI
import WidgetKit

/// 锁屏与灵动岛共用品牌标记的单色轮廓。
@main
struct OneDayWidgets: WidgetBundle {
    var body: some Widget {
        RunLiveActivityWidget()
    }
}

private struct ActivityMark: View {
    let size: CGFloat

    var body: some View {
        SwallowMark()
            .fill(DesignTokens.onAccent)
            .frame(width: size, height: size)
            .background(DesignTokens.accent, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct RunLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(
            for: RunLiveActivityAttributes.self
        ) { context in
            // 锁屏面：浅色底＋飞燕＋任务名＋状态＋整轮计时
            HStack(spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    ActivityMark(size: 36)
                    if context.state.phase == .approval {
                        Circle()
                            .fill(DesignTokens.warning)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(DesignTokens.highlightWhite, lineWidth: 1.5))
                            .offset(x: 3, y: -3)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.taskName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(context.state.displayStatus)
                        .font(.caption)
                        .foregroundStyle(
                            context.state.phase == .failed
                                ? DesignTokens.danger : Color.secondary
                        )
                        .lineLimit(1)
                }
                Spacer()
                if context.state.phase.isTerminal {
                    Image(systemName: context.state.phase == .failed
                        ? "exclamationmark.circle.fill"
                        : "checkmark.circle.fill")
                        .foregroundStyle(
                            context.state.phase == .failed
                                ? DesignTokens.danger : DesignTokens.accent
                        )
                } else {
                    Text(context.state.startedAt, style: .timer)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
            .activityBackgroundTint(DesignTokens.highlightWhite.opacity(0.92))
            .activitySystemActionForegroundColor(
                DesignTokens.accent
            )
            .widgetURL(URL(string: context.state.phase == .approval
                ? "oneday://approvals" : "oneday://chat"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ZStack(alignment: .topTrailing) {
                        ActivityMark(size: 30)
                        if context.state.phase == .approval {
                            Circle()
                                .fill(DesignTokens.warning)
                                .frame(width: 9, height: 9)
                                .offset(x: 2, y: -2)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.phase.isTerminal {
                        Image(systemName: context.state.phase == .failed
                            ? "exclamationmark.circle.fill"
                            : "checkmark.circle.fill")
                            .foregroundStyle(
                                context.state.phase == .failed
                                    ? DesignTokens.danger
                                    : DesignTokens.accent
                            )
                    } else {
                        Text(context.state.startedAt, style: .timer)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.taskName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(context.state.displayStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                ActivityMark(size: 20)
            } compactTrailing: {
                if context.state.phase == .approval {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                } else if context.state.phase.isTerminal {
                    Image(systemName: context.state.phase == .failed
                        ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(
                            context.state.phase == .failed
                                ? DesignTokens.danger
                                : DesignTokens.accent
                        )
                } else {
                    Text(context.state.startedAt, style: .timer)
                        .font(.caption2.monospacedDigit())
                        .frame(maxWidth: 44)
                }
            } minimal: {
                ActivityMark(size: 18)
            }
            .widgetURL(URL(string: context.state.phase == .approval
                ? "oneday://approvals" : "oneday://chat"))
            .keylineTint(DesignTokens.accent)
        }
    }
}
