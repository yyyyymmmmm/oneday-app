import Foundation
import SwiftData
import UIKit
import OneDayCore

/// App 级对账驱动（同步归 App 不归页面）：回前台/
/// 网络恢复/后台哨兵回铃三处触发（RootView），把
/// 账本里全部未落定 admission 在数据层逐条落定＋拉尾
/// ——用户停在任何页面（动态/点子/目标/资源库）都
/// 先落齐，点进聊天页时成品已在本地，聊天页只渲
/// 染已落定状态（大厂口径：同步是 App 的义务、不
/// 是页面的义务）。
///
/// 与前台引擎的分工（同轮单驱归引擎 drive 槽）：
/// - 前台 reconcileRun 是「正在看的那条线程」的唯
///   一驱动（直播呈现/审批卡/朗读只在那儿成立），
///   在席期间整线程认领，App 级整线程跳过；
/// - App 级落定在途的条目有条目级认领，前台
///   driveAcceptedTurn 据此跳过本轮（消费环见账
///   仍在即停环，落定完成后下次触发自会续驱）。
/// 落定语义与前台同源：状态只报命运、transcript
/// 才是成品（共用 recordedRunTurn/
/// healMissingUserEntries/RunTranscriptSettle/
/// RunFailureClassifier）；查不到保持未知——不记
/// missing 访问、不下终局裁决（归前台跨访问累
/// 计）、不定性失败/中断；绝不自动重发——runID
/// 缺失的条目（提交回执丢失）归前台同 key 重演
/// 取回路径（提交面动作），本面不碰。
extension AppState {

    /// 主线首次绑定时，目录 ID 可先于本地线程落盘。已绑定的线程必须与目录一致。
    func ownsRunSession(_ sessionID: String, thread: ChatThread, context: ModelContext) -> Bool {
        guard !sessionID.isEmpty, thread.modelContext === context, !thread.isDeleted else { return false }
        if thread.id == sessionLedger.mainThreadID, let main = sessionLedger.mainServerSessionID {
            return main == sessionID && (thread.serverSessionID == nil || thread.serverSessionID == main)
        }
        return thread.serverSessionID == sessionID
    }

    /// 单轮结果：settled＝本轮已落定（可续驱下一
    /// 轮）；deferred＝未落定（保持未知/仍在生成/
    /// 无从处置——本线程就此停，与消费环同序纪律）
    private enum AppRunReconcileOutcome {
        case settled
        case deferred
    }

    // MARK: - 触发面（一轮全账）

    /// App 级对账一轮：账本全部未落定 run 按线程
    /// 分组、线程内按提交序逐轮对账；本轮有落定
    /// 的线程收尾补一轮尾对账拉齐尾行。触发源在
    /// RootView（scenePhase 回前台/networkPath-
    /// Epoch/backgroundRunTerminalTick/冷启 .task）
    func reconcileAllRunsAtAppLevel(
        context: ModelContext
    ) async {
        // 连接层重连对账复用同一上下文（七件之4）
        reconcileContext = context
        guard !isDemo, phase == .connected, config != nil else { return }
        let generation = accountGeneration
        // 运行期新触发（哨兵回铃/网络恢复）合并成
        // 一次补跑：本轮快照之后落定的 run 不再等
        // 下一次外部触发才被看见
        guard appRunReconcileGate.request() else { return }
        while true {
            await performAppRunReconcilePass(
                context: context, generation: generation
            )
            // 换账号时闸已重置，旧轮次不碰新账号的闸
            guard accountGeneration == generation else { return }
            switch appRunReconcileGate.finishPass(
                success: true
            ) {
            case .done:
                return
            case .rerun:
                continue
            }
        }
    }

