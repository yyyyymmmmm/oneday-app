import Foundation
import CryptoKit
import FoundationModels
import OneDayCore

/// Records execution evidence from this device and merges optional Dashboard
/// activity records. Chat history is never scanned to invent activity.
@MainActor
@Observable
final class LedgerStore {
    private(set) var loadState: StoreLoadState = .loading
    private(set) var items: [LedgerItem] = []
    private(set) var syncIssue: String?

    private(set) var detail: LedgerItem?
    private(set) var detailLoading = false
    private(set) var detailGone = false
    struct TaskReceipt: Codable {
        var id: String
        var session: String
        var run: String?
        var anchor: Int?
        var request: String
        var result: String
        var status: String
        var started: Double
        var ended: Double
        var stepIDs: [String]
        var latestActionID: String?
        var lastProgressSequence: Int?
        var savedSteps: [ActivityStepRecord]?
        var aiOutcome: String?
        var aiTitle: String?
        var aiSummary: String?

        var deliveredFiles: [String]?
        var interaction: String?
        var hasDeliverable: Bool?
        var isTask: Bool {
            if hasDeliverable == true || interaction != nil { return true }
            guard let steps = savedSteps, !steps.isEmpty else { return !stepIDs.isEmpty }
            // Older archives may contain synthetic reasoning cards.
            return steps.contains { $0.toolName != "_thinking" }
        }

        /// 列表从回执投影；动作行的状态只读对应工具结果。
        func eventRows() -> [LedgerItem] {
            func event(_ key: String, _ origin: String, _ title: String, _ summary: String,
                       _ state: LedgerStatus, _ time: Double, _ end: Double?) -> LedgerItem {
                LedgerItem(id: id + "/" + key, kind: .run, source: .app, title: title,
                    titleSource: "event", titleHuman: title, summary: summary, status: state,
                    startedAt: time, endedAt: end, lastEvidenceAt: end ?? time, origin: origin,
                    link: item.link, counts: [:], failReason: nil, evidenceLagging: false,
                    lastSeq: 0, sessionId: session, runId: run, correctedBy: nil, history: [])
            }
            var rows: [LedgerItem] = []
            if let files = deliveredFiles, !files.isEmpty {
                rows.append(event("files", "activity_files", "交付了 \(files.count) 个文件",
                                  files.joined(separator: "、"), .completed, ended, ended))
            }
            for step in savedSteps ?? [] {
                let short = ToolCardClassifier.shortName(forToolName: step.toolName)
                let search = ["web_search", "search", "memory_search"].contains(short)
                let delegated = ["delegate_task", "delegate", "subagent"].contains(short)
                guard search || delegated else { continue }
                let state: LedgerStatus = step.status == .failed ? .failed :
                    (step.status == .succeeded ? .completed : status == "running" ? .running : .other("已记录"))
                rows.append(event("step/" + step.id, search ? "activity_search" : "activity_subtask",
                                  step.title, step.contentLine, state, step.startedAt ?? started, step.endedAt))
            }
            return rows
        }

        var currentStep: ActivityStepRecord? {
            guard status == "running", let steps = savedSteps else { return nil }
            return steps.last(where: { $0.status == .running }) ??
                steps.first(where: { $0.id == latestActionID }) ?? steps.last
        }

        var item: LedgerItem { presentedItem(waitingFor: nil) }

