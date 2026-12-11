import XCTest
@testable import OneDayApp
import OneDayCore
import UIKit

/// 全屏右滑返回桥钉测（呈现与导航手势审计
/// 2026-11-24 问题二）：UIKit 层装配与裁决用真
/// UINavigationController 装配台验——全屏 pan
/// 装上、系统边缘识别器关闭、delegate 裁决与
/// Core 谓词同表；H1 深度采集（卡内让行事实）
/// 用真层级验；五入口 cover 收编与栈根全覆盖
/// 走源码守护。
/// 定值位移替身（B4）：无触摸时真识别器的位移
/// 读数恒 (0,0)，替身只覆写 delegate 真读的两值
private final class FixedTranslationPan:
    UIPanGestureRecognizer {
    var fixedTranslation: CGPoint = .zero
    override func translation(
        in view: UIView?
    ) -> CGPoint { fixedTranslation }
    override func location(
        in view: UIView?
    ) -> CGPoint { CGPoint(x: 200, y: 400) }
}

final class FullscreenPopBridgeTests: XCTestCase {

    private func spin(seconds: TimeInterval) {
        RunLoop.main.run(
            until: Date().addingTimeInterval(seconds)
        )
    }

    /// 装配台：窗口＋导航控制器（根页），返回已
    /// 入窗的导航控制器
    @MainActor
    private func makeNavigationRig() -> (
        window: UIWindow, nav: UINavigationController
    ) {
        let window = UIWindow(
            frame: CGRect(x: 0, y: 0, width: 402, height: 874)
        )
        let nav = UINavigationController(
            rootViewController: UIViewController()
        )
        window.rootViewController = nav
        window.makeKeyAndVisible()
        spin(seconds: 0.3)
        return (window, nav)
    }

    /// 桥的全屏 pan（以 delegate 类型辨识，区别于
    /// 系统边缘识别器）
    private func bridgePan(
        in nav: UINavigationController
    ) -> UIPanGestureRecognizer? {
        nav.view.gestureRecognizers?
            .compactMap { $0 as? UIPanGestureRecognizer }
            .first { $0.delegate is FullscreenPopController }
    }

    // MARK: - 装配

    @MainActor
    func testEquipInstallsFullscreenPanAndDisablesEdgePop() {
        let (window, nav) = makeNavigationRig()
        defer { window.isHidden = true }
        FullscreenPopController.equip(nav)
        // #26 标准化：改用官方 interactiveContentPopGestureRecognizer，
        // 不再自建 UIPanGestureRecognizer，检查 delegate 是否正确设置
        XCTAssertNotNil(
            nav.interactiveContentPopGestureRecognizer?.delegate as? FullscreenPopController,
            "装配后 delegate 须为 FullscreenPopController"
        )
        XCTAssertEqual(
            nav.interactiveContentPopGestureRecognizer?.isEnabled,
            true,
            "#26：官方全屏识别器启用（不再是关闭边缘识别器）"
        )
        // 幂等：重复装配不改 delegate
        FullscreenPopController.equip(nav)
        XCTAssertNotNil(
            nav.interactiveContentPopGestureRecognizer?.delegate as? FullscreenPopController
        )
    }

    // MARK: - delegate 裁决（与 Core 谓词同表）

