import Foundation
import OneDayCore

/// The hub, chat header and server details read the same socket handshake.
extension AppState {
    var currentChatConnection: AgentHubStore.ChatConnection {
        let sync = gatewaySync
        return .resolve(
            signedIn: phase == .connected && config != nil,
            demo: isDemo, socketOpen: sync.isConnected, ready: sync.isReady,
            sendUnsupported: sync.sendUnsupported, authIssue: gatewayAuthIssue != nil,
            previouslyReady: gatewayReadyEpoch > 0 && !sync.resumingAfterPause, dialFailed: sync.lastError != nil,
            probe: connectionStatus.phase, networkUp: sync.networkUp
        )
    }

    var gatewayRecovery: GatewayRecovery {
        guard phase == .connected, config != nil, !isDemo else { return .none }
        return .resolve(
            connection: currentChatConnection, networkUp: gatewaySync.networkUp,
            authIssue: gatewayAuthIssue, retryAt: gatewaySync.nextRetryAt
        )
    }

    /// 中枢与服务器详情始终显示实际连接状态。聊天只延迟普通重试，明确故障立即呈现。
    var chatGatewayRecovery: GatewayRecovery {
        gatewayRecovery.forChat(retryNoticeDue: gatewaySync.retryNoticeDue)
    }

    func retryChatConnection() {
        guard case .retrying = gatewayRecovery else { return }
        startGatewaySyncIfNeeded()
        gatewaySync.reconnectNow(forced: true)
    }
}

enum GatewayRecovery: Equatable {
    case none
    case offline
    case signIn
    case unsupported
    case retrying(Date?)

    static func resolve(
        connection: AgentHubStore.ChatConnection, networkUp: Bool,
        authIssue: PasswordAuthority.IssueKind?, retryAt: Date?
    ) -> Self {
        guard networkUp else { return .offline }
        if authIssue == .adminSessionExpired { return .signIn }
        switch connection {
        case .unavailable: return .unsupported
        case .disconnected, .reconnecting: return .retrying(retryAt)
        case .demo, .connected, .connecting: return .none
        }
    }

    func forChat(retryNoticeDue: Bool) -> Self {
        if case .retrying = self, !retryNoticeDue { return .none }
        return self
    }

    var shouldShowBanner: Bool { self != .none }

    func retrySeconds(at now: Date) -> Int {
        guard case .retrying(let due?) = self else { return 0 }
        return max(0, Int(ceil(due.timeIntervalSince(now))))
    }
}

/// 演示卡片裁决后的短暂提示。
struct ApprovalResolvedLine: Identifiable, Equatable {
    enum Outcome: Equatable {
        case approved
        case rejected
        /// 经「总是允许」裁掉（规则已建成并落账）
        case approvedAlways
        /// 被既有规则自动放行
        case ruleApproved

        var label: String {
            switch self {
            case .approved: return L10n.string("已批准")
            case .rejected: return L10n.string("已驳回")
            case .approvedAlways: return L10n.string("已批准 · 已记住这一类")
            case .ruleApproved: return L10n.string("已按规则放行")
            }
        }

        var isPositive: Bool { self != .rejected }
    }

    let id: String
    let summary: String
    let outcome: Outcome
    let at: Date
}

@MainActor
@Observable
final class AgentHubStore {
    private let appState: AppState
    /// 仅演示和测试持有本地审批源，真实账号使用 AppState.hubLiveToolApprovals。
    private let gateClient: WriteGateClientProtocol?
    var hasLocalApprovalSource: Bool { gateClient != nil }
    var onApprovalChanged: (() -> Void)?

    init(
        appState: AppState, gateClient: WriteGateClientProtocol? = nil,
        onApprovalChanged: (() -> Void)? = nil
    ) {
        self.appState = appState
        self.gateClient = gateClient
        self.approvalState = gateClient == nil ? .ready([]) : .loading
        self.onApprovalChanged = onApprovalChanged
    }

    // MARK: - 页头

    /// 打开时冻结的 profile 名（请求键与页头名同源）
    private(set) var frozenProfileName: String?
    private var profileOwner: UUID?
    private(set) var headerLoaded = false
    /// /api/status 只供服务管理详情使用。消息平台守护进程的状态不能代表聊天连接。
    private(set) var serverStatus: ServerStatus?

    /// 身份名（0.6.1，用户真机点名）：soul 里取得到的
    /// 身份名（初始加载时顺带拉一次 soul 解析，见
    /// loadInitial）；旧口径拿档案名翻译（default→
    /// 「默认档案」）当大标题是实体错位——档案是配置
    /// 实体、不是智能体身份，「默认档案」退出标题位
    private(set) var identityName: String?

