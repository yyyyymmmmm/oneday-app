import Foundation
import Observation
import OneDayCore
import SwiftData
import SwiftUI

/// 聊天内核 2 期：发送/恢复/停止/结束统一引擎
/// （正本 chat-kernel-redesign.md §六 2 期）。
/// 泵＋消费环＋唤醒钟＋停止确认＋恢复入口出
/// ChatView，归本引擎唯一主人；引擎自订阅 run
/// 账本变化唤醒泵/消费环，泵↔消费环互踢整删；
/// 前台/App 级双驱动认领集整删——同轮只许一驱
/// 由引擎 drive 槽单点裁决。ChatView 只经 Host
/// 提供呈现叶子操作（落盘半截/提示/单轮驱动呈
/// 现），不持有泵/环状态、不做调度决定。
/// 忙碌单源：账本在飞（isBusy），不再五源判定。

/// §451 提交工单（引擎持有，send/重发登记时捕获
/// 出站形态；进程重启后无工单条目由泵现组）
struct SubmitJob {
    var thread: ChatThread
    var userEntry: ChatEntry
    var text: String
    var filePayloads: [(name: String, data: Data)]
    var presetFilePaths: [String]
    var seedSnapshot: [SeedEntry]
    var context: [ChatMessage]
    var frameStartedAt: Date?
    var deviceSnapshot: ClientDeviceContextInjector.Snapshot? = nil
    var busyMode: BusyInputMode = .default
    var restoreStagedFiles = false
}

/// §451 提交结果（泵的堵/通判定面）
enum SubmissionOutcome {
    case accepted
    case rejected
    case prepareFailed
    case offlineParked
    case rateLimitedParked
    case steerUnknownParked
    case stopped
}

extension RunLedgerEntry {
    /// The local queue head can still be waiting behind another client's turn.
    var awaitingResponsePhase: TurnPhase { admissionStatus == .queued ? .queued : .running }

    var awaitingResponseText: String {
        L10n.string(TurnState(phase: awaitingResponsePhase).statusText() ?? "处理中")
    }

    func canWithdrawQueuedInput(head: RunLedgerEntry) -> Bool {
        guard runID?.isEmpty == false, !stopRequested, threadID == head.threadID,
              sessionID == head.sessionID else { return false }
        // For old ledgers without a status, only offer the former non-head action.
        return admissionStatus == .queued || (admissionStatus == nil && userEntryID != head.userEntryID)
    }
}

@MainActor
@Observable
final class ChatEngine {
    /// Host：ChatView 注入的呈现叶子操作。引擎不
    /// 知道 SwiftUI 呈现细节，host 不做调度决定。
    struct Host {
        var currentThread: @MainActor () -> ChatThread?
        var threadByID: @MainActor (UUID) -> ChatThread?
        var isOutboxEntry: @MainActor (ChatEntry) -> Bool
        var rebuiltJob: @MainActor (ChatThread, ChatEntry) -> SubmitJob
        var performSubmission: @MainActor (SubmitJob) async -> SubmissionOutcome
        var surfaceOrphans: @MainActor (ChatThread) async -> Void
        var drive: @MainActor (ChatThread, RunLedgerEntry) async -> Void
        var drainHousekeeping: @MainActor () -> Void
        var showNotice: @MainActor (String) -> Void
        var withdrawQueuedInput: @MainActor (ChatEntry) -> Void
        var capturePartial: @MainActor () -> (content: String, ownerID: UUID?)
        var persistStoppedPartial: @MainActor (UUID, String, UUID?) -> Void
        var finishPresentation: @MainActor (Bool, Bool) -> Void
        var handoffToBackground: @MainActor (UUID, String?, ChatLiveTurnStore) -> Void
        var clearActivePresentation: @MainActor () -> Void
        var markStopRequested: @MainActor () -> Void
    }

    weak var appState: AppState!
    var host: Host?
    private(set) var sceneIsActive = false
    private var chatIsVisible = false
    private var chatVisibilityID = UUID()

    var replyCompletionVisibilityID: UUID? {
        sceneIsActive && chatIsVisible ? chatVisibilityID : nil
    }

    func setChatVisible(_ visible: Bool) {
        chatIsVisible = visible
        if !visible { chatVisibilityID = UUID() }
    }

    func shouldPlayReplyCompletionHaptic(
        visibilityID: UUID?, since start: ContinuousClock.Instant,
        receivedAt: ContinuousClock.Instant
    ) -> Bool {
        guard let visibilityID, visibilityID == replyCompletionVisibilityID else { return false }
        return start.duration(to: receivedAt) >= .seconds(10)
    }

    /// The host may have mounted while UIKit was inactive. A captured
    /// SwiftUI environment value is a snapshot, never a lifecycle signal.
    func setSceneActive(_ active: Bool) {
        sceneIsActive = active
        if !active { chatVisibilityID = UUID() }
        guard active, let appState, !appState.isDemo, let thread = host?.currentThread() else { return }
        recheckRecordedTurns()
        if !appState.runLedger.entries(forThreadID: thread.id).isEmpty { kickConsumer() }
    }

    /// A snapshot delivered by this pump's own session.resume must not schedule
    /// another pass. An independent refresh or a later visit can resume recovery.
    func recheckRecordedTurns(sessionID: String? = nil) {
        guard sceneIsActive, let appState, !appState.isDemo, let thread = host?.currentThread(),
              !thread.isDeleted, !submitPumpThreads.contains(thread.id),
              !rewindingThreads.contains(thread.id) else { return }
        let bound = thread.serverSessionID ?? (thread.id == appState.sessionLedger.mainThreadID
            ? appState.sessionLedger.mainServerSessionID : nil)
        guard let bound, !bound.isEmpty, sessionID == nil || sessionID == bound else { return }
        let needsCheck = thread.entries.contains { user in
            guard !user.isDeleted, user.role == "user", !user.isVaultReceipt,
                  user.clientMessageID?.isEmpty == false, !pumpInFlightEntryIDs.contains(user.id) else { return false }
            return Self.requiresRecordedTurnCheck(state: user.sendState, rowID: user.serverRowID,
                failure: user.sendFailed ? appState.turnState.record(for: user.id)?.lastFailureKind : nil)
                && appState.runLedger.entry(forUserEntryID: user.id)?.runID == nil
        }
        if needsCheck { kickPump(thread: thread) }
    }

