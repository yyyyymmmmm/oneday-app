import OneDayDesign
import XCTest

/// 分区标题上方和页面末尾共用 sectionOuterSpacing。
final class SectionOuterSpacingTests: XCTestCase {

    func testSectionOuterSpacingMatchesGroupRhythm() {
        XCTAssertEqual(OneDayMetrics.sectionOuterSpacing, 28)
    }

    func testSectionOuterSpacingFlushWithSettingsGroupSpacing() {
        // 2026-12-05 主线裁定：设置页组距已升到 28，
        // 与分区外距齐平（28＝28）为现行口径，组界
        // 由标题与卡面承担；本关系钉改判齐平，生产
        // 令牌不动。一般组距 spacingL（24）仍在外距
        // 之下，层级差保留。
        XCTAssertEqual(
            OneDayMetrics.sectionOuterSpacing,
            OneDayMetrics.settingsSectionSpacing
        )
        XCTAssertGreaterThan(
            OneDayMetrics.sectionOuterSpacing,
            OneDayMetrics.spacingL
        )
    }
}
