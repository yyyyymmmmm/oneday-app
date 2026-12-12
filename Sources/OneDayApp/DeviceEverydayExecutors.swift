import CoreLocation
import Foundation
import MapKit
import OneDayCore

/// 定位执行器（原设备扩容批四文件收敛，2026-12-02）：
/// 本文件原含媒体库/拨号与撰写/快捷指令/设备信息/
/// 文件呈现五组执行器，已随对应数据源整批删除，只
/// 留定位一件——客户端上下文注入器与分发器在用。
/// 授权口径：定位是真系统权限（只有「使用时」一
/// 档），过 OneDayCore.DevicePermissionGate、先同步
/// 读现态、只有未决定才发那一次请求（系统授权铁律）。

// MARK: - 定位执行器（CoreLocation/MapKit，设备扩容批四）

/// 定位的 Sendable 快照：CLLocation 本体不跨并发
/// 边界，只把坐标/精度/时刻这几个值带出来（要地
/// 名时在引擎里按坐标现构造 CLLocation 去查）
struct LocationFix: Sendable {
    let latitude: Double
    let longitude: Double
    let horizontalAccuracy: Double
    let timestamp: Date
}

/// 定位是真系统权限（只有「使用时」一档）：授权
/// 状态同步可读，先读现态过 Core 的
/// DevicePermissionGate，只有未决定才发那一次请
/// 求（系统授权铁律）。一次性定位走 delegate 回
/// 调——回调闭包不继承 actor 隔离（回调隔离铁
/// 律），协调者的状态只在主线程的回调与主 actor
/// 任务里触碰（与批三协调者同纪律）。
final class LocationEngine: @unchecked Sendable {

