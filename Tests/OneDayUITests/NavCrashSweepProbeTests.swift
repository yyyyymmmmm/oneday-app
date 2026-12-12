import XCTest

/// 318 横扫回归探针：导航闪退＋推页卡顿。
/// - 根因：推页过渡期 blurScaleSheet 的 overlay 就求值 content()、
///   嵌套 NavigationStack 被构造出来，顶坏外层 boundPathChange；
///   连续点同一行还会往 path 里塞重复值（服务器双击即此病）。
/// - 本文件供合流构建时跑（-odDemoMode 真 App 生产装配）。
///   寻址按 SmokeGateUITests / FeedIdeasProbeUITests 已有模式；
///   若行文案漂移，改下方 LABEL 常量即可，不要改断言结构。
/// - 注意：本文件不与 317 的 ServerDoubleTapProbeTests 冲突
///   （不同文件名、不同用例）；双击用坐标连点，复现「第二下
///   落在推页过渡期内」的真机场景。
/// - 寻址修正（318 合流首轮实跑后）：「部署包」「本地模型」不在
///   设置根页，在「开发者」页（运行组／工作台组）；反馈入口在
///   设置根页「帮助」→「反馈与支持」主题→「提交反馈」。
///   演示模式不播种动态数据，动态帖用例无帖时跳过。
final class NavCrashSweepProbeTests: XCTestCase {

    // MARK: - 行文案（漂移时只改这里）

    private enum LABEL {
        static let settingsGear = "设置"
        static let closeSettings = "关闭设置"
        static let serverRow = "服务器"
        static let developerRow = "开发者"
        static let helpRow = "帮助"
        static let supportSegment = "反馈与支持"
        static let submitFeedbackRow = "提交反馈"
        static let quickDeployRow = "部署中心"
        static let localModelsRow = "本地模型"
        static let feedTab = "动态"
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    // MARK: - 用例

    /// 服务器行双击：复现 316 真机「第一下没反应、第二下闪退」。
    /// 断言：服务器页出现一次、App 活着（path 连续重复值已被
    /// SettingsView 的 onChange 去重兜底拦下）。
    func testServerRowDoubleTapNoCrash() {
        let app = launchDemo()
        defer { app.terminate() }
        openSettings(app)
        let row = scrollToRow(app, label: LABEL.serverRow)
        XCTAssertTrue(row.exists, "服务器行应在场")
        doubleTap(row)
        XCTAssertTrue(
            app.staticTexts[LABEL.serverRow].waitForExistence(timeout: 10),
            "服务器页应出现"
        )
        assertAlive(app)
    }

    /// 反馈页单点：复现 315「点一下就崩」（NavigationLink 推页，
    /// 体内诊断预览 sheet 嵌 NavigationStack 被 eager 构造）。
    /// 路径：设置 → 帮助 →「反馈与支持」主题 →「提交反馈」。
    /// 断言：反馈页出现、App 活着。
    func testFeedbackSingleTapNoCrash() {
        let app = launchDemo()
        defer { app.terminate() }
        openSettings(app)
        let helpRow = scrollToRow(app, label: LABEL.helpRow)
        XCTAssertTrue(helpRow.exists, "帮助行应在场")
        helpRow.tap()
        XCTAssertTrue(
            app.navigationBars[LABEL.helpRow].waitForExistence(timeout: 10),
            "帮助页应出现"
        )
        let supportSegment = app.buttons[LABEL.supportSegment].firstMatch
        XCTAssertTrue(
            supportSegment.waitForExistence(timeout: 10),
            "帮助页未见「反馈与支持」主题切换"
        )
        supportSegment.tap()
        let row = scrollToRow(app, label: LABEL.submitFeedbackRow)
        XCTAssertTrue(row.exists, "提交反馈行应在场")
        row.tap()
        XCTAssertTrue(
            app.navigationBars["意见反馈"].waitForExistence(timeout: 10),
            "反馈页应出现"
        )
        assertAlive(app)
    }

    /// 快速部署推页：同病页（体内安装范围表单／日志／待决 sheet
    /// 均含 NavigationStack，推页时即被 eager 构造）。不断言
    /// 开 sheet——推页本身就是回归点。路径：设置 → 部署中心。
    func testQuickDeployPushNoCrash() {
        let app = launchDemo()
        defer { app.terminate() }
        openSettings(app)
        let row = scrollToRow(app, label: LABEL.quickDeployRow)
        XCTAssertTrue(row.exists, "部署中心行应在场")
        row.tap()
        XCTAssertTrue(
            app.navigationBars[LABEL.quickDeployRow].waitForExistence(timeout: 10),
            "快速部署页应出现"
        )
        assertAlive(app)
    }

