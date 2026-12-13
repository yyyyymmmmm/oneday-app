import OneDayCore
import XCTest

/// 核对顶栏按钮和点击区域的规格。
final class HeaderButtonSpecTests: XCTestCase {
    func testSpecValues() {
        XCTAssertEqual(HeaderButtonSpec.diameter, 44)
        XCTAssertEqual(HeaderButtonSpec.glyphPointSize, 22)
    }

    func testGlyphRatioInCalibratedBand() {
        XCTAssertEqual(HeaderButtonSpec.glyphRatio, 0.5, accuracy: 0.001)
        XCTAssertTrue(
            (0.45...0.55).contains(HeaderButtonSpec.glyphRatio),
            "字形/圆比 \(HeaderButtonSpec.glyphRatio) 出校准带"
        )
    }
}
