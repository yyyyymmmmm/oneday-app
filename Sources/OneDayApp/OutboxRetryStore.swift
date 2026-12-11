import Foundation
import OneDayCore

/// 发件箱自动重试记账（台账 154／G-04，DESIGN
/// §336）：按条目 id 记自动重试次数、最近尝试时刻
/// 与人工接管标记，判定走 Core OutboxAutoRetry-
/// Policy，本类只管 UserDefaults 存取（与 Run-
/// LedgerStore 同模式；演示模式纯内存不落盘）。
/// 记账随条目生灭：投递成功/撤回/编辑回收即清账，
/// 条目已不存在的残账由 drain 起手 prune 清掉，
/// 不许陈账无限累积。
@MainActor
@Observable
/// §416 新鲜度普查豁免：发件箱重试队列事件驱动，无读触发拉取（判定表见 DESIGN §416）
final class OutboxRetryStore {
    private(set) var records: [String: OutboxRetryRecord] = [:]

    private let defaults: UserDefaults?

    private enum Key {
        static let records = "outboxRetry.records"
    }

    convenience init(persisted: Bool) {
        self.init(defaults: persisted ? .standard : nil)
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        guard let defaults,
              let data = defaults.data(forKey: Key.records),
              let decoded = try? JSONDecoder().decode(
                  [String: OutboxRetryRecord].self, from: data
              )
        else { return }
        records = decoded
    }

    func record(for entryID: UUID) -> OutboxRetryRecord? {
        records[entryID.uuidString]
    }

    /// 记一次自动重试（次数＋1、时刻落账）：发送
    /// 失败机制包（语义 2）改记账点——在自动重投
    /// 执行完毕后调用（无论成败），与成因同落；
    /// 旧口径在执行前记账，配合「受理清账」让账
    /// 在真终态前被扫掉，是死循环的账面一环。
    /// 抖动也在本点一次抽定存账：退避到期点须
    /// 全程同值，提交泵每秒重算不许重抽
    func noteAutoAttempt(
        entryID: UUID, at date: Date,
        jitterUnit: Double = 0
    ) {
        var record = records[entryID.uuidString]
            ?? OutboxRetryRecord()
        record.attempts += 1
        record.lastAttemptAt = date
        record.lastBackoffJitterUnit = min(max(jitterUnit, 0), 1)
        records[entryID.uuidString] = record
        persist()
    }

    /// 失败成因落账（发送失败机制包·语义 3）：失
    /// 败落点（markTurnFailed）同点写——次数不动，
    /// 只记成因；政策准入、呈现投影、文案取词全
    /// 读它，不许成因只活在某次调用的局部变量里
    func setFailureKind(
        entryID: UUID, kind: SendFailureKind
    ) {
        var record = records[entryID.uuidString]
            ?? OutboxRetryRecord()
        guard record.lastFailureKind != kind else { return }
        record.lastFailureKind = kind
        records[entryID.uuidString] = record
        persist()
    }

    /// 解除人工接管标记：旧版把提交段孤儿钉死等
    /// 手点，界面却无任何区别呈现，用户只看到无
    /// 限「等待发送」（2026-12-12 真机截图）。同键
    /// （submission_id=clientMessageID）重投只回
    /// 同一 admission，自动续投安全，存量标记在
    /// 提交泵见到待发条目时解除。
    func clearManualOnly(entryID: UUID) {
        guard var record = records[entryID.uuidString],
              record.manualOnly else { return }
        record.manualOnly = false
        records[entryID.uuidString] = record
        persist()
    }

    func clear(entryID: UUID) {
        guard records.removeValue(
            forKey: entryID.uuidString
        ) != nil else { return }
        persist()
    }

    /// 凭据恢复后清除所有因鉴权失效（authRejected）被钉死的重试记录，
    /// 让提交泵可以立即自动重发之前因 401 卡住的消息（大厂事件驱动发件箱口径）。
    @discardableResult
    func clearAuthRejectedRecords() -> Int {
        let keys = records.compactMap { key, record in
            record.lastFailureKind == .authRejected ? key : nil
        }
        guard !keys.isEmpty else { return 0 }
        for key in keys {
            records.removeValue(forKey: key)
        }
        persist()
        return keys.count
    }

    /// 清残账：id 不在现存条目集里的记录整批删除
    func prune(validEntryIDs: Set<String>) {
        let stale = records.keys.filter {
            !validEntryIDs.contains($0)
        }
        guard !stale.isEmpty else { return }
        for key in stale {
            records.removeValue(forKey: key)
        }
        persist()
    }

    /// 切换服务器时清空上一台服务器的发件箱重试记账（同服重登不调用）
    func resetForServerSwitch() {
        records = [:]
        defaults?.removeObject(forKey: Key.records)
    }

    private func persist() {
        guard let defaults else { return }
        defaults.set(
            try? JSONEncoder().encode(records),
            forKey: Key.records
        )
    }
}
