import Foundation
import OneDayCore

/// 只在用户明确询问本机数据、当前账号允许访问时提供当轮上下文。
@MainActor
enum ClientDeviceContextInjector {
    struct Intent: Sendable {
        let location: Bool
        let calendar: Bool
        let reminders: Bool

        var any: Bool { location || calendar || reminders }
    }

    /// 仅存于当前进程的发送工单。排队期间用户可能撤销权限或切换账号。
    struct Snapshot: Sendable {
        let text: String
        let sources: Set<DeviceSourceID>
        let namespace: String

        @MainActor func authorizedText() -> String? {
            guard DevicePreferences.namespace == namespace, !sources.isEmpty,
                  sources.allSatisfy({ ClientDeviceContextInjector.isAllowedBySingleTruth($0) }) else { return nil }
            return text
        }
    }

    struct EnrichmentOutcome: Sendable {
        /// 保持聊天正文与本次发给模型的设备快照分离。
        let outgoingText: String
        let contextBlock: Snapshot?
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

    /// 只接受整句的直接查询。带引文、转述、否定或其他要求的消息交给对话处理，
    /// 避免仅因提到“附近”“日程”“我的待办”而发送本机快照。
    static func detectIntent(in text: String) -> Intent {
        let none = Intent(location: false, calendar: false, reminders: false)
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.count <= 240, !input.contains(where: \.isNewline) else { return none }
        let query = input.lowercased()
            .replacingOccurrences(of: #"[?？。.!！]+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:请问|请|please )?(?:帮我|给我)?"#, with: "", options: .regularExpression)
        func matches(_ pattern: String) -> Bool {
            query.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil
        }
        let read = "(?:查看|查一下|查查|查询|看看|看一下|列出|显示|告诉我|查|看)"
        let day = "(?:今天|明天|后天|这周|本周|下周)"
        let location = matches("(?:告诉我)?我(?:现在)?在哪(?:里|儿)?")
            || matches(read + "(?:我的位置|当前位置|我的坐标|我的定位|本地天气)")
            || matches("我?附近(?:有|有哪些|有什么)(?:地铁站?|公交站|餐厅|吃的|好吃的|咖啡店|酒店|药店|医院)吗?")
            || matches("where am i|(?:show|find) my (?:current )?location|find (?:restaurants|cafes|hotels) near me")
        let calendar = matches(read + "(?:我(?:的)?)?(?:" + day + "的?)?(?:日历|日程|行程|会议)")
            || matches("我?" + day + "(?:有什么安排|有哪些日程|有会议吗|有会吗|有空吗|忙吗|几点开会)")
            || matches("我的(?:日程|会议|行程)有哪些|我(?:几点|什么时候)开会")
            || matches("(?:show|check|list) (?:me )?my (?:calendar|schedule|meetings)(?: today| tomorrow)?")
        let reminders = matches(read + "(?:我(?:的)?)?(?:" + day + "的?|未完成的|过期的)?(?:待办|提醒|提醒事项)")
            || matches("(?:我的|" + day + "的?)?(?:待办|提醒|提醒事项)有哪些")
            || matches("我?" + day + "(?:有哪些|有什么)(?:待办|提醒|提醒事项)")
            || matches("(?:show|check|list) (?:me )?my (?:reminders|todos|to-dos)(?: today| tomorrow)?")
        return Intent(location: location, calendar: calendar, reminders: reminders)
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
            // 聊天只能检查现有授权。系统权限由用户在设备设置中主动申请。
            let state = systemState(for: source)
            if state == .denied || state == .restricted {
                deniedNames.append(DeviceSourceDirectory.descriptor(source).name)
            }
        }

        let deniedHint: String? = deniedNames.isEmpty
            ? nil
            : "「\(deniedNames.joined(separator: "、"))」系统权限未开启，如需自动读取请前往系统设置开启。"

        var lines: [String] = []

        // 当前本机时间与时区
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy年M月d日 EEEE HH:mm"
        let tz = TimeZone.current.abbreviation() ?? TimeZone.current.identifier
        lines.append("当前时间：\(fmt.string(from: now))（\(tz)）")

        // 位置（严格过单一真源；取数走共用层）
        if requested.contains(.location) && namespace == DevicePreferences.namespace
            && isAllowedBySingleTruth(.location) {
            if let loc = await ClientDeviceDataProvider.locationData(
                now: now
            ), let label = loc.contextLabel(at: Date()) {
                included.insert(.location)
                lines.append(label)
            }
        }

        // 日历（严格过单一真源；上限与现调同口径：今起 4 天/8 条）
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

        // 提醒事项（严格过单一真源；上限与现调同口径：未完成 8 条）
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
            contextBlock: Snapshot(text: DeviceContextBlock.compose(lines: lines), sources: included, namespace: namespace),
            deniedPermissionHint: deniedHint
        )
    }
}
