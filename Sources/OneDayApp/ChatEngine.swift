import Foundation
import Observation
import OneDayCore
import SwiftData
import SwiftUI

/// 聊天内核 380：单投递点deliver()直投形态
/// （HQ整层替换，泵/消费环/工单整删）。
/// 发送走deliver()单投递点Task直投，事件常驻
/// 驱动首帧（消费环整删）。停止确认保留，停止
/// 层与发送层解耦。ChatView经Host提供呈现叶子
/// 操作，引擎只管停止/恢复，不做投递调度。
/// 忙碌单源：账本在飞（isBusy），不再五源判定。

/// 单投递点结果三分（HQ）：受理／明确拒绝留标／未出门回 FIFO／不确定挂标只读核对。
enum DeliverOutcome {
    case accepted
    case rejected
    case prepareFailed
    case offlineParked
    case unconfirmed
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
    /// Host：ChatView 注入的呈现叶子操作（380精简版）
    struct Host {
        var currentThread: @MainActor () -> ChatThread?
        var threadByID: @MainActor (UUID) -> ChatThread?
        var drive: @MainActor (ChatThread, RunLedgerEntry) async -> Void
        var surfaceOrphans: @MainActor (ChatThread) async -> Void
        var drainPending: @MainActor (ChatThread) -> Void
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
        driveHead(thread: thread)
    }

