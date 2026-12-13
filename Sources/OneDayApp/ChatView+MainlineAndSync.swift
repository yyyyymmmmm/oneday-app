import NukeUI
import OneDayDesign
import OneDayCore
import Photos
import QuickLook
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - ChatView 主线钦定、后台历史同步与服务端会话续聊（大厂模块化拆分）

extension ChatView {
    // MARK: - 主线钦定（0.7.0，D1/M2）

    /// 主线线程按 id 直查（2026-12-12 紧急排查）：
    /// @Query 只带最近 200 条，主线不在名单内时旧
    /// 口径对齐/回补/后台同步整段跳过——账本已改
    /// 绑、线程仍绑旧 id，发送走账本落库、呈现读
    /// 线程旧 id，回复不见。先查名单、未中按 id
    /// 直查 SwiftData，不许以名单为条件
    func mainThreadByID() -> ChatThread? {
        guard let id = appState.sessionLedger.mainThreadID
        else { return nil }
        if let found = threads.first(where: { $0.id == id }) {
            return found
        }
        var descriptor = FetchDescriptor<ChatThread>(
            predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    /// 主线历史已验证标记（UserDefaults）：一轮全
    /// 量回补拉齐后记现任会话 id；标记不等现任即
    /// 欠一轮回补——覆盖 354 已改绑但回补被条数
    /// 门挡掉的存量自愈，验证过后不再每启全拉
    static let mainHistoryVerifiedKey =
        "oneday.mainline.historyVerifiedSessionID"

    func markMainHistoryVerifiedIfNeeded(
        thread: ChatThread
    ) {
        guard thread.id
                == appState.sessionLedger.mainThreadID,
              let sessionID = thread.serverSessionID
        else { return }
        UserDefaults.standard.set(
            sessionID, forKey: Self.mainHistoryVerifiedKey)
    }

    /// 主线钦定落位：解析走 Core MainThreadDesignation——
    /// 存量钦定且线程还在则沿用（并把服务端绑定对齐到
    /// 持久的钦定会话 id）；否则新建本地主线：标题恒
    /// 「主线」、写入钦定。服务端绑定只对齐已知的钦
    /// 定 id（§330：不在此铸造）。服务端承载的实际
    /// 存在性由 ensureMainLink 异步链接，本函数纯本地

    @discardableResult
    func ensureMainThread() -> UUID? {
        let store = appState.sessionLedger
        // 主线不在 @Query 最近 200 条内时按 id 直查
        // 补进存在名单——否则误判 needsCreation 新
        // 建主线、旧主线成孤儿（2026-12-12）
        let directMain = mainThreadByID()
        var existingIDs = threads.map(\.id)
        if let directMain, !existingIDs.contains(directMain.id) {
            existingIDs.append(directMain.id)
        }
        switch MainThreadDesignation.resolve(
            storedID: store.mainThreadID, existingIDs: existingIDs
        ) {
        case .existing(let id):
            if let main = threads.first(where: { $0.id == id })
                ?? directMain {
                // §330：绑定只对齐已知的钦定 id——本地
                // 无 id 时不在此铸造（认领是登录后第一
                // 动作）；对齐与迁账在认领/链接落定后
                // 由 ensureMainLink 同拍完成
                if SideChatLink.isContaminatedSessionID(
                    main.serverSessionID
                ) {
                    // 测试假会话绑在主线线程上：清掉，
                    // 等 ensureMainLink 重认领真会话
                    store.clearContaminatedMainServerSessionID()
                    main.serverSessionID = nil
                    try? modelContext.save()
                } else if let sessionID = store.mainServerSessionID,
                   main.serverSessionID != sessionID {
                    // §227：改绑前先迁账——旧绑定键下的
                    // 存量选择跟到钦定键下，不许留旧账发霉
                    appState.migrateSessionModelChoice(
                        fromServerSessionID: main.serverSessionID,
                        toServerSessionID: sessionID
                    )
                    main.serverSessionID = sessionID
                    try? modelContext.save()
                }
                if main.title != SideChatStore.mainTitle {
                    main.title = SideChatStore.mainTitle
                    try? modelContext.save()
                }
            }
            return id
        case .needsCreation:
            let thread = ChatThread()
            thread.title = SideChatStore.mainTitle
            // §330：绑定先取已知的钦定 id（可为 nil）；
            // 认领/冷启动落定后由 ensureMainLink 回写
            thread.serverSessionID = store.mainServerSessionID
            modelContext.insert(thread)
            try? modelContext.save()
            store.designateMainThread(thread.id)
            return thread.id
        }
    }

    static func sendSeedSnapshot(thread: ChatThread, sessionID: String?) -> [SeedEntry] {
        if case .session(let id) = SideChatLink.sendPlan(serverSessionID: sessionID) {
            let legacy = thread.seedSyncState == .notOwed && !thread.serverSeeded && SideChatLink.isOwnSessionID(id)
            if !legacy && !thread.seedSyncState.needsSyncAttempt { return [] }
        }
        return seedEntries(of: thread)
    }

    /// 线程本地条目 → 种子快照（链接导入用）：只取
    /// user/assistant（过滤口径在 Core seedTranscript，
    /// 此处先把条目拍平成 Core 的 SeedEntry 形态，
    /// 时间戳带本地落盘时刻）
    static func seedEntries(of thread: ChatThread, excluding entryID: UUID? = nil) -> [SeedEntry] {
        seedEntries(sorted: thread.sortedEntries, excluding: entryID)
    }

    /// 已排序版本（2026-12-06 卡顿修）：发送帧内只排一
    /// 次序、种子与上下文共用，长会话不再在点发送那
    /// 一帧对全量条目反复 fault＋排序
    static func seedEntries(sorted entries: [ChatEntry], excluding entryID: UUID? = nil) -> [SeedEntry] {
        // 聊天可靠性包：待发条目（服务端尚未受理）不
        // 进种子——种子是「服务端应有的历史」，待发
        // 消息只能由它自己的（重）发送轮作尾条投递，
        // 混进种子会绕过投递状态、在服务端落一份本
        // 地却仍标待发的双账
        entries.prefix { $0.id != entryID }.filter { entry in
            guard !entry.isVaultReceipt else { return false }
            switch entry.sendState {
            case .pending, .queued, .uploading, .linking, .sending, .failed: return false
            case .none, .delivered, .accepted: return true
            }
        }.map {
            SeedEntry(
                role: $0.role, content: $0.content,
                timestamp: $0.createdAt.timeIntervalSince1970
            )
        }
    }

    /// 链接一轮的结局（§331）：最终会话 id（建会话
    /// 回执为准）＋种子记账两旗——seedLanded＝本轮
    /// import 已落（种子义务结清、且落的是仅文本转
    /// 录）；serverHeldHistory＝服务端先已持有历史
    /// （③路/收养持有人有消息，种子义务消解）。两
    /// 旗皆假且本地有种子＝种子转后台待导入。调用
    /// 方据此落线程 seedSyncState，不许再靠猜
    struct LinkOutcome {
        let sessionID: String
        let seedLanded: Bool
        let serverHeldHistory: Bool
    }

    /// 链接一条线程到它的自有服务端会话（0.27.0，
    /// 主线/旁聊共用）：desiredID 为目标会话 id（主
    /// 线＝钦定 id、旁聊＝已存自有 id 或新铸）。流程
    /// 先 GET 查存，按服务端现状与种子有无分三路：
    /// ①不存在：无种子走网关建会话（Bearer）、有种
    ///   子走 import 一次落行＋全量消息（围栏修订 0）；
    /// ②存在但空行且本地有种子：import 补种（围栏
    ///   修订取 GET 回的 runtime_revision）；
    /// ③存在且已有消息：服务端已持历史，直接认链。
    /// 任一步失败抛错（不许静默、不许回退无头发送）
    /// adoptsOnTitleConflict（§220，主线专用）：建会话
    /// 撞 400 invalid_title 时按标题反查既有会话走收
    /// 养（判定走 Core MainlineAdoptionDirective）——
    /// 本地绑定脱钩（钦定 id 不存在＋标题被休眠旧会
    /// 话占着）不再是死路；旁聊调用恒 false，口径不变
    func performLink(
        desiredID: String, title: String?, model: String?,
        seedEntries: [SeedEntry], adoptsOnTitleConflict: Bool = false
    ) async throws -> LinkOutcome {
        let seed = SideChatLink.seedTranscript(from: seedEntries)
        let existing: ServerSession?
        do {
            existing = try await appState.performAdmin { client, config in
                try await client.serverSession(config: config, id: desiredID)
            }
        } catch let error as HermesError {
            if case .unexpectedStatus(_, let status) = error, status == 404 {
                existing = nil
            } else {
                throw error
            }
        }
        if let existing {
            let heldHistory = (existing.messageCount ?? 0) > 0
            if !heldHistory, !seed.isEmpty {
                try await importSeed(
                    id: desiredID, title: title, model: model,
                    seed: seed,
                    expectedRevision: existing.runtimeRevision ?? 0
                )
                return LinkOutcome(
                    sessionID: desiredID, seedLanded: true,
                    serverHeldHistory: false
                )
            }
            return LinkOutcome(
                sessionID: desiredID, seedLanded: false,
                serverHeldHistory: heldHistory
            )
        }
        do {
            // 统一供给：空/有种子都走 Dashboard import 落行
            // （HermesSessionProvisioner；不再分叉网关 POST /api/sessions）。
            try await HermesSessionProvisioner.ensureSessionRow(
                appState: appState,
                id: desiredID,
                title: title,
                model: model,
                seed: seed,
                expectedRevision: 0
            )
            return LinkOutcome(
                sessionID: desiredID,
                seedLanded: !seed.isEmpty,
                serverHeldHistory: false
            )
        } catch {
            // §220 收养兜底：仅主线流程、仅 400 invalid_
            // title 触发；判定不成立（口径外错误/零匹配/
            // 名单拉不到）一律把原错误照抛，不许收养掩
            // 盖真故障、更不许静默
            guard adoptsOnTitleConflict, let title,
                  let adopted = try await adoptOnTitleConflict(
                      failed: error, title: title, model: model, seed: seed
                  )
            else { throw error }
            return adopted
        }
    }

    /// 标题冲突收养（§220）：拉服务端全量名单（归档包
    /// 含——占名者可能已归档，漏了就只剩原样抛错一
    /// 途），投影交 Core 纯函数判定；判到收养则改认
    /// 既有会话为链接目标：它已有消息直接认链（与既
    /// 存③路同义），空行且本地有种子则按其围栏修订
    /// 补种（与既存②路同义）。收养事件留痕（含多条
    /// 匹配的候选数），多条的取舍口径在纯函数内。
    /// 返回 nil＝不收养（调用方照抛原错误）
    func adoptOnTitleConflict(
        failed error: Error, title: String, model: String?,
        seed: [SeedEntry]
    ) async throws -> LinkOutcome? {
        guard let hermesError = error as? HermesError,
              case .serverError(_, let status, let code) = hermesError
        else { return nil }
        // 名单只用于候选检索（判定不成立照抛原错
        // 误）：不完整至多漏掉候选、回落不收养，方
        // 向保守，不需完整性闸（B-1 防护盘点在案）。
        // 第 67 条包一：名单改读账本（含已归档段；
        // 账本未齐全时账本内回落现拉 include 全量）
        guard let sessions = await appState.sessionLedger
            .adoptionSessions(appState: appState)
        else { return nil }
        let candidates = sessions.map {
            MainlineAdoptionCandidate(
                id: $0.id, title: $0.serverTitle,
                lastActivityAt: $0.endedAt ?? $0.startedAt
            )
        }
        let adoptedID: String
        switch MainlineAdoptionDirective.directive(
            status: status, serverCode: code, title: title,
            candidates: candidates
        ) {
        case .notApplicable, .noCandidate:
            return nil
        case .adopt(let id):
            adoptedID = id
            ChatDiagTrace.record(
                "主线收养：建会话撞 invalid_title，标题「\(title)」既有会话 \(id) 认链"
            )
        case .adoptAmongMultiple(let id, let matchCount):
            adoptedID = id
            ChatDiagTrace.record(
                "主线收养：标题「\(title)」多条匹配 \(matchCount) 条，按 oneday-main- 前缀＋最近活动选定 \(id) 认链"
            )
        }
        if let holder = sessions.first(where: { $0.id == adoptedID }) {
            let heldHistory = (holder.messageCount ?? 0) > 0
            if !heldHistory, !seed.isEmpty {
                try await importSeed(
                    id: adoptedID, title: title, model: model,
                    seed: seed,
                    expectedRevision: holder.runtimeRevision ?? 0
                )
                return LinkOutcome(
                    sessionID: adoptedID, seedLanded: true,
                    serverHeldHistory: false
                )
            }
            return LinkOutcome(
                sessionID: adoptedID, seedLanded: false,
                serverHeldHistory: heldHistory
            )
        }
        return LinkOutcome(
            sessionID: adoptedID, seedLanded: false,
            serverHeldHistory: false
        )
    }

    /// import 种子一步（Dashboard cookie 通道）：
    /// request_id §331 改稳定派生（SideChatLink.
    /// seedRequestID——同一份种子重试恒同 id，围栏
    /// 收据重放防二次落种；旧「每发新铸」作废）；
    /// 落定不看回执——performLink 返回后由发送/回
    /// 读链自然验证，此处 2xx 之外全抛
    func importSeed(
        id: String, title: String?, model: String?,
        seed: [SeedEntry], expectedRevision: Int
    ) async throws {
        try await HermesSessionProvisioner.ensureSessionRow(
            appState: appState,
            id: id,
            title: title,
            model: model,
            seed: seed,
            expectedRevision: expectedRevision
        )
    }

    /// 当前连接配置（链接动作的网关面直发用；未连接
    /// 时以 sessionExpired 抛——与 performSubmit 的未连
    /// 接处理同错误面）
    func requireConfig() throws -> ServerConfig {
        guard let config = appState.config else {
            throw HermesError.sessionExpired
        }
        return config
    }

    /// 主线链接（0.27.0 立；§331 解门）：id 已知直
    /// 接返 true（发送闸见 SessionLedger.mainSend-
    /// Gate）；id 未知才走认领→performLink 建立——
    /// 成功回写主线线程绑定与种子记账，链接本体失
    /// 败先走回读探针恢复（锚点在即已链、种子转后
    /// 台），探针也失败才**不许静默**地留痕返 false，
    /// 调用方（进页预热或发送前建立）据此决定呈现。
    /// 旧口径两条一并作废：「确认＋种子双位齐才算
    /// 链」（§331 废除——种子不再是发送前置）与更
    /// 早的「失败静默、发送走无状态重放」（串话的
    /// 存续条件，0.27.0 已废）
    /// seedSnapshot：发送路径必传（本轮条目落盘前
    /// 的快照——现取会把本轮新消息也导进种子、与随
    /// 后的尾条发送在服务端落两份）；进页预热传 nil
    /// 时现取主线全量条目（彼时无发送在飞）
    @discardableResult
    func ensureMainLink(seedSnapshot: [SeedEntry]? = nil) async -> Bool {
        let store = appState.sessionLedger
        let owner = appState.accountGeneration
        let mainID = store.mainThreadID
        func ownsMainLink() -> Bool {
            !Task.isCancelled && appState.accountGeneration == owner
                && appState.sessionLedger === store && store.mainThreadID == mainID
        }
        // §332：本地状态解码失败的自愈对账排在最前
        // ——标记在册时先向服务端重新发现对账（一
        // 轮只消费一次，账本内守恒）；对账不拦发送：
        // 现任指针有效则下方快路照常，失效才在对账
        // 里改认；目录不可达留痕待下次，不许因侧账
        // 损坏静默清零后本地铸造新 id
        if store.stateReadFailurePendingRediscovery {
            await store.rediscoverAfterStateReadFailure(
                appState: appState
            )
        }
        // 主线误切改绑对账（2026-12-12）：现任 local-*
        // 且服务端恰有一条 oneday-main-* 有历史者，钦
        // 定账与线程绑定同拍改回原主线，本地历史条目
        // 原样保留、服务端历史走后台回补；多候选不乱
        // 绑（账本已明说留痕）。对账不拦发送
        guard ownsMainLink() else { return false }
        if store.mainServerSessionID?.hasPrefix("local-") == true {
            let outcome = await store.rebindMisroutedMainline(
                appState: appState)
            guard ownsMainLink() else { return false }
            if case .rebound(
                let previousID, let sessionID, let messageCount
            ) = outcome,
               let mainThread = mainThreadByID() {
                appState.migrateSessionModelChoice(
                    fromServerSessionID: previousID,
                    toServerSessionID: sessionID)
                mainThread.serverSessionID = sessionID
                // 改绑即无条件欠回补（2026-12-12）：旧
                // 口径拿服务端条数比本地条目数，本地
                // 含 local-* 时代工具/待发条目、口径
                // 不同，本地 ≥ 服务端时原主线历史永
                // 不回补。判定单点在 Core
                if MainlineRebindPresentation
                    .historyBackfillOwed(
                        serverMessageCount: messageCount) {
                    mainThread.historyUnsynced = true
                    mainThread.historyServerCount = messageCount
                    mainThread.historyLoadedCount =
                        mainThread.entries.count
                }
                try? modelContext.save()
                showNotice(
                    L10n.string("已切回原来的主线会话继续"),
                    tier: .extended)
            }
        }
        // 线程绑定无条件对齐＋历史验证自愈（2026-
        // 12-12）：改绑只跑一轮，对齐错过（主线不
        // 在 @Query 名单）或回补被旧条数门挡掉后，
        // 账本已是 oneday-main-*、改绑块永不再进——
        // 此处每轮 ensureMainLink 都对齐：绑定不等
        // 账本即改绑线程＋欠回补；绑定已齐但本会
        // 话历史没被全量回补验证过，同样欠一轮
        if let mainThread = mainThreadByID(),
           let ledgerID = store.mainServerSessionID {
            var changed = false
            if MainlineRebindPresentation
                .bindingAlignmentOwed(
                    ledgerSessionID: ledgerID,
                    threadSessionID: mainThread.serverSessionID) {
                appState.migrateSessionModelChoice(
                    fromServerSessionID: mainThread.serverSessionID,
                    toServerSessionID: ledgerID)
                mainThread.serverSessionID = ledgerID
                mainThread.historyUnsynced = true
                mainThread.historyLoadedCount =
                    mainThread.entries.count
                changed = true
                ChatDiagTrace.record(
                    "主线线程绑定对齐账本 \(ledgerID)，历史回补置位")
            } else if MainlineRebindPresentation
                .historyVerificationOwed(
                    verifiedSessionID: UserDefaults.standard
                        .string(forKey: Self.mainHistoryVerifiedKey),
                    currentSessionID: ledgerID),
                !mainThread.historyUnsynced {
                mainThread.historyUnsynced = true
                mainThread.historyLoadedCount =
                    mainThread.entries.count
                changed = true
                ChatDiagTrace.record(
                    "主线历史未验证（\(ledgerID)），回补置位")
            }
            if changed { try? modelContext.save() }
        }
        // §331 快路：id 已知（认领落存/此前铸造）即已
        // 链——种子与历史回补都是后台义务、不再作进
        // 页与发送的闸（旧「confirmed && seeded 双位
        // 齐才算链」口径废除：2026-11-18 三连的爆炸
        // 半径正是此门）。顺带推进后台同步即返
        if case .ready = store.mainSendGate() {
            scheduleMainBackgroundSync()
            return true
        }
        guard appState.config != nil else { return false }
        // §330 认领第一动作：本地无 id 时先向服务端发
        // 现——认领到既有主线以认领 id 链接；目录确认
        // 无主线才落下方铸造冷启动；目录不可达不许铸
        // 造（铸了就是分叉），留痕返 false 待下次重试
        if store.mainServerSessionID == nil {
            let claimOutcome = await store.discoverAndClaimMainline(
                appState: appState
            )
            guard ownsMainLink() else { return false }
            if claimOutcome == .directoryUnavailable {
                store.noteMainLinkError(
                    "未能向服务器确认主线（目录拉取失败），已暂缓新建——请检查连接后重试"
                )
                return false
            }
        }
        // 内核5期停铸：目录确认无主线且本地无历史
        // 种子＝全新主线，session.create 服务端铸
        // canonical id，不再本地铸 oneday-main-*
        // 再 import；创建失败留痕返 false、不铸造
        if store.mainServerSessionID == nil {
            let coldSeed = seedSnapshot
                ?? mainThreadByID().map {
                    Self.seedEntries(of: $0)
                } ?? []
            if SideChatLink.seedTranscript(from: coldSeed)
                .isEmpty {
                appState.startGatewaySyncIfNeeded()
                guard await appState.gatewaySync.waitReady(seconds: 8), ownsMainLink(),
                      store.mainServerSessionID == nil else {
                    return ownsMainLink() && store.mainServerSessionID != nil
                }
                guard let created = await appState.gatewaySync
                    .createCanonicalSession(
                        title: SideChatStore.mainTitle,
                        model: nil, provider: nil,
                        requestID: "main-" + (store.mainThreadID?.uuidString ?? "primary"))
                else {
                    store.noteMainLinkError(
                        "主线会话创建失败：连接未就绪，请稍后重试")
                    return false
                }
                guard ownsMainLink() else { return false }
                if let bound = store.mainServerSessionID { return bound == created.storedID }
                store.setMainServerSessionID(created.storedID)
                if let mainThread = mainThreadByID() {
                    mainThread.serverSessionID = created.storedID
                    appState.bindDraftChoice(threadID: mainThread.id, to: created.storedID)
                    mainThread.seedSyncState = .notOwed
                    try? modelContext.save()
                }
                store.markMainLinked()
                scheduleMainBackgroundSync()
                return true
            }
        }
        let wantedID = store.ensureMainServerSessionID()
        let mainThread = mainThreadByID()
        // §331：认领会话服务端有历史即记待回补（回
        // 补由后台调度推进，不等它齐、不拦发送）；
        // 旧「条数多于本地」门作废——口径不同不可
        // 比（2026-12-12，判定单点在 Core）
        if let mainThread, let record = store.mainClaimRecord,
           record.sessionID == wantedID,
           MainlineRebindPresentation.historyBackfillOwed(
               serverMessageCount: record.messageCount ?? 0) {
            mainThread.historyUnsynced = true
            mainThread.historyServerCount = record.messageCount ?? 0
            mainThread.historyLoadedCount = mainThread.entries.count
            try? modelContext.save()
        }
        let seed = seedSnapshot
            ?? mainThread.map { Self.seedEntries(of: $0) } ?? []
        do {
            let outcome = try await performLink(
                desiredID: wantedID, title: SideChatStore.mainTitle,
                model: nil, seedEntries: seed,
                adoptsOnTitleConflict: true
            )
            let linkedID = outcome.sessionID
            if linkedID != wantedID {
                // §227：改绑/收养落定先迁账（旧键存量选
                // 择跟到新键），再改存钦定副本——副本与
                // 下方线程绑定在本函数内一并对齐同值
                appState.migrateSessionModelChoice(
                    fromServerSessionID: wantedID,
                    toServerSessionID: linkedID
                )
                store.setMainServerSessionID(linkedID)
            }
            if let mainThread {
                if mainThread.serverSessionID != linkedID {
                    mainThread.serverSessionID = linkedID
                }
                applySeedOutcome(
                    outcome, to: mainThread, seed: seed
                )
                try? modelContext.save()
            }
            store.markMainLinked()
            // §330：认领时保持的归档态在打开（链接落
            // 定）时解档，一次性、落定即清位
            await store.unarchiveClaimedMainlineIfNeeded(
                appState: appState
            )
            await reconcileMainlineModelFromServer(
                linkedID: linkedID, mainThread: mainThread
            )
            scheduleMainBackgroundSync()
            return true
        } catch {
            // §331 恢复探针：链接失败多半死在种子导入
            // 一步——回读服务端现状，锚点在（或可空
            // 建）即视为已链、种子转后台待导入；探针
            // 也失败才按原错误留痕返 false（会话本体
            // 都确认不了时发送无从谈起，仍旧实拦）
            if let recoveredID = await recoverLinkByProbe(
                desiredID: wantedID,
                title: SideChatStore.mainTitle, model: nil
            ) {
                if recoveredID != wantedID {
                    appState.migrateSessionModelChoice(
                        fromServerSessionID: wantedID,
                        toServerSessionID: recoveredID
                    )
                    store.setMainServerSessionID(recoveredID)
                }
                if let mainThread {
                    if mainThread.serverSessionID != recoveredID {
                        mainThread.serverSessionID = recoveredID
                    }
                    mainThread.seedSyncState =
                        SideChatLink.seedTranscript(from: seed).isEmpty
                        ? .notOwed : .pending
                    try? modelContext.save()
                }
                store.markMainLinked()
                await store.unarchiveClaimedMainlineIfNeeded(
                    appState: appState
                )
                scheduleMainBackgroundSync()
                return true
            }
            store.noteMainLinkError(
                (error as? HermesError)?.userMessage ?? "主线会话链接失败"
            )
            return false
        }
    }

    /// 链接结局 → 线程种子记账（§331）：落了记仅文
    /// 本已同步、服务端已持历史记义务消解、两者皆
    /// 非且本地有种子记待导入（后台同步器接手）；旧
    /// serverSeeded 位在义务结清时同步置真（记账面
    /// 保留、发送判据已不读它）
    func applySeedOutcome(
        _ outcome: LinkOutcome, to thread: ChatThread,
        seed: [SeedEntry]
    ) {
        if outcome.seedLanded {
            thread.serverSeeded = true
            thread.seedSyncState = .syncedTextOnly
        } else if outcome.serverHeldHistory {
            thread.serverSeeded = true
            thread.seedSyncState = .serverHeld
        } else if !SideChatLink.seedTranscript(from: seed).isEmpty {
            thread.seedSyncState = .pending
        } else if thread.seedSyncState == .pending {
            thread.seedSyncState = .notOwed
        }
    }

    /// 链接失败后的回读恢复探针（§331）：按服务端
    /// 现状定生死——会话已存在（任一计数）即锚点
    /// 在、返回其 id；不存在则空建会话保住存在性
    /// （种子留待后台）；探针自身失败（回读不到/
    /// 建不出）回 nil，调用方按原错误收口
    func recoverLinkByProbe(
        desiredID: String, title: String?, model: String?
    ) async -> String? {
        let existing: ServerSession?
        do {
            existing = try await appState.performAdmin { client, config in
                try await client.serverSession(config: config, id: desiredID)
            }
        } catch let error as HermesError {
            if case .unexpectedStatus(_, let status) = error,
               status == 404 {
                existing = nil
            } else {
                return nil
            }
        } catch {
            return nil
        }
        if existing != nil { return desiredID }
        do {
            try await HermesSessionProvisioner.ensureSessionRow(
                appState: appState,
                id: desiredID,
                title: title,
                model: model,
                seed: [],
                expectedRevision: 0
            )
            return desiredID
        } catch {
            return nil
        }
    }

    // MARK: - 历史/种子后台同步调度（§331）

    /// 旧账派生（§331）：自有 id 已绑、种子位未置、
    /// 种子态仍是缺省 notOwed、本地有条目＝0.27.0
    /// 时代没走完链接的线程（链接落定过的线程种子
    /// 位恒真——旧发送路落定即置位，不入此路）：
    /// 种子义务按实情补记 pending，落不落由同步器
    /// 回读定夺，不许升级一次就静默丢账
    func deriveLegacySeedObligation(_ thread: ChatThread) {
        guard thread.seedSyncState == .notOwed,
              !thread.serverSeeded,
              let id = thread.serverSessionID,
              SideChatLink.isOwnSessionID(id),
              !thread.entries.isEmpty
        else { return }
        thread.seedSyncState = .pending
        try? modelContext.save()
    }

    /// 主线后台同步推进：主线线程的种子欠账与历史
    /// 未同步各排一轮（防重入在各调度器内）；快照
    /// 刷新给设置页呈现。触发点：ensureMainLink 快
    /// 路/落定后、主线发送前——都是顺带推进、从不
    /// 等待、从不拦路
    func scheduleMainBackgroundSync() {
        let store = appState.sessionLedger
        guard let mainThread = mainThreadByID() else { return }
        // 认领落定的主线：服务端已持历史——种子义
        // 务按 serverHeld 结清（包 1 认领不碰种子记
        // 账，本包在此收口）；其余旧账走通用派生
        if mainThread.seedSyncState == .notOwed,
           store.mainClaimRecord?.sessionID
               == store.mainServerSessionID {
            mainThread.serverSeeded = true
            mainThread.seedSyncState = .serverHeld
            try? modelContext.save()
        } else {
            deriveLegacySeedObligation(mainThread)
        }
        refreshMainSyncStatus(mainThread)
        if mainThread.seedSyncState.needsSyncAttempt {
            scheduleSeedSync(thread: mainThread, seedSnapshot: nil)
        }
        if mainThread.historyUnsynced {
            scheduleHistoryBackfillIfNeeded(thread: mainThread)
        }
    }

    /// 主线同步快照回写（呈现面单点：ChatView 的同
    /// 步动作落点统一经此刷新账本快照，设置页只读）
    func refreshMainSyncStatus(_ thread: ChatThread) {
        guard thread.id == appState.sessionLedger.mainThreadID
        else { return }
        appState.sessionLedger.updateMainSyncStatus(
            historyUnsynced: thread.historyUnsynced,
            historyLoaded: thread.historyLoadedCount,
            historyTotal: thread.historyServerCount,
            seedState: thread.seedSyncState
        )
    }

    /// 历史回补调度：未同步且未在飞才起任务；一轮
    /// 不齐按退避再续两轮，仍不齐就留在未同步态等
    /// 下个触发点（打开线程/发送/进页），不许无限
    /// 空转
    /// 快照回读义务消费（内核4期）：义务会话对应
    /// 本地线程标未同步并排回补；无本地线程的义务
    /// 丢弃（名单只展示、点开导入时全量拉，不预建）
    func handleSnapshotObligations() {
        for id in appState.pendingSnapshotSessionIDs {
            guard let ticket = appState.gatewaySync.snapshotTicket(for: id) else { continue }
            do {
                var query = FetchDescriptor<ChatThread>(predicate: #Predicate { $0.serverSessionID == id })
                query.fetchLimit = 1
                guard let thread = try modelContext.fetch(query).first else {
                    // Directory-only sessions import their complete history when first opened.
                    appState.finishSnapshot(sessionID: id, ticket: ticket)
                    continue
                }
                thread.historyUnsynced = true
                try modelContext.save()
                scheduleHistoryBackfillIfNeeded(thread: thread)
            } catch {
                // Keep the durable ticket for the next reconnect or appearance.
                continue
            }
        }
    }

    func scheduleHistoryBackfillIfNeeded(
        thread: ChatThread
    ) {
        guard thread.historyUnsynced, historyBackfillTasks[thread.id] == nil,
              let target = SessionHistoryTarget(appState: appState, thread: thread, context: modelContext)
        else { return }
        let threadID = thread.id
        let sessionID = target.sessionID
        let ticket = appState.gatewaySync.snapshotTicket(for: sessionID)
        historyBackfillTasks[threadID] = Task {
            defer {
                historyBackfillTasks[threadID] = nil
                if target.isCurrent, let latest = appState.gatewaySync.snapshotTicket(for: sessionID), latest != ticket {
                    thread.historyUnsynced = true
                    scheduleHistoryBackfillIfNeeded(thread: thread)
                }
            }
            let backfiller = SessionHistoryBackfiller(
                appState: appState
            )
            var attempts = 0
            while attempts < 3, target.isCurrent {
                let outcome = await backfiller.backfill(
                    thread: thread, context: modelContext
                )
                guard target.isCurrent else { return }
                refreshMainSyncStatus(thread)
                if outcome == .complete {
                    do { try modelContext.save() }
                    catch { thread.historyUnsynced = true; return }
                    if let ticket { appState.finishSnapshot(sessionID: sessionID, ticket: ticket) }
                    markMainHistoryVerifiedIfNeeded(thread: thread)
                    break
                }
                attempts += 1
                if attempts < 3 {
                    let wait = RetryBackoff.delay(
                        afterFailure: attempts,
                        jitterUnit: Double.random(in: 0...1)
                    )
                    if wait > 0 {
                        try? await Task.sleep(for: .seconds(wait))
                    }
                }
            }
        }
    }

    /// 种子同步调度：欠账且未在飞才起任务；失败按
    /// 退避续两轮，仍失败留在 failed 态等下个触发
    /// 点。落定（仅文本/仅本地）时若用户正看着这条
    /// 线程，给一记安静提示——事实要可见，但不弹窗
    /// 不拦路
    func scheduleSeedSync(
        thread: ChatThread, seedSnapshot: [SeedEntry]?
    ) {
        guard thread.seedSyncState.needsSyncAttempt,
              seedSyncTasks[thread.id] == nil
        else { return }
        let seed = seedSnapshot ?? Self.seedEntries(of: thread)
        guard !SideChatLink.seedTranscript(from: seed).isEmpty
        else {
            thread.seedSyncState = .notOwed
            try? modelContext.save()
            refreshMainSyncStatus(thread)
            return
        }
        let threadID = thread.id
        let title = threadID == appState.sessionLedger.mainThreadID
            ? SideChatStore.mainTitle : thread.title
        seedSyncTasks[threadID] = Task {
            defer { seedSyncTasks[threadID] = nil }
            let syncer = SessionSeedSyncer(appState: appState)
            var attempts = 0
            while attempts < 3 {
                let state = await syncer.syncSeed(
                    thread: thread, seed: seed, title: title,
                    model: nil,
                    context: modelContext
                )
                refreshMainSyncStatus(thread)
                if !state.needsSyncAttempt {
                    if state == .syncedTextOnly || state == .localOnly {
                        ChatDiagTrace.record("种子同步状态：\(state)")
                    }
                    break
                }
                attempts += 1
                if attempts < 3 {
                    let wait = RetryBackoff.delay(
                        afterFailure: attempts,
                        jitterUnit: Double.random(in: 0...1)
                    )
                    if wait > 0 {
                        try? await Task.sleep(for: .seconds(wait))
                    }
                }
            }
        }
    }

    /// 切入线程时的欠账推进（syncDrawerObject 钩子
    /// 调用）：当前线程有未同步历史/待导入种子各排
    /// 一轮——打开即补、不用等发送
    func scheduleSyncForCurrentThread() {
        guard let thread = currentThread else { return }
        deriveLegacySeedObligation(thread)
        if thread.historyUnsynced, thread.serverSessionID != importingSessionID {
            scheduleHistoryBackfillIfNeeded(thread: thread)
        }
        if thread.seedSyncState.needsSyncAttempt {
            scheduleSeedSync(thread: thread, seedSnapshot: nil)
        }
        refreshMainSyncStatus(thread)
    }

    /// 主线模型回读比对（§220 立项、§227 组版改只读）：
    /// 链接确立后回读服务端会话的 model 字段，只与本
    /// 地解析执行值做只读比对——服务端字段是创建时代
    /// 化石、对主线无执行效力，**永不据此写账**（§227
    /// 冻结字段裁决：服务端 model 字段永不写入本地选
    /// 择账；B 原「服务端压本地、经 selectSessionModel
    /// 写账」的收口形态于 0.50.38 组版退役，化石入账
    /// 的唯一写点就此关闭）。不一致时只经 ChatDiag-
    /// Trace 留痕，执行值保持 SessionModelResolution
    /// 解析链原样；服务端无 model/回读失败/两者一致
    /// 时无痕不动。存量主线账由 sessionModelChoice
    /// 在读时与同步目录行比较；匹配的创建时代化石只
    /// 在该次解析中视作未设置，不改写持久化账本。
    func reconcileMainlineModelFromServer(
        linkedID: String, mainThread: ChatThread?
    ) async {
        guard let session = try? await appState.performAdmin({ client, config in
            try await client.serverSession(config: config, id: linkedID)
        }) else { return }
        let key = AppState.sessionModelKey(
            serverSessionID: linkedID, threadID: mainThread?.id
        )
        let reading = SessionModelTruth.reading(
            stored: appState.sessionModelChoices[key],
            groups: appState.chatModelGroups,
            serverDefault: SessionModelResolution.serverDefaultChoice(
                in: appState.chatModelGroups,
                defaultModel: appState.defaultModel
            ),
            serverReportedModel: session.model
        )
        guard reading.serverReportDisagrees,
              let execution = reading.execution else { return }
        ChatDiagTrace.record(
            "主线模型回读比对：服务端会话报告 \(session.model ?? "") 与本地执行值 \(execution.model) 不一致——服务端字段为化石值、只留痕不写账（会话 \(linkedID)）"
        )
    }

    // MARK: - 服务端会话续聊（0.4.0，审计 §3.4）

    /// 当前线程 → 抽屉当前对象引用的同步（0.36.7 立、
    /// 0.36.29 扩频道出处）：落点/切换/新建/导入的所
    /// 有 currentThreadID 变更点与 onAppear 初始同步
    /// 共用本函数一处派生。频道出处（channelViewing-
    /// Origin）与当前线程的关联会话对得上时，对象引
    /// 用维持 .channel——经频道页点开的会话即便已被
    /// 收养导入成本地线程渲染，呈现期间胶囊仍归频
    /// 道行（频道规格 §10.2：分类归属与选择归属是
    /// 两件事）；对不上（切了别的线程/新建/线程未
    /// 关联）即出处作废清零、回普通线程派生（主线
    /// →.main、其余→.side）。从旁聊区重进同一条收
    /// 养线程的场合（§10.4-⑤），出处由抽屉旁聊行点
    /// 按先行清零，本函数随之派生 .side，不在此处
    /// 特殊处理
    func syncDrawerObjectFromCurrentThread() {
        // §331：切入线程顺带推进历史/种子欠账（打开
        // 即补；调度器自带防重入，本钩子高频调用无害）
        scheduleSyncForCurrentThread()
        if let origin = appState.router.channelViewingOrigin,
           currentThread?.serverSessionID == origin.sessionID {
            appState.router.currentDrawerObject = .channel(origin.channelID)
            return
        }
        if appState.router.channelViewingOrigin != nil {
            appState.router.channelViewingOrigin = nil
        }
        appState.router.currentDrawerObject =
            DrawerSelectionPolicy.object(
                forThreadID: currentThread?.id,
                mainThreadID: appState.sessionLedger.mainThreadID
            )
    }

    /// 消费待续聊 id：先清 AppState 再导入（防 onChange
    /// 与 onAppear 双通道重复消费同一条）
    /// 0.36.29（频道规格 §10.3/§4.2）：与 id 同行的
    /// 频道来源标记在此定形出处——带标记（频道页点
    /// 开）→ 落 channelViewingOrigin、对象引用置
    /// .channel；无标记（管理页/状态页等其他入口）
    /// → 旧出处清零。首次收养（本次新建导入线程）
    /// 给一行 notice「已转入我的对话」让去向可知
    /// （呈现层拼装、不写入任何会话，沿回告卡 D4
    /// 红线精神）
    func consumePendingChatSession(_ id: String) async {
        guard appState.router.pendingChatSessionID == id else { return }
        appState.router.pendingChatSessionID = nil
        let channelID = appState.router.pendingChatChannelID
        appState.router.pendingChatChannelID = nil
        // 台账 150：搜索落点请求同行消费（置位—消费
        // —清零同式）；失败重试行不带落点（runImport
        // 默认参数 nil），重试只开会话不落点
        let focusSnippet = appState.router.pendingSearchFocusSnippet
        let focusRole = appState.router.pendingSearchFocusRole
        appState.router.pendingSearchFocusSnippet = nil
        appState.router.pendingSearchFocusRole = nil
        await runImport(
            sessionID: id, channelID: channelID,
            focusSnippet: focusSnippet, focusRole: focusRole
        )
    }

    /// Claim on the main actor before the budget check can suspend. A newer
    /// navigation request, account change or draft always wins over the greeting.
    func consumePendingFirstWowOnboarding() {
        guard appState.router.pendingFirstWowOnboarding else { return }
        appState.router.pendingFirstWowOnboarding = false
        guard firstConversation.claim(), canOpenFirstConversation else { return }
        if appState.isDemo {
            if DemoMode.current == .connectPage { openFirstConversation(demo: true) }
            return
        }
        guard appState.config != nil else { return }
        let origin = currentThreadID
        let originalDraft = input
        withChatBudget {
            guard currentThreadID == origin, input == originalDraft, canOpenFirstConversation,
                  !Task.isCancelled, !appState.isDemo, appState.config != nil else { return }
            openFirstConversation(demo: false)
        }
    }

    private var canOpenFirstConversation: Bool {
        attachments.isEmpty && pendingAttachmentLoads == 0 &&
        appState.router.pendingChatSessionID == nil && importingSessionID == nil &&
        appState.router.drawerThreadSelection == nil && appState.router.goalTaskHandoffRequest == nil &&
        appState.router.approvalAnchorRequest == nil
    }

    private func openFirstConversation(demo: Bool) {
        let thread = ChatThread(title: L10n.string("初次见面"))
        modelContext.insert(thread)
        if demo {
            let hello = ChatEntry(
                role: "assistant", content: L10n.string("你好，很高兴认识你。你希望我怎么称呼你？"),
                thread: thread
            )
            modelContext.insert(hello)
        }
        do {
            try modelContext.save()
        } catch {
            modelContext.delete(thread)
            showNotice("消息未能保存，请检查存储空间后重试。", tier: .persistent)
            return
        }
        currentThreadID = thread.id
        firstConversation.opened(thread.id)
        syncDrawerObjectFromCurrentThread()
        if !demo {
            sendAfterBudgetCheck(
                targetRunID: nil, serviceText: FirstConversation.request(), firstGreeting: true
            )
        }
    }

    /// 导入执行体（消费口与失败重试行共用）：出处先
    /// 行落位、按结果收尾；失败除横幅外另记重试上下
    /// 文（基础止血包 P6——旧口径失败只剩一句横幅、
    /// 想重试只能回列表再点一次）
    func runImport(
        sessionID id: String, channelID: String?,
        focusSnippet: String? = nil, focusRole: String? = nil
    ) async {
        importRetryContext = nil
        // 出处先行落位：导入途中 currentThreadID 变
        // 更触发的同步据此把对象引用派生成 .channel
        appState.router.channelViewingOrigin = channelID.map {
            ChannelViewingOrigin(channelID: $0, sessionID: id)
        }
        let requestID = UUID()
        importRequestID = requestID
        importingSessionID = nil
        importingLoadedCount = nil
        let owner = appState.accountGeneration
        let originID = currentThreadID
        let outcome = await openServerSession(id)
        guard owner == appState.accountGeneration, requestID == importRequestID,
              !Task.isCancelled, outcome != .superseded else { return }
        if outcome == .failed || outcome == .missing {
            guard currentThreadID == originID else { return }
        } else if currentThread?.serverSessionID != id { return }
        if let channelID {
            switch outcome {
            case .superseded: return
            case .switchedExisting, .importedNew:
                // 落点已定：对象引用归频道行（导入途
                // 中的同步可能已派生过，此处收尾钉死）
                appState.router.currentDrawerObject = .channel(channelID)
            case .failed, .missing:
                // 没打开成（仍停在原线程）：出处作废、
                // 对象引用按当前线程回派，不许把胶囊
                // 挂到没在看的频道行上
                appState.router.channelViewingOrigin = nil
                syncDrawerObjectFromCurrentThread()
            }
        }
        if outcome == .failed {
            importRetryContext = (sessionID: id, channelID: channelID)
        }
        // 台账 150：落点已定的打开才排搜索落点（失
        // 败/已删不落点——人还停在原线程）
        if outcome == .switchedExisting
            || outcome == .importedNew,
           let focusSnippet {
            scheduleSearchFocus(
                snippet: focusSnippet, role: focusRole
            )
        }
    }

    /// 搜索落点排期（台账 150＋161）：先在已落盘条
    /// 目里按摘要回找目标（Core SearchTargetResolu-
    /// tion）——找到即排落点（点亮＋收敛，见 land-
    /// SearchFocus）；找不到不再直接落空，转台账
    /// 161 的窗口猎取（timeline＋around 取窗落盘后
    /// 再解析），猎取也无果才如实落空（会话照常开
    /// 着、不假装定位）。线程在等待间被切走即作废
    func scheduleSearchFocus(
        snippet: String, role: String?
    ) {
        guard let thread = currentThread else { return }
        // 本地命中新请求也必须撤销上一次跨页查找。
        let token = beginFocusRequest(for: thread.id)
        if let targetID = resolveSearchTarget(
            in: thread, snippet: snippet, role: role
        ) {
            landSearchFocus(on: targetID, token: token)
        } else {
            // 台账 161：本地未落区（目标还在未回补的
            // 历史深处）不再直接落空——转窗口猎取：
            // timeline 寻址＋around 取窗落盘后再解析
            huntSearchWindow(
                thread: thread, snippet: snippet, role: role, token: token
            )
        }
    }

    /// 搜索落点目标解析（台账 150 口径不变）：在已
    /// 落盘条目里按摘要回找目标条目 id
    func resolveSearchTarget(
        in thread: ChatThread, snippet: String, role: String?
    ) -> UUID? {
        SearchTargetResolution.targetEntryID(
            entries: thread.sortedEntries.map {
                SearchTargetResolution.EntryStub(
                    id: $0.id, role: $0.role,
                    content: $0.content
                )
            },
            snippet: snippet, role: role
        )
    }

    /// 落点执行（台账 150 原拍不变）：等一拍让条目
    /// 进行集，点亮目标行＋经面分发器下达收敛落点；
    /// 线程在等待间被切走即作废
    func landSearchFocus(on targetID: UUID, token: ChatFocusRequest) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard acceptsFocusRequest(token) else { return }
            anchorHighlightEntryID = targetID
            surfaceFocusEntry(targetID)
            try? await Task.sleep(for: .seconds(2.5))
            guard searchHuntToken == token else { return }
            cancelSearchFocus()
        }
    }

    /// 窗口猎取（台账 161）：本地解析落空时的服务
    /// 端正解——拉 timeline 拿 prompt 行号列（分页
    /// 上限 10 页防失控），直达快路（条目文本命中）
    /// 优先、其余自最近一轮起逐轮 around 探针（预
    /// 算 AroundWindowHunt.maxProbes）；命中页按回
    /// 补同款指纹去重落盘，再走本地解析落点。全程
    /// 任一步失败/线程被切走即静默收官——会话照常
    /// 开着、回补仍在后台补齐，不假装定位（150 落
    /// 空口径不变）
    func huntSearchWindow(
        thread: ChatThread, snippet: String, role: String?, token: ChatFocusRequest
    ) {
        guard let target = SessionHistoryTarget(appState: appState, thread: thread, context: modelContext) else {
            cancelSearchFocus()
            return
        }
        let sessionID = target.sessionID
        Task { @MainActor in
            var scheduled = false
            defer {
                if !scheduled, searchHuntToken == token { cancelSearchFocus() }
            }
            var entries: [SessionTimelineEntry] = []
            var cursor: Int64?
            for _ in 0..<10 {
                guard target.isCurrent, acceptsFocusRequest(token) else { return }
                let afterCursor = cursor
                guard let page = try? await appState.performAdmin(
                    { client, config in
                        try await client.sessionTimeline(
                            config: config, id: sessionID,
                            afterRowID: afterCursor,
                            limit: AroundWindowHunt.timelineLimit
                        )
                    }
                ) else {
                    // 首面就失败 → 无从寻址、收官；中途
                    // 失败 → 已拉条目照常进探针（部分时
                    // 间线也够定最近若干轮的坐标）
                    if entries.isEmpty { return }
                    break
                }
                entries.append(contentsOf: page.entries)
                guard let next = page.nextCursor, next != cursor
                else { break }
                cursor = next
            }
            guard target.isCurrent, acceptsFocusRequest(token) else { return }
            let direct = AroundWindowHunt.directPromptRowID(
                entries: entries, snippet: snippet, role: role
            )
            let order = AroundWindowHunt.probeOrder(
                promptRowIDs: entries.map(\.rowID),
                directRowID: direct
            )
            for rowID in order {
                guard target.isCurrent, acceptsFocusRequest(token) else { return }
                guard let page = try? await appState.performAdmin(
                    { client, config in
                        try await client.sessionMessagesAround(
                            config: config, id: sessionID,
                            rowID: rowID,
                            limit: AroundWindowHunt.pageLimit
                        )
                    }
                ) else { continue }
                guard target.isCurrent, acceptsFocusRequest(token) else { return }
                let stubs: [AroundWindowHunt.MessageStub] =
                    page.messages.compactMap { message
                        -> AroundWindowHunt.MessageStub? in
                    guard message.id > 0,
                          let row = Int64(exactly: message.id)
                    else { return nil }
                    return AroundWindowHunt.MessageStub(
                        rowID: row, role: message.role,
                        content: message.content
                    )
                }
                guard AroundWindowHunt.targetRowID(
                    in: stubs, snippet: snippet, role: role
                ) != nil else { continue }
                insertHuntedWindow(page.messages, into: thread)
                if let targetID = resolveSearchTarget(
                    in: thread, snippet: snippet, role: role
                ) {
                    scheduled = true
                    landSearchFocus(on: targetID, token: token)
                }
                return
            }
        }
    }

    /// 猎取命中页落盘：与后台回补同一套组装/去重口
    /// 径（§331 SessionHistoryInserter＋指纹未见过
    /// 滤），已落条目不重复落、反应先对账
    func insertHuntedWindow(
        _ messages: [SessionMessage], into thread: ChatThread
    ) {
        let ordered = SessionHistoryPagePlanner.chronological(SessionHistoryInserter.visiblePage(messages, thread: thread, context: modelContext))
        let items = SessionHistoryImport.richItems(from: ordered)
        SessionHistoryInserter.reconcileReactions(
            items: items, entries: thread.entries
        )
        let existing = thread.entries.map {
            SessionHistoryInserter.fingerprint(of: $0)
        }
        let unseen = SessionHistorySync.unseenItems(
            items, existing: existing
        )
        SessionHistoryInserter.insert(
            items: unseen, into: thread, context: modelContext
        )
        try? modelContext.save()
        if Self.richItemsAffectFileLibrary(unseen) {
            appState.noteFileLibraryChanged()
        }
    }

    /// 打开服务端会话的结果（0.36.29）：频道消费口
    /// 据此定出处与收养提示——切到既有线程与新建导
    /// 入都算落点已定，只有新建导入算「首次收养」；
    /// .missing（§223）＝会话已不在服务器上、本地残
    /// 留已就地清理，与 .failed 的别只在不挂重试条
    enum OpenServerSessionOutcome: Equatable {
        case switchedExisting
        case importedNew
        case superseded
        case failed
        case missing
    }

    /// 打开服务端会话续聊：已有 serverSessionID 关联线
    /// 程直接切换（不重复导入）；否则拉元信息＋消息历
    /// 史导入新线程。导入口径（0.8.0 更新）：user/
    /// assistant 有正文或带图者＋工具调用卡进线程呈现
    /// （SessionHistoryImport.richItems）；工具卡与图
    /// 片只呈现、不进上下文重放（组装只取 user/
    /// assistant 正文，见 send）。
    /// R1 结案（0.21.0）：导入线程自带 serverSessionID，
    /// 发送走 SideChatLink 的会话模式（X-Hermes-
    /// Session-Id 头＋仅本轮新消息）——续聊回合按研
    /// 究档实测链回写同一条服务端会话，不再另起记
    /// 录；旧「无状态重放续聊」口径就此作废。
    /// §237 P6：一页消息落盘（分页导入共用）——
    /// 0.8.0（P1）富内容口径不变：工具调用成卡、图
    /// 片标记剥成路径，呈现层有卡有图；工具卡
    /// role="tool" 不进发送上下文（send 组装只取
    /// user/assistant）
    func insertImportedEntries(
        _ messages: [SessionMessage], into thread: ChatThread
    ) {
        // §331：组装单点收口 SessionHistoryInserter
        // （导入首开与后台回补共用一份，见该文件）
        SessionHistoryInserter.insert(
            messages: messages, into: thread, context: modelContext
        )
        let items = SessionHistoryImport.richItems(from: messages)
        if !SessionHistoryImport.visibleTranscript(messages).flatMap(\.attachments).isEmpty
            || Self.richItemsAffectFileLibrary(items) {
            appState.noteFileLibraryChanged()
        }
    }

    /// 历史富内容项是否含进资源库的聊天交付
    static func richItemsAffectFileLibrary(
        _ items: [SessionHistoryImport.RichItem]
    ) -> Bool {
        for item in items {
            if !item.imagePaths.isEmpty || !item.fileRefs.isEmpty {
                return true
            }
            let scans = EntryScanMemo.scans(
                entryID: UUID(),
                content: item.content,
                remoteImagePaths: item.imagePaths
            )
            if !scans.deliveryIDs.isEmpty
                || !scans.standalonePaths.isEmpty
                || !scans.inlineCandidates.isEmpty {
                return true
            }
        }
        return false
    }

    func openServerSession(
        _ id: String
    ) async -> OpenServerSessionOutcome {
        let owner = appState.accountGeneration
        let requestID = importRequestID
        let originID = currentThreadID
        func stillOpening() -> Bool {
            !Task.isCancelled && owner == appState.accountGeneration
                && requestID == importRequestID && currentThreadID == originID
        }
        func boundThread() -> ChatThread? {
            if let existing = threads.first(where: {
                $0.modelContext === modelContext && !$0.isDeleted && $0.serverSessionID == id
            }) { return existing }
            var query = FetchDescriptor<ChatThread>(predicate: #Predicate { $0.serverSessionID == id })
            query.fetchLimit = 1
            return try? modelContext.fetch(query).first
        }
        if let existing = boundThread() {
            currentThreadID = existing.id
            return .switchedExisting
        }
        guard importingSessionID == nil else { return .failed }
        importingSessionID = id
        defer {
            if importRequestID == requestID {
                importingSessionID = nil
                importingLoadedCount = nil
            }
        }
        do {
            let session = try? await appState.performAdmin { client, config in
                try await client.serverSession(config: config, id: id)
            }
            // §237（基础正解批 P6）：导入改分页——
            // limit/offset/order=latest 取最新一页
            // （100 条）先落盘、先建线程、先切换，首
            // 屏不等全量；其后逐页向前补全（offset 只
            // 前进、按消息 id 去重），不许再整表一次
            // 性载入（旧 sessionMessages 全量口径退役
            // 于此路——§331 起它只作分页失败时的降级
            // 二级，见下方首屏取数）
            guard stillOpening() else { return .superseded }
            let pageSize = SessionHistoryPagePlanner.pageSize
            // §331 首屏取数（降级链一级→二级）：分页
            // 失败（非不存在）不许整段「载入失败」——
            // 降级无参全量拉取；全量也失败则走空开
            // （三级，见 catch 内分支前的 openEmpty 分
            // 支）。不存在（404）不降级：直抛外层走
            // §223 .missing 清理
            let firstPage: [SessionMessage]
            var historyComplete = false
            do {
                firstPage = try await appState.performAdmin {
                    client, config in
                    try await client.sessionMessagesPage(
                        config: config, id: id,
                        limit: pageSize, offset: 0
                    )
                }
            } catch let pageError {
                guard stillOpening() else { return .superseded }
                if let hermesError = pageError as? HermesError,
                   hermesError.isSessionNotFound {
                    throw pageError
                }
                do {
                    firstPage = try await appState.performAdmin {
                        client, config in
                        try await client.sessionMessages(
                            config: config, id: id
                        )
                    }
                    historyComplete = true
                } catch let fullError {
                    if let hermesError = fullError as? HermesError,
                       hermesError.isSessionNotFound {
                        throw fullError
                    }
                    // 降级三级：会话本体在目录里存在
                    // （用户亲手点开的）——空线程先开、
                    // 先可读可发，历史记未同步、后台回
                    // 补接手；整段失败呈现就此退役
                    guard stillOpening() else { return .superseded }
                    if let existing = boundThread() {
                        currentThreadID = existing.id
                        return .switchedExisting
                    }
                    let thread = ChatThread(
                        title: SessionHistoryImport.threadTitle(
                            session: session, entries: []
                        )
                    )
                    thread.serverSessionID = id
                    thread.serverSeeded = true
                    thread.seedSyncState = .serverHeld
                    thread.historyUnsynced = true
                    thread.historyServerCount =
                        session?.messageCount ?? 0
                    thread.historyLoadedCount = 0
                    if let started = session?.startedDate {
                        thread.createdAt = started
                    }
                    thread.updatedAt = session?.endedDate
                        ?? session?.startedDate ?? Date()
                    modelContext.insert(thread)
                    try? modelContext.save()
                    currentThreadID = thread.id
                    scheduleHistoryBackfillIfNeeded(thread: thread)
                    return .importedNew
                }
            }
            guard stillOpening() else { return .superseded }
            if let existing = boundThread() {
                currentThreadID = existing.id
                return .switchedExisting
            }
            let firstChronological =
                SessionHistoryPagePlanner.chronological(firstPage)
            // 标题仍走旧口径（首条用户消息摘要同源；
            // 取数范围改为第一页——有服务端标题时恒
            // 以服务端为准，不受影响）
            let titleEntries = SessionHistoryImport.importableEntries(
                from: firstChronological
            )
            let thread = ChatThread(
                title: SessionHistoryImport.threadTitle(
                    session: session, entries: titleEntries
                )
            )
            thread.serverSessionID = id
            // 0.27.0：导入线程出生即带服务端历史——种
            // 子位直接置真，发送计划走会话模式（绑合
            // 并桶的两条 id 例外：sendPlan 对桶恒判先
            // 链接解绑，见 SideChatLink）
            thread.serverSeeded = true
            thread.seedSyncState = .serverHeld
            thread.historyServerCount = session?.messageCount ?? 0
            if let started = session?.startedDate {
                thread.createdAt = started
            }
            thread.updatedAt = session?.endedDate
                ?? session?.startedDate ?? Date()
            modelContext.insert(thread)
            guard let target = SessionHistoryTarget(appState: appState, thread: thread, context: modelContext) else {
                modelContext.delete(thread)
                return .superseded
            }
            insertImportedEntries(firstChronological, into: thread)
            // 首屏先保存未完成标记。切换或取消时旧分页任务不再更新线程。
            thread.historyUnsynced = true
            thread.historyLoadedCount = thread.entries.count
            try? modelContext.save()
            importingLoadedCount = firstPage.count
            currentThreadID = thread.id
            // 后续页逐页补全：条目自带服务端时刻、
            // 呈现按时刻排序，后到的旧页落位不乱序；
            // §331：中途失败不再整段报错——已落盘部
            // 分保留、线程记未同步、后台回补续拉（缺
            // 的只是更早的历史，会话照常可读可发）
            // 5b：与后台回补同一走查状态机——重复页
            // 终止（旧口径 seenIDs 只去重不终止，服务
            // 端忽略 offset 时无限翻页＋每页保存）
            func stillImporting() -> Bool {
                target.isCurrent && requestID == importRequestID && currentThreadID == thread.id
            }
            var walk = HistoryPageWalk(
                pageSize: pageSize,
                expectedTotal: thread.historyServerCount
            )
            var walkDecision = walk.accept(
                pageIDs: firstPage.map(\.id), currentOffset: 0
            )
            var walkStuck = walkDecision == .stuck
                || walkDecision == .budgetExhausted
            var pagesSinceSave = 0
            while !historyComplete,
                  case .advance(let offset) = walkDecision {
                guard stillImporting() else { return .superseded }
                let page: [SessionMessage]
                do {
                    page = try await appState.performAdmin {
                        client, config in
                        try await client.sessionMessagesPage(
                            config: config, id: id,
                            limit: pageSize, offset: offset
                        )
                    }
                } catch {
                    guard stillImporting() else { return .superseded }
                    thread.historyUnsynced = true
                    thread.historyLoadedCount = thread.entries.count
                    try? modelContext.save()
                    scheduleHistoryBackfillIfNeeded(thread: thread)
                    return .importedNew
                }
                guard stillImporting() else { return .superseded }
                let seenBeforePage = walk.seenIDs
                walkDecision = walk.accept(
                    pageIDs: page.map(\.id),
                    currentOffset: offset
                )
                if walkDecision == .stuck {
                    walkStuck = true
                    break
                }
                // 预算页已计入 uniqueCount，落完本页才停止。
                if walkDecision == .budgetExhausted { walkStuck = true }
                let visible = SessionHistoryInserter.visiblePage(page, thread: thread, context: modelContext)
                let fresh = SessionHistoryPagePlanner.unseen(
                    visible, seenIDs: seenBeforePage
                )
                if !fresh.isEmpty {
                    insertImportedEntries(
                        SessionHistoryPagePlanner.chronological(fresh),
                        into: thread
                    )
                }
                // 保存分批（5b）：进度数逐页更新、落盘
                // 每 5 页一次，收尾必存
                pagesSinceSave += 1
                if pagesSinceSave >= 5 {
                    try? modelContext.save()
                    pagesSinceSave = 0
                }
                importingLoadedCount = walk.uniqueCount
                await Task.yield()
            }
            guard stillImporting() else { return .superseded }
            // 拉齐记账：唯一处理量对齐已知总数（或总
            // 数未知而分页拉尽）才清未同步位；重复页
            // 卡死未对齐保持位置并排后台回补
            thread.historyLoadedCount = thread.entries.count
            if thread.historyServerCount > 0
                ? walk.uniqueCount >= thread.historyServerCount
                : (historyComplete || walkDecision == .exhausted)
                    && !walkStuck {
                thread.historyUnsynced = false
            } else {
                thread.historyUnsynced = true
                scheduleHistoryBackfillIfNeeded(thread: thread)
            }
            try? modelContext.save()
            return .importedNew
        } catch {
            guard stillOpening() else { return .superseded }
            // §223：会话已不在服务器上（他处已删、本
            // 地残留行被点开）——清侧账与目录行让残留
            // 行就地消失，文案只给人话、不许状态码原
            // 文上屏（旧路 HermesError.userMessage 把
            // 「404」直甩用户即此病）；走 .missing、
            // 不挂重试条（删都删了，重试无义）
            if let hermesError = error as? HermesError,
               hermesError.isSessionNotFound {
                appState.sessionLedger
                    .noteOpenedSessionMissing(
                        sessionID: id, appState: appState
                    )
                errorMessage = L10n.string(
                    "这条会话已不在服务器上，本地列表已同步清理。"
                )
                return .missing
            }
            // 聊天可靠性包：网络类失败与业务失败分开
            // 说——这条会话本机还没有副本（导入从未
            // 成功过），断网时不是「记录丢了」、是
            // 「还没存到本机」，文案照实说、别让用户
            // 以为记录被清
            if let hermesError = error as? HermesError,
               hermesError.isTransient {
                errorMessage = L10n.string("网络不可用，这条会话还没存到本机，联网后就能打开。")
            } else if error is URLError {
                errorMessage = L10n.string("网络不可用，这条会话还没存到本机，联网后就能打开。")
            } else if let hermesError = error as? HermesError {
                presentError(hermesError)
            } else {
                errorMessage = L10n.string("会话导入失败，请稍后重试。")
            }
            return .failed
        }
    }

    /// FA-1：讨论信号待发判定——线程有待发关联、
    /// 且线程内尚无任何用户条目（本轮将落的即首
    /// 句）才返回帖 id；关联在但已有用户条目＝首句
    /// 时机已过（信号只认首句，过期不补发）
    func feedDiscussSignalTarget(thread: ChatThread) -> String? {
        guard let postID = appState.sessionLedger.feedDiscussPostID(
            forThreadID: thread.id
        ) else { return nil }
        guard !thread.sortedEntries.contains(where: {
            $0.role == "user"
        }) else { return nil }
        return postID
    }

    /// 讨论信号销账（只报一次，防第二句重复触发）
    func fireFeedDiscussSignal(
        postID: String, threadID: UUID, firstText: String
    ) {
        // 讨论信号旧文件账已退役：原生 discuss/love
        // 端点记账，本口只销账防重复触发。
        _ = (postID, firstText)
        appState.sessionLedger.clearFeedDiscuss(forThreadID: threadID)
    }

    func withChatBudget(_ action: @escaping @MainActor () -> Void) {
        guard TokenBudgetPolicy.enabled(scope: TokenBudgetPolicy.scope(appState)) else { action(); return }
        guard !checkingBudget else { return }
        checkingBudget = true
        let thread = currentThreadID
        let owner = appState.accountGeneration
        Task { @MainActor in
            defer {
                checkingBudget = false
                if owner == appState.accountGeneration, budgetNotice == nil { consumeGoalTaskHandoffIfNeeded() }
            }
            let message = await TokenBudgetPolicy.check(appState)
            guard thread == currentThreadID, owner == appState.accountGeneration else { return }
            if let message { budgetNotice = message } else { action() }
        }
    }

    func consumeGoalTaskHandoffIfNeeded() {
        guard !checkingBudget, let request = appState.router.goalTaskHandoffRequest,
              currentThread?.id == request.threadID,
              !consumedGoalTaskHandoffs.contains(request.id) else { return }
        withChatBudget {
            guard currentThread?.id == request.threadID,
                  appState.router.goalTaskHandoffRequest?.id == request.id else { return }
            consumedGoalTaskHandoffs.insert(request.id)
            appState.router.goalTaskHandoffRequest = nil
            sendAfterBudgetCheck(targetRunID: nil, serviceText: request.prompt)
        }
    }

    func send(mode: BusyInputMode = .default) {
        if let currentThreadID, engine.rewindingThreads.contains(currentThreadID) {
            showNotice("正在更新这段对话，请稍后再发。")
            return
        }
        guard pendingAttachmentLoads == 0 else {
            showNotice("附件还在载入，完成后再发送。")
            return
        }
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else { return }
        let draft = input
        let files = attachments.map(\.id)
        let quote = pendingQuote
        let feed = pendingFeedQuote
        let source = pendingSourceQuote
        let sendThread = currentThreadID
        let account = appState.accountGeneration
        let target = BusySendPolicy.targetRunID(
            mode: mode, text: draft, hasAttachments: !files.isEmpty,
            ready: appState.gatewaySync.isReady && visibleClarify == nil, run: visibleRunEntry)
        // 拆门8：预算门移出气泡前——先上屏落账，
        // 预算异步核查只挡投递不挡气泡
        guard sendThread == currentThreadID, account == appState.accountGeneration,
              pendingAttachmentLoads == 0, draft == input, files == attachments.map(\.id), quote == pendingQuote,
              feed == pendingFeedQuote, source == pendingSourceQuote else { return }
        sendAfterBudgetCheck(targetRunID: target, budgetAsync: true)
    }

    func sendAfterBudgetCheck(
        targetRunID: String?, serviceText: String? = nil, retrying: ChatEntry? = nil,
        firstGreeting: Bool = false, budgetAsync: Bool = false
    ) {
        #if DEBUG
        let tapTime = ContinuousClock.now
        #endif
        let usesDraft = serviceText == nil && retrying == nil
        let text = (retrying?.content ?? serviceText ?? input).trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = usesDraft ? attachments : []
        let quote = usesDraft ? pendingQuote : retrying?.quote
        let feedQuote = usesDraft ? pendingFeedQuote : nil
        let sourceQuote = usesDraft ? pendingSourceQuote : retrying?.sourceQuote
        let combinedSourceQuote = sourceQuote ?? feedQuote.map(SourceQuote.feed)
        guard !text.isEmpty || !pending.isEmpty else { return }
        // 仅当「当前会话」真有待批审批时拦截发送；
        // 其他会话的审批卡不得卡死本会话（大厂：忙碌会话级）。
        if activeRunApproval != nil,
           activeRunThreadID == nil
            || activeRunThreadID == currentThread?.id {
            showNotice(
                L10n.string("当前工具调用需要你先批准或拒绝"),
                tier: .brief
            )
            scrollToBottom(animated: true)
            return
        }
        // D3（DESIGN §352）：编辑态在武装时发送分
        // 流——target 之后还有已落定轮次（rounds-
        // After>0）先弹破坏性确认：稿快照暂存、发
        // 送舱原样不动，取消即回编辑态；末轮直走
        // performEditSend。快照口径与下方正常发送
        // 同（text/pending/quote/feedQuote/source-
        // Quote 四件已在本函数起手取齐）
        if usesDraft, let target = editSentTarget {
            let draft = EditSendDraft(
                text: text, attachments: pending,
                quote: quote, feedQuote: feedQuote,
                sourceQuote: sourceQuote
            )
            if let thread = currentThread,
               RewindTurnSlicing.roundsAfter(
                   target: target.entryID,
                   in: thread.sortedEntries
               ) > 0 {
                pendingEditSend = draft
                return
            }
            performEditSend(draft: draft, target: target)
            return
        }
        // H2-a：发送新消息即停播（施工图 3.3 播放态
        // 管理口径）——只在真发送的路径上停，守卫退
        // 回的空发不打扰正在听的朗读
        SpeechPlayer.shared.stop()
        // 触感口径（2026-11-14 定版，覆盖 0.3.2「发送
        // 起手不挂触感」）：发送动作补最轻档 impact
        // .light，落点在条目落盘上屏处（见下方 insert
        // 后）——前置校验退回路径（定位失败）不许
        // 响，响必须与「消息真发出了」同因果；§414
        // 起旧轮未落定不再退回：条目落位待发、同落
        // 盘点响；AI 长回复完成触感由前台落定统一处理。
        guard let thread = ensureThread() else { return }
        func consumeDraft(keepingNotice: Bool = false) {
            guard usesDraft else { return }
            invalidateAttachmentIntake()
            withAnimation(reduceMotion ? nil : SendFlightMotion.clearDraft) { input = "" }
            attachments = []
            pendingQuote = nil
            pendingQuoteIsFork = false
            pendingFeedQuote = nil
            pendingSourceQuote = nil
            errorMessage = nil
            if !keepingNotice { dismissNotice() }
            appState.sideChats.setDraft("", for: thread.id)
        }
        // 常驻分身本地生命周期命令拦截（/spawn、/close @分身名、关闭分身等）：
        // 本地即时生效，不浪费一次模型请求
        if usesDraft, pending.isEmpty, unsentEditTargetID == nil,
           let command = ResidentSubagentCommand.parse(
               text,
               activeAgents: residentSubagents.activeAgents(in: thread.id.uuidString)
           ) {
            switch command {
            case .spawn(let name, let roleSummary, let passThroughToModel):
                let agent = residentSubagents.enlist(
                    name: name,
                    roleSummary: roleSummary,
                    in: thread.id.uuidString
                )
                Haptics.success()
                showNotice("常驻分身 @\(agent.name) 已上线，随时可 @ 派活或点卡片 × 关闭")
                if !passThroughToModel { consumeDraft(keepingNotice: true); return }
            case .closeNamed(let target):
                consumeDraft()
                if let removed = residentSubagents.dismiss(named: target, in: thread.id.uuidString) {
                    Haptics.light()
                    showNotice("已关闭常驻分身 @\(removed.name)")
                } else {
                    showNotice("当前对话未找到名为「\(target)」的常驻分身")
                }
                return
            case .closeAll:
                consumeDraft()
                let count = residentSubagents.dismissAll(in: thread.id.uuidString)
                Haptics.light()
                showNotice(count > 0 ? "已关闭本对话全部 \(count) 位常驻分身" : "当前对话没有在线常驻分身")
                return
            }
        }
        // 忙时按已选方式发送，补充收到确认后才归入当前轮。
        // §414（修复包一·路三）：未发送条目原位编辑
        // 的武装在本线程发送时消费——新内容写回原条
        // 目本体（同 id、同位置、不删条重建）再走发
        // 件箱统一重发口；目标已落定/已撤回则武装过
        // 期作废、走正常发送；目标在别的线程时不消
        // 费（回其线程发送才轮到它），目标已不存在
        // 时武装作废
        if usesDraft, let targetID = unsentEditTargetID {
            if let target = thread.entries.first(
                where: { $0.id == targetID }
            ) {
                guard !engine.preparingContext.contains(targetID), !pumpInFlightEntryIDs.contains(targetID),
                      isOutboxEntry(target) else {
                    unsentEditTargetID = nil
                    unsentEditFilesRepresented = false
                    showNotice("原消息的状态已变化，编辑内容已保留。请确认后再发送。")
                    return
                }
                let filesRepresented = unsentEditFilesRepresented
                unsentEditTargetID = nil
                unsentEditFilesRepresented = false
                if isOutboxEntry(target) {
                    consumeDraft()
                    performUnsentEditSend(
                        target: target, thread: thread,
                        text: text, pending: pending,
                        quote: quote,
                        combinedSourceQuote: combinedSourceQuote,
                        filesRepresented: filesRepresented
                    )
                    return
                }
            } else if !threads.contains(where: {
                $0.entries.contains { $0.id == targetID }
            }) {
                unsentEditTargetID = nil
                unsentEditFilesRepresented = false
            }
        }
        // FA-1：动态讨论信号的待发判定要在本轮条目
        // 落盘前算——本线程若由动态「讨论」建聊而来
        // 且从未发过用户消息，本条即首句（信号 note
        // 只许取首句，契约 rev2 §1.9）；判定收口在
        // feedDiscussSignalTarget，落盘后据此发信号
        let feedDiscussPostID = feedDiscussSignalTarget(thread: thread)
        // 只有首次链接或仍需补历史的线程才读取旧消息。快照必须早于本轮消息落盘。
        let linkID = thread.id == appState.sessionLedger.mainThreadID
            ? appState.sessionLedger.mainServerSessionID : thread.serverSessionID
        let seedSnapshot = Self.sendSeedSnapshot(thread: thread, sessionID: linkID)
        let imageDatas = pending.compactMap(\.imageData)
        let filePayloads = pending.compactMap(\.filePayload)
        // §135 D 案打点：发送帧起手时刻（条目落盘前）
        // ——落盘→链接、首帧复核、发送→落定三段读数
        // 以此为零点（记账点见 sendPinToken 递增处、
        // 复贴复核点与 applySettledTurn 入口）
        sendFrameStartedAt = Date()
        sendFrameRestickLogged = false
        let newEntry = ChatEntry(
            role: "user", content: text, thread: thread,
            imageData: imageDatas.first, imageDatas: imageDatas,
            quote: quote, sourceQuote: combinedSourceQuote
        )
        #if DEBUG
        ChatLagProbe.trackSend(id: newEntry.id, start: tapTime)
        #endif
        modelContext.insert(newEntry)
        newEntry.turnOwnerID = newEntry.id
        if firstGreeting { newEntry.turnPartRole = FirstConversation.greetingRole }
        newEntry.setPendingFiles(filePayloads.count)
        if let targetRunID {
            newEntry.steerTargetRunID = targetRunID
            // 暂按独立消息排版，收到引导确认后才并回原轮。
            newEntry.turnPartRole = "requeuedSteer"
        }
        let oldTitle = thread.title
        let oldUpdatedAt = thread.updatedAt
        // 0.7.0（M3）：主线标题恒「主线」、不被首条消息
        // 派生覆盖——主线线程标题在钦定落位时即为「主线」
        // 本就不进本分支，此守卫是双保险
        if thread.title == "新会话", thread.id != appState.sessionLedger.mainThreadID {
            thread.title = text.isEmpty ? "图片消息" : String(text.prefix(20))
        }
        thread.updatedAt = Date()
        // §237（P1）：发送状态入队与本轮条目落盘合并为单次同步 save()，消除发送首帧双写盘卡顿
        newEntry.markSendState(.queued, in: modelContext, save: false)
        // Persist the two identities together. A restart must only resume the
        // new attempt, never resubmit the already-admitted server row.
        let originalMode = retrying.flatMap { BusyModeStore.entryMode($0.id) }
        if let retrying {
            Self.stageRunRetry(original: retrying, attempt: newEntry, in: modelContext)
        }
        do {
            try modelContext.save()
        } catch {
            modelContext.delete(newEntry)
            if let retrying {
                retrying.markSendState(.failed, in: modelContext, save: false)
                if let originalMode { BusyModeStore.setEntryMode(originalMode, for: retrying.id) }
            }
            thread.title = oldTitle
            thread.updatedAt = oldUpdatedAt
            sendFrameStartedAt = nil
            showNotice("消息未能保存，请检查存储空间后重试。", tier: .persistent)
            return
        }
        if let retrying {
            appState.turnState.clear(entryID: retrying.id)
            errorMessage = nil
        }
        if usesDraft, firstConversation.threadID != nil { firstConversation.dismissSuggestions() }
        consumeDraft()
        BusyModeStore.setEntryMode(targetRunID == nil ? .queue : .steer, for: newEntry.id)
        rememberOutgoingFiles(filePayloads, for: newEntry.id)
        preparingSend = newEntry
        sendPinToken += 1
        sessionSentEntryIDs.insert(newEntry.id)
        if !imageDatas.isEmpty { optimisticAttachments[newEntry.id] = imageDatas }
        if usesDraft {
            nativeHandle.beginOutgoingBubble(newEntry.id)
            composerStore.sendFlight.launch(entry: newEntry, reduceMotion: reduceMotion)
            Haptics.impact(.light)
        } else if retrying != nil {
            // Keep the successful-send check without animating the draft's send button.
            composerStore.sendFlight.launch(entry: newEntry, reduceMotion: true)
        }
        if !filePayloads.isEmpty {
            stagedSendStore.stageDetached(
                entryID: newEntry.id,
                payloads: filePayloads.map {
                    StagedSendPayload(name: $0.name, data: $0.data)
                }
            )
        }
        // FA-1：首句已落盘——发讨论信号（销账先行、
        // 只报一次；note 只取首句里的自述偏好句，
        // 无则不带、桥记弱信号）
        if let feedDiscussPostID {
            fireFeedDiscussSignal(
                postID: feedDiscussPostID, threadID: thread.id,
                firstText: text
            )
        }
        // §414（修复包一·路一）：本线程有未落定 run
        // 账本（切后台/杀进程遗留或对账未完）时不再
        // 整轮弹回——条目已按上方正常口径落盘，本
        // 处只改投递时机：挂待发标记原位呈现（时钟
        // 标记＋发件箱成员资格；待发身份另受整段替
        // 换与半截回填的候选界保护、不陪葬，种子口
        // 径亦排除待发、不双账），先触发旧轮对账；
        // 旧轮落定后由发件箱 drain 按落盘序自动真
        // 发（派发钩子在 launchTurn/resendPending 的
        // 消费环收尾与 resumeRunIfNeeded 出口）。
        // 0.31.0「同会话同时至多一轮在飞」的互斥不
        // 变——改的是投递面（落位排队），不是取消
        // 互斥
        // §451（发送机制换代）：账本停车分支退役——
        // 本条不再等上一轮落定：下方 launchTurn 登
        // 记工单入提交泵，本条立即提交、服务端 FIFO
        // 排班（§419 的客户端排队形态就此作废）；变
        // 色只挂受理回执（markAcceptedEntryAccepted
        // 在 POST 202 同点），上一轮还在生成不挡本
        // 条满色
        let activeResidents = residentSubagents.activeAgents(in: thread.id.uuidString)
        let baseOutgoingText = ChatMentionQuery.enrichedOutgoingPrompt(
            for: text,
            knownProfiles: mergedMentionProfiles(for: thread.id.uuidString),
            residentAgents: activeResidents
        )
        // prompt.submit 只发送本轮内容，历史由会话持有。保留引用、提及和设备授权信息。
        let context = [ChatMessage(role: "user", content: MessageQuote.outgoingContent(
            userText: baseOutgoingText, quote: quote, sourceQuote: combinedSourceQuote
        ))]
        // 仅从原始输入识别设备意图，避免角色描述或引用内容触发读取。
        let injectionExclusions: Set<DeviceSourceID> = []
        // 拆门8：气泡已上屏落账，预算异步核查在此
        // 挡投递；超额条目落失败态不投递不双投
        let launchNow: @MainActor () -> Void = { [self] in
        if usesDraft, !appState.isDemo, ClientDeviceContextInjector.needsEnrichment(for: text, excluding: injectionExclusions) {
            let owner = appState.accountGeneration
            let id = newEntry.id
            engine.preparingContext.insert(id)
            Task { @MainActor in
                let outcome = await ClientDeviceContextInjector.enrichOutgoingText(
                    text,
                    excluding: injectionExclusions
                )
                guard owner == appState.accountGeneration,
                      engine.preparingContext.remove(id) != nil, thread.modelContext != nil else { return }
                guard newEntry.modelContext != nil, newEntry.thread?.id == thread.id,
                      newEntry.sendState == .queued else {
                    engine.kickPump(thread: thread)
                    return
                }
                if let hint = outcome.deniedPermissionHint, currentThreadID == thread.id {
                    showNotice(hint, tier: .brief)
                }
                launchTurn(
                    thread: thread, userEntry: newEntry, text: baseOutgoingText,
                    filePayloads: filePayloads, presetFilePaths: [],
                    seedSnapshot: seedSnapshot, context: context,
                    deviceSnapshot: outcome.contextBlock
                )
            }
        } else {
            // 文件真发送（0.36.29，契约实测冻结后开放）：
            // 待发文件在轮次起手逐个上传到服务端
            // attachments/，回执路径拼进尾条 input 的
            // @file 引用（见 launchTurn 内）；原「尚未开
            // 放」notice 随本版退役
            launchTurn(
                thread: thread, userEntry: newEntry, text: baseOutgoingText,
                filePayloads: filePayloads, presetFilePaths: [],
                seedSnapshot: seedSnapshot, context: context
            )
        }
        }
        if budgetAsync, TokenBudgetPolicy.enabled(scope: TokenBudgetPolicy.scope(appState)) {
            // 核查期泵隔离：条目在 preparing 集内泵跳过
            engine.preparingContext.insert(newEntry.id)
            let owner = appState.accountGeneration
            Task { @MainActor in
                let message = await TokenBudgetPolicy.check(appState)
                engine.preparingContext.remove(newEntry.id)
                guard owner == appState.accountGeneration,
                      newEntry.modelContext != nil, newEntry.sendState == .queued else { return }
                if let message {
                    budgetNotice = message
                    markTurnFailed(entry: newEntry, failureKind: .prepareFailed)
                } else { launchNow() }
            }
        } else { launchNow() }
    }

    /// 静默拉取常驻专家分身花名册，供对话内 `@` 召唤浮层与 `@全员` 编排使用
    func refreshMentionRosterIfNeeded(force: Bool = false) async {
        guard !isLoadingMentionRoster else { return }
        if !force && !mentionRosterProfiles.isEmpty { return }
        guard appState.config != nil else { return }
        isLoadingMentionRoster = true
        defer { isLoadingMentionRoster = false }
        if let profiles = try? await appState.performAdmin({ client, config in
            try await client.profiles(config: config)
        }) {
            mentionRosterProfiles = profiles
        }
    }

    /// 合并当前房间常驻分身与服务端专家档案，供 `@` 提及共用
    func mergedMentionProfiles(for threadID: String?) -> [ProfileItem] {
        let residents = residentSubagents.activeAgents(in: threadID).map { $0.asProfileItem() }
        let residentNames = Set(residents.map { $0.name.lowercased() })
        let remote = mentionRosterProfiles.filter { !residentNames.contains($0.name.lowercased()) }
        return residents + remote
    }

    /// 出站上下文组装（send 与失败重发共用出口）：
    /// 0.4.1 起走 MessageQuote.outgoingContent——带引
    /// 用的消息（含本轮新消息与历史回放）把引用块拼
    /// 进 content，引用在每轮重放里持续在场；无引用
    /// 的消息原样（纯函数保证）。0.8.0：先滤角色再取
    /// 尾 20——工具卡条目（role="tool"）只呈现、永不
    /// 进重放上下文；§123/§165：系统锚定条目（回响＋
    /// 审批锚定，isSystemAnchored）同样只呈现、永不
    /// 进上下文。尾条带图时最后一条用户消息改多模态
    /// parts 编码（图片走 OpenAI image_url + data:
    /// base64；服务端/模型不支持时错误经 errorBanner
    /// 如实呈现，不假装发过）——图片全集取尾条条目
    /// 本体（send 落盘时即全集入条目、重发时条目即
    /// 事实源，两路同值）
    func outgoingContext(
        of thread: ChatThread, tailEntry: ChatEntry,
        text: String, quote: MessageQuote?,
        sourceQuote: SourceQuote?
    ) -> [ChatMessage] {
        let entries = thread.sortedEntries
        return outgoingContext(
            history: Array(entries.prefix { $0.id != tailEntry.id }),
            text: text, quote: quote, sourceQuote: sourceQuote
        )
    }

    /// 已排序历史版本（2026-12-06 卡顿修）：history＝
    /// 尾条之前的有序条目，组装口径与上式逐字一致
    func outgoingContext(
        history entries: [ChatEntry],
        text: String, quote: MessageQuote?,
        sourceQuote: SourceQuote?
    ) -> [ChatMessage] {
        let history = entries.reversed().lazy
            .filter { ($0.role == "user" || $0.role == "assistant") && !$0.isSystemAnchored && !$0.isVaultReceipt }
            .prefix(19)
        var context: [ChatMessage] = history.reversed().map { entry in
            ChatMessage(role: entry.role, content: MessageQuote.outgoingContent(
                userText: entry.content, quote: entry.quote, sourceQuote: entry.sourceQuote
            ))
        }
        context.append(ChatMessage(role: "user", content: MessageQuote.outgoingContent(
            userText: text, quote: quote, sourceQuote: sourceQuote
        )))
        return context
    }

    /// 一轮的投递登记（send 与失败重发共用）：§451
    /// 起只登记提交工单＋踢提交泵——上传/定形/POST
    /// 由泵按线程内序串行执行（performSubmission/
    /// performSubmit），受理后的事件消费与对账由消
    /// 费环按提交序逐轮接（kickConsumer）。旧形态
    /// （本函数内联「上传→定形→驱动一条龙＋
    /// sendTask 承载」）退役：它把投递与消费焊死，
    /// 是「同会话至多一轮在飞」客户端排队的结构根
    /// 源。回滚路见 DESIGN §451（不设旗开关、
    /// revert 本包提交、无数据迁移）
    func launchTurn(
        thread: ChatThread, userEntry: ChatEntry, text: String,
        filePayloads: [(name: String, data: Data)],
        presetFilePaths: [String],
        seedSnapshot: [SeedEntry], context: [ChatMessage],
        deviceSnapshot: ClientDeviceContextInjector.Snapshot? = nil
    ) {
        // 忙时模式在发送时捕获并落账：重发沿用本条
        // 原模式，新发取输入区当前选择
        let busyMode = BusyModeStore.entryMode(userEntry.id)
            ?? BusyInputMode.default
        // Demo conversations are local-only. The persistent
        // submission pump and canonical gateway deliberately skip them.
        if appState.isDemo {
            userEntry.markSendState(.delivered, in: modelContext)
            return
        }
        submitJobs[userEntry.id] = SubmitJob(
            thread: thread, userEntry: userEntry, text: text,
            filePayloads: filePayloads,
            presetFilePaths: presetFilePaths,
            seedSnapshot: seedSnapshot, context: context,
            frameStartedAt: sendFrameStartedAt,
            deviceSnapshot: deviceSnapshot,
            busyMode: busyMode,
            restoreStagedFiles: !sessionSentEntryIDs.contains(userEntry.id)
        )
        engine.kickPump(thread: thread)
    }

    /// 本轮失败的统一落点（基础止血包 P1/P2）：条目
    /// 留原地挂失败标记——不删条目、不回退输入框；
    /// 文件载荷在场时暂存供重发补传。成功落定清标记
    /// 在 applySettledTurn，重发启动清标记在 resend-
    /// FailedEntry。
    /// 发送失败机制包：成因同点落账（turnState.
    /// setFailureKind）——政策准入与呈现投影的唯一
    /// 材料；旧落点不记成因，成因只活在各出口的局
    /// 部变量里，政策只能看状态、呈现只能拼整句。
    /// 横幅单槽指向（failedResendEntryID）随语义 5
    /// 退役：横幅不再指向任何单条
    func markTurnFailed(
        entry: ChatEntry,
        filePayloads: [(name: String, data: Data)] = [],
        failureKind: SendFailureKind
    ) {
        // §237：失败标记走统一状态写口（sendStateRaw
        // 与 sendFailed 同步落盘，不许再散写）
        entry.markSendState(.failed, in: modelContext)
        appState.turnState.setFailureKind(
            entryID: entry.id, kind: failureKind
        )
        if !filePayloads.isEmpty {
            failedFilePayloads[entry.id] = filePayloads
            // §237 P1：载荷同步落盘暂存——进程重启后
            // 内存格不在，凭条目 id 仍能重建补传
            stagedSendStore.stageDetached(
                entryID: entry.id,
                payloads: filePayloads.map {
                    StagedSendPayload(name: $0.name, data: $0.data)
                }
            )
        }
    }

    /// run 落定失败的标记落点（P2）：按账本里的用户
    /// 条目 id 回找条目挂标记——条目已不在（线程被
    /// 清）则静默跳过。成因走运行面分类（语义 3：
    /// 生成失败永不自动重发，kind 落账即钉死）
    func markRunFailure(
        entry: RunLedgerEntry, in thread: ChatThread,
        failure: HermesError
    ) {
        guard let userEntry = thread.entries.first(
            where: { $0.id.uuidString == entry.userEntryID }
        ) else { return }
        markTurnFailed(
            entry: userEntry,
            failureKind: SendFailureKind.classify(run: failure)
        )
    }

    /// 失败条目重发（基础止血包 P1/P2，微信点感叹号
    /// 口径；§414 改判原位）：恒以原条目本体再走一
    /// 轮——同 id、同位置、clientMessageID 不动（服
    /// 务端凭幂等键回原 run 不双跑，§383）。旧「非
    /// 末条复制到末尾＋删原条」作废：复制的唯一理
    /// 由是落定整段替换按用户条目时刻清其后条目、
    /// 会误伤其后已落定轮次；§414 已给整段替换与
    /// 半截回填装上「下一轮用户条目」界（turnPar-
    /// tialCandidates），中段原位重发的落定只清本
    /// 轮半截、其后轮次免于陪葬，复制删条失去存
    /// 在理由。出站只喂本条（与 resendPending 同口
    /// 径：会话载荷恒取尾条、本条即尾条，本条在
    /// 线程中的位置与出站形态无关）；种子按非待
    /// 发序位剔除本条自身、其余历史原样。账本在
    /// 飞守卫防叠发（与 send() 同一道闸），成功落
    /// 定自动清标记、再失败由各失败分支重新挂上
    func resendFailedEntry(_ entry: ChatEntry) {
        guard !entry.isVaultReceipt, entry.sendFailed,
              let thread = entry.thread else { return }
        // §451：在飞闸退役——重发只登记工单入泵，
        // 同线程有未落定轮次不再挡（服务端 FIFO 排
        // 班），本条按线程内序位提交；若本条正是堵
        // 泵的失败头条，手点重发即解堵口。发送失败
        // 机制包：手点重发不清重试记账（清账点全集
        // 只有落定成功/撤回/编辑重投——预算是条目
        // 一生的账，用户意志重置只认编辑重投）
        errorMessage = nil
        sendFrameStartedAt = Date()
        sendFrameRestickLogged = false
        entry.sendFailed = false
        // §237：重发启动即回待发队列态（与清失败标
        // 记同点，状态原值不许残留 failed）
        entry.markSendState(.queued, in: modelContext)
        thread.updatedAt = Date()
        try? modelContext.save()
        // 种子与出站组装走 resendJobParts 共用口
        // （种子按非待发序位摘除本条自身、出站只喂
        // 本条；与泵的无工单重组同一份，不许分叉）
        let parts = resendJobParts(thread: thread, entry: entry)
        launchTurn(
            thread: thread, userEntry: entry,
            text: entry.content,
            // §237 P1：载荷取数走统一口——内存未命中
            // 回磁盘暂存重建，重启后不退化纯文本；原
            // 位重发后键恒为本条 id，不再有复制转移
            filePayloads: failedFilePayloads[entry.id] ?? [],
            presetFilePaths: entry.remoteFilePaths,
            seedSnapshot: parts.seedSnapshot,
            context: [parts.outgoing]
        )
    }

    /// 待发条目重发（聊天可靠性包，2026-11-13）：
    /// 用户点按气泡旁待发时钟标记（§407）触发——
    /// 不新建条目，用同一条目再投一次。§451 起只组
    /// 装工单入泵（launchTurn）：旧「本页复刻上传＋
    /// 定形＋驱动一条龙」退役，上传/定形/提交
    /// 由泵按同口径执行（上传回填远端路径、暂存清
    /// 理、大小记账都在泵的提交段同点处理）；与
    /// send() 的互斥口径同步退役——同线程未落定
    /// 轮次不再挡重发（服务端 FIFO 排班），本条按
    /// 线程内序位提交
    func resendPending(_ entry: ChatEntry) {
        guard !entry.isVaultReceipt, entry.isPendingSend,
              let thread = entry.thread
        else { return }
        errorMessage = nil
        dismissNotice()
        let stashed = pendingResendAttachments[entry.id] ?? []
        let filePayloads = stashed.compactMap(\.filePayload)
        let parts = resendJobParts(thread: thread, entry: entry)
        launchTurn(
            thread: thread, userEntry: entry,
            text: entry.content,
            filePayloads: filePayloads,
            presetFilePaths: entry.remoteFilePaths,
            seedSnapshot: parts.seedSnapshot,
            context: [parts.outgoing]
        )
    }

}
