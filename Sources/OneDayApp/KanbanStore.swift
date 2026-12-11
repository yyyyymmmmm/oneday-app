import Foundation
import OneDayCore

/// 任务数据中枢（P3，0.10.0）：活动格任务段自持——
/// 加载三步（版本探针→板清单→板快照）、控制动作按
/// Core 计划逐步执行＋回读确认、详情回读。口径：
/// ①专属板 oneday 不在位时 App 经仪表盘接口自助
/// 开通（2026-12-05 先生拍板方案 A，覆盖 2026-11-09
/// 「建板 App 不代劳」旧口径）：建板接口幂等、只
/// 建专属板、不碰用户默认板；自助开通失败才落
/// 「任务板未开通」态，绝不拿假数据顶；②写
/// 动作不许乐观假成功——服务端确认呈现态达到预期
/// 才算完成，未确认把人话留在卡内提示（AgentHub-
/// Store.decide 同口径）；③探针判枚举漂移→只读。
@MainActor
@Observable
final class KanbanStore {
    /// 加载态与错误映射走 Core 共用定义（§139，与
    /// LedgerStore 同一口）：未开通＝.unavailable(nil)
    /// （文案在呈现面固定），失败＝StoreLoadState 映射
    private(set) var loadState: StoreLoadState = .loading
    private(set) var snapshot: KanbanBoardSnapshot?
    /// 版本探针判漂移后的只读态（动作全闸，横幅明示）
    private(set) var readOnly = false
    /// 正在执行动作的任务 id（只禁用当前卡）
    private(set) var actingIDs: Set<String> = []
    /// 卡内行内提示（未确认/失败的人话，不弹模态）
    private(set) var notes: [String: String] = [:]
    /// 最近一次自动拆解的回执结论（§390）：execute
    /// 写入、perform 落进 notes 后即弃
    private var lastDecomposeSummary: String?
    private(set) var detail: KanbanTaskDetail?
    private(set) var detailLoading = false
    private(set) var creating = false
    private(set) var createError: String?

    private var probed = false
    private var loadInFlight = false
    private(set) var lastRefreshFailed = false
    private(set) var lastUpdatedAt: Date?
    /// 新鲜度门（§416 收编，§367 口径）：读触发先
    /// 过门，TTL 内零请求；落账点在 fetchBoard 成
    /// 功（快照落地即全量现值，写后回板同口径）
    private var freshness = FreshnessGate(
        ttl: FreshnessGate.standardListTTL
    )
    /// kanban /events 实时订阅（替代 15 秒轮询）
    private let liveSubscription = LiveChangeSubscription()
    /// 实时订阅断线原因（人话，界面呈现用；nil＝
    /// 实时更新正常，不许断线静默停旧数据）
    var liveUpdateError: String? { liveSubscription.lastError }
    private var liveCursor: Int?

    var groups: [KanbanTaskGroup] {
        KanbanBoardGrouping.group(snapshot?.tasks ?? [])
    }

    // MARK: - 加载

    /// 首次加载/手动重试共用：探针只跑一次；板清单
    /// 取不到时不臆断未开通——直取板快照、404 才落
    /// 未开通态；清单明确无 oneday 先自助开通专属
    /// 板（幂等），开通失败才落未开通
    func load(appState: AppState) async {
        await load(appState: appState, now: Date())
    }

    /// 读触发入口（§416 新鲜度门）：TTL 内且配置没
    /// 变直接用已载快照、零请求；首拉/过期/换服务
    /// 器才走 load 全量。下拉刷新与错误重试不经此
    /// 门、恒走 load 强制
    func loadIfNeeded(appState: AppState) async {
        await loadIfNeeded(appState: appState, now: Date())
    }

    func loadIfNeeded(appState: AppState, now: Date) async {
        guard !freshness.isFresh(
            configKey: appState.config?.baseString, now: now
        ) else { return }
        await load(appState: appState, now: now)
    }

