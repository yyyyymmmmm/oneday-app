import XCTest

/// §486 探针（改前/改后同法同判据）：演示模式下动态/点子
/// 两页静止＋滚动两帧截图留痕＋关键元素帧打印（标题/簇/
/// 字段），供与参照帧逐项量测对位。基线（rel-05113）与
/// 落码后各跑一轮，判据＝报告对位表。两页分开成两个
/// 测试方法，各自独立启动，避免一页失败吞掉另一页证据。
final class FeedIdeasProbeUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testPhysicalFeedRefreshAndOpenTopics() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a configured physical phone")
        #else
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "zh-Hans"]
        app.launch()
        app.open(try XCTUnwrap(URL(string: "oneday://feed")))
        let edit = app.buttons["关注话题"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        app.swipeDown()
        edit.tap()
        XCTAssertTrue(app.staticTexts["关注话题"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.textViews.firstMatch.exists)
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        #endif
    }

    func testFeedFrames() throws {
        var lines: [String] = []
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        defer { app.terminate() }

        let capsule = app.buttons["topbar.identityCapsule"]
        guard capsule.waitForExistence(timeout: 30) else {
            emit(lines + ["VERDICT=PROBE-NOT-UP"])
            XCTFail("演示装配顶簇未出现")
            return
        }
        tapTab(app, index: 1, label: "动态")
        Thread.sleep(forTimeInterval: 2)
        lines.append("FEED_CAPSULE exists=\(app.buttons["topbar.identityCapsule"].exists) frame=\(fmt(app.buttons["topbar.identityCapsule"].frame))")
        lines.append("FEED_SLIDERS exists=\(app.buttons["关注话题"].exists)")
        shot(app, name: "feed-resting")
        app.swipeUp()
        app.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        lines.append("FEED_SCROLLED_CAPSULE exists=\(app.buttons["topbar.identityCapsule"].exists)")
        lines.append("FEED_SCROLLED_SLIDERS exists=\(app.buttons["关注话题"].exists)")
        shot(app, name: "feed-scrolled")
        emit(lines + ["VERDICT=FEED-DONE"])
    }

    func testIdeasFrames() throws {
        var lines: [String] = []
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        defer { app.terminate() }

        let capsule = app.buttons["topbar.identityCapsule"]
        guard capsule.waitForExistence(timeout: 30) else {
            emit(lines + ["VERDICT=PROBE-NOT-UP"])
            XCTFail("演示装配顶簇未出现")
            return
        }
        tapTab(app, index: 2, label: "点子")
        Thread.sleep(forTimeInterval: 2)
        lines.append("IDEAS_CAPSULE exists=\(app.buttons["topbar.identityCapsule"].exists) frame=\(fmt(app.buttons["topbar.identityCapsule"].frame))")
        shot(app, name: "ideas-resting")
        app.swipeUp()
        Thread.sleep(forTimeInterval: 1)
        shot(app, name: "ideas-scrolled")
        emit(lines + ["VERDICT=IDEAS-DONE"])
    }

    func testIdeaAndGoalPagesOpenFromTabs() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        for (index, title) in [(2, "点子"), (3, "目标")] {
            tapTab(app, index: index, label: title)
            XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 12))
            shot(app, name: index == 2 ? "ideas-layout" : "goals-layout")
        }
    }

    @MainActor
    func testEnglishContentTabsShowEnglishPageTitles() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "en", "-AppleLanguages", "(zh-Hans)"]
        app.launch()

        for (index, title) in [(1, "Feed"), (2, "Ideas"), (3, "Goals")] {
            tapTab(app, index: index, label: title)
            XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 12))
            if index == 1 {
                XCTAssertTrue(app.buttons["Followed topics"].firstMatch.exists)
            }
        }
    }

    func testQuickTaskAtAccessibilitySize() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        tapTab(app, index: 3, label: "目标")
        let add = app.buttons["添加待办"].firstMatch
        if !add.waitForExistence(timeout: 3) { app.buttons["创建目标"].firstMatch.tap() }
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let field = app.textFields["待办名称"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let save = app.buttons["保存"]
        XCTAssertFalse(save.isEnabled)
        field.tap()
        field.typeText("Review")
        XCTAssertTrue(save.isEnabled)
        shot(app, name: "goal-quick-add-accessibility")
        app.buttons["取消"].tap()
        XCTAssertFalse(field.exists)
    }

    private func tapTab(_ app: XCUIApplication, index: Int, label: String) {
        let tabBar = app.tabBars.firstMatch
        _ = tabBar.waitForExistence(timeout: 10)
        let byLabel = tabBar.buttons[label]
        if byLabel.exists {
            byLabel.tap()
        } else {
            tabBar.buttons.element(boundBy: index).tap()
        }
    }

    private func shot(_ app: XCUIApplication, name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func fmt(_ r: CGRect) -> String {
        "(\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width))x\(Int(r.height)))"
    }

    private func emit(_ lines: [String]) {
        let text = lines.joined(separator: "\n")
        let attachment = XCTAttachment(string: text)
        attachment.name = "probe-lines"
        attachment.lifetime = .keepAlways
        add(attachment)
        print(text)
    }
}

