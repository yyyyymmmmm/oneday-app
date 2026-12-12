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
    var instructions: String? = nil
    var busyMode: BusyInputMode = .default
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

@MainActor
@Observable
final class ChatEngine {
    /// Host：ChatView 注入的呈现叶子操作。引擎不
    /// 知道 SwiftUI 呈现细节，host 不做调度决定。
    struct Host {
        var currentThread: @MainActor () -> ChatThread?
        var threadByID: @MainActor (UUID) -> ChatThread?
        var isSceneActive: @MainActor () -> Bool
        var isOutboxEntry: @MainActor (ChatEntry) -> Bool
        var rebuiltJob: @MainActor (ChatThread, ChatEntry) -> SubmitJob
        var performSubmission: @MainActor (SubmitJob) async -> SubmissionOutcome
        var surfaceOrphans: @MainActor (ChatThread) -> Void
        var drive: @MainActor (ChatThread, RunLedgerEntry) async -> Void
        var drainHousekeeping: @MainActor () -> Void
        var showNotice: @MainActor (String) -> Void
        var capturePartial: @MainActor () -> (content: String, ownerID: UUID?)
        var persistStoppedPartial: @MainActor (UUID, String, UUID?) -> Void
        var finishPresentation: @MainActor (Bool, Bool) -> Void
        var handoffToBackground: @MainActor (UUID) -> Void
        var clearActivePresentation: @MainActor () -> Void
        var markStopRequested: @MainActor () -> Void
    }

    weak var appState: AppState!
    var host: Host?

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
    var activeRunUserEntryID: String?
    var activeRunThreadID: UUID?
    var isDrivingRun = false
    var drivingRunToken: UUID?
    var outboxWakeTasks: [UUID: Task<Void, Never>] = [:]
    var outboxWakeAts: [UUID: Date] = [:]
    /// HQ 停止序（表二）：epoch 作废在飞、本地先落标、
    /// interrupt 回执不落定、终局帧确认。判定单点在
    /// Core StopOrderMachine，引擎只执行
    var stopOrder = StopOrderMachine()
    /// interrupt 单飞（HQ 表二第 5 步）：在飞时连按
    /// 只记 owed，当前发回来后仍 interrupted 再补一发
    private var interruptInFlight = false
    private var interruptOwed = false

