import NukeUI
import OneDayDesign
import OneDayCore
import Photos
import QuickLook
import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - ChatView 发件箱、发送提交泵与 Run 驱动引擎（#33 模块化拆分）


private enum ConfirmedBusyInput {
    case currentTurn, nextTurn, voiceStopped
}

extension ChatView {
    // MARK: - 发件箱（台账 154／G-04，DESIGN §336）

    /// 发件箱成员判定（单点）：本条用户消息还没落
    /// 定在服务端——失败（sendFailed）、待发（pending）、准备段瞬态被进程中断
    /// （queued/uploading/linking 落盘后无人接管）、
    /// 提交段孤儿（sending 但 run 账本无此轮且泵未
    /// 在提交本条）。呈现（动作面项集）、手动入口
    /// （重发/编辑/撤回）与提交泵共用本判定，不许
    /// 各写一份
    func isOutboxEntry(_ entry: ChatEntry) -> Bool {
        guard entry.role == "user", !entry.isSystemAnchored, !entry.isVaultReceipt,
              entry.toolCardData == nil else { return false }
        let failure = entry.sendFailed || entry.sendState == .failed
            ? appState.turnState.record(for: entry.id)?.lastFailureKind : nil
        guard !ChatEngine.requiresRecordedTurnCheck(
            state: entry.sendState, rowID: entry.serverRowID, failure: failure
        ), failure?.isRunFace != true else { return false }
        if entry.sendFailed || entry.isPendingSend {
            return true
        }
        guard let state = entry.sendState else { return false }
        switch state {
        case .pending, .queued, .uploading, .linking, .failed:
            return true
        case .sending:
            // §451：逐条核账——本条无账本且泵未在提
            // 交本条，才是提交段孤儿（多轮并存后「整
            // 线程账本判空＋无流在跑」的旧口径作废：
            // 别的轮次在飞不该把本条的孤儿身份藏起
            // 来）
            return appState.runLedger.entry(
                forUserEntryID: entry.id
            ) == nil
                && !pumpInFlightEntryIDs.contains(entry.id)
        case .accepted:
            // 发送失败机制包（双轴语义）：已受理条目
            // 恒有账本、对账链管辖，不进发件箱动作
            // 面；账本缺失的受理态是孤儿变体（账本被
            // 异常清走）——浮回发件箱面交用户裁决，
            // 不许无声卡死
            return appState.runLedger.entry(
                forUserEntryID: entry.id
            ) == nil
        case .delivered:
            return false
        }
    }

    /// 结果可能已被服务端接受的 sending/accepted 条目
    /// 归 run ledger 对账。重发前先挡住可能造成重复执行
    /// 的入口，编辑和撤回仍可由上下文菜单处理。
    func canManuallyRetryOutboxEntry(_ entry: ChatEntry) -> Bool {
        guard entry.role == "user", !entry.isVaultReceipt, !entry.isSystemAnchored,
              entry.toolCardData == nil else { return false }
        let record = appState.turnState.record(for: entry.id)
        if entry.sendFailed, record?.lastFailureKind?.isRunFace == true,
           record?.manualOnly != true {
            return Self.confirmedRunFailure(entry, kind: record?.lastFailureKind)
                && entry.thread?.id == currentThreadID
                && appState.runLedger.entry(forUserEntryID: entry.id) == nil
        }
        guard isOutboxEntry(entry) else { return false }
        // 七件之5：manualOnly 不再整挡手动入口——钉死
        // 条目可作为新消息重发（新 submission_id），
        // 自动链仍永不碰；判定单点 ManualResendPolicy
        return ManualResendPolicy.verdict(
            state: entry.sendState,
            manualOnly: record?.manualOnly == true,
            hasLedgerEntry: appState.runLedger.entry(
                forUserEntryID: entry.id) != nil,
            pumpInFlight: pumpInFlightEntryIDs.contains(entry.id),
            preparing: engine.preparingContext.contains(entry.id)
        ) != .blocked
    }

    /// Only a terminal run failure proves that the original submission was
    /// admitted. Losing the result is not proof that execution failed.
    static func confirmedRunFailure(_ entry: ChatEntry, kind: SendFailureKind?) -> Bool {
        entry.startsChatTurn && entry.sendFailed && entry.sendState == .failed
            && !entry.isSystemAnchored && !entry.isVaultReceipt && entry.toolCardData == nil
            && kind?.isRunFace == true && kind != .runResultLost
    }

    static func requiresAttachmentReselection(_ entry: ChatEntry) -> Bool {
        entry.imageData != nil || entry.imageDatasData != nil
            || entry.remoteImagePathsData != nil || entry.remoteFilePathsData != nil
    }

    static func stageRunRetry(original: ChatEntry, attempt: ChatEntry, in context: ModelContext) {
        original.markSendState(.delivered, in: context, save: false)
        attempt.clientMessageID = UUID().uuidString
    }

    /// A manual retry of an admitted turn is a new message. Recheck the
    /// original after the asynchronous budget gate, including its destination.
    private func retryFailedRun(_ entry: ChatEntry, in thread: ChatThread) {
        guard !checkingBudget else {
            showNotice("正在检查用量，请稍后重试。", tier: .brief)
            return
        }
        let session = thread.serverSessionID
        let text = entry.content
        withChatBudget {
            guard currentThread?.id == thread.id, session?.isEmpty == false, session == thread.serverSessionID,
                  entry.thread?.id == thread.id, entry.content == text,
                  Self.confirmedRunFailure(entry, kind: appState.turnState.record(for: entry.id)?.lastFailureKind),
                  canManuallyRetryOutboxEntry(entry),
                  !BusyModeStore.hasUnverifiedPreviousDelivery(entry.id),
                  !BusyModeStore.isSteerUnknown(entry.id),
                  !isStreaming, !isDrivingRun, visibleClarify == nil,
                  !engine.rewindingThreads.contains(thread.id),
                  appState.runLedger.entry(forThreadID: thread.id) == nil else {
                showNotice("当前会话状态已变化，未重新发送。", tier: .brief)
                return
            }
            guard thread.sortedEntries.last(where: { $0.startsChatTurn })?.id == entry.id else {
                showNotice("只能重试最近一轮。需要再次提问时，请复制这条消息后发送。", tier: .brief)
                return
            }
            guard !Self.requiresAttachmentReselection(entry),
                  failedFilePayloads[entry.id]?.isEmpty != false,
                  pendingResendAttachments[entry.id]?.isEmpty != false else {
                showNotice("原消息含有附件，请重新选择附件后发送。", tier: .persistent)
                return
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                showNotice("原消息没有可重新发送的文字。", tier: .brief)
                return
            }
            sendAfterBudgetCheck(targetRunID: nil, retrying: entry)
        }
    }

    /// manualOnly 手动出口（七件之5）：钉死条目作为
    /// 新消息重发——sendAfterBudgetCheck(retrying:)
    /// 落新条目并铸新 clientMessageID（submission_id），
    /// 原条目同点落 delivered 退出发件箱，自动链永
    /// 不重发不确定投递；用户显式点击才走此口
    private func resendManualOnlyAsNewMessage(
        _ entry: ChatEntry, in thread: ChatThread
    ) {
        guard !checkingBudget else {
            showNotice("正在检查用量，请稍后重试。", tier: .brief)
            return
        }
        let text = entry.content
        withChatBudget {
            guard currentThread?.id == thread.id,
                  entry.thread?.id == thread.id, entry.content == text,
                  appState.turnState.record(for: entry.id)?.manualOnly == true,
                  canManuallyRetryOutboxEntry(entry),
                  appState.runLedger.entry(forUserEntryID: entry.id) == nil,
                  !engine.rewindingThreads.contains(thread.id) else {
                showNotice("当前会话状态已变化，未重新发送。", tier: .brief)
                return
            }
            guard !Self.requiresAttachmentReselection(entry),
                  failedFilePayloads[entry.id]?.isEmpty != false,
                  pendingResendAttachments[entry.id]?.isEmpty != false else {
                showNotice("原消息含有附件，请重新选择附件后发送。", tier: .persistent)
                return
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                showNotice("原消息没有可重新发送的文字。", tier: .brief)
                return
            }
            Haptics.selection()
            sendAfterBudgetCheck(targetRunID: nil, retrying: entry)
        }
    }

    /// 发件箱条目的统一重发口（动作面与提交泵共
    /// 用）：失败条目走既有 resendFailedEntry；待
    /// 发与准备段中断条目先折回待发巷（markPend-
    /// ingSend——获得「未发送」可见标记与 resend-
    /// Pending 的入场资格）再走 resendPending。不
    /// 新建发送链、与手点同一条路
    func resumeOutboxEntry(_ entry: ChatEntry) {
        // 大厂：点「重试」必须有可见结果，禁止静默 return
        forceRetryOutboxEntry(entry)
    }

    /// 用户点「重试」：清阻塞 → 必要时换钥 → 立刻入泵。
    func forceRetryOutboxEntry(_ entry: ChatEntry, fromComposer: Bool = false) {
        guard !entry.isVaultReceipt else { return }
        let entryID = entry.id
        guard !engine.preparingContext.contains(entryID), !pumpInFlightEntryIDs.contains(entryID), let thread = entry.thread else { return }
        if Self.confirmedRunFailure(entry, kind: appState.turnState.record(for: entryID)?.lastFailureKind),
           appState.turnState.record(for: entryID)?.manualOnly != true {
            retryFailedRun(entry, in: thread)
            return
        }
        guard isOutboxEntry(entry) else { return }
        // 七件之5：manualOnly 走新消息出口，不走原条
        // 目同键重发（不确定投递不自动、手动也换新
        // submission_id）
        if ManualResendPolicy.verdict(
            state: entry.sendState,
            manualOnly: appState.turnState.record(for: entryID)?.manualOnly == true,
            hasLedgerEntry: appState.runLedger.entry(forUserEntryID: entryID) != nil,
            pumpInFlight: pumpInFlightEntryIDs.contains(entryID),
            preparing: engine.preparingContext.contains(entryID)
        ) == .asNewMessage {
            resendManualOnlyAsNewMessage(entry, in: thread)
            return
        }
        Haptics.selection()
        let generation = appState.accountGeneration
        appState.runLedger.remove(userEntryID: entryID)
        BusyModeStore.clearPreviousDeliveryMarker(entryID)
        submitJobs[entryID] = nil
        appState.turnState.clear(entryID: entryID)
        entry.sendFailed = false
        // 手点重发与 resendFailedEntry 同口径：清掉旧的全局横幅、重开
        // 发送帧——否则 5xx 旧横幅会盖在新一轮上，用户分不清新旧；
        // 帧计时不清零会把上一轮的耗时带进新一轮。
        errorMessage = nil
        sendFrameStartedAt = Date()
        sendFrameRestickLogged = false
        entry.markPendingSend(in: modelContext)
        try? modelContext.save()
        if currentThreadID == thread.id {
            sessionSentEntryIDs.insert(entry.id)
            composerStore.sendFlight.launch(entry: entry, reduceMotion: !fromComposer || reduceMotion)
        }

        Task { @MainActor in
            guard appState.config != nil else { return }
            guard generation == appState.accountGeneration,
                  entry.thread?.id == thread.id, entry.isPendingSend,
                  !pumpInFlightEntryIDs.contains(entryID) else { return }
            let parts = resendJobParts(thread: thread, entry: entry)
            launchTurn(
                thread: thread, userEntry: entry,
                text: entry.content,
                filePayloads: failedFilePayloads[entryID] ?? [],
                presetFilePaths: entry.remoteFilePaths,
                seedSnapshot: parts.seedSnapshot,
                context: [parts.outgoing]
            )
            engine.kickPump(thread: thread)
        }
    }

    /// 撤回未发送条目：纯本地删除。大厂口径——点「取消」必须删掉。
    func withdrawUnsentEntry(_ entry: ChatEntry) {
        forceCancelOutboxEntry(entry)
    }

    /// 用户点「取消」：强制清账本/泵态并删除本地条目，禁止静默失败。
    func forceCancelOutboxEntry(_ entry: ChatEntry, announce: Bool = true) {
        guard isOutboxEntry(entry) else { return }
        if announce { Haptics.selection() }
        engine.preparingContext.remove(entry.id)
        optimisticAttachments[entry.id] = nil
        ensureChatUndoManager()
        let entryID = entry.id
        appState.runLedger.remove(userEntryID: entryID)
        pumpInFlightEntryIDs.remove(entryID)
        submitJobs[entryID] = nil
        if unsentEditTargetID == entryID {
            unsentEditTargetID = nil
            unsentEditFilesRepresented = false
        }
        failedFilePayloads[entryID] = nil
        pendingResendAttachments[entryID] = nil
        outgoingFileUploads[entryID] = nil
        // 撤销窗口内保留文件，SwiftData 的撤销组不能恢复磁盘删除。
        let store = stagedSendStore
        let generation = appState.accountGeneration
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            guard generation == appState.accountGeneration else { return }
            let query = FetchDescriptor<ChatEntry>(predicate: #Predicate { $0.id == entryID })
            guard (try? modelContext.fetchCount(query)) == 0 else { return }
            BusyModeStore.clearEntryMode(entryID)
            BusyModeStore.setSteerUnknown(false, for: entryID)
            Task.detached { try? store.remove(entryID: entryID) }
        }
        appState.turnState.clear(entryID: entryID)
        let thread = entry.thread ?? currentThread
        // H3 系统 Undo：删条进撤销组（组名「撤回发送」，
        // 供提示条「撤销」钮按名核对栈顶、不错撤）。
        modelContext.undoManager?.beginUndoGrouping()
        modelContext.delete(entry)
        try? modelContext.save()
        modelContext.undoManager?.setActionName(
            Self.withdrawUndoActionName
        )
        modelContext.undoManager?.endUndoGrouping()
        if let thread {
            engine.kickPump(thread: thread)
        }
        if announce { showNotice(L10n.string("已取消发送"), action: .undo) }
    }

    /// 编辑未发送条目（台账 154；§414 改判原位）：
    /// 把内容与附件装载进发送舱并武装目标——装载
    /// 走既有载荷口径（图片全集在条目本体、文件
    /// 凭条目 id 回暂存重建、引用两槽按 send() 快
    /// 照的同款互斥回填）；原条目不删、不动，用户
    /// 改完点发送时由 send() 把新内容写回原条目
    /// 本体原位重发（performUnsentEditSend，同
    /// id/同位置）。旧「回收删条＋新条目新一轮」
    /// 作废：删条重建让失败消息在编辑一次后换位
    /// 换身份，与失败不消失定版相悖；旧虑「原地
    /// 改字让已拼装出站形态与条目分叉」由写回后
    /// 重走发件箱重发口消解（出站形态在重发时按
    /// 新条目内容现拼，不存在先拼后改）
    func editUnsentEntry(_ entry: ChatEntry) {
        guard isOutboxEntry(entry),
              let thread = entry.thread,
              thread.id == currentThreadID else { return }
        // §451：账本在飞不再挡编辑（本条未受理、编
        // 辑后由 send() 写回原位再入泵）；只挡泵正
        // 在提交本条的瞬时窗（写回会与提交段相撞）
        guard !engine.preparingContext.contains(entry.id), !pumpInFlightEntryIDs.contains(entry.id)
        else {
            showNotice(L10n.string("这条正在发送中，稍等一下再编辑。"))
            return
        }
        // 发送舱有未发完的内容时不许回收覆盖（用户
        // 亲笔优先）：正文/附件/引用槽任一在场都算
        // 占用，先请用户处理完
        guard input.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              attachments.isEmpty, pendingQuote == nil,
              pendingFeedQuote == nil,
              pendingSourceQuote == nil
        else {
            showNotice(L10n.string("输入框里还有没发完的内容，先发掉或清空，再来编辑这条。"))
            return
        }
        let id = entry.id
        let owner = appState.accountGeneration
        let version = attachmentIntakeVersion
        let threadID = thread.id
        let store = stagedSendStore
        let cached = failedFilePayloads[id]
        let expected = entry.pendingFileCount
        let localLookup = expected > 0 || entry.remoteFilePaths.isEmpty
        Task { @MainActor in
            var files = cached ?? []
            var readFailed = false
            if files.isEmpty, localLookup {
                let staged = await Task.detached(priority: .userInitiated) {
                    try? store.loadPayloads(entryID: id)
                }.value
                readFailed = staged == nil
                files = staged?.map { (name: $0.name, data: $0.data) } ?? []
            }
            guard owner == appState.accountGeneration, threadID == currentThreadID,
                  version == attachmentIntakeVersion, pendingAttachmentLoads == 0,
                  entry.modelContext != nil, entry.thread?.id == threadID,
                  isOutboxEntry(entry), !pumpInFlightEntryIDs.contains(id),
                  input.isEmpty, attachments.isEmpty, pendingQuote == nil,
                  pendingFeedQuote == nil, pendingSourceQuote == nil else { return }
            guard !readFailed, expected == 0 || expected == files.count else {
                showNotice(L10n.string("附件暂时无法读取，原消息已保留。请重试或重新选择附件。"))
                return
            }
            loadUnsentDraft(entry, filePayloads: files)
        }
    }

    private func loadUnsentDraft(
        _ entry: ChatEntry, filePayloads: [(name: String, data: Data)]
    ) {
        let text = entry.content
        let imageDatas = entry.allImageDatas
        let quote = entry.quote
        let sourceQuote = entry.sourceQuote
        // §414：只武装＋装载，原条目原样留列（失败/
        // 待发标记、暂存、远端路径全不动）；文件面
        // 管辖按载荷可代表性记账（载荷不在而远端路
        // 径在场＝文件已在服务端，编辑只管正文/图
        // 片/引用，文件面在写回时原样保留）
        unsentEditTargetID = entry.id
        unsentEditFilesRepresented = !filePayloads.isEmpty
            || entry.remoteFilePaths.isEmpty
        input = text
        attachments = imageDatas.map {
            PendingAttachment(kind: .image($0))
        } + filePayloads.map {
            PendingAttachment(
                kind: .file(name: $0.name, data: $0.data)
            )
        }
        unsentEditFileIDs = attachments.filter { $0.fileName != nil }.map(\.id)
        pendingQuote = quote
        switch sourceQuote {
        case .feed(let feedQuote):
            pendingFeedQuote = feedQuote
        case .idea, .file, .goal:
            pendingSourceQuote = sourceQuote
        case nil:
            break
        }
        composerFocusHandle.focus()
    }