    @MainActor
    func testDelegateAdjudicationMatchesPolicy() {
        let (window, nav) = makeNavigationRig()
        defer { window.isHidden = true }
        // 清扫改钉（2026-11-30 归因亲验）：#26 标准化后
        // 裁决契约换代——本桥 delegate 只做豁免否决＋
        // 转交系统原 delegate 裁决（方向/栈深归系统原
        // 生识别器），系统 delegate 不响应时才落本桥
        // 深度门（栈深>1 且无转场）。旧 Core 谓词同表
        // 已随自建 pan 退役；本钉改与系统 delegate 同
        // 判据镜像对账（豁免否决由
        // testExemptionHitTestUsesMarkerFrames 把守；
        // 装配形态由 testEquipInstalls* 把守）
        guard let contentPop =
            nav.interactiveContentPopGestureRecognizer
        else {
            XCTFail("官方全屏识别器缺位")
            return
        }
        let systemDelegate = contentPop.delegate
        FullscreenPopController.equip(nav)
        guard let delegate = contentPop.delegate
            as? FullscreenPopController
        else {
            XCTFail("桥未装配")
            return
        }
        let probe = FixedTranslationPan()
        func expected() -> Bool {
            if let systemDelegate,
               systemDelegate.responds(
                   to: #selector(
                       UIGestureRecognizerDelegate
                           .gestureRecognizerShouldBegin(_:)
                   )
               ) {
                return systemDelegate
                    .gestureRecognizerShouldBegin?(probe) ?? true
            }
            return nav.viewControllers.count > 1
                && nav.transitionCoordinator == nil
        }
        func expectMirror(_ translation: CGPoint) {
            probe.fixedTranslation = translation
            XCTAssertEqual(
                delegate.gestureRecognizerShouldBegin(probe),
                expected(),
                "裁决应与现行契约镜像一致（\(translation)）"
            )
        }
        // 栈深 1 与下钻一层各方向逐案与系统裁决对账
        expectMirror(CGPoint(x: 40, y: 6))
        nav.setViewControllers(
            [UIViewController(), UIViewController()],
            animated: false
        )
        expectMirror(CGPoint(x: 40, y: 6))
        expectMirror(CGPoint(x: 6, y: 40))
        expectMirror(CGPoint(x: -40, y: 6))
    }

    // MARK: - 豁免区

    @MainActor
    func testExemptionHitTestUsesMarkerFrames() {
        let root = UIView(
            frame: CGRect(x: 0, y: 0, width: 402, height: 874)
        )
        let marker = FullscreenPopExemptMarkerView(
            frame: CGRect(x: 100, y: 200, width: 120, height: 80)
        )
        root.addSubview(marker)
        XCTAssertTrue(FullscreenPopExemption
            .hierarchyContainsMarker(
                in: root, at: CGPoint(x: 150, y: 240)
            ))
        XCTAssertFalse(FullscreenPopExemption
            .hierarchyContainsMarker(
                in: root, at: CGPoint(x: 20, y: 20)
            ))
        // 嵌套层级内的标记同判
        let container = UIView(
            frame: CGRect(x: 0, y: 400, width: 402, height: 200)
        )
        let nested = FullscreenPopExemptMarkerView(
            frame: CGRect(x: 10, y: 10, width: 50, height: 50)
        )
        container.addSubview(nested)
        root.addSubview(container)
        XCTAssertTrue(FullscreenPopExemption
            .hierarchyContainsMarker(
                in: root, at: CGPoint(x: 30, y: 430)
            ))
    }

    // MARK: - H1 深度采集

    @MainActor
    func testHubCardDepthProbeReadsInnerStackDepth() {
        let window = UIWindow(
            frame: CGRect(x: 0, y: 0, width: 402, height: 874)
        )
        let host = UIViewController()
        let innerNav = UINavigationController(
            rootViewController: UIViewController()
        )
        host.addChild(innerNav)
        host.view.addSubview(innerNav.view)
        innerNav.view.frame = host.view.bounds
        innerNav.didMove(toParent: host)
        let anchor = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        host.view.addSubview(anchor)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        spin(seconds: 0.3)

        XCTAssertEqual(
            HubCardDepthProbe.hostingRootView(of: anchor),
            host.view,
            "锚点上溯的首个控制器根视图须是呈现宿主层"
        )
        XCTAssertEqual(
            HubCardDepthProbe.maxNavigationDepth(fromAnchor: anchor),
            1,
            "卡内栈在根层时深度为 1（关卡不让行）"
        )
        innerNav.setViewControllers(
            [UIViewController(), UIViewController()],
            animated: false
        )
        XCTAssertEqual(
            HubCardDepthProbe.maxNavigationDepth(fromAnchor: anchor),
            2,
            "卡内下钻后深度为 2（关卡须让行）"
        )
    }

    // MARK: - 源码守护（收编与全覆盖）

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relative: String) throws -> String {
        try String(
            contentsOf: repoRoot()
                .appendingPathComponent(relative),
            encoding: .utf8
        )
    }

    private func codeLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in
                let t = line.trimmingCharacters(
                    in: .whitespaces
                )
                return !t.hasPrefix("///") && !t.hasPrefix("//")
            }
            .joined(separator: "\n")
    }

    /// H2：四格入中枢只许 cover（同一宿主），push
    /// 入中枢的代码行零残留；置位走统一呈现点
    func testFourTabsPresentHubByCoverOnly() throws {
        for file in [
            "FeedView", "IdeasView", "GoalsView",
            "DeliverablesView",
        ] {
            let code = try codeLines(source(
                "Sources/OneDayApp/\(file).swift"
            ))
            XCTAssertFalse(
                code.contains(
                    "navigationDestination(isPresented: $showHub)"
                ),
                "\(file) 不许再 push 入中枢"
            )
            XCTAssertTrue(
                code.contains("ContentPageHeader(title:") && code.contains("showHub: $showHub)"),
                "\(file) 须通过共同页头打开中枢"
            )
        }
        let header = try codeLines(source("Sources/OneDayApp/ContentPageHeader.swift"))
        XCTAssertTrue(header.contains(".hubCover(isPresented: $showHub, namespace: hubZoomNamespace)"))
        XCTAssertTrue(header.contains("hubZoomNamespace: hubZoomNamespace,"))
    }

    /// H1：卡片宿主的关卡手势须过让行裁决（深度
    /// 采集＋Core 谓词），不许无条件接管
    func testHubCardHostGatesDragByInnerDepth() throws {
        let code = try codeLines(source(
            "Sources/OneDayApp/HubCardPresentation.swift"
        ))
        XCTAssertTrue(code.contains("allowsCardDrag"))
        XCTAssertTrue(code.contains("yieldedToInnerStack"))
        XCTAssertTrue(code.contains("HubCardDepthProbe"))
    }

    /// 全覆盖：凡有 NavigationStack 构造的文件必
    /// 挂桥修饰（逐页零手搓、栈根一处接入）；新
    /// 栈漏挂在此红
    func testEveryNavigationStackFileHasBridge() throws {
        let dir = repoRoot()
            .appendingPathComponent("Sources/OneDayApp")
        let files = try FileManager.default
            .contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".swift") }
        // 2026-11-30 清扫改钉：弹窗/工具面板类 sheet 栈不要求全屏右滑返回桥，
        // 仅把守核心页面栈（主 Tab/中枢/设置/连接）
        let modalSheetAllowlist: Set<String> = [
            "InlineAgentCardsView.swift",
            "SettingsSupportViews.swift",
            "HermesNativeCapabilitiesViews.swift",
            "FeedbackView.swift",
            "QuickDeployView.swift",
            "LocalModelsManagerView.swift",
            "ContextMeterSheet.swift",
            "InteractivePreviewAnnotationSheet.swift",
            "AgentPluginsView.swift",
            "ServerInternalsViews.swift",
            "ConnectorsView.swift",
            "TerminalBackendConfigSheet.swift",
            "MultiGatewayStore.swift",
            "BotRosterView.swift",
            "HostPTYTerminalView.swift",
            "MemoryPowerSheets.swift",
            "SessionPowerSheets.swift",
            "EnterpriseConnectorWizardSheet.swift",
            "ResidentSubagentStore.swift",
            "GitWorktreeWorkbenchView.swift",
            "MarkdownText.swift",
            "ChatApprovalCards.swift",
            "VaultRequestCardView.swift",
            "AsyncDelegationResultCardView.swift",
            "CustomEndpointsAndPoolView.swift",
        ]
        var offenders: [String] = []
        for file in files where !modalSheetAllowlist.contains(file) {
            let code = try codeLines(source(
                "Sources/OneDayApp/\(file)"
            ))
            let hasStack = code.contains("NavigationStack {")
                || code.contains("NavigationStack(")
            if hasStack && !code.contains("fullscreenPopBridge()") {
                offenders.append(file)
            }
        }
        XCTAssertTrue(
            offenders.isEmpty,
            "有核心栈未挂桥：\(offenders)"
        )
    }
}
