import OneDayCore
import XCTest

/// 服务端翻译层（0.3.7）：平台名/状态词/类别映射的
/// 单一事实源把守——已知值逐项对表，未知类别回落
/// 「其他」不许直出原文，未知状态回落「未知」。
final class ServerLabelsTests: XCTestCase {
    func testPlatformNames() {
        XCTAssertEqual(ServerLabels.platformName("api_server", locale: Locale(identifier: "zh-Hans")), "API 接口")
        XCTAssertEqual(ServerLabels.platformName("API_SERVER", locale: Locale(identifier: "zh-Hans")), "API 接口")
        XCTAssertEqual(ServerLabels.platformName("dashboard", locale: Locale(identifier: "zh-Hans")), "控制台")
        XCTAssertEqual(ServerLabels.platformName("cli", locale: Locale(identifier: "zh-Hans")), "命令行")
        XCTAssertEqual(ServerLabels.platformName("cron", locale: Locale(identifier: "zh-Hans")), "定时任务")
        // 品牌专名无中文通称，原样保留（内容名不是内部标识）
        XCTAssertEqual(ServerLabels.platformName("telegram", locale: Locale(identifier: "zh-Hans")), "telegram")
        XCTAssertEqual(ServerLabels.platformName("discord", locale: Locale(identifier: "zh-Hans")), "discord")
    }

    func testPlatformStates() {
        XCTAssertEqual(ServerLabels.platformState("connected", locale: Locale(identifier: "zh-Hans")), "已连接")
        XCTAssertEqual(ServerLabels.platformState("disconnected", locale: Locale(identifier: "zh-Hans")), "未连接")
        XCTAssertEqual(ServerLabels.platformState("error", locale: Locale(identifier: "zh-Hans")), "异常")
        XCTAssertEqual(ServerLabels.platformState("restarting", locale: Locale(identifier: "zh-Hans")), "重启中")
        XCTAssertEqual(ServerLabels.platformState("some_new_state", locale: Locale(identifier: "zh-Hans")), "未知")
        XCTAssertEqual(ServerLabels.platformState(nil, locale: Locale(identifier: "zh-Hans")), "未知")
    }

    func testGatewayStates() {
        XCTAssertEqual(ServerLabels.gatewayState("running", running: nil, locale: Locale(identifier: "zh-Hans")), "运行中")
        XCTAssertEqual(ServerLabels.gatewayState("stopped", running: nil, locale: Locale(identifier: "zh-Hans")), "已停止")
        XCTAssertEqual(ServerLabels.gatewayState(nil, running: true, locale: Locale(identifier: "zh-Hans")), "运行中")
        XCTAssertEqual(ServerLabels.gatewayState(nil, running: false, locale: Locale(identifier: "zh-Hans")), "未运行")
    }

