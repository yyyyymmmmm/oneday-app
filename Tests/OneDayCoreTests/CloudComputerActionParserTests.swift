import XCTest
@testable import OneDayCore

final class CloudComputerActionParserTests: XCTestCase {
    private func card(
        tool: String,
        title: String = "",
        summary: String = "",
        result: String? = nil
    ) -> ToolCard {
        ToolCard(
            id: "t-\(tool)",
            toolName: tool,
            category: ToolCardClassifier.category(forToolName: tool),
            title: title.isEmpty ? tool : title,
            summary: summary,
            result: result,
            resultFailed: false
        )
    }

    func testPassiveBrowseToolsStayOffTimeline() {
        for name in [
            "browser_navigate", "screenshot",
            "browser_click", "browser_snapshot",
            "mcp__box__browser_navigate",
        ] {
            XCTAssertNil(
                CloudComputerActionParser.parse(
                    from: card(tool: name, summary: "打开首页")
                ),
                "\(name) must not become a takeover card"
            )
        }
    }

    func testStandaloneVerificationNeverOffersAnUnrelatedDesktop() throws {
        for (name, output) in [
            ("browser_exec", #"{"captcha_required":true}"#),
            ("browser_navigate", "百度安全验证，请完成验证后继续"),
            ("mcp__other__browser_snapshot", "Verify you are human"),
            ("browser_read", "页面标题\n百度安全验证"),
            ("screenshot", #"{"error":"captcha challenge"}"#),
            ("browser_exec", #"{"code":"captcha_required"}"#),
            ("browser_exec", "请完成安全验证")
        ] {
            let result = try XCTUnwrap(CloudComputerActionParser.parse(
                from: card(tool: name, result: output)
            ), name)
            XCTAssertTrue(result.browserVerificationOnly, name)
            XCTAssertFalse(result.needsTakeover, name)
            XCTAssertTrue(result.detail.isEmpty, name)
        }
    }

    func testOrdinaryLoginPageDoesNotPromptForTakeover() {
        for name in ["browser_exec", "browser_snapshot", "mcp__box__browser_navigate", "computer_act"] {
            let ordinary = card(tool: name, title: "登录", summary: "验证码登录",
                                result: "Sign in · Password · OTP · Forgot password? · 安全验证设置")
            XCTAssertNil(CloudComputerActionParser.parse(from: ordinary), name)
        }
        XCTAssertNil(CloudComputerActionParser.parse(
            from: card(tool: "browser_navigate", summary: "请登录后继续")
        ))
    }

    func testNegativeOrCompletedVerificationOverridesStaleSummary() {
        for output in [
            #"{"captcha_required":false,"message":"请完成安全验证"}"#,
            #"{"captcha_required":false}"#,
            "captcha_required=false", "已通过安全验证",
            "无需安全验证", "已完成人机验证", "验证已通过",
            "请先完成安全验证。安全验证已完成。",
            "No captcha challenge required", "No need to verify you are human",
            "Verify you are human. Verification completed."
        ] {
            XCTAssertFalse(CloudComputerActionParser.requiresBrowserVerification(output), output)
            for name in ["browser_exec", "mcp__box__browser_read", "computer_act"] {
                let old = card(tool: name, summary: "请完成安全验证", result: output)
                XCTAssertNil(CloudComputerActionParser.parse(from: old), "\(name) \(output)")
            }
        }
    }

    func testExplicitBoxBrowserCanRequestManualAction() throws {
        for output in ["请登录后继续", "请完成人机验证"] {
            let login = try XCTUnwrap(CloudComputerActionParser.parse(
                from: card(tool: "mcp__box__browser_navigate", result: output)
            ))
            XCTAssertTrue(login.needsTakeover)
            XCTAssertFalse(login.browserVerificationOnly)
        }
    }

    func testComputerActOnlyWhenHumanNeeded() {
        XCTAssertNil(
            CloudComputerActionParser.parse(
                from: card(
                    tool: "computer_act",
                    summary: "点击搜索按钮"
                )
            )
        )
        let blocked = CloudComputerActionParser.parse(
            from: card(
                tool: "computer_act",
                result: #"{"code":"human_has_control"}"#
            )
        )
        XCTAssertNotNil(blocked)
        XCTAssertTrue(blocked?.needsTakeover == true)
    }

    func testBoxViewIsExplicitTakeover() {
        let parsed = CloudComputerActionParser.parse(
            from: card(tool: "box_view", summary: "打开画面")
        )
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.needsTakeover, true)
    }

    func testIsCloudComputerToolCoversBrowseFamily() {
        XCTAssertTrue(
            CloudComputerActionParser.isCloudComputerTool(
                card(tool: "browser_navigate")
            )
        )
        XCTAssertTrue(
            CloudComputerActionParser.isCloudComputerTool(
                card(tool: "mcp__box__screenshot")
            )
        )
        XCTAssertFalse(
            CloudComputerActionParser.isCloudComputerTool(
                card(tool: "terminal")
            )
        )
    }
}