    static func systemState() -> DevicePermissionState {
        switch CLLocationManager().authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            return .granted
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    /// 详情页权限开关共用的请求口：过门决策——只有
    /// requestOnce 才真发那一次请求，其余档只回读
    func requestAccess() async -> DevicePermissionState {
        let current = Self.systemState()
        guard OneDayCore.DevicePermissionGate.decision(
            for: current
        ) == .requestOnce else { return current }
        await LocationAuthorizationWaiter.requestOnce()
        return Self.systemState()
    }

    private func requireUsable() throws {
        let state = Self.systemState()
        guard state.isUsable else {
            throw DeviceToolError.permissionDenied(
                "定位的系统权限当前是「\(state.label)」，读不到位置"
            )
        }
    }

    /// 一次性定位（协调者由本函数持有到回执为止，
    /// 管理器经协调者强持有、delegate 弱引用链不断）
    private func fetchFix() async throws -> LocationFix {
        let coordinator = LocationFetchCoordinator()
        let fix = try await coordinator.fetch(timeoutSeconds: 15)
        try Task.checkCancellation()
        guard fix.horizontalAccuracy >= 0, (-5...60).contains(Date().timeIntervalSince(fix.timestamp))
        else { throw DeviceToolError.failed("暂时取不到有效的新定位") }
        return fix
    }

    /// 坐标 → 地名/地址（尽力而为：查不到不拖垮定
    /// 位本体，字段缺省如实不编）
    private func placemarkFields(
        latitude: Double, longitude: Double
    ) async -> [String: JSONValue] {
        let geocoder = CLGeocoder()
        let location = CLLocation(
            latitude: latitude, longitude: longitude
        )
        guard let placemarks = try? await geocoder
            .reverseGeocodeLocation(location),
              let mark = placemarks.first
        else { return [:] }
        var fields: [String: JSONValue] = [:]
        if let city = mark.locality, !city.isEmpty { fields["city"] = .string(city) }
        if let name = mark.name, !name.isEmpty {
            fields["placeName"] = .string(name)
        }
        let address = [
            mark.administrativeArea, mark.locality,
            mark.subLocality, mark.thoroughfare,
            mark.subThoroughfare,
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined()
        if !address.isEmpty {
            fields["address"] = .string(address)
        }
        return fields
    }

    /// location_current：现读一次位置＋精度＋地名
    func currentResult(
        _ args: LocationCurrentArgs
    ) async throws -> JSONValue {
        try requireUsable()
        let fix = try await fetchFix()
        var result: [String: JSONValue] = [
            "readAt": .string(DeviceISO8601.format(Date())),
            "latitude": .number(fix.latitude),
            "longitude": .number(fix.longitude),
            "accuracyMeters": .number(fix.horizontalAccuracy),
            "locatedAt": .string(
                DeviceISO8601.format(fix.timestamp)
            ),
        ]
        for (key, value) in await placemarkFields(
            latitude: fix.latitude, longitude: fix.longitude
        ) {
            result[key] = value
        }
        try Task.checkCancellation()
        guard Date().timeIntervalSince(fix.timestamp) <= 60 else {
            throw DeviceToolError.failed("定位已过期，请重新获取")
        }
        result["humanSummary"] = .string(
            "最近一次定位（精度约 "
                + "\(Int(fix.horizontalAccuracy.rounded())) 米）"
        )
        return .object(result)
    }

    /// location_search_places：先定位、再以当前位置
    /// 为中心检索附近地点（不知道用户在哪，「附近」
    /// 就无从谈起——定位失败如实失败，不拿无区域
    /// 的全局结果冒充附近）
    func searchPlacesResult(
        _ args: LocationSearchPlacesArgs
    ) async throws -> JSONValue {
        try requireUsable()
        let fix = try await fetchFix()
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = args.query
        request.resultTypes = [.pointOfInterest, .address]
        request.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: fix.latitude, longitude: fix.longitude
            ),
            span: MKCoordinateSpan(
                latitudeDelta: 0.08, longitudeDelta: 0.08
            )
        )
        let response: MKLocalSearch.Response
        do {
            response = try await MKLocalSearch(
                request: request
            ).start()
        } catch {
            throw DeviceToolError.failed(
                "附近地点没查成：\(error.localizedDescription)"
            )
        }
        let center = CLLocation(
            latitude: fix.latitude, longitude: fix.longitude
        )
        var places: [[String: JSONValue]] = []
        for item in response.mapItems.prefix(args.limit) {
            let coordinate = item.placemark.coordinate
            var place: [String: JSONValue] = [
                "name": .string(item.name ?? ""),
                "latitude": .number(coordinate.latitude),
                "longitude": .number(coordinate.longitude),
                "distanceMeters": .number(
                    CLLocation(
                        latitude: coordinate.latitude,
                        longitude: coordinate.longitude
                    ).distance(from: center)
                ),
            ]
            let address = [
                item.placemark.locality,
                item.placemark.subLocality,
                item.placemark.thoroughfare,
            ]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined()
            if !address.isEmpty {
                place["address"] = .string(address)
            }
            places.append(place)
        }
        return .object([
            "readAt": .string(DeviceISO8601.format(Date())),
            "query": .string(args.query),
            "count": .number(Double(places.count)),
            "places": .array(places.map { .object($0) }),
            "humanSummary": .string(args.humanSummary),
        ])
    }

    /// location_geocode：地址↔坐标互换（模式在 Core
    /// 解析层已钉成恰给其一）
    func geocodeResult(
        _ args: LocationGeocodeArgs
    ) async throws -> JSONValue {
        let geocoder = CLGeocoder()
        if let address = args.address {
            let placemarks: [CLPlacemark]
            do {
                placemarks = try await geocoder
                    .geocodeAddressString(address)
            } catch {
                throw DeviceToolError.failed(
                    "地址换算没成：\(error.localizedDescription)"
                )
            }
            guard let mark = placemarks.first,
                  let location = mark.location else {
                throw DeviceToolError.failed(
                    "这个地址没查到坐标：\(address)"
                )
            }
            var result: [String: JSONValue] = [
                "readAt": .string(
                    DeviceISO8601.format(Date())
                ),
                "mode": .string("forward"),
                "address": .string(address),
                "latitude": .number(location.coordinate.latitude),
                "longitude": .number(
                    location.coordinate.longitude
                ),
            ]
            if let name = mark.name, !name.isEmpty {
                result["placeName"] = .string(name)
            }
            result["humanSummary"] = .string(args.humanSummary)
            return .object(result)
        }
        guard let latitude = args.latitude,
              let longitude = args.longitude else {
            // 解析层已钉恰给其一，走到这里即编程错误，
            // 如实回参数错误不猜
            throw DeviceToolError.invalidArguments(
                "地址与坐标要恰给一个"
            )
        }
        var result: [String: JSONValue] = [
            "readAt": .string(DeviceISO8601.format(Date())),
            "mode": .string("reverse"),
            "latitude": .number(latitude),
            "longitude": .number(longitude),
        ]
        for (key, value) in await placemarkFields(
            latitude: latitude, longitude: longitude
        ) {
            result[key] = value
        }
        guard result["address"] != nil
            || result["placeName"] != nil else {
            throw DeviceToolError.failed(
                "这个坐标没查到对应的地名"
            )
        }
        result["humanSummary"] = .string(args.humanSummary)
        return .object(result)
    }
}

