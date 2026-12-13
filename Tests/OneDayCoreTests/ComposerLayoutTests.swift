import OneDayCore
import XCTest

/// 覆盖空白、单行、多行、封顶和键盘切换时的输入卡高度。
final class ComposerLayoutTests: XCTestCase {
    /// 空态：实测 0 也按一行计，胶囊总高＝单行规格 46.37
    func testEmptyCountsAsSingleLine() {
        XCTAssertEqual(
            ComposerLayout.effectiveTextHeight(measured: 0),
            20.37, accuracy: 0.01
        )
        let capsule = ComposerLayout.capsuleHeight(narrowMeasured: 0, fullMeasured: 0)
        XCTAssertEqual(capsule, 46.37, accuracy: 0.001)
        XCTAssertTrue((46...47).contains(capsule), "空态胶囊高 \(capsule) 应在目标带 46–47 内")
        XCTAssertFalse(ComposerLayout.isMultiline(measured: 0))
        XCTAssertFalse(ComposerLayout.shouldScroll(measured: 0))
    }

    /// 单行：胶囊总高 46.37（目标带 46–47），不多行、不内滚
    func testSingleLineSpec() {
        let oneLine = ComposerLayout.textHeight(forLineCount: 1)
        XCTAssertEqual(oneLine, 20.37, accuracy: 0.01)
        let capsule = ComposerLayout.capsuleHeight(narrowMeasured: oneLine, fullMeasured: oneLine)
        XCTAssertEqual(capsule, 46.37, accuracy: 0.001)
        XCTAssertTrue((46...47).contains(capsule))
        XCTAssertFalse(ComposerLayout.isMultiline(measured: oneLine))
        XCTAssertFalse(ComposerLayout.shouldScroll(measured: oneLine))
    }

    /// 多行（0.3.3 上文下钮）：3 行全宽文本高＋文本纵
    /// 向边距 10＋按钮行距 4＋按钮行 30＋行纵向边距 16
    /// ＝61.11＋60＝121.11；判据走窄宽（此处窄＝全宽同
    /// 值代入，形态判定不变）
    func testMultilineGrowsWithLines() {
        let threeLines = ComposerLayout.textHeight(forLineCount: 3)
        XCTAssertEqual(
            ComposerLayout.cappedTextHeight(measured: threeLines),
            61.11, accuracy: 0.01
        )
        XCTAssertEqual(
            ComposerLayout.capsuleHeight(
                narrowMeasured: threeLines, fullMeasured: threeLines
            ),
            121.11, accuracy: 0.01
        )
        XCTAssertTrue(ComposerLayout.isMultiline(measured: threeLines))
        XCTAssertFalse(ComposerLayout.shouldScroll(measured: threeLines))
        // 判据边界：恰 1.5 行（阈值 30.56）不多行，过阈值
        // 即多行；2 行起多行
        XCTAssertFalse(ComposerLayout.isMultiline(
            measured: ComposerLayout.multilineThreshold
        ))
        XCTAssertTrue(ComposerLayout.isMultiline(
            measured: ComposerLayout.multilineThreshold + 0.1
        ))
        XCTAssertTrue(ComposerLayout.isMultiline(
            measured: ComposerLayout.textHeight(forLineCount: 2)
        ))
    }

    /// 上限：7 行实测封顶在 6 行（122.22），多行胶囊
    /// ＝122.22＋60＝182.22，且须内滚；恰在封顶值不内滚
    func testCapAtSixLines() {
        let sevenLines = ComposerLayout.textHeight(forLineCount: 7)
        XCTAssertEqual(
            ComposerLayout.cappedTextHeight(measured: sevenLines),
            122.22, accuracy: 0.01
        )
        XCTAssertEqual(
            ComposerLayout.capsuleHeight(
                narrowMeasured: sevenLines, fullMeasured: sevenLines
            ),
            182.22, accuracy: 0.01
        )
        XCTAssertTrue(ComposerLayout.shouldScroll(measured: sevenLines))
        XCTAssertTrue(ComposerLayout.isMultiline(measured: sevenLines))
        XCTAssertFalse(ComposerLayout.shouldScroll(
            measured: ComposerLayout.maxTextHeight
        ))
        XCTAssertTrue(ComposerLayout.shouldScroll(
            measured: ComposerLayout.maxTextHeight + 0.1
        ))
    }

    /// 宽度双模式（0.3.3）：单行窄宽＝容器−132、多行全
    /// 宽＝容器−56；402 容器 → 270/346
    func testTextWidthModes() {
        XCTAssertEqual(
            ComposerLayout.textWidth(forContainerWidth: 402),
            270, accuracy: 0.001
        )
        XCTAssertEqual(
            ComposerLayout.textWidth(
                forContainerWidth: 402, multiline: true
            ),
            346, accuracy: 0.001
        )
        XCTAssertEqual(ComposerLayout.horizontalChromeMultiline, 56)
        XCTAssertEqual(ComposerLayout.inputBarChrome, 24)
    }

