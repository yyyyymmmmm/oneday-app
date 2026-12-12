import OneDayCore
import OneDayDesign
import SwiftUI

/// 活动步新卡面（2026-12-02 对尺 Muse 规格）：活
/// 动页与聊天实时活动条共用——一行只留状态小标、
/// 标题（动作＋对象）、内容句。聊天活动条另显示小时间；路径、
/// 时长重复、假箭头、来源行一律不进。点开是详情
/// 页整份档案（ActivityStepDetailView）。

struct ActivityStepRowView: View {
    let record: ActivityStepRecord
    /// 轨线是否画到本行止（同组末行 true）
    var isLast: Bool = true
    /// 是否画左侧连接轨（活动页分组列表开；聊天活
    /// 动条单步独立成卡时关）
    var showsRail: Bool = false
    /// 行间留白（轨线随行高延伸，留白计入文本列）
    var bottomSpacing: CGFloat = 0

    var body: some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            statusIcon.frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: showsRail ? 6 : 4) {
                Text(record.title)
                    .font(.subheadline.weight(showsRail || record.status == .running ? .semibold : .medium))
                    .foregroundStyle(DesignTokens.pageText)
                    .lineLimit(showsRail ? nil : 2)
                if showsRail || (record.status != .running && record.status != .unconfirmed), !record.contentLine.isEmpty,
                   record.contentLine != record.title {
                    if showsRail {
                        Text(verbatim: record.contentLine)
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.pageHint)
                            .lineSpacing(3)
                    } else {
                        MarkdownText(record.contentLine, textSurface: .pageHint)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.pageHint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !showsRail, let startedAt = record.startedAt {
                    Text(LedgerClock.time(startedAt))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.pageHint)
                }
            }
            .padding(.bottom, bottomSpacing)
            Spacer(minLength: 0)
        }
        .background(alignment: .leading) {
            if showsRail, !isLast {
                ActivityStepRail()
                    .stroke(style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [2, 3]))
                    .foregroundStyle(DesignTokens.pageHint.opacity(0.5))
                    .frame(width: 1)
                    .frame(width: 26)
                    .padding(.top, 26)
                    .padding(.bottom, 2)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(record.status.localizedLabel)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch record.status {
        case .running:
            ProgressView()
                .controlSize(.small)
                .tint(DesignTokens.accent)
                .frame(width: 24, height: 24)
        case .unconfirmed:
            Image(systemName: "questionmark.circle")
                .font(.title3)
                .foregroundStyle(DesignTokens.warning)
                .frame(width: 24, height: 24)
        case .succeeded:
            Image(systemName: "checkmark.circle")
                .font(.title3)
                .foregroundStyle(DesignTokens.successText)
                .frame(width: 24, height: 24)
        case .failed:
            Image(systemName: "xmark.circle")
                .font(.title3)
                .foregroundStyle(DesignTokens.danger)
                .frame(width: 24, height: 24)
        }
    }
}

