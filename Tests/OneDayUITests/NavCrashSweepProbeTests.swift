import XCTest
import UIKit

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


/// Requires a separate opt-in for the single supported real-device removal.
final class HodiePluginRemovalChecks: XCTestCase {
    @MainActor
    func testRemoveInstalledHodieFromPhone() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["ONEDAY_CHECK_CONNECTED_HUB"] == "1" && env["HODIE_REMOVE_PHONE_PLUGIN"] == "1")
        #if targetEnvironment(simulator)
        return XCTFail("Removal requires the connected iPhone.")
        #else
        continueAfterFailure = false
        guard UIDevice.current.userInterfaceIdiom == .phone else { return XCTFail("An iPhone is required.") }
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "zh-Hans"]
        app.launch()

        func label(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
        }

        func reveal(_ element: XCUIElement, down: Bool = false, limit: Int = 14) -> Bool {
            let window = app.windows.firstMatch
            for step in 0...limit {
                if element.exists && element.isHittable { return true }
                guard step < limit, app.state == .runningForeground else { break }
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.36, dy: down ? 0.42 : 0.76))
                    .press(forDuration: 0.07, thenDragTo:
                        window.coordinate(withNormalizedOffset: CGVector(dx: 0.36, dy: down ? 0.76 : 0.42)),
                        withVelocity: .slow, thenHoldForDuration: 0.15)
            }
            return false
        }

        let settings = app.buttons["设置"].firstMatch
        if !settings.exists || !settings.isHittable {
            let drawer = app.buttons["drawer.open"].firstMatch
            guard drawer.waitForExistence(timeout: 25), drawer.isHittable else {
                return XCTFail("未进入已连接的聊天页面。")
            }
            drawer.tap()
        }
        guard settings.waitForExistence(timeout: 12), settings.isHittable else {
            return XCTFail("无法进入设置。")
        }
        settings.tap()
        guard app.buttons["关闭设置"].firstMatch.waitForExistence(timeout: 12) else {
            return XCTFail("设置首页未打开。")
        }
        let developer = label("开发者")
        guard reveal(developer) else { return XCTFail("开发者入口不可用。") }
        developer.tap()
        guard app.navigationBars["开发者"].firstMatch.waitForExistence(timeout: 10) else {
            return XCTFail("未打开开发者页。")
        }
        let plugins = label("Hermes 插件")
        guard reveal(plugins) else { return XCTFail("Hermes 插件入口不可用。") }
        plugins.tap()

        let installed = app.buttons["plugins.installed.hodie.0.3.0"].firstMatch
        guard installed.waitForExistence(timeout: 45) else {
            return XCTFail("未能从真实安装列表确认唯一的有天 v0.3.0，已停止。")
        }
        let menu = app.descendants(matching: .any)["plugins.installed.hodie.0.3.0.more"].firstMatch
        guard reveal(menu), menu.label == "插件「有天」的更多操作", menu.isEnabled else {
            return XCTFail("未找到有天 v0.3.0 专属菜单，已停止。")
        }
        menu.tap()
        let remove = app.buttons["卸载插件"].firstMatch
        guard remove.waitForExistence(timeout: 6), remove.isHittable else {
            return XCTFail("未找到有天插件卸载操作。")
        }
        remove.tap()

        let title = app.staticTexts["卸载插件「有天」？"].firstMatch
        guard title.waitForExistence(timeout: 8),
              app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "将移除 Hermes 上的有天插件")).firstMatch.exists,
              app.buttons["取消"].firstMatch.exists else {
            return XCTFail("确认框未明确指向有天插件，未执行卸载。")
        }
        let confirmations = app.buttons.matching(NSPredicate(format: "label == %@", "卸载"))
            .allElementsBoundByIndex.filter { $0.isHittable && $0.isEnabled }
        guard confirmations.count == 1, title.exists else {
            return XCTFail("无法唯一确认有天插件卸载按钮。")
        }
        confirmations[0].tap()
        guard title.waitForNonExistence(timeout: 8) else { return XCTFail("确认框未关闭。") }

        let success = label("已卸载有天插件。")
        let uncertain = label("暂未确认卸载完成，请检查插件状态和 Hermes 服务。")
        let absent = app.buttons["plugins.installed.withoutHodie"].firstMatch
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline, app.state == .runningForeground {
            if uncertain.exists {
                return XCTFail("服务端尚未确认卸载。可能需要重启 Hermes，请先核查。")
            }
            if success.exists && absent.exists && !installed.exists && !menu.exists {
                return
            }
            if !success.exists && !absent.exists && !installed.exists {
                _ = reveal(success, down: true, limit: 1)
            } else {
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        XCTFail("未同时获得卸载成功回执和安装列表缺席证明，不能确认已卸载。")
        #endif
    }
}
