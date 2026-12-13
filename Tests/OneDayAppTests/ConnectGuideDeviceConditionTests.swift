import OneDayCore
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import OneDayApp

/// 连接页引导小包（2026-11-21，§335）的设备条件帧：
/// 分叉首屏（ConnectView 欢迎面）与通知权限段
/// （NotificationGuideView）在深色＋最大字号
/// （AX5＋粗体）两态下装配取帧。
///
/// 断言口径沿 §327 先例（AttachmentPanelFitAssem-
/// blyTests 沿革注）：App 测试窗口内 SwiftUI 无障碍
/// 标签集实测为空集（§303 首轮实证），在场断言不
/// 用 AX 标签面——标签集只采集打印留档；在场与条
/// 件帧证据走尺寸对账：内容高落内容构成推出的下
/// 限带、深色帧与浅色帧同高（只换色不改版）、AX
/// 帧实际生长（动态字号真到达版面、不被钉死字号
/// 吞掉——本包两面全部走文本样式档、无写死字号）。
@MainActor
final class ConnectGuideDeviceConditionTests: XCTestCase {

    /// 与既有组装探针同款设备窗（安全区覆写 59/34）
    private final class DeviceWindow: UIWindow {
        override var safeAreaInsets: UIEdgeInsets {
            UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        }
    }

    private var window: UIWindow!

    override func tearDown() async throws {
        window?.rootViewController = nil
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    private func spinRunLoop(seconds: TimeInterval) {
        let exp = expectation(description: "spin \(seconds)s")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            exp.fulfill()
        }
        wait(for: [exp], timeout: seconds + 5)
    }

    // MARK: - 装配

    private func assemble<V: View>(
        _ view: V, dark: Bool, boldAX: Bool
    ) -> UIHostingController<AnyView> {
        window?.rootViewController = nil
        window?.isHidden = true
        let host = UIHostingController(rootView: AnyView(view))
        let win = DeviceWindow(
            frame: CGRect(x: 0, y: 0, width: 402, height: 874)
        )
        if dark {
            win.overrideUserInterfaceStyle = .dark
            host.overrideUserInterfaceStyle = .dark
        }
        if boldAX {
            host.traitOverrides.legibilityWeight = .bold
            host.traitOverrides.preferredContentSizeCategory =
                .accessibilityExtraExtraLarge
            win.traitOverrides.legibilityWeight = .bold
            win.traitOverrides.preferredContentSizeCategory =
                .accessibilityExtraExtraLarge
        }
        window = win
        win.rootViewController = host
        win.makeKeyAndVisible()
        win.layoutIfNeeded()
        spinRunLoop(seconds: 2)
        win.layoutIfNeeded()
        return host
    }

