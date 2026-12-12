import Foundation
import OneDayCore
import XCTest

/// §397 结构钉测：推送准备面的接线形态在源码层把守——
/// 委托安装与 adaptor 在位、RootView 三处同步、登记存
/// 储绝不发授权请求（铁律）、客户端端点字面、就绪面
/// 只渲染 Core 报告。行为终判（真机收到真推送）属批
/// 4b 验收门，不在本套冒充
final class PushPrepStructureTests: XCTestCase {

    private func source(
        _ relativePath: String
    ) throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let url = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testAppInstallsDelegateAndAdaptor() throws {
        let app = try source("Sources/OneDayApp/OneDayApp.swift")
        XCTAssertTrue(
            app.contains("NotificationCenterDelegate.install()")
        )
        XCTAssertTrue(
            app.contains(
                "UIApplicationDelegateAdaptor(PushAppDelegate.self)"
            )
        )
    }

    func testRootViewSynchronizesPushRegistration() throws {
        let app = try source("Sources/OneDayApp/AppState.swift")
        XCTAssertTrue(app.contains("await pushRegistration.synchronize(appState: self)"))
        let settings = try source("Sources/OneDayApp/NotificationSettingsView.swift")
        XCTAssertTrue(settings.contains("PushReadinessView(store: appState.pushRegistration)"))
    }

    func testStoreNeverRequestsAuthorization() throws {
        let store = try source(
            "Sources/OneDayApp/PushRegistrationStore.swift"
        )
        // 查调用形态（带括号）：注释里点名此词是口径
        // 说明、不算调用；真调用必带括号收不住
        XCTAssertFalse(store.contains("requestAuthorization("))
        XCTAssertTrue(store.contains("readSystemState"))
        XCTAssertTrue(
            store.contains("registerForRemoteNotifications")
        )
        XCTAssertTrue(store.contains("recordToken"))
    }

    func testDelegatePresentsAndRoutes() throws {
        let delegate = try source(
            "Sources/OneDayApp/NotificationCenterDelegate.swift"
        )
        XCTAssertTrue(delegate.contains("willPresent"))
        XCTAssertTrue(delegate.contains("interruptionLevel"))
        XCTAssertTrue(
            delegate.contains("PushNotificationRouteResolver")
        )
    }

    func testClientEndpointAndAppStateWiring() throws {
        // #37 模块化拆分后 HermesClient push 端点在 AdminAndOps 扩展
        let mainClient = try source("Sources/OneDayApp/HermesClient.swift")
        let adminOpsClient = try source("Sources/OneDayApp/HermesClient+AdminAndOps.swift")
        let client = mainClient + "\n" + adminOpsClient
        XCTAssertTrue(client.contains("HodiePluginRoutes.registerPush("))
        XCTAssertTrue(client.contains("HodiePluginRoutes.removePush("))
        let installation = UUID()
        let path = "/api/plugins/oneday/push/devices/" + installation.uuidString
        XCTAssertEqual(HodiePluginRoutes.registerPush(installation).path, path)
        XCTAssertEqual(HodiePluginRoutes.registerPush(installation).method, "PUT")
        XCTAssertEqual(HodiePluginRoutes.removePush(installation).path, path)
        XCTAssertEqual(HodiePluginRoutes.removePush(installation).method, "DELETE")
        XCTAssertTrue(client.contains("pushEndpointNotReady"))
        let appState = try source(
            "Sources/OneDayApp/AppState.swift"
        )
        XCTAssertTrue(
            appState.contains(
                "let pushRegistration = PushRegistrationStore()"
            )
        )
    }

    func testReadinessViewRendersCoreReportOnly() throws {
        let view = try source(
            "Sources/OneDayApp/PushReadinessView.swift"
        )
        XCTAssertTrue(view.contains("readinessReport"))
        XCTAssertTrue(view.contains("PushReadinessRow.Tone"))
    }
}
