import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 对话内任务进度清单卡（Hermes v0.23.0 `todo` 工具的原生呈现）
struct TodoChecklistCardView: View {
    let items: [TodoChecklistItem]
    @State private var isExpanded = true

    private var completedCount: Int {
        items.filter { $0.status == .completed }.count
    }

    private var progress: Double {
        guard !items.isEmpty else { return 0 }
        return Double(completedCount) / Double(items.count)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Image(systemName: "checklist")
                        .font(DesignTokens.listRowDetail.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                    Text("任务进度")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                    Text("\(completedCount)/\(items.count)")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(DesignTokens.secondaryText)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DesignTokens.tertiaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ProgressView(value: progress)
                .tint(completedCount == items.count ? DesignTokens.success : DesignTokens.accent)

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
                            statusIcon(for: item.status)
                                .frame(width: 16, height: 18, alignment: .center)
                            Text(item.content)
                                .font(.footnote)
                                .foregroundStyle(
                                    item.status == .completed || item.status == .cancelled
                                        ? DesignTokens.secondaryText
                                        : DesignTokens.primaryText
                                )
                                .strikethrough(item.status == .completed || item.status == .cancelled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(OneDayMetrics.spacingSM)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
                .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
        }
    }

    @ViewBuilder
    private func statusIcon(for status: TodoChecklistItem.Status) -> some View {
        switch status {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(DesignTokens.meta)
                .foregroundStyle(DesignTokens.success)
        case .inProgress:
            Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                .font(DesignTokens.meta)
                .foregroundStyle(DesignTokens.accent)
        case .cancelled:
            Image(systemName: "xmark.circle")
                .font(DesignTokens.meta)
                .foregroundStyle(DesignTokens.tertiaryText)
        case .pending:
            Image(systemName: "circle")
                .font(DesignTokens.meta)
                .foregroundStyle(DesignTokens.tertiaryText)
        }
    }
}

/// 对话内结构化澄清提问卡（Hermes v0.23.0 `clarify` 工具的原生呈现）
struct ClarifyPromptCardView: View {
    let prompt: ClarifyPromptCard
    let onSelectChoice: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
                Image(systemName: "questionmark.bubble.fill")
                    .font(DesignTokens.listRowDetail)
                    .foregroundStyle(DesignTokens.accent)
                    .padding(.top, 1)
                Text(prompt.question)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(DesignTokens.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !prompt.choices.isEmpty {
                VStack(spacing: 6) {
                    ForEach(prompt.choices, id: \.self) { choice in
                        Button {
                            Haptics.selection()
                            onSelectChoice(choice)
                        } label: {
                            HStack(spacing: OneDayMetrics.spacingS) {
                                Text(choice)
                                    .font(.subheadline)
                                    .foregroundStyle(DesignTokens.primaryText)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DesignTokens.accent)
                            }
                            .padding(.horizontal, OneDayMetrics.spacingSM)
                            .padding(.vertical, 9)
                            .background(
                                DesignTokens.pageBackground,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
                            }
                        }
                        .buttonStyle(.odPressable)
                        .contentShape(Rectangle())
                        .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                    }
                }
            }
        }
        .padding(OneDayMetrics.spacingSM)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
                .strokeBorder(DesignTokens.accent.opacity(0.25), lineWidth: 1)
        }
    }
}

// MARK: - 对话内「分身委派任务卡」（让用户亲眼看到 AI 开分身干活）

struct SubagentDelegationCardView: View {
    let card: SubagentDelegationCard
    @State private var isOutputExpanded = false

