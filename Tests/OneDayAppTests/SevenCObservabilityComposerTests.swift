import XCTest

/// 七件之6-7 结构钉：可观测性接线与输入舱容器钳
/// 的病灶在调用点本身（裸 cancel 吞死因、容器无
/// 硬钳），运行时信号 CI 拿不到，源码层钉死；
/// 数值口径（钳制偏差 ≤0.5pt、记录簿去重）由
/// OneDayCoreTests 的 ComposerLayoutTests /
/// GatewaySyncCoreTests 把守。
final class SevenCObservabilityComposerTests: XCTestCase {

    private func fileText(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: root.appendingPathComponent(relative),
            encoding: .utf8)
    }

    /// 关闭只许走统一口：GatewaySyncClient 内裸
    /// cancel(with:) 只剩统一口本体与 self 已释放的
    /// 兜底两处；各触发点逐一在席。
    func testGatewayCloseOnlyThroughRecordedPath() throws {
        let code = try fileText("Sources/OneDayApp/GatewaySyncClient.swift")
        let bareCancels = code.components(
            separatedBy: "cancel(with: .goingAway").count - 1
        XCTAssertEqual(
            bareCancels, 2,
            "裸 cancel 只许统一关闭口＋self 释放兜底，实得 \(bareCancels) 处")
        for trigger in [
            ".explicitStop", ".pathLost", ".pathReplaced",
            ".backgroundPause", ".frozenDial", ".verifyFailed",
            ".heartbeatStreamingDead", ".heartbeatIdleDead",
            ".readyTimeout", ".receiveTimeout", ".connectEnded",
            ".peerOrTransportClose",
        ] {
            XCTAssertTrue(
                code.contains(trigger), "关闭触发点 \(trigger) 须在席")
        }
        for trigger in [
            ".pathRestored", ".pathVerify", ".enterForeground",
            ".callerWantsSocket", ".runLoopBackoff",
        ] {
            XCTAssertTrue(
                code.contains("recordReconnect(trigger: \(trigger))")
                    || code.contains("trigger: \(trigger))"),
                "重连触发点 \(trigger) 须记账")
        }
        XCTAssertTrue(code.contains("connectionRecordBook"))
        XCTAssertTrue(code.contains("lastCloseRecord"))
        XCTAssertTrue(code.contains("task.closeCode"))
    }

    /// hello 带实例 ID：每次拨号铸新 ID、进 hello
    /// 参数、进日志，三处同源。
    func testHelloCarriesInstanceIDInClient() throws {
        let code = try fileText("Sources/OneDayApp/GatewaySyncClient.swift")
        XCTAssertTrue(
            code.contains("GatewayHandshake.newConnectionInstanceID()"))
        XCTAssertTrue(code.contains("connectionInstanceID: instanceID"))
        XCTAssertTrue(code.contains("gateway.hello instance="))
        XCTAssertTrue(code.contains("currentConnectionInstanceID = instanceID"))
    }

    /// 输入舱容器钳：布局上报高、放置锚点、SwiftUI
    /// 容器 frame 三处认同一个硬上限。
    func testComposerContainerHardClampWired() throws {
        let chat = try fileText("Sources/OneDayApp/ChatView.swift")
        XCTAssertTrue(
            chat.contains("ComposerLayout.clampedCapsuleHeight("),
            "ComposerBarLayout 须钳容器高")
        XCTAssertTrue(chat.contains("effectiveHeight"))
        let bar = try fileText("Sources/OneDayApp/ChatBottomBarViews.swift")
        XCTAssertTrue(
            bar.contains(".frame(maxHeight: ComposerLayout.maxCapsuleHeight("),
            "输入行容器须有硬上限 frame 钳")
    }
}