    /// §414（修复包一·路三）：未发送编辑的发送落点
    /// ——新内容写回原条目本体（applyUnsentEdit：
    /// 同 id、同时刻、同位置，发送状态不动），附
    /// 件面按武装时的可代表性分工：可代表时以发
    /// 送舱快照重建——旧暂存（内存格＋磁盘）全
    /// 清、新载荷重暂存、远端路径作废待重传（上
    /// 传同名覆盖、口径见 uploadPendingFiles）；
    /// 不可代表时（文件已在服务端、载荷不在本
    /// 机）文件面一字不动、只改正文/图片/引用。
    /// 写回后走发件箱统一重发口 resumeOutbox-
    /// Entry（失败/待发/准备段中断三态同口分
    /// 发），标记与状态由重发链自理
    func performUnsentEditSend(
        target: ChatEntry, thread: ChatThread, text: String,
        pending: [PendingAttachment], quote: MessageQuote?,
        combinedSourceQuote: SourceQuote?,
        filesRepresented: Bool
    ) {
        let imageDatas = pending.compactMap(\.imageData)
        let filePayloads = pending.compactMap(\.filePayload)
        let fileIDs = pending.filter { $0.fileName != nil }.map(\.id)
        let filesChanged = fileIDs != unsentEditFileIDs
        let contentChanged = target.content != text || target.allImageDatas != imageDatas
            || target.quote != quote || target.sourceQuote != combinedSourceQuote
            || filesChanged
        unsentEditFileIDs = []
        optimisticAttachments[target.id] = imageDatas.isEmpty ? nil : imageDatas
        let retainedPaths = target.remoteFilePaths
        if target.turnPartRole == FirstConversation.greetingRole {
            target.turnPartRole = nil
            firstConversation.dismissSuggestions()
        }
        target.applyUnsentEdit(
            content: text, imageDatas: imageDatas,
            quote: quote, sourceQuote: combinedSourceQuote,
            in: modelContext
        )
        if filesChanged && (filesRepresented || !filePayloads.isEmpty) {
            rememberOutgoingFiles(filePayloads, for: target.id)
            failedFilePayloads[target.id] = filePayloads.isEmpty ? nil : filePayloads
            pendingResendAttachments[target.id] = nil
            stagedSendStore.stageDetached(
                entryID: target.id,
                payloads: filePayloads.map { StagedSendPayload(name: $0.name, data: $0.data) },
                replacing: true
            )
            target.setPendingFiles(filePayloads.count, retaining: retainedPaths)
            try? modelContext.save()
        }
        // 发送失败机制包（语义 1 清账点③）：编辑重
        // 投＝用户显式新尝试——重试记账在此清零（预
        // 算由用户意志重置）；手点原样重发不清（见
        // resendFailedEntry 注）
        if contentChanged {
            // 改过内容＝新提交身份：沿用旧
            // submission_id 异载荷必吃服务端
            // admission_conflict（实测 4001），手点
            // 重发恒冲突钉死。原提交若其实已受理，
            // 其轮次仍会完成并由同步呈现——编辑
            // 是用户显式新尝试，按新条投递
            BusyModeStore.setSteerUnknown(false, for: target.id)
            target.clientMessageID = UUID().uuidString
            try? modelContext.save()
        }
        appState.turnState.clear(entryID: target.id)
        forceRetryOutboxEntry(target, fromComposer: true)
    }

    // MARK: - §451 发送机制换代（提交泵＋消费环）

    /// 泵的无工单重组共用）：种子按非待发序位摘除
    /// 本条自身（本条只以尾条身份经 run 投递、不许
    /// 在种子里先落一份）、出站只喂本条（引用拼装
    /// ＋本地图多模态，与 send() 尾条同口径）
    func resendJobParts(
        thread: ChatThread, entry: ChatEntry
    ) -> (seedSnapshot: [SeedEntry], outgoing: ChatMessage) {
        let seedSnapshot = Self.seedEntries(of: thread, excluding: entry.id)
        let outgoing = ChatMessage(role: "user", content: MessageQuote.outgoingContent(
            userText: entry.content, quote: entry.quote, sourceQuote: entry.sourceQuote
        ))
        return (seedSnapshot, outgoing)
    }

    /// 泵的无工单重组（进程重启后的存量待发/失败条
    /// 目）：与手点重发同一组装口＋载荷回暂存重建
    func rebuiltSubmitJob(
        thread: ChatThread, entry: ChatEntry
    ) -> SubmitJob {
        let parts = resendJobParts(thread: thread, entry: entry)
        return SubmitJob(
            thread: thread, userEntry: entry,
            text: entry.content,
            filePayloads: failedFilePayloads[entry.id] ?? [],
            presetFilePaths: entry.remoteFilePaths,
            seedSnapshot: parts.seedSnapshot,
            context: [parts.outgoing],
            frameStartedAt: nil,
            busyMode: BusyModeStore.entryMode(entry.id)
                ?? BusyInputMode.default,
            restoreStagedFiles: true
        )
    }


    /// 先上传附件并记录服务器回执，再提交对话。
    func performSubmission(
        job: SubmitJob
    ) async -> SubmissionOutcome {
        var job = job
        let thread = job.thread
        let userEntry = job.userEntry
        let id = userEntry.id
        let owner = appState.accountGeneration
        pumpInFlightEntryIDs.insert(id)
        defer {
            if owner == appState.accountGeneration { pumpInFlightEntryIDs.remove(id) }
        }
        func stillSubmitting() -> Bool {
            !Task.isCancelled && owner == appState.accountGeneration &&
            pumpInFlightEntryIDs.contains(id) && userEntry.modelContext === modelContext &&
            !userEntry.isDeleted && thread.modelContext === modelContext && !thread.isDeleted &&
            userEntry.thread?.id == thread.id
        }
        var fileServerPaths: [String] = job.presetFilePaths
        let expected = userEntry.pendingFileCount
        if job.filePayloads.isEmpty && (expected > 0 || (job.restoreStagedFiles && fileServerPaths.isEmpty)) {
            let store = stagedSendStore
            // 兼容没有数量标记的旧暂存。等待写盘与大文件读取都在后台完成。
            let payloads = await Task.detached(priority: .userInitiated) {
                try? store.loadPayloads(entryID: id)
            }.value
            guard stillSubmitting() else { return .stopped }
            guard let payloads, expected == 0 || payloads.count == expected else {
                markTurnFailed(entry: userEntry, failureKind: .prepareFailed)
                if currentThreadID == thread.id {
                    showNotice(L10n.string("附件暂时无法读取，消息未发送。请重试或重新选择附件。"), tier: .persistent)
                }
                return .prepareFailed
            }
            job.filePayloads = payloads.map { ($0.name, $0.data) }
        }
        if !job.filePayloads.isEmpty, fileServerPaths.isEmpty || expected > 0 {
            rememberOutgoingFiles(job.filePayloads, for: userEntry.id)
            userEntry.markSendState(.uploading, in: modelContext)
            do {
                let uploaded = try await uploadPendingFiles(
                    userEntry.id, job.filePayloads
                )
                fileServerPaths.append(contentsOf: uploaded)
            } catch let failure as FileUploadFailure {
                guard stillSubmitting() else { return .stopped }
                markTurnFailed(
                    entry: userEntry,
                    filePayloads: job.filePayloads,
                    failureKind: .prepareFailed
                )
                // 拼接走收尾归一（P2-2）：reason 是服
                // 务端/系统自由文本、自带尾标点时旧拼
                // 法出双句号
                presentSendFailure(
                    kind: .prepareFailed,
                    message: SendFailureCopy.joiningReason(
                        head: L10n.format("文件「%@」没能上传，这条还没发出去：", failure.fileName),
                        reason: failure.reason,
                        tail: L10n.string("请处理后重新发送。")
                    ), threadID: thread.id
                )
                Haptics.error()
                return .prepareFailed
            } catch is CancellationError {
                return .stopped
            } catch {
                guard stillSubmitting() else { return .stopped }
                // 未知上传异常的文案也走分类（P5-1）：
                // 旧口径一句「文件上传失败…请稍后再
                // 试」包打天下，网络/服务端/解码不分。
                // 成因落账恒 .prepareFailed（语义 3：
                // 准备段失败钉死），分类只供呈现取词
                let presentKind = (error as? HermesError).map {
                    SendFailureKind.classify(submit: $0)
                } ?? .prepareFailed
                if presentKind == .offlineNotSent {
                    if !job.filePayloads.isEmpty {
                        failedFilePayloads[userEntry.id] = job.filePayloads
                        stagedSendStore.stageDetached(
                            entryID: userEntry.id,
                            payloads: job.filePayloads.map {
                                StagedSendPayload(name: $0.name, data: $0.data)
                            }
                        )
                    }
                    userEntry.markPendingSend(in: modelContext)
                    return .offlineParked
                }
                markTurnFailed(
                    entry: userEntry,
                    filePayloads: job.filePayloads,
                    failureKind: presentKind == .prepareFailed ? .prepareFailed : presentKind
                )
                presentSendFailure(kind: presentKind)
                Haptics.error()
                return .prepareFailed
            }
            guard stillSubmitting() else { return .stopped }
            userEntry.markSendState(.linking, in: modelContext, save: false)
            if !fileServerPaths.isEmpty {
                userEntry.remoteFilePathsData =
                    try? JSONEncoder().encode(fileServerPaths)
                do {
                    try modelContext.save()
                    let store = stagedSendStore
                    Task.detached { try? store.remove(entryID: id) }
                } catch {
                    // Keep the staged original available for recovery if the receipt cannot be saved.
                }
                failedFilePayloads[userEntry.id] = nil
                outgoingFileUploads[userEntry.id] = nil
                for (path, payload) in zip(
                    fileServerPaths.suffix(job.filePayloads.count), job.filePayloads
                ) {
                    FileMetadataStore.shared.record(
                        path: path,
                        size: Int64(payload.data.count),
                        modifiedAt: nil
                    )
                }
                // 用户经聊天发出的附件进资源库真源
                appState.noteFileLibraryChanged()
            }
        }
        let shape: (messages: [ChatMessage], sessionID: String?)
        do {
            let context = job.context
            try Task.checkCancellation()
            shape = try await prepareSendShapeWithRetry(
                thread: thread, fullContext: context,
                seedEntries: job.seedSnapshot
            )
        } catch is CancellationError {
            return .stopped
        } catch {
            guard stillSubmitting() else { return .stopped }
            if let hermesError = error as? HermesError {
                let kind = SendFailureKind.classify(submit: hermesError)
                if kind == .offlineNotSent {
                    userEntry.markPendingSend(in: modelContext)
                    return .offlineParked
                }
                // Linking-segment failure is pinned
                // (prepareFailed, Q-5/323): the entry never
                // reached submission, so it must not enter
                // auto-retry or block later entries; the
                // classified kind only drives presentation.
                markTurnFailed(
                    entry: userEntry, failureKind: .prepareFailed
                )
                presentSendFailure(
                    kind: kind,
                    detail: hermesError.diagnosticDetail
                )
                Haptics.error()
                return .prepareFailed
            }
            markTurnFailed(
                entry: userEntry, failureKind: .prepareFailed
            )
            // 拼接走收尾归一（P2-1）：userMessage 自
            // 带「。」时旧拼出「请稍后再试。。链接恢
            // 复后…」双句号叠字
            presentSendFailure(
                kind: .prepareFailed,
                message: SendFailureCopy.joiningReason(
                    head: L10n.string("会话链接失败，这条还没发出去："),
                    reason: L10n.string("服务端会话建立失败"),
                    tail: L10n.string("连接恢复后，请重新发送。")
                ), threadID: thread.id
            )
            Haptics.error()
            return .prepareFailed
        }
        guard stillSubmitting() else { return .stopped }
        // §135 D 案打点：落盘→链接一段（起点归工单
        // 自带——泵内后条不许借前条的起点串账）
        if let started = job.frameStartedAt {
            ChatDiagTrace.record(
                "发送打点 落盘→链接 "
                    + "\(Int(Date().timeIntervalSince(started) * 1000))ms"
            )
        }
        let tail = shape.messages.last
            ?? ChatMessage(role: "user", content: job.text)
        userEntry.markSendState(.sending, in: modelContext)
        // 本次投递开始记账（2026-12-12 362 复
        // 查）：宽限按此起算，排队等泵/停泊/重发
        // 的旧条目 createdAt 再旧也不零宽限
        sendDeliveryStartedAt[userEntry.id] = Date()
        armSendingLabelWake(entry: userEntry)
        return await performSubmit(
            thread: thread, tail: tail,
            sessionID: shape.sessionID, userEntry: userEntry,
            deviceSnapshot: job.deviceSnapshot,
            busyMode: job.busyMode,
            images: userEntry.allImageDatas,
            filePaths: fileServerPaths
        )
    }



    /// Upgrades must never replay an unverified delivery through a different service.
    private func parkUnconfirmedDelivery(entry: ChatEntry, sessionID: String) -> SubmissionOutcome {
        markTurnFailed(entry: entry, failureKind: .unknown)
        appState.runLedger.remove(userEntryID: entry.id)
        appState.gatewaySync.requestSnapshot(sessionID)
        if currentThreadID == entry.thread?.id {
            showNotice(L10n.string("投递结果待确认，已请求同步历史。请核对后再重发。"), tier: .extended)
        }
        return .rejected
    }