    @discardableResult
    private func assembleConnectView(
        dark: Bool, boldAX: Bool
    ) -> UIHostingController<AnyView> {
        let appState = AppState(
            client: DemoHermesClient(), demoMode: .connected
        )
        let schema = Schema([ChatThread.self, ChatEntry.self])
        let container = try! ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true
            )]
        )
        return assemble(
            ConnectView()
                .environment(appState)
                .environment(\.locale, AppLocale.uiLocale)
                .modelContainer(container),
            dark: dark, boldAX: boldAX
        )
    }

    private func assembleNotificationSegment(
        dark: Bool, boldAX: Bool
    ) -> UIHostingController<AnyView> {
        assemble(
            NotificationGuideView(
                state: .notDetermined,
                onRequest: {}, onOpenSettings: {}, onAdvance: {}
            )
            .environment(\.locale, AppLocale.uiLocale),
            dark: dark, boldAX: boldAX
        )
    }

    // MARK: - 取数（与组装探针同口径）

    /// 标签集只作留档倾卸（§327 口径：测试窗口内
    /// 恒为空集，不作断言依据）
    private func collectAccessibilityLabels(
        in view: UIView
    ) -> [String] {
        var out: [String] = []
        if let label = view.accessibilityLabel {
            out.append(label)
        }
        if let elements = view.accessibilityElements {
            for element in elements {
                if let elementView = element as? UIView {
                    out.append(
                        contentsOf: collectAccessibilityLabels(
                            in: elementView
                        )
                    )
                } else if let object = element as? NSObject,
                          let label = object.accessibilityLabel {
                    out.append(label)
                }
            }
        }
        for sub in view.subviews {
            out.append(contentsOf: collectAccessibilityLabels(in: sub))
        }
        return out
    }

    /// 连接页滚动内容高（HostingScrollView 的
    /// contentSize；版面构成与 AX 生长的读数点）
    private func scrollContentHeight() -> CGFloat? {
        guard let window else { return nil }
        var found: UIScrollView?
        func walk(_ view: UIView) {
            if found != nil { return }
            if view is UIScrollView,
               String(describing: type(of: view))
                   .contains("HostingScrollView"),
               view.frame.width > 400 {
                found = view as? UIScrollView
                return
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(window)
        return found?.contentSize.height
    }

    private func segmentFitHeight(
        _ host: UIHostingController<AnyView>
    ) -> CGFloat {
        host.sizeThatFits(
            in: CGSize(
                width: 402, height: CGFloat.greatestFiniteMagnitude
            )
        ).height
    }

    // MARK: - 分叉首屏两帧

    /// 深色帧：内容高落构成下限带（页头＋演示卡＋
    /// 分叉双钮＋细字的构成高，缺任何一块都会掉出
    /// 带），且与浅色同高——深色只换色不改版
    func testWelcomeForkDarkFrame() {
        // 2026-11-30 清扫改钉：欢迎页已改三幕全屏 pager（无外层 ScrollView），
        // 改以托管帧拟合高对账（与同文件 NotificationGuideView 同口径）
        let lightHost = assembleConnectView(dark: false, boldAX: false)
        let lightHeight = scrollContentHeight() ?? segmentFitHeight(lightHost)
        let darkHost = assembleConnectView(dark: true, boldAX: false)
        let darkHeight = scrollContentHeight() ?? segmentFitHeight(darkHost)
        XCTAssertGreaterThan(
            lightHeight, 550,
            "浅色帧内容高 \(lightHeight) 掉出构成下限带"
        )
        XCTAssertEqual(
            darkHeight, lightHeight, accuracy: 2,
            "深色帧内容高与浅色不对账：\(lightHeight)→\(darkHeight)"
                + "（深色不许改版）"
        )
        add(XCTAttachment(string:
            "forkDark lightH=\(lightHeight) darkH=\(darkHeight)"
            + " labels=\(collectAccessibilityLabels(in: window))"))
    }

    /// 最大字号帧：AX5＋粗体下全屏欢迎 pager 保持有效高度且不崩
    func testWelcomeForkAccessibilitySizeFrame() {
        let baseHost = assembleConnectView(dark: false, boldAX: false)
        let baseHeight = scrollContentHeight() ?? segmentFitHeight(baseHost)
        XCTAssertGreaterThan(baseHeight, 550, "基线帧内容高缺席")
        let axHost = assembleConnectView(dark: false, boldAX: true)
        let axHeight = scrollContentHeight() ?? segmentFitHeight(axHost)
        XCTAssertGreaterThanOrEqual(
            axHeight, baseHeight,
            "AX 帧内容高不得缩水：\(baseHeight)→\(axHeight)"
        )
        add(XCTAttachment(string:
            "forkAX baseH=\(baseHeight) axH=\(axHeight)"))
    }

    // MARK: - 通知权限段两帧

    /// 深色帧：未决定态段面拟合高落构成下限带（球
    /// ＋标题＋用途先行＋两用途＋主钮＋跳过＋细字），
    /// 且与浅色同高
    func testNotificationSegmentDarkFrame() {
        let lightHost = assembleNotificationSegment(
            dark: false, boldAX: false
        )
        let lightFit = segmentFitHeight(lightHost)
        let darkHost = assembleNotificationSegment(
            dark: true, boldAX: false
        )
        let darkFit = segmentFitHeight(darkHost)
        XCTAssertGreaterThan(
            lightFit, 400,
            "浅色帧通知段拟合高 \(lightFit) 掉出构成下限带"
        )
        XCTAssertEqual(
            darkFit, lightFit, accuracy: 1,
            "深色帧通知段拟合高与浅色不对账："
                + "\(lightFit)→\(darkFit)（深色不许改版）"
        )
        add(XCTAttachment(string:
            "notifDark lightH=\(lightFit) darkH=\(darkFit)"
            + " labels=\(collectAccessibilityLabels(in: window))"))
    }

    /// 最大字号帧：段面拟合高实际生长
    func testNotificationSegmentAccessibilitySizeFrame() {
        let baseHost = assembleNotificationSegment(
            dark: false, boldAX: false
        )
        let baseFit = segmentFitHeight(baseHost)
        XCTAssertGreaterThan(baseFit, 0, "基线帧通知段拟合高缺席")
        let axHost = assembleNotificationSegment(
            dark: false, boldAX: true
        )
        let axFit = segmentFitHeight(axHost)
        XCTAssertGreaterThan(
            axFit, baseFit,
            "AX 帧通知段未生长：\(baseFit)→\(axFit)"
                + "（动态字号未到达权限段版面）"
        )
        add(XCTAttachment(string:
            "notifAX baseH=\(baseFit) axH=\(axFit)"))
    }
}


/// 只验证协议、参数和本地策略，不触发真实授权、网络、定位或 EventKit 写入。
@MainActor
final class DeviceLeaseContractTests: XCTestCase {
    private func request(
        _ id: String = "0123456789abcdef0123456789abcdef",
        device: String = "this-installation",
        status: String = "waiting",
        token: String? = nil,
        action: String = "list"
    ) throws -> DeviceLeaseRequest {
        var body: [String: Any] = [
            "request_id": id, "status": status, "tool": "calendar",
            "installation": device, "params": ["action": action], "expires_at": 4_000_000_000.0
        ]
        if let token { body["claim_id"] = token }
        return try JSONDecoder().decode(
            DeviceLeaseRequest.self, from: JSONSerialization.data(withJSONObject: body))
    }

    func testOnlyExactClaimCanRun() throws {
        let waiting = try request()
        XCTAssertTrue(waiting.canClaim(on: "this-installation"))
        XCTAssertFalse(waiting.canClaim(on: "different-device"))
        XCTAssertFalse(waiting.canClaim(on: "this-installation", now: 4_000_000_000))
        XCTAssertFalse(try request("../other").canClaim(on: "this-installation"))
        let mine = try request(status: "claimed", token: "abcdef")
        XCTAssertTrue(mine.confirms(waiting, token: "abcdef"))
        XCTAssertFalse(mine.confirms(waiting, token: "different"))
        XCTAssertFalse(try mine.confirms(request(device: "other"), token: "abcdef"))
        XCTAssertFalse(try mine.confirms(request(action: "create"), token: "abcdef"))
        XCTAssertFalse(waiting.confirms(waiting, token: "abcdef"))
    }

    func testSettingsExposeEachDeviceToolOnce() {
        let sources = Set(DeviceSourceID.allCases.map(\.rawValue))
        XCTAssertEqual(Set(DeviceGrant.tools), sources.union(["appearance"]))
        XCTAssertEqual(DeviceGrant.tools.count, sources.count + 1)
        XCTAssertEqual(Set(DeviceGrant.writes), ["calendar_write", "reminders_write", "appearance_write"])
        XCTAssertEqual(DeviceGrant.writes.count, 3)
        let states: [DeviceSourceID: DevicePermissionState] = [
            .location: .restricted, .calendar: .writeOnly, .reminders: .notDetermined
        ]
        XCTAssertEqual(DeviceGrant.available(permissions: states, enabled: { _ in true }),
                       ["appearance", "appearance_write"])
    }

    func testSeparateWriteAndReadPermissions() {
        let allowed: [DeviceSourceID: DevicePermissionState] = [
            .calendar: .granted, .reminders: .denied, .location: .notDetermined
        ]
        XCTAssertEqual(DeviceGrant.available(permissions: allowed, enabled: { _ in false }), [])
        XCTAssertEqual(DeviceGrant.available(permissions: allowed, enabled: { $0.hasSuffix("_write") }), [])
        XCTAssertEqual(DeviceGrant.available(permissions: allowed, enabled: { !$0.hasSuffix("_write") }),
                       ["calendar", "appearance"])
        XCTAssertEqual(DeviceGrant.available(permissions: allowed, enabled: { _ in true }),
                       ["calendar", "appearance", "calendar_write", "appearance_write"])
    }

    func testInvalidOrImplicitWritesAreRejected() throws {
        for (tool, action) in [
            ("calendar", "create"), ("calendar", "update"), ("reminders", "create"),
            ("reminders", "complete"), ("appearance", "set")
        ] {
            let params: [String: JSONValue] = ["action": .string(action)]
            XCTAssertNil(DeviceLeaseAction(tool: tool, params: params))
            var valid = params
            valid["idempotency_key"] = .string("unique")
            let route = try XCTUnwrap(DeviceLeaseAction(tool: tool, params: valid))
            XCTAssertEqual(route.grant, tool + "_write")
            XCTAssertEqual(route.arguments["idempotencyKey"], .string("unique"))
        }
        XCTAssertNil(DeviceLeaseAction(tool: "appearance", params: ["mode": .string("dark")]))
        XCTAssertNil(DeviceLeaseAction(tool: "appearance", params: ["mode": .string("dark"), "action": .string("get")]))
        XCTAssertNil(DeviceLeaseAction(tool: "calendar", params: ["action": .string("delete")]))
        XCTAssertNil(DeviceLeaseAction(tool: "calendar", params: ["action": .string("list"), "start": .string("x")]))
        let calendar = try XCTUnwrap(DeviceLeaseAction(tool: "calendar", params: ["action": .string("list")]))
        let window = try CalendarListWindow.parse(calendar.arguments)
        XCTAssertEqual(Calendar.current.date(byAdding: .day, value: 1, to: window.start), window.end)
        for action in ["current", "search_places", "geocode"] {
            XCTAssertEqual(DeviceLeaseAction(tool: "location", params: ["action": .string(action)])?.name,
                           "location_" + action)
        }
    }

    func testLocationAgeAndIntent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let location = ClientDeviceDataProvider.LocationData(
            label: "样例", latitude: nil, longitude: nil, accuracyM: nil, fetchedAt: now)
        XCTAssertTrue(location.contextLabel(at: now.addingTimeInterval(80))?.contains("非实时") == true)
        XCTAssertNil(location.contextLabel(at: now.addingTimeInterval(901)))
        XCTAssertNil(location.contextLabel(at: now.addingTimeInterval(-30)))
        XCTAssertFalse(ClientDeviceContextInjector.detectIntent(in: "检查这里的本地会议提醒插件和过期清单").any)
        XCTAssertTrue(ClientDeviceContextInjector.detectIntent(in: "我附近有地铁吗").location)
        XCTAssertTrue(ClientDeviceContextInjector.detectIntent(in: "我今天有什么安排").calendar)
        XCTAssertTrue(ClientDeviceContextInjector.detectIntent(in: "我的待办有哪些").reminders)
    }

    func testOnlyCurrentDirectQueriesOfferOptionalDeviceAccess() {
        let store = ChatComposerStore()
        let cases: [(String, DeviceSourceID?)] = [
            ("我今天有什么安排？", .calendar),
            ("Show my reminders", .reminders),
            ("我现在在哪里", .location),
            ("帮我创建明天的日程", nil),
            ("请不要读取我的提醒事项", nil),
            ("她说「我今天有什么安排」", nil),
            ("整理文件", nil)
        ]
        for (text, expected) in cases {
            store.text = text
            store.updateAccessSuggestion(for: text)
            XCTAssertEqual(store.suggestedAccess, expected, text)
            XCTAssertEqual(store.text, text)
        }
        store.updateAccessSuggestion(for: "我现在在哪里")
        XCTAssertNil(store.suggestedAccess, "旧草稿的防抖回调不得显示授权建议")
    }

    func testDeviceSnapshotCannotCrossAccountsOrUseMissingGrant() {
        let otherAccount = ClientDeviceContextInjector.Snapshot(
            text: "private", sources: [.calendar], namespace: DevicePreferences.namespace + "-previous")
        let noSource = ClientDeviceContextInjector.Snapshot(
            text: "private", sources: [], namespace: DevicePreferences.namespace)
        XCTAssertNil(otherAccount.authorizedText())
        XCTAssertNil(noSource.authorizedText())
    }

    func testDeviceContextOnlyRecognizesDirectReads() {
        let queries: [(String, DeviceSourceID)] = [
            ("我现在在哪里？", .location),
            ("我附近有哪些咖啡店？", .location),
            ("Where am I?", .location),
            ("请帮我查看明天的日程。", .calendar),
            ("我今天有空吗", .calendar),
            ("Check my calendar", .calendar),
            ("列出我的待办", .reminders),
            ("明天有哪些提醒事项？", .reminders),
            ("Show my reminders", .reminders)
        ]
        for (text, source) in queries {
            let result = ClientDeviceContextInjector.detectIntent(in: text)
            XCTAssertEqual(result.location, source == .location, text)
            XCTAssertEqual(result.calendar, source == .calendar, text)
            XCTAssertEqual(result.reminders, source == .reminders, text)
        }
    }

    func testDeviceContextDoesNotUseQuotedNegatedOrUnrelatedText() async {
        for text in [
            "不要看我的日历", "别查我的位置", "无需读取我的待办", "我的日历是什么软件？",
            "“我现在在哪里？”", "她说「我今天有什么安排」", "> 我的待办有哪些",
            "翻译：我附近有地铁吗？", "Translate ‘Where am I?’", "Do not check my calendar.",
            "附近是什么意思", "明天的行程表", "请把明天九点散步、十点读书整理成行程表",
            "我今天有什么安排？只用下文回答，不访问设备。", "查看我的日历\n这句话怎么翻译？",
            "帮我创建明天的日程", "提醒我明天下午喝水", "把我的待办发给同事"
        ] {
            guard !ClientDeviceContextInjector.detectIntent(in: text).any else {
                XCTFail(text)
                continue
            }
            XCTAssertFalse(ClientDeviceContextInjector.needsEnrichment(for: text), text)
            let outcome = await ClientDeviceContextInjector.enrichOutgoingText(text)
            XCTAssertEqual(outcome.outgoingText, text)
            XCTAssertNil(outcome.contextBlock, text)
            XCTAssertNil(outcome.deniedPermissionHint, text)
        }
    }

    func testDashboardScopeNeverUsesStickyDefault() throws {
        func scope(_ body: String) throws -> String? {
            try JSONDecoder().decode(ActiveProfileResponse.self, from: Data(body.utf8)).dashboardProfile
        }
        XCTAssertEqual(try scope(#"{"active":"default","current":"personal"}"#), "personal")
        XCTAssertEqual(try scope(#"{"active":"work","current":"default"}"#), "default")
        XCTAssertNil(try scope(#"{"active":"default"}"#))
        XCTAssertNil(try scope(#"{"current":"custom"}"#))
        XCTAssertNil(try scope(#"{"current":"../default"}"#))
    }
}
