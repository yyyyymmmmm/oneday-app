import XCTest
@testable import OneDayCore

/// 本机数据源闸：①名册完整（蓝牙永不入册）
/// ②工具名册与桥 TOOLS 逐字对齐、App 可执行集恰
/// 九个 ③权限桥口径映射（limited 报 granted）④注
/// 册载荷双层开关语义（权限报原态、tools 只列可
/// 用且开关开）⑤目录行状态文案单一映射 ⑥搜索
/// 纯函数。
/// （沿革：275 剔识别/翻译/端上智能/健康/家庭五
/// 源，名册 22→17；2026-12-02 再删其余 14 源，名
/// 册 17→3、工具 35→10、可执行集 34→9。）
final class DeviceSourcesTests: XCTestCase {

    // MARK: - 名册

    func testRosterIntegrity() {
        let roster = DeviceSourceDirectory.roster(locale: Locale(identifier: "zh-Hans"))
        XCTAssertEqual(roster.count, 3)
        XCTAssertEqual(
            roster.map(\.sourceID),
            [.calendar, .reminders, .location],
            "名册序＝目录呈现序（2026-12-02 收敛后只剩日历/提醒/定位三件）"
        )
        XCTAssertEqual(Set(roster.map(\.id)).count, roster.count)
        for entry in roster {
            XCTAssertFalse(entry.name.isEmpty, entry.id)
            XCTAssertFalse(entry.blurb.isEmpty, entry.id)
            XCTAssertFalse(entry.tileSymbol.isEmpty, entry.id)
            XCTAssertFalse(entry.agentNote.isEmpty, entry.id)
            // 0.36.3：一行能力短文案齐备且真是一行
            // （详情页开关副文用；不成段、不带句号尾）
            XCTAssertFalse(entry.capabilityLine.isEmpty, entry.id)
            XCTAssertFalse(entry.capabilityLine.contains("\n"), entry.id)
            XCTAssertLessThanOrEqual(
                entry.capabilityLine.count, 24, entry.id
            )
            XCTAssertFalse(entry.footnote.isEmpty, entry.id)
        }
        for id in DeviceSourceID.allCases {
            XCTAssertEqual(DeviceSourceDirectory.descriptor(id, locale: Locale(identifier: "zh-Hans")).sourceID, id)
        }
    }

    /// 蓝牙已决不做：名册与 rawValue 里永不出现它
    func testBluetoothNeverListed() {
        XCTAssertNil(DeviceSourceID(rawValue: "bluetooth"))
        XCTAssertFalse(
            DeviceSourceDirectory.roster(locale: Locale(identifier: "zh-Hans")).contains {
                $0.name.contains("蓝牙")
            }
        )
    }

    /// 批次分界：现行名册三件（日历/提醒/定位）全
    /// 部已接线（未接线件已连名册一并剔除，不再有
    /// 待权益件）
    func testBatchSplit() {
        XCTAssertTrue(DeviceSourceDirectory.descriptor(.calendar, locale: Locale(identifier: "zh-Hans")).isWired)
        XCTAssertTrue(DeviceSourceDirectory.descriptor(.reminders, locale: Locale(identifier: "zh-Hans")).isWired)
        XCTAssertTrue(DeviceSourceDirectory.descriptor(.location, locale: Locale(identifier: "zh-Hans")).isWired)
    }

    // MARK: - 工具名册

    /// 与 device-bridge TOOLS 表逐字对齐（十件全
    /// 集，2026-12-02 随名册收敛）
    func testToolRegistryMatchesBridge() {
        XCTAssertEqual(
            DeviceToolRegistry.all.map(\.name),
            [
                "device_status", "calendar_list_events",
                "calendar_create_event", "calendar_update_event",
                "reminders_list", "reminders_create",
                "reminders_complete",
                "location_current", "location_search_places",
                "location_geocode",
            ]
        )
        XCTAssertEqual(
            Set(DeviceToolRegistry.all.filter(\.isWrite).map(\.name)),
            [
                "calendar_create_event", "calendar_update_event",
                "reminders_create", "reminders_complete",
            ],
            "写工具恰四件（无 delete）"
        )
        XCTAssertFalse(
            DeviceToolRegistry.all.contains { $0.name.contains("delete") }
        )
    }