    /// 同轮单驱槽（认领集整删后的唯一裁决点）：
    /// 前台 drive 与 App 级对账同经此槽，先到者驱、
    /// 后到者让行，不再两套认领集互踢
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
        for task in submitPumpTasks.values { task.cancel() }
        for task in outboxWakeTasks.values { task.cancel() }
        consumeTask?.cancel(); sendTask?.cancel()
        submitPumpThreads = []; submitPumpTasks = [:]
        submitPumpGenerations = [:]; submitPumpRecheckThreads = []
        consumeTask = nil; sendTask = nil
        pumpInFlightEntryIDs = []; submitJobs = [:]
        sendDeliveryStartedAt = [:]
        activeRunUserEntryID = nil; activeRunThreadID = nil
        isDrivingRun = false; drivingRunToken = nil
        outboxWakeTasks = [:]; outboxWakeAts = [:]
        driveInFlightEntryIDs = []
        stopOrder = StopOrderMachine()
        interruptInFlight = false; interruptOwed = false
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
            host.surfaceOrphans(thread)
            let ledgerEntries = appState.runLedger.entries(
                forThreadID: thread.id)
            let ledgerIDs = Set(ledgerEntries.map(\.userEntryID))
            // 已受理＝runID 在席（单入口口径）：受理前
            // 账本（runID=nil）仍归泵同键续投，不算已
            // 受理、不占车道已受理格
            let admittedIDs = Set(ledgerEntries
                .filter { SingleEntryDelivery.isAdmitted(runID: $0.runID) }
                .map(\.userEntryID))
            var laneEntries: [SubmissionLane.Entry] = []
            var byID: [UUID: ChatEntry] = [:]
            // 本趟见到的最早退避到期点：泵退出时排唤
            // 醒钟（语义 4——闸与钟同源，B3 关账）
            var earliestBackoff: Date?
            for entry in thread.sortedEntries
            where host.isOutboxEntry(entry)
                || ledgerIDs.contains(entry.id.uuidString) {
                byID[entry.id] = entry
                // 存量人工接管标记解除（旧版孤儿钉死）：
                // 待发且无账本＝可同键自动续投
                if entry.sendState == .pending,
                   !ledgerIDs.contains(entry.id.uuidString) {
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
                    // 受理不清账（语义 1）：重试账活到
                    // run 真终态——落定成功在 applySet-
                    // tledTurn 清、落定失败留账钉死。
                    // 旧口径在此整线程扫清非发件箱条目
                    // 的账，是死循环的清账入口之一
                    // 受理后消费环由引擎账本自订阅唤醒（互踢整删）
                    break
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

    func kickConsumer() {
        guard !appState.isDemo else { return }
        if isDrivingRun, activeRunThreadID == host?.currentThread()?.id { return }
        // 若上一条被卡住的消费任务属于「其他会话」，立即让出前台消费槽位给当前会话/旁聊
        // （旧会话的 run 仍安全保存在服务端与 runLedger，切回时自动续接对账，绝不互相卡死）
        if consumeTask != nil {
            if let activeID = activeRunThreadID, let curID = host?.currentThread()?.id, activeID != curID {
                consumeTask?.cancel()
                consumeTask = nil
                isDrivingRun = false
                drivingRunToken = nil
                activeRunUserEntryID = nil
                activeRunThreadID = nil
                host?.handoffToBackground(activeID)
                // 切走时清掉旧会话审批/澄清，避免挡住新会话发送
                host?.clearActivePresentation()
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
            guard let host, host.isSceneActive(),
                  let thread = host.currentThread(),
                  let head = appState.runLedger.entries(
                      forThreadID: thread.id
                  ).first,
                  // 单入口：消费环只驱动已受理轮；
                  // runID=nil 队首归泵投递，环在此停
                  // （FIFO 保序，不越过未受理头条）
                  SingleEntryDelivery.consumerMayDrive(
                      runID: head.runID, queueHeld: head.queueHeld)
            else { return }
            await host.drive(thread, head)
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

    /// 停止（先生核验③）：先显示「正在停止」，
    /// 向服务器发 session.interrupt hold_queue:true，
    /// 回执≠结束——确认同一轮确实结束（终局帧
    /// 消费环收口，或快照 running=false）后才清
    /// 跟踪记录并显示「已停止生成」。旧形态先删
    /// 账本假终局、后台还可能在跑，整删。
    func requestRunStop() {
        let currentID = host?.currentThread()?.id
        let hasLedger = currentID
            .flatMap { appState.runLedger.entry(forThreadID: $0) } != nil
            || (activeRunThreadID
                .flatMap { appState.runLedger.entry(forThreadID: $0) } != nil)
        // HQ 表二第 2/3 步：epoch 作废在飞＋本地先
        // 落标（同步段，先于网络）；发送前置段无账本
        // 也算在飞（泵在投/排队条目），停止键不许无
        // 反应（旧口子：无账本直接 return、条目照常投）
        let pumpInFlight = host?.currentThread()
            .map { submitPumpThreads.contains($0.id) } ?? false
        guard isDrivingRun
            || activeRunThreadID != nil || sendTask != nil
            || hasLedger || pumpInFlight
        else { return }
        Haptics.impact(.light)
        stopOrder.beginStop()
        let targetThreadID = activeRunThreadID ?? host?.currentThread()?.id
        // 半截取真直播数据（先生亲审④）：部件数组是
        // 正文真值，停止当刻整段捕获＋轮身份（owner
        // 用户条目），确认结束后原位落盘保留已见字
        let captured = host?.capturePartial()
        let partialContent = captured?.content ?? ""
        let partialOwnerID = captured?.ownerID
        host?.markStopRequested()
        var stopEntry: RunLedgerEntry?
        if let threadID = targetThreadID,
           var entry = appState.runLedger.entry(forThreadID: threadID) {
            entry.stopRequested = true
            appState.runLedger.upsert(entry)
            stopEntry = entry
            for var queued in appState.runLedger.entries(
                forThreadID: threadID)
            where queued.userEntryID != entry.userEntryID {
                queued.queueHeld = true
                appState.runLedger.upsert(queued)
            }
        }
        host?.showNotice(L10n.string("正在停止"))
        guard let stopEntry else {
            // 未受理在飞被 epoch 作废：取消泵任务，
            // performSubmit 各等待点查 epoch 撤回投递
            // （已投递者回执到手补 interrupt，见
            // performSubmit 受理段）。本地先落终局呈现
            if let targetThreadID {
                submitPumpTasks[targetThreadID]?.cancel()
                submitPumpTasks[targetThreadID] = nil
                submitPumpThreads.remove(targetThreadID)
                submitPumpGenerations[targetThreadID] = nil
                submitPumpRecheckThreads.remove(targetThreadID)
            }
            stopOrder.terminalFrameReached()
            host?.finishPresentation(false, true)
            host?.showNotice(L10n.string("已停止生成"))
            return
        }
        // interrupt 单飞：连按只记 owed，不并发第二发
        if interruptInFlight {
            interruptOwed = true
            return
        }
        interruptInFlight = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            appState.startGatewaySyncIfNeeded()
            _ = await appState.gatewaySync.waitReady(seconds: 5)
            let ok = await appState.gatewaySync.interrupt(
                storedSessionID: stopEntry.sessionID,
                generation: stopEntry.executionGeneration,
                holdQueue: true)
            // 回执≠终局（HQ 表二第 6 步）：只记送达/
            // 待补发，不清 interrupted、不落定呈现
            stopOrder.interruptReceipt(ok: ok)
            interruptInFlight = false
            if interruptOwed {
                interruptOwed = false
                if stopOrder.interrupted {
                    _ = await appState.gatewaySync.interrupt(
                        storedSessionID: stopEntry.sessionID,
                        generation: stopEntry.executionGeneration,
                        holdQueue: true)
                }
            }
            // 确认同轮结束：消费环收到终局帧会自行
            // 收口删账；此处轮询快照 running=false
            // 为第二证据，15 秒未确认不假终局。
            var confirmed = false
            for _ in 0..<30 {
                if appState.runLedger.entry(
                    forThreadID: targetThreadID ?? UUID()) == nil {
                    confirmed = true; break
                }
                if let snap = await appState.gatewaySync
                    .refreshSnapshot(
                        storedSessionID: stopEntry.sessionID),
                   !snap.running,
                   // 排队未开轮时 running=false 也成立：
                   // 本轮 admission 仍在 pending 即未终局，
                   // 不许误判已确认摘账（终局只认帧/账清）
                   snap.pendingAdmission(
                       admissionID: stopEntry.runID,
                       submissionID: stopEntry.idempotencyKey) == nil {
                    confirmed = true; break
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            if confirmed { stopOrder.terminalFrameReached() }
            guard confirmed else {
                ChatDiagTrace.record(
                    "canonical_stop_unconfirmed: \(stopEntry.sessionID)")
                host?.showNotice(L10n.string(
                    ok ? "停止未确认，任务可能仍在生成"
                       : "未能停止，任务仍在生成"))
                kickConsumer()
                return
            }
            // 已确认结束才清记录与呈现（消费环已
            // 收口时此处幂等跳过）
            if let threadID = targetThreadID,
               let entry = appState.runLedger.entry(
                   forThreadID: threadID),
               entry.userEntryID == stopEntry.userEntryID {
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
                sendTask?.cancel(); sendTask = nil
                consumeTask?.cancel(); consumeTask = nil
                isDrivingRun = false
                drivingRunToken = nil
                submitPumpTasks[threadID]?.cancel()
                submitPumpTasks[threadID] = nil
                submitPumpThreads.remove(threadID)
                submitPumpGenerations[threadID] = nil
                submitPumpRecheckThreads.remove(threadID)
                host?.finishPresentation(false, true)
            }
            // 半截原位保留（真直播数据、轮身份不变）：
            // 落盘晋升/补插归 host 呈现面，引擎只裁决时机
            if let targetThreadID {
                host?.persistStoppedPartial(
                    targetThreadID, partialContent, partialOwnerID)
            }
            host?.showNotice(L10n.string("已停止生成"))
        }
    }

    func resumeRunIfNeeded() async {
        guard !appState.isDemo, let host,
              host.isSceneActive(),
              let thread = host.currentThread() else { return }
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
                host.handoffToBackground(activeID)
            host.clearActivePresentation()
        }
        guard !isDrivingRun else { return }
        guard let entry = appState.runLedger.entry(
            forThreadID: thread.id
        ) else {
            // 进入的会话已无未落定 run：立即清除可能残留的转圈状态
            appState.clearThreadRunning(thread.id)
            return
        }
        await host.drive(thread, entry)
    }
}
