import XCTest
@testable import OneDayApp
import OneDayCore

/// §383 包一结构钉测：改名写口迁直连的形态把
/// 守——①身份桥客户端的改名写口（setName 与其
/// 端点路径）在代码行零残留、App 侧无桥改名调
/// 用；②直连写链在场：AppState 的 writeAgent
/// NameDirect、Core 的校验/手术、OneDayBridge
/// Client 的留痕自报口
final class BridgeConvergenceStructureTests: XCTestCase {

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

    /// 代码行视图：剔除整行注释（/// 与 //）——
    /// 历史 prose 提及旧写口不在禁列，禁的是代
    /// 码本体回潮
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

    func testIdentityBridgeHasNoNameWritePort() throws {
        let identity = try codeLines(source(
            "Sources/OneDayApp/IdentityBridgeClient.swift"
        ))
        XCTAssertFalse(
            identity.contains("setName"),
            "身份桥改名写口回潮"
        )
        XCTAssertFalse(
            identity.contains("/identity/name"),
            "身份桥改名端点回潮"
        )
        let appState = try codeLines(source(
            "Sources/OneDayApp/AppState+Identity.swift"
        ))
        XCTAssertFalse(
            appState.contains(".setName("),
            "App 侧仍有桥改名调用"
        )
    }

    func testDirectNameWritePathPresent() throws {
        let appState = try codeLines(source(
            "Sources/OneDayApp/AppState+Identity.swift"
        ))
        XCTAssertTrue(appState.contains("writeAgentNameDirect"))
        // 纯原生模式下改名直写官方 /api/profiles/{name}/soul。
        XCTAssertTrue(
            appState.contains("updateProfileSoul"),
            "SOUL 原生写入路径缺失"
        )
        let core = try codeLines(source(
            "Sources/OneDayCore/AgentIdentity.swift"
        ))
        XCTAssertTrue(core.contains("validatedNewName"))
        XCTAssertTrue(core.contains("applyingNewName"))
    }

    func testRetiredBridgeClientHasNoRuntimeAndLegacyDeliveryIsReadOnly() throws {
        let retiredClient = repoRoot()
            .appendingPathComponent("Sources/OneDayApp/OneDayBridgeClient.swift")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: retiredClient.path),
            "已退役的伴生桥客户端不可重新加入 App target"
        )

        let appSources = repoRoot().appendingPathComponent("Sources/OneDayApp")
        let enumerator = FileManager.default.enumerator(
            at: appSources, includingPropertiesForKeys: nil
        )
        let swiftFiles = (enumerator?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" }
        for file in swiftFiles {
            let contents = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                codeLines(contents).contains("OneDayBridgeClient()"),
                "业务源码不可实例化已退役的伴生桥客户端：\(file.lastPathComponent)"
            )
        }

        let protocolSource = try codeLines(source(
            "Sources/OneDayApp/OneDayBridgeClientProtocol.swift"
        ))
        XCTAssertFalse(protocolSource.contains("extension OneDayBridgeClient:"))

        let deliverySource = try codeLines(source(
            "Sources/OneDayApp/DeliveryStore.swift"
        ))
        guard let readerStart = deliverySource.range(
            of: "nonisolated static func readLegacy"
        ) else {
            return XCTFail("旧交付资源读取器应保留在 DeliveryResourceClient")
        }
        let legacyReader = String(deliverySource[readerStart.lowerBound...])
        XCTAssertTrue(legacyReader.contains("URLRequest(url: url)"))
        XCTAssertTrue(legacyReader.contains("/api/oneday-bridge"))
        XCTAssertTrue(legacyReader.contains("/v1/oneday"))
        XCTAssertFalse(legacyReader.contains("httpMethod"), "旧资源兼容只允许默认 GET")
        XCTAssertFalse(legacyReader.contains("httpBody"), "旧资源兼容不发送写请求")
    }
}
