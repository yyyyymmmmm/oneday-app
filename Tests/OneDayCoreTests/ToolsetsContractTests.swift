import OneDayCore
import XCTest

final class ToolsetsContractTests: XCTestCase {

    private func decodeList(
        _ json: String
    ) throws -> ToolsetsListResponse {
        try JSONDecoder().decode(
            ToolsetsListResponse.self, from: Data(json.utf8)
        )
    }

    func testDashboardRowsPreserveOrderPlatformAndEffectiveState() throws {
        let list = try decodeList("""
        [
          {
            "name": "web", "label": "Web", "description": "联网搜索与网页提取",
            "platform": "cli", "platform_label": "CLI", "enabled": true,
            "available": true, "configured": false, "tools": ["web_search", "web_extract"]
          },
          {
            "name": "stt", "platform": "cli", "platform_label": "CLI",
            "enabled": true, "available": true, "configured": true, "tools": []
          },
          {
            "name": "custom", "platform": "telegram", "platform_label": "Telegram",
            "enabled": false, "available": false, "configured": true, "tools": []
          }
        ]
        """)
        XCTAssertEqual(list.data.map(\.id), ["web", "stt", "custom"])
        let web = try XCTUnwrap(list.row(named: "web"))
        XCTAssertEqual(web.displayLabel, "Web")
        XCTAssertEqual(web.description, "联网搜索与网页提取")
        XCTAssertEqual(web.tools, ["web_search", "web_extract"])
        XCTAssertTrue(web.enabled)
        XCTAssertFalse(web.configured)
        let custom = try XCTUnwrap(list.row(named: "custom"))
        XCTAssertEqual(custom.platform, "telegram")
        XCTAssertEqual(custom.platformLabel, "Telegram")
        XCTAssertFalse(custom.enabled)
        XCTAssertTrue(custom.configured)
        XCTAssertTrue(try XCTUnwrap(list.row(named: "stt")).enabled)
        XCTAssertNil(list.row(named: "other"))
    }

    func testOnlyExplicitEmptyArrayIsEmpty() throws {
        XCTAssertEqual(try decodeList("[]").data, [])
        for invalid in ["null", "{}", #"{"detail":"Unauthorized"}"#, #"{"data":[]}"#] {
            XCTAssertThrowsError(try decodeList(invalid), invalid)
        }
    }

    func testOptionalMetadataAndDisplayFallback() throws {
        let list = try decodeList(#"[{"name":"custom","enabled":true}]"#)
        XCTAssertEqual(list.data, [ToolsetRow(name: "custom", enabled: true)])
        XCTAssertEqual(list.data.first?.displayLabel, "custom")
        XCTAssertNil(list.data.first?.platformLabel)
    }

    func testRejectsAmbiguousIdentityOrMissingToggleState() {
        for invalid in [
            #"[{"enabled":true}]"#,
            #"[{"name":" ","enabled":false}]"#,
            #"[{"name":"web","enabled":false},{"name":"web","enabled":true}]"#,
            #"[{"name":"stt","available":true}]"#,
            #"[{"name":"stt","enabled":null}]"#,
            #"[{"name":"stt","enabled":"false"}]"#
        ] {
            XCTAssertThrowsError(try decodeList(invalid), invalid)
        }
    }

    func testDashboardToggleReceipt() throws {
        let receipt = try JSONDecoder().decode(ToolsetToggleReceipt.self, from: Data("""
        {
          "ok": true, "name": "computer_use", "platform": "cli",
          "enabled": true, "post_setup_started": "cua-driver"
        }
        """.utf8))
        XCTAssertEqual(receipt, ToolsetToggleReceipt(
            ok: true, name: "computer_use", platform: "cli",
            enabled: true, postSetupStarted: "cua-driver"
        ))
        let plain = try JSONDecoder().decode(ToolsetToggleReceipt.self, from: Data("""
        {"ok":true,"name":"stt","platform":"cli","enabled":false,"post_setup_started":null}
        """.utf8))
        XCTAssertFalse(plain.enabled)
        XCTAssertNil(plain.postSetupStarted)
        for invalid in [
            #"{"ok":true,"name":"stt"}"#,
            #"{"ok":true,"enabled":true}"#,
            #"{"name":"stt","enabled":true}"#
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(
                ToolsetToggleReceipt.self, from: Data(invalid.utf8)
            ), invalid)
        }
    }

