import XCTest

/// 顶栏入口只保留侧栏、头像和姓名。长按菜单另有查找和分支会话。
final class TopBarSingleActionTapTests: XCTestCase {
    private enum Expect { case hub, drawer, none }

    /// 姓名按钮是唯一的中枢无障碍节点，头像和侧栏按钮顶缘对齐。
    private struct BandFrames {
        var drawer: CGRect
        var capsule: CGRect
        var window: CGRect
        var avatar: CGRect {
            CGRect(x: capsule.midX - 33.5, y: drawer.minY, width: 67, height: 67)
        }
        var rightEdge: CGFloat { window.maxX - (drawer.midX - window.minX) }
    }

    private struct TapPoint {
        var name: String
        var expect: Expect
        /// 点位现算：每点开点前重读两元素实帧再落点
        /// ——关面兜底若换过模型，胶囊标签宽度会变、
        /// 左缘随之移位，按开场旧帧算的点位会过期
        /// （run 43372118468 的 GAP 违规先按此嫌疑
        /// 排除，再看是否真有命中外溢）
        var makePoint: (_ f: BandFrames) -> CGPoint
    }

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testTopBarSingleActionDispatch() throws {
        var lines: [String] = []
        var violations: [String] = []
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        defer { app.terminate() }

        let capsuleEl = app.buttons["topbar.identityCapsule"]
        let drawerEl = app.buttons["drawer.open"]
        guard capsuleEl.waitForExistence(timeout: 30),
              drawerEl.waitForExistence(timeout: 10)
        else {
            emit(["VERDICT=TOPBAR-NOT-UP"])
            XCTFail("顶栏未显示中枢和会话列表入口")
            return
        }
        XCTAssertFalse(app.buttons["theme.toggle"].exists)
        // 删除钉：已退役的独立头像钮、顶栏模型胶囊
        // 与放大镜钮不许在场（顶簇入口单件化＝身份
        // 胶囊一枚，2026-12-05 口径更新）
        if app.buttons["topbar.hubAvatarButton"].exists {
            violations.append(
                "已退役的独立头像钮仍在（topbar.hubAvatarButton）")
        }
        if app.buttons["topbar.modelCapsule"].exists {
            violations.append(
                "已退役的顶栏模型胶囊仍在（topbar.modelCapsule）")
        }
        if app.buttons["topbar.findButton"].exists {
            violations.append(
                "已退役的顶栏放大镜钮仍在（topbar.findButton）")
        }
        let f0 = BandFrames(
            drawer: drawerEl.frame,
            capsule: capsuleEl.frame, window: app.windows.firstMatch.frame)
        lines.append(
            "drawer=\(fmt(f0.drawer)) avatar=\(fmt(f0.avatar)) "
                + "capsule=\(fmt(f0.capsule))")
        if f0.capsule.width < 56 || f0.capsule.height < 24 || f0.capsule.height > 120 {
            violations.append("身份胶囊帧异常：\(fmt(f0.capsule))")
        }
        if abs(f0.capsule.midX - f0.window.midX) > 1 {
            violations.append("移除右侧按钮后身份胶囊偏离窗口中心")
        }
        if f0.drawer.maxX > f0.capsule.minX {
            violations.append("侧栏按钮与身份胶囊横向重叠")
        }
        let rightButtons = app.buttons.allElementsBoundByIndex.filter {
            let frame = $0.frame
            return $0.isHittable && frame.midX > max(f0.capsule.maxX, f0.avatar.maxX)
                && frame.midY >= f0.drawer.minY && frame.midY <= f0.drawer.maxY
        }
        if !rightButtons.isEmpty {
            violations.append("聊天顶栏右侧仍有按钮：\(rightButtons.map { $0.label })")
        }
        // 融合元素检查：任一按钮的帧同时盖住胶囊心
        // 与任一侧钮心＝两件被单一元素横跨（旧融域
        // 形态的残留特征），出现即违规
        let fused = app.buttons.allElementsBoundByIndex
            .filter {
                ($0.frame.contains(CGPoint(
                    x: f0.capsule.midX, y: f0.capsule.midY))
                    && $0.frame.contains(CGPoint(
                        x: f0.drawer.midX, y: f0.drawer.midY)))
            }
        if !fused.isEmpty {
            violations.append(
                "存在横跨胶囊/侧钮双域的融合元素："
                    + "\(fused.map { fmt($0.frame) })")
        }

        let origin = app.windows.firstMatch.coordinate(
            withNormalizedOffset: CGVector(dx: 0, dy: 0))

        for tap in planPoints() {
            // 每点现读实帧现算点位（帧过期排除，见
            // BandFrames 注）
            let f = BandFrames(
                drawer: drawerEl.frame,
                capsule: capsuleEl.frame, window: app.windows.firstMatch.frame)
            let point = tap.makePoint(f)
            origin.withOffset(
                CGVector(dx: point.x, dy: point.y)
            ).tap()
            let fired = awaitSurface(app, expect: tap.expect)
            var wrong = false
            switch tap.expect {
            case .hub: wrong = fired != "hub"
            case .drawer: wrong = fired != "drawer"
            case .none: wrong = fired != "none"
            }
            if wrong {
                violations.append(
                    "\(tap.name)@(\(Int(point.x)),\(Int(point.y))) "
                        + "fired=\(fired) expect=\(tap.expect)")
            }
            lines.append(
                "tap=\(tap.name) at=(\(Int(point.x)),\(Int(point.y))) "
                    + "expect=\(tap.expect) fired=\(fired) wrong=\(wrong)")
            dismissSurfaces(app)
            settleBand(app, capsuleEl: capsuleEl)
        }
        lines.append("violations=\(violations.count) "
            + violations.joined(separator: "; "))
        lines.append("VERDICT=" + (violations.isEmpty ? "PASS" : "FAIL"))
        emit(lines)
        if !violations.isEmpty {
            XCTFail("顶带单动作派发有误："
                + violations.joined(separator: "; "))
        }
    }