    /// 圆角连续函数（0.3.5，§20.1）：单行高 46.37 →
    /// 半径 23.19（与 Capsule 几何等价）；48 起在 cap
    /// 饱和；全程单调不减；形态边界两侧（单行可达最
    /// 大高 ↔ 多行最小高）的半径差 <1pt——形状跨形
    /// 态无可感知跳变，是「无旧形状盖新几何」的数值
    /// 证据
    func testCornerRadiusIsContinuousAcrossModes() {
        let cap: CGFloat = 24
        XCTAssertEqual(
            ComposerLayout.cornerRadius(
                forCapsuleHeight: 46.37, cap: cap
            ),
            23.19, accuracy: 0.01
        )
        XCTAssertEqual(
            ComposerLayout.cornerRadius(
                forCapsuleHeight: 48, cap: cap
            ),
            24, accuracy: 0.001
        )
        XCTAssertEqual(
            ComposerLayout.cornerRadius(
                forCapsuleHeight: 182.22, cap: cap
            ),
            24, accuracy: 0.001
        )
        XCTAssertEqual(
            ComposerLayout.cornerRadius(
                forCapsuleHeight: 0, cap: cap
            ),
            0, accuracy: 0.001
        )
        var previous: CGFloat = -1
        for h in stride(from: CGFloat(0), through: 200, by: 3.7) {
            let r = ComposerLayout.cornerRadius(
                forCapsuleHeight: h, cap: cap
            )
            XCTAssertGreaterThanOrEqual(r, previous)
            previous = r
        }
        let singleMax = ComposerLayout.capsuleHeight(
            narrowMeasured: ComposerLayout.multilineThreshold,
            fullMeasured: ComposerLayout.multilineThreshold
        )
        let multiMin = ComposerLayout.capsuleHeight(
            narrowMeasured: ComposerLayout.textHeight(forLineCount: 2),
            fullMeasured: ComposerLayout.textHeight(forLineCount: 1)
        )
        let delta = abs(
            ComposerLayout.cornerRadius(
                forCapsuleHeight: singleMax, cap: cap
            ) - ComposerLayout.cornerRadius(
                forCapsuleHeight: multiMin, cap: cap
            )
        )
        XCTAssertLessThan(delta, 1)
    }

    /// 硬上限双钳（七件之7）：内容高钳 6 行、容器高
    /// 钳 maxCapsuleHeight，钳制值偏差 ≤0.5pt——
    /// 超量输入（100 行/万 pt/非有限）钳后与硬上限
    /// 之差钉死在 0.5 内（实测应为 0）。
    func testCapsuleHardCapDualClampWithinHalfPoint() {
        let cap = ComposerLayout.maxCapsuleHeight(for: .large)
        XCTAssertEqual(cap, 182.22, accuracy: 0.01)
        // 内容钳：100 行实测 → 文本高钳在 6 行封顶。
        let hundredLines = ComposerLayout.textHeight(forLineCount: 100)
        let content = ComposerLayout.cappedTextHeight(
            measured: hundredLines, category: .large)
        XCTAssertLessThanOrEqual(
            abs(content - ComposerLayout.maxTextHeight(for: .large)), 0.5)
        // 总高钳：胶囊高与硬上限偏差 ≤0.5pt。
        for measured in [hundredLines, 10_000, CGFloat.infinity] {
            let capsule = ComposerLayout.capsuleHeight(
                narrowMeasured: measured, fullMeasured: measured,
                category: .large)
            XCTAssertLessThanOrEqual(
                abs(capsule - cap), 0.5,
                "measured=\(measured) 胶囊高 \(capsule) 越硬上限 \(cap)")
        }
        // 容器钳：任意容器高钳进 [0, 硬上限]，偏差 ≤0.5。
        for container in [cap + 0.4, cap + 500, 10_000, CGFloat.infinity] {
            let clamped = ComposerLayout.clampedCapsuleHeight(
                container, category: .large)
            XCTAssertLessThanOrEqual(abs(clamped - cap), 0.5)
        }
        XCTAssertEqual(
            ComposerLayout.clampedCapsuleHeight(.nan, category: .large),
            cap, accuracy: 0.5)
        XCTAssertEqual(
            ComposerLayout.clampedCapsuleHeight(-50, category: .large),
            0, accuracy: 0.5)
        // 上限内不误钳：3 行胶囊与容器高原样通过。
        let threeLines = ComposerLayout.textHeight(forLineCount: 3)
        XCTAssertEqual(
            ComposerLayout.capsuleHeight(
                narrowMeasured: threeLines, fullMeasured: threeLines,
                category: .large),
            121.11, accuracy: 0.5)
        XCTAssertEqual(
            ComposerLayout.clampedCapsuleHeight(121.11, category: .large),
            121.11, accuracy: 0.5)
        // 大字档：硬上限随行高放大，钳制仍偏差 ≤0.5。
        let axCap = ComposerLayout.maxCapsuleHeight(
            for: .accessibilityExtraExtraExtraLarge)
        XCTAssertGreaterThan(axCap, cap)
        let axCapsule = ComposerLayout.capsuleHeight(
            narrowMeasured: 10_000, fullMeasured: 10_000,
            category: .accessibilityExtraExtraExtraLarge)
        XCTAssertLessThanOrEqual(abs(axCapsule - axCap), 0.5)
    }
}