    func testToggleStatusCodes() {
        XCTAssertEqual(ToolsetToggleDirective.directive(status: 200), .done)
        XCTAssertEqual(ToolsetToggleDirective.directive(status: 400), .unknownToolset)
        XCTAssertEqual(ToolsetToggleDirective.directive(status: 401), .unauthorized)
        XCTAssertEqual(ToolsetToggleDirective.directive(status: 403), .forbidden)
        XCTAssertEqual(ToolsetToggleDirective.directive(status: 422), .invalidRequest)
        XCTAssertEqual(ToolsetToggleDirective.directive(status: 404), .failed)
        XCTAssertEqual(ToolsetToggleDirective.directive(status: 500), .failed)
    }

    func testToggleReadbackUsesOnlyMatchingDashboardRow() throws {
        let list = try decodeList("""
        [{"name":"stt","enabled":true},{"name":"web","enabled":false}]
        """)
        XCTAssertTrue(ToolsetReadback.isToggleConfirmed(name: "stt", target: true, in: list))
        XCTAssertFalse(ToolsetReadback.isToggleConfirmed(name: "stt", target: false, in: list))
        XCTAssertTrue(ToolsetReadback.isToggleConfirmed(name: "web", target: false, in: list))
        XCTAssertFalse(ToolsetReadback.isToggleConfirmed(name: "missing", target: false, in: list))
    }

    // MARK: - 细调面板解码

    func testConfigPanelDecodes() throws {
        // 源码形状（tools.py config 面）：provider 矩
        // 阵＋env 只回 is_set
        let panel = try JSONDecoder().decode(
            ToolsetConfigPanel.self,
            from: Data(
                """
                {
                  "name": "web", "has_category": true,
                  "providers": [
                    {
                      "name": "tavily", "badge": "推荐",
                      "tag": "搜索与提取",
                      "env_vars": [
                        {"key": "TAVILY_API_KEY",
                         "prompt": "Tavily 密钥",
                         "url": "https://tavily.com",
                         "default": null, "is_set": true}
                      ],
                      "post_setup": null,
                      "requires_nous_auth": false,
                      "is_active": true, "status": "ready"
                    },
                    {
                      "name": "brave", "badge": "", "tag": "",
                      "env_vars": [
                        {"key": "BRAVE_API_KEY",
                         "prompt": "Brave 密钥", "url": null,
                         "default": null, "is_set": false}
                      ],
                      "post_setup": null,
                      "requires_nous_auth": false,
                      "is_active": false, "status": ""
                    }
                  ],
                  "active_provider": "tavily"
                }
                """.utf8
            )
        )
        XCTAssertEqual(panel.name, "web")
        XCTAssertTrue(panel.hasCategory)
        XCTAssertEqual(panel.providers.count, 2)
        XCTAssertEqual(panel.activeProvider, "tavily")
        let tavily = try XCTUnwrap(panel.provider(named: "tavily"))
        XCTAssertTrue(tavily.isActive)
        XCTAssertEqual(tavily.envVars.first?.isSet, true)
        XCTAssertEqual(tavily.envVars.first?.key, "TAVILY_API_KEY")
        let brave = try XCTUnwrap(panel.provider(named: "brave"))
        XCTAssertEqual(brave.envVars.first?.isSet, false)
        // 回读判定：active_provider 对上才确认
        XCTAssertTrue(
            ToolsetReadback.isProviderConfirmed(
                panel, provider: "tavily"
            )
        )
        XCTAssertFalse(
            ToolsetReadback.isProviderConfirmed(
                panel, provider: "brave"
            )
        )
    }

    // MARK: - 模型目录解码

