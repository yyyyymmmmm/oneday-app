import XCTest

/// §473 件四回归门：资源库页头钉顶——有内容态与空
/// 态的页头钮（会话列表）顶距必须同高。旧病：空态
/// 分支 ODEmptyState 刚性高度直接放进根 VStack，
/// 整栈收缩为内容高被宿主垂直居中，页头被推到屏
/// 高约 39%（用户 2026-11-24 真机截图实证；定因量
/// 测：有内容 y=55、搜索空态 y=156.7，iPhone 17e
/// 模拟器）。修法：空态分支占满内容区（frame
/// maxHeight .infinity），根栈恒全高。
final class LibraryLayoutPinUITests: XCTestCase {
    @MainActor
    func testChatArchiveNameAndActionLayout() {
        continueAfterFailure = false
        let names = ["OneDay-source-1.0.38-373-10ad2916.zip",
                     "58f1a6ec960869e305448b28211105b56f4cc177d1ffe0b7171d57abc1b7e326.zip"]
        for (index, name) in names.enumerated() {
            let app = XCUIApplication()
            app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans", "-appearanceMode", "light", "-chatTheme", "plain"]
            app.launchEnvironment["OD_DEMO_ARCHIVE"] = name
            app.launch()
            let title = app.staticTexts["file.transfer.name"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 15))
            XCTAssertEqual(title.label, name)
            XCTAssertLessThan(title.frame.height, 30)
            let save = app.buttons["file.transfer.save"].firstMatch
            let share = app.buttons["file.transfer.share"].firstMatch
            XCTAssertTrue(save.isHittable && share.isHittable)
            XCTAssertEqual(save.frame.midY, share.frame.midY, accuracy: 1)
            XCTAssertGreaterThanOrEqual(share.frame.height, 44)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = index == 0 ? "Archive" : "ArchiveHash"
            shot.lifetime = .keepAlways
            add(shot)
            app.buttons["关闭"].firstMatch.tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 4))
            app.terminate()
        }
    }


    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testPreviewReturnsToLibraryWithTabBar() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        let library = app.tabBars.firstMatch.buttons.element(boundBy: 4)
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        let files = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library."))
        let image = files.matching(NSPredicate(format: "identifier ENDSWITH[c] %@", ".png")).firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 15))
        image.tap()
        let close = app.buttons["imageViewer.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        XCTAssertFalse(library.isHittable)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 4))
        XCTAssertTrue(waitUntilHittable(library), "预览退场后底栏应回到屏内")
        let window = app.windows.firstMatch
        func swipeFromLeftEdge() {
            window.coordinate(withNormalizedOffset: .init(dx: 0.015, dy: 0.48))
                .press(forDuration: 0.08, thenDragTo: window.coordinate(withNormalizedOffset: .init(dx: 0.85, dy: 0.48)))
        }
        image.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        window.coordinate(withNormalizedOffset: .init(dx: 0.8, dy: 0.48))
            .press(forDuration: 0.08, thenDragTo: window.coordinate(withNormalizedOffset: .init(dx: 0.2, dy: 0.48)))
        XCTAssertTrue(close.isHittable, "图片中间的横滑不退出查看器")
        swipeFromLeftEdge()
        XCTAssertTrue(close.waitForNonExistence(timeout: 4))
        XCTAssertTrue(waitUntilHittable(library))

        let file = files.matching(NSPredicate(format: "identifier ENDSWITH[c] %@", ".md")).firstMatch
        for _ in 0..<3 where !file.isHittable { app.swipeUp() }
        XCTAssertTrue(file.isHittable)
        let title = String(file.identifier.split(separator: "/").last ?? "")
        file.tap()
        let detail = app.navigationBars[title]
        XCTAssertTrue(detail.waitForExistence(timeout: 6))
        swipeFromLeftEdge()
        XCTAssertTrue(detail.waitForNonExistence(timeout: 3))
        XCTAssertTrue(waitUntilHittable(library))
    }

    @MainActor
    func testArchiveOpensSharedFilePageWithSaveAndShare() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans", "-libraryDisplayMode", "list"]
        app.launch()
        let library = app.tabBars.firstMatch.buttons.element(boundBy: 4)
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        let search = app.buttons["library.header.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        let query = app.textFields["搜索文件名"].firstMatch
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.tap()
        query.typeText(".zip")
        let archive = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH[c] %@", "/演示压缩包.zip")).firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 10))
        archive.tap()
        XCTAssertTrue(app.staticTexts["file.transfer.name"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["无法预览"].exists)
        XCTAssertTrue(app.buttons["file.transfer.save"].isEnabled)
        XCTAssertTrue(app.buttons["file.transfer.share"].isEnabled)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "file-transfer-archive"
        shot.lifetime = .keepAlways
        add(shot)

        app.buttons["file.transfer.save"].tap()
        let savePicker = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].buttons["保存"]
        XCTAssertTrue(savePicker.waitForExistence(timeout: 10))

    }

    @MainActor
    func testArchiveFilePageUsesEnglishUI() {
        checkEnglishArchive(largeText: false)
    }

    @MainActor
    func testArchiveActionsStackAtLargeTextInDarkMode() {
        checkEnglishArchive(largeText: true)
    }

    @MainActor
    private func checkEnglishArchive(largeText: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "en",
                               "-AppleLanguages", "(zh-Hans)", "-libraryDisplayMode", "list",
                               "-appearanceMode", largeText ? "dark" : "light"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        }
        app.launch()
        let library = app.tabBars.firstMatch.buttons.element(boundBy: 4)
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()

        let search = app.buttons["library.header.search"]
        XCTAssertTrue(waitUntilHittable(search))
        search.tap()
        let query = app.textFields["Search file names"].firstMatch
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        query.tap()
        query.typeText(".zip")
        let archive = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH[c] %@", "/演示压缩包.zip")).firstMatch
        XCTAssertTrue(archive.waitForExistence(timeout: 10))
        archive.tap()

        XCTAssertTrue(app.staticTexts["Can't preview"].waitForExistence(timeout: 6))
        let size = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'bytes'")).firstMatch
        XCTAssertTrue(size.waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["file.transfer.save"].label, "Save to Files")
        XCTAssertEqual(app.buttons["file.transfer.share"].label, "Share")
        let save = app.buttons["file.transfer.save"]
        let share = app.buttons["file.transfer.share"]
        XCTAssertTrue(save.isHittable && share.isHittable)
        if largeText { XCTAssertLessThan(save.frame.maxY, share.frame.minY) }
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = largeText ? "file-transfer-dark-large" : "file-transfer-light"
        shot.lifetime = .keepAlways
        add(shot)
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        // The search field regains focus on return. Its keyboard covers
        // the tab bar until the user leaves search.
        XCTAssertTrue(query.waitForExistence(timeout: 6))
        XCTAssertEqual(query.value as? String, ".zip")
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(waitUntilHittable(cancel))
        cancel.tap()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitUntilHittable(library))
    }

    private func waitUntilHittable(_ element: XCUIElement) -> Bool {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in element.exists && element.isHittable }, object: nil
        )
        return XCTWaiter.wait(for: [ready], timeout: 6) == .completed
    }

    func testLoadedGridCardsStayWithinTheirColumns() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        let library = app.tabBars.firstMatch.buttons.element(boundBy: 4)
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        XCTAssertFalse(app.buttons["网格视图"].exists)
        XCTAssertFalse(app.buttons["列表视图"].exists)
        let search = app.buttons["library.header.search"].firstMatch
        let menu = app.buttons["library.header.menu"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertTrue(menu.isHittable)
        XCTAssertEqual(search.frame.midY, menu.frame.midY, accuracy: 1)
        XCTAssertEqual(search.frame.maxX, menu.frame.minX, accuracy: 2)
        search.tap()
        let query = app.textFields["搜索文件名"].firstMatch
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(query.waitForNonExistence(timeout: 5))
        selectLibraryMode("以网格显示", in: app)
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.grid.file."))
        XCTAssertTrue(cards.element(boundBy: 1).waitForExistence(timeout: 12))
        let first = cards.element(boundBy: 0)
        let second = cards.element(boundBy: 1)
        let firstPath = String(first.identifier.dropFirst("library.grid.file.".count))
        let secondPath = String(second.identifier.dropFirst("library.grid.file.".count))
        let left = first.frame
        let right = second.frame
        XCTAssertEqual(left.minY, right.minY, accuracy: 1)
        XCTAssertEqual(left.width, right.width, accuracy: 1)
        XCTAssertLessThan(left.maxX, right.minX)
        XCTAssertLessThanOrEqual(right.maxX, app.frame.maxX)

        selectLibraryMode("显示为列表", in: app)
        let firstRow = app.buttons["library.list.file." + firstPath].firstMatch
        let secondRow = app.buttons["library.list.file." + secondPath].firstMatch
        XCTAssertTrue(secondRow.waitForExistence(timeout: 5))
        XCTAssertEqual(firstRow.frame.minX, secondRow.frame.minX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(secondRow.frame.minY, firstRow.frame.maxY - 1)

        selectLibraryMode("以网格显示", in: app)
        let restored = app.buttons["library.grid.file." + secondPath].firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        XCTAssertEqual(restored.frame.minX, right.minX, accuracy: 1)
        XCTAssertEqual(restored.frame.minY, right.minY, accuracy: 1)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "resource-grid"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testFileSelectionSurvivesLayoutSwitch() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        let library = app.tabBars.firstMatch.buttons.element(boundBy: 4)
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        library.tap()
        selectLibraryMode("以网格显示", in: app)
        let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library.grid.file.")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let path = String(card.identifier.dropFirst("library.grid.file.".count))
        app.buttons["资源库菜单"].firstMatch.tap()
        app.buttons["选择"].firstMatch.tap()
        card.tap()
        XCTAssertTrue(card.isSelected)

        selectLibraryMode("显示为列表", in: app)
        let row = app.buttons["library.list.file." + path].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isSelected)
        row.tap()
        XCTAssertFalse(row.isSelected)
    }

    private func selectLibraryMode(_ label: String, in app: XCUIApplication) {
        let menu = app.buttons["资源库菜单"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let choice = app.buttons[label].firstMatch
        if !choice.exists {
            let display = app.buttons["显示"].firstMatch
            XCTAssertTrue(display.waitForExistence(timeout: 3))
            display.tap()
        }
        XCTAssertTrue(choice.waitForExistence(timeout: 3))
        choice.tap()
    }

    func testVisibleChatBubbleHasNativeMenu() throws {
        let app = XCUIApplication()
        // 裸启动改 demo 启动（2026-12-05）：干净机裸启停在
        // 连接面、本页永不出现；演示装配直达已连接态。
        // 演示主聊只有卡片、无聊天气泡正文（探针实证
        // textViews 为空），按本仓既有口径开演示种子
        // 会话取真气泡（与 LongPress440 同路）
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        openSeededThread(in: app)
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        let win = app.frame
        let text = try XCTUnwrap(list.textViews.allElementsBoundByIndex.last { element in
            let frame = element.frame
            return frame.width > 30 && frame.midY > 160 && frame.midY < win.maxY - 170 && element.isHittable
        })
        // 压按 1.5 秒（与 LongPress440 同口径：现行长
        // 按阈值下 1 秒压不出菜单）
        text.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: -5, dy: 0)).press(forDuration: 1.5)
        XCTAssertTrue(app.buttons["复制"].firstMatch.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "chat-menu-bubble"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testTallAssistantBubblePreview() throws {
        let app = XCUIApplication()
        // 裸启动改 demo 启动（2026-12-05）：同上，开演
        // 示种子会话取真气泡；高气泡在种子会话上段，
        // 下滑露面（探针实证首屏最高格仅 95pt、下滑
        // 后 370pt）
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        openSeededThread(in: app)
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        let visible = app.frame.insetBy(dx: 16, dy: 155)
        func tallestRect() -> CGRect? {
            list.cells.allElementsBoundByIndex
                .map { $0.frame.intersection(visible) }
                .max(by: { $0.height < $1.height })
        }
        var rect = tallestRect()
        for _ in 0..<4 where (rect?.height ?? 0) <= 145 {
            list.swipeDown()
            Thread.sleep(forTimeInterval: 0.8)
            rect = tallestRect()
        }
        let tallRect = try XCTUnwrap(rect)
        try XCTSkipUnless(tallRect.height > 145, "需要屏内的多段回复")
        // 高气泡正文文本视图：压按落正文上段（探针实
        // 证压格心打开预览 sheet 无「复制」、压正文
        // 出原生菜单；压按 1.5 秒与 LongPress440 同
        // 口径）
        let tallText = app.textViews.allElementsBoundByIndex
            .filter {
                $0.identifier != "composerField"
                    && $0.isHittable && $0.frame.height > 145
            }
            .max(by: { $0.frame.height < $1.frame.height })
        try XCTSkipUnless(tallText != nil, "需要屏内的多段回复正文")
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "chat-menu-rich-before"
        before.lifetime = .keepAlways
        add(before)
        if let tallText {
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(
                    dx: tallText.frame.minX + 40,
                    dy: tallText.frame.minY + 60
                )).press(forDuration: 1.5)
        }
        let copyAppeared = app.buttons["复制"].firstMatch.waitForExistence(timeout: 4)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "chat-menu-rich-bubble"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(copyAppeared)
    }

    /// 开演示种子会话（与 LongPress440 同口径：抽屉
    /// 里「服务器状态」种子行）——演示主聊只有卡片，
    /// 真聊天气泡在种子会话里
    private func openSeededThread(in app: XCUIApplication) {
        XCTAssertTrue(
            app.collectionViews.firstMatch
                .waitForExistence(timeout: 15),
            "原生面未在场"
        )
        let openButton = app.buttons["drawer.open"]
        XCTAssertTrue(
            openButton.waitForExistence(timeout: 15),
            "抽屉入口未出现"
        )
        if openButton.isHittable { openButton.tap() }
        let rows = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@",
                "drawer.row.side.local."
            )
        )
        var target: XCUIElement?
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, target == nil {
            for row in rows.allElementsBoundByIndex
            where row.label.contains("服务器状态") {
                target = row
                break
            }
            if target == nil {
                Thread.sleep(forTimeInterval: 0.4)
            }
        }
        guard let found = target else {
            XCTFail("抽屉里找不到演示种子会话行")
            return
        }
        let rowID = found.identifier
        var row = app.buttons[rowID]
        var scrolls = 0
        while row.exists, row.frame.minY > 620, scrolls < 10 {
            if app.scrollViews.firstMatch.exists {
                app.scrollViews.firstMatch.swipeUp()
            } else {
                app.swipeUp()
            }
            scrolls += 1
            Thread.sleep(forTimeInterval: 0.4)
            row = app.buttons[rowID]
        }
        row.tap()
        XCTAssertTrue(
            app.buttons["topbar.identityCapsule"]
                .waitForExistence(timeout: 15),
            "点种子行后顶栏胶囊未出现"
        )
        Thread.sleep(forTimeInterval: 1.0)
    }

    func testHeaderPinnedInContentAndEmptyStates() {
        let app = XCUIApplication()
        app.launchArguments = [
            "-odDemoMode", "-AppleLanguages", "(zh-Hans)",
        ]
        app.launch()
        // 底栏改名（2026-12-05）：格标签已改「资料」；
        // 页内大标题仍是「资源库」（生产页标题未改），下方照旧
        let tab = app.tabBars.buttons["资料"]
        XCTAssertTrue(tab.waitForExistence(timeout: 25))
        tab.tap()
        let drawerBtn = app.buttons["会话列表"]
        XCTAssertTrue(drawerBtn.waitForExistence(timeout: 25))
        let contentHeaderY = drawerBtn.frame.minY
        XCTAssertGreaterThan(contentHeaderY, 0)
        // §473 件四②：大标题在位（兄弟页统一口径）
        let pageTitle = app.staticTexts["资源库"]
        XCTAssertTrue(pageTitle.waitForExistence(timeout: 5))
        let contentTitleY = pageTitle.frame.minY
        let contentShot = XCTAttachment(
            screenshot: app.screenshot()
        )
        contentShot.name = "library-content-pinned"
        contentShot.lifetime = .keepAlways
        add(contentShot)

        // 搜索乱词 → 空态（没有匹配的文件）
        let searchBtn = app.buttons["搜索"]
        XCTAssertTrue(searchBtn.waitForExistence(timeout: 10))
        searchBtn.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("zzzzqqqq")
        XCTAssertTrue(
            app.staticTexts["没有匹配的文件"]
                .waitForExistence(timeout: 8),
            "乱词搜索应落空态"
        )
        let emptyHeaderY = app.buttons["会话列表"].frame.minY
        XCTAssertEqual(
            emptyHeaderY, contentHeaderY, accuracy: 1.0,
            "空态页头必须与有内容态同高（钉顶），"
                + "实测 content=\(contentHeaderY) empty=\(emptyHeaderY)"
        )
        XCTAssertEqual(
            pageTitle.frame.minY, contentTitleY, accuracy: 1.0,
            "空态大标题必须与有内容态同高（钉顶），"
                + "实测 content=\(contentTitleY) empty=\(pageTitle.frame.minY)"
        )
        // 空态本体在内容区内（页头之下、屏幕下半之前）
        let title = app.staticTexts["没有匹配的文件"]
        XCTAssertGreaterThan(title.frame.minY, emptyHeaderY + 80)
        XCTAssertLessThan(title.frame.minY, app.frame.height * 0.75)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "library-empty-pinned"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
