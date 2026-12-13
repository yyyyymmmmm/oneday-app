import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 中间身份标识：头像上置，姓名胶囊紧贴头像下缘，可选活动单行。
/// 天天跟随活动状态，自定义照片保持静态。
struct HubIdentityCapsule: View {
    var displayName: String
    var avatar: Image? = nil
    /// 当前角色预设 id；非角色或相册图时为 nil
    var characterPresetID: String? = nil
    /// 头像修订号变化时重建动画，确保聊天和内容页同时切换照片与天天。
    var avatarRevision: Int = 0
    var pendingActionCount: Int = 0
    /// §名下状态行改造：当前活动短语（工具执行中优先）
    var liveActivityPhrase: String? = nil
    /// 思考阶段起始时间（思考超过 2s 时展示轻量等宽耗时）
    var thinkingStartedAt: Date? = nil
    var hubZoomNamespace: Namespace.ID? = nil
    var firstMeeting: FirstMeetingTransition? = nil
    var onOpenHub: () -> Void
    var onFindInConversation: (() -> Void)? = nil
    var onForkSession: (() -> Void)? = nil

    @AppStorage(AppearanceStorageKeys.showTopBarAvatar) private var showAvatar = true
    @AppStorage(AppearanceStorageKeys.showTopBarNameCapsule) private var showNameCapsule = true
    @ScaledMetric(relativeTo: .subheadline) private var statusPointSize: CGFloat = 14
    /// 350ms 防抖后的展示状态词，避免高频工具切换连闪
    @State private var displayedActivityText: String? = nil
    @State private var debounceTask: Task<Void, Never>? = nil
    @State private var lastPublished = ContinuousClock.now


    private var rawActivityText: String? {
        if let liveActivityPhrase, !liveActivityPhrase.isEmpty {
            return liveActivityPhrase
        }
        return nil
    }

    private var effectiveActivityText: String? {
        displayedActivityText
    }

    private var avatarMotion: BotAvatarMotionState {
        BotAvatarMotion.state(forActivityPhrase: effectiveActivityText)
    }

    /// P1：蓝＝干活，琥珀＝等你，绿＝完成，红＝失败
    private var activityForeground: Color {
        Self.activityColor(for: effectiveActivityText)
    }

    static func isUrgentPhrase(_ phrase: String?) -> Bool {
        guard let phrase, !phrase.isEmpty else { return true }
        return phrase == "需要批准" || phrase == "停止中"
            || phrase.contains("等待")
            || phrase.contains("确认")
            || phrase.contains("选择")
            || phrase.contains("失败")
            || phrase.contains("完成")
            || phrase.contains("回复中")
    }

    static func activityColor(for phrase: String?) -> Color {
        guard let phrase, !phrase.isEmpty else {
            return DesignTokens.secondaryText
        }
        if phrase == "需要批准" || phrase.contains("等待")
            || phrase.contains("确认")
            || phrase.contains("选择") {
            return DesignTokens.warningText
        }
        if phrase.contains("失败") {
            return DesignTokens.danger
        }
        if phrase.contains("完成") {
            return DesignTokens.successText
        }
        return DesignTokens.accent
    }

    var body: some View {
        Group {
            if let onFindInConversation {
                capsuleButton
                    .accessibilityAction(named: "在对话中查找") {
                        onFindInConversation()
                    }
            } else {
                capsuleButton
            }
        }
        .onAppear {
            firstMeeting?.chatAppeared()
            displayedActivityText = rawActivityText
            lastPublished = .now
        }
        .onChange(of: rawActivityText) { _, next in
            debounceTask?.cancel()
            // 合并普通动作，但持续来事件也会定期展示最新值。
            let deadline = lastPublished + .milliseconds(350)
            if displayedActivityText == nil || Self.isUrgentPhrase(next) || ContinuousClock.now >= deadline {
                displayedActivityText = next
                lastPublished = .now
            } else {
                debounceTask = Task { @MainActor in
                    try? await ContinuousClock().sleep(until: deadline)
                    guard !Task.isCancelled else { return }
                    displayedActivityText = next
                    lastPublished = .now
                }
            }
        }
        .onDisappear {
            debounceTask?.cancel()
        }
    }

    @ViewBuilder
    private func hubSource<V: View>(_ view: V, active: Bool) -> some View {
        if active, let hubZoomNamespace {
            view.matchedTransitionSource(id: "hub.avatar", in: hubZoomNamespace)
        } else {
            view
        }
    }

    private var showsAvatar: Bool { showAvatar && (avatar != nil || characterPresetID != nil) }

    /// 角标不参与页头量测。大数字收紧显示，旁白仍播报完整件数。
    @ViewBuilder
    private var pendingBadge: some View {
        if pendingActionCount > 0 {
            Text(verbatim: pendingActionCount > 99 ? "99+" : String(pendingActionCount))
                .font(.caption2.bold().monospacedDigit())
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(DesignTokens.onAccent)
                .padding(.horizontal, OneDayMetrics.spacingXS)
                .frame(minWidth: 18, minHeight: 18)
                .background(DesignTokens.dangerFill, in: Capsule())
                .overlay { Capsule().stroke(DesignTokens.pageBackground, lineWidth: 1.5) }
                .fixedSize()
                .alignmentGuide(.trailing) { $0[.leading] + 8 }
                .accessibilityHidden(true)
        }
    }

