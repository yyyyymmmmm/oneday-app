import XCTest
@testable import OneDayCore

/// 287 件四口径：看门狗已收回处决权——策略只剩阈
/// 值常数（会话事件重订阅窗口与停止重试），旧 timedOut
/// 判死与 remainingBudget 预算面随旧口径一并作废
/// （定因与新口径全文见 Core ClientRunHangPolicy
/// 文件头）。原软提示到点判定与其两阈值（60/90）
/// 已按用户 2026-12-02 亲令删除（「服务端还在
/// 生成」软提示没有必要），其两组到
/// 点断言与阈值钉测中的对应两行随之改判删除。
final class ClientRunHangPolicyTests: XCTestCase {
    /// 阈值与 会话事件重订阅窗口钉死：重订阅窗口（90）
    /// 是 287 件四定版数，漂移即红；停止重试常数只
    /// 服务用户显式停止路径
    func testThresholdsAndFollowWindowArePinned() {
        XCTAssertEqual(ClientRunHangPolicy.followWindowSeconds, 90)
        XCTAssertEqual(ClientRunHangPolicy.stopRetryCount, 3)
    }
}
