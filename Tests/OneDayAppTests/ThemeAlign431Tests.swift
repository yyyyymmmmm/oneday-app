import XCTest

/// 声明式控件与触觉反馈没有可查询的触发记录。检查实际事件处理代码，忽略注释和缩进。
final class ThemeAlign431Tests: XCTestCase {

    private func fileText(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Sources/" + relative), encoding: .utf8)
            .components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// 共用件本体必须带参照口径：hierarchical 渲染＋
    /// 系统次级色（采样实证：参照展开箭头渲染
    /// #87878A≈secondaryLabel，见 §431）
    func testDisclosureChevronCarriesReferenceRendering() throws {
        let components = try fileText("OneDayDesign/Components.swift")
        XCTAssertTrue(components.contains("public struct DisclosureChevron"))
        XCTAssertTrue(components.contains(".symbolRenderingMode(.hierarchical)"))
        XCTAssertTrue(components.contains(".foregroundStyle(.secondary)"))
    }

    /// 披露箭头的渲染方式应由共享控件负责。
    func testAccessoryChevronsUnifiedIntoComponent() throws {
        for file in ["HubAuditSection", "LedgerDetailView", "FeedbackView", "SettingsView"] {
            let code = try fileText("OneDayApp/\(file).swift")
            XCTAssertTrue(code.contains("DisclosureChevron("), file)
            XCTAssertFalse(code.contains("Image(systemName: \"chevron.right\")"), file)
        }
    }

    /// 选主题、换外观、换背景、重置自定义色、变更字号都在对应操作中触发一次。
    func testAppearanceHapticPointsPresent() throws {
        let source = try fileText("OneDayApp/AppearanceView.swift")
        let code = source.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        for action in [
            "Haptics.selection() if hasAnyCustomOverride { previewID = item.id } else { apply(item.id) }",
            "if hasAnyCustomOverride { resetAllCustomizations() } chatThemeID = id previewID = nil",
            ".onChange(of: appearanceModeRaw) { _, raw in AppearanceWindowStyle.apply(raw) Haptics.selection()",
            "storedStyle = style.rawValue customColor = -1 Haptics.selection()",
            "Haptics.selection() raw.wrappedValue = -1",
            "guard index != lastIndex else { return } lastIndex = index Haptics.selection() chatTextSizeRaw = ChatTextSizeTier.allCases[index].rawValue"
        ] {
            XCTAssertTrue(code.contains(action), action)
        }
        XCTAssertEqual(code.components(separatedBy: "Haptics.selection()").count - 1, 5)
        XCTAssertTrue(code.contains("AppearanceStorageKeys.pageBackgroundStyle"))
        XCTAssertTrue(code.contains("item.actionFill(dark: isDark)"))
        XCTAssertFalse(code.contains("avatarSizeRaw"))
        XCTAssertFalse(code.contains("bubbleStyleRaw"))
        XCTAssertFalse(code.contains("appLanguageRaw"))
    }

    /// §503：语言触点随语言节迁出——新页在位、外观
    /// 页不再有语言写口
    func testLanguageHapticPointMoved503() throws {
        let language = try fileText("OneDayApp/LanguageSettingsView.swift")
        XCTAssertTrue(language.contains(
            ".odSensoryFeedback(.selection, trigger: appLanguageRaw)"))
        XCTAssertTrue(language.contains("LanguageStorageKeys.appLanguage"))
    }
}
