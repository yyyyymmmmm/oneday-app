import EventKit
import Foundation
import OneDayCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 系统权限翻译层：EK/CoreLocation 的授权状态逐件
/// 翻成 Core 的 DevicePermissionState（呈现与注册载
/// 荷只认这一套枚举）。名册只剩日历/提醒/定位三件
/// （2026-12-02 收敛，其余 14 源已整批删除）。
enum DevicePermissions {
    static func currentStates() -> [DeviceSourceID: DevicePermissionState] {
        [
            .calendar: calendarState(),
            .reminders: remindersState(),
            // 定位走 CoreLocation 同步 authorizationStatus 现读
            .location: LocationEngine.systemState(),
        ]
    }

    static func calendarState() -> DevicePermissionState {
        translate(EKEventStore.authorizationStatus(for: .event))
    }

    static func remindersState() -> DevicePermissionState {
        translate(EKEventStore.authorizationStatus(for: .reminder))
    }

    private static func translate(
        _ status: EKAuthorizationStatus
    ) -> DevicePermissionState {
        switch status {
        case .fullAccess, .authorized: return .granted
        case .writeOnly: return .writeOnly
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

}

// MARK: - 呈现层条目（详情页 L1 本地读的形状）

struct DeviceAgendaEvent: Identifiable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarName: String
    let calendarColorHex: UInt32
    let location: String?
}

struct DeviceReminderItem: Identifiable, Sendable {
    let id: String
    let title: String
    let due: Date?
    let priority: Int
    let notes: String?
    let listName: String
    let isCompleted: Bool

    /// 过期判定（呈现口径）：未完成且到期已过
    var isOverdue: Bool {
        guard !isCompleted, let due else { return false }
        return due < Date()
    }
}

// MARK: - 设备能力插件协议（#39：按权限域插件化）

protocol DeviceCapabilityPlugin: Sendable {
    static var capabilityDomain: String { get }
}

// MARK: - 工具分发器（执行前复查＋幂等＋回读）

/// 一次桥下发调用的执行：先按注册时口径复查（权限
/// 仍可用、开关仍开——注册后用户可能刚关，执行时以
/// 当下为准），写工具先过 App 侧幂等账本（24 小时
/// 同 key 回原对象、不真写第二次），执行后结果必
/// 含回读字段（在各执行器内完成）。账本只存 key 与
/// 对象 id、落 UserDefaults，不存内容。
final class DeviceToolDispatcher: @unchecked Sendable {
    let events = EventKitEngine()
    let location = LocationEngine()

    private static var ledgerKey: String { "\(DevicePreferences.namespace).ledger" }

    private func loadLedger() -> [WriteKeyRecord] {
        guard let data = UserDefaults.standard.data(
            forKey: Self.ledgerKey
        ),
        let records = try? JSONDecoder().decode(
            [WriteKeyRecord].self, from: data
        ) else { return [] }
        return records
    }