    /// 枢纽布局回归（2026-11-13，演示目录 61 条生产
    /// 量级）：旧形态把全量目录平铺进不滚动的根列
    /// （模型区约 3,533pt），页头与 ✕ 在真机上不可
    /// 达、rig 却因「只查存在」判绿。本门按改口径后
    /// 的形态逐项验（定案见 hub-tap-misfire-hunt-
    /// self-20261113 与 hub-layout-overflow 报告）：
    /// - 点头像开枢纽：页头 ✕ 与分享钮完整在屏内；
    /// - §434 后枢纽身份头下有「选择模型」入口
    ///   （用户 2026-11-24 亲点恢复，复用聊天页同
    ///   一选择器；旧「无模型入口」口径作废）；
    /// - 枢纽内不存在目录行（抽查目录深处三 id）；
    /// - 段集由注册表动态渲染（§434）：必达＝工作/
    ///   身份（锚格）；审核/电脑随能力回读长格，演
    ///   示装配里缺席不算违规、在场则须可达且切段
    ///   后页头不失；末段（身份）内容区可滚到底且
    ///   页头不失。
    func testHubLayoutWithFullCatalog() throws {
        var lines: [String] = []
        var violations: [String] = []
        let app = XCUIApplication()
        app.launchArguments = ["-odDemoMode"]
        app.launch()
        defer { app.terminate() }

        let capsuleEl = app.buttons["topbar.identityCapsule"]
        guard capsuleEl.waitForExistence(timeout: 30)
        else {
            emit(["VERDICT=HUB-LAYOUT-NOT-UP"])
            XCTFail("顶簇胶囊未在演示装配里出现")
            return
        }
        let win = app.windows.firstMatch.frame

        // 点胶囊中心（与派发门同点法，生产装配；
        // 独立头像钮退役后开枢纽的唯一入口）
        let origin = app.windows.firstMatch.coordinate(
            withNormalizedOffset: CGVector(dx: 0, dy: 0)
        )
        let capsuleFrame = capsuleEl.frame
        origin.withOffset(CGVector(
            dx: capsuleFrame.midX, dy: capsuleFrame.midY
        )).tap()

        // 枢纽升起判据＝✕ 在屏内出现（在屏语义，见
        // hubCloseButton）；旧溢出形态下 ✕ 永不达标
        var close = hubCloseButton(app)
        let hubDeadline = Date().addingTimeInterval(8)
        while close == nil, Date() < hubDeadline {
            Thread.sleep(forTimeInterval: 0.25)
            close = hubCloseButton(app)
        }
        guard let close else {
            emit(["VERDICT=HUB-LAYOUT-FAIL",
                  "violations=枢纽 ✕ 未在屏内出现（页头疑不可达）"])
            XCTFail("枢纽打开后 ✕ 未在屏内出现")
            return
        }
        lines.append("hubClose=\(fmt(close.frame)) win=\(fmt(win))")

        // 页头另一件：分享钮与 ✕ 同在页头行（ShareLink
        // 在 AX 树里的元素类型不稳定，探针不限类型按标
        // 签查；首轮 CI 实证 app.buttons 查不到它）。
        // 标签须三语并查：该文案在 Localizable.xcstrings
        // 里有正式译文（en "Share agent card"／zh-Hant
        // 「分享智慧代理名片」），CI 为 en 环境时 AX 标
        // 签只剩英文——run 43401214968 唯一违规即栽于
        // 此（shareKin=[]，与「取消→Cancel」同型坑）。
        // 装配 0.50.29 探针稳健化：只动测试、不动产品码
        let shareLabels = ["分享智能体名片", "分享智慧代理名片",
                           "Share agent card"]
        let share = app.descendants(matching: .any).matching(
            NSPredicate(format: "label IN %@", shareLabels)
        ).firstMatch
        if share.waitForExistence(timeout: 5), share.isHittable,
           isFullyOnScreen(share.frame, in: win) {
            lines.append("shareButton=\(fmt(share.frame))")
        } else {
            violations.append("页头分享钮不在屏内")
            // 失败路径诊断：树里带「分享/Share」的标签都长什么样
            let kin = app.descendants(matching: .any).matching(
                NSPredicate(format:
                    "label CONTAINS '分享' OR label CONTAINS[c] 'Share'"))
            var labels: [String] = []
            for i in 0..<min(kin.count, 5) {
                labels.append(kin.element(boundBy: i).label)
            }
            lines.append("shareKin=\(labels)")
        }

        // §434 模型入口（用户 2026-11-24 亲点）：
        // 身份头下、分段条上应有「选择模型」入口，
        // 点开是与聊天页胶囊同一套选择器；旧「枢纽
        // 内无模型入口」断言（结构归位包口径）作废
        let entry = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH '选择模型'")
        ).firstMatch
        if entry.waitForExistence(timeout: 5), entry.isHittable {
            lines.append("modelEntry=\\(fmt(entry.frame))")
        } else {
            violations.append("枢纽内缺 §434 选择模型入口")
        }
        // §434 push 全页：底栏应被推页盖住/隐藏
        // （软留痕：环境差异大，只记不断言）
        lines.append("tabBarExistsWhileHubOpen="
            + "\(app.tabBars.firstMatch.exists)")