    /// 页头大名：全局身份名（AppState 名字缓存，服
    /// 务端单真值的本机副本，§253）→ 本店 soul 解析
    /// → 回落 Hermes；与抽屉/胶囊同源同值。旧本机
    /// 档案覆盖层（0.36.22）已随 C-2 收敛退役
    var displayName: String {
        appState.identityName
            ?? identityName
            ?? AgentName.fallback
    }

    /// 以当前账号的对话握手为准。HTTP 探活成功只能说明服务可达。
    enum ChatConnection: String {
        case connecting = "连接中"
        case reconnecting = "重连中"
        case disconnected = "已断开"
        case connected = "已连接"
        case unavailable = "暂不可用"
        case demo = "演示模式"

        static func resolve(
            signedIn: Bool, demo: Bool, socketOpen: Bool, ready: Bool,
            sendUnsupported: Bool, authIssue: Bool, previouslyReady: Bool,
            dialFailed: Bool, probe: ConnectionPhase, networkUp: Bool = true
        ) -> Self {
            guard signedIn else { return .disconnected }
            if demo { return .demo }
            guard networkUp else { return .disconnected }
            if sendUnsupported { return .unavailable }
            if socketOpen && ready { return .connected }
            if authIssue || (!socketOpen && probe == .offline) { return .disconnected }
            if previouslyReady || dialFailed || probe == .retrying { return .reconnecting }
            return .connecting
        }
    }

    var chatConnection: ChatConnection {
        appState.currentChatConnection
    }

    var needsApproval: Bool {
        !appState.hubLiveToolApprovals.isEmpty || hasPendingApprovals
    }

    // 注：旧 shareText（分享摘要，含当前模型）已随
    // §227 删除——分享面 0.36.22 起换名片图、该属性无
    // 调用方，且它是第三个按 SideChatStore 副本独立
    // 取键读模型账的点，留着有朝一日被误接即复活账
    // 本分叉（见 DESIGN §227 第 4 条）

    // 活动段拼装与定时段取数已退役（台账 198 收敛
    // C1＋普查 R4/D2）：旧「活动」拼装流（sessions＋
    // logs＋cronRuns 汇编 HubActivity）全仓零消费者、
    // 每次开枢纽白拉三路，已整段删除（Core 汇编器同
    // 删）；定时数据归共享 CronStore 单源，本店不再
    // 私拉一份。工作台账由 LedgerStore 自持、与此无关

    // MARK: - 身份段

    private(set) var soulDocument: ProfileSoulDocument?
    private(set) var soulSections: SoulSections?
    private(set) var identityFailed = false
    private(set) var identityLoading = false
    private(set) var memoryStatus: MemoryStatus?

    // MARK: - 审核段

    private(set) var approvalState: ApprovalSectionState
    /// 正在裁决的卡 id（只禁用当前卡，数据设计 §5.4）
    private(set) var decidingIDs: Set<String> = []
    /// 卡内行内提示（409 变化提示/裁决失败人话）
    private(set) var cardNotes: [String: String] = [:]
    /// 已决历史（P10）：与待批同轮 best-effort 拉取——
    /// 拉不到保持上次值（首拉为空），不拖累待批呈现
    private(set) var decisionHistory: [WriteGateDecisionRecord] = []
    private(set) var activityGroups: [WriteGateActivityGroup]?
    /// 演示中已添加的自动允许规则。
    private(set) var approvalRules: [WriteGateRule] = []
    private(set) var rulesLoaded = false
    /// 规则面行内提示（撤销失败等人话）
    private(set) var rulesNote: String?
    /// 正在撤销的规则 id（只禁用当前行）
    private(set) var revokingRuleIDs: Set<String> = []
    /// 就地卡裁决结果行：裁决后原地短暂提示 3 秒即自动消散，
    /// 不再长期占用输入框上方空间
    private(set) var resolvedLines: [ApprovalResolvedLine] = []
    @ObservationIgnored private var resolvedLineDismissTasks: [String: Task<Void, Never>] = [:]
    /// 经「总是允许」路径批准中的记录 id（裁决落定后
    /// 据此把结果行标成 approvedAlways，decide 成功分
    /// 支消费后即除名）
    private var alwaysApproveMarks: Set<String> = []
    /// 裁决墓碑保护（2026-11-26 闪退修复）：记录 id →
    /// (裁决时刻, 连续未见轮数)——轮询刷新时过滤保护窗口
    /// 内的记录，防滞后快照把已决记录带回 approvalState
    private var recentDecisionTombstones: [String: (decidedAt: Date, missCount: Int)] = [:]
    /// 墓碑时钟提供者（测试注入点）：默认取当前时间，测试可注入固定/可控时钟
    var nowProvider: () -> Date = Date.init

    /// 「总是允许」一次点按后的轻量撤销通知（5 秒自动收起）
    struct AlwaysAllowToast: Identifiable, Equatable {
        let id = UUID()
        let rule: WriteGateRule
        let scopeLabel: String
    }
    private(set) var alwaysAllowToast: AlwaysAllowToast?
    private var alwaysAllowToastTask: Task<Void, Never>?