/// 活动步详情页（整份档案）：状态、描述、工具名、
/// 参数全文、复合命令拆条、返回输出、起止与耗时。
struct ActivityStepDetailView: View {
    let record: ActivityStepRecord
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingL
            ) {
                header
                metaBlock
                if record.commandSegments.count > 1 {
                    segmentsBlock
                }
                argumentsBlock
                outputBlock
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OneDayMetrics.spacingM)
        }
        .background(DesignTokens.pageBackground)
        .tint(DesignTokens.accent)
        .navigationTitle(record.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if let onClose { onClose() } else { dismiss() }
                } label: {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("关闭")
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            Text(record.status.localizedLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(statusColor)
            Text(record.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(DesignTokens.pageText)
            if record.status != .running && record.status != .unconfirmed, !record.contentLine.isEmpty {
                MarkdownText(record.contentLine, textSurface: .pageHint)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.pageHint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var metaBlock: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            metaRow(label: "工具", value: record.toolName, mono: true)
            if record.parentSessionID != nil { metaRow(label: "执行者", value: L10n.string("子代理")) }
            if let startedAt = record.startedAt {
                metaRow(
                    label: "开始",
                    value: DisplayDate.dateTime(
                        Date(timeIntervalSince1970: startedAt)
                    )
                )
            }
            if let endedAt = record.endedAt {
                metaRow(
                    label: "结束",
                    value: DisplayDate.dateTime(
                        Date(timeIntervalSince1970: endedAt)
                    )
                )
            }
            if let duration = record.duration {
                metaRow(
                    label: "耗时",
                    value: LedgerElapsed.format(seconds: duration)
                )
            }
            if let exitCode = record.exitCode {
                metaRow(label: "退出码", value: "\(exitCode)", mono: true)
            }
        }
    }

    private func metaRow(
        label: String, value: String, mono: Bool = false
    ) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            Text(label)
                .font(.caption)
                .foregroundStyle(DesignTokens.pageHint)
                .frame(width: 44, alignment: .leading)
            Text(value)
                .font(mono ? .caption.monospaced() : .caption)
                .foregroundStyle(DesignTokens.pageText)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private var segmentsBlock: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            sectionTitle("命令拆条（\(record.commandSegments.count) 条）")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(
                    Array(record.commandSegments.enumerated()),
                    id: \.offset
                ) { index, segment in
                    HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
                        Text("\(index + 1).")
                            .font(.caption.monospaced())
                            .foregroundStyle(DesignTokens.settingsHint)
                        Text(segment)
                            .font(.caption.monospaced())
                            .foregroundStyle(DesignTokens.settingsText)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(OneDayMetrics.spacingS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                DesignTokens.settingsSurface,
                in: RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard,
                    style: .continuous
                )
            )
        }
    }

    private var argumentsBlock: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            sectionTitle("参数")
            if let arguments = record.arguments, !arguments.isEmpty {
                codeText(arguments)
            } else {
                Text("这一步没有参数记录。")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.pageHint)
            }
        }
    }

    private var outputBlock: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            sectionTitle("输出")
            if let output = record.output, !output.isEmpty {
                codeText(output)
            } else {
                Text("这一步没有输出。")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.pageHint)
            }
            if record.outputTruncated {
                Text("输出较长，已截断保存；完整原文在服务端会话记录里。")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.pageHint)
            }
        }
    }

    private func codeText(_ text: String) -> some View {
        Text(text)
            .font(.caption.monospaced())
            .foregroundStyle(DesignTokens.settingsText)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OneDayMetrics.spacingS)
            .background(
                DesignTokens.settingsSurface,
                in: RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard,
                    style: .continuous
                )
            )
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(DesignTokens.pageHint)
    }

    private var statusColor: Color {
        switch record.status {
        case .running: return DesignTokens.accent
        case .unconfirmed: return DesignTokens.pageHint
        case .succeeded: return DesignTokens.successText
        case .failed: return DesignTokens.danger
        }
    }
}

private extension ActivityStepStatus {
    var localizedLabel: String {
        switch self {
        case .running: L10n.string("进行中")
        case .unconfirmed: L10n.string("未收到步骤结果")
        case .succeeded: L10n.string("已完成")
        case .failed: L10n.string("失败")
        }
    }
}

struct ActivityIconMotion: ViewModifier {
    let running: Bool
    var waiting = false
    @State private var attentionCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .symbolEffect(.pulse, options: .repeating.speed(0.8),
                          isActive: running && !reduceMotion && scenePhase == .active)
            .symbolEffect(.bounce, options: .nonRepeating,
                          value: attentionCount)
            .onChange(of: waiting, initial: true) { _, needsAttention in
                if needsAttention && !reduceMotion && scenePhase == .active { attentionCount += 1 }
            }
    }
}

private struct ActivityStepRail: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        }
    }
}
