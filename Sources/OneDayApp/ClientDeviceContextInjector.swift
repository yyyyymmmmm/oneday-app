import Foundation
import OneDayCore

/// 只在用户明确询问本机数据、当前账号允许访问时提供当轮上下文。
@MainActor
enum ClientDeviceContextInjector {
    private static let locationKeywords: [String] = [
        "我在哪", "我现在在哪", "我的位置", "当前位置", "我的坐标", "我的定位", "我所在",
        "附近", "离我", "我这里的天气", "本地天气", "周边美食", "从我这里",
        "where am i", "nearby", "near me", "my location", "current location",
    ]

    private static let calendarKeywords: [String] = [
        "我的日程", "我的日历", "查日历", "查一下日历", "查看日程", "查日程", "我的行程",
        "我有空吗", "几点开会", "什么时候开会", "我今天忙吗",
        "my schedule", "my calendar", "my meeting", "my next appointment",
    ]

    private static let reminderKeywords: [String] = [
        "我的待办", "我的提醒", "查待办", "查看待办", "待办有哪些", "有哪些待办",
        "未完成的提醒", "过期的提醒", "查看提醒事项", "查提醒事项",
        "my todo", "my to-do", "my reminder",
    ]

    struct Intent: Sendable {
        let location: Bool
        let calendar: Bool
        let reminders: Bool

        var any: Bool { location || calendar || reminders }
    }

    struct EnrichmentOutcome: Sendable {
        /// 正文恒为用户原话（带外通道包，2026-12-02）：
        /// 本机上下文不再拼进正文——正文要落服务端存
        /// 档、要回读渲染，拼进去必然露在气泡里且与本
        /// 地条目判同失败补出双份（真机截图实证）
        let outgoingText: String
        /// 本机实时上下文块（方括号全文）：改走 runs
        /// 提交的 instructions 带外通道（服务端作
        /// ephemeral_system_prompt 本轮拼进系统提
        /// 示、不落存档）；无注入时 nil
        let contextBlock: String?
        /// 若用户此前在系统里拒绝了所需权限，返回一条温和引导文案（不阻塞发送）
        let deniedPermissionHint: String?
    }

    static func isAllowedBySingleTruth(_ source: DeviceSourceID) -> Bool {
        DevicePreferences.agentCallEnabled(source) && systemState(for: source).isUsable
    }

    static func systemState(for source: DeviceSourceID) -> DevicePermissionState {
        switch source {
        case .location: return LocationEngine.systemState()
        case .calendar: return DevicePermissions.calendarState()
        case .reminders: return DevicePermissions.remindersState()
        }
    }

    /// 只对用户已明确开启、系统尚未决定的权限请求授权。
    static func requestAccessIfUndetermined(
        for source: DeviceSourceID,
        sessionController: DeviceSessionController? = nil
    ) async -> DevicePermissionState {
        let state = systemState(for: source)
        guard state == .notDetermined, DevicePreferences.agentCallEnabled(source) else { return state }
        if let sessionController {
            await sessionController.requestAccess(for: source)
        } else {
            await requestDirectSystemAccess(for: source)
        }
        return systemState(for: source)
    }

    static func detectIntent(in text: String) -> Intent {
        let lower = text.lowercased()
        let wantsLocation = locationKeywords.contains { lower.contains($0) }
        let asksAboutDay = ["今天", "明天", "后天", "这周", "下周", "本周"].contains { lower.contains($0) }
        let wantsCalendar = calendarKeywords.contains { lower.contains($0) }
            || (asksAboutDay && ["日程", "有什么安排", "有会议吗", "有空吗", "有会吗", "行程"].contains { lower.contains($0) })
        let wantsReminders = reminderKeywords.contains { lower.contains($0) }
            || (asksAboutDay && ["待办", "有什么提醒", "哪些提醒"].contains { lower.contains($0) })
        return Intent(
            location: wantsLocation,
            calendar: wantsCalendar,
            reminders: wantsReminders
        )
    }

    private static func requestedSources(
        for text: String, excluding: Set<DeviceSourceID>
    ) -> [DeviceSourceID] {
        let intent = detectIntent(in: text)
        let sources: [DeviceSourceID?] = [
            intent.location ? .location : nil,
            intent.calendar ? .calendar : nil,
            intent.reminders ? .reminders : nil
        ]
        return sources.compactMap { $0 }.filter {
            !excluding.contains($0) && DevicePreferences.agentCallEnabled($0)
        }
    }

    static func needsEnrichment(
        for text: String, excluding: Set<DeviceSourceID> = []
    ) -> Bool {
        !requestedSources(for: text, excluding: excluding).isEmpty
    }