    /// 是否存在未决待审批记录（聊天页拦截发送用）
    var hasPendingApprovals: Bool {
        if case .ready(let records) = approvalState {
            return !records.isEmpty
        }
        return false
    }

    // MARK: - 授权账本（§434 审核格；能力 #12 活证）

    // 浏览器段已于 0.9.0 迁出本 Store：状态改读盒桥，
    // 由 BrowserFaceView 自持 BoxBridgeStore（见
    // HubBrowserSection），本 Store 不再留错位源状态。

    // MARK: - 初始加载（页头）

    private var didLoadInitial = false
    private var didRecheckProfile = false

/// §416 新鲜度普查豁免：段内懒载单拉＋裁决 force 回读，会话级口径（判定表见 DESIGN §416）
    /// 页头初始加载（台账 198 收敛 C1 瘦身后）：只剩
    /// profile 冻结＋网关状态＋身份名解析三件——旧版
    /// 顺带拉的 serverSessions 100 条只喂已退役的活
    /// 动拼装流（零消费者），整段删除、不再白拉
    func loadInitial() async {
        guard !didLoadInitial else { return }
        didLoadInitial = true

        // 冻结 profile：首次请求前捕获
        if frozenProfileName == nil {
            let owner = appState.accountGeneration
            frozenProfileName = try? await appState.dashboardProfileName()
            guard owner == appState.accountGeneration else { return }
            profileOwner = owner
        }
        serverStatus = try? await appState.performAdmin { client, config in
            try await client.status(config: config)
        }
        headerLoaded = true
        // 身份段仍拉档案 soul（人设正文／编辑原稿）。
        // 页头与编辑器均使用当前 Hermes 档案。
        await loadIdentityIfNeeded()
        await appState.refreshIdentityName(force: true)
        identityName = appState.identityName
            ?? AgentName.resolve(soulContent: soulDocument?.content)
        await recheckProfileOnce()
    }

    /// 露脸面刷新后同步页头名；若档案 soul 解析名已
    /// 与全局缓存不一致，丢弃本店 soul 快照，下次进
    /// 身份段按新内容重拉（避免 bio 仍挂旧「我是大宝」）
    func syncIdentityNameFromAppState() {
        identityName = appState.identityName ?? identityName
        guard let cached = appState.identityName,
              let content = soulDocument?.content
        else { return }
        let fromSoul = AgentName.resolve(soulContent: content)
        if fromSoul != cached {
            soulDocument = nil
            soulSections = nil
        }
    }

    /// 网关状态回读（台账 198 收敛 C4）：状态页身份头
    /// 改读本店快照后，其出现/下拉刷新经此触发回读
    /// ——取数仍只在本店一处、消费方不自拉；失败保留
    /// 旧快照（与 loadInitial 的 try? 口径一致，不拿
    /// 一次失败冒充离线）
    func refreshServerStatus() async {
        if let loaded = try? await appState.performAdmin({ client, config in
            try await client.status(config: config)
        }) {
            serverStatus = loaded
        }
    }

    /// profile 一致性复查（数据设计原则 4）：加载完成后
    /// active 已变 → 整页快照作废重拉一次
    private func recheckProfileOnce() async {
        guard !didRecheckProfile, let frozen = frozenProfileName else { return }
        didRecheckProfile = true
        let current = try? await appState.dashboardProfileName()
        guard profileOwner == appState.accountGeneration, let current, current != frozen else { return }
        frozenProfileName = current
        soulDocument = nil
        soulSections = nil
        didLoadInitial = false
        await loadInitial()
    }

    // MARK: - 身份段（懒加载）

    func loadIdentityIfNeeded() async {
        guard soulDocument == nil, !identityLoading else { return }
        identityLoading = true
        defer { identityLoading = false }
        identityFailed = false
        if frozenProfileName == nil {
            let owner = appState.accountGeneration
            frozenProfileName = try? await appState.dashboardProfileName()
            guard owner == appState.accountGeneration else { return }
            profileOwner = owner
        }
        guard let name = frozenProfileName else {
            identityFailed = true
            identityLoading = false
            return
        }
        do {
            let document = try await appState.performAdmin { client, config in
                try await client.profileSoul(config: config, name: name)
            }
            // 返回后复查捕获名：profile 已切换则丢弃结果
            // （数据设计 §2.7），下次进段以新名重拉
            if profileOwner != appState.accountGeneration || frozenProfileName != name
                || (document.profileName != nil && document.profileName != name) {
                identityLoading = false
                return
            }
            soulDocument = document
            soulSections = SoulSectionParser.parse(document.content)
        } catch {
            identityFailed = true
        }
        memoryStatus = try? await appState.performAdmin { client, config in
            try await client.memoryStatus(config: config)
        }
        identityLoading = false
    }

    // MARK: - 身份段·soul 保存（§155 HUB-1，规格 §2.7 环 3–5）