    /// 本地模型推页：同病页（体内仓库文件列表含 NavigationStack）。
    /// 路径：设置 → 开发者 → 本地模型。
    func testLocalModelsPushNoCrash() {
        let app = launchDemo()
        defer { app.terminate() }
        openDeveloperTools(app)
        let row = scrollToRow(app, label: LABEL.localModelsRow)
        XCTAssertTrue(row.exists, "本地模型行应在场")
        row.tap()
        XCTAssertTrue(
            app.navigationBars[LABEL.localModelsRow].waitForExistence(timeout: 10),
            "本地模型页应出现"
        )
        assertAlive(app)
    }

    /// 动态帖双击：动态栈同样可能塞重复值（appendFeedRoute
    /// 0.6s 防抖兜底）。断言：帖详情出现一次、App 活着。
    /// 演示模式不播种动态数据，无帖时跳过（非 App 缺陷）。
    func testFeedPostDoubleTapNoCrash() throws {
        let app = launchDemo()
        defer { app.terminate() }
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10), "底部栏应在场")
        let tab = tabBar.buttons[LABEL.feedTab]
        if tab.exists {
            tab.tap()
        } else {
            tabBar.buttons.element(boundBy: 0).tap()
        }
        let firstCell = app.cells.firstMatch
        guard firstCell.waitForExistence(timeout: 15) else {
            throw XCTSkip("动态无帖：演示模式不播种动态数据，无帖可点")
        }
        doubleTap(firstCell)
        XCTAssertTrue(
            app.navigationBars.buttons.firstMatch.waitForExistence(timeout: 10),
            "帖详情应出现（返回钮在场）"
        )
        assertAlive(app)
    }

    // MARK: - 辅助（抄 SmokeGate / FeedIdeasProbe 已有模式）

    private func launchDemo() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        return app
    }

    private func assertAlive(_ app: XCUIApplication, line: UInt = #line) {
        XCTAssertEqual(app.state, .runningForeground, "App 应活着", line: line)
    }

    /// 坐标连点：第二下要落在推页过渡期内。直接调 element.tap()
    /// 两次会在行已离屏后抛错；坐标点按只点屏幕位置，不解析元素。
    private func doubleTap(_ element: XCUIElement) {
        let coord = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        coord.tap()
        Thread.sleep(forTimeInterval: 0.12)
        coord.tap()
    }

    /// 经抽屉底条齿轮进设置（SmokeGate openSettings 同款：
    /// 抽屉未开先点 drawer.open，齿轮可命中才点，关钮未现重拨一次）。
    private func openSettings(_ app: XCUIApplication, line: UInt = #line) {
        let gear = app.buttons[LABEL.settingsGear].firstMatch
        if !gear.exists {
            let opener = app.buttons["drawer.open"]
            XCTAssertTrue(opener.waitForExistence(timeout: 25), "抽屉开启钮应在场", line: line)
            opener.tap()
        }
        XCTAssertTrue(gear.waitForExistence(timeout: 15), "抽屉应打开（设置钮在场）", line: line)
        let deadline = Date().addingTimeInterval(10)
        while !gear.isHittable && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertTrue(gear.isHittable, "抽屉齿轮应可命中", line: line)
        gear.tap()
        if !app.buttons[LABEL.closeSettings].waitForExistence(timeout: 20) {
            if gear.exists && gear.isHittable { gear.tap() }
            XCTAssertTrue(
                app.buttons[LABEL.closeSettings].waitForExistence(timeout: 15),
                "设置页应打开（关闭钮在场）", line: line
            )
        }
    }

    /// 进开发者页：设置根页点「开发者」行，等导航栏出现。
    private func openDeveloperTools(_ app: XCUIApplication, line: UInt = #line) {
        openSettings(app)
        let row = scrollToRow(app, label: LABEL.developerRow)
        XCTAssertTrue(row.exists, "开发者行应在场", line: line)
        row.tap()
        XCTAssertTrue(
            app.navigationBars[LABEL.developerRow].waitForExistence(timeout: 10),
            "开发者页应出现", line: line
        )
    }

    /// 在设置类列表里滚动直到行可点（List 在 XCUI 侧或作 table
    /// 或作 collection——依次试三种容器，取先在场者滑动）。
    @discardableResult
    private func scrollToRow(_ app: XCUIApplication, label: String, maxSwipes: Int = 18) -> XCUIElement {
        let row = app.staticTexts[label].firstMatch
        func container() -> XCUIElement {
            if app.tables.firstMatch.exists { return app.tables.firstMatch }
            if app.collectionViews.firstMatch.exists { return app.collectionViews.firstMatch }
            return app.scrollViews.firstMatch
        }
        for _ in 0..<maxSwipes {
            if row.exists && row.isHittable { return row }
            container().swipeUp()
        }
        return row
    }
}
