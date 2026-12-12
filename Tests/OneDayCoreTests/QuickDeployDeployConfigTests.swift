import XCTest
@testable import OneDayCore

/// 一键部署写配置（291）：deploy-config.json 清单解析、三档覆盖决策、
/// /api/config 点分键路径读写、指纹标记编解码、公网地址规范化。
final class QuickDeployDeployConfigTests: XCTestCase {

    // MARK: - 清单解码

    private static let manifestJSON = """
    {
      "version": 1,
      "agent": {
        "system_prompt": { "from_template_file": "SYSTEM_PROMPT.md" },
        "coding_context": "off"
      },
      "platform_hints": {
        "api_server": { "replace": "平台提示全文示例" }
      }
    }
    """

    func testManifestDecodes() throws {
        let config = try JSONDecoder().decode(
            QuickDeployDeployConfig.self,
            from: Data(Self.manifestJSON.utf8)
        )
        XCTAssertEqual(config.version, 1)
        XCTAssertEqual(config.systemPromptTemplatePath, "SYSTEM_PROMPT.md")
        XCTAssertEqual(config.codingContext, "off")
        XCTAssertEqual(config.platformHintsAPIServerReplace, "平台提示全文示例")
    }

    func testResolvedItemsOrderAndValues() throws {
        let config = try JSONDecoder().decode(
            QuickDeployDeployConfig.self,
            from: Data(Self.manifestJSON.utf8)
        )
        let items = config.resolvedItems(systemPromptContent: "底座正文")
        XCTAssertEqual(
            items.map(\.keyPath),
            ["agent.system_prompt", "agent.coding_context", "platform_hints.api_server.replace"]
        )
        XCTAssertEqual(items[0].newValue, "底座正文")
        XCTAssertEqual(items[1].newValue, "off")
        XCTAssertEqual(items[2].newValue, "平台提示全文示例")
    }

    func testResolvedItemsSkipsMissingSystemPrompt() throws {
        let config = try JSONDecoder().decode(
            QuickDeployDeployConfig.self,
            from: Data(Self.manifestJSON.utf8)
        )
        XCTAssertEqual(config.resolvedItems(systemPromptContent: nil).count, 2)
        XCTAssertEqual(config.resolvedItems(systemPromptContent: "").count, 2)
    }

    // MARK: - 包解析（deploy-config.json 进包）

    func testPackageParsePicksUpDeployConfig() throws {
        let archive = Self.makeStoredZip(entries: [
            ("skills/claude-demo/SKILL.md", "name: 演示技能\n正文"),
            ("standing-context/SYSTEM_PROMPT.md", "底座正文"),
            ("standing-context/SOUL.md", "# 魂"),
            ("config-templates/deploy-config.json", Self.manifestJSON),
        ])
        let package = try QuickDeployKitPackage.parse(archiveData: archive, sourceName: "test.zip")
        XCTAssertEqual(package.deployConfig?.codingContext, "off")
        XCTAssertEqual(package.deployConfig?.systemPromptTemplatePath, "SYSTEM_PROMPT.md")
        XCTAssertEqual(package.templateFiles.map(\.relativePath), ["SOUL.md", "SYSTEM_PROMPT.md"])
    }

    func testPackageParseWithoutDeployConfigYieldsNil() throws {
        let archive = Self.makeStoredZip(entries: [
            ("skills/claude-demo/SKILL.md", "name: 演示技能\n正文"),
            ("standing-context/SOUL.md", "# 魂"),
        ])
        let package = try QuickDeployKitPackage.parse(archiveData: archive, sourceName: "test.zip")
        XCTAssertNil(package.deployConfig)
    }

    func testPackageRejectsMalformedDeployConfigBeforeAnyWrite() throws {
        let archive = Self.makeStoredZip(entries: [
            ("skills/claude-demo/SKILL.md", "name: 演示技能\n正文"),
            ("config-templates/deploy-config.json", "{broken json"),
        ])
        XCTAssertThrowsError(try QuickDeployKitPackage.parse(archiveData: archive, sourceName: "test.zip"))
    }

    func testPackageRejectsTraversalAndCaseCollisions() throws {
        for path in ["../outside", "/outside", "skills/../config", "skills\\demo", "SKILLS/CLAUDE-DEMO/SKILL.md"] {
            let archive = Self.makeStoredZip(entries: [
                ("skills/claude-demo/SKILL.md", "name: demo"),
                (path, "invalid")
            ])
            XCTAssertThrowsError(try MinimalZipReader.extractFiles(from: archive), path)
        }
    }

