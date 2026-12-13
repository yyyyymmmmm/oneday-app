import Foundation
import OneDayCore

/// 记录每条消息提交时的发送方式和待核对状态，重连时沿用原决定。
enum BusyModeStore {
    private static let entryModesKey = "busyMode.entryModes"

    static func entryMode(_ entryID: UUID, defaults: UserDefaults = .standard) -> BusyInputMode? {
        let map = defaults.dictionary(forKey: entryModesKey) as? [String: String] ?? [:]
        // Unknown persisted intents must never steer an already running turn.
        guard let stored = map[entryID.uuidString] else { return nil }
        return BusyInputMode(rawValue: stored) ?? .queue
    }

    static func setEntryMode(
        _ mode: BusyInputMode, for entryID: UUID, defaults: UserDefaults = .standard
    ) {
        var map = defaults.dictionary(forKey: entryModesKey) as? [String: String] ?? [:]
        guard map[entryID.uuidString] != mode.rawValue else { return }
        map[entryID.uuidString] = mode.rawValue
        defaults.set(map, forKey: entryModesKey)
    }

    /// Read-only migration guard. Never automatically re-submit a pre-upgrade
    /// delivery for which the current authority has no idempotency record.
    static func hasUnverifiedPreviousDelivery(_ id: UUID, defaults: UserDefaults = .standard) -> Bool {
        if defaults.bool(forKey: "chat.unverifiedDelivery." + id.uuidString) { return true }
        guard let prior = defaults.string(forKey: "chat.pendingTransport." + id.uuidString) else { return false }
        return prior != "authority"
    }

    static func clearPreviousDeliveryMarker(_ id: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: "chat.unverifiedDelivery." + id.uuidString)
        defaults.removeObject(forKey: "chat.pendingTransport." + id.uuidString)
    }

    static func clearEntryMode(_ entryID: UUID, defaults: UserDefaults = .standard) {
        clearPreviousDeliveryMarker(entryID, defaults: defaults)
        guard var map = defaults.dictionary(forKey: entryModesKey) as? [String: String],
              map.removeValue(forKey: entryID.uuidString) != nil else { return }
        if map.isEmpty { defaults.removeObject(forKey: entryModesKey) }
        else { defaults.set(map, forKey: entryModesKey) }
    }

}