    /// App 可执行集：已接线数据源的九个；
    /// device_status 桥本地应答不经手机
    func testAppExecutableSet() {
        XCTAssertEqual(
            Set(DeviceToolRegistry.appExecutable.map(\.name)),
            [
                "calendar_list_events", "calendar_create_event",
                "calendar_update_event", "reminders_list",
                "reminders_create", "reminders_complete",
                "location_current", "location_search_places",
                "location_geocode",
            ]
        )
    }

    // MARK: - 权限映射

    func testPermissionBridgeValues() {
        XCTAssertEqual(DevicePermissionState.granted.bridgeValue, "granted")
        XCTAssertEqual(
            DevicePermissionState.limited.bridgeValue, "granted",
            "limited 子集由系统框架天然收敛，报 granted 放行、scope 另注"
        )
        XCTAssertEqual(DevicePermissionState.denied.bridgeValue, "denied")
        XCTAssertEqual(
            DevicePermissionState.notDetermined.bridgeValue, "notDetermined"
        )
        XCTAssertEqual(DevicePermissionState.writeOnly.bridgeValue, "writeOnly")
        XCTAssertTrue(DevicePermissionState.granted.isUsable)
        XCTAssertTrue(DevicePermissionState.limited.isUsable)
        XCTAssertFalse(DevicePermissionState.writeOnly.isUsable)
        XCTAssertFalse(DevicePermissionState.denied.isUsable)
    }

    // MARK: - 注册载荷

    func testRegistrationAllGrantedAllOn() {
        let payload = DeviceRegistration.payload(
            permissions: [
                .calendar: .granted, .reminders: .granted,
                .location: .granted,
            ],
            agentCallEnabled: [
                .calendar: true, .reminders: true,
                .location: true,
            ]
        )
        XCTAssertEqual(payload.permissions["calendar"], "granted")
        XCTAssertEqual(payload.permissions["reminders"], "granted")
        XCTAssertEqual(
            payload.permissions["location"], "granted",
            "定位是真权限键：报系统原态，桥可据此先行拦权限错误"
        )
        XCTAssertEqual(
            Set(payload.permissions.keys),
            ["calendar", "reminders", "location"],
            "载荷只报现行名册三件（已删 14 源不许再出现）"
        )
        XCTAssertNil(payload.permissions["contactsScope"])
        XCTAssertEqual(
            Set(payload.tools),
            Set(DeviceToolRegistry.appExecutable.map(\.name))
        )
    }

    func testRegistrationSwitchOffDropsToolsOnly() {
        let payload = DeviceRegistration.payload(
            permissions: [.calendar: .granted],
            agentCallEnabled: [.calendar: false]
        )
        XCTAssertEqual(
            payload.permissions["calendar"], "granted",
            "系统权限照实报，开关只影响 tools"
        )
        XCTAssertTrue(
            payload.tools.allSatisfy { !$0.hasPrefix("calendar_") },
            "开关关掉的件，工具不列（桥回 tool_unavailable）"
        )
    }

    func testRegistrationDeniedDropsTools() {
        let payload = DeviceRegistration.payload(
            permissions: [.reminders: .denied],
            agentCallEnabled: [.reminders: true]
        )
        XCTAssertEqual(payload.permissions["reminders"], "denied")
        XCTAssertTrue(payload.tools.allSatisfy { !$0.hasPrefix("reminders_") })
    }

