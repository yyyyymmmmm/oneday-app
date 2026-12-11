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

extension ChatView {
    // MARK: - 发件箱（台账 154／G-04，DESIGN §336）

    /// 发件箱成员判定（单点）：本条用户消息还没落
    /// 定在服务端——失败（sendFailed）、待发（de-
    /// liveryState=pending）、准备段瞬态被进程中断
    /// （queued/uploading/linking 落盘后无人接管）、
    /// 提交段孤儿（sending 但 run 账本无此轮且泵未
    /// 在提交本条）。呈现（动作面项集）、手动入口
    /// （重发/编辑/撤回）与提交泵共用本判定，不许
    /// 各写一份
    func isOutboxEntry(_ entry: ChatEntry) -> Bool {
        guard entry.role == "user", !entry.isSystemAnchored,
              entry.toolCardData == nil else { return false }
        if entry.sendFailed || entry.isPendingSend {
            return true
        }
        guard let state = entry.sendState else { return false }
        switch state {
        case .queued, .uploading, .linking, .failed:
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
        guard isOutboxEntry(entry) else { return false }
        let record = appState.outboxRetry.record(for: entry.id)
        guard record?.manualOnly != true else { return false }
        switch entry.sendState {
        case .queued, .uploading, .linking, .failed:
            return true
        case .sending, .accepted, .delivered, .none:
            return false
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
    func forceRetryOutboxEntry(_ entry: ChatEntry) {
        Haptics.selection()
        let entryID = entry.id
        appState.runLedger.remove(userEntryID: entryID)
        pumpInFlightEntryIDs.remove(entryID)
        submitJobs[entryID] = nil
        appState.outboxRetry.clear(entryID: entryID)
        entry.sendFailed = false
        // 手点重发与 resendFailedEntry 同口径：清掉旧的全局横幅、重开
        // 发送帧——否则 5xx 旧横幅会盖在新一轮上，用户分不清新旧；
        // 帧计时不清零会把上一轮的耗时带进新一轮。
        errorMessage = nil
        sendFrameStartedAt = Date()
        sendFrameRestickLogged = false
        entry.markPendingSend(in: modelContext)
        try? modelContext.save()

        Task { @MainActor in
            guard await appState.ensureGatewayKeyReadyForSend() != nil else {
                showNotice(PasswordAuthority.sendBlockedNotice(
                    hasSavedPassword: appState.hasSavedPassword
                ))
                appState.router.pendingSettingsRoute = .serverDetail
                appState.router.settingsSheetRequested = true
                return
            }
            guard let thread = entry.thread ?? currentThread else {
                showNotice("找不到会话，无法重发。")
                return
            }
            let parts = resendJobParts(thread: thread, entry: entry)
            launchTurn(
                thread: thread, userEntry: entry,
                text: entry.content,
                filePayloads: resendFilePayloads(entryID: entryID),
                presetFilePaths: entry.remoteFilePaths,
                seedSnapshot: parts.seedSnapshot,
                context: [parts.outgoing]
            )
            kickSubmitPump(thread: thread)
        }
    }

    /// 撤回未发送条目：纯本地删除。大厂口径——点「取消」必须删掉。
    func withdrawUnsentEntry(_ entry: ChatEntry) {
        forceCancelOutboxEntry(entry)
    }

    /// 用户点「取消」：强制清账本/泵态并删除本地条目，禁止静默失败。
    func forceCancelOutboxEntry(_ entry: ChatEntry, announce: Bool = true) {
        if announce { Haptics.selection() }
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
        try? stagedSendStore.remove(entryID: entryID)
        appState.outboxRetry.clear(entryID: entryID)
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
            kickSubmitPump(thread: thread)
        }
        if announce { showNotice("已取消发送", action: .undo) }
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
        guard !pumpInFlightEntryIDs.contains(entry.id)
        else {
            showNotice("这条正在发送中，稍等一下再编辑。")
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
            showNotice("输入框里还有没发完的内容，先发掉或清空，再来编辑这条。")
            return
        }
        let text = entry.content
        let imageDatas = entry.allImageDatas
        let filePayloads = resendFilePayloads(
            entryID: entry.id
        )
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
        target.applyUnsentEdit(
            content: text, imageDatas: imageDatas,
            quote: quote, sourceQuote: combinedSourceQuote,
            in: modelContext
        )
        if filesRepresented {
            rememberOutgoingFiles(filePayloads, for: target.id)
            failedFilePayloads[target.id] = nil
            pendingResendAttachments[target.id] = nil
            try? stagedSendStore.remove(entryID: target.id)
            if !filePayloads.isEmpty {
                // 2026-12-02 卡顿卡死批：旧口径在此同
                // 步 stage——附件全量写盘在主线程直跑，
                // 大文件即一帧帧卡住编辑发送。改走
                // stageDetached（§410 即发即走口）：后
                // 续重发链读暂存一律过在飞闸（已改带
                // 截止等待），读到的必是落定结果，语
                // 义不变、写盘离主线程
                stagedSendStore.stageDetached(
                    entryID: target.id,
                    payloads: filePayloads.map {
                        StagedSendPayload(
                            name: $0.name, data: $0.data
                        )
                    }
                )
            }
            target.remoteFilePathsData = nil
            try? modelContext.save()
        }
        // 发送失败机制包（语义 1 清账点③）：编辑重
        // 投＝用户显式新尝试——重试记账在此清零（预
        // 算由用户意志重置）；手点原样重发不清（见
        // resendFailedEntry 注）
        appState.outboxRetry.clear(entryID: target.id)
        composerStore.sendFlight.launch(entry: target, reduceMotion: reduceMotion)
        resumeOutboxEntry(target)
    }

    // MARK: - §451 发送机制换代（提交泵＋消费环）

    /// 重发口组装（resendFailedEntry/resendPending/
    /// 只传值类型到后台；大图编码不占发送、键盘和滚动共用的主线程。
    @concurrent
    static func attachOutgoingImages(_ images: [Data], to tail: ChatMessage) async throws -> ChatMessage {
        var urls: [String] = []
        for image in images {
            try Task.checkCancellation()
            urls.append("data:image/jpeg;base64,\(image.base64EncodedString())")
        }
        return ChatMessage(role: tail.role, text: tail.content, imageDataURLs: urls)
    }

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
            filePayloads: resendFilePayloads(entryID: entry.id),
            presetFilePaths: entry.remoteFilePaths,
            seedSnapshot: parts.seedSnapshot,
            context: [parts.outgoing],
            frameStartedAt: nil,
            busyMode: BusyModeStore.entryMode(entry.id)
                ?? BusyInputMode.default
        )
    }

    /// 提交泵踢动口：同线程单泵防重入（泵内串行
    /// POST，跨线程各跑各的泵）
    func kickSubmitPump(thread: ChatThread) {
        guard !appState.isDemo else { return }
        let threadID = thread.id
        guard !submitPumpThreads.contains(threadID)
        else { return }
        submitPumpThreads.insert(threadID)
        submitPumpTasks[threadID] = Task {
            await runSubmitPump(thread: thread)
            submitPumpThreads.remove(threadID)
            submitPumpTasks[threadID] = nil
        }
    }