    /// An admitted head owns its waiting row before the first frame, even
    /// while a background snapshot is returning control to this scene.
    static func awaitingResponse(threadID: UUID, entries: [RunLedgerEntry]) -> RunLedgerEntry? {
        guard let entry = RunLedger.entries(forThreadID: threadID.uuidString, in: entries).first,
              SingleEntryDelivery.consumerMayDrive(runID: entry.runID, queueHeld: entry.queueHeld),
              !entry.stopRequested, entry.pendingApprovals.isEmpty, entry.pendingClarify == nil
        else { return nil }
        return entry
    }

    static func requiresRecordedTurnCheck(state: ChatSendState?, rowID: Int?, failure: SendFailureKind?) -> Bool {
        switch state {
        case .accepted: return true
        case .sending, .pending: return (rowID ?? 0) > 0
        case .failed: return failure == .sendConflict || (failure == .unknown && (rowID ?? 0) > 0)
        default: return false
        }
    }

    /// Queued admissions have no history row yet. Only an unambiguous input_id
    /// from this session can restore the missing receipt.
    static func recoveredAdmission(
        for original: RunLedgerEntry, snapshot: GatewaySyncClient.AttachedSession?
    ) -> RunLedgerEntry? {
        guard original.runID == nil, !original.stopRequested, !original.idempotencyKey.isEmpty,
              let snapshot, snapshot.storedID == original.sessionID else { return nil }
        let matches = snapshot.pending.filter { $0.submissionID == original.idempotencyKey }
        guard matches.count == 1, let pending = matches.first, !pending.admissionID.isEmpty, !pending.steering,
              pending.status == .queued || pending.status == .started,
              snapshot.pending.filter({ $0.admissionID == pending.admissionID }).count == 1 else { return nil }
        var restored = original
        restored.runID = pending.admissionID
        restored.awaitingSubmitReceipt = false
        restored.observeAdmission(pending.status, for: pending.admissionID)
        restored.queueHeld = snapshot.queueHeld && pending.status == .queued
        restored.executionGeneration = pending.generation
            ?? snapshot.redirectTarget(pending.admissionID, run: restored)?.executionGeneration
        return restored
    }

    /// Only the exact submission or its previously bound user row proves ownership.
    /// Equal text, timestamps and a different session's latest turn cannot substitute.
    static func recordedTurn(
        in history: [SessionMessage], submissionID: String, rowID: Int?
    ) -> (rowID: Int, result: SettledRunTurn, hasFollowingTurn: Bool)? {
        guard !submissionID.isEmpty else { return nil }
        let rows = SessionHistoryImport.visibleTranscript(history)
        let matches = rows.filter { row in
            row.role == "user" && !SessionHistoryImport.isSteerRow(row)
                && (row.submissionID == submissionID || (rowID != nil && Int(exactly: row.id) == rowID))
        }
        guard matches.count == 1, let match = matches.first, let bound = Int(exactly: match.id), bound > 0,
              rowID == nil || rowID == bound, match.submissionID == nil || match.submissionID == submissionID
        else { return nil }
        let segment = rows.drop(while: { $0.id != match.id }).dropFirst().prefix {
            !SessionHistoryImport.isDelegationReceipt($0)
                && ($0.role != "user" || SessionHistoryImport.isSteerRow($0))
        }
        if segment.contains(where: { $0.role == "assistant" && $0.submissionID != nil && $0.submissionID != submissionID }) {
            return nil
        }
        let result = RunTranscriptSettle.settle(messages: rows, anchorRowID: bound)
        return (bound, result, segment.endIndex < rows.endIndex)
    }

    /// A missing historical row is not a reason to poll forever. After the short
    /// retry window, a normal foreground, reconnect or thread visit can recheck it.
    @ObservationIgnored private var recordedTurnRetries: [UUID: Int] = [:]

    func scheduleRecordedTurnCheck(_ id: UUID, threadID: UUID) {
        let delays: [TimeInterval] = [3, 15, 60]
        let attempt = recordedTurnRetries[id] ?? 0
        guard delays.indices.contains(attempt) else { return }
        recordedTurnRetries[id] = attempt + 1
        armOutboxWake(Date().addingTimeInterval(delays[attempt]), threadID: threadID)
    }

    func finishRecordedTurnCheck(_ id: UUID) {
        recordedTurnRetries.removeValue(forKey: id)
    }

    // MARK: - 引擎状态（原 ChatView @State 整迁）
    var sendTask: Task<Void, Never>?
    var submitPumpThreads: Set<UUID> = []
    var submitPumpTasks: [UUID: Task<Void, Never>] = [:]
    var submitPumpGenerations: [UUID: UUID] = [:]
    var submitPumpRecheckThreads: Set<UUID> = []
    var consumeTask: Task<Void, Never>?
    var pumpInFlightEntryIDs: Set<UUID> = []
    var sendDeliveryStartedAt: [UUID: Date] = [:]
    var submitJobs: [UUID: SubmitJob] = [:]
    var preparingContext: Set<UUID> = []
    var rewindingThreads: Set<UUID> = []
    var activeRunUserEntryID: String?
    var activeRunThreadID: UUID?
    var isDrivingRun = false
    var drivingRunToken: UUID?
    var outboxWakeTasks: [UUID: Task<Void, Never>] = [:]
    var outboxWakeAts: [UUID: Date] = [:]
    /// HQ 停止序（表二）：epoch 作废在飞、本地先落标、
    /// interrupt 回执不落定、终局帧确认。判定单点在
    /// Core StopOrderMachine，引擎只执行
    var foregroundStore = ChatLiveTurnStore()
    var stopOrders: [UUID: StopOrderMachine] = [:]
    private var interruptInFlight: Set<UUID> = []