    func performSubmit(
        thread: ChatThread, tail: ChatMessage,
        sessionID: String?, userEntry: ChatEntry,
        deviceSnapshot: ClientDeviceContextInjector.Snapshot?,
        busyMode: BusyInputMode,
        images: [Data] = [],
        filePaths: [String] = [],
        mayReattach: Bool = true
    ) async -> SubmissionOutcome {
        guard appState.config != nil, let initialSessionID = sessionID,
              !initialSessionID.isEmpty else {
            markTurnFailed(
                entry: userEntry, failureKind: .authRejected
            )
            presentSendFailure(kind: .authRejected)
            return .rejected
        }
        let sessionID = initialSessionID
        let owner = appState.accountGeneration
        // HQ 停止 epoch：本发捕获纪元，各等待点后查
        // 对照——Stop 已按过则撤回投递永不发出；已投
        // 递回执停后到达则补 interrupt（受理段）
        let sendEpoch = engine.stopOrders[thread.id, default: StopOrderMachine()].stopEpoch
        let entryID = userEntry.id
        let localThreadID = thread.id
        // 先等新会话完成绑定，再固定本次投递的归属。切换前台对话不改变投递目标。
        let submissionID = ensureIdempotencyKey(for: userEntry)
        @MainActor func stillOwnsSubmission(allowUnregistered: Bool = false) -> Bool {
            guard owner == appState.accountGeneration, pumpInFlightEntryIDs.contains(entryID),
                  appState.ownsRunSession(sessionID, thread: thread, context: modelContext),
                  userEntry.modelContext === modelContext, !userEntry.isDeleted,
                  userEntry.thread?.id == localThreadID, userEntry.clientMessageID == submissionID else { return false }
            guard let live = appState.runLedger.entry(forUserEntryID: entryID) else { return allowUnregistered }
            return live.threadID == localThreadID.uuidString && live.sessionID == sessionID
                && live.idempotencyKey == submissionID
        }
        @MainActor func canContinueSubmission(allowUnregistered: Bool = false) -> Bool {
            guard !Task.isCancelled, stillOwnsSubmission(allowUnregistered: allowUnregistered) else { return false }
            if engine.stopOrders[localThreadID]?.isVoided(sendEpoch: sendEpoch) == true {
                // 尚未发出 submit 时，不能让上一轮的停止请求落到新消息上。
                appState.runLedger.remove(userEntryID: entryID)
                userEntry.markPendingSend(in: modelContext)
                return false
            }
            return true
        }
        // 预算门单跑（2026-12-12 362 复查）：只
        // 在 send 入口 withChatBudget 查一遍，旧
        // 口径 submit 前再查一遍网络用量、串在
        // .sending 内拉长发送中窗口，双跑整删。
        // 重发/停泊续投不重查（入口已裁、用户明
        // 示重试），与入口单口径一致
        guard canContinueSubmission(allowUnregistered: true) else { return .stopped }
        appState.bindDraftChoice(threadID: thread.id, to: sessionID)
        if BusyModeStore.hasUnverifiedPreviousDelivery(userEntry.id) {
            return parkUnconfirmedDelivery(entry: userEntry, sessionID: sessionID)
        }
        let prior = appState.runLedger.entry(forUserEntryID: userEntry.id)
        var ledger = RunLedgerEntry(
            threadID: thread.id.uuidString,
            sessionID: sessionID,
            runID: prior?.runID,
            idempotencyKey: submissionID,
            userEntryID: userEntry.id.uuidString,
            userText: tail.content,
            submittedAt: prior?.submittedAt ?? Date()
        )
        ledger.executionGeneration = prior?.executionGeneration
        ledger.userRowID = prior?.userRowID
        ledger.queueHeld = prior?.queueHeld ?? false
        if let prior, let status = prior.admissionStatus {
            ledger.observeAdmission(status, for: prior.runID)
        }
        appState.runLedger.upsert(ledger)
        // 已知 admission（未知态续投）：不重投，消费环 receipt 收口。
        // admission 已在手＝服务端早已受理，当场清
        // 「发送中」（洞 C：旧口径只清待发标记并回
        // 写 .sending、靠消费环接手补记，前轮长生
        // 成时等效等落定）
        if prior?.runID != nil {
            markAcceptedEntryAccepted(
                thread: thread,
                userEntryID: userEntry.id.uuidString,
                submissionID: submissionID,
                rowID: prior?.userRowID.flatMap(Int.init))
            clearPendingDeliveryMark(entry: userEntry)
            return .accepted
        }
        appState.startGatewaySyncIfNeeded()
        // 发送在调用内等恢复即发（抄 HQ waitPublished
        // ≤60 秒）：连接恢复 publish 即唤醒同一次
        // 调用发出，删旧 8 秒干等→停泊→15 秒钟。
        // 等满/已知必死才停泊，同键续投安全，恢复
        // 信号踢泵续发。
        let ready = await appState.gatewaySync.waitReady()
        guard canContinueSubmission() else { return .stopped }
        guard ready else {
            appState.runLedger.remove(userEntryID: userEntry.id)
            userEntry.markPendingSend(in: modelContext)
            if currentThreadID == thread.id, appState.gatewaySync.sendUnsupported {
                showNotice(L10n.string(
                    "当前服务器不支持新版会话协议，消息已保留"),
                    tier: .brief)
            }
            return .offlineParked
        }
        guard !Task.isCancelled, owner == appState.accountGeneration else {
            engine.markLedgerStopRequested(userEntryID: userEntry.id)
            return .stopped
        }
        let attached: GatewaySyncClient.AttachedSession
        // 暖连接删强制快照往返（2026-12-12 发送慢
        // 专题⑥，HQ submit 前无快照这一记同口径）：
        // attach 缓存命中即直行，暖连接纯文本由
        // resume+submit 两记串行往返减为 submit 一
        // 记。新鲜度分工：忙闲以本地账本在飞为准
        // （otherInFlight），缓存 running 只作参考；
        // 忙时在发送引导前刷新原轮的代次。缓存判闲
        // 但服务端实忙时 submit 吃 4009，下方当场刷
        // 快照改 queued 同键重投纠正，不盲重试。无
        // 缓存才走 attachOutcome 三分定性（resume
        // 一记，与旧强制快照同价）
        // 缓存命中安全性：attached 随断线/stop 整
        // 表清空（GatewaySyncClient runLoop/stop），
        // 命中必是本 socket 上 resume 订阅过的会话，
        // 不存在拿旧 socket 订阅投递吃
        // permission_denied 的口子
        if let cached = appState.gatewaySync.attachedSession(
            storedSessionID: sessionID) {
            attached = cached
        } else {
            let store = appState.sessionLedger
            func isEmptyMain() -> Bool {
                guard mayReattach, canContinueSubmission(), store === appState.sessionLedger,
                      thread.id == store.mainThreadID, store.mainServerSessionID == sessionID,
                      thread.historyServerCount == 0, prior?.runID == nil,
                      appState.runLedger.entries(forThreadID: thread.id).allSatisfy({ $0.userEntryID == entryID.uuidString })
                else { return false }
                return thread.entries.allSatisfy {
                    $0.role == "user" && $0.serverRowID == nil &&
                        ($0.id == entryID || $0.sendState == .failed || $0.sendState == .queued || $0.sendState == .pending)
                }
            }
            let attachment = await appState.gatewaySync.attachMainDraft(
                storedID: sessionID, requestID: "main-" + thread.id.uuidString, stillEmpty: isEmptyMain)
            guard canContinueSubmission() else { return .stopped }
            switch attachment {
        case .attached(let session):
            if session.storedID != sessionID {
                let replacement = session.storedID
                guard isEmptyMain(), let threads = try? modelContext.fetch(FetchDescriptor<ChatThread>()),
                      !threads.contains(where: { $0.id != thread.id && $0.serverSessionID == replacement })
                else {
                    appState.runLedger.remove(userEntryID: userEntry.id)
                    markTurnFailed(entry: userEntry, failureKind: .prepareFailed)
                    return .prepareFailed
                }
                appState.runLedger.remove(userEntryID: entryID)
                appState.migrateSessionModelChoice(fromServerSessionID: sessionID, toServerSessionID: replacement)
                store.setMainServerSessionID(replacement)
                thread.serverSessionID = replacement
                thread.seedSyncState = .notOwed
                store.markMainLinked()
                try? modelContext.save()
                return await performSubmit(thread: thread, tail: tail, sessionID: replacement, userEntry: userEntry,
                    deviceSnapshot: deviceSnapshot, busyMode: busyMode, images: images, filePaths: filePaths, mayReattach: false)
            }
            attached = session
        case .refused(let refusal):
            // 存量会话 resume 被明确拒绝（如会话已不
            // 存在）：明确报错落失败态，不许静默卡住
            appState.runLedger.remove(userEntryID: userEntry.id)
            markTurnFailed(
                entry: userEntry,
                failureKind: CanonicalFailure.kind(
                    code: refusal.code))
            presentSendFailure(
                kind: CanonicalFailure.kind(code: refusal.code),
                message: L10n.string("这个会话暂时无法继续，请重试或新建会话。"), threadID: thread.id)
            return .rejected
        case .unknown:
            // 传输未知：停泊带钟重试，同键续投安全
            appState.runLedger.remove(userEntryID: userEntry.id)
            userEntry.markPendingSend(in: modelContext)
            return .offlineParked
            }
        }
        // 附件：图片 attach_bytes 后结构化直带；非图片
        // 文件走官方 file.attach 暂存、@file: 引用进
        // api_text（结构化 attachments 带文件必吃
        // 4001，NAS v1.0.2 实测，见 GatewaySyncClient
        // attachFile）。只读明确拒绝，网络中断保留待发条目。
        var attachments: [CanonicalAttachment] = []
        var fileRefs: [String] = []
        var stageRefusalCodes: [String] = []
        var stageFailed = false
        for path in filePaths {
            let file = await appState.gatewaySync.attachFile(storedSessionID: sessionID, path: path)
            guard canContinueSubmission() else { return .stopped }
            switch file {
            case .staged(let ref):
                fileRefs.append(ref)
            case .refused(let code):
                stageFailed = true
                stageRefusalCodes.append(code)
            case .unknown:
                stageFailed = true
            }
        }
        for image in images {
            let result = await appState.gatewaySync.attachImageBytes(
                storedSessionID: sessionID, base64: image.base64EncodedString())
            guard canContinueSubmission() else { return .stopped }
            switch result {
            case .staged(let uploaded):
                attachments.append(uploaded)
            case .refused(let code):
                stageFailed = true
                stageRefusalCodes.append(code)
            case .unknown:
                stageFailed = true
            }
        }
        if stageFailed {
            if stageRefusalCodes.contains("session_read_only") {
                appState.runLedger.remove(userEntryID: userEntry.id)
                markTurnFailed(entry: userEntry, failureKind: .businessRejected)
                presentSendFailure(kind: .businessRejected, message: L10n.string("此会话为只读，附件未发送。请在可写会话中发送。"),
                                   threadID: thread.id)
                return .rejected
            }
            ChatDiagTrace.record(
                "attachment_stage_parked: codes=\(stageRefusalCodes)")
            appState.runLedger.remove(userEntryID: userEntry.id)
            userEntry.markPendingSend(in: modelContext)
            return .offlineParked
        }
        let otherInFlight = appState.runLedger.entries(forThreadID: thread.id)
            .contains { $0.userEntryID != userEntry.id.uuidString && $0.sessionID == sessionID }
        var busy = attached.running || otherInFlight
        let checkingSteer = BusyModeStore.isSteerUnknown(userEntry.id)
        let targetID = userEntry.steerTargetRunID
        var snapshot: GatewaySyncClient.AttachedSession?
        if busy || checkingSteer || targetID != nil {
            snapshot = await appState.gatewaySync.refreshSnapshot(storedSessionID: sessionID)
            guard canContinueSubmission() else { return .stopped }
            if let snapshot { busy = snapshot.running || !snapshot.pending.isEmpty }
        }
        guard canContinueSubmission() else { return .stopped }
        func currentTarget() -> RunLedgerEntry? {
            guard let targetID, targetID == userEntry.steerTargetRunID else { return nil }
            let matches = appState.runLedger.entries(forThreadID: thread.id).filter {
                $0.runID == targetID && $0.sessionID == sessionID && $0.userEntryID != userEntry.id.uuidString
            }
            return matches.count == 1 ? matches.first : nil
        }
        let target = currentTarget()
        // The turn relationship is durable. A presentation label must never
        // determine which message owns the answer after a restart.
        func notifyNextTurn() {
            guard currentThreadID == thread.id else { return }
            showNotice(L10n.string("这条消息将在当前回复结束后发送"), tier: .brief)
        }
        func finishCorrection(_ disposition: ConfirmedBusyInput) -> SubmissionOutcome {
            if disposition == .currentTurn {
                userEntry.turnPartRole = "steer"
                if let target { userEntry.turnOwnerID = UUID(uuidString: target.userEntryID) }
                else if userEntry.turnOwnerID == userEntry.id { userEntry.turnOwnerID = nil }
            } else {
                userEntry.turnOwnerID = userEntry.id
                userEntry.turnPartRole = disposition == .nextTurn ? "requeuedSteer" : nil
                userEntry.steerTargetRunID = nil
                BusyModeStore.setEntryMode(.queue, for: userEntry.id)
            }
            if disposition == .nextTurn { notifyNextTurn() }
            userEntry.markSendState(.delivered, in: modelContext)
            BusyModeStore.setSteerUnknown(false, for: userEntry.id)
            appState.runLedger.remove(userEntryID: userEntry.id)
            appState.turnState.clear(entryID: userEntry.id)
            return .accepted
        }
        if checkingSteer {
            let messages = try? await appState.performAdmin { client, cfg in
                try await client.sessionMessages(config: cfg, id: sessionID)
            }
            guard canContinueSubmission() else { return .stopped }
            let targetBusy = snapshot.map { session in
                session.running && (session.pending.isEmpty || session.pending.contains {
                    $0.admissionID == targetID && $0.status == .started && !$0.steering
                })
            } ?? true
            switch SteerUnknownReconcile.decision(
                messages: messages, text: tail.content,
                entryCreatedAt: userEntry.createdAt, targetBusy: targetBusy
            ) {
            case .absorbed:
                return finishCorrection(.currentTurn)
            case .park:
                appState.runLedger.remove(userEntryID: userEntry.id)
                userEntry.markPendingSend(in: modelContext)
                return .steerUnknownParked
            case .unconfirmed:
                // 原轮已结束，历史中还不能证实送达。保留未知标记和手动核对入口，
                // 让后续消息继续提交，不靠再次投递来探测上一条的结果。
                appState.runLedger.remove(userEntryID: userEntry.id)
                userEntry.markPendingSend(in: modelContext)
                appState.turnState.holdUnconfirmedSteer(entryID: userEntry.id)
                if currentThreadID == thread.id {
                    showNotice(L10n.string("这条补充的送达情况暂时无法确认，已保留，未重复发送。"), tier: .extended)
                }
                return .rejected
            }
        }
        let requestedSteer = busyMode == .steer && targetID != nil
        if requestedSteer, let snapshot, attachments.isEmpty, fileRefs.isEmpty,
           deviceSnapshot?.authorizedText() == nil,
           let verified = snapshot.redirectTarget(targetID, run: target) {
            // 补全的是已经启动的原轮，不能把它的代次写给尚未提交的新消息。
            if target?.executionGeneration == nil { appState.runLedger.upsert(verified) }
            BusyModeStore.setSteerUnknown(true, for: userEntry.id)
            let outcome = await appState.gatewaySync.steer(
                session: snapshot, text: tail.content, target: verified,
                currentTarget: { canContinueSubmission() ? currentTarget() : nil })
            guard stillOwnsSubmission() else { return .stopped }
            switch outcome {
            case .absorbed, .pendingStep: return finishCorrection(.currentTurn)
            case .nextTurn: return finishCorrection(.nextTurn)
            case .voiceStopped: return finishCorrection(.voiceStopped)
            case .unknown:
                appState.runLedger.remove(userEntryID: userEntry.id)
                userEntry.markPendingSend(in: modelContext)
                if currentThreadID == thread.id {
                    showNotice(L10n.string("正在确认这条消息是否已加入回复，请勿重复发送。"), tier: .brief)
                }
                return .steerUnknownParked
            case .notAbsorbed:
                BusyModeStore.setSteerUnknown(false, for: userEntry.id)
                guard canContinueSubmission() else { return .stopped }
            }
        }
        // 一旦改走有提交标识的正常请求，之后任何重试也必须沿用该路径。
        if userEntry.steerTargetRunID != nil {
            userEntry.steerTargetRunID = nil
            userEntry.turnPartRole = nil
            BusyModeStore.setEntryMode(.queue, for: userEntry.id)
            try? modelContext.save()
        }
        if engine.stopOrders[thread.id, default: StopOrderMachine()].isVoided(sendEpoch: sendEpoch) {
            // 停后撤回：未投递不发出，条目回待发巷
            // （文字留气泡可重发，HQ 回输入框同义）
            appState.runLedger.remove(userEntryID: userEntry.id)
            userEntry.markPendingSend(in: modelContext)
            return .stopped
        }
        // 只为真正的新投递解析路由。恢复受理回执、核验补充及同轮引导不依赖模型目录。
        if appState.effectiveStoredChoice(serverSessionID: sessionID, threadID: thread.id) != nil {
            await appState.refreshModelCatalog()
            guard canContinueSubmission() else { return .stopped }
        }
        let choice = appState.chatOverride(serverSessionID: sessionID, threadID: thread.id)
        if appState.effectiveStoredChoice(serverSessionID: sessionID, threadID: thread.id) != nil && choice == nil {
            appState.runLedger.remove(userEntryID: entryID)
            markTurnFailed(entry: userEntry, failureKind: .prepareFailed)
            presentSendFailure(kind: .prepareFailed,
                message: L10n.string("当前服务商未确认这个模型可用。请重新选择模型或使用会话默认。"), threadID: thread.id)
            return .prepareFailed
        }
        // 回执丢失和同键冲突都可能已有副作用，只按本会话的提交标识核验，绝不重新执行。
        @MainActor func confirmSubmission() async -> SubmissionOutcome {
            let live = await appState.gatewaySync.refreshSnapshot(storedSessionID: sessionID)
            guard stillOwnsSubmission(), !Task.isCancelled else { return .stopped }
            if restoreRecordedTurn(thread: thread, user: userEntry, sessionID: sessionID,
                    submissionID: submissionID, history: nil, snapshot: live) {
                clearPendingDeliveryMark(entry: userEntry)
                return .accepted
            }
            let history = try? await appState.performAdmin { client, cfg in
                try await client.sessionMessages(config: cfg, id: sessionID)
            }
            guard stillOwnsSubmission(), !Task.isCancelled,
                  appState.runLedger.entry(forUserEntryID: entryID)?.runID == nil else { return .stopped }
            if restoreRecordedTurn(thread: thread, user: userEntry, sessionID: sessionID,
                    submissionID: submissionID, history: history, snapshot: live) {
                return .accepted
            }
            markTurnFailed(entry: userEntry, failureKind: .sendConflict)
            appState.runLedger.remove(userEntryID: entryID)
            engine.scheduleRecordedTurnCheck(entryID, threadID: localThreadID)
            return .rejected
        }
        // Only enrich a direct question. The visible message, history and
        // submission identity keep the original text, including on retry.
        let guide = attachments.isEmpty && fileRefs.isEmpty && userEntry.content == tail.content
            ? AppUsageGuide.modelContext(for: userEntry.content) : nil
        var attempt = 0
        while true {
            // 重试休眠可被取消。停止后绝不再投，已经在途的回执交给对账。
            guard stillOwnsSubmission() else { return .stopped }
            guard !Task.isCancelled, pumpInFlightEntryIDs.contains(userEntry.id),
                  !engine.stopOrders[thread.id, default: StopOrderMachine()].isVoided(sendEpoch: sendEpoch)
            else {
                engine.markLedgerStopRequested(userEntryID: userEntry.id)
                return .stopped
            }
            attempt += 1
            let context = deviceSnapshot?.authorizedText() ?? guide
            var apiTextOrNil = context.map { $0 + "\n\n" + tail.content }
            if !fileRefs.isEmpty {
                let refs = fileRefs.joined(separator: "\n")
                apiTextOrNil = (apiTextOrNil ?? tail.content)
                    + "\n\n" + refs
            }
            let outcome = await appState.gatewaySync.submit(
                storedSessionID: sessionID,
                submissionID: submissionID,
                text: tail.content, apiText: apiTextOrNil,
                model: choice?.model, provider: choice?.providerField,
                queued: busy, attachments: attachments,
                beforeWrite: {
                    guard canContinueSubmission() else { return false }
                    ledger.awaitingSubmitReceipt = true
                    appState.runLedger.upsert(ledger)
                    return true
                })
            guard stillOwnsSubmission() else { return .stopped }
            let stoppedInFlight = Task.isCancelled ||
                engine.stopOrders[thread.id, default: StopOrderMachine()].isVoided(sendEpoch: sendEpoch)
            if stoppedInFlight {
                // 已返回 admission 时继续登记，停止只针对本条消息。
                guard case .admission = outcome else {
                    engine.markLedgerStopRequested(userEntryID: userEntry.id)
                    return .stopped
                }
            }
            switch outcome {
            case .admission(let admission):
                ledger.awaitingSubmitReceipt = false
                if admission.admissionID != nil, admission.status != .unknown,
                   !admission.queueHeld, !stoppedInFlight {
                    appState.runLedger.releaseQueue(threadID: thread.id, sessionID: sessionID)
                }
                if requestedSteer, busy, admission.status == .queued, !admission.queueHeld, !stoppedInFlight {
                    notifyNextTurn()
                }
                ledger.runID = admission.admissionID
                ledger.observeAdmission(admission.status, for: admission.admissionID)
                ledger.executionGeneration = admission.generation
                ledger.userRowID = admission.userRowID
                // receipt 不带 queue_held、submit 本身
                // 放行 held：新条目恒非 held
                ledger.queueHeld = admission.queueHeld
                appState.runLedger.upsert(ledger)
                // 回执绑原气泡收口：三档同点清标＋钉桩
                // （bound 带行号钉原条目，余档无行号只
                // 清标、后续 receipt/事件/落定补绑必达）
                if stoppedInFlight {
                    // 回执停后到达（HQ 表二第 8 步）：照常
                    // 清标钉桩，但对新轮补发 interrupt——
                    // 第一发可能赶在受理前到达
                    ledger.stopRequested = true
                    appState.runLedger.upsert(ledger)
                    _ = await appState.gatewaySync.interrupt(
                        storedSessionID: sessionID,
                        generation: ledger.executionGeneration,
                        admissionID: ledger.runID, holdQueue: true)
                    guard stillOwnsSubmission() else { return .stopped }
                }
                ChatDiagTrace.record("会话 已收到受理 前台=\(engine.sceneIsActive) 接收中=\(engine.isDrivingRun)")
                switch admission.presentation {
                case .bound(let rowID):
                    markAcceptedEntryAccepted(
                        thread: thread,
                        userEntryID: userEntry.id.uuidString,
                        submissionID: submissionID,
                        rowID: Int(rowID))
                case .acceptedUnbound:
                    markAcceptedEntryAccepted(
                        thread: thread,
                        userEntryID: userEntry.id.uuidString,
                        submissionID: submissionID)
                case .unknownUnconfirmed:
                    // admission 回执已到手（admission_id
                    // 在账），只是 status 词未知——收到
                    // 本身已证实，当场清「发送中」（洞
                    // B：旧口径只弹提示不清、靠消费环补
                    // 记）；run 命运仍交消费环 receipt/
                    // resolve_unknown 对账，不冒充落定
                    markAcceptedEntryAccepted(
                        thread: thread,
                        userEntryID: userEntry.id.uuidString,
                        submissionID: submissionID)
                }
                clearPendingDeliveryMark(entry: userEntry)
                return .accepted
            case .refused(let refusal):
                if refusal.code == "session_read_only" {
                    appState.runLedger.remove(userEntryID: userEntry.id)
                    markTurnFailed(entry: userEntry, failureKind: .businessRejected)
                    presentSendFailure(kind: .businessRejected, message: L10n.string("此会话为只读，消息未发送。请在可写会话中发送。"),
                                       threadID: thread.id)
                    return .rejected
                }
                if refusal.code == "admission_conflict" || refusal.code == "stale_generation" {
                    return await confirmSubmission()
                }
                // 4009 busy 是受理前拒绝：缓存判闲但
                // 服务端实忙的纠正点（⑥删强制快照的
                // 兜底）——首吃 4009 当场刷一记快照、
                // 改 queued 同键重投（排队受理，不盲
                // 等）；已 queued 仍 4009 才有界重试
                guard stillOwnsSubmission(), !Task.isCancelled else { return .stopped }
                if mayReattach, attempt == 1, ["4001", "4007", "session_not_found", "not_found"].contains(refusal.code),
                   attachments.isEmpty, fileRefs.isEmpty {
                    // 已明确拒绝，旧运行时绑定已失效。同一投递键只重挂一次，不重投未知结果。
                    appState.runLedger.remove(userEntryID: entryID)
                    return await performSubmit(thread: thread, tail: tail, sessionID: sessionID, userEntry: userEntry,
                        deviceSnapshot: deviceSnapshot, busyMode: busyMode, images: images, filePaths: filePaths, mayReattach: false)
                }
                if refusal.code == "4009" {
                    ledger.awaitingSubmitReceipt = false
                    appState.runLedger.upsert(ledger)
                }
                if refusal.code == "4009", !busy {
                    busy = true
                    _ = await appState.gatewaySync.refreshSnapshot(storedSessionID: sessionID)
                    continue
                }
                if refusal.code == "4009", attempt <= 3 {
                    try? await Task.sleep(for: .milliseconds(300))
                    continue
                }
                appState.runLedger.remove(userEntryID: userEntry.id)
                let kind = CanonicalFailure.kind(code: refusal.code)
                markTurnFailed(entry: userEntry, failureKind: kind)
                presentSendFailure(kind: kind, detail: refusal.message)
                return .rejected
            case .unknown:
                // Attach failed before a frame could leave this device.
                guard ledger.awaitingSubmitReceipt else {
                    appState.runLedger.remove(userEntryID: entryID)
                    userEntry.markPendingSend(in: modelContext)
                    return .offlineParked
                }
                return await confirmSubmission()
            }
        }
    }