    // MARK: - 三档决策

    private func hash(_ s: String) -> String {
        QuickDeployTierPlanner.sha256Hex(string: s)
    }

    func testDecideFillMissing() {
        XCTAssertEqual(
            QuickDeployTierPlanner.decide(currentHash: nil, entry: nil, newHash: hash("new")),
            .fillMissing
        )
    }

    func testDecideAlreadyCurrent() {
        XCTAssertEqual(
            QuickDeployTierPlanner.decide(
                currentHash: hash("same"), entry: nil, newHash: hash("same")
            ),
            .alreadyCurrent
        )
    }

    func testDecideSilentUpgradeWhenCurrentMatchesWritten() {
        let entry = QuickDeployManagedMarker.Entry(writtenHash: hash("old-kit"))
        XCTAssertEqual(
            QuickDeployTierPlanner.decide(
                currentHash: hash("old-kit"), entry: entry, newHash: hash("new-kit")
            ),
            .silentUpgrade
        )
    }

    func testDecideNeedsUserDecisionWhenUserModified() {
        let entry = QuickDeployManagedMarker.Entry(writtenHash: hash("old-kit"))
        XCTAssertEqual(
            QuickDeployTierPlanner.decide(
                currentHash: hash("user-edit"), entry: entry, newHash: hash("new-kit")
            ),
            .needsUserDecision
        )
    }

    func testDecideNeedsUserDecisionWithoutMarker() {
        // 无指纹可对：现值既非新版又无法证明是包的旧版 → 宁可问，不许覆盖
        XCTAssertEqual(
            QuickDeployTierPlanner.decide(
                currentHash: hash("unknown-origin"), entry: nil, newHash: hash("new-kit")
            ),
            .needsUserDecision
        )
    }

    func testDecideKeptVersionStaysQuietForSameKitVersion() {
        let entry = QuickDeployManagedMarker.Entry(
            writtenHash: hash("old-kit"),
            keptHash: hash("user-edit"),
            keptAgainstHash: hash("new-kit")
        )
        XCTAssertEqual(
            QuickDeployTierPlanner.decide(
                currentHash: hash("user-edit"), entry: entry, newHash: hash("new-kit")
            ),
            .alreadyCurrent
        )
    }

    func testDecideKeptVersionAskedAgainWhenKitChanges() {
        let entry = QuickDeployManagedMarker.Entry(
            writtenHash: hash("old-kit"),
            keptHash: hash("user-edit"),
            keptAgainstHash: hash("kit-v2")
        )
        XCTAssertEqual(
            QuickDeployTierPlanner.decide(
                currentHash: hash("user-edit"), entry: entry, newHash: hash("kit-v3")
            ),
            .needsUserDecision
        )
    }

    // MARK: - 增量部署

    func testIncludesWrittenOrExplicitlyKeptVersionOnly() {
        let old = hash("old"), target = hash("target"), custom = hash("custom")
        let written = QuickDeployManagedMarker.Entry(writtenHash: old)
        XCTAssertTrue(written.includes(old))
        XCTAssertFalse(written.includes(target))
        let kept = QuickDeployManagedMarker.Entry(
            writtenHash: old, keptHash: custom, keptAgainstHash: target)
        XCTAssertTrue(kept.includes(target))
        XCTAssertFalse(kept.includes(custom))
        XCTAssertFalse(kept.includes(hash("later")))
    }

    func testIncludesRejectsEmptyAndIncompleteHashes() {
        typealias Entry = QuickDeployManagedMarker.Entry
        let target = hash("target")
        XCTAssertFalse(Entry().includes(target))
        XCTAssertFalse(Entry(keptHash: hash("mine")).includes(target))
        XCTAssertFalse(Entry(keptAgainstHash: target).includes(target))
        for empty in ["", " \n"] {
            XCTAssertFalse(Entry(writtenHash: empty).includes(empty))
            XCTAssertFalse(Entry(keptHash: hash("mine"), keptAgainstHash: empty).includes(empty))
            XCTAssertFalse(Entry(keptHash: empty, keptAgainstHash: target).includes(target))
        }
    }