        // 枢纽内不存在目录行：三 id 只可能以目录行
        // 形态出现在枢纽里（非当前模型、选择面未开）
        for probe in ["dbrx-instruct", "qwen-3-max", "mixtral-8x22b"] {
            let rows = app.buttons.matching(
                NSPredicate(format: "label CONTAINS[c] %@", probe)
            )
            if rows.count > 0 {
                violations.append(
                    "枢纽内出现目录行 \(probe)×\(rows.count)")
            }
        }


        // §434 注册表段集：锚格（工作/身份）必达；
        // 能力格（审核/电脑）随真回读长格——演示装
        // 配缺席不违规，在场则须可达且页头不失
        for name in ["工作", "身份"] {
            let seg = segmentButton(app, name)
            if seg.waitForExistence(timeout: 4), seg.isHittable {
                seg.tap()
                Thread.sleep(forTimeInterval: 0.4)
                if hubCloseButton(app) == nil {
                    violations.append("切到「\(name)」段后页头 ✕ 不在屏内")
                }
            } else {
                violations.append("锚格分段「\(name)」不可达")
            }
        }
        var optionalPresent: [String] = []
        for name in ["审核", "电脑"] {
            let seg = segmentButton(app, name)
            if seg.waitForExistence(timeout: 2), seg.isHittable {
                optionalPresent.append(name)
                seg.tap()
                Thread.sleep(forTimeInterval: 0.4)
                if hubCloseButton(app) == nil {
                    violations.append("切到「\(name)」段后页头 ✕ 不在屏内")
                }
            }
        }
        lines.append("optionalSegmentsPresent="
            + optionalPresent.joined(separator: ","))
        // 回身份段做末段滚动验收（与旧口径同落点）
        let identitySeg = segmentButton(app, "身份")
        if identitySeg.waitForExistence(timeout: 4),
           identitySeg.isHittable {
            identitySeg.tap()
            Thread.sleep(forTimeInterval: 0.4)
        }