        func presentedItem(waitingFor action: PendingAction?) -> LedgerItem {
            let waiting = status == "running" ? action : nil
            // 回复列出能力或选项时，取实际小标题组成概览，避免整段问答进入活动页。
            let labels = result.split(separator: "\n").compactMap { line -> String? in
                let row = line.trimmingCharacters(in: .whitespaces)
                guard row.hasPrefix("- **") || row.hasPrefix("* **"),
                      let end = row.dropFirst(4).range(of: "**") else { return nil }
                let label = String(row.dropFirst(4)[..<end.lowerBound])
                return (2...18).contains(label.count) ? label : nil
            }
            let tools = savedSteps?.count ?? stepIDs.count
            let capabilityQuestion = request.contains("能做什么") || request.contains("能干什么")
                || request.contains("会干什么") || request.contains("会做什么")
            let firstStep = savedSteps?.first?.title
            let title = aiTitle ?? (capabilityQuestion ? "了解助手能力" : ServerSession.contentSummaryTitle(request) ?? firstStep ?? interaction ?? "任务记录")
            let outcome = aiOutcome ?? (labels.count > 1 ? "列出了 \(labels.count) 类内容"
                : tools > 0 ? "记录了 \(tools) 次工具调用" : interaction ?? LedgerText.statusWord(LedgerStatus(rawValue: status)))
            let paragraph = aiOutcome != nil ? aiSummary :
                (labels.count > 1 ? labels.prefix(8).joined(separator: "、") + "。" : nil)
            return LedgerItem(id: id, kind: .run, source: .app, title: title,
                titleSource: aiTitle == nil ? "activity" : "local_llm",
                titleHuman: title, summary: waiting?.title ??
                    (currentStep.map { $0.status == .running || $0.contentLine.isEmpty ? $0.title : $0.contentLine } ?? outcome),
                status: waiting == .approval ? .blockedApproval : LedgerStatus(rawValue: status),
                startedAt: started, endedAt: status == "running" ? nil : ended,
                lastEvidenceAt: ended, origin: "task_receipt",
                link: LedgerLink(kind: "session", targetId: session), counts: ["toolCalls": stepIDs.count],
                failReason: nil, evidenceLagging: false, lastSeq: 0, sessionId: session,
                runId: run, correctedBy: nil, history: [], detailSummary: paragraph)
        }
    }

    private(set) var receipts: [String: TaskReceipt] = [:]
    private(set) var liveSteps: [String: [ActivityStepRecord]] = [:]
    private let archiveEnabled: Bool
    private let accountID: String?
    private let nativePreferred: Bool
    private(set) var nativeCursor: String?
    enum ActivityScope: Equatable {
        case checking, local, dashboard
    }
    private(set) var activityScope: ActivityScope = .checking
    private var nativeCacheFile: URL?
    private var detailRequest = UUID()
    private(set) var detailIssue: String?
    private struct NativeCachedDetail: Codable {
        var run: ActivityRunRecord
        var events: [ActivityRunEvent]
    }
    private struct NativeCache: Codable {
        var records: [ActivityRunRecord]
        var cursor: String?
        var details: [String: NativeCachedDetail]
    }
    private var nativeCache: NativeCache?
    var usesServerHistory: Bool { activityScope == .dashboard }

    var emptyActivityMessage: String? {
        guard loadState == .ready, syncIssue == nil, items.allSatisfy(\.isInternalSystemTask), pendingTurns.isEmpty else { return nil }
        if nativeCursor != nil { return L10n.string("这一页没有活动记录，可载入更早的活动。") }
        switch activityScope {
        case .local: return L10n.string("本机暂无活动记录。使用工具或交付文件后，记录会出现在这里。")
        case .dashboard: return L10n.string("暂无近期活动。使用工具、请求确认或交付文件时，会在这里留下记录。")
        case .checking: return nil
        }
    }

    private(set) var nativeEvents: [String: [ActivityRunEvent]] = [:]

    private let runLedger: RunLedgerStore?

    init(accountID: String? = nil, runLedger: RunLedgerStore? = nil, archiveEnabled: Bool = true, nativePreferred: Bool = false) {
        self.archiveEnabled = archiveEnabled
        self.accountID = accountID
        self.runLedger = runLedger
        self.nativePreferred = nativePreferred
        activityScope = nativePreferred ? .checking : .local
    }

    // The chat outbox and admission IDs are transport state. Only an
    // explicit prompt or queue hold needs a separate action in the hub.
    enum PendingAction: Equatable {
        case approval, clarification, heldQueue

        init?(_ entry: RunLedgerEntry) {
            if !entry.pendingApprovals.isEmpty { self = .approval }
            else if !entry.clarifications.isEmpty { self = .clarification }
            else if entry.queueHeld { self = .heldQueue }
            else { return nil }
        }

        var title: String {
            switch self {
            case .approval: return L10n.string("需要批准")
            case .clarification: return L10n.string("等待你答复")
            case .heldQueue: return L10n.string("队列已暂停")
            }
        }
    }

    struct PendingTurn: Identifiable {
        let entry: RunLedgerEntry
        let action: PendingAction
        var id: String { "\(entry.threadID):\(entry.userEntryID)" }
    }