    func testModelCatalogDecodes() throws {
        // strengths 数组形态＋price 数字形态（宽容口径）
        let catalog = try JSONDecoder().decode(
            ToolsetModelCatalog.self,
            from: Data(
                """
                {
                  "name": "image_gen", "has_models": true,
                  "provider": "openai",
                  "models": [
                    {"id": "dall-e-3", "display": "DALL·E 3",
                     "speed": "慢", "strengths": ["质量", "细节"],
                     "price": 0.04},
                    {"id": "gpt-image-1", "display": "",
                     "speed": "", "strengths": "编辑强",
                     "price": "$0.02"}
                  ],
                  "current": "dall-e-3", "default": "dall-e-3"
                }
                """.utf8
            )
        )
        XCTAssertTrue(catalog.hasModels)
        XCTAssertEqual(catalog.models.count, 2)
        XCTAssertEqual(catalog.models[0].strengths, "质量、细节")
        XCTAssertEqual(catalog.models[0].price, "0.04")
        XCTAssertEqual(catalog.models[1].displayName, "gpt-image-1")
        XCTAssertEqual(catalog.models[1].strengths, "编辑强")
        XCTAssertEqual(catalog.current, "dall-e-3")
        XCTAssertEqual(catalog.defaultModel, "dall-e-3")
        XCTAssertTrue(
            ToolsetReadback.isModelConfirmed(
                catalog, model: "dall-e-3"
            )
        )
        XCTAssertFalse(
            ToolsetReadback.isModelConfirmed(
                catalog, model: "gpt-image-1"
            )
        )
    }

    func testModelCatalogWithoutModels() throws {
        let catalog = try JSONDecoder().decode(
            ToolsetModelCatalog.self,
            from: Data(
                """
                {"name": "web", "has_models": false,
                 "provider": null, "models": [],
                 "current": null, "default": null}
                """.utf8
            )
        )
        XCTAssertFalse(catalog.hasModels)
        XCTAssertTrue(catalog.models.isEmpty)
        XCTAssertNil(catalog.current)
    }

    // MARK: - 终端后端解码

    func testTerminalBackendsDecode() throws {
        let backends = try JSONDecoder().decode(
            TerminalBackends.self,
            from: Data(
                """
                {
                  "active": "local",
                  "backends": [
                    {"name": "local", "label": "本机",
                     "description": "在服务器本机执行",
                     "active": true, "status": "ready",
                     "detail": ""},
                    {"name": "docker", "label": "Docker",
                     "description": "容器内执行",
                     "active": false, "status": "needs_setup",
                     "detail": "镜像未拉取"},
                    {"name": "modal", "label": "Modal",
                     "description": "云端执行",
                     "active": false, "status": "unavailable",
                     "detail": ""},
                    {"name": "future", "label": "Future",
                     "description": "", "active": false,
                     "status": "beta", "detail": ""}
                  ]
                }
                """.utf8
            )
        )
        XCTAssertEqual(backends.active, "local")
        XCTAssertEqual(backends.backends.count, 4)
        let local = try XCTUnwrap(backends.backend(named: "local"))
        XCTAssertEqual(local.status, .ready)
        XCTAssertTrue(local.status.isSelectable)
        let docker = try XCTUnwrap(backends.backend(named: "docker"))
        XCTAssertEqual(docker.status, .needsSetup)
        XCTAssertFalse(docker.status.isSelectable)
        XCTAssertEqual(docker.detail, "镜像未拉取")
        let modal = try XCTUnwrap(backends.backend(named: "modal"))
        XCTAssertEqual(modal.status, .unavailable)
        // 未知状态原样保留、不猜
        let future = try XCTUnwrap(backends.backend(named: "future"))
        XCTAssertEqual(future.status, .other("beta"))
        XCTAssertFalse(future.status.isSelectable)
        // 回读判定：active 对上才确认
        XCTAssertTrue(
            ToolsetReadback.isBackendConfirmed(
                backends, name: "local"
            )
        )
        XCTAssertFalse(
            ToolsetReadback.isBackendConfirmed(
                backends, name: "docker"
            )
        )
    }
}