    /// 时刻注入的加载本体（钉测拨时刻验过期）
    func load(appState: AppState, now: Date) async {
        guard !loadInFlight else { return }
        guard appState.config != nil else {
            loadState = .notConnected
            return
        }
        loadInFlight = true
        defer { loadInFlight = false }

        if !probed {
            probed = true
            if let workflow = try? await appState.performAdmin(
                { client, config in
                    try await client.kanbanWorkflow(config: config)
                }
            ) {
                readOnly = KanbanProbe.isDrifted(workflow)
            }
        }

        let board = KanbanContract.boardSlug
        var provisioned: Bool?
        if let slugs = try? await appState.performAdmin(
            { client, config in
                try await client.kanbanBoards(config: config)
            }
        ) {
            provisioned = slugs.contains(board)
        }
        if provisioned == false {
            // 自助开通（2026-12-05 方案 A）：清单里没
            // 有专属板时先经同一会话建板（幂等），重查
            // 在位才继续加载；开通失败才落未开通。在
            // 飞守卫 loadInFlight 已挡并发重复触发，顺
            // 序重试重复建板亦无副作用
            let created = (try? await appState.performAdmin { client, config in
                try await client.kanbanCreateBoard(config: config)
            }) != nil
            var nowProvisioned = false
            if created, let slugs = try? await appState.performAdmin(
                { client, config in
                    try await client.kanbanBoards(config: config)
                }
            ) {
                nowProvisioned = slugs.contains(board)
            }
            guard nowProvisioned else {
                loadState = .unavailable(nil)
                return
            }
            provisioned = true
        }
        await fetchBoard(
            appState: appState,
            missingMeansUnprovisioned: provisioned == nil,
            now: now
        )
        if loadState == .ready {
            startLiveUpdates(appState: appState)
        }
    }

    /// 回板：已就绪时拉失败保持旧快照不翻态（事件/
    /// 动作回读不许把整段打成失败页）；未就绪时才按
    /// 错误落态（404＋清单不可用→未开通，其余人话失败）
    private func fetchBoard(
        appState: AppState, missingMeansUnprovisioned: Bool,
        now: Date = Date()
    ) async {
        do {
            let fetched = try await appState.performAdmin { client, config in
                try await client.kanbanBoard(
                    config: config, board: KanbanContract.boardSlug
                )
            }
            snapshot = fetched
            loadState = .ready
            lastRefreshFailed = false
            lastUpdatedAt = now
            freshness.stamp(
                configKey: appState.config?.baseString, now: now
            )
        } catch let error as HermesError {
            if loadState == .ready, snapshot != nil {
                lastRefreshFailed = true
                return
            }
            // 404 认两种形态（裸 unexpectedStatus 与带
            // code 的 serverError），同 GoalsStore 口径
            if error.isSessionNotFound, missingMeansUnprovisioned {
                loadState = .unavailable(nil)
            } else {
                loadState = StoreLoadState.failure(for: error)
            }
        } catch {
            if loadState == .ready, snapshot != nil {
                lastRefreshFailed = true
                return
            }
            loadState = .failed(L10n.string("任务没读出来，可能是网络或服务暂时没响应"))
        }
    }

    /// 实时更新：接上游 kanban WS /events（board
    /// 钉在握手、since 游标续传），事件到达静默回
    /// 板；断线重连回读一次对账。不轮询。
    func startLiveUpdates(appState: AppState) {
        guard let config = appState.config else { return }
        let board = KanbanContract.boardSlug
        var query = [URLQueryItem(name: "board", value: board)]
        if let liveCursor {
            query.append(URLQueryItem(
                name: "since", value: String(liveCursor)
            ))
        }
        liveSubscription.start(
            appState: appState,
            key: "kanban:\(config.baseString):\(board)",
            path: "/api/plugins/kanban/events",
            query: query,
            onFrame: { [weak self] text in
                guard let self,
                      let frame = LiveChangeSubscription
                          .kanbanEventFrame(text)
                else { return }
                if let cursor = frame.cursor {
                    self.liveCursor = cursor
                }
                guard frame.count > 0,
                      self.loadState == .ready,
                      self.actingIDs.isEmpty, !self.creating
                else { return }
                Task {
                    await self.fetchBoard(
                        appState: appState,
                        missingMeansUnprovisioned: false
                    )
                }
            },
            onReconnect: { [weak self] in
                guard let self, self.loadState == .ready else { return }
                Task {
                    await self.fetchBoard(
                        appState: appState,
                        missingMeansUnprovisioned: false
                    )
                }
            }
        )
    }

