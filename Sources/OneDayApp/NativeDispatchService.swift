import Foundation
import OneDayCore
import SwiftData

/// 单入口明文豁免（HQ 表一第 7 步例外同形，如
/// HQ submitHidden/GroupTurn）：本服务是讨论/点子
/// 派活的第三入口，不经提交泵——豁免条件恒守：
/// ①受理前不落本地条目/账本（无账本自订阅踢投
/// 递面）；②submission_id 确定性同键、服务端同
/// 键只回同一 admission；③受理后才落条目＋已受
/// 理账本（runID 在席，消费环据此驱动）；④受理
/// 未知只停泊待发条目交泵同键续投，不自重试。
/// 任一条件破即须并入泵，不许裸奔。
/// 讨论/点子真派活（假动作扫查 1.1/1.2 根治）：
/// 插件 discuss/run 只回 canonical 意图（text＋
/// submission_id，session_id 恒 null），本服务复用
/// 发送主链的 canonical 段真派活——真建 canonical
/// 会话（session.create）→ prompt.submit（意图的
/// submission_id 作幂等键）→ 受理后才落本地线程/
/// 条目/run 账本（与 ChatView.performSubmit 受理段
/// 同口径，消费环据账本驱动回复）。虚构会话 id
/// 永不落盘；明确拒绝不建线程、如实抛错；受理未
/// 知（传输层）把条目以待发态停泊在真会话线程里，
/// 进聊天页后提交泵同键续投只回同一 admission。
@MainActor
enum NativeDispatchService {
    struct Outcome {
        let thread: ChatThread
        let sessionID: String
        /// true＝服务端已受理（admission 在手）；
        /// false＝受理未知、条目已停泊待泵同键续投。
        /// 点子 built 只许在 true 后标记。
        let admitted: Bool
    }

    enum DispatchError: LocalizedError {
        case noIntent
        case notConnected
        case gatewayUnavailable
        case createFailed
        case refused(String)
        case budgetBlocked(String)

        var errorDescription: String? {
            switch self {
            case .noIntent:
                return L10n.string("服务器没有给出可派活的内容，请更新服务器后重试。")
            case .notConnected:
                return L10n.string("尚未连接服务器，派活没有发出去。")
            case .gatewayUnavailable:
                return L10n.string("会话链接还没就绪，派活没有发出去，稍后再试。")
            case .createFailed:
                return L10n.string("服务端会话建立失败，派活没有发出去。")
            case .refused(let detail):
                return L10n.string("派活被服务端拒绝：") + detail
            case .budgetBlocked(let notice):
                return notice
            }
        }
    }

