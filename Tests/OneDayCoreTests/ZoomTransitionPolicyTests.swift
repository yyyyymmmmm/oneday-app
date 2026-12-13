import OneDayCore
import XCTest

/// 验证来源视图和减弱动态效果对缩放转场的影响。
final class ZoomTransitionPolicyTests: XCTestCase {

    func testZoomWhenSourceAvailableAndMotionAllowed() {
        XCTAssertEqual(
            ZoomTransitionPolicy.decide(
                reduceMotion: false, sourceAvailable: true
            ),
            .zoom
        )
    }

    func testStandardWhenSourceMissing() {
        XCTAssertEqual(
            ZoomTransitionPolicy.decide(
                reduceMotion: false, sourceAvailable: false
            ),
            .standard
        )
    }

    func testStandardWhenReduceMotionEvenWithSource() {
        XCTAssertEqual(
            ZoomTransitionPolicy.decide(
                reduceMotion: true, sourceAvailable: true
            ),
            .standard
        )
    }

    func testStandardWhenReduceMotionAndNoSource() {
        XCTAssertEqual(
            ZoomTransitionPolicy.decide(
                reduceMotion: true, sourceAvailable: false
            ),
            .standard
        )
    }
}
