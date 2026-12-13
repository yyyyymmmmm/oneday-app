import OneDayCore
import OneDayDesign
import SwiftUI

/// 运行中「必须动手」舱：审批 / 澄清 / 分身·待办。
/// 「回复中」状态归顶栏胶囊；停止归发送键变形；后台 CLI
/// 步骤不进本舱——避免与既有功能三处重复。
struct ChatLiveRunDockView: View {
    /// 需用户看/点的卡（分身／清单／澄清等）
    let interactiveCards: [ToolCard]
    let pendingApproval: RunApprovalPrompt?
    var approvalSubmitting = false
    let pendingClarify: RunClarifyPrompt?
    var clarifySubmitting = false
    let onRespondApproval: (RunApprovalPrompt, String) -> Void
    let onRespondClarify: (RunClarifyPrompt, String) -> Void

    var onTakeover: (CloudComputerTarget) -> Void = { _ in }

    /// 只展示当前轮最新的电脑操作。审批和澄清在前；展开的工具列表不再重复。
    var latestComputer: (id: String, card: CloudComputerActionCard)? {
        for tool in interactiveCards.reversed() {
            if let card = CloudComputerActionParser.parse(from: tool) { return (tool.id, card) }
        }
        return nil
    }

    var remainingCards: [ToolCard] {
        interactiveCards.filter { CloudComputerActionParser.parse(from: $0) == nil }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showToolStream = false
    @State private var clarifyInput = ""
    @State private var selectedOptions = Set<String>()

    private struct SpecialistCapsuleItem: Identifiable {
        let id: String
        let name: String
        let state: SubagentDelegationCard.State

        var icon: String {
            switch state {
            case .dispatched: return "paperplane.fill"
            case .succeeded: return "checkmark.circle.fill"
            case .failed: return "xmark.circle.fill"
            case .running, .endedNoResult: return "clock"
            }
        }

        var tint: Color {
            switch state {
            case .running, .dispatched: return DesignTokens.accent
            case .succeeded: return DesignTokens.success
            case .failed: return DesignTokens.danger
            case .endedNoResult: return DesignTokens.secondaryText
            }
        }
    }

    private var parallelSpecialistCapsules: [SpecialistCapsuleItem] {
        var items: [SpecialistCapsuleItem] = []
        for card in interactiveCards {
            guard let delegation = SubagentDelegationParser.parse(from: card) else { continue }
            for (idx, task) in delegation.tasks.enumerated() {
                let label = delegation.dispatchedCount != nil && delegation.dispatchedCount != delegation.tasks.count
                    ? delegation.headerTitle : (task.profile ?? L10n.format("分身 %@", String(idx + 1)))
                items.append(SpecialistCapsuleItem(
                    id: "\(card.id)-\(task.id)", name: label, state: task.resultState ?? delegation.state
                ))
            }
        }
        return items
    }

    private var latestTodoItems: [TodoChecklistItem] {
        for card in interactiveCards.reversed() {
            if let items = TodoChecklistParser.parse(from: card), !items.isEmpty {
                return items
            }
        }
        return []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            // 「纠偏」开关与舱内第二输入框已退役（2026-12-06）：
            // 插话／排队／打断统一走主输入框发送键（长按选）。
            // 并行干活态：分身 / 待办胶囊（用户要看进度才留）
            if !parallelSpecialistCapsules.isEmpty || !latestTodoItems.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if !latestTodoItems.isEmpty {
                            let done = latestTodoItems.filter { $0.status == .completed }.count
                            let activeTitle = latestTodoItems.first(where: { $0.status == .inProgress })?.content
                            Button {
                                withAnimation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion)) {
                                    showToolStream.toggle()
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: done == latestTodoItems.count ? "checkmark.circle.fill" : "checklist")
                                        .font(.caption2)
                                        .foregroundStyle(done == latestTodoItems.count ? DesignTokens.success : DesignTokens.accent)
                                    Text("清单 \(done)/\(latestTodoItems.count)")
                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(DesignTokens.primaryText)
                                    if let activeTitle, !activeTitle.isEmpty {
                                        Text("· \(activeTitle)")
                                            .font(.caption2)
                                            .foregroundStyle(DesignTokens.secondaryText)
                                            .lineLimit(1)
                                            .frame(maxWidth: 140, alignment: .leading)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(DesignTokens.cardSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .contentShape(Rectangle())
                            .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                        }
                        ForEach(parallelSpecialistCapsules) { item in
                            Button {
                                withAnimation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion)) {
                                    showToolStream = true
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    if item.state == .running {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: item.icon)
                                            .font(.caption2)
                                            .foregroundStyle(item.tint)
                                    }
                                    Text(item.name)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(DesignTokens.primaryText)
                                        .lineLimit(1)
                                    Text(item.state.label)
                                        .font(.caption2)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(DesignTokens.pageBackground, in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(DesignTokens.separator, lineWidth: 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                            .contentShape(Rectangle())
                            .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                        }
                    }
                }
                .transition(.opacity)
            }

            // 运行中实时审批卡片（approval.respond）
            if let approval = pendingApproval {
                liveApprovalCard(approval)
                    .disabled(approvalSubmitting)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .top).combined(with: .opacity)
                    )
            }

            // 运行中多选澄清卡片（clarify.respond）
            if pendingApproval == nil, let clarify = pendingClarify {
                liveClarifyCard(clarify)
                    .disabled(clarifySubmitting)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .top).combined(with: .opacity)
                    )
            }

            if let computer = latestComputer {
                CloudComputerActionCardView(card: computer.card, onTakeover: onTakeover)
                    .id(computer.id)
            }
            if showToolStream && !remainingCards.isEmpty {
                Divider().overlay(DesignTokens.separator)
                VStack(spacing: OneDayMetrics.spacingS) {
                    ForEach(remainingCards) { card in
                        liveCardRow(card)
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard, style: .continuous)
                .strokeBorder(
                    (pendingApproval != nil || pendingClarify != nil)
                        ? DesignTokens.warning.opacity(0.55)
                        : DesignTokens.separator,
                    lineWidth: 1
                )
        )
        .padding(.horizontal, OneDayMetrics.spacingSM)
    }

    @ViewBuilder
    private func liveApprovalCard(_ approval: RunApprovalPrompt) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
            Label("需要批准", systemImage: "shield")
                .font(.headline)
            Text(approval.description)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if !approval.command.isEmpty {
                DisclosureGroup("查看详情") {
                    Text(verbatim: approval.command)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.subheadline)
            }
            Divider()
            ForEach(approval.choices.filter { $0 == "once" || $0 == "session" }, id: \.self) { choice in
                approvalAction(choice == "once" ? "允许一次" : "本会话允许", primary: true) {
                    onRespondApproval(approval, choice)
                }
            }
            if approval.choices.contains("always") {
                approvalAction("总是允许", primary: true) { onRespondApproval(approval, "always") }
            }
            if approval.choices.contains("deny") {
                approvalAction("拒绝", primary: false) { onRespondApproval(approval, "deny") }
            }
            if approvalSubmitting { ProgressView() }
        }
        .padding(OneDayMetrics.spacingM)
        .background(DesignTokens.pageBackground, in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner))
    }

    private func approvalAction(_ title: LocalizedStringKey, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.body.weight(.semibold))
                .foregroundStyle(primary ? DesignTokens.highlightWhite : DesignTokens.primaryText)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(primary ? DesignTokens.accent : DesignTokens.cardSurface, in: Capsule())
        }
        .buttonStyle(.odPressable)
    }

    @ViewBuilder
    private func liveClarifyCard(_ clarify: RunClarifyPrompt) -> some View {
        let multi = clarify.multiSelect == true
        let answer = clarify.answer(selected: selectedOptions, text: clarifyInput)
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Divider().overlay(DesignTokens.warning.opacity(0.35))
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "hand.tap.fill")
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.warning)
                Text(clarify.question)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if clarifySubmitting {
                    ProgressView()
                } else {
                    Button("跳过") { onRespondClarify(clarify, "") }
                        .font(.footnote)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if !clarify.options.isEmpty {
                if multi {
                    Text("可多选，选好后发送").font(.caption).foregroundStyle(DesignTokens.secondaryText)
                }
                // The composer shelf scrolls the question, all choices and the answer together.
                VStack(spacing: 8) {
                    ForEach(Array(clarify.options.enumerated()), id: \.offset) { _, option in
                        Button {
                            if multi {
                                if !selectedOptions.insert(option).inserted { selectedOptions.remove(option) }
                            } else {
                                onRespondClarify(clarify, option)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if multi {
                                    Image(systemName: selectedOptions.contains(option) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(DesignTokens.accent)
                                }
                                Text(option).fixedSize(horizontal: false, vertical: true)
                            }
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(DesignTokens.primaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .background(
                                    DesignTokens.pageBackground,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(DesignTokens.warning.opacity(0.35), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.odPressable)
                    }
                }
            }

            HStack(spacing: OneDayMetrics.spacingS) {
                TextField("其他…", text: $clarifyInput)
                    .font(.footnote)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        DesignTokens.pageBackground,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(DesignTokens.separator, lineWidth: 1)
                    )
                    .submitLabel(.send)
                    .onSubmit { submitClarify(clarify) }

                Button("发送") { submitClarify(clarify) }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        answer == nil
                            ? DesignTokens.tertiaryText : DesignTokens.accent,
                        in: Capsule()
                    )
                    .disabled(answer == nil)
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
            }
        }
    }

    @ViewBuilder
    private func liveCardRow(_ card: ToolCard) -> some View {
        if let todoItems = TodoChecklistParser.parse(from: card), !todoItems.isEmpty {
            TodoChecklistCardView(items: todoItems)
        } else if let subagent = SubagentDelegationParser.parse(from: card) {
            SubagentDelegationCardView(card: subagent)
        } else if let terminal = TerminalExecutionParser.parse(from: card) {
            TerminalExecutionCardView(card: terminal)
        } else {
            LiveActivityStepRow(card: card)
        }
    }

    /// 直播步一行（活动规格新卡面，与活动页共用
    /// ActivityStepRowView）：首见时刻由本行 state
    /// 钉住——events 通道不带步时刻，落定后活动页
    /// 以 transcript 的真实时刻重建
    private struct LiveActivityStepRow: View {
        let card: ToolCard
        @State private var firstSeenAt = Date()

        var body: some View {
            ActivityStepRowView(
                record: ActivityStepFactory.record(
                    from: card, sessionID: "",
                    startedAt: firstSeenAt.timeIntervalSince1970
                ),
                isLast: true, showsRail: false
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                DesignTokens.pageBackground,
                in: RoundedRectangle(
                    cornerRadius: 9, style: .continuous
                )
            )
        }
    }

    private func submitClarify(_ clarify: RunClarifyPrompt) {
        guard let answer = clarify.answer(selected: selectedOptions, text: clarifyInput) else { return }
        onRespondClarify(clarify, answer)
    }
}