    /// 保存结果：只有 confirmed 才许编辑面报「已保存」
    enum SoulSaveOutcome: Equatable {
        /// 已写入且重新取回比对一致
        case confirmed
        /// 写入或取回失败、或取回内容对不上：没确认存
        /// 好，草稿由编辑面保留
        case unconfirmed
        /// 编辑期间档案已被切换：冻结名与当前在用名不
        /// 一致，已拦下未写（不把这份人设写到别份头上）
        case profileChanged
        /// 身份数据还没读到（无冻结名/无原文），不许存
        case notReady
    }

    private(set) var soulSaving = false

    /// 保存 soul 全文：保存前先复核在用档案名（环 5）
    /// → 写入（环 3，本包是 updateProfileSoul 的第一个
    /// 调用点）→ 立即重新取回比对（环 4，Core
    /// SoulSaveVerification 口径）；确认后才更新本店呈
    /// 现并让 AppState 重解析显示名
    func saveSoul(content: String) async -> SoulSaveOutcome {
        guard let name = frozenProfileName, soulDocument != nil else {
            return .notReady
        }
        guard !soulSaving else { return .unconfirmed }
        soulSaving = true
        defer { soulSaving = false }

        let current = try? await appState.dashboardProfileName()
        // 在用名取不到＝无法复核，保守不写；取到但与冻
        // 结名不一致＝档案已切换，拦下不写
        guard let current else { return .unconfirmed }
        guard current == name, profileOwner == appState.accountGeneration,
              frozenProfileName == name else { return .profileChanged }

        do {
            try await appState.performAdmin { client, config in
                try await client.updateProfileSoul(
                    config: config, name: name, content: content
                )
            }
            let fetched = try await appState.performAdmin { client, config in
                try await client.profileSoul(config: config, name: name)
            }
            guard profileOwner == appState.accountGeneration,
                  (try? await appState.dashboardProfileName()) == name,
                  profileOwner == appState.accountGeneration else { return .unconfirmed }
            if let fetchedName = fetched.profileName, fetchedName != name {
                return .unconfirmed
            }
            guard SoulSaveVerification.isConfirmed(
                submitted: content, fetched: fetched.content
            ) else { return .unconfirmed }
            soulDocument = fetched
            soulSections = SoulSectionParser.parse(fetched.content)
            identityName = AgentName.resolve(soulContent: fetched.content)
            appState.reresolveIdentityName(soulContent: fetched.content)
            return .confirmed
        } catch {
            return .unconfirmed
        }
    }

    // MARK: - 审核段（懒加载＋裁决）

    /// 墓碑过滤共用逻辑：过滤保护窗口内的记录，更新墓碑状态
    /// - Parameter records: 待过滤的原始记录列表
    /// - Returns: 过滤后的记录列表
    private func applyTombstoneFilter(to records: [WriteGateRecord]) -> [WriteGateRecord] {
        let now = nowProvider()
        let filtered = records.filter { record in
            guard let tombstone = recentDecisionTombstones[record.id] else {
                return true  // 无墓碑，正常通过
            }
            let elapsed = now.timeIntervalSince(tombstone.decidedAt)
            // 超时 60 秒：解除墓碑，记录通过
            if elapsed > 60.0 {
                recentDecisionTombstones.removeValue(forKey: record.id)
                return true
            }
            // 本轮又出现：重置未见计数（桥侧数据未一致）
            recentDecisionTombstones[record.id] = (tombstone.decidedAt, 0)
            return false  // 保护窗口内，过滤掉
        }

        // 更新墓碑：本轮未出现的记录增加未见计数
        let currentIDs = Set(records.map(\.id))
        for (id, tombstone) in recentDecisionTombstones {
            if !currentIDs.contains(id) {
                let newMissCount = tombstone.missCount + 1
                let elapsed = now.timeIntervalSince(tombstone.decidedAt)
                // 连续两次不含或超时 60 秒：解除墓碑
                if newMissCount >= 2 || elapsed > 60.0 {
                    recentDecisionTombstones.removeValue(forKey: id)
                } else {
                    recentDecisionTombstones[id] = (tombstone.decidedAt, newMissCount)
                }
            }
        }

        return filtered
    }

