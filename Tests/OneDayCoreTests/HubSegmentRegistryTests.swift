import XCTest
@testable import OneDayCore

/// §434 分格注册表钉测：锚格＝工作/审核/身份（审
/// 核内容是本机审批账真源，假回读旗标已整删，假
/// 动作扫查 2.1），电脑格按通道在位，顺序恒为参
/// 照胶囊序。
final class HubSegmentRegistryTests: XCTestCase {

    private func inputs(
        connected: Bool = true,
        box: Bool = false
    ) -> HubSegmentInputs {
        HubSegmentInputs(
            connected: connected,
            boxConfigured: box
        )
    }

    func testDisconnectedGrowsNothing() {
        XCTAssertEqual(
            HubSegmentRegistry.resolve(.disconnected), []
        )
        XCTAssertEqual(
            HubSegmentRegistry.resolve(
                inputs(connected: false, box: true)
            ),
            []
        )
    }

    func testAnchorsWhenBareConnected() {
        XCTAssertEqual(
            HubSegmentRegistry.resolve(inputs()),
            [.work, .audit, .identity]
        )
    }

    func testComputerGrowsOnBoxConfigured() {
        XCTAssertEqual(
            HubSegmentRegistry.resolve(inputs(box: true)),
            [.work, .audit, .computer, .identity]
        )
    }

    func testDescriptorMetadata() {
        XCTAssertEqual(
            HubSegmentID.allCases.map(\.title),
            ["工作", "审核", "电脑", "身份"]
        )
        XCTAssertEqual(
            HubSegmentID.allCases.map(\.systemImage),
            ["list.bullet", "shield", "display", "touchid"]
        )
    }
}
