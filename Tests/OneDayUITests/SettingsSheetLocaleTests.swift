import XCTest

/// 同一组导航断言用于普通 UI 回归和已登录真机。只查看列表入口，不打开单条记录。
enum MessageHistoryNavigation {
    static func check(in app: XCUIApplication, requireConnection: Bool = false) {
        let identity = app.buttons["topbar.identityCapsule"].firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["drawer.open"].firstMatch.exists)
        XCTAssertFalse(app.buttons["theme.toggle"].firstMatch.exists)
        let formerBell = app.buttons.matching(NSPredicate(
            format: "label IN %@ OR label BEGINSWITH %@", ["通知", "Notifications"], "通知，"
        ))
        let header = identity.frame
        XCTAssertFalse(formerBell.allElementsBoundByIndex.contains {
            $0.frame.intersects(header.insetBy(dx: -app.frame.width, dy: 0)) && $0.isHittable
        })

        identity.tap()
        let closeHub = app.buttons["hub.close"].firstMatch
        XCTAssertTrue(closeHub.waitForExistence(timeout: 8))
        if requireConnection {
            let status = app.descendants(matching: .any)["hub.connectionStatus"].firstMatch
            let connected = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "已连接", "Connected"),
                object: status
            )
            XCTAssertEqual(XCTWaiter.wait(for: [connected], timeout: 15), .completed)
        }
        let messages = app.buttons["hub.messages"].firstMatch
        XCTAssertTrue(messages.waitForExistence(timeout: 8))
        messages.tap()
        let history = app.navigationBars.matching(NSPredicate(
            format: "identifier IN %@", ["消息记录", "Message records"]
        )).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 8))
        let closeHistory = app.buttons["hub.messages.close"].firstMatch
        XCTAssertTrue(closeHistory.waitForExistence(timeout: 5))
        if requireConnection {
            // Keep the message history open across a full overview refresh.
            XCTAssertFalse(history.waitForNonExistence(timeout: 32))
            XCTAssertTrue(closeHistory.isHittable)
            XCTAssertFalse(app.staticTexts["暂时联系不上"].firstMatch.exists)
        }
        XCTAssertFalse(app.descendants(matching: .any)["notifications.replyMode"].firstMatch.exists)
        closeHistory.tap()
        XCTAssertTrue(history.waitForNonExistence(timeout: 5))
        XCTAssertTrue(closeHub.waitForExistence(timeout: 5))
        closeHub.tap()
        XCTAssertTrue(closeHub.waitForNonExistence(timeout: 5))
        XCTAssertTrue(identity.waitForExistence(timeout: 5))
    }
}