        // 末段（身份）内容区滚到底：探针文本（分段
        // 控件下方首个静态文本）帧位移停稳＝到底；
        // 无可滚内容（空态）时位移恒零、同判到底
        var lastY = segmentProbeText(app)?.frame.minY ?? -1
        var stable = 0
        for _ in 0..<12 {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.35)
            let y = segmentProbeText(app)?.frame.minY ?? lastY
            if abs(y - lastY) < 1 {
                stable += 1
                if stable >= 2 { break }
            } else {
                stable = 0
            }
            lastY = y
        }
        lines.append("scrollBottom lastProbeY=\(Int(lastY))")
        if hubCloseButton(app) == nil {
            violations.append("末段滚到底后页头 ✕ 不在屏内")
        }

        // 收尾：✕ 关枢纽回聊天
        hubCloseButton(app)?.tap()
        let backDeadline = Date().addingTimeInterval(5)
        while !capsuleEl.isHittable, Date() < backDeadline {
            Thread.sleep(forTimeInterval: 0.25)
        }
        if !capsuleEl.isHittable {
            violations.append("✕ 关枢纽后未回到聊天")
        }

        lines.append("violations=\(violations.count) "
            + violations.joined(separator: "; "))
        lines.append("HUB-LAYOUT-VERDICT="
            + (violations.isEmpty ? "PASS" : "FAIL"))
        emit(lines)
        if !violations.isEmpty {
            XCTFail("枢纽布局回归有误："
                + violations.joined(separator: "; "))
        }
    }

    /// 分段控件项查找（segmented 作用域优先，回落
    /// 全局按钮）：段以 Label 标题为无障碍标签
    private func segmentButton(
        _ app: XCUIApplication, _ name: String
    ) -> XCUIElement {
        let scoped = app.segmentedControls.buttons[name]
        if scoped.exists { return scoped }
        return app.buttons[name]
    }

    /// 段内容探针：分段控件下缘以下首个有宽度的静
    /// 态文本（页头文本在控件之上、天然排除）
    private func segmentProbeText(
        _ app: XCUIApplication
    ) -> XCUIElement? {
        let picker = app.segmentedControls.firstMatch
        let floorY = picker.exists ? picker.frame.maxY : 0
        return app.staticTexts.allElementsBoundByIndex.first {
            $0.frame.minY > floorY + 4 && $0.frame.width > 0
        }
    }

    // MARK: - 呈现探测与关闭

    /// 枢纽 ✕ 钮查找（2026-11-13 在屏语义改版）：旧版
    /// 按标签查到「存在」即认——枢纽布局溢出时 ✕ 被
    /// 顶到 y≈−1500 仍 exists、照样判绿（rig 盲区定
    /// 案，见 hub-tap-misfire-hunt-self-20261113）。
    /// 现口径：存在＋可点＋AX 帧完整落在窗口内，三
    /// 者缺一不算找到；回落的几何启发式同样先过在
    /// 屏闸、再看位置/尺寸
    private func hubCloseButton(_ app: XCUIApplication) -> XCUIElement? {
        let win = app.windows.firstMatch.frame
        // 中枢关闭按钮应位于左上方。
        for label in ["关闭", "Close"] {
            let el = app.buttons[label]
            if el.exists, el.isHittable,
               isFullyOnScreen(el.frame, in: win),
               el.frame.minX < 70, el.frame.minY < 140,
               el.frame.width <= 44, el.frame.width > 0 {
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

    /// 在屏语义：帧非空且四边完整落在窗口内（1pt 容差）
    private func isFullyOnScreen(
        _ frame: CGRect, in win: CGRect
    ) -> Bool {
        frame.width > 0 && frame.height > 0
            && frame.minX >= win.minX - 1 && frame.minY >= win.minY - 1
            && frame.maxX <= win.maxX + 1 && frame.maxY <= win.maxY + 1
    }

    /// 带面落定等待：呈现往返（尤其抽屉关闭动画）
    /// 后前景帧仍在移动，按静止帧算的下一点位会打
    /// 空，胶囊帧连续两读不变
    /// 才算落定，上限 4s
    private func settleBand(
        _ app: XCUIApplication, capsuleEl: XCUIElement
    ) {
        var last = capsuleEl.frame
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            let now = capsuleEl.frame
            if now == last { return }
            last = now
        }
    }

    /// 抽屉行（任一可命中的会话行＝抽屉已开的信
    /// 号；抽屉关时行在屏外、不可命中）
    private func drawerRow(
        _ app: XCUIApplication
    ) -> XCUIElement? {
        let rows = app.buttons.matching(
            NSPredicate(
                format: "identifier BEGINSWITH 'drawer.row.'"))
        return rows.allElementsBoundByIndex.first {
            $0.isHittable
        }
    }

    /// 仅中枢和抽屉可以从聊天页顶栏打开。
    private func awaitSurface(
        _ app: XCUIApplication, expect: Expect
    ) -> String {
        let capsuleEl = app.buttons["topbar.identityCapsule"]
        let deadline = Date().addingTimeInterval(
            expect == .none ? 1.8 : 6
        )
        while Date() < deadline {
            if !capsuleEl.isHittable, hubCloseButton(app) != nil {
                return "hub"
            }
            if drawerRow(app) != nil { return "drawer" }
            Thread.sleep(forTimeInterval: 0.25)
        }
        if !capsuleEl.isHittable, hubCloseButton(app) != nil {
            return "hub"
        }
        if drawerRow(app) != nil { return "drawer" }
        return "none"
    }

    private func dismissSurfaces(_ app: XCUIApplication) {
        let capsuleEl = app.buttons["topbar.identityCapsule"]
        // 枢纽：点页头 ✕（生产自带关闭口）
        if !capsuleEl.isHittable, let close = hubCloseButton(app) {
            close.tap()
            let deadline = Date().addingTimeInterval(5)
            while !capsuleEl.isHittable, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        // 抽屉：点露出窄条关闭（容器自带关闭口，
        // ContentView 沿革「点露出窄条关」）。不点
        // 不点会话行关抽屉（旁聊行会切会话）；窄条
        // 点不通时退左拖页卡跟手关
        if drawerRow(app) != nil {
            let win = app.windows.firstMatch.frame
            let origin = app.windows.firstMatch.coordinate(
                withNormalizedOffset: CGVector(dx: 0, dy: 0))
            origin.withOffset(CGVector(
                dx: win.width * 0.93, dy: win.height * 0.5)).tap()
            var deadline = Date().addingTimeInterval(3)
            while drawerRow(app) != nil, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.25)
            }
            if drawerRow(app) != nil {
                let start = origin.withOffset(CGVector(
                    dx: win.width * 0.75, dy: win.height * 0.5))
                let end = origin.withOffset(CGVector(
                    dx: win.width * 0.2, dy: win.height * 0.5))
                start.press(forDuration: 0.1, thenDragTo: end)
                deadline = Date().addingTimeInterval(5)
                while drawerRow(app) != nil, Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
        }
    }

    // MARK: - 点位计划（预注册）

    private func planPoints() -> [TapPoint] {
        [
            // 头像域五点（2026-12-05 口径更新）：胶囊
            // 整件一枚命中域（头像圆＋名牌同属身份胶
            // 囊钮），头像域内点与名牌域同升枢纽——单
            // 件顶簇的单动作口径
            TapPoint(name: "AVA-C", expect: .hub) { f in
                CGPoint(x: f.avatar.midX, y: f.avatar.midY)
            },
            TapPoint(name: "AVA-L", expect: .hub) { f in
                CGPoint(x: f.avatar.minX + 5, y: f.avatar.midY)
            },
            TapPoint(name: "AVA-R", expect: .hub) { f in
                CGPoint(x: f.avatar.maxX - 5, y: f.avatar.midY)
            },
            TapPoint(name: "AVA-T", expect: .hub) { f in
                CGPoint(x: f.avatar.midX, y: f.avatar.minY + 5)
            },
            // 头像底缘内点：底上 12 仍在整件命中域内
            TapPoint(name: "AVA-B", expect: .hub) { f in
                CGPoint(x: f.avatar.midX, y: f.avatar.maxY - 12)
            },
            TapPoint(name: "CAP-C", expect: .hub) { f in
                CGPoint(x: f.capsule.midX, y: f.capsule.midY)
            },
            TapPoint(name: "CAP-L", expect: .hub) { f in
                CGPoint(x: f.capsule.minX + 6, y: f.capsule.midY)
            },
            TapPoint(name: "CAP-R", expect: .hub) { f in
                CGPoint(x: f.capsule.maxX - 6, y: f.capsule.midY)
            },
            TapPoint(name: "DRAWER-C", expect: .drawer) { f in
                CGPoint(x: f.drawer.midX, y: f.drawer.midY)
            },
            TapPoint(name: "TRAILING", expect: .none) { f in
                CGPoint(x: f.rightEdge, y: f.drawer.midY)
            },
            // 死带：钮与胶囊同带的横向间隙中点（左
            // 右，取胶囊带高）与头像顶上——命中域互
            // 不融接的构造判据，任何面都不许升
            TapPoint(name: "GAP-L", expect: .none) { f in
                CGPoint(
                    x: (f.drawer.maxX + f.capsule.minX) / 2,
                    y: f.capsule.midY)
            },
            TapPoint(name: "GAP-R", expect: .none) { f in
                CGPoint(
                    x: (f.capsule.maxX + f.rightEdge) / 2,
                    y: f.capsule.midY)
            },
            // 顶死带：整件命中域上探约 6–10pt（探针
            // 实证帧顶上 6 仍升枢纽、帧顶上 14 不
            // 升），死点取帧顶上 14
            TapPoint(name: "GAP-TOP", expect: .none) { f in
                CGPoint(x: f.avatar.midX, y: f.avatar.minY - 14)
            },
        ]
    }

    private func fmt(_ rect: CGRect) -> String {
        String(
            format: "(%.0f,%.0f %.0f×%.0f)",
            rect.minX, rect.minY, rect.width, rect.height
        )
    }

    private func emit(_ lines: [String]) {
        let text = lines.joined(separator: "\n")
        print("TOPBAR-TAP-BEGIN")
        print(text)
        print("TOPBAR-TAP-END")
        let attachment = XCTAttachment(string: text)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