extension FeedIdeasProbeUITests {
    @MainActor
    func testFeedAboutKeepsArticleAndActionRowInPlace() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-odDemoMode", "-odFeedNavigationFixture", "-appLanguage", "zh-Hans"
        ]
        app.launch()
        tapTab(app, index: 1, label: "动态")

        let firstID = "demo-navigation"
        let first = app.descendants(matching: .any)["feed.post." + firstID].firstMatch
        let firstToggle = app.buttons["feed.about.toggle." + firstID]
        let firstDetails = app.staticTexts["feed.about.details." + firstID]
        XCTAssertTrue(firstToggle.waitForExistence(timeout: 12))
        XCTAssertTrue(first.isHittable)
        let firstBodyFrame = first.frame
        let firstToggleFrame = firstToggle.frame

        firstToggle.tap()
        XCTAssertTrue(firstDetails.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(firstDetails.frame.midY, firstToggle.frame.midY)
        XCTAssertEqual(first.frame.minY, firstBodyFrame.minY, accuracy: 1)
        XCTAssertEqual(first.frame.height, firstBodyFrame.height, accuracy: 1)
        XCTAssertEqual(firstToggle.frame.midY, firstToggleFrame.midY, accuracy: 1)

        let secondID = "demo-about-second"
        let second = app.descendants(matching: .any)["feed.post." + secondID].firstMatch
        let secondToggle = app.buttons["feed.about.toggle." + secondID]
        let secondDetails = app.staticTexts["feed.about.details." + secondID]
        for _ in 0..<3 where !secondToggle.isHittable { app.swipeUp() }
        XCTAssertTrue(secondToggle.isHittable)
        let secondBodyFrame = second.frame
        let secondToggleY = secondToggle.frame.midY

        secondToggle.tap()
        XCTAssertTrue(secondDetails.waitForExistence(timeout: 5))
        XCTAssertEqual(firstToggle.label, "收起关于")
        XCTAssertEqual(second.frame.minY, secondBodyFrame.minY, accuracy: 1)
        XCTAssertEqual(second.frame.height, secondBodyFrame.height, accuracy: 1)
        XCTAssertEqual(secondToggle.frame.midY, secondToggleY, accuracy: 1)

        secondToggle.tap()
        XCTAssertTrue(secondDetails.waitForNonExistence(timeout: 5))
        XCTAssertEqual(second.frame.minY, secondBodyFrame.minY, accuracy: 1)
        XCTAssertEqual(secondToggle.frame.midY, secondToggleY, accuracy: 1)
    }

    func testFeedArticleReturnsWithEdgeSwipe() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-odFeedNavigationFixture", "-appLanguage", "zh-Hans"]
        app.launch()
        tapTab(app, index: 1, label: "动态")
        let post = app.descendants(matching: .any)["feed.post.demo-navigation"].firstMatch
        guard post.waitForExistence(timeout: 15) else { return XCTFail(app.debugDescription) }
        let title = post.label
        XCTAssertFalse((post.value as? String ?? "").isEmpty)
        shot(app, name: "feed-editorial-card")
        post.tap()
        XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(post.isHittable)
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: .init(dx: 0.015, dy: 0.48))
            .press(forDuration: 0.08, thenDragTo: window.coordinate(withNormalizedOffset: .init(dx: 0.85, dy: 0.48)))
        XCTAssertTrue(post.waitForExistence(timeout: 3))
        XCTAssertTrue(post.isHittable)
    }

    func testTaskRowsOpenHermesTaskDetailAndReturnWithEdgeSwipe() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        tapTab(app, index: 3, label: "目标")
        let task = app.staticTexts["给相册照片按月份归档"]
        XCTAssertTrue(task.waitForExistence(timeout: 20))
        task.tap()
        XCTAssertTrue(app.navigationBars["任务详情"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["kanban.task.body"].waitForExistence(timeout: 5))
        app.swipeRight()
        XCTAssertTrue(app.staticTexts["目标"].waitForExistence(timeout: 10))
    }
}