    private func saveLedger(_ records: [WriteKeyRecord]) {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.ledgerKey)
        }
    }

    /// 幂等回放结果组装：原对象还在就带回读、不在
    /// 就只回 objectId 并标明对象已不在（如实）
    private func replayResult(
        tool: String, objectID: String?
    ) -> JSONValue {
        var result: [String: JSONValue] = [
            "idempotentReplay": .bool(true),
            "tool": .string(tool),
        ]
        if let objectID {
            result["objectId"] = .string(objectID)
            switch tool {
            case "calendar_create_event", "calendar_update_event":
                if let event = events.eventObjectByID(objectID) {
                    result["event"] = .object(event)
                }
            case "reminders_create", "reminders_complete":
                if let reminder = events.reminderObjectByID(objectID) {
                    result["reminder"] = .object(reminder)
                }
            default:
                break
            }
        }
        return .object(result)
    }

    @MainActor
    func execute(
        call: DeviceIncomingCall,
        permissions permissionsSnapshotFallback: [DeviceSourceID: DevicePermissionState],
        agentCallEnabled: [DeviceSourceID: Bool]
    ) async -> (result: JSONValue?, error: DeviceToolError?) {
        guard let spec = DeviceToolRegistry.spec(call.tool) else {
            return (nil, .toolUnavailable("未知工具 \(call.tool)"))
        }
        guard let source = spec.source,
              DeviceSourceDirectory.descriptor(source).isWired else {
            return (nil, .toolUnavailable("工具 \(call.tool) 尚未接线"))
        }
        // 判门逐调现读（§244 G9）：注册快照会旧（用户
        // 在设置里改完权限、快照还没随重注册刷新时最
        // 明显），判门一律以执行这一刻的真状态为准；
        // 入参快照只在现读缺项时兜底
        var permissions = DevicePermissions.currentStates()
        for (key, value) in permissionsSnapshotFallback {
            if permissions[key] == nil { permissions[key] = value }
        }
        // 执行时复查：注册只是快照，当下为准
        let state = permissions[source] ?? .notDetermined
        guard state.isUsable else {
            return (nil, .permissionDenied(
                "\(DeviceSourceDirectory.descriptor(source).name)的系统权限当前是「\(state.label)」，无法执行"
            ))
        }
        guard agentCallEnabled[source] == true,
              DevicePreferences.agentCallEnabled(source),
              !spec.isWrite || DevicePreferences.grantEnabled(source.rawValue + "_write") else {
            return (nil, .toolUnavailable(
                "\(DeviceSourceDirectory.descriptor(source).name)的智能体调用已关闭"
            ))
        }
        do {
            switch call.tool {
            case "calendar_list_events":
                let window = try CalendarListWindow.parse(call.arguments)
                return (events.listEventsResult(window: window), nil)
            case "calendar_create_event":
                let args = try CalendarCreateArgs.parse(call.arguments)
                return try writeWithLedger(
                    key: args.idempotencyKey, tool: call.tool
                ) { try events.createEvent(args) }
            case "calendar_update_event":
                let args = try CalendarUpdateArgs.parse(call.arguments)
                return try writeWithLedger(
                    key: args.idempotencyKey, tool: call.tool
                ) { try events.updateEvent(args) }
            case "reminders_list":
                return (try await events.listRemindersResult(), nil)
            case "reminders_create":
                let args = try ReminderCreateArgs.parse(call.arguments)
                return try writeWithLedger(
                    key: args.idempotencyKey, tool: call.tool
                ) { try events.createReminder(args) }
            case "reminders_complete":
                let args = try ReminderCompleteArgs.parse(call.arguments)
                return try writeWithLedger(
                    key: args.idempotencyKey, tool: call.tool
                ) {
                    try events.setReminderCompleted(
                        id: args.reminderID, completed: true
                    )
                }
            case "location_current":
                let args = try LocationCurrentArgs.parse(
                    call.arguments
                )
                return (try await location.currentResult(args), nil)
            case "location_search_places":
                let args = try LocationSearchPlacesArgs.parse(
                    call.arguments
                )
                return (
                    try await location.searchPlacesResult(args),
                    nil
                )
            case "location_geocode":
                let args = try LocationGeocodeArgs.parse(
                    call.arguments
                )
                return (try await location.geocodeResult(args), nil)
            default:
                return (nil, .toolUnavailable("工具 \(call.tool) 尚未接线"))
            }
        } catch let error as DeviceToolError {
            return (nil, error)
        } catch {
            return (nil, .failed(error.localizedDescription))
        }
    }

    /// 写工具统一路径：账本命中→回放；未命中→执行
    /// （执行器内含回读验证）→记账→回结果
    private func writeWithLedger(
        key: String, tool: String,
        perform: () throws -> (objectID: String, result: JSONValue)
    ) throws -> (result: JSONValue?, error: DeviceToolError?) {
        let now = Date()
        let records = loadLedger()
        if let hit = WriteKeyLedger.lookup(records, key: key, now: now) {
            guard hit.tool == tool else { throw DeviceToolError.invalidArguments("幂等键已被其他操作使用") }
            return (replayResult(tool: tool, objectID: hit.objectID), nil)
        }
        let (objectID, result) = try perform()
        saveLedger(WriteKeyLedger.recording(
            records, key: key, tool: tool, objectID: objectID, now: now
        ))
        return (result, nil)
    }


}

/// 统一权限请求口（同步引擎用；按件分发，已决定直
/// 接回读现态、不发请求——授权铁律：先同步读当前
/// 状态，只有真未决定才发那一次请求）
extension DevicePermissions {
    static func requestAccess(
        for source: DeviceSourceID
    ) async -> DevicePermissionState {
        switch source {
        case .calendar:
            let engine = EventKitEngine()
            return await engine.requestCalendarAccess()
        case .reminders:
            let engine = EventKitEngine()
            return await engine.requestRemindersAccess()
        case .location:
            // 定位授权走引擎的过门落法（同步读现
            // 态、只有未决定才发那一次请求）
            let engine = LocationEngine()
            return await engine.requestAccess()
        }
    }
}