    /// 派活入口。existingThread＝已关联的讨论/点子
    /// 线程（去重复用）：绑定真会话（含 oneday-* 存
    /// 量）直投该会话，吃 session_read_only 走 API
    /// 边同 id 首轮补 binding（2026-12-12 主线续用
    /// 治本，不新开）；绑定虚构 id 或无绑定才真建
    /// canonical 会话。无关联线程时受理后才建线程
    /// ——失败不留空线程。
    static func dispatch(
        appState: AppState,
        modelContext: ModelContext,
        receipt: NativeDispatchReceipt,
        title: String,
        existingThread: ChatThread?
    ) async throws -> Outcome {
        guard let intent = receipt.dispatchIntent else {
            throw DispatchError.noIntent
        }
        guard appState.config != nil, !appState.isDemo else {
            throw DispatchError.notConnected
        }
        if let notice = await TokenBudgetPolicy.check(appState) {
            throw DispatchError.budgetBlocked(notice)
        }
        guard await appState.ensureGatewayKeyReadyForSend() != nil else {
            throw DispatchError.notConnected
        }
        appState.startGatewaySyncIfNeeded()
        guard await appState.gatewaySync.waitReady() else {
            throw DispatchError.gatewayUnavailable
        }
        let owner = appState.accountGeneration
        let existingID = existingThread?.serverSessionID
        let usableID: String? = {
            guard let existingID, !existingID.isEmpty,
                  !NativeDispatchReceipt.isFabricatedSessionID(existingID)
            else { return nil }
            return existingID
        }()
        let choice = appState.sessionModelChoice(
            serverSessionID: usableID, threadID: existingThread?.id
        )
        let modelName = choice.model.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !modelName.isEmpty else {
            throw DispatchError.refused(
                L10n.string("还没选好模型，请在聊天页顶部选一个模型后再试。")
            )
        }
        let sessionID: String
        let generation: Int?
        var seedContext: String?
        if let usableID {
            sessionID = usableID
            generation = await appState.gatewaySync.attach(
                storedSessionID: usableID
            )?.generation
        } else {
            guard let created = await appState.gatewaySync
                .createCanonicalSession(
                    title: title, model: modelName,
                    provider: choice.providerField
                )
            else { throw DispatchError.createFailed }
            sessionID = created.storedID
            generation = created.generation
            if let existingThread {
                seedContext = historySeed(existingThread)
            }
        }
        guard owner == appState.accountGeneration else {
            throw DispatchError.gatewayUnavailable
        }
        let attached = await appState.gatewaySync.attach(
            storedSessionID: sessionID
        )
        let apiText = seedContext.map { $0 + "\n\n" + intent.text }
        let outcome = await appState.gatewaySync.submit(
            storedSessionID: sessionID,
            submissionID: intent.submissionID,
            text: intent.text, apiText: apiText,
            model: modelName, provider: choice.providerField,
            queued: attached?.running ?? false
        )
        switch outcome {
        case .admission(let admission):
            let thread = materializeThread(
                existingThread, title: title, sessionID: sessionID,
                modelName: modelName, modelContext: modelContext
            )
            let entry = materializeEntry(
                thread: thread, intent: intent,
                modelContext: modelContext
            ).entry
            if let rowID = admission.userRowID, let numeric = Int(rowID) {
                entry.serverRowID = numeric
            }
            entry.markSendState(.accepted, in: modelContext)
            var ledger = RunLedgerEntry(
                threadID: thread.id.uuidString,
                sessionID: sessionID,
                runID: admission.admissionID,
                idempotencyKey: intent.submissionID,
                userEntryID: entry.id.uuidString,
                userText: intent.text,
                submittedAt: Date()
            )
            ledger.executionGeneration = admission.generation ?? generation
            ledger.userRowID = admission.userRowID
            ledger.queueHeld = admission.queueHeld
            appState.runLedger.upsert(ledger)
            thread.updatedAt = Date()
            try? modelContext.save()
            appState.markThreadRunning(thread.id)
            return Outcome(thread: thread, sessionID: sessionID, admitted: true)
        case .refused(let refusal)
            where refusal.code == "session_read_only":
            // 只读存量同 id 首轮（API 边补 binding）：
            // 收终文后落线程/条目，之后 canonical 同 id
            guard let config = appState.config,
                  let client = appState.client as? HermesClient
            else { throw DispatchError.notConnected }
            var finalContent: String?
            var failure: String?
            do {
                for try await event in client.apiFirstTurnStream(
                    config: config, sessionID: sessionID,
                    submissionID: intent.submissionID,
                    message: .string(intent.text),
                    model: modelName,
                    provider: choice.providerField)
                {
                    switch event {
                    case .completed(let content, _):
                        finalContent = content
                    case .failed(let message):
                        failure = message
                    default:
                        break
                    }
                }
            } catch {
                failure = error.localizedDescription
            }
            guard let finalContent else {
                throw DispatchError.refused(
                    failure ?? refusal.code)
            }
            let thread = materializeThread(
                existingThread, title: title, sessionID: sessionID,
                modelName: modelName, modelContext: modelContext
            )
            let materialized = materializeEntry(
                thread: thread, intent: intent,
                modelContext: modelContext
            )
            let entry = materialized.entry
            entry.markSendState(.delivered, in: modelContext)
            if materialized.isNew, !finalContent.isEmpty {
                let assistant = ChatEntry(
                    role: "assistant", content: finalContent,
                    thread: thread)
                assistant.turnOwnerID = entry.id
                assistant.turnPartRole = "answer"
                modelContext.insert(assistant)
            }
            thread.updatedAt = Date()
            try? modelContext.save()
            return Outcome(
                thread: thread, sessionID: sessionID, admitted: true)
        case .refused(let refusal):
            // 存量虚构绑定顺手清掉，不许继续冒充真会话
            if let existingThread,
               NativeDispatchReceipt.isFabricatedSessionID(
                   existingThread.serverSessionID
               ) {
                existingThread.serverSessionID = nil
                try? modelContext.save()
            }
            throw DispatchError.refused(
                refusal.message.isEmpty ? refusal.code : refusal.message
            )
        case .unknown:
            // 受理未知：真会话已在、条目待发停泊，泵同
            // submission_id 续投只回同一 admission。
            let thread = materializeThread(
                existingThread, title: title, sessionID: sessionID,
                modelName: modelName, modelContext: modelContext
            )
            let entry = materializeEntry(
                thread: thread, intent: intent,
                modelContext: modelContext
            ).entry
            entry.markPendingSend(in: modelContext)
            thread.updatedAt = Date()
            try? modelContext.save()
            return Outcome(thread: thread, sessionID: sessionID, admitted: false)
        }
    }

    /// 意图条目落盘（确定性 submission_id 配套）：
    /// 同一意图（feed-{uid}/idea-{iid}）重复派活时
    /// 服务端同键回同一 admission，本地也只许有一
    /// 条——已有同 clientMessageID 条目直接复用，
    /// 不许每次点讨论都在线程里堆一条重复用户消息
    private static func materializeEntry(
        thread: ChatThread, intent: NativeDispatchReceipt.Canonical,
        modelContext: ModelContext
    ) -> (entry: ChatEntry, isNew: Bool) {
        if let existing = thread.entries.first(where: {
            $0.clientMessageID == intent.submissionID
        }) {
            return (existing, false)
        }
        let entry = ChatEntry(
            role: "user", content: intent.text, thread: thread
        )
        entry.clientMessageID = intent.submissionID
        modelContext.insert(entry)
        return (entry, true)
    }

    private static func materializeThread(
        _ existing: ChatThread?, title: String, sessionID: String,
        modelName: String, modelContext: ModelContext
    ) -> ChatThread {
        let thread = existing ?? ChatThread(title: title)
        if existing == nil {
            modelContext.insert(thread)
        }
        thread.serverSessionID = sessionID
        thread.linkedModel = modelName
        thread.linkFailureCount = 0
        thread.linkLastError = nil
        return thread
    }

    /// 无真绑定新建会话时本地历史种子（最近 40 条、
    /// 16k 截断、仅作上下文）；存量真 id 不走此路。
    private static func historySeed(_ thread: ChatThread) -> String? {
        let history = thread.sortedEntries
            .filter { !$0.isPendingSend }
            .suffix(40)
        guard !history.isEmpty else { return nil }
        var text = history.map {
            "\($0.role == "user" ? "用户" : "助手")：\($0.content)"
        }.joined(separator: "\n")
        if text.count > 16000 {
            text = String(text.suffix(16000))
        }
        return "以下是切换会话前的对话历史（仅作上下文）：\n" + text
    }
}