    var pendingTurns: [PendingTurn] {
        (runLedger?.entries ?? []).compactMap { entry -> PendingTurn? in
            guard let action = PendingAction(entry), !entry.sessionID.isEmpty else { return nil }
            // A local task row already presents this action. Plugin activity
            // is session-level and cannot stand in for a specific request.
            let localID = Self.localTurnID(entry)
            if receipts[localID]?.status == "running", items.contains(where: { $0.id == localID }) { return nil }
            return PendingTurn(entry: entry, action: action)
        }.sorted { $0.entry.submittedAt > $1.entry.submittedAt }
    }

    private var waitingActions: [String: PendingAction] {
        var actions: [String: PendingAction] = [:]
        for entry in runLedger?.entries ?? [] {
            if let action = PendingAction(entry) { actions[Self.localTurnID(entry)] = action }
        }
        return actions
    }

    func receiptItem(id: String) -> LedgerItem? {
        receipts[id]?.presentedItem(waitingFor: waitingActions[id])
    }

    private var projectedTasks: [LedgerItem] {
        let actions = waitingActions
        guard !actions.isEmpty else { return items }
        return items.map { item in
            guard let action = actions[item.id], let receipt = receipts[item.id] else { return item }
            return receipt.presentedItem(waitingFor: action)
        }
    }

    // Older plugins can group ordinary chat hooks as category "tool" with
    // zero tool calls. Do not invent a task for those synthetic records.
    static func activityItems(_ records: [ActivityRunRecord]) -> [LedgerItem] {
        records.compactMap { record in
            let names = ((record.toolNames ?? []) + [record.toolName].compactMap { $0 })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let hasTool = names.isEmpty ? record.toolCount > 0 : names.contains { $0 != "_thinking" }
            let work = hasTool || record.fileCount > 0 || record.approvalCount > 0
            let mayBeChat = ["", "chat", "message", "tool"].contains(record.category.lowercased())
            guard !mayBeChat || work
                || record.status == "waiting_for_approval" || record.status == "blocked_approval"
            else { return nil }
            return record.item
        }
    }

    private var receiptKey = ""
    private var receiptFile: URL?
    private var summarizing = Set<String>()

    func openArchive(_ config: ServerConfig) {
        let legacyKey = "taskReceipts.v1." + config.baseString + "|" + (config.username ?? "")
        // Named-account archives already included the login name. Anonymous archives used only the host.
        let key = config.username?.isEmpty != false ? accountID.map { "taskReceipts.v2." + $0 } ?? legacyKey : legacyKey
        guard key != receiptKey else { return }
        receiptKey = key
        activityScope = nativePreferred ? .checking : .local
        nativeEvents = [:]
        nativeCursor = nil
        nativeCache = nil
        detailRequest = UUID()
        detail = nil
        detailIssue = nil
        detailGone = false
        detailLoading = false
        syncIssue = nil
        loadState = .loading
        liveSteps = [:]
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        receiptFile = archiveEnabled ? URL.applicationSupportDirectory.appending(path: "OneDay-activities-\(hash).json") : nil
        receipts = receiptFile.flatMap { try? Data(contentsOf: $0) }.flatMap {
            try? JSONDecoder().decode([String: TaskReceipt].self, from: $0)
        } ?? [:]
        if nativePreferred {
            let scope = [config.canonicalAddress, config.username ?? "", accountID ?? ""]
            let scopeHash = SHA256.hash(data: (try? JSONEncoder().encode(scope)) ?? Data()).map { String(format: "%02x", $0) }.joined()
            nativeCacheFile = archiveEnabled ? URL.applicationSupportDirectory.appending(path: "OneDay-gateway-activity-\(scopeHash).json") : nil
            if let file = nativeCacheFile, let data = try? Data(contentsOf: file) {
                nativeCache = try? JSONDecoder().decode(NativeCache.self, from: data)
            }
            if nativeCache != nil { activityScope = .dashboard }
            nativeCursor = nativeCache?.cursor
        }
        if Self.reconcileArchive(&receipts) { saveArchive() }
        rebuildItems()
        if nativeCache != nil || !items.isEmpty { loadState = .ready }
    }

    /// A run ID alone does not identify a task across different sessions.
    private struct RunIdentity: Hashable {
        let session: String
        let run: String
    }
    private var remoteRuns: Set<RunIdentity> = []

    private func hasRemoteRecord(_ receipt: TaskReceipt) -> Bool {
        guard let run = receipt.run else { return false }
        return remoteRuns.contains(RunIdentity(session: receipt.session, run: run))
    }