    /// §451 提交泵（App-1；323 改钉死头跳过）：逐条按
    /// SubmissionLane 车道判定取下一条提交，受理即走
    /// （不等落定，消费环另接）；退避中的未受理失败
    /// 仍等到点（有钟，到点自动续）；钉死类失败头
    /// （manualOnly，无钟）不再堵泵——刚失败落钉死即续跑
    /// 车道、跳过它提交后条，该条保留重发/取消；离线
    /// 折回待发巷同停泵（网络恢复等触发再跑）
    func runSubmitPump(thread: ChatThread) async {
        guard appState.config != nil else { return }
        // 缺钥先换票；仍无钥才退出——禁止「本地时钟永久卡住、服务器零发送」
        var key = (appState.apiKey ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            key = await appState.refreshGatewayAPIKeySilentlyIfPossible() ?? ""
        }
        guard !key.isEmpty else { return }
        while !Task.isCancelled {
            surfaceSendingOrphans(in: thread)
            let ledgerIDs = Set(
                appState.runLedger.entries(
                    forThreadID: thread.id
                ).map(\.userEntryID)
            )
            var laneEntries: [SubmissionLane.Entry] = []
            var byID: [UUID: ChatEntry] = [:]
            // 本趟见到的最早退避到期点：泵退出时排唤
            // 醒钟（语义 4——闸与钟同源，B3 关账）
            var earliestBackoff: Date?
            for entry in thread.sortedEntries
            where isOutboxEntry(entry)
                || ledgerIDs.contains(entry.id.uuidString) {
                byID[entry.id] = entry
                let record = appState.outboxRetry.record(
                    for: entry.id
                )
                let policy = OutboxAutoRetryPolicy.decision(
                    state: entry.sendState, record: record,
                    now: Date()
                )
                if case .backoff(let until) = policy {
                    earliestBackoff = min(
                        earliestBackoff ?? until, until
                    )
                }
                let hasLedger = ledgerIDs.contains(
                    entry.id.uuidString
                )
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
                        && entry.sendState != .sending
                        && entry.sendState != .accepted
                        && (submitJobs[entry.id] != nil
                            || policy == .autoNow)
                ))
            }
            switch SubmissionLane.decision(
                entries: laneEntries
            ) {
            case .submit(let entryID):
                guard let entry = byID[entryID] else { return }
                // 忙时排队扣留：本条模式=排队且同线程
                // 有未落定轮次时不提交——条目留待发态
                // 原位可编辑/撤回，轮终由落定踢泵自动
                // 发（driveAcceptedTurn 收尾）＋5 秒唤
                // 醒钟兜底（App 级落定不经本页时）
                let holdMode = submitJobs[entryID]?.busyMode
                    ?? BusyModeStore.entryMode(entryID)
                    ?? BusyInputMode.default
                if holdMode == .queue,
                   appState.runLedger.entries(
                       forThreadID: thread.id
                   ).contains(where: {
                       $0.userEntryID != entryID.uuidString
                   }) {
                    armOutboxWake(
                        Date().addingTimeInterval(5),
                        threadID: thread.id
                    )
                    return
                }
                let registeredJob = submitJobs[entryID]
                let job = registeredJob
                    ?? rebuiltSubmitJob(
                        thread: thread, entry: entry
                    )
                submitJobs[entryID] = nil
                // 派发前状态快照：记账只认「已失败条目
                // 的再投」——首投（待发条目进程重启后
                // 被泵重建工单派发）不是重试、不记账
                // （ChatFailKeepPinTests 存储面钉）
                let wasFailed = entry.sendState == .failed
                let outcome = await performSubmission(job: job)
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
                        appState.outboxRetry.noteAutoAttempt(
                            entryID: entryID, at: Date(),
                            jitterUnit: Double.random(in: 0...1)
                        )
                    case .offlineParked, .rateLimitedParked,
                         .stopped:
                        break
                    }
                }
                switch outcome {
                case .accepted:
                    // 受理不清账（语义 1）：重试账活到
                    // run 真终态——落定成功在 applySet-
                    // tledTurn 清、落定失败留账钉死。
                    // 旧口径在此整线程扫清非发件箱条目
                    // 的账，是死循环的清账入口之一
                    kickConsumer()
                case .offlineParked:
                    if registeredJob != nil {
                        presentSendFailure(kind: .offlineNotSent)
                    }
                    armOutboxWake(
                        earliestBackoff, threadID: thread.id
                    )
                    return
                case .rejected, .prepareFailed:
                    // Q-5（323）：刚失败的条目若已钉死
                    // （manualOnly，无钟），不退出泵——
                    // 续跑车道判定，跳过钉死头、提交后
                    // 条；退避中的失败仍按旧口径退出、
                    // 等唤醒钟到点
                    let failedRecord = appState.outboxRetry
                        .record(for: entryID)
                    let failedPolicy = OutboxAutoRetryPolicy
                        .decision(
                            state: entry.sendState,
                            record: failedRecord, now: Date()
                        )
                    if failedPolicy == .manualOnly {
                        continue
                    }
                    armOutboxWake(
                        earliestBackoff, threadID: thread.id
                    )
                    return
                case .rateLimitedParked,
                     .stopped:
                    armOutboxWake(
                        earliestBackoff, threadID: thread.id
                    )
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
    /// 靠下一次偶然触发（B3）
    func armOutboxWake(
        _ earliestBackoff: Date?, threadID: UUID
    ) {
        guard let earliestBackoff else { return }
        scheduleOutboxWake(at: earliestBackoff, threadID: threadID)
    }

    /// 唤醒调度器：只留最早一记（已有更早的到期点
    /// 在排时不覆盖）；到期先踢本线程提交泵、在看
    /// 线程同走 drain 记账卫生。回前台/网络恢复仍
    /// 是触发源（drain），本钟只补退避/等待门到期
    /// 这一类「时间到了」的事件
    func scheduleOutboxWake(
        at date: Date, threadID: UUID
    ) {
        if let scheduled = outboxWakeAt, scheduled <= date {
            return
        }
        outboxWakeTask?.cancel()
        outboxWakeAt = date
        outboxWakeTask = Task { @MainActor in
            let delay = date.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled else { return }
            outboxWakeAt = nil
            guard let thread = threads.first(
                where: { $0.id == threadID }
            ) else { return }
            kickSubmitPump(thread: thread)
            if thread.id == currentThreadID {
                drainOutboxIfNeeded()
            }
        }
    }

    /// 先上传附件并记录服务器回执，再提交对话。
    func performSubmission(
        job: SubmitJob
    ) async -> SubmissionOutcome {
        let thread = job.thread
        let userEntry = job.userEntry
        pumpInFlightEntryIDs.insert(userEntry.id)
        defer { pumpInFlightEntryIDs.remove(userEntry.id) }
        var fileServerPaths: [String] = job.presetFilePaths
        if fileServerPaths.isEmpty, !job.filePayloads.isEmpty {
            rememberOutgoingFiles(job.filePayloads, for: userEntry.id)
            userEntry.markSendState(.uploading, in: modelContext)
            do {
                fileServerPaths = try await uploadPendingFiles(
                    userEntry.id, job.filePayloads
                )
            } catch let failure as FileUploadFailure {
                guard pumpInFlightEntryIDs.contains(userEntry.id) else { return .stopped }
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
                        head: "文件「\(failure.fileName)」没能上传，这条还没发出去：",
                        reason: failure.reason,
                        tail: "处理后点这条消息旁的感叹号重新发送。"
                    )
                )
                Haptics.error()
                return .prepareFailed
            } catch is CancellationError {
                return .stopped
            } catch {
                guard pumpInFlightEntryIDs.contains(userEntry.id) else { return .stopped }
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
            guard !Task.isCancelled, pumpInFlightEntryIDs.contains(userEntry.id) else { return .stopped }
            userEntry.markSendState(.linking, in: modelContext, save: false)
            if !fileServerPaths.isEmpty {
                userEntry.remoteFilePathsData =
                    try? JSONEncoder().encode(fileServerPaths)
                do {
                    try modelContext.save()
                    try? stagedSendStore.remove(entryID: userEntry.id)
                } catch {
                    // Keep the staged original available for recovery if the receipt cannot be saved.
                }
                failedFilePayloads[userEntry.id] = nil
                outgoingFileUploads[userEntry.id] = nil
                for (path, payload) in zip(
                    fileServerPaths, job.filePayloads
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
            var context = job.context
            let images = userEntry.allImageDatas
            if !images.isEmpty, let tail = context.last, tail.role == "user" {
                context[context.count - 1] = try await Self.attachOutgoingImages(images, to: tail)
            }
            try Task.checkCancellation()
            shape = try await prepareSendShapeWithRetry(
                thread: thread, fullContext: context,
                seedEntries: job.seedSnapshot
            )
        } catch is CancellationError {
            return .stopped
        } catch {
            if Task.isCancelled { return .stopped }
            if let hermesError = error as? HermesError {
                let kind = SendFailureKind.classify(submit: hermesError)
                if kind == .offlineNotSent {
                    userEntry.markPendingSend(in: modelContext)
                    return .offlineParked
                }
                markTurnFailed(
                    entry: userEntry, failureKind: kind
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
                    head: "会话链接失败，这条还没发出去：",
                    reason: "服务端会话建立失败",
                    tail: "链接恢复后，点这条消息旁的感叹号重新发送。"
                )
            )
            Haptics.error()
            return .prepareFailed
        }
        if Task.isCancelled { return .stopped }
        // §135 D 案打点：落盘→链接一段（起点归工单
        // 自带——泵内后条不许借前条的起点串账）
        if let started = job.frameStartedAt {
            ChatDiagTrace.record(
                "发送打点 落盘→链接 "
                    + "\(Int(Date().timeIntervalSince(started) * 1000))ms"
            )
        }
        let tail = FileSendAssembly.appendingFileRefs(
            to: shape.messages.last
                ?? ChatMessage(role: "user", content: job.text),
            serverPaths: fileServerPaths
        )
        userEntry.markSendState(.sending, in: modelContext)
        return await performSubmit(
            thread: thread, tail: tail,
            sessionID: shape.sessionID, userEntry: userEntry,
            instructions: job.instructions,
            busyMode: job.busyMode
        )
    }

    /// §451 POST 提交段：账本先落（runID 后补）、得
    /// 202 即受理——照 driveRun 提交段同口径：瞬态
    /// 有界重试（同 key 重演回原 run）、结果未知归
    /// 对账（账本留席交消费环）、明确拒绝定失败、
    /// 离线折回待发巷。154 幂等键与 driveRun 同铸
    /// 法（ensureIdempotencyKey：条目既有键恒沿用、
    /// 缺时铸造落盘），同条重投恒同 key、不双跑
    func performSubmit(
        thread: ChatThread, tail: ChatMessage,
        sessionID: String?, userEntry: ChatEntry,
        instructions: String?,
        busyMode: BusyInputMode
    ) async -> SubmissionOutcome {
        guard appState.config != nil else {
            markTurnFailed(
                entry: userEntry, failureKind: .authRejected
            )
            presentSendFailure(kind: .authRejected)
            return .rejected
        }
        let owner = appState.accountGeneration
        let protection = await TokenBudgetPolicy.check(appState)
        guard !Task.isCancelled, owner == appState.accountGeneration else { return .stopped }
        if let protection {
            markTurnFailed(entry: userEntry, failureKind: .prepareFailed)
            if currentThreadID == thread.id { budgetNotice = protection }
            return .prepareFailed
        }
        // 发送前再确认对话钥（与服务器页同一把）；失败立刻明示，不装成「登录失效」
        guard await appState.ensureGatewayKeyReadyForSend() != nil else {
            markTurnFailed(
                entry: userEntry, failureKind: .authRejected
            )
            presentSendFailure(kind: .authRejected)
            return .rejected
        }
        let input: RunInput = tail.parts == nil
            ? .text(tail.content) : .message(tail)
        let choice = appState.sessionModelChoice(
            serverSessionID: sessionID, threadID: thread.id
        )
        // 模型名为空时服务端常直接 500，先挡住
        let modelName = choice.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if modelName.isEmpty {
            markTurnFailed(entry: userEntry, failureKind: .prepareFailed)
            presentSendFailure(
                kind: .prepareFailed,
                message: "还没选好模型，这条没发出去。请在顶部选一个模型后再发。"
            )
            return .prepareFailed
        }
        let idempotencyKey = ensureIdempotencyKey(
            for: userEntry
        )
        appState.runLedger.upsert(RunLedgerEntry(
            threadID: thread.id.uuidString,
            sessionID: sessionID ?? "",
            runID: nil,
            idempotencyKey: idempotencyKey,
            userEntryID: userEntry.id.uuidString,
            userText: tail.content,
            instructions: instructions,
            submittedAt: Date()
        ))
        // 忙时三选能力门：capabilities 无 busy_modes
        // 广告（旧服务端/现行服）不带字段、回旧排队
        // 行为；排队模式的客户端扣留不依赖服务端
        let caps = await appState
            .refreshCapabilitiesRegistryIfNeeded()
        let serverBusy = caps?.supportsBusyMode == true
        let wireMode: BusyInputMode? = serverBusy
            ? busyMode : nil
        if var admission = appState.runLedger.entry(forUserEntryID: userEntry.id) {
            admission.wireBusyMode = wireMode
            appState.runLedger.upsert(admission)
        }
        var attempt = 0
        var unknownAttempts = 0
        var gateWaits = 0
        while true {
            attempt += 1
            do {
                let response = try await appState.performGateway { client, config, apiKey in
                    try await client.submitRun(
                        config: config, apiKey: apiKey,
                        sessionID: sessionID ?? "",
                        input: input, model: modelName,
                        provider: choice.providerField,
                        idempotencyKey: idempotencyKey,
                        instructions: instructions,
                        busyMode: wireMode
                    )
                }
                // 转向已被当前轮接受：本条不建自己的
                // run——摘账本（不进消费环驱动旧轮第
                // 二遍）、气泡挂已注入徽标，旧轮继续
                // 跑并在下一工具步吸收
                if response.isSteerAccepted {
                    userEntry.steerTargetRunID = response.targetRunID ?? response.runID
                    if let parent = appState.runLedger.entries(forThreadID: thread.id).first(where: {
                        $0.runID == response.runID && $0.userEntryID != userEntry.id.uuidString
                    }) {
                        userEntry.turnOwnerID = UUID(uuidString: parent.userEntryID)
                    }
                    appState.runLedger.remove(
                        userEntryID: userEntry.id
                    )
                    BusyModeStore.setBadge(
                        .steered, for: userEntry.id
                    )
                    // A steer has no run of its own to settle this message later.
                    userEntry.markSendState(.delivered, in: modelContext)
                    appState.outboxRetry.clear(entryID: userEntry.id)
                    showNotice(
                        L10n.string("当前任务已接收插话"),
                        tier: .brief
                    )
                    return .accepted
                }
                appState.runLedger.upsert(RunLedgerEntry(
                    threadID: thread.id.uuidString,
                    sessionID: sessionID ?? "",
                    runID: response.runID,
                    idempotencyKey: idempotencyKey,
                    userEntryID: userEntry.id.uuidString,
                    userText: tail.content,
                    instructions: instructions,
                    submittedAt: Date()
                ))
                // 降级/打断/旧服务端明示：不假装转向成
                // 功，徽标＋提示同点落
                if response.degradedFrom != nil {
                    BusyModeStore.setBadge(
                        .degradedQueue, for: userEntry.id
                    )
                    showNotice(
                        L10n.string("已降级排队，轮终自动发送"),
                        tier: .brief
                    )
                } else if busyMode == .interrupt,
                          !response.interruptedRunIDs.isEmpty {
                    BusyModeStore.setBadge(
                        .interrupted, for: userEntry.id
                    )
                    showNotice(
                        L10n.string("已打断上一轮"),
                        tier: .brief
                    )
                } else if !serverBusy, response.busyMode == nil, busyMode != .queue,
                          appState.runLedger.entries(
                              forThreadID: thread.id
                          ).count > 1 {
                    BusyModeStore.setBadge(
                        .degradedQueue, for: userEntry.id
                    )
                    showNotice(
                        L10n.string(
                            "服务器不支持忙时模式，已按排队发送"
                        ),
                        tier: .brief
                    )
                }
                markAcceptedEntryAccepted(
                    thread: thread,
                    userEntryID: userEntry.id.uuidString
                )
                clearPendingDeliveryMark(entry: userEntry)
                return .accepted
            } catch let submitError {
                if Task.isCancelled {
                    markLedgerStopRequested(
                        userEntryID: userEntry.id
                    )
                    return .stopped
                }
                // 限流等待门（语义 3）：服务端明示等
                // 多久就等多久——不落失败、不计账；门
                // 内等满两轮仍被限，折回待发停泊＋排
                // 唤醒钟，到点自动续（仍不是失败）
                if let hermesError = submitError as? HermesError,
                   case .rateLimited(let retryAfter) = hermesError {
                    if gateWaits < 2 {
                        gateWaits += 1
                        try? await Task.sleep(
                            for: .seconds(min(retryAfter ?? 1, 30))
                        )
                        if Task.isCancelled {
                            markLedgerStopRequested(
                                userEntryID: userEntry.id
                            )
                            return .stopped
                        }
                        continue
                    }
                    appState.runLedger.remove(
                        userEntryID: userEntry.id
                    )
                    userEntry.markPendingSend(
                        in: modelContext
                    )
                    scheduleOutboxWake(
                        at: Date().addingTimeInterval(
                            min(retryAfter ?? 1, 300)
                        ),
                        threadID: thread.id
                    )
                    return .rateLimitedParked
                }
                // A later drain refusal cannot settle an earlier lost receipt.
                if attempt > 1, case .serverError(_, 503, "gateway_draining") = submitError as? HermesError {
                    clearPendingDeliveryMark(entry: userEntry)
                    return .accepted
                }
                switch RunSubmitRetry.classify(submitError) {
                case .notSentOffline:
                    appState.runLedger.remove(
                        userEntryID: userEntry.id
                    )
                    userEntry.markPendingSend(
                        in: modelContext
                    )
                    return .offlineParked
                case .transient:
                    if attempt
                        <= RunSubmitRetry.maxTransientRetries {
                        // 间隔走 RetryBackoff 同源退避＋
                        // 全抖动（P1-1）：旧固定 1.2s 无抖
                        // 动，多条同拍重撞
                        try? await Task.sleep(
                            for: .seconds(RetryBackoff.delay(
                                afterFailure: attempt,
                                jitterUnit: Double.random(
                                    in: 0...1
                                )
                            ))
                        )
                        if Task.isCancelled {
                            markLedgerStopRequested(
                                userEntryID: userEntry.id
                            )
                            return .stopped
                        }
                        continue
                    }
                    // 瞬态耗尽：结果未知——账本留席、待
                    // 发标记清，消费环对账同 key 重演取
                    // 回（不定性为错误、不双跑）
                    clearPendingDeliveryMark(entry: userEntry)
                    return .accepted
                case .unknown:
                    // 结果未知（P1-1＋2026-12-02 审计
                    // 补洞）：成因判不出与回执不明（解
                    // 码失败/5xx，run 可能已建成）同
                    // 走此支——只许再试 1 次，耗尽同走
                    // 结果未知交对账。旧口径非 Hermes-
                    // Error 一律判瞬态全额重试，把未知
                    // 错误当网络抖动；回执不明两形旧
                    // 口径直落 .rejected 摘账标失败
                    unknownAttempts += 1
                    if unknownAttempts
                        <= RunSubmitRetry.maxUnknownRetries {
                        try? await Task.sleep(
                            for: .seconds(RetryBackoff.delay(
                                afterFailure: unknownAttempts,
                                jitterUnit: Double.random(
                                    in: 0...1
                                )
                            ))
                        )
                        if Task.isCancelled {
                            markLedgerStopRequested(
                                userEntryID: userEntry.id
                            )
                            return .stopped
                        }
                        continue
                    }
                    clearPendingDeliveryMark(entry: userEntry)
                    return .accepted
                case .rejected:
                    appState.runLedger.remove(
                        userEntryID: userEntry.id
                    )
                    let hermesError =
                        (submitError as? HermesError)
                        ?? .unreachable(
                            submitError.localizedDescription
                        )
                    if hermesError.isSessionNotFound {
                        // 会话已在服务端消失（§223）：按
                        // 凭据面收口呈现，成因记 auth
                        markTurnFailed(
                            entry: userEntry,
                            failureKind: .authRejected
                        )
                        presentSendFailure(kind: .authRejected)
                    } else {
                        // 成因落账＋分类呈现（语义 3/5）：
                        // 旧口径落 .failed 时成因只剩一句
                        // 兜底文案，政策无从分档
                        let kind = SendFailureKind.classify(
                            submit: hermesError
                        )
                        markTurnFailed(
                            entry: userEntry, failureKind: kind
                        )
                        presentSendFailure(
                            kind: kind,
                            detail: hermesError.diagnosticDetail
                        )
                    }
                    return .rejected
                }
            }
        }
    }

    /// 154 幂等键铸法（与 driveRun 同口径单源）：条
    /// 目 clientMessageID 在席恒沿用，缺时铸造并落
    /// 盘——首投/自动重试/手点重发/中段原位重发跨
    /// 链恒同 key
    func ensureIdempotencyKey(
        for userEntry: ChatEntry
    ) -> String {
        if let existing = userEntry.clientMessageID {
            return existing
        }
        let minted = UUID().uuidString
        userEntry.clientMessageID = minted
        try? modelContext.save()
        return minted
    }

    /// 受理同点清待发标记（driveRun 旧口径：非失败
    /// 出口 deliveryState 清零，条目出待发巷）
    func clearPendingDeliveryMark(
        entry: ChatEntry
    ) {
        if entry.deliveryState != nil {
            entry.deliveryState = nil
            try? modelContext.save()
        }
    }

    /// 提交窗内停止：账本本条记停止意图，消费环接
    /// 管后对账先行真停止（driveRun 旧口径同）
    func markLedgerStopRequested(
        userEntryID: UUID
    ) {
        guard var ledgerEntry = appState.runLedger.entry(
            forUserEntryID: userEntryID
        ) else { return }
        ledgerEntry.stopRequested = true
        appState.runLedger.upsert(ledgerEntry)
    }

    /// 消费环踢动口：单例防重入
    func kickConsumer() {
        guard !appState.isDemo else { return }
        if isDrivingRun, activeRunThreadID == currentThreadID { return }
        // 若上一条被卡住的消费任务属于「其他会话」，立即让出前台消费槽位给当前会话/旁聊
        // （旧会话的 run 仍安全保存在服务端与 runLedger，切回时自动续接对账，绝不互相卡死）
        if consumeTask != nil {
            if let activeID = activeRunThreadID, let curID = currentThread?.id, activeID != curID {
                consumeTask?.cancel()
                consumeTask = nil
                isDrivingRun = false
                activeRunUserEntryID = nil
                activeRunThreadID = nil
                streamingText = nil
                handoffActiveRunToBackground(previousThreadID: activeID)
                // 切走时清掉旧会话审批/澄清，避免挡住新会话发送
                activeRunClarify = nil
                appState.liveActivityPhrase = nil
            } else {
                return
            }
        }
        consumeTask = Task {
            await runConsumerLoop()
            if !Task.isCancelled { consumeTask = nil }
        }
    }

    /// §451 消费环（App-3）：当前线程已受理未落定
    /// 轮次按提交序逐轮驱动——一轮落定才接下一轮
    /// （有序部件/轮次状态机单轮假设不动）。
    /// 驱动后本条仍在账（对账预算耗尽未落定）即停
    /// 环：留待回前台/进线程的 resumeRunIfNeeded
    /// 续，不许空转重试
    func runConsumerLoop() async {
        while !Task.isCancelled {
            guard scenePhase == .active,
                  let thread = currentThread,
                  let head = appState.runLedger.entries(
                      forThreadID: thread.id
                  ).first
            else { return }
            await driveAcceptedTurn(
                thread: thread, entry: head
            )
            if let uid = UUID(uuidString: head.userEntryID),
               appState.runLedger.entry(
                   forUserEntryID: uid
               ) != nil {
                return
            }
        }
    }

    /// §451 单轮驱动：已受理一轮的呈现重置＋半截回
    /// 填＋对账落定——本体即原 resumeRunIfNeeded 的
    /// 驱动段（参数化出账本条目），恢复与消费环共
    /// 用一份，不许两处分叉
    func driveAcceptedTurn(
        thread: ChatThread, entry: RunLedgerEntry
    ) async {
        // App 级对账正在数据层落定本轮：前台不接
        // 驱（双驱会同轮双落）——直接返回，消费环
        // 见账仍在即停环，落定摘账后下次触发续驱
        // 后轮（见 AppState+RunReconcile 分工注）
        guard !appState.appSettlingEntryIDs.contains(
            entry.userEntryID
        ) else { return }
        liveTurnStore = ChatLiveTurnStore()
        if entry.runID != nil {
            runMachine.apply(.submitAccepted)
            // §426（缺陷一）：runID 在上一进程生命
            // 周期已确立＝服务器早已确认收到——恢
            // 复同点补记送达，不许条目在本进程里继
            // 续挂未确认态
            markAcceptedEntryAccepted(
                thread: thread,
                userEntryID: entry.userEntryID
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
            livePartialEntryIDs = partials.map(\.id)
            // 第 93 条：半截按段回填——落盘条目按时
            // 序走查，工具卡与助理段各自归位重建事件
            // 序；时序最末一条若是助理段，它就是断线
            // 时打开着的段（重挂后的增量只许拼进它），
            // 其余助理段一律封存只读。旧形态只取最末
            // 一段正文吞回单一缓冲：多段半截的前段就
            // 此从呈现消失、且与打开段混存。旧版落盘
            // 的单条合并半截（一段到底）在此即整条作
            // 打开段，行为与旧形态一致
            let ordered = partials.sorted {
                $0.createdAt < $1.createdAt
            }
            var restored: [OrderedTurnRestoreItem] = []
            var segmentIndex = 0
            var restoredThinking = false
            for partial in ordered {
                if partial.role == "tool",
                   let card = partial.toolCard {
                    restored.append(.tool(
                        card,
                        interactive: Self
                            .isUserFacingInteractiveToolCard(card)
                    ))
                } else if partial.role == "assistant", partial.turnPartRole != "partialFile",
                          !partial.content.isEmpty {
                    if !restoredThinking,
                       let reasoning = partial.reasoning,
                       !reasoning.isEmpty {
                        restored.append(.thinking(reasoning))
                        restoredThinking = true
                    }
                    restored.append(.text(
                        segmentIndex: segmentIndex,
                        text: partial.content
                    ))
                    segmentIndex += 1
                }
            }
            liveTurnStore.restore(restored, now: Self.liveNow)
            flushStreamPublish()
            streamingText = ""
        } else {
            streamingText = ""
        }
        // §385（总表 163）：续接在跑的一轮同起实时
        // 活动，落定即收（与 driveRun 同口径）
        isDrivingRun = true
        await RunLiveActivityCenter.shared.begin(
            taskName: thread.title,
            sessionID: thread.serverSessionID
        )
        guard !Task.isCancelled, activeRunThreadID == thread.id else { return }
        appState.liveActivityPhrase = "处理中"
        // 提交泵和冷启动恢复共用此入口。无半截的已受理轮直接接收 SSE，
        // 已有半截时沿用恢复逻辑，避免把重放的前缀再写入已保存正文。
        let showLive = livePartialEntryIDs.isEmpty && entry.runID != nil && !entry.stopRequested
        let ticker = showLive ? startPublishTicker() : nil
        defer { ticker?.cancel() }
        var mutableEntry = entry
        await reconcileRun(
            thread: thread, entry: &mutableEntry,
            demoMode: false, subscribeFirst: showLive
        )
        guard !Task.isCancelled else { return }
        isDrivingRun = false
        appState.liveActivityPhrase = nil
        await RunLiveActivityCenter.shared.end()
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
        kickSubmitPump(thread: thread)
    }


    /// §451（App-6）：已受理未执行谓词——账本在
    /// 席、有 runID、且不是本线程最早未落定条（队
    /// 首可能已在服务端执行中、撤它走停止语义；非
    /// 队首必在服务端 FIFO 里排队未开轮）。消费环
    /// 恒驱动队首，谓词与驱动天然互斥
    func acceptedWithdrawAvailable(
        for entry: ChatEntry
    ) -> Bool {
        guard entry.role == "user",
              let thread = entry.thread,
              let ledgerEntry = appState.runLedger.entry(
                  forUserEntryID: entry.id
              ),
              ledgerEntry.runID != nil,
              let head = appState.runLedger.entries(
                  forThreadID: thread.id
              ).first,
              head.userEntryID != entry.id.uuidString
        else { return false }
        return true
    }

    /// §451（App-6）撤回已受理未执行条目：服务端
    /// stop（排队中的 admission 走 cancel_queued、
    /// 不会开轮）→ 摘本轮账本 → 删本地条目＋清暂
    /// 存/重试记账（与 withdrawUnsentEntry 同尾）。
    /// 极小竞态下若已开轮，stop 即中断该轮、其服
    /// 务端行按既有补缺口径回补呈现，本动作的保证
    /// 是「不再继续执行」
    func withdrawAcceptedEntry(_ entry: ChatEntry) {
        guard acceptedWithdrawAvailable(for: entry),
              let thread = entry.thread,
              let ledgerEntry = appState.runLedger.entry(
                  forUserEntryID: entry.id
              ),
              let runID = ledgerEntry.runID,
              let config = appState.config,
              let apiKey = appState.apiKey
        else { return }
        let entryID = entry.id
        Task {
            // 撤回的 stop 不许 try? 静默（审计 #4 子
            // 项，2026-12-02）：按停止重试口径投递，
            // 最终失败留痕带 runID/条目 ID——排队
            // run 若仍开轮，其服务端行事后按既有补
            // 缺口径回补呈现，留痕供对账定位。本地
            // 撤回语义不变（下方摘账/删条照旧先行）
            var stopDelivered = false
            for attempt in 1...ClientRunHangPolicy.stopRetryCount {
                do {
                    try await appState.performGateway { client, cfg, key in
                        try await client.stopRun(
                            config: cfg, apiKey: key, runID: runID
                        )
                    }
                    stopDelivered = true
                    break
                } catch {
                    if attempt < ClientRunHangPolicy.stopRetryCount {
                        try? await Task.sleep(
                            for: .seconds(
                                ClientRunHangPolicy.stopRetryDelaySeconds
                            )
                        )
                    }
                }
            }
            if !stopDelivered {
                ChatDiagTrace.record(
                    "withdraw_stop_failed: run \(runID) "
                        + "entry \(entryID.uuidString)"
                )
            }
        }
        appState.runLedger.remove(userEntryID: entryID)
        if unsentEditTargetID == entryID {
            unsentEditTargetID = nil
            unsentEditFilesRepresented = false
        }
        failedFilePayloads[entryID] = nil
        pendingResendAttachments[entryID] = nil
        outgoingFileUploads[entryID] = nil
        try? stagedSendStore.remove(entryID: entryID)
        appState.outboxRetry.clear(entryID: entryID)
        modelContext.delete(entry)
        try? modelContext.save()
        kickSubmitPump(thread: thread)
        kickConsumer()
    }

    /// 发件箱触发口（台账 154／G-04）：回前台/网络
    /// 恢复/切线程/进页四处同调本口。§451 起 drain
    /// 退役投递职责（旧 drainOutboxLoop 的串行派发
    /// 整条删除）——本口只剩记账卫生＋踢提交泵/消
    /// 费环：投递归泵（落盘即提交、严格保序）、已
    /// 受理轮次的驱动归消费环。
    ///
    /// 关键：缺对话钥时绝不静默放弃——先静默换票再踢泵。
    /// 否则会出现「管理面读取全绿、消息永远不发到服务器」
    /// （泵 guard 直接 return，本地只剩灰色时钟）。
    func drainOutboxIfNeeded() {
        guard !appState.isDemo, appState.config != nil,
              let thread = currentThread
        else { return }
        Task { @MainActor in
            let key = (appState.apiKey ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty {
                _ = await appState.refreshGatewayAPIKeySilentlyIfPossible()
            }
            let ready = !((appState.apiKey ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            guard ready else { return }
            outboxHousekeeping(in: thread)
            kickSubmitPump(thread: thread)
            kickConsumer()
        }
    }

    /// 记账卫生（原 drain 趟首两件）：只清条目已不
    /// 存在的残账。
    /// 发送失败机制包（语义 1）：旧第二件「已落定
    /// 条目的旧重试账同清」（clearDeliveredOutbox-
    /// Records）整体退役——它按 !isOutboxEntry 在
    /// 受理后立刻把在飞条目的账扫掉，是 B1 清账错
    /// 位与死循环的一环；清账点全集只剩三处：落
    /// 定成功（applySettledTurn 按条）、用户撤
    /// 回、编辑重投
    func outboxHousekeeping(in thread: ChatThread) {
        let validIDs = Set(
            threads.flatMap {
                $0.entries.map { $0.id.uuidString }
            }
        )
        appState.outboxRetry.prune(validEntryIDs: validIDs)
    }

    /// 提交段孤儿浮现（DESIGN §336）：状态 sending
    /// 但 run 账本无此轮的条目——落账与提交之间极
    /// 小窗口内进程身亡所致，服务端是否受理不可
    /// 知。处置只两步：折回待发巷让它可见（未发送
    /// 行）、打人工接管标记让自动链永不重发它，
    /// 是否重发由用户看内容裁决。有账本在飞或正
    /// 在驱动的 sending 不在此列（对账链管辖）
    func surfaceSendingOrphans(in thread: ChatThread) {
        for entry in thread.sortedEntries
        where entry.sendState == .sending
            && !entry.sendFailed && !entry.isPendingSend {
            // §451：逐条核账——本条有账本＝对账链管
            // 辖（多轮并存后「整线程账本为空＋无流在
            // 跑」的旧守卫作废：别的轮次在飞不该把本
            // 条的孤儿身份藏起来）；泵正在提交本条
            // （.sending 已写、账本未落的瞬时窗）同
            // 跳过
            if appState.runLedger.entry(
                forUserEntryID: entry.id
            ) != nil { continue }
            if pumpInFlightEntryIDs.contains(entry.id) {
                continue
            }
            entry.markPendingSend(in: modelContext)
            appState.outboxRetry.markManualOnly(
                entryID: entry.id
            )
        }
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
                    fileName: payload.name, reason: "服务端没有返回文件落点。"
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
            if !isMain, SideChatLink.needsModelRelock(
                linkedModel: thread.linkedModel,
                capsuleModel: appState.chatModel(
                    serverSessionID: thread.serverSessionID,
                    threadID: thread.id
                )
            ) {
                let capsule = appState.chatModel(
                    serverSessionID: thread.serverSessionID,
                    threadID: thread.id
                )
                var pushed = false
                pushed = await HermesSessionProvisioner.tryRelockModel(
                    appState: appState,
                    sessionID: sessionID,
                    model: capsule
                )
                if pushed {
                    thread.linkedModel = capsule
                    try? modelContext.save()
                }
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
                    let desiredID = thread.serverSessionID
                        .flatMap {
                            SideChatLink.isOwnSessionID($0)
                                ? $0 : nil
                        } ?? SideChatLink.newSessionID()
                    let linkModel = appState.chatModel(
                        serverSessionID: desiredID,
                        threadID: thread.id
                    )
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
                    thread.linkedModel = appState.chatModel(
                        serverSessionID: linkedID, threadID: thread.id
                    )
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

    /// 演示模式：种子对话的最后一句用户消息由假客户端
    /// 的 run 通道回完（0.31.0：演示也走 run 驱动——假
    /// 客户端 submitRun/runEvents 产定稿回复，落定走
    /// 状态 output 合成路径，不碰账本与 transcript）。
    /// 正常模式直接返回，零影响。
    func startDemoStreamIfNeeded() async {
        guard DemoMode.current.isDemo, !demoStreamStarted else {
            return
        }
        // 演示流稳健性（DESIGN-V4 §11.6 历史）：等待改有界
        // 长预算（线程与连接态齐备才开流，上限 20s），演示
        // 专用路径，正常模式第一行已返回
        for _ in 0..<80 where currentThread == nil {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let thread = currentThread else {
            return
        }
        demoStreamStarted = true
        // 等种子渲染落稳再开流，截图窗口对齐流式中段
        try? await Task.sleep(for: .seconds(1))
        guard let userEntry = thread.sortedEntries
            .last(where: { $0.role == "user" }) else { return }
        streamingText = ""
        await driveRun(
            thread: thread,
            tail: ChatMessage(role: "user", content: userEntry.content),
            sessionID: nil, userEntry: userEntry, demoMode: true
        )
    }

    // MARK: - Run 驱动（0.31.0，任务制生成）

    /// 一轮 run 的全程驱动：提交（Idempotency-Key 同
    /// key 重演兜底）→ events 订阅呈现 → 断线转对账
    /// （状态轮询＋events 重挂＋transcript 落定）。旧
    /// runStream（chat completions 单连接流）与 0.20.0
    /// 的对账恢复（删半截以原上下文自动重发）整类退
    /// 役：生成与连接分家后，断线只是「结果未知」，
    /// 永不映射网络错误、永不自动重发（§58 铁律）。
    func driveRun(
        thread: ChatThread, tail: ChatMessage,
        sessionID: String?, userEntry: ChatEntry,
        demoMode: Bool = false,
        instructions: String? = nil
    ) async {
        guard let config = appState.config,
              let apiKey = appState.apiKey else {
            streamingText = nil
            resetStreamPresentation()
            reasoningStartedAt = nil
            presentSendFailure(kind: .authRejected)
            // 基础止血包（P1）：连接态缺失同样是本轮
            // 失败——条目留痕挂标记，恢复连接后点标
            // 记重发（演示态不挂，种子条目不是用户真
            // 发送）
            if !demoMode {
                markTurnFailed(
                    entry: userEntry, failureKind: .authRejected
                )
            }
            // 失败改判 error（0.36.2，表 D 语义归位）
            Haptics.error()
            sendTask = nil
            return
        }
        isDrivingRun = true
        // §385（总表 163）：实时活动随一轮起落——起
        // 跑沿启动、退出沿（defer 覆盖失败/取消一切
        // 出口）收
        await RunLiveActivityCenter.shared.begin(
            taskName: thread.title,
            sessionID: thread.serverSessionID
        )
        defer {
            isDrivingRun = false
            // 轮次出口统一清活动短语；进行中由
            // followRunEvents / 相位回落接手
            appState.liveActivityPhrase = nil
            Task { await RunLiveActivityCenter.shared.end() }
        }
        liveTurnStore = ChatLiveTurnStore()
        if preparingSend?.id == userEntry.id { preparingSend = nil }
        activeRunUserEntryID = userEntry.id.uuidString
        activeRunThreadID = thread.id
        appState.markThreadRunning(thread.id)
        lastEventSeq = -1
        livePartialEntryIDs = []
        terminalOutputHint = nil
        terminalStatusHint = nil
        resetStreamPresentation()
        reasoningStartedAt = nil
        // 思考部件起手即立——回合级的部件，不等推理
        // 原文；活动行由部件状态派生
        liveTurnStore.appendThinking("", now: Self.liveNow)
        // 胶囊名下立刻占位：不等首包 SSE，避免连环
        // 调工具前空白只剩底部三点
        appState.liveActivityPhrase = "处理中"
        // 输入组装：尾条纯文本走字符串形态、多模态走
        // 单元素消息形态（探针实测两形态均成立）
        let input: RunInput = tail.parts == nil
            ? .text(tail.content) : .message(tail)
        let choice = appState.sessionModelChoice(
            serverSessionID: sessionID, threadID: thread.id
        )
        let provider = choice.providerField
        // 台账 154（DESIGN §383）：消息级幂等身份——
        // 账本幂等键自此取条目的 clientMessageID：首
        // 轮铸造并落盘，之后发件箱自动重试/手点重发/
        // 中段原位重发（§414）跨 driveRun 复用同一
        // id，服务
        // 端按此 id 回原 run（hermes-deploy 1.5.0 的
        // client_message_id 语义，头＋body 同值双带）；
        // 单轮内账本重演口径不变。demo 无服务端、键
        // 只在内存账本里用，仍现铸不落盘。
        let idempotencyKey: String
        if demoMode {
            idempotencyKey = UUID().uuidString
        } else if let existing = userEntry.clientMessageID {
            idempotencyKey = existing
        } else {
            idempotencyKey = UUID().uuidString
            userEntry.clientMessageID = idempotencyKey
            try? modelContext.save()
        }
        var ledgerEntry = RunLedgerEntry(
            threadID: thread.id.uuidString,
            sessionID: sessionID ?? "",
            runID: nil,
            idempotencyKey: idempotencyKey,
            userEntryID: userEntry.id.uuidString,
            userText: tail.content,
            instructions: instructions,
            submittedAt: Date()
        )
        if !demoMode {
            // 提交前先落账：进程在此后任何时点被杀，回
            // 来靠账本＋同 key 重演取回本轮（不双跑）
            appState.runLedger.upsert(ledgerEntry)
        }
        // 提交：瞬断同 key 重试至多两次（受理回执丢失
        // 时重演回原 run）；明确拒绝才是真失败；耗尽
        // 仍不明＝结果未知，进对账不定性为错误
        var submitError: HermesError?
        var attempts = 0
        var gateWaits = 0
        while true {
            do {
                let response = try await appState.performGateway { client, cfg, key in
                    try await client.submitRun(
                        config: cfg, apiKey: key,
                        sessionID: sessionID ?? "",
                        input: input, model: choice.model,
                        provider: provider,
                        idempotencyKey: ledgerEntry.idempotencyKey,
                        instructions: instructions,
                        busyMode: nil
                    )
                }
                ledgerEntry.runID = response.runID
                if !demoMode {
                    appState.runLedger.upsert(ledgerEntry)
                }
                runMachine.apply(.submitAccepted)
                if !demoMode {
                    markAcceptedEntryAccepted(
                        thread: thread,
                        userEntryID: userEntry.id.uuidString
                    )
                }
                submitError = nil
                break
            } catch let error as HermesError {
                if Task.isCancelled {
                    // 提交窗口内被停止：账本留停止意图、
                    // 本地静默收尾；下次进本线程时对账链
                    // 重演取回 run 并真停止（resumeRun-
                    // IfNeeded），不在此处假装已取消
                    ledgerEntry.stopRequested = true
                    if !demoMode {
                        appState.runLedger.upsert(ledgerEntry)
                    }
                    runMachine.apply(.stopRequested)
                    finishRunPresentation(failed: false)
                    return
                }
                if case .notSentOffline = error {
                    // §414 增补（断网规格 5.2）：设备明
                    // 确无网、请求根本没出设备——不是
                    // 结果未知：不重试、不判 ambiguous、
                    // 不进对账。折回待发巷（待发标记＋
                    // queued 态、mayAutoResume）、清账
                    // 本、收尾呈现（占位行随 sendTask
                    // 收尾撤）；网络恢复/回前台后由发
                    // 件箱 drain 自动续发（同 key 幂等
                    // 不变）。真未知（回执丢失）仍走下
                    // 方瞬态重试→ambiguous→对账全套，
                    // 154 幂等本体不动
                    if !demoMode {
                        appState.runLedger.remove(
                            threadID: thread.id
                        )
                        userEntry.markPendingSend(
                            in: modelContext
                        )
                    }
                    finishRunPresentation(failed: false)
                    return
                }
                if case .rateLimited(let retryAfter) = error,
                   gateWaits < 2 {
                    // 限流等待门（语义 3，与提交泵同
                    // 规）：按服务端等待值等、不落失
                    // 败；等满两轮仍被限才落下方拒绝
                    // 收口（成因 .rateLimited 钉死）
                    gateWaits += 1
                    try? await Task.sleep(
                        for: .seconds(min(retryAfter ?? 1, 30))
                    )
                    if Task.isCancelled {
                        ledgerEntry.stopRequested = true
                        if !demoMode {
                            appState.runLedger.upsert(ledgerEntry)
                        }
                        runMachine.apply(.stopRequested)
                        finishRunPresentation(failed: false)
                        return
                    }
                    continue
                }
                if error.isTransient, attempts < 2 {
                    attempts += 1
                    // 间隔走 RetryBackoff 同源退避
                    // （P1-1，与提交泵同口径）
                    try? await Task.sleep(
                        for: .seconds(RetryBackoff.delay(
                            afterFailure: attempts,
                            jitterUnit: Double.random(in: 0...1)
                        ))
                    )
                    continue
                }
                submitError = error
                runMachine.apply(
                    error.isTransient
                        ? .submitAmbiguous : .submitRejected
                )
                break
            } catch {
                submitError = .unreachable("网络错误")
                runMachine.apply(.submitAmbiguous)
                break
            }
        }
        // 聊天可靠性包：重发轮的待发标记在此脱落——
        // 提交被受理、或结果未知转对账（.unknown 系），
        // 本轮自此归 run 账本/对账链负责，条目不再是
        // 「未发送」；只有明确拒绝（.failed）保持待
        // 发，让用户还能点按再试（拒绝横幅在下方分支
        // 照旧如实报）
        if userEntry.isPendingSend, runMachine.phase != .failed {
            userEntry.deliveryState = nil
            try? modelContext.save()
        }
        if let submitError, runMachine.phase == .failed {
            // 提交被明确拒绝（真失败）：本轮从未在服务
            // 端成立——消息留痕、横幅照实报、账本清除
            // 基础止血包（P1/P2）：留痕之外补失败标记
            // 与重发入口（旧口径只有横幅、再试只能重打）
            if !demoMode {
                appState.runLedger.remove(threadID: thread.id)
                markTurnFailed(
                    entry: userEntry,
                    failureKind: SendFailureKind.classify(
                        submit: submitError
                    )
                )
            }
            presentSendFailure(
                kind: SendFailureKind.classify(
                    submit: submitError
                ),
                detail: submitError.diagnosticDetail
            )
            finishRunPresentation(failed: true)
            return
        }
        // §494：发布心跳——与发布门 32ms 节拍对齐
        // （OpenBot STREAM_WORD_INTERVAL），排空积压；
        // 与本轮同生共死（defer 取消）
        let publishTicker = startPublishTicker()
        defer { publishTicker.cancel() }
        if case .generating(_) = runMachine.phase {
            await followRunEvents(
                thread: thread, entry: ledgerEntry,
                demoMode: demoMode
            )
        }
        if !runMachine.isSettled {
            await reconcileRun(
                thread: thread, entry: &ledgerEntry,
                demoMode: demoMode
            )
        }
    }

    /// 出字心跳（2026-12-06）：改由 CADisplayLink 驱动，
    /// 与屏幕刷新对齐（30Hz 档＝60Hz 屏每两帧、120Hz 屏
    /// 每四帧一拍），不再用 Task.sleep(32ms) 漂移拍
    func startPublishTicker() -> Task<Void, Never> {
        Task { @MainActor in
            let link = StreamPublishDisplayLink {
                tickStreamPublish()
            }
            // 取消即打断 sleep、退出循环后拆链
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
            }
            link.invalidate()
        }
    }

    /// events 订阅：增量入有序部件/思考累积器（数据
    /// 面）、§494 起增量同点喂发布门出呈现快照
    /// （§409 步 A「不再发布呈现快照」口径作废）、
    /// 工具卡
    /// 实时拼装、思考预览（若服务端发出）同路；见
    /// 到终态事件记账返回，流自结束（断线/缓冲过
    /// 期）按「未见终态」进结果未知——不在此报错、
    /// 不做失败分型
    /// events 订阅结果：缓冲没了要换快照续屏（大厂口径）
    enum FollowEventsOutcome: Equatable {
        case received
        case bufferUnavailable
        case endedIdle
    }

    @discardableResult
    func followRunEvents(
        thread: ChatThread, entry: RunLedgerEntry,
        demoMode: Bool,
        hangBudgetSeconds: TimeInterval = ClientRunHangPolicy.followWindowSeconds
    ) async -> FollowEventsOutcome {
        guard hangBudgetSeconds > 0 else { return .endedIdle }

        // 订阅窗口到点收起 SSE 消费、由对账循环重挂
        // （287 件四：纯重订阅节奏，无判死语义）
        let worker = Task { @MainActor in
            await self.consumeRunEvents(
                thread: thread,
                entry: entry,
                demoMode: demoMode
            )
        }
        let watchdog = Task { @MainActor in
            try? await Task.sleep(for: .seconds(hangBudgetSeconds))
            worker.cancel()
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        watchdog.cancel()
        return result
    }

    /// events 消费本体（可供 hang 预算任务取消）
    private func consumeRunEvents(
        thread: ChatThread, entry: RunLedgerEntry,
        demoMode: Bool
    ) async -> FollowEventsOutcome {
        // §449.9：无更好短语时才占位「处理中」——重挂
        // 订阅不许把「回复中／同步中」打回笼统词
        if appState.liveActivityPhrase == nil
            || appState.liveActivityPhrase?.isEmpty == true {
            appState.liveActivityPhrase = "处理中"
        }
        var liveToolStack: [(id: String, phrase: String, category: ToolCardCategory)] = []
        guard let runID = entry.runID,
              let config = appState.config,
              let apiKey = appState.apiKey else {
            return .endedIdle
        }
        final class EndBox: @unchecked Sendable {
            var reason: RunEventsEndReason = .disconnected
        }
        let endBox = EndBox()
        var received = false
        let owner = appState.accountGeneration
        // 滚动标题轮询：直播窗口开启即起，按会话取
        // 当前 live 行（/live/current）——run 事件面
        // 不带 turn_id，精确键 /live 暂不可达（接缝
        // 保留：本体将来带 turn_id 时可切回）；上一
        // 轮终态行与中途换轮由 LiveTitleGate 认领
        // 过滤。本订阅窗口结束（终态/断线/切线程）
        // 随 defer 收掉，重挂窗口再起，seq 守卫防
        // 标题回退
        var liveTitlePollTask: Task<Void, Never>?
        defer { liveTitlePollTask?.cancel() }
        func startTitlePolling(turnID: String) -> Task<Void, Never> {
            let sessionID = entry.sessionID
            let admin = appState
            let store = liveTurnStore
            return Task { @MainActor in
                await LiveTitlePolling.run(
                    fetch: {
                        try await admin.performAdmin {
                            client, config in
                            try await client
                                .thinkingLiveTitle(
                                    config: config,
                                    sessionID: sessionID, turnID: turnID
                                )
                        }
                    },
                    apply: { response, resettingSeq in
                        guard !Task.isCancelled, owner == appState.accountGeneration,
                              currentThreadID == thread.id, activeRunUserEntryID == entry.userEntryID,
                              response.turnID == turnID, response.sessionID == sessionID else { return }
                        store.applyLiveTitle(
                            response,
                            resettingSeq: resettingSeq
                        )
                    }
                )
            }
        }
        let stream = appState.client.runEvents(
            config: config, apiKey: apiKey,
            runID: runID, lastSeq: lastEventSeq,
            onEnd: { endBox.reason = $0 }
        )
        for await envelope in stream {
            if Task.isCancelled || owner != appState.accountGeneration || currentThreadID != thread.id || activeRunUserEntryID != entry.userEntryID { break }
            received = true
            if let seq = envelope.seq {
                if seq <= lastEventSeq { continue }
                lastEventSeq = seq
            }
            appState.sharedLedgerStore().recordProgress(envelope, entry: entry, config: config)
            if liveTitlePollTask == nil, !demoMode, let turnID = envelope.turnID, !entry.sessionID.isEmpty {
                liveTitlePollTask = startTitlePolling(turnID: turnID)
            }
            switch envelope.event {
            case .contentDelta(let delta):
                if !delta.isEmpty {
                    // 增量只追加进有序部件的文本部件；
                    // 同点把打开段全文喂发布门、到拍出
                    // 快照。2026-12-06：删除逐增量诊断
                    // 留痕（主线程同步写 UserDefaults）
                    liveTurnStore.appendTextDelta(
                        delta, now: Self.liveNow, phase: envelope.textPhase
                    )
                    offerStreamPublish()
                    noteRunReplying(toolsIdle: liveToolStack.isEmpty)
                }
            case .interim(let text):
                liveTurnStore.applyInterim(
                    text, now: Self.liveNow
                )
                flushStreamPublish()
            case .interimBoundary:
                sealStreamSegment()
            case .reasoningPreview(let text):
                if reasoningStartedAt == nil {
                    reasoningStartedAt = Date()
                }
                // Hermes `reasoning.available`：本步思考快照
                // （≤500 字），本步正文之后、工具之前到达；
                // 按快照替换并插在本步正文之前
                liveTurnStore.applyStepReasoning(
                    text, now: Self.liveNow
                )
                if liveToolStack.isEmpty,
                   activeRunApproval == nil,
                   activeRunClarify == nil {
                    setLivePhrase("思考中")
                }
            case .toolStarted(let id, let name, let preview):
                appendLiveToolCard(
                    id: id, name: name, preview: preview
                )
                // §449.9：活动短语入 AppState 单源（胶
                // 囊第二行/中枢状态行同读）；标题 + 短
                // preview，让连环调终端在胶囊上滚动更新
                let phrase = Self.liveToolActivityPhrase(
                    toolName: name, preview: preview
                )
                let category = ToolCardClassifier.category(forToolName: name)
                liveToolStack.append((id: id, phrase: phrase, category: category))
                appState.showLiveTool(liveToolStack.count > 1 ? "\(phrase) · \(liveToolStack.count)项" : phrase,
                                      category: category)
            case .toolCompleted(
                let id, let name, let preview, let failed
            ):
                completeLiveToolCard(
                    id: id, name: name, preview: preview,
                    failed: failed
                )
                liveToolStack.removeAll { $0.id == id }
                if let top = liveToolStack.last {
                    appState.showLiveTool(liveToolStack.count > 1 ? "\(top.phrase) · \(liveToolStack.count)项" : top.phrase,
                                          category: top.category)
                } else if activeRunApproval == nil,
                          activeRunClarify == nil {
                    // 工具一完成立刻切入「整理结果」，绝不滞留已结束的旧工具名
                    appState.liveActivityPhrase = "整理结果"
                }
                // AI 刚改身份（改名／换头像／改 SOUL·IDENTITY）→ 立刻跟
                if Self.isIdentityMutatingTool(name, preview: preview) {
                    Task {
                        await appState.refreshIdentitySurfaces(force: true)
                    }
                }
            case .approvalRequest(let prompt):
                if activeRunApproval?.requestID != prompt.requestID { sealStreamSegment() }
                appState.runLedger.setApproval(prompt, runID: runID, sequence: envelope.seq)
                appState.liveActivityPhrase = "需要批准"
                Haptics.impact(.medium)
            case .approvalResponded(let requestID, let choice):
                if let id = requestID ?? activeRunApproval?.requestID {
                    let confirmed = choice.flatMap { ["once", "session", "always", "deny"].contains($0) ? $0 : nil }
                    let snapshot = appState.hubLiveToolApprovals.first { $0.runID == runID && $0.id == id }
                        ?? ExecApprovalRecord(requestID: id, runID: runID, sessionID: entry.sessionID, answerable: false)
                    appState.clearHubLiveToolApproval(requestID: id, runID: runID, sequence: envelope.seq,
                        decidedChoice: confirmed, confirmedRecord: snapshot)
                }
            case .clarifyRequest(let prompt):
                if activeRunClarify?.requestID != prompt.requestID { sealStreamSegment() }
                activeRunClarify = prompt
                appState.liveActivityPhrase = "等待选择"
                Haptics.impact(.light)
            case .clarifyResponded:
                activeRunClarify = nil
            case .clientToolRequest(let prompt):
                // 客户端工具现调：只读自动执行、不等
                // 点按；状态卡负责让用户看见在读什么。
                // 同 requestID 重放（重挂回放）不重跑
                // ——执行器按 requestID 幂等
                if activeRunClientTool?.requestID != prompt.requestID {
                    activeRunClientTool = prompt
                    appState.liveActivityPhrase = "读取本机数据"
                    if let runID = entry.runID {
                        executeActiveRunClientTool(
                            runID: runID, prompt: prompt
                        )
                    }
                }
            case .clientToolResponded:
                activeRunClientTool = nil
            case .filePart(let part):
                // 文件部件与 text/image 同级下发：即入有
                // 序部件（恒在过程折叠外），下载状态另
                // 由 FileDownloadStore 按 file_id 记
                liveTurnStore.appendFile(part, now: Self.liveNow)
            case .terminal(let kind, let output):
                appState.runLedger.clearApproval(runID: runID, sequence: envelope.seq)
                appState.liveActivityPhrase = nil
                activeRunClarify = nil
                activeRunClientTool = nil
                terminalOutputHint = output
                if kind == .completed {
                    // 快模型和代理均可能把多包挤到同一帧；让 UI 获得绘制机会后再落定。
                    if let output, !output.isEmpty {
                        liveTurnStore.applyTerminalOutput(
                            output, now: Self.liveNow
                        )
                    }
                    // 终条部件落定：活动自此恒为 none，
                    // 气泡下不再挂状态行
                    liveTurnStore.settle(now: Self.liveNow)

                }
                if kind != .completed {
                    liveTurnStore.closeAll(now: Self.liveNow)
                }
                guard !Task.isCancelled, activeRunThreadID == thread.id else { return .endedIdle }
                flushStreamPublish()
                runMachine.apply(.statusTerminal(kind))
                return .received
            case .other:
                if envelope.child != nil, activeRunApproval == nil, activeRunClarify == nil,
                   let step = appState.sharedLedgerStore().receipts["turn:\(entry.sessionID):run:\(runID)"]?.currentStep {
                    if step.status == .running {
                        appState.showLiveTool(step.title, category: ToolCardClassifier.category(forToolName: step.toolName))
                    } else if liveToolStack.isEmpty {
                        appState.liveActivityPhrase = "整理结果"
                    }
                }
            }
        }
        // 缓冲 404：不按流断清短语、不落半截——交给
        // 对账用状态／transcript 快照续屏（大厂口径）
        if endBox.reason == .bufferUnavailable {
            return .bufferUnavailable
        }
        // 流结束而未见终态：结果未知（非错误）。半截
        // 先落盘，进程被回收也不凭空消失；短语改「同
        // 步中」，对账继续
        guard !Task.isCancelled, owner == appState.accountGeneration, currentThreadID == thread.id else { return .endedIdle }
        if !runMachine.isSettled,
           case .generating(_) = runMachine.phase {
            runMachine.apply(.streamLost)
            // §494：半截落盘接管呈现前先全量发布
            // （落盘条目与直播行同文、换装无回退）
            flushStreamPublish()
            persistRunPartials(thread: thread)
            if !Task.isCancelled && activeRunApproval == nil && activeRunClarify == nil {
                appState.liveActivityPhrase = "正在同步进度"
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
        case .waitingForClientTool: return "读取本机数据"
        case .stopping: return "停止中"
        case .running: return "正在努力工作中"
        default: return "处理中"
        }
    }

    /// 状态口快照续屏：output 比本地装配长则喂入装
    /// 配器＋发布门——活跃流不许 flush 整段甩屏，
    /// 由门控／词级 reveal 继续滴（学 OpenBot）
    func applyActiveRunStatusSnapshot(
        _ status: RunStatusResponse
    ) {
        if let output = status.output,
           !output.isEmpty,
           let current = liveTurnStore
               .applyCumulativeSnapshotIfLonger(
                   output, now: Self.liveNow
               ) {
            // output 是整轮累积全文——累积快照对账：
            // 已封存段作前缀剥离、只换打开段；对不上
            // （分叉）本拍不喂，真相由 transcript 逐
            // 行续屏收敛
            _ = current
            offerStreamPublish()
            if activeRunApproval == nil,
               activeRunClarify == nil {
                appState.liveActivityPhrase = "回复中"
            }
        }
        if activeRunApproval == nil,
           activeRunClarify == nil,
           appState.liveActivityPhrase == nil
            || appState.liveActivityPhrase == "处理中"
            || appState.liveActivityPhrase == "正在努力工作中"
            || appState.liveActivityPhrase == "正在同步进度" {
            let next = Self.activeRunStatusPhrase(status.status)
            if status.output?.isEmpty == false,
               status.status == .running {
                appState.liveActivityPhrase = "回复中"
            } else {
                appState.liveActivityPhrase = next
            }
        }
    }

    /// transcript 快照续屏：事件缓冲没了仍尽量出字
    func syncActiveRunFromTranscript(
        thread: ChatThread, entry: RunLedgerEntry
    ) async {
        let account = appState.accountGeneration
        guard !entry.sessionID.isEmpty, !appState.isDemo else { return }
        guard let messages = try? await appState
            .performAdmin({ client, cfg in
                try await client.sessionMessages(
                    config: cfg, id: entry.sessionID
                )
            }), !Task.isCancelled, account == appState.accountGeneration,
              currentThreadID == thread.id, activeRunThreadID == thread.id,
              activeRunUserEntryID == entry.userEntryID else { return }
        let anchorRowID = appState.transcriptAnchorRowID(
            thread: thread, entry: entry, messages: messages
        )
        if anchorRowID == nil, appState.runLedger.entries(forThreadID: thread.id).count > 1 { return }
        let settled = RunTranscriptSettle.settle(
            messages: messages, anchorRowID: anchorRowID
        )
        guard settled.found else { return }
        let texts = settled.displayTexts
        let joined = texts.joined(separator: "\n\n")
        guard !joined.isEmpty else { return }
        let current = liveTurnStore.mergedFullText
        let sealed = Array(texts.dropLast())
        let changedBoundaries = sealed != liveTurnStore.sealedTextSegments
        let equalContent = texts.joined() == liveTurnStore.fullTextSegments.joined()
        if joined.count > current.count || (changedBoundaries && equalContent) {
            if texts.count > 1 && changedBoundaries {
                var restored: [(item: OrderedTurnRestoreItem, date: Date)] = texts.indices.map { index in
                    let date = settled.textOrigins.indices.contains(index) ? settled.textOrigins[index].date : .distantFuture
                    return (.text(segmentIndex: index, text: texts[index]), date)
                }
                for (index, card) in settled.toolCards.enumerated() {
                    let date = settled.toolCardDates.indices.contains(index) ? settled.toolCardDates[index] : nil
                    restored.append((.tool(card, interactive: Self.isUserFacingInteractiveToolCard(card)), date ?? .distantFuture))
                }
                liveTurnStore.restore(
                    restored.sorted { $0.date < $1.date }.map(\.item),
                    now: Self.liveNow
                )
                // Publish the restored answer atomically, including sealed segments.
                flushStreamPublish()
            } else {
                // 2026-12-02 同轮去重包：单段支的
                // joined 同是整轮累积口径——部件数组
                // 已有封存段时整段 restore 同犯抹身
                // 份的病，改走累积快照对账（无封存
                // 段时与 restore 同效）；分叉拒收、
                // 保持本地装配
                if liveTurnStore.applyCumulativeSnapshot(
                    joined, now: Self.liveNow
                ) {
                    offerStreamPublish()
                }
            }
            if activeRunApproval == nil,
               activeRunClarify == nil {
                appState.liveActivityPhrase = "回复中"
            }
        }
        if !settled.toolCards.isEmpty {
            liveTurnStore.appendMissingToolCards(
                settled.toolCards,
                interactive: Self.isUserFacingInteractiveToolCard,
                now: Self.liveNow
            )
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
              activeRunClarify == nil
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
        let cardID = id.isEmpty ? "live-\(lastEventSeq)" : id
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
        let cardID = id.isEmpty ? "live-\(lastEventSeq)" : id
        guard let old = liveTurnStore.toolCards.first(
            where: { $0.id == cardID }
        ) else {
            appendLiveToolCard(id: id, name: name, preview: "")
            completeLiveToolCard(
                id: id, name: name, preview: preview,
                failed: failed
            )
            return
        }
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
            summary: ToolCardClassifier.sanitizedSummary(preview),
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

    func reconcileRun(
        thread: ChatThread, entry: inout RunLedgerEntry,
        demoMode: Bool, subscribeFirst: Bool = false
    ) async {
        // App 级对账分工认领：本线程在前台驱动在
        // 席期间登记，App 级对账整线程跳过——同一
        // run 不许两处驱动（认领释放走 defer，覆盖
        // 全部出口）
        appState.claimForegroundRun(threadID: thread.id)
        defer {
            appState.releaseForegroundRun(
                threadID: thread.id
            )
        }
        // 账本在席复核：本轮排队期间 App 级对账可
        // 能已落定摘账——账已摘即本轮已有着落，前
        // 台不重复落定（防同轮双落）；两条调用路径
        // （driveRun/driveAcceptedTurn）在本函数之
        // 前都已 upsert 入账，在席是常态
        guard let entryID = UUID(
                  uuidString: entry.userEntryID
              ),
              appState.runLedger.entry(
                  forUserEntryID: entryID
              ) != nil
        else { return }
        guard let config = appState.config,
              let apiKey = appState.apiKey else { return }
        if runMachine.phase == .unknown {
            runMachine.apply(.foregrounded)
        }
        if subscribeFirst {
            await followRunEvents(thread: thread, entry: entry, demoMode: demoMode)
            guard !Task.isCancelled, activeRunThreadID == thread.id else { return }
        }
        var deadline = Date().addingTimeInterval(600)
        // 对账分型（发送失败机制包·语义 7）：查询失
        // 败＝无证据，不烧 600s 预算——每次无证据轮
        // 询顺延期限，总顺延封顶 600s 防死服务端无
        // 限续命
        var deadlineExtensions: TimeInterval = 0
        // 本次访问首次见真 missing（状态端点 404）
        // 的时刻：持续 60s 仍无 transcript 证据才记
        // 一次「丢失访问」（跨访问累计见 RunLedger-
        // Entry.missingReconcileCount）
        var missingPollsStartedAt: Date?
        // §153：重演取回用本会话当前执行选择（与首提同源）
        let replayChoice = appState.sessionModelChoice(
            serverSessionID: entry.sessionID, threadID: thread.id
        )
        var transcriptMisses = 0
        /// events 缓冲连续不可用次数：≥2 改走快照轮询，
        /// 停止每 2 秒空转重挂 SSE（大厂口径）
        var consecutiveBufferMisses = 0
        // 对账循环（287 件四）：生成归服务端，客户
        // 端只是窗口——永不判死/标失败/发 stop/摘账
        // 本；循环头先拉服务端状态与 transcript，服
        // 务端跑完就摆完整答案、在跑就继续跟随（回
        // 前台先对账自此是代码事实而非注释）。真丢
        // 失的 run 由下方 missing 累计＋600s 期限一
        // 套裁决。原「长时间无进度出一次软提示」已
        // 按用户 2026-12-02 亲令删除（提示没有必
        // 要），其进度时刻记录与判定一并摘除
        reconcile: while !runMachine.isSettled {
            if Task.isCancelled { return }
            // runID 缺失（受理回执丢失/提交窗口被杀）：
            // 同 key 重演取回——服务端幂等保证不双跑
            if entry.runID == nil {
                guard let replayInput = runReplayInput(
                    thread: thread, entry: entry
                ) else {
                    // 用户条目已不在（线程被清）：本轮无
                    // 从恢复，清账收尾（§451：只清本轮
                    // 这条，同线程其他未落定轮不许牵连）
                    if !demoMode,
                       let uid = UUID(
                           uuidString: entry.userEntryID
                       ) {
                        appState.runLedger.remove(
                            userEntryID: uid
                        )
                    }
                    finishRunPresentation(failed: false)
                    return
                }
                do {
                    let response = try await appState.performGateway { client, cfg, key in
                        try await client.submitRun(
                            config: cfg, apiKey: key,
                            sessionID: entry.sessionID,
                            input: replayInput,
                            model: replayChoice.model,
                            provider: replayChoice.providerField,
                            idempotencyKey: entry.idempotencyKey,
                            instructions: entry.instructions,
                            busyMode: entry.wireBusyMode
                        )
                    }
                    if response.isSteerAccepted, let id = UUID(uuidString: entry.userEntryID),
                       let message = thread.entries.first(where: { $0.id == id }) {
                        message.steerTargetRunID = response.targetRunID ?? response.runID
                        if let parent = appState.runLedger.entries(forThreadID: thread.id).first(where: { $0.runID == response.runID && $0.userEntryID != entry.userEntryID }) {
                            message.turnOwnerID = UUID(uuidString: parent.userEntryID)
                        }
                        BusyModeStore.setBadge(.steered, for: id)
                        message.markSendState(.delivered, in: modelContext)
                        appState.outboxRetry.clear(entryID: id)
                        appState.runLedger.remove(userEntryID: id)
                        finishRunPresentation(failed: false)
                        return
                    }
                    entry.runID = response.runID
                    if !demoMode {
                        appState.runLedger.upsert(entry)
                    }
                    runMachine.apply(.submitAccepted)
                    if !demoMode {
                        markAcceptedEntryAccepted(
                            thread: thread,
                            userEntryID: entry.userEntryID
                        )
                    }
                } catch let replayError {
                    if let hermesError = replayError as? HermesError,
                       case .rateLimited(let retryAfter) = hermesError {
                        try? await Task.sleep(
                            for: .seconds(min(retryAfter ?? 1, 30))
                        )
                        continue
                    }
                    // Drain is checked before replay lookup. Keep the original receipt recoverable.
                    if case .serverError(_, 503, "gateway_draining") = replayError as? HermesError {
                        presentSendFailure(kind: .gatewayDraining, message: "网关已暂停接收新消息，恢复后会继续确认这条消息。")
                        if Date() >= deadline {
                            finishRunPresentation(failed: false)
                            return
                        }
                        try? await Task.sleep(for: .seconds(30))
                        continue
                    }
                    switch RunSubmitRetry.classify(replayError) {
                    case .notSentOffline:
                        if !demoMode,
                           let uid = UUID(uuidString: entry.userEntryID),
                           let userEntry = thread.entries.first(where: { $0.id == uid }) {
                            appState.runLedger.remove(userEntryID: uid)
                            userEntry.markPendingSend(in: modelContext)
                        }
                        presentSendFailure(kind: .offlineNotSent)
                        finishRunPresentation(failed: false)
                        return
                    case .rejected:
                        let hermesError = (replayError as? HermesError)
                            ?? .unreachable(replayError.localizedDescription)
                        let kind: SendFailureKind = hermesError.isSessionNotFound
                            ? .authRejected
                            : SendFailureKind.classify(submit: hermesError)
                        if !demoMode,
                           let uid = UUID(uuidString: entry.userEntryID) {
                            appState.runLedger.remove(userEntryID: uid)
                            if let userEntry = thread.entries.first(where: { $0.id == uid }) {
                                markTurnFailed(entry: userEntry, failureKind: kind)
                            }
                        }
                        presentSendFailure(
                            kind: kind,
                            detail: hermesError.diagnosticDetail
                        )
                        finishRunPresentation(failed: true)
                        return
                    case .transient, .unknown:
                        // 重演提交抛错同属无证据（传输/服务
                        // 端问题）：顺延期限、不烧预算
                        if deadlineExtensions < 600 {
                            deadline = deadline
                                .addingTimeInterval(3)
                            deadlineExtensions += 3
                        }
                        if Date() > deadline { break reconcile }
                        try? await Task.sleep(for: .seconds(3))
                        continue
                    }
                }
            }
            guard let runID = entry.runID else { continue }
            // 停止意图先行（账本/机器任一置位）
            if runMachine.stopRequested || entry.stopRequested {
                if !runMachine.stopRequested {
                    runMachine.apply(.stopRequested)
                }
                try? await appState.performGateway { client, cfg, key in
                    try await client.stopRun(
                        config: cfg, apiKey: key, runID: runID
                    )
                }
            }
            // 已有终态证据（events 先行到达）：trans-
            // cript 落定；迟迟不落（或演示态无 trans-
            // cript）以状态 output 合成落定
            if runMachine.terminalKind != nil {
                if !demoMode,
                   await settleRunFromTranscript(
                       thread: thread, entry: entry
                   ) {
                    return
                }
                transcriptMisses += 1
                if demoMode || transcriptMisses >= 2 {
                    settleRunFromStatusOutput(
                        thread: thread, entry: entry
                    )
                    return
                }
                try? await Task.sleep(for: .milliseconds(1500))
                continue
            }
            // 状态轮询（对账分型，语义 7）：抛错＝查
            // 询失败＝无证据——旧口径 try? 把抛错与
            // 404 一并压成 nil 判 missing，网络抖动/
            // 鉴权失败/5xx 全被记成「run 不见了」，
            // 600s 磨完给假终局；现只有客户端明确
            // 404（runStatus 返 nil）才是真 missing
            let status: RunStatusResponse?
            let approvalSnapshot = appState.runLedger.entries.first { $0.runID == runID }
            do {
                status = try await appState.performGateway { client, cfg, key in
                    try await client.runStatus(
                        config: cfg, apiKey: key, runID: runID
                    )
                }
            } catch {
                if deadlineExtensions < 600 {
                    deadline = deadline.addingTimeInterval(3)
                    deadlineExtensions += 3
                }
                try? await Task.sleep(for: .seconds(3))
                continue
            }
            switch status {
            case .some(let value) where value.status.isTerminal:
                appState.runLedger.clearApproval(runID: runID)
                terminalStatusHint = value
                // 未吸收的转向回队：终态带 pending_
                // steer 原文——新条目排队重发，不吞
                if let pending = value.pendingSteer?
                    .trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ), !pending.isEmpty {
                    replayPendingSteer(
                        thread: thread, runID: runID,
                        text: pending
                    )
                }
                let effectiveStatus =
                    (value.status == .failed && (runMachine.stopRequested || entry.stopRequested))
                    ? .cancelled
                    : value.status
                runMachine.apply(.statusTerminal(effectiveStatus))
            case .some(let value) where value.status.isActive:
                runMachine.apply(.statusRunning)
                // 兜底：恢复会话时若已处于 waiting_for_approval，但 events
                // 缓冲未重放 approval.request，前端会长期“思考中”且无审批卡。
                // 状态回读可恢复原请求；身份不全时只展示等待状态。
                if let approvalSnapshot { appState.reconcileRunApprovals(value, entry: approvalSnapshot) }
                if value.status == .waitingForApproval { appState.liveActivityPhrase = "需要批准" }
                // 客户端工具恢复（照审批兜底同位）：重
                // 进聊天时 run 若挂在 waiting_for_
                // client_tool、events 缓冲又没重放
                // client_tool.request，从 GET run 的
                // pending_controls 找回挂起请求直接执
                // 行，不让模型干等到超时。执行器按
                // requestID 幂等，与事件路双达不双跑
                if value.status == .waitingForClientTool,
                   let prompt = value.clientToolPrompt,
                   activeRunClientTool?.requestID != prompt.requestID {
                    activeRunClientTool = prompt
                    appState.liveActivityPhrase = "读取本机数据"
                    executeActiveRunClientTool(
                        runID: runID, prompt: prompt
                    )
                }
                // 大厂口径：状态口先喂快照（有 output 立刻出字）
                applyActiveRunStatusSnapshot(value)
                if consecutiveBufferMisses >= 2 {
                    // 缓冲已确认没了：停空转 SSE，改拉
                    // transcript + 状态快照
                    await syncActiveRunFromTranscript(
                        thread: thread, entry: entry
                    )
                    if activeRunApproval == nil,
                       activeRunClarify == nil,
                       (appState.liveActivityPhrase == nil
                        || appState.liveActivityPhrase == "处理中") {
                        appState.liveActivityPhrase =
                            Self.activeRunStatusPhrase(value.status)
                    }
                    try? await Task.sleep(for: .seconds(4))
                    if Date() > deadline { break }
                    continue
                }
                let outcome = await followRunEvents(
                    thread: thread, entry: entry,
                    demoMode: demoMode,
                    hangBudgetSeconds: ClientRunHangPolicy
                        .followWindowSeconds
                )
                if runMachine.terminalKind != nil { continue }
                switch outcome {
                case .received:
                    consecutiveBufferMisses = 0
                case .bufferUnavailable, .endedIdle:
                    consecutiveBufferMisses += 1
                    await syncActiveRunFromTranscript(
                        thread: thread, entry: entry
                    )
                    applyActiveRunStatusSnapshot(value)
                }
                let backoff = consecutiveBufferMisses >= 2
                    ? 4.0
                    : (consecutiveBufferMisses > 0 ? 3.0 : 2.0)
                try? await Task.sleep(for: .seconds(backoff))
                if Date() > deadline { break }
            case .some:
                // 状态词无法归类：无证据，继续轮询
                try? await Task.sleep(for: .seconds(3))
            case .none:
                // 真 missing（状态端点 404）：转 trans-
                // cript 单独定性；transcript 也无证据且
                // missing 持续 60s → 本次访问记账＋裁
                // 决（终局判失败，或留账下次续查）
                if missingPollsStartedAt == nil {
                    missingPollsStartedAt = Date()
                }
                runMachine.apply(.statusMissing)
                if await settleRunFromTranscript(
                    thread: thread, entry: entry
                ) {
                    return
                }
                if let started = missingPollsStartedAt,
                   Date().timeIntervalSince(started) > 60 {
                    if recordMissingRunVisit(
                        thread: thread, entry: &entry,
                        demoMode: demoMode
                    ) {
                        finishRunPresentation(failed: true)
                    } else {
                        // 「没查到」播报已按用户 2026-12-02 亲令删除：状态播报没有必要，静默对账、只在有最终裁决时呈现，机制一字不动
                        finishRunPresentation(failed: false)
                    }
                    return
                }
                try? await Task.sleep(for: .seconds(3))
            }
            if Date() > deadline { break }
        }
        if !runMachine.isSettled {
            runMachine.apply(.settleExhausted)
            persistRunPartials(thread: thread)
            if entry.runID == nil {
                // §414 增补（断网规格 5.2）：本轮从未
                // 被服务端受理（runID 恒 nil）却磨满
                // 预算——说成「已在服务端生成」对它
                // 是假话。折回待发巷（待发标记＋
                // queued 态）、清账本（账本留着只会
                // 让后续发送全撞忙碌守卫、条目永无标
                // 记），提示照实说还没发出去；网络恢
                // 复后 drain 自动续发
                if !demoMode,
                   let userEntry = thread.entries.first(
                       where: {
                           $0.id.uuidString == entry.userEntryID
                       }
                   ) {
                    userEntry.markPendingSend(
                        in: modelContext
                    )
                    // §451：清账只清本轮这条
                    if let uid = UUID(
                        uuidString: entry.userEntryID
                    ) {
                        appState.runLedger.remove(
                            userEntryID: uid
                        )
                    }
                }
                showNotice(
                    "这条还没发出去，网络恢复后会自动发送，也可以点按消息旁的时钟重发。",
                    tier: .extended
                )
                finishRunPresentation(failed: false)
            } else if missingPollsStartedAt != nil {
                // 本次访问见过真 missing、预算先磨完
                // （未满 60s 观察窗）：同样记一次访问
                // ＋裁决，不许带「还在生成」的假话退
                // 场（语义 6）
                if recordMissingRunVisit(
                    thread: thread, entry: &entry,
                    demoMode: demoMode
                ) {
                    finishRunPresentation(failed: true)
                } else {
                    // 「没查到」播报已按用户 2026-12-02 亲令删除：状态播报没有必要，静默对账、只在有最终裁决时呈现，机制一字不动
                    finishRunPresentation(failed: false)
                }
            } else {
                // 体面出口：生成仍在服务端进行（或结
                // 果待查），账本保留、下次进本线程自
                // 动续对账，静默退场——原先这里弹的
                // 「还在进行中」提示已按用户 2026-12-02
                // 亲令删除（没有必要），机制一字不动
                finishRunPresentation(failed: false)
            }
        }
    }

    /// 同 key 重演提交的输入重建：源头是本地用户条目
    /// 本身（正文＋引用折叠＋图片），不另存载荷副本
    func runReplayInput(
        thread: ChatThread, entry: RunLedgerEntry
    ) -> RunInput? {
        guard let userEntry = thread.entries.first(
            where: { $0.id.uuidString == entry.userEntryID }
        ) else { return nil }
        let text = MessageQuote.outgoingContent(
            userText: userEntry.content, quote: userEntry.quote,
            sourceQuote: userEntry.sourceQuote
        )
        // §152：重演源头是本地条目全集——旧口径只
        // 取 imageData 首图，同 key 重演（提交回执
        // 丢失时）会把多图消息在服务端降成单图
        let localImages = userEntry.allImageDatas
        if !localImages.isEmpty {
            return .message(ChatMessage(
                role: "user", text: text,
                imageDataURLs: localImages.map {
                    "data:image/jpeg;base64,"
                        + $0.base64EncodedString()
                }
            ))
        }
        return .text(text)
    }

    /// transcript 落定：拉服务端会话历史、提取本轮段
    /// （Core RunTranscriptSettle）、整段替换本地半
    /// 截。段已落定返回 true；尚未出现（服务端还没
    /// flush 完）返回 false 由对账重试
    func settleRunFromTranscript(
        thread: ChatThread, entry: RunLedgerEntry
    ) async -> Bool {
        guard let messages = try? await appState
            .performAdmin({ client, cfg in
                try await client.sessionMessages(
                    config: cfg, id: entry.sessionID
                )
            }) else { return false }
        // 0.36.29（题 B 自愈）：段落定之前先对账补
        // 缺——存档有、本地缺的 user 条目补回（定
        // 案与口径见 healMissingUserEntries），补完
        // 再走既有落定，助手条目不归此路补造
        appState.healMissingUserEntries(
            thread: thread, sessionID: entry.sessionID,
            messages: messages, context: modelContext
        )
        // §451（App-4 硬门）：落定提取改锚本轮
        // serverRowID——多轮已受理时旧「末条 user
        // 行」锚会把后轮的段落到本轮头上（串段）。
        // 锚解析不到且同线程还有别的未落定轮时不许
        // 走无锚口径：本轮按未落定回对账重试（终态
        // 证据在席时对账自会转状态合成落定兜底——
        // 那条路按 runID 取数、不串段）
        let anchorRowID = appState.transcriptAnchorRowID(
            thread: thread, entry: entry, messages: messages
        )
        if anchorRowID == nil,
           appState.runLedger.entries(
               forThreadID: thread.id
           ).count > 1 {
            runMachine.apply(.transcriptPending)
            return false
        }
        let settled = RunTranscriptSettle.settle(
            messages: messages, anchorRowID: anchorRowID
        )
        guard settled.found else {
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
        applySettledTurn(
            thread: thread, entry: entry, settled: complete
        )
        // 回复完成通知：落定即判——失败轮不推；在看这轮
        // 不推（viewingThreadID 由 ChatView 维护）。
        Task {
            await ReplyCompletedNotifier.notifyIfNeeded(
                sessionID: entry.sessionID, threadID: thread.id,
                runID: entry.runID,
                finalText: settled.failed ? nil : settled.finalText,
                appIsActive: scenePhase == .active
            )
        }
        return true
    }


    /// 状态 output 合成落定（transcript 迟迟不落或演
    /// 示态）：终局文本取状态/事件 output，工具卡用
    /// 直播拼装的现成品——只作兜底，正常轮次以
    /// transcript 为准
    func settleRunFromStatusOutput(
        thread: ChatThread, entry: RunLedgerEntry
    ) {
        let userStopped = runMachine.stopRequested || entry.stopRequested
        if runMachine.terminalKind == .failed && !userStopped {
            if !appState.isDemo, let config = appState.config {
                let failed = SettledRunTurn(found: true, toolCards: liveTurnStore.toolCards, reasoning: nil,
                    finalText: nil, failed: true, failureText: terminalStatusHint?.error)
                appState.sharedLedgerStore().archive(entry, settled: failed, status: .failed, config: config)
            }
            deleteTurnPartialEntries(
                thread: thread, entry: entry
            )
            if !appState.isDemo,
               let uid = UUID(uuidString: entry.userEntryID) {
                // §451：清账只清本轮这条
                appState.runLedger.remove(userEntryID: uid)
            }
            // 基础止血包（P5/P2）：服务端原文只作分型
            // 输入与诊断留痕，界面只呈现 HermesError
            // 人话档（RunFailureClassifier）；本轮用户
            // 条目挂失败标记、点标记重发
            let failure = RunFailureClassifier.classify(
                errorText: terminalStatusHint?.error,
                outputText: terminalStatusHint?.output
                    ?? terminalOutputHint
            )
            ChatDiagTrace.record(
                "run 失败分型（状态合成落定）kind=\(failure)"
                    + " run=\(entry.runID ?? "-")"
            )
            if !appState.isDemo {
                markRunFailure(
                    entry: entry, in: thread, failure: failure
                )
            }
            presentSendFailure(
                kind: SendFailureKind.classify(run: failure),
                detail: failure.diagnosticDetail
            )
            runMachine.apply(.transcriptSettled)
            finishRunPresentation(failed: true)
            return
        }
        let output = terminalStatusHint?.output
            ?? terminalOutputHint
        // 第 93 条：兜底全文走部件合并口径（各段
        // 以 "\n\n" 连接，与 transcript 落定拼接同
        // 制）——旧单闸全文是跨段直接拼接，与落库
        // 形态不一致
        var recovered = liveTurnStore.turnParts
        if let output, !userStopped, runMachine.terminalKind != .interrupted, runMachine.terminalKind != .cancelled {
            recovered.applyTerminalOutput(
                output, now: Self.liveNow
            )
        }
        let segments = recovered.fullTextSegments
        var settled = SettledRunTurn(
            found: true, toolCards: liveTurnStore.toolCards, reasoning: nil,
            finalText: segments.isEmpty ? nil : segments.joined(separator: "\n\n"),
            failed: false, failureText: nil, finalTexts: segments
        )
        settled.applyOrderedParts(recovered, at: Date())
        applySettledTurn(
            thread: thread, entry: entry, settled: settled,
            unverified: true
        )
        // 回复完成通知：落定即判——失败轮不推；在看这轮
        // 不推（viewingThreadID 由 ChatView 维护）。
        Task {
            await ReplyCompletedNotifier.notifyIfNeeded(
                sessionID: entry.sessionID, threadID: thread.id,
                runID: entry.runID,
                finalText: settled.failed ? nil : settled.finalText,
                appIsActive: scenePhase == .active
            )
        }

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
    /// pending_steer 回队（忙时三选）：转向未被吸
    /// 收、轮次先终——原文新条目按排队模式重发，
    /// 徽标明示降级；同 run 只回一次
    func replayPendingSteer(
        thread: ChatThread, runID: String, text: String
    ) {
        let entry: ChatEntry
        switch BusyModeStore.prepareUnconsumedSteer(thread: thread, runID: runID, text: text, context: modelContext) {
        case .prepared(let message): entry = message
        case .alreadyPrepared: return
        case .ambiguous:
            showNotice(L10n.string("本轮有未采用的插话，无法确认对应消息，未自动重发"), tier: .brief)
            return
        }
        let parts = resendJobParts(thread: thread, entry: entry)
        launchTurn(
            thread: thread, userEntry: entry, text: text,
            filePayloads: [], presetFilePaths: [],
            seedSnapshot: parts.seedSnapshot,
            context: [parts.outgoing]
        )
        showNotice(
            L10n.string("已降级排队，轮终自动发送"),
            tier: .brief
        )
    }

    func markAcceptedEntryAccepted(
        thread: ChatThread, userEntryID: String
    ) {
        guard let userEntry = thread.entries.first(
                  where: { $0.id.uuidString == userEntryID }
              ),
              userEntry.sendState?.remainsInQueue == true
        else { return }
        // 发送失败机制包（语义 1 双轴）：内部状态落
        // .accepted 而非 .delivered——呈现与 §426 不
        // 变（markSendState 的 accepted 组合同 deliv-
        // ered：清失败标记＋送达投影，气泡全色、时钟
        // 离席），但条目在 run 真终态前不脱离发件箱
        // 语义：重试记账活到落定、发件箱判定不再把
        // 在飞条目当已完成（B1 清账错位的根）
        userEntry.markSendState(.accepted, in: modelContext)
    }

    /// 落定入账：整段替换本轮半截条目（工具卡＋带思
    /// 考回填的助手正文），触感与标题回流沿旧口径，
    /// 账本清除
    func applySettledTurn(
        thread: ChatThread, entry: RunLedgerEntry,
        settled: SettledRunTurn,
        unverified: Bool = false
    ) {
        // 322（规格 4.3 #1）：落定默认收起——直播与落
        // 定共用 thinking-<用户条目> 键，直播期用户点
        // 开的展开态到此清零，不许一路带到落定；落定
        // 后用户亲手点开才重新记账
        rowStateLedger.clearExpansion(
            for: Self.thinkingRowKey(token: entry.userEntryID)
        )
        // H2-a 自动朗读的在场判读：本轮是不是用户在
        // 本页亲手发出并看着落定的（发送打点起点只
        // 在这种轮有；恢复轮/后台轮无起点）——必须
        // 在下方打点消费清零之前先记下来
        let watchedTurn = sendFrameStartedAt != nil
        // §135 D 案打点：发送→落定全程一段（仅用户
        // 在飞发送的落定轮有起点；恢复轮与后台轮无
        // 起点、不记）。入口先记先清：失败分支同样
        // 消费读数，不许残留起点污染下一轮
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
        deleteTurnPartialEntries(thread: thread, entry: entry)
        let userStopped = runMachine.stopRequested || entry.stopRequested
        if !appState.isDemo, let config = appState.config {
            let status: LedgerStatus = userStopped || runMachine.terminalKind == .interrupted ? .other("interrupted") : runMachine.terminalKind == .cancelled ? .cancelled
                : (settled.failed || runMachine.terminalKind == .failed || runMachine.terminalKind == .interrupted ? .failed : .completed)
            appState.sharedLedgerStore().archive(entry, settled: settled, status: status, config: config)
        }
        if settled.failed && !userStopped {
            // 基础止血包（P5/P2）：同状态合成落定——
            // 原文（终态回执＋段失败文本）只作分型输
            // 入，界面只呈现人话档；用户条目挂失败标
            // 记、点标记重发。服务端明示 interrupted
            // 终态优先于文本分型——是被打断，不是
            // 生成失败（文案口径见 SendFailure 六档）
            let failure: HermesError =
                runMachine.terminalKind == .interrupted
                ? .runInterrupted
                : RunFailureClassifier.classify(
                    errorText: terminalStatusHint?.error,
                    outputText: terminalStatusHint?.output
                        ?? settled.failureText
                )
            ChatDiagTrace.record(
                "run 失败分型（落定）kind=\(failure)"
                    + " run=\(entry.runID ?? "-")"
            )
            if !appState.isDemo {
                // §451：清账只清本轮这条
                if let uid = UUID(
                    uuidString: entry.userEntryID
                ) {
                    appState.runLedger.remove(
                        userEntryID: uid
                    )
                }
                markRunFailure(
                    entry: entry, in: thread, failure: failure
                )
            }
            presentSendFailure(
                kind: SendFailureKind.classify(run: failure),
                detail: failure.diagnosticDetail
            )
            finishRunPresentation(failed: true)
            return
        }
        // 基础止血包（P1/P2）：成功落定清本轮用户条目
        // 的失败标记——重发成功后旧标记不许残留（首
        // 发成功轮条目恒无标记，本支为空转）；§237：
        // 同点把发送状态落到 delivered（统一写口同
        // 步清 sendFailed 与 deliveryState），队列态
        // 至此出列、不许残留 sending/failed 旧值
        if !appState.isDemo,
           let userEntry = thread.entries.first(
               where: { $0.id.uuidString == entry.userEntryID }
           ) {
            // 台账 187：落定同点钉桩——本轮锚点 user
            // 行的服务端行 id 钉进本地条目（反应寻址
            // 坐标）；已钉不覆（坐标恒定、覆写无义）
            if let rowID = settled.userRowID,
               userEntry.serverRowID == nil {
                userEntry.serverRowID = rowID
                // 0.51.2（消息乱序修复）：钉桩同点把
                // createdAt 校正为该行服务端时刻——
                // 本地发送时刻与服务端时刻自此同域，
                // 排序不再双时钟混排（见 sortedEntries）
                if let rowDate = settled.userRowDate {
                    userEntry.createdAt = rowDate
                }
            }
            userEntry.markSendState(.delivered, in: modelContext)
            // 修法 A：发送完成（状态变为 .delivered）后
            // 清除乐观快照，恢复使用持久化数据
            optimisticAttachments.removeValue(forKey: userEntry.id)
            // 发送失败机制包（语义 1 清账点①）：run
            // 真终态落定成功——本条重试记账在此单点
            // 清（按条目 id、不扫线程）；失败支不许
            // 清（账留着钉死准入）
            appState.outboxRetry.clear(entryID: userEntry.id)
        }
        let endDate = Date()
        // Background tools are stored for the turn's details sheet.
        for (index, card) in settled.toolCards.enumerated() {
            let cardEntry = ChatEntry(
                role: "tool", content: "", thread: thread,
                toolCard: card
            )
            // 0.51.2（消息乱序修复）：工具卡落其来
            // 源行的服务端时刻，不再用本地 endDate
            // 盖戳（取不到才回落旧口径兜底）
            cardEntry.createdAt =
                (index < settled.toolCardDates.count
                    ? settled.toolCardDates[index] : nil)
                ?? endDate.addingTimeInterval(
                    Double(index) * 0.001
                )
            modelContext.insert(cardEntry)
            cardEntry.turnOwnerID = UUID(uuidString: entry.userEntryID)
            cardEntry.turnPartRole = "tool"
        }
        if !settled.attachments.isEmpty {
            DeliveryStore.shared.ingest(settled.attachments)
        }
        // H2-a：本轮落定的助手条目（自动朗读的取材
        // 口，与下方 finished 分支的触感同点消费）
        // Persist source rows separately; the timeline renders one answer section.
        var landedAssistantEntry: ChatEntry?
        let texts = settled.displayTexts
        var liveSegments = liveTurnStore.structureParts.filter {
            liveTurnStore.publishedSegmentsSnapshot[$0.id] != nil
        }[...]
        let streamKey = liveStreamRowKey()
        ChatDiagTrace.record(
            "落定 texts=\(texts.count) lens=\(texts.map(\.count))"
                + " thinking=\(reasoningStartedAt != nil)"
        )
        // 资源库＝聊天交付真源：本轮有登记附件或正
        // 文里出现交付/MEDIA/成行路径时，通知文件页
        // 重聚合（修订号＋新鲜度同拍）
        if Self.settledTurnAffectsFileLibrary(
            attachments: settled.attachments, texts: texts
        ) {
            appState.noteFileLibraryChanged()
        }
        // 思考时长随条目落盘（2026-12-04）：直播期一行
        // 「思考中 · N 秒」，正文起流即折成「已思考 N 秒」，
        // 落定后同一行继续在——秒数不丢、行不消失，气泡
        // 高度在接缝处零变化（此前落定丢思考行＝少一行、
        // 正文上跳，就是那次闪）
        // 思考时长落盘夹紧（322）：reasoningStartedAt
        // 未清零/时钟跳变会落出 978 分钟级异常值——
        // <0 丢弃；超过用户发消息→落定（同一时钟、
        // 无容差）即丢弃，表头回落「已思考」
        let thinkingSeconds: Double? = {
            guard let start = reasoningStartedAt else {
                return nil
            }
            let raw = Date().timeIntervalSince(start)
            guard raw >= 0 else { return nil }
            if let userEntry = thread.entries.first(where: {
                $0.id.uuidString == entry.userEntryID
            }), raw > Date().timeIntervalSince(userEntry.createdAt) {
                return nil
            }
            return raw
        }()
        for (textIndex, text) in texts.enumerated() {
            let isFirst = textIndex == 0
            let isLast = textIndex == texts.count - 1
            let assistantEntry = ChatEntry(
                role: "assistant", content: text,
                thread: thread,
                reasoning: isFirst ? settled.reasoning : nil,
                reasoningSeconds: isFirst ? thinkingSeconds : nil
            )
            if landedAssistantEntry == nil {
                landedAssistantEntry = assistantEntry
            }
            assistantEntry.turnOwnerID = UUID(uuidString: entry.userEntryID)
            assistantEntry.turnPartRole = isLast ? "answer" : "narration"
            let origin = settled.textOrigins.indices.contains(textIndex) ? settled.textOrigins[textIndex] : nil
            assistantEntry.serverRowID = origin?.rowID ?? (texts.count == 1 ? settled.assistantRowID : nil)
            // 选择框 / 凭据块挂末段（段末行落点）
            if isLast {
                if assistantEntry.serverRowID == nil,
                   let optionsRowID = settled.optionsRowID {
                    assistantEntry.serverRowID = optionsRowID
                }
                if let options = settled.options,
                   let optionsRowID = settled.optionsRowID {
                    appState.optionsOverlay.seed(
                        threadID: thread.id,
                        card: .init(
                            serverRowID: optionsRowID,
                            options: options
                        )
                    )
                }
                if assistantEntry.serverRowID == nil,
                   let vaultRowID = settled.vaultRequestRowID {
                    assistantEntry.serverRowID = vaultRowID
                }
                if let vaultRequest = settled.vaultRequest,
                   let vaultRowID = settled.vaultRequestRowID {
                    appState.vaultRequestOverlay.seed(
                        threadID: thread.id,
                        serverRowID: vaultRowID,
                        block: vaultRequest
                    )
                }
            }
            let baseDate = settled.assistantRowDate
                ?? endDate.addingTimeInterval(
                    Double(settled.toolCards.count) * 0.001
                        + 0.001
                )
            assistantEntry.createdAt = origin?.date ?? baseDate
                .addingTimeInterval(Double(textIndex) * 0.001)
            modelContext.insert(assistantEntry)
            if unverified || assistantEntry.serverRowID == nil {
                UnverifiedEntryStore.shared.mark(assistantEntry.id)
            }
            if let match = liveSegments.firstIndex(where: {
                liveTurnStore.publishedSegmentsSnapshot[$0.id]?.trimmingCharacters(in: .whitespacesAndNewlines)
                    == text.trimmingCharacters(in: .whitespacesAndNewlines)
            }) {
                streamSettleMap.record(
                    entryID: assistantEntry.id, streamRowKey: "\(streamKey)-\(liveSegments[match].id)"
                )
                liveSegments = liveSegments.dropFirst(liveSegments.distance(from: liveSegments.startIndex, to: match) + 1)
            } else if isLast {
                streamSettleMap.record(
                    entryID: assistantEntry.id,
                    streamRowKey: StreamingRowIdentity
                        .streamRowKey(userEntryID: entry.userEntryID)
                )
            }
            thread.updatedAt = Date()
        }
        if !settled.toolCards.isEmpty || !texts.isEmpty {
            ChatSaveCoalescer.shared.flushNow(
                context: modelContext,
                reason: "runSettled"
            )
        }
        if !appState.isDemo,
           let uid = UUID(uuidString: entry.userEntryID) {
            // §451：清账只清本轮这条——同线程后轮的账
            // 本还等着消费环逐轮驱动
            appState.runLedger.remove(userEntryID: uid)
        }
        if phase == .finished, !settled.failed,
           let taskID = appState.sessionLedger.assistantTaskID(forThreadID: thread.id),
           (!texts.isEmpty || !settled.attachments.isEmpty) {
            let summary = texts.joined(separator: "\n\n")
            let files = settled.attachments.map(\.path)
                + texts.flatMap { text in
                    text.components(separatedBy: .newlines)
                        .flatMap { FileRefDetector.detectStandaloneAnchored(in: $0).map(\.path) }
                }
            Task { @MainActor in
                let goals = appState.sharedGoalsStore()
                _ = await goals.completeAssistantTask(
                    appState: appState, taskID: taskID,
                    runID: entry.runID ?? entry.userEntryID,
                    summary: summary, filePaths: Array(Set(files)).sorted()
                )
            }
        }
        // 结果触感与收尾（旧 runStream 同口径）：完成
        // 有正文给 .success；真取消给「已停止生成」
        // （5 秒自消）；失败已在上分支处理。断线/切后
        // 台恢复后落定成功全程静默（§140 提示纪律第
        // 1 条「成功不报」——旧「已重新连接，回复已
        // 补齐。」播报与 runWasDetached 旗已整条摘除）
        if phase == .finished {
            if settled.finalText?.isEmpty == false {
                Haptics.success()
                // §411 自动朗读：只读用户在场看完的
                // 本轮——恢复/后台落定沿 §140 静默口
                // 径不出声；开关判读（默认关）收在播
                // 放器 autoReadIfEnabled 内，落定点不
                // 再读偏好；未开通、正在听别条时播放
                // 器内部自拒
                if watchedTurn, let landedAssistantEntry {
                    SpeechPlayer.shared.autoReadIfEnabled(
                        entryID: landedAssistantEntry.id,
                        content: settled.finalText
                            ?? landedAssistantEntry.content,
                        appState: appState
                    )
                }
            }
            // 标题回流触发（0.21.0 沿用）：已链接旁聊
            // 一轮完整落地后顶刷新令牌等服务端 AI 标题
            if thread.serverSessionID != nil,
               thread.id != appState.sessionLedger.mainThreadID {
                appState.noteLinkedSideChatTurnFinished()
            }
        } else if phase == .cancelled {
            // 停止按钮已提供即时视觉与触感反馈，不再弹多余文字提示
        }
        finishRunPresentation(failed: false)
        // 大厂口径：回合落定后强制跟一次 Hermes 身份
        // （AI 可能在 SOUL／头像仓改过名或形象）
        Task {
            await appState.refreshIdentitySurfaces(force: true)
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
            if !scans.delivery.deliveryIDs.isEmpty
                || !scans.media.imagePaths.isEmpty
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
                    && !BusyModeStore.isSteered($0.id)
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

    /// 结果未知时的半截落盘（进程被回收也不凭空消
    /// 失）：工具卡与已累积正文按条目落盘、记 id 供
    /// 落定时整段替换（与旧 interrupted 落盘同制）。
    /// 第 93 条：正文按段成条——封存段与当前段各成
    /// 一条助理条目、按部件序与工具卡
    /// 交错落盘（时序即恢复回填的段序凭据）；旧形态
    /// 把整轮正文拼成一条，跨段混存正是串字在落盘
    /// 侧的同根形态（回填只能整段吞回单一缓冲、前
    /// 段与后段就此混为一谈）。标记外的卡/段（回填
    /// 重挂等）按卡序/段序殿后补齐，不丢件
    func persistRunPartials(thread: ChatThread) {
        // §409 步 E：部件数组/累积器已是纯累积形态，
        // fullSegments/fullText 每拍恒精确——旧
        // flush 定稿两行随发布语义退役删除，落盘
        // 直读两口径（条目写入逻辑逐字不变）
        deleteLivePartialEntries(in: thread)
        // 思考从部件取（各步快照按序合并），不再另设累积器
        let reasoningText = liveTurnStore.turnParts.parts
            .filter { $0.kind == .thinking && !$0.text.isEmpty }
            .map(\.text)
            .joined(separator: "\n\n")
        let endDate = Date()
        var ids: [UUID] = []
        var slot = 0
        var insertedAssistant = false
        let owner = activeRunUserEntryID.flatMap(UUID.init(uuidString:))
        var lastText: ChatEntry?
        func persistCard(_ card: ToolCard) {
            let cardEntry = ChatEntry(
                role: "tool", content: "", thread: thread,
                toolCard: card
            )
            cardEntry.createdAt = endDate.addingTimeInterval(
                Double(slot) * 0.001
            )
            slot += 1
            modelContext.insert(cardEntry)
            ids.append(cardEntry.id)
            cardEntry.turnOwnerID = owner
            cardEntry.turnPartRole = "partialTool"
        }
        func persistFilePart(_ file: FilePart) {
            // 文件部件半截落盘：以 content_blocks 信封
            // 为条目正文（与落定同形），重进后气泡按
            // 信封渲染文件卡；下载状态不落盘（重进后
            // 按 file_id 回读下载器状态）
            guard let content = MessageBlockCodec.encode([.file(file)]) else { return }
            let fileEntry = ChatEntry(
                role: "assistant", content: content,
                thread: thread
            )
            fileEntry.createdAt = endDate.addingTimeInterval(
                Double(slot) * 0.001
            )
            slot += 1
            modelContext.insert(fileEntry)
            insertedAssistant = true
            ids.append(fileEntry.id)
            fileEntry.turnOwnerID = owner
            fileEntry.turnPartRole = "partialFile"
        }
        func persistSegment(_ text: String) {
            // 思考挂第一条助理条目：思考是本轮的单一
            // 折叠单元、不按段拆（与落定口径同）
            let assistantEntry = ChatEntry(
                role: "assistant", content: text,
                thread: thread,
                reasoning: !insertedAssistant
                    && !reasoningText.isEmpty
                    ? reasoningText : nil,
                reasoningSeconds: nil
            )
            assistantEntry.createdAt = endDate
                .addingTimeInterval(Double(slot) * 0.001)
            slot += 1
            modelContext.insert(assistantEntry)
            insertedAssistant = true
            ids.append(assistantEntry.id)
            assistantEntry.turnOwnerID = owner
            assistantEntry.turnPartRole = "partialText"
            lastText = assistantEntry
        }
        // 有序部件即落盘序：旁白/终条段与交互卡按
        // 到达序交错，时序即恢复回填的段序凭据
        for part in liveTurnStore.turnParts.parts {
            switch part.kind {
            case .narration, .final:
                if !part.text.isEmpty {
                    persistSegment(part.text)
                }
            case .tool, .interactive:
                if let card = part.toolCard {
                    persistCard(card)
                }
            case .file:
                if let file = part.file {
                    persistFilePart(file)
                }
            case .thinking:
                continue
            }
        }
        lastText?.turnPartRole = "partialAnswer"
        if insertedAssistant {
            thread.updatedAt = Date()
        }
        if !ids.isEmpty {
            ChatSaveCoalescer.shared.scheduleSave(
                context: modelContext,
                reason: "livePartial"
            )
        }
        livePartialEntryIDs = ids
        // 兜底落盘后呈现交给落盘条目：直播区整清，
        // 同一内容不许直播区与条目各一份
        resetStreamPresentation()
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
        failed: Bool, cancelled: Bool = false
    ) {
        if failed {
            Haptics.error()
        }
        // 灵动岛终态＋长任务系统通知：整轮 ≥60 秒
        // 且用户不在当面看这轮（App 非前台或已切走
        // 线程）才投，避免当面看完还弹
        let liveCenter = RunLiveActivityCenter.shared
        let runStartedAt = liveCenter.currentStartedAt
        let runSessionID = liveCenter.currentSessionID
            ?? currentThread?.serverSessionID
        let runTaskName = currentThread?.title ?? ""
        let viewingThisRun = currentThread?.id == activeRunThreadID
        if cancelled {
            Task { await liveCenter.end() }
        } else {
            Task { await liveCenter.finish(failed: failed) }
            if let runStartedAt,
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
        // §494：全部落定/失败/取消出口共用收尾
        // ——发布态同点整清，直播行随占位条件消
        // 失、落定条目同键接位
        resetStreamPresentation()
        streamingText = nil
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
        // 胶囊名下活动短语同点清——不许等 driveRun
        // defer；否则落定后几分钟仍挂「正在回复」
        appState.liveActivityPhrase = nil
        // 直播部件已随 resetStreamPresentation 整清，
        // 落定条目入列后无残留直播卡同屏
        activeRunClarify = nil
        // 第 93 条：封存段真值在装配器本体内，下
        // 一轮 driveRun 起点归零，视图侧无镜像可清
    }

    /// 停止：大厂壳「本地终局优先」——UI / ledger 立刻收场，
    /// `/v1/runs/{id}/stop` 后台尽力重试，绝不苦等 Hermes ACK。
    func requestRunStop() {
        let hasLedger = currentThreadID
            .flatMap { appState.runLedger.entry(forThreadID: $0) } != nil
            || (activeRunThreadID
                .flatMap { appState.runLedger.entry(forThreadID: $0) } != nil)
        guard isStreaming
            || isDrivingRun
            || activeRunThreadID != nil
            || sendTask != nil
            || hasLedger
        else { return }
        Haptics.impact(.light)

        let targetThreadID = activeRunThreadID ?? currentThreadID
        let partialContent = (streamingText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        runMachine.apply(.stopRequested)
        var serverRunID: String?
        if let threadID = targetThreadID,
           let entry = appState.runLedger.entry(forThreadID: threadID) {
            serverRunID = entry.runID
            if let config = appState.config {
                appState.sharedLedgerStore().archiveTermination(entry, status: .other("interrupted"), config: config)
            }
            // 本地终局：摘掉本轮账本，避免「停了还在同步中」
            // 或僵尸对账继续占会话
            if let uid = UUID(uuidString: entry.userEntryID) {
                appState.runLedger.remove(userEntryID: uid)
            } else {
                appState.runLedger.remove(threadID: threadID)
            }
        }

        sendTask?.cancel()
        sendTask = nil
        consumeTask?.cancel()
        consumeTask = nil
        isDrivingRun = false
        if let threadID = targetThreadID {
            submitPumpTasks[threadID]?.cancel()
            submitPumpTasks[threadID] = nil
        }

        if !partialContent.isEmpty,
           let thread = currentThread,
           thread.id == targetThreadID {
            let lastAssistant = thread.sortedEntries.last(
                where: { $0.role == "assistant" && $0.toolCard == nil }
            )
            if lastAssistant?.content
                .trimmingCharacters(in: .whitespacesAndNewlines)
                != partialContent {
                let stoppedEntry = ChatEntry(
                    role: "assistant",
                    content: partialContent,
                    thread: thread
                )
                modelContext.insert(stoppedEntry)
                try? modelContext.save()
            }
        }

        finishRunPresentation(failed: false, cancelled: true)
        showNotice(L10n.string("已停止生成"), tier: .brief)

        requestBestEffortStopRun(runID: serverRunID)
    }

    /// 后台尽力通知 Hermes 真停；重试耗尽仍失败时
    /// 查一次 run 状态对账再定性（统一对账口 stop
    /// 支，2026-12-02）：已停/终局＝目的已达、只留
    /// 痕；仍在跑＝停止没落地，回正文案，不许先前
    /// 的「已停止生成」与随后落定的全文自相矛盾；
    /// 查不到＝未确认、只留痕不惊扰（本地终局呈现
    /// 已收场）。任务改走 MainActor 普通 Task（全
    /// 程 await 挂起、不阻塞 UI），为的是仍在跑时
    /// 能经 showNotice 唯一口更正文案
    func requestBestEffortStopRun(runID: String?) {
        ChatSyncEngine.requestBestEffortStopRun(
            appState: appState,
            runID: runID,
            onStillActive: {
                showNotice(
                    L10n.string("未能停止，任务仍在生成"),
                    tier: .brief
                )
            }
        )
    }

    /// 向正在执行的 run 注入纠偏指令（POST /v1/runs/{id}/steer）
    /// 回执对账（统一对账口 steer 支，2026-12-02）：
    /// 服务端明拒/明示失败都是已达的答复、不是回执
    /// 丢失，按各自文案收尾；只有传输类失败才查一
    /// 次状态——投影无 steer 证据，查不到只能降级
    /// 「未确认是否送达」，不许再冒充发送失败诱导
    /// 用户重发（重发＝二次注入）
    func steerActiveRun(runID: String, text: String) {
        guard let config = appState.config,
              let apiKey = appState.apiKey else { return }
        Haptics.impact(.light)
        Task {
            do {
                let receipt = try await appState.performGateway { client, cfg, key in
                    try await client.steerRun(
                        config: cfg, apiKey: key, runID: runID, input: text
                    )
                }
                if receipt.accepted {
                    showNotice(L10n.string("已向生成中的任务插入纠偏指令"), tier: .brief)
                } else {
                    showNotice(L10n.string("当前任务暂无法插入纠偏"), tier: .brief)
                }
            } catch {
                switch RunControlReceiptReconcile.steerVerdict(
                    error: error, lookup: nil
                ) {
                case .notInjected:
                    ChatDiagTrace.record("steer_run_refused: \(error.localizedDescription)")
                    showNotice(L10n.string("当前任务暂无法插入纠偏"), tier: .brief)
                case .failed:
                    ChatDiagTrace.record("steer_run_failed: \(error.localizedDescription)")
                    showNotice(L10n.string("纠偏指令发送失败"), tier: .brief)
                case .unconfirmed:
                    let lookup = await fetchRunStatusLookup(
                        config: config, apiKey: apiKey, runID: runID
                    )
                    if RunControlReceiptReconcile.steerVerdict(
                        error: error, lookup: lookup
                    ) == .notInjected {
                        // 查状态时 run 已终局/不存在：
                        // 注入窗口已闭，按未注入收尾
                        ChatDiagTrace.record("steer_run_window_closed: \(error.localizedDescription)")
                        showNotice(L10n.string("当前任务暂无法插入纠偏"), tier: .brief)
                    } else {
                        ChatDiagTrace.record("steer_run_unconfirmed: \(error.localizedDescription)")
                        showNotice(L10n.string("纠偏指令未确认是否送达"), tier: .brief)
                    }
                }
            }
        }
    }

    func respondActiveRunApproval(runID: String, prompt: RunApprovalPrompt, choice: String) {
        guard visibleRunEntry?.runID == runID, activeRunApproval == prompt,
              let record = appState.hubLiveToolApprovals.first(where: { $0.runID == runID && $0.id == prompt.requestID }) else { return }
        Haptics.impact(.light)
        let owner = appState.accountGeneration
        Task {
            guard owner == appState.accountGeneration else { return }
            let outcome = await appState.submitToolApproval(record, choice: choice)
            guard owner == appState.accountGeneration, visibleRunEntry?.runID == runID else { return }
            switch outcome {
            case .sent:
                showNotice(L10n.string(choice == "deny" ? "已拒绝此操作" : "已批准继续执行"), tier: .brief)
            case .stillPending, .unconfirmed:
                showNotice(L10n.string("审批响应尚未确认，请刷新后重试"), tier: .brief)
            case .deliveredAfterReconcile: break
            }
        }
    }

    /// run 控制面回执提交的四种收尾（统一对账口的
    /// App 侧结果，与 ApprovalSubmitOutcome 同构）：
    /// sent＝POST 明确成功；deliveredAfterReconcile
    /// ＝回执丢失/报错但对账实证服务端已办成；still
    /// Pending＝对账实证仍挂起；unconfirmed＝对账也
    /// 查不到。各面拿到结果后只管自己的卡与文案
    private enum RunControlSendOutcome {
        case sent
        case deliveredAfterReconcile
        case stillPending(originalError: Error)
        case unconfirmed(originalError: Error)
    }

    /// 查一次 run 状态并三分成对账口的 Status
    /// Lookup（runStatus 404 返回 nil → .runGone；
    /// 查询抛错 → .queryFailed）。全控制面共用，
    /// 不许各面各写一份
    private func fetchRunStatusLookup(
        config: ServerConfig,
        apiKey: String,
        runID: String
    ) async -> RunControlReceiptReconcile.StatusLookup {
        await ChatSyncEngine.fetchRunStatusLookup(appState: appState, runID: runID)
    }

    /// run 控制面统一对账口（委托至无头 ChatSyncEngine）
    private func submitRunControlWithReconcile(
        kind: RunControlPromptKind,
        traceTag: String,
        config: ServerConfig,
        apiKey: String,
        runID: String,
        promptRequestID: String?,
        promptGeneration: Int?,
        post: () async throws -> Void
    ) async -> RunControlSendOutcome {
        let outcome = await ChatSyncEngine.submitRunControlWithReconcile(
            appState: appState,
            kind: kind,
            traceTag: traceTag,
            runID: runID,
            promptRequestID: promptRequestID,
            promptGeneration: promptGeneration,
            post: post
        )
        switch outcome {
        case .sent: return .sent
        case .deliveredAfterReconcile: return .deliveredAfterReconcile
        case .stillPending(let err): return .stillPending(originalError: err)
        case .unconfirmed(let err): return .unconfirmed(originalError: err)
        }
    }

    /// 回答运行中等待澄清的问题（POST /v1/runs/{id}/clarify）
    /// 回执对账（统一对账口 clarify 支，2026-12-02）：
    /// 与审批同型同位——回执丢失时服务端可能已消费
    /// 答案续跑，裸报失败会留僵尸澄清卡。失败先对
    /// 账再定性：已办成静默成功收尾；仍挂起才恢复
    /// 卡＋报失败；查不到恢复卡＋未确认文案。卡形
    /// 态不动，只改失败收尾
    func respondActiveRunClarify(
        runID: String, prompt: RunClarifyPrompt, answer: String
    ) {
        guard let config = appState.config,
              let apiKey = appState.apiKey else { return }
        Haptics.impact(.light)
        activeRunClarify = nil
        Task {
            let outcome = await submitRunControlWithReconcile(
                kind: .clarify,
                traceTag: "run_clarify",
                config: config,
                apiKey: apiKey,
                runID: runID,
                promptRequestID: prompt.requestID,
                promptGeneration: prompt.executionGeneration
            ) {
                try await appState.performGateway { client, cfg, key in
                    try await client.respondRunClarify(
                        config: cfg,
                        apiKey: key,
                        runID: runID,
                        requestID: prompt.requestID,
                        answer: answer,
                        executionGeneration: prompt.executionGeneration
                    )
                }
            }
            switch outcome {
            case .sent, .deliveredAfterReconcile:
                showNotice(L10n.string("已提交答复，任务继续执行"), tier: .brief)
            case .stillPending(let originalError):
                activeRunClarify = prompt
                ChatDiagTrace.record("run_clarify_failed: \(originalError.localizedDescription)")
                showNotice(L10n.string("答复发送失败，请重试"), tier: .brief)
            case .unconfirmed(let originalError):
                activeRunClarify = prompt
                ChatDiagTrace.record("run_clarify_unconfirmed: \(originalError.localizedDescription)")
                showNotice(L10n.string("网络异常，未确认是否送达，请重试"), tier: .brief)
            }
        }
    }

    /// 执行挂起中的客户端工具请求并经答复门回结果
    /// （POST /v1/runs/{id}/client-tool）：本地执行
    /// 在 ClientToolExecutor（权限单一真源＋共用取
    /// 数层＋去重），本口只管投递——结果只进 tool
    /// result，绝不拼正文/走发送通道（设计稿 §3.4
    /// 红线）。
    /// 投递失败以同一 request_id/代次原样重发一次
    /// （统一对账口的现调支，2026-12-02）：服务端
    /// respond_run 对 client_tool 与审批/澄清同源
    /// 同码——首发已达而回执丢失时，重发命中
    /// approval_not_pending 等终局码，即以统一口
    /// 的 errorProvesResolved 证明首发已办成、按
    /// 已送达收尾，不再白等服务端挂起超时（默认
    /// 120s）。重发只重投已算好的结果，绝不重跑
    /// 本地执行——执行去重在 ClientToolExecutor
    /// 按 requestID 幂等（与事件/恢复双达不双
    /// 跑），与本层投递重试正交。两次都败才记
    /// respond_failed 走既有收尾：服务端挂起自行
    /// 超时、迟到答复命中 already_resolved 由服
    /// 务端静默处理
    func executeActiveRunClientTool(
        runID: String, prompt: RunClientToolPrompt
    ) {
        guard appState.config != nil else { return }
        Task {
            let outcome = await clientToolExecutor.execute(
                prompt: prompt, runID: runID,
                sessionController: appState.deviceSession
            )
            let deliver: () async throws -> Void = {
                switch outcome {
                case .result(let object):
                    try await appState.performGateway { client, cfg, key in
                        try await client.respondRunClientTool(
                            config: cfg, apiKey: key,
                            runID: runID,
                            requestID: prompt.requestID,
                            executionGeneration: prompt.executionGeneration,
                            result: object, error: nil
                        )
                    }
                case .error(let code):
                    try await appState.performGateway { client, cfg, key in
                        try await client.respondRunClientTool(
                            config: cfg, apiKey: key,
                            runID: runID,
                            requestID: prompt.requestID,
                            executionGeneration: prompt.executionGeneration,
                            result: nil, error: code
                        )
                    }
                }
            }
            do {
                try await deliver()
            } catch {
                if RunControlReceiptReconcile.errorProvesResolved(error) {
                    // 首发错误本身即终局码：prompt 已
                    // 被别路办成（双达竞态），已送达、
                    // 不必重发
                    ChatDiagTrace.record(
                        "run_client_tool_reconciled_by_error: "
                            + error.localizedDescription
                    )
                } else {
                    ChatDiagTrace.record(
                        "run_client_tool_respond_retry: "
                            + error.localizedDescription
                    )
                    do {
                        try await deliver()
                    } catch {
                        if RunControlReceiptReconcile.errorProvesResolved(error) {
                            // 重发命中终局码＝首发已办成
                            ChatDiagTrace.record(
                                "run_client_tool_reconciled_by_resend: "
                                    + error.localizedDescription
                            )
                        } else {
                            ChatDiagTrace.record(
                                "run_client_tool_respond_failed: "
                                    + error.localizedDescription
                            )
                        }
                    }
                }
            }
            if activeRunClientTool?.requestID == prompt.requestID {
                activeRunClientTool = nil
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

    func resumeRunIfNeeded() async {
        guard !appState.isDemo,
              scenePhase == .active,
              let thread = currentThread else { return }
        appState.markThreadRead(thread.id)
        // 切换到新会话或旁聊时，若其他会话正占着前台消费环，立即释放前台槽位并交接后台哨兵
        if isDrivingRun, let activeID = activeRunThreadID, activeID != thread.id {
            consumeTask?.cancel()
            consumeTask = nil
            sendTask?.cancel()
            sendTask = nil
            isDrivingRun = false
            activeRunUserEntryID = nil
            activeRunThreadID = nil
            streamingText = nil
            handoffActiveRunToBackground(previousThreadID: activeID)
            activeRunClarify = nil
            appState.liveActivityPhrase = nil
        }
        guard !isDrivingRun else { return }
        guard let entry = appState.runLedger.entry(
            forThreadID: thread.id
        ) else {
            // 进入的会话已无未落定 run：立即清除可能残留的转圈状态
            appState.clearThreadRunning(thread.id)
            return
        }
        await driveAcceptedTurn(thread: thread, entry: entry)
    }

}


/// 帧对齐出字心跳：CADisplayLink 30Hz 档，主线程回调
@MainActor
final class StreamPublishDisplayLink: NSObject {
    private var link: CADisplayLink?
    private let onTick: @MainActor () -> Void

    init(onTick: @escaping @MainActor () -> Void) {
        self.onTick = onTick
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(fire))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: 30, maximum: 30, preferred: 30
        )
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func fire() { onTick() }

    func invalidate() {
        link?.invalidate()
        link = nil
    }
}