    func loadApproval(force: Bool = false) async {
        guard let gateClient, force || approvalState == .loading else { return }
        let hadReadyPending: Bool = {
            if case .ready = approvalState { return true }
            return false
        }()
        let pendingBeforeLoad = currentPendingRecords()
        approvalState = .loading
        guard let config = appState.config else {
            approvalState = .bridgeUnavailable
            return
        }
        let status: WriteGateStatus
        do {
            status = try await gateClient.gateStatus(config: config)
        } catch let error as WriteGateError {
            approvalState = mapGateError(error)
            return
        } catch {
            approvalState = .failed(L10n.string("审批状态没读出来，可能是网络或服务暂时没响应"))
            return
        }
        guard status.supported else {
            approvalState = .bridgeUnavailable
            return
        }
        guard status.anyGateEnabled else {
            approvalState = .gateDisabled
            return
        }
        let previousPending = pendingBeforeLoad
        do {
            let list = try await gateClient.pendingList(config: config)
            let filtered = applyTombstoneFilter(to: list.records)
            approvalState = .ready(filtered)
            await notifyNewPendingApprovals(
                previous: previousPending, current: filtered,
                alert: hadReadyPending
            )
        } catch let error as WriteGateError {
            approvalState = mapGateError(error)
            return
        } catch {
            approvalState = .failed(L10n.string("待批列表没读出来，可能是网络或服务暂时没响应"))
            return
        }
        await refreshDecisionHistory()
        // 结果行对账（0.36.21）：上一轮还在待批、本轮
        // 已消失且已决账本里查得到的记录，补一行结果
        // ——覆盖「卡已显示、又被规则自动放行」的生命
        // 周期，卡不许无声蒸发
        reconcileResolvedLines(
            previous: previousPending, current: currentPendingRecords()
        )
        await refreshActivityGroups()
        await loadRules()
        await refreshAnchorDecisionsIfStale()
        notifyAnchorDataRefreshed()
    }

    /// 刷新失败时保留既有演示记录。
    private func refreshDecisionHistory() async {
        guard let gateClient, let config = appState.config else { return }
        if let history = try? await gateClient.decisions(
            config: config, limit: 50
        ) {
            decisionHistory = history
        }
    }

    /// 分组动态刷新：best-effort，失败或未分组置 nil 保持回落
    private func refreshActivityGroups() async {
        guard let gateClient, let config = appState.config else { return }
        if let resp = try? await gateClient.activity(config: config, limit: 50),
           resp.grouped {
            activityGroups = resp.groups
        } else {
            activityGroups = nil
        }
    }

    // MARK: - 审批锚点（§165，规格 §4.2/§4.3）

    /// 锚点物化回调：App 层（ChatView）注入——store 自
    /// 身不碰 SwiftData（与 onApprovalChanged 同分工）；
    /// 每次审批数据刷新成功后触发，物化方读本 store 的
    /// pending/decisions 现态落锚定条目并回写下方两份
    /// 派生状态。未注入（枢纽独立呈现等）时锚点机制整
    /// 体静默，行为与 §165 之前逐字一致
    var onAnchorDataRefreshed: (() -> Void)?

    /// 全 App 已落锚的记录 id 集（物化方回写）：流末
    /// 尾区据此排除已锚记录（单源呈现），锚定行据此
    /// 不再依赖本地逐线程扫描
    var anchoredRecordIDs: Set<String> = []
    /// 已落锚记录的连续缺席轮数（物化方回写，键＝锚
    /// 定键）：记录在 pending 与 decisions 两处皆无的
    /// 刷新轮数——满两轮锚定行才转「已失效」（Core
    /// ApprovalAnchor.isStale），一轮缺席不判死
    var anchorMissCounts: [String: Int] = [:]
    /// 锚点回溯专用已决集（大 limit 拉取、低频刷新）：
    /// 日常 decisionHistory 只取最近 50 条，30 天回溯
    /// 窗内的带锚记录可能在窗口外——本集只作已决全
    /// 集的宽窗输入（见 decidedRecords），不再被消费
    /// 方直接读取
    private(set) var anchorDecisions: [WriteGateDecisionRecord]?

    /// 已决记录全集（§259 单源合成，全 App 唯一查账
    /// 面）：近窗（decisionHistory）∪ 回溯宽窗
    /// （anchorDecisions），合成规则在 Core
    /// DecisionRecordHistory 一处。此前同一本账在三
    /// 处消费点各自现拼（通知落点、台账详情两处
    /// View 层＋本类 anchorRowState），自此凡查已决
    /// 记录只许读本面——两扇窗口的拉取仍归本类
    /// （refreshDecisionHistory /
    /// refreshAnchorDecisionsIfStale），合成不许外溢。
    /// 例外只一处：裁决回路内刚刷新近窗的回读确认
    /// （decide 的 recordGone 落账与结果行对账）——那
    /// 是写路径对新拉近窗的即时核对、非呈现查账
    var decidedRecords: [WriteGateDecisionRecord] {
        DecisionRecordHistory.merge(
            recent: decisionHistory, wide: anchorDecisions)
    }
    private var anchorDecisionsFetchedAt: Date?

