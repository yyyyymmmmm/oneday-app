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
/// - 「部署中心」在设置首页，「本地模型」通过设置搜索直达。反馈入口在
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
    /// 路径：设置搜索 → 本地模型。开发者页撤下入口后，搜索仍能直达。
    func testLocalModelsPushNoCrash() {
        let app = launchDemo()
        defer { app.terminate() }
        openSettings(app)
        let search = app.searchFields["搜索设置"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText(LABEL.localModelsRow)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", LABEL.localModelsRow)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), "设置搜索应能直达本地模型")
        row.tap()
        XCTAssertTrue(
            app.navigationBars[LABEL.localModelsRow].waitForExistence(timeout: 10),
            "本地模型页应出现"
        )
        assertAlive(app)
    }

    func testSettingsStartsWithUsageThenPreferences() {
        let app = launchDemo()
        defer { app.terminate() }
        openSettings(app)
        let usage = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Token 用量")).firstMatch
        XCTAssertTrue(usage.waitForExistence(timeout: 8))
        let appearance = app.buttons["外观"].firstMatch
        XCTAssertTrue(appearance.waitForExistence(timeout: 8))
        XCTAssertLessThan(usage.frame.midY, appearance.frame.midY)
        // 小屏上后续分组可能还没加载。已加载的首行都应排在应用偏好之后。
        for title in ["连接器", "记忆", "应用锁", "支持"] {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            if row.exists { XCTAssertGreaterThan(row.frame.midY, appearance.frame.midY, title) }
        }
    }

    func testDeveloperMenuExcludesRetiredShortcuts() {
        let app = launchDemo()
        defer { app.terminate() }
        openDeveloperTools(app)
        XCTAssertTrue(app.buttons["日志"].firstMatch.waitForExistence(timeout: 8))
        let removed = ["连接", "体检", "主会话", "实时桌面", "工作区", "Git", LABEL.localModelsRow]
        // 连接和体检原先带检查结果，系统会将结果拼进按钮标签。
        let shortcuts = app.buttons.matching(NSPredicate(
            format: "label IN %@ OR label BEGINSWITH '连接' OR label BEGINSWITH '体检'", removed
        ))
        let end = app.buttons["委派"].firstMatch
        for _ in 0..<8 where !end.isHittable {
            XCTAssertEqual(shortcuts.count, 0)
            app.swipeUp()
        }
        XCTAssertTrue(end.isHittable)
        // 若旧工作台入口回归，会出现在委派之后。
        app.swipeUp()
        XCTAssertEqual(shortcuts.count, 0)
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
        let row = app.buttons[LABEL.developerRow].firstMatch
        for _ in 0..<9 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable, "开发者行应在场", line: line)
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

/// 真机本地验收。只通过有天的正常登录界面操作，不导出聊天、日历或提醒内容。
final class HodieConnectedPhoneChecks: XCTestCase {
    @MainActor
    private func connectedApp() throws -> XCUIApplication {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONEDAY_CHECK_CONNECTED_HUB"] == "1")
        #if targetEnvironment(simulator)
        throw XCTSkip("需要已连接的 iPhone。")
        #else
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "zh-Hans"]
        app.launch()
        // 非演示启动时只有 .connected 进入 ContentView，交互体验另有独立横幅。
        guard app.buttons["drawer.open"].firstMatch.waitForExistence(timeout: 25),
              app.textViews["composerField"].firstMatch.waitForExistence(timeout: 12),
              !app.staticTexts["体验模式 · 模拟数据不会写入本机"].firstMatch.exists,
              app.state == .runningForeground else {
            throw PhoneCheckError.connectedChatRequired
        }
        return app
        #endif
    }

    private enum PhoneCheckError: Error {
        case connectedChatRequired, blockedByAlert, controlUnavailable, composerNotIdle, newLocalChatNotVerified
    }

    @MainActor
    private func checkNoAlert(_ app: XCUIApplication) throws {
        // 只查询系统是否弹框，不读取提示内容，也不替用户选择允许或拒绝。
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        guard app.state == .runningForeground, !app.alerts.firstMatch.exists,
              !springboard.alerts.firstMatch.exists else { throw PhoneCheckError.blockedByAlert }
    }

    @MainActor
    private func tap(_ control: XCUIElement, in app: XCUIApplication) throws {
        try checkNoAlert(app)
        let actionable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"), object: control)
        guard XCTWaiter.wait(for: [actionable], timeout: 10) == .completed else {
            throw PhoneCheckError.controlUnavailable
        }
        control.tap()
    }

    /// 只点导航入口和返回，绝不点权限按钮、开关、日程或定位试用。
    @MainActor
    func testDevicePermissionsAppearOnceOnPhone() throws {
        let app = try connectedApp()
        let settings = app.buttons["设置"].firstMatch
        if !settings.exists || !settings.isHittable { try tap(app.buttons["drawer.open"].firstMatch, in: app) }
        try tap(settings, in: app)
        guard app.buttons["关闭设置"].firstMatch.waitForExistence(timeout: 12) else {
            return XCTFail("设置首页未打开。")
        }
        let entry = app.buttons["设备权限"].firstMatch
        for _ in 0..<8 {
            if entry.exists && entry.isHittable { break }
            try checkNoAlert(app)
            app.swipeUp()
        }
        try tap(entry, in: app)
        let overview = app.navigationBars["设备与权限"].firstMatch
        guard overview.waitForExistence(timeout: 10) else { return XCTFail("设备权限页未打开。") }
        let tools = ["location", "calendar", "reminders", "appearance"]
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "settings.device."))
        XCTAssertEqual(rows.count, tools.count)
        XCTAssertEqual(app.switches.count, 0, "总览不应再重复列出授权开关。")
        for tool in tools {
            let id = "settings.device." + tool
            let matches = app.buttons.matching(identifier: id)
            guard matches.count == 1 else { return XCTFail("设备入口缺失或重复 \(tool)") }
            let row = matches.firstMatch
            if !row.isHittable {
                try checkNoAlert(app)
                app.swipeUp()
            }
            let status = row.label
            try tap(row, in: app)
            let read = app.switches[id + ".read"].firstMatch
            guard read.waitForExistence(timeout: 8) else { return XCTFail("缺少读取开关 \(tool)") }
            let system = app.buttons[id + ".system"].firstMatch
            XCTAssertEqual(system.exists, tool != "appearance")
            let write = app.switches[id + ".write"].firstMatch
            let readValue = read.value as? String
            let writeValue = write.exists ? write.value as? String : nil
            XCTAssertEqual(write.exists, tool != "location" && readValue == "1")
            try checkNoAlert(app)
            // 等待详情加载完成，防止延迟申请系统访问或自动修改助手权限。
            Thread.sleep(forTimeInterval: 0.6)
            try checkNoAlert(app)
            XCTAssertEqual(read.value as? String, readValue)
            XCTAssertEqual(write.exists ? write.value as? String : nil, writeValue)
            try tap(app.navigationBars.buttons["BackButton"].firstMatch, in: app)
            guard overview.waitForExistence(timeout: 8), row.waitForExistence(timeout: 5) else {
                return XCTFail("未能返回设备权限总览。")
            }
            XCTAssertEqual(row.label, status, "打开详情不应改变权限状态。")
            try checkNoAlert(app)
        }
        XCTAssertEqual(rows.count, tools.count)
    }

    @MainActor
    private func requireIdleChat(_ app: XCUIApplication, draft: String? = nil) throws {
        try checkNoAlert(app)
        let field = app.textViews["composerField"].firstMatch
        let busy = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN %@", [
                "chat.awaitingResponse", "chat.liveActivity", "chat.liveActivityLabel",
                "chat.liveThinkingDisclosure", "chat.resumeQueue", "chat.deliveryReceipt"
            ]
        ))
        let conflicts = app.descendants(matching: .any).matching(NSPredicate(
            format: "label IN %@", [
                "停止生成", "引导当前回复", "排队发送", "正在核对预算", "正在载入这段对话",
                "取消引用", "移除附件", "取消编辑"
            ]
        ))
        guard field.waitForExistence(timeout: 10), field.isHittable, field.isEnabled,
              !busy.firstMatch.exists, !conflicts.firstMatch.exists else {
            throw PhoneCheckError.composerNotIdle
        }
        // Compare the actual value in-process. Long strings in predicates can be
        // truncated by the UI test transport, and must not be printed in logs.
        let value = field.value as? String
        guard app.textViews.matching(identifier: "composerField").count == 1,
              (draft == nil ? (value ?? "").isEmpty : value == draft),
              app.buttons.matching(NSPredicate(format: "label == %@", "发送")).count == (draft == nil ? 0 : 1)
        else {
            throw PhoneCheckError.composerNotIdle
        }
    }

    /// 单独授权后新建一条本地旁聊。绝不选已有聊天、频道、草稿或重试发送。
    @MainActor
    func testRenderHodieListCardOnPhone() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HODIE_CARD_TEST"] == "1")
        let app = try connectedApp()
        try requireIdleChat(app)
        let drawer = app.buttons["drawer.open"].firstMatch
        try tap(drawer, in: app)
        let create = app.buttons["新建会话"].firstMatch
        guard create.waitForExistence(timeout: 10) else { return XCTFail("未找到新建会话。") }
        // 新建会话由 DrawerView 插入未绑定渠道的 ChatThread，重新从本地旁聊行确认它。
        let prefix = "drawer.row.side.local."
        let placeholders = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", prefix, "新会话"
        ))
        let existing = Set(placeholders.allElementsBoundByIndex.map { $0.identifier })
        try tap(create, in: app)
        try requireIdleChat(app)
        try tap(drawer, in: app)
        guard create.waitForExistence(timeout: 10) else { throw PhoneCheckError.newLocalChatNotVerified }
        let candidates = placeholders.allElementsBoundByIndex.filter { !existing.contains($0.identifier) }
        guard candidates.count == 1, let fresh = candidates.first,
              UUID(uuidString: String(fresh.identifier.dropFirst(prefix.count))) != nil else {
            throw PhoneCheckError.newLocalChatNotVerified
        }
        let freshID = fresh.identifier
        try tap(app.buttons[freshID].firstMatch, in: app)
        try requireIdleChat(app)
        let card = app.descendants(matching: .any)["chat.hodieCard.list"].firstMatch
        guard app.staticTexts["发消息…"].firstMatch.waitForExistence(timeout: 6),
              !card.exists else { throw PhoneCheckError.newLocalChatNotVerified }
        let field = app.textViews["composerField"].firstMatch
        try tap(field, in: app)
        try requireIdleChat(app)
        let verifyInventory = ProcessInfo.processInfo.environment["HODIE_VERIFY_READ_TOOLS"] == "1"
        let verifyCards = ProcessInfo.processInfo.environment["HODIE_VERIFY_CARDS"] == "1"
        if ProcessInfo.processInfo.environment["HODIE_VERIFY_FILE_DOWNLOAD"] == "1" {
            try checkFileTransfer(in: app, field: field)
            return
        }
        if ProcessInfo.processInfo.environment["HODIE_NATURAL_SCHEDULE"] == "1" {
            let request = "请把以下安排整理成一张直观的行程表，方便我在这里查看。明天上午九点散步，十点读书，下午两点喝茶。只展示，不写入日历，不建任务，不访问设备或外部服务。"
            field.typeText(request)
            let send = app.buttons["发送"].firstMatch
            guard send.waitForExistence(timeout: 6) else { throw PhoneCheckError.composerNotIdle }
            try requireIdleChat(app, draft: request)
            try tap(send, in: app)
            let schedule = app.descendants(matching: .any)["chat.hodieCard.schedule"].firstMatch
            XCTAssertTrue(schedule.waitForExistence(timeout: 90))
            return
        }
        let prompt = verifyCards ? Self.cardRequest : verifyInventory
            ? "只读核查。请调用 oneday_feed_manage，action=list、limit=1，再调用 oneday_ideas_list 只读现有点子。工具按需加载请用 tool_search。不要输出任何标题、内容或个人信息，不要发布、写入、修改、删除或执行定时任务。不调用终端或外部服务。两者均返回列表只回复 READ-CHECK-OK，其他情况只回复 READ-CHECK-FAILED。"
            : "请调用 oneday_post_card 工具发一张示例清单卡，标题为「有天卡片验收」，列出早餐和散步。不设置任务、不访问设备或外部服务。"
        field.typeText(prompt)
        try finishProbe(prompt, in: app, verifyInventory: verifyInventory, verifyCards: verifyCards)
    }

    /// Only the newly requested artifact in this empty, unbound conversation may be tapped.
    @MainActor private func checkFileTransfer(in app: XCUIApplication, field: XCUIElement) throws {
        let name = "Hodie-\(UUID().uuidString.prefix(8)).html"
        let request = "请在工作区 deliverables 新建 \(name)，内容只含标题“有天下载验证”和文件名的 UTF-8 静态 HTML，无链接、脚本、图片、表单。若重名请停止。调用 oneday_deliver_file 登记该文件，再用 oneday_post_card 将同一份文件的 html_ref 和 file 两张卡按顺序发给我。只做本次文件交付，不读取个人文件，不访问外部服务，不建任务。"
        field.typeText(request)
        let send = app.buttons["发送"].firstMatch
        guard send.waitForExistence(timeout: 6) else { throw PhoneCheckError.composerNotIdle }
        try requireIdleChat(app, draft: request)
        try tap(send, in: app)
        let cards = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + "，"))
        let file = cards.firstMatch
        guard file.waitForExistence(timeout: 150), cards.count == 1 else {
            return XCTFail("Missing uniquely named file. No download attempted.")
        }
        let preview = app.descendants(matching: .any)["chat.hodieCard.html_ref"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        guard file.isHittable, file.label.hasSuffix("下载"), !file.label.contains("已下载") else {
            return XCTFail("File not ready to download.")
        }
        let original = file.frame.size
        try tap(file, in: app)
        let done = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                                    name + "，", "已下载")).firstMatch
        guard done.waitForExistence(timeout: 30) else { return XCTFail("File did not reach downloaded state.") }
        let final = done.frame.size
        print("HODIE_FILE before=\(original) after=\(final)")
        XCTAssertEqual(original.width, final.width, accuracy: 0.5)
        XCTAssertEqual(original.height, final.height, accuracy: 0.5)
    }

    @MainActor private func finishProbe(_ prompt: String, in app: XCUIApplication,
                                        verifyInventory: Bool, verifyCards: Bool) throws {
        let card = app.descendants(matching: .any)["chat.hodieCard.list"].firstMatch
        let send = app.buttons["发送"].firstMatch
        guard send.waitForExistence(timeout: 6) else { throw PhoneCheckError.composerNotIdle }
        try requireIdleChat(app, draft: prompt)
        try tap(send, in: app)

        if verifyCards {
            try verifyLiveCards(app)
            return
        }
        if verifyInventory {
            let result = app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ OR label == %@", "READ-CHECK-OK", "READ-CHECK-FAILED")).firstMatch
            if result.waitForExistence(timeout: 75) {
                XCTAssertEqual(result.label, "READ-CHECK-OK")
            } else {
                XCTFail("Read checks require a matching response and independent server receipts.")
            }
            return
        }
        // 只认渲染组件内部的标题和两行，不接受回显、普通文字、工具回执或代码块。
        assertRenderedListCard(card, in: app)
    }

    private static let cardRequest = """
    有天卡片真机验收。仅用 tool_search、tool_describe 和 oneday_post_card。按下列顺序逐一调用，给每张卡独立 id，标题标注验收。最后一次回复原样放入全部10个返回的独立围栏，每张空一行。只用下列无个人信息的测试内容，不查询外部、不打开链接、不授权、不下单、不做其他操作。1.map 的 places 上海 31.2304,121.4737。2.schedule 的 events 上午九点散步。3.letter 的 subject 问候，body 你好。4.hotel 的 name 春天酒店且有 rooms。5.flight 的 flights 写 XX123 示例航班含起降时间。6.image_pick 的 image_urls 只填 https://example.invalid/test.jpg 测试占位。7.product 的 items 写水杯单价39元。8.product 的 lines 写 product 水杯单价39元 quantity 2，含 total。9.connect 的 data 只填 service 示例、permission_summary 仅读、auth_url https://example.com/authorize 。10.html 的 data 只填 html 字段 <h1>验收结束</h1>。如有失败照常给其余卡。
    """

    @MainActor private func verifyLiveCards(_ app: XCUIApplication) throws {
        let expected: Set<String> = ["map", "schedule", "letter", "hotel", "flight", "image_pick",
            "product", "cart.total", "connect", "html"]
        let prefix = "chat.hodieCard."
        let end = app.descendants(matching: .any)[prefix + "html"].firstMatch
        let stopped = app.buttons["停止生成"].firstMatch
        _ = end.waitForExistence(timeout: 180)
        guard stopped.waitForNonExistence(timeout: 80) else { return XCTFail("回复尚未完成") }
        let surface = app.collectionViews.firstMatch
        guard surface.exists else { return XCTFail("聊天记录未显示") }
        var seen = Set<String>()
        let identifiers = expected.map { prefix + $0 }
        for _ in 0..<12 {
            try checkNoAlert(app)
            let cards = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", identifiers))
            for element in cards.allElementsBoundByIndex {
                let name = String(element.identifier.dropFirst(prefix.count))
                if expected.contains(name) && !element.frame.isEmpty { seen.insert(name) }
            }
            if seen == expected { break }
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.47, dy: 0.26))
                .press(forDuration: 0.08, thenDragTo:
                    window.coordinate(withNormalizedOffset: CGVector(dx: 0.47, dy: 0.72)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        print("HODIE_CARDS rendered=\(seen.sorted())")
        XCTAssertEqual(seen, expected)
    }

    @MainActor
    func testReopenHodieListCardOnPhone() throws {
        guard let raw = ProcessInfo.processInfo.environment["HODIE_LOCAL_LIST_THREAD"],
              let thread = UUID(uuidString: raw) else { throw XCTSkip("Requires a local test thread.") }
        let app = try connectedApp()
        let row = app.buttons["drawer.row.side.local." + thread.uuidString].firstMatch
        if !row.exists || !row.isHittable {
            try tap(app.buttons["drawer.open"].firstMatch, in: app)
        }
        try tap(row, in: app)
        if ProcessInfo.processInfo.environment["HODIE_REOPEN_GROUP"] == "1" {
            try verifyLiveCards(app)
            return
        }
        // The thread may now have more recent lists. Find the specific card by
        // its own heading, even when the table has recycled the original cells.
        let transcript = app.collectionViews.firstMatch
        let card = app.descendants(matching: .any).matching(identifier: "chat.hodieCard.list")
            .containing(NSPredicate(format: "identifier == %@ AND label == %@",
                                    "chat.hodieCard.list.title", "有天卡片验收")).firstMatch
        guard transcript.waitForExistence(timeout: 8) else { return XCTFail("未打开指定旁聊。") }
        for _ in 0..<15 {
            if card.exists { break }
            try checkNoAlert(app)
            transcript.swipeDown()
        }
        guard card.waitForExistence(timeout: 5) else { return XCTFail("指定旁聊中未找到验收清单。") }
        assertRenderedListCard(card, in: app)
    }

    @MainActor
    private func assertRenderedListCard(_ card: XCUIElement, in app: XCUIApplication) {
        guard card.waitForExistence(timeout: 120) else { return XCTFail("未收到原生清单卡。") }
        XCTAssertTrue(app.buttons["停止生成"].firstMatch.waitForNonExistence(timeout: 45))
        let heading = card.staticTexts["chat.hodieCard.list.title"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertEqual(heading.label, "有天卡片验收")
        for (item, other) in [("早餐", "散步"), ("散步", "早餐")] {
            let line = card.staticTexts.matching(NSPredicate(
                format: "label CONTAINS %@ AND NOT (label CONTAINS %@)", item, other
            ))
            XCTAssertEqual(line.count, 1, "清单缺少独立条目 \(item)")
        }
    }
}