    private func rebuildItems() {
        let remote = Self.activityItems(nativeCache?.records ?? [])
        remoteRuns = Set(remote.compactMap { item in
            guard let session = item.sessionId, let run = item.runId else { return nil }
            return RunIdentity(session: session, run: run)
        })
        let local = receipts.values.filter { $0.isTask && !hasRemoteRecord($0) }
        items = LedgerMerge.sorted(remote + local.map(\.item))
    }

    private func publish(_ receipt: TaskReceipt) {
        receipts[receipt.id] = receipt
        if !hasRemoteRecord(receipt) {
            items = LedgerMerge.sorted(items.filter { $0.id != receipt.id } + [receipt.item])
        }
        loadState = .ready
        saveArchive()
    }

    /// Keep previously stored receipts while removing provable local duplicates.
    static func reconcileArchive(_ records: inout [String: TaskReceipt]) -> Bool {
        let live = Dictionary(grouping: records.values.filter { $0.run != nil }, by: \.session)
        var changed = false
        for row in Array(records.values) where row.run == nil && row.anchor != nil {
            let candidates = (live[row.session] ?? []).filter { candidate in
                if let anchor = candidate.anchor { return anchor == row.anchor }
                return candidate.request == row.request && !row.stepIDs.isEmpty
                    && Set(candidate.stepIDs) == Set(row.stepIDs)
                    && abs(candidate.started - row.started) < 5
            }
            guard candidates.count == 1, var match = candidates.first else { continue }
            match.anchor = row.anchor
            if match.result.isEmpty { match.result = row.result }
            match.deliveredFiles = Array(Set((match.deliveredFiles ?? []) + (row.deliveredFiles ?? []))).sorted()
            match.hasDeliverable = match.hasDeliverable == true || row.hasDeliverable == true
            records[match.id] = match
            records.removeValue(forKey: row.id)
            changed = true
        }
        return changed
    }