    /// A snapshot delivered by this pump's own session.resume must not schedule
    /// another pass. An independent refresh or a later visit can resume recovery.
    func recheckRecordedTurns(sessionID: String? = nil) {
        guard sceneIsActive, let appState, !appState.isDemo, let thread = host?.currentThread(),
              !thread.isDeleted, !rewindingThreads.contains(thread.id) else { return }
        let bound = thread.serverSessionID ?? (thread.id == appState.sessionLedger.mainThreadID
            ? appState.sessionLedger.mainServerSessionID : nil)
        guard let bound, !bound.isEmpty, sessionID == nil || sessionID == bound else { return }
        let needsCheck = thread.entries.contains { user in
            guard !user.isDeleted, user.role == "user", !user.isVaultReceipt,
                  user.clientMessageID?.isEmpty == false else { return false }
            return Self.requiresRecordedTurnCheck(state: user.sendState, rowID: user.serverRowID,
                failure: user.sendFailed ? appState.turnState.record(for: user.id)?.lastFailureKind : nil)
                && appState.runLedger.entry(forUserEntryID: user.id)?.runID == nil
        }
        if needsCheck {
            Task { [weak self] in await self?.host?.surfaceOrphans(thread) }
        }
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
        let delay = delays[attempt]
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, let thread = self.host?.threadByID(threadID) else { return }
            await self.host?.surfaceOrphans(thread)
        }
    }

    func finishRecordedTurnCheck(_ id: UUID) {
        recordedTurnRetries.removeValue(forKey: id)
    }

    // MARK: - 引擎状态（380精简：泵/消费环/工单整删）
    var rewindingThreads: Set<UUID> = []
    /// 单投递点在飞集：deliver() 直投期间防同条重入（非调度装置）
    var deliveringEntryIDs: Set<UUID> = []
    var sendDeliveryStartedAt: [UUID: Date] = [:]
    var deviceContextByEntry: [UUID: ClientDeviceContextInjector.Snapshot] = [:]
    var activeRunUserEntryID: String?
    var activeRunThreadID: UUID?
    var isDrivingRun = false
    var drivingRunToken: UUID?
    /// HQ 停止序（表二）：epoch 作废在飞、本地先落标、
    /// interrupt 回执不落定、终局帧确认。判定单点在
    /// Core StopOrderMachine，引擎只执行
    var foregroundStore = ChatLiveTurnStore()
    var stopOrders: [UUID: StopOrderMachine] = [:]
    /// HQ interrupt 单飞+owed：二按登记 owed，首发答复后再发一次
    private var interruptTasks: [UUID: Task<Void, Never>] = [:]
    private var interruptOwed: Set<UUID> = []
    private var stopTerminalWaiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    private var stopContexts: [UUID: (entry: RunLedgerEntry, partial: String, partialOwnerID: UUID?, ownsScreen: Bool)] = [:]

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

    /// 账号切换/登出：引擎状态整清（380精简版）
    func reset() {
        chatVisibilityID = UUID()
        rewindingThreads.removeAll()
        activeRunUserEntryID = nil
        activeRunThreadID = nil
        isDrivingRun = false
        drivingRunToken = nil
        driveInFlightEntryIDs = []
        deliveringEntryIDs = []
        sendDeliveryStartedAt = [:]
        lastLedgerEntryIDs = []
        lastAdmittedEntryIDs = []
        observeGeneration += 1
        foregroundStore = ChatLiveTurnStore()
        stopOrders.removeAll()
        interruptTasks.values.forEach { $0.cancel() }
        interruptTasks.removeAll(); interruptOwed.removeAll()
        stopContexts.removeAll()
        let waiters = stopTerminalWaiters.values.flatMap { $0 }
        stopTerminalWaiters.removeAll(); waiters.forEach { $0.resume() }
    }

    // MARK: - 账本自订阅（380简化：不再互踢泵/消费环）

    func bind(host: Host) {
        self.host = host
        observeGeneration += 1
        observeLedgerOnce(generation: observeGeneration)
    }

    private var lastLedgerEntryIDs: Set<String> = []
    private var lastAdmittedEntryIDs: Set<String> = []
    private var observeGeneration = 0

    private func observeLedgerOnce(generation: Int) {
        guard let appState, generation == observeGeneration else { return }
        withObservationTracking {
            _ = appState.runLedger.entries
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.observeGeneration else { return }
                self.ledgerChanged()
                self.observeLedgerOnce(generation: generation)
            }
        }
    }

    /// 事件常驻驱动：新受理轮出现即直驱队首，轮落定摘账即 drain 待发 FIFO。
    func ledgerChanged() {
        guard let appState, !appState.isDemo else { return }
        let ids = Set(appState.runLedger.entries.map(\.userEntryID))
        let admitted = Set(appState.runLedger.entries
            .filter { SingleEntryDelivery.isAdmitted(runID: $0.runID) }
            .map(\.userEntryID))
        let admittedAdded = admitted.subtracting(lastAdmittedEntryIDs)
        let removed = lastLedgerEntryIDs.subtracting(ids)
        lastLedgerEntryIDs = ids
        lastAdmittedEntryIDs = admitted
        guard !admittedAdded.isEmpty || !removed.isEmpty,
              let thread = host?.currentThread() else { return }
        if !removed.isEmpty { host?.drainPending(thread) }
        driveHead(thread: thread)
    }

    /// 直驱账本队首（事件常驻，无消费环调度层）
    func driveHead(thread: ChatThread) {
        guard let appState, !appState.isDemo,
              let head = appState.runLedger.entry(forThreadID: thread.id),
              SingleEntryDelivery.consumerMayDrive(runID: head.runID, queueHeld: head.queueHeld),
              !isDriving(entryID: head.userEntryID) else { return }
        Task { [weak self] in await self?.host?.drive(thread, head) }
    }

    /// 连接恢复 drain：待发 FIFO 排空＋队首直驱＋记录轮复查
    func drainFromConnectionLayer() {
        guard let appState, !appState.isDemo,
              appState.config != nil, appState.hasDashboardAuth,
              let thread = host?.currentThread() else { return }
        reinterruptPendingStops()
        host?.drainPending(thread)
        driveHead(thread: thread)
        recheckRecordedTurns()
    }

    func markLedgerStopRequested(userEntryID: UUID) {
        guard var entry = appState.runLedger.entry(forUserEntryID: userEntryID) else { return }
        entry.stopRequested = true
        appState.runLedger.upsert(entry)
    }

    // MARK: - 停止整换（HQ LiveChatSession.stop/sendInterrupt/reinterrupt）
    /// 同步落标→本地 park→单飞 interrupt（owed 补发）→
    /// 回执不结算→终局帧驱动结算。快照轮询终局、
    /// interrupt 前置快照门、Bool 回执整删。
    func requestRunStop() {
        guard let thread = host?.currentThread() else { return }
        let threadID = thread.id
        if interruptTasks[threadID] != nil {
            // HQ 二按：epoch 再 bump 作废在飞，登记 owed 不吞
            stopOrders[threadID, default: StopOrderMachine()].beginStop()
            interruptOwed.insert(threadID)
            return
        }
        if let head = appState.runLedger.entry(forThreadID: threadID), head.admissionStatus == .queued {
            guard !head.stopRequested, let input = thread.entries.first(where: { $0.id.uuidString == head.userEntryID })
            else { return }
            host?.withdrawQueuedInput(input)
            return
        }
        let ownsScreen = ownsPresentation(threadID: threadID)
        guard ownsScreen || appState.runLedger.entry(forThreadID: threadID) != nil else { return }
        let owner = appState.accountGeneration
        Haptics.impact(.light)
        let anchorRow = appState.runLedger.entry(forThreadID: threadID)
            .flatMap { UUID(uuidString: $0.userEntryID) }
            .flatMap { uid in thread.entries.first { $0.id == uid }?.serverRowID }
        stopOrders[threadID, default: StopOrderMachine()].beginStop(anchorRowID: anchorRow)
        // HQ parkQueue 同步本地执行：排队条目立刻 held，不等服务端确认
        for var queued in appState.runLedger.entries(forThreadID: threadID)
        where queued.admissionStatus == .queued && !queued.queueHeld {
            queued.queueHeld = true
            appState.runLedger.upsert(queued)
        }
        let captured = ownsScreen ? host?.capturePartial() : nil
        if ownsScreen { host?.markStopRequested() }
        var stopEntry: RunLedgerEntry?
        if var entry = appState.runLedger.entry(forThreadID: threadID) {
            entry.stopRequested = true
            appState.runLedger.upsert(entry)
            stopEntry = entry
        }
        guard let stopEntry else {
            stopTerminalReached(threadID: threadID)
            if ownsScreen { host?.finishPresentation(false, true) }
            return
        }
        stopContexts[threadID] = (stopEntry, captured?.content ?? "", captured?.ownerID, ownsScreen)
        // 无 admission ID：不发 interrupt、不误判终局；
        // stopPending 落标，重连核对确认在跑后 reinterrupt
        guard stopEntry.runID != nil else {
            stopOrders[threadID]?.applyInterruptFailure(.pendingRetry)
            if host?.currentThread()?.id == threadID {
                host?.showNotice(L10n.string("停止未确认"))
            }
            return
        }
        interruptTasks[threadID] = Task { @MainActor [weak self] in
            guard let self, owner == appState.accountGeneration else { return }
            await self.sendInterrupt(threadID: threadID, entry: stopEntry, owner: owner)
            while owner == appState.accountGeneration, interruptOwed.contains(threadID) {
                interruptOwed.remove(threadID)
                guard stopOrders[threadID]?.interrupted == true,
                      stopOrders[threadID]?.submitHeld != true,
                      let current = appState.runLedger.entry(forThreadID: threadID)
                else { break }
                await sendInterrupt(threadID: threadID, entry: current, owner: owner)
            }
            if owner == appState.accountGeneration { interruptTasks[threadID] = nil }
        }
    }

    private func sendInterrupt(threadID: UUID, entry: RunLedgerEntry, owner: UUID) async {
        appState.startGatewaySyncIfNeeded()
        let outcome = await appState.gatewaySync.interruptOutcome(
            storedSessionID: entry.sessionID, generation: entry.executionGeneration,
            admissionID: entry.runID, holdQueue: true)
        guard owner == appState.accountGeneration else { return }
        switch outcome {
        case .accepted:
            stopOrders[threadID]?.interruptReceipt(ok: true)
        case .absentIdle:
            stopTerminalReached(threadID: threadID)
        case .refused(let code):
            await handleInterruptFailure(
                StopOrderMachine.classifyInterrupt(code: code, transportUnknown: false),
                threadID: threadID, entry: entry, owner: owner)
        case .transportUnknown:
            await handleInterruptFailure(
                .pendingRetry, threadID: threadID, entry: entry, owner: owner)
        }
    }

    private func handleInterruptFailure(
        _ failure: StopOrderMachine.InterruptFailure,
        threadID: UUID, entry: RunLedgerEntry, owner: UUID
    ) async {
        switch failure {
        case .profileGone:
            stopTerminalReached(threadID: threadID)
        case .pendingRetry:
            stopOrders[threadID]?.applyInterruptFailure(.pendingRetry)
        case .runtimeGone:
            // HQ: resume 一次，仍在跑 interrupt 新 runtime，否则 settle
            guard let snap = await appState.gatewaySync.refreshSnapshot(
                storedSessionID: entry.sessionID), owner == appState.accountGeneration
            else { stopTerminalReached(threadID: threadID); return }
            guard snap.running else { stopTerminalReached(threadID: threadID); return }
            let second = await appState.gatewaySync.interruptOutcome(
                storedSessionID: entry.sessionID, generation: snap.generation,
                admissionID: entry.runID, holdQueue: true)
            guard owner == appState.accountGeneration else { return }
            if second == .accepted { stopOrders[threadID]?.interruptReceipt(ok: true) }
            else if second == .absentIdle { stopTerminalReached(threadID: threadID) }
            else { stopOrders[threadID]?.applyInterruptFailure(.pendingRetry) }
        case .failedNotice:
            if host?.currentThread()?.id == threadID {
                host?.showNotice(L10n.string("停止失败"))
            }
        }
    }

    /// HQ reinterrupt：stopPending 轮显 ready/重连时补发一次；
    /// 再失败整篇恢复呈现+notice，永不丢完整回复
    func reinterruptPendingStops() {
        for (threadID, var machine) in stopOrders where machine.stopPending {
            guard machine.claimReinterrupt(),
                  let entry = appState.runLedger.entry(forThreadID: threadID),
                  entry.runID != nil else { continue }
            stopOrders[threadID] = machine
            let owner = appState.accountGeneration
            Task { @MainActor [weak self] in
                guard let self, owner == appState.accountGeneration else { return }
                let outcome = await appState.gatewaySync.interruptOutcome(
                    storedSessionID: entry.sessionID, generation: entry.executionGeneration,
                    admissionID: entry.runID, holdQueue: true)
                guard owner == appState.accountGeneration else { return }
                switch outcome {
                case .accepted:
                    stopOrders[threadID]?.interruptReceipt(ok: true)
                    stopOrders[threadID]?.terminalFrameReached()
                case .absentIdle:
                    stopTerminalReached(threadID: threadID)
                default:
                    stopOrders[threadID]?.restoreWholeReplyAfterFailedStop()
                    if host?.currentThread()?.id == threadID {
                        host?.showNotice(L10n.string("没能停止，回复已完整保留"))
                        if let thread = host?.currentThread() {
                            await host?.surfaceOrphans(thread)
                        }
                    }
                }
            }
        }
    }

    /// HQ stopTerminalReached：终局帧（complete/info
    /// running:false/error 终局/快照 absent）驱动，清
    /// 待确认、唤醒 waiter、摘账收口；不清 interrupted
    func stopTerminalReached(threadID: UUID) {
        stopOrders[threadID]?.terminalFrameReached()
        let waiters = stopTerminalWaiters.removeValue(forKey: threadID) ?? []
        waiters.forEach { $0.resume() }
        guard let context = stopContexts.removeValue(forKey: threadID) else { return }
        let stopEntry = context.entry
        if let entry = appState.runLedger.entry(forThreadID: threadID),
           entry.userEntryID == stopEntry.userEntryID, entry.sessionID == stopEntry.sessionID,
           entry.idempotencyKey == stopEntry.idempotencyKey, entry.runID == stopEntry.runID {
            if let config = appState.config {
                appState.sharedLedgerStore().archiveTermination(
                    entry, status: .other("interrupted"), config: config)
            }
            if let uid = UUID(uuidString: entry.userEntryID) {
                appState.runLedger.remove(userEntryID: uid)
            } else {
                appState.runLedger.remove(threadID: threadID)
            }
            if ownsPresentation(threadID: threadID, entryID: stopEntry.userEntryID) {
                isDrivingRun = false
                drivingRunToken = nil
                host?.finishPresentation(false, true)
            }
            host?.persistStoppedPartial(threadID, context.partial, context.partialOwnerID)
        }
    }

    /// HQ waitForStopTerminal(6s)：下一发送有界 hold，
    /// 超时 sentPastStop 放行不再无限 FIFO 堵
    func waitForStopTerminal(threadID: UUID, limit: Duration = .seconds(6)) async -> Bool {
        guard stopOrders[threadID]?.terminalPending == true else { return true }
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self else { return }
            let waiters = stopTerminalWaiters.removeValue(forKey: threadID) ?? []
            waiters.forEach { $0.resume() }
        }
        await withCheckedContinuation { stopTerminalWaiters[threadID, default: []].append($0) }
        timeout.cancel()
        return stopOrders[threadID]?.terminalPending != true
    }

    func resumeRunIfNeeded() async {
        guard !appState.isDemo, let host,
              sceneIsActive,
              let thread = host.currentThread() else { return }
        appState.markThreadRead(thread.id)
        focusThread(thread.id)
        guard !isDrivingRun else { return }
        recheckRecordedTurns()
        host.drainPending(thread)
        guard appState.runLedger.entries(forThreadID: thread.id).first != nil else {
            appState.clearThreadRunning(thread.id)
            return
        }
        driveHead(thread: thread)
    }
}