    private var capsuleButton: some View {
        VStack(spacing: -5) {
            if showsAvatar {
                avatarButton
                    .background {
                        if let firstMeeting, let request = firstMeeting.request {
                            MeetingFrameReader { frame in
                                firstMeeting.reportDestination(frame, id: request.id)
                            }
                        }
                    }
                    .opacity(firstMeeting?.hidesHeaderAvatar == true ? 0 : 1)
                    .zIndex(1)
                    .accessibilityHidden(showNameCapsule)
            }

            if showNameCapsule {
                nameButton
            } else if !showsAvatar {
                compactHubButton
            }
        }
        .contextMenu {
            Button {
                onOpenHub()
            } label: {
                Label("打开枢纽", systemImage: "person.crop.circle")
            }
            if let onFindInConversation {
                Button {
                    onFindInConversation()
                } label: {
                    Label("在对话中查找", systemImage: "magnifyingglass")
                }
            }
            if let onForkSession {
                Button {
                    onForkSession()
                } label: {
                    Label("克隆分支会话", systemImage: "arrow.triangle.branch")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var avatarButton: some View {
        identityButton(id: "topbar.identityAvatar") {
            hubSource(
                AgentLiveAvatarView(
                    presetID: characterPresetID,
                    fallback: avatar ?? Image(systemName: "person.crop.circle.fill"),
                    diameter: showNameCapsule ? OneDayMetrics.avatarChatHero : HeaderButtonSpec.diameter,
                    motion: avatarMotion
                )
                .id("\(avatarRevision)-" + (characterPresetID ?? "custom")),
                active: true
            )
            .contentShape(Circle())
            .overlay(alignment: .topTrailing) { pendingBadge }
        }
    }

    private var nameButton: some View {
        identityButton(id: "topbar.identityCapsule") {
            hubSource(
                AdaptiveCapsuleMaxWidthLayout(maxWidth: 168) {
                    VStack(alignment: .center, spacing: 1) {
                        Text(displayName)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let activityText = effectiveActivityText {
                            activityStatusLine(activityText)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, effectiveActivityText != nil ? 7 : 6)
                .frame(minWidth: 56)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous)),
                active: !showsAvatar
            )
            .overlay(alignment: .topTrailing) {
                if !showsAvatar { pendingBadge }
            }
            .frame(minHeight: showsAvatar ? nil : HeaderButtonSpec.diameter)
            .contentShape(showsAvatar ? AnyShape(Capsule()) : AnyShape(Rectangle()))
        }
    }

    private var compactHubButton: some View {
        identityButton(id: "topbar.hub") {
            hubSource(PageHeaderCircleGlyph(symbol: "square.grid.2x2"), active: true)
                .overlay(alignment: .topTrailing) { pendingBadge }
        }
    }

    private func identityButton<Label: View>(
        id: String, @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: onOpenHub, label: label)
            .buttonStyle(.odPressable)
            .accessibilityLabel([displayName, effectiveActivityText.map { L10n.string($0) }, L10n.string("打开枢纽")]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityValue(pendingActionCount > 0
                ? L10n.format("待处理 %@ 件", String(pendingActionCount))
                : "")
            .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func activityStatusLine(_ activityText: String) -> some View {
        Group {
            if activityText == "思考中", let start = thinkingStartedAt {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    let elapsed = max(0, Int(context.date.timeIntervalSince(start)))
                    Text(elapsed >= 2
                        ? L10n.format("思考中… · %llds", Int64(elapsed))
                        : L10n.string("思考中…"))
                        .font(.system(size: statusPointSize).monospacedDigit())
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.numericText())
                }
            } else if activityText == "处理中" {
                ProcessingStatusLabel(title: L10n.string(activityText))
                    .font(.system(size: statusPointSize))
                    .foregroundStyle(activityForeground)
                    .lineLimit(1)
            } else {
                Text(L10n.string(activityText))
                    .font(.system(size: statusPointSize))
                    .foregroundStyle(activityForeground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentTransition(.opacity)
            }
        }
    }
}

/// 非贪婪上限宽度布局：内容短时严格按自然宽度贴合（不撑满 maxWidth），
/// 内容超过 maxWidth 时按上限约束并触发子文本单行尾部省略。
private struct AdaptiveCapsuleMaxWidthLayout: Layout {
    var maxWidth: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let cap = min(proposal.width ?? maxWidth, maxWidth)
        let fitted = child.sizeThatFits(ProposedViewSize(width: cap, height: proposal.height))
        return CGSize(width: min(fitted.width, cap), height: fitted.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let child = subviews.first else { return }
        child.place(
            at: CGPoint(x: bounds.midX, y: bounds.midY),
            anchor: .center,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}