    func testGatewayEvidenceIsSharedByLabelsAndControls() throws {
        let zh = Locale(identifier: "zh-Hans")
        let cases: [(String, String, Bool?)] = [
            (#"{"gateway_state":"running","gateway_running":false}"#, "待确认", nil),
            (#"{"gateway_state":"stopped","gateway_running":true}"#, "待确认", nil),
            (#"{"gateway_running":false,"components":{"gateway":{"state":"running"}}}"#, "待确认", nil),
            (#"{"gateway_state":"draining","gateway_running":false}"#, "待确认", nil),
            (#"{"gateway_state":"draining","gateway_running":true}"#, "暂停接收中", true),
            (#"{"gateway_state":"starting","gateway_running":false}"#, "启动中", nil),
            (#"{"gateway_state":"startup_failed","gateway_running":false}"#, "启动失败", false),
            (#"{"gateway_state":"degraded","gateway_running":true}"#, "降级运行", true),
            (#"{"gateway_state":"degraded","gateway_running":false}"#, "降级", false),
            (#"{"gateway_state":"future","gateway_running":false}"#, "未知", nil),
            (#"{"gateway_state":"running","gateway_platforms":{}}"#, "运行中", true),
            (#"{"gateway_running":false,"gateway_state":"stopped","gateway_updated_at":9999999999}"#, "已停止", false),
            (#"{"gateway_updated_at":9999999999,"components":{"dashboard":{"status":"ok"}}}"#, "未知", nil),
        ]
        for (json, text, control) in cases {
            let status = try JSONDecoder().decode(ServerStatus.self, from: Data(json.utf8))
            let display = ServerLabels.gatewayPresentation(for: status, locale: zh)
            XCTAssertEqual(display.text, text, json)
            XCTAssertEqual(ServerLabels.gatewayStateWord(for: status, locale: zh), text, json)
            XCTAssertEqual(display.controlRunning, control, json)
            XCTAssertEqual(display.accepting, text == "运行中", json)
            XCTAssertEqual(display.draining, text == "暂停接收中", json)
        }
    }

    /// 设置根页网关状态词（台账 198 收敛 B6）：原
    /// SettingsView 与 RestartGatewayView 两份复制的
    /// 逐值口径——没读到整份状态显「—」、读到但值未
    /// 知显「未知」，不许与 gatewayState 的「未运行」
    /// 回落串味
    func testGatewayStateWordForSettings() throws {
        let zh = Locale(identifier: "zh-Hans")
        XCTAssertEqual(ServerLabels.gatewayStateWord(for: nil, locale: zh), "—")
        let decoder = JSONDecoder()
        func status(_ json: String) throws -> ServerStatus {
            try decoder.decode(ServerStatus.self, from: Data(json.utf8))
        }
        XCTAssertEqual(
            ServerLabels.gatewayStateWord(
                for: try status(#"{"gateway_state": "running"}"#), locale: zh
            ), "运行中"
        )
        XCTAssertEqual(
            ServerLabels.gatewayStateWord(
                for: try status(#"{"gateway_state": "STOPPED"}"#), locale: zh
            ), "已停止"
        )
        XCTAssertEqual(
            ServerLabels.gatewayStateWord(
                for: try status(#"{"gateway_state": "failed"}"#), locale: zh
            ), "异常"
        )
        XCTAssertEqual(
            ServerLabels.gatewayStateWord(
                for: try status(#"{"gateway_state": "error"}"#), locale: zh
            ), "异常"
        )
        XCTAssertEqual(
            ServerLabels.gatewayStateWord(
                for: try status(#"{"gateway_state": "booting"}"#), locale: zh
            ), "未知"
        )
        XCTAssertEqual(
            ServerLabels.gatewayStateWord(
                for: try status("{}"), locale: zh
            ), "未知"
        )
    }

    func testCategoryMapping() {
        XCTAssertEqual(ServerLabels.categoryLabel("llm", locale: Locale(identifier: "zh-Hans")), "模型")
        XCTAssertEqual(ServerLabels.categoryLabel("search", locale: Locale(identifier: "zh-Hans")), "搜索")
        XCTAssertEqual(ServerLabels.categoryLabel("tools", locale: Locale(identifier: "zh-Hans")), "工具")
        XCTAssertEqual(ServerLabels.categoryLabel("research", locale: Locale(identifier: "zh-Hans")), "研究")
        XCTAssertEqual(ServerLabels.categoryLabel("coding", locale: Locale(identifier: "zh-Hans")), "开发")
        XCTAssertEqual(ServerLabels.categoryLabel(" LLM ", locale: Locale(identifier: "zh-Hans")), "模型")
    }

    /// 未知/缺失类别回落「其他」，原始英文永不透出
    func testUnknownCategoryFallsBack() {
        XCTAssertEqual(
            ServerLabels.categoryLabel("quantum_entanglement", locale: Locale(identifier: "zh-Hans")),
            ServerLabels.otherCategory(locale: Locale(identifier: "zh-Hans"))
        )
        XCTAssertEqual(ServerLabels.categoryLabel(nil, locale: Locale(identifier: "zh-Hans")), ServerLabels.otherCategory(locale: Locale(identifier: "zh-Hans")))
        XCTAssertEqual(ServerLabels.categoryLabel("", locale: Locale(identifier: "zh-Hans")), ServerLabels.otherCategory(locale: Locale(identifier: "zh-Hans")))
    }

    func testGroupingKeepsOrderAndPinsOtherLast() {
        let items = [
            (name: "a", cat: "quantum"),
            (name: "b", cat: "llm"),
            (name: "c", cat: "search"),
            (name: "d", cat: "llm"),
            (name: "e", cat: nil as String?),
        ]
        let groups = ServerLabels.grouped(items, category: { $0.cat }, locale: Locale(identifier: "zh-Hans"))
        XCTAssertEqual(groups.map(\.label), ["搜索", "模型", "其他"])
        XCTAssertEqual(groups[1].items.map(\.name), ["b", "d"])
        XCTAssertEqual(groups[2].items.map(\.name), ["a", "e"])
    }

    func testChineseDetection() {
        XCTAssertTrue(ServerLabels.isChineseText("深度求索的密钥"))
        XCTAssertTrue(ServerLabels.isChineseText("DeepSeek 密钥"))
        XCTAssertFalse(ServerLabels.isChineseText("API key for DeepSeek"))
        XCTAssertFalse(ServerLabels.isChineseText(""))
    }
}
