import Foundation
import OneDayCore

/// 聊天内核1期状态单账 Store（2026-12-12）：一条
/// 用户轮次一本账（TurnState）——相位/三段耗时/
/// 自动重试/首轮欠账同账。旧重试账与首轮欠账两
/// Store 整删：存量在 init 一次性导入本账、旧键
/// 随即删除，不双写。演示模式纯内存不落盘。
@MainActor
@Observable
/// §416 新鲜度普查豁免：状态单账事件驱动，无读触发拉取
final class TurnStateStore {
    private(set) var records: [String: TurnState] = [:]

    private let defaults: UserDefaults?

    private enum Key {
        static let records = "turnState.records"
        // 存量导入源（导入后删除，永不再写）
        static let legacyRetry = "outboxRetry.records"
        static let legacyOwed = "oneday.firstTurnOwedEntryIDs"
    }

    convenience init(persisted: Bool) {
        self.init(defaults: persisted ? .standard : nil)
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let defaults else { return }
        if let data = defaults.data(forKey: Key.records),
           let decoded = try? JSONDecoder().decode(
               [String: TurnState].self, from: data) {
            records = decoded
        }
        var imported = false
        if let data = defaults.data(forKey: Key.legacyRetry),
           let legacy = try? JSONDecoder().decode(
               [String: TurnRetryState].self, from: data) {
            for (id, retry) in legacy
            where records[id] == nil {
                records[id] = TurnState(
                    phase: .queued, retry: retry)
            }
            imported = true
        }
        if let owed = defaults.stringArray(
            forKey: Key.legacyOwed) {
            for id in owed {
                records[id, default: TurnState()]
                    .firstTurnOwed = true
            }
            imported = true
        }
        if imported {
            defaults.removeObject(forKey: Key.legacyRetry)
            defaults.removeObject(forKey: Key.legacyOwed)
            persist()
        }
    }

    func state(for entryID: UUID) -> TurnState? {
        records[entryID.uuidString]
    }

    /// 重试账读口（政策/呈现共用单账内字段）
    func record(for entryID: UUID) -> TurnRetryState? {
        records[entryID.uuidString]?.retry
    }

    func advance(
        entryID: UUID, to phase: TurnPhase, at date: Date
    ) {
        var state = records[entryID.uuidString] ?? TurnState()
        state.advance(to: phase, at: date)
        store(state, for: entryID)
    }

    // MARK: 首轮欠账（并入单账）

    func markFirstTurnOwed(_ entryID: UUID) {
        var state = records[entryID.uuidString] ?? TurnState()
        guard !state.firstTurnOwed else { return }
        state.firstTurnOwed = true
        store(state, for: entryID)
    }

    func clearFirstTurnOwed(_ entryID: UUID) {
        guard var state = records[entryID.uuidString],
              state.firstTurnOwed else { return }
        state.firstTurnOwed = false
        store(state, for: entryID)
    }

    func owesFirstTurn(_ entryID: UUID) -> Bool {
        records[entryID.uuidString]?.firstTurnOwed == true
    }

    /// 记账卫生：条目已不存在的欠账残账整清（只清
    /// 欠账位，不动他条目重试账）
    func pruneOwed(validEntryIDs: Set<String>) {
        var changed = false
        for id in Array(records.keys)
        where records[id]?.firstTurnOwed == true
            && !validEntryIDs.contains(id) {
            records[id]?.firstTurnOwed = false
            changed = true
        }
        if changed { persist() }
    }

    // MARK: 自动重试（并入单账）

    func noteAutoAttempt(
        entryID: UUID, at date: Date,
        jitterUnit: Double = 0
    ) {
        var state = records[entryID.uuidString] ?? TurnState()
        state.retry.attempts += 1
        state.retry.lastAttemptAt = date
        state.retry.lastBackoffJitterUnit =
            min(max(jitterUnit, 0), 1)
        store(state, for: entryID)
    }

    func setFailureKind(
        entryID: UUID, kind: SendFailureKind
    ) {
        var state = records[entryID.uuidString] ?? TurnState()
        guard state.retry.lastFailureKind != kind else { return }
        state.retry.lastFailureKind = kind
        store(state, for: entryID)
    }

    func clearManualOnly(entryID: UUID) {
        guard var state = records[entryID.uuidString],
              state.retry.manualOnly else { return }
        state.retry.manualOnly = false
        store(state, for: entryID)
    }

    /// 整条摘账：落定成功/撤回/编辑重投同点清
    func clear(entryID: UUID) {
        guard records.removeValue(
            forKey: entryID.uuidString) != nil
        else { return }
        persist()
    }

    @discardableResult
    func clearAuthRejectedRecords() -> Int {
        let keys = records.compactMap { key, state in
            state.retry.lastFailureKind == .authRejected
                ? key : nil
        }
        guard !keys.isEmpty else { return 0 }
        for key in keys { records.removeValue(forKey: key) }
        persist()
        return keys.count
    }

    /// 切换服务器时清空上一台服务器的单账
    func resetForServerSwitch() {
        records = [:]
        defaults?.removeObject(forKey: Key.records)
    }

    private func store(_ state: TurnState, for entryID: UUID) {
        records[entryID.uuidString] = state
        persist()
    }

    private func persist() {
        guard let defaults else { return }
        defaults.set(
            try? JSONEncoder().encode(records),
            forKey: Key.records)
    }
}
