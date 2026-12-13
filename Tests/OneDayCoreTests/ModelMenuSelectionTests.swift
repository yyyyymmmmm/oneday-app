import OneDayCore
import XCTest

/// 核对模型菜单的唯一选中项。
final class ModelMenuSelectionTests: XCTestCase {

    private let itemIDs = ["deepseek-flash", "deepseek-v4-pro"]

    /// 一组：双模型各选其一，勾恒为所选那行、且总
    /// 数恒一——checkedID 至多返回一个 id 是构造上
    /// 的保证，此处把两向都钉死防判定被改成多选
    func testCheckedIDFollowsEachSingleSelection() {
        XCTAssertEqual(
            ModelMenuSelection.checkedID(
                itemIDs: itemIDs, selected: "deepseek-flash"
            ),
            "deepseek-flash"
        )
        XCTAssertEqual(
            ModelMenuSelection.checkedID(
                itemIDs: itemIDs, selected: "deepseek-v4-pro"
            ),
            "deepseek-v4-pro"
        )
        // 任一选中态下带勾行数恒为 1（不多不少）
        for selected in itemIDs {
            let checked = ModelMenuSelection.checkedID(
                itemIDs: itemIDs, selected: selected
            )
            XCTAssertEqual([checked].compactMap { $0 }.count, 1)
        }
    }

    /// 二组：已下线/未知 id、空串、nil 一律零勾——
    /// 本地存量选中值指向已退役模型时，菜单不许把
    /// 勾错挂到任何一行上
    func testCheckedIDIsNilForUnknownSelection() {
        XCTAssertNil(
            ModelMenuSelection.checkedID(
                itemIDs: itemIDs, selected: "qwen3-30b-retired"
            )
        )
        XCTAssertNil(
            ModelMenuSelection.checkedID(
                itemIDs: itemIDs, selected: ""
            )
        )
        XCTAssertNil(
            ModelMenuSelection.checkedID(
                itemIDs: itemIDs, selected: nil
            )
        )
        XCTAssertNil(
            ModelMenuSelection.checkedID(
                itemIDs: [], selected: "deepseek-flash"
            )
        )
    }

    /// 三组：切换序列 flash→pro→flash，勾逐次随
    /// 动、任一时刻计数恒为 1 且等于当刻选中值
    func testCheckedIDTracksSwitchSequence() {
        let sequence = [
            "deepseek-flash", "deepseek-v4-pro", "deepseek-flash",
        ]
        for selected in sequence {
            let checked = ModelMenuSelection.checkedID(
                itemIDs: itemIDs, selected: selected
            )
            XCTAssertEqual(checked, selected)
            XCTAssertEqual([checked].compactMap { $0 }.count, 1)
        }
    }
}