    /// 2026-12-02：contactsScope 注解随通讯录源删除
    /// ——任何源的 limited 都不再产生该键
    func testRegistrationLimitedHasNoScopeAnnotation() {
        let payload = DeviceRegistration.payload(
            permissions: [.calendar: .limited],
            agentCallEnabled: [.calendar: true]
        )
        XCTAssertEqual(payload.permissions["calendar"], "granted")
        XCTAssertNil(payload.permissions["contactsScope"])
        XCTAssertTrue(payload.tools.contains("calendar_list_events"))
    }

    // MARK: - 目录行状态文案

    func testRowStatusLines() {
        let calendar = DeviceSourceDirectory.descriptor(.calendar, locale: Locale(identifier: "zh-Hans"))
        XCTAssertEqual(
            DeviceRowStatus.line(
                descriptor: calendar, permission: .notDetermined,
                agentCallEnabled: false, sessionOnline: true,
                metric: nil
            , locale: Locale(identifier: "zh-Hans")),
            "未授权"
        )
        XCTAssertEqual(
            DeviceRowStatus.line(
                descriptor: calendar, permission: .denied,
                agentCallEnabled: true, sessionOnline: true,
                metric: nil
            , locale: Locale(identifier: "zh-Hans")),
            "被拒"
        )
        XCTAssertEqual(
            DeviceRowStatus.line(
                descriptor: calendar, permission: .granted,
                agentCallEnabled: true, sessionOnline: true,
                metric: "今天 3 个日程"
            , locale: Locale(identifier: "zh-Hans")),
            "已授权 · 可调用 · 今天 3 个日程"
        )
        XCTAssertEqual(
            DeviceRowStatus.line(
                descriptor: calendar, permission: .granted,
                agentCallEnabled: false, sessionOnline: true,
                metric: nil
            , locale: Locale(identifier: "zh-Hans")),
            "已授权 · 调用已关"
        )
        XCTAssertEqual(
            DeviceRowStatus.line(
                descriptor: calendar, permission: .writeOnly,
                agentCallEnabled: true, sessionOnline: true,
                metric: nil
            , locale: Locale(identifier: "zh-Hans")),
            "仅写入权限 · 不能读取"
        )
        XCTAssertEqual(
            DeviceRowStatus.line(
                descriptor: DeviceSourceDirectory.descriptor(.location, locale: Locale(identifier: "zh-Hans")), permission: .granted,
                agentCallEnabled: true, sessionOnline: true,
                metric: nil
            , locale: Locale(identifier: "zh-Hans")),
            "已授权 · 可调用"
        )
    }

    /// 0.36.10（判词 4）：开关开但设备会话离线——不许
    /// 再拼「可调用」，如实降为「会话未连接」；开关关
    /// 时仍以「调用已关」为准（与在线与否无关）
    func testRowStatusLineSessionOffline() {
        let calendar = DeviceSourceDirectory.descriptor(.calendar, locale: Locale(identifier: "zh-Hans"))
        XCTAssertEqual(
            DeviceRowStatus.line(
                descriptor: calendar, permission: .granted,
                agentCallEnabled: true, sessionOnline: false,
                metric: "今天 3 个日程"
            , locale: Locale(identifier: "zh-Hans")),
            "已授权 · 会话未连接 · 今天 3 个日程"
        )
        XCTAssertEqual(
            DeviceRowStatus.line(
                descriptor: calendar, permission: .granted,
                agentCallEnabled: false, sessionOnline: false,
                metric: nil
            , locale: Locale(identifier: "zh-Hans")),
            "已授权 · 调用已关"
        )
        XCTAssertEqual(
            DeviceRowStatus.line(
                descriptor: DeviceSourceDirectory.descriptor(.location, locale: Locale(identifier: "zh-Hans")), permission: .granted,
                agentCallEnabled: true, sessionOnline: false,
                metric: nil
            , locale: Locale(identifier: "zh-Hans")),
            "已授权 · 会话未连接"
        )
    }

    // MARK: - 搜索

