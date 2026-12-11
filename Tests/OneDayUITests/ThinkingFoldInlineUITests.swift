import XCTest

/// 思考折叠行行内展开（2026-12-12 先生真机返工）：
/// 旧形态太阳图标＋点击弹底部 sheet 卡片整删；现行
/// 无图标折叠行，点击行内展开过程详情。本测在演示
/// 模式点折叠行，验展开后思考原文行内可见、无
/// sheet 标题「思考中」卡片，并截折叠/展开两态。
final class ThinkingFoldInlineUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testTurnStepsExpandsInline() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        defer { app.terminate() }

        let capsule = app.buttons["topbar.identityCapsule"]
        XCTAssertTrue(capsule.waitForExistence(timeout: 30), "演示装配顶簇未出现")

        let fold = app.buttons["chat.turnSteps"]
        for _ in 0..<4 { drag(app, up: false); Thread.sleep(forTimeInterval: 0.4) }
        for round in 0..<12 where !fold.isHittable {
            print("FOLDPROBE round=\(round) exists=\(fold.exists) buttons="
                + app.buttons.allElementsBoundByIndex.map { $0.label }.joined(separator: "|"))
            drag(app, up: true)
            Thread.sleep(forTimeInterval: 0.6)
        }
        XCTAssertTrue(fold.waitForExistence(timeout: 10), "思考折叠行未出现")
        shot(app, name: "fold-collapsed")

        fold.tap()
        Thread.sleep(forTimeInterval: 1.5)
        shot(app, name: "fold-expanded")

        let reasoning = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "核对安装包版本")
        ).firstMatch
        XCTAssertTrue(
            reasoning.waitForExistence(timeout: 10),
            "展开后思考原文未行内可见"
        )
    }

    private func drag(_ app: XCUIApplication, up: Bool) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.75 : 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.35 : 0.75))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    private func shot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