    func stopLiveUpdates() {
        liveSubscription.stop()
    }

    // MARK: - 详情

    func loadDetail(appState: AppState, id: String) async {
        detailLoading = true
        defer { detailLoading = false }
        detail = try? await appState.performAdmin { client, config in
            try await client.kanbanTaskDetail(
                config: config, board: KanbanContract.boardSlug, id: id
            )
        }
    }

    // MARK: - 新建（建卡→催派→回板确认）

    /// 三步全成才算完成：建卡回执 id 必须在回板快照
    /// 里出现，未确认不关表单、原因留在 createError。
    /// 催派失败不推翻建卡（gateway 自动 tick 亦会派）。
    /// 演示态按 DemoHermesClient 口径：写方法静默
    /// 成功、不落状态，确认步跳过
    func createTask(
        appState: AppState, title: String, body: String
    ) async -> Bool {
        await createTaskImpl(
            appState: appState, title: title, body: body
        ).success
    }

    /// 同 createTask 的全流程，确认落板时回任务 id
    /// （0.32.0 点子采纳回写桥 taskId 的数据源）；失败
    /// 回 nil、原因同样留在 createError
    func createTaskReturningID(
        appState: AppState, title: String, body: String
    ) async -> String? {
        let result = await createTaskImpl(
            appState: appState, title: title, body: body
        )
        return result.success ? result.taskID : nil
    }

    private func createTaskImpl(
        appState: AppState, title: String, body: String
    ) async -> (success: Bool, taskID: String?) {
        guard !creating else { return (false, nil) }
        creating = true
        createError = nil
        defer { creating = false }
        let key = UUID().uuidString
        do {
            let created = try await appState.performAdmin { client, config in
                try await client.kanbanCreateTask(
                    config: config, board: KanbanContract.boardSlug,
                    title: title, body: body, idempotencyKey: key
                )
            }
            _ = try? await appState.performAdmin { client, config in
                try await client.kanbanDispatch(
                    config: config, board: KanbanContract.boardSlug
                )
            }
            if appState.isDemo {
                return (true, created.id.isEmpty ? nil : created.id)
            }
            await fetchBoard(
                appState: appState, missingMeansUnprovisioned: false
            )
            if !created.id.isEmpty,
               snapshot?.tasks.contains(where: { $0.id == created.id })
                == true {
                return (true, created.id)
            }
            createError = L10n.string("任务已提交，但还没有在任务板上确认出现，请关闭后刷新核对。")
            return (false, nil)
        } catch let error as HermesError {
            createError = error.userMessage
            return (false, nil)
        } catch {
            createError = L10n.string("任务创建失败，请稍后再试。")
            return (false, nil)
        }
    }

    // MARK: - 控制动作（计划执行＋回读确认）

    /// 按 Core 计划逐步发动词 → 回板（详情打开着一并
    /// 回读）→ 呈现态对预期才算完成；闸门不过/发送
    /// 失败/未确认都把人话留在 notes[task.id]
    func perform(
        appState: AppState, task: KanbanTask,
        action: KanbanAction, answer: String? = nil
    ) async {
        guard !actingIDs.contains(task.id) else { return }
        let gate = KanbanActionPolicy.gate(
            action: action,
            takeoverActive: appState.boxTakeoverActive,
            readOnly: readOnly
        )
        guard gate.enabled else {
            notes[task.id] = gate.reason
            return
        }
        actingIDs.insert(task.id)
        notes.removeValue(forKey: task.id)
        lastDecomposeSummary = nil
        defer { actingIDs.remove(task.id) }
        let steps = KanbanControlPlan.steps(action: action, task: task)
        do {
            for step in steps {
                try await execute(step, appState: appState, answer: answer)
            }
        } catch let error as HermesError {
            if action == .answer,
               case .cancelled = error {
                notes[task.id] = L10n.string("回答是空的，没有发出。")
            } else {
                notes[task.id] = error.userMessage
            }
            await fetchBoard(
                appState: appState, missingMeansUnprovisioned: false
            )
            if detail?.task.id == task.id {
                await loadDetail(appState: appState, id: task.id)
            }
            reconcileFailedNote(
                action: action, taskID: task.id, error: error
            )
            return
        } catch {
            notes[task.id] = L10n.string("动作发送失败，请稍后再试。")
            await fetchBoard(
                appState: appState, missingMeansUnprovisioned: false
            )
            if detail?.task.id == task.id {
                await loadDetail(appState: appState, id: task.id)
            }
            reconcileFailedNote(
                action: action, taskID: task.id, error: error
            )
            return
        }
        await fetchBoard(
            appState: appState, missingMeansUnprovisioned: false
        )
        if detail?.task.id == task.id {
            await loadDetail(appState: appState, id: task.id)
        }
        if action == .decompose, let summary = lastDecomposeSummary {
            // 拆解回执自带结论（拆了几个/为何没拆），
            // 原样落注记，不走呈现态确认口径
            notes[task.id] = summary
        } else if !isConfirmed(action: action, taskID: task.id) {
            notes[task.id] = L10n.string("动作已发出，但状态还没有确认变化，请刷新核对。")
        }
    }

