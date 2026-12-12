import CoreLocation
import Foundation
import OneDayCore

/// 聊天本机数据读取。调用方在读取前和发出结果前都要验证权限。
@MainActor
enum ClientDeviceDataProvider {

    // MARK: - 结构化产物（执行器组装 tool result 用）

    struct LocationData: Sendable {
        /// 人话标签（与注入器历史口径逐字一致：
        /// 「地名 | 纬度, 经度（精度约 N 米）」）
        let label: String
        /// 坐标可缺：详情页回写口径允许只有地名没
        /// 有坐标（原注入器缓存同此）；执行器组装
        /// tool result 时校验非空、缺了现读补
        let latitude: Double?
        let longitude: Double?
        let accuracyM: Double?
        let fetchedAt: Date

        func contextLabel(at now: Date) -> String? {
            let age = now.timeIntervalSince(fetchedAt)
            guard (-5...900).contains(age) else { return nil }
            let when = DeviceISO8601.format(fetchedAt)
            let title = age <= 60 ? "最近定位" : "上次定位，非实时"
            return "\(title)（\(when)）：\(label)"
        }
    }

    struct CalendarEventData: Sendable {
        let title: String
        let start: Date
        let end: Date
        let isAllDay: Bool
        let location: String?
    }

    struct ReminderData: Sendable {
        let title: String
        let due: Date?
        let isOverdue: Bool
        let isCompleted: Bool
    }

    // MARK: - 日历（今起 N 天、上限 M 条）

    static func calendarEvents(
        daysAhead: Int, limit: Int, now: Date = Date()
    ) -> [CalendarEventData] {
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        let end = cal.date(
            byAdding: .day, value: daysAhead, to: start
        ) ?? now
        return EventKitEngine().events(from: start, to: end)
            .prefix(limit)
            .map {
                CalendarEventData(
                    title: $0.title, start: $0.start, end: $0.end,
                    isAllDay: $0.isAllDay, location: $0.location
                )
            }
    }

    // MARK: - 提醒（默认只未完成，按到期升序、上限 M 条）

    static func reminders(
        includeCompleted: Bool, limit: Int
    ) async throws -> [ReminderData] {
        let items = try await EventKitEngine().readReminderItems()
        let filtered = includeCompleted
            ? items
            : items.filter { !$0.isCompleted }
        let sorted = filtered.sorted {
            ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture)
        }
        return sorted.prefix(limit).map {
            ReminderData(
                title: $0.title, due: $0.due,
                isOverdue: $0.isOverdue,
                isCompleted: $0.isCompleted
            )
        }
    }

    // 缓存只按 CLLocation 的测量时间判断。读取、反查地址或命中缓存都不续期。
    private static var cachedLocation: (namespace: String, data: LocationData)?

    static func recordResolvedLocation(
        placeName: String?, address: String?, latitude: Double?, longitude: Double?, at date: Date
    ) {
        var parts: [String] = []
        if let address, !address.isEmpty { parts.append(address) }
        else if let placeName, !placeName.isEmpty { parts.append(placeName) }
        if let latitude, let longitude {
            parts.append(String(format: "%.4f, %.4f", latitude, longitude))
        }
        guard !parts.isEmpty else { return }
        cachedLocation = (DevicePreferences.namespace, LocationData(
            label: parts.joined(separator: " | "), latitude: latitude, longitude: longitude,
            accuracyM: nil, fetchedAt: date
        ))
    }

    static func locationData(now: Date = Date(), fresh: Bool = false) async -> LocationData? {
        let namespace = DevicePreferences.namespace
        let cache = cachedLocation?.namespace == namespace ? cachedLocation?.data : nil
        if !fresh, let cache, (-5...60).contains(now.timeIntervalSince(cache.fetchedAt)) {
            return cache
        }
        let last = fresh ? nil : CLLocationManager().location
        if let last, last.horizontalAccuracy >= 0,
           (-5...60).contains(now.timeIntervalSince(last.timestamp)) {
            let data = await formatLocationWithBoundedGeocode(last, geocodeTimeoutMs: 1200)
            cachedLocation = (namespace, data)
            return data
        }
        if let fetched = await fetchBoundedLocation(timeoutMs: 4000) {
            cachedLocation = (namespace, fetched)
            return fetched
        }
        guard !fresh, !Task.isCancelled, namespace == DevicePreferences.namespace,
              ClientDeviceContextInjector.isAllowedBySingleTruth(.location) else { return nil }
        if let last, last.horizontalAccuracy >= 0, last.timestamp > (cache?.fetchedAt ?? .distantPast),
           (-5...900).contains(now.timeIntervalSince(last.timestamp)) {
            let data = await formatLocationWithBoundedGeocode(last, geocodeTimeoutMs: 1000)
            cachedLocation = (namespace, data)
            return data
        }
        guard let cache, cache.contextLabel(at: now) != nil else { return nil }
        return cache
    }

    private static func formatLocationWithBoundedGeocode(
        _ location: CLLocation,
        geocodeTimeoutMs: Int
    ) async -> LocationData {
        let lat = location.coordinate.latitude
        let lon = location.coordinate.longitude
        // 坐标带精度（大厂上下文口径：lat/lng 之外给
        // accuracy，模型才知道这点可信到什么粒度）
        let coordText = location.horizontalAccuracy >= 0
            ? String(
                format: "%.4f, %.4f（精度约 %.0f 米）",
                lat, lon, location.horizontalAccuracy
            )
            : String(format: "%.4f, %.4f", lat, lon)

        let place: String? = await withTaskGroup(of: String?.self) { group in
            group.addTask {
                let geocoder = CLGeocoder()
                guard let marks = try? await geocoder.reverseGeocodeLocation(location),
                      let mark = marks.first else { return nil }
                let addr = [
                    mark.administrativeArea, mark.locality,
                    mark.subLocality, mark.thoroughfare, mark.subThoroughfare,
                ]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined()
                if !addr.isEmpty { return addr }
                if let name = mark.name, !name.isEmpty { return name }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(geocodeTimeoutMs))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }

        let label = (place != nil && !place!.isEmpty)
            ? "\(place!) | \(coordText)"
            : coordText
        return LocationData(
            label: label,
            latitude: lat, longitude: lon,
            accuracyM: location.horizontalAccuracy >= 0
                ? location.horizontalAccuracy : nil,
            fetchedAt: location.timestamp
        )
    }

    private static func fetchBoundedLocation(
        timeoutMs: Int
    ) async -> LocationData? {
        await withTaskGroup(of: LocationData?.self) { group in
            group.addTask {
                let engine = LocationEngine()
                guard let result = try? await engine.currentResult(
                    LocationCurrentArgs()
                ),
                case .object(let dict) = result else {
                    return nil
                }
                guard let lat = dict["latitude"]?.numberValue,
                      let lon = dict["longitude"]?.numberValue,
                      let locatedAt = dict["locatedAt"]?.stringValue,
                      let measuredAt = DeviceISO8601.parse(locatedAt)
                else { return nil }
                var parts: [String] = []
                if let address = dict["address"]?.stringValue, !address.isEmpty {
                    parts.append(address)
                } else if let place = dict["placeName"]?.stringValue, !place.isEmpty {
                    parts.append(place)
                }
                parts.append(String(format: "%.4f, %.4f", lat, lon))
                return LocationData(
                    label: parts.joined(separator: " | "),
                    latitude: lat, longitude: lon,
                    accuracyM: dict["accuracyMeters"]?.numberValue,
                    fetchedAt: measuredAt
                )
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(timeoutMs))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