    private func performAppRunReconcilePass(
        context: ModelContext, generation: UUID
    ) async {
        guard !isDemo, phase == .connected, config != nil else { return }
        // Wait once per pass. Dashboard cookie authentication does not
        // require a separate API key, even on a cold launch.
        guard !runLedger.entries.isEmpty else { return }
        startGatewaySyncIfNeeded()
        guard await gatewaySync.awaitConnectionReady(seconds: 5), !Task.isCancelled,
              accountGeneration == generation else { return }
        let snapshot = runLedger.entries
        guard !snapshot.isEmpty else { return }
        let threads = (
            try? context.fetch(FetchDescriptor<ChatThread>())
        ) ?? []
        let threadsByID = Dictionary(
            threads.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // 线程序＝账本首次出现序、线程内逐轮按账
        // 本序（提交序），与前台消费环同纪律
        var threadOrder: [UUID] = []
        var entriesByThread: [UUID: [RunLedgerEntry]] = [:]
        for entry in snapshot {
            guard let tid = UUID(uuidString: entry.threadID)
            else { continue }
            if entriesByThread[tid] == nil {
                threadOrder.append(tid)
            }
            entriesByThread[tid, default: []].append(entry)
        }
        var settledThreadIDs: [UUID] = []
        for threadID in threadOrder {
            // 前台引擎正在驱动的线程整线程让行（认领集整删）
            if (chatEngine.isDrivingRun
                && chatEngine.activeRunThreadID == threadID) {
                continue
            }
            guard let thread = threadsByID[threadID],
                  let entries = entriesByThread[threadID]
            else { continue }
            var threadSettled = false
            for entry in entries {
                if !chatEngine.beginDrive(
                    entryID: entry.userEntryID
                ) { break }
                let outcome =
                    await reconcileOneRunAtAppLevel(
                        thread: thread, entry: entry,
                        context: context
                    )
                guard accountGeneration == generation else { return }
                chatEngine.endDrive(entryID: entry.userEntryID)
                if chatEngine.host?.currentThread()?.id == threadID,
                   chatEngine.sceneIsActive {
                    chatEngine.driveHead(thread: thread)
                }
                if outcome == .settled {
                    threadSettled = true
                } else {
                    // 队首未落定即停本线程：后轮不许
                    // 越过头条（与消费环同序纪律）
                    break
                }
            }
            if threadSettled {
                settledThreadIDs.append(threadID)
            }
        }
        // 拉尾：本轮有落定的线程补一轮尾对账——
        // 服务端主动写入/尾行修正随之到齐。与
        // ChatView 的 syncTailIfIdle 共用在飞登记
        // （beginTailSync），同线程同时只许一轮
        for threadID in settledThreadIDs {
            guard let thread = threadsByID[threadID],
                  beginTailSync(threadID) else { continue }
            let backfiller = SessionHistoryBackfiller(
                appState: self
            )
            _ = await backfiller.syncTail(
                thread: thread, context: context
            )
            guard accountGeneration == generation else { return }
            endTailSync(threadID)
        }
    }

    // MARK: - 单轮对账（数据层）

    private func reconcileOneRunAtAppLevel(
        thread: ChatThread, entry: RunLedgerEntry,
        context: ModelContext
    ) async -> AppRunReconcileOutcome {
        let generation = accountGeneration
        let originalSessionID = entry.sessionID
        func ownsSession() -> Bool {
            !Task.isCancelled && accountGeneration == generation
                && ownsRunSession(originalSessionID, thread: thread, context: context)
        }
        guard ownsSession(), thread.id.uuidString == entry.threadID,
              let uid = UUID(uuidString: entry.userEntryID),
              let live = runLedger.entry(forUserEntryID: uid),
              live.sessionID == entry.sessionID, live.runID == entry.runID,
              live.idempotencyKey == entry.idempotencyKey, live.threadID == entry.threadID,
              !chatEngine.deliveringEntryIDs.contains(uid),
              !BusyModeStore.hasUnverifiedPreviousDelivery(uid) else { return .deferred }
        // session.resume snapshot is the pending/queue-held
        // authority (receipt carries no queue_held on the real
        // server): re-bind a receipt-lost entry by submission
        // key (pending input_id) and refresh held/generation.
        var entry = live
        // 快照分类（七件之4）：服务端快照为真值，分类
        // 供停止门与 receipt 双证摘残账共用
        var snapshotVerdict: SnapshotLedgerVerdict?
        var snapshotEvidence: (pending: [CanonicalPendingAdmission], running: Bool)?
        if let snapshot = await gatewaySync.refreshSnapshot(
            storedSessionID: entry.sessionID) {
            snapshotEvidence = (pending: snapshot.pending,
                                running: snapshot.running)
            snapshotVerdict = SnapshotLedgerPolicy.verdict(
                admissionID: entry.runID,
                submissionID: entry.idempotencyKey,
                pending: snapshot.pending, running: snapshot.running)
            guard ownsSession(),
                  let latest = runLedger.entry(forUserEntryID: uid), latest.threadID == entry.threadID,
                  latest.sessionID == entry.sessionID,
                  latest.runID == entry.runID, latest.idempotencyKey == entry.idempotencyKey,
                  !chatEngine.deliveringEntryIDs.contains(uid) else { return .deferred }
            entry = latest
            var changed = false
            if entry.runID == nil {
                // 补2：无 admission ID 的记录恢复跳过
                // 分支——快照按原 submission_id 重绑不
                // 上即保持未知，不误判终局、不进停止收
                // 口（stopRequested 亦然，等重连复核）
                guard let restored = ChatEngine.recoveredAdmission(for: entry, snapshot: snapshot) else { return .deferred }
                entry = restored
                changed = true
                snapshotVerdict = SnapshotLedgerPolicy.verdict(
                    admissionID: entry.runID,
                    submissionID: entry.idempotencyKey,
                    pending: snapshot.pending, running: snapshot.running)
            }
            let pending = snapshot.pending.first { $0.admissionID == entry.runID }
            if let pending, pending.submissionID == nil || pending.submissionID == entry.idempotencyKey {
                entry.observeAdmission(pending.status, for: pending.admissionID)
                if entry.admissionStatus != latest.admissionStatus { changed = true }
            }
            guard ownsSession() else { return .deferred }
            if let gen = pending?.generation,
               entry.executionGeneration != gen {
                entry.executionGeneration = gen; changed = true
            }
            let held = snapshot.supportsQueueHold
                ? snapshot.queueHeld && (pending?.status == .queued || (pending == nil && entry.queueHeld))
                : entry.queueHeld && pending?.status != .started
            if entry.queueHeld != held {
                entry.queueHeld = held; changed = true
            }
            if changed { runLedger.upsert(entry) }
            // A held queue can belong to a later turn. If this admission
            // disappeared from pending, check its terminal receipt first.
            if held, pending != nil { return .deferred }
        }
        guard ownsSession(),
              let admissionID = entry.runID else {
            // 无受理 ID：跳过停止收口与终局判定（补2）
            return .deferred
        }
        if entry.stopRequested {
            // 补3：只对快照确认仍在 pending 的轮发停
            // 止；拿不到快照/已不在 pending 不发，保
            // 持未确认等重连按原提交 ID 复核
            let stopVerdict = StopRecoveryPolicy.verdict(
                admissionID: admissionID,
                submissionID: entry.idempotencyKey,
                snapshot: snapshotEvidence)
            if stopVerdict == .sendStop {
                _ = await gatewaySync.interrupt(
                    storedSessionID: entry.sessionID,
                    generation: entry.executionGeneration,
                    admissionID: admissionID, holdQueue: true)
            }
        }
        guard ownsSession() else { return .deferred }
        // receipt 第二证据（七件之4）：拒绝与未知分开
        // 拿，拒绝＋快照 absentIdle 双证才摘残账
        let receiptOutcome = await gatewaySync.receiptOutcome(
            storedSessionID: entry.sessionID, admissionID: admissionID, timeout: 5)
        let receipt: CanonicalAdmission?
        var refusalCode: String?
        switch receiptOutcome {
        case .admission(let admission): receipt = admission
        case .refused(let refusal):
            receipt = nil
            refusalCode = refusal.code
        case .unknown: receipt = nil
        }
        guard ownsSession() else { return .deferred }
        if chatEngine.isDrivingRun,
           chatEngine.activeRunThreadID == thread.id {
            return .deferred
        }
        guard let current = runLedger.entry(forUserEntryID: uid) else { return .settled }
        guard current.threadID == entry.threadID, current.sessionID == entry.sessionID, current.runID == admissionID,
              current.idempotencyKey == entry.idempotencyKey else { return .deferred }
        entry = current
        guard let receipt else {
            // 快照对账摘残账（七件之4）：receipt 明确
            // 拒绝不存在＋快照 absentIdle 双证，服务端
            // 真值清本地残账——先试 transcript 落定
            // （成品可能已落行），落不了摘账并把条目
            // 钉 manualOnly 浮现手动出口，不删条目、
            // 不自动重发不确定投递
            if ReceiptEvidencePolicy.verdict(
                receiptStatus: nil, refusalCode: refusalCode,
                snapshotVerdict: snapshotVerdict) == .retireResidual {
                if await settleRunFromTranscriptAtAppLevel(
                    thread: thread, entry: entry,
                    statusHint: nil, context: context) {
                    return .settled
                }
                guard ownsSession(),
                      runLedger.entry(forUserEntryID: uid)?.runID == admissionID
                else { return .deferred }
                runLedger.clearApproval(runID: admissionID, sessionID: entry.sessionID)
                runLedger.clearClarify(runID: admissionID, sessionID: entry.sessionID)
                runLedger.remove(userEntryID: uid)
                turnState.pinManualOnly(entryID: uid)
                return .settled
            }
            // A lost receipt is not terminal. Keep the background watcher
            // alive if no visible chat can take over after this pass.
            if !entry.queueHeld {
                watchBackgroundThreadRun(
                    threadID: thread.id, runID: admissionID, sessionID: entry.sessionID)
            }
            return .deferred
        }
        guard receipt.submissionID == nil || receipt.submissionID == entry.idempotencyKey,
              receipt.userRowID == nil || entry.userRowID == nil || receipt.userRowID == entry.userRowID
        else { return .deferred }
        var updated = entry
        updated.observeAdmission(receipt.status, for: receipt.admissionID)
        updated.executionGeneration = receipt.generation
            ?? updated.executionGeneration
        updated.userRowID = receipt.userRowID ?? updated.userRowID
        // queueHeld stays snapshot-owned (see above); the
        // receipt frame does not carry it on the real server.
        if updated.executionGeneration != entry.executionGeneration || updated.userRowID != entry.userRowID
            || updated.admissionStatus != entry.admissionStatus {
            runLedger.upsert(updated)
        }
        switch receipt.status {
        case .terminal, .cancelled:
            let hint = receipt.terminalHint(
                stopRequested: entry.stopRequested)
            runLedger.clearApproval(runID: admissionID, sessionID: entry.sessionID)
            runLedger.clearClarify(runID: admissionID, sessionID: entry.sessionID)
            if await settleRunFromTranscriptAtAppLevel(
                thread: thread, entry: updated,
                statusHint: hint, context: context) {
                return .settled
            }
            guard ownsSession(),
                  let latest = runLedger.entry(forUserEntryID: uid),
                  latest.threadID == entry.threadID, latest.sessionID == entry.sessionID,
                  latest.runID == admissionID, latest.idempotencyKey == entry.idempotencyKey,
                  let hint else { return .deferred }
            return settleRunFromStatusOutputAtAppLevel(
                thread: thread, entry: latest,
                status: hint, context: context)
                ? .settled : .deferred
        case .unknown:
            _ = await gatewaySync.resolveUnknown(
                storedSessionID: entry.sessionID,
                admissionID: admissionID,
                generation: receipt.generation
                    ?? entry.executionGeneration)
            guard ownsSession() else { return .deferred }
            if await settleRunFromTranscriptAtAppLevel(
                thread: thread, entry: updated,
                statusHint: nil, context: context) {
                return .settled
            }
            return .deferred
        case .queued, .started, .steered:
            watchBackgroundThreadRun(
                threadID: thread.id, runID: admissionID,
                sessionID: entry.sessionID)
            return .deferred
        }
    }

    // MARK: - transcript 落定（数据层）

    /// 前台 settleRunFromTranscript 的数据层同构：
    /// 拉服务端会话历史→补缺→锚定本轮段→整段落
    /// 定。段未出现（服务端还没 flush 完/无证据）
    /// 回 false，调用方按保持未知处置
    func settleRunFromTranscriptAtAppLevel(
        thread: ChatThread, entry: RunLedgerEntry,
        statusHint: CanonicalTerminalHint?,
        context: ModelContext
    ) async -> Bool {
        let owner = accountGeneration
        guard thread.id.uuidString == entry.threadID,
              ownsRunSession(entry.sessionID, thread: thread, context: context),
              let history = try? await performAdmin(
            { client, cfg in
                try await client.sessionMessages(
                    config: cfg, id: entry.sessionID
                )
            }
        ), !Task.isCancelled, owner == accountGeneration,
           ownsRunSession(entry.sessionID, thread: thread, context: context),
           let id = UUID(uuidString: entry.userEntryID),
           let current = runLedger.entry(forUserEntryID: id),
           current.threadID == thread.id.uuidString, current.sessionID == entry.sessionID,
           current.runID == entry.runID, current.idempotencyKey == entry.idempotencyKey
        else { return false }
        // 与前台落定同序：段落定之前先对账补缺
        let messages = healMissingUserEntries(
            thread: thread, sessionID: entry.sessionID,
            messages: history, context: context
        )
        guard let settled = Self.recordedRunTurn(
            thread: thread, entry: current, messages: messages
        ) else { return false }
        // 空落定守卫（与前台同口径）：段无可见内容
        // 而本轮半截条目有正文时不许落定——整段替
        // 换会删掉唯一副本且不插新条目，回复消失。
        if !settled.failed, !settled.hasVisibleContent,
           thread.entries.contains(where: {
               $0.turnOwnerID?.uuidString == entry.userEntryID
                   && ($0.turnPartRole == "partialText"
                       || $0.turnPartRole == "partialAnswer")
                   && !$0.content.trimmingCharacters(
                       in: .whitespacesAndNewlines).isEmpty
           }) {
            return false
        }
        if settled.failed, entry.stopRequested || statusHint?.status == .interrupted || statusHint?.status == .cancelled {
            return false // A failed-turn marker contains no answer. Keep the local partials via the status path.
        }
        applySettledTurnData(
            thread: thread, entry: entry,
            settled: settled, statusHint: statusHint,
            context: context
        )
        return true
    }

    /// 状态合成兜底（transcript 无段但状态已终
    /// 局）：与前台 settleRunFromStatusOutput 同分
    /// 型——failed 判失败（停止意图在场按被取消关
    /// 账）；interrupted/cancelled 静默关账（删半
    /// 截、摘账，不冒充完成、不判失败）；completed
    /// 只认状态 output 本体合成（数据层无直播装
    /// 配器可作 fallbackText），无 output 保持未知
    private func settleRunFromStatusOutputAtAppLevel(
        thread: ChatThread, entry: RunLedgerEntry,
        status: CanonicalTerminalHint,
        context: ModelContext
    ) -> Bool {
        if let config, [.failed, .interrupted, .cancelled].contains(status.status) {
            let outcome: LedgerStatus = entry.stopRequested || status.status == .interrupted ? .other("interrupted")
                : (status.status == .cancelled ? .cancelled : .failed)
            sharedLedgerStore().archiveTermination(entry, status: outcome, config: config)
        }
        if status.status == .failed,
           !entry.stopRequested {
            let failure = RunFailureClassifier.classify(
                errorText: status.error,
                outputText: status.output
            )
            // 后台失败时没有直播视图可供重建，原地保留同轮内容。
            TurnProcessPreservation.promotePartials(in: thread, ownerID: entry.userEntryID)
            try? context.save()
            if let uid = UUID(
                uuidString: entry.userEntryID
            ) {
                runLedger.remove(userEntryID: uid)
            }
            markRunFailedAtAppLevel(
                thread: thread, entry: entry,
                failure: failure, context: context
            )
            finishThreadRun(
                thread.id, currentVisibleThreadID: nil,
                failed: true
            )
            return true
        }
        if status.status == .interrupted
            || status.status == .cancelled
            || (status.status == .failed
                && entry.stopRequested) {
            TurnProcessPreservation.promotePartials(in: thread, ownerID: entry.userEntryID)
            try? context.save()
            if let uid = UUID(
                uuidString: entry.userEntryID
            ) {
                runLedger.remove(userEntryID: uid)
            }
            finishThreadRun(
                thread.id, currentVisibleThreadID: nil,
                failed: false
            )
            return true
        }
        if status.status == .completed,
           let output = status.output,
           !output.trimmingCharacters(
               in: .whitespacesAndNewlines
           ).isEmpty {
            let settled = SettledRunTurn(
                found: true, toolCards: [],
                reasoning: nil, finalText: output,
                failed: false, failureText: nil,
                finalTexts: [output]
            )
            applySettledTurnData(
                thread: thread, entry: entry,
                settled: settled, statusHint: status,
                context: context
            )
            return true
        }
        return false
    }

    /// 落定呈现钩子（前台独有件）：思考秒数/未核验
    /// 标/直播段映射/失败呈现/送达清乐观快照。
    /// 数据效果只此一份（内核2期落定双实现收一），
    /// App 级传 nil 走静默口径（§140）
    struct SettledTurnPresentation {
        var thinkingSeconds: Double? = nil
        var checkpoints: [TurnProcessPreservation.Checkpoint] = []
        var unverified = false
        var retainObserved = true
        var userStopped = false
        var beforeDeletePartials: (@MainActor () -> Void)? = nil
        var onUserDelivered: (@MainActor (UUID) -> Void)? = nil
        var onAssistantLanded: (@MainActor (ChatEntry, String, Bool) -> Void)? = nil
    }

    enum SettledTurnOutcome {
        case failed(HermesError)
        case settled(landed: ChatEntry?, texts: [String], handledAsReply: Bool)
    }

    /// 落定唯一实现：整段替换半截、失败挂标记、成
    /// 功钉桩＋送达＋清重试账、工具卡/正文/附件落
    /// 盘、摘账本。前台与 App 级共用本函数，呈现
    /// 差异只经 SettledTurnPresentation 钩子注入
    @discardableResult
    func applySettledTurnData(
        thread: ChatThread, entry: RunLedgerEntry,
        settled incoming: SettledRunTurn,
        statusHint: CanonicalTerminalHint?,
        context: ModelContext,
        presentation: SettledTurnPresentation? = nil
    ) -> SettledTurnOutcome {
        var settled = incoming
        // 用户可以在聊天里修改动态。即使随后回复中断，已经成功的工具写入也要回读。
        if settled.toolCards.contains(where: {
            ["oneday_feed_publish", "oneday_feed_manage", "oneday_feed_brief_update"].contains($0.toolName)
        }) {
            sessionScope.feedStore.refreshAfterChat(appState: self)
        }
        if settled.toolCards.contains(where: {
            ["oneday_idea_save", "oneday_idea_propose", "oneday_idea_manage"].contains($0.toolName)
        }) {
            sessionScope.ideasStore().refreshAfterChat(appState: self)
        }
        let saved = TurnProcessPreservation.Checkpoint.saved(in: thread, ownerID: entry.userEntryID)
        let live = presentation?.checkpoints ?? []
        let checkpoints = live.contains(where: { $0.thought.text != nil || $0.thought.seconds != nil })
            ? live : saved.map { row in
                TurnProcessPreservation.Checkpoint(
                    thought: .init(text: row.reasoning, seconds: row.reasoningSeconds), card: row.toolCard)
            }
        if settled.hasVisibleContent, settled.toolCards.isEmpty {
            let observedTools = saved.filter { $0.toolCard != nil }
            settled.toolCards = observedTools.compactMap(\.toolCard)
            settled.toolCardDates = observedTools.map { $0.createdAt }
        }
        let observed = thread.sortedEntries.filter { row in
            row.turnOwnerID?.uuidString == entry.userEntryID && (row.turnPartRole == "partialText" || row.turnPartRole == "partialAnswer")
        }.map(\.content)
        if presentation?.retainObserved != false {
            settled.retainObservedPrefix(observed, fallbackDate: Date(), finalStepOnly: incoming.textOrigins.isEmpty && statusHint?.output == incoming.finalText)
        }
        // 思考保全单点（思考全审整合）：删半截前先取
        // 半截思考与落定思考拼齐，状态路后半截不冲掉
        // 半截前半截。
        let effectiveReasoning = TurnProcessPreservation
            .mergedReasoning(
                settled: settled.reasoning,
                partial: TurnProcessPreservation.partialReasoning(
                    in: thread, ownerID: entry.userEntryID
                )
            )
        var placement = TurnProcessPreservation.Placement(
            summary: effectiveReasoning, seconds: presentation?.thinkingSeconds,
            observed: checkpoints, settled: settled)
        let splitThoughts = !placement.byToolID.isEmpty
        // 空落定最后一道门（成功与失败同口径）：落定
        // 无可见内容时半截原地晋升、不删——唯一副本
        // 删了不插＝回复/思考消失（2026-12-12）。
        if !settled.hasVisibleContent {
            TurnProcessPreservation.promotePartials(
                in: thread, ownerID: entry.userEntryID
            )
            try? context.save()
        } else {
            presentation?.beforeDeletePartials?()
            deleteTurnPartialsAtAppLevel(
                thread: thread, entry: entry,
                context: context
            )
        }
        let userStopped = entry.stopRequested
            || presentation?.userStopped == true
        if !isDemo, let config = config {
            let status: LedgerStatus = userStopped || statusHint?.status == .interrupted ? .other("interrupted") : statusHint?.status == .cancelled ? .cancelled
                : (settled.failed || statusHint?.status == .failed || statusHint?.status == .interrupted ? .failed : .completed)
            sharedLedgerStore().archive(entry, settled: settled, status: status, config: config)
        }
        if settled.failed && !userStopped {
            // 失败定性同前台：服务端明示 interrupted
            // 终态优先于文本分型——是被打断，不是
            // 生成失败（文案口径见 SendFailure 六档）
            let failure: HermesError =
                statusHint?.status == .interrupted
                ? .runInterrupted
                : RunFailureClassifier.classify(
                    errorText: statusHint?.error,
                    outputText: statusHint?.output
                        ?? settled.failureText
                )
            ChatDiagTrace.record(
                "run 失败分型（App 级落定）kind=\(failure)"
                    + " run=\(entry.runID ?? "-")"
            )
            if let uid = UUID(
                uuidString: entry.userEntryID
            ) {
                runLedger.remove(userEntryID: uid)
            }
            // 失败轮过程保留（思考全审洞 2）：已产出
            // 工具/正文/思考入账，失败标记另挂，不许
            // 因终局形态整轮冲掉。
            if settled.hasVisibleContent || (effectiveReasoning != nil && saved.isEmpty) {
                TurnProcessPreservation.insertProcessEntries(
                    thread: thread,
                    ownerID: UUID(uuidString: entry.userEntryID),
                    toolCards: settled.toolCards,
                    toolCardDates: settled.toolCardDates,
                    texts: settled.displayTexts,
                    reasoning: effectiveReasoning,
                    reasoningSeconds: presentation?.thinkingSeconds,
                    placement: placement, context: context
                )
                try? context.save()
            }
            if presentation == nil {
                markRunFailedAtAppLevel(
                    thread: thread, entry: entry,
                    failure: failure, context: context
                )
                finishThreadRun(
                    thread.id, currentVisibleThreadID: nil,
                    failed: true
                )
            }
            return .failed(failure)
        }
        if let userEntry = thread.entries.first(
            where: { $0.id.uuidString == entry.userEntryID }
        ) {
            // 落定钉桩（四处收口之四）：判定同
            // ReceiptRowBinding，已钉异值不覆写；
            // 新钉才校正 createdAt 为服务端行时刻
            if case .pin(let pinned) = ReceiptRowBinding
                .decision(
                    existingRowID: userEntry.serverRowID,
                    incomingRowID: settled.userRowID) {
                userEntry.serverRowID = pinned
                if let rowDate = settled.userRowDate {
                    userEntry.createdAt = rowDate
                }
            }
            userEntry.markSendState(.delivered, in: context)
            presentation?.onUserDelivered?(userEntry.id)
            // 落定成功清本条重试记账（单点、按条目）
            turnState.clear(entryID: userEntry.id)
        }
        let endDate = Date()
        let ownerID = UUID(uuidString: entry.userEntryID)
        let toolIndex = settled.toolCards.isEmpty ? nil : SessionHistoryInserter.ToolTurnIndex(thread.entries)
        for (index, card) in settled.toolCards.enumerated() {
            let callDate = settled.toolCardDates.indices.contains(index) ? settled.toolCardDates[index] : nil
            guard toolIndex?.admit(card, ownerID: ownerID, date: callDate) != false else { continue }
            let cardEntry = ChatEntry(
                role: "tool", content: "", thread: thread,
                toolCard: card
            )
            cardEntry.createdAt = callDate ?? endDate.addingTimeInterval(Double(index) * 0.001)
            context.insert(cardEntry)
            cardEntry.turnOwnerID = ownerID
            cardEntry.turnPartRole = "tool"
        }
        placement.bind(to: thread, ownerID: ownerID, cards: settled.toolCards)
        if !settled.attachments.isEmpty {
            DeliveryStore.shared.ingest(settled.attachments)
        }
        let texts = settled.displayTexts
        var landedAssistantEntry: ChatEntry?
        if ChatView.settledTurnAffectsFileLibrary(
            attachments: settled.attachments, texts: texts
        ) {
            noteFileLibraryChanged()
        }
        for (textIndex, text) in texts.enumerated() {
            let isLast = textIndex == texts.count - 1
            let carriesSummary = splitThoughts ? isLast : textIndex == 0
            // 双落定幂等（与前台同口径）：同服务端行
            // 已入账不重复插，防收敛删重留错份。
            let origin = settled.textOrigins.indices
                .contains(textIndex)
                ? settled.textOrigins[textIndex] : nil
            let settledRowID = origin?.rowID
                ?? (texts.count == 1
                    ? settled.assistantRowID : nil)
            if let settledRowID,
               thread.entries.contains(where: {
                   $0.role == "assistant"
                       && $0.serverRowID == settledRowID
               }) {
                continue
            }
            // 双落定幂等（2026-12-13 主线双份）：状态
            // output 落定段无行号，终局帧/回执/恢复三
            // 路竞跑时旧守卫只认行号、无行号段会插第
            // 二份。同轮 owner＋逐字同文已在账即跳过
            // 并认领既有条目为落定份，只出现一次。
            if settledRowID == nil, let ownerID,
               let existing = thread.entries.first(where: {
                   $0.role == "assistant"
                       && $0.turnOwnerID == ownerID
                       && $0.content.trimmingCharacters(
                           in: .whitespacesAndNewlines)
                           == text.trimmingCharacters(
                               in: .whitespacesAndNewlines)
               }) {
                if landedAssistantEntry == nil {
                    landedAssistantEntry = existing
                }
                continue
            }
            let assistantEntry = ChatEntry(
                role: "assistant", content: text,
                thread: thread,
                reasoning: carriesSummary ? placement.remaining.text : nil,
                reasoningSeconds: carriesSummary ? placement.remaining.seconds : nil
            )
            assistantEntry.turnOwnerID = UUID(uuidString: entry.userEntryID)
            assistantEntry.turnPartRole = isLast ? "answer" : "narration"
            assistantEntry.serverRowID = settledRowID
            // 选择框挂末段（段末行落点）
            if isLast {
                if assistantEntry.serverRowID == nil,
                   let optionsRowID = settled.optionsRowID {
                    assistantEntry.serverRowID = optionsRowID
                }
                if let options = settled.options,
                   let optionsRowID = settled.optionsRowID {
                    optionsOverlay.seed(
                        threadID: thread.id,
                        card: .init(
                            serverRowID: optionsRowID,
                            options: options
                        )
                    )
                }
            }
            let baseDate = settled.assistantRowDate
                ?? endDate.addingTimeInterval(
                    Double(settled.toolCards.count) * 0.001
                        + 0.001
                )
            assistantEntry.createdAt = origin?.date ?? baseDate
                .addingTimeInterval(
                    Double(textIndex) * 0.001
                )
            context.insert(assistantEntry)
            if landedAssistantEntry == nil {
                landedAssistantEntry = assistantEntry
            }
            presentation?.onAssistantLanded?(
                assistantEntry, text, isLast)
            // 无服务端行号＝待核验（与前台落定同口
            // 径）：尾对账按行覆写自愈，不许半截与
            // 全文双份并存
            if presentation?.unverified == true
                || assistantEntry.serverRowID == nil {
                UnverifiedEntryStore.shared.mark(
                    assistantEntry.id
                )
            }
            thread.updatedAt = Date()
        }
        // 无正文只有工具/首段幂等跳过：思考挂工具条
        // 目或纯思考载体，不许无处挂而消失（保全单点，
        // 已有思考不覆写）。
        TurnProcessPreservation.attachReasoning(
            placement.remaining.text,
            seconds: placement.remaining.seconds,
            thread: thread,
            ownerID: UUID(uuidString: entry.userEntryID),
            candidates: thread.entries.filter {
                $0.serverRowID != nil
                    && $0.serverRowID == settled.assistantRowID
            },
            includeTools: !splitThoughts, context: context
        )
        if !settled.toolCards.isEmpty || !texts.isEmpty {
            ChatSaveCoalescer.shared.flushNow(
                context: context,
                reason: "runSettledAppLevel"
            )
        }
        if let uid = UUID(uuidString: entry.userEntryID) {
            // 清账只清本轮这条（§451 同口径）
            runLedger.remove(userEntryID: uid)
        }
        // Live replies and receipt reconciliation share this commit point.
        // History repair has no terminal receipt and must not produce a preview.
        var handledAsReply = false
        if !isDemo, !userStopped, !settled.failed, statusHint?.status == .completed,
           landedAssistantEntry != nil, !thread.isPendingDeletion,
           ownsRunSession(entry.sessionID, thread: thread, context: context),
           let runID = entry.runID, let text = settled.finalText {
            // A muted reply must not reappear as a long-running task alert.
            handledAsReply = true
            router.replyNotifications.notifyIfNeeded(
                threadID: thread.id, title: thread.title,
                sessionID: entry.sessionID, runID: runID, finalText: text,
                appIsActive: UIApplication.shared.applicationState == .active
            )
        }
        if presentation == nil {
            // 已链接旁聊一轮完整落地：顶刷新令牌等服
            // 务端 AI 标题（与前台落定同点）
            if thread.serverSessionID != nil,
               thread.id != sessionLedger.mainThreadID {
                noteLinkedSideChatTurnFinished()
            }
            finishThreadRun(
                thread.id, currentVisibleThreadID: nil,
                failed: false
            )
            // 回合落定后跟一次 Hermes 身份（与前台同点）
            Task {
                await refreshIdentitySurfaces(force: true)
            }
        }
        return .settled(landed: landedAssistantEntry, texts: texts, handledAsReply: handledAsReply)
    }

    /// 整段替换的删除面（数据层）：本轮半截候选
    /// （turnPartialCandidates 单点谓词，与前台整
    /// 段替换共用）；直播条目不在本层（无直播态）
    private func deleteTurnPartialsAtAppLevel(
        thread: ChatThread, entry: RunLedgerEntry,
        context: ModelContext
    ) {
        guard let userEntry = thread.entries.first(
            where: { $0.id.uuidString == entry.userEntryID }
        ) else { return }
        for candidate in ChatView.turnPartialCandidates(
            in: thread, userEntry: userEntry
        ) {
            // Older imports also lack server row IDs and owners. A missing
            // coordinate alone does not identify a provisional tool call.
            if candidate.role == "tool", candidate.turnPartRole?.hasPrefix("partial") != true { continue }
            context.delete(candidate)
        }
        try? context.save()
    }

    /// run 落定失败的标记落点（数据层）：与前台
    /// markRunFailure 同效果——用户条目挂失败标记
    /// ＋成因落重试账（点标记重发时载荷走暂存店按
    /// 条目 id 重建，本层无在飞载荷可补）
    private func markRunFailedAtAppLevel(
        thread: ChatThread, entry: RunLedgerEntry,
        failure: HermesError, context: ModelContext
    ) {
        guard let userEntry = thread.entries.first(
            where: { $0.id.uuidString == entry.userEntryID }
        ) else { return }
        userEntry.markSendState(.failed, in: context)
        turnState.setFailureKind(
            entryID: userEntry.id,
            kind: SendFailureKind.classify(run: failure)
        )
    }

    // MARK: - 落定共用件（自 ChatView 迁来，前台与 App 级共用一份）

    /// 历史可能尚未写入本轮。即使只剩一条账本，也不能用同文或末条问答推断归属。
    /// 已核验行号允许历史省略 submission_id，缺行号时必须精确命中本轮的提交标识。
    static func recordedRunTurn(
        thread: ChatThread, entry: RunLedgerEntry, messages: [SessionMessage]
    ) -> SettledRunTurn? {
        guard thread.id.uuidString == entry.threadID,
              let user = thread.entries.first(where: { $0.id.uuidString == entry.userEntryID }),
              user.role == "user", !user.isDeleted,
              user.clientMessageID == nil || user.clientMessageID == entry.idempotencyKey
        else { return nil }
        let receiptRow = entry.userRowID.flatMap { Int($0) }
        if let pinned = user.serverRowID, let receiptRow, pinned != receiptRow { return nil }
        guard let match = ChatEngine.recordedTurn(
            in: messages, submissionID: entry.idempotencyKey, rowID: user.serverRowID ?? receiptRow
        ), match.result.found else { return nil }
        return match.result
    }

    /// 落定对账补缺（0.36.29，题 B 自愈）：新建旁聊
    /// 首发出现过「服务端存档完好、本地线程只剩助
    /// 手回复」的首句消失——静态审计已排除发送/落
    /// 盘/导入/落定四链的删除与过滤路径，剩余嫌疑
    /// 在新建＋切换＋首发同瞬间的本地时序缝（未证
    /// 死，定案等级中）。修法不赌竞态细节：以已拉
    /// 取的 transcript 为锚，Core 对账判缺（内容＋
    /// 时间窗、只认 user 条目），缺的补回呈现层；
    /// 发送链与落盘删除面一律不动。补缺发生时记
    /// 一条诊断读数（会话 id＋补回条数）留证，供
    /// 后续升格定案
    @discardableResult
    func healMissingUserEntries(
        thread: ChatThread, sessionID: String,
        messages history: [SessionMessage],
        context: ModelContext
    ) -> [SessionMessage] {
        let messages = SessionHistoryInserter.visiblePage(history, thread: thread, context: context)
        let localUsers = thread.entries
            .filter { !$0.isDeleted && $0.role == "user" && !$0.isHistorySteer }
            .map {
                (content: $0.content, createdAt: $0.createdAt,
                 filePaths: $0.remoteFilePaths,
                 imagePaths: $0.remoteImagePaths)
            }
        let reconcile = RunTranscriptSettle.reconcileUserMessages(
            messages: messages, localUserEntries: localUsers
        )
        // §121 题二 a（对账回填）：配上对但本地条目缺
        // 服务端附件路径的，把路径集回填落盘——发送
        // 回填（sendTask）管新消息，本路管存量（发送
        // 回填上线前已发的消息在本线程下一次落定自
        // 动补牌）。定位键＝规范正文＋createdAt（与
        // Core 配对同锚）；回填只补缺字段、不动正文
        if !reconcile.pathBackfills.isEmpty {
            var backfilled = 0
            for backfill in reconcile.pathBackfills {
                guard let entry = thread.entries.first(where: {
                    $0.role == "user"
                        && !$0.isHistorySteer
                        && $0.createdAt == backfill.createdAt
                        && SessionHistoryImport
                            .normalizedUserContent($0.content)
                            .text.trimmingCharacters(
                                in: .whitespacesAndNewlines
                            ) == backfill.text
                }) else { continue }
                if !backfill.filePaths.isEmpty,
                   entry.remoteFilePaths.isEmpty {
                    entry.remoteFilePathsData =
                        try? JSONEncoder().encode(backfill.filePaths)
                    backfilled += 1
                }
                if !backfill.imagePaths.isEmpty,
                   entry.remoteImagePaths.isEmpty {
                    entry.remoteImagePathsData =
                        try? JSONEncoder().encode(backfill.imagePaths)
                    backfilled += 1
                }
            }
            if backfilled > 0 {
                try? context.save()
                ChatDiagTrace.record(
                    "落定回填附件路径 session=\(sessionID) fields=\(backfilled)"
                )
            }
        }
        let knownUserIDs = Set(thread.entries.compactMap { $0.role == "user" ? $0.serverRowID : nil })
        let missing = SessionHistoryImport.visibleTranscript(reconcile.missing).filter { message in
            guard let id = Int(exactly: message.id), id > 0 else { return true }
            return !knownUserIDs.contains(id)
        }
        guard !missing.isEmpty else { return messages }
        for message in missing {
            // 0.46.1（§116）：补回也走规范化——展开块
            // 还原成干净正文＋附件路径落盘，不把给模型
            // 的脚手架原文补进气泡
            let normalized = SessionHistoryImport
                .normalizedUserContent(message.content)
            let healed = ChatEntry(
                role: "user", content: normalized.text,
                thread: thread,
                sourceQuote: normalized.sourceQuote,
                remoteImagePaths: normalized.imagePaths,
                remoteFilePaths: normalized.fileRefs
            )
            // 时刻以服务端存档为准（排序锚）；存档
            // 无时刻时保留插入时刻（落定助手条目随
            // 后以当前时刻落位，相对序仍成立）
            if let date = message.date {
                healed.createdAt = date
            }
            // 台账 187：补回条目出自服务端行——同点
            // 钉桩＋镜像（与导入落盘同口径）
            if message.id > 0 {
                healed.serverRowID = Int(exactly: message.id)
            }
            healed.applyReactions(message.reactions)
            context.insert(healed)
        }
        try? context.save()
        ChatDiagTrace.record(
            "落定补缺 session=\(sessionID) healed=\(missing.count)"
        )
        return messages
    }
}

// MARK: - Run-scoped tool approvals

extension AppState {
    /// 对话流里抛出的待确认工具审批（中枢「审核」段
    /// 聚合用）：本机 run 账本的 pending。裁决后或
    /// 终态清掉对应 requestID。
    var hubLiveToolApprovals: [ExecApprovalRecord] {
        runLedger.entries.flatMap { entry in
            entry.pendingApprovals.map { pending in
                let prompt = pending.prompt
                return ExecApprovalRecord(requestID: prompt.requestID, runID: entry.runID, sessionID: entry.sessionID,
                    answerable: entry.runID != nil && !prompt.requestID.hasPrefix("fallback:"),
                    command: prompt.command, description: prompt.description, choices: prompt.choices,
                    status: "pending", createdAt: pending.createdAt.timeIntervalSince1970)
            }
        }
    }
    var hubPendingToolApprovals: [ExecApprovalRecord] {
        HubPendingActions.approvals(live: hubLiveToolApprovals, decided: hubRecentToolDecisions)
    }

