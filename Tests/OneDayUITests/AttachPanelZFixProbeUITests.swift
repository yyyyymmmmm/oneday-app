import XCTest

/// 附件面板层级修复探针（2026-12-05）：305 包真机点
/// 名——附件面板打开后底部导航栏整条露在面板下方、
/// 未被压暗（覆盖层旧挂点在聊天脚手架内，几何与层
/// 级都够不到 TabView 原生底栏）。修复把覆盖层托管
/// 到窗口级（AttachmentPanelWindowHost）。本探针在
/// 演示模式聊天页点「添加附件」，落定后截图留痕＋
/// 打印面板/底栏关键元素帧：判据＝截图里压暗罩住全
/// 屏（含底栏）、面板底边直达屏底、底栏不可见。
final class AttachPanelZFixProbeUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testAttachPanelCoversTabBar() throws {
        var lines: [String] = []
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode", "-appLanguage", "zh-Hans"]
        app.launch()
        defer { app.terminate() }

        let capsule = app.buttons["topbar.identityCapsule"]
        guard capsule.waitForExistence(timeout: 30) else {
            emit(lines + ["VERDICT=PROBE-NOT-UP"])
            XCTFail("演示装配顶簇未出现")
            return
        }
        let attach = app.buttons["添加附件"]
        guard attach.waitForExistence(timeout: 15) else {
            shot(app, name: "attach-no-button")
            emit(lines + ["VERDICT=NO-ATTACH-BUTTON"])
            XCTFail("附件按钮未出现")
            return
        }
        let tabBar = app.tabBars.firstMatch
        lines.append("BEFORE_TABBAR exists=\(tabBar.exists) frame=\(fmt(tabBar.frame))")
        attach.tap()
        // 呈现弹簧 ≈0.45s 落定，留足余量再取帧；先截
        // 图保底（证据优先于元素查询），再记存在性——
        // 不读不存在元素的 frame（会强制快照抛错吞证
        // 据，第一轮探针即死于此）
        Thread.sleep(forTimeInterval: 3)
        shot(app, name: "attach-panel-open")
        let addFile = app.buttons["添加文件"]
        lines.append("PANEL_ADDFILE exists=\(addFile.exists)")
        if addFile.exists {
            lines.append("PANEL_ADDFILE frame=\(fmt(addFile.frame))")
        }
        lines.append("PANEL_ADDVIDEO exists=\(app.buttons["添加视频"].exists)")
        lines.append("PANEL_VIEWALL exists=\(app.buttons["查看全部"].exists)")
        lines.append("PANEL_TITLE exists=\(app.staticTexts["资源库"].exists)")
        lines.append("AFTER_TABBAR exists=\(tabBar.exists) firstButtonHittable=\(tabBar.buttons.firstMatch.isHittable)")
        lines.append("TREE_HAS_ADDFILE=\(app.debugDescription.contains("添加文件"))")
        emit(lines + ["VERDICT=SHOT-DONE"])
        // 留窗给外部 simctl 截图对账（与附件截图同帧）
        Thread.sleep(forTimeInterval: 25)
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