    func testSearchFiltered() {
        let lines: [DeviceSourceID: String] = [
            .calendar: "已授权 · 可调用", .reminders: "未授权",
            .location: "被拒",
        ]
        XCTAssertEqual(
            DeviceRowStatus.filtered(statusLines: lines, query: "", locale: Locale(identifier: "zh-Hans")).count, 3
        )
        XCTAssertEqual(
            DeviceRowStatus.filtered(
                statusLines: lines, query: "日历"
            , locale: Locale(identifier: "zh-Hans")).map(\.sourceID),
            [.calendar]
        )
        XCTAssertEqual(
            DeviceRowStatus.filtered(
                statusLines: lines, query: "被拒"
            , locale: Locale(identifier: "zh-Hans")).map(\.sourceID),
            [.location],
            "状态词可搜"
        )
    }

    // MARK: - 无系统权限两件（设备扩容批一）

    /// notApplicable 语义钉：桥口径放行（granted）、
    /// 可用性为真，但呈现专名是「无需系统权限」——
    /// 绝不许与「已授权」混同（不画假的系统权限）
    func testNotApplicablePermissionSemantics() {
        let state = DevicePermissionState.notApplicable
        XCTAssertEqual(state.bridgeValue, "granted")
        XCTAssertTrue(state.isUsable)
        XCTAssertEqual(
            state.label(locale: Locale(identifier: "zh-Hans")),
            "无需系统权限"
        )
        XCTAssertNotEqual(
            state.label(locale: Locale(identifier: "zh-Hans")),
            DevicePermissionState.granted.label(
                locale: Locale(identifier: "zh-Hans")
            )
        )
    }



    /// 同步数据集映射：日历/提醒是数据集，定位不
    /// 是（fromSource 回 nil，不许混进副本通道）
    func testNewSourcesAreNotSyncDatasets() {
        XCTAssertNil(DeviceSyncDataset.fromSource(.location))
        XCTAssertEqual(DeviceSyncDataset.fromSource(.calendar), .calendar)
        XCTAssertEqual(DeviceSyncDataset.fromSource(.reminders), .reminders)
    }


    // MARK: - 动作型三件（设备扩容批二）



    // MARK: - 在场交互两件（设备扩容批三）



    // MARK: - 日常面五件（设备扩容批四）

    func testRegistrationEverydayGating() {
        let locationDenied = DeviceRegistration.payload(
            permissions: [.location: .denied],
            agentCallEnabled: [.location: true]
        )
        XCTAssertEqual(
            locationDenied.permissions["location"], "denied",
            "定位真权限键报原态，不许学无权限件报 granted"
        )
        XCTAssertTrue(locationDenied.tools.allSatisfy {
            !$0.hasPrefix("location_")
        })
        let locationUndecided = DeviceRegistration.payload(
            permissions: [.location: .notDetermined],
            agentCallEnabled: [.location: true]
        )
        XCTAssertEqual(
            locationUndecided.permissions["location"], "notDetermined"
        )
        XCTAssertTrue(locationUndecided.tools.allSatisfy {
            !$0.hasPrefix("location_")
        })
        let locationOn = DeviceRegistration.payload(
            permissions: [.location: .granted],
            agentCallEnabled: [.location: true]
        )
        XCTAssertEqual(
            Set(locationOn.tools),
            [
                "location_current", "location_search_places",
                "location_geocode",
            ]
        )
    }

    /// 定位仅限前台，回退到近期定位时必须披露时间及使用上限。
    func testEverydaySourceCopyHonesty() {
        let location = DeviceSourceDirectory.descriptor(.location, locale: Locale(identifier: "zh-Hans"))
        XCTAssertTrue(location.agentNote.contains("前台"))
        XCTAssertTrue(location.footnote.contains("15 分钟"))
        XCTAssertTrue(location.footnote.contains("注明时间"))
        XCTAssertTrue(location.footnote.contains("后台"))
    }
}
