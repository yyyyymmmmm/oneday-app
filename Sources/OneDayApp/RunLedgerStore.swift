import Foundation
import OneDayCore

/// 未落定 run 的持久账本（0.31.0）：一轮生成提交前
/// 先落账（runID 后补）、落定即删——杀进程/切后台
/// 回来靠它恢复对账，判定逻辑在 Core（RunLedger
/// 纯函数），本类只管 UserDefaults 存取（与
/// SideChatStore 同模式；演示模式纯内存不落盘）。
@MainActor
@Observable
/// §416 新鲜度普查豁免：本地运行台账落盘店，无远端新鲜度问题（判定表见 DESIGN §416）
final class RunLedgerStore {
    private(set) var entries: [RunLedgerEntry] = []

    private(set) var approvalSubmissions = Set<String>()
    private(set) var clarifySubmissions = Set<String>()

    func beginClarifySubmission(_ key: String) -> Bool { clarifySubmissions.insert(key).inserted }
    func endClarifySubmission(_ key: String) { clarifySubmissions.remove(key) }

    func beginApprovalSubmission(_ key: String) -> Bool { approvalSubmissions.insert(key).inserted }
    func endApprovalSubmission(_ key: String) { approvalSubmissions.remove(key) }

    private let defaults: UserDefaults?

    private enum Key {
        static let entries = "runLedger.entries"
    }

    convenience init(persisted: Bool) {
        self.init(defaults: persisted ? .standard : nil)
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let defaults,
              let data = defaults.data(forKey: Key.entries),
              let decoded = try? JSONDecoder().decode(
                  [RunLedgerEntry].self, from: data
              )
        else { return }
        entries = decoded
    }

    func entry(forThreadID id: UUID) -> RunLedgerEntry? {
        RunLedger.entry(forThreadID: id.uuidString, in: entries)
    }

    /// §451：线程内全部未落定账（提交序）——多轮并
    /// 存后消费环/车道判定按此读全量，不再只看头条
    func entries(forThreadID id: UUID) -> [RunLedgerEntry] {
        RunLedger.entries(forThreadID: id.uuidString, in: entries)
    }

    /// §451：按 user 条目查账（撤回/在飞判定用）
    func entry(forUserEntryID id: UUID) -> RunLedgerEntry? {
        entries.first { $0.userEntryID == id.uuidString }
    }

    /// Use current records rather than pre-await copies. A receipt may have removed a row.
    func releaseQueue(threadID: UUID, sessionID: String) {
        var updated = entries
        var changed = false
        for i in updated.indices where updated[i].threadID == threadID.uuidString
            && updated[i].sessionID == sessionID && updated[i].queueHeld {
            updated[i].queueHeld = false
            changed = true
        }
        if changed { entries = updated; persist() }
    }

    func upsert(_ snapshot: RunLedgerEntry) {
        var entry = snapshot
        if let current = entries.first(where: {
            $0.userEntryID == entry.userEntryID && $0.sessionID == entry.sessionID && $0.runID == entry.runID
        }) {
            // An async receipt may have been requested before the checkpoint.
            if let status = current.admissionStatus {
                entry.observeAdmission(status, for: current.runID)
            }
            entry.partialCursor = current.partialCursor
            entry.pendingApprovals = current.pendingApprovals
            entry.pendingClarify = current.pendingClarify
            entry.remainingClarifications = current.remainingClarifications
            entry.clarifyEventSeq = current.clarifyEventSeq
            entry.approvalEventSeq = current.approvalEventSeq
            if let gen = entry.executionGeneration {
                entry.pendingApprovals.removeAll { $0.prompt.executionGeneration.map { $0 != gen } == true }
                entry.filterClarifications { $0.executionGeneration == nil || $0.executionGeneration == gen }
            }
        }
        let isPreAdmissionNew = entry.runID == nil
            && !entries.contains { $0.userEntryID == entry.userEntryID }
        entries = RunLedger.upsert(entries, entry)
        // 拆门11：受理前落账保留同步落盘（防双
        // 投红线）；其余合并异步落盘
        persist(sync: isPreAdmissionNew) // 非受理前 upsert 合并异步，其余操作同步落盘保重启语义
    }

