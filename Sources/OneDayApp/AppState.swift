import Foundation
import CryptoKit
import OneDayCore
import SwiftUI

/// 连通性和 Dashboard 会话分别检测。
enum ProbeStep: Int, CaseIterable {
    case health
    case login

    var label: String {
        switch self {
        case .health: return L10n.string("健康检查")
        case .login: return L10n.string("验证登录")
        }
    }
}

/// AppState 弱引用转手盒（0.36.20）：供 @Sendable 回
/// 调（URLSession 队列/monitor 队列触发）安全持有
/// AppState——盒本身 @unchecked Sendable、只持 weak
/// 引用，回调经盒取值后以 `Task { @MainActor in }`
/// 显式跳回主隔离，不让 @Sendable 闭包直接捕获主隔
/// 离类实例
final class WeakAppStateBox: @unchecked Sendable {
    weak var value: AppState?

    init(_ value: AppState) {
        self.value = value
    }
}

/// （§210：FeedDiscussSeed 已随种子机制退役——待发
/// 引用改挂 AppState.pendingQuotes.feedQuotesByThread 按线
/// 程寻址，见该字段注与定因报告）

/// 连接状态单点：持有当前服务器配置与客户端，负责
/// 启动恢复、三步探活、凭据存取、会话过期自动重登、断开连接。
/// 凭据只经 Keychain 进出，本类不落任何明文副本到磁盘。
@MainActor
@Observable
final class AppState {
    enum Phase {
        case needsConnection
        case connected
        /// Keychain 读不到（锁屏未首次解锁等，抄 HQ
        /// unavailable 档）：不当登出、不进登录页，
        /// 回前台重读恢复。
        case keychainUnavailable
    }

    private(set) var phase: Phase = .needsConnection
    private(set) var config: ServerConfig?
    /// 认证失效提示（密码变更 / 会话吊销全局熔断时写入，ConnectView 登录页展示）
    var authExpiredNotice: String?
    /// 对话网关鉴权异常常驻提示（控制面通、但对话面 401 且自动换票失败时置位，
    /// 由 ChatView 顶部常驻修复条呈现，绝不 5 秒自消掩盖故障）
    private(set) var gatewayAuthIssue: PasswordAuthority.IssueKind?
    /// 当前 Bearer 凭据的内存镜像。聊天由 Dashboard 会话签发 WebSocket 票据。
    private(set) var sessionAPIKey: String?
    /// 会话期面板密码（与 sessionAPIKey 同口径，供静默换票；不进日志）
    private(set) var sessionPassword: String?
    /// Dashboard 密码会话的访问令牌与刷新令牌。仅返回 Cookie 的部署可为空。
    private(set) var passwordSession: PasswordSessionTokens?
    /// 刚验证成功后的宽限期：禁止后台 401 误触发软登出清空刚写入的凭据
    private var credentialsGraceUntil: Date?
    /// 凭据恢复代次（登录成功 / 更新密钥 / 401 自动换票成功时递增，
    /// ChatView 监听后自动排空发件箱，让之前卡在灰色时钟的消息立即发出）
    private(set) var credentialsRecoveredEpoch = 0
    /// 上一次成功连接的服务器规范地址（用于判定跨服务器切换与同服重登）
    private(set) var lastConnectedBaseURL: String? =
        UserDefaults.standard.string(forKey: "oneday.lastConnectedBaseURL")
    /// 上一次登录的面板账号。地址和账号不是秘密，退出或钥匙串读失败后仍回填；
    /// 密码只放钥匙串，不进这里，也不回填到输入框。
    private(set) var lastDashboardUsername: String? =
        UserDefaults.standard.string(forKey: "oneday.lastDashboardUsername")
    private(set) var chatAccountID: String?
    private var accountDefaults: UserDefaults?
    private(set) var accountGeneration = UUID()
    static let legacyChatOwnerKey = "oneday.chat.legacyOwner.v1"

    /// 管理面 401 静默重登单飞任务，避免并发请求同时触发多次登录与重复登出
    private var silentReloginTask: Task<SilentReloginOutcome, Never>?
    /// 登录态单飞静默恢复任务（密码会话 refresh / 已存密码重登）
    private var silentGatewayKeyRefreshTask: Task<String?, Never>?
    /// WS 票据单飞（单连接复用防风暴）：并发拨号/
    /// 子系统共用同一记铸票，不各铸各的。
    private var gatewayTicketTask: Task<String, Error>?
    /// refresh 失败休息阶梯（抄 HQ refreshRest
    /// 5/15/30/60）：防重复刷 RT 把会话刷死。
    private var refreshFailureCount = 0
    private var refreshRestUntil: Date?
    /// gateway publish 代次：onReady 接线递增，
    /// ChatView 观察后踢发件箱泵（恢复信号不断）。
    private(set) var gatewayReadyEpoch = 0
    /// 快照回读义务（内核4期水位真回放）：补帧截断/
    /// 快照要求时水位按服务端 latest 重置，内容义务
    /// 不许随信号丢弃——会话 id 入账，ChatView 消费
    /// 后标未同步并排历史回补，回补拉齐才清义务
    private(set) var pendingSnapshotSessionIDs: Set<String> = []
    private(set) var gatewaySnapshotEpoch = 0

    func noteGatewaySnapshotNeeded(sessionID: String) {
        pendingSnapshotSessionIDs.insert(sessionID)
        gatewaySnapshotEpoch += 1
        noteGatewaySyncChanged()
    }

    func finishSnapshot(sessionID: String, ticket: UUID) {
        if gatewaySync.snapshotPersisted(sessionID, ticket: ticket) {
            pendingSnapshotSessionIDs.remove(sessionID)
        }
    }

    private enum SilentReloginOutcome {
        case succeeded
        case authRejected
        case transientError(Error)
    }

    /// 连接状态快照（总表 156，DESIGN §394）：阶段＋尝
    /// 试次数＋人话原因的单源持有点——OverviewBridge-
    /// Store 探活链唯一喂入、自检面等呈现层只读；判定
    /// 口径在 Core ConnectionStatus
    var connectionStatus = ConnectionStatus()
    /// 当前工具活动短语（§449.9）：聊天运行驱动在工
    /// 具开始/结束事件处单点写入（Core ToolCardClas-
    /// sifier.activityPhrase 派生），聊天页头身份胶囊
    /// 第二行与中枢状态行同读此值——两面同源同口径；
    /// 无工具在飞恒 nil，两面各自回落既有状态口径
    var liveActivityPhrase: String? {
        didSet { liveToolCategory = nil }
    }
    private(set) var liveToolCategory: ToolCardCategory?

    func showLiveTool(_ phrase: String, category: ToolCardCategory) {
        liveActivityPhrase = phrase
        liveToolCategory = category
    }
    /// 本机近期已决工具审批（中枢「近期已决」回落）：
    /// 服务端投影缺席时仍能翻到刚刚批过的几条
    private(set) var hubRecentToolDecisions: [ExecApprovalRecord] = []
    /// 实时状况短语（服务端 2.22.0 agent-status 口）：
    /// 智能体在别处（其他会话／后台真活）忙碌时的人
    /// 话标签；idle 恒 nil，胶囊不留常驻空行
    var agentStatusPhrase: String?
    /// 胶囊活动短语单读口（§449.9 单源口径扩展）：
    /// 本聊在飞工具短语优先，否则服务端实时状况——
    /// 与 Muse 胶囊同理，智能体在哪干活都有状况行
    var capsuleActivityPhrase: String? {
        liveActivityPhrase ?? agentStatusPhrase
    }

