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

    func upsert(_ snapshot: RunLedgerEntry) {
        var entry = snapshot
        if let current = entries.first(where: { $0.userEntryID == entry.userEntryID && $0.runID == entry.runID }) {
            entry.pendingApprovals = current.pendingApprovals
            if entry.pendingClarify == nil {
                entry.pendingClarify = current.pendingClarify
            }
            entry.approvalEventSeq = current.approvalEventSeq
        }
        entries = RunLedger.upsert(entries, entry)
        persist()
    }

    func setApproval(_ prompt: RunApprovalPrompt, runID: String, sequence: Int? = nil, now: Date = Date()) {
        guard let index = entries.firstIndex(where: { $0.runID == runID }) else { return }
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
    func clearApproval(runID: String, requestID: String? = nil, sequence: Int? = nil) -> Bool {
        guard let index = entries.firstIndex(where: { $0.runID == runID }) else { return false }
        if let sequence {
            if let last = entries[index].approvalEventSeq, sequence <= last { return false }
            entries[index].approvalEventSeq = sequence
        }
        let before = entries[index].pendingApprovals.count
        entries[index].pendingApprovals.removeAll { requestID == nil || $0.prompt.requestID == requestID }
        if sequence != nil || entries[index].pendingApprovals.count != before { persist() }
        return true
    }

    func setClarify(_ prompt: RunClarifyPrompt, runID: String) {
        guard let index = entries.firstIndex(where: { $0.runID == runID }),
              entries[index].pendingClarify != prompt else { return }
        entries[index].pendingClarify = prompt
        persist()
    }

    func clearClarify(runID: String, requestID: String? = nil) {
        guard let index = entries.firstIndex(where: { $0.runID == runID }),
              requestID == nil
                || entries[index].pendingClarify?.requestID == requestID,
              entries[index].pendingClarify != nil else { return }
        entries[index].pendingClarify = nil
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

    private func persist() {
        guard let defaults else { return }
        defaults.set(
            try? JSONEncoder().encode(entries),
            forKey: Key.entries
        )
    }
}