/// 授权等待者：只在未决定时用（调用方已过门）；
/// delegate 回调在管理器所在线程（主线程）投递、
/// 不继承 actor 隔离（回调隔离铁律），只 resume
/// 一次就放手
private final class LocationAuthorizationWaiter: NSObject,
    CLLocationManagerDelegate, @unchecked Sendable {
    private var manager: CLLocationManager?
    private var continuation: CheckedContinuation<Void, Never>?
    /// 自持：delegate 是弱引用、等待期间没有别处强
    /// 持有本对象，靠自持活到回调为止（回调里先放）
    private var selfRetain: LocationAuthorizationWaiter?

    static func requestOnce() async {
        let waiter = LocationAuthorizationWaiter()
        await withCheckedContinuation {
            (continuation: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                waiter.begin(continuation: continuation)
            }
        }
    }

    @MainActor
    private func begin(
        continuation: CheckedContinuation<Void, Never>
    ) {
        guard CLLocationManager().authorizationStatus
            == .notDetermined else {
            continuation.resume()
            return
        }
        self.continuation = continuation
        self.selfRetain = self
        let manager = CLLocationManager()
        manager.delegate = self
        self.manager = manager
        manager.requestWhenInUseAuthorization()
    }

    func locationManagerDidChangeAuthorization(
        _ manager: CLLocationManager
    ) {
        guard manager.authorizationStatus != .notDetermined
        else { return }
        let continuation = self.continuation
        self.continuation = nil
        self.manager = nil
        self.selfRetain = nil
        continuation?.resume()
    }
}

/// 一次性定位协调者（与批三协调者同纪律：状态只在
/// 主线程的 delegate 回调与主 actor 任务里触碰，故
/// 显式 @unchecked Sendable；超时/取消都先跳回主
/// actor 再收尾，finish 只认第一次）
private final class LocationFetchCoordinator: NSObject,
    CLLocationManagerDelegate, @unchecked Sendable {
    private var manager: CLLocationManager?
    private var continuation:
        CheckedContinuation<LocationFix, Error>?

    func fetch(
        timeoutSeconds: TimeInterval
    ) async throws -> LocationFix {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                continuation in
                Task { @MainActor in
                    self.continuation = continuation
                    let manager = CLLocationManager()
                    manager.desiredAccuracy =
                        kCLLocationAccuracyHundredMeters
                    manager.delegate = self
                    self.manager = manager
                    manager.requestLocation()
                }
                Task { @MainActor in
                    try? await Task.sleep(
                        for: .seconds(timeoutSeconds)
                    )
                    self.finish {
                        throw DeviceToolError.failed(
                            "定位超时，暂时取不到当前位置"
                        )
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.finish { throw CancellationError() }
            }
        }
    }

    func locationManager(
        _ manager: CLLocationManager,
        didUpdateLocations locations: [CLLocation]
    ) {
        guard let location = locations.last else { return }
        let fix = LocationFix(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            horizontalAccuracy: location.horizontalAccuracy,
            timestamp: location.timestamp
        )
        finish { fix }
    }

    func locationManager(
        _ manager: CLLocationManager,
        didFailWithError error: Error
    ) {
        finish {
            throw DeviceToolError.failed(
                "定位没成功：\(error.localizedDescription)"
            )
        }
    }

    private func finish(
        _ body: () throws -> LocationFix
    ) {
        guard let continuation else { return }
        self.continuation = nil
        self.manager = nil
        continuation.resume(with: Result { try body() })
    }
}
