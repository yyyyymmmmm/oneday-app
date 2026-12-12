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


/// 首轮对账欠账标记（2026-12-12 双份发送治本）：
/// 条目一旦进 API 边首轮，在终局确认前恒欠同键对
/// 账——停泊/进程身亡后泵重投必须回首轮回放，绝
/// 不许走 canonical 再跑一轮。终局（完成/明确失败）
/// 即清标记。
enum FirstTurnOwedStore {
    private static let key = "oneday.firstTurnOwedEntryIDs"
    static func mark(_ entryID: UUID) {
        var ids = Set(UserDefaults.standard
            .stringArray(forKey: key) ?? [])
        ids.insert(entryID.uuidString)
        UserDefaults.standard.set(Array(ids), forKey: key)
    }
    static func clear(_ entryID: UUID) {
        var ids = Set(UserDefaults.standard
            .stringArray(forKey: key) ?? [])
        ids.remove(entryID.uuidString)
        UserDefaults.standard.set(Array(ids), forKey: key)
    }
    static func owes(_ entryID: UUID) -> Bool {
        (UserDefaults.standard.stringArray(forKey: key) ?? [])
            .contains(entryID.uuidString)
    }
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
        guard entry.role == "user", !entry.isSystemAnchored,
              entry.toolCardData == nil else { return false }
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
        guard isOutboxEntry(entry) else { return false }
        let record = appState.outboxRetry.record(for: entry.id)
        guard record?.manualOnly != true else { return false }
        switch entry.sendState {
        case .pending, .queued, .uploading, .linking, .failed:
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
        let contentChanged = target.content != text
            || filesRepresented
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
        if contentChanged {
            // 改过内容＝新提交身份：沿用旧
            // submission_id 异载荷必吃服务端
            // admission_conflict（实测 4001），手点
            // 重发恒冲突钉死。原提交若其实已受理，
            // 其轮次仍会完成并由同步呈现——编辑
            // 是用户显式新尝试，按新条投递
            target.clientMessageID = UUID().uuidString
            try? modelContext.save()
        }
        appState.outboxRetry.clear(entryID: target.id)
        composerStore.sendFlight.launch(entry: target, reduceMotion: reduceMotion)
        resumeOutboxEntry(target)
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
        let generation = UUID()
        submitPumpGenerations[threadID] = generation
        submitPumpTasks[threadID] = Task {
            await runSubmitPump(thread: thread)
            // 只清自己这一代：停止后新泵已起时，旧泵
            // 迟到收尾不许摘新泵的线程位（摘了会双泵
            // 并行提交同线程）
            if submitPumpGenerations[threadID] == generation {
                submitPumpThreads.remove(threadID)
                submitPumpTasks[threadID] = nil
                submitPumpGenerations[threadID] = nil
            }
        }
    }