    /// 锚定行呈现态（单源判定，逻辑在 Core
    /// ApprovalAnchor.rowState）：待批集/已决集（含回
    /// 溯宽集）命中即现态；两处皆无才看缺席计数与数
    /// 据就绪位
    func anchorRowState(
        recordID: String
    ) -> ApprovalAnchor.RowState {
        let pending: [WriteGateRecord]
        let dataReady: Bool
        if case .ready(let records) = approvalState {
            pending = records
            dataReady = true
        } else {
            pending = []
            dataReady = false
        }
        let decisions = decidedRecords
        let key = anchoredKey(forRecordID: recordID)
        return ApprovalAnchor.rowState(
            recordID: recordID, dataReady: dataReady,
            pending: pending, decisions: decisions,
            missCount: key.flatMap { anchorMissCounts[$0] } ?? 0
        )
    }

    private func anchoredKey(forRecordID id: String) -> String? {
        anchorMissCounts.keys.first { key in
            ApprovalAnchor.recordID(fromKey: key) == id
        }
    }

    /// 回溯已决集低频刷新：距上次成功拉取 <10 分钟跳
    /// 过（回溯是补历史、低频即可）；失败保持旧值
    private func refreshAnchorDecisionsIfStale() async {
        if let at = anchorDecisionsFetchedAt,
           Date().timeIntervalSince(at) < 600 {
            return
        }
        guard let gateClient, let config = appState.config else { return }
        if let wide = try? await gateClient.decisionsForAnchor(
            config: config, limit: 500
        ) {
            anchorDecisions = wide
            anchorDecisionsFetchedAt = Date()
        }
    }

    private func notifyAnchorDataRefreshed() {
        onAnchorDataRefreshed?()
    }

    private func mapGateError(_ error: WriteGateError) -> ApprovalSectionState {
        switch error {
        case .noKey, .bridgeMissing, .unauthorized, .conflict, .recordGone:
            return .bridgeUnavailable
        case .failed(let message):
            return .failed(message)
        }
    }

    /// diff 详情（点开卡片时按需拉，列表不带大正文）
    func loadDetail(
        _ record: WriteGateRecord
    ) async -> Result<WriteGateDetail, WriteGateError> {
        guard let gateClient, let config = appState.config else {
            return .failure(.recordGone)
        }
        do {
            return .success(
                try await gateClient.detail(
                    config: config, subsystem: record.subsystem, id: record.id
                )
            )
        } catch let error as WriteGateError {
            return .failure(error)
        } catch {
            return .failure(.failed(L10n.string("改动没读出来，可能是网络或服务暂时没响应")))
        }
    }

    /// 收到演示数据源确认后再移除卡片。
    func decide(_ record: WriteGateRecord, approve: Bool) async {
        guard let gateClient, record.canDecide, let config = appState.config else { return }
        guard !decidingIDs.contains(record.id) else { return }
        // 已阻止的记录只能驳回。
        if approve, record.isBlocked {
            cardNotes[record.id] = ApprovalCardCopy.reasonLine(for: record)
            return
        }
        decidingIDs.insert(record.id)
        cardNotes.removeValue(forKey: record.id)
        do {
            let response = approve
                ? try await gateClient.approve(
                    config: config, subsystem: record.subsystem, id: record.id
                )
                : try await gateClient.reject(
                    config: config, subsystem: record.subsystem, id: record.id
                )
            if response.success {
                removeRecord(record.id)
                decidingIDs.remove(record.id)
                // 裁决墓碑保护（2026-11-26）：记录裁决时刻，
                // 防轮询刷新把已决记录
                // 带回 approvalState（闪退根因）
                recentDecisionTombstones[record.id] = (nowProvider(), 0)
                // 0.36.5（联动 C 部）：记本人裁决——
                // 本条的回执通知生成后由总览状态层
                // 按 id 自动消账，不再回头占角标
                appState.noteSelfDecision(recordID: record.id)
                // 触感矩阵（0.36.2，规格 §2.3）：审批
                // 落定才响——批准＝success、驳回＝
                // warning（需注意类决定、未失败）；
                // 未生效/异常分支不响
                if approve {
                    Haptics.success()
                } else {
                    Haptics.warning()
                }
                // 决刚落账，此时刷新已决历史最准（P10）
                await refreshDecisionHistory()
                // 结果行（0.36.21）：卡原地收成一行，
                // 不凭空消失；经「总是允许」路径的标明
                // 规则已记住
                appendResolvedLine(
                    id: record.id, summary: record.headline,
                    outcome: alwaysApproveMarks.contains(record.id)
                        ? .approvedAlways
                        : (approve ? .approved : .rejected)
                )
                alwaysApproveMarks.remove(record.id)
                return
            } else {
                // §245：有结构化失败原因就直出它
                // （与记录面预检原因同一「原因上卡面」
                // 通道），替代泛化红字——旧文案让用户
                // 以为重开详情再批就能过，实为确定性
                // 失败时纯属误导（生产个案 62927061）。
                // B-05（§301）：经 Core reasonLine 单
                // 读口取行（回执 reason＋execution 阶段）
                if let reasonLine = ApprovalCardCopy.reasonLine(for: response) {
                    cardNotes[record.id] = reasonLine
                } else {
                    cardNotes[record.id] = L10n.string("裁决未生效，请重新打开改动核对后再试。")
                }
            }
        } catch let error as WriteGateError {
            switch error {
            case .recordGone:
                removeRecord(record.id)
                await refreshDecisionHistory()
                if let entry = decisionHistory.first(
                    where: { $0.id == record.id }
                ) {
                    appendResolvedLine(
                        id: entry.id, summary: entry.headline,
                        outcome: entry.isRuleApproved
                            ? .ruleApproved
                            : (entry.isApproved ? .approved : .rejected)
                    )
                }
                alwaysApproveMarks.remove(record.id)
            case .conflict:
                cardNotes[record.id] = L10n.string("这条写入的内容已变化，已按最新状态刷新，请重新核对。")
                decidingIDs.remove(record.id)
                await loadApproval(force: true)
                return
            case .failed(let message):
                cardNotes[record.id] = message
            case .noKey, .bridgeMissing, .unauthorized:
                cardNotes[record.id] = L10n.string("裁决发送失败，记录仍在待批中。")
            }
        } catch {
            cardNotes[record.id] = L10n.string("裁决发送失败，记录仍在待批中。")
        }
        decidingIDs.remove(record.id)
    }