    func recordCheckpoint(entry: RunLedgerEntry, rows: [UUID], sequence: Int, epoch: String) {
        guard let index = entries.firstIndex(where: {
            $0.threadID == entry.threadID && $0.userEntryID == entry.userEntryID
                && $0.runID == entry.runID && $0.sessionID == entry.sessionID
        }) else { return }
        entries[index].recordCheckpoint(rows, sequence: sequence, epoch: epoch)
        persist()
    }

    private func promptIndex(_ runID: String, sessionID: String?) -> Int? {
        let matches = entries.indices.filter {
            entries[$0].runID == runID && (sessionID == nil || entries[$0].sessionID == sessionID)
        }
        return matches.count == 1 ? matches.first : nil
    }

    func setApproval(_ prompt: RunApprovalPrompt, runID: String, sessionID: String? = nil,
                     sequence: Int? = nil, now: Date = Date()) {
        guard let index = promptIndex(runID, sessionID: sessionID) else { return }
        if let gen = prompt.executionGeneration, let current = entries[index].executionGeneration, gen != current { return }
        if let sequence, let last = entries[index].approvalEventSeq, sequence <= last { return }
        var pending = entries[index].pendingApprovals
        if let existing = pending.firstIndex(where: { $0.prompt.requestID == prompt.requestID }) {
            let prior = pending[existing]
            if let generation = prior.prompt.executionGeneration, let next = prompt.executionGeneration, next < generation { return }
            guard prior.prompt != prompt || sequence != nil else { return }
            pending[existing] = PendingRunApproval(prompt: prompt, createdAt: prior.createdAt)
        } else {
            pending.append(PendingRunApproval(prompt: prompt, createdAt: now))
        }
        if let sequence { entries[index].approvalEventSeq = sequence }
        entries[index].pendingApprovals = pending
        persist()
    }

    @discardableResult
    func clearApproval(runID: String, requestID: String? = nil, sessionID: String? = nil, sequence: Int? = nil) -> Bool {
        guard let index = promptIndex(runID, sessionID: sessionID) else { return false }
        if let sequence {
            if let last = entries[index].approvalEventSeq, sequence <= last { return false }
            entries[index].approvalEventSeq = sequence
        }
        let before = entries[index].pendingApprovals.count
        entries[index].pendingApprovals.removeAll { requestID == nil || $0.prompt.requestID == requestID }
        if sequence != nil || entries[index].pendingApprovals.count != before { persist() }
        return true
    }

    func setClarify(_ prompt: RunClarifyPrompt, runID: String, sessionID: String? = nil, sequence: Int? = nil) {
        guard let index = promptIndex(runID, sessionID: sessionID) else { return }
        if let gen = prompt.executionGeneration, let current = entries[index].executionGeneration, gen != current { return }
        if let sequence, let last = entries[index].clarifyEventSeq, sequence <= last { return }
        var questions = entries[index].clarifications
        if let found = questions.firstIndex(where: {
            $0.requestID == prompt.requestID && $0.serverRequestID == prompt.serverRequestID
        }) {
            guard questions[found] != prompt || sequence != nil else { return }
            questions[found] = prompt
        } else {
            questions.append(prompt)
        }
        entries[index].clarifications = questions
        if let sequence { entries[index].clarifyEventSeq = sequence }
        persist()
    }

    func clearClarify(runID: String, requestID: String? = nil, sessionID: String? = nil,
                      serverRequestID: String? = nil, sequence: Int? = nil) {
        guard let index = promptIndex(runID, sessionID: sessionID) else { return }
        if let sequence, let last = entries[index].clarifyEventSeq, sequence <= last { return }
        let before = entries[index].clarifications
        let kept = before.filter { prompt in
            if let serverRequestID, prompt.serverRequestID != serverRequestID { return true }
            if serverRequestID == nil, requestID != nil, prompt.serverRequestID != nil { return true }
            return requestID != nil && prompt.requestID != requestID
        }
        guard kept != before || sequence != nil else { return }
        if let sequence { entries[index].clarifyEventSeq = sequence }
        entries[index].clarifications = kept
        persist()
    }