    func ownsPresentation(threadID: UUID?, entryID: String? = nil) -> Bool {
        guard let threadID, threadID == activeRunThreadID,
              let activeRunUserEntryID else { return false }
        return entryID == nil || entryID == activeRunUserEntryID
    }

    func focusThread(_ threadID: UUID?) {
        if let oldID = activeRunThreadID, oldID != threadID {
            chatVisibilityID = UUID()
            let departingOwner = activeRunUserEntryID
            let departingStore = foregroundStore
            consumeTask?.cancel()
            consumeTask = nil
            sendTask?.cancel()
            sendTask = nil
            isDrivingRun = false
            drivingRunToken = nil
            activeRunUserEntryID = nil
            activeRunThreadID = nil
            foregroundStore = ChatLiveTurnStore()
            host?.handoffToBackground(oldID, departingOwner, departingStore)
            host?.clearActivePresentation()
        }
    }

    private var driveInFlightEntryIDs: Set<String> = []
    func beginDrive(entryID: String) -> Bool {
        driveInFlightEntryIDs.insert(entryID).inserted
    }
    func endDrive(entryID: String) {
        driveInFlightEntryIDs.remove(entryID)
    }
    func isDriving(entryID: String) -> Bool {
        driveInFlightEntryIDs.contains(entryID)
    }

    /// 忙碌单源：账本在飞即忙。旧五源（activeRun/
    /// isDriving/runningThreadIDs/认领集/账本）收此一源
    static func isBusy(threadID: UUID, ledger: [RunLedgerEntry]) -> Bool {
        ledger.contains { $0.threadID == threadID.uuidString }
    }
    func isBusy(threadID: UUID) -> Bool {
        guard let appState else { return false }
        return Self.isBusy(threadID: threadID, ledger: appState.runLedger.entries)
    }

    /// 账号切换/登出：引擎状态整清（原认领集清点同位）
    func reset() {
        chatVisibilityID = UUID()
        for task in submitPumpTasks.values { task.cancel() }
        for task in outboxWakeTasks.values { task.cancel() }
        consumeTask?.cancel(); sendTask?.cancel()
        submitPumpThreads = []; submitPumpTasks = [:]
        submitPumpGenerations = [:]; submitPumpRecheckThreads = []
        consumeTask = nil; sendTask = nil
        pumpInFlightEntryIDs = []; submitJobs = [:]
        preparingContext.removeAll()
        rewindingThreads.removeAll()
        sendDeliveryStartedAt = [:]
        activeRunUserEntryID = nil; activeRunThreadID = nil
        isDrivingRun = false; drivingRunToken = nil
        outboxWakeTasks = [:]; outboxWakeAts = [:]
        recordedTurnRetries = [:]
        driveInFlightEntryIDs = []
        foregroundStore = ChatLiveTurnStore()
        stopOrders.removeAll()
        interruptInFlight.removeAll()
        lastLedgerEntryIDs = []
        lastAdmittedEntryIDs = []
        observeGeneration += 1
    }

    // MARK: - 账本自订阅（互踢整删）
    private var lastLedgerEntryIDs: Set<String> = []
    private var lastAdmittedEntryIDs: Set<String> = []
    private var observeGeneration = 0

    func bind(host: Host) {
        self.host = host
        // 重绑即重订阅：账号切换后 runLedger 已换新
        // 对象，旧订阅链以代次作废，不双跑
        observeGeneration += 1
        observeLedgerOnce(generation: observeGeneration)
    }

