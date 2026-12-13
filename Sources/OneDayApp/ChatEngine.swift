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
        interruptInFlight.removeAll()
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
        host?.drainPending(thread)
        driveHead(thread: thread)
        recheckRecordedTurns()
    }

    func markLedgerStopRequested(userEntryID: UUID) {
        guard var entry = appState.runLedger.entry(forUserEntryID: userEntryID) else { return }
        entry.stopRequested = true
        appState.runLedger.upsert(entry)
    }

    // MARK: - 停止（先生核验③，380保留）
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
        guard ownsScreen || appState.runLedger.entry(forThreadID: threadID) != nil else { return }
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
                if let thread = host?.currentThread() { driveHead(thread: thread) }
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
        host?.drainPending(thread)
        guard appState.runLedger.entries(forThreadID: thread.id).first != nil else {
            appState.clearThreadRunning(thread.id)
            return
        }
        driveHead(thread: thread)
    }
}