    private var badgeColor: Color {
        switch card.state {
        case .running, .dispatched: return DesignTokens.accent
        case .endedNoResult: return DesignTokens.secondaryText
        case .succeeded: return DesignTokens.successText
        case .failed: return DesignTokens.danger
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: "person.2.wave.2.fill")
                    .font(DesignTokens.listRowDetail.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(DesignTokens.systemPurple)
                    .frame(width: 28, height: 28)
                    .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text(card.headerTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)

                Spacer()

                HStack(spacing: 4) {
                    if card.state == .running {
                        ProgressView().controlSize(.mini)
                    }
                    Text(card.state.label)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(badgeColor)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(card.state == .failed ? DesignTokens.dangerSurface : DesignTokens.cardSurface, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(card.tasks) { task in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.caption2)
                                .foregroundStyle(DesignTokens.systemPurple)
                                .padding(.top, 3)
                            Text(task.goal)
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.primaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !task.toolsets.isEmpty || task.profile != nil {
                            HStack(spacing: 6) {
                                if let profile = task.profile, !profile.isEmpty {
                                    Text("分身：\(profile)")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(DesignTokens.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(DesignTokens.cardSurface, in: Capsule())
                                }
                                ForEach(task.toolsets.prefix(3), id: \.self) { ts in
                                    Text(ts)
                                        .font(.caption2)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(DesignTokens.cardSurface, in: Capsule())
                                }
                            }
                            .padding(.leading, 18)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            if let output = card.output, !output.isEmpty {
                Button {
                    Haptics.selection()
                    isOutputExpanded = true
                } label: {
                    HStack(spacing: 4) {
                        Text("查看分身完整汇报")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.accent)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(OneDayMetrics.spacingSM)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
                .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
        }
        .sheet(isPresented: $isOutputExpanded) {
            SubagentReportReaderSheet(
                title: card.headerTitle,
                subtitle: card.tasks.map(\.goal).joined(separator: " / "),
                markdownContent: card.output ?? ""
            )
        }
    }
}

// MARK: - 对话内「CLI 终端执行实时卡」（让用户亲眼看到 AI 跑命令与回显）

struct TerminalExecutionCardView: View {
    let card: TerminalExecutionCard
    @State private var isExpanded = false
    @State private var copied = false

    private var statusBadge: (text: String, color: Color, bg: Color) {
        switch card.state {
        case .running:
            return ("运行中", DesignTokens.accent, DesignTokens.cardSurface)
        case .endedNoResult:
            return ("已结束，无结果", DesignTokens.secondaryText, DesignTokens.cardSurface)
        case .succeeded:
            return ("完成", DesignTokens.successText, DesignTokens.cardSurface)
        case .failed:
            return ("异常退出", DesignTokens.danger, DesignTokens.dangerSurface)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: "terminal.fill")
                    .font(DesignTokens.meta.weight(.semibold))
                    .foregroundStyle(DesignTokens.accent)
                    .frame(width: 26, height: 26)
                    .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Text(card.kindLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.secondaryText)

                Spacer()

                HStack(spacing: 4) {
                    if card.state == .running {
                        ProgressView().controlSize(.mini)
                    }
                    Text(statusBadge.text)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(statusBadge.color)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(statusBadge.bg, in: Capsule())

                Button {
                    UIPasteboard.general.string = card.command
                    Haptics.impact(.light)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(copied ? DesignTokens.successText : DesignTokens.secondaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复制命令")
            }

            Text("$ \(card.command)")
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(DesignTokens.primaryText)
                .lineLimit(isExpanded ? nil : 2)
                .textSelection(.enabled)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DesignTokens.codeFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            if let output = card.output, !output.isEmpty {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(isExpanded ? "收起终端输出" : "查看终端输出")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.accent)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                        Spacer()
                    }
                }
                .buttonStyle(.plain)

                if isExpanded {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(output)
                            .font(.caption2.monospaced())
                            .foregroundStyle(card.state == .failed ? DesignTokens.danger : DesignTokens.primaryText)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
        }
        .padding(OneDayMetrics.spacingSM)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner, style: .continuous)
                .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
        }
    }
}

// MARK: - 对话内「浏览器接管卡」（工具卡路径，版式对齐预览卡）

struct CloudComputerActionCardView: View {
    let card: CloudComputerActionCard
    let onTakeover: (CloudComputerTarget) -> Void

    @Environment(AppState.self) private var appState
    @State private var store = BoxBridgeStore()
    @State private var confirmBox = false
    @State private var checking = false
    @State private var checked = false
    @State private var previewExpanded = false

    @State private var showVerificationHelp = false

    var body: some View {
        if card.browserVerificationOnly {
            Button { showVerificationHelp = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "globe")
                        .font(DesignTokens.calloutText.weight(.semibold))
                        .foregroundStyle(DesignTokens.warning)
                        .frame(width: 36, height: 36)
                        .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("浏览器安全验证")
                            .font(.body.weight(.semibold)).foregroundStyle(DesignTokens.primaryText)
                        Text("需在原页面完成")
                            .font(.subheadline).foregroundStyle(DesignTokens.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "info.circle").foregroundStyle(DesignTokens.secondaryText)
                }
                .padding(12)
                .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(DesignTokens.separator, lineWidth: 0.75) }
            }
            .buttonStyle(.odPressable)
            .accessibilityIdentifier("chat.browser.verification")
            .alert("浏览器安全验证", isPresented: $showVerificationHelp) {
                Button("好", role: .cancel) {}
            } message: {
                Text("请在原浏览器中手动完成验证。当前页面没有可接管的画面。如果打不开原页面，请先连接云电脑，再让助手在该电脑上重新打开网站。")
            }
        } else {
            desktopCard
        }
    }

    private var desktopCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(DesignTokens.cardSurface)
                    Image(systemName: "globe")
                        .font(DesignTokens.calloutText.weight(.semibold))
                        .foregroundStyle(DesignTokens.warning)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("浏览器")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                        if card.state == .running {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    Text(subtitleText)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button {
                    guard let target = activeTarget else { retryStatus(); return }
                    if card.boxID == nil { confirmBox = true } else { onTakeover(target) }
                } label: {
                    Text(activeTarget == nil ? "检查连接" : "接管")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(DesignTokens.pageBackground, in: Capsule())
                }
                .buttonStyle(.odPressable)
                .disabled(checking || card.state != .succeeded)
                .accessibilityLabel(activeTarget == nil ? L10n.string("检查连接") : L10n.string("接管云电脑"))
                if activeTarget != nil, card.boxID != nil {
                Button { previewExpanded.toggle() } label: {
                    Image(systemName: previewExpanded ? "chevron.up" : "chevron.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(previewExpanded ? L10n.string("收起桌面预览") : L10n.string("展开桌面预览"))
                }
            }

            if previewExpanded, activeTarget != nil, card.boxID != nil {
                CloudComputerPreviewPane {
                    if let data = store.screenshot?.imageData {
                        AsyncDecodedImageFillView(
                            data: data,
                            cacheKey: "inline-computer:\(data.count):\(data.prefix(16).hashValue)",
                            maxPixelSize: 720
                        )
                    } else {
                        VStack(spacing: 8) {
                            if store.screenshotLoading {
                                ProgressView().tint(DesignTokens.onAccent)
                            } else {
                                Image(systemName: "desktopcomputer")
                                    .font(DesignTokens.titleText.weight(.light))
                                    .foregroundStyle(DesignTokens.onAccent.opacity(0.85))
                            }
                            Text(card.detail)
                                .font(.caption)
                                .foregroundStyle(DesignTokens.onAccent.opacity(0.75))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
        }
        .alert("确认接管当前云电脑？", isPresented: $confirmBox) {
            Button("取消", role: .cancel) {}
            Button("接管") {
                if let target = activeTarget { onTakeover(target) }
            }
        } message: {
            let name = store.status?.name ?? activeTarget?.boxID ?? ""
            Text("这条操作没有指定电脑。当前连接的是「\(name)」，请确认它就是你要打开的电脑。")
        }
        .task(id: card) {
            previewExpanded = false
            checked = false
            if card.state == .succeeded { await checkStatus() }
        }
        .task(id: previewExpanded) {
            if previewExpanded, activeTarget != nil, card.boxID != nil {
                await store.refreshScreenshot(appState: appState)
            }
        }
    }

    private var activeTarget: CloudComputerTarget? {
        guard card.state == .succeeded, checked, !checking, let status = store.status, status.isRunning,
              let id = status.boxId, !id.isEmpty, card.boxID == nil || id == card.boxID else { return nil }
        return CloudComputerTarget(id: id, boxID: id, liveURL: "")
    }

    private func retryStatus() {
        Task { await checkStatus() }
    }

    private func checkStatus() async {
        checking = true
        await store.refreshStatus(appState: appState)
        checking = false
        checked = !Task.isCancelled
    }

    private var subtitleText: String {
        switch card.state {
        case .failed: return L10n.string("未能打开云电脑")
        case .endedNoResult: return L10n.string("已结束，无结果")
        case .running: return L10n.string("正在打开云电脑")
        case .succeeded: break
        }
        if checking || !checked { return L10n.string("正在检查连接") }
        guard let status = store.status else { return L10n.string("未确认云电脑连接") }
        guard status.isRunning else { return L10n.string("云电脑未运行") }
        guard activeTarget != nil else { return L10n.string("未匹配到目标电脑") }
        return status.name ?? L10n.string("云电脑已连接")
    }
}