    private func observeLedgerOnce(generation: Int) {
        guard let appState, generation == observeGeneration
        else { return }
        withObservationTracking {
            _ = appState.runLedger.entries
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self,
                      generation == self.observeGeneration
                else { return }
                self.ledgerChanged()
                self.observeLedgerOnce(generation: generation)
            }
        }
    }

    /// 账本变化裁决：新受理轮出现→唤醒消费环；
    /// 轮落定摘账→唤醒泵续发车道后条。只认账本
    /// 条目集增减，不被审批等同账更新自激
    func ledgerChanged() {
        guard let appState, !appState.isDemo else { return }
        let ids = Set(appState.runLedger.entries.map(\.userEntryID))
        let admitted = Set(appState.runLedger.entries
            .filter { SingleEntryDelivery.isAdmitted(runID: $0.runID) }
            .map(\.userEntryID))
        let added = ids.subtracting(lastLedgerEntryIDs)
        let admittedAdded = admitted.subtracting(lastAdmittedEntryIDs)
        let removed = lastLedgerEntryIDs.subtracting(ids)
        lastLedgerEntryIDs = ids
        lastAdmittedEntryIDs = admitted
        guard !added.isEmpty || !removed.isEmpty
            || !admittedAdded.isEmpty else { return }
        // 单入口（HQ 表一第 7 步）：受理前账本新增
        // （runID=nil）不踢消费环——泵是唯一投递者，
        // 账本自订阅不许把投递再踢出来双投。只有
        // 已受理轮新增（admission 到手）才踢消费环
        if !admittedAdded.isEmpty { kickConsumer() }
        if !removed.isEmpty, let thread = host?.currentThread() {
            kickPump(thread: thread)
            kickConsumer()
        }
    }

    /// drain 解绑挂连接层（七件之4）：排空/续驱由
    /// 连接层生命周期触发（gateway onReady/凭据恢复，
    /// AppState 接线），不挂 ChatView 页面 onChange——
    /// 用户不在聊天页时重连同样排空当前线程发件箱、
    /// 续消费环。页面只保留进/切线程的一次性 drain
    func drainFromConnectionLayer() {
        guard let appState, !appState.isDemo,
              appState.config != nil, appState.hasDashboardAuth,
              let thread = host?.currentThread() else { return }
        host?.drainHousekeeping()
        kickPump(thread: thread)
        kickConsumer()
        recheckRecordedTurns()
    }

    /// 提交泵踢动口：同线程单泵防重入（泵内串行
    /// POST，跨线程各跑各的泵）
    func kickPump(thread: ChatThread) {
        guard !appState.isDemo else { return }
        let threadID = thread.id
        guard !submitPumpThreads.contains(threadID)
        else {
            // 丢唤醒治本：在跑期间的踢动登记待复查，
            // 泵收尾自重启——不许按旧快照退出后把新
            // 消息/恢复信号丢在无钟状态
            submitPumpRecheckThreads.insert(threadID)
            return
        }
        submitPumpRecheckThreads.remove(threadID)
        submitPumpThreads.insert(threadID)
        let generation = UUID()
        submitPumpGenerations[threadID] = generation
        submitPumpTasks[threadID] = Task {
            await runPump(thread: thread)
            // 只清自己这一代：停止后新泵已起时，旧泵
            // 迟到收尾不许摘新泵的线程位（摘了会双泵
            // 并行提交同线程）
            if submitPumpGenerations[threadID] == generation {
                submitPumpThreads.remove(threadID)
                submitPumpTasks[threadID] = nil
                submitPumpGenerations[threadID] = nil
                if submitPumpRecheckThreads
                    .remove(threadID) != nil,
                   !Task.isCancelled {
                    kickPump(thread: thread)
                }
            }
        }
    }

    /// §451 提交泵：逐条按 SubmissionLane 车道判定取
    /// 下一条提交，受理即走（不等落定，消费环另接）；
    /// canonical queue 直接 prompt.submit(queued:true)
    /// 进服务端 FIFO；未受理失败严格堵泵，离线折回
    /// 待发巷同停泵（网络恢复等触发再跑）
    func runPump(thread: ChatThread) async {
        guard let host else { return }
        // 前置未就绪（无配置/未登录）不许裸退出无钟：
        // 排 60 秒唤醒钟重试，凭据/配置恢复后自愈，
        // 不靠回前台/发新消息偶然触发
        guard appState.config != nil else {
            armOutboxWake(
                Date().addingTimeInterval(60), threadID: thread.id
            )
            return
        }
        // 与 WS 票据签发共用 Dashboard 登录。刷新由票据请求单飞处理。
        guard appState.hasDashboardAuth else {
            armOutboxWake(
                Date().addingTimeInterval(60), threadID: thread.id
            )
            return
        }
        let generation = appState.accountGeneration
        guard !Task.isCancelled, !rewindingThreads.contains(thread.id) else { return }
        // 拆门9：孤儿对账并行跑不挡首投；同
        // submission_id 幂等兜底，对账不拆只拆等待
        Task { @MainActor in await host.surfaceOrphans(thread) }
        guard generation == appState.accountGeneration else { return }
        while !Task.isCancelled {
            guard !rewindingThreads.contains(thread.id) else { return }
            let ledgerEntries = appState.runLedger.entries(
                forThreadID: thread.id)
            let ledgerIDs = Set(ledgerEntries.map(\.userEntryID))
            // 已受理＝runID 在席（单入口口径）：受理前
            // 账本（runID=nil）仍归泵同键续投，不算已
            // 受理、不占车道已受理格
            let admittedIDs = Set(ledgerEntries
                .filter { SingleEntryDelivery.isAdmitted(runID: $0.runID) }
                .map(\.userEntryID))
            let unconfirmedIDs = Set(ledgerEntries.filter { $0.runID == nil && $0.awaitingSubmitReceipt }
                .map(\.userEntryID))
            var laneEntries: [SubmissionLane.Entry] = []
            var byID: [UUID: ChatEntry] = [:]
            // 本趟见到的最早退避到期点：泵退出时排唤
            // 醒钟（语义 4——闸与钟同源，B3 关账）
            var earliestBackoff: Date?
            for entry in thread.sortedEntries
            where !entry.isVaultReceipt
                && (host.isOutboxEntry(entry) || ledgerIDs.contains(entry.id.uuidString)) {
                guard !unconfirmedIDs.contains(entry.id.uuidString) else { continue }
                // 拆门13：设备上下文准备中只跳过本条
                // 不堵泵，后续条目照常投递；本条准备
                // 完由 launchTurn 踢泵续投
                if preparingContext.contains(entry.id) { continue }
                byID[entry.id] = entry
                // 存量人工接管标记解除（旧版孤儿钉死）：
                // 待发且无账本＝可同键自动续投。补1：补
                // 充未确认（steerUnknown）/旧投递未核验的
                // 标记不许在此清掉——清了等于把不确定投
                // 递放回自动链，且钉死补充被车道跳过、
                // 新消息先走（QueueMarkerPolicy）
                if entry.sendState == .pending,
                   !ledgerIDs.contains(entry.id.uuidString),
                   QueueMarkerPolicy.mayClearManualOnly(
                       steerUnknown: BusyModeStore.isSteerUnknown(entry.id),
                       unverifiedPreviousDelivery: BusyModeStore
                           .hasUnverifiedPreviousDelivery(entry.id)) {
                    appState.turnState.clearManualOnly(
                        entryID: entry.id)
                }
                let record = appState.turnState.record(
                    for: entry.id
                )
                let policy = TurnRetryPolicy.decision(
                    state: entry.sendState, record: record,
                    now: Date()
                )
                if case .backoff(let until) = policy {
                    earliestBackoff = min(
                        earliestBackoff ?? until, until
                    )
                }
                let hasLedger = admittedIDs.contains(
                    entry.id.uuidString
                )
                let hasUnadmittedLedger = ledgerIDs.contains(
                    entry.id.uuidString) && !hasLedger
                // A pinned row is not an unsent draft. Missing history may delay
                // recovery, but must never replay it or block unrelated submissions.
                if !hasLedger, Self.requiresRecordedTurnCheck(
                    state: entry.sendState, rowID: entry.serverRowID, failure: record?.lastFailureKind
                ) {
                    continue
                }
                // 运行面失败（生成失败/超时/模型报错等）说明该条早已
                // 提交并被服务端受理过，不属于“未受理提交失败”，不许堵
                // 后续新消息的提交车道
                if entry.sendState == .failed,
                   !hasLedger,
                   submitJobs[entry.id] == nil,
                   record?.lastFailureKind?.isRunFace == true {
                    continue
                }
                let failed = entry.sendState == .failed
                    && !hasLedger
                // 准备段条目在退避中（P1-2 记账后）：与
                // 未受理失败同格堵泵等到点——不许被车
                // 道当残影跳过、更不许越过它先发后条
                // （严格保序）；有登记工单（用户编辑重
                // 投/手点）在场时不走此格、走提交格
                let prepInBackoff = !hasLedger && !failed
                    && submitJobs[entry.id] == nil
                    && (entry.sendState == .queued
                        || entry.sendState == .uploading
                        || entry.sendState == .linking)
                    && policy != .autoNow
                    && policy != .manualOnly
                    && policy != .notInQueue
                laneEntries.append(SubmissionLane.Entry(
                    entryID: entry.id,
                    hasLedgerEntry: hasLedger,
                    // 登记工单在场＝用户显式意志（手点
                    // 重发/编辑重投）：压过政策的人工接
                    // 管与成因钉死——否则钉死类成因的
                    // 条目点重发会被车道先堵死、工单永
                    // 不消费（钉测实证的生产缺陷）
                    manualOnly: policy == .manualOnly
                        && submitJobs[entry.id] == nil,
                    unacceptedFailure: failed || prepInBackoff,
                    failureRetryDue: failed
                        && (policy == .autoNow
                            || submitJobs[entry.id] != nil),
                    awaitingSubmission: !hasLedger && !failed
                        && entry.sendState != .accepted
                        && (submitJobs[entry.id] != nil
                            || policy == .autoNow
                            // 受理前账本遗留（杀进程/未知态）：
                            // 泵同键续投取回同一 admission，
                            // 消费环不再代投（单入口）
                            || (hasUnadmittedLedger
                                && entry.sendState == .sending))
                ))
            }
            switch SubmissionLane.decision(
                entries: laneEntries
            ) {
            case .submit(let entryID):
                guard let entry = byID[entryID] else { return }
                // §451: submission is not gated by a stale
                // ledger entry whose admission is unknown;
                // canonical queue intent + submission_id
                // idempotency keep server FIFO order safe.
                let registeredJob = submitJobs[entryID]
                let job = registeredJob
                    ?? host.rebuiltJob(thread, entry)
                submitJobs[entryID] = nil
                // 派发前状态快照：记账只认「已失败条目
                // 的再投」——首投（待发条目进程重启后
                // 被泵重建工单派发）不是重试、不记账
                // （ChatFailKeepPinTests 存储面钉）
                let wasFailed = entry.sendState == .failed
                let outcome = await host.performSubmission(job)
                // 自动重投记账（语义 2）：无登记工单＋
                // 派发前已失败＝策略批准的自动重投，
                // 执行完毕才记一笔（与成因同落——成因
                // 已在失败落点写入）；登记工单（本会话
                // 主动发送/手点重发/编辑重投）不计。
                // 离线停泊（没出门）与停止不计。旧口径
                // 执行前记账＋受理清账，两头夹击把账
                // 扫没
                if registeredJob == nil, wasFailed {
                    switch outcome {
                    case .accepted, .rejected, .prepareFailed:
                        // 抖动手本点一次抽定（语义 4）：
                        // 退避到期点须全程同值；泵每秒一轮
                        // 重算，若在判定处重抽会翻面
                        appState.turnState.noteAutoAttempt(
                            entryID: entryID, at: Date(),
                            jitterUnit: Double.random(in: 0...1)
                        )
                    case .offlineParked, .rateLimitedParked,
                         .steerUnknownParked, .stopped:
                        break
                    }
                }
                switch outcome {
                case .accepted:
                    // Admission can race with mounting the active thread.
                    // kickConsumer coalesces with an already running consumer.
                    kickConsumer()
                case .offlineParked:
                    // 重连治本：发送已在调用内等 publish
                    // 至多 60 秒（waitReady），停泊只剩
                    // 已知必死/等满/受理未知三类。不再弹
                    // 「设备现在没有网络」误判文案（删
                    // offlineParked→offlineNotSent 映射）。
                    // 连接恢复由 gatewayReadyEpoch publish
                    // 信号即刻踢泵（ChatView onChange）；
                    // 但 publish 永不来（authority 拒绝/
                    // 信号丢唤醒）时旧口径 earliestBackoff
                    // 为 nil 即无钟 stranded——停泊恒带
                    // 15 秒兜底钟，信号与钟双路、谁先到
                    // 谁踢，另一路撞在跑泵登记复查不丢。
                    armOutboxWake(
                        min(
                            earliestBackoff
                                ?? Date().addingTimeInterval(15),
                            Date().addingTimeInterval(15)),
                        threadID: thread.id)
                    return
                case .rejected, .prepareFailed:
                    // Q-5 (323): a pinned (manualOnly) failure
                    // head no longer blocks the pump; later
                    // entries submit in the same run. Only a
                    // retryable failure still blocks for its
                    // backoff (lane decision re-checks).
                    let policy = TurnRetryPolicy.decision(
                        state: entry.sendState,
                        record: appState.turnState.record(
                            for: entryID),
                        now: Date())
                    if policy == .manualOnly {
                        continue
                    }
                    // 失败出口按失败后最新状态排钟：旧
                    // 口径用提交前快照 earliestBackoff，
                    // 首投失败前无退避账时为 nil、arm
                    // 直接 no-op，非终态停泊无钟
                    armOutboxWake(
                        failureWakeDate(
                            entry: entry,
                            earliestBackoff: earliestBackoff
                        ),
                        threadID: thread.id
                    )
                    return
                case .rateLimitedParked:
                    armOutboxWake(
                        failureWakeDate(
                            entry: entry,
                            earliestBackoff: earliestBackoff
                        ),
                        threadID: thread.id
                    )
                    return
                case .steerUnknownParked:
                    // steer 未知停泊：不报离线失败（可能
                    // 已吸收），排钟续对账——对账认账即
                    // 收口、证明未吸收才放行提交
                    armOutboxWake(
                        earliestBackoff
                            ?? Date().addingTimeInterval(15),
                        threadID: thread.id
                    )
                    return
                case .stopped:
                    // 用户停止/切账号取消泵时不排兜底钟
                    // （不许停了又被钟踢起来重投）；只有
                    // 既有退避账的钟照排
                    if !Task.isCancelled {
                        armOutboxWake(
                            failureWakeDate(
                                entry: entry,
                                earliestBackoff: earliestBackoff
                            ),
                            threadID: thread.id
                        )
                    } else {
                        armOutboxWake(
                            earliestBackoff, threadID: thread.id
                        )
                    }
                    return
                }
            case .blocked, .idle:
                armOutboxWake(
                    earliestBackoff, threadID: thread.id
                )
                return
            }
        }
    }

    /// 退避唤醒钟排布（语义 4）：泵退出时若本线程有
    /// 条目在退避中，把最早到期点排给调度器——到期
    /// 由 scheduleOutboxWake 踢泵续发，不许有闸无钟
    /// 靠下一次偶然触发（B3）。nil 只在 blocked/idle
    /// （无退避账、等用户动作）时合法；失败出口一律
    /// 经 failureWakeDate 保证非 nil
    func armOutboxWake(
        _ earliestBackoff: Date?, threadID: UUID
    ) {
        guard let earliestBackoff else { return }
        scheduleOutboxWake(at: earliestBackoff, threadID: threadID)
    }

    /// 失败出口的唤醒时刻：按失败后最新 record 重算
    /// policy，退避中取到期点；无退避账（首投失败）
    /// 排 15 秒固定短钟——非终态停泊必有钟，不许用
    /// 提交前快照的 nil 把钟丢掉
    func failureWakeDate(
        entry: ChatEntry, earliestBackoff: Date?
    ) -> Date {
        let policy = TurnRetryPolicy.decision(
            state: entry.sendState,
            record: appState.turnState.record(for: entry.id),
            now: Date()
        )
        if case .backoff(let until) = policy {
            return min(earliestBackoff ?? until, until)
        }
        return earliestBackoff
            ?? Date().addingTimeInterval(15)
    }

    /// 唤醒调度器：按线程分槽、同线程只留最早一记
    /// （已有更早的到期点在排时不覆盖）；到期踢本线
    /// 程提交泵，在看线程同走 drain 记账卫生＋消费环
    /// 续驱（对账预算耗尽停环也靠这记钟回来）。回前
    /// 台/网络恢复仍是触发源（drain），本钟只补退避/
    /// 等待门到期这一类「时间到了」的事件。旧单槽全
    /// 局只记一记，多会话停泊时其余线程丢钟无限等
    func scheduleOutboxWake(
        at date: Date, threadID: UUID
    ) {
        if let scheduled = outboxWakeAts[threadID],
           scheduled <= date {
            return
        }
        outboxWakeTasks[threadID]?.cancel()
        outboxWakeAts[threadID] = date
        outboxWakeTasks[threadID] = Task { @MainActor [weak self] in
            guard let self else { return }
            let delay = date.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled else { return }
            if outboxWakeAts[threadID] == date {
                outboxWakeAts[threadID] = nil
                outboxWakeTasks[threadID] = nil
            }
            guard let thread = self.host?.threadByID(threadID)
            else { return }
            self.kickPump(thread: thread)
            if thread.id == self.host?.currentThread()?.id {
                self.host?.drainHousekeeping()
                self.kickConsumer()
            }
        }
    }

    /// 提交窗内停止：账本本条记停止意图，消费环接
    /// 管后对账先行真停止
    func markLedgerStopRequested(
        userEntryID: UUID
    ) {
        guard var ledgerEntry = appState.runLedger.entry(
            forUserEntryID: userEntryID
        ) else { return }
        ledgerEntry.stopRequested = true
        appState.runLedger.upsert(ledgerEntry)
    }

    /// 拆门12：呈现队首解绑——已开跑（started）
    /// 轮优先呈现，排队队首不挡 delta 上屏；
    /// 无开跑轮才取队首。落定仍按账序收口。
    static func presentationHead(_ entries: [RunLedgerEntry]) -> RunLedgerEntry? {
        entries.first { $0.admissionStatus == .started } ?? entries.first
    }

    func kickConsumer() {
        guard !appState.isDemo else { return }
        let threadID = host?.currentThread()?.id
        focusThread(threadID)
        guard threadID != nil, sceneIsActive, !isDrivingRun, consumeTask == nil else { return }
        consumeTask = Task {
            await runConsumerLoop()
            if !Task.isCancelled { consumeTask = nil }
        }
    }

    /// Drain admitted turns in order. A background reconciliation can
    /// temporarily own the head while the user opens this conversation.
    func runConsumerLoop() async {
        guard let appState else { return }
        let owner = appState.accountGeneration
        while !Task.isCancelled, appState.accountGeneration == owner {
            guard let host, sceneIsActive,
                  let thread = host.currentThread(),
                  let head = Self.presentationHead(
                      appState.runLedger.entries(forThreadID: thread.id)),
                  // 单入口：消费环只驱动已受理轮；
                  // runID=nil 队首归泵投递，环在此停
                  // （FIFO 保序，不越过未受理头条）
                  SingleEntryDelivery.consumerMayDrive(
                      runID: head.runID, queueHeld: head.queueHeld)
            else { return }
            if !isDriving(entryID: head.userEntryID) {
                ChatDiagTrace.record("会话 接收开始 等待=\(max(0, Int(Date().timeIntervalSince(head.submittedAt) * 1000)))ms")
                await host.drive(thread, head)
            }
            guard !Task.isCancelled, appState.accountGeneration == owner,
                  self.host?.currentThread()?.id == thread.id else { return }
            guard let current = appState.runLedger.entries(forThreadID: thread.id).first,
                  current.userEntryID == head.userEntryID, current.sessionID == head.sessionID,
                  current.runID == head.runID else { continue }
            // endDrive wakes the visible lane after a background pass.
            // A bounded retry covers ownership changes racing that wake.
            if !current.queueHeld {
                armOutboxWake(Date().addingTimeInterval(3), threadID: thread.id)
            }
            return
        }
    }

    /// §451 单轮驱动：已受理一轮的呈现重置＋半截回
    /// 填＋对账落定——本体即原 resumeRunIfNeeded 的
    /// 驱动段（参数化出账本条目），恢复与消费环共

    /// 停止（先生核验③）：先显示「正在停止」，
    /// 向服务器发 session.interrupt hold_queue:true，
    /// 回执≠结束——确认同一轮确实结束（终局帧
    /// 消费环收口，或快照 running=false）后才清
    /// 跟踪记录并显示「已停止生成」。旧形态先删
    /// 账本假终局、后台还可能在跑，整删。
    func requestRunStop() {
        guard let thread = host?.currentThread(),
              !interruptInFlight.contains(thread.id) else { return }
        let threadID = thread.id
        if let head = appState.runLedger.entry(forThreadID: threadID), head.admissionStatus == .queued {
            // The active generator may belong to another client or an automation.
            // Do not interrupt it or mark the whole queue held.
            guard !head.stopRequested, let input = thread.entries.first(where: { $0.id.uuidString == head.userEntryID })
            else { return }
            host?.withdrawQueuedInput(input)
            return
        }
        let ownsScreen = ownsPresentation(threadID: threadID)
        guard ownsScreen || submitPumpThreads.contains(threadID)
            || appState.runLedger.entry(forThreadID: threadID) != nil else { return }
        let owner = appState.accountGeneration
        Haptics.impact(.light)
        stopOrders[threadID, default: StopOrderMachine()].beginStop()
        let captured = ownsScreen ? host?.capturePartial() : nil
        let partialContent = captured?.content ?? ""
        let partialOwnerID = captured?.ownerID
        if ownsScreen { host?.markStopRequested() }
        var stopEntry: RunLedgerEntry?
        if var entry = appState.runLedger.entry(forThreadID: threadID) {
            entry.stopRequested = true
            appState.runLedger.upsert(entry)
            stopEntry = entry
        }
        guard let stopEntry else {
            submitPumpTasks[threadID]?.cancel()
            submitPumpTasks[threadID] = nil
            submitPumpThreads.remove(threadID)
            submitPumpGenerations[threadID] = nil
            submitPumpRecheckThreads.remove(threadID)
            stopOrders[threadID]?.terminalFrameReached()
            if ownsScreen { host?.finishPresentation(false, true) }
            return
        }
        // 补2：无 admission ID 的记录（回执丢失/提交
        // 未知）跳过停止收口分支——不发 interrupt、
        // 不误判终局、不摘账；stopRequested 已落账，
        // 重连后按原 submission_id 核对，确认仍在跑
        // 才发停止（补3，AppState 重连复核）。呈现
        // 只报「停止未确认」，不报仍生成不当已结束
        guard stopEntry.runID != nil else {
            if host?.currentThread()?.id == threadID {
                host?.showNotice(L10n.string("停止未确认"))
            }
            return
        }
        interruptInFlight.insert(threadID)
        Task { @MainActor [weak self] in
            guard let self, owner == appState.accountGeneration else { return }
            defer {
                if owner == appState.accountGeneration { interruptInFlight.remove(threadID) }
            }
            appState.startGatewaySyncIfNeeded()
            _ = await appState.gatewaySync.waitReady(seconds: 5)
            guard owner == appState.accountGeneration,
                  let target = appState.runLedger.entry(forThreadID: threadID),
                  target.userEntryID == stopEntry.userEntryID, target.sessionID == stopEntry.sessionID,
                  target.idempotencyKey == stopEntry.idempotencyKey, target.runID == stopEntry.runID
            else { return }
            // 补3：发停止前先拿快照核对——只对确认仍
            // 在 pending 的轮发 interrupt；快照空闲无
            // 此轮＝已终局候选不发；拿不到快照＝未确
            // 认不发，等重连按原提交 ID 复核
            let preSnapshot = await appState.gatewaySync
                .refreshSnapshot(storedSessionID: stopEntry.sessionID)
            guard owner == appState.accountGeneration else { return }
            let preVerdict = StopRecoveryPolicy.verdict(
                admissionID: stopEntry.runID,
                submissionID: stopEntry.idempotencyKey,
                snapshot: preSnapshot.map {
                    (pending: $0.pending, running: $0.running)
                })
            var ok = false
            var stopSent = false
            var confirmedAbsent = false
            switch preVerdict {
            case .sendStop:
                stopSent = true
                ok = await appState.gatewaySync.interrupt(
                    storedSessionID: stopEntry.sessionID,
                    generation: stopEntry.executionGeneration,
                    admissionID: stopEntry.runID, holdQueue: true)
            case .alreadyAbsentIdle:
                confirmedAbsent = true
            case .skipNoAdmission, .unconfirmedWaitReconnect:
                break
            }
            // 回执≠终局（HQ 表二第 6 步）：只记送达/
            // 待补发，不清 interrupted、不落定呈现
            guard owner == appState.accountGeneration else { return }
            if ok, appState.gatewaySync.attachedSession(storedSessionID: stopEntry.sessionID)?.supportsQueueHold == true,
               let snapshot = await appState.gatewaySync.refreshSnapshot(storedSessionID: stopEntry.sessionID),
               owner == appState.accountGeneration, snapshot.queueHeld {
                for var queued in appState.runLedger.entries(forThreadID: threadID)
                where queued.userEntryID != stopEntry.userEntryID && queued.sessionID == stopEntry.sessionID {
                    guard snapshot.pendingAdmission(admissionID: queued.runID,
                                                    submissionID: queued.idempotencyKey)?.status == .queued
                    else { continue }
                    queued.queueHeld = true
                    appState.runLedger.upsert(queued)
                }
            }
            guard owner == appState.accountGeneration else { return }
            stopOrders[threadID]?.interruptReceipt(ok: ok)
            var confirmed = confirmedAbsent
            // 补3 呈现证据：只有快照实证本轮仍在
            // pending 才许报「任务仍在运行」；拿不到
            // 快照全程只报「停止未确认」
            var lastVerdict = preVerdict
            for _ in 0..<30 where !confirmed {
                guard owner == appState.accountGeneration else { return }
                if appState.runLedger.entry(
                    forThreadID: threadID)?.userEntryID != stopEntry.userEntryID {
                    confirmed = true; break
                }
                if let snap = await appState.gatewaySync
                    .refreshSnapshot(
                        storedSessionID: stopEntry.sessionID) {
                    lastVerdict = StopRecoveryPolicy.verdict(
                        admissionID: stopEntry.runID,
                        submissionID: stopEntry.idempotencyKey,
                        snapshot: (pending: snap.pending,
                                   running: snap.running))
                    // 排队未开轮时 running=false 也成立：
                    // 本轮 admission 仍在 pending 即未终局，
                    // 不许误判已确认摘账（终局只认帧/账清）
                    if lastVerdict == .alreadyAbsentIdle {
                        confirmed = true; break
                    }
                    // 快照后到才确认在跑：补发停止一次
                    // （补3 只对确认仍在跑的轮发停止）
                    if lastVerdict == .sendStop, !stopSent {
                        stopSent = true
                        ok = await appState.gatewaySync.interrupt(
                            storedSessionID: stopEntry.sessionID,
                            generation: stopEntry.executionGeneration,
                            admissionID: stopEntry.runID, holdQueue: true)
                        guard owner == appState.accountGeneration
                        else { return }
                    }
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard owner == appState.accountGeneration else { return }
            if confirmed { stopOrders[threadID]?.terminalFrameReached() }
            guard confirmed else {
                ChatDiagTrace.record(
                    "canonical_stop_unconfirmed: \(stopEntry.sessionID)")
                if host?.currentThread()?.id == threadID {
                    // 「停止未确认」与「任务仍运行」分开
                    // 呈现（补3）：后者只认快照实证
                    let copy = StopRecoveryPolicy.presentation(
                        verdict: lastVerdict) == .stillRunning
                        ? "任务仍在运行" : "停止未确认"
                    host?.showNotice(L10n.string(copy))
                }
                kickConsumer()
                return
            }
            // 已确认结束才清记录与呈现（消费环已
            // 收口时此处幂等跳过）
            if let entry = appState.runLedger.entry(
                   forThreadID: threadID),
               entry.userEntryID == stopEntry.userEntryID, entry.sessionID == stopEntry.sessionID,
               entry.idempotencyKey == stopEntry.idempotencyKey, entry.runID == stopEntry.runID {
                if let config = appState.config {
                    appState.sharedLedgerStore()
                        .archiveTermination(
                            entry,
                            status: .other("interrupted"),
                            config: config)
                }
                if let uid = UUID(uuidString: entry.userEntryID) {
                    appState.runLedger.remove(userEntryID: uid)
                } else {
                    appState.runLedger.remove(threadID: threadID)
                }
                if ownsPresentation(threadID: threadID, entryID: stopEntry.userEntryID) {
                    sendTask?.cancel(); sendTask = nil
                    consumeTask?.cancel(); consumeTask = nil
                    isDrivingRun = false
                    drivingRunToken = nil
                    host?.finishPresentation(false, true)
                }
                host?.persistStoppedPartial(threadID, partialContent, partialOwnerID)
            }
        }
    }

    func resumeRunIfNeeded() async {
        guard !appState.isDemo, let host,
              sceneIsActive,
              let thread = host.currentThread() else { return }
        appState.markThreadRead(thread.id)
        focusThread(thread.id)
        guard !isDrivingRun else { return }
        recheckRecordedTurns()
        guard let entry = appState.runLedger.entries(forThreadID: thread.id).first else {
            // 进入的会话已无未落定 run：立即清除可能残留的转圈状态
            appState.clearThreadRunning(thread.id)
            return
        }
        if entry.runID == nil { kickPump(thread: thread) }
        else { kickConsumer() }
    }
}