    private func saveArchive() {
        guard let receiptFile else { return }
        do {
            try FileManager.default.createDirectory(at: receiptFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(receipts).write(to: receiptFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            ChatDiagTrace.record("任务归档写入失败：\(error.localizedDescription)")
        }
    }

    func recordProgress(_ envelope: RunEventEnvelope, entry: RunLedgerEntry, config: ServerConfig) {
        let callID: String
        let name: String
        let preview: String
        let result: String?
        let failed: Bool
        var childSession: String?
        var uncertain = false
        if let child = envelope.child, case .other(let type) = envelope.event {
            callID = "child:" + child.id
            name = "delegate_task"
            preview = child.goal
            result = type == "subagent.complete" ? child.summary ?? "" : nil
            failed = ["error", "failed", "cancelled", "interrupted", "timeout", "timed_out"].contains(child.state ?? "")
            uncertain = type == "subagent.complete" && !failed && !["completed", "success", "succeeded"].contains(child.state ?? "")
            childSession = child.sessionID
        } else {
            switch envelope.event {
            case let .toolStarted(identifier, tool, text):
                (callID, name, preview, result, failed) = (identifier, tool, text, nil, false)
            case let .toolCompleted(identifier, tool, text, error):
                let output = ToolResultUnwrap.unwrap(text)
                (callID, name, preview, result, failed) = (identifier, tool, "", output.text, error || output.failed)
            case .approvalRequest: noteAction("请求审批", entry: entry, config: config); return
            case .clarifyRequest: noteAction("提供了选项", entry: entry, config: config); return
            default: return
            }
        }
        openArchive(config)
        let id = Self.localTurnID(entry)
        if let seq = envelope.seq, let last = receipts[id]?.lastProgressSequence, seq <= last { return }
        let key = callID.isEmpty ? envelope.seq.map { "live-\($0)" } : callID
        guard let key else { return }
        let old = receipts[id]?.savedSteps?.first { $0.id == key }
        let title = old?.title ?? (childSession != nil && !preview.isEmpty ? String(preview.prefix(60)) : ToolCardClassifier.capsuleStatusPhrase(forToolName: name, preview: preview))
        let card = ToolCard(id: key, toolName: name, category: ToolCardClassifier.category(forToolName: name),
            title: title, summary: ToolCardClassifier.sanitizedSummary(preview), result: result, resultFailed: failed)
        noteStep(card, entry: entry, config: config, sequence: envelope.seq, timestamp: envelope.timestamp, childSession: childSession, uncertain: uncertain)
    }

    func noteStep(_ card: ToolCard, entry: RunLedgerEntry, config: ServerConfig,
                  sequence: Int? = nil, timestamp: Double? = nil, childSession: String? = nil, uncertain: Bool = false) {
        openArchive(config)
        guard card.toolName != "_thinking" else { return }
        let id = Self.localTurnID(entry)
        var records = liveSteps[id] ?? receipts[id]?.savedSteps ?? []
        if let prior = receipts[id], prior.status != "running" { return }
        let index = records.firstIndex { $0.id == card.id }
        if let index, records[index].endedAt != nil, card.result == nil { return }
        let now = timestamp ?? Date().timeIntervalSince1970
        let started = index.flatMap { records[$0].startedAt } ?? (card.result == nil ? now : nil)
        let record = ActivityStepFactory.record(from: card, sessionID: childSession ?? entry.sessionID, parentSessionID: childSession == nil ? nil : entry.sessionID,
            startedAt: started, endedAt: card.result == nil ? nil : (index.flatMap { records[$0].endedAt } ?? now)).withUnconfirmedResult(uncertain)
        if let index, records[index] == record { return }
        if let index { records[index] = record } else { records.append(record) }
        liveSteps[id] = records
        noteAction(nil, entry: entry, config: config, latestStep: card.id, sequence: sequence, evidenceAt: now)
    }

    /// 第一项执行证据到达时立条，重放和终态共同使用同一 run 身份。
    func noteAction(_ action: String?, entry: RunLedgerEntry, config: ServerConfig, latestStep: String? = nil, sequence: Int? = nil, evidenceAt: Double? = nil) {
        openArchive(config)
        let id = Self.localTurnID(entry)
        let started = entry.submittedAt.timeIntervalSince1970
        var receipt = receipts[id] ?? TaskReceipt(id: id, session: entry.sessionID,
            run: entry.runID, request: String((entry.userText ?? "").prefix(400)),
            result: "", status: "running", started: started, ended: started, stepIDs: [])
        guard receipt.status == "running" else { return }
        if let action {
            if receipt.interaction == action { return }
            receipt.interaction = action
        }
        receipt.latestActionID = latestStep ?? receipt.latestActionID
        receipt.lastProgressSequence = sequence ?? receipt.lastProgressSequence
        receipt.ended = max(receipt.ended, evidenceAt ?? Date().timeIntervalSince1970)
        if let steps = liveSteps[id] {
            receipt.savedSteps = steps
            receipt.stepIDs = steps.map(\.id)
        }
        guard receipt.isTask else { return }
        publish(receipt)
    }

    func archiveTermination(_ entry: RunLedgerEntry, status: LedgerStatus, config: ServerConfig) {
        openArchive(config)
        let id = Self.localTurnID(entry)
        guard var receipt = receipts[id], receipt.status == "running" else { return }
        receipt.status = status.rawValue
        receipt.ended = Date().timeIntervalSince1970
        liveSteps.removeValue(forKey: id)
        publish(receipt)
    }

    func archive(_ entry: RunLedgerEntry, settled: SettledRunTurn, status: LedgerStatus, config: ServerConfig) {
        openArchive(config)
        let id = Self.localTurnID(entry)
        var receipt = TaskReceipt(id: id, session: entry.sessionID, run: entry.runID,
            anchor: settled.userRowID, request: String((entry.userText ?? "").prefix(400)),
            result: String((settled.failureText ?? settled.finalTexts.last ?? settled.finalText ?? "").prefix(1200)),
            status: status.rawValue, started: entry.submittedAt.timeIntervalSince1970,
            ended: Date().timeIntervalSince1970, stepIDs: settled.toolCards.filter { $0.toolName != "_thinking" }.map(\.id),
            savedSteps: settled.toolCards.enumerated().compactMap { index, card in
                guard card.toolName != "_thinking" else { return nil }
                let live = (liveSteps[id] ?? receipts[id]?.savedSteps)?.first { $0.id == card.id }
                return ActivityStepFactory.record(from: card, sessionID: entry.sessionID,
                    startedAt: live?.startedAt ?? (settled.toolCardDates.indices.contains(index) ? settled.toolCardDates[index]?.timeIntervalSince1970 : nil),
                    endedAt: live?.endedAt)
            })
        let previous = receipts[id]
        receipt.latestActionID = previous?.latestActionID
        receipt.lastProgressSequence = previous?.lastProgressSequence
        receipt.interaction = settled.options != nil ? "提供了选项" :
            (settled.vaultRequest != nil ? "请求凭据确认" : previous?.interaction)
        if let saved = previous?.savedSteps {
            let transcript = receipt.savedSteps ?? []
            let byID = Dictionary(transcript.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set<String>()
            var merged = saved.compactMap { step -> ActivityStepRecord? in
                guard seen.insert(step.id).inserted else { return nil }
                guard let enriched = byID[step.id] else { return step }
                return enriched.status == .running && step.status != .running ? step : enriched
            }
            merged.append(contentsOf: transcript.filter { seen.insert($0.id).inserted })
            receipt.savedSteps = merged
            receipt.stepIDs = merged.map(\.id)
        }
        receipt.anchor = receipt.anchor ?? previous?.anchor
        if settled.attachments.isEmpty {
            receipt.deliveredFiles = previous?.deliveredFiles
            receipt.hasDeliverable = previous?.hasDeliverable
        } else {
            receipt.deliveredFiles = settled.attachments.map(\.name)
            receipt.hasDeliverable = true
        }
        if let previous, previous.status == receipt.status, previous.item.status.isTerminal {
            receipt.ended = previous.ended
            if receipt.result.isEmpty { receipt.result = previous.result }
            if receipt.result == previous.result && receipt.savedSteps == previous.savedSteps {
                receipt.aiTitle = previous.aiTitle
                receipt.aiSummary = previous.aiSummary
                receipt.aiOutcome = previous.aiOutcome
            }
        }
        if !receipt.isTask, let steps = liveSteps[id], !steps.isEmpty {
            receipt.savedSteps = steps
            receipt.stepIDs = steps.map(\.id)
        }
        guard receipt.isTask else {
            items.removeAll { $0.id == id }
            return
        }
        if let anchor = receipt.anchor {
            let historicalID = "turn:\(entry.sessionID):row:\(anchor)"
            receipts.removeValue(forKey: historicalID)
            items.removeAll { $0.id == historicalID }
        }
        liveSteps.removeValue(forKey: id)
        publish(receipt)
        summarize(receipt)
    }

    func summarize(_ receipt: TaskReceipt) {
        guard receipt.aiOutcome == nil, !receipt.result.isEmpty,
              SystemLanguageModel.default.availability == .available,
              summarizing.insert(receipt.id).inserted else { return }
        let key = receiptKey
        Task {
            defer { summarizing.remove(receipt.id) }
            let model = LanguageModelSession(instructions: "根据提供的一项任务原文，title 使用用户语言写简短任务名称。outcome 用用户语言写一句已观测到的结果。summary 用用户语言写一到两句完成说明，说明做了什么、有何证据或异常。三个字段不要重复，不用 Markdown，不补编动作。")
            guard let response = try? await model.respond(
                to: "用户请求：\(receipt.request)\n实际回执：\(receipt.result)\n最终状态：\(receipt.status)\n已记录步骤：\(receipt.savedSteps?.suffix(15).map { "\($0.status.rawValue) · \($0.contentLine)" }.joined(separator: "\n") ?? "")",
                generating: ActivityReceiptCopy.self
            ), key == receiptKey, var latest = receipts[receipt.id],
               latest.request == receipt.request, latest.stepIDs == receipt.stepIDs,
               latest.status == receipt.status, latest.result == receipt.result else { return }
            latest.aiTitle = String(response.content.title.prefix(32))
            latest.aiOutcome = String(response.content.outcome.prefix(60))
            latest.aiSummary = String(response.content.summary.prefix(200))
            receipts[latest.id] = latest
            saveArchive()
            if let index = items.firstIndex(where: { $0.id == latest.id }) { items[index] = latest.item }
        }
    }

    private var loadInFlight = false

    var serverNow: Double { Date().timeIntervalSince1970 }

    func displayServerNow(at date: Date) -> Double { date.timeIntervalSince1970 }

    var allItems: [LedgerItem] {
        let events = receipts.values.filter { $0.isTask && !hasRemoteRecord($0) }.flatMap { $0.eventRows() }
        return LedgerMerge.sorted(projectedTasks + events)
    }

    func eventStep(for item: LedgerItem) -> ActivityStepRecord? {
        guard item.origin == "activity_search" || item.origin == "activity_subtask" else { return nil }
        for receipt in receipts.values where item.id.hasPrefix(receipt.id + "/step/") {
            return receipt.savedSteps?.first { receipt.id + "/step/" + $0.id == item.id }
        }
        return nil
    }

    var dayGroups: [LedgerDayGroup] {
        LedgerBoard.dayGroups(
            allItems, now: Date(timeIntervalSince1970: serverNow)
        )
    }

    var hasActiveItems: Bool {
        items.contains { $0.status.isActive }
    }

    // MARK: - 加载

    /// Only a missing optional plugin can limit the list to this device.
    /// A route advertised by a working plugin must not silently fail.
    private static func missingRoute(_ error: Error) -> Bool {
        switch error as? HermesError {
        case .serverError(_, 404, _), .unexpectedStatus(_, 404),
             .serverError(_, 405, _), .unexpectedStatus(_, 405): return true
        default: return false
        }
    }

    private static func firstPage(client: HermesClientProtocol, config: ServerConfig) async throws -> ActivityRunPage? {
        do {
            return try await client.activityRuns(config: config, cursor: nil)
        } catch let routeError where missingRoute(routeError) {
            try Task.checkCancellation()
            let context: OneDayPluginContext
            do {
                context = try await client.oneDayPluginContext(config: config)
            } catch where missingRoute(error) {
                return nil
            }
            guard let features = context.features, !features.contains("activity"),
                  context.unavailable?["activity"] == nil else { throw routeError }
            return nil
        }
    }

    func load(appState: AppState) async {
        guard !loadInFlight, !Task.isCancelled else { return }
        guard let config = appState.config else {
            loadState = .notConnected
            return
        }
        let owner = appState.accountGeneration
        openArchive(config)
        guard nativePreferred else {
            loadState = .ready
            return
        }
        loadInFlight = true
        defer { loadInFlight = false }
        do {
            let response = try await appState.performAdmin { client, config in
                try await Self.firstPage(client: client, config: config)
            }
            guard owner == appState.accountGeneration, appState.config == config, !Task.isCancelled else { return }
            guard let page = response else {
                // A previously working service disappeared. Its cached records
                // remain useful offline, but they are no longer current.
                if nativeCache != nil {
                    syncIssue = L10n.string("服务器活动记录暂不可用，当前显示本机记录和上次同步的内容。")
                    nativeCursor = nil
                } else {
                    activityScope = .local
                    syncIssue = nil
                }
                loadState = .ready
                return
            }
            let previous = nativeCache
            var records = page.items
            var cursor = page.nextCursor
            // Preserve previously requested older pages only when the server's newest page overlaps them.
            if page.nextCursor != nil, let previous, let last = page.items.last,
               let position = previous.records.firstIndex(where: { $0.runID == last.runID }) {
                records += previous.records.suffix(from: position + 1)
                cursor = previous.cursor
            }
            let ids = Set(records.map(\.runID))
            nativeCache = NativeCache(records: records, cursor: cursor, details: (previous?.details ?? [:]).filter { ids.contains($0.key) })
            applyNativeCache()
        } catch {
            guard owner == appState.accountGeneration, appState.config == config, !Self.isCancelled(error) else { return }
            let message = Self.authenticationMessage(error) ?? L10n.string("活动记录暂未同步。请检查服务器连接后重试。")
            syncIssue = message
            loadState = items.isEmpty && pendingTurns.isEmpty ? .failed(message) : .ready
        }
    }

    private func applyNativeCache() {
        guard let cache = nativeCache else { return }
        activityScope = .dashboard
        rebuildItems()
        nativeCursor = cache.cursor
        syncIssue = nil
        loadState = .ready
        persistNativeCache()
    }

    private func persistNativeCache() {
        guard let file = nativeCacheFile, let cache = nativeCache else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(cache).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            ChatDiagTrace.record("活动记录缓存写入失败")
        }
    }

    func loadMore(appState: AppState) async {
        guard !loadInFlight, let cursor = nativeCursor, let config = appState.config else { return }
        let owner = appState.accountGeneration
        loadInFlight = true
        defer { loadInFlight = false }
        do {
            let page = try await appState.performAdmin { client, config in
                try await client.activityRuns(config: config, cursor: cursor)
            }
            guard owner == appState.accountGeneration, appState.config == config, !Task.isCancelled,
                  nativeCursor == cursor, var cache = nativeCache else { return }
            var seen = Set(cache.records.map(\.runID))
            cache.records += page.items.filter { seen.insert($0.runID).inserted }
            cache.cursor = page.nextCursor
            nativeCache = cache
            applyNativeCache()
        } catch {
            guard owner == appState.accountGeneration, appState.config == config, !Self.isCancelled(error) else { return }
            syncIssue = Self.authenticationMessage(error) ?? L10n.string("较早的活动记录暂未同步。")
        }
    }

    private static func isCancelled(_ error: Error) -> Bool {
        if case .cancelled? = error as? HermesError { return true }
        return Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private static func authenticationMessage(_ error: Error) -> String? {
        guard let error = error as? HermesError else { return nil }
        if error.isHTTPUnauthorized { return HermesError.sessionExpired.userMessage }
        return error.category == .authentication ? error.userMessage : nil
    }

    private static func localTurnID(_ entry: RunLedgerEntry) -> String {
        "turn:\(entry.sessionID):run:\(entry.runID ?? entry.idempotencyKey)"
    }

    /// 页面可见时刷新活动列表。未启用插件时只响应本机事件和手动刷新。
    func runVisibleLoop(appState: AppState) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15))
            if Task.isCancelled { break }
            // Manual refresh and reopening the page still detect a newly installed plugin.
            if activityScope != .local || syncIssue != nil { await load(appState: appState) }
        }
    }

    // MARK: - 详情

    func nativeSteps(for itemID: String, serverNow: Double) -> [LedgerStep] {
        guard let events = nativeEvents[itemID], !events.isEmpty else { return [] }
        return events.enumerated().map { index, event in
            let raw = event.kind.hasPrefix("run.") ? String(event.kind.dropFirst(4)) : event.kind
            let status = LedgerStatus(rawValue: raw)
            let phase: LedgerStepPhase
            if status == .failed || event.kind == "tool.failed" {
                phase = .failed
            } else if status == .cancelled {
                phase = .cancelled
            } else if index == events.count - 1 && (status.isActive || event.kind == "run.waiting_for_approval") {
                phase = .current
            } else {
                phase = .done
            }
            let title = event.toolName.map { "\(event.title)：\($0)" } ?? event.title
            return LedgerStep(index: index, title: title, at: event.at,
                duration: index + 1 < events.count ? max(0, events[index + 1].at - event.at) : nil,
                phase: phase, note: event.count.map { "共 \($0) 项" },
                actorWord: "Hermes", corrected: false, conflict: false)
        }
    }

    func loadDetail(appState: AppState, id: String) async {
        guard let config = appState.config else { return }
        let request = UUID()
        detailRequest = request
        detailIssue = nil
        detailGone = false
        guard usesServerHistory, id.hasPrefix("gateway-run:") else {
            detail = nil
            detailLoading = false
            return
        }
        let runID = String(id.dropFirst("gateway-run:".count))
        let cached = nativeCache?.details[runID]
        detail = cached?.run.item
        nativeEvents[id] = cached?.events
        detailLoading = true
        let owner = appState.accountGeneration
        defer { if detailRequest == request { detailLoading = false } }
        do {
            let fetched = try await appState.performAdmin { client, cfg in
                try await client.activityRunDetail(config: cfg, runID: runID)
            }
            guard detailRequest == request, owner == appState.accountGeneration, appState.config == config,
                  fetched.run.runID == runID, !Task.isCancelled else { return }
            detail = fetched.run.item
            nativeEvents[id] = fetched.events
            nativeCache?.details[runID] = NativeCachedDetail(run: fetched.run, events: fetched.events)
            persistNativeCache()
        } catch {
            guard detailRequest == request, owner == appState.accountGeneration, appState.config == config, !Self.isCancelled(error) else { return }
            if (error as? HermesError)?.isSessionNotFound == true {
                detailGone = true
                detail = nil
                nativeEvents.removeValue(forKey: id)
                nativeCache?.details.removeValue(forKey: runID)
                persistNativeCache()
            } else {
                detailIssue = Self.authenticationMessage(error) ?? L10n.string("活动详情暂未同步。")
            }
        }
    }

}

@Generable
private struct ActivityReceiptCopy {
    var title: String
    var outcome: String
    var summary: String
}
