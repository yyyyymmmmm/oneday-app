import Foundation
import OneDayCore

/// 本地记录各轮相位、耗时和重试状态。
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
        // One-time, read-only upgrade. A delivery with no verifiable
        // receipt must never run a second time after a client update.
        var uncertain = Set(defaults.stringArray(forKey: Key.legacyOwed) ?? [])
        if let data = defaults.data(forKey: Key.records),
           let items = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            for (id, value) in items where value["firstTurnOwed"] as? Bool == true {
                uncertain.insert(id)
            }
        }
        if !uncertain.isEmpty {
            for id in uncertain where UUID(uuidString: id) != nil {
                defaults.set(true, forKey: "chat.unverifiedDelivery." + id)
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

    /// 钉死为人工接管（manualOnly）：自动链永不碰，
    /// 只许用户手动作为新消息重发（七件之5）或取消。
    func pinManualOnly(entryID: UUID) {
        var state = records[entryID.uuidString] ?? TurnState()
        state.retry.manualOnly = true
        store(state, for: entryID)
    }

    /// 引导的送达未知，保留待确认状态，不占用后续提交车道。
    func holdUnconfirmedSteer(entryID: UUID) {
        pinManualOnly(entryID: entryID)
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
