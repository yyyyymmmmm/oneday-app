import XCTest
import UIKit

/// §449 探针（改前/改后同法同判据，基线与落码后各跑一轮对账）：
/// ①第 5 条：中枢开页时底栏在场与否——判据＝底栏元素帧
/// （不存在／高为 0／顶边已出窗口底三者居一为「已隐藏」）；
/// §502 改钉（归因见 DESIGN §502）：呈现由 push＋藏栏改
/// fullScreenCover 覆盖层后，底层底栏的 AX 帧恒在场、帧
/// 判据失效——判据增列「不可命中」（被覆盖层遮挡）为等
/// 价隐藏信号，帧三式保留兼容旧形态。另附截图留痕；
/// ②第 4 条旁证：点头像→中枢锚格分段（工作/身份）＋模型
/// 入口全数可命中的耗时，首开与重开各量一次。
/// 本探针在基线（rel-05106）上预期：第 5 条判 FAIL（底栏
/// 在场、与真机截图一致），第 4 条给出改前耗时基线。
final class HubPresentationProbeTests: XCTestCase {
    private func waitUntilHittable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isHittable == true"), object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }


    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testChatHubDismissesByCloseAndRightSwipe() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        let source = app.buttons["topbar.identityCapsule"]
        XCTAssertTrue(source.waitForExistence(timeout: 15))
        for swipe in [false, true] {
            source.tap()
            let close = app.buttons["关闭"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            if swipe {
                let window = app.windows.firstMatch
                let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.48))
                let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.55))
                edge.press(forDuration: 0.1, thenDragTo: end)
            } else {
                close.tap()
            }
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
            XCTAssertTrue(source.isHittable)
        }
    }

    @MainActor
    func testAvatarSettingsOffersCharacterAndPhotosOnly() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        for label in ["topbar.identityCapsule", "编辑头像与名称", "更换虚拟形象"] {
            let button = app.buttons[label].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 12), label)
            button.tap()
        }
        let preset = app.buttons["avatar.tiantian"].firstMatch
        XCTAssertTrue(preset.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["avatar.photos"].firstMatch.isHittable)
        XCTAssertFalse(app.staticTexts["状态动效预览"].exists)
        XCTAssertFalse(app.buttons["待命"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Avatar"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testConnectedPresetSurvivesRelaunch() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OD_AVATAR_PROBE"] == "1")
        let app = XCUIApplication()
        func openEditor() {
            app.buttons["topbar.identityCapsule"].firstMatch.tap()
            app.buttons["编辑头像与名称"].firstMatch.tap()
            app.buttons["更换虚拟形象"].firstMatch.tap()
        }
        app.launch()
        openEditor()
        let tiantian = app.buttons["avatar.tiantian"].firstMatch
        XCTAssertTrue(tiantian.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["avatar.photos"].firstMatch.exists)
        let selected = tiantian.isSelected
        app.terminate()
        app.launch()
        openEditor()
        XCTAssertTrue(tiantian.waitForExistence(timeout: 6))
        XCTAssertEqual(tiantian.isSelected, selected)
    }

    /// 手动真机联调会创建临时旁聊，常规测试套件跳过。
    func testConnectedStreamingReply() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["OD_LIVE_PROBE"] == "1")
        let app = XCUIApplication()
        app.launchArguments = ["-odLiveReplyProbe"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        app.buttons["新建会话"].firstMatch.tap()
        let placeholder = app.staticTexts["发消息…"].firstMatch
        XCTAssertTrue(placeholder.waitForExistence(timeout: 10))
        let frame = placeholder.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        app.typeText("Write a short paragraph about spring. End with SPRING-END. No tools.")
        app.buttons["发送"].firstMatch.tap()
        let reply = app.descendants(matching: .any).matching(NSPredicate(
            format: "(label CONTAINS %@ OR value CONTAINS %@) AND NOT (label CONTAINS %@ OR value CONTAINS %@)",
            "SPRING-END", "SPRING-END", "No tools", "No tools")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 100))
    }

    func testEachTabDisplaysItsOwnContent() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        let tabs = app.tabBars.firstMatch.buttons
        XCTAssertTrue(tabs.element(boundBy: 4).waitForExistence(timeout: 15))
        for pass in 0..<2 {
            for (index, title) in ["动态", "点子", "目标", "资源库"].enumerated() {
                let tab = tabs.element(boundBy: index + 1)
                let start = ContinuousClock.now
                tab.tap()
                XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 12), title)
                if pass == 0 {
                    let image = XCTAttachment(screenshot: app.screenshot())
                    image.name = title
                    image.lifetime = .keepAlways
                    add(image)
                }
                print("TAB_CONTENT_READY", title, start.duration(to: .now))
            }
        }
        tabs.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["drawer.open"].firstMatch.waitForExistence(timeout: 8))
    }

    func testCancelDeleteSideChatFromConfirmation() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        let sideChat = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "drawer.row.side.local."
        )).firstMatch
        XCTAssertTrue(sideChat.waitForExistence(timeout: 8))
        sideChat.press(forDuration: 0.7)
        app.buttons["删除会话"].firstMatch.tap()
        let title = app.staticTexts["删除这个旁聊？"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["删除"].isHittable)
        XCTAssertEqual(title.frame.midX, app.frame.midX, accuracy: 2)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Delete side chat confirmation"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["取消"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        XCTAssertTrue(waitUntilHittable(sideChat, timeout: 5))
    }

    func testRenameDialogSubmitsTextAndRestoresDrawer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        app.buttons["drawer.open"].firstMatch.tap()
        let side = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "drawer.row.side.local."
        )).firstMatch
        XCTAssertTrue(side.waitForExistence(timeout: 8))
        let id = side.identifier
        let row = app.buttons[id]
        row.press(forDuration: 0.7)
        app.buttons["重命名"].firstMatch.tap()
        let field = app.textFields["会话标题"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let original = try XCTUnwrap(field.value as? String)
        field.tap()
        field.typeText("X")
        app.buttons["保存"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("X"))
        row.press(forDuration: 0.7)
        app.buttons["重命名"].firstMatch.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.press(forDuration: 1)
        let selectAll = app.menuItems["全选"]
        if selectAll.exists { selectAll.tap(); field.typeText(original) }
        app.buttons["保存"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    func testOpenExistingSideThreadAndReturn() throws {
        let app = XCUIApplication()
        // 裸启动改 demo 启动（2026-12-05）：干净机裸
        // 启停在连接面、抽屉入口不可点（基线实证首
        // 点即败）；演示装配自带本地旁聊行
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        let menu = app.buttons["drawer.open"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        // 抽屉真开信号＝旁聊组头在场（与 DrawerIA 同
        // 口径），动画落定后再点行
        XCTAssertTrue(app.buttons["旁聊"].firstMatch.waitForExistence(timeout: 10))
        let side = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "drawer.row.side.local.")).firstMatch
        try XCTSkipUnless(side.exists && side.isHittable, "需要一个可见的本地旁聊")
        side.tap()
        let ready = NSPredicate(format: "isHittable == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: menu)], timeout: 12), .completed)
        menu.tap()
        XCTAssertTrue(app.buttons["旁聊"].firstMatch.waitForExistence(timeout: 10))
        let mainRow = app.buttons["主线聊天"].firstMatch
        XCTAssertTrue(mainRow.waitForExistence(timeout: 10))
        mainRow.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: menu)], timeout: 12), .completed)
    }

    func testContentTabHubsReturnToTheirSource() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        let tabs = app.tabBars.firstMatch.buttons
        XCTAssertEqual(tabs.count, 5)
        let chatCapsule = app.buttons["topbar.identityCapsule"].firstMatch
        XCTAssertTrue(chatCapsule.waitForExistence(timeout: 8))
        let chatMenu = app.buttons["drawer.open"].firstMatch
        XCTAssertTrue(chatMenu.waitForExistence(timeout: 8))
        let menuFrame = chatMenu.frame
        let chatShot = XCTAttachment(screenshot: app.screenshot())
        chatShot.name = "shared-header-chat"
        chatShot.lifetime = .keepAlways
        add(chatShot)
        for index in 1..<5 {
            let tab = tabs.element(boundBy: index)
            tab.tap()
            let source = app.buttons["topbar.identityCapsule"].firstMatch
            XCTAssertTrue(source.waitForExistence(timeout: 8))
            XCTAssertEqual(source.frame.midX, app.frame.midX, accuracy: 2)
            XCTAssertEqual(app.buttons["drawer.open"].firstMatch.frame.minY, menuFrame.minY, accuracy: 2)
            XCTAssertTrue(app.buttons["drawer.open"].firstMatch.isHittable)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "shared-header-\(index)"
            shot.lifetime = .keepAlways
            add(shot)
            source.tap()
            let close = app.buttons["hub.close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 8))
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
            XCTAssertTrue(tab.isSelected)
        }
    }

    func testSideSwipeReturnsFromActivityThenHub() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        let identity = app.buttons["topbar.identityCapsule"].firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 15))
        identity.tap()
        let row = app.buttons["hub.activity.row"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let close = app.buttons["hub.activity.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        let window = app.windows.firstMatch
        func rightSwipe(_ y: CGFloat) {
            window.coordinate(withNormalizedOffset: .init(dx: 0.025, dy: y))
                .press(forDuration: 0.1, thenDragTo: window.coordinate(withNormalizedOffset: .init(dx: 0.88, dy: y)))
        }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(row.isHittable)
        row.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 6))
        let grab = window.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: (close.frame.midY - 22) / window.frame.height))
        grab.press(forDuration: 0.1, thenDragTo: window.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.98)))
        XCTAssertTrue(close.waitForNonExistence(timeout: 6))
        XCTAssertTrue(row.isHittable)
        rightSwipe(0.5)
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: identity)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 6), .completed)
    }

    func testHubSegmentsKeepTheSameHeaderAndShowThemedAudit() {
        let app = XCUIApplication()
        for appearance in ["light", "dark"] {
            app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans",
                                   "-AppleLanguages", "(zh-Hans)", "-appearanceMode", appearance]
            app.launch()
            let hub = app.buttons["topbar.identityCapsule"].firstMatch
            XCTAssertTrue(hub.waitForExistence(timeout: 15))
            hub.tap()
            let work = app.buttons["hub.segment.work"]
            let identity = app.buttons["hub.segment.identity"]
            let audit = app.buttons["hub.segment.audit"]
            XCTAssertTrue(waitUntilHittable(identity, timeout: 8))
            let headerY = work.frame.midY
            identity.tap()
            XCTAssertTrue(app.buttons["hub.identityProfile"].waitForExistence(timeout: 8))
            XCTAssertEqual(work.frame.midY, headerY, accuracy: 1)
            audit.tap()
            XCTAssertTrue(app.staticTexts["需要审核"].waitForExistence(timeout: 8))
            XCTAssertTrue(app.staticTexts["批准记录"].exists)
            XCTAssertEqual(work.frame.midY, headerY, accuracy: 1)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "hub-audit-\(appearance)"
            shot.lifetime = .keepAlways
            add(shot)
            app.terminate()
        }
    }

    @MainActor
    func testHubAuditShowsEnglishWithChineseSystemLocale() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "en", "-AppleLanguages", "(zh-Hans)"]
        app.launch()

        let hub = app.buttons["topbar.identityCapsule"].firstMatch
        XCTAssertTrue(waitUntilHittable(hub, timeout: 15))
        hub.tap()
        let identity = app.buttons["hub.segment.identity"]
        XCTAssertTrue(waitUntilHittable(identity, timeout: 8))
        XCTAssertEqual(identity.label, "Identity")

        app.buttons["hub.segment.audit"].tap()
        XCTAssertTrue(app.staticTexts["Review required"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Approval history"].exists)
    }

    @MainActor
    func testModelPickerStartsCompactAndSearchesCollapsedProviders() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "en", "-AppleLanguages", "(en)"]
        app.launch()

        let hub = app.buttons["topbar.identityCapsule"].firstMatch
        XCTAssertTrue(waitUntilHittable(hub, timeout: 15))
        hub.tap()
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Select model")).firstMatch
        XCTAssertTrue(waitUntilHittable(picker, timeout: 8))
        picker.tap()

        let controls = app.descendants(matching: .any)
        let all = controls.matching(NSPredicate(format: "label BEGINSWITH %@", "All models")).firstMatch
        let provider = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Default Provider")).firstMatch
        XCTAssertTrue(waitUntilHittable(all, timeout: 8))
        XCTAssertTrue(controls.matching(NSPredicate(format: "label CONTAINS %@", "Use chat default")).firstMatch.exists)
        XCTAssertFalse(provider.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "conversation-model-compact"
        shot.lifetime = .keepAlways
        add(shot)
        all.tap()
        XCTAssertTrue(waitUntilHittable(provider, timeout: 5))
        all.tap()
        XCTAssertTrue(provider.waitForNonExistence(timeout: 5))

        let search = app.searchFields.firstMatch
        XCTAssertTrue(waitUntilHittable(search, timeout: 5))
        search.tap()
        search.typeText("maverick")
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "llama-4-maverick")).firstMatch
        XCTAssertTrue(waitUntilHittable(result, timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "llama-4-scout")).firstMatch.exists)
    }

    func testIdentityOverviewOpensStructuredDocument() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        app.buttons["topbar.identityCapsule"].firstMatch.tap()
        app.buttons["身份"].firstMatch.tap()
        let profile = app.buttons["hub.identityProfile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "identity-overview"
        shot.lifetime = .keepAlways
        add(shot)
        profile.tap()
        XCTAssertTrue(app.navigationBars["IDENTITY.md"].waitForExistence(timeout: 5))
    }

    func testNewSideChatAndReturnToMain() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        let menu = app.buttons["drawer.open"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        // 抽屉真开信号＝旁聊组头在场（与 DrawerIA 同
        // 口径）；旧版开抽屉后直点行、动画未落定即
        // 点空（基线实证第二程 waiter 超时），改先
        // 等组头与目标行在场再点
        XCTAssertTrue(app.buttons["旁聊"].firstMatch.waitForExistence(timeout: 10))
        let create = app.buttons["新建会话"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        let ready = NSPredicate(format: "isHittable == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: menu)], timeout: 8), .completed)
        menu.tap()
        XCTAssertTrue(app.buttons["旁聊"].firstMatch.waitForExistence(timeout: 10))
        let mainRow = app.buttons["主线聊天"].firstMatch
        XCTAssertTrue(mainRow.waitForExistence(timeout: 10))
        mainRow.tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: menu)], timeout: 8), .completed)
    }

    func testPendingAndDecidedApprovalDetailsOpen() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        app.buttons["topbar.identityCapsule"].firstMatch.tap()
        app.buttons["审核"].firstMatch.tap()
        for id in ["hub.approval.pending", "hub.approval.history"] {
            let row = app.buttons[id].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
            if !row.isHittable { app.swipeUp() }
            row.tap()
            let bar = app.navigationBars["审核详情"]
            XCTAssertTrue(bar.waitForExistence(timeout: 5))
            bar.buttons.firstMatch.tap()
        }
    }

    @MainActor
    func testAttachmentPanelRespectsEnglishWithChineseSystemLocale() {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "en", "-AppleLanguages", "(zh-Hans)"]
        app.launch()

        let attachmentButton = app.buttons["Add attachment"].firstMatch
        XCTAssertTrue(waitUntilHittable(attachmentButton, timeout: 12))
        attachmentButton.tap()

        XCTAssertTrue(app.staticTexts["Library"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["View All"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Add File"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Add Video"].firstMatch.isHittable)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "attachment-panel-en"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor
    func testAttachmentSheetShowsLibraryAndActions() {
        let app = openAttachmentPanel(appearance: "light")
        XCTAssertTrue(app.staticTexts["资源库"].exists)
        XCTAssertTrue(app.buttons["查看全部"].isHittable)
        let camera = app.buttons["attachmentPanel.camera"].firstMatch
        XCTAssertTrue(camera.exists)
        let file = app.buttons["添加文件"].firstMatch
        let video = app.buttons["添加视频"].firstMatch
        XCTAssertTrue(file.isHittable)
        XCTAssertTrue(video.isHittable)
        XCTAssertGreaterThanOrEqual(file.frame.height, 44)
        XCTAssertLessThan(camera.frame.maxY, file.frame.minY)
        XCTAssertLessThan(file.frame.maxY, video.frame.minY)
        XCTAssertEqual(file.frame.width, video.frame.width, accuracy: 2)
        XCTAssertGreaterThan(video.frame.maxY, app.frame.maxY - 100)
        captureAttachmentPanel(name: "Attachment panel light")

        file.tap()
        let cancel = app.buttons.matching(
            NSPredicate(format: "label IN %@", ["取消", "Cancel"])
        ).firstMatch
        XCTAssertTrue(waitUntilHittable(cancel, timeout: 8), app.debugDescription)
        XCTAssertFalse(file.exists)
        cancel.tap()
        let attach = app.buttons["添加附件"].firstMatch
        XCTAssertTrue(waitUntilHittable(attach, timeout: 8))
        attach.tap()
        XCTAssertTrue(waitUntilHittable(file, timeout: 8))
    }

    @MainActor
    func testAttachmentPanelPhotoSelection() throws {
        let app = openAttachmentPanel(appearance: "light", theme: "terracotta")
        let photo = app.buttons.matching(identifier: "attachmentPanel.photo").firstMatch
        let grantAccess = app.buttons["显示最近照片"]
        if grantAccess.exists {
            grantAccess.tap()
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let allow = springboard.alerts.buttons.matching(NSPredicate(
                format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR label CONTAINS[c] %@",
                "完全访问", "所有照片", "Full Access"
            )).firstMatch
            XCTAssertTrue(allow.waitForExistence(timeout: 8), springboard.debugDescription)
            allow.tap()
        }
        guard photo.waitForExistence(timeout: 6) else {
            throw XCTSkip("需要在模拟器相册中导入测试图片")
        }
        XCTAssertTrue(app.staticTexts["资源库"].exists)
        XCTAssertFalse(grantAccess.exists)
        let confirmation = app.buttons["添加 1 个附件"].firstMatch
        XCTAssertFalse(confirmation.exists)
        photo.tap()
        XCTAssertTrue(waitUntilHittable(confirmation, timeout: 5))
        XCTAssertGreaterThan(confirmation.frame.minY, app.buttons["添加视频"].frame.maxY)
        captureAttachmentPanel(name: "Attachment panel selected")
        photo.tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        photo.tap()
        XCTAssertTrue(waitUntilHittable(confirmation, timeout: 5))
        confirmation.tap()
        XCTAssertTrue(app.staticTexts["资源库"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testAttachmentPanelDarkMode() {
        let app = openAttachmentPanel(appearance: "dark", theme: "burgundy")
        XCTAssertTrue(app.buttons["添加文件"].firstMatch.isHittable)
        captureAttachmentPanel(name: "Attachment panel dark")
    }

    @MainActor
    func testAttachmentPanelAccessibilitySizeInLandscape() {
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = openAttachmentPanel(
            appearance: "light", contentSize: "UICTContentSizeCategoryAccessibilityXXXL",
            orientation: .landscapeRight
        )
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        let scroll = app.scrollViews["attachmentPanel.scroll"].firstMatch
        guard scroll.waitForExistence(timeout: 5) else {
            captureAttachmentPanel(name: "Attachment panel landscape failure")
            return XCTFail(app.debugDescription)
        }
        let file = app.buttons["添加文件"].firstMatch
        let video = app.buttons["添加视频"].firstMatch
        // A sliver of the button can be hittable while its label is clipped.
        for _ in 0..<4 where !video.isHittable || video.frame.maxY > scroll.frame.maxY + 1 {
            scroll.swipeUp()
        }
        XCTAssertTrue(video.isHittable)
        XCTAssertTrue(file.isHittable)
        XCTAssertLessThanOrEqual(video.frame.maxY, scroll.frame.maxY + 1)
        XCTAssertLessThan(file.frame.maxY, video.frame.minY)
        XCTAssertGreaterThanOrEqual(file.frame.height, 44)
        captureAttachmentPanel(name: "Attachment panel accessibility landscape")
    }

    @MainActor
    private func openAttachmentPanel(
        appearance: String, theme: String = "messageBlue", contentSize: String? = nil,
        orientation: UIDeviceOrientation = .portrait
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans",
                               "-AppleLanguages", "(zh-Hans)", "-appearanceMode", appearance,
                               "-chatTheme", theme]
        if let contentSize {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize]
        }
        app.launch()
        XCUIDevice.shared.orientation = orientation
        let oriented = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            orientation.isLandscape ? app.frame.width > app.frame.height : app.frame.height > app.frame.width
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [oriented], timeout: 8), .completed)
        let attach = app.buttons["添加附件"].firstMatch
        XCTAssertTrue(waitUntilHittable(attach, timeout: 8))
        attach.tap()
        let panelTitle = app.staticTexts["资源库"].firstMatch
        XCTAssertTrue(panelTitle.waitForExistence(timeout: 6), app.debugDescription)
        return app
    }

    @MainActor
    private func captureAttachmentPanel(name: String) {
        let panel = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        panel.name = name
        panel.lifetime = .keepAlways
        add(panel)
    }

    func testHubTabBarAndOpenTiming() throws {
        var lines: [String] = []
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        defer { app.terminate() }

        let capsuleEl = app.buttons["topbar.identityCapsule"]
        guard capsuleEl.waitForExistence(timeout: 30)
        else {
            emit(lines + ["VERDICT=PROBE-NOT-UP"])
            XCTFail("演示装配顶簇未出现")
            return
        }
        let win = app.windows.firstMatch.frame

        // 聊天态底栏基线（在场为正常）；元素不存在
        // 时读帧会抛错（K 轮实证），一律先判存在
        let tabBar = app.tabBars.firstMatch
        _ = tabBar.waitForExistence(timeout: 10)
        lines.append(
            "CHAT_TABBAR exists=\(tabBar.exists) "
                + "frame=\(tabBar.exists ? fmt(tabBar.frame) : "n/a")")

        // 首开：点胶囊中心（独立头像钮退役后的唯一
        // 入口），量到「✕ 在屏＋锚格＋模型入口齐」
        let first = openHubAndMeasure(app, entryEl: capsuleEl)
        lines.append(
            "FIRST_OPEN_MS=\(first.ms) ready=\(first.ready)")
        lines.append(
            "FIRST_SHELL_MS=\(first.shellMs)")
        let hubTab = app.tabBars.firstMatch
        let hubTabExists = hubTab.exists
        lines.append(
            "HUB_TABBAR exists=\(hubTabExists) "
                + "frame=\(hubTabExists ? fmt(hubTab.frame) : "n/a") "
                + "winH=\(Int(win.height))")
        let shot = XCTAttachment(
            screenshot: app.screenshot())
        shot.name = "hub-open-state"
        shot.lifetime = .keepAlways
        add(shot)
        let tabHidden = !hubTabExists
            || (hubTabExists && hubTab.frame.height == 0)
            || (hubTabExists && hubTab.frame.minY >= win.height - 1)
            || (hubTabExists && !hubTab.isHittable)
        lines.append("TABBAR_HIDDEN=\(tabHidden)")

        // 关枢纽回聊天
        hubCloseButton(app)?.tap()
        let backDeadline = Date().addingTimeInterval(6)
        while !capsuleEl.isHittable, Date() < backDeadline {
            Thread.sleep(forTimeInterval: 0.25)
        }
        lines.append("BACK_TO_CHAT=\(capsuleEl.isHittable)")
        // §449 变体 K 回归门：pop 回聊天后底栏须回归
        let tabAfter = app.tabBars.firstMatch
        _ = tabAfter.waitForExistence(timeout: 10)
        lines.append(
            "CHAT_TABBAR_AFTER exists=\(tabAfter.exists)")

        // 重开：同法量耗时（同会话热态，第 4 条主判据）
        let second = openHubAndMeasure(app, entryEl: capsuleEl)
        lines.append(
            "REOPEN_MS=\(second.ms) ready=\(second.ready)")
        lines.append(
            "REOPEN_SHELL_MS=\(second.shellMs)")
        hubCloseButton(app)?.tap()

        lines.append("VERDICT="
            + (tabHidden ? "TABBAR-HIDDEN" : "TABBAR-VISIBLE"))
        emit(lines)
        XCTAssertTrue(
            tabHidden,
            "中枢开页底栏仍在场可命中（第 5 条）："
                + "frame=\(hubTabExists ? fmt(hubTab.frame) : "n/a")")
        XCTAssertTrue(
            tabAfter.exists,
            "pop 回聊天后底栏未回归（变体 K 回归门）")
    }

    /// 点胶囊→轮询至中枢内容齐（✕ 在屏＋工作/身份两锚格
    /// ＋选择模型入口全数存在且可命中），返回耗时毫秒
    private func openHubAndMeasure(
        _ app: XCUIApplication, entryEl: XCUIElement
    ) -> (ms: Int, ready: Bool, shellMs: Int) {
        let origin = app.windows.firstMatch.coordinate(
            withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let frame = entryEl.frame
        let start = Date()
        origin.withOffset(CGVector(
            dx: frame.midX, dy: frame.midY)).tap()
        var shellMs = -1
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if shellMs < 0, hubCloseButton(app) != nil {
                shellMs = Int(
                    Date().timeIntervalSince(start) * 1000)
            }
            if shellMs >= 0,
               segmentReady(app, "工作"),
               segmentReady(app, "身份"),
               modelEntryReady(app) {
                return (
                    Int(Date().timeIntervalSince(start) * 1000),
                    true, shellMs)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return (
            Int(Date().timeIntervalSince(start) * 1000),
            false, shellMs)
    }

    private func segmentReady(
        _ app: XCUIApplication, _ name: String
    ) -> Bool {
        let seg = app.buttons[name]
        return seg.exists && seg.isHittable
    }

    private func modelEntryReady(_ app: XCUIApplication) -> Bool {
        let entry = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '选择模型'")
        ).firstMatch
        return entry.exists && entry.isHittable
    }

    /// 枢纽 ✕（与 TopBarSingleActionTapTests 同口径：在屏语义）
    private func hubCloseButton(
        _ app: XCUIApplication
    ) -> XCUIElement? {
        let win = app.windows.firstMatch.frame
        for label in ["关闭", "Close"] {
            let el = app.buttons[label]
            if el.exists, el.isHittable,
               isFullyOnScreen(el.frame, in: win) {
                return el
            }
        }
        return app.buttons.allElementsBoundByIndex.first {
            $0.exists && $0.isHittable
                && isFullyOnScreen($0.frame, in: win)
                && $0.frame.minX < 70 && $0.frame.minY < 140
                && $0.frame.width <= 44 && $0.frame.width > 0
        }
    }

    private func isFullyOnScreen(
        _ frame: CGRect, in win: CGRect
    ) -> Bool {
        frame.width > 0 && frame.height > 0
            && frame.minX >= win.minX - 1
            && frame.minY >= win.minY - 1
            && frame.maxX <= win.maxX + 1
            && frame.maxY <= win.maxY + 1
    }

    private func fmt(_ rect: CGRect) -> String {
        String(
            format: "(%.0f,%.0f %.0f×%.0f)",
            rect.minX, rect.minY, rect.width, rect.height)
    }

    private func emit(_ lines: [String]) {
        let text = lines.joined(separator: "\n")
        print("HUB-PROBE-BEGIN")
        print(text)
        print("HUB-PROBE-END")
        let attachment = XCTAttachment(string: text)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}


/// Explicit opt-in on the configured physical phone. Deployment requires a separate
/// opt-in and a checked official release. Each test states its own allowed actions.
final class ConnectedAccountChecks: XCTestCase {
    /// Only enabled on a signed-in phone with existing server chats.
    @MainActor func testSideChatsRestoredAfterLaunchReadOnly() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a connected iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HODIE_VERIFY_SIDE_RESTORE"] == "1")
        enum Fault: Error { case noDrawer, noServerRows }
        let app = XCUIApplication()
        app.activate()
        let drawer = app.buttons["drawer.open"].firstMatch
        let newChat = app.buttons["新建会话"].firstMatch
        let rows = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "drawer.row.side."))
        let remote = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "drawer.row.side.server."))
        let waitUntil = Date().addingTimeInterval(40)
        while Date() < waitUntil && !newChat.exists && !drawer.exists { Thread.sleep(forTimeInterval: 0.15) }
        guard !app.alerts.firstMatch.exists, !app.sheets.firstMatch.exists else { throw Fault.noDrawer }
        let wasOpen = newChat.exists && newChat.isHittable
        if !wasOpen {
            guard drawer.exists && drawer.isHittable else { throw Fault.noDrawer }
            drawer.tap()
        }
        guard newChat.waitForExistence(timeout:8) else { throw Fault.noDrawer }
        defer {
            if !wasOpen && newChat.exists && newChat.isHittable && !app.alerts.firstMatch.exists {
                app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx:0.98,dy:0.5)).tap()
            }
        }
        guard remote.firstMatch.waitForExistence(timeout:24) else { throw Fault.noServerRows }
        Thread.sleep(forTimeInterval:0.5)
        let all = rows.allElementsBoundByIndex
        let unique = Set(all.map { $0.identifier }).count
        print("SIDECHECK rows=\(all.count) unique=\(unique) server=\(remote.count)")
        XCTAssertEqual(all.count,unique)
        XCTAssertFalse(app.staticTexts["还没有旁聊"].exists)
        #endif
    }

    /// Read-only on a signed-in phone. Do not inspect messages, tool names, toggle values or credentials.
    @MainActor
    func testConnectedSettingsAndToolsetsReadOnly() throws {
        #if targetEnvironment(simulator) || targetEnvironment(macCatalyst)
        throw XCTSkip("Requires a physical iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HODIE_VERIFY_TOOLSETS"] == "1")
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone && !ProcessInfo.processInfo.isiOSAppOnMac)
        enum CheckFailure: Error {
            case signedInChatRequired, settingsUnavailable, sectionOrder, developerUnavailable
            case retiredShortcutVisible, listEndNotReached, toolsUnavailable, noToolRows, gatewayNotRunning
        }
        let app = XCUIApplication()
        // A fresh process excludes a previous demo launch. Language is a process-only override.
        app.launchArguments = ["-appLanguage", "zh-Hans"]
        app.launch()
        let drawer = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label IN %@", "drawer.open", ["会话列表", "会话列表，有未读回复"]
        )).firstMatch
        let composer = app.textViews["composerField"].firstMatch
        let settings = app.buttons["设置"].firstMatch
        let close = app.buttons["关闭设置"].firstMatch
        let developerBar = app.navigationBars["开发者"].firstMatch
        let toolsBar = app.navigationBars["工具集"].firstMatch
        let window = app.windows.firstMatch
        func visible(_ element: XCUIElement, timeout: TimeInterval = 6) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            repeat {
                if element.exists && element.isHittable { return true }
                Thread.sleep(forTimeInterval: 0.15)
            } while Date() < deadline
            return false
        }
        func scroll(up: Bool) {
            // Overlapping viewports, away from switches and the interactive back edge.
            let low = window.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.76))
            let high = window.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.48))
            (up ? low : high).press(forDuration: 0.08, thenDragTo: up ? high : low,
                                    withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        func back(from bar: XCUIElement, to parent: String) -> Bool {
            let back = bar.buttons.matching(NSPredicate(
                format: "identifier == %@ OR label IN %@", "BackButton", [parent, "返回", "Back"]
            )).firstMatch
            guard visible(back) else { return false }
            back.tap()
            return bar.waitForNonExistence(timeout: 6)
        }
        func returnToChat() -> Bool {
            guard !app.alerts.firstMatch.exists else { return false }
            if toolsBar.exists {
                guard back(from: toolsBar, to: "开发者"), developerBar.waitForExistence(timeout: 6) else { return false }
            }
            if developerBar.exists {
                guard back(from: developerBar, to: "设置"), visible(close) else { return false }
            }
            if close.exists && close.isHittable {
                close.tap()
                guard close.waitForNonExistence(timeout: 6) else { return false }
            }
            // The settings sheet leaves the drawer open. Only tap its exposed dismissal strip.
            if !drawer.exists && visible(settings) && !app.alerts.firstMatch.exists {
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
            }
            return visible(drawer) && composer.waitForExistence(timeout: 5)
        }
        guard composer.waitForExistence(timeout: 25), visible(drawer),
              !app.staticTexts["体验模式 · 模拟数据不会写入本机"].firstMatch.exists,
              !app.buttons["停止生成"].firstMatch.exists, !app.alerts.firstMatch.exists,
              !app.buttons["chat.retryConnection"].firstMatch.exists,
              !app.buttons["chat.openServer"].firstMatch.exists else { throw CheckFailure.signedInChatRequired }
        drawer.tap()
        defer { XCTAssertTrue(returnToChat(), "Expected to return to the original chat.") }
        guard visible(settings) else { throw CheckFailure.settingsUnavailable }
        settings.tap()
        guard visible(close) else { throw CheckFailure.settingsUnavailable }

        // Compare the first two section anchors without reading out the account's usage.
        let usage = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Token 用量")).firstMatch
        let appearance = app.buttons["外观"].firstMatch
        let anchors = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ OR label IN %@ OR label BEGINSWITH %@",
            "Token 用量", ["外观", "连接器", "记忆", "支持"], "应用锁"
        ))
        guard visible(usage), visible(appearance),
              anchors.element(boundBy: 0).frame == usage.frame,
              anchors.element(boundBy: 1).frame == appearance.frame,
              usage.frame.midY < appearance.frame.midY else { throw CheckFailure.sectionOrder }
        let developer = app.buttons["开发者"].firstMatch
        for _ in 0..<14 {
            if developer.exists && developer.isHittable { break }
            scroll(up: true)
        }
        if ProcessInfo.processInfo.environment["HODIE_VERIFY_RUNNING_GATEWAY"] == "1" {
            let server = app.buttons["服务器"].firstMatch
            guard visible(server) else { throw CheckFailure.settingsUnavailable }
            server.tap()
            let serverBar = app.navigationBars["服务器"].firstMatch
            guard serverBar.waitForExistence(timeout: 8) else { throw CheckFailure.settingsUnavailable }
            let gateway = app.descendants(matching: .any)["server.gatewayStatus"].firstMatch
            for _ in 0..<8 {
                if gateway.exists && gateway.isHittable { break }
                scroll(up: true)
            }
            let running = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier == %@ AND (label CONTAINS %@ OR value CONTAINS %@)",
                "server.gatewayStatus", "运行中", "运行中")).firstMatch
            guard visible(gateway), running.waitForExistence(timeout: 10) else {
                throw CheckFailure.gatewayNotRunning
            }
            gateway.tap()
            let gatewayBar = app.navigationBars["消息平台网关"].firstMatch
            let runningStatus = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "运行中")).firstMatch
            guard gatewayBar.waitForExistence(timeout: 8), runningStatus.waitForExistence(timeout: 10),
                  back(from: gatewayBar, to: "服务器"), running.waitForExistence(timeout: 10),
                  back(from: serverBar, to: "设置") else { throw CheckFailure.gatewayNotRunning }
        }
        guard visible(developer) else { throw CheckFailure.developerUnavailable }
        developer.tap()
        let tools = app.buttons["工具集"].firstMatch
        guard developerBar.waitForExistence(timeout: 8), visible(app.buttons["日志"].firstMatch) else {
            throw CheckFailure.developerUnavailable
        }
        let retired = app.buttons.matching(NSPredicate(
            format: "label IN %@ OR label BEGINSWITH '连接' OR label BEGINSWITH '体检'",
            ["主会话", "实时桌面", "工作区", "Git", "本地模型"]
        ))
        let last = app.buttons["委派"].firstMatch
        var lastY: CGFloat?
        var reachedEnd = false
        // Check each viewport and require the last surviving row to stop moving after a drag.
        for _ in 0..<14 {
            guard !retired.firstMatch.exists else { throw CheckFailure.retiredShortcutVisible }
            if last.exists && last.isHittable {
                let y = last.frame.midY
                if let lastY, abs(lastY - y) < 1 { reachedEnd = true; break }
                lastY = y
            }
            scroll(up: true)
        }
        guard reachedEnd else { throw CheckFailure.listEndNotReached }
        for _ in 0..<14 {
            if tools.exists && tools.isHittable { break }
            scroll(up: false)
        }
        guard visible(tools) else { throw CheckFailure.toolsUnavailable }
        tools.tap()
        guard toolsBar.waitForExistence(timeout: 8) else { throw CheckFailure.toolsUnavailable }
        let dataRow = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "tools.enabled.")
        ).firstMatch
        if !dataRow.waitForExistence(timeout: 35) {
            for _ in 0..<3 where !dataRow.exists { scroll(up: true) }
        }
        guard dataRow.exists else { throw CheckFailure.noToolRows }
        #endif
    }

    /// Manually enabled with the device owner present. Never type into the composer or accept requests.
    func testConnectedChatReturnsFromShortAndLongBackground() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a connected iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HODIE_VERIFY_CHAT_RESUME"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let nodes = app.descendants(matching: .any)
        let drawer = nodes.matching(NSPredicate(format: "identifier == %@ OR label IN %@",
            "drawer.open", ["会话列表", "会话列表，有未读回复", "Conversations"])).firstMatch
        let composer = app.textViews["composerField"].firstMatch
        guard composer.waitForExistence(timeout: 12), !app.buttons["停止生成"].firstMatch.exists else {
            print("Chat preflight: drawer=\(drawer.exists) composer=\(composer.exists) login=\(app.secureTextFields.firstMatch.exists) alert=\(app.alerts.firstMatch.exists) sheet=\(app.sheets.firstMatch.exists)")
            throw XCTSkip("Idle chat required.")
        }
        let headerVisible = drawer.exists
        print("Chat preflight: header=\(headerVisible) composer=\(composer.exists)")
        let connection = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN %@ OR label IN %@", ["chat.retryConnection", "chat.openServer"],
                        ["正在重新连接服务器", "等待网络恢复", "登录已失效", "服务器未启用新版会话协议"])
        ).firstMatch
        func checkReturn() {
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
            XCTAssertFalse(connection.waitForExistence(timeout: 5))
            XCTAssertTrue(composer.exists)
            if headerVisible { XCTAssertTrue(drawer.exists) }
        }
        checkReturn()
        for seconds in [2.0, 28.0] {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
            Thread.sleep(forTimeInterval: seconds)
            app.activate()
            checkReturn()
        }
        #endif
    }

    /// Real account, read only. Do not attach UI trees, profile names, addresses or screenshots.
    func testHodieReleaseOnDevice() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a connected iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONEDAY_CHECK_CONNECTED_HUB"] == "1")
        inspectHodieDeployment(.inspect)
        #endif
    }

    /// Explicitly enabled for the approved v4.3.1 deployment only. No settings, scheduled
    /// jobs, or decisions about already edited files are selected by the test.
    func testApplyHodieOnDevice() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the configured iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HODIE_CONFIRM_PRODUCTION"] == "1")
        inspectHodieDeployment(.install)
        #endif
    }

    /// Only upgrade the verified 4.3.0 installation. Never change a switch or resolve
    /// an outstanding overwrite decision on the user's behalf.
    func testUpgradeHodieOnDevice() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the configured iPhone.")
        #else
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["HODIE_CONFIRM_PRODUCTION"] == "1" && environment["HODIE_UPGRADE_431"] == "1")
        inspectHodieDeployment(.upgrade)
        #endif
    }

    /// Resume only the remaining workspace steps when the phone already applied
    /// the pinned plugin but the workspace is still on the preceding release.
    func testResumeHodieWorkspaceOnDevice() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the configured iPhone.")
        #else
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["HODIE_CONFIRM_PRODUCTION"] == "1" && environment["HODIE_RESUME_431"] == "1")
        inspectHodieDeployment(.resume)
        #endif
    }

    /// The plugin is current. Only the approved card skill and prompt may be pending.
    func testRefreshHodieCardInstructionsOnDevice() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires the configured iPhone.")
        #else
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["HODIE_CONFIRM_PRODUCTION"] == "1" && environment["HODIE_CARDS_431"] == "1")
        inspectHodieDeployment(.cardInstructions)
        #endif
    }

    private enum HodieDeviceAction { case inspect, install, upgrade, resume, cardInstructions }

    private func inspectHodieDeployment(_ mode: HodieDeviceAction) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-appLanguage", "zh-Hans"]
        app.launch()

        func text(_ prefix: String, identifier: String = "") -> XCUIElement {
            let predicate = identifier.isEmpty
                ? NSPredicate(format: "label BEGINSWITH %@", prefix)
                : NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", identifier, prefix)
            return app.descendants(matching: .any).matching(predicate).firstMatch
        }
        func button(_ labels: [String]) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        }
        // Short upward drags avoid clicking switches or the deployment action. Never tap by
        // an absolute position or use a generic first button if a navigation label is missing.
        func reveal(_ element: XCUIElement, attempts: Int = 7) -> Bool {
            for i in 0...attempts {
                if element.exists && element.isHittable { return true }
                if i == attempts { break }
                let window = app.windows.firstMatch
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.77))
                    .press(forDuration: 0.08, thenDragTo:
                        window.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.46)),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            return false
        }

        let drawer = app.buttons["drawer.open"].firstMatch
        let settings = button(["设置", "Settings"])
        if !settings.exists || !settings.isHittable {
            guard drawer.waitForExistence(timeout: 20), drawer.isHittable else {
                return XCTFail("Expected a signed-in chat screen.")
            }
            drawer.tap()
        }
        guard settings.waitForExistence(timeout: 10), settings.isHittable else {
            return XCTFail("Settings entry unavailable.")
        }
        settings.tap()
        let close = button(["关闭设置", "Close Settings"])
        guard close.waitForExistence(timeout: 10) else { return XCTFail("Settings did not appear.") }
        let center = text("部署中心", identifier: "settings.deployment")
        guard reveal(center, attempts: 5) else {
            return XCTFail("Deployment Center unavailable. Settings model row visible: \(app.descendants(matching: .any)["settings.models"].firstMatch.exists)")
        }
        center.tap()
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any)["hodie.deployment." + id].firstMatch
        }
        func value(_ element: XCUIElement) -> String { element.value as? String ?? "" }
        func upgradeOffered() -> Bool {
            let offer = element("plugin.upgrade")
            let marker = element("installed")
            return offer.exists
                && (offer.label == "可从 v4.3.0 更新至 v4.3.1" || value(offer) == "可从 v4.3.0 更新至 v4.3.1")
                && (!marker.exists || marker.label == "已安装 v4.3.0")
                && element("plugin.status").exists && value(element("plugin.status")) == "有更新"
        }
        func verifiedPlugin() -> Bool {
            let item = element("plugin.status")
            guard item.waitForExistence(timeout: 20) else { return false }
            let state = value(item)
            print("HODIE_PLUGIN status=\(state) pendingDashboardReload=\(element("dashboard.pendingRestart").exists)")
            let version = element("plugin.version")
            return state == "已启用" && version.waitForExistence(timeout: 5)
                && version.label == "有天插件版本" && value(version) == "4.3.1"
                && !element("plugin.upgrade").exists
        }
        let profile = element("profile")
        let action = app.buttons["hodie.deployment.primary"].firstMatch
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true"), object: action)
        guard profile.waitForExistence(timeout: 110),
              XCTWaiter.wait(for: [ready], timeout: 90) == .completed,
              value(profile).hasSuffix(" · default") else {
            return XCTFail("Could not confirm the connected default profile.")
        }
        let expectedTarget = value(profile)
        guard !expectedTarget.hasPrefix(" ·"), !text("请先连接 Hermes").exists else {
            return XCTFail("Missing connected server.")
        }
        switch mode {
        case .inspect:
            XCTAssertTrue(verifiedPlugin(), "Verify plugin v4.3.1 and gateway after reopening.")
            if element("installed").exists && element("installed").label == "已安装 v4.3.1" {
                XCTAssertFalse(element("changes").exists)
                XCTAssertEqual(action.label, "重新检查安装状态")
                print("HODIE_UP_TO_DATE action=checkOnly")
            }
        case .upgrade:
            guard upgradeOffered() else {
                return XCTFail("Expected a verified upgrade from v4.3.0 to v4.3.1. Nothing submitted.")
            }
            print("HODIE_START plugin=4.3.0 target=4.3.1")
        case .cardInstructions:
            guard verifiedPlugin(), element("installed").exists, element("installed").label == "已安装 v4.3.1" else {
                return XCTFail("Existing 4.3.1 plugin and workspace required.")
            }
            if !element("changes").exists && action.label == "重新检查安装状态" {
                print("HODIE_UP_TO_DATE action=checkOnly")
                return
            }
        case .resume:
            guard verifiedPlugin(), element("installed").exists, element("installed").label == "已安装 v4.3.0" else {
                return XCTFail("Resume requires verified 4.3.1 tools and the previous workspace marker.")
            }
            print("HODIE_START plugin=4.3.1 workspace=4.3.0")
        case .install:
            let before = element("plugin.status")
            guard before.exists, value(before) == "未安装", !element("installed").exists else {
                return XCTFail("Clean deployment requires an absent plugin and no prior deployment marker.")
            }
            print("HODIE_START plugin=absent marker=absent")
        }
        let scope = element("scope")
        guard reveal(scope), value(scope) == "推荐方案" else {
            return XCTFail("The recommended scope was not selected.")
        }
        scope.tap()
        for id in ["plugin", "skills", "templates"] {
            let option = app.switches["hodie.deployment." + id].firstMatch
            guard option.waitForExistence(timeout: 5), value(option) == "1" else {
                return XCTFail("Expected selected defaults for \(id).")
            }
        }
        guard app.switches["hodie.deployment.plugin"].firstMatch.label.contains("有天插件"),
              scope.exists && scope.isHittable else { return XCTFail("Missing bundled plugin.") }
        scope.tap()
        let jobs = element("jobs")
        guard reveal(jobs), value(jobs) == "不新增" else { return XCTFail("Scheduled tasks must be off.") }
        if mode == .inspect {
            jobs.tap()
            XCTAssertTrue(text("工作日早报").waitForExistence(timeout: 6))
            guard jobs.exists && jobs.isHittable else { return XCTFail("Task disclosure unavailable.") }
            jobs.tap()
        }

        let more = element("more")
        guard reveal(more) else { return XCTFail("Missing package details.") }
        more.tap()
        let release = element("release")
        guard release.waitForExistence(timeout: 5), release.label == "GitHub · v4.3.1" else {
            return XCTFail("Requires official Hodie v4.3.1.")
        }
        let details = element("checksum")
        guard reveal(details, attempts: 2) else { return XCTFail("Release disclosure unavailable.") }
        details.tap()
        let digest = element("digest")
        guard reveal(digest, attempts: 3), text("已核对清单、大小与 SHA-256").waitForExistence(timeout: 6),
              digest.waitForExistence(timeout: 6),
              digest.label.lowercased() == "168892864fd1ac4add375b3a8bdfa20af481fed200e5061ea8c7fc4880294cbb" else {
            return XCTFail("The official package did not pass manifest verification.")
        }
        if mode != .inspect {
            // Collapse the details before checking the target again. A small phone may
            // have recycled the first list row while presenting the SHA-256 digest.
            if more.exists && more.isHittable { more.tap() }
            for _ in 0..<6 where !profile.exists || !profile.isHittable || (mode == .upgrade && !element("plugin.upgrade").exists) {
                let window = app.windows.firstMatch
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.43, dy: 0.45))
                    .press(forDuration: 0.08, thenDragTo:
                        window.coordinate(withNormalizedOffset: CGVector(dx: 0.43, dy: 0.77)),
                        withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            let environment = ProcessInfo.processInfo.environment
            guard environment["HODIE_CONFIRM_PRODUCTION"] == "1",
                  profile.exists, value(profile) == expectedTarget,
                  scope.exists, value(scope) == "推荐方案", jobs.exists, value(jobs) == "不新增",
                  ["部署到当前档案", "检查并更新", "更新变更项"].contains(action.label),
                  action.isEnabled, action.isHittable, !element("result").exists else {
                return XCTFail("Deployment preconditions changed. Nothing submitted.")
            }
            if mode == .upgrade {
                guard environment["HODIE_UPGRADE_431"] == "1", upgradeOffered() else {
                    return XCTFail("The previously verified upgrade is no longer available.")
                }
            } else if mode == .cardInstructions {
                guard environment["HODIE_CARDS_431"] == "1", verifiedPlugin(),
                      element("installed").exists, element("installed").label == "已安装 v4.3.1",
                      action.label == "更新变更项", element("changes").exists,
                      element("changes").label == "只更新1 个技能、1 份提示词或模板、1 项设置，保留你改过的内容。" else {
                    return XCTFail("Card instruction update scope changed. Nothing submitted.")
                }
            } else if mode == .resume {
                guard environment["HODIE_RESUME_431"] == "1", verifiedPlugin(),
                      element("installed").exists, element("installed").label == "已安装 v4.3.0",
                      action.label == "更新变更项",
                      element("changes").exists,
                      element("changes").label == "只更新3 个技能、1 份提示词或模板、1 项设置，保留你改过的内容。" else {
                    return XCTFail("Resume preconditions changed. Nothing submitted.")
                }
            } else {
                guard element("plugin.status").exists, value(element("plugin.status")) == "未安装",
                      !element("installed").exists, !element("plugin.upgrade").exists else {
                    return XCTFail("A clean installation was requested but the installation state changed.")
                }
            }
            let started = Date()
            action.tap()
            if mode != .resume && mode != .cardInstructions {
                let confirm = mode == .upgrade
                    ? app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                        "hodie.deployment.plugin.confirmUpgrade", "确认更新并部署")).firstMatch
                    : app.buttons["开始部署"].firstMatch
                guard confirm.waitForExistence(timeout: 6), confirm.isHittable, confirm.isEnabled,
                      app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "不会新增定时任务")).firstMatch.exists else {
                    return XCTFail("Confirmation must explicitly exclude scheduled tasks.")
                }
                if mode == .upgrade {
                    let labels = app.staticTexts.allElementsBoundByIndex.map { $0.label }
                    let required = [expectedTarget, "有天插件、常用技能、提示词与模板",
                                    "将从 v4.3.0 更新至 v4.3.1", "检测到文件修改或扫描警告时将停止更新",
                                    "保留你改过的模板和设置"]
                    guard required.allSatisfy({ part in labels.contains { $0.contains(part) } }),
                          !labels.contains(where: { $0.contains("本地文件未经官方校验") }),
                          !app.buttons["开始部署"].firstMatch.exists else {
                        return XCTFail("Upgrade confirmation does not guarantee the approved scope and preservation rules.")
                    }
                }
                confirm.tap()
            }
            let result = element("result")
            let deadline = Date().addingTimeInterval(720)
            var last = ""
            while Date() < deadline && !result.exists && app.state == .runningForeground {
                let running = element("running")
                if running.exists {
                    let step = running.label
                    if step != last {
                        print("HODIE_PROGRESS t=\(Int(Date().timeIntervalSince(started)))s \(step)")
                        last = step
                    }
                }
                Thread.sleep(forTimeInterval: 2)
            }
            guard result.exists else { return XCTFail("No deployment receipt.") }
            let counts = value(result)
            print("HODIE_APPLY elapsed=\(Int(Date().timeIntervalSince(started)))s summary=\(counts)")
            XCTAssertTrue(counts.contains("失败 0 项"), "Deployment reported failures.")
            XCTAssertTrue(verifiedPlugin(), "Plugin v4.3.1 or gateway is not ready.")
            if (mode == .upgrade || mode == .resume || mode == .cardInstructions) && result.label == "已保留你修改过的内容" {
                // The package marker stays on the previous release while customizations await
                // a decision. Verify the running plugin independently and leave changes untouched.
                XCTAssertTrue(counts.contains("待处理"))
                print("HODIE_UPGRADE plugin=4.3.1 customizations=preserved marker=pending")
            } else {
                XCTAssertTrue(element("installed").exists && element("installed").label == "已安装 v4.3.1")
                if mode == .upgrade || mode == .resume || mode == .cardInstructions {
                    XCTAssertFalse(counts.contains("待处理"))
                    print("HODIE_UPGRADE plugin=4.3.1 marker=4.3.1")
                }
            }
            XCTAssertTrue(profile.exists && value(profile) == expectedTarget)
            XCTAssertFalse(text("未安装").exists || value(element("plugin.status")).contains("未安装"))
            // Leave the receipt and any pending decisions on screen. Never accept overwrites.
            return
        }

        XCTAssertFalse(text("确认部署到当前档案？").exists)
        print("HODIE_RELEASE_CHECK manifest=verified profile=connected plugin=enabled scope=recommended scheduledTasks=off")
        // Leave the production app in chat. Only use known navigation controls.
        if !close.exists || !close.isHittable {
            let back = app.navigationBars.buttons["BackButton"].firstMatch
            if back.waitForExistence(timeout: 4), back.isHittable { back.tap() }
        }
        if close.waitForExistence(timeout: 4), close.isHittable {
            close.tap()
            if close.waitForNonExistence(timeout: 5), settings.exists, settings.isHittable {
                app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
            }
        }
    }

    /// Use the existing account. Never select a notification, mark it read, or change a preference.
    func testConnectedHubMessagesAndReplySettings() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a connected iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONEDAY_CHECK_CONNECTED_HUB"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        MessageHistoryNavigation.check(in: app, requireConnection: true)

        let drawer = app.buttons["drawer.open"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 8))
        drawer.tap()
        let settings = app.buttons.matching(NSPredicate(format: "label IN %@", ["设置", "Settings"])).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        let close = app.buttons.matching(NSPredicate(format: "label IN %@", ["关闭设置", "Close Settings"])).firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["回复时发送"].firstMatch.exists)
        let row = app.buttons.matching(NSPredicate(format: "label IN %@", ["通知", "Notifications"])).firstMatch
        for _ in 0..<8 {
            if row.exists && row.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(row.exists && row.isHittable)
        row.tap()
        let reply = app.descendants(matching: .any)["notifications.replyMode"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 8))
        XCTAssertTrue(reply.isHittable)
        let bar = app.navigationBars.matching(NSPredicate(format: "identifier IN %@", ["通知", "Notifications"])).firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.buttons.firstMatch.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        // The open drawer hides the chat accessibility tree. Tap only its exposed closing strip.
        if settings.waitForExistence(timeout: 3), settings.isHittable {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        }
        XCTAssertTrue(drawer.waitForExistence(timeout: 5))
        #endif
    }

    func testConnectedHubOnDevice() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a connected iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONEDAY_CHECK_CONNECTED_HUB"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let identity = app.buttons["topbar.identityCapsule"].firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 20))
        let passive = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@ OR label BEGINSWITH %@ OR label IN %@",
            "历史未同步完", "本地历史同步中", ["已引导当前回复", "已加入本轮", "已排队"]
        ))
        XCTAssertFalse(passive.firstMatch.exists)
        identity.tap()
        let close = app.buttons["hub.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        defer { if close.isHittable { close.tap() } }
        let status = app.descendants(matching: .any)["hub.connectionStatus"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        let connected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "已连接", "Connected"), object: status
        )
        XCTAssertEqual(XCTWaiter.wait(for: [connected], timeout: 15), .completed)
        XCTAssertFalse(app.staticTexts["网关已停止"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["已受理"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "旧版活动记录")).firstMatch.exists)
        let schedules = app.descendants(matching: .any)["hub.cron.loaded"].firstMatch
        let loading = app.descendants(matching: .any)["hub.cron.loading"].firstMatch
        XCTAssertTrue(schedules.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        identity.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertFalse(loading.exists)
        XCTAssertTrue(schedules.exists)
        let audit = app.buttons["hub.segment.audit"].firstMatch
        XCTAssertTrue(audit.waitForExistence(timeout: 6))
        audit.tap()
        let pending = app.descendants(matching: .any)["hub.approval.pending"].firstMatch
        let empty = app.staticTexts["当前没有待你确认的工具审批"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 8) || pending.exists)
        XCTAssertFalse(app.staticTexts["配对列表未能更新，请下拉重试。"].firstMatch.exists)
        let work = app.buttons["hub.segment.work"].firstMatch
        if work.isHittable { work.tap() }
        #endif
    }

    func testExistingProcessReopensAtSameHeight() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a connected iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONEDAY_CHECK_CONNECTED_HUB"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        let viewport = app.descendants(matching: .any)["chat.turnSteps.viewport"].firstMatch
        let candidates = app.buttons.matching(identifier: "chat.turnSteps")
        func visibleHeader() -> XCUIElement? {
            let visible = app.frame
            return candidates.allElementsBoundByIndex.first {
                $0.exists && $0.frame.minY > visible.minY + 158 && $0.frame.maxY < visible.midY + 68 && $0.isHittable
            }
        }
        for _ in 0..<9 {
            if visibleHeader() != nil { break }
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.39))
                .press(forDuration: 0.08, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        guard let header = visibleHeader() else { throw XCTSkip("No process row in recent history.") }
        guard !viewport.exists else { throw XCTSkip("User is already reading another process.") }
        let y = header.frame.minY
        header.tap()
        XCTAssertTrue(viewport.waitForExistence(timeout: 5))
        let firstSize = viewport.frame.size
        XCTAssertGreaterThan(firstSize.height, 0)
        let drift = abs(header.frame.minY - y)
        header.tap()
        XCTAssertTrue(viewport.waitForNonExistence(timeout: 4))
        header.tap()
        XCTAssertTrue(viewport.waitForExistence(timeout: 5))
        let secondSize = viewport.frame.size
        header.tap()
        XCTAssertTrue(viewport.waitForNonExistence(timeout: 4))
        print("OD_GEOMETRY width=\(firstSize.width) height=\(firstSize.height) reopened=\(secondSize.height) shift=\(drift)")
        XCTAssertEqual(firstSize.width, secondSize.width, accuracy: 1)
        XCTAssertEqual(firstSize.height, secondSize.height, accuracy: 1)
        XCTAssertLessThanOrEqual(drift, 3)
        #endif
    }

    /// Exercise the real UIKit gesture recognizers. No fixture, prompts or content export.
    func testExistingProcessScrollOwnership() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a connected iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONEDAY_CHECK_CONNECTED_HUB"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        let viewport = app.descendants(matching: .any)["chat.turnSteps.viewport"].firstMatch
        guard !viewport.exists else { throw XCTSkip("User is already reading a process.") }
        let frame = app.frame
        func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: CGVector(dx: x / frame.width, dy: y / frame.height))
        }
        func drag(_ x: CGFloat, _ from: CGFloat, _ to: CGFloat) {
            point(x, from).press(forDuration: 0.06, thenDragTo: point(x, to),
                                 withVelocity: XCUIGestureVelocity(rawValue: 420), thenHoldForDuration: 0.24)
        }
        let headers = app.buttons.matching(identifier: "chat.turnSteps")
        // A short process hands off the drag to the list. Momentum can still
        // change its position after a frame is sampled. Find the open button
        // again instead of tapping a projected coordinate on the chat.
        func closeProcess() {
            let open = headers.matching(NSPredicate(
                format: "value IN %@", ["已展开", "已展開", "Expanded", "Développé", "Déplié"]
            )).firstMatch
            guard open.waitForExistence(timeout: 3), open.isHittable else {
                XCTFail("Cannot locate the expanded process header")
                return
            }
            open.tap()
            XCTAssertTrue(viewport.waitForNonExistence(timeout: 4))
        }
        var movedList = false
        for _ in 0..<18 {
            let candidates = headers.allElementsBoundByIndex.compactMap { header -> CGRect? in
                guard header.exists else { return nil }
                let rect = header.frame
                guard rect.minY > 150, rect.maxY < frame.height * 0.60, header.isHittable else { return nil }
                return rect
            }
            for rect in candidates {
                point(rect.midX, rect.midY).tap()
                XCTAssertTrue(viewport.waitForExistence(timeout: 3))
                let box = viewport.frame
                let text = viewport.staticTexts.firstMatch
                let before = text.exists ? text.frame.minY : nil
                let y = box.midY
                if box.height < 112 && !movedList {
                    drag(box.midX, y, y + 76)
                    let delta = viewport.frame.minY - box.minY
                    print("OD_SHORT height=\(box.height) list=\(delta)")
                    XCTAssertGreaterThan(delta, 12)
                    movedList = true
                    closeProcess()
                    break
                }
                if box.height >= 145, let before {
                    drag(box.midX, y + 52, y - 52)
                    let outerShift = viewport.frame.minY - box.minY
                    let innerShift = before - text.frame.minY + outerShift
                    print("OD_DRAG height=\(box.height) list=\(outerShift) content=\(innerShift)")
                    if abs(outerShift) < 4 {
                        XCTAssertGreaterThan(innerShift, 1)
                        drag(box.midX, y - 52, y + 52)
                        XCTAssertLessThan(text.frame.minY.distance(to: before).magnitude, innerShift)
                        XCTAssertEqual(viewport.frame.minY, box.minY, accuracy: 4)
                        closeProcess()
                        return
                    }
                    closeProcess()
                    continue
                }
                closeProcess()
            }
            drag(frame.midX, frame.height * 0.29, frame.height * 0.59)
        }
        throw XCTSkip("No overflowing process verified in recent history.")
        #endif
    }

    /// Requires separate opt-in because this sends one message to the user's own Hermes.
    func testConnectedForegroundReply() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a connected iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONEDAY_SEND_CONNECTED_GREETING"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let field = app.textViews["composerField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        let send = app.buttons["发送"].firstMatch
        guard !send.exists, field.isHittable, (field.value as? String ?? "").isEmpty,
              !app.buttons["停止生成"].firstMatch.exists else {
            throw XCTSkip("The composer must be idle and empty.")
        }
        field.tap()
        app.typeText("你好")
        XCTAssertEqual(field.value as? String, "你好")
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        send.tap()
        let status = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN %@", ["chat.awaitingResponse", "chat.liveActivityLabel", "chat.liveThinkingDisclosure"]
        )).firstMatch
        let receipt = app.descendants(matching: .any)["chat.deliveryReceipt"].firstMatch
        let delivered = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label == %@", "已送达"), object: receipt
        )
        XCTAssertEqual(XCTWaiter.wait(for: [delivered], timeout: 12), .completed)
        let visible = status.waitForExistence(timeout: 10)
        print("OD_GREETING processing=\(visible) receipt=true")
        XCTAssertTrue(receipt.waitForNonExistence(timeout: 7))
        if visible { XCTAssertTrue(status.waitForNonExistence(timeout: 90)) }
        XCTAssertFalse(app.staticTexts["发送失败"].firstMatch.exists)
        #endif
    }

    /// Secondary opt-in. Tap Send twice to guide an active reply, then verify the transcript.
    func testConnectedCorrectionDuringResponse() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Requires a connected iPhone.")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ONEDAY_SEND_CONNECTED_CORRECTION"] == "1")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let field = app.textViews["composerField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        let send = app.buttons["发送"].firstMatch
        let stop = app.buttons["停止生成"].firstMatch
        guard !send.exists, field.isHittable, (field.value as? String ?? "").isEmpty, !stop.exists else {
            throw XCTSkip("The composer must be idle and empty.")
        }
        let question = "你能帮我做哪些事？不用调用工具，分五点介绍。"
        field.tap()
        app.typeText(question)
        XCTAssertEqual(field.value as? String, question)
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 6))
        guard (field.value as? String ?? "").isEmpty else { return XCTFail("Draft not cleared") }
        let correction = "改成只说一句。"
        app.typeText(correction)
        XCTAssertEqual(field.value as? String, correction)
        let steer = app.buttons["引导当前回复"].firstMatch
        if steer.waitForExistence(timeout: 2) {
            steer.tap()
            print("OD_CORRECTION tapped")
            XCTAssertTrue(stop.waitForNonExistence(timeout: 90))
        } else {
            for _ in correction { app.typeText(XCUIKeyboardKey.delete.rawValue) }
            throw XCTSkip("No eligible running turn when the correction was ready.")
        }
        #endif
    }
}
