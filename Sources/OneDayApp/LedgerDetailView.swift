import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// 台账条目详情（下钻）：事件时间线全流水＋失败证
/// 据＋子计数。进页拉详情面（列表快照先顶着渲染，
/// history 只在详情面有），记录已不在如实露。
/// §475（2026-11-24 用户裁）：本页按任务详情卡形态
/// 重做——页首人话标题＋状态 chip＋一句话摘要，概
/// 况只留人话字段；原始枚举（状态/类别/来源原文、
/// 记账/标题来源、条目编号）整段撤出用户面，旧
/// 「技术信息区是原文唯一的家」口径就此作废，排障
/// 原文归设置诊断领地（ChatDiagnosticsView 一带）。
/// §217（枢纽收段）：任务/审批条目在本页续行下钻
/// ——任务条目补「打开任务详情」（答题/证据/评论/
/// 控制动作的家），审批条目补记录原文＋只读「查
/// 看改动」＋「查看原对话」锚点（§165 同解析）；
/// 审批仍只在聊天界面裁决（§155），本页只有记录
/// 与去向、没有任何裁决入口。
/// 步骤卡改造（2026-11-28 皇上亲点）：整页收成
/// 一张卡——卡首（标题＋chip＋成果句）＋步骤清单
/// ＋卡底元数据一行小字；旧概况节／工作量节／事
/// 件时间线节并入卡内，信息一件不少、重复全删。
/// 真步接线（274，2026-11-28 皇上真机否 271 后
/// 的内容纠正）：步骤改接服务端线程端点（GET
/// /ledger/threads/{id}，真步＝工具调用序列）＋
/// 2.25.0 语义步/总结段渲染；端点拉不到或步为空
/// 才回落 271 的 history 变迁派生（LedgerBoard.
/// steps），现状不许倒退。
/// 分段展开（276，服务端 2.26.0）：列表已按根条
/// 目出（一句话一条、续接由服务端扣下），详情步
/// 区按回执 segments 分段呈现（回合段＋委派段，
/// 段内步名仍走 274 解析链）；无段/单段回落平铺。
/// Muse Activity 点击：枢纽工作行打开大档底部面板，
/// 本页用 chrome 区分推
/// 页与底部弹层——弹层无「工作详情」题、右上 X。
enum LedgerDetailChrome {
    case pushed
    case bottomSheet
}

/// 会话问答原文一条（287 件二：零工具会话的步骤
/// 区如实呈现问答，不再误报「记录已不在」）
private struct SessionQAEntry: Identifiable {
    let id: Double
    let role: String
    let text: String
}

struct LedgerDetailView: View {
    var store: LedgerStore
    /// 列表快照行（详情回执到达前先以它渲染）
    let item: LedgerItem
    /// 枢纽共享审批 store（审批条目补齐的数据源）
    let hubStore: AgentHubStore
    /// 任务数据面（任务详情下钻的动作执行者）
    let kanbanStore: KanbanStore
    var onOpenSession: (String) -> Void
    var chrome: LedgerDetailChrome = .pushed

    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    /// 审批记录的只读改动查看（与聊天卡同一 HubDiffView）
    @State private var diffTarget: WriteGateRecord?
    @State private var showEarlierSteps = false
    @State private var isRetryingSteps = false
    /// 台账真步空时：从会话 transcript 抽工具卡当步骤
    @State private var sessionToolCards: [ToolCard] = []
    /// 活动步整份档案（2026-12-02 新卡面数据源）：主
    /// 会话步账＋子会话分组（SUBAGENT 编号）
    @State private var sessionStepRecords: [ActivityStepRecord] = []
    @State private var childStepGroups: [ActivityStepGroup] = []
    @State private var selectedStep: ActivityStepRecord?
    @State private var sessionStepsLoading = false
    /// 会话问答原文（287 件二）与会话本体不在标记：
    /// 「记录已不在」只许在会话本体也 404 时出现，
    /// 桥台账 404 对会话条目毫无意义（它从来不在桥里）
    @State private var sessionQA: [SessionQAEntry] = []
    @State private var sessionGone = false

    private var showsAllSteps: Bool { chrome == .bottomSheet || showEarlierSteps }

    /// 详情回执（id 对得上才用）优先，缺失回落列表快照
    private var current: LedgerItem {
        if let detail = store.detail, detail.id == item.id {
            return detail
        }
        return store.receiptItem(id: item.id) ?? store.items.first(where: { $0.id == item.id }) ?? item
    }

