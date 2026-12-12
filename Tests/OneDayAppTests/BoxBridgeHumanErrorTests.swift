import XCTest
import OneDayCore
@testable import OneDayApp

/// 云电脑工具错误人话出口钉测（§344，中枢四欠账·
/// 失败给人话）：BoxBridgeClient.humanToolErrorText
/// 是 status/screenshot/act 三路 .failed 的单源出
/// 口——MCP 工具错误原文先过 §233 用户安全门，过
/// 门原样、不过门落通用句。旧版 act 路把厂商原文
/// （上限 400 字、英文技术串）直塞 .failed 上屏
/// （actNote），本组钉死收口后的口径
final class BoxBridgeHumanErrorTests: XCTestCase {

    private func makeResult(text: String?) throws -> MCPResult {
        let content: String
        if let text {
            let escaped = text
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            content = "[{\"type\": \"text\", \"text\": \"\(escaped)\"}]"
        } else {
            content = "[]"
        }
        let json = "{\"content\": \(content), \"isError\": true}"
        return try JSONDecoder().decode(
            MCPResult.self, from: Data(json.utf8)
        )
    }

    func testHumanVendorTextPassesThrough() throws {
        let result = try makeResult(text: "余额不足，请先充值后再试")
        XCTAssertEqual(
            BoxBridgeClient.humanToolErrorText(result),
            "余额不足，请先充值后再试"
        )
    }

    func testEnglishTechnicalTextFallsBackToGeneric() throws {
        let result = try makeResult(
            text: "Tool execution failed: HTTP 502 Bad Gateway"
        )
        XCTAssertEqual(
            BoxBridgeClient.humanToolErrorText(result),
            "云电脑那边出了点问题，请稍后再试。"
        )
    }

    func testOverlongTextFallsBackToGeneric() throws {
        let result = try makeResult(
            text: String(repeating: "错", count: 90)
        )
        XCTAssertEqual(
            BoxBridgeClient.humanToolErrorText(result),
            "云电脑那边出了点问题，请稍后再试。"
        )
    }

    func testEmptyContentFallsBackToGeneric() throws {
        // 无文本块时 mcpErrorText 的兜底是英文 "tool
        // error"——旧版会原样上屏，新门必须拦下落通
        // 用句（本条即该泄漏形态的钉测）
        let result = try makeResult(text: nil)
        XCTAssertEqual(
            BoxBridgeClient.humanToolErrorText(result),
            "云电脑那边出了点问题，请稍后再试。"
        )
    }
}


final class HodieComputerSelectionTests: XCTestCase {
    private let home = "/srv/hermes/profile"
    private var host: ComputerConnection {
        .init(id: "vps_ssh-test", kind: "cloud_computer", provider: "vps_ssh", name: "测试主机",
              configured: true, lastVerify: nil, effective: nil, note: nil,
              meta: .init(host: "example.test", port: 2222, username: "operator", osType: "linux",
                          authType: "ssh_key", publicKey: "public-fixture"))
    }

    private var keyPath: String {
        home + "/vault/.ssh/hodie-v1/" + host.id + ".key." + String(repeating: "a", count: 64)
    }

    func testWorkspaceDoesNotReceiveCredentialsOrConnectionParameters() throws {
        let saved = ComputerConnectionsClient.publicRecord(host)
        let text = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        for secret in ["operator", "public-fixture", "2222", "example.test", "vault"] {
            XCTAssertFalse(text.contains(secret))
        }
        XCTAssertEqual(saved.id, host.id)
        XCTAssertEqual(saved.configured, true)
        XCTAssertFalse(saved.isActive)
        let selected = HubActiveComputer.Selection(host.id)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(selected)) as? [String: Any]
        XCTAssertEqual(json?["version"] as? Int, 1)
        XCTAssertEqual(json?["selected_id"] as? String, host.id)
        XCTAssertEqual(json?.count, 2)
    }

    func testBoxRequiresOfficialEndpointEvenIfNameMatches() throws {
        let box = MCPServerItem(name: "box", url: ComputerConnectionsClient.defaultSimularMCPURL)
        let other = MCPServerItem(name: "box", url: "https://example.test/mcp")
        XCTAssertThrowsError(try ComputerConnectionsClient.approvedBoxServer([other]))
        XCTAssertThrowsError(try ComputerConnectionsClient.approvedBoxServer([box, other]))
        XCTAssertEqual(try ComputerConnectionsClient.approvedBoxServer([box])?.name, "box")
        XCTAssertNil(try ComputerConnectionsClient.approvedBoxServer([.init(name: "other")]))
    }

    func testCannotUseAnotherProfileOrHostsIdentity() throws {
        let terminal = try XCTUnwrap(HubActiveComputer.Terminal(host, keyPath: keyPath, home: home))
        XCTAssertTrue(terminal.belongs(to: host, home: home))
        XCTAssertNil(HubActiveComputer.Terminal(host, keyPath: keyPath, home: "/srv/other"))
        var other = host
        other.id += "-new"
        XCTAssertNil(HubActiveComputer.Terminal(other, keyPath: keyPath, home: home))
        XCTAssertFalse(terminal.belongs(to: other, home: home))
        XCTAssertNil(HubActiveComputer.Terminal(host, keyPath: keyPath + "/extra", home: home))
        var password = host
        password.meta?.authType = "password"
        XCTAssertNil(HubActiveComputer.Terminal(password, keyPath: keyPath, home: home))
        XCTAssertNil(HubActiveComputer.Terminal(ComputerConnectionsClient.publicRecord(host), keyPath: keyPath, home: home))
    }

    func testTerminalPatchClearsAllPreviousSSHFields() throws {
        let remote = try XCTUnwrap(HubActiveComputer.Terminal(host, keyPath: keyPath, home: home))
        var config = remote.patch
        config["unrelated"] = .string("keep")
        config.merge(HubActiveComputer.Terminal.local.patch) { _, next in next }
        XCTAssertEqual(HubActiveComputer.Terminal(config), .local)
        XCTAssertEqual(config["unrelated"]?.stringValue, "keep")
        XCTAssertEqual(config["ssh_key"]?.stringValue, "")
        XCTAssertEqual(config["ssh_user"]?.stringValue, "")
        XCTAssertEqual(config["ssh_host"]?.stringValue, "")
        XCTAssertEqual(config["ssh_port"]?.intValue, 22)
        var unrelated = remote.patch
        unrelated["ssh_key"] = .string("/srv/other.key")
        XCTAssertFalse(HubActiveComputer.Terminal(unrelated).belongs(to: host, home: home))
    }

    func testRejectInvalidIdentifiersAndTargets() {
        for id in ["vps_ssh-../foo", "vps_ssh-test\n", "box", "vps_agent-test", "vps_ssh-"] {
            var invalid = host
            invalid.id = id
            XCTAssertFalse(HubActiveComputer.isSSH(invalid))
        }
        XCTAssertTrue(HubActiveComputer.validTarget(host: "100.100.10.20", port: 22, user: "user"))
        XCTAssertTrue(HubActiveComputer.validTarget(host: "2001:db8::1", port: 2222, user: "user"))
        XCTAssertFalse(HubActiveComputer.validTarget(host: "-oOption", port: 22, user: "user"))
        XCTAssertFalse(HubActiveComputer.validTarget(host: "host", port: 22, user: "name@other"))
        XCTAssertFalse(HubActiveComputer.validTarget(host: "host", port: 65536, user: "name"))
    }
}