    /// 154 幂等键铸法（submission_id 单源）：条
    /// 目 clientMessageID 在席恒沿用，缺时铸造并落
    /// 盘——首投/自动重试/手点重发/中段原位重发跨
    /// 链恒同 key
    func ensureIdempotencyKey(
        for userEntry: ChatEntry
    ) -> String {
        if let existing = userEntry.clientMessageID, !existing.isEmpty {
            return existing
        }
        let minted = UUID().uuidString
        userEntry.clientMessageID = minted
        try? modelContext.save()
        return minted
    }

    /// 「发送中」标宽限复查武装（HQ 2.05s 定时
    /// 复查同口径）：本次投递开始满 wakeSeconds
    /// 时 epoch 自增强制呈现重算——仍未受理才
    /// 亮标，已受理则重算无变化。2026-12-12
    /// 362 复查：起算改本次投递开始（旧按
    /// createdAt，旧条目零宽限且不武装）；多条
    /// 在飞各武装各的，不再单槽互取消
    func armSendingLabelWake(entry: ChatEntry) {
        // 同条只武装一次（闪屏节流）：重复武装不新起
        // 唤醒、不重置起算——状态翻转不许靠唤醒放大
        guard sendingLabelWakeArmed.insert(entry.id).inserted
        else { return }
        let started = sendDeliveryStartedAt[entry.id] ?? Date()
        let delay = started
            .addingTimeInterval(SendingLabelPolicy.wakeSeconds)
            .timeIntervalSinceNow
        guard delay > 0 else {
            sendingLabelWakeArmed.remove(entry.id)
            return
        }
        let entryID = entry.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            sendingLabelWakeArmed.remove(entryID)
            // 到期仍未受理才敲 epoch 重算呈现；已受理
            // 恒不敲（同值发布不重建，Presentation-
            // FlipGate 同义），防整页无谓重算闪屏
            if sendDeliveryStartedAt[entryID] != nil {
                sendingLabelWakeEpoch += 1
            }
        }
    }

    /// 受理同点清待发标记（非失败
    /// 出口 pending 清零，条目出待发巷）。
    /// 已受理/已送达条目恒不动——旧口径无条件
    /// 回写 .sending 是洞 B/C 的一半（受理证据
    /// 在手仍被打回发送中），守卫钉死不许复发
    func clearPendingDeliveryMark(
        entry: ChatEntry
    ) {
        if entry.isPendingSend,
           entry.sendState != .accepted,
           entry.sendState != .delivered {
            entry.sendStateRaw = ChatSendState.sending.rawValue
            sendDeliveryStartedAt[entry.id] = Date()
            armSendingLabelWake(entry: entry)
            try? modelContext.save()
        }
    }

    /// 用一份，不许两处分叉
    func driveAcceptedTurn(
        thread: ChatThread, entry: RunLedgerEntry
    ) async {
        // App 级对账正在数据层落定本轮：前台不接
        // 驱（双驱会同轮双落）——直接返回，消费环
        // 见账仍在即停环，落定摘账后下次触发续驱
        // 后轮（见 AppState+RunReconcile 分工注）
        // 同轮单驱归引擎槽裁决（认领集整删）：App 级
        // 对账在驱本轮时前台让行，落定摘账后自订阅续驱
        guard thread.id == currentThreadID, thread.id.uuidString == entry.threadID,
              engine.beginDrive(entryID: entry.userEntryID)
        else { return }
        defer { engine.endDrive(entryID: entry.userEntryID) }
        liveTurnStore = ChatLiveTurnStore()
        if entry.runID != nil {
            runMachine.apply(.submitAccepted)
            // §426（缺陷一）：runID 在上一进程生命
            // 周期已确立＝服务器早已确认收到——恢
            // 复同点补记送达，不许条目在本进程里继
            // 续挂未确认态
            markAcceptedEntryAccepted(
                thread: thread,
                userEntryID: entry.userEntryID,
                submissionID: entry.idempotencyKey,
                rowID: entry.userRowID.flatMap(Int.init)
            )
            runMachine.apply(.streamLost)
        } else {
            runMachine.apply(.submitAmbiguous)
        }
        if entry.stopRequested {
            runMachine.apply(.stopRequested)
        }
        if preparingSend?.id.uuidString == entry.userEntryID { preparingSend = nil }
        activeRunUserEntryID = entry.userEntryID
        activeRunThreadID = thread.id
        appState.markThreadRunning(thread.id)
        lastEventSeq = -1
        terminalOutputHint = nil
        terminalStatusHint = nil
        resetStreamPresentation()
        reasoningStartedAt = nil
        // 半截呈现回填：上次落盘的本轮条目即当前可见
        // 内容（落定时以 transcript 整段替换）
        livePartialEntryIDs = []
        if let userEntry = thread.entries.first(
            where: { $0.id.uuidString == entry.userEntryID }
        ) {
            // §123（H1）：回响条目（echoKey 非空）不是
            // 本轮半截——不进半截名单、正文回填也不许
            // 把它当作助手半截正文吞进流式区
            // §165：审批锚定条目同族同守（谓词统一）
            // §414：候选面收口到 turnPartialCandidates
            // ——补待发豁免（账本滞留期落位的待发条目
            // 不许被当作本轮半截吞掉/删掉）与下一轮界
            // （中段重发轮之后已落定轮次不进半截名单）
            let partials = Self.turnPartialCandidates(
                in: thread, userEntry: userEntry
            )
            livePartialEntryIDs = partials.sorted { $0.createdAt < $1.createdAt }.map(\.id)
            lastEventSeq = entry.checkpointSequence(
                livePartialEntryIDs, epoch: appState.gatewaySync.replayEpoch(for: entry.sessionID))
            liveTurnStore.restore(
                TurnProcessPreservation.Checkpoint.restore(partials), now: Self.liveNow)
            flushStreamPublish()
        }
        // §385（总表 163）：续接在跑的一轮同起实时
        // 活动，落定即收。置位即挂 defer 统一复位：
        // 旧口径两条 early return（取消/线程不符、
        // 对账后已取消）裸 return 不复位，isDrivingRun
        // 占死、kickConsumer/resumeRunIfNeeded 永久被
        // 挡。代次令牌防旧驱动迟到收尾清新驱动的位
        let driveToken = UUID()
        drivingRunToken = driveToken
        isDrivingRun = true
        var driveSettledCleanly = false
        defer {
            if drivingRunToken == driveToken {
                drivingRunToken = nil
                isDrivingRun = false
                appState.liveActivityPhrase = nil
                // 正常收尾已 await end 过；只有 early
                // return 才在这里补收（避免补收任务迟到
                // 误杀下一轮刚 begin 的活动）
                if !driveSettledCleanly {
                    Task { await RunLiveActivityCenter.shared.end() }
                }
            }
        }
        let initialPhrase = entry.awaitingResponseText
        appState.liveActivityPhrase = initialPhrase
        await RunLiveActivityCenter.shared.begin(
            taskName: thread.title,
            sessionID: thread.serverSessionID, initialPhrase: initialPhrase
        )
        guard !Task.isCancelled, drivingRunToken == driveToken,
              ownsLiveRows, activeRunThreadID == thread.id else { return }
        // 提交泵和冷启动恢复共用此入口。无半截的已受理轮直接接收网关事件，
        // 已有半截时沿用恢复逻辑，避免把重放的前缀再写入已保存正文。
        let showLive = livePartialEntryIDs.isEmpty && entry.runID != nil && !entry.stopRequested
        let ticker = entry.runID != nil && !entry.stopRequested ? startPublishTicker() : nil
        defer { ticker?.cancel() }
        var mutableEntry = entry
        await reconcileRun(
            thread: thread, entry: &mutableEntry,
            demoMode: false, subscribeFirst: showLive
        )
        guard !Task.isCancelled, drivingRunToken == driveToken else { return }
        isDrivingRun = false
        appState.liveActivityPhrase = nil
        await RunLiveActivityCenter.shared.end()
        driveSettledCleanly = true
        // 发送失败机制包（语义 4）：对账收尾的全
        // 量 drain 删除（触发源收敛），只留定向踢
        // 泵一脚——泵已退出时排进来的条目要等本轮
        // 落定才成车道头条，没有这一脚只能等无关
        // 的外部事件。这一脚不可能自激成环：落定
        // 失败的头条在新记账口径下被车道堵住等手
        // 点（准入看成因＋退避带钟），踢泵只让车道
        // 重新判定一次、不会把失败条重投出去（死
        // 循环的必要条件是清账重置、已在语义 1/2
        // 切断；钉测 ChatFailKeepPinTests 钉此面）
        // 落定摘账由引擎账本自订阅唤醒泵续发（互踢整删）
    }


    /// 队首也可能排在其他设备或自动任务之后。撤回只针对本条受理 ID。
    func acceptedWithdrawAvailable(
        for entry: ChatEntry
    ) -> Bool {
        guard entry.role == "user",
              let thread = entry.thread,
              let ledgerEntry = appState.runLedger.entry(
                  forUserEntryID: entry.id
              ),
              let head = appState.runLedger.entries(
                  forThreadID: thread.id
              ).first
        else { return false }
        return ledgerEntry.canWithdrawQueuedInput(head: head)
    }

    /// 已开跑的消息不能按排队撤回，只有服务端确认取消才清理本地消息。
    func withdrawAcceptedEntry(_ entry: ChatEntry) {
        guard acceptedWithdrawAvailable(for: entry),
              let thread = entry.thread,
              let ledgerEntry = appState.runLedger.entry(
                  forUserEntryID: entry.id
              ),
              let admissionID = ledgerEntry.runID
        else { return }
        let entryID = entry.id
        let sessionID = ledgerEntry.sessionID
        // 先确认服务端取消再删本地：旧口径 fire-and-
        // forget 先删，取消失败/已开跑（cancel 回
        // started 不取消，实测）时服务端照跑、本地
        // 条目已没，回复成孤儿
        let owner = appState.accountGeneration
        Task { @MainActor in
            let cancelled = await appState.gatewaySync.cancelQueued(
                storedSessionID: sessionID, admissionID: admissionID)
            guard owner == appState.accountGeneration, thread.modelContext != nil,
                  let current = appState.runLedger.entry(forUserEntryID: entryID),
                  current.runID == admissionID, current.sessionID == sessionID,
                  current.threadID == thread.id.uuidString, current.idempotencyKey == ledgerEntry.idempotencyKey
            else { return }
            guard cancelled else {
                ChatDiagTrace.record(
                    "withdraw_cancel_failed: admission \(admissionID) "
                        + "entry \(entryID.uuidString)")
                if currentThreadID == thread.id { showNotice(L10n.string("未能确认撤回，请检查消息状态。")) }
                engine.kickConsumer()
                return
            }
            appState.runLedger.remove(userEntryID: entryID)
            if engine.ownsPresentation(threadID: thread.id, entryID: current.userEntryID) {
                finishRunPresentation(failed: false, cancelled: true)
            }
            if unsentEditTargetID == entryID {
                unsentEditTargetID = nil
                unsentEditFilesRepresented = false
            }
            failedFilePayloads[entryID] = nil
            pendingResendAttachments[entryID] = nil
            outgoingFileUploads[entryID] = nil
            let store = stagedSendStore
            Task.detached { try? store.remove(entryID: entryID) }
            BusyModeStore.clearEntryMode(entryID)
            appState.turnState.clear(entryID: entryID)
            if let live = thread.entries.first(
                where: { $0.id == entryID }) {
                modelContext.delete(live)
                try? modelContext.save()
            }
            engine.kickPump(thread: thread)
            engine.kickConsumer()
        }
    }

    /// 记账卫生：只清**本会话**已终局条目的工单/
    /// 泵标记（发送中残留治本，头部发送中只认真在
    /// 飞）。内核0期保数据闸：清理按会话隔离——他
    /// 会话的工单/上传标记/重试账一律不动，不再拿
    /// 当前聊天（或最近 200 名单）过滤全局账；同文
    /// 不判重复、不删条目（删除只认同提交 ID 核对，
    /// 见内核设计 §1.3）。重试账只随条目落定/撤回/
    /// 编辑按条清，无名单清扫。
    func outboxHousekeeping(in thread: ChatThread) {
        // 补1：旧条目移出队列的标记清理不得误清新入
        // 队消息——已登记提交工单（用户显式新投递）
        // 与仍在队列态的条目进保护集，清理只清保护
        // 集外的终局条目标记（QueueMarkerPolicy）
        let protectedIDs = Set(thread.entries.compactMap {
            entry -> UUID? in
            guard submitJobs[entry.id] != nil
                    || entry.sendState == .pending
                    || entry.sendState == .queued
                    || entry.sendState == .uploading
                    || entry.sendState == .linking
                    || entry.sendState == .sending
            else { return nil }
            return entry.id
        })
        // 本会话已终局（送达/受理/失败）条目的工单摘除
        let jobTerminalIDs = QueueMarkerPolicy.clearable(
            removing: Set(thread.entries.compactMap {
                entry -> UUID? in
                guard entry.sendFailed
                        || entry.sendState == .delivered
                        || entry.sendState == .accepted
                        || entry.sendState == .failed
                else { return nil }
                return entry.id
            }),
            protected: protectedIDs)
        for id in jobTerminalIDs {
            submitJobs[id] = nil
        }
        // 泵标记只摘本会话已终局条目（accepted 在飞
        // 收尾不摘，防提交段守卫误判停止）
        let pumpTerminalIDs = QueueMarkerPolicy.clearable(
            removing: Set(thread.entries.compactMap {
                entry -> UUID? in
                guard entry.sendFailed
                        || entry.sendState == .delivered
                        || entry.sendState == .failed
                else { return nil }
                return entry.id
            }),
            protected: protectedIDs)
        pumpInFlightEntryIDs.subtract(pumpTerminalIDs)
    }

    /// 已钉服务端行号的发送只读回查。没有受理证据的孤儿才走同键续投。
    func surfaceSendingOrphans(in thread: ChatThread) async {
        let owner = appState.accountGeneration
        var recorded: [(ChatEntry, String)] = []
        for entry in thread.sortedEntries
        where entry.role == "user" && !entry.isVaultReceipt && !pumpInFlightEntryIDs.contains(entry.id) {
            let run = appState.runLedger.entry(forUserEntryID: entry.id)
            if let run, run.awaitingSubmitReceipt, run.runID == nil, !run.stopRequested,
               run.threadID == thread.id.uuidString, run.idempotencyKey == entry.clientMessageID,
               entry.sendState != .delivered, entry.sendState != .accepted, entry.serverRowID == nil {
                // The process ended in the write/receipt gap. Convert the journal
                // into the same read-only check used by a transport timeout.
                markTurnFailed(entry: entry, failureKind: .sendConflict)
                appState.runLedger.remove(userEntryID: entry.id)
            }
            if run?.runID == nil, ChatEngine.requiresRecordedTurnCheck(
                state: entry.sendState, rowID: entry.serverRowID,
                failure: appState.turnState.record(for: entry.id)?.lastFailureKind
            ) {
                if let key = entry.clientMessageID, !key.isEmpty { recorded.append((entry, key)) }
                continue
            }
            guard entry.sendState == .sending, !entry.sendFailed else { continue }
            // §451：逐条核账——本条有账本＝对账链管
            // 辖（多轮并存后「整线程账本为空＋无流在
            // 跑」的旧守卫作废：别的轮次在飞不该把本
            // 条的孤儿身份藏起来）；泵正在提交本条
            // （.sending 已写、账本未落的瞬时窗）同
            // 跳过
            if run != nil { continue }
            entry.markPendingSend(in: modelContext)
        }
        guard !recorded.isEmpty,
              let session = thread.serverSessionID ?? (thread.id == appState.sessionLedger.mainThreadID
                  ? appState.sessionLedger.mainServerSessionID : nil),
              appState.ownsRunSession(session, thread: thread, context: modelContext) else { return }
        func needsCheck(_ user: ChatEntry, key: String) -> Bool {
            !user.isDeleted && user.clientMessageID == key && !pumpInFlightEntryIDs.contains(user.id)
                && appState.runLedger.entry(forUserEntryID: user.id)?.runID == nil
                && ChatEngine.requiresRecordedTurnCheck(
                    state: user.sendState, rowID: user.serverRowID,
                    failure: appState.turnState.record(for: user.id)?.lastFailureKind)
        }
        // A queued prompt may have no history row until generation starts. Recover
        // those admissions before asking for history, even if that endpoint is down.
        let snapshot = await appState.gatewaySync.refreshSnapshot(storedSessionID: session)
        guard !Task.isCancelled, appState.accountGeneration == owner,
              appState.ownsRunSession(session, thread: thread, context: modelContext) else { return }
        var unresolved: [(ChatEntry, String)] = []
        for (user, key) in recorded where needsCheck(user, key: key) {
            if !restoreRecordedTurn(thread: thread, user: user, sessionID: session, submissionID: key,
                                    history: nil, snapshot: snapshot) {
                unresolved.append((user, key))
            }
        }
        guard !unresolved.isEmpty else { return }
        let history = try? await appState.performAdmin { client, cfg in
            try await client.sessionMessages(config: cfg, id: session)
        }
        guard !Task.isCancelled, appState.accountGeneration == owner,
              appState.ownsRunSession(session, thread: thread, context: modelContext) else { return }
        for (user, key) in unresolved where needsCheck(user, key: key) {
            if !restoreRecordedTurn(thread: thread, user: user, sessionID: session, submissionID: key,
                                    history: history, snapshot: snapshot) {
                engine.scheduleRecordedTurnCheck(user.id, threadID: thread.id)
            }
        }
    }

    /// Recovery runs inside this thread's submission pump. No recursive submit and
    /// no thread-wide presentation cleanup while a different admission is live.
    private func restoreRecordedTurn(thread: ChatThread, user: ChatEntry, sessionID: String,
                                     submissionID: String, history: [SessionMessage]?,
                                     snapshot: GatewaySyncClient.AttachedSession?) -> Bool {
        guard appState.ownsRunSession(sessionID, thread: thread, context: modelContext),
              snapshot == nil || snapshot?.storedID == sessionID,
              !user.isDeleted, user.modelContext === modelContext, user.thread?.id == thread.id,
              !submissionID.isEmpty, user.clientMessageID == submissionID,
              !engine.isDriving(entryID: user.id.uuidString)
        else { return false }
        let existing = appState.runLedger.entry(forUserEntryID: user.id)
        if let existing {
            guard existing.threadID == thread.id.uuidString, existing.sessionID == sessionID,
                  existing.idempotencyKey == submissionID, existing.runID == nil, !existing.stopRequested,
                  existing.userRowID == nil || user.serverRowID == nil || existing.userRowID.flatMap(Int.init) == user.serverRowID
            else { return false }
        }
        var run = existing ?? RunLedgerEntry(threadID: thread.id.uuidString, sessionID: sessionID, runID: nil,
            idempotencyKey: submissionID, userEntryID: user.id.uuidString, submittedAt: user.createdAt)
        if let rowID = user.serverRowID { run.userRowID = String(rowID) }
        if let recovered = ChatEngine.recoveredAdmission(for: run, snapshot: snapshot) {
            appState.runLedger.upsert(recovered)
            user.markSendState(.accepted, in: modelContext)
            engine.finishRecordedTurnCheck(user.id)
            return true
        }
        guard let history,
              let match = ChatEngine.recordedTurn(in: history, submissionID: submissionID,
                                                  rowID: run.userRowID.flatMap(Int.init)),
              run.userRowID == nil || run.userRowID == String(match.rowID) else { return false }
        run.userRowID = String(match.rowID)
        user.serverRowID = match.rowID
        let result = match.result
        guard result.found, result.failed || (result.finalText != nil && (match.hasFollowingTurn || snapshot?.running == false)) else {
            // The exact user row proves delivery, not that generation has finished.
            user.markSendState(.accepted, in: modelContext)
            if existing != nil { appState.runLedger.remove(userEntryID: user.id) }
            engine.scheduleRecordedTurnCheck(user.id, threadID: thread.id)
            return true
        }
        let outcome = appState.applySettledTurnData(thread: thread, entry: run, settled: result,
            statusHint: nil, context: modelContext, presentation: .init())
        if case .failed(let failure) = outcome {
            markRunFailure(entry: run, in: thread, failure: failure)
        }
        engine.finishRecordedTurnCheck(user.id)
        return true
    }

    /// Keep upload progress on the attachment cards for this message.
    func uploadPendingFiles(
        _ entryID: UUID,
        _ payloads: [(name: String, data: Data)]
    ) async throws -> [String] {
        let upload = outgoingFileUploads[entryID]
        defer { upload?.stop() }
        var paths: [String] = []
        for (index, payload) in payloads.enumerated() {
            try Task.checkCancellation()
            guard pumpInFlightEntryIDs.contains(entryID) else { throw CancellationError() }
            upload?.begin(index)
            let receipt: ManagedFileUploadReceipt
            do {
                receipt = try await appState.performAdmin { client, config in
                    try await client.uploadAttachment(
                        config: config,
                        path: FileSendAssembly.uploadPath(fileName: payload.name, entryID: entryID, index: index),
                        fileName: payload.name,
                        data: payload.data,
                        onProgress: { fraction in
                            Task { @MainActor in upload?.report(fraction, for: index) }
                        }
                    )
                }
            } catch let error as HermesError {
                throw FileUploadFailure(fileName: payload.name, reason: error.userMessage)
            }
            guard let serverPath = receipt.serverPath else {
                throw FileUploadFailure(
                    fileName: payload.name, reason: L10n.string("服务端没有返回文件落点。")
                )
            }
            upload?.finish(index)
            if let part = receipt.filePart {
                await FileDownloadStore.shared.seedUploadedFile(part, data: payload.data)
            } else {
                ChatFileStore.shared.seedLocal(path: serverPath, data: payload.data)
            }
            paths.append(serverPath)
        }
        return paths
    }

    /// 本轮出门形态（0.27.0 重写，状态机见 OneDayCore
    /// .SideChatLink）：全线程同口径两路——
    /// ①已链接（绑定非桶＋种子已落；主线的绑定/种
    ///   子位读 SideChatStore 双位）：会话模式——载
    ///   荷只取尾条＋会话头；旁聊锁模型与胶囊不一致
    ///   （且锁为我方所设）时先推一次会话内切换（尽
    ///   力而为：失败不挡发送、下轮再试——该端点的
    ///   公网送达缺口登记于 §54，属已知残留）；
    /// ②未链接：先走 performLink（建会话或 import
    ///   种子，seedEntries 为本轮条目落盘前的快照）
    ///   ——成功落绑定/种子位/锁模型、失败计数清零，
    ///   本轮随即以会话模式发出；**失败抛错整轮不
    ///   发**（0.21.0 的「失败回退无状态重放」整类
    ///   删除：无头发送在服务端按开头合并落库、是
    ///   串话入口，诊断档判死）；失败计数＋1、原因
    ///   留痕（旁聊落线程、主线落 SideChatStore）由
    ///   本函数记账，呈现与条目回滚在 send() 的
    ///   catch。用户在链接窗口内主动停止抛
    ///   CancellationError、不留痕（send 按停止语义
    ///   静默收尾）。
    /// 发送链接步退避重试（0.36.20，§86.3，治审计
    /// R2）：prepareSendShape 此前单发无重试——点发送
    /// 撞上瞬断即整轮不发＋弹横幅，是全发送链重试覆盖
    /// 最薄一环。本包装只对瞬断类失败（HermesError.
    /// isTransient，既有失败分型）做有界退避重试：总
    /// 尝试与提交步同量级（Core RetryBackoff.max-
    /// Attempts＝首发＋2 次）、全抖动退避同源；鉴权/
    /// 业务失败不重试、原样上抛走既有失败分支。重试
    /// 期间不产任何新文案（§86.5 呈现一档：静默期），
    /// 耗尽后才由调用方既有分支出失败横幅——本条消息
    /// 从未进入提交步，「未发送」口径属实。重试语义与
    /// 用户手动重按发送完全一致（主线是 ensure 幂等；
    /// 旁聊每次尝试内现铸定 id，极端时序下可能在服务
    /// 端多留一个空会话——无消息落入、与手按重发同
    /// 性质，不为此另造跨尝试 id 托管）
    func prepareSendShapeWithRetry(
        thread: ChatThread, fullContext: [ChatMessage],
        seedEntries: [SeedEntry]
    ) async throws -> (messages: [ChatMessage], sessionID: String?) {
        var attempts = 0
        while true {
            attempts += 1
            do {
                return try await prepareSendShape(
                    thread: thread, fullContext: fullContext,
                    seedEntries: seedEntries
                )
            } catch let error as HermesError {
                if Task.isCancelled {
                    throw CancellationError()
                }
                guard error.isTransient,
                      RetryBackoff.shouldRetry(afterAttempts: attempts)
                else { throw error }
                let wait = RetryBackoff.delay(
                    afterFailure: attempts,
                    jitterUnit: Double.random(in: 0...1)
                )
                if wait > 0 {
                    try? await Task.sleep(for: .seconds(wait))
                }
                if Task.isCancelled {
                    throw CancellationError()
                }
            }
        }
    }

    func prepareSendShape(
        thread: ChatThread, fullContext: [ChatMessage],
        seedEntries: [SeedEntry]
    ) async throws -> (messages: [ChatMessage], sessionID: String?) {
        let store = appState.sessionLedger
        let isMain = thread.id == store.mainThreadID
        // §331 改判：计划只看绑定 id（主线代入钦定
        // id）——种子位退出判据：自有会话种子未落也
        // 直发、种子转后台义务（欠账在本分支顺带排
        // 调度，不拦本轮）；id 未知才走建立路
        let plan = isMain
            ? SideChatLink.sendPlan(
                serverSessionID: store.mainServerSessionID
            )
            : SideChatLink.sendPlan(
                serverSessionID: thread.serverSessionID
            )
        switch plan {
        case .session(let sessionID):
            if isMain {
                scheduleMainBackgroundSync()
            }
            if !isMain {
                // §331：种子/回补欠账顺带排后台（防重
                // 入在调度器；本轮发送不等待、不受其
                // 成败影响）；旧账先派生再判欠账
                deriveLegacySeedObligation(thread)
                if thread.seedSyncState.needsSyncAttempt {
                    scheduleSeedSync(
                        thread: thread, seedSnapshot: seedEntries
                    )
                }
                if thread.historyUnsynced {
                    scheduleHistoryBackfillIfNeeded(thread: thread)
                }
            }
            return (
                SideChatLink.payload(
                    plan: plan, fullContext: fullContext
                ),
                sessionID
            )
        case .linkAndSeed:
            do {
                let linkedID: String
                if isMain {
                    guard await ensureMainLink(
                        seedSnapshot: seedEntries
                    ) else {
                        throw HermesError.unreachable(
                            store.mainLinkLastError
                                ?? "主线会话链接失败"
                        )
                    }
                    linkedID = store.ensureMainServerSessionID()
                } else {
                    // 目标 id：已存自有 id 沿用，其余（无
                    // 绑定/绑合并桶/绑他方会话待解绑）一
                    // 律新铸——合并桶绑定在此被自有 id
                    // 覆盖、桶本体零动作
                    // 内核5期停铸：全新空旁聊走
                    // session.create 服务端铸 canonical
                    // id；有种子/存量自有 id 才走旧路
                    let seedEmpty = SideChatLink
                        .seedTranscript(from: seedEntries)
                        .isEmpty
                    if SideChatLink.linkRoute(
                        existingID: thread.serverSessionID,
                        seedEmpty: seedEmpty
                    ) == .canonicalCreate {
                        let owner = appState.accountGeneration
                        let expectedSessionID = thread.serverSessionID
                        func mayCreate() -> Bool {
                            !Task.isCancelled && appState.accountGeneration == owner && thread.modelContext != nil
                                && thread.serverSessionID == expectedSessionID && store.mainThreadID != thread.id
                        }
                        appState.startGatewaySyncIfNeeded()
                        guard await appState.gatewaySync.waitReady(seconds: 8), mayCreate() else {
                            throw HermesError.unreachable("建会话失败：连接未就绪，请稍后重试")
                        }
                        guard let created = await appState
                            .gatewaySync.createCanonicalSession(
                                title: nil,
                                model: nil,
                                provider: nil,
                                requestID: "side-" + thread.id.uuidString)
                        else {
                            throw HermesError.unreachable(
                                "建会话失败：连接未就绪，请稍后重试")
                        }
                        guard mayCreate() else { throw CancellationError() }
                        thread.serverSessionID = created.storedID
                        appState.bindDraftChoice(threadID: thread.id, to: created.storedID)
                        thread.linkedModel = nil
                        thread.seedSyncState = .notOwed
                        thread.linkFailureCount = 0
                        thread.linkLastError = nil
                        try? modelContext.save()
                        return (
                            SideChatLink.payload(
                                plan: .session(
                                    sessionID: created.storedID),
                                fullContext: fullContext),
                            created.storedID)
                    }
                    let desiredID = thread.serverSessionID
                        .flatMap {
                            SideChatLink.isOwnSessionID($0)
                                ? $0 : nil
                        } ?? SideChatLink.newSessionID()
                    let linkModel: String? = nil
                    do {
                        let outcome = try await performLink(
                            desiredID: desiredID, title: nil,
                            model: linkModel,
                            seedEntries: seedEntries
                        )
                        linkedID = outcome.sessionID
                        applySeedOutcome(
                            outcome, to: thread, seed: seedEntries
                        )
                    } catch let linkError {
                        // §331 探针恢复：链接多半死在种
                        // 子导入一步——回读确认锚点在
                        // （或空建保住存在性）即按已链
                        // 发送，种子转待导入由后台补；
                        // 探针也失败才按原错误整轮不发
                        guard let recoveredID =
                            await recoverLinkByProbe(
                                desiredID: desiredID, title: nil,
                                model: linkModel
                            )
                        else { throw linkError }
                        linkedID = recoveredID
                        thread.seedSyncState = SideChatLink
                            .seedTranscript(from: seedEntries).isEmpty
                            ? .notOwed : .pending
                    }
                    thread.serverSessionID = linkedID
                    appState.bindDraftChoice(threadID: thread.id, to: linkedID)
                    thread.linkedModel = nil
                    thread.linkFailureCount = 0
                    thread.linkLastError = nil
                    try? modelContext.save()
                    if thread.seedSyncState.needsSyncAttempt {
                        scheduleSeedSync(
                            thread: thread, seedSnapshot: seedEntries
                        )
                    }
                }
                return (
                    SideChatLink.payload(
                        plan: .session(sessionID: linkedID),
                        fullContext: fullContext
                    ),
                    linkedID
                )
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                if !isMain {
                    thread.linkFailureCount = SideChatLink
                        .failureCount(
                            afterFailure: thread.linkFailureCount
                        )
                    thread.linkLastError =
                        (error as? HermesError)?.userMessage
                        ?? "建会话失败"
                    try? modelContext.save()
                }
                throw error
            }
        }
    }

    /// 演示模式：种子对话的最后一句用户消息由本地
    /// 定稿流回完，不碰账本、网络与 transcript。
    /// 正常模式直接返回，零影响。
    func startDemoStreamIfNeeded() async {
        guard DemoMode.current == .connected, !demoStreamStarted else {
            return
        }
        for _ in 0..<80 where currentThread == nil {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let thread = currentThread else { return }
        demoStreamStarted = true
        try? await Task.sleep(for: .seconds(1))
        guard thread.sortedEntries.last(where: { $0.role == "user" }) != nil
        else { return }
        // 演示流本地直演（无服务端）：逐字入直播部件后落定条目
        liveTurnStore = ChatLiveTurnStore()
        activeRunThreadID = thread.id
        activeRunUserEntryID = thread.sortedEntries.last(where: { $0.role == "user" })?.id.uuidString
        isDrivingRun = true
        defer { isDrivingRun = false }
        let ticker = startPublishTicker()
        defer { ticker.cancel() }
        for character in DemoHermesClient.demoReply {
            if Task.isCancelled { break }
            liveTurnStore.appendTextDelta(
                String(character), now: Self.liveNow)
            offerStreamPublish()
            try? await Task.sleep(for: .milliseconds(30))
        }
        liveTurnStore.settle(now: Self.liveNow)
        flushStreamPublish()
        let entry = ChatEntry(
            role: "assistant", content: DemoHermesClient.demoReply,
            thread: thread)
        modelContext.insert(entry)
        try? modelContext.save()
        isDrivingRun = false
        finishRunPresentation(failed: false)
    }

    /// 出字心跳（2026-12-06）：改由 CADisplayLink 驱动，
    /// 与屏幕刷新对齐（30Hz 档＝60Hz 屏每两帧、120Hz 屏
    /// 每四帧一拍），不再用 Task.sleep(32ms) 漂移拍
    func startPublishTicker(store: ChatLiveTurnStore? = nil) -> Task<Void, Never> {
        let target = store ?? liveTurnStore
        return Task { @MainActor in
            guard !Task.isCancelled else { return }
            let link = StreamPublishDisplayLink {
                guard target.needsPublishFrame else { return false }
                guard target === engine.foregroundStore else { return false }
                tickStreamPublish()
                return target.needsPublishFrame
            }
            // A resumed subscription can supersede an earlier drive. Only
            // its own clock may push a frame or detach from this store.
            target.publishTicker?.invalidate()
            target.publishTicker = link
            if target.needsPublishFrame { link.requestFrame() }
            // 取消即打断 sleep、退出循环后拆链
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
            }
            link.invalidate()
            if target.publishTicker === link { target.publishTicker = nil }
        }
    }

    enum FollowEventsOutcome: Equatable {
        case received
        case receipt(CanonicalAdmission)
        case endedIdle
    }

    /// The drive token alone cannot authorize a late result after a new
    /// account, replacement admission or session has taken over the screen.
    private func currentFollowEntry(
        _ entry: RunLedgerEntry, owner: UUID, token: UUID?
    ) -> RunLedgerEntry? {
        guard owner == appState.accountGeneration, ownsDrive(token, entry: entry),
              let id = UUID(uuidString: entry.userEntryID),
              let current = appState.runLedger.entry(forUserEntryID: id),
              current.threadID == entry.threadID, current.sessionID == entry.sessionID,
              current.runID == entry.runID, current.idempotencyKey == entry.idempotencyKey
        else { return nil }
        return current
    }

    private func bindFollowReceipt(
        _ receipt: CanonicalAdmission, to entry: RunLedgerEntry, thread: ChatThread
    ) -> RunLedgerEntry {
        var updated = entry
        updated.observeAdmission(receipt.status, for: receipt.admissionID)
        updated.executionGeneration = receipt.generation ?? entry.executionGeneration
        updated.userRowID = receipt.userRowID ?? entry.userRowID
        if let rowID = receipt.userRowID {
            markAcceptedEntryAccepted(
                thread: thread, userEntryID: entry.userEntryID,
                submissionID: entry.idempotencyKey, rowID: Int(rowID))
        }
        // A receipt does not carry the queue hold. Keep the freshly read
        // snapshot and avoid waking the ledger for unchanged heartbeats.
        if updated.executionGeneration != entry.executionGeneration || updated.userRowID != entry.userRowID
            || updated.admissionStatus != entry.admissionStatus {
            appState.runLedger.upsert(updated)
            updateQueuePresentation(from: entry, to: updated)
        }
        return updated
    }

    private func updateQueuePresentation(from previous: RunLedgerEntry, to current: RunLedgerEntry) {
        guard previous.awaitingResponsePhase != current.awaitingResponsePhase,
              current.admissionStatus?.isTerminal != true, !current.stopRequested,
              current.pendingApprovals.isEmpty, current.pendingClarify == nil,
              let id = UUID(uuidString: current.userEntryID),
              engine.ownsPresentation(threadID: currentThreadID, entryID: current.userEntryID)
        else { return }
        appState.turnState.advance(entryID: id, to: current.awaitingResponsePhase, at: Date())
        if appState.liveActivityPhrase == nil || appState.liveActivityPhrase == previous.awaitingResponseText {
            setLivePhrase(current.awaitingResponseText)
        }
    }

    @discardableResult
    func followRunEvents(
        thread: ChatThread, entry: RunLedgerEntry,
        demoMode: Bool,
        hangBudgetSeconds: TimeInterval = ClientRunHangPolicy.followWindowSeconds
    ) async -> FollowEventsOutcome {
        let token = drivingRunToken
        let owner = appState.accountGeneration
        guard hangBudgetSeconds > 0, !demoMode, thread.id == currentThreadID,
              let admissionID = entry.runID,
              currentFollowEntry(entry, owner: owner, token: token) != nil
        else { return .endedIdle }
        // attach 终局停止（七件之4）：attach 前先拿快
        // 照真值——本轮不在 pending（absent*）即停
        // attach/直播等待，receipt 第二证据立即定案，
        // 不耗满跟随窗等一帧永不到的终局帧；快照拿
        // 不到才走既有 attach＋帧/receipt 双路。attach
        // 缓存已证本轮在 pending 时不重复 session.resume
        let cached = appState.gatewaySync.attachedSession(
            storedSessionID: entry.sessionID)
        let cachedVerdict = cached.map {
            SnapshotLedgerPolicy.verdict(
                admissionID: admissionID,
                submissionID: entry.idempotencyKey,
                pending: $0.pending, running: $0.running)
        }
        if case .stillPending = cachedVerdict {
            // 缓存实证在跑：直接进帧/receipt 双路等待
        } else if let snapshot = await appState.gatewaySync
            .refreshSnapshot(storedSessionID: entry.sessionID) {
            guard currentFollowEntry(entry, owner: owner, token: token) != nil
            else { return .endedIdle }
            let verdict = SnapshotLedgerPolicy.verdict(
                admissionID: admissionID,
                submissionID: entry.idempotencyKey,
                pending: snapshot.pending, running: snapshot.running)
            if AttachWaitPolicy.verdict(
                terminalFrameSeen: false, snapshotVerdict: verdict
            ) == .stopWaitUseReceipt {
                if let reply = await appState.gatewaySync.receipt(
                    storedSessionID: entry.sessionID,
                    admissionID: admissionID, timeout: 5),
                   let current = currentFollowEntry(
                       entry, owner: owner, token: token),
                   reply.submissionID == nil
                       || reply.submissionID == current.idempotencyKey,
                   reply.userRowID == nil || current.userRowID == nil
                       || reply.userRowID == current.userRowID {
                    return .receipt(reply)
                }
                return .endedIdle
            }
        } else {
            guard await appState.gatewaySync.attach(
                      storedSessionID: entry.sessionID) != nil,
                  currentFollowEntry(entry, owner: owner, token: token) != nil
            else { return .endedIdle }
        }

        // Keep one consumer alive during silent checks. Reattaching on
        // every poll would discard the live tool stack and replay deltas.
        let watch = ForegroundReceiptWatch()
        let worker = Task { @MainActor in
            defer { watch.finish() }
            return await consumeCanonicalEvents(
                thread: thread, entry: entry, watch: watch, owner: owner, token: token)
        }
        return await withTaskCancellationHandler {
            let receipt = await watch.poll(
                for: hangBudgetSeconds,
                isCurrent: { currentFollowEntry(entry, owner: owner, token: token) != nil },
                receipt: {
                    guard let reply = await appState.gatewaySync.receipt(
                        storedSessionID: entry.sessionID, admissionID: admissionID, timeout: 5),
                          let current = currentFollowEntry(entry, owner: owner, token: token),
                          reply.submissionID == nil || reply.submissionID == current.idempotencyKey,
                          reply.userRowID == nil || current.userRowID == nil || reply.userRowID == current.userRowID
                    else { return nil }
                    return reply
                },
                onActive: { reply in
                    guard let current = currentFollowEntry(entry, owner: owner, token: token) else { return }
                    _ = bindFollowReceipt(reply, to: current, thread: thread)
                })
            // A live terminal frame owns its final drain. Otherwise finish
            // the subscriber before the receipt path settles this turn.
            if !watch.finished { worker.cancel() }
            let result = await worker.value
            if let receipt { return .receipt(receipt) }
            return result
        } onCancel: { worker.cancel() }
    }

    private func consumeCanonicalEvents(
        thread: ChatThread, entry: RunLedgerEntry, watch: ForegroundReceiptWatch,
        owner: UUID, token: UUID?
    ) async -> FollowEventsOutcome {
        guard let initial = currentFollowEntry(entry, owner: owner, token: token) else { return .endedIdle }
        if appState.liveActivityPhrase == nil
            || appState.liveActivityPhrase?.isEmpty == true {
            appState.liveActivityPhrase = initial.awaitingResponseText
        }
        guard let admissionID = entry.runID else { return .endedIdle }
        if let uid = UUID(uuidString: entry.userEntryID) {
            appState.turnState.advance(
                entryID: uid, to: initial.awaitingResponsePhase, at: Date())
        }
        var received = false
        var liveToolStack: [(id: String, phrase: String, category: ToolCardCategory)] = []
        let completionWaitStarted = ContinuousClock.now
        let completionVisibilityID = engine.replyCompletionVisibilityID
        let connectionEpoch = appState.gatewayReadyEpoch
        // Bare requests and canonical events share the account-scoped ledger.
        // A foreground subscription must never assign another turn's requests.
        for await event in appState.gatewaySync.canonicalEvents(
            storedSessionID: entry.sessionID, admissionID: admissionID) {
            guard let current = currentFollowEntry(entry, owner: owner, token: token),
                  currentThreadID == thread.id else { break }
            // 同会话后轮帧不串入本轮：admission 键过滤，
            // 无键内容帧丢弃（真服只有 session.info 无键），
            // seq 水位内帧一律去重。
            guard CanonicalEventGuard.admits(
                event, admissionID: admissionID,
                cursor: lastEventSeq) else { continue }
            if let seq = event.seq {
                lastEventSeq = max(lastEventSeq, seq)
            }
            received = true
            // An idle notification can race a later admission or belong to another
            // client. Wake the receipt loop; never declare success from it.
            if event.type == "session.info" {
                if event.running == false { watch.requestCheck() }
                continue
            }
            // Only this admission's traffic delays silent receipt checks.
            watch.noteActivity()
            let isPrompt = event.type.hasPrefix("approval.") || event.type.hasPrefix("clarify.") || event.type == "request.cancel"
            var updated = current
            updated.observeExecution(event)
            if !isPrompt, updated.admissionStatus != .queued, let generation = event.generation {
                updated.executionGeneration = generation
            }
            if updated.admissionStatus != current.admissionStatus || updated.executionGeneration != current.executionGeneration {
                appState.runLedger.upsert(updated)
                updateQueuePresentation(from: current, to: updated)
            }
            if isPrompt {
                // A replay may predate the admission receipt. Re-apply only by
                // the matching prompt's cursor and never change turn generation.
                appState.recordPromptEvent(event)
            }
            // 内核1期同入口：事件只经 reducer 归约
            // 一次，影子 fold 已整删
            // complete 帧 persisted user_row_id：第二
            // 清标/钉桩点收口到 markAccepted 同一点
            if let rowID = event.userRowID {
                markAcceptedEntryAccepted(
                    thread: thread,
                    userEntryID: entry.userEntryID,
                    submissionID: entry.idempotencyKey,
                    rowID: Int(rowID))
            }
            // 迟到帧只许延长（HQ 表二第 11 步）：停止
            // 标在场时 delta/reasoning/tool/start 一律
            // 丢弃屏幕冻结；complete interrupted 只许
            // 前缀延长；非 interrupted 且停止未送达才
            // 整篇落定。终局帧（complete/info/error）
            // 恒放行确认终局
            if engine.stopOrders[thread.id, default: StopOrderMachine()].interrupted,
               appState.runLedger.entry(
                   forUserEntryID: UUID(
                       uuidString: entry.userEntryID) ?? UUID()
               )?.stopRequested == true {
                let verdict = engine.stopOrders[thread.id, default: StopOrderMachine()].lateFrame(
                    isComplete: event.type == "message.complete",
                    completeInterrupted:
                        event.completeStatus == "interrupted"
                        || event.completeStatus == "cancelled",
                    shownText: liveTurnStore.mergedFullText,
                    incomingText: event.completeText ?? "")
                switch verdict {
                case .drop:
                    if event.isTerminal {
                        engine.stopOrders[thread.id]?.terminalFrameReached()
                    }
                    continue
                case .extendOnly, .settleWholeReply, .admit:
                    if event.isTerminal {
                        engine.stopOrders[thread.id]?.terminalFrameReached()
                    }
                }
            }
            guard let envelope = event.envelope else { continue }
            // Apply terminal content immediately. The reducer handles the final snapshot.
            let terminalReceivedAt = event.isTerminal ? ContinuousClock.now : nil
            if case .terminal = envelope.event { watch.finish() }
            let effect = liveTurnStore.applyEvent(
                envelope, now: Self.liveNow,
                displayReasoningStream: event.type == "reasoning.delta" && processVisibility.showReasoning)
            switch effect {
            case .textGrew:
                offerStreamPublish()
                noteRunReplying(toolsIdle: liveToolStack.isEmpty)
            case .structureChanged:
                flushStreamPublish()
            case .reasoning:
                if reasoningStartedAt == nil {
                    reasoningStartedAt = Date()
                }
                if liveToolStack.isEmpty,
                   activeRunApproval == nil, visibleClarify == nil {
                    // 文案单派生：running+思考活跃才思考中
                    setLivePhrase(TurnState(phase: .running)
                        .statusText(reasoningActive: true))
                }
            case .toolStarted(let id, let name, let preview):
                appendLiveToolCard(id: id, name: name, preview: preview)
                let phrase = Self.liveToolActivityPhrase(
                    toolName: name, preview: preview)
                let category = ToolCardClassifier.category(forToolName: name)
                liveToolStack.append((id: id, phrase: phrase, category: category))
                appState.showLiveTool(
                    liveToolStack.count > 1
                        ? L10n.format("%@ · %lld项", phrase, liveToolStack.count) : phrase,
                    category: category)
            case .toolCompleted(let id, let name, let preview, let failed):
                completeLiveToolCard(
                    id: id, name: name, preview: preview, failed: failed)
                liveToolStack.removeAll { $0.id == id }
                if let top = liveToolStack.last {
                    appState.showLiveTool(
                        liveToolStack.count > 1
                            ? L10n.format("%@ · %lld项", top.phrase, liveToolStack.count) : top.phrase,
                        category: top.category)
                } else if activeRunApproval == nil, visibleClarify == nil {
                    appState.liveActivityPhrase = "整理结果"
                }
                if Self.isIdentityMutatingTool(name, preview: preview) {
                    Task { await appState.refreshIdentitySurfaces(force: true) }
                }
            case .approval(let prompt):
                guard activeRunApproval == prompt else { continue }
                sealStreamSegment()
                if let uid = UUID(uuidString: entry.userEntryID) {
                    appState.turnState.advance(entryID: uid, to: .waitingApproval, at: Date())
                }
                appState.liveActivityPhrase = TurnState(phase: .waitingApproval).statusText()
                Haptics.impact(.medium)
            case .clarify(let prompt):
                guard visibleClarify == prompt else { continue }
                sealStreamSegment()
                appState.liveActivityPhrase = TurnState(phase: .waitingChoice).statusText()
                Haptics.impact(.light)
            case .approvalDone, .clarifyDone:
                if activeRunApproval == nil && visibleClarify == nil {
                    appState.liveActivityPhrase = nil
                }
            case .file:
                break
            case .terminal(let kind, let output):
                appState.runLedger.clearApproval(
                    runID: admissionID, sessionID: entry.sessionID, sequence: envelope.seq)
                appState.runLedger.clearClarify(
                    runID: admissionID, sessionID: entry.sessionID, sequence: envelope.seq)
                appState.liveActivityPhrase = nil
                terminalOutputHint = output
                // 终局部件定格已在归约入口同帧完成
                flushStreamPublish()
                runMachine.apply(.statusTerminal(kind))
                // A terminal frame settles immediately. The transcript only
                // corrects persisted rows afterward and never requests a cue.
                let completionHaptic = terminalReceivedAt.map { receivedAt in
                    kind == .completed && connectionEpoch == appState.gatewayReadyEpoch
                        && appState.gatewaySync.isReady
                        && engine.shouldPlayReplyCompletionHaptic(
                            visibilityID: completionVisibilityID, since: completionWaitStarted,
                            receivedAt: receivedAt)
                } ?? false
                settleRunFromStatusOutput(
                    thread: thread, entry: entry, completionHaptic: completionHaptic)
                return .received
            case .none:
                break
            }
        }
        guard ownsDrive(token, entry: entry), owner == appState.accountGeneration,
              currentThreadID == thread.id else { return .endedIdle }
        if !runMachine.isSettled,
           case .generating(_) = runMachine.phase {
            runMachine.apply(.streamLost)
            flushStreamPublish()
            persistRunPartials(thread: thread)
            if activeRunApproval == nil, visibleClarify == nil {
                appState.liveActivityPhrase = nil
            }
        }
        return received ? .received : .endedIdle
    }

    /// 进行态短语：队列／等待／同步，避免空转「处理中」
    static func activeRunStatusPhrase(
        _ status: RunStatusKind
    ) -> String {
        switch status {
        case .queued: return "排队中"
        case .waitingForApproval: return "需要批准"
        case .stopping: return "停止中"
        case .running: return "正在努力工作中"
        default: return "处理中"
        }
    }

    /// 直播工具活动短语：精准动词 + 可选安全短对象（域名/短文件名）。
    static func liveToolActivityPhrase(
        toolName: String, preview: String
    ) -> String {
        ToolCardClassifier.capsuleStatusPhrase(
            forToolName: toolName,
            preview: preview
        )
    }

    /// Stop animating the finished bubble at the event boundary and publish its full text.
    func sealStreamSegment() {
        guard liveTurnStore.sealCurrentText(
            now: Self.liveNow
        ) != nil else { return }
        flushStreamPublish()
    }

    /// 正文在流的胶囊短语单点（等值守卫：每增量调用
    /// 也不产生无谓写）
    func noteRunReplying(toolsIdle: Bool) {
        guard toolsIdle,
              activeRunApproval == nil,
              visibleClarify == nil
        else { return }
        setLivePhrase("回复中")
    }

    func setLivePhrase(_ phrase: String?) {
        if appState.liveActivityPhrase != phrase {
            appState.liveActivityPhrase = phrase
        }
    }

    func appendLiveToolCard(
        id: String, name: String, preview: String
    ) {
        let cardID = id.isEmpty
            ? "live-anonymous-\(lastEventSeq)-\(liveTurnStore.toolCards.count)" : id
        guard !liveTurnStore.toolCards.contains(
            where: { $0.id == cardID }
        ) else { return }
        // 0.36.10（诊断 D3-3/D3-4）：标题回落改中文类
        // 名（旧实现英文短名直出卡面）；摘要流式期留
        // 空（骨架态，H3）。events 通道不带参数分片，靠参数
        // 分形的标题（memory/skill 动作形）直播期用泛
        // 称、落定以 transcript 真参数重建修正——两期
        // 形态差异只在标题粒度，落定为准
        let title = ToolCardClassifier.title(
            forToolName: name, arguments: ""
        ) ?? ToolCardClassifier.fallbackTitle(forToolName: name)
        let card = ToolCard(
            id: cardID, toolName: name,
            category: ToolCardClassifier.category(
                forToolName: name
            ),
            title: title,
            // H3 骨架态：流式期只建骨架卡（标题＋
            // 「进行中」），preview（命令/代码原文）
            // 不上屏；摘要待 tool.completed 再填。
            summary: "",
            result: nil, resultFailed: false
        )
        // 普通工具也是正文段边界：已到达的旁白先封成独立气泡，
        // 工具行随后入列；无正文时封段为 no-op，普通轮零变化。
        sealStreamSegment()
        // 工具部件入有序数组（同 id 重放不重起）
        liveTurnStore.appendTool(
            card: card,
            interactive: Self.isUserFacingInteractiveToolCard(card),
            now: Self.liveNow
        )
    }

    func completeLiveToolCard(
        id: String, name: String, preview: String,
        failed: Bool
    ) {
        let cardID = id.isEmpty
            ? liveTurnStore.turnParts.openAnonymousToolID(named: name)
                ?? "live-anonymous-\(lastEventSeq)-\(liveTurnStore.toolCards.count)"
            : id
        if !liveTurnStore.toolCards.contains(where: { $0.id == cardID }) {
            appendLiveToolCard(id: cardID, name: name, preview: "")
        }
        guard let old = liveTurnStore.toolCards.first(where: { $0.id == cardID }) else { return }
        // 0.36.10（诊断 D3-6）：直播结果先过 unwrap 与
        // 落定同口径——旧实现 preview 原文直存，与落
        // 定的剥包裹/分型形态前后两套，同一卡直播与
        // 落定可能长得不一样；失败标记取事件信号与
        // 结果自带信号的并集，落定时再以 transcript
        // 信号为准重算（D3-9）
        let unwrapped = ToolResultUnwrap.unwrap(preview)
        let completed = ToolCard(
            id: old.id, toolName: old.toolName,
            category: old.category, title: old.title,
            // H3：完成时才填摘要（completed preview
            // 过净化、90 字截断，与落定同口径）。
            summary: ToolCardClassifier.shortName(forToolName: old.toolName) == "delegate_task"
                ? old.summary : ToolCardClassifier.sanitizedSummary(preview),
            result: unwrapped.text,
            resultFailed: failed || unwrapped.failed
        )
        if !Self.isUserFacingInteractiveToolCard(old) && Self.isUserFacingInteractiveToolCard(completed) {
            sealStreamSegment()
        }
        // 工具部件原位定格（耗时冻结、状态落定）
        liveTurnStore.updateTool(
            card: completed,
            interactive: Self.isUserFacingInteractiveToolCard(completed),
            now: Self.liveNow
        )
    }

    /// 对账：以服务端为准把本轮落定。链路＝（缺
    /// runID 时同 key 重演取回）→（停止意图先行发
    /// stop）→ 状态轮询＋events 重挂＋transcript 落
    /// 定（状态只报命运、transcript 才是成品；状态
    /// 记录缺失时 transcript 单独定性）。预算（10 分
    /// 钟）耗尽停在未知：账本保留、下次进本线程续对
    /// 账，不报错、不重发。
    /// run 丢失的访问记账＋终局裁决（发送失败机制
    /// 包·语义 6）：记一次「查无此 run」的访问——计
    /// 数＋首查时刻回写账本（跨访问累计，旧口径每
    /// 次访问从零磨 600s、账本永不终局）；累计达
    /// 标（访问 ≥3 次或首查距今 ≥24h，双闸取或，RunLedger.
    /// missingRunIsLost）→ 摘账本＋条目判失败可重
    /// 发（成因 .runResultLost 落账钉死、不自动重
    /// 发）＋终局呈现，返回 true；未达标返回 false
    /// （账本保留、下次访问续查）。极少数同访双记
    /// （观察窗与耗尽段同访各记一次）至多让次数闸
    /// 提前一次访问触发——run 持续查不到本身已是
    /// 强证据，口径可接受
    func recordMissingRunVisit(
        thread: ChatThread, entry: inout RunLedgerEntry,
        demoMode: Bool
    ) -> Bool {
        entry.missingReconcileCount += 1
        if entry.firstMissingAt == nil {
            entry.firstMissingAt = Date()
        }
        if !demoMode {
            appState.runLedger.upsert(entry)
        }
        guard RunLedger.missingRunIsLost(
            missingCount: entry.missingReconcileCount,
            firstMissingAt: entry.firstMissingAt,
            now: Date()
        ) else { return false }
        if !demoMode,
           let uid = UUID(uuidString: entry.userEntryID) {
            if let config = appState.config {
                appState.sharedLedgerStore().archiveTermination(entry, status: .stale, config: config)
            }
            appState.runLedger.remove(userEntryID: uid)
        }
        if let userEntry = thread.entries.first(
            where: { $0.id.uuidString == entry.userEntryID }
        ) {
            markTurnFailed(
                entry: userEntry, failureKind: .runResultLost
            )
        }
        presentSendFailure(kind: .runResultLost)
        Haptics.error()
        return true
    }

    /// Canonical 对账：receipt 查账定命运、事件流直播、
    /// transcript 落定成品。未知态 resolve_unknown 放行
    /// FIFO；无 admission 同 submission_id 重投取回。
    /// 预算耗尽留账下次续，不报错不重发新键。
    private func ownsDrive(_ token: UUID?, entry: RunLedgerEntry) -> Bool {
        guard !Task.isCancelled, token != nil, token == drivingRunToken,
              let thread = currentThread else { return false }
        return appState.ownsRunSession(entry.sessionID, thread: thread, context: modelContext)
            && entry.threadID == currentThreadID?.uuidString
            && engine.ownsPresentation(threadID: currentThreadID, entryID: entry.userEntryID)
    }

    func reconcileRun(
        thread: ChatThread, entry: inout RunLedgerEntry,
        demoMode: Bool, subscribeFirst: Bool = false
    ) async {
        guard let entryID = UUID(uuidString: entry.userEntryID),
              appState.runLedger.entry(forUserEntryID: entryID) != nil,
              !demoMode, appState.config != nil
        else { return }
        if entry.queueHeld { return }
        let token = drivingRunToken
        let owner = appState.accountGeneration
        if runMachine.phase == .unknown {
            runMachine.apply(.foregrounded)
        }
        appState.startGatewaySyncIfNeeded()
        _ = await appState.gatewaySync.waitReady(seconds: 5)
        // 单入口投递（HQ 表一第 7 步）：消费环/对账
        // 不再对 runID=nil 账本再调 performSubmit——
        // 泵是唯一投递者。未受理账本在此停环并踢泵
        // 同键续投（恢复路），受理后账本自订阅踢环
        guard currentFollowEntry(entry, owner: owner, token: token) != nil else { return }
        if entry.runID == nil {
            // 补2：无 admission ID 的记录恢复跳过停止
            // 收口——stopRequested 在场不踢泵自动续投、
            // 不误判终局，等重连按原 submission_id 核
            // 对确认在跑才发停止（补3）
            if entry.stopRequested { return }
            engine.kickPump(thread: thread)
            return
        }
        if entry.stopRequested {
            // 补3：只对快照确认仍在 pending 的轮发停
            // 止；拿不到快照保持未确认，不凭空 interrupt
            let snapshot = await appState.gatewaySync
                .refreshSnapshot(storedSessionID: entry.sessionID)
            guard currentFollowEntry(entry, owner: owner, token: token) != nil
            else { return }
            if StopRecoveryPolicy.verdict(
                admissionID: entry.runID,
                submissionID: entry.idempotencyKey,
                snapshot: snapshot.map {
                    (pending: $0.pending, running: $0.running)
                }) == .sendStop {
                _ = await appState.gatewaySync.interrupt(
                    storedSessionID: entry.sessionID,
                    generation: entry.executionGeneration,
                    admissionID: entry.runID, holdQueue: true)
            }
        }
        let deadline = Date().addingTimeInterval(600)
        while !runMachine.isSettled, Date() < deadline {
            guard currentFollowEntry(entry, owner: owner, token: token) != nil else { return }
            let outcome = await followRunEvents(
                thread: thread, entry: entry, demoMode: false,
                hangBudgetSeconds: subscribeFirst ? ClientRunHangPolicy.followWindowSeconds : 30)
            guard let latest = currentFollowEntry(entry, owner: owner, token: token) else { return }
            entry = latest
            if case .receipt(let receipt) = outcome, let admissionID = entry.runID {
                entry = bindFollowReceipt(receipt, to: latest, thread: thread)
                switch receipt.status {
                case .terminal, .cancelled:
                    terminalStatusHint = receipt.terminalHint(
                        stopRequested: entry.stopRequested)
                    terminalOutputHint = receipt.resultText
                        ?? terminalOutputHint
                    let kind = terminalStatusHint?.status ?? .completed
                    if runMachine.terminalKind == nil {
                        runMachine.apply(.statusTerminal(kind))
                    }
                    for _ in 0..<5 {
                        if await settleRunFromTranscript(
                            thread: thread, entry: entry) { return }
                        try? await Task.sleep(for: .seconds(1))
                        if !ownsDrive(token, entry: entry) { return }
                    }
                    settleRunFromStatusOutput(thread: thread, entry: entry)
                    return
                case .unknown:
                    _ = await appState.gatewaySync.resolveUnknown(
                        storedSessionID: entry.sessionID,
                        admissionID: admissionID,
                        generation: receipt.generation
                            ?? entry.executionGeneration)
                    guard currentFollowEntry(entry, owner: owner, token: token) != nil else { return }
                    if await settleRunFromTranscript(
                        thread: thread, entry: entry) { return }
                    guard ownsDrive(token, entry: entry) else { return }
                    _ = recordMissingRunVisit(
                        thread: thread, entry: &entry, demoMode: false)
                    return
                case .queued, .started, .steered:
                    break
                }
            }
            if runMachine.isSettled {
                // 终局帧已同步落定并摘账（照 HQ）：
                // transcript 只作事后校正（syncTail
                // 尾读），对账环不再等它落定
                if appState.runLedger.entry(
                    forUserEntryID: entryID) == nil {
                    return
                }
                for _ in 0..<5 {
                    if await settleRunFromTranscript(
                        thread: thread, entry: entry) { return }
                    try? await Task.sleep(for: .seconds(1))
                    if !ownsDrive(token, entry: entry) { return }
                }
                settleRunFromStatusOutput(thread: thread, entry: entry)
                return
            }
            // A failed resume, replay gap, or socket close can finish the
            // stream immediately. Never turn those failures into a hot loop.
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if runMachine.phase == .unknown {
                runMachine.apply(.foregrounded)
            }
        }
    }

    /// transcript 落定：拉服务端会话历史、提取本轮段
    /// （Core RunTranscriptSettle）、整段替换本地半
    /// 截。段已落定返回 true；尚未出现（服务端还没
    /// flush 完）返回 false 由对账重试
    func settleRunFromTranscript(
        thread: ChatThread, entry: RunLedgerEntry
    ) async -> Bool {
        let token = drivingRunToken
        let owner = appState.accountGeneration
        guard currentFollowEntry(entry, owner: owner, token: token) != nil else { return false }
        guard let history = try? await appState
            .performAdmin({ client, cfg in
                try await client.sessionMessages(
                    config: cfg, id: entry.sessionID
                )
            }) else { return false }
        guard let current = currentFollowEntry(entry, owner: owner, token: token) else { return false }
        // 0.36.29（题 B 自愈）：段落定之前先对账补
        // 缺——存档有、本地缺的 user 条目补回（定
        // 案与口径见 healMissingUserEntries），补完
        // 再走既有落定，助手条目不归此路补造
        let messages = appState.healMissingUserEntries(
            thread: thread, sessionID: entry.sessionID,
            messages: history, context: modelContext
        )
        guard let settled = AppState.recordedRunTurn(
            thread: thread, entry: current, messages: messages
        ) else {
            runMachine.apply(.transcriptPending)
            return false
        }
        // transcript-only 定性（无状态证据）时先把段的
        // 性质喂给状态机：失败段＝failed；停止意图在
        // 场＝cancelled；其余＝completed
        if runMachine.terminalKind == nil {
            if runMachine.stopRequested || entry.stopRequested {
                runMachine.apply(.statusTerminal(.cancelled))
            } else if settled.failed {
                runMachine.apply(.statusTerminal(.failed))
            } else {
                runMachine.apply(.statusTerminal(.completed))
            }
        }
        if settled.failed, entry.stopRequested || runMachine.stopRequested || runMachine.terminalKind == .interrupted || runMachine.terminalKind == .cancelled {
            settleRunFromStatusOutput(thread: thread, entry: entry)
            return true
        }
        var complete = settled
        if activeRunUserEntryID == entry.userEntryID {
            complete.retainObservedPrefix(liveTurnStore.fullTextSegments, fallbackDate: Date())
        }
        // 空落定守卫（2026-12-12 回复消失专项）：段只
        // 有思考/空行、直播却已上屏正文时，落定等于
        // 清直播＋删半截＋摘账且不插条目，回复当场
        // 消失。回未落定由对账重试，终局证据在席时
        // 状态 output 路以直播段落定，不丢已见正文。
        if !complete.failed, !complete.hasVisibleContent,
           activeRunUserEntryID == entry.userEntryID,
           !liveTurnStore.fullTextSegments.isEmpty {
            ChatDiagTrace.record(
                "空落定守卫 transcript无可见内容但直播有正文"
                    + " run=\(entry.runID ?? "-")"
            )
            runMachine.apply(.transcriptPending)
            return false
        }
        applySettledTurn(
            thread: thread, entry: entry, settled: complete
        )
        return true
    }


    /// 状态 output 合成落定（transcript 迟迟不落或演
    /// 示态）：终局文本取状态/事件 output，工具卡用
    /// 直播拼装的现成品——只作兜底，正常轮次以
    /// transcript 为准
    func settleRunFromStatusOutput(
        thread: ChatThread, entry: RunLedgerEntry, completionHaptic: Bool = false
    ) {
        guard ownsDrive(drivingRunToken, entry: entry) else { return }
        let userStopped = runMachine.stopRequested || entry.stopRequested
        // 失败是终态，不等于没有正文。沿用同轮的落定入口，先保存已经展示的内容，
        // 再记录失败并结束直播。错误回执本身不能替代用户看过的文字。
        let failed = runMachine.terminalKind == .failed && !userStopped
        let output = terminalStatusHint?.output
            ?? terminalOutputHint
        // 第 93 条：兜底全文走部件合并口径（各段
        // 以 "\n\n" 连接，与 transcript 落定拼接同
        // 制）——旧单闸全文是跨段直接拼接，与落库
        // 形态不一致
        var recovered = liveTurnStore.turnParts
        if !failed, !recovered.isSettled, let output, !userStopped, runMachine.terminalKind != .interrupted, runMachine.terminalKind != .cancelled {
            recovered.applyTerminalOutput(
                output, now: Self.liveNow
            )
        }
        let segments = recovered.fullTextSegments
        var settled = SettledRunTurn(
            found: true, toolCards: liveTurnStore.toolCards, reasoning: recovered.reasoningPreview,
            finalText: segments.isEmpty ? nil : segments.joined(separator: "\n\n"),
            failed: failed, failureText: failed ? terminalStatusHint?.error : nil, finalTexts: segments
        )
        settled.applyOrderedParts(recovered, at: Date())
        applySettledTurn(
            thread: thread, entry: entry, settled: settled,
            unverified: true, completionHaptic: completionHaptic
        )
    }

    /// §426（缺陷一）：提交受理同点把本轮用户条
    /// 目标记送达——服务器确认收到＝发送成功，气
    /// 泡即刻回全色、时钟离席，不等整轮落定。旧
    /// 链 delivered 唯一写点在 applySettledTurn
    /// （落定），受理后整段生成期条目恒挂未确认
    /// 态（用户真机截图钉死）。三受理点（首提/
    /// 对账重演/恢复确立）与占位文案相位门共用
    /// .submitAccepted 同一信号、不新造第二信
    /// 号；落定点的既有写点保留作兜底（幂等同
    /// 值）。已送达/无状态条目不动（remainsIn-
    /// Queue 守卫），失败态条目在重发受理时经此
    /// 清失败标记（markSendState 的 accepted/
    /// delivered 同组语义自带）
    /// 回执绑原气泡唯一收口（HQ acknowledge 同义）：
    /// admission/receipt/事件 complete/落定四处钉桩
    /// 全经本点——rowID 在场同点钉原条目（判定
    /// ReceiptRowBinding：已钉异值不覆写），清发送
    /// 中标与钉桩同拍，不再各写一份
    func markAcceptedEntryAccepted(
        thread: ChatThread, userEntryID: String,
        submissionID: String? = nil,
        rowID: Int? = nil
    ) {
        // 守卫落空兜底（2026-12-12 362 复查）：
        // 条目不在 thread.entries（关系未挂/分页
        // 外）或 sendState 为 nil（存量无状态）时
        // 旧口径静默 no-op，状态停 .sending 到落
        // 定、纸飞机挂满整轮。受理证据已到即按
        // submission_id 账本反查：账本
        // idempotencyKey/userEntryID → 全库按条
        // 目 id/clientMessageID 定位，定位到用户
        // 条目即清；已送达不动
        let ledgerEntry = appState.runLedger.entries.first {
            $0.userEntryID == userEntryID
                || (submissionID != nil
                    && $0.idempotencyKey == submissionID)
        }
        let resolvedSubmissionID = submissionID
            ?? ledgerEntry?.idempotencyKey
        let resolvedEntryID = ledgerEntry?.userEntryID
            ?? userEntryID
        guard !thread.isDeleted, thread.modelContext === modelContext else { return }
        var userEntry = thread.entries.first {
            guard !$0.isDeleted, $0.modelContext === modelContext else { return false }
            return $0.id.uuidString == resolvedEntryID
                || (resolvedSubmissionID != nil
                    && $0.clientMessageID
                        == resolvedSubmissionID)
        }
        if userEntry == nil {
            let all = (try? modelContext.fetch(
                FetchDescriptor<ChatEntry>())) ?? []
            userEntry = all.first {
                $0.id.uuidString == resolvedEntryID
                    || (resolvedSubmissionID != nil
                        && $0.clientMessageID
                            == resolvedSubmissionID)
            }
        }
        guard let userEntry, !userEntry.isDeleted, userEntry.modelContext === modelContext,
              userEntry.role == "user", userEntry.thread?.id == thread.id
        else { return }
        // An edited resend can reuse this row with a fresh submission key.
        if let submissionID, !submissionID.isEmpty,
           let current = userEntry.clientMessageID, !current.isEmpty, current != submissionID { return }
        if case .pin(let pinned) = ReceiptRowBinding.decision(
            existingRowID: userEntry.serverRowID,
            incomingRowID: rowID) {
            userEntry.serverRowID = pinned
            try? modelContext.save()
        }
        guard userEntry.sendState != .delivered
        else { return }
        sendDeliveryStartedAt[userEntry.id] = nil
        // 发送失败机制包（语义 1 双轴）：内部状态落
        // .accepted 而非 .delivered——呈现与 §426 不
        // 变（markSendState 的 accepted 组合同 deliv-
        // ered：清失败标记＋送达投影，气泡全色、时钟
        // 离席），但条目在 run 真终态前不脱离发件箱
        // 语义：重试记账活到落定、发件箱判定不再把
        // 在飞条目当已完成（B1 清账错位的根）
        userEntry.markSendState(.accepted, in: modelContext)
    }

    /// 落定呈现包装（内核2期）：数据效果走唯一实现
    /// AppState.applySettledTurnData，本函数只做前台
    /// 独有呈现——展开态清零、发送打点、思考秒数、
    /// 直播段映射、触感/朗读/尾对账。旧前台落定
    /// 数据实现整删，不再与 App 级双份
    func applySettledTurn(
        thread: ChatThread, entry: RunLedgerEntry,
        settled: SettledRunTurn,
        unverified: Bool = false,
        completionHaptic: Bool = false
    ) {
        guard ownsLiveRows, activeRunUserEntryID == entry.userEntryID,
              currentThreadID == thread.id else { return }
        let watchedTurn = sendFrameStartedAt != nil
        if entry.threadID == thread.id.uuidString,
           let started = sendFrameStartedAt {
            ChatDiagTrace.record(
                "发送打点 发送→落定 "
                    + "\(Int(Date().timeIntervalSince(started) * 1000))ms"
            )
            sendFrameStartedAt = nil
            sendFrameRestickLogged = false
        }
        runMachine.apply(.transcriptSettled)
        let phase = runMachine.phase
        let userStopped = runMachine.stopRequested || entry.stopRequested
        // Measure closed reasoning intervals only. Tool execution, answer output
        // and network reconciliation must not increase the displayed duration.
        let isOwned = activeRunThreadID == thread.id && activeRunUserEntryID == entry.userEntryID
        let thinkingSeconds = isOwned
            ? ChatRowBuilder.thinkingSeconds(parts: liveTurnStore.turnParts.parts) : nil
        var settled = settled
        if isOwned, settled.reasoning == nil {
            settled.reasoning = liveTurnStore.turnParts.reasoningPreview
        }
        // Read keys before replacing live rows. Reducer segments may already
        // have been regrouped, folded or replaced by the terminal transcript.
        let bubbleKeys = isOwned && thread.id == currentThreadID
            ? nativeHandle.streamedBubbleKeys(for: liveStreamRowKey()) : []
        var landedIDs: [UUID] = []
        ChatDiagTrace.record(
            "落定 texts=\(settled.displayTexts.count) "
                + "thinking=\(reasoningStartedAt != nil)"
        )
        let hint = CanonicalTerminalHint(
            status: runMachine.terminalKind
                ?? (settled.failed ? .failed : .completed),
            output: terminalStatusHint?.output ?? terminalOutputHint,
            error: terminalStatusHint?.error)
        let outcome = appState.applySettledTurnData(
            thread: thread, entry: entry, settled: settled,
            statusHint: hint, context: modelContext,
            presentation: AppState.SettledTurnPresentation(
                thinkingSeconds: thinkingSeconds,
                checkpoints: isOwned ? TurnProcessPreservation.Checkpoint.capture(
                    liveTurnStore.turnParts.parts, now: Self.liveNow) : [],
                unverified: unverified,
                // 直播段已在 settleRunFromTranscript 保留
                // 前缀，不重复 retain
                retainObserved: settled.failed,
                userStopped: userStopped,
                beforeDeletePartials: { [self] in
                    deleteLivePartialEntries(in: thread)
                },
                onUserDelivered: { [self] userEntryID in
                    optimisticAttachments.removeValue(forKey: userEntryID)
                },
                onAssistantLanded: { assistantEntry, _, _ in
                    landedIDs.append(assistantEntry.id)
                }
            ))
        switch outcome {
        case .failed(let failure):
            if !appState.isDemo {
                markRunFailure(
                    entry: entry, in: thread, failure: failure)
            }
            presentSendFailure(
                kind: SendFailureKind.classify(run: failure),
                detail: failure.diagnosticDetail
            )
            finishRunPresentation(failed: true)
            return
        case .settled(let landedAssistantEntry, let texts, let handledAsReply):
            if !bubbleKeys.isEmpty {
                // Map actual visible bubbles, not equal text or the last part
                // of a merged paragraph. Single replies need no second plan.
                var visibleIDs = landedIDs
                if landedIDs.count > 1 {
                    let plan = renderPlan(for: thread)
                    let projection = displayedTurnProjection(for: thread, plan: plan)
                    visibleIDs = projection.visibleLandedIDs(landedIDs, in: plan.items)
                }
                for (id, key) in zip(visibleIDs, bubbleKeys) {
                    streamSettleMap.record(entryID: id, streamRowKey: key)
                }
            }
            if phase == .finished, !settled.failed,
               let taskID = appState.sessionLedger
                   .assistantTaskID(forThreadID: thread.id),
               (!texts.isEmpty || !settled.attachments.isEmpty) {
                let summary = texts.joined(separator: "\n\n")
                let files = settled.attachments.map(\.path)
                    + texts.flatMap { text in
                        text.components(separatedBy: .newlines)
                            .flatMap {
                                FileRefDetector
                                    .detectStandaloneAnchored(in: $0)
                                    .map(\.path)
                            }
                    }
                Task { @MainActor in
                    let goals = appState.sharedGoalsStore()
                    _ = await goals.completeAssistantTask(
                        appState: appState, taskID: taskID,
                        runID: entry.runID ?? entry.userEntryID,
                        summary: summary,
                        filePaths: Array(Set(files)).sorted()
                    )
                }
            }
            if phase == .finished {
                if completionHaptic, !userStopped, !settled.failed,
                   hint.status == .completed,
                   landedAssistantEntry != nil || !settled.attachments.isEmpty,
                   UIApplication.shared.applicationState == .active {
                    avatarCelebration &+= 1
                    Haptics.light()
                }
                if watchedTurn, let landedAssistantEntry, let text = settled.finalText, !text.isEmpty {
                    SpeechPlayer.shared.autoReadIfEnabled(
                        entryID: landedAssistantEntry.id, content: text, appState: appState
                    )
                }
                if thread.serverSessionID != nil,
                   thread.id != appState.sessionLedger.mainThreadID {
                    appState.noteLinkedSideChatTurnFinished()
                }
            }
            finishRunPresentation(failed: false, handledAsReply: handledAsReply)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                guard currentThreadID == thread.id else { return }
                syncTailIfIdle(force: true)
            }
            Task {
                await appState.refreshIdentitySurfaces(force: true)
            }
        }
    }

    /// 本轮落定是否应刷新资源库（聊天交付真源）
    static func settledTurnAffectsFileLibrary(
        attachments: [BridgeDelivery], texts: [String]
    ) -> Bool {
        if !attachments.isEmpty { return true }
        for text in texts {
            let scans = EntryScanMemo.scans(
                entryID: UUID(),
                content: text,
                remoteImagePaths: []
            )
            if !scans.deliveryIDs.isEmpty
                || !scans.standalonePaths.isEmpty
                || !scans.inlineCandidates.isEmpty {
                return true
            }
        }
        return false
    }

    /// 工具是否在改身份（对话中途即可刷新，不必等落定）
    static func isIdentityMutatingTool(
        _ name: String, preview: String?
    ) -> Bool {
        let key = name.lowercased()
        let identityTools = [
            "set_name", "setname", "rename",
            "identity", "avatar", "set_avatar",
            "profile_soul", "update_soul",
        ]
        if identityTools.contains(where: { key.contains($0) }) {
            return true
        }
        // 通用写文件：只在路径像身份文件时跟
        let blob = "\(key) \(preview?.lowercased() ?? "")"
        return blob.contains("soul.md")
            || blob.contains("identity.md")
            || blob.contains("/identity/")
    }

    /// 本轮半截候选的单点谓词（§414 抽出，整段替换
    /// 与半截回填共用）：用户条目之后、下一轮用户
    /// 条目之前的非锚定非待发条目。「下一轮」界＝
    /// 其后首个非待发的用户条目（待发条目未被服
    /// 务端受理、不构成轮次边界，其自身另有待发
    /// 豁免）。旧口径只有「用户条目之后必属本轮」
    /// 一条（发送互斥下成立）；§414 中段条目原位
    /// 重发后该前提失效——本轮用户条目之后可以躺
    /// 着已落定的后续轮次，靠本界免于陪葬。常规
    /// 轮（用户条目居末）无下一轮、界不生效，行
    /// 为与旧口径逐字同。既有豁免并入谓词：§123/
    /// §165 系统锚定条目（跨面并发落盘、不属本
    /// 轮）、待发条目（从未被服务端受理、不属任
    /// 何一轮的半截，用户消息不许陪葬）
    static func turnPartialCandidates(
        in thread: ChatThread, userEntry: ChatEntry
    ) -> [ChatEntry] {
        let nextTurnStart = thread.sortedEntries.first(
            where: {
                $0.id != userEntry.id
                    && $0.createdAt > userEntry.createdAt
                    && $0.startsChatTurn
                    && !$0.isPendingSend
            }
        )?.createdAt
        return thread.entries.filter {
            guard $0.role == "assistant" || $0.role == "tool" else { return false }
            if let owner = $0.turnOwnerID {
                return owner == userEntry.id && ($0.turnPartRole?.hasPrefix("partial") == true)
            }
            return $0.serverRowID == nil && $0.id != userEntry.id
                && $0.createdAt > userEntry.createdAt
                && !$0.isSystemAnchored
                && !$0.isPendingSend
                && (nextTurnStart == nil
                    || $0.createdAt < nextTurnStart!)
        }
    }

    /// 整段替换的删除面：已落盘的半截名单＋本轮半
    /// 截候选（turnPartialCandidates，含下一轮界）
    func deleteTurnPartialEntries(
        thread: ChatThread, entry: RunLedgerEntry
    ) {
        deleteLivePartialEntries(in: thread)
        guard let userEntry = thread.entries.first(
            where: { $0.id.uuidString == entry.userEntryID }
        ) else { return }
        for candidate in Self.turnPartialCandidates(
            in: thread, userEntry: userEntry
        ) {
            modelContext.delete(candidate)
        }
        try? modelContext.save()
    }

    /// Save against the original owner even if the user has already selected
    /// another thread. Never reset the newly visible thread during handoff.
    @discardableResult
    func saveRunCheckpoint(thread: ChatThread, entryID: String, store: ChatLiveTurnStore) -> [UUID]? {
        guard let ownerID = UUID(uuidString: entryID),
              let entry = appState.runLedger.entry(forUserEntryID: ownerID),
              entry.threadID == thread.id.uuidString,
              appState.ownsRunSession(entry.sessionID, thread: thread, context: modelContext),
              let user = thread.entries.first(where: { $0.id == ownerID && $0.role == "user" }),
              user.thread?.id == thread.id else { return nil }
        let rows = TurnProcessPreservation.Checkpoint.capture(store.turnParts.parts, now: Self.liveNow)
        guard !rows.isEmpty else { return nil }
        let previous = TurnProcessPreservation.Checkpoint.saved(in: thread, ownerID: entryID)
        let ids = TurnProcessPreservation.Checkpoint.write(
            rows, thread: thread, ownerID: ownerID, context: modelContext)
        guard !ids.isEmpty else { return nil }
        for old in previous { modelContext.delete(old) }
        appState.runLedger.recordCheckpoint(
            entry: entry, rows: ids, sequence: store.lastEventSeq,
            epoch: appState.gatewaySync.replayEpoch(for: entry.sessionID))
        ChatSaveCoalescer.shared.scheduleSave(context: modelContext, reason: "livePartial")
        return ids
    }

    func persistRunPartials(thread: ChatThread) {
        guard activeRunThreadID == thread.id, let owner = activeRunUserEntryID,
              let ids = saveRunCheckpoint(thread: thread, entryID: owner, store: liveTurnStore)
        else { return }
        // The consumer may reattach without leaving this screen. Keep the
        // matching prefix in the reducer so subsequent deltas extend it.
        livePartialEntryIDs = ids
    }

    func deleteLivePartialEntries(
        in thread: ChatThread
    ) {
        guard !livePartialEntryIDs.isEmpty else { return }
        for candidate in thread.entries
        where livePartialEntryIDs.contains(candidate.id) {
            modelContext.delete(candidate)
        }
        livePartialEntryIDs = []
    }

    /// 呈现收尾：清流式状态与在途标记（触感由各落定
    /// 分支自理，此处只在失败时补 .error——调用方
    /// 已给触感的路径传 failed=false 防双响；0.36.2
    /// 失败触感自 .warning 改判 .error，表 D 归位）
    func finishRunPresentation(
        failed: Bool, cancelled: Bool = false, handledAsReply: Bool = false
    ) {
        if failed {
            Haptics.error()
        }
        // 灵动岛终态＋长任务系统通知：整轮 ≥60 秒
        // 且用户不在当面看这轮（App 非前台或已切走
        // 线程）才投，避免当面看完还弹
        let liveCenter = RunLiveActivityCenter.shared
        let runStartedAt = liveCenter.currentStartedAt
        let finishedThread = activeRunThreadID.flatMap { threadByLocalID($0) }
        let runSessionID = finishedThread?.serverSessionID ?? liveCenter.currentSessionID
        let runTaskName = finishedThread?.title ?? ""
        let viewingThisRun = currentThread?.id == activeRunThreadID
        if cancelled {
            Task { await liveCenter.end() }
        } else {
            Task { await liveCenter.finish(failed: failed) }
            if failed || !handledAsReply, let runStartedAt,
               Date().timeIntervalSince(runStartedAt) >= 60,
               UIApplication.shared.applicationState != .active
                || !viewingThisRun {
                let item = OverviewNotification(
                    id: "run:\(runSessionID ?? runTaskName):\(Int(runStartedAt.timeIntervalSince1970))",
                    kind: failed ? "run_failed" : "task_completed",
                    title: failed
                        ? L10n.string("任务没能完成")
                        : L10n.string("任务已完成"),
                    body: runTaskName,
                    createdAt: SharedFormatterPool.shared
                        .formatISO8601(),
                    read: false,
                    refId: runSessionID,
                    actionKind: "open_session"
                )
                let scope = ServerStorageScope.shared.activeHash
                Task {
                    await NotificationTierAlerter.consume(
                        items: [item], scope: scope
                    )
                }
            }
        }
        // A visible cell can still observe its old store for a frame, or
        // through a deferred list update during a drag. Never blank that cell.
        liveTurnStore = liveTurnStore.successorAfterSettlement()
        resetStreamPresentation()
        reasoningStartedAt = nil
        sendTask = nil
        let finishedThreadID = activeRunThreadID
        activeRunUserEntryID = nil
        activeRunThreadID = nil
        if let finishedThreadID {
            appState.finishThreadRun(
                finishedThreadID,
                currentVisibleThreadID: currentThread?.id,
                failed: failed
            )
        }
        // 胶囊名下活动短语同点清——不许等落定
        // defer；否则落定后几分钟仍挂「正在回复」
        appState.liveActivityPhrase = nil
        // 直播部件已随 resetStreamPresentation 整清，
        // 落定条目入列后无残留直播卡同屏
        // 第 93 条：封存段真值在装配器本体内，下
        // 一轮驱动起点归零，视图侧无镜像可清
    }


    /// Resume 放行 Stop park 的队列（下一次发送也会放行）。
    func resumeHeldQueue() {
        guard let thread = currentThread,
              let sessionID = thread.serverSessionID,
              appState.runLedger.entries(forThreadID: thread.id)
                .contains(where: { $0.queueHeld && $0.sessionID == sessionID }),
              resumingQueues.insert(thread.id).inserted else { return }
        let threadID = thread.id
        let owner = appState.accountGeneration
        Task { @MainActor in
            defer { resumingQueues.remove(threadID) }
            guard owner == appState.accountGeneration else { return }
            let resumed = await appState.gatewaySync.resumeQueue(storedSessionID: sessionID)
            guard owner == appState.accountGeneration, thread.serverSessionID == sessionID else { return }
            guard resumed else {
                if currentThreadID == threadID { showNotice(L10n.string("未能继续队列，请稍后重试"), tier: .brief) }
                return
            }
            appState.runLedger.releaseQueue(threadID: threadID, sessionID: sessionID)
            if currentThreadID == threadID { engine.kickConsumer() }
        }
    }

    func respondActiveRunApproval(runID: String, prompt: RunApprovalPrompt, choice: String) {
        guard let entry = visibleRunEntry, entry.runID == runID, activeRunApproval == prompt,
              let record = appState.hubLiveToolApprovals.first(where: {
                  $0.sessionID == entry.sessionID && $0.runID == runID && $0.id == prompt.requestID
              }) else { return }
        Haptics.impact(.light)
        let owner = appState.accountGeneration
        Task {
            guard owner == appState.accountGeneration else { return }
            let outcome = await appState.submitToolApproval(record, choice: choice)
            guard owner == appState.accountGeneration, visibleRunEntry?.userEntryID == entry.userEntryID else { return }
            switch outcome {
            case .sent:
                break
            case .stillPending, .unconfirmed:
                guard activeRunApproval == prompt else { return }
                showNotice(L10n.string("审批响应尚未确认，请刷新后重试"), tier: .brief)
            case .deliveredAfterReconcile: break
            }
        }
    }

    /// Keep the question (and edited text) until Hermes confirms or withdraws it.
    func respondActiveRunClarify(
        runID: String, prompt: RunClarifyPrompt, answer: String
    ) {
        guard let entry = visibleRunEntry, entry.runID == runID,
              visibleClarify == prompt, !entry.stopRequested else { return }
        let owner = appState.accountGeneration
        let ledger = appState.runLedger
        let key = entry.userEntryID
        guard ledger.beginClarifySubmission(key) else { return }
        Task { @MainActor in
            defer { ledger.endClarifySubmission(key) }
            @MainActor func isCurrent() -> Bool {
                guard owner == appState.accountGeneration, ledger === appState.runLedger else { return false }
                return ledger.entries.contains {
                    $0.userEntryID == key && $0.runID == runID && $0.sessionID == entry.sessionID
                        && !$0.stopRequested && $0.pendingClarify == prompt
                }
            }
            guard isCurrent() else { return }
            appState.startGatewaySyncIfNeeded()
            let ready = await appState.gatewaySync.waitReady(seconds: 5)
            guard isCurrent() else { return }
            let outcome: GatewaySyncClient.RPCOutcome = ready ? await appState.gatewaySync.clarifyOutcome(
                storedSessionID: entry.sessionID,
                generation: prompt.executionGeneration ?? entry.executionGeneration,
                promptID: prompt.requestID, answer: answer, serverRequestID: prompt.serverRequestID,
                isCurrent: isCurrent) : .unknown
            guard isCurrent() else { return }
            switch outcome {
            case .result(let receipt):
                let expired = receipt["status"] as? String == "expired"
                ledger.clearClarify(runID: runID, requestID: expired ? nil : prompt.requestID,
                                    sessionID: entry.sessionID, serverRequestID: prompt.serverRequestID)
                if let frame = prompt.serverRequestID, let remaining = receipt["remaining"] as? [String] {
                    for question in entry.remainingClarifications where question.serverRequestID == frame
                        && !remaining.contains(question.requestID) {
                        ledger.clearClarify(runID: runID, requestID: question.requestID,
                                            sessionID: entry.sessionID, serverRequestID: frame)
                    }
                }
            case .refused(let error) where ["not_found", "session_not_found", "stale_generation"].contains(error.code):
                ledger.clearClarify(runID: runID, requestID: prompt.requestID,
                                    sessionID: entry.sessionID, serverRequestID: prompt.serverRequestID)
            case .refused, .unknown:
                if ready { _ = await appState.gatewaySync.refreshSnapshot(storedSessionID: entry.sessionID) }
                guard isCurrent(), visibleRunEntry?.userEntryID == key else { return }
                showNotice(L10n.string("答复尚未确认，请重试"), tier: .brief)
            }
        }
    }

    /// 分支克隆：Dashboard cookie import（不走网关 POST …/fork）
    func forkCurrentSession() {
        guard !appState.isDemo,
              let sessionID = currentThread?.serverSessionID,
              appState.config != nil else { return }
        Haptics.selection()
        Task {
            do {
                let forked = try await HermesSessionProvisioner.forkSession(
                    appState: appState,
                    sourceID: sessionID,
                    title: nil
                )
                appState.router.pendingChatSessionID = forked.id
                showNotice(L10n.string("已创建分支会话"), tier: .brief)
            } catch {
                ChatDiagTrace.record("fork_session_failed: \(error.localizedDescription)")
                showNotice(
                    (error as? HermesError)?.userMessage
                        ?? L10n.string("分支会话创建失败"),
                    tier: .brief
                )
            }
        }
    }

    /// 进线程/回前台时恢复未落定 run（杀进程/切后台/
    /// 预算耗尽遗留）：半截呈现回填＋对账落定。无账
    /// 本或驱动在途即返回
    /// 切离正在生成的会话时，把该会话交接给 AppState 后台完成哨兵：
    /// 服务端完成后自动停转圈并点亮侧边栏 + 抽屉按钮蓝点，绝不永久转圈。
    func handoffActiveRunToBackground(previousThreadID: UUID) {
        if let ledgerEntry = appState.runLedger.entry(forThreadID: previousThreadID) {
            appState.watchBackgroundThreadRun(
                threadID: previousThreadID,
                runID: ledgerEntry.runID,
                sessionID: ledgerEntry.sessionID
            )
        } else {
            appState.clearThreadRunning(previousThreadID)
        }
    }


    /// 引擎 Host 绑定（内核2期）：呈现叶子操作注入
    /// 引擎；调度状态与裁决全在引擎，本页不持有。
    /// 线程名单变化/切线程时重绑，host 读到的
    /// threads 快照恒新
    func bindChatEngine() {
        engine.bind(host: ChatEngine.Host(
            currentThread: { [self] in currentThread },
            threadByID: { [self] id in
                threadByLocalID(id)
            },
            isOutboxEntry: { [self] entry in isOutboxEntry(entry) },
            rebuiltJob: { [self] thread, entry in
                rebuiltSubmitJob(thread: thread, entry: entry)
            },
            performSubmission: { [self] job in
                await performSubmission(job: job)
            },
            surfaceOrphans: { [self] thread in
                await surfaceSendingOrphans(in: thread)
            },
            drive: { [self] thread, entry in
                await driveAcceptedTurn(thread: thread, entry: entry)
            },
            drainHousekeeping: { [self] in
                if let thread = currentThread {
                    outboxHousekeeping(in: thread)
                }
            },
            showNotice: { [self] text in
                showNotice(text, tier: .brief)
            },
            withdrawQueuedInput: { [self] entry in
                withdrawAcceptedEntry(entry)
            },
            capturePartial: { [self] in
                // 半截取真直播数据（先生亲审④）：部件
                // 数组是正文真值，旧变量整删后只此一源
                (content: liveTurnStore.mergedFullText
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                 ownerID: activeRunUserEntryID
                    .flatMap(UUID.init(uuidString:)))
            },
            persistStoppedPartial: { [self] threadID, content, ownerID in
                persistStoppedPartial(
                    threadID: threadID, content: content, ownerID: ownerID)
            },
            finishPresentation: { [self] failed, cancelled in
                finishRunPresentation(failed: failed, cancelled: cancelled)
            },
            handoffToBackground: { [self] threadID, entryID, previous in
                if let entryID, let thread = threadByLocalID(threadID) {
                    saveRunCheckpoint(thread: thread, entryID: entryID, store: previous)
                }
                handoffActiveRunToBackground(previousThreadID: threadID)
            },
            clearActivePresentation: { [self] in
                appState.liveActivityPhrase = nil
            },
            markStopRequested: { [self] in
                runMachine.apply(.stopRequested)
            }
        ))
    }

    /// 停止确认后半截原位保留：本轮 partial 落盘行
    /// 在场则晋升正式行（轮身份不变）；无 partial
    /// 行且同轮同文未落盘才补插捕获的直播半截。
    /// 消费环已落定同文时不重复插
    func persistStoppedPartial(
        threadID: UUID, content: String, ownerID: UUID?
    ) {
        guard let thread = threads.first(where: { $0.id == threadID })
            ?? (currentThread?.id == threadID ? currentThread : nil)
        else { return }
        let partials = thread.entries.filter {
            livePartialEntryIDs.contains($0.id)
                && (ownerID == nil || $0.turnOwnerID == ownerID)
        }
        if !partials.isEmpty {
            // 停止半截晋升走保全单点（含工具/文件半截
            // 与纯思考载体，轮身份不变）
            if let ownerID {
                TurnProcessPreservation.promotePartials(
                    in: thread, ownerID: ownerID.uuidString
                )
            } else {
                for row in partials {
                    if row.turnPartRole == "partialAnswer" {
                        row.turnPartRole = "answer"
                    } else if row.turnPartRole == "partialText" {
                        row.turnPartRole = "narration"
                    }
                }
            }
            livePartialEntryIDs = []
            try? modelContext.save()
        } else if !content.isEmpty,
                  !thread.entries.contains(where: {
                      $0.role == "assistant"
                          && $0.turnOwnerID == ownerID
                          && $0.content.trimmingCharacters(
                              in: .whitespacesAndNewlines) == content
                  }) {
            let stopped = ChatEntry(
                role: "assistant", content: content, thread: thread)
            stopped.turnOwnerID = ownerID
            stopped.turnPartRole = "answer"
            modelContext.insert(stopped)
            try? modelContext.save()
        }
    }

}


/// 帧对齐出字心跳：CADisplayLink 30Hz 档，主线程回调
@MainActor
final class StreamPublishDisplayLink: NSObject {
    private var link: CADisplayLink?
    private let onTick: @MainActor () -> Bool

    init(onTick: @escaping @MainActor () -> Bool) {
        self.onTick = onTick
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(fire))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: 30, maximum: 30, preferred: 30
        )
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func requestFrame() { link?.isPaused = false }

    @objc private func fire() {
        if !onTick() { link?.isPaused = true }
    }

    func invalidate() {
        link?.invalidate()
        link = nil
    }
}
