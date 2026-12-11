import XCTest

/// 思考折叠行行内展开（2026-12-12 先生真机返工）：
/// 旧形态太阳图标＋点击弹底部 sheet 整删；现行无
/// 图标折叠行，点击行内展开。演示模式发一条触发
/// 直播活动行，点按展开截两态。
final class ThinkingFoldInlineUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testLiveActivityExpandsInline() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        defer { app.terminate() }

        let capsule = app.buttons["topbar.identityCapsule"]
        XCTAssertTrue(capsule.waitForExistence(timeout: 30), "演示装配顶簇未出现")

        let input = app.textViews.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15), "输入框未出现")
        input.tap()
        input.typeText("看看服务器状态")
        let send = app.buttons["发送"].firstMatch
        if send.waitForExistence(timeout: 5), send.isHittable {
            send.tap()
        } else {
            print("FOLDPROBE buttons="
                + app.buttons.allElementsBoundByIndex.map { $0.label }.joined(separator: "|"))
        }

        let fold = app.buttons["chat.liveActivity"]
        let appeared = fold.waitForExistence(timeout: 20)
        print("FOLDPROBE liveActivity exists=\(appeared) label=\(appeared ? fold.label : "-")")
        shot(app, name: "fold-live-collapsed")
        guard appeared else {
            XCTFail("直播活动折叠行未出现")
            return
        }
        if fold.isHittable {
            fold.tap()
            Thread.sleep(forTimeInterval: 1.5)
            shot(app, name: "fold-live-expanded")
        }
    }

    private func shot(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