    private func removeRecord(_ id: String) {
        if case .ready(var records) = approvalState {
            records.removeAll { $0.id == id }
            approvalState = .ready(records)
        }
        onApprovalChanged?()
    }

    // MARK: - 「总是允许」与规则（0.36.21，规格 §4）

    /// 本地示例先建规则，再批准。建规则失败时保留待批卡。
    func decideAlways(_ record: WriteGateRecord) async {
        guard let gateClient, record.canDecide, let config = appState.config else { return }
        guard !decidingIDs.contains(record.id) else { return }
        // 防呆守卫（§245）：「总是允许」＝立即批准＋
        // 立规则，批不了的死单两步都无意义——不建规
        // 则、不批准，只留原因（与 decide 同口径、
        // 同一 reasonLine 单读口，§301）
        if record.isBlocked {
            cardNotes[record.id] = ApprovalCardCopy.reasonLine(for: record)
            return
        }
        decidingIDs.insert(record.id)
        cardNotes.removeValue(forKey: record.id)
        let createdRule: WriteGateRule
        do {
            createdRule = try await gateClient.createRule(
                config: config, subsystem: record.subsystem,
                origin: record.origin
            )
        } catch {
            cardNotes[record.id] = L10n.string(
                "「总是允许」没能记住（规则建立失败），这条仍在待批中。"
            )
            decidingIDs.remove(record.id)
            return
        }
        await loadRules()
        alwaysApproveMarks.insert(record.id)
        decidingIDs.remove(record.id)
        await decide(record, approve: true)
        showAlwaysAllowToast(
            rule: createdRule,
            scopeLabel: ApprovalCardCopy.alwaysAllowScope(for: record)
        )
    }

