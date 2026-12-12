import OneDayCore
import OneDayDesign
import SwiftUI

/// 用户预定统一用日历＋时钟角标，日期和时间位于标题下方。
struct CronOverviewRow: View {
    let item: HubCronItem

    var body: some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingSM) {
            calendarTile(withBadge: true)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                HStack(spacing: OneDayMetrics.rowInnerGap) {
                    Text(item.job.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(
                            item.job.enabled ? DesignTokens.pageText : DesignTokens.pageHint
                        )
                        .lineLimit(1)
                    if !item.job.enabled {
                        Text("已暂停")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.pageHint)
                    }
                }
                ForEach(planLines, id: \.self) { line in
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.pageHint)
                        .lineLimit(1)
                }
                ForEach(timeLines, id: \.self) { line in
                    Text(line).font(.subheadline).monospacedDigit().foregroundStyle(DesignTokens.pageHint)
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
        }
    }

    /// 中列计划说明（数据设计 §3.4；§344 起时间不
    /// 进中列）：提醒/每日有下次时刻时中列不出文
    /// 本（时刻在右列），取不到回落 scheduleText；
    /// 间隔行给间隔说明；其他周期给计划说明
    private var planLines: [String] {
        switch item.kind {
        case .reminder, .daily:
            return item.nextRunAt == nil
                ? [item.job.scheduleText] : []
        case .interval:
            if let intervalText = item.intervalText {
                return [intervalText]
            }
            return [item.job.scheduleText]
        case .otherRecurring:
            return [item.job.scheduleText]
        }
    }

    /// 右段时间列（§344）：提醒＝下次「M月d日」＋
    /// 「HH:mm」两行；每日＝下次「HH:mm」；间隔＝
    /// 上次运行相对时刻；其他周期＝下次 short 时刻。
    /// 取不到时刻返回空列（不编造，与 §3.4 同口径）
    private var timeLines: [String] {
        switch item.kind {
        case .reminder:
            guard let next = item.nextRunAt else { return [] }
            return [
                next.formatted(date: .long, time: .omitted),
                AdminFormat.timeOnly(next),
            ]
        case .daily:
            guard let next = item.nextRunAt else { return [] }
            return [AdminFormat.timeOnly(next)]
        case .interval:
            guard let last = item.lastRunAt else { return [] }
            return ["上次运行 \(last.formatted(.relative(presentation: .named)))"]
        case .otherRecurring:
            guard let next = item.nextRunAt else { return [] }
            return [AdminFormat.short(next)]
        }
    }

    /// 时钟是任务标识，使用主题强调色及其配套的前景色。
    private func calendarTile(withBadge: Bool) -> some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                RoundedRectangle(cornerRadius: OneDayMetrics.radiusThumb)
                    .fill(DesignTokens.pageBackground)
                RoundedRectangle(cornerRadius: OneDayMetrics.radiusThumb)
                    .stroke(DesignTokens.pageHint.opacity(0.3), lineWidth: 0.5)
                Image(systemName: "calendar")
                    .font(.system(size: FrameworkIcon.tabGlyphSize))
                    .foregroundStyle(DesignTokens.pageText)
            }
            .frame(width: 44, height: 44)

            if withBadge {
                // 0.36.0（无障碍 A11Y-D2 部分）：角标
                // 字形原 8pt 过小——徽标 16→18、字形
                // 8→10 放大一档（图形角标非文字，放大
                // 后仍属装饰级尺寸，已在台账注明）
                ZStack {
                    Circle().fill(DesignTokens.accent)
                    Image(systemName: "clock.fill")
                        .font(.system(size: FrameworkIcon.badgeGlyphSize, weight: .bold))
                        .foregroundStyle(DesignTokens.onAccent)
                }
                .frame(width: 18, height: 18)
                .offset(x: 4, y: 4)
            }
        }
        .frame(width: 48, height: 48)
    }

}