    private func execute(
        _ step: KanbanControlStep, appState: AppState, answer: String?
    ) async throws {
        let board = KanbanContract.boardSlug
        switch step {
        case .terminateRun(let runId):
            try await appState.performAdmin { client, config in
                try await client.kanbanTerminateRun(
                    config: config, board: board, runID: runId
                )
            }
        case .reclaim(let taskID):
            try await appState.performAdmin { client, config in
                try await client.kanbanReclaimTask(
                    config: config, board: board, id: taskID
                )
            }
        case .patchStatus(let taskID, let status):
            try await appState.performAdmin { client, config in
                try await client.kanbanPatchTaskStatus(
                    config: config, board: board, id: taskID,
                    status: status
                )
            }
        case .deleteTask(let taskID):
            try await appState.performAdmin { client, config in
                try await client.kanbanDeleteTask(
                    config: config, board: board, id: taskID
                )
            }
        case .comment(let taskID):
            guard let answer, !answer.isEmpty else {
                throw HermesError.cancelled
            }
            try await appState.performAdmin { client, config in
                try await client.kanbanComment(
                    config: config, board: board, id: taskID, body: answer
                )
            }
        case .dispatch:
            _ = try await appState.performAdmin { client, config in
                try await client.kanbanDispatch(
                    config: config, board: board
                )
            }
        case .decompose(let taskID):
            let receipt = try await appState.performAdmin { client, config in
                try await client.kanbanDecompose(
                    config: config, board: board, id: taskID
                )
            }
            lastDecomposeSummary = receipt.summary
        }
    }

    /// 失败注记回读复核（审计 9d 同族）：发送抛错
    /// 但回执不明时，回板/回详情后的呈现态若已达
    /// 预期，说明动作其实已生效——清掉失败注记，
    /// 不许拿注记冒充失败。拆解走回执原文口径、
    /// 答题空答是本地校验，两者都不复核
    private func reconcileFailedNote(
        action: KanbanAction, taskID: String, error: Error
    ) {
        guard action != .decompose else { return }
        if let hermesError = error as? HermesError,
           case .cancelled = hermesError { return }
        guard ReceiptAmbiguity.isAmbiguous(error) else { return }
        if isConfirmed(action: action, taskID: taskID) {
            notes.removeValue(forKey: taskID)
        }
    }

    /// 回读确认口径（以回板/回详情后的呈现态判）：
    /// 取消＝已消失；停止＝不再运行；继续/重试/打回
    /// ＝已回队列、已在跑、已排期或已完成；批准＝已
    /// 完成；答题＝已离开等答态
    private func isConfirmed(
        action: KanbanAction, taskID: String
    ) -> Bool {
        let current: KanbanTask?
        if detail?.task.id == taskID {
            current = detail?.task
        } else {
            current = snapshot?.tasks.first { $0.id == taskID }
        }
        switch action {
        case .cancel:
            return current == nil
        case .stop:
            guard let current else { return false }
            return current.presentation != .running
        case .resume, .retry, .requestChanges:
            guard let current else { return false }
            return [.queued, .running, .scheduled, .done]
                .contains(current.presentation)
        case .approve:
            return current?.presentation == .done
        case .answer:
            guard let current else { return false }
            return current.presentation != .needsInput
        case .create:
            return false
        case .decompose:
            // 回执结论已落注记（见 perform），不另判
            return true
        }
    }
}