    private var visibleMainSteps: [ActivityStepRecord] {
        let live = store.liveSteps[item.id] ?? []
        let stored = store.receipts[item.id]?.savedSteps ?? []
        let steps = live.isEmpty ? stored : live
        var byID = Dictionary(sessionStepRecords.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = steps.map { step in
            guard let transcript = byID.removeValue(forKey: step.id) else { return step }
            return transcript.status == .running && step.status != .running ? step : transcript
        } + sessionStepRecords.filter { byID[$0.id] != nil }
        let stopped = !current.status.isActive
        return ordered.map { $0.displayed(afterRunStopped: stopped) }

    }

    private var sessionTarget: String? {
        if let link = current.link, link.kind == "session",
           !link.targetId.isEmpty {
            return link.targetId
        }
        return current.sessionId
    }

    var body: some View {
        List {
            cardSection
            if current.origin == "task_receipt", let runID = current.runId {
                let decided = Set(appState.hubRecentToolDecisions.map(\.runRequestKey))
                let pending = appState.hubLiveToolApprovals.filter { !decided.contains($0.runRequestKey) }
                let approvals = (pending + appState.hubRecentToolDecisions)
                    .filter { $0.runID == runID && ($0.sessionID == nil || $0.sessionID == sessionTarget) }
                if !approvals.isEmpty {
                    Section("工具审批") {
                        ForEach(approvals, id: \.runRequestKey) { record in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.isPending ? "需要批准" : ExecApprovalChoiceCopy.decidedLabel(for: record))
                                    .font(.subheadline.weight(.semibold))
                                Text(verbatim: record.description.isEmpty ? record.command : record.description)
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if current.kind == .kanban {
                kanbanSection
            }
            if current.kind == .approval {
                approvalSection
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(DesignTokens.pageBackground)
        .navigationTitle(
            chrome == .bottomSheet ? "" : "工作详情"
        )
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if chrome == .bottomSheet {
                // 关闭钮走系统原生式 Button(role: .close)
                // （2026-12-02 重影修复）：iOS 26 工具栏条目
                // 由系统自动赋一层 Liquid Glass，旧写法再
                // 手动叠 .buttonStyle(.glass)＋图标 36 帧，
                // 两层玻璃错位成双圆重影（用户真机截图）；
                // role 式由系统单层呈现 xmark 玻璃圆钮、
                // 图标与尺寸都不自备，action 里保留显式
                // dismiss() 与旧行为同路
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) {
                        dismiss()
                    }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("hub.activity.close")
                }
            }
        }
        .task {
            appState.restoreApprovalHistory()
            if let receipt = store.receipts[item.id] { store.summarize(receipt) }
            // 监测条目不走台账详情面：它的详情本体是
            // 监测详情（枢纽行下钻直达），本页只服务
            // 工作条目（按 id 契约识别，见
            // LedgerMonitorChange）
            if !LedgerMonitorChange.isMonitorChange(itemID: item.id) {
                await store.loadDetail(appState: appState, id: item.id)
                await loadSessionStepsIfNeeded()
                await refreshWhileActive()
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { diffTarget != nil },
            set: { if !$0 { diffTarget = nil } }
        )) {
            if let diffTarget {
                HubDiffView(store: hubStore, record: diffTarget)
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { selectedStep != nil },
            set: { if !$0 { selectedStep = nil } }
        )) {
            if let selectedStep {
                let latest = (visibleMainSteps + childStepGroups.flatMap(\.steps)).first {
                    $0.id == selectedStep.id && $0.sessionID == selectedStep.sessionID
                }
                ActivityStepDetailView(record: latest ?? selectedStep.displayed(afterRunStopped: !current.status.isActive))
            }
        }
    }

    /// 展示题：人话标题优先；服务端拿路径（cwd）充
    /// 数时不许上卡——回落用户本轮原话（ActivityRun-
    /// Title 收口，2026-12-02）
    private var displayTitle: String {
        ActivityRunTitle.displayTitle(
            rawTitle: current.titleHuman ?? current.title,
            summary: current.summary,
            firstUserText: sessionQA.first {
                $0.role == "user"
            }?.text
        )
    }

    /// 副题：人话摘要 / 列表副题拼装
    private var displaySubtitle: String? {
        if let summary = current.summary?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty,
           !ActivityStepPresentation.isDuplicateTitle(summary, title: displayTitle) {
            return summary
        }
        return nil
    }

    // MARK: - §217 续行下钻（任务/审批）

    /// 任务条目的本体在任务详情里（说明/答题/结果/
    /// 证据/评论/附件/控制动作）——台账只记流水，
    /// 本节给一步直达，与原任务段的行点达同落点
    @ViewBuilder
    private var kanbanSection: some View {
        if let taskID = current.link?.targetId, !taskID.isEmpty {
            Section {
                NavigationLink {
                    KanbanTaskDetailView(
                        store: kanbanStore, taskID: taskID
                    )
                } label: {
                    // §344（图标底色块）：同「打开会话」
                    // 行，补统一 IconTile
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        IconTile(symbol: "checklist")
                        Text("打开任务详情")
                    }
                }
            }
        }
    }

    /// 审批条目对应的待批记录（台账 link 指回记录
    /// id；只认已载的待批集，与采集器的 appr: 条目
    /// 同 id 空间）
    private var pendingRecord: WriteGateRecord? {
        guard let recordID = current.link?.targetId,
              case .ready(let records) = hubStore.approvalState
        else { return nil }
        return records.first { $0.id == recordID }
    }

    /// 审批条目对应的已决记录（§259：读
    /// AgentHubStore.decidedRecords 单源合成面，
    /// View 不自拼两窗）
    private var decidedRecord: WriteGateDecisionRecord? {
        guard let recordID = current.link?.targetId else {
            return nil
        }
        return hubStore.decidedRecords.first { $0.id == recordID }
    }

    /// 审批记录节（§155 记录制）：待批给记录原文
    /// （问句/说明，与聊天卡同源人话）＋只读改动查
    /// 看；已决给结论与来源。两态都补「查看原对
    /// 话」（§165 锚点：有锚且本机有线程才出钮，
    /// 无锚不出、不假定位）。记录不在已载集里时整
    /// 节不出——台账本体信息在上方各节已齐，不拿
    /// 半截记录冒充
    @ViewBuilder
    private var approvalSection: some View {
        if let record = pendingRecord {
            Section("审批记录") {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                    Text(ApprovalCardCopy.question(for: record))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                    Text(ApprovalCardCopy.summaryLine(for: record))
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                }
                .padding(.vertical, OneDayMetrics.spacingXS)
                Button("查看改动") {
                    diffTarget = record
                }
                if let request = anchorRequest(
                    subsystem: record.subsystem, recordID: record.id,
                    anchorSessionID: record.anchor?.sessionId
                ) {
                    Button("查看原对话") {
                        goToAnchor(request)
                    }
                }
            }
        } else if let decision = decidedRecord {
            Section("审批记录") {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        Text(decision.decisionLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(
                                decision.isApproved
                                    ? DesignTokens.successText
                                    : decision.isRejected
                                        ? DesignTokens.danger
                                        : DesignTokens.secondaryText
                            )
                        if decision.isRuleApproved {
                            Text("按规则放行")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    Text(decision.headline)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                    Text("来源：\(decision.originText)")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                .padding(.vertical, OneDayMetrics.spacingXS)
                if let request = anchorRequest(
                    subsystem: decision.subsystem,
                    recordID: decision.id,
                    anchorSessionID: decision.anchor?.sessionId
                ) {
                    Button("查看原对话") {
                        goToAnchor(request)
                    }
                }
            }
        }
    }

    /// §165 锚点解析（与原审核段同一套：本机线程表
    /// 现扫＋Core 解析），无落点返回 nil
    private func anchorRequest(
        subsystem: WriteGateSubsystem, recordID: String,
        anchorSessionID: String?
    ) -> (threadID: UUID, approvalKey: String?)? {
        let threads = (try? modelContext.fetch(
            FetchDescriptor<ChatThread>()
        )) ?? []
        return ApprovalAnchorSupport.anchorRequest(
            index: ApprovalAnchorSupport.index(threads: threads),
            subsystem: subsystem, recordID: recordID,
            anchorSessionID: anchorSessionID
        )
    }

    /// 进行中停留本页：3 秒重拉详情＋线程真步（大厂
    /// 速览节奏；列表页仍 10 秒）。即便 detail 404，
    /// 仍按列表快照「进行中」续拉线程真步。落终态或
    /// 离页即止。
    private func refreshWhileActive() async {
        while !Task.isCancelled {
            // detailGone 时仍信列表快照的进行中——条目
            // 404 不代表活干完了
            let active = current.status.isActive
            guard active, !store.detailGone, !(store.usesServerHistory && current.origin != "gateway_run") else { return }
            try? await Task.sleep(for: .seconds(3))
            if Task.isCancelled { return }
            await store.loadDetail(appState: appState, id: item.id)
            await loadSessionStepsIfNeeded(force: true)
        }
    }

    private func retrySteps() async {
        isRetryingSteps = true
        defer { isRetryingSteps = false }
        await store.loadDetail(appState: appState, id: item.id)
        await loadSessionStepsIfNeeded(force: true)
    }

    /// Muse 真源：线程真步空时，从会话 transcript 抽
    /// 本轮工具卡（优先于 history 状态变迁）。
    private func loadSessionStepsIfNeeded(force: Bool = false) async {
        guard current.origin != "gateway_run" else { return }
        if !force,
           threadStepRows(serverNow: store.serverNow) != nil {
            return
        }
        guard let sessionID = sessionTarget
                ?? current.sessionId,
              !sessionID.isEmpty
        else { return }
        guard !appState.isDemo else { return }
        if !force, sessionStepsLoading { return }
        sessionStepsLoading = true
        defer { sessionStepsLoading = false }
        // 详情改读会话本体（287 件二）：旧口径在此对
        // run_ 会话直接 bail、又拿桥 404 当「记录不
        // 在」——run 会话的真身就在 transcript 里。
        // 本体 404 才置 sessionGone，其余失败静默走
        // 空态重试口，不许把网络抖动说成记录不在
        var messages: [SessionMessage]
        do {
            messages = try await appState.performAdmin({
                client, cfg in
                try await client.sessionMessages(
                    config: cfg, id: sessionID
                )
            })
        } catch let error as HermesError {
            if case .unexpectedStatus(_, let status) = error,
               status == 404 {
                sessionGone = true
            } else if case .serverError(_, let status, _) = error,
                      status == 404 {
                sessionGone = true
            }
            return
        } catch {
            return
        }
        if item.id.hasPrefix("turn:") {
            let receipt = store.receipts[item.id]
            let entry = appState.runLedger.entries.first { $0.runID == item.runId && $0.sessionID == sessionID }
            let candidates = messages.indices.filter { messages[$0].role == "user" }
            let matching = candidates.filter { messages[$0].content == entry?.userText }
            let anchor = receipt?.anchor.flatMap { id in candidates.first { messages[$0].id == Double(id) } }
                ?? (matching.count == 1 ? matching.first : nil)
            if let anchor {
                let end = candidates.first(where: { $0 > anchor }) ?? messages.endIndex
                messages = Array(messages[anchor..<end])
            } else {
                let ids = Set(receipt?.stepIDs ?? [])
                messages = messages.filter { row in
                    ids.contains(row.toolCallID ?? "") || row.toolCalls.contains { ids.contains($0.id) }
                }
            }
        }
        sessionGone = false
        // 问答原文：零工具会话没有工具步可列，如实
        // 摆最近的问与答（工具行/隐藏行不进，上限 6 条）
        sessionQA = messages
            .filter {
                ($0.role == "user" || $0.role == "assistant")
                    && $0.displayKind != "hidden"
                    && !$0.content.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
            }
            .suffix(6)
            .map {
                SessionQAEntry(
                    id: $0.id, role: $0.role, text: $0.content
                )
            }

        var cards = RunTranscriptSettle.settle(
            messages: messages
        ).toolCards
        if cards.isEmpty {
            cards = ToolCardBuilder.build(from: messages)
                .compactMap { item in
                    if case .toolCard(let card, _) = item {
                        return card
                    }
                    return nil
                }
        }
        sessionToolCards = cards.filter { card in
            let short = ToolCardClassifier.shortName(
                forToolName: card.toolName
            ).lowercased()
            return !short.hasPrefix("session_")
                && short != "todo"
        }
        // 活动步整份档案（新卡面）：与工具卡同源
        // transcript 重建，过滤口径一致
        sessionStepRecords = ActivityStepFactory.records(
            from: messages, sessionID: sessionID
        ).filter { record in
            let short = ToolCardClassifier.shortName(
                forToolName: record.toolName
            ).lowercased()
            return !short.hasPrefix("session_")
                && short != "todo"
        }
        if !item.id.hasPrefix("turn:") { await loadChildSessionSteps(mainSessionID: sessionID) }
    }

    /// 子会话步账（SUBAGENT 分组）：会话列表里
    /// parent_session_id 指回本会话的子会话，按开
    /// 始时刻编号，逐个拉 transcript 建步。拉不到
    /// 时分组为空、不影响 MAIN（缺口如实缺，不编造）
    /// 数据源口径：列表服务端默认不带子会话，本处
    /// 显式 includeChildren: true 才拿得到子会话行
    private func loadChildSessionSteps(
        mainSessionID: String
    ) async {
        guard !appState.isDemo else { return }
        do {
            let page = try await appState.performAdmin {
                client, cfg in
                try await client.serverSessions(
                    config: cfg, limit: 100, includeChildren: true
                )
            }
            let childSessions = page.sessions.filter {
                $0.parentSessionID == mainSessionID
            }
            let children = childSessions.sorted { lhs, rhs in
                let lhsStart = lhs.startedAt ?? .infinity
                let rhsStart = rhs.startedAt ?? .infinity
                return lhsStart < rhsStart
            }
            var inputs: [(
                sessionID: String, startedAt: Double?,
                steps: [ActivityStepRecord]
            )] = []
            for child in children.prefix(6) {
                let childMessages = try? await appState
                    .performAdmin { client, cfg in
                        try await client.sessionMessages(
                            config: cfg, id: child.id
                        )
                    }
                let steps = ActivityStepFactory.records(
                    from: childMessages ?? [],
                    sessionID: child.id,
                    parentSessionID: mainSessionID
                )
                inputs.append((
                    sessionID: child.id,
                    startedAt: child.startedAt,
                    steps: steps
                ))
            }
            let groups = ActivityGrouping.groups(
                mainSessionID: mainSessionID,
                mainSteps: sessionStepRecords,
                children: inputs
            )
            childStepGroups = Array(groups.dropFirst())
        } catch {
            childStepGroups = []
        }
    }

    /// 页首总结段（服务端 2.25.0）：条目自带
    /// detailSummary 优先，其次线程回执里本条目成
    /// 员/线程级同名字段。有段时整段顶替现行一句
    /// 话摘要——两段说同一件事不许并列；无段回
    /// nil，页首走 LedgerBoard.detailSummary 旧口径
    private var summaryParagraph: String? {
        if let text = current.detailSummary,
           !text.trimmingCharacters(
               in: .whitespacesAndNewlines
           ).isEmpty {
            return text
        }
        guard store.threadDetailItemID == item.id,
              let detail = store.threadDetail
        else { return nil }
        return LedgerThreading.detailSummary(
            for: detail, itemID: item.id
        )
    }

    /// 线程真步行：回执对得上本条目且步非空才有；
    /// 转换口径在 Core LedgerBoard.threadStepRows。
    /// nil＝无真步可用，步区走 history 回落链
    private func threadStepRows(
        serverNow: Double
    ) -> [LedgerThreadStepRow]? {
        guard store.threadDetailItemID == item.id,
              let detail = store.threadDetail,
              !detail.steps.isEmpty
        else { return nil }
        let rows = LedgerBoard.threadStepRows(
            steps: detail.steps,
            humanSteps: LedgerThreading.humanSteps(for: detail),
            inProgress: detail.inProgress,
            threadStatus: detail.status,
            endedAt: detail.endedAt,
            serverNow: serverNow
        )
        return rows.isEmpty ? nil : rows
    }

    /// 分段分组（服务端 2.26.0）：回执带 segments 且
    /// 形状可信、段数＞1 才分组——把呈现行按段下标
    /// 切回各段（回合/委派段分开看，与服务端「一
    /// 句话一条、条内按回合分段」同构）；单段任务
    /// 与旧服务端回落平铺（274 口径），不加段头噪音
    private func groupedThreadRows(
        _ rows: [LedgerThreadStepRow]
    ) -> [(segment: LedgerThreadSegment,
           rows: [LedgerThreadStepRow])]? {
        guard store.threadDetailItemID == item.id,
              let detail = store.threadDetail,
              let groups = LedgerThreading.stepGroups(
                  for: detail
              ),
              groups.count > 1
        else { return nil }
        return groups.map { group in
            (
                segment: group.segment,
                rows: group.stepIndices.compactMap { idx in
                    rows.indices.contains(idx)
                        ? rows[idx] : nil
                }
            )
        }
    }

    /// 点达执行：落点落 AppState 后关枢纽回聊天格
    /// （ChatView 消费请求切线程定位，与原审核段同）
    private func goToAnchor(
        _ request: (threadID: UUID, approvalKey: String?)
    ) {
        appState.router.approvalAnchorRequest = (
            request.threadID, request.approvalKey
        )
        dismiss()
    }

    // MARK: - 段

    /// 详情主卡（Muse 式步骤卡，2026-11-28 皇上亲
    /// 点改造）：整页信息收进一张卡——卡首标题＋状
    /// 态 chip＋总结段（2.25.0 detailSummary 优先，
    /// 无段回 §475／270 的一句话摘要），中段步骤清
    /// 单（线程端点真步优先、history 变迁派生回
    /// 落，真实数据、无步不编），卡底把概况与工作
    /// 量压成一行小字；旧「概况」节与「事件时间
    /// 线」节就此并入本卡，不再分节重复
    private var cardSection: some View {
        Section {
            Group {
                if current.status.isActive {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        cardContent(
                            serverNow: store.displayServerNow(
                                at: context.date
                            )
                        )
                    }
                } else {
                    cardContent(serverNow: store.serverNow)
                }
            }
            .listRowInsets(
                EdgeInsets(
                    top: OneDayMetrics.spacingS,
                    leading: 20,
                    bottom: OneDayMetrics.spacingS,
                    trailing: 20
                )
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private func cardContent(serverNow: Double) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
            // Muse Activity：chip → 题 → 短副题 → HH:MM
            // → 总结段（可与副题并存）→ 进行中耗时
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                statusChip
                Text(displayTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = displaySubtitle {
                    Text(subtitle)
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(detailClockTime)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(DesignTokens.secondaryText)
                // Muse Activity：总结是卡首正文段落，无底色盒
                if let paragraph = summaryProse(
                    distinctFrom: displaySubtitle,
                    serverNow: serverNow
                ) {
                    Divider()
                    Text(paragraph)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if current.status.isActive,
                   let elapsed = LedgerBoard.durationText(
                       for: current, serverNow: serverNow
                   ),
                   displaySubtitle?.contains(elapsed) != true {
                    Text(elapsed)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                if current.isReconciled {
                    Text("这条是后来补记的：它开始的时候，台账还没记上。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            Divider()
            if chrome != .bottomSheet, let progress = ActivityStepPresentation.progressLine(
                visibleMainSteps + childStepGroups.flatMap(\.steps),
                running: current.status.isActive
            ) {
                Label(progress, systemImage: current.status.isActive ? "arrow.trianglehead.2.clockwise.rotate.90" : "checkmark")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(current.status.isActive ? DesignTokens.secondaryText : DesignTokens.successText)
                    .padding(.vertical, OneDayMetrics.spacingXS)
            }
            stepsBlock(serverNow: serverNow)
            if let reason = current.failReason {
                failBlock(reason)
            }
            if chrome != .bottomSheet {
                metaLine(serverNow: serverNow)
                if let target = sessionTarget {
                    Button("打开会话") { onOpenSession(target) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Muse 卡首时刻：终态结束时、活跃态开始时（与列表第三行同口径）
    private var detailClockTime: String {
        let epoch = current.status.isActive
            ? current.startedAt
            : (current.endedAt ?? current.startedAt)
        return LedgerClock.time(epoch)
    }

    /// 总结段：detailSummary 优先；与短副题相同则跳过，
    /// 避免两行复述；无段回落 LedgerBoard 一句话摘要
    private func summaryProse(
        distinctFrom subtitle: String?,
        serverNow: Double
    ) -> String? {
        // 会话条目总结段回落链（2026-12-02 规格）：
        // 本轮最终助手回复要点 → 服务端会话的
        // last_activity_description（合成条目时入
        // detailSummary）；两者皆无则不显这一段
        if current.origin == "task_receipt" {
            guard let summary = current.detailSummary, !summary.isEmpty,
                  summary != subtitle else { return nil }
            return summary
        }
        if current.origin == "hermes_native",
           let reply = ActivityRunSummary.make(
               finalAssistantText: sessionQA.last {
                   $0.role == "assistant"
               }?.text,
               lastActivityDescription: current.detailSummary
           ) {
            if let subtitle, reply == subtitle { return nil }
            return reply
        }
        if let paragraph = summaryParagraph {
            if let subtitle, paragraph == subtitle { return nil }
            return paragraph
        }
        if subtitle != nil { return nil }
        return LedgerBoard.detailSummary(
            for: current, serverNow: serverNow
        )
    }

    /// 步骤区（对齐 Muse）：线程真步 → 会话工具卡 →
    /// history → 空态。会话现场优先于空文案。
    @ViewBuilder
    private func stepsBlock(serverNow: Double) -> some View {
        if current.origin == "gateway_run" {
            if store.detailGone {
                Text("这条活动记录已不存在。")
            } else {
                if let issue = store.detailIssue {
                    Text(issue).font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                }
                let steps = store.nativeSteps(for: item.id, serverNow: serverNow)
                if !steps.isEmpty {
                    historyStepsContent(steps)
                } else if store.detailLoading {
                    ProgressView()
                } else if store.detailIssue == nil {
                    Text("暂无已记录的事件").font(.subheadline).foregroundStyle(DesignTokens.secondaryText)
                }
            }
        } else if !visibleMainSteps.isEmpty || !childStepGroups.isEmpty {
            activityStepsContent
        } else if let rows = threadStepRows(serverNow: serverNow) {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                segmentLabel("MAIN")
                threadStepsContent(rows)
            }
        } else if !sessionToolCards.isEmpty {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                segmentLabel("MAIN")
                sessionStepsContent(sessionToolCards)
            }
        } else if current.origin == "task_receipt", !current.status.isActive {
            Text("本次任务没有记录工具步骤").font(.subheadline).foregroundStyle(DesignTokens.secondaryText)
        } else if !sessionQA.isEmpty {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                segmentLabel("MAIN")
                sessionQAContent(sessionQA)
            }
        } else {
            let historySteps = LedgerBoard.steps(
                for: current, serverNow: serverNow
            )
            if !historySteps.isEmpty {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    segmentLabel("MAIN")
                    historyStepsContent(historySteps)
                }
            } else if store.detailLoading
                        || isRetryingSteps
                        || sessionStepsLoading {
                HStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView().controlSize(.small)
                    Text("正在读取步骤…")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            } else {
                stepsEmptyRecovery
            }
        }
    }

    private func segmentLabel(_ text: String) -> some View {
        Text(text)
            .font(.footnote.monospaced().weight(.semibold))
            .foregroundStyle(DesignTokens.primaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private func sessionStepsContent(_ cards: [ToolCard]) -> some View {
        let keepTail = 4
        let hidden = max(0, cards.count - keepTail)
        let shown: [ToolCard] = {
            if showsAllSteps || hidden == 0 { return cards }
            return Array(cards.suffix(keepTail))
        }()
        return VStack(alignment: .leading, spacing: 0) {
            if hidden > 0, !showsAllSteps {
                earlierStepsButton(count: hidden)
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, card in
                museToolStepRow(
                    card,
                    isLast: index == shown.count - 1
                )
            }
        }
    }

    /// 活动步新卡面（整份档案，2026-12-02）：MAIN
    /// 组＋SUBAGENT 分组，行点开进详情页整份档案
    private var activityStepsContent: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            segmentLabel(visibleMainSteps.contains { $0.parentSessionID != nil } ? L10n.string("执行步骤") : "MAIN")
            activityMainSteps
            ForEach(childStepGroups) { group in
                Divider().padding(.vertical, OneDayMetrics.spacingS)
                segmentLabel(group.label)
                if group.steps.isEmpty {
                    stepsFallbackNote("这个分身会话暂无工具步骤。")
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(
                            Array(group.steps.enumerated()),
                            id: \.element.id
                        ) { index, record in
                            activityStepButton(
                                record,
                                isLast: index == group.steps.count - 1
                            )
                        }
                    }
                }
            }
        }
    }

    private var activityMainSteps: some View {
        let keepTail = 4
        let steps = visibleMainSteps
        let recentIDs = Set(steps.suffix(keepTail).map(\.id))
        let compact = steps.filter {
            ($0.status == .running || recentIDs.contains($0.id))
                && !ActivityStepPresentation.isRoutineDirectoryChange($0)
        }
        let hidden = steps.count - compact.count
        let shown = showsAllSteps ? steps : compact
        return VStack(alignment: .leading, spacing: 0) {
            if hidden > 0, !showsAllSteps {
                earlierStepsButton(count: hidden)
            }
            ForEach(
                Array(shown.enumerated()), id: \.element.id
            ) { index, record in
                activityStepButton(
                    record, isLast: index == shown.count - 1
                )
            }
        }
    }

    private func activityStepButton(
        _ record: ActivityStepRecord, isLast: Bool
    ) -> some View {
        Button {
            selectedStep = record
        } label: {
            HStack(alignment: .top) {
                ActivityStepRowView(record: record, isLast: isLast, showsRail: true,
                    bottomSpacing: isLast ? 0 : OneDayMetrics.spacingM)
                DisclosureChevron(font: .caption)
                    .padding(.top, 3)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 问答原文呈现（287 件二）：零工具会话的实据
    /// 就是问与答本身，不编步、不误报记录不在
    private func sessionQAContent(
        _ entries: [SessionQAEntry]
    ) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.role == "user" ? "你" : appState.agentDisplayName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.secondaryText)
                    MarkdownText(entry.text)
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func museToolStepRow(
        _ card: ToolCard, isLast: Bool
    ) -> some View {
        let state = ToolCardPresentation.state(of: card)
        let title = ToolCardClassifier.capsuleStatusPhrase(
            forToolName: card.toolName
        )
        let subtitle: String = {
            let summary = card.summary
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !summary.isEmpty { return summary }
            return card.title
        }()
        return HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            VStack(spacing: 0) {
                museStepIcon(phase: musePhase(state))
                if !isLast {
                    Rectangle()
                        .fill(DesignTokens.separator)
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Text(title)
                        .font(.subheadline.weight(
                            state == .running ? .semibold : .medium
                        ))
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: 0)
                }
                if !subtitle.isEmpty, subtitle != title {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                }
            }
            .padding(.bottom, isLast ? 0 : OneDayMetrics.spacingSM)
        }
        .accessibilityElement(children: .combine)
    }

    private func musePhase(
        _ state: ToolCardPresentation.State
    ) -> LedgerStepPhase {
        switch state {
        case .running: return .current
        case .failed: return .failed
        case .succeeded: return .done
        case .endedNoResult: return .stale
        }
    }

    private func stepsFallbackNote(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(DesignTokens.secondaryText)
    }

    /// 无步可渲染时的专业空态：说明 + 重试 +（有会话则提示打开）
    private var stepsEmptyRecovery: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Text(stepsEmptyMessage)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.secondaryText)
            Button {
                Task { await retrySteps() }
            } label: {
                Label("重新读取步骤", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.medium))
            }
            .disabled(isRetryingSteps)
            if sessionTarget != nil {
                Text("也可以点下方「打开会话」看现场流水。")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
    }

    private var stepsEmptyMessage: String {
        // 「记录已不在」的两种合法证据（287 件二）：
        // 会话条目看会话本体 404；非会话条目看桥台
        // 账 404。旧口径拿桥 404 判会话条目死刑——
        // 会话条目从来不在桥里，必然误报
        if sessionGone {
            return "这条记录已不在，也没有读到会话步骤。"
        }
        if sessionTarget == nil && current.sessionId == nil {
            if store.detailGone {
                return "这条记录已不在，也没有读到会话步骤。"
            }
            return "没有关联会话，暂时看不到步骤。"
        }
        if current.status.isActive {
            return "会话里还没有工具步骤，稍后再试或打开会话看现场。"
        }
        return "暂无流转记录。"
    }

    @ViewBuilder
    private func threadStepsContent(
        _ rows: [LedgerThreadStepRow]
    ) -> some View {
        // 展开口径按整条线程算（跨段），与 Muse「显示之前的步骤」同构
        let visible = disclosedThreadRows(rows)
        let shown = showsAllSteps ? rows : visible.rows
        let shownIDs = Set(shown.map(\.id))

        VStack(alignment: .leading, spacing: 0) {
            if visible.hiddenCount > 0, !showsAllSteps {
                earlierStepsButton(count: visible.hiddenCount)
            }
            if let grouped = groupedThreadRows(rows) {
                ForEach(
                    Array(grouped.enumerated()),
                    id: \.offset
                ) { groupIndex, group in
                    let groupShown = group.rows.filter {
                        shownIDs.contains($0.id)
                    }
                    if !groupShown.isEmpty {
                        segmentHeader(
                            group.segment,
                            isFirst: groupIndex == 0
                        )
                        ForEach(groupShown) { row in
                            threadStepRow(
                                row,
                                isLast: row.index == rows.count - 1
                            )
                        }
                    }
                }
            } else {
                ForEach(shown) { row in
                    threadStepRow(
                        row,
                        isLast: row.index == rows.count - 1
                    )
                }
            }
        }
    }

    private func historyStepsContent(
        _ steps: [LedgerStep]
    ) -> some View {
        let visible = disclosedHistorySteps(steps)
        return VStack(alignment: .leading, spacing: 0) {
            if visible.hiddenCount > 0, !showsAllSteps {
                earlierStepsButton(count: visible.hiddenCount)
            }
            let source = showsAllSteps ? steps : visible.rows
            ForEach(source) { step in
                stepRow(
                    step,
                    isLast: step.index == steps.count - 1
                )
            }
        }
    }

    private func earlierStepsButton(count: Int) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                showEarlierSteps = true
            }
        } label: {
            Text("显示之前的 \(count) 个步骤")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DesignTokens.accent)
        }
        .buttonStyle(.plain)
        .padding(.bottom, OneDayMetrics.spacingS)
        .accessibilityLabel("显示之前的 \(count) 个步骤")
    }

    /// 默认露出尾部若干步（含当前步）；更早的完成步可展开
    private func disclosedThreadRows(
        _ rows: [LedgerThreadStepRow]
    ) -> (rows: [LedgerThreadStepRow], hiddenCount: Int) {
        Self.disclose(rows, keepTail: 4) { $0.phase == .current }
    }

    private func disclosedHistorySteps(
        _ steps: [LedgerStep]
    ) -> (rows: [LedgerStep], hiddenCount: Int) {
        Self.disclose(steps, keepTail: 4) { $0.phase == .current }
    }

    private static func disclose<T>(
        _ rows: [T], keepTail: Int, isCurrent: (T) -> Bool
    ) -> (rows: [T], hiddenCount: Int) {
        guard rows.count > keepTail else {
            return (rows, 0)
        }
        // 从第一个「当前」起算；没有则保留尾部 keepTail
        let currentIdx = rows.firstIndex(where: isCurrent)
            ?? max(0, rows.count - keepTail)
        let start = min(currentIdx, max(0, rows.count - keepTail))
        if start <= 0 { return (rows, 0) }
        return (Array(rows[start...]), start)
    }

    /// 步骤一行：状态图标＋竖线串联（末步无线）、步
    /// 名（当前步加重）、右侧步时；步长与记录者收副
    /// 行小字，变迁注记与对账留痕照旧时间线口径
    private func stepRow(
        _ step: LedgerStep, isLast: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            VStack(spacing: 0) {
                stepIcon(step.phase)
                if !isLast {
                    Rectangle()
                        .fill(DesignTokens.separator)
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 20)
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingMicro
            ) {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Text(step.title)
                        .font(
                            .subheadline.weight(
                                step.phase == .current
                                    ? .semibold : .regular
                            )
                        )
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                    NumberText(
                        LedgerClock.timeWithSeconds(step.at),
                        font: .caption
                    )
                    .foregroundStyle(DesignTokens.secondaryText)
                }
                if let subline = stepSubline(step) {
                    Text(subline)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                if step.corrected {
                    tag("已纠正")
                } else if step.conflict {
                    tag("证据有冲突 · 保持原判")
                }
                if let note = step.note, !note.isEmpty {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .padding(.bottom, isLast ? 0 : OneDayMetrics.spacingSM)
        }
    }

    /// 分段头（2.26.0）：段别词（回合／委派分身）＋
    /// 段题（服务端给的成员标题，如委派段的批次归
    /// 一题）；段题与页首卡题同文时不重复显（根回
    /// 合段题即卡题本体）
    private func segmentHeader(
        _ segment: LedgerThreadSegment, isFirst: Bool
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Text(segment.isDelegation ? "委派分身" : "回合")
                .font(.caption.weight(.semibold))
                .foregroundStyle(
                    segment.isDelegation
                        ? DesignTokens.systemPurple
                        : DesignTokens.secondaryText
                )
            if !segment.title.isEmpty,
               segment.title != current.title {
                Text(segment.title)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, isFirst ? 0 : OneDayMetrics.spacingSM)
        .padding(.bottom, OneDayMetrics.spacingS)
    }

    /// Muse 真步行：绿勾时间线 + 步名 + 描述副行
    /// （2026-12-02：假 chevron 已删——点不开的箭头不许上卡）
    private func threadStepRow(
        _ row: LedgerThreadStepRow, isLast: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            VStack(spacing: 0) {
                museStepIcon(phase: row.phase)
                if !isLast {
                    Rectangle()
                        .fill(DesignTokens.separator)
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 22)
            VStack(
                alignment: .leading,
                spacing: 2
            ) {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Text(row.title)
                        .font(
                            .subheadline.weight(
                                row.phase == .current
                                    ? .semibold : .medium
                            )
                        )
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: 0)
                }
                if let note = row.note, !note.isEmpty {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                } else if let preview = row.preview, !preview.isEmpty {
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                } else if let subline = threadStepSubline(row) {
                    Text(subline)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .padding(.bottom, isLast ? 0 : OneDayMetrics.spacingSM)
        }
    }

    /// 真步副行：步长（有才显）＋记录者人话（有才
    /// 显），两件都缺时整行不显
    private func threadStepSubline(
        _ row: LedgerThreadStepRow
    ) -> String? {
        var parts: [String] = []
        if let duration = row.duration {
            parts.append(
                "用时 \(LedgerElapsed.format(seconds: duration))"
            )
        }
        if let actor = row.actorWord {
            parts.append(actor)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 步副行：步长（有才显）＋记录者人话，两件都缺
    /// 时整行不显
    private func stepSubline(_ step: LedgerStep) -> String? {
        var parts: [String] = []
        if let duration = step.duration {
            parts.append(
                "用时 \(LedgerElapsed.format(seconds: duration))"
            )
        }
        parts.append(step.actorWord)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 步相位图标：走完打勾、失败叉、取消减、失联
    /// 叹号（皆现行 Palette 语义色）；当前步＝主色
    /// 环＋实心点（进行中高亮，不用灰阶假装未到）
    @ViewBuilder
    private func stepIcon(_ phase: LedgerStepPhase) -> some View {
        switch phase {
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.body)
                .foregroundStyle(DesignTokens.successText)
                .frame(width: 20, height: 20)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .font(.body)
                .foregroundStyle(DesignTokens.danger)
                .frame(width: 20, height: 20)
        case .cancelled:
            Image(systemName: "minus.circle.fill")
                .font(.body)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(width: 20, height: 20)
        case .stale:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.body)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(width: 20, height: 20)
        case .current:
            ZStack {
                Circle()
                    .strokeBorder(DesignTokens.accent, lineWidth: 2)
                Circle()
                    .fill(DesignTokens.accent)
                    .padding(5)
            }
            .frame(width: 18, height: 18)
            .frame(width: 20, height: 20)
        }
    }

    /// 失败块（卡内）：分类＋原始摘录，与旧「原因」
    /// 节同内容、收进卡里紧跟步骤
    private func failBlock(_ reason: LedgerFailReason) -> some View {
        VStack(
            alignment: .leading, spacing: OneDayMetrics.spacingXS
        ) {
            Text("失败原因 · \(reason.category)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.danger)
            if let excerpt = reason.excerpt, !excerpt.isEmpty {
                Text(excerpt)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .textSelection(.enabled)
            }
        }
    }

    /// 卡底元数据一行小字：来源／开始／结束／用时
    /// （终态）／最后确认（失联时）／工具调用／子任
    /// 务——旧概况节与工作量节的全部字段压到这一行，
    /// 缺哪件省哪件，不单开节、不重复页首摘要
    private func metaLine(serverNow: Double) -> some View {
        var parts: [String] = []
        // 「来源 …」行已删（2026-12-02 规格：活动卡删尽噪音）
        parts.append(
            "开始 \(DisplayDate.dateTime(Date(timeIntervalSince1970: current.startedAt)))"
        )
        if let ended = current.endedAt {
            parts.append(
                "结束 \(DisplayDate.dateTime(Date(timeIntervalSince1970: ended)))"
            )
        }
        if !current.status.isActive,
           let duration = LedgerBoard.durationText(
               for: current, serverNow: serverNow
           ) {
            parts.append(duration)
        }
        if current.status == .stale,
           let evidence = current.lastEvidenceAt {
            parts.append(
                "最后确认 \(DisplayDate.dateTime(Date(timeIntervalSince1970: evidence)))"
            )
        }
        if let calls = current.toolCalls {
            parts.append("工具调用 \(calls) 次")
        }
        if let subs = current.subTasks {
            parts.append("子任务 \(subs) 个")
        }
        return Text(parts.joined(separator: " · "))
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(DesignTokens.secondaryText)
    }

    /// Muse 状态徽章：进行中＝黑底白字；完成＝绿；失败＝红
    private var statusChip: some View {
        Text(LedgerText.statusWord(current.status))
            .font(.caption.weight(.bold))
            .foregroundStyle(statusChipForeground)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(statusChipBackground)
            )
    }

    private var statusChipBackground: Color {
        switch current.status {
        case .completed: return DesignTokens.successText.opacity(0.12)
        case .failed: return DesignTokens.danger.opacity(0.12)
        case .running, .queued, .blockedApproval:
            return DesignTokens.primaryText
        case .cancelled, .stale, .other:
            return DesignTokens.cardSurface
        }
    }

    private var statusChipForeground: Color {
        switch current.status {
        case .completed: return DesignTokens.successText
        case .failed: return DesignTokens.danger
        case .cancelled, .stale, .other:
            return DesignTokens.secondaryText
        default:
            return DesignTokens.highlightWhite
        }
    }

    private var statusTint: Color {
        switch current.status {
        case .completed: return DesignTokens.successText
        case .failed: return DesignTokens.danger
        case .running, .queued, .blockedApproval: return DesignTokens.accent
        case .cancelled, .stale, .other: return DesignTokens.secondaryText
        }
    }

    private func museStepIcon(phase: LedgerStepPhase) -> some View {
        stepIcon(phase)
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(DesignTokens.secondaryText)
    }

}