/// 从抽屉呈现页式设置，并验证设置的子页面和操作。
final class SettingsSheetLocaleTests: XCTestCase {
    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isHittable == true"), object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }


    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testAppliedIconSurvivesReopeningPicker() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        tapSettingsRow("外观", app: app)
        let row = app.buttons["appearance.iconRow"]
        for _ in 0..<5 where !row.isHittable { app.swipeUp() }
        row.tap()
        let carousel = app.descendants(matching: .any)["appearance.iconCarousel"].firstMatch
        let apply = app.buttons["appearance.applyIcon"]
        XCTAssertTrue(carousel.waitForExistence(timeout: 6))
        try XCTSkipUnless((carousel.value as? String)?.contains("品牌蓝") == true,
                          "Requires a simulator starting with the primary icon")
        carousel.swipeLeft()
        let expected = try XCTUnwrap(carousel.value as? String)
        XCTAssertFalse(expected.contains("品牌蓝"))
        func confirmChange() {
            apply.tap()
            let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
            if alert.waitForExistence(timeout: 3) { alert.buttons.firstMatch.tap() }
            if app.alerts.firstMatch.exists { app.alerts.firstMatch.buttons.firstMatch.tap() }
            let applied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@ AND enabled == false", "当前图标"), object: apply)
            XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 6), .completed)
        }
        confirmChange()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(carousel.waitForExistence(timeout: 5))
        XCTAssertEqual(carousel.value as? String, expected)
        XCTAssertFalse(apply.isEnabled)
        for _ in 0..<8 where !(carousel.value as? String ?? "").contains("品牌蓝") { carousel.swipeRight() }
        XCTAssertTrue((carousel.value as? String ?? "").contains("品牌蓝"))
        confirmChange()
    }

    private func openAppearance(_ app: XCUIApplication) {
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        tapSettingsRow("外观", app: app)
    }

    func testAppearanceShowsAllFifteenThemes() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        openAppearance(app)
        let groups = [
            ["plain", "messageBlue", "layeredWhite", "mintWhite", "silver"],
            ["linenBlue", "terracotta", "wheat", "olive", "mauve"],
            ["graphite", "midnightIndigo", "pineInk", "burgundy", "ebony"],
        ]
        for (name, ids) in zip(["清爽", "纸本", "浓墨"], groups) {
            app.segmentedControls.buttons[name].tap()
            let options = ids.map { app.buttons["appearance.theme." + $0] }
            for _ in 0..<5 where !options.allSatisfy({ $0.isHittable }) { app.swipeUp() }
            for option in options { XCTAssertTrue(option.isHittable, option.identifier) }
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "appearance-" + ids[0]
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    func testCancelThemePreviewKeepsCustomContrastWarning() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans", "-chatUserBubbleOverride", "10066329", "-chatTextColorOverride", "16777215"]
        openAppearance(app)
        app.buttons["appearance.theme.messageBlue"].tap()
        XCTAssertEqual(app.buttons["appearance.applyTheme"].label, "应用并替换自定义颜色")
        app.buttons["取消预览"].tap()
        XCTAssertFalse(app.buttons["appearance.applyTheme"].exists)
        app.buttons["appearance.customColors"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["appearance.warning.user"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["appearance.reset.用户文字"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "custom-contrast"; shot.lifetime = .keepAlways; add(shot)
    }

    func testAppliedThemeSurvivesRelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        openAppearance(app)
        let selected = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'appearance.theme.' AND selected == true")).firstMatch
        let original = selected.identifier
        let candidate = original == "appearance.theme.messageBlue" ? "appearance.theme.plain" : "appearance.theme.messageBlue"
        app.buttons[candidate].tap()
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "theme-preview"; shot.lifetime = .keepAlways; add(shot)
        app.terminate()
        openAppearance(app)
        XCTAssertTrue(app.buttons[candidate].isSelected)
        XCTAssertFalse(app.buttons["appearance.applyTheme"].exists)
        app.buttons[original].tap()
    }

    func testPageBackgroundPickerChangesWithoutChangingChatTheme() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans", "-chatTheme", "sage"]
        openAppearance(app)
        let picker = app.buttons["appearance.pageBackground"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        let original = try XCTUnwrap(picker.value as? String)
        try XCTSkipIf(original == "自定义", "Preserve the existing custom background")
        let next = original == "浅灰" ? "柔白" : "浅灰"
        picker.tap()
        app.buttons[next].tap()
        XCTAssertEqual(picker.value as? String, next)
        for _ in 0..<4 where !app.buttons["appearance.theme.pineInk"].isHittable { app.swipeDown() }
        XCTAssertTrue(app.buttons["appearance.theme.pineInk"].isSelected)
        picker.tap()
        app.buttons[original].tap()
    }

    @MainActor
    func testMainPagesAfterLiveThemeSwitch() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans", "-appearanceMode", "light", "-pageBackgroundStyle", "theme"]
        openAppearance(app)
        func applyTheme(_ id: String) {
            let group: String
            switch id {
            case "linenBlue", "terracotta", "wheat", "olive", "mauve": group = "纸本"
            case "graphite", "midnightIndigo", "pineInk", "burgundy", "ebony": group = "浓墨"
            default: group = "清爽"
            }
            app.segmentedControls.buttons[group].tap()
            let option = app.buttons["appearance.theme." + id]
            option.tap()
            let apply = app.buttons["appearance.applyTheme"]
            if apply.exists { apply.tap() }
        }
        var samples: [(page: String, actual: Int, expected: Int)] = []
        func capture(_ page: String, expected: Int, at point: CGPoint? = nil) throws {
            let shot = app.screenshot()
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "\(page)-\(String(expected, radix: 16))"
            attachment.lifetime = .keepAlways
            add(attachment)
            let image = try XCTUnwrap(shot.image.cgImage)
            // Sample the library above the file thumbnails and their shadows.
            let location = point ?? CGPoint(x: 0.01, y: page == "资料" ? 0.25 : 0.5)
            let pixel = try XCTUnwrap(image.cropping(to: CGRect(
                x: Int(CGFloat(image.width) * location.x),
                y: Int(CGFloat(image.height) * location.y), width: 1, height: 1
            )))
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let rgb = Int(bytes[0]) << 16 | Int(bytes[1]) << 8 | Int(bytes[2])
            samples.append((page, rgb, expected))
        }
        func point(in element: XCUIElement, x: CGFloat, y: CGFloat) -> CGPoint {
            let row = element.frame
            let window = app.frame
            return CGPoint(x: (row.minX + row.width * x - window.minX) / window.width,
                           y: (row.minY + row.height * y - window.minY) / window.height)
        }
        func visitPages(expected: Int, selection: Int) throws {
            for page in ["对话", "动态", "点子", "目标", "资料"] {
                if page != "对话" {
                    app.buttons[page].firstMatch.tap()
                }
                try capture(page, expected: expected)
            }
            app.tabBars.buttons.element(boundBy: 0).tap()
            app.buttons["drawer.open"].firstMatch.tap()
            try capture("抽屉", expected: expected)
            let selected = app.buttons["主线聊天"].firstMatch
            XCTAssertTrue(selected.waitForExistence(timeout: 5))
            XCTAssertTrue(selected.isSelected)
            try capture("抽屉选中行", expected: selection, at: point(in: selected, x: 0.65, y: 0.5))
            app.buttons["设置"].firstMatch.tap()
            try capture("设置", expected: expected)
            tapSettingsRow("外观", app: app)
        }
        let original = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'appearance.theme.' AND selected == true"
        )).firstMatch.identifier
        for (theme, expected, surface, selection) in [
            ("linenBlue", 0xFBF4EC, 0xE2E4EA, 0xD8DDE9),
            ("olive", 0xF6F5E9, 0xE5E7D5, 0xDFE1CD),
        ] {
            applyTheme(theme)
            try capture("外观", expected: expected)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            try capture("设置-返回", expected: expected)
            let budget = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Token 用量")).firstMatch
            let memory = app.buttons["记忆"].firstMatch
            XCTAssertTrue(budget.waitForExistence(timeout: 5))
            XCTAssertTrue(memory.waitForExistence(timeout: 5))
            try capture("用量总览卡", expected: surface, at: point(in: budget, x: 0.75, y: 0.05))
            try capture("设置分组", expected: surface, at: point(in: memory, x: 0.65, y: 0.5))
            app.buttons["关闭设置"].tap()
            let mainThread = app.buttons["主线聊天"].firstMatch
            if mainThread.isHittable {
                mainThread.tap()
            } else if app.tabBars.buttons.element(boundBy: 0).isHittable {
                app.tabBars.buttons.element(boundBy: 0).tap()
            }
            try visitPages(expected: expected, selection: selection)
        }
        applyTheme(String(original.dropFirst("appearance.theme.".count)))
        for sample in samples {
            XCTAssertEqual(sample.actual, sample.expected, "\(sample.page): \(String(sample.actual, radix: 16))")
        }
    }

    func testSwipeRowReveal() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
        usleep(800_000)
        tapSettingsRow("连接器", app: app)
        usleep(2_500_000)
        let barsBefore = app.navigationBars.allElementsBoundByIndex.map { $0.identifier }
        let cellsBefore = app.cells.count
        print("DIAG_BEFORE bars=\(barsBefore) cells=\(cellsBefore)")
        guard cellsBefore > 0 else { print("DIAG_NO_CELLS"); return }
        let cell = app.cells.element(boundBy: 0)
        let y = cell.frame.midY
        let from = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.maxX - 40, dy: y))
        let to = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: app.frame.maxX - 250, dy: y))
        from.press(forDuration: 0.12, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.4)
        usleep(2_000_000)
        let barsAfter = app.navigationBars.allElementsBoundByIndex.map { $0.identifier }
        print("DIAG_AFTER bars=\(barsAfter) cells=\(app.cells.count)")
    }

    func testSettingsGroupsAndNotificationControls() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
        let root = XCTAttachment(screenshot: app.screenshot())
        root.name = "settings-home"
        root.lifetime = .keepAlways
        add(root)

        // 分组目录后根列表变长、浅滚 4 次够不到
        // 「通知」行（2026-12-05 基线实证），改走
        // 共享的双向搜行
        tapSettingsRow("通知", app: app)
        XCTAssertTrue(app.navigationBars["通知"].waitForExistence(timeout: 8))
        let replyMode = app.descendants(matching: .any)["notifications.replyMode"].firstMatch
        XCTAssertTrue(replyMode.waitForExistence(timeout: 5))
        XCTAssertTrue(replyMode.isHittable)
        XCTAssertGreaterThanOrEqual(app.switches.count, 4)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 8))
        app.buttons["关闭设置"].tap()
    }

    private func installProviderFixture(in app: XCUIApplication) {
        app.launchEnvironment["OD_TEST_OAUTH_PROVIDERS"] = """
        [
          {"id":"openai-codex","name":"OpenAI Codex","connected":true,"account":"demo@example.com"},
          {"id":"xai-oauth","name":"xAI OAuth","connected":false,"flow":"device_code"},
          {"id":"claude-code","name":"Anthropic Claude Code","connected":false,"flow":"pkce"}
        ]
        """
    }

    func testModelPickerFromSettingsAtLargeTextSize() {
        let app = XCUIApplication()
        installProviderFixture(in: app)
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        let models = app.buttons["settings.models"]
        for _ in 0..<9 where !models.isHittable { app.swipeUp() }
        XCTAssertTrue(models.isHittable)
        models.tap()
        XCTAssertTrue(app.navigationBars["模型与服务商"].waitForExistence(timeout: 8))
        let snapshot = XCTAttachment(screenshot: app.screenshot())
        snapshot.name = "模型与服务商-大字号"
        snapshot.lifetime = .keepAlways
        add(snapshot)
        let picker = app.buttons["models.default"]
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        picker.tap()
        XCTAssertTrue(app.navigationBars["默认模型"].waitForExistence(timeout: 8))
    }

    func testProviderSetupFromUnifiedSettings() {
        let app = XCUIApplication()
        installProviderFixture(in: app)
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans",
                               "-appearanceMode", "light", "-pageBackgroundStyle", "white", "-chatTheme", "plain"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        let settings = XCTAttachment(screenshot: app.screenshot())
        settings.name = "设置首页-浅色"
        settings.lifetime = .keepAlways
        add(settings)
        search.tap()
        search.typeText("模型与服务商")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "模型与服务商")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.tap()
        XCTAssertTrue(app.navigationBars["模型与服务商"].waitForExistence(timeout: 8))
        let account = app.buttons["provider.openai-codex"]
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        XCTAssertEqual(account.label, "ChatGPT")
        XCTAssertEqual(app.buttons["provider.xai-oauth"].label, "Grok")
        let identity = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "demo@example.com")).firstMatch
        XCTAssertFalse(identity.exists)
        let overview = XCTAttachment(screenshot: app.screenshot())
        overview.name = "模型与服务商"
        overview.lifetime = .keepAlways
        add(overview)
        account.tap()
        XCTAssertTrue(identity.waitForExistence(timeout: 5))
        let detail = XCTAttachment(screenshot: app.screenshot())
        detail.name = "ChatGPT-账号详情"
        detail.lifetime = .keepAlways
        add(detail)
        app.navigationBars["ChatGPT"].buttons["BackButton"].tap()
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        let addProvider = app.buttons["providers.add"]
        for _ in 0..<4 where !addProvider.isHittable { app.swipeUp() }
        addProvider.tap()
        XCTAssertTrue(app.navigationBars["添加服务商"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields.firstMatch.waitForExistence(timeout: 5))
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.buttons["providers.add"].waitForExistence(timeout: 5))
    }

    func testSettingsUsageSearchAndDeveloperReturn() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        // Q1 摘钮后口径（2026-12-05）：「查看用量」
        // 钮已删，改点顶栏用量面板整卡点透进用量详
        // 情页；详情页现行标题「用量」
        openUsageDetailFromSettingsRoot(app)
        XCTAssertTrue(app.navigationBars["用量"].waitForExistence(timeout: 8))
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        // 2026-12-04：搜索入口改系统 searchable 字段
        // （常驻标题下），不再先点工具栏放大镜
        let field = app.searchFields["搜索设置"].firstMatch.exists
            ? app.searchFields["搜索设置"].firstMatch
            : app.textFields["搜索设置"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("权限")
        XCTAssertTrue(app.buttons.containing(.staticText, identifier: "设备权限").firstMatch.waitForExistence(timeout: 8))
        // 搜索取消钮已退役（现行 searchable 无取消
        // 钮，实跑实证仅键盘键同名）：删查询词回根列
        // 表，后续上滑找行顺带收键盘
        field.tap()
        field.typeText(String(
            repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
        let developer = app.buttons["开发者"].firstMatch
        for _ in 0..<8 where !developer.isHittable { app.swipeUp() }
        developer.tap()
        XCTAssertTrue(app.navigationBars["开发者"].waitForExistence(timeout: 8))
        // 开发者页分组改为默认展开的 Section（撤折叠），
        // 工具集直接可达
        tapSettingsRow("工具集", app: app)
        XCTAssertTrue(app.navigationBars["工具集"].waitForExistence(timeout: 8))
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["开发者"].waitForExistence(timeout: 8))
    }

    func testSettingsOverviewAndUsageLink() {
        let app = XCUIApplication()
        // 裸启动改 demo 启动（2026-12-05）：干净机裸
        // 启停在连接面、抽屉入口永不出现
        app.launchArguments = ["-odDemoMode", "-odDemoUsage", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 8))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "settings-overview"
        shot.lifetime = .keepAlways
        add(shot)
        // Q1 摘钮后口径：点顶栏用量面板整卡点透进
        // 用量详情页（标题「用量」）
        openUsageDetailFromSettingsRoot(app)
        XCTAssertTrue(app.navigationBars["用量"].waitForExistence(timeout: 8))
        let costSegment = app.buttons["usage.metric.cost"].firstMatch
        for _ in 0..<3 where !costSegment.isHittable {
            app.swipeUp()
        }
        do {
            let detail = XCTAttachment(screenshot: app.screenshot())
            detail.name = "usage-detail"
            detail.lifetime = .keepAlways
            add(detail)
            XCTAssertTrue(costSegment.isHittable)
            costSegment.tap()
            XCTAssertTrue(costSegment.isSelected)
            for _ in 0..<5 where !app.buttons["自定义"].firstMatch.isHittable { app.swipeDown() }
            app.buttons["自定义"].firstMatch.tap()
            XCTAssertTrue(app.descendants(matching: .any)["usage.startDate"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(app.descendants(matching: .any)["usage.endDate"].firstMatch.exists)
        }

    }

    func testTokenBudgetAndProfileEntry() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        XCTAssertTrue(app.buttons["drawer.open"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["topbar.voiceCall"].exists)
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        // Q1 摘钮后口径（2026-12-05）：预算入口只在
        // 用量详情页——设置根点顶栏面板整卡点透进详
        // 情页，再点「设置/调整预算」行开编辑器（旧
        // 版在设置根直点编辑行、行已随摘钮迁走）
        openUsageDetailFromSettingsRoot(app)
        XCTAssertTrue(app.navigationBars["用量"].waitForExistence(timeout: 8))
        let edit = app.buttons.matching(NSPredicate(format: "label IN %@", ["设置预算", "调整预算"])).firstMatch
        for _ in 0..<6 where !edit.isHittable { app.swipeUp() }
        edit.tap()
        let field = app.textFields["budget.amount"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6), app.debugDescription)
        field.tap()
        let original = field.value as? String ?? ""
        // 清空须稳：点按落点决定光标位、退格数按原值
        // 长会删不净（实跑实证拼成 1234512345）——
        // 点右缘把光标送到末尾、退格留余量、验空
        if original.allSatisfy(\.isNumber), !original.isEmpty {
            field.coordinate(
                withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)
            ).tap()
            field.typeText(String(
                repeating: XCUIKeyboardKey.delete.rawValue,
                count: original.count + 10))
        }
        field.typeText("12345")
        app.navigationBars["Token 预算"].buttons["保存"].tap()
        XCTAssertTrue(app.navigationBars["Token 预算"].waitForNonExistence(timeout: 5))
        // 保存后仍在用量详情页：入口行已变「调整预算」，
        // 重开编辑器验值已落（旧版经「查看用量」回根
        // 的路径随摘钮作废）
        XCTAssertTrue(app.buttons["调整预算"].firstMatch.waitForExistence(timeout: 6))
        let adjust = app.buttons["调整预算"].firstMatch
        for _ in 0..<6 where !adjust.isHittable { app.swipeUp() }
        adjust.tap()
        app.textFields["budget.amount"].firstMatch.tap()
        XCTAssertEqual(app.textFields["budget.amount"].firstMatch.value as? String, "12345")
        let restore = original.allSatisfy(\.isNumber) && !original.isEmpty ? original : "0"
        app.textFields["budget.amount"].firstMatch.coordinate(
            withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)
        ).tap()
        app.textFields["budget.amount"].firstMatch.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 15) + restore)
        app.navigationBars["Token 预算"].buttons["保存"].tap()
        XCTAssertTrue(app.navigationBars["Token 预算"].waitForNonExistence(timeout: 5))
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 8))
        tapSettingsRow("档案", app: app)
        let identity = app.buttons.containing(.staticText, identifier: "形象与名称").firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 8))
        identity.tap()
        XCTAssertTrue(app.navigationBars["形象与名称"].exists)
    }

    func testSupportAndAboutPages() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        for name in ["支持", "关于"] {
            XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 8))
            tapSettingsRow(name, app: app)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8))
            switch name {
            case "支持":
                let reportProblem = app.buttons.containing(.staticText, identifier: "报告问题").firstMatch
                XCTAssertTrue(reportProblem.isHittable)
                reportProblem.tap()
                XCTAssertTrue(app.navigationBars["意见反馈"].waitForExistence(timeout: 8))
                app.navigationBars.buttons["BackButton"].firstMatch.tap()
                XCTAssertTrue(app.navigationBars["支持"].waitForExistence(timeout: 8))
                let diagnostics = app.buttons.containing(.staticText, identifier: "App 诊断").firstMatch
                XCTAssertTrue(diagnostics.isHittable)
                diagnostics.tap()
                XCTAssertTrue(app.navigationBars["App 诊断"].waitForExistence(timeout: 8))
                XCTAssertTrue(app.staticTexts["support.diagnostics.report"].waitForExistence(timeout: 8))
                XCTAssertTrue(app.buttons["导出诊断"].isEnabled)
                app.navigationBars.buttons["BackButton"].firstMatch.tap()
                XCTAssertTrue(app.navigationBars["支持"].waitForExistence(timeout: 8))
            default:
                let version = app.buttons["about.copyVersion"]
                XCTAssertTrue(version.waitForExistence(timeout: 8))
                let installedVersion = version.value as? String ?? ""
                XCTAssertNotNil(installedVersion.range(
                    of: #"^v\d+\.\d+\.\d+ \(\d+\)$"#, options: .regularExpression
                ))
                version.tap()
                XCTAssertEqual(version.label, "已复制")
                tapSettingsRow("隐私政策", app: app)
                XCTAssertTrue(app.navigationBars["隐私政策"].waitForExistence(timeout: 8))
                app.navigationBars.buttons["BackButton"].firstMatch.tap()
                XCTAssertTrue(app.navigationBars["关于"].waitForExistence(timeout: 8))
            }
            app.navigationBars.buttons["BackButton"].firstMatch.tap()
        }
    }

    /// 设置行定位（双向搜，2026-12-05 口径更新）：
    /// 自子页返回后列表停在原滚动位、目标行可能在
    /// 当前位置上方——旧版只向下翻、上方行永不达
    /// （记忆行基线实证）。先向下搜一轮（原口径），
    /// 无果再向上搜一轮，仍无果直点让断言如实失败
    private func tapSettingsRow(_ name: String, app: XCUIApplication) {
        let list = app.collectionViews.firstMatch
        let row = app.buttons[name].firstMatch
        func attempt() -> Bool {
            guard row.exists, row.isHittable else { return false }
            let y = row.frame.midY
            guard y > app.frame.minY + 174,
                  y < app.frame.maxY - 72 else { return false }
            row.coordinate(
                withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)
            ).tap()
            return true
        }
        // 滑动态势走 app 级（子页无 collectionView 时
        // list.swipeUp 会抛错，实跑实证）；每滑后落定
        // 再判，防滚动中帧漂移误判带外
        for _ in 0..<9 {
            if attempt() { return }
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.4)
        }
        for _ in 0..<18 {
            if attempt() { return }
            app.swipeDown()
            Thread.sleep(forTimeInterval: 0.4)
        }
        if attempt() { return }
        row.tap()
    }

    /// 设置根 → 用量详情页（Q1 摘钮后的唯一路径：
    /// 点顶栏用量面板整卡点透；面板钮的无障碍标签
    /// 由用量表文案组成、含「Token 用量」）
    private func openUsageDetailFromSettingsRoot(_ app: XCUIApplication) {
        let panel = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Token 用量")
        ).firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 8))
        // sheet 升起动画未落定时首点可能被吞：等可命
        // 中再点、未进详情页补点一次
        for _ in 0..<2 {
            let deadline = Date().addingTimeInterval(5)
            while !panel.isHittable, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.25)
            }
            panel.tap()
            if app.navigationBars["用量"]
                .waitForExistence(timeout: 5) {
                return
            }
        }
    }


    func testDevicePermissionsAndServiceConnections() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        tapSettingsRow("连接器", app: app)
        XCTAssertTrue(app.navigationBars["连接器"].waitForExistence(timeout: 6))
        app.buttons["已连接"].firstMatch.tap()
        XCTAssertFalse(app.buttons["日历"].exists)
        app.navigationBars.buttons["BackButton"].firstMatch.tap()
        tapSettingsRow("设备权限", app: app)
        XCTAssertTrue(app.navigationBars["设备与权限"].waitForExistence(timeout: 6))
    }

    func testDeployAndCronFromCompactDeveloperMenu() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        tapSettingsRow("开发者", app: app)
        // 分组目录口径（2026-12-05）：开发者页分组
        // 已改默认展开的 Section、紧凑菜单（「运行」）
        // 前提退役——部署包行直达，不再先点开菜单
        tapSettingsRow("部署包", app: app)
        let scope = app.buttons.containing(.staticText, identifier: "安装范围").firstMatch
        XCTAssertTrue(scope.waitForExistence(timeout: 8))
        scope.tap()
        XCTAssertTrue(app.navigationBars["安装范围"].waitForExistence(timeout: 8))
        app.buttons["完成"].firstMatch.tap()
        let manifest = app.buttons["查看安装清单"].firstMatch
        XCTAssertTrue(manifest.waitForExistence(timeout: 8))
        manifest.tap()
        XCTAssertTrue(app.navigationBars["安装清单"].waitForExistence(timeout: 8))
        // 逐层回退并等落定（转场期点按会被吞，实跑
        // 实证：单点 Back 后目标页 8 秒未呈）——每层
        // 点后等目标标题，未呈重试、最多三轮
        for title in ["部署包", "开发者"] {
            for _ in 0..<3
            where !app.navigationBars[title].exists {
                app.navigationBars.buttons["BackButton"]
                    .firstMatch.tap()
                _ = app.navigationBars[title]
                    .waitForExistence(timeout: 3)
            }
            XCTAssertTrue(
                app.navigationBars[title].exists,
                "回退到「\(title)」页失败")
        }
        // 定时任务行点按重试（转场落定前点按会被吞，
        // 实跑实证单点后 8 秒未呈页）
        for _ in 0..<3
        where !app.navigationBars["定时任务"].exists {
            tapSettingsRow("定时任务", app: app)
            _ = app.navigationBars["定时任务"]
                .waitForExistence(timeout: 4)
        }
        XCTAssertTrue(
            app.navigationBars["定时任务"].exists,
            "定时任务页未呈")
        XCTAssertFalse(app.staticTexts["统计"].exists)
    }

    func testMemoryAndAccountWorkflows() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        for (name, action) in [("频道配对","消息中继"), ("记忆","长期记忆"), ("账号授权","密钥测试")] {
            tapSettingsRow(name, app: app)
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8))
            app.buttons[action].firstMatch.tap()
            if name == "记忆" {
                XCTAssertTrue(app.navigationBars[action].waitForExistence(timeout: 8))
                app.navigationBars.buttons["BackButton"].firstMatch.tap()
            } else if name == "账号授权" {
                XCTAssertTrue(app.secureTextFields.firstMatch.exists)
            } else {
                XCTAssertTrue(app.buttons["生成绑定码"].firstMatch.exists)
            }
            app.navigationBars.buttons["BackButton"].firstMatch.tap()
        }
    }

    func testCancelDisconnectKeepsServerPageInteractive() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        tapSettingsRow("服务器", app: app)
        let disconnect = app.buttons["断开连接"].firstMatch
        for _ in 0..<10 where !disconnect.isHittable { app.swipeUp() }
        for _ in 0..<2 {
            disconnect.tap()
            let title = app.staticTexts["断开连接？"]
            XCTAssertTrue(title.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["断开"].isHittable)
            app.buttons["取消"].tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 5))
            XCTAssertTrue(disconnect.isHittable)
        }
    }

    func testHubMessageHistoryOpensAndReturnsToChat() {
        let app = launchDemo(["-appLanguage", "zh-Hans"])
        MessageHistoryNavigation.check(in: app)
    }

    /// 英文例：复现 A6——英文档下点齿轮，设置 sheet 应升起。
    func testSettingsSheetPresentsInEnglishLocale() {
        let app = launchDemo(["-appLanguage", "en"])
        openSettingsViaDrawerGear(app)
    }

    /// 中文对照例：同一路径中文态应打开（A6 对照组同轮实证：约 1 秒即见关闭钮）。
    func testSettingsSheetPresentsInChineseLocale() {
        let app = launchDemo(["-appLanguage", "zh-Hans"])
        openSettingsViaDrawerGear(app)
    }

    // MARK: - helper（与冒烟门 openSettings 同形：先证抽屉真开再点齿轮）

    private func launchDemo(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"] + extra
        app.launch()
        // 底栏标题随语言本地化（英文档下「对话」格
        // 不以中文标签出现，实跑实证）：以底栏首格
        // 在场判主界面已达，不钉具体语言标题
        XCTAssertTrue(
            app.tabBars.firstMatch.buttons.element(boundBy: 0)
                .waitForExistence(timeout: 25),
            "底栏应在场"
        )
        return app
    }

    private func openSettingsViaDrawerGear(_ app: XCUIApplication) {
        let opener = app.buttons["drawer.open"].firstMatch
        XCTAssertTrue(opener.waitForExistence(timeout: 25))
        opener.tap()

        let gear = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["设置", "Settings"])
        ).firstMatch
        let close = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["关闭设置", "Close Settings"])
        ).firstMatch
        let settingsBar = app.navigationBars.matching(
            NSPredicate(format: "identifier IN %@", ["设置", "Settings"])
        ).firstMatch

        for pass in 0..<2 {
            XCTAssertTrue(waitUntilHittable(gear, timeout: 10))
            gear.tap()
            XCTAssertTrue(waitUntilHittable(close, timeout: 10))
            XCTAssertTrue(settingsBar.exists)
            if app.frame.width < min(500, app.frame.height) {
                XCTAssertGreaterThanOrEqual(settingsBar.frame.width, app.frame.width * 0.96)
            }
            if pass == 0 {
                let screenshot = XCTAttachment(screenshot: app.screenshot())
                screenshot.name = "Settings page"
                screenshot.lifetime = .keepAlways
                add(screenshot)
            }
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 8))
        }
        XCTAssertTrue(waitUntilHittable(gear, timeout: 8))
    }

    /// backlog 204 关闭条件：语言切换器含法语选项且可达可切换。
    /// 当年法语译文进包但切换器无入口被判未交付；本例走真路径
    /// 抽屉→设置→语言→应用语言菜单，断言 Français 在场，
    /// 点选后导航题即时变 Langue（即时生效）。
    func testLanguageSwitcherOffersFrenchAndApplies() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["设置"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 10))
        // 语言行经设置搜索直达（根列表行形态随分组变化，搜索恒定）
        let search = app.searchFields.firstMatch
        if search.waitForExistence(timeout: 5) {
            search.tap()
            search.typeText("语言")
            let hit = app.buttons.matching(
                NSPredicate(format: "label CONTAINS %@", "语言")
            ).firstMatch
            XCTAssertTrue(hit.waitForExistence(timeout: 8))
            hit.tap()
        } else {
            tapSettingsRow("语言", app: app)
        }
        XCTAssertTrue(app.navigationBars["语言"].waitForExistence(timeout: 8))
        let picker = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "应用语言")
        ).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        picker.tap()
        let french = app.buttons["Français"].firstMatch
        XCTAssertTrue(french.waitForExistence(timeout: 8))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "language-switcher-french"
        shot.lifetime = .keepAlways
        add(shot)
        french.tap()
        // 即时生效：根重建后任一法语标志在场（导航题/设置题/选择器值）
        let langue = app.navigationBars["Langue"]
        let reglages = app.navigationBars["Réglages"]
        let pickerFr = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Français")
        ).firstMatch
        let quickStart = app.staticTexts["Démarrage rapide"].firstMatch
        let deadline = Date().addingTimeInterval(10)
        var applied = false
        while Date() < deadline {
            if langue.exists || reglages.exists || pickerFr.exists || quickStart.exists {
                applied = true
                break
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTAssertTrue(applied)
    }
}