    static func enrichOutgoingText(
        _ rawText: String,
        sessionController: DeviceSessionController? = nil,
        now: Date = Date(),
        excluding: Set<DeviceSourceID> = []
    ) async -> EnrichmentOutcome {
        let namespace = DevicePreferences.namespace
        let requested = requestedSources(for: rawText, excluding: excluding)
        let empty = EnrichmentOutcome(outgoingText: rawText, contextBlock: nil, deniedPermissionHint: nil)
        guard !requested.isEmpty else { return empty }
        var included = Set<DeviceSourceID>()

        var deniedNames: [String] = []
        for source in requested {
            guard namespace == DevicePreferences.namespace, !Task.isCancelled else { return empty }
            let state = await requestAccessIfUndetermined(
                for: source, sessionController: sessionController
            )
            if state == .denied || state == .restricted {
                deniedNames.append(DeviceSourceDirectory.descriptor(source).name)
            }
        }

        let deniedHint: String? = deniedNames.isEmpty
            ? nil
            : "「\(deniedNames.joined(separator: "、"))」系统权限未开启，如需自动读取请前往系统设置开启。"

        var lines: [String] = []

        // 2. 当前本机时间与时区
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy年M月d日 EEEE HH:mm"
        let tz = TimeZone.current.abbreviation() ?? TimeZone.current.identifier
        lines.append("当前时间：\(fmt.string(from: now))（\(tz)）")

        // 3. 位置（严格过单一真源；取数走共用层）
        if requested.contains(.location) && namespace == DevicePreferences.namespace
            && isAllowedBySingleTruth(.location) {
            if let loc = await ClientDeviceDataProvider.locationData(
                now: now
            ), let label = loc.contextLabel(at: Date()) {
                included.insert(.location)
                lines.append(label)
            }
        }

        // 4. 日历（严格过单一真源；上限与现调同口径：今起 4 天/8 条）
        if requested.contains(.calendar) && namespace == DevicePreferences.namespace
            && isAllowedBySingleTruth(.calendar) {
            included.insert(.calendar)
            let events = ClientDeviceDataProvider.calendarEvents(
                daysAhead: 4, limit: 8, now: now
            )
            if events.isEmpty {
                lines.append("近期日历（今起 4 天）：暂无已排定日程")
            } else {
                let evFmt = DateFormatter()
                evFmt.locale = Locale(identifier: "zh_CN")
                evFmt.dateFormat = "M月d日 HH:mm"
                let items = events.map { ev -> String in
                    let timeStr = ev.isAllDay ? ev.start.formatted(.dateTime.month().day()) + " 全天" : evFmt.string(from: ev.start)
                    if let place = ev.location, !place.isEmpty {
                        return "- \(timeStr) \(ev.title)（\(place)）"
                    }
                    return "- \(timeStr) \(ev.title)"
                }
                lines.append("近期日历（今起 4 天）：\n" + items.joined(separator: "\n"))
            }
        }

        // 5. 提醒事项（严格过单一真源；上限与现调同口径：未完成 8 条）
        if requested.contains(.reminders) && namespace == DevicePreferences.namespace
            && isAllowedBySingleTruth(.reminders),
           let incomplete = try? await ClientDeviceDataProvider.reminders(
                includeCompleted: false, limit: 8
            ) {
            included.insert(.reminders)
            if incomplete.isEmpty {
                lines.append("未完成待办提醒：暂无")
            } else {
                let list = incomplete.map { item -> String in
                    item.isOverdue ? "- [已过期] \(item.title)" : "- \(item.title)"
                }
                lines.append("未完成待办提醒：\n" + list.joined(separator: "\n"))
            }
        }

        guard namespace == DevicePreferences.namespace, !Task.isCancelled,
              included.allSatisfy({ isAllowedBySingleTruth($0) }) else { return empty }
        guard lines.count > 1 else {
            return EnrichmentOutcome(
                outgoingText: rawText, contextBlock: nil,
                deniedPermissionHint: deniedHint
            )
        }

        // 块的组装走 Core 单一真源（DeviceContext-
        // Block.compose）：块头行与存量剥离口径同出
        // 一处——块内容与旧正文拼接口径逐字一致（同
        // 内容、换通道），只是不再与原话拼接
        return EnrichmentOutcome(
            outgoingText: rawText,
            contextBlock: DeviceContextBlock.compose(lines: lines),
            deniedPermissionHint: deniedHint
        )
    }

    private static func requestDirectSystemAccess(for source: DeviceSourceID) async {
        switch source {
        case .location:
            _ = await LocationEngine().requestAccess()
        case .calendar:
            _ = await EventKitEngine().requestCalendarAccess()
        case .reminders:
            _ = await EventKitEngine().requestRemindersAccess()
        }
    }
}