    private func showAlwaysAllowToast(
        rule: WriteGateRule, scopeLabel: String
    ) {
        alwaysAllowToastTask?.cancel()
        let toast = AlwaysAllowToast(rule: rule, scopeLabel: scopeLabel)
        alwaysAllowToast = toast
        alwaysAllowToastTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            if alwaysAllowToast?.id == toast.id {
                alwaysAllowToast = nil
            }
        }
    }

    func dismissAlwaysAllowToast() {
        alwaysAllowToastTask?.cancel()
        alwaysAllowToastTask = nil
        alwaysAllowToast = nil
    }

    func undoAlwaysAllowToast() async {
        guard let toast = alwaysAllowToast else { return }
        dismissAlwaysAllowToast()
        await revokeRule(toast.rule)
    }

    /// 规则列表刷新：best-effort，失败保持旧值（与已
    /// 决历史同口径），rulesLoaded 只在成功后置真
    func loadRules() async {
        guard let gateClient, let config = appState.config else { return }
        if let rules = try? await gateClient.rules(config: config) {
            approvalRules = rules
            rulesLoaded = true
        }
    }

    /// 撤销一条规则（枢纽规则管理区）：成功即从镜像
    /// 移除；失败保留并留人话提示，随后刷新演示记录
    /// 对账（404「已不存在」时重拉会自然消失）
    func revokeRule(_ rule: WriteGateRule) async {
        guard let gateClient, let config = appState.config else { return }
        guard !revokingRuleIDs.contains(rule.id) else { return }
        revokingRuleIDs.insert(rule.id)
        rulesNote = nil
        do {
            try await gateClient.deleteRule(config: config, id: rule.id)
            approvalRules.removeAll { $0.id == rule.id }
        } catch let error as WriteGateError {
            if case .failed(let message) = error {
                rulesNote = message
            } else {
                rulesNote = L10n.string("撤销没能生效，请稍后再试。")
            }
            await loadRules()
        } catch {
            rulesNote = L10n.string("撤销没能生效，请稍后再试。")
        }
        revokingRuleIDs.remove(rule.id)
    }

    /// 新待批进系统通知：与站内分级提醒同一规划器
    /// （去重/分类开关/授权门全复用）。首次加载只
    /// 登记基线不补发积压（alert=false 时条目以
    /// 已读形态登记），后续新增才即时打断。
    private func notifyNewPendingApprovals(
        previous: [WriteGateRecord],
        current: [WriteGateRecord],
        alert: Bool
    ) async {
        let previousIDs = Set(previous.map(\.id))
        let fresh = current.filter { !previousIDs.contains($0.id) }
        let items: [OverviewNotification]
        if alert {
            items = fresh.map { record in
                OverviewNotification(
                    id: "approval:\(record.id)",
                    kind: "approval_pending",
                    title: L10n.string("有事等你批准"),
                    body: ApprovalHeadline.title(
                        subsystem: record.subsystem,
                        op: record.op ?? record.action,
                        targetName: record.targetName,
                        opCount: record.opCount,
                        opKinds: record.opKinds,
                        memTarget: record.memTarget,
                        contentPreview: record.contentPreview
                    ),
                    createdAt: SharedFormatterPool.shared
                        .formatISO8601(),
                    read: false,
                    refId: record.id
                )
            }
        } else {
            items = current.map { record in
                OverviewNotification(
                    id: "approval:\(record.id)",
                    kind: "approval_pending",
                    title: L10n.string("有事等你批准"),
                    body: "",
                    createdAt: SharedFormatterPool.shared
                        .formatISO8601(),
                    read: true,
                    refId: record.id
                )
            }
        }
        guard !items.isEmpty else { return }
        await NotificationTierAlerter.consume(
            items: items,
            scope: ServerStorageScope.shared.activeHash
        )
    }

    // MARK: - 聊天侧刷新与结果行对账（0.36.21）

    /// 聊天侧静默刷新（就地卡的触发点调用）：已在
    /// ready 态时不打回 loading（卡面不闪），整段 best-
    /// effort——失败保留现态，聊天里不闹；从未成功加
    /// 载过则走完整 loadApproval 把状态立起来（状态异
    /// 常由枢纽如实呈现，就地卡仅 ready 时渲染）
    func refreshApprovalForChat() async {
        guard let gateClient else { return }
        guard case .ready = approvalState else {
            await loadApproval(force: true)
            return
        }
        guard let config = appState.config,
              let status = try? await gateClient.gateStatus(config: config),
              status.supported, status.anyGateEnabled,
              let list = try? await gateClient.pendingList(config: config)
        else { return }
        let previous = currentPendingRecords()
        await refreshDecisionHistory()

        // 裁决墓碑保护（2026-11-26 闪退修复）：过滤保护窗口
        // 内的记录——连续两次轮询不含该记录或超时 60 秒才解除
        let filtered = applyTombstoneFilter(to: list.records)

        approvalState = .ready(filtered)
        await notifyNewPendingApprovals(
            previous: previous, current: filtered, alert: true
        )
        reconcileResolvedLines(previous: previous, current: filtered)
        await refreshActivityGroups()
        await loadRules()
        await refreshAnchorDecisionsIfStale()
        notifyAnchorDataRefreshed()
    }

    private func currentPendingRecords() -> [WriteGateRecord] {
        if case .ready(let records) = approvalState { return records }
        return []
    }

    /// 结果行对账：上一轮待批、本轮消失、且已决账本
    /// 里有据的记录补一行（via_rule→已按规则放行）
    private func reconcileResolvedLines(
        previous: [WriteGateRecord], current: [WriteGateRecord]
    ) {
        guard !previous.isEmpty else { return }
        let currentIDs = Set(current.map(\.id))
        for record in previous where !currentIDs.contains(record.id) {
            guard let entry = decisionHistory.first(
                where: { $0.id == record.id }
            ) else { continue }
            appendResolvedLine(
                id: entry.id, summary: entry.headline,
                outcome: entry.isRuleApproved
                    ? .ruleApproved
                    : (entry.isApproved ? .approved : .rejected)
            )
        }
    }

    private func appendResolvedLine(
        id: String, summary: String,
        outcome: ApprovalResolvedLine.Outcome
    ) {
        guard !resolvedLines.contains(where: { $0.id == id }) else { return }
        resolvedLines.append(
            ApprovalResolvedLine(
                id: id, summary: summary, outcome: outcome, at: Date()
            )
        )
        if resolvedLines.count > 20 {
            resolvedLines.removeFirst(resolvedLines.count - 20)
        }
        resolvedLineDismissTasks[id]?.cancel()
        resolvedLineDismissTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.resolvedLines.removeAll { $0.id == id }
            self?.resolvedLineDismissTasks.removeValue(forKey: id)
        }
    }

}