    func testPatchOnlyContainsSelectedNestedValues() {
        let prompt = QuickDeployConfigItem(keyPath: "agent.system_prompt", label: "提示词", newValue: "正文")
        let coding = QuickDeployConfigItem(keyPath: "agent.coding_context", label: "编程段", newValue: "off")
        let extra = QuickDeployConfigItem(keyPath: "a.b.c", label: "三级", newValue: "")
        XCTAssertEqual(QuickDeployConfigAccess.patch([]), [:])
        XCTAssertEqual(QuickDeployConfigAccess.patch([coding]), [
            "agent": .object(["coding_context": .string("off")])
        ])
        XCTAssertEqual(QuickDeployConfigAccess.patch([prompt, coding, extra]), [
            "agent": .object(["system_prompt": .string("正文"), "coding_context": .string("off")]),
            "a": .object(["b": .object(["c": .string("")])])
        ])
    }

    func testFilesToUpdateMatchesEachDestinationAndPreservesOrder() {
        let bundle = QuickDeploySkillBundle(folderName: "maps", displayName: "地图", isCore: true, files: [
            .init(relativePath: "SKILL.md", data: Data("main".utf8)),
            .init(relativePath: "references/map.md", data: Data("changed".utf8)),
            .init(relativePath: "references/tips.md", data: Data("tips".utf8)),
            .init(relativePath: "assets/icon.png", data: Data([0, 255, 128]))
        ])
        let marker = QuickDeployManagedMarker(files: [
            "/skills/maps/SKILL.md": .init(writtenHash: hash("main")),
            "/skills/maps/references/map.md": .init(writtenHash: hash("previous")),
            "/skills/maps/references/tips.md": .init(keptHash: hash("mine"), keptAgainstHash: hash("tips")),
            "/library/maps/assets/icon.png": .init(writtenHash: QuickDeployTierPlanner.sha256Hex(data: Data([0, 255, 128]))),
            "/skills/other/references/map.md": .init(writtenHash: hash("changed"))
        ])
        let expected = [bundle.files[1], bundle.files[3]]
        XCTAssertEqual(bundle.filesToUpdate(root: "/skills", marker: marker), expected)
        XCTAssertEqual(bundle.filesToUpdate(root: "/skills/", marker: marker), expected)
        XCTAssertEqual(bundle.filesToUpdate(root: "/library", marker: marker), Array(bundle.files.prefix(3)))
        XCTAssertEqual(bundle.filesToUpdate(root: "/skills", marker: .init()), bundle.files)
    }

    // MARK: - 指纹标记编解码

    func testMarkerRoundTrip() throws {
        var marker = QuickDeployManagedMarker(kitVersion: "v4.0")
        marker.config["agent.system_prompt"] = .init(writtenHash: "aaa")
        marker.files["SOUL.md"] = .init(writtenHash: "bbb", keptHash: "ccc", keptAgainstHash: "ddd")
        let data = try marker.encodedData()
        let decoded = QuickDeployManagedMarker.decoded(from: data)
        XCTAssertEqual(decoded, marker)
        XCTAssertEqual(QuickDeployManagedMarker.fileName, ".oneday-kit-managed.json")
    }

    func testMarkerDecodeGarbageReturnsNil() {
        XCTAssertNil(QuickDeployManagedMarker.decoded(from: Data("not json".utf8)))
    }

