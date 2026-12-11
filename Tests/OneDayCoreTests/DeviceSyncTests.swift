import XCTest
@testable import OneDayCore

/// 设备数据集名册与权限映射闸。同步副本制已整删
/// （假动作扫查 1.4），本文件只钉仍被真路消费的
/// 名册与权限开关纯映射。
final class DeviceSyncTests: XCTestCase {

    func testDatasetRoster() {
        XCTAssertEqual(
            DeviceSyncDataset.allCases.map(\.rawValue),
            ["calendar", "reminders"],
            "记录型数据集名册（日历/提醒）"
        )
        XCTAssertEqual(
            DeviceSyncDataset.allCases.map { $0.label(locale: Locale(identifier: "zh-Hans")) },
            ["日历", "提醒事项"]
        )
        for dataset in DeviceSyncDataset.allCases {
            XCTAssertEqual(
                DeviceSyncDataset.fromSource(dataset.sourceID), dataset
            )
        }
        // 非数据集源恒 nil（定位不在名册内）
        XCTAssertNil(DeviceSyncDataset.fromSource(.location))
    }

    func testPermissionSwitchIsOnTruthTable() {
        // 开关只认真实权限：可用两档呈开、其余呈关
        XCTAssertTrue(DeviceSyncControl.switchIsOn(.granted))
        XCTAssertTrue(DeviceSyncControl.switchIsOn(.limited))
        XCTAssertFalse(DeviceSyncControl.switchIsOn(.notDetermined))
        XCTAssertFalse(DeviceSyncControl.switchIsOn(.denied))
        XCTAssertFalse(DeviceSyncControl.switchIsOn(.restricted))
        XCTAssertFalse(DeviceSyncControl.switchIsOn(.writeOnly))
    }

    func testAgentCanQueryFollowsPermissionOnly() {
        // 0.36.18：供给判据收敛为权限一源（双因子
        // 判据退役）——授权即可查、权限关即停供
        XCTAssertTrue(DeviceSyncControl.agentCanQuery(
            permission: .granted
        ))
        XCTAssertTrue(DeviceSyncControl.agentCanQuery(
            permission: .limited
        ))
        XCTAssertFalse(DeviceSyncControl.agentCanQuery(
            permission: .denied
        ))
        XCTAssertFalse(DeviceSyncControl.agentCanQuery(
            permission: .notDetermined
        ))
        XCTAssertFalse(DeviceSyncControl.agentCanQuery(
            permission: .writeOnly
        ))
        XCTAssertFalse(DeviceSyncControl.agentCanQuery(
            permission: .restricted
        ))
    }

    func testToggleActionMapping() {
        // 拨开：已授权兜底 alreadyOn；未决定发那一
        // 次请求；已决定不可用去设置（不重走请求）
        XCTAssertEqual(
            DeviceSyncControl.toggleOnAction(for: .granted),
            .alreadyOn
        )
        XCTAssertEqual(
            DeviceSyncControl.toggleOnAction(for: .limited),
            .alreadyOn
        )
        XCTAssertEqual(
            DeviceSyncControl.toggleOnAction(for: .notDetermined),
            .requestPermission
        )
        XCTAssertEqual(
            DeviceSyncControl.toggleOnAction(for: .denied),
            .openSettings
        )
        XCTAssertEqual(
            DeviceSyncControl.toggleOnAction(for: .restricted),
            .openSettings
        )
        XCTAssertEqual(
            DeviceSyncControl.toggleOnAction(for: .writeOnly),
            .openSettings
        )
        // 拨关：恒去设置（App 关不掉系统权限）
        XCTAssertEqual(
            DeviceSyncControl.toggleOffAction(), .openSettings
        )
    }
}
