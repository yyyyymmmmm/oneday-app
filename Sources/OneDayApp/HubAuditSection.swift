import OneDayCore
import OneDayDesign
import SwiftUI

/// 审核汇总本机跟踪的对话审批、近期决定和 Dashboard 平台配对。
/// 工具请求通过会话事件、快照和服务端回执更新。
struct HubAuditSection: View {
    @Environment(AppState.self) private var appState
    var onOpenSession: (String) -> Void

    @State private var isLoading = false
    @State private var approvalUnavailable = false
    @State private var pairingUnavailable = false
    @State private var pairingVersion = UUID()
    @State private var pairing: PairingListResponse?
    @State private var errorText: String?
    @State private var notice: String?
    @State private var actingIDs: Set<String> = []
    @State private var confirmClearPending = false

    @State private var inspectedApproval: ExecApprovalRecord?

    var body: some View {
        List {
            pendingToolSection
            recentDecidedSection
            if !pairingUnavailable, pairing?.pending.isEmpty == false { pendingPairingSection }
            if !pairingUnavailable, pairing?.approved.isEmpty == false { approvedPairingSection }

            if pairingUnavailable {
                Section { quietRow("配对列表未能更新，请下拉重试。") }
            }
            if let notice {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.successText)
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                        .listRowBackground(Color.clear)
                }
            }
            if let errorText {
                Section {
                    InlineError(errorText)
                        .listRowSeparator(.hidden)
                        .listRowInsets(rowInsets)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(DesignTokens.pageBackground)
        .tint(DesignTokens.accent)
        .navigationDestination(isPresented: Binding(get: { inspectedApproval != nil },
            set: { if !$0 { inspectedApproval = nil } })) {
            if let inspectedApproval {
            let record = mergedDecided.first { $0.runRequestKey == inspectedApproval.runRequestKey }
                ?? mergedPendingTools.first { $0.runRequestKey == inspectedApproval.runRequestKey }
            if let record {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let tint = record.isPending ? DesignTokens.accent :
                        (record.status == "denied" || record.choice == "deny" ? DesignTokens.danger :
                            (record.status == "approved" || record.status == "resolved" ? DesignTokens.successText : DesignTokens.pageHint))
                    Label(record.isPending ? "需要批准" : ExecApprovalChoiceCopy.decidedLabel(for: record),
                          systemImage: "circle.fill")
                        .font(.caption.bold()).foregroundStyle(tint)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                    Text(actionCopy(record).title)
                        .font(.headline)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(actionCopy(record).detail)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.pageHint)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let date = record.decidedAt ?? record.createdAt {
                        Text(Date(timeIntervalSince1970: date), format: .dateTime.month().day().hour().minute())
                            .font(.caption).foregroundStyle(DesignTokens.pageHint)
                    }
                    Divider()
                    DisclosureGroup("查看原始请求") {
                    if !record.description.isEmpty { Text(verbatim: record.description) }
                    if !record.command.isEmpty { Text(verbatim: record.command).textSelection(.enabled) }
                    if let source = record.source { LabeledContent("来源", value: source) }
                    if let run = record.runID { LabeledContent("任务", value: run) }
                    if let expiry = record.expiresAt {
                        LabeledContent("请求有效期") { Text(Date(timeIntervalSince1970: expiry), format: .dateTime.month().day().hour().minute()) }
                    }
                    if let reason = record.statusCause { Text(reason) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
                .foregroundStyle(DesignTokens.pageText)
                .tint(DesignTokens.accent)
                .background(DesignTokens.pageBackground)
                .navigationTitle("审核详情").navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
            } else {
                ContentUnavailableView {
                    Label("此请求已结束等待", systemImage: "checkmark.circle")
                        .foregroundStyle(DesignTokens.pageHint)
                }
                    .background(DesignTokens.pageBackground)
            }
            }
        }
        .refreshable {
            await refreshAll()
        }
        .task(id: appState.accountGeneration) {
            pairing = nil
            approvalUnavailable = false
            pairingUnavailable = false
            inspectedApproval = nil
            errorText = nil
            notice = nil
            actingIDs.removeAll()
            appState.restoreApprovalHistory()
            await refreshAll()
        }
        .confirmAlert(
            isPresented: $confirmClearPending,
            title: "清空全部待批配对申请？",
            message: "所有尚未批准的消息平台配对请求将被清除。",
            actionTitle: "清空"
        ) {
            Task { await clearPending() }
        }
    }

    // MARK: - 待确认工具审批

    private var mergedPendingTools: [ExecApprovalRecord] {
        appState.hubPendingToolApprovals
            .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }

    @ViewBuilder
    private var pendingToolSection: some View {
        let pending = mergedPendingTools
        Section {
            if isLoading && pending.isEmpty {
                ProgressView()
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
                    .listRowBackground(Color.clear)
            } else {
                if approvalUnavailable {
                    quietRow("工具审批未能更新，请下拉重试。")
                } else if pending.isEmpty {
                    quietRow("当前没有待你确认的工具审批")
                }
                ForEach(pending, id: \.runRequestKey) { record in
                    toolApprovalRow(record, pending: true)
                }
            }
        } header: {
            Text("需要审核")
                .font(.system(size: OneDayMetrics.hubTitleSize, weight: .semibold))
                .foregroundStyle(DesignTokens.pageText)
                .textCase(nil)
        }
    }

    // MARK: - 近期已决

    private var mergedDecided: [ExecApprovalRecord] {
        appState.hubRecentToolDecisions.sorted {
            ($0.decidedAt ?? $0.createdAt ?? 0)
                > ($1.decidedAt ?? $1.createdAt ?? 0)
        }
    }

    @ViewBuilder
    private var recentDecidedSection: some View {
        let decided = mergedDecided
        Section {
            if decided.isEmpty {
                quietRow("暂无近期已决记录")
            } else {
                ForEach(decided, id: \.runRequestKey) { record in
                    toolApprovalRow(record, pending: false)
                }
            }
        } header: {
            Text("批准记录")
                .font(.system(size: OneDayMetrics.hubTitleSize, weight: .semibold))
                .foregroundStyle(DesignTokens.pageText)
                .textCase(nil)
        }
    }

    @ViewBuilder
    private func toolApprovalRow(
        _ record: ExecApprovalRecord, pending: Bool
    ) -> some View {
        let busy = appState.runLedger.approvalSubmissions.contains(record.runRequestKey)
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Button {
                inspectedApproval = record
            } label: {
                HStack(alignment: .top, spacing: OneDayMetrics.spacingSM) {
                    Image(systemName: pending
                          ? "exclamationmark.shield"
                          : "checkmark.shield")
                        .font(DesignTokens.listRowTitle.weight(.medium))
                        .foregroundStyle(pending ? DesignTokens.warning : DesignTokens.success)
                        .frame(width: 26)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(actionCopy(record).title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.pageText)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(actionCopy(record).detail)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.pageHint)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .lineLimit(2)
                        if !pending {
                            let when = (record.decidedAt ?? record.createdAt).map { Date(timeIntervalSince1970: $0).formatted(.relative(presentation: .named)) }
                            Text([ExecApprovalChoiceCopy.decidedLabel(for: record), when].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(DesignTokens.pageHint)
                        }
                    }
                    Spacer(minLength: 0)
                    Group {
                        DisclosureChevron(font: .caption.weight(.semibold))
                            .padding(.top, 4)
                    }
                }
            }
            .contentShape(Rectangle())
            .buttonStyle(.borderless)
            .accessibilityIdentifier(pending ? "hub.approval.pending" : "hub.approval.history")

            if pending, record.answerable, !record.choices.isEmpty {
                VStack(spacing: 8) {
                    ForEach(primaryChoices(record.choices), id: \.self) { choice in
                        if let title = ExecApprovalChoiceCopy.title(for: choice) {
                            Button {
                                Task { await decide(record, choice: choice) }
                            } label: {
                                Text(busy ? "处理中" : title)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(choice == "deny" ? DesignTokens.settingsText : DesignTokens.onAccent)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(choice == "deny" ? DesignTokens.settingsSurface : DesignTokens.accent, in: Capsule())
                            }
                            .buttonStyle(.odPressable)
                            .disabled(busy)
                        }
                    }
                }
                .padding(.leading, 26 + OneDayMetrics.spacingSM)
            } else if pending, record.sessionID != nil {
                Button("去对话确认") {
                    if let sessionID = record.sessionID {
                        onOpenSession(sessionID)
                    }
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.borderedProminent)
                .foregroundStyle(DesignTokens.onAccent)
                .controlSize(.small)
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(rowInsets)
        .listRowBackground(Color.clear)
        .padding(.vertical, OneDayMetrics.spacingXS)
    }

    private func actionCopy(_ record: ExecApprovalRecord) -> ApprovalActionCopy {
        ApprovalActionCopy(command: record.command, description: record.description, patterns: record.patternKeys)
    }

    private func primaryChoices(_ choices: [String]) -> [String] {
        ["once", "session", "always", "deny"].filter { choices.contains($0) }

    }

    // MARK: - 待批消息平台配对

    @ViewBuilder
    private var pendingPairingSection: some View {
        let pending = pairing?.pending ?? []
        Section {
            if isLoading && pairing == nil {
                ProgressView()
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
                    .listRowBackground(Color.clear)
            } else if pending.isEmpty {
                quietRow("当前没有待审批的平台配对申请")
            } else {
                ForEach(pending) { req in
                    let busy = actingIDs.contains(req.requestID)
                    HStack(alignment: .center, spacing: OneDayMetrics.spacingSM) {
                        Image(systemName: "person.badge.clock")
                            .font(DesignTokens.cardTitle)
                            .foregroundStyle(DesignTokens.accent)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(req.userName)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(DesignTokens.pageText)
                            Text(L10n.format("%@ · 申请码 %@", req.platform, String(describing: req.requestID)))
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.pageHint)
                                .lineLimit(1)
                        }
                        Spacer(minLength: OneDayMetrics.spacingS)
                        Button(busy ? "处理中" : "批准") {
                            Task { await approve(req) }
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.borderedProminent)
                        .foregroundStyle(DesignTokens.onAccent)
                        .controlSize(.small)
                        .disabled(busy)
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
                    .listRowBackground(Color.clear)
                    .padding(.vertical, OneDayMetrics.spacingXS)
                }
            }
        } header: {
            HStack {
                Text("待审批配对")
                    .font(.system(size: OneDayMetrics.hubTitleSize, weight: .semibold))
                    .foregroundStyle(DesignTokens.pageText)
                    .textCase(nil)
                Spacer()
                if !pending.isEmpty {
                    Button("清空") {
                        confirmClearPending = true
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(DesignTokens.danger)
                }
            }
        }
    }

    // MARK: - 已批准平台白名单

    @ViewBuilder
    private var approvedPairingSection: some View {
        let approved = pairing?.approved ?? []
        Section {
            if approved.isEmpty {
                quietRow("暂无已批准的消息平台用户")
            } else {
                ForEach(approved) { user in
                    let busy = actingIDs.contains(user.id)
                    HStack(alignment: .center, spacing: OneDayMetrics.spacingSM) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(DesignTokens.listRowTitle)
                            .foregroundStyle(DesignTokens.success)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.userName)
                                .font(.body.weight(.medium))
                                .foregroundStyle(DesignTokens.pageText)
                            Text("\(user.platform) · \(user.userID)")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.pageHint)
                                .lineLimit(1)
                        }
                        Spacer(minLength: OneDayMetrics.spacingS)
                        Button("撤销", role: .destructive) {
                            Task { await revoke(user) }
                        }
                        .font(.subheadline)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(busy)
                    }
                    .listRowSeparator(.hidden)
                    .listRowInsets(rowInsets)
                    .listRowBackground(Color.clear)
                    .padding(.vertical, OneDayMetrics.spacingXS)
                }
            }
        } header: {
            Text("已批准用户")
                .font(.system(size: OneDayMetrics.hubTitleSize, weight: .semibold))
                .foregroundStyle(DesignTokens.pageText)
                .textCase(nil)
        }
    }

    // MARK: - 加载与动作

    private func refreshAll() async {
        let owner = appState.accountGeneration
        isLoading = true
        defer { if owner == appState.accountGeneration { isLoading = false } }
        async let approvals = appState.refreshHubToolApprovals()
        await loadPairing()
        let updated = await approvals
        guard !Task.isCancelled, owner == appState.accountGeneration else { return }
        approvalUnavailable = !updated
    }

    private func loadPairing() async {
        guard appState.phase == .connected, !appState.isDemo else { return }
        let owner = appState.accountGeneration
        let version = UUID()
        pairingVersion = version
        do {
            let response = try await appState.performAdmin { client, config in
                try await client.pairingList(config: config)
            }
            guard owner == appState.accountGeneration, pairingVersion == version, !Task.isCancelled else { return }
            pairing = response
            pairingUnavailable = false
        } catch {
            guard owner == appState.accountGeneration, pairingVersion == version, !Task.isCancelled else { return }
            pairingUnavailable = true
        }
    }

    private func decide(
        _ record: ExecApprovalRecord, choice: String
    ) async {
        let owner = appState.accountGeneration
        notice = nil
        errorText = nil
        let outcome = await appState.submitToolApproval(record, choice: choice)
        guard owner == appState.accountGeneration else { return }
        switch outcome {
        case .sent:
            notice = L10n.string(choice == "deny" ? "已拒绝此操作。" : "已批准继续执行。")
            Haptics.success()
        case .deliveredAfterReconcile:
            notice = L10n.string("此请求已结束等待")
        case .stillPending(let error), .unconfirmed(let error):
            errorText = (error as? HermesError)?.userMessage ?? L10n.string("审批响应尚未确认，请刷新后重试")
            Haptics.error()
        }
    }

    private func approve(_ req: PairingPendingEntry) async {
        let owner = appState.accountGeneration
        actingIDs.insert(req.requestID)
        notice = nil
        errorText = nil
        defer { actingIDs.remove(req.requestID) }
        do {
            _ = try await appState.performAdmin { client, config in
                try await client.pairingApprove(
                    config: config,
                    platform: req.platform,
                    requestID: req.requestID
                )
            }
            guard owner == appState.accountGeneration else { return }
            await loadPairing()
            guard owner == appState.accountGeneration else { return }
            notice = L10n.format("已批准 %@（%@）。", req.userName, req.platform)
            Haptics.success()
        } catch {
            guard owner == appState.accountGeneration else { return }
            errorText = (error as? HermesError)?.userMessage ?? L10n.string("批准失败，请下拉刷新重试。")
            Haptics.error()
        }
    }

    private func revoke(_ user: PairingApprovedEntry) async {
        let owner = appState.accountGeneration
        actingIDs.insert(user.id)
        notice = nil
        errorText = nil
        defer { actingIDs.remove(user.id) }
        do {
            try await appState.performAdmin { client, config in
                try await client.pairingRevoke(
                    config: config,
                    platform: user.platform,
                    userID: user.userID
                )
            }
            guard owner == appState.accountGeneration else { return }
            await loadPairing()
            guard owner == appState.accountGeneration else { return }
            notice = L10n.format("已撤销 %@ 的访问权限。", user.userName)
            Haptics.success()
        } catch {
            guard owner == appState.accountGeneration else { return }
            errorText = (error as? HermesError)?.userMessage ?? L10n.string("撤销失败，请下拉刷新重试。")
            Haptics.error()
        }
    }

    private func clearPending() async {
        let owner = appState.accountGeneration
        notice = nil
        errorText = nil
        do {
            _ = try await appState.performAdmin { client, config in
                try await client.pairingClearPending(config: config)
            }
            guard owner == appState.accountGeneration else { return }
            await loadPairing()
            guard owner == appState.accountGeneration else { return }
            notice = L10n.string("已清空待批配对申请。")
            Haptics.success()
        } catch {
            guard owner == appState.accountGeneration else { return }
            errorText = (error as? HermesError)?.userMessage ?? L10n.string("清空失败，请稍后重试。")
            Haptics.error()
        }
    }

    private func quietRow(_ text: String) -> some View {
        Text(L10n.string(text))
            .font(.body)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(DesignTokens.pageHint)
            .listRowSeparator(.hidden)
            .listRowInsets(rowInsets)
            .listRowBackground(Color.clear)
            .padding(.vertical, OneDayMetrics.spacingXS)
    }

    private var rowInsets: EdgeInsets {
        EdgeInsets(
            top: 0,
            leading: OneDayMetrics.hubGutter,
            bottom: 0,
            trailing: OneDayMetrics.hubGutter
        )
    }
}