    func testSHA256KnownVector() {
        XCTAssertEqual(
            QuickDeployTierPlanner.sha256Hex(string: "abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(
            QuickDeployTierPlanner.sha256Hex(data: Data("abc".utf8)),
            QuickDeployTierPlanner.sha256Hex(string: "abc")
        )
    }

    // MARK: - 点分键路径读写

    func testConfigAccessNestedGetSet() {
        var config: [String: JSONValue] = [
            "agent": .object(["model": .string("gpt-x"), "system_prompt": .string("old")]),
            "dashboard": .object(["theme": .string("auto")]),
        ]
        XCTAssertEqual(
            QuickDeployConfigAccess.value(in: config, keyPath: "agent.system_prompt"),
            .string("old")
        )
        XCTAssertNil(QuickDeployConfigAccess.value(in: config, keyPath: "agent.coding_context"))
        XCTAssertNil(QuickDeployConfigAccess.value(in: config, keyPath: "platform_hints.api_server.replace"))

        QuickDeployConfigAccess.setValue(.string("off"), in: &config, keyPath: "agent.coding_context")
        QuickDeployConfigAccess.setValue(.string("hint"), in: &config, keyPath: "platform_hints.api_server.replace")
        QuickDeployConfigAccess.setValue(.string("https://h.example.com"), in: &config, keyPath: "dashboard.public_url")

        XCTAssertEqual(
            QuickDeployConfigAccess.value(in: config, keyPath: "agent.coding_context"),
            .string("off")
        )
        XCTAssertEqual(
            QuickDeployConfigAccess.value(in: config, keyPath: "platform_hints.api_server.replace"),
            .string("hint")
        )
        XCTAssertEqual(
            QuickDeployConfigAccess.value(in: config, keyPath: "dashboard.public_url"),
            .string("https://h.example.com")
        )
        // 兄弟键不许被误伤
        XCTAssertEqual(
            QuickDeployConfigAccess.value(in: config, keyPath: "agent.model"),
            .string("gpt-x")
        )
        XCTAssertEqual(
            QuickDeployConfigAccess.value(in: config, keyPath: "dashboard.theme"),
            .string("auto")
        )
    }

    // MARK: - 公网地址规范化

    func testNormalizedPublicURL() {
        XCTAssertNil(QuickDeployConfigAccess.normalizedPublicURL(""))
        XCTAssertNil(QuickDeployConfigAccess.normalizedPublicURL("   "))
        XCTAssertEqual(
            QuickDeployConfigAccess.normalizedPublicURL("hermes.example.com"),
            "https://hermes.example.com"
        )
        XCTAssertEqual(
            QuickDeployConfigAccess.normalizedPublicURL(" https://h.example.com/ "),
            "https://h.example.com"
        )
        XCTAssertEqual(
            QuickDeployConfigAccess.normalizedPublicURL("http://192.168.1.8:9119"),
            "http://192.168.1.8:9119"
        )
    }

    // MARK: - 差异预览截断

    func testPreviewTruncation() {
        let text = (1...10).map { "line \($0)" }.joined(separator: "\n")
        let preview = QuickDeployPendingChange.preview(of: text, maxLines: 6)
        XCTAssertTrue(preview.hasSuffix("\n…"))
        XCTAssertEqual(preview.components(separatedBy: "\n").count, 7)
        XCTAssertEqual(QuickDeployPendingChange.preview(of: "a\nb"), "a\nb")
    }

    // MARK: - 内存版 Stored ZIP 构造（MinimalZipReader 不校验 CRC）

    private static func makeStoredZip(entries: [(String, String)]) -> Data {
        var out = Data()
        var central = Data()
        for (path, content) in entries {
            let name = Data(path.utf8)
            let body = Data(content.utf8)
            let localOffset = out.count

            var local = Data()
            local.appendLE(UInt32(0x04034b50))
            local.appendLE(UInt16(20))
            local.appendLE(UInt16(0))
            local.appendLE(UInt16(0)) // method = stored
            local.appendLE(UInt16(0))
            local.appendLE(UInt16(0))
            local.appendLE(UInt32(0)) // crc（读取器不校验）
            local.appendLE(UInt32(body.count))
            local.appendLE(UInt32(body.count))
            local.appendLE(UInt16(name.count))
            local.appendLE(UInt16(0))
            local.append(name)
            local.append(body)
            out.append(local)

            var entry = Data()
            entry.appendLE(UInt32(0x02014b50))
            entry.appendLE(UInt16(20))
            entry.appendLE(UInt16(20))
            entry.appendLE(UInt16(0))
            entry.appendLE(UInt16(0))
            entry.appendLE(UInt16(0))
            entry.appendLE(UInt16(0))
            entry.appendLE(UInt32(0))
            entry.appendLE(UInt32(body.count))
            entry.appendLE(UInt32(body.count))
            entry.appendLE(UInt16(name.count))
            entry.appendLE(UInt16(0))
            entry.appendLE(UInt16(0))
            entry.appendLE(UInt16(0))
            entry.appendLE(UInt16(0))
            entry.appendLE(UInt32(0))
            entry.appendLE(UInt32(localOffset))
            entry.append(name)
            central.append(entry)
        }
        let cdOffset = out.count
        out.append(central)
        var eocd = Data()
        eocd.appendLE(UInt32(0x06054b50))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(entries.count))
        eocd.appendLE(UInt16(entries.count))
        eocd.appendLE(UInt32(central.count))
        eocd.appendLE(UInt32(cdOffset))
        eocd.appendLE(UInt16(0))
        out.append(eocd)
        return out
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xff))
        append(UInt8((value >> 8) & 0xff))
    }

    mutating func appendLE(_ value: UInt32) {
        append(UInt8(value & 0xff))
        append(UInt8((value >> 8) & 0xff))
        append(UInt8((value >> 16) & 0xff))
        append(UInt8((value >> 24) & 0xff))
    }
}