    private var approvalArchiveURL: URL? {
        guard !isDemo, let config else { return nil }
        if config.username?.isEmpty != false, let chatAccountID {
            return URL.applicationSupportDirectory.appending(path: "OneDay-approvals-\(chatAccountID).json")
        }
        let key = config.baseString + "|" + (config.username ?? "")
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "OneDay-approvals-\(digest).json")
    }

    func restoreApprovalHistory() {
        guard let url = approvalArchiveURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([ExecApprovalRecord].self, from: data) else { return }
        mergeApprovalHistory(saved, persist: false)
    }

    func mergeApprovalHistory(_ records: [ExecApprovalRecord], persist: Bool = true) {
        var merged = Dictionary(hubRecentToolDecisions.map { ($0.runRequestKey, $0) }, uniquingKeysWith: { first, _ in first })
        for record in records where !record.isPending {
            let pending = runLedger.entries.first { $0.runID == record.runID && $0.sessionID == record.sessionID }?
                .pendingApprovals.first { $0.prompt.requestID == record.id }
            if persist, let run = record.runID, let pending,
               record.decidedAt.map({ $0 >= pending.createdAt.timeIntervalSince1970 }) ?? true {
                runLedger.clearApproval(runID: run, requestID: record.id, sessionID: record.sessionID)
            }
            if !persist, merged[record.runRequestKey] != nil { continue }
            merged[record.runRequestKey] = record
        }
        hubRecentToolDecisions = merged.values.sorted {
            ($0.decidedAt ?? $0.createdAt ?? 0, $0.id) > ($1.decidedAt ?? $1.createdAt ?? 0, $1.id)
        }
        guard persist, !records.isEmpty, let url = approvalArchiveURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(hubRecentToolDecisions).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { ChatDiagTrace.record("审批历史写入失败：\(error.localizedDescription)") }
    }

    func clearHubLiveToolApproval(
        requestID: String, runID: String?, sequence: Int? = nil,
        decidedChoice: String? = nil,
        confirmedRecord: ExecApprovalRecord? = nil
    ) {
        let existing = confirmedRecord ?? hubLiveToolApprovals.first {
            $0.requestID == requestID && $0.runID == runID
        }
        if let runID {
            let accepted = runLedger.clearApproval(runID: runID, requestID: requestID,
                                                    sessionID: existing?.sessionID, sequence: sequence)
            if sequence != nil && !accepted { return }
        }
        guard let existing else { return }
        if let decidedChoice {
            let decided = ExecApprovalRecord(
                requestID: existing.requestID,
                runID: existing.runID,
                sessionID: existing.sessionID,
                answerable: false,
                command: existing.command,
                description: existing.description,
                choices: existing.choices,
                status: decidedChoice == "deny" ? "denied" : "approved",
                choice: decidedChoice,
                createdAt: existing.createdAt,
                decidedAt: Date().timeIntervalSince1970
            )
            restoreApprovalHistory()
            mergeApprovalHistory([decided])
        }
    }

    /// 纯原生 Hermes 模式下实时状况由流式工具事件 `liveActivityPhrase` 驱动，
    /// 不再轮询旧伴生 `LedgerBridgeClient`。
    func refreshAgentStatus() async {
        agentStatusPhrase = nil
    }
    /// 产品能力只承认当前账号的 Dashboard 明示信息；未声明时保持未知。
    private var dashboardCapabilities: CapabilitiesResponse?
    var selfReactionsAvailability: CapabilityAvailability {
        CapabilityNegotiation.selfReactionsAvailability(dashboardCapabilities)
    }

    func refreshSelfReactionsAvailability() async {
        await refreshModelCatalog()
    }

    /// 服务器未指定具体模型时使用内置代理别名。
    private(set) var modelID: String = "hermes-agent"
    // MARK: - §153 本会话模型（顶栏包 B1/B2/B4）

    /// 顶栏全量分组清单（§153 B1）：网关组（options
    /// 回执分组）＋具名服务商各组（注册表）同源拼装
    /// （Core ChatModelGroups.build 唯一拼装口），随
    /// 目录刷新一并重建；设置页增删服务商后同源刷新
    /// （refreshModelCatalog 是两面的共同入口）
    var chatModelGroups: [ChatModelGroup] = []

    /// 本会话选择账（§153 B2）：按会话键记各自的执行
    /// 选择（model＋providerField），UserDefaults 一份
    /// JSON 字典落盘（键＝会话键，见 sessionModelKey）。
    /// 旧全局模型与历史会话的模型字段不能作为当前会话的选择。
    var sessionModelChoices: [String: ChatModelChoice] = [:]

    // 最近选择只记服务商和模型的组合 ID。可用性和默认标记以当前账号的目录为准。
    private var recentChatModelIDs: [String] = []
    private static let recentModelLimit = 3

    func recentChatModels(excluding current: ChatModelChoice) -> [ChatModelChoice] {
        guard !recentChatModelIDs.isEmpty else { return [] }
        let choices = pickerModelGroups.flatMap(\.choices)
        let matches = recentChatModelIDs.compactMap { id -> ChatModelChoice? in
            guard id != current.id else { return nil }
            let routes = choices.filter { $0.id == id }
            return routes.count == 1 ? routes.first : nil
        }
        return Array(matches.prefix(Self.recentModelLimit))
    }

    /// 优先使用服务端会话 ID。未绑定的草稿用线程 ID，旧 main 键不参与发送。
    static func sessionModelKey(
        serverSessionID: String?, threadID: UUID?
    ) -> String {
        if let serverSessionID, !serverSessionID.isEmpty {
            return "s:\(serverSessionID)"
        }
        if let threadID { return "t:\(threadID.uuidString)" }
        return "main"
    }

    /// 只读取当前会话的选择，不在读取时删改账本。老主线会缓存会话历史的模型名，
    /// 且没有 provider。历史未就绪时不把这笔来源不明的旧值当成用户指定。
    func effectiveStoredChoice(
        serverSessionID: String?, threadID: UUID?
    ) -> ChatModelChoice? {
        guard serverSessionID?.isEmpty == false || threadID != nil else { return nil }
        let key = Self.sessionModelKey(
            serverSessionID: serverSessionID, threadID: threadID
        )
        guard let stored = sessionModelChoices[key],
              !stored.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              stored.model != ModelDisplayNames.gatewayAlias else { return nil }
        guard stored.providerField == nil,
              let serverSessionID, !serverSessionID.isEmpty,
              serverSessionID == sessionLedger.mainServerSessionID
                || (threadID != nil && threadID == sessionLedger.mainThreadID) else { return stored }
        guard let reported = sessionLedger.visibleSessions.first(where: { $0.id == serverSessionID })?.model,
              !reported.isEmpty else { return nil }
        return SessionModelAccount.effectiveStored(stored: stored, serverReportedModel: reported)
    }

    /// 显式选择失效时仍显示原选项，方便用户改选。已绑定会话可能保留旧档案的
    /// 模型，只有未绑定的草稿才预览档案默认。显示值不参与请求路由。
    func sessionModelChoice(
        serverSessionID: String?, threadID: UUID?
    ) -> ChatModelChoice {
        if let stored = effectiveStoredChoice(serverSessionID: serverSessionID, threadID: threadID) {
            return confirmedRoute(for: stored) ?? stored
        }
        if let serverSessionID, !serverSessionID.isEmpty {
            if let model = gatewaySync.sessionDefaultModel(storedSessionID: serverSessionID) {
                return ChatModelChoice(model: model, providerField: nil, isDefault: true)
            }
            return ChatModelChoice(model: L10n.string("会话默认"), providerField: nil)
        }
        let defaults = chatModelGroups.flatMap(\.choices).filter(\.isDefault)
        if defaults.count == 1, let current = defaults.first { return current }
        let model = defaultModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !model.isEmpty, model != ModelDisplayNames.gatewayAlias else {
            return ChatModelChoice(model: L10n.string("会话默认"), providerField: nil)
        }
        return ChatModelChoice(model: model, providerField: nil, isDefault: true)
    }

    /// 未选择时由服务端按当前会话的配置执行。仅在同一目录确认的路由才可覆盖。
    func chatOverride(serverSessionID: String?, threadID: UUID?) -> ChatModelChoice? {
        guard let stored = effectiveStoredChoice(serverSessionID: serverSessionID, threadID: threadID)
        else { return nil }
        return confirmedRoute(for: stored)
    }

    /// 旧选择没有记录服务商时，只允许当前目录唯一同名的模型；已指定来源绝不换路。
    private func confirmedRoute(for stored: ChatModelChoice) -> ChatModelChoice? {
        let exact = chatModelGroups.flatMap(\.choices).filter {
            $0.model == stored.model && (stored.providerField == nil || stored.providerField == $0.providerField)
        }
        guard exact.count == 1, let choice = exact.first, choice.providerField?.isEmpty == false else { return nil }
        return choice
    }

    func bindDraftChoice(threadID: UUID, to sessionID: String) {
        guard !sessionID.isEmpty else { return }
        let local = Self.sessionModelKey(serverSessionID: nil, threadID: threadID)
        let bound = Self.sessionModelKey(serverSessionID: sessionID, threadID: threadID)
        guard let choice = sessionModelChoices.removeValue(forKey: local) else { return }
        if sessionModelChoices[bound] == nil { sessionModelChoices[bound] = choice }
        persistSessionModelChoices()
    }

    // MARK: - §158 已隐藏服务商（本机呈现治理）

    /// 已隐藏服务商的组键集（本机持久化，经 AppPreferences 统一收口）。
    private(set) var hiddenProviderGroupKeys: Set<String> =
        AppPreferences.loadHiddenProviderGroupKeys()

    /// 选择器呈现分组：全量分组过隐藏过滤（Core 唯一
    /// 过滤口，含默认组结构闸在此）
    var pickerModelGroups: [ChatModelGroup] {
        ProviderGroupVisibility.visibleGroups(
            chatModelGroups, hidden: hiddenProviderGroupKeys
        )
    }

    /// 隐藏一组（管理动作的唯一写入点）：只落本机账
    /// 并重算呈现，不发任何网络请求、不改服务端
    func hideProviderGroup(key: String) {
        hiddenProviderGroupKeys.insert(key)
        AppPreferences.saveHiddenProviderGroupKeys(hiddenProviderGroupKeys)
    }

    /// 恢复一组（设置页「已隐藏的服务商」唯一写入点）
    func restoreProviderGroup(key: String) {
        hiddenProviderGroupKeys.remove(key)
        AppPreferences.saveHiddenProviderGroupKeys(hiddenProviderGroupKeys)
    }

    /// 本会话选择落账（顶栏/枢纽选择器唯一写入点）：
    /// 保留服务器返回的模型名，只记账不发网络请求、不改服
    /// 务端默认——作用域就是本会话
    func selectSessionModel(
        _ choice: ChatModelChoice,
        serverSessionID: String?, threadID: UUID?
    ) {
        let key = Self.sessionModelKey(
            serverSessionID: serverSessionID, threadID: threadID
        )
        sessionModelChoices[key] = choice
        persistSessionModelChoices()
        // 草稿绑定、迁账和清除本地选择均不算一次手动选择。
        guard choice.providerField?.isEmpty == false, !choice.model.isEmpty else { return }
        recentChatModelIDs.removeAll { $0 == choice.id }
        recentChatModelIDs.insert(choice.id, at: 0)
        // 首项可能就是置顶的当前模型，多留一个候选供补位。
        recentChatModelIDs = Array(recentChatModelIDs.prefix(Self.recentModelLimit + 1))
        if let accountDefaults {
            AppPreferences.saveRecentChatModelIDs(recentChatModelIDs, defaults: accountDefaults)
        }
    }

    /// 只清除这个会话在本机的覆盖项，服务器上的会话和档案配置不变。
    func clearSessionModelChoice(serverSessionID: String?, threadID: UUID?) {
        let key = Self.sessionModelKey(serverSessionID: serverSessionID, threadID: threadID)
        sessionModelChoices.removeValue(forKey: key)
        persistSessionModelChoices()
    }

    /// 主线改绑时只复制带明确服务商的选择。保留源会话的选择，不覆盖目标会话。
    @discardableResult
    func migrateSessionModelChoice(
        fromServerSessionID: String?, toServerSessionID: String?
    ) -> Bool {
        guard let from = fromServerSessionID, !from.isEmpty,
              let to = toServerSessionID, !to.isEmpty,
              from != to else { return false }
        let toKey = Self.sessionModelKey(
            serverSessionID: to, threadID: nil
        )
        guard let choice = effectiveStoredChoice(serverSessionID: from, threadID: nil),
              choice.providerField?.isEmpty == false,
              sessionModelChoices[toKey] == nil else { return false }
        sessionModelChoices[toKey] = choice
        persistSessionModelChoices()
        return true
    }

    func persistSessionModelChoices() {
        if let accountDefaults { AppPreferences.saveSessionModelChoices(sessionModelChoices, defaults: accountDefaults) }
    }

    private func loadSessionModelChoices() {
        sessionModelChoices = accountDefaults.map { AppPreferences.loadSessionModelChoices(defaults: $0) } ?? [:]
        recentChatModelIDs = accountDefaults.map { AppPreferences.recentChatModelIDs(defaults: $0) } ?? []
    }

    /// 乐观删除协调器（§232）：本地先删/后台删/失
    /// 败恢复的唯一执行件，全 App 只此一份（队列落
    /// 盘在协调器内）
    let sessionDeletions = SessionDeletionCoordinator()

    /// 乐观删除最终失败的恢复提醒（§232）：协调器
    /// 在恢复落定后置位，ChatView 提示条消费后清。
    var sessionDeletionFailureNotice: String?

    func consumeSessionDeletionFailureNotice() {
        sessionDeletionFailureNotice = nil
    }

    /// 抽屉数据刷新令牌（0.21.0）：已链接旁聊标题
    /// 回流的触发通道——服务端 llm 标题在首轮回复
    /// 后数秒才升级，抽屉须在一轮落地后主动重拉服
    /// 务端会话表才见新名。触发点全集：①抽屉打开/
    /// 壳层预挂载（0.18.0 既有 onAppear）；②App 回
    /// 前台（0.21.0 新增 scenePhase）；③已链接旁聊
    /// 一轮完整落地——即时一次＋6 秒延迟一次（本方
    /// 法）。DrawerView 观察本令牌变化重拉，本类只
    /// 记账不持有抽屉状态
    private(set) var drawerRefreshTick = 0

    /// Canonical WS 连接层：sessions.changed 驱动名单
    /// 同步，prompt.submit/事件/控制动词共用同一长连接。
    let gatewaySync = GatewaySyncClient()

    /// WS 同步信号：名单新鲜度作废 + 抽屉重拉令牌。
    func noteGatewaySyncChanged() {
        sessionLedger.invalidateListFreshness()
        drawerRefreshTick += 1
        // 有后台轮次在跑时，变化信号同时回铃 App 级
        // 对账收口（替代轮询哨兵的终态发现）
        if !runningThreadIDs.isEmpty {
            noteBackgroundRunTerminal()
        }
    }

    /// 启动 WS 同步（连上/回前台调用，幂等）。
    func startGatewaySyncIfNeeded() {
        guard phase == .connected, !isDemo, let config else { return }
        deviceLeasePoller.start(appState: self)
        installGatewaySignalSubscription()
        gatewaySync.start(
            config: config,
            accountID: chatAccountID ?? config.localAccountID(gatewayKey: apiKey ?? "")
        ) { [weak self] in
            guard let self else { throw HermesError.sessionExpired }
            return try await self.mintGatewayTicketSingleFlight()
        }
    }

    /// 打字预热：输入框有字确保连接活着会话绑好，
    /// 发送只写帧（保活直发补充）。
    func prewarmChatConnection(storedID: String?) {
        startGatewaySyncIfNeeded()
        gatewaySync.prewarm(storedSessionID: storedID)
    }

    /// WS 票据单飞铸造：铸前先把 Keychain 会话
    /// cookie 回装 jar（冷启首票不吃 401），401 由
    /// performAdmin 走 refresh 重试一次（会话验证
    /// 收进票据步，抄 HQ，无 bootstrap 探钥链）。
    func mintGatewayTicketSingleFlight() async throws -> String {
        let generation = accountGeneration
        if let existing = gatewayTicketTask {
            let ticket = try await existing.value
            guard !existing.isCancelled, !Task.isCancelled, generation == accountGeneration else { throw CancellationError() }
            return ticket
        }
        let task = Task<String, Error> { @MainActor in
            try Task.checkCancellation()
            guard generation == self.accountGeneration else { throw CancellationError() }
            self.restoreSessionCookiesFromKeychain()
            do {
                return try await self.performAdmin { client, cfg in
                    try await client.issueWebSocketTicket(config: cfg)
                }
            } catch {
                if generation == self.accountGeneration, !Task.isCancelled {
                    self.noteDashboardAuthFailureIfNeeded(error)
                }
                throw error
            }
        }
        gatewayTicketTask = task
        defer {
            if accountGeneration == generation, gatewayTicketTask == task {
                gatewayTicketTask = nil
            }
        }
        let ticket = try await task.value
        guard !task.isCancelled, !Task.isCancelled, generation == accountGeneration else { throw CancellationError() }
        return ticket
    }

    /// cookie 回装：Keychain AT/RT → 传输层 jar。
    func restoreSessionCookiesFromKeychain() {
        guard !isDemo, let config,
              let tokens = passwordSession
                ?? KeychainStore.readPasswordSession()
        else { return }
        passwordSession = tokens
        client.restorePasswordSessionCookies(
            config: config, tokens: tokens)
    }

    /// 切后台刷回：jar 里最新会话 → Keychain
    /// （抄 HQ persistForBackground；与存量同 RT
    /// 不重复写，防旧写覆盖新会话）。
    func persistSessionCookiesForBackground() {
        guard !isDemo, let config,
              let jarTokens = client.currentPasswordSession(
                config: config)
        else { return }
        let stored = KeychainStore.readPasswordSession()
        guard stored?.refreshToken != jarTokens.refreshToken
        else { return }
        passwordSession = jarTokens
        sessionAPIKey = jarTokens.accessToken
        KeychainStore.savePasswordSession(jarTokens)
    }

    /// The replay ring carries no new event when another client has already
    /// answered. Reattach pending cards first, one session at a time.
    private func resumePendingPromptSessions() {
        let owner = accountGeneration
        let epoch = gatewayReadyEpoch
        let sessions = Set(runLedger.entries.filter {
            $0.runID != nil && (!$0.pendingApprovals.isEmpty || $0.pendingClarify != nil)
        }.map(\.sessionID))
        guard !sessions.isEmpty else { return }
        Task { [weak self] in
            for session in sessions {
                guard let self, self.accountGeneration == owner,
                      self.gatewayReadyEpoch == epoch, self.gatewaySync.isReady else { return }
                _ = await self.gatewaySync.attach(storedSessionID: session)
            }
        }
    }

    /// 最近一次 App 级对账用过的上下文（连接层重连
    /// 对账复用；弱引用，视图树释放即失效不强留）
    weak var reconcileContext: ModelContext?

    /// 重连后快照对账自愈（七件之4）：连接层就绪即
    /// 对账本全部会话逐个 refreshSnapshot（服务端快
    /// 照为真值，onPromptSnapshot 同步恢复卡片/复核
    /// 记录轮），再跑 App 级对账摘残账（receipt 第
    /// 二证据定案）；停止意图同拍复核（补3）。全程
    /// 挂连接层生命周期，不依赖聊天页挂载
    private func reconcileAfterReconnect() {
        let owner = accountGeneration
        let epoch = gatewayReadyEpoch
        let sessions = Array(Set(runLedger.entries.map(\.sessionID)))
        guard !sessions.isEmpty else { return }
        Task { [weak self] in
            for session in sessions {
                guard let self, accountGeneration == owner,
                      gatewayReadyEpoch == epoch,
                      gatewaySync.isReady else { return }
                _ = await gatewaySync.refreshSnapshot(
                    storedSessionID: session)
            }
            guard let self, accountGeneration == owner,
                  gatewayReadyEpoch == epoch else { return }
            await recheckStopRequestedAfterReconnect(
                owner: owner, epoch: epoch)
            if let context = reconcileContext {
                await reconcileAllRunsAtAppLevel(context: context)
            }
            chatEngine.drainFromConnectionLayer()
        }
    }

    /// 补3 重连停止复核：按原 submission_id/受理 ID
    /// 对快照核对，只对确认仍在 pending 的轮发停止；
    /// 无受理 ID 且重绑不上跳过收口（补2）；拿不到
    /// 快照保持未确认，不报仍生成不当已结束
    private func recheckStopRequestedAfterReconnect(
        owner: UUID, epoch: Int
    ) async {
        for entry in runLedger.entries where entry.stopRequested {
            guard accountGeneration == owner,
                  gatewayReadyEpoch == epoch,
                  gatewaySync.isReady else { return }
            let snapshot = await gatewaySync.refreshSnapshot(
                storedSessionID: entry.sessionID)
            guard accountGeneration == owner,
                  let live = runLedger.entries.first(where: {
                      $0.userEntryID == entry.userEntryID
                          && $0.sessionID == entry.sessionID
                          && $0.idempotencyKey == entry.idempotencyKey
                          && $0.stopRequested
                  }) else { continue }
            let verdict = StopRecoveryPolicy.verdict(
                admissionID: live.runID,
                submissionID: live.idempotencyKey,
                snapshot: snapshot.map {
                    (pending: $0.pending, running: $0.running)
                })
            guard verdict == .sendStop else { continue }
            // 无受理 ID 重绑形态：停止对象用快照重绑的
            // admission，不凭空发
            let admissionID = live.runID ?? snapshot.flatMap {
                $0.pendingAdmission(
                    admissionID: nil,
                    submissionID: live.idempotencyKey)?.admissionID
            }
            _ = await gatewaySync.interrupt(
                storedSessionID: live.sessionID,
                generation: live.executionGeneration,
                admissionID: admissionID, holdQueue: true)
        }
    }

    // Prompts belong to the admitted turn, even if no chat view is mounted.
    func installPromptHandlers() {
        installGatewaySignalSubscription()
    }

    private var gatewaySignalTask: Task<Void, Never>?

    /// 连接信号多播订阅（整层替换第二层，照 HQ
    /// Broadcast）：旧 onX 回调族整删，单订阅分发。
    func installGatewaySignalSubscription() {
        guard gatewaySignalTask == nil else { return }
        let owner = accountGeneration
        let stream = gatewaySync.signals.subscribe()
        gatewaySignalTask = Task { @MainActor [weak self] in
            for await signal in stream {
                guard let self else { return }
                switch signal {
                case .sessionsChanged:
                    noteGatewaySyncChanged()
                case .snapshotNeeded(let sessionID):
                    noteGatewaySnapshotNeeded(sessionID: sessionID)
                case .ready:
                    gatewayAuthIssue = nil
                    gatewayReadyEpoch += 1
                    resumePendingPromptSessions()
                    chatEngine.drainFromConnectionLayer()
                    reconcileAfterReconnect()
                case .discardTicket:
                    gatewayTicketTask?.cancel()
                    gatewayTicketTask = nil
                case .serverRequest(let sessionID, let request):
                    guard accountGeneration == owner else { continue }
                    recordCanonicalServerRequest(
                        request, storedSessionID: sessionID)
                case .promptEvent(let event):
                    guard accountGeneration == owner else { continue }
                    recordPromptEvent(event)
                case .promptSnapshot(let stored, let snapshot):
                    guard accountGeneration == owner else { continue }
                    restorePromptSnapshot(stored, snapshot: snapshot)
                    chatEngine.recheckRecordedTurns(sessionID: stored)
                case .openRequests(let stored, let requests, let seq):
                    guard accountGeneration == owner else { continue }
                    restoreOpenRequests(
                        stored, requests: requests, through: seq)
                case .cronRefresh:
                    break
                }
            }
        }
    }

    /// A receipt, event or snapshot must uniquely identify the turn. Never
    /// assign a question to the oldest run just because it's still in the ledger.
    private func promptEntry(_ stored: String, admission: String?, generation: Int?,
                             pending: [CanonicalPendingAdmission]? = nil) -> RunLedgerEntry? {
        let started = (pending ?? gatewaySync.attachedSession(storedSessionID: stored)?.pending ?? [])
            .filter { $0.status == .started && !$0.steering }
        let target = admission ?? (started.count == 1 ? started.first?.admissionID : nil)
        let candidates = runLedger.entries.filter { entry in
            guard entry.sessionID == stored, let run = entry.runID, !run.isEmpty,
                  !entry.stopRequested, !entry.queueHeld, target == nil || target == run else { return false }
            if let generation, let gen = entry.executionGeneration, generation != gen { return false }
            return true
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    private func putPrompt(_ prompt: CanonicalPendingPrompt, in entry: RunLedgerEntry, sequence: Int? = nil) {
        guard let run = entry.runID else { return }
        switch prompt {
        case .approval(let value):
            guard !hubRecentToolDecisions.contains(where: {
                $0.sessionID == entry.sessionID && $0.runID == run && $0.id == value.requestID
            }) else { return }
            runLedger.setApproval(value, runID: run, sessionID: entry.sessionID, sequence: sequence)
        case .clarify(let value):
            runLedger.setClarify(value, runID: run, sessionID: entry.sessionID, sequence: sequence)
        }
    }

    func recordCanonicalServerRequest(_ request: GatewayOpenRequest, storedSessionID: String) {
        guard request.sessionID == storedSessionID || request.sessionID == gatewaySync.attachedSession(
                storedSessionID: storedSessionID)?.runtimeID,
              let entry = promptEntry(storedSessionID, admission: request.admissionID,
                                      generation: request.prompts.first?.generation) else { return }
        for prompt in request.prompts { putPrompt(prompt, in: entry) }
    }

    func recordPromptEvent(_ event: CanonicalLiveEvent) {
        guard let envelope = event.envelope else { return }
        let session = event.sessionID
        switch envelope.event {
        case .approvalRequest, .clarifyRequest:
            guard let entry = promptEntry(session, admission: event.admissionID, generation: event.generation)
            else { return }
            if case .approvalRequest(let prompt) = envelope.event {
                putPrompt(.approval(prompt), in: entry, sequence: event.seq)
            } else if case .clarifyRequest(let prompt) = envelope.event {
                putPrompt(.clarify(prompt), in: entry, sequence: event.seq)
            }
        case .approvalResponded, .clarifyResponded:
            guard let id = event.settledPromptID else { return }
            let bare = event.cancelledRequestMethod != nil
            let eligible = runLedger.entries.filter { entry in
                guard entry.sessionID == session, entry.runID != nil,
                      event.admissionID == nil || entry.runID == event.admissionID,
                      entry.executionGeneration == nil || event.generation == nil ||
                        event.generation == entry.executionGeneration else { return false }
                if case .approvalResponded = envelope.event {
                    return entry.pendingApprovals.contains {
                        bare ? $0.prompt.serverRequestID == id :
                            ($0.prompt.serverRequestID == nil && $0.prompt.requestID == id)
                    }
                }
                return entry.clarifications.contains {
                    bare ? $0.serverRequestID == id : ($0.serverRequestID == nil && $0.requestID == id)
                }
            }
            guard eligible.count == 1, let entry = eligible.first, let run = entry.runID else { return }
            if case .approvalResponded(_, let choice) = envelope.event {
                guard let prompt = entry.pendingApprovals.first(where: {
                    bare ? $0.prompt.serverRequestID == id : $0.prompt.requestID == id
                })?.prompt else { return }
                let record = hubLiveToolApprovals.first {
                    $0.runID == run && $0.sessionID == session && $0.id == prompt.requestID
                }
                clearHubLiveToolApproval(requestID: prompt.requestID, runID: run, sequence: event.seq,
                    decidedChoice: choice.flatMap { prompt.choices.contains($0) ? $0 : nil },
                    confirmedRecord: record)
            } else {
                runLedger.clearClarify(runID: run, requestID: bare ? nil : id,
                    sessionID: session, serverRequestID: bare ? id : nil, sequence: event.seq)
            }
        default: break
        }
    }

    func restorePromptSnapshot(_ stored: String, snapshot: CanonicalSessionSnapshot) {
        guard snapshot.storedID == nil || snapshot.storedID == stored else { return }
        if let prompts = snapshot.prompts,
           let entry = promptEntry(stored, admission: nil, generation: snapshot.generation, pending: snapshot.pending) {
            runLedger.restorePrompts(for: entry, canonical: prompts, bare: nil, through: snapshot.lastSequence)
        }
        if let requests = snapshot.openRequests {
            restoreOpenRequests(stored, requests: requests, through: snapshot.lastSequence,
                                generation: snapshot.generation, pending: snapshot.pending)
        }
    }

    private func restoreOpenRequests(_ stored: String, requests: [GatewayOpenRequest], through seq: Int?,
                                     generation: Int? = nil, pending: [CanonicalPendingAdmission]? = nil) {
        let runtime = gatewaySync.attachedSession(storedSessionID: stored)?.runtimeID
        var byTurn: [String: [CanonicalPendingPrompt]] = [:]
        for request in requests where request.sessionID == stored || request.sessionID == runtime {
            guard let entry = promptEntry(stored, admission: request.admissionID,
                  generation: request.prompts.first?.generation ?? generation, pending: pending) else { return }
            byTurn[entry.userEntryID, default: []] += request.prompts
        }
        for entry in runLedger.entries where entry.sessionID == stored && entry.runID != nil {
            if let generation, let gen = entry.executionGeneration, gen != generation { continue }
            runLedger.restorePrompts(for: entry, canonical: nil, bare: byTurn[entry.userEntryID] ?? [], through: seq)
        }
    }

    func noteLinkedSideChatTurnFinished() {
        // §370：新会话/服务端新标题的事实在本拍成立
        // ——名单新鲜度同步作废（抽屉未挂载时令牌无
        // 人消费，靠失效保下次打开必真拉）
        sessionLedger.invalidateListFreshness()
        drawerRefreshTick += 1
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(6))
            drawerRefreshTick += 1
        }
    }

    /// 侧边栏与旁聊的「生成中 + 未读蓝点」单一事实源（大厂标准）：
    /// - 正在生成：行尾展示轻态旋转器；
    /// - 后台已回未读：行尾 + 顶栏抽屉按钮右上角展示 7pt 主题蓝实心圆点（不用红点、不写数字）。
    private(set) var runningThreadIDs: Set<UUID> = []
    private(set) var unreadThreadIDs: Set<UUID> = []
    private var backgroundRunWatchers: [UUID: Task<Void, Never>] = [:]

    /// 同轮单驱归 chatEngine drive 槽（认领集整删，内核2期）
    /// 后台哨兵见终态的回铃：RootView 观察本值触发
    /// 一轮 App 级对账把成品落回本地（哨兵本体只翻
    /// 标记、不落盘，落定归对账面）
    private(set) var backgroundRunTerminalTick = 0
    /// 尾对账在飞登记（线程集）：ChatView 的 sync-
    /// TailIfIdle 与 App 级拉尾共用一本——同一线程
    /// 同时只许一轮（SessionHistoryBackfiller 的防
    /// 重入契约由调用方守）
    private(set) var tailSyncInFlightThreadIDs: Set<UUID> = []
    /// App 级对账触发闸（触发源三处：回前台/网络
    /// 恢复/哨兵回铃）：同拍只许一轮在跑，运行期
    /// 新触发合并成一次补跑、不丢弃
    var appRunReconcileGate = CoalescingTriggerGate()
    /// 生命周期编排触发闸：同上口径；被合并触发的
    /// 标签与会话对账闭包留最新一份供补跑
    var lifecycleGate = CoalescingTriggerGate()
    var pendingLifecycleTrigger: String?
    var pendingLifecycleReconcileSessions:
        (() async -> Void)?

    func noteBackgroundRunTerminal() {
        backgroundRunTerminalTick += 1
    }

    /// 尾对账占位：已在飞回 false（调用方跳过本轮）
    func beginTailSync(_ threadID: UUID) -> Bool {
        guard !tailSyncInFlightThreadIDs.contains(threadID)
        else { return false }
        tailSyncInFlightThreadIDs.insert(threadID)
        return true
    }

    func endTailSync(_ threadID: UUID) {
        tailSyncInFlightThreadIDs.remove(threadID)
    }

    var hasUnreadSideChats: Bool {
        !unreadThreadIDs.isEmpty
    }

    func isThreadRunning(_ id: UUID) -> Bool {
        // 忙碌单源（内核2期）：账本在飞即生成中，
        // runningThreadIDs 只管未读/哨兵，不再判忙
        ChatEngine.isBusy(threadID: id, ledger: runLedger.entries)
    }

    func isThreadUnread(_ id: UUID) -> Bool {
        unreadThreadIDs.contains(id)
    }

    func markThreadRunning(_ id: UUID) {
        backgroundRunWatchers[id]?.cancel()
        backgroundRunWatchers[id] = nil
        runningThreadIDs.insert(id)
        unreadThreadIDs.remove(id)
    }

    func clearThreadRunning(_ id: UUID) {
        backgroundRunWatchers[id]?.cancel()
        backgroundRunWatchers[id] = nil
        runningThreadIDs.remove(id)
    }

    func finishThreadRun(
        _ id: UUID,
        currentVisibleThreadID: UUID?,
        failed: Bool
    ) {
        backgroundRunWatchers[id]?.cancel()
        backgroundRunWatchers[id] = nil
        runningThreadIDs.remove(id)
        if !failed, currentVisibleThreadID != id || router.drawerPresented {
            unreadThreadIDs.insert(id)
        }
    }

    func markThreadRead(_ id: UUID) {
        unreadThreadIDs.remove(id)
        // 用户切回该会话后由前台 consumeTask/resumeRunIfNeeded 接管，撤销后台哨兵
        backgroundRunWatchers[id]?.cancel()
        backgroundRunWatchers[id] = nil
    }

    /// 后台 canonical 事件哨兵：记进度并在终态回铃
    /// App 级 receipt/transcript 对账；不落成品。
    /// 事件窗 30 秒一轮、每轮先 receipt 对账兜底：
    /// 旧口径只等终态帧，事件流断线不 finish/终态帧
    /// 丢失/socket 半开/attach 失败时永久等、抽屉生
    /// 成中转圈残留——现在断线 finish 即醒、receipt
    /// 判终态即收口，不直接判死（receipt 非终态继续等）
    func watchBackgroundThreadRun(
        threadID: UUID,
        runID: String?,
        sessionID: String?
    ) {
        backgroundRunWatchers[threadID]?.cancel()
        backgroundRunWatchers[threadID] = nil
        guard !isDemo, let config,
              let admissionID = runID, !admissionID.isEmpty,
              let storedSessionID = sessionID, !storedSessionID.isEmpty
        else {
            runningThreadIDs.remove(threadID)
            return
        }
        let generation = accountGeneration
        runningThreadIDs.insert(threadID)
        backgroundRunWatchers[threadID] = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.accountGeneration == generation else { return }
            defer {
                if !Task.isCancelled && self.accountGeneration == generation {
                    self.backgroundRunWatchers[threadID] = nil
                }
            }
            guard let entry = self.runLedger.entries(
                forThreadID: threadID
            ).first(where: { $0.runID == admissionID && $0.sessionID == storedSessionID }) else {
                self.runningThreadIDs.remove(threadID)
                return
            }
            @MainActor func stillWatching() -> Bool {
                !Task.isCancelled && self.accountGeneration == generation && self.config == config
                    && self.runLedger.entries(forThreadID: threadID).contains {
                        $0.runID == admissionID && $0.sessionID == storedSessionID
                            && $0.userEntryID == entry.userEntryID
                    }
            }
            let ledger = self.sharedLedgerStore()
            ledger.openArchive(config)
            var cursor = ledger.receipts.values.first {
                $0.run == admissionID && $0.session == entry.sessionID
            }?.lastProgressSequence ?? -1
            while !Task.isCancelled,
                  self.accountGeneration == generation {
                guard stillWatching() else {
                    // 账已被别处落定摘除：转圈随之收口
                    self.runningThreadIDs.remove(threadID)
                    return
                }
                self.startGatewaySyncIfNeeded()
                guard await self.gatewaySync.awaitConnectionReady(seconds: 8), stillWatching(),
                      await self.gatewaySync.attach(storedSessionID: storedSessionID) != nil else {
                    guard stillWatching() else { return }
                    try? await Task.sleep(for: .seconds(3))
                    continue
                }
                guard stillWatching() else { return }
                // receipt 兜底：终态帧丢了也以服务端
                // 账本命运收口（只判终态、不判死未知态）
                if let receipt = await self.gatewaySync.receipt(
                    storedSessionID: storedSessionID,
                    admissionID: admissionID
                ), receipt.submissionID == nil || receipt.submissionID == entry.idempotencyKey,
                   let id = UUID(uuidString: entry.userEntryID),
                   var current = self.runLedger.entry(forUserEntryID: id),
                   current.runID == admissionID, current.sessionID == storedSessionID,
                   current.idempotencyKey == entry.idempotencyKey,
                   receipt.userRowID == nil || current.userRowID == nil || current.userRowID == receipt.userRowID {
                    guard stillWatching() else { return }
                    if receipt.status.isTerminal {
                        let kind = receipt.terminalKind(stopRequested: current.stopRequested)
                        self.finishBackgroundRun(
                            threadID: threadID,
                            failed: kind == .failed || kind == .interrupted || kind == .cancelled
                        )
                        return
                    }
                    let previous = current.admissionStatus
                    current.observeAdmission(receipt.status, for: receipt.admissionID)
                    if current.admissionStatus != previous { self.runLedger.upsert(current) }
                }
                guard stillWatching() else { return }
                let outcome = await self.followBackgroundRunEvents(
                    threadID: threadID,
                    admissionID: admissionID,
                    storedSessionID: storedSessionID,
                    entry: entry, ledger: ledger,
                    config: config, generation: generation,
                    cursor: cursor
                )
                cursor = outcome.cursor
                if outcome.terminal { return }
                // 事件窗到期/流被断线 finish：短歇后回
                // 环首 receipt 对账，不空转打服务端
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func finishBackgroundRun(threadID: UUID, failed: Bool) {
        finishThreadRun(
            threadID, currentVisibleThreadID: nil, failed: failed
        )
        if !failed, threadID != sessionLedger.mainThreadID {
            noteLinkedSideChatTurnFinished()
        }
        noteBackgroundRunTerminal()
    }

    /// 哨兵事件窗：最多等 30 秒（watchdog 取消消费
    /// 任务），终态帧到即收口；窗到期回环首走
    /// receipt 兜底。返回是否已终态收口与新游标
    private func followBackgroundRunEvents(
        threadID: UUID,
        admissionID: String,
        storedSessionID: String,
        entry: RunLedgerEntry,
        ledger: LedgerStore,
        config: ServerConfig,
        generation: UUID,
        cursor: Int
    ) async -> (terminal: Bool, cursor: Int) {
        let worker = Task { @MainActor [weak self] in
            var cursor = cursor
            guard let self else { return (false, cursor) }
            for await event in self.gatewaySync.canonicalEvents(
                storedSessionID: storedSessionID,
                admissionID: admissionID) {
                guard !Task.isCancelled,
                      self.accountGeneration == generation,
                      var current = self.runLedger.entries(forThreadID: threadID)
                          .first(where: { $0.runID == admissionID && $0.sessionID == storedSessionID && $0.userEntryID == entry.userEntryID && $0.idempotencyKey == entry.idempotencyKey })
                else { return (false, cursor) }
                guard CanonicalEventGuard.admits(
                    event, admissionID: admissionID,
                    cursor: cursor) else { continue }
                if let seq = event.seq {
                    cursor = max(cursor, seq)
                }
                let previous = current.admissionStatus
                current.observeExecution(event)
                if current.admissionStatus != previous { self.runLedger.upsert(current) }
                if event.type == "session.info", event.running == false {
                    // Recheck this admission. Idle alone cannot settle a queued or unrelated turn.
                    if let receipt = await self.gatewaySync.receipt(
                        storedSessionID: storedSessionID, admissionID: admissionID
                    ), receipt.status.isTerminal, !Task.isCancelled,
                       self.accountGeneration == generation,
                       self.runLedger.entries(forThreadID: threadID).contains(where: { $0.runID == admissionID && $0.sessionID == storedSessionID && $0.userEntryID == entry.userEntryID }) {
                        let kind = receipt.terminalKind(stopRequested: entry.stopRequested)
                        self.finishBackgroundRun(threadID: threadID,
                                                 failed: kind == .failed || kind == .interrupted || kind == .cancelled)
                        return (true, cursor)
                    }
                    return (false, cursor)
                }
                if let envelope = event.envelope {
                    ledger.recordProgress(
                        envelope, entry: entry, config: config)
                    if case .terminal(let kind, _) = envelope.event {
                        self.finishBackgroundRun(
                            threadID: threadID,
                            failed: kind == .failed || kind == .interrupted
                                || kind == .cancelled
                        )
                        return (true, cursor)
                    }
                }
            }
            return (false, cursor)
        }
        let watchdog = Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            worker.cancel()
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: { worker.cancel() }
        watchdog.cancel()
        return (terminal: result.0, cursor: result.1)
    }

    enum TabRetapTarget: String, Sendable {
        case chat, feed, ideas, goals, files
    }

    private(set) var tabRetapTick = 0
    private(set) var tabRetapTarget: TabRetapTarget?

    func triggerTabRetap(_ target: TabRetapTarget) {
        tabRetapTarget = target
        tabRetapTick += 1
    }
    /// 服务端默认模型（0.2.2 获取制）：自 /api/config 的 model 键
    /// 拉取，聊天页顶栏与抽屉身份块展示它；切换走 setDefaultModel
    var defaultModel: String?
    /// 可切换模型目录（0.2.4 根治）：候选只许来自上游——
    /// /api/model/options 正规端点优先，为空回落「用量 ∪
    /// 当前值」，且硬排除网关别名（见 ModelCatalog）。0.2.2
    /// 把内置代理别名并进候选是 bug，已撤销
    var availableModels: [String] = []
    /// 具名服务商模型总数（§119 未配模型判定用，随
    /// 目录刷新从 config 派生；nil＝还没读到配置）
    var providerModelTotal: Int?
    /// 网关别名集（如 hermes-agent）：
    /// 是客户端调网关时填的模型名、不是上游模型；只许在
    /// 连接信息里只读出现，永不进默认模型候选
    var gatewayAliases: Set<String> = []

    /// 初始真实网络客户端（供退出交互体验模式时无损恢复）
    private let realClient: HermesClientProtocol
    private(set) var client: HermesClientProtocol
    /// 演示模式（截图验收环或连接页「先体验一下」）：为真时不读不写 Keychain、
    /// 不发网络请求（客户端已被替换为 DemoHermesClient）。
    private(set) var isDemo: Bool
    /// 运行时交互体验模式（区别于启动参数 -odDemoMode 截图验收环）
    private(set) var isInteractiveDemo: Bool = false
    /// 会话派生标题解析器（0.6.1）：抽屉行/活动行共用
    /// 的首条消息缓存与预算拉取，全 App 只此一份
    let sessionTitles = SessionTitleResolver()
    /// 会话账本（第 67 条包一，2026-11-15）：「我有
    /// 哪些会话」的单店——全 App 唯一拉取者与合并
    /// 名单持有者，管理页自持名单与抽屉自拉第一页
    /// 同批退役。第 90 条收尾起兼持主线钦定/归档列/
    /// 三张关联表与分页装配核，原 ServerSession-
    /// Catalog 转发壳整件删除（B-07）
    private(set) var sessionLedger: SessionLedger

    /// 旁聊呈现保活状态（0.7.0）：标题覆盖/落点记忆/
    /// 草稿/滚动锚，演示模式纯内存不落盘（见
    /// SideChatStore）；主线钦定/归档/关联三账已迁
    /// 账本（第 90 条收尾）
    private(set) var sideChats: SideChatStore
    /// 未落定 run 账本（0.31.0）：生成中切后台/杀进程
    /// 后靠它恢复对账（ChatView 驱动消费）
    private(set) var runLedger: RunLedgerStore
    /// 聊天内核引擎（2 期）：发送/恢复/停止/结束
    /// 唯一主人，跨页面存活；ChatView 只注入 Host
    let chatEngine = ChatEngine()
    /// 发件箱自动重试记账（台账 154，DESIGN §336）
    private(set) var turnState: TurnStateStore
    /// 推送登记（总表 138，DESIGN §397）：远程推送的
    /// App 侧准备面——登记状态机＋令牌快照＋就绪报告；
    /// RootView 三处与伴生探测同拍 synchronize
    let pushRegistration = PushRegistrationStore()
    /// 设备会话控制器（0.34.0，本机连接器批一）：前
    /// 台＋已连接时向 device-bridge 注册会话、领智能
    /// 体的设备工具调用现读现回；生命周期由 RootView
    /// 按 scenePhase/连接态驱动（见 DeviceSession-
    /// Controller）。演示模式下控制器恒不激活
    let deviceSession: DeviceSessionController
    /// Device-tool plugin lease poller (grant on phone)
    let deviceLeasePoller = DeviceLeasePoller()

    /// 本人裁决集（0.36.5，审批联动 C 部）：本人在
    /// App 内批准/驳回过的审批记录 id——其裁
    /// 决回执通知一到即自动消账（Core ApprovalReso-
    /// lution 判定、OverviewBridgeStore 执行）。落
    /// UserDefaults 是为跨重启仍认账（回执可能晚于
    /// 裁决一轮轮询才生成）；上限 200 条、超出弃最
    /// 旧（回执生成以分钟计，陈年 id 无联动价值）
    private(set) var selfDecidedApprovalIDs: Set<String> =
        AppPreferences.loadSelfDecidedApprovalIDs()
    /// 本地单一真源协调器（#38）：收口凭据/账本/发件箱/偏好边界
    private(set) var localStore: LocalStoreCoordinator

    /// 全局共享的枢纽 store（0.36.21，审批卡包）：聊
    /// 天内就地审批卡与枢纽审核段必须读同一份 /pending
    /// 数据、走同一个裁决动作（规格 §6），store 自此
    /// 由 AppState 持有单例、懒建；此前 AgentHubView
    /// 每次打开自建一份，聊天侧无从共享。审批终态回
    /// 调（刷新总览桥角标）仍由呈现枢纽的 ChatView 经
    /// AgentHubView 注入 store.onApprovalChanged
    /// 服务器作用域依赖容器（大厂 SessionScope 模式）：
    /// 统一托管当前服务器生命周期内的全部共享 Store，断开或切服时整包销毁重建。
    private var sessionScopeInstance: SessionScope?

    var sessionScope: SessionScope {
        if let existing = sessionScopeInstance { return existing }
        let scope = SessionScope(appState: self, isDemo: isDemo)
        sessionScopeInstance = scope
        return scope
    }

    /// 整包销毁当前服务器作用域内的全部共享 Store（断开连接或切换服务器时调用）
    func resetSessionScope() {
        pushRegistration.resetConnection()
        BoxMCPClientFactory.reset()
        sessionScopeInstance = nil
        invalidateModelCatalog()
    }

    /// 选择框瞬态覆盖层（总表 203／§441）：AppState
    /// 持有单例——聊天面（呈现/点选）与历史回补器
    /// （播种）共达；真源在服务端消息行，本层只持
    /// 呈现态，突变随条目/线程变更的重建趟消费
    let optionsOverlay = OptionsCardOverlay()

    /// 中枢卡片底层处理进度（§502 灰底根治）：写端
    /// HubCardHost、读端壳层 HubUnderlayTreatment 的
    /// 共享持有者（与 optionsOverlay 同式单例持有、
    /// 全 App 一份）；ChatView 呈现路径驱动——开页
    /// 置满格、关页落账同事务归零
    let hubCardProgress = HubCardProgress()

    func sharedHubStore() -> AgentHubStore {
        sessionScope.hubStore()
    }

    /// 全局共享的定时任务店（收口至 SessionScope）
    func sharedCronStore() -> CronStore {
        sessionScope.cronStore()
    }

    /// 全局共享的台账/任务/监测三店（收口至 SessionScope）
    func sharedLedgerStore() -> LedgerStore {
        sessionScope.ledgerStore()
    }

    func sharedKanbanStore() -> KanbanStore {
        sessionScope.kanbanStore()
    }

    func sharedMonitorsStore() -> MonitorsStore {
        sessionScope.monitorsStore()
    }

    func sharedIdeasStore() -> IdeasStore {
        sessionScope.ideasStore()
    }

    func sharedGoalsStore() -> GoalsStore {
        sessionScope.goalsStore()
    }

    /// 文件库名单店（收口至 SessionScope）
    func sharedLibraryListStore() -> LibraryListStore {
        sessionScope.libraryListStore()
    }

    /// 记一笔本人裁决（AgentHubStore.decide 成功落
    /// 账后调用；recordGone 等他人先裁的路径不记——
    /// 那类回执是「未读重要事件」、不归本人消账）
    func noteSelfDecision(recordID: String) {
        guard !recordID.isEmpty,
              !selfDecidedApprovalIDs.contains(recordID)
        else { return }
        selfDecidedApprovalIDs.insert(recordID)
        if selfDecidedApprovalIDs.count > 200 {
            selfDecidedApprovalIDs = Set(
                selfDecidedApprovalIDs.sorted().suffix(200)
            )
        }
        if let accountDefaults { AppPreferences.saveSelfDecidedApprovalIDs(selfDecidedApprovalIDs, defaults: accountDefaults) }
    }
    /// 云电脑接管态（0.10.0，P3 互斥的客户端半边）：
    /// BrowserFaceView 在接管开关变化时回写（施工图
    /// §4.3 产品层约定：Box 单桌面无锁原语，接管期间
    /// 暂停任务派发）。任务段据此禁用派发类动作并明示
    /// 原因；服务端真联动（派发层真暂停）待生产验收轮
    var boxTakeoverActive = false
    /// 智能体身份名（0.6.1 立、§253 改缓存镜像）：全
    /// 局唯一呈现出口——胶囊/抽屉/活动页三处显示名都
    /// 读这里。真值在服务端 SOUL、本机只存带时间戳
    /// 的缓存副本（AgentProfileStore.nameCache），本
    /// 属性是缓存的只读镜像；刷新链以 Dashboard 回
    /// 读整份替换缓存，App 改名走写穿（renameAgent）。
    /// 旧「档案名翻译当标题」（default→默认档案）与
    /// 本机改名覆盖两套口径均已退役
    var identityName: String? { agentProfileStore.cachedName }
    var identityNameResolved = false

    /// 身份名拉取：Dashboard 档案 SOUL ＋ AI 常改的工作区
    /// 文件（`SOUL.md` / `IDENTITY.md`）。AI 用文件工具改名
    /// 时往往只动后者，只读档案口会一直停在旧名（如「姐姐」）。

    /// 上次刷新尝试时刻（身份反映修复）：回前台/连接
    /// 成立/冷启与头像仓同步同拍刷新，30 秒内不重打
    var lastIdentityRefreshAt: Date?

    /// 智能体身份缓存（§253）：名字/头像的服务端单真
    /// 值在本机只剩带时间戳的缓存副本，全 App 露脸面
    /// 经下方收敛口读缓存，不再各自拼回落链、更不许
    /// 写死字面名
    private(set) var agentProfileStore: AgentProfileStore = {
        #if DEBUG
        if HostedAppTests.active {
            let namespace = "Hodie.Test.Profile." + UUID().uuidString
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(namespace, isDirectory: true)
            return AgentProfileStore(defaults: UserDefaults(suiteName: namespace)!, directory: directory)
        }
        #endif
        return AgentProfileStore()
    }()

    /// 上次头像仓同步尝试时刻（呈现跟随节流）：开枢
    /// 纽/开抽屉也成了触发点后防高频打仓，30 秒内不
    /// 重打（与身份名刷新同口径）
    var lastAvatarSyncAt: Date?

    /// 分享名片域名：只出 host（AgentServerHost 红线
    /// 口径）——读 Keychain 里的服务器地址串当场提取，
    /// 不缓存、不带出任何其他部分
    var serverShareHost: String? {
        AgentServerHost.extract(
            from: KeychainStore.read(account: CredentialKey.baseURL)
        )
    }

    /// 全 App 唯一导航真值（§305，横扫 A-03）：跨页
    /// 路由信箱群（0.4.0–§219 六代、约 20 字段）已整
    /// 组迁入 AppRouter，本类不再自持任何导航请求字
    /// 段——消费方一律经 appState.router 读写（字段
    /// 名与置位—消费—清零协议逐项不变、只换持有者）
    let router = AppRouter()
    /// 线程待发引用（§305）：草稿数据非导航，自顶层
    /// 迁出独立持有（见 PendingThreadQuotes），不随
    /// 路由走；写入/消费口径逐项不变
    let pendingQuotes = PendingThreadQuotes()
    /// 文件库内容修订号（§131）：打开页改名成功后递
    /// 增，文件页以此为 .task(id:) 键重聚合——改名
    /// 结果不在文件页留旧名残影。聊天交付落定／用户
    /// 附件发出后也经 noteFileLibraryChanged 递增。
    var fileLibraryRevision = 0
    /// 资源库内容变了（聊天交付／改名／删文件）：递
    /// 增修订号并失效名单店新鲜度，文件页 .task 重
    /// 跑时必真拉（与改名落点同拍）
    func noteFileLibraryChanged() {
        sharedLibraryListStore().invalidateFreshness()
        fileLibraryRevision += 1
    }

    /// 业务成功信号代次（0.36.20，§86.2）：HermesClient
    /// 任一业务请求收到 HTTP 响应即经回调递增，壳层观
    /// 察变化把在线判定清零回写（治 R4 双通道互不作证）
    private(set) var hermesBusinessSuccessTick = 0
    /// 网络路径恢复/切换代次（0.36.20，§86.4）：
    /// NetworkPathObserver 触发即递增——壳层据此立即
    /// 重探活、聊天页据此续对账；只是触发器，不携带
    /// 任何「离线」结论
    private(set) var networkPathEpoch = 0

    /// 业务成功信号落点（0.36.20）：只许主隔离上调
    func noteHermesBusinessSuccess() {
        hermesBusinessSuccessTick += 1
    }

    /// 路径变化落点（重连治本）：四分类直达
    /// gatewaySync 处置（lost 关/restored 重拨/
    /// replaced 换拨/verify 验活，抄 HQ）；epoch
    /// 只在恢复类递增供对账/drain 触发。
    func noteNetworkPathChange(_ change: GatewayPathChange) {
        gatewaySync.handlePathChange(change)
        switch change {
        case .restored, .replaced, .verify:
            networkPathEpoch += 1
        case .lost, .none:
            break
        }
    }

    init(client: HermesClientProtocol = HermesClient(), demoMode: DemoMode = .off) {
        self.realClient = client
        self.client = client
        isDemo = demoMode.isDemo
        // An authenticated account installs its durable stores during restore or login.
        let sideChatsStore = SideChatStore(persisted: false)
        let ledgerStore = SessionLedger(persisted: false)
        let runLedgerStore = RunLedgerStore(persisted: false)
        let turnStateStore = TurnStateStore(persisted: false)
        sideChats = sideChatsStore
        sessionLedger = ledgerStore
        runLedger = runLedgerStore
        turnState = turnStateStore
        localStore = LocalStoreCoordinator(
            sessionLedger: ledgerStore,
            sideChats: sideChatsStore,
            runLedger: runLedgerStore,
            turnState: turnStateStore,
            isPersisted: false
        )
        deviceSession = DeviceSessionController()
        // 第 67 条包二：删除协调器壳接线账本引擎——
        // 删除自此走账本单管线
        sessionDeletions.ledger = sessionLedger
        switch demoMode {
        case .connected:
            // 演示会话：地址只是展示数据，密钥由假客户端消化
            config = ServerConfig(rawInput: "https://your-hermes.example.com")
            // 演示口径：模型名与总览「当前配置」同为 deepseek-chat，
            // 三处展示（顶栏副题/抽屉服务器行/设置）一致；假客户端
            // 不校验模型名，生产路径的 modelID 取 Dashboard 模型目录
            modelID = "deepseek-chat"
            defaultModel = "deepseek-chat"
            availableModels = ["deepseek-chat", "deepseek-flash", "deepseek-v4-pro"]
            gatewayAliases = ["hermes-agent"]
            phase = .connected
        case .connectPage:
            // 停在连接页：保持未连接，字段预填在 ConnectView 侧
            break
        case .off:
            restore()
        }
        // 0.36.20（§86.2/§86.4）：连接稳固两路信号接线
        // ——必须在全部存储属性初始化完成后（self 完整
        // 成立后才许把 self 装进弱盒）。回调都从非隔离
        // 域（URLSession 队列/monitor 队列）触发、只许
        // 经 Task 显式跳回主隔离写计数；@Sendable 闭包
        // 不直接捕获本类，经 @unchecked Sendable 弱盒
        // 转手（盒内只持 weak 引用）
        if !demoMode.isDemo {
            // §153：回读本会话模型账——init 内调 self
            // 方法须在全部存储属性初始化之后（二轮 CI
            // 实证：前置调用报 self 未完全初始化）
            loadSessionModelChoices()
        }
        let signalBox = WeakAppStateBox(self)
        OneDayNetworkTransport.shared.onNetworkDiagnostic = { line in
            ChatDiagTrace.record(line)
        }
        if let hermesClient = client as? HermesClient {
            hermesClient.onTransportSuccess = {
                Task { @MainActor in
                    signalBox.value?.noteHermesBusinessSuccess()
                }
            }
        }
        NetworkPathObserver.shared.start { change in
            Task { @MainActor in
                signalBox.value?.noteNetworkPathChange(change)
            }
        }
        chatEngine.appState = self
    }

    // MARK: - 启动恢复

    /// 仅凭独立 API 服务的密钥无法签发聊天票据。保留原地址，等待面板登录。
    private func restore() {
        // Keychain 读不到 ≠ 没存过（抄 HQ unavailable
        // 档）：不进登录页，回前台重读；登录页呈现
        // 必须等凭据结论，不许先闪登录再 refresh。
        guard let stored = KeychainStore.restoreSnapshot(read: KeychainStore.readResult(account:)) else {
            phase = .keychainUnavailable
            return
        }
        guard let base = stored[CredentialKey.baseURL], var config = ServerConfig(rawInput: base) else {
            phase = .needsConnection
            return
        }
        func value(_ key: String) -> String {
            stored[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let storedKey = value(CredentialKey.apiKey)
        let storedPassword = value(CredentialKey.password)
        let storedSession = KeychainStore.decodePasswordSession(stored[CredentialKey.passwordSession])
        guard !storedPassword.isEmpty || storedSession != nil else {
            phase = .needsConnection
            return
        }
        let storedUsername = value(CredentialKey.username)
        config.username = storedUsername.isEmpty ? nil : storedUsername
        self.config = config
        if !storedKey.isEmpty { sessionAPIKey = storedKey }
        if let storedSession {
            passwordSession = storedSession
            sessionAPIKey = storedSession.accessToken
            // 双存清理（S4）：已采纳密码会话，旧 api.key
            // 与 adopt 同口径删净，防直读 api.key 的属主
            // 计算继续用旧值。仅 username 在场时删——
            // 属主按 username 计才稳定；无 username 时
            // 属主按钥哈希，删钥会换格子孤儿化本地数据
            if !storedUsername.isEmpty, !storedKey.isEmpty {
                KeychainStore.delete(account: CredentialKey.apiKey)
            }
        }
        if !storedPassword.isEmpty { sessionPassword = storedPassword }
        if UserDefaults.standard.string(forKey: Self.legacyChatOwnerKey) == nil {
            let verified = !storedUsername.isEmpty && storedUsername == lastDashboardUsername && base == lastConnectedBaseURL
            UserDefaults.standard.set(verified ? config.localAccountID(gatewayKey: storedKey) : "unassigned", forKey: Self.legacyChatOwnerKey)
        }
        activateChatAccount(config, key: storedKey)
        if lastConnectedBaseURL == nil {
            lastConnectedBaseURL = config.baseString
            UserDefaults.standard.set(
                config.baseString,
                forKey: "oneday.lastConnectedBaseURL"
            )
        }
        phase = .connected
        // 冷启：cookie 先回装 jar，首张票据顺带验证
        // 会话（抄 HQ）；AT 临期才后台并行续期，
        // 无 bootstrap 探钥/重登串行链挡连接。
        restoreSessionCookiesFromKeychain()
        renewSessionAlongsideIfNeeded()
    }

    /// Keychain unavailable 回前台重读恢复。
    func retryRestoreIfKeychainUnavailable() {
        guard phase == .keychainUnavailable else { return }
        restore()
        if phase == .connected {
            startGatewaySyncIfNeeded()
            gatewaySync.enterForeground()
        }
    }

    /// 续期不挡路（抄 HQ renew-alongside）：AT
    /// 剩寿不足 5 分钟才后台 refresh，请求照发；
    /// 无临期信息不盲刷（票据 401 时 refresh 兜底）。
    func renewSessionAlongsideIfNeeded() {
        guard !isDemo, phase == .connected,
              let session = passwordSession
                ?? KeychainStore.readPasswordSession(),
              let expiresAt = session.expiresAt,
              expiresAt - Date().timeIntervalSince1970 < 300
        else { return }
        Task { @MainActor [weak self] in
            _ = await self?
                .refreshGatewayAPIKeySilentlyIfPossible()
        }
    }

    /// 当前 Bearer 凭据可能是短期访问令牌，不应作为长期密钥保存。
    var apiKey: String? {
        // 演示假值：只会被递给 DemoHermesClient，不出设备
        if isDemo { return "demo-api-key" }
        if let sessionAPIKey, !sessionAPIKey.isEmpty { return sessionAPIKey }
        if let stored = KeychainStore.read(account: CredentialKey.apiKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !stored.isEmpty {
            sessionAPIKey = stored
            return stored
        }
        if let session = passwordSession
            ?? KeychainStore.readPasswordSession(),
           !session.accessToken.isEmpty {
            passwordSession = session
            sessionAPIKey = session.accessToken
            return session.accessToken
        }
        return nil
    }

    /// 密码会话落盘：内存＋Keychain，AT 镜像进
    /// sessionAPIKey；新服模式删旧 api.key 防双账。
    func adoptPasswordSession(
        _ tokens: PasswordSessionTokens, deleteStoredAPIKey: Bool = false
    ) {
        passwordSession = tokens
        sessionAPIKey = tokens.accessToken
        credentialsGraceUntil = Date().addingTimeInterval(180)
        if !isDemo {
            KeychainStore.savePasswordSession(tokens)
            if deleteStoredAPIKey {
                KeychainStore.delete(account: CredentialKey.apiKey)
            }
            if let config {
                client.restorePasswordSessionCookies(
                    config: config, tokens: tokens)
            }
        }
    }

    private var password: String? {
        if isDemo { return "demo-password" }
        if let sessionPassword, !sessionPassword.isEmpty { return sessionPassword }
        if let stored = KeychainStore.read(account: CredentialKey.password)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !stored.isEmpty {
            sessionPassword = stored
            return stored
        }
        return nil
    }

    /// 当前是否已保存面板密码（用于判断是否可走单密码自动换票自愈）
    var hasSavedPassword: Bool {
        guard !isDemo else { return false }
        if let pwd = password, !pwd.isEmpty { return true }
        return false
    }

    /// 判断是否保存了 Dashboard 访问与刷新令牌。
    var hasPasswordSession: Bool {
        guard !isDemo else { return false }
        return passwordSession != nil
            || KeychainStore.readPasswordSession() != nil
    }

    /// Dashboard 鉴权是否在场（密码会话或可静默重登的已存密码）：
    /// WS 聊天与插件/dashboard 产品面只认它，不需要网关钥匙。
    var hasDashboardAuth: Bool {
        if isDemo { return true }
        if passwordSession != nil || KeychainStore.readPasswordSession() != nil {
            return true
        }
        return hasSavedPassword
    }

    #if DEBUG
    /// 仅供离线测试搭建账号切换和发送队列场景，不接受真实网络客户端。
    func connect(config: ServerConfig, password: String, apiKey: String) async throws {
        guard !(client is HermesClient) else { throw HermesError.sessionExpired }
        try await client.login(config: config, username: config.username ?? "", password: password)
        try await connectDirect(config: config, apiKey: apiKey)
        // The account-switch fixture uses unique .invalid hosts. Exercise the
        // real scoped stores without changing the last signed-in dashboard.
        if HostedAppTests.active, config.host.hasSuffix(".invalid") {
            let previous = chatAccountID
            activateChatAccount(config, key: apiKey)
            if previous != chatAccountID { purgePreviousServerState() }
        }
        sessionPassword = password
    }

    func connectDirect(config: ServerConfig, apiKey: String) async throws {
        guard !(client is HermesClient) else { throw HermesError.sessionExpired }
        _ = try await client.health(config: config)
        // This DEBUG entry only accepts fixture clients. Never activate a live
        // storage namespace or replace the dashboard used by the login screen.
        authExpiredNotice = nil
        lastConnectedBaseURL = config.baseString
        self.config = config
        sessionAPIKey = apiKey
        sessionPassword = "fixture"
        phase = .connected
        noteCredentialsRecovered()
    }
    #endif

    // MARK: - 引导四步连接（欢迎/登录/连接中/成功面）

    func connectWithPassword(
        config: ServerConfig,
        username: String,
        password: String,
        onStep: @escaping (OnboardingStep) -> Void = { _ in }
    ) async throws -> ConnectionServiceInfo {
        var step: OnboardingStep = .serverReachable
        do {
            onStep(step)
            let started = Date()
            let health = try await client.health(config: config)
            guard ServiceHealth.from(health: health) == .up else {
                throw HermesError.healthCheckFailed(status: 200)
            }
            let latencyMs = Int(
                Date().timeIntervalSince(started) * 1000
            )
            step = .credentialValid
            onStep(step)
            let sessionTokens = isDemo ? nil : try await client
                .loginPasswordSession(
                    config: config, username: username,
                    password: password
                )
            step = .serviceInfo
            onStep(step)
            // 密码登录只认 Dashboard 会话；模型目录不可读不阻止聊天。
            if !isDemo, sessionTokens == nil {
                // 兼容仅返回会话 Cookie 的 Dashboard，必须由同一服务确认已登录。
                try await client.validateDashboardSession(config: config)
            }
            let catalog = try? await client.modelOptionsRaw(config: config)
            let options = catalog.map { ModelCatalog.extractModelIDs(from: $0) }
            let hasDefaultModel = catalog.flatMap { value -> Bool? in
                guard case .object(let fields) = value,
                      fields["model"] != nil || fields["providers"] != nil else { return nil }
                let assignment = MainModelAssignment.parse(optionsRoot: value, providerNames: [])
                return assignment.model?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            }
            var connectedConfig = config
            connectedConfig.username = username
            prepareForConnectedServer(
                connectedConfig, key: ""
            )
            self.config = connectedConfig
            modelID = options?.first ?? "hermes-agent"
            sessionPassword = password
            if !isDemo {
                KeychainStore.save(
                    connectedConfig.baseString,
                    account: CredentialKey.baseURL
                )
                KeychainStore.save(
                    username, account: CredentialKey.username
                )
                rememberDashboardUsername(username)
                KeychainStore.save(
                    password, account: CredentialKey.password
                )
            }
            if let sessionTokens {
                adoptPasswordSession(
                    sessionTokens, deleteStoredAPIKey: true
                )
            } else if !isDemo {
                passwordSession = nil
                sessionAPIKey = nil
                KeychainStore.deletePasswordSession()
                KeychainStore.delete(account: CredentialKey.apiKey)
            }
            noteCredentialsRecovered()
            return ConnectionServiceInfo(
                host: connectedConfig.host,
                hermesVersion: health.version,
                modelCount: options?.count,
                latencyMs: latencyMs, hasDefaultModel: hasDefaultModel
            )
        } catch {
            throw OnboardingFailure.classify(step: step, error: error)
        }
    }

    /// 引导成功面「开始聊天」：凭据已落盘、config 已备，
    /// 翻连接态进主界面，并广播凭据恢复让发件箱立刻排空。
    func activatePreparedConnection() {
        guard config != nil else { return }
        phase = .connected
        noteCredentialsRecovered()
        restoreSessionCookiesFromKeychain()
        renewSessionAlongsideIfNeeded()
    }

    /// 明确测试 Dashboard 会话，避免消耗 WS 的一次性票据。
    func retestConnection(onStep: @escaping (ProbeStep) -> Void = { _ in }) async throws {
        guard let config else { throw HermesError.sessionExpired }
        let generation = accountGeneration
        onStep(.health)
        let health = try await client.health(config: config)
        guard generation == accountGeneration, self.config == config else { throw CancellationError() }
        guard ServiceHealth.from(health: health) == .up else {
            throw HermesError.healthCheckFailed(status: 200)
        }
        onStep(.login)
        try await validateDashboardSession()
        guard generation == accountGeneration, self.config == config else { throw CancellationError() }
        noteCredentialsRecovered()
    }

    /// 面板账号解析：config → 钥匙串；供静默重登与服务器页共用。
    func resolvedDashboardUsername() -> String {
        let fromConfig = config?.username?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !fromConfig.isEmpty { return fromConfig }
        let fromKeychain = KeychainStore.read(account: CredentialKey.username)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !fromKeychain.isEmpty { return fromKeychain }
        return lastDashboardUsername?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// 记住面板账号，供下次打开回填。主动退出也不清，只有用户改成别的账号才覆盖。
    func rememberDashboardUsername(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastDashboardUsername = trimmed
        #if DEBUG
        if HostedAppTests.active { return }
        #endif
        UserDefaults.standard.set(trimmed, forKey: "oneday.lastDashboardUsername")
    }

    func readDashboardConfig() async throws -> [String: JSONValue] {
        try await performAdmin { client, config in
            try await client.rawConfig(config: config)
        }
    }

    func applyDashboardConfig(_ changes: [String: JSONValue]) async throws {
        try await performAdmin { client, config in
            try await client.updateConfig(config: config, newConfig: changes)
        }
    }

    // MARK: - 跨服务器数据隔离与认证失效全局熔断

    private static func normalizedServerKey(_ raw: String) -> String {
        ServerConfig(rawInput: raw)?.canonicalAddress ?? raw
    }

    private func activateChatAccount(_ config: ServerConfig, key: String) {
        let id = config.localAccountID(gatewayKey: key)
        let legacy = UserDefaults.standard.string(forKey: Self.legacyChatOwnerKey) == id
        ServerStorageScope.shared.activate(namespace: legacy ? ServerStorageScope.serverHash(for: config.baseString) : id)
        FileDownloadStore.shared.activateCurrentAccount()
        guard chatAccountID != id else { return }
        let defaults = legacy ? UserDefaults.standard : UserDefaults(suiteName: "oneday.chat." + id)!
        installChatStores(defaults: defaults, keyPrefix: legacy ? "" : id + ".")
        agentProfileStore = AgentProfileStore(
            defaults: defaults,
            directory: legacy ? nil : ServerStorageScope.shared.applicationSupportDirectory(subdirectory: "AgentProfile")
        )
        chatAccountID = id
    }

    private func installChatStores(defaults: UserDefaults?, keyPrefix: String) {
        accountGeneration = UUID()
        DeliveryStore.shared.resetForAccountChange()
        // 旧账号的一次性票据与已订阅的 socket 均不能跨账号复用。
        gatewayTicketTask?.cancel()
        gatewayTicketTask = nil
        gatewaySync.stop()
        gatewayReadyEpoch = 0
        gatewayAuthIssue = nil
        refreshFailureCount = 0
        refreshRestUntil = nil
        pendingSnapshotSessionIDs.removeAll()
        chatProcessVisibility = .init(showReasoning: false)
        accountDefaults = defaults
        loadSessionModelChoices()
        selfDecidedApprovalIDs = defaults.map { AppPreferences.loadSelfDecidedApprovalIDs(defaults: $0) } ?? []
        lifecycleGate.reset()
        pendingLifecycleTrigger = nil
        pendingLifecycleReconcileSessions = nil
        appRunReconcileGate.reset()
        for task in backgroundRunWatchers.values { task.cancel() }
        backgroundRunWatchers.removeAll()
        runningThreadIDs = []
        unreadThreadIDs = []
        chatEngine.reset()
        tailSyncInFlightThreadIDs = []
        silentGatewayKeyRefreshTask?.cancel()
        silentGatewayKeyRefreshTask = nil
        silentReloginTask?.cancel()
        silentReloginTask = nil
        sessionLedger = SessionLedger(defaults: defaults, identityStore: defaults == nil ? MemoryIdentityValueStore() : KeychainIdentityValueStore(prefix: keyPrefix))
        sideChats = SideChatStore(defaults: defaults)
        runLedger = RunLedgerStore(defaults: defaults)
        turnState = TurnStateStore(defaults: defaults)
        localStore = LocalStoreCoordinator(sessionLedger: sessionLedger, sideChats: sideChats,
                                          runLedger: runLedger, turnState: turnState, isPersisted: defaults != nil)
        sessionDeletions.ledger = sessionLedger
    }

    private func prepareForConnectedServer(_ newConfig: ServerConfig, key: String) {
        #if DEBUG
        if HostedAppTests.active {
            authExpiredNotice = nil
            lastConnectedBaseURL = newConfig.baseString
            return
        }
        #endif
        authExpiredNotice = nil
        if !isDemo {
            let defaults = UserDefaults.standard
            if defaults.string(forKey: Self.legacyChatOwnerKey) == nil {
                defaults.set("unassigned", forKey: Self.legacyChatOwnerKey)
            }
            let oldNamespace = ServerStorageScope.shared.activeHash
            activateChatAccount(newConfig, key: key)
            if oldNamespace != ServerStorageScope.shared.activeHash {
                purgePreviousServerState()
            }
        }
        lastConnectedBaseURL = newConfig.baseString
        if !isDemo {
            UserDefaults.standard.set(
                newConfig.baseString,
                forKey: "oneday.lastConnectedBaseURL"
            )
        }
    }

    /// 切换当前界面的派生状态；聊天数据库与发件箱由账号独立持有。
    private func purgePreviousServerState() {
        resetSessionScope()
        ChatFileStore.shared.resetForServerSwitch()
        FileThumbnailStore.shared.resetForServerSwitch()
        FileMetadataStore.shared.resetForServerSwitch()
        MCPBudgetStore.shared.resetForServerSwitch()
        FilePinStore.shared.resetForServerSwitch()
        sessionTitles.resetForServerSwitch()
        router.resetForServerSwitch()
        AgentAvatarSync.resetForServerSwitch()
        StarterSuggestionsAssembly.resetForServerSwitch()
        ResidentSubagentStore.shared.resetForServerSwitch()
        ToolApprovalPolicyStore.shared.resetForServerSwitch()

        identityNameResolved = false
        lastIdentityRefreshAt = nil
        lastAvatarSyncAt = nil
        defaultModel = nil
        availableModels = []
        chatModelGroups = []
        gatewayAliases = []
        dashboardCapabilities = nil
        providerModelTotal = nil
        hubRecentToolDecisions = []
        liveActivityPhrase = nil
        agentStatusPhrase = nil

    }

    /// 认证失效全局熔断（大厂软登出）：
    /// 仅在「密码已被服务器明确拒绝」时清密码/密钥并回登录页；
    /// 保留地址与用户名便于重填。瞬时 401 / cookie 过期走静默换票，
    /// 不应调用本方法——否则会把用户误踢回欢迎引导。
    func handleAuthenticationExpired(
        reason: String = "服务器密码或登录状态已失效，请重新登录"
    ) {
        guard !isDemo, phase == .connected else { return }
        // 刚验证成功的宽限期 / 会话仍持有对话钥：
        // 后台并发 401 不得清空刚写入的密码/密钥
        // （否则「图二验证成功 → 点测试又变图一缺钥」）
        if let grace = credentialsGraceUntil, Date() < grace {
            gatewayAuthIssue = .adminTransient
            return
        }
        if let key = sessionAPIKey, !key.isEmpty {
            gatewayAuthIssue = .adminTransient
            return
        }
        if let currentConfig = config {
            lastConnectedBaseURL = currentConfig.baseString
            UserDefaults.standard.set(
                currentConfig.baseString,
                forKey: "oneday.lastConnectedBaseURL"
            )
            client.clearCookies(config: currentConfig)
        }
        authExpiredNotice = reason
        sessionAPIKey = nil
        sessionPassword = nil
        // 密码会话同批清（S4）：不清则 apiKey 计算属性
        // 还能从旧 AT 复活，熔断等于没熔
        passwordSession = nil
        credentialsGraceUntil = nil
        KeychainStore.delete(account: CredentialKey.password)
        KeychainStore.delete(account: CredentialKey.apiKey)
        KeychainStore.deletePasswordSession()
        resetSessionScope()
        leaveChatAccount()
        config = nil
        phase = .needsConnection
    }

    private func performSilentReloginSingleFlight(
        config: ServerConfig,
        password: String
    ) async -> SilentReloginOutcome {
        if let existing = silentReloginTask {
            return await existing.value
        }
        let generation = accountGeneration
        let task = Task<SilentReloginOutcome, Never> { @MainActor in
            guard self.accountGeneration == generation else { return .transientError(CancellationError()) }
            do {
                try await self.client.login(
                    config: config,
                    username: self.resolvedDashboardUsername(),
                    password: password
                )
                return .succeeded
            } catch let error as HermesError {
                switch error {
                case .loginRejected, .apiKeyRejected, .sessionExpired:
                    return .authRejected
                default:
                    if error.isHTTPUnauthorized {
                        return .authRejected
                    }
                    return .transientError(error)
                }
            } catch {
                return .transientError(error)
            }
        }
        silentReloginTask = task
        let outcome = await task.value
        guard accountGeneration == generation else { return .transientError(CancellationError()) }
        silentReloginTask = nil
        return outcome
    }

    // MARK: - 会话接口（自动重登＋认证失效全局熔断）

    /// 管理面统一通道：拿当前配置执行操作，遇 401 先单飞静默重登再重试一次；
    /// 若服务端拒绝登录（如密码已改）或重试仍 401，立即触发全局熔断退回登录页，
    /// 避免停留在坏会话里反复报登录状态失败。
    func performAdmin<T>(
        _ operation: (HermesClientProtocol, ServerConfig) async throws -> T
    ) async throws -> T {
        let generation = accountGeneration
        guard let config else {
            throw HermesError.sessionExpired
        }
        do {
            let result = try await operation(client, config)
            guard generation == accountGeneration, self.config == config else { throw CancellationError() }
            return result
        } catch let error as HermesError where error.isHTTPUnauthorized {
            guard generation == accountGeneration, self.config == config else { throw CancellationError() }
            // refresh 优先（抄 HQ 票据步：401→单飞
            // refresh→重试一次）：会话多半只是 AT
            // 过期/cookie 没回装，不许先走全套密码
            // 重登（2026-12-12 后台实证 refresh 一次
            // 过、全程无 password-login）。
            restoreSessionCookiesFromKeychain()
            if await refreshGatewayAPIKeySilentlyIfPossible() != nil {
                guard generation == accountGeneration, self.config == config else { throw CancellationError() }
                let result = try await operation(client, config)
                guard generation == accountGeneration, self.config == config else { throw CancellationError() }
                return result
            }
            guard generation == accountGeneration, self.config == config else { throw CancellationError() }
            guard let password else {
                // 仅身份与 WS 票据接口可报告聊天登录失效。
                throw HermesError.sessionExpired
            }
            let outcome = await performSilentReloginSingleFlight(config: config, password: password)
            guard generation == accountGeneration, self.config == config else { throw CancellationError() }
            switch outcome {
            case .succeeded:
                // 网关沿用本次重登签发的密码会话。
                _ = await syncAPIKeyFromDashboardSessionIfPossible()
                guard generation == accountGeneration, self.config == config else { throw CancellationError() }
                let result = try await operation(client, config)
                guard generation == accountGeneration, self.config == config else { throw CancellationError() }
                return result
            case .authRejected:
                handleAuthenticationExpired(
                    reason: "服务器密码已变更或登录凭证已失效，请重新登录"
                )
                throw HermesError.sessionExpired
            case .transientError(let underlying):
                throw underlying
            }
        }
    }

    // MARK: - 大厂架构：单密码网关 401 自动换票自愈 + 双面联合探活 + 凭据恢复事件广播

    /// 凭据恢复广播单点：清网关常驻修复条、清所有因 authRejected 钉死的发件箱记录、
    /// 并递增恢复代次通知 ChatView 立即自动排空之前卡住的待发消息。
    func noteCredentialsRecovered() {
        gatewayAuthIssue = nil
        turnState.clearAuthRejectedRecords()
        credentialsRecoveredEpoch += 1
        // drain 挂连接层（七件之4）：凭据恢复即在连
        // 接层排空，不等聊天页 onChange
        chatEngine.drainFromConnectionLayer()
    }

    /// Dashboard 会话已有效时采纳密码会话（不再 reveal 网关钥匙）。
    /// 供静默重登成功后共用；无会话返回 nil。
    @discardableResult
    func syncAPIKeyFromDashboardSessionIfPossible() async -> String? {
        guard !isDemo, let config else { return nil }
        guard let tokens = client.currentPasswordSession(config: config) else { return nil }
        adoptPasswordSession(tokens, deleteStoredAPIKey: true)
        return tokens.accessToken
    }

    /// 单飞恢复登录态，优先轮换 Dashboard 会话，过期时尝试保存的密码。
    @discardableResult
    func refreshGatewayAPIKeySilentlyIfPossible() async -> String? {
        guard !isDemo, config != nil else { return nil }
        if let existing = silentGatewayKeyRefreshTask {
            return await existing.value
        }
        if let restUntil = refreshRestUntil,
           Date() < restUntil {
            return nil
        }
        let generation = accountGeneration
        let task = Task<String?, Never> { @MainActor in
            guard self.accountGeneration == generation else { return nil }
            if let session = self.passwordSession
                ?? KeychainStore.readPasswordSession(),
               let config = self.config {
                do {
                    let next = try await self.client.refreshPasswordSession(config: config, tokens: session)
                    guard self.accountGeneration == generation, self.config == config else { return nil }
                    self.adoptPasswordSession(next, deleteStoredAPIKey: true)
                    self.gatewayAuthIssue = nil
                    self.refreshFailureCount = 0
                    self.refreshRestUntil = nil
                    return next.accessToken
                } catch HermesError.sessionExpired {
                    guard self.accountGeneration == generation, self.config == config,
                          let password = self.password, !password.isEmpty else {
                        self.noteRefreshFailure()
                        return nil
                    }
                    let user = self.resolvedDashboardUsername()
                    guard let tokens = try? await self.client.loginPasswordSession(
                        config: config, username: user, password: password
                    ), self.accountGeneration == generation, self.config == config else {
                        self.noteRefreshFailure()
                        return nil
                    }
                    self.adoptPasswordSession(tokens, deleteStoredAPIKey: true)
                    self.gatewayAuthIssue = nil
                    self.refreshFailureCount = 0
                    self.refreshRestUntil = nil
                    return tokens.accessToken
                } catch {
                    self.noteRefreshFailure()
                    return nil
                }
            }
            // 无密码会话可恢复：纯 Dashboard cookie
            // 仍可签 WS 票据，不冒充登录态。
            return nil
        }
        silentGatewayKeyRefreshTask = task
        let result = await task.value
        guard accountGeneration == generation else { return nil }
        silentGatewayKeyRefreshTask = nil
        // 鉴权自愈成功即连接层排空（七件之4），不靠
        // 聊天页横幅 task 触发 drain
        if result != nil { chatEngine.drainFromConnectionLayer() }
        return result
    }

    private func noteRefreshFailure() {
        refreshFailureCount += 1
        let rest: Double = switch refreshFailureCount {
        case 1: 5
        case 2: 15
        case 3: 30
        default: 60
        }
        refreshRestUntil = Date().addingTimeInterval(rest)
    }

    /// 仅供独立的记忆、诊断等接口使用。此类接口的权限不代表聊天登录状态。
    func performGateway<T>(
        _ operation: (HermesClientProtocol, ServerConfig, String) async throws -> T
    ) async throws -> T {
        let generation = accountGeneration
        guard let config else { throw HermesError.sessionExpired }
        guard let key = apiKey, !key.isEmpty else { throw HermesError.apiKeyRejected }
        let result = try await operation(client, config, key)
        guard generation == accountGeneration, self.config == config else { throw CancellationError() }
        return result
    }

    private func noteDashboardAuthFailureIfNeeded(_ failure: Error) {
        guard phase == .connected, let error = failure as? HermesError else { return }
        switch error {
        case .sessionExpired, .loginRejected: break
        default: guard error.isHTTPUnauthorized else { return }
        }
        gatewayAuthIssue = .adminSessionExpired
    }

    func validateDashboardSession() async throws {
        let generation = accountGeneration
        restoreSessionCookiesFromKeychain()
        do {
            try await performAdmin { client, config in
                try await client.validateDashboardSession(config: config)
            }
        } catch {
            if generation == accountGeneration {
                noteDashboardAuthFailureIfNeeded(error)
            }
            throw error
        }
    }

    /// 日常重连在 WS 握手时验证会话。只有用户主动修复才另查 Dashboard 身份。
    @discardableResult
    func verifyGatewayReadinessIfNeeded(force: Bool = false) async -> Bool {
        if isDemo { return true }
        guard phase == .connected, config != nil else { return false }
        if gatewaySync.isConnected && gatewaySync.isReady {
            gatewayAuthIssue = nil
            return true
        }
        if force {
            let owner = accountGeneration
            do {
                try await validateDashboardSession()
            } catch {
                return false
            }
            guard owner == accountGeneration, phase == .connected else { return false }
            noteCredentialsRecovered()
        }
        startGatewaySyncIfNeeded()
        return gatewayAuthIssue == nil && !gatewaySync.sendUnsupported
    }

    /// §368 载入时刻＋配置键（CronStore 的 hasLoaded/
    /// loadedForConfig 范本再加时刻件，凑成新鲜判定三
    /// 件套）；internal 供钉测拨时刻模拟过期
    // Do not show a different account's cached process details during a switch.
    var chatProcessVisibility = ChatProcessVisibility(showReasoning: false)
    var modelCatalogLoadedAt: Date?
    var modelCatalogLoadedForConfig: String?
    /// §368 失效代次：写/强制刷新递增；一轮载入只服
    /// 务于它的起始代次——载入期间被失效的轮次，落地
    /// 也不算新鲜
    var modelCatalogEpoch = 0
    var modelCatalogLoadedEpoch = -1
    var modelCatalogAttemptEpoch = -1
    /// §368 单飞句柄：并发触发搭同一轮，不各拉各的
    var modelCatalogLoadTask: Task<Void, Never>?

    // MARK: - 断开

    /// 断开连接：清 Keychain 与该服务器 cookie，回连接页。
    /// 本地聊天记录保留（是用户数据，删除口子在聊天页历史里）。
    // MARK: - 免服务器交互体验模式

    /// 进入交互体验模式（连接页「先体验一下」）：
    /// 切换为只读冻结的 DemoHermesClient，配合根层独立内存 SwiftData 容器，
    /// 绝不读写 Keychain，也不污染本机真实服务器数据。
    private func leaveChatAccount() {
        chatAccountID = nil
        installChatStores(defaults: nil, keyPrefix: "")
        ServerStorageScope.shared.activate(namespace: "signed-out")
        FileDownloadStore.shared.activateCurrentAccount()
        agentProfileStore = AgentProfileStore(defaults: UserDefaults(suiteName: "oneday.profile.signed-out")!, directory: ServerStorageScope.shared.cachesDirectory(subdirectory: "AgentProfile"))
        ChatFileStore.shared.resetForServerSwitch()
        FileMetadataStore.shared.resetForServerSwitch()
        FileThumbnailStore.shared.resetForServerSwitch()
    }

    func enterInteractiveDemo() {
        guard !isDemo else { return }
        resetSessionScope()
        leaveChatAccount()
        client = DemoHermesClient()
        isDemo = true
        isInteractiveDemo = true
        config = ServerConfig(rawInput: "https://your-hermes.example.com")
        modelID = "deepseek-chat"
        defaultModel = "deepseek-chat"
        availableModels = ["deepseek-chat", "deepseek-flash", "deepseek-v4-pro"]
        gatewayAliases = ["hermes-agent"]
        gatewayAuthIssue = nil
        authExpiredNotice = nil
        phase = .connected
    }

    /// 退出交互体验模式并返回连接页：恢复真实网络客户端，完全不触碰 Keychain。
    func exitInteractiveDemo() {
        guard isInteractiveDemo else { return }
        resetSessionScope()
        client = realClient
        isDemo = false
        isInteractiveDemo = false
        sessionAPIKey = nil
        sessionPassword = nil
        credentialsGraceUntil = nil
        config = nil
        defaultModel = nil
        availableModels = []
        chatModelGroups = []
        gatewayAliases = []
        dashboardCapabilities = nil
        phase = .needsConnection
    }

    func disconnect() {
        gatewaySync.stop()
        if isInteractiveDemo {
            exitInteractiveDemo()
            return
        }
        if isDemo {
            // 演示模式只复位状态：不动 Keychain、不清 cookie
            resetSessionScope()
            sessionAPIKey = nil
            sessionPassword = nil
            credentialsGraceUntil = nil
            config = nil
            phase = .needsConnection
            return
        }
        if let config {
            let tokens = passwordSession
                ?? KeychainStore.readPasswordSession()
            let client = self.client
            let pushInstallation = pushRegistration.detachForLogout()
            Task {
                await client.logoutPasswordSession(
                    config: config, tokens: tokens, pushInstallation: pushInstallation
                )
            }
            client.clearCookies(config: config)
        }
        passwordSession = nil
        resetSessionScope()
        sessionAPIKey = nil
        sessionPassword = nil
        credentialsGraceUntil = nil
        KeychainStore.clearAll()
        leaveChatAccount()
        config = nil
        phase = .needsConnection
    }
}

// MARK: - System 6 & 7: 集中式能力协商中心与统一生命周期编排器

import SwiftData

extension AppState {
    /// 可选能力随 Dashboard 配置刷新，不额外发请求，不从旧账号取缓存。
    func updateDashboardCapabilities(_ raw: JSONValue?) {
        guard let raw, let data = try? JSONEncoder().encode(raw) else {
            dashboardCapabilities = nil
            return
        }
        dashboardCapabilities = try? JSONDecoder().decode(CapabilitiesResponse.self, from: data)
    }

    var connectedDashboardCapabilities: CapabilitiesResponse? {
        guard !isDemo, phase == .connected else { return nil }
        return dashboardCapabilities
    }

    /// 全局生命周期有向编排器（System 7: AppLifecycleCoordinator）：
    /// 统一收口回前台、冷启、网络恢复与后台哨兵终态回铃，严格按 DAG 顺序执行：
    /// 1) 凭据自愈 -> 2) 能力协商 -> 3) 身份刷新 -> 4) 会话账本对账 -> 5) Run 全量对账 -> 6) 口味待发箱补投
    func runLifecycleOrchestrationPass(
        trigger: String,
        modelContext: ModelContext,
        reconcileSessions: ( () async -> Void)? = nil
    ) async {
        guard phase == .connected else { return }
        let generation = accountGeneration
        // 运行期新触发合并成一次补跑（最新标签/闭包
        // 为准），不再因在飞或回前台节流被丢弃——
        // 节流窗内的数据变化同样要对账
        guard lifecycleGate.request() else {
            pendingLifecycleTrigger = trigger
            if let reconcileSessions {
                pendingLifecycleReconcileSessions =
                    reconcileSessions
            }
            return
        }
        var currentTrigger = trigger
        var currentReconcileSessions = reconcileSessions
        while true {
            await performLifecycleOrchestrationPass(
                trigger: currentTrigger,
                modelContext: modelContext,
                generation: generation,
                reconcileSessions: currentReconcileSessions
            )
            // 换账号时闸已由 installChatStores 重置，
            // 旧轮次不再碰新账号的闸
            guard generation == accountGeneration else { return }
            switch lifecycleGate.finishPass(success: true) {
            case .done:
                pendingLifecycleTrigger = nil
                pendingLifecycleReconcileSessions = nil
                return
            case .rerun:
                currentTrigger = pendingLifecycleTrigger
                    ?? currentTrigger
                currentReconcileSessions =
                    pendingLifecycleReconcileSessions
                    ?? currentReconcileSessions
                pendingLifecycleTrigger = nil
                pendingLifecycleReconcileSessions = nil
            }
        }
    }

    private func performLifecycleOrchestrationPass(
        trigger: String,
        modelContext: ModelContext,
        generation: UUID,
        reconcileSessions: (() async -> Void)?
    ) async {
        guard phase == .connected else { return }
        ChatDiagTrace.record("LifecycleCoordinator pass trigger=\(trigger)")
        // Let the ticket and hello go first after a long suspension. Secondary
        // refreshes must not compete with the first send on a newly opened connection.
        if trigger == "sceneActive", gatewaySync.resumingAfterPause {
            _ = await gatewaySync.awaitConnectionReady(seconds: 5)
            guard generation == accountGeneration, !Task.isCancelled, phase == .connected else { return }
        }
        renewSessionAlongsideIfNeeded()
        guard generation == accountGeneration, !Task.isCancelled else { return }
        await refreshIdentitySurfaces()
        guard generation == accountGeneration, !Task.isCancelled else { return }
        if let reconcileSessions {
            await reconcileSessions()
        }
        guard generation == accountGeneration, !Task.isCancelled else { return }
        await reconcileAllRunsAtAppLevel(context: modelContext)
        guard generation == accountGeneration, !Task.isCancelled else { return }
        await pushRegistration.synchronize(appState: self)
    }
}