    var hubPendingActionCount: Int {
        HubPendingActions.count(
            approvals: hubPendingToolApprovals,
            reviewIDs: sharedGoalsStore().awaitingReview.map(\.id)
        )
    }

    /// Pull only active admissions belonging to this account. The snapshot
    /// handler validates generation, admission and sequence before merging.
    func refreshHubToolApprovals() async -> Bool {
        let owner = accountGeneration
        let ledger = runLedger
        let sessions = Set(ledger.entries.compactMap {
            $0.runID?.isEmpty == false ? $0.sessionID : nil
        })
        guard !sessions.isEmpty else { return true }
        if !isDemo { startGatewaySyncIfNeeded() }
        guard await gatewaySync.awaitConnectionReady(seconds: 5), !Task.isCancelled,
              owner == accountGeneration, ledger === runLedger else { return false }
        var complete = true
        for id in sessions.sorted() {
            guard !Task.isCancelled, owner == accountGeneration, ledger === runLedger else { return false }
            guard ledger.entries.contains(where: { $0.sessionID == id && $0.runID != nil }) else { continue }
            let result = await gatewaySync.refreshSnapshot(storedSessionID: id)
            if result == nil { complete = false }
        }
        return complete && owner == accountGeneration && ledger === runLedger
    }

    func submitToolApproval(
        _ record: ExecApprovalRecord, choice: String
    ) async -> ApprovalSendOutcome {
        let ledger = runLedger
        guard record.isPending, record.answerable,
              record.choices.contains(choice),
              !hubRecentToolDecisions.contains(where: {
                  $0.runRequestKey == record.runRequestKey
              }),
              ledger.beginApprovalSubmission(record.runRequestKey)
        else {
            return .unconfirmed(originalError: CancellationError())
        }
        let owner = accountGeneration
        defer { ledger.endApprovalSubmission(record.runRequestKey) }
        let outcome: ApprovalSendOutcome
        if let admissionID = record.runID,
           let entry = runLedger.entries.first(where: {
               $0.runID == admissionID && $0.sessionID == record.sessionID
           }),
           let pending = entry.pendingApprovals.first(where: {
               $0.prompt.requestID == record.id
           }) {
            guard pending.prompt.choices.contains(choice), pending.prompt.command == record.command,
                  pending.prompt.description == record.description, !entry.stopRequested,
                  record.createdAt == pending.createdAt.timeIntervalSince1970 else {
                return .unconfirmed(originalError: CancellationError())
            }
            @MainActor func isCurrent() -> Bool {
                guard owner == accountGeneration, ledger === runLedger else { return false }
                return ledger.entries.contains {
                    $0.userEntryID == entry.userEntryID && $0.runID == admissionID && $0.sessionID == entry.sessionID
                        && !$0.stopRequested && $0.pendingApprovals.contains(pending)
                }
            }
            startGatewaySyncIfNeeded()
            guard await gatewaySync.awaitConnectionReady(seconds: 5), isCurrent() else {
                return .unconfirmed(originalError: CancellationError())
            }
            switch await gatewaySync.approveOutcome(
                storedSessionID: entry.sessionID,
                generation: pending.prompt.executionGeneration
                    ?? entry.executionGeneration,
                promptID: record.id, choice: choice, serverRequestID: pending.prompt.serverRequestID,
                isCurrent: isCurrent) {
            case .result(let receipt):
                outcome = receipt["status"] as? String == "already_resolved" ? .deliveredAfterReconcile : .sent
            case .refused(let refusal):
                // A refusal that proves the prompt is no longer
                // live is a delivered-after-reconcile outcome;
                // other refusals leave the card pending.
                if ["not_found",
                    "session_not_found", "stale_generation"]
                    .contains(refusal.code) {
                    outcome = .deliveredAfterReconcile
                } else {
                    outcome = .stillPending(
                        originalError: HermesError.unexpectedStatus(
                            endpoint: L10n.string("运行审批接口"),
                            status: 400))
                }
            case .unknown:
                outcome = isCurrent() ? .unconfirmed(originalError: URLError(.networkConnectionLost)) : .deliveredAfterReconcile
            }
            // A new prompt reusing the same tool id must survive a delayed reply.
            if let replacement = ledger.entries.first(where: {
                $0.sessionID == entry.sessionID && $0.runID == admissionID
            })?.pendingApprovals.first(where: { $0.prompt.requestID == record.id }), replacement != pending {
                return .unconfirmed(originalError: CancellationError())
            }
        } else {
            // 无匹配的会话和请求，不能将本机选择记为已确认。
            outcome = .unconfirmed(
                originalError: CancellationError())
        }
        guard owner == accountGeneration else {
            return .unconfirmed(originalError: CancellationError())
        }
        switch outcome {
        case .sent:
            clearHubLiveToolApproval(
                requestID: record.id, runID: record.runID,
                decidedChoice: choice, confirmedRecord: record)
        case .deliveredAfterReconcile:
            if let admissionID = record.runID {
                runLedger.clearApproval(
                    runID: admissionID, requestID: record.id, sessionID: record.sessionID)
            }
        case .stillPending, .unconfirmed:
            break
        }
        return outcome
    }
}

/// Approval answer outcome. Explicit canonical refusal and
/// unknown transport failure stay distinct; neither is success.
enum ApprovalSendOutcome {
    case sent
    case deliveredAfterReconcile
    case stillPending(originalError: Error)
    case unconfirmed(originalError: Error)
}