    /// §451 提交泵：逐条按 SubmissionLane 车道判定取
    /// 下一条提交，受理即走（不等落定，消费环另接）；
    /// canonical queue 直接 prompt.submit(queued:true)
    /// 进服务端 FIFO；未受理失败严格堵泵，离线折回
    /// 待发巷同停泵（网络恢复等触发再跑）
    func runSubmitPump(thread: ChatThread) async {
        // 前置未就绪（无配置/无钥）不许裸退出无钟：
        // 排 60 秒唤醒钟重试，凭据/配置恢复后自愈，
        // 不靠回前台/发新消息偶然触发
        guard appState.config != nil else {
            armOutboxWake(
                Date().addingTimeInterval(60), threadID: thread.id
            )
            return
        }
        // WS 发送认 Dashboard 鉴权；无会话无钥才退出——
        // 禁止「本地时钟永久卡住、服务器零发送」
        if (appState.apiKey ?? "").isEmpty && !appState.hasDashboardAuth {
            _ = await appState.refreshGatewayAPIKeySilentlyIfPossible()
        }
        guard !(appState.apiKey ?? "").isEmpty || appState.hasDashboardAuth else {
            armOutboxWake(
                Date().addingTimeInterval(60), threadID: thread.id
            )
            return
        }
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
                // 存量人工接管标记解除（旧版孤儿钉死）：
                // 待发且无账本＝可同键自动续投
                if entry.sendState == .pending,
                   !ledgerIDs.contains(entry.id.uuidString) {
                    appState.outboxRetry.clearManualOnly(
                        entryID: entry.id)
                }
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
                // §451: submission is not gated by a stale
                // ledger entry whose admission is unknown;
                // canonical queue intent + submission_id
                // idempotency keep server FIFO order safe.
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
                         .steerUnknownParked, .stopped:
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
                    // 重连治本：发送已在调用内等 publish
                    // 至多 60 秒（waitReady），停泊只剩
                    // 已知必死/等满/受理未知三类。不再弹
                    // 「设备现在没有网络」误判文案（删
                    // offlineParked→offlineNotSent 映射）、
                    // 不再排固定 15 秒钟——连接恢复由
                    // gatewayReadyEpoch publish 信号即刻
                    // 踢泵（ChatView onChange），退避账
                    // 到期点仍照排。
                    armOutboxWake(
                        earliestBackoff, threadID: thread.id)
                    return
                case .rejected, .prepareFailed:
                    // Q-5 (323): a pinned (manualOnly) failure
                    // head no longer blocks the pump; later
                    // entries submit in the same run. Only a
                    // retryable failure still blocks for its
                    // backoff (lane decision re-checks).
                    let policy = OutboxAutoRetryPolicy.decision(
                        state: entry.sendState,
                        record: appState.outboxRetry.record(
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
        let policy = OutboxAutoRetryPolicy.decision(
            state: entry.sendState,
            record: appState.outboxRetry.record(for: entry.id),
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
        outboxWakeTasks[threadID] = Task { @MainActor in
            let delay = date.timeIntervalSinceNow
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled else { return }
            if outboxWakeAts[threadID] == date {
                outboxWakeAts[threadID] = nil
                outboxWakeTasks[threadID] = nil
            }
            guard let thread = threads.first(
                where: { $0.id == threadID }
            ) else { return }
            kickSubmitPump(thread: thread)
            if thread.id == currentThreadID {
                drainOutboxIfNeeded()
                kickConsumer()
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
            let context = job.context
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
            instructions: job.instructions,
            busyMode: job.busyMode,
            images: userEntry.allImageDatas,
            filePaths: fileServerPaths
        )
    }



    /// API 边首轮（2026-12-12 主线续用治本，先生令
    /// 主线不新开）：只读存量会话吃 session_read_only
    /// 时，用户本条消息经插件代理走已鉴权 HTTP API
    /// 边同 id 发首轮——服务端先绑 api binding 再
    /// admit，之后 canonical 同 id 继续。账本幂等：
    /// submissionID 同键，插件侧完成回放终文、在跑
    /// 409 停泊重试、失败释放；本端流式呈现 delta，
    /// 终文落助手条目、用户条目标送达、账本摘除。
    /// 附件核清：图片多模态 data URL 直带、非图片
    /// 文件 @file: 引用进文本（与 canonical api_text
    /// 同口径）、instructions 前置——不静默丢附件。
    func performAPIFirstTurn(
        thread: ChatThread, tail: ChatMessage,
        sessionID: String, userEntry: ChatEntry,
        submissionID: String, instructions: String?,
        model: String, provider: String?,
        images: [Data], filePaths: [String]
    ) async -> SubmissionOutcome {
        guard let config = appState.config,
              let client = appState.client as? HermesClient
        else {
            appState.runLedger.remove(userEntryID: userEntry.id)
            markTurnFailed(
                entry: userEntry, failureKind: .authRejected)
            presentSendFailure(kind: .authRejected)
            return .rejected
        }
        FirstTurnOwedStore.mark(userEntry.id)
        var textParts = [instructions]
            .compactMap { $0 }.filter { !$0.isEmpty }
        textParts.append(tail.content)
        if !filePaths.isEmpty {
            textParts.append(
                filePaths.map { "@file:\($0)" }
                    .joined(separator: "\n"))
        }
        let messageText = textParts.joined(separator: "\n\n")
        let message: JSONValue
        if images.isEmpty {
            message = .string(messageText)
        } else {
            var parts: [JSONValue] = [
                .object([
                    "type": .string("text"),
                    "text": .string(messageText),
                ])
            ]
            for image in images {
                parts.append(.object([
                    "type": .string("image_url"),
                    "image_url": .object([
                        "url": .string(
                            "data:image/jpeg;base64,"
                                + image.base64EncodedString()),
                    ]),
                ]))
            }
            message = .array(parts)
        }
        ChatDiagTrace.record(
            "API 边首轮 session=\(sessionID) "
                + "submission=\(submissionID)")
        liveTurnStore = ChatLiveTurnStore()
        resetStreamPresentation()
        streamingText = ""
        activeRunUserEntryID = userEntry.id.uuidString
        activeRunThreadID = thread.id
        appState.markThreadRunning(thread.id)
        let ticker = startPublishTicker()
        defer { ticker.cancel() }
        var finalContent: String?
        var failureMessage: String?
        var explicitRunFailure = false
        var preClaimRefusal = false
        var unknownAttempts = 0
        // 首帧即清「发送中」（2026-12-12 发送慢专
        // 题洞 A）：API 边无独立受理回执，首个
        // delta/commentary/toolProgress/completed
        // 帧即服务端已受理在跑的等价证据——同点补
        // accepted＋submitAccepted，与 canonical
        // 受理点同语义，不等落定（旧口径全程不清、
        // 正文在流顶栏仍报发送中）。后续停泊/终局
        // 失败照常覆写状态，不被本标记钉死
        var firstEvidenceMarked = false
        // API 边工具帧可能不带 id：本地生成 id 并按
        // 名排队配对完成帧，工具步照常入部件
        var apiToolIDsByName: [String: [String]] = [:]
        var apiToolSerial = 0
        func apiToolID(_ raw: String, name: String) -> String {
            if !raw.isEmpty { return raw }
            apiToolSerial += 1
            let generated = "api-tool-\(apiToolSerial)"
            apiToolIDsByName[name, default: []].append(generated)
            return generated
        }
        func markFirstEvidence() {
            guard !firstEvidenceMarked else { return }
            firstEvidenceMarked = true
            runMachine.apply(.submitAccepted)
            markAcceptedEntryAccepted(
                thread: thread,
                userEntryID: userEntry.id.uuidString,
                submissionID: submissionID)
        }
        // 双份发送治本（2026-12-12）：首轮流断/终文
        // 未达恒同 submission_id 回插件对账（完成回
        // 放终文、在跑 409 等待），永不判业务拒绝、
        // 永不让泵/重发走 canonical 再跑一轮；对账
        // 耗尽只停泊待续。判定单源 APIFirstTurnReconcile
        reconcile: while true {
            do {
                for try await event in client.apiFirstTurnStream(
                    config: config, sessionID: sessionID,
                    submissionID: submissionID, message: message,
                    model: model, provider: provider)
                {
                    if Task.isCancelled {
                        markLedgerStopRequested(
                            userEntryID: userEntry.id)
                        // 停止保留已产出思考/工具/正文
                        TurnProcessPreservation
                            .insertProcessEntries(
                                thread: thread,
                                ownerID: userEntry.id,
                                toolCards: liveTurnStore.toolCards,
                                texts: liveTurnStore
                                    .fullTextSegments,
                                reasoning: liveTurnStore
                                    .turnParts.reasoningText,
                                context: modelContext
                            )
                        try? modelContext.save()
                        finishRunPresentation(
                            failed: false, cancelled: true)
                        return .stopped
                    }
                    switch event {
                    case .accepted(let reasoning):
                        // 受理证据帧即清（2026-12-12
                        // 362 复查）：run/message 已起
                        // 或 reasoning 已到，不等首字；
                        // reasoning 另置思考起点供活动
                        // 行生成信号
                        if reasoning, reasoningStartedAt == nil {
                            reasoningStartedAt = Date()
                        }
                        markFirstEvidence()
                    case .delta(let delta):
                        markFirstEvidence()
                        liveTurnStore.appendTextDelta(
                            delta, now: Self.liveNow)
                        offerStreamPublish()
                    case .commentary(let text):
                        markFirstEvidence()
                        liveTurnStore.appendTextDelta(
                            text, now: Self.liveNow)
                        offerStreamPublish()
                    case .reasoningDelta(let text):
                        markFirstEvidence()
                        if reasoningStartedAt == nil {
                            reasoningStartedAt = Date()
                        }
                        liveTurnStore.appendThinking(
                            text, now: Self.liveNow)
                    case .reasoningAvailable(let text):
                        markFirstEvidence()
                        if reasoningStartedAt == nil {
                            reasoningStartedAt = Date()
                        }
                        liveTurnStore.applyReasoningAvailable(
                            text, now: Self.liveNow)
                    case .toolStarted(let id, let name, let preview):
                        markFirstEvidence()
                        appendLiveToolCard(
                            id: apiToolID(id, name: name),
                            name: name, preview: preview)
                        appState.liveActivityPhrase =
                            Self.liveToolActivityPhrase(
                                toolName: name, preview: preview)
                    case .toolCompleted(let id, let name, let preview, let failed):
                        markFirstEvidence()
                        let resolvedID: String
                        if !id.isEmpty {
                            resolvedID = id
                        } else if var queue = apiToolIDsByName[name],
                                  !queue.isEmpty {
                            resolvedID = queue.removeFirst()
                            apiToolIDsByName[name] = queue
                        } else {
                            resolvedID = apiToolID(id, name: name)
                        }
                        completeLiveToolCard(
                            id: resolvedID, name: name,
                            preview: preview, failed: failed)
                        appState.liveActivityPhrase = "处理中"
                    case .completed(let content, _):
                        markFirstEvidence()
                        finalContent = content
                    case .runFailed(let message):
                        explicitRunFailure = true
                        failureMessage = message
                    case .failed(let message):
                        failureMessage = message
                    case .done, .ignored:
                        break
                    }
                }
            } catch let error as HermesError {
                if case .serverError(_, _, let code) = error,
                   code == "duplicate_in_flight" {
                    // 同键首轮还在服务端跑：原地等待后
                    // 同键对账回放终文，不停泊交泵（泵
                    // 会走 canonical 双跑，旧病根）
                    try? await Task.sleep(for: .seconds(5))
                    if Task.isCancelled { return .stopped }
                    continue reconcile
                }
                if case .serverError(_, _, let code) = error,
                   code == "gateway_key_unconfigured"
                    || code == "submission_conflict" {
                    preClaimRefusal = true
                }
                failureMessage = error.userMessage
            } catch {
                failureMessage = error.localizedDescription
            }
            switch APIFirstTurnReconcile.disposition(
                hasFinalContent: finalContent != nil,
                explicitRunFailure: explicitRunFailure,
                preClaimRefusal: preClaimRefusal,
                unknownAttempts: unknownAttempts)
            {
            case .settled, .terminalFailure:
                break reconcile
            case .retrySameKey:
                unknownAttempts += 1
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { return .stopped }
                continue reconcile
            case .parkUnknown:
                appState.runLedger.remove(
                    userEntryID: userEntry.id)
                userEntry.markPendingSend(in: modelContext)
                finishRunPresentation(
                    failed: false, cancelled: true)
                return .offlineParked
            }
        }
        if let finalContent {
            liveTurnStore.settle(now: Self.liveNow)
            flushStreamPublish()
            // 思考/工具随终文一并落盘（旧口径只插
            // finalContent 一条，首轮过程恒消失）
            TurnProcessPreservation.insertProcessEntries(
                thread: thread, ownerID: userEntry.id,
                toolCards: liveTurnStore.toolCards,
                texts: finalContent.isEmpty
                    ? liveTurnStore.fullTextSegments
                    : [finalContent],
                reasoning: liveTurnStore.turnParts.reasoningText,
                context: modelContext
            )
            thread.updatedAt = Date()
            FirstTurnOwedStore.clear(userEntry.id)
            userEntry.markSendState(.delivered, in: modelContext)
            optimisticAttachments.removeValue(forKey: userEntry.id)
            appState.outboxRetry.clear(entryID: userEntry.id)
            appState.runLedger.remove(userEntryID: userEntry.id)
            try? modelContext.save()
            finishRunPresentation(failed: false)
            return .accepted
        }
        appState.runLedger.remove(userEntryID: userEntry.id)
        // 只有明确终局（run 已执行失败/受理前拒绝）
        // 到这里；未知态已在对账环停泊，永不落此面
        FirstTurnOwedStore.clear(userEntry.id)
        let terminalKind: SendFailureKind = preClaimRefusal
            ? .authRejected : .runGeneric
        // 失败轮保留已产出思考/工具/正文（照 HQ）
        TurnProcessPreservation.insertProcessEntries(
            thread: thread, ownerID: userEntry.id,
            toolCards: liveTurnStore.toolCards,
            texts: liveTurnStore.fullTextSegments,
            reasoning: liveTurnStore.turnParts.reasoningText,
            context: modelContext
        )
        try? modelContext.save()
        markTurnFailed(entry: userEntry, failureKind: terminalKind)
        presentSendFailure(
            kind: terminalKind,
            detail: failureMessage ?? "API 边首轮没能完成")
        finishRunPresentation(failed: true)
        return .rejected
    }

    /// Canonical 提交段：账本先落、prompt.submit 投递
    /// （submission_id=clientMessageID，同键重发只回同
    /// 一 admission）；受理三分呈现（bound 钉 user_row_id /
    /// accepted-unbound / unknown 未确认）；明确拒绝才判
    /// 失败，未知留账交消费环 receipt/同键收口。忙时
    /// 三模式拆动词：queue=submit queued、steer=session.steer、
    /// interrupt=session.interrupt(hold_queue:false)+submit。
    func performSubmit(
        thread: ChatThread, tail: ChatMessage,
        sessionID: String?, userEntry: ChatEntry,
        instructions: String?,
        busyMode: BusyInputMode,
        images: [Data] = [],
        filePaths: [String] = []
    ) async -> SubmissionOutcome {
        guard appState.config != nil, let initialSessionID = sessionID,
              !initialSessionID.isEmpty else {
            markTurnFailed(
                entry: userEntry, failureKind: .authRejected
            )
            presentSendFailure(kind: .authRejected)
            return .rejected
        }
        var sessionID = initialSessionID
        let owner = appState.accountGeneration
        // 预算门单跑（2026-12-12 362 复查）：只
        // 在 send 入口 withChatBudget 查一遍，旧
        // 口径 submit 前再查一遍网络用量、串在
        // .sending 内拉长发送中窗口，双跑整删。
        // 重发/停泊续投不重查（入口已裁、用户明
        // 示重试），与入口单口径一致
        guard await appState.ensureGatewayKeyReadyForSend() != nil else {
            markTurnFailed(
                entry: userEntry, failureKind: .authRejected
            )
            presentSendFailure(kind: .authRejected)
            return .rejected
        }
        let choice = appState.sessionModelChoice(
            serverSessionID: sessionID, threadID: thread.id
        )
        let modelName = choice.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if modelName.isEmpty {
            markTurnFailed(entry: userEntry, failureKind: .prepareFailed)
            presentSendFailure(
                kind: .prepareFailed,
                message: "还没选好模型，这条没发出去。请在顶部选一个模型后再发。"
            )
            return .prepareFailed
        }
        let submissionID = ensureIdempotencyKey(for: userEntry)
        if FirstTurnOwedStore.owes(userEntry.id) {
            return await performAPIFirstTurn(
                thread: thread, tail: tail,
                sessionID: sessionID, userEntry: userEntry,
                submissionID: submissionID,
                instructions: instructions,
                model: modelName, provider: choice.providerField,
                images: images, filePaths: filePaths)
        }
        let prior = appState.runLedger.entry(forUserEntryID: userEntry.id)
        var ledger = RunLedgerEntry(
            threadID: thread.id.uuidString,
            sessionID: sessionID,
            runID: prior?.runID,
            idempotencyKey: submissionID,
            userEntryID: userEntry.id.uuidString,
            userText: tail.content,
            instructions: instructions,
            submittedAt: prior?.submittedAt ?? Date()
        )
        ledger.executionGeneration = prior?.executionGeneration
        ledger.userRowID = prior?.userRowID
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
                submissionID: submissionID)
            clearPendingDeliveryMark(entry: userEntry)
            return .accepted
        }
        appState.startGatewaySyncIfNeeded()
        // 发送在调用内等恢复即发（抄 HQ waitPublished
        // ≤60 秒）：连接恢复 publish 即唤醒同一次
        // 调用发出，删旧 8 秒干等→停泊→15 秒钟。
        // 等满/已知必死才停泊，同键续投安全，恢复
        // 信号踢泵续发。
        guard await appState.gatewaySync.waitReady() else {
            appState.runLedger.remove(userEntryID: userEntry.id)
            userEntry.markPendingSend(in: modelContext)
            return .offlineParked
        }
        guard !Task.isCancelled, owner == appState.accountGeneration else {
            markLedgerStopRequested(userEntryID: userEntry.id)
            return .stopped
        }
        // 存量会话不按前缀预判只读：2026-12-12 NAS
        // 实测 oneday-main-*（api_server 建、有历史）
        // 可直接续写，import 落行（空/带种子皆然）才
        // 拒 session_read_only。旧口径见 oneday- 就
        // 预切换，把可写主线无故换新会话、上下文截断
        // 成 16000 字种子。现行：先投原会话，吃
        // session_read_only 拒绝再走 API 边同 id 首轮
        // （下方 refused 分支，先生令主线不新开）；
        // 附件暂存失败同理走 API 边原始带入。
        var didAPIFirstTurn = false
        var attached: GatewaySyncClient.AttachedSession
        // 暖连接删强制快照往返（2026-12-12 发送慢
        // 专题⑥，HQ submit 前无快照这一记同口径）：
        // attach 缓存命中即直行，暖连接纯文本由
        // resume+submit 两记串行往返减为 submit 一
        // 记。新鲜度分工：忙闲以本地账本在飞为准
        // （otherInFlight），缓存 running 只作参考；
        // steer/interrupt 内部自带一记 refreshSnapshot
        // 取新鲜代次（忙时双跑收为一遍）；缓存判闲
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
            switch await appState.gatewaySync.attachOutcome(
                storedSessionID: sessionID) {
            case .attached(let session):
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
                message: "这个会话在服务器上已无法继续（\(refusal.code)），这条没发出去。请新建会话后重发。")
            return .rejected
        case .unknown:
            // 传输未知：停泊带钟重试，同键续投安全
            appState.runLedger.remove(userEntryID: userEntry.id)
            userEntry.markPendingSend(in: modelContext)
            return .offlineParked
            }
        }
        ledger.executionGeneration = attached.generation
        appState.runLedger.upsert(ledger)
        // 附件：图片 attach_bytes 后结构化直带；非图片
        // 文件走官方 file.attach 暂存、@file: 引用进
        // api_text（结构化 attachments 带文件必吃
        // 4001，NAS v1.0.2 实测，见 GatewaySyncClient
        // attachFile）。暂存失败有声停发，不静默丢文件
        var attachments: [CanonicalAttachment] = []
        var fileRefs: [String] = []
        // 暂存失败先判只读存量：file.attach 在只读
        // 会话必拒 session_read_only（实测），走 API
        // 边同 id 首轮原始带入，不切新会话、不丢附件
        while true {
            attachments = []
            fileRefs = []
            var stageFailed = false
            for path in filePaths {
                if let ref = await appState.gatewaySync.attachFile(
                    storedSessionID: sessionID, path: path) {
                    fileRefs.append(ref)
                } else { stageFailed = true }
            }
            for image in images {
                if let uploaded = await appState.gatewaySync
                    .attachImageBytes(
                        storedSessionID: sessionID,
                        base64: image.base64EncodedString()) {
                    attachments.append(uploaded)
                } else { stageFailed = true }
            }
            if !stageFailed { break }
            // 暂存失败（只读存量必拒 session_read_only，
            // 实测）：不切新会话，用户本条连同原始附件
            // 走 API 边同 id 首轮（图片多模态直带、文件
            // @file: 引用进文本，见 performAPIFirstTurn）
            return await performAPIFirstTurn(
                thread: thread, tail: tail,
                sessionID: sessionID, userEntry: userEntry,
                submissionID: submissionID,
                instructions: instructions,
                model: modelName, provider: choice.providerField,
                images: images, filePaths: filePaths)
        }
        let otherInFlight = appState.runLedger.entries(forThreadID: thread.id)
            .contains { $0.userEntryID != userEntry.id.uuidString }
        var busy = attached.running || otherInFlight
        // steer 未知停泊对账（派活双跑批）：上轮 steer
        // 回执丢失的条目，续投前先 transcript 对账——
        // 已吸收认账收口、证明未吸收才放行、判不清继
        // 续停泊。不许跳过对账直接再 steer/submit，
        // 那是同一句跑两遍的双跑口
        if BusyModeStore.isSteerUnknown(userEntry.id) {
            let messages = try? await appState.performAdmin { client, cfg in
                try await client.sessionMessages(
                    config: cfg, id: sessionID
                )
            }
            switch SteerUnknownReconcile.decision(
                messages: messages, text: tail.content,
                entryCreatedAt: userEntry.createdAt,
                targetBusy: busy
            ) {
            case .absorbed:
                BusyModeStore.setSteerUnknown(false, for: userEntry.id)
                appState.runLedger.remove(userEntryID: userEntry.id)
                BusyModeStore.setBadge(.steered, for: userEntry.id)
                userEntry.markSendState(.delivered, in: modelContext)
                appState.outboxRetry.clear(entryID: userEntry.id)
                return .accepted
            case .park:
                appState.runLedger.remove(userEntryID: userEntry.id)
                userEntry.markPendingSend(in: modelContext)
                return .steerUnknownParked
            case .notAbsorbed:
                BusyModeStore.setSteerUnknown(false, for: userEntry.id)
            }
        }
        if busy, busyMode == .steer, attachments.isEmpty, fileRefs.isEmpty {
            let outcome = await appState.gatewaySync.steer(
                storedSessionID: sessionID, text: tail.content,
                generation: attached.generation)
            switch outcome {
            case .absorbed:
                appState.runLedger.remove(userEntryID: userEntry.id)
                BusyModeStore.setBadge(.steered, for: userEntry.id)
                userEntry.markSendState(.delivered, in: modelContext)
                appState.outboxRetry.clear(entryID: userEntry.id)
                showNotice(
                    L10n.string("当前任务已接收插话"),
                    tier: .brief
                )
                return .accepted
            case .unknown:
                // 回执丢失、可能已吸收：停泊对账，不许
                // 换路排队 submit 重发同一句（旧口径落
                // 回排队＝已吸收时双跑）。标记跨进程，
                // 泵排钟续投时先过上方对账门
                BusyModeStore.setSteerUnknown(true, for: userEntry.id)
                appState.runLedger.remove(userEntryID: userEntry.id)
                userEntry.markPendingSend(in: modelContext)
                showNotice(
                    L10n.string("插话结果未确认，已停泊对账，不会重复发送"),
                    tier: .brief
                )
                return .steerUnknownParked
            case .notAbsorbed:
                // 证明未吸收（拒绝/没发出去）：落回排
                // 队提交不双跑，徽标明示降级
                BusyModeStore.setBadge(.degradedQueue, for: userEntry.id)
            }
        } else if busy, busyMode == .steer {
            // 带附件 steer 不吸收、实际排队：徽标明示
            // 降级，不许静默（菜单侧已禁用插话项，点按
            // 默认 steer 走到这里靠徽标交代）
            BusyModeStore.setBadge(.degradedQueue, for: userEntry.id)
        }
        if busy, busyMode == .interrupt {
            let interrupted = await appState.gatewaySync.interrupt(
                storedSessionID: sessionID,
                generation: attached.generation, holdQueue: false)
            if interrupted {
                BusyModeStore.setBadge(.interrupted, for: userEntry.id)
                showNotice(L10n.string("已打断上一轮"), tier: .brief)
            } else {
                // 没打断成不许假报：降级排队并明说
                BusyModeStore.setBadge(.degradedQueue, for: userEntry.id)
                showNotice(
                    L10n.string("未能打断上一轮，这条已排队"),
                    tier: .brief)
            }
        }
        // 停止后 held 队列靠下一次 submit 放行（真服
        // 实测：submit 后 queue_held 转 false、held
        // 条目先行）。本地 held 标记同步清掉，否则
        // 消费环队首被 held 挡死、服务端跑完本地
        // 永不落定
        for var held in appState.runLedger
            .entries(forThreadID: thread.id)
        where held.queueHeld
            && held.userEntryID != userEntry.id.uuidString {
            held.queueHeld = false
            appState.runLedger.upsert(held)
        }
        var attempt = 0
        while true {
            attempt += 1
            let apiTextParts = [instructions]
                .compactMap { $0 }.filter { !$0.isEmpty }
            var apiTextOrNil = apiTextParts.isEmpty ? nil
                : apiTextParts.joined(separator: "\n\n")
                    + "\n\n" + tail.content
            if !fileRefs.isEmpty {
                let refs = fileRefs.joined(separator: "\n")
                apiTextOrNil = (apiTextOrNil ?? tail.content)
                    + "\n\n" + refs
            }
            let outcome = await appState.gatewaySync.submit(
                storedSessionID: sessionID,
                submissionID: submissionID,
                text: tail.content, apiText: apiTextOrNil,
                model: modelName, provider: choice.providerField,
                queued: busy, attachments: attachments)
            if Task.isCancelled {
                markLedgerStopRequested(userEntryID: userEntry.id)
                return .stopped
            }
            switch outcome {
            case .admission(let admission):
                ledger.runID = admission.admissionID
                ledger.executionGeneration = admission.generation
                    ?? attached.generation
                ledger.userRowID = admission.userRowID
                // receipt 不带 queue_held、submit 本身
                // 放行 held：新条目恒非 held
                ledger.queueHeld = false
                appState.runLedger.upsert(ledger)
                switch admission.presentation {
                case .bound(let rowID):
                    if let numeric = Int(rowID),
                       userEntry.serverRowID == nil {
                        userEntry.serverRowID = numeric
                        try? modelContext.save()
                    }
                    markAcceptedEntryAccepted(
                        thread: thread,
                        userEntryID: userEntry.id.uuidString,
                        submissionID: submissionID)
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
                // 只读存量同 id 续用（先生令主线不新开）：
                // 用户本条走 API 边首轮补 binding，之后
                // canonical 同 id；附件原始带入不重暂存
                if refusal.code == "session_read_only",
                   !didAPIFirstTurn {
                    didAPIFirstTurn = true
                    return await performAPIFirstTurn(
                        thread: thread, tail: tail,
                        sessionID: sessionID, userEntry: userEntry,
                        submissionID: submissionID,
                        instructions: instructions,
                        model: modelName,
                        provider: choice.providerField,
                        images: images, filePaths: filePaths)
                }
                // 同键异载荷冲突：原提交其实已被受理
                // （编辑/换模型重发），快照 pending 按
                // input_id 绑回原 admission 交消费环，
                // 不许钉死失败态手点重发恒冲突
                if refusal.code == "admission_conflict",
                   let snapshot = await appState.gatewaySync
                    .refreshSnapshot(storedSessionID: sessionID),
                   let pending = snapshot.pending.first(where: {
                       $0.submissionID == submissionID
                   }) {
                    ledger.runID = pending.admissionID
                    ledger.queueHeld = snapshot.queueHeld
                    ledger.executionGeneration =
                        pending.generation ?? snapshot.generation
                    appState.runLedger.upsert(ledger)
                    markAcceptedEntryAccepted(
                        thread: thread,
                        userEntryID: userEntry.id.uuidString,
                        submissionID: submissionID)
                    clearPendingDeliveryMark(entry: userEntry)
                    return .accepted
                }
                // 4009 busy 是受理前拒绝：缓存判闲但
                // 服务端实忙的纠正点（⑥删强制快照的
                // 兜底）——首吃 4009 当场刷一记快照、
                // 改 queued 同键重投（排队受理，不盲
                // 等）；已 queued 仍 4009 才有界重试
                if refusal.code == "4009", !busy {
                    busy = true
                    if let fresh = await appState.gatewaySync
                        .refreshSnapshot(
                            storedSessionID: sessionID) {
                        attached = fresh
                        ledger.executionGeneration =
                            fresh.generation
                        appState.runLedger.upsert(ledger)
                    }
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
                // 同 submission_id 重发只回同一 admission
                if attempt <= 2 {
                    try? await Task.sleep(for: .seconds(
                        RetryBackoff.delay(
                            afterFailure: attempt,
                            jitterUnit: Double.random(in: 0...1))))
                    continue
                }
                // 受理未知：停泊交泵同键续投（只回同一
                // admission），带唤醒钟，不静默转圈
                appState.runLedger.remove(userEntryID: userEntry.id)
                userEntry.markPendingSend(in: modelContext)
                return .offlineParked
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
        if let existing = userEntry.clientMessageID {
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
        let started = sendDeliveryStartedAt[entry.id] ?? Date()
        let delay = started
            .addingTimeInterval(SendingLabelPolicy.wakeSeconds)
            .timeIntervalSinceNow
        guard delay > 0 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            sendingLabelWakeEpoch += 1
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
                drivingRunToken = nil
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
    /// 驱动后本条仍在账（对账预算耗尽未落定/App 级
    /// 对账认领中）即停环并排 30 秒唤醒钟续驱：旧
    /// 口径留待回前台/进线程偶然触发，用户停在同一
    /// 线程看长任务时 10 分钟后前台驱动永久停止；
    /// 排钟不空转（30 秒一拍、落定摘账即不再排）
    func runConsumerLoop() async {
        while !Task.isCancelled {
            guard scenePhase == .active,
                  let thread = currentThread,
                  let head = appState.runLedger.entries(
                      forThreadID: thread.id
                  ).first, !head.queueHeld
            else { return }
            await driveAcceptedTurn(
                thread: thread, entry: head
            )
            if let uid = UUID(uuidString: head.userEntryID),
               appState.runLedger.entry(
                   forUserEntryID: uid
               ) != nil {
                if !Task.isCancelled {
                    armOutboxWake(
                        Date().addingTimeInterval(30),
                        threadID: thread.id
                    )
                }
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
                userEntryID: entry.userEntryID,
                submissionID: entry.idempotencyKey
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
                // 思考可挂正文/工具/纯思考载体任一形态，
                // 按落盘序在宿主条目前回填
                if !restoredThinking,
                   let reasoning = partial.reasoning,
                   !reasoning.isEmpty {
                    restored.append(.thinking(reasoning))
                    restoredThinking = true
                }
                if partial.role == "tool",
                   let card = partial.toolCard {
                    restored.append(.tool(
                        card,
                        interactive: Self
                            .isUserFacingInteractiveToolCard(card)
                    ))
                } else if partial.role == "assistant", partial.turnPartRole != "partialFile",
                          !partial.content.isEmpty {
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
              let admissionID = ledgerEntry.runID
        else { return }
        let entryID = entry.id
        let sessionID = ledgerEntry.sessionID
        // 先确认服务端取消再删本地：旧口径 fire-and-
        // forget 先删，取消失败/已开跑（cancel 回
        // started 不取消，实测）时服务端照跑、本地
        // 条目已没，回复成孤儿
        Task { @MainActor in
            let cancelled = await appState.gatewaySync.cancelQueued(
                storedSessionID: sessionID, admissionID: admissionID)
            guard cancelled else {
                ChatDiagTrace.record(
                    "withdraw_cancel_failed: admission \(admissionID) "
                        + "entry \(entryID.uuidString)")
                showNotice(
                    L10n.string("这条已开始处理，没能撤回"),
                    tier: .brief)
                kickConsumer()
                return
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
            if let live = thread.entries.first(
                where: { $0.id == entryID }) {
                modelContext.delete(live)
                try? modelContext.save()
            }
            kickSubmitPump(thread: thread)
            kickConsumer()
        }
    }

    /// 发件箱触发口（台账 154／G-04）：回前台/网络
    /// 恢复/切线程/进页四处同调本口。§451 起 drain
    /// 退役投递职责（旧 drainOutboxLoop 的串行派发
    /// 整条删除）——本口只剩记账卫生＋踢提交泵/消
    /// 费环：投递归泵（落盘即提交、严格保序）、已
    /// 受理轮次的驱动归消费环。
    ///
    /// 关键：缺登录态时绝不静默放弃——先静默恢复会话再踢泵。
    /// 否则会出现「管理面读取全绿、消息永远不发到服务器」
    /// （泵 guard 直接 return，本地只剩灰色时钟）。
    func drainOutboxIfNeeded() {
        guard !appState.isDemo, appState.config != nil,
              let thread = currentThread
        else { return }
        Task { @MainActor in
            if (appState.apiKey ?? "").isEmpty && !appState.hasDashboardAuth {
                _ = await appState.refreshGatewayAPIKeySilentlyIfPossible()
            }
            let ready = !(appState.apiKey ?? "").isEmpty || appState.hasDashboardAuth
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
        // 旧工单/旧泵标记清理（发送中残留治本）：
        // 条目已送达/已失败/已不存在的工单与泵标记
        // 当场摘除，头部发送中只认真在飞
        let liveEntryIDs = Set(thread.entries.compactMap {
            entry -> UUID? in
            guard !entry.sendFailed,
                  entry.sendState != .delivered,
                  entry.sendState != .accepted,
                  entry.sendState != .failed
            else { return nil }
            return entry.id
        })
        submitJobs = submitJobs.filter {
            liveEntryIDs.contains($0.key)
        }
        // 泵标记只摘已终局/已消失条目（accepted 在飞
        // 收尾不摘，防提交段守卫误判停止）
        let pumpLiveIDs = Set(thread.entries.compactMap {
            entry -> UUID? in
            guard !entry.sendFailed,
                  entry.sendState != .delivered,
                  entry.sendState != .failed
            else { return nil }
            return entry.id
        })
        pumpInFlightEntryIDs.formIntersection(pumpLiveIDs)
        // 存量双份清理（2026-12-12）：失败份与已送
        // 达同文份并排＝双投残留，删失败份留送达
        // 份；判定单源 DuplicateSendCleanup
        let userEntries = thread.sortedEntries
            .filter { $0.role == "user" }
        let removeIDs = Set(DuplicateSendCleanup
            .failedIDsToRemove(entries: userEntries.map {
                .init(
                    id: $0.id.uuidString, content: $0.content,
                    isFailed: $0.sendFailed,
                    isDelivered: $0.sendState == .delivered
                        || $0.serverRowID != nil,
                    createdAt: $0.createdAt.timeIntervalSince1970)
            }))
        if !removeIDs.isEmpty {
            for entry in userEntries
            where removeIDs.contains(entry.id.uuidString) {
                appState.runLedger.remove(userEntryID: entry.id)
                appState.outboxRetry.clear(entryID: entry.id)
                FirstTurnOwedStore.clear(entry.id)
                modelContext.delete(entry)
            }
            try? modelContext.save()
        }
    }

    /// 提交段孤儿浮现（DESIGN §336）：状态 sending
    /// 但 run 账本无此轮的条目——落账与提交之间极
    /// 小窗口内进程身亡/覆盖升级所致。折回待发巷
    /// 由提交泵自动续投：submission_id=
    /// clientMessageID 同键重投只回同一 admission
    ///（与对账链无 admission 同键重投同口径），不
    /// 双跑。旧版打人工接管标记钉死等手点、界面
    /// 无区别呈现＝无限「等待发送」，已废。有账本
    /// 在飞或正在驱动的 sending 不在此列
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

    /// 演示模式：种子对话的最后一句用户消息由本地
    /// 定稿流回完，不碰账本、网络与 transcript。
    /// 正常模式直接返回，零影响。
    func startDemoStreamIfNeeded() async {
        guard DemoMode.current.isDemo, !demoStreamStarted else {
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
        streamingText = ""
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

    /// Canonical 事件订阅：part 事件驱动直播 fold
    /// （OrderedTurnParts 唯一 fold），终态看
    /// message.complete / session.info running=false。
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
        guard hangBudgetSeconds > 0, !demoMode else { return .endedIdle }
        let worker = Task { @MainActor in
            await self.consumeCanonicalEvents(thread: thread, entry: entry)
        }
        let watchdog = Task { @MainActor in
            try? await Task.sleep(for: .seconds(hangBudgetSeconds))
            worker.cancel()
        }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: { worker.cancel() }
        watchdog.cancel()
        return result
    }

    private func consumeCanonicalEvents(
        thread: ChatThread, entry: RunLedgerEntry
    ) async -> FollowEventsOutcome {
        if appState.liveActivityPhrase == nil
            || appState.liveActivityPhrase?.isEmpty == true {
            appState.liveActivityPhrase = "处理中"
        }
        guard let admissionID = entry.runID else { return .endedIdle }
        appState.startGatewaySyncIfNeeded()
        _ = await appState.gatewaySync.attach(
            storedSessionID: entry.sessionID)
        let owner = appState.accountGeneration
        var received = false
        var lastDeltaSegment: Int?
        var liveToolStack: [(id: String, phrase: String, category: ToolCardCategory)] = []
        // approval/clarify server request 与事件流并行接
        let requestTask = Task { @MainActor in
            for await request in appState.gatewaySync
                .canonicalServerRequests(storedSessionID: entry.sessionID) {
                if Task.isCancelled { return }
                self.handleCanonicalServerRequest(
                    request, thread: thread, entry: entry)
            }
        }
        defer { requestTask.cancel() }
        for await event in appState.gatewaySync.canonicalEvents(
            storedSessionID: entry.sessionID, admissionID: admissionID) {
            if Task.isCancelled || owner != appState.accountGeneration
                || currentThreadID != thread.id
                || activeRunUserEntryID != entry.userEntryID { break }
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
            if let generation = event.generation,
               var ledger = appState.runLedger.entry(
                   forUserEntryID: UUID(uuidString: entry.userEntryID) ?? UUID()) {
                if ledger.executionGeneration != generation {
                    ledger.executionGeneration = generation
                    appState.runLedger.upsert(ledger)
                }
            }
            if let rowID = event.userRowID,
               let userEntry = thread.entries.first(
                   where: { $0.id.uuidString == entry.userEntryID }),
               userEntry.serverRowID == nil, let numeric = Int(rowID) {
                userEntry.serverRowID = numeric
                try? modelContext.save()
            }
            guard let envelope = event.envelope else {
                if event.type == "session.info", event.running == false,
                   event.admissionID == admissionID {
                    runMachine.apply(.statusTerminal(
                        terminalStatusHint?.status ?? .completed))
                    // 同终局帧口径：running=false 即
                    // 同步落定，不等 transcript 对账
                    flushStreamPublish()
                    settleRunFromStatusOutput(
                        thread: thread, entry: entry)
                    return .received
                }
                continue
            }
            switch envelope.event {
            case .contentDelta(let delta):
                if !delta.isEmpty {
                    // 段号递增＝新段（interim/工具后）：
                    // 先封旧段，offset 归零才不误剪
                    if let seg = envelope.deltaSegment {
                        if let last = lastDeltaSegment, seg != last {
                            sealStreamSegment()
                        }
                        lastDeltaSegment = seg
                    }
                    liveTurnStore.appendTextDelta(
                        delta, now: Self.liveNow,
                        phase: envelope.textPhase,
                        offset: envelope.deltaOffset)
                    offerStreamPublish()
                    noteRunReplying(toolsIdle: liveToolStack.isEmpty)
                }
            case .interim(let text):
                liveTurnStore.applyInterim(text, now: Self.liveNow)
                flushStreamPublish()
            case .interimBoundary:
                sealStreamSegment()
            case .reasoningDelta(let text):
                // 增量续段追加（照 HQ onDelta reasoning）
                if reasoningStartedAt == nil {
                    reasoningStartedAt = Date()
                }
                liveTurnStore.appendThinking(
                    text, now: Self.liveNow)
                if liveToolStack.isEmpty,
                   activeRunApproval == nil, activeRunClarify == nil {
                    setLivePhrase("思考中")
                }
            case .reasoningAvailable(let text):
                // 全量快照：本步无正文时整段替换（照 HQ）
                if reasoningStartedAt == nil {
                    reasoningStartedAt = Date()
                }
                liveTurnStore.applyReasoningAvailable(
                    text, now: Self.liveNow)
                if liveToolStack.isEmpty,
                   activeRunApproval == nil, activeRunClarify == nil {
                    setLivePhrase("思考中")
                }
            case .toolStarted(let id, let name, let preview):
                appendLiveToolCard(id: id, name: name, preview: preview)
                let phrase = Self.liveToolActivityPhrase(
                    toolName: name, preview: preview)
                let category = ToolCardClassifier.category(forToolName: name)
                liveToolStack.append((id: id, phrase: phrase, category: category))
                appState.showLiveTool(
                    liveToolStack.count > 1
                        ? "\(phrase) · \(liveToolStack.count)项" : phrase,
                    category: category)
            case .toolCompleted(let id, let name, let preview, let failed):
                completeLiveToolCard(
                    id: id, name: name, preview: preview, failed: failed)
                liveToolStack.removeAll { $0.id == id }
                if let top = liveToolStack.last {
                    appState.showLiveTool(
                        liveToolStack.count > 1
                            ? "\(top.phrase) · \(liveToolStack.count)项" : top.phrase,
                        category: top.category)
                } else if activeRunApproval == nil, activeRunClarify == nil {
                    appState.liveActivityPhrase = "整理结果"
                }
                if Self.isIdentityMutatingTool(name, preview: preview) {
                    Task { await appState.refreshIdentitySurfaces(force: true) }
                }
            case .approvalRequest(let prompt):
                if activeRunApproval?.requestID != prompt.requestID {
                    sealStreamSegment()
                }
                appState.runLedger.setApproval(
                    prompt, runID: admissionID, sequence: envelope.seq)
                appState.liveActivityPhrase = "需要批准"
                Haptics.impact(.medium)
            case .approvalResponded(let requestID, let choice):
                if let id = requestID ?? activeRunApproval?.requestID {
                    let confirmed = choice.flatMap {
                        ["once", "session", "always", "deny"].contains($0)
                            ? $0 : nil
                    }
                    let snapshot = appState.hubLiveToolApprovals.first {
                        $0.runID == admissionID && $0.id == id
                    } ?? ExecApprovalRecord(
                        requestID: id, runID: admissionID,
                        sessionID: entry.sessionID, answerable: false)
                    appState.clearHubLiveToolApproval(
                        requestID: id, runID: admissionID,
                        sequence: envelope.seq,
                        decidedChoice: confirmed,
                        confirmedRecord: snapshot)
                }
            case .clarifyRequest(let prompt):
                if activeRunClarify?.requestID != prompt.requestID {
                    sealStreamSegment()
                }
                activeRunClarify = prompt
                appState.liveActivityPhrase = "等待选择"
                Haptics.impact(.light)
            case .clarifyResponded:
                activeRunClarify = nil
            case .filePart(let part):
                liveTurnStore.appendFile(part, now: Self.liveNow)
            case .terminal(let kind, let output):
                appState.runLedger.clearApproval(
                    runID: admissionID, sequence: envelope.seq)
                appState.liveActivityPhrase = nil
                activeRunClarify = nil
                terminalOutputHint = output
                if kind == .completed {
                    if let output, !output.isEmpty {
                        liveTurnStore.applyTerminalOutput(
                            output, now: Self.liveNow)
                    }
                    liveTurnStore.settle(now: Self.liveNow)
                } else {
                    liveTurnStore.closeAll(now: Self.liveNow)
                }
                flushStreamPublish()
                runMachine.apply(.statusTerminal(kind))
                // 结束时序治本（2026-12-12，照 HQ）：
                // 终局帧到达即同步落定——思考行结束
                // 态、震动、直播行退场同帧完成，字完
                // 即结束即震。旧口径终局只定格直播，
                // 落定等对账环拉 transcript（重试
                // 5×1s＋往返），字都出完了还挂约
                // 2 秒才结束震动。transcript 降为事
                // 后校正：applySettledTurn 末尾 1 秒
                // syncTail 尾读补服务端行号/收敛，
                // 同 HQ complete 同步封口＋1.2 秒尾
                // 读不对账门控。账本已摘，对账环见
                // 账空即退，不双落定
                settleRunFromStatusOutput(
                    thread: thread, entry: entry)
                return .received
            case .other:
                break
            }
        }
        guard !Task.isCancelled, owner == appState.accountGeneration,
              currentThreadID == thread.id else { return .endedIdle }
        if !runMachine.isSettled,
           case .generating(_) = runMachine.phase {
            runMachine.apply(.streamLost)
            flushStreamPublish()
            persistRunPartials(thread: thread)
            if activeRunApproval == nil, activeRunClarify == nil {
                appState.liveActivityPhrase = nil
            }
        }
        return received ? .received : .endedIdle
    }

    /// approval/clarify server request -> 既有卡面 prompt。
    func handleCanonicalServerRequest(
        _ request: GatewaySyncClient.CanonicalServerRequest,
        thread: ChatThread, entry: RunLedgerEntry
    ) {
        let params = request.params
        let generation = entry.executionGeneration
            ?? appState.gatewaySync.attachedSession(
                storedSessionID: entry.sessionID)?.generation
        if request.method == "approval" {
            guard let requestID = params["request_id"] as? String,
                  let admissionID = entry.runID else { return }
            let prompt = RunApprovalPrompt(
                requestID: requestID,
                command: params["command"] as? String ?? "",
                description: params["description"] as? String
                    ?? "需要你确认执行此操作",
                choices: params["choices"] as? [String]
                    ?? ["once", "session", "deny"],
                executionGeneration: generation)
            if activeRunApproval?.requestID != requestID {
                sealStreamSegment()
            }
            appState.runLedger.setApproval(prompt, runID: admissionID)
            appState.liveActivityPhrase = "需要批准"
            Haptics.impact(.medium)
        } else if request.method == "clarify" {
            let questions = params["questions"] as? [[String: Any]] ?? []
            guard let first = questions.first,
                  let qid = first["qid"] as? String else { return }
            let prompt = RunClarifyPrompt(
                requestID: qid,
                question: first["question"] as? String ?? "",
                options: first["choices"] as? [String] ?? [],
                executionGeneration: generation)
            if activeRunClarify?.requestID != qid {
                sealStreamSegment()
            }
            activeRunClarify = prompt
            if let admissionID = entry.runID {
                appState.runLedger.setClarify(
                    prompt, runID: admissionID)
            }
            appState.liveActivityPhrase = "等待选择"
            Haptics.impact(.light)
        }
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

    /// Canonical 对账：receipt 查账定命运、事件流直播、
    /// transcript 落定成品。未知态 resolve_unknown 放行
    /// FIFO；无 admission 同 submission_id 重投取回。
    /// 预算耗尽留账下次续，不报错不重发新键。
    func reconcileRun(
        thread: ChatThread, entry: inout RunLedgerEntry,
        demoMode: Bool, subscribeFirst: Bool = false
    ) async {
        appState.claimForegroundRun(threadID: thread.id)
        defer { appState.releaseForegroundRun(threadID: thread.id) }
        guard let entryID = UUID(uuidString: entry.userEntryID),
              appState.runLedger.entry(forUserEntryID: entryID) != nil,
              !demoMode, appState.config != nil
        else { return }
        if entry.queueHeld { return }
        if runMachine.phase == .unknown {
            runMachine.apply(.foregrounded)
        }
        appState.startGatewaySyncIfNeeded()
        _ = await appState.gatewaySync.waitReady(seconds: 5)
        // 无 admission：同键重投（exactly-once 取回，不双跑）
        if entry.runID == nil {
            guard let userEntry = thread.entries.first(
                where: { $0.id.uuidString == entry.userEntryID })
            else {
                appState.runLedger.remove(userEntryID: entryID)
                finishRunPresentation(failed: false)
                return
            }
            let text = MessageQuote.outgoingContent(
                userText: userEntry.content, quote: userEntry.quote,
                sourceQuote: userEntry.sourceQuote)
            let outcome = await performSubmit(
                thread: thread,
                tail: ChatMessage(role: "user", content: text),
                sessionID: entry.sessionID, userEntry: userEntry,
                instructions: entry.instructions, busyMode: .queue,
                images: userEntry.allImageDatas,
                filePaths: userEntry.remoteFilePaths)
            guard outcome == .accepted,
                  let refreshed = appState.runLedger.entry(
                      forUserEntryID: entryID),
                  refreshed.runID != nil
            else { return }
            entry = refreshed
            runMachine.apply(.submitAccepted)
            markAcceptedEntryAccepted(
                thread: thread, userEntryID: entry.userEntryID,
                submissionID: entry.idempotencyKey)
        }
        if entry.stopRequested {
            _ = await appState.gatewaySync.interrupt(
                storedSessionID: entry.sessionID,
                generation: entry.executionGeneration,
                holdQueue: true)
        }
        let deadline = Date().addingTimeInterval(600)
        while !runMachine.isSettled, Date() < deadline {
            if Task.isCancelled { return }
            // receipt 查账与事件订阅并行（2026-12-12
            // 发送慢专题⑥）：旧口径先串行一记 receipt
            // RPC 才订阅，首字呈现被查账往返挡一拍
            // （事件虽在 eventBuffer 缓冲、订阅后回
            // 放不丢，但上屏时刻被推迟）。现先起
            // follow 订阅直播+回放，再并发等 receipt；
            // receipt 判终局/未知时取消 follow 并等它
            // 收尾后单点 settle（follow 本身不落定
            // transcript，不双 settle），queued/
            // started/steered 则继续等 follow 结果，
            // 与旧串行口径同命运、只省一记串行等待
            let entrySnapshot = entry
            let followTask = Task { @MainActor in
                await followRunEvents(
                    thread: thread, entry: entrySnapshot,
                    demoMode: false,
                    hangBudgetSeconds: subscribeFirst
                        ? ClientRunHangPolicy
                            .followWindowSeconds : 30)
            }
            var receipt: CanonicalAdmission?
            if let admissionID = entry.runID {
                receipt = await appState.gatewaySync.receipt(
                    storedSessionID: entry.sessionID,
                    admissionID: admissionID)
            }
            if Task.isCancelled {
                followTask.cancel()
                return
            }
            if let admissionID = entry.runID, let receipt {
                entry.executionGeneration = receipt.generation
                    ?? entry.executionGeneration
                entry.userRowID = receipt.userRowID ?? entry.userRowID
                // receipt 不带 queue_held（实测字段表）：
                // held 只归快照/停止/放行三处写，旧口径
                // 在此覆写 false 会把 park 队列误放行
                appState.runLedger.upsert(entry)
                switch receipt.status {
                case .terminal, .cancelled:
                    followTask.cancel()
                    _ = await followTask.value
                    // 终局帧已同步落定摘账则不二次落定
                    if appState.runLedger.entry(
                        forUserEntryID: entryID) == nil {
                        return
                    }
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
                        if Task.isCancelled { return }
                    }
                    settleRunFromStatusOutput(thread: thread, entry: entry)
                    return
                case .unknown:
                    followTask.cancel()
                    _ = await followTask.value
                    _ = await appState.gatewaySync.resolveUnknown(
                        storedSessionID: entry.sessionID,
                        admissionID: admissionID,
                        generation: receipt.generation
                            ?? entry.executionGeneration)
                    if await settleRunFromTranscript(
                        thread: thread, entry: entry) { return }
                    _ = recordMissingRunVisit(
                        thread: thread, entry: &entry, demoMode: false)
                    return
                case .queued, .started, .steered:
                    break
                }
            }
            let outcome = await withTaskCancellationHandler {
                await followTask.value
            } onCancel: {
                followTask.cancel()
            }
            if Task.isCancelled { return }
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
                    if Task.isCancelled { return }
                }
                settleRunFromStatusOutput(thread: thread, entry: entry)
                return
            }
            if outcome == .received {
                // 收到帧≠已终局：断线中段流结束同样
                // received，旧口径在此拿半截当成品
                // 落定删账，服务端真完成成孤儿。回
                // receipt 查账续环（稍歇防回放忙转）
                try? await Task.sleep(for: .seconds(1))
                continue
            }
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
            // 失败段服务端没带思考/工具时，直播过程
            // 补齐（照 HQ error 保留 thought/步）
            if complete.reasoning == nil,
               !liveTurnStore.turnParts.reasoningText.isEmpty {
                complete.reasoning =
                    liveTurnStore.turnParts.reasoningText
            }
            if complete.toolCards.isEmpty {
                complete.toolCards = liveTurnStore.toolCards
            }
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
            let liveReasoning =
                liveTurnStore.turnParts.reasoningText
            if !appState.isDemo, let config = appState.config {
                let failed = SettledRunTurn(found: true, toolCards: liveTurnStore.toolCards,
                    reasoning: liveReasoning.isEmpty ? nil : liveReasoning,
                    finalText: nil, failed: true, failureText: terminalStatusHint?.error)
                appState.sharedLedgerStore().archive(entry, settled: failed, status: .failed, config: config)
            }
            // 失败轮保留思考/工具/已流正文（照 HQ）：
            // 半截思考与直播思考合并后整段入账，
            // 再删半截副本防双份
            let mergedReasoning = TurnProcessPreservation
                .mergedReasoning(
                    settled: liveReasoning,
                    partial: TurnProcessPreservation
                        .partialReasoning(
                            in: thread,
                            ownerID: entry.userEntryID))
            let liveCards = liveTurnStore.toolCards
            let liveTexts = liveTurnStore.fullTextSegments
            deleteTurnPartialEntries(
                thread: thread, entry: entry
            )
            TurnProcessPreservation.insertProcessEntries(
                thread: thread,
                ownerID: UUID(uuidString: entry.userEntryID),
                toolCards: liveCards, texts: liveTexts,
                reasoning: mergedReasoning,
                context: modelContext
            )
            try? modelContext.save()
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
        let liveReasoning = recovered.reasoningText
        var settled = SettledRunTurn(
            found: true, toolCards: liveTurnStore.toolCards,
            reasoning: liveReasoning.isEmpty ? nil : liveReasoning,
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
    func markAcceptedEntryAccepted(
        thread: ChatThread, userEntryID: String,
        submissionID: String? = nil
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
        var userEntry = thread.entries.first {
            $0.id.uuidString == resolvedEntryID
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
        guard let userEntry, userEntry.role == "user",
              userEntry.sendState != .delivered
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
        // 后用户亲手点开才重新记账。清账清行真正读的
        // expandedTurnStepKeys（旧口径清 rowStateLedger
        // 另一本账，直播展开恒带进落定）
        expandedTurnStepKeys.remove(
            Self.thinkingRowKey(token: entry.userEntryID)
        )
        expandedTurnStepKeys.remove(
            "activity-\(StreamingRowIdentity.streamRowKey(userEntryID: entry.userEntryID))"
        )
        var settled = settled
        // 半截思考先取数再删半截：与段思考合并，
        // 状态路后半截＋半截前半截拼齐
        let effectiveReasoning = TurnProcessPreservation
            .mergedReasoning(
                settled: settled.reasoning,
                partial: TurnProcessPreservation
                    .partialReasoning(
                        in: thread, ownerID: entry.userEntryID))
        settled.reasoning = effectiveReasoning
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
        // 空落定最后一道门：落定无正文/工具可替换时
        // 不许删半截（成功与失败同口径）——半截是已
        // 上屏过程的唯一副本，原地晋升为正式条目，
        // 尾对账再与服务端行收敛。删了不插＝回复/
        // 思考消失（2026-12-12）。
        var promotedPartials = false
        if settled.displayTexts.isEmpty,
           settled.toolCards.isEmpty {
            promotedPartials = TurnProcessPreservation
                .promotePartials(
                    in: thread, ownerID: entry.userEntryID)
            if promotedPartials {
                ChatDiagTrace.record(
                    "空落定晋升半截 run=\(entry.runID ?? "-")"
                )
            }
        } else {
            deleteTurnPartialEntries(
                thread: thread, entry: entry
            )
        }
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
            // 失败轮保留思考/工具/已流正文（照 HQ
            // complete status=error），失败标记另挂
            if promotedPartials {
                TurnProcessPreservation.attachReasoning(
                    effectiveReasoning, thread: thread,
                    ownerID: UUID(uuidString: entry.userEntryID),
                    context: modelContext
                )
            } else {
                TurnProcessPreservation.insertProcessEntries(
                    thread: thread,
                    ownerID: UUID(uuidString: entry.userEntryID),
                    toolCards: settled.toolCards,
                    toolCardDates: settled.toolCardDates,
                    texts: settled.displayTexts,
                    textRowIDs: settled.textOrigins.map(\.rowID),
                    reasoning: effectiveReasoning,
                    context: modelContext
                )
            }
            try? modelContext.save()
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
        // 步清 sendFailed 与 pending），队列态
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
        // 思考时长随条目落盘：只认思考部件区间和
        // （OrderedTurnParts.thinkingSeconds 单源，
        // 2026-12-12 先生亲审）。旧口径 reasoning-
        // StartedAt→落定整轮耗时冒充思考时长（无
        // 工具历史整轮标思考）整删；无思考部件回
        // nil，表头回落「已思考」不编秒数。排队/
        // 模型运行/整轮另记 TurnTiming 分账。
        let thinkingSeconds = liveTurnStore.thinkingSeconds(
            now: Self.liveNow
        )
        for (textIndex, text) in texts.enumerated() {
            let isFirst = textIndex == 0
            let isLast = textIndex == texts.count - 1
            // 双落定幂等：同服务端行已入账不重复插——
            // 重复钉桩条目后续被收敛删一留一，留错那
            // 份（无 owner 的历史份）位置/归属会漂，
            // 看着像回复消失。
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
            let assistantEntry = ChatEntry(
                role: "assistant", content: text,
                thread: thread,
                reasoning: isFirst ? effectiveReasoning : nil,
                reasoningSeconds: isFirst ? thinkingSeconds : nil
            )
            if landedAssistantEntry == nil {
                landedAssistantEntry = assistantEntry
            }
            assistantEntry.turnOwnerID = UUID(uuidString: entry.userEntryID)
            assistantEntry.turnPartRole = isLast ? "answer" : "narration"
            assistantEntry.serverRowID = settledRowID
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
        // 落定无正文只有工具卡时 reasoning 挂工具条
        // 目；首段双落定幂等跳过时补写到既有条目；
        // 都没有才建纯思考载体（旧口径三路全丢）
        TurnProcessPreservation.attachReasoning(
            effectiveReasoning, seconds: thinkingSeconds,
            thread: thread,
            ownerID: UUID(uuidString: entry.userEntryID),
            candidates: thread.entries.filter { candidate in
                candidate.role == "assistant"
                    && candidate.serverRowID != nil
                    && (settled.textOrigins.contains {
                        $0.rowID == candidate.serverRowID
                    } || settled.assistantRowID
                        == candidate.serverRowID)
            },
            context: modelContext
        )
        if !settled.toolCards.isEmpty || !texts.isEmpty
            || effectiveReasoning != nil {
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
        // 落定后尾对账兜底（2026-12-12 回复消失专
        // 项）：isStreaming 下降沿的 syncTailIfIdle
        // 常因 isDrivingRun 未复位被守卫跳过，落定
        // 若漏插条目要等切线程/回前台才补回。延迟
        // 一拍强制拉尾，服务端行缺本地即补插——回
        // 复刷新/重连仍在的最后一道保险。
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            syncTailIfIdle(force: true)
        }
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
        // 思考从部件取（各段按序合并），不再另设累积器
        let reasoningText = liveTurnStore.turnParts.reasoningText
        let endDate = Date()
        var ids: [UUID] = []
        var slot = 0
        let owner = activeRunUserEntryID.flatMap(UUID.init(uuidString:))
        var lastText: ChatEntry?
        var firstText: ChatEntry?
        var firstTool: ChatEntry?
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
            if firstTool == nil { firstTool = cardEntry }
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
            ids.append(fileEntry.id)
            fileEntry.turnOwnerID = owner
            fileEntry.turnPartRole = "partialFile"
        }
        func persistSegment(_ text: String) {
            let assistantEntry = ChatEntry(
                role: "assistant", content: text,
                thread: thread
            )
            assistantEntry.createdAt = endDate
                .addingTimeInterval(Double(slot) * 0.001)
            slot += 1
            modelContext.insert(assistantEntry)
            if firstText == nil { firstText = assistantEntry }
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
        // 思考挂载三形态（2026-12-12 半截三洞）：
        // 有正文挂首段；思考+工具无正文挂首个工具
        // 条目；纯思考建载体条目。文件先到不占挂载
        // 位（旧 insertedAssistant 置位即丢思考）
        if !reasoningText.isEmpty {
            if let host = firstText ?? firstTool {
                host.reasoning = reasoningText
            } else {
                let carrier = ChatEntry(
                    role: "assistant", content: "",
                    thread: thread, reasoning: reasoningText
                )
                carrier.createdAt = endDate
                    .addingTimeInterval(Double(slot) * 0.001)
                slot += 1
                modelContext.insert(carrier)
                ids.append(carrier.id)
                carrier.turnOwnerID = owner
                carrier.turnPartRole = "partialText"
            }
        }
        if !ids.isEmpty {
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
        // 胶囊名下活动短语同点清——不许等落定
        // defer；否则落定后几分钟仍挂「正在回复」
        appState.liveActivityPhrase = nil
        // 直播部件已随 resetStreamPresentation 整清，
        // 落定条目入列后无残留直播卡同屏
        activeRunClarify = nil
        // 第 93 条：封存段真值在装配器本体内，下
        // 一轮驱动起点归零，视图侧无镜像可清
    }

    /// 停止：本地终局优先呈现，服务端 session.interrupt
    /// hold_queue:true——排队条目 park 住等 Resume/下一次
    /// 发送放行，partial 只许 extend 已显示内容。
    func requestRunStop() {
        let hasLedger = currentThreadID
            .flatMap { appState.runLedger.entry(forThreadID: $0) } != nil
            || (activeRunThreadID
                .flatMap { appState.runLedger.entry(forThreadID: $0) } != nil)
        guard isStreaming || isDrivingRun
            || activeRunThreadID != nil || sendTask != nil || hasLedger
        else { return }
        Haptics.impact(.light)
        let targetThreadID = activeRunThreadID ?? currentThreadID
        let partialContent = (streamingText ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        runMachine.apply(.stopRequested)
        var stopEntry: RunLedgerEntry?
        if let threadID = targetThreadID,
           let entry = appState.runLedger.entry(forThreadID: threadID) {
            stopEntry = entry
            if let config = appState.config {
                appState.sharedLedgerStore().archiveTermination(
                    entry, status: .other("interrupted"), config: config)
            }
            if let uid = UUID(uuidString: entry.userEntryID) {
                appState.runLedger.remove(userEntryID: uid)
            } else {
                appState.runLedger.remove(threadID: threadID)
            }
            // 其余排队条目 park：不许消费环驱动，等 Resume
            for var queued in appState.runLedger.entries(
                forThreadID: threadID) {
                queued.queueHeld = true
                appState.runLedger.upsert(queued)
            }
        }
        sendTask?.cancel()
        sendTask = nil
        consumeTask?.cancel()
        consumeTask = nil
        isDrivingRun = false
        drivingRunToken = nil
        if let threadID = targetThreadID {
            submitPumpTasks[threadID]?.cancel()
            submitPumpTasks[threadID] = nil
            // 同步清线程位：旧口径只 cancel 任务不清位，
            // 不可取消等待中线程位仍被占、后续 kick 全
            // 被挡；代次一并作废防旧泵收尾清新泵的位
            submitPumpThreads.remove(threadID)
            submitPumpGenerations[threadID] = nil
        }
        // 手动停止本地即时落定保留过程（照 HQ Stop）：
        // 思考/工具/已流正文整段入账，纯思考期停止
        // 也有载体；旧口径只存 streamingText 纯文本，
        // 纯思考停止什么都不存
        if let threadID = targetThreadID {
            let threads = (try? modelContext.fetch(
                FetchDescriptor<ChatThread>())) ?? []
            if let thread = threads.first(
                where: { $0.id == threadID }
            ) {
                let ownerID = stopEntry.flatMap {
                    UUID(uuidString: $0.userEntryID)
                }
                let liveCards = liveTurnStore.toolCards
                let liveTexts = liveTurnStore.fullTextSegments
                let liveReasoning =
                    liveTurnStore.turnParts.reasoningText
                let partialReasoning = stopEntry.flatMap {
                    TurnProcessPreservation.partialReasoning(
                        in: thread, ownerID: $0.userEntryID)
                }
                if liveCards.isEmpty, liveTexts.isEmpty,
                   liveReasoning.isEmpty {
                    // 无直播部件：半截晋升或已发布文本兜底
                    let promoted = stopEntry.map {
                        TurnProcessPreservation.promotePartials(
                            in: thread, ownerID: $0.userEntryID)
                    } ?? false
                    if !promoted, !partialContent.isEmpty {
                        let lastAssistant = thread.sortedEntries
                            .last(where: {
                                $0.role == "assistant"
                                    && $0.toolCard == nil
                            })
                        if lastAssistant?.content
                            .trimmingCharacters(
                                in: .whitespacesAndNewlines
                            ) != partialContent {
                            let stoppedEntry = ChatEntry(
                                role: "assistant",
                                content: partialContent,
                                thread: thread)
                            stoppedEntry.turnOwnerID = ownerID
                            stoppedEntry.turnPartRole = "answer"
                            modelContext.insert(stoppedEntry)
                        }
                    }
                } else {
                    if let stopEntry {
                        deleteTurnPartialEntries(
                            thread: thread, entry: stopEntry)
                    }
                    TurnProcessPreservation
                        .insertProcessEntries(
                            thread: thread, ownerID: ownerID,
                            toolCards: liveCards,
                            texts: liveTexts,
                            reasoning: TurnProcessPreservation
                                .mergedReasoning(
                                    settled: liveReasoning,
                                    partial: partialReasoning),
                            context: modelContext
                        )
                }
                try? modelContext.save()
            }
        }
        finishRunPresentation(failed: false, cancelled: true)
        showNotice(L10n.string("已停止生成"), tier: .brief)
        if let stopEntry {
            Task {
                appState.startGatewaySyncIfNeeded()
                _ = await appState.gatewaySync.waitReady(seconds: 5)
                let ok = await appState.gatewaySync.interrupt(
                    storedSessionID: stopEntry.sessionID,
                    generation: stopEntry.executionGeneration,
                    holdQueue: true)
                if !ok {
                    ChatDiagTrace.record(
                        "canonical_stop_unconfirmed: \(stopEntry.sessionID)")
                    // 没停成不许假终局：账本回席
                    // （stopRequested 在席，消费环/
                    // 对账会再 interrupt 并收口），
                    // park 的排队条目一并放行本地标记
                    var restored = stopEntry
                    restored.stopRequested = true
                    restored.queueHeld = false
                    appState.runLedger.upsert(restored)
                    if let threadID = UUID(
                        uuidString: stopEntry.threadID) {
                        for var queued in appState.runLedger
                            .entries(forThreadID: threadID)
                        where queued.queueHeld {
                            queued.queueHeld = false
                            appState.runLedger.upsert(queued)
                        }
                    }
                    showNotice(
                        L10n.string("未能停止，任务仍在生成"), tier: .brief)
                    kickConsumer()
                }
            }
        }
    }

    /// Resume 放行 Stop park 的队列（下一次发送也会放行）。
    func resumeHeldQueue() {
        guard let thread = currentThread else { return }
        let held = appState.runLedger.entries(forThreadID: thread.id)
            .filter(\.queueHeld)
        guard let first = held.first else { return }
        Task { @MainActor in
            let resumed = await appState.gatewaySync.resumeQueue(
                storedSessionID: first.sessionID)
            guard resumed else {
                showNotice(
                    L10n.string("队列没能放行，稍后再试"),
                    tier: .brief)
                return
            }
            for var entry in held {
                entry.queueHeld = false
                appState.runLedger.upsert(entry)
            }
            kickConsumer()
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
    /// 回答澄清：clarify.respond generation 围栏。
    func respondActiveRunClarify(
        runID: String, prompt: RunClarifyPrompt, answer: String
    ) {
        guard let entry = appState.runLedger.entries.first(
            where: { $0.runID == runID }) else { return }
        activeRunClarify = nil
        Task {
            let ok = await appState.gatewaySync.clarifyRespond(
                storedSessionID: entry.sessionID,
                generation: prompt.executionGeneration
                    ?? entry.executionGeneration,
                promptID: prompt.requestID, answer: answer)
            if ok {
                appState.runLedger.clearClarify(
                    runID: runID, requestID: prompt.requestID)
                showNotice(
                    L10n.string("已提交答复，任务继续执行"), tier: .brief)
            } else {
                activeRunClarify = prompt
                showNotice(
                    L10n.string("答复发送失败，请重试"), tier: .brief)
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
    /// 切走/切后台前落半截（2026-12-12 思考整层）：
    /// 直播部件只活在内存时，思考存活全押回放缓冲；
    /// 落盘后切回靠半截回填、杀进程也可恢复。
    func persistLivePartialsBeforeHandoff(
        previousThreadID: UUID
    ) {
        guard !liveTurnStore.turnParts.parts.isEmpty,
              let ledgerEntry = appState.runLedger
                  .entry(forThreadID: previousThreadID)
        else { return }
        let threads = (try? modelContext.fetch(
            FetchDescriptor<ChatThread>())) ?? []
        guard let thread = threads.first(
            where: { $0.id == previousThreadID }
        ) else { return }
        let savedOwner = activeRunUserEntryID
        activeRunUserEntryID = ledgerEntry.userEntryID
        persistRunPartials(thread: thread)
        activeRunUserEntryID = savedOwner
    }

    func handoffActiveRunToBackground(previousThreadID: UUID) {
        persistLivePartialsBeforeHandoff(
            previousThreadID: previousThreadID)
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
            drivingRunToken = nil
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
