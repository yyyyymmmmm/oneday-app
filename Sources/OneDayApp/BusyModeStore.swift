import Foundation
import OneDayCore
import SwiftData

/// 忙时三选的本地账（2026-12-05）：模式不持久化
/// ——点按走默认 steer（插话），长按菜单单次选
/// 排队/打断只管这一条、不留常驻开关；
/// 每条消息发送时捕获的模式（进程重启后排队条目仍
/// 按原模式处置）、气泡徽标（已注入／已降级排队／
/// 已打断上一轮）。全走 UserDefaults 小账——条目本体不加
/// SwiftData 字段、不动 schema；账丢了只丢徽标与模式记忆，不丢消息。
enum BusyModeStore {
    private static let entryModesKey = "busyMode.entryModes"
    private static let badgesKey = "busyMode.badges"
    private static let steerUnknownKey = "busyMode.steerUnknown"
    private static let cap = 300

    enum Badge: String {
        case steered
        case degradedQueue
        case interrupted
    }

    static func entryMode(_ entryID: UUID) -> BusyInputMode? {
        let map = UserDefaults.standard.dictionary(
            forKey: entryModesKey
        ) as? [String: String] ?? [:]
        return map[entryID.uuidString].flatMap(BusyInputMode.init)
    }

    static func setEntryMode(_ mode: BusyInputMode, for entryID: UUID) {
        var map = UserDefaults.standard.dictionary(
            forKey: entryModesKey
        ) as? [String: String] ?? [:]
        map[entryID.uuidString] = mode.rawValue
        if map.count > cap {
            map = Dictionary(
                uniqueKeysWithValues: Array(map.suffix(cap))
            )
        }
        UserDefaults.standard.set(map, forKey: entryModesKey)
    }

    static func badge(for entryID: UUID) -> Badge? {
        let map = UserDefaults.standard.dictionary(
            forKey: badgesKey
        ) as? [String: String] ?? [:]
        return map[entryID.uuidString].flatMap(Badge.init)
    }

    static func isSteered(_ entryID: UUID) -> Bool {
        badge(for: entryID) == .steered
    }

    /// steer 结果未知停泊标记（跨进程存活）：在册
    /// 条目续投前必须先 transcript 对账（Core
    /// SteerUnknownReconcile），对账认账/证明未吸收
    /// 后才清标；标记丢了最坏退回旧风险，不丢消息
    static func isSteerUnknown(_ entryID: UUID) -> Bool {
        let list = UserDefaults.standard.stringArray(
            forKey: steerUnknownKey
        ) ?? []
        return list.contains(entryID.uuidString)
    }

    static func setSteerUnknown(_ unknown: Bool, for entryID: UUID) {
        var list = UserDefaults.standard.stringArray(
            forKey: steerUnknownKey
        ) ?? []
        if unknown {
            if !list.contains(entryID.uuidString) {
                list.append(entryID.uuidString)
            }
            if list.count > cap {
                list = Array(list.suffix(cap))
            }
        } else {
            list.removeAll { $0 == entryID.uuidString }
        }
        UserDefaults.standard.set(list, forKey: steerUnknownKey)
    }

    static func setBadge(_ badge: Badge, for entryID: UUID) {
        var map = UserDefaults.standard.dictionary(
            forKey: badgesKey
        ) as? [String: String] ?? [:]
        map[entryID.uuidString] = badge.rawValue
        if map.count > cap {
            map = Dictionary(
                uniqueKeysWithValues: Array(map.suffix(cap))
            )
        }
        UserDefaults.standard.set(map, forKey: badgesKey)
    }
}