    /// Replace only the surfaces returned by this server. A snapshot may lag a live response.
    func restorePrompts(for entry: RunLedgerEntry, canonical: [CanonicalPendingPrompt]?,
                        bare: [CanonicalPendingPrompt]?, through sequence: Int?) {
        guard let run = entry.runID, let index = promptIndex(run, sessionID: entry.sessionID),
              entries[index].userEntryID == entry.userEntryID, canonical != nil || bare != nil else { return }
        var updated = entries[index]
        let restored = (canonical ?? []) + (bare ?? [])
        func preserve(_ frameID: String?) -> Bool { frameID == nil ? canonical == nil : bare == nil }
        if sequence == nil || (sequence ?? 0) >= (updated.approvalEventSeq ?? -1) {
            var approvals = updated.pendingApprovals.filter { preserve($0.prompt.serverRequestID) }
            for case .approval(let prompt) in restored where !approvals.contains(where: { $0.prompt.requestID == prompt.requestID }) {
                let created = updated.pendingApprovals.first { $0.prompt.requestID == prompt.requestID }?.createdAt
                approvals.append(PendingRunApproval(prompt: prompt, createdAt: created ?? Date()))
            }
            updated.pendingApprovals = approvals
            if let sequence, canonical != nil { updated.approvalEventSeq = sequence }
        }
        if sequence == nil || (sequence ?? 0) >= (updated.clarifyEventSeq ?? -1) {
            var questions = updated.clarifications.filter { preserve($0.serverRequestID) }
            for case .clarify(let prompt) in restored where !questions.contains(prompt) {
                questions.append(prompt)
            }
            updated.clarifications = questions
            if let sequence, canonical != nil { updated.clarifyEventSeq = sequence }
        }
        guard updated != entries[index] else { return }
        entries[index] = updated
        persist()
    }

    func remove(threadID: UUID) {
        entries = RunLedger.removing(
            threadID: threadID.uuidString, from: entries
        )
        persist()
    }

    /// §451：单轮清账——只删本轮这条，同线程其他未
    /// 落定轮不受牵连（落定链各点自此走此口）
    func remove(userEntryID: UUID) {
        entries = RunLedger.removing(
            userEntryID: userEntryID.uuidString, from: entries
        )
        persist()
    }

    /// 切换服务器时清空上一台服务器的在途运行账本（同服重登不调用）
    func resetForServerSwitch() {
        entries = []
        defaults?.removeObject(forKey: Key.entries)
    }

    private var persistGeneration = 0
    /// 拆门11：JSON 编码移主线程外＋短窗合并，
    /// 三次 save 合一笔；sync 仅受理前新账
    private func persist(sync: Bool = true) {
        guard let defaults else { return }
        persistGeneration += 1
        let generation = persistGeneration
        let snapshot = entries
        if sync {
            defaults.set(try? JSONEncoder().encode(snapshot), forKey: Key.entries)
            return
        }
        Task.detached(priority: .utility) { [weak self, snapshot, generation] in
            try? await Task.sleep(for: .milliseconds(50))
            let data = try? JSONEncoder().encode(snapshot)
            await MainActor.run {
                guard let self, self.persistGeneration == generation else { return }
                self.defaults?.set(data, forKey: Key.entries)
            }
        }
    }
}

extension RunLedgerEntry {
    var clarifications: [RunClarifyPrompt] {
        get { [pendingClarify].compactMap { $0 } + remainingClarifications }
        set {
            pendingClarify = newValue.first
            remainingClarifications = Array(newValue.dropFirst())
        }
    }

    mutating func filterClarifications(_ keep: (RunClarifyPrompt) -> Bool) {
        clarifications = clarifications.filter(keep)
    }
}
