import OneDayCore
import OneDayDesign
import SwiftUI
import XCTest
@testable import OneDayApp

final class ThemePackage503Tests: XCTestCase {

    private func sourceText(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: root.appendingPathComponent(relative),
            encoding: .utf8
        ).components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// AI 气泡宽度规矩：§503 的全宽卡口径于
    /// 2026-12-04 气泡限宽统一（用户亲点）：取消
    /// 2026-12-02 的「宽类」二分——所有助手气
    /// 泡（落定与流式直播卡）同读
    /// bubbleMaxWidthFraction＋贴合，满宽支路
    /// （capsProseWidth／hasWideSegments 分类）
    /// 不许复活；卡面仍走 DesignTokens.aiMessageBackground
    /// （主题 aiCard 读口）；§263 窄列几何（左
    /// 缘占屏比）在 ChatView 不许残留
    func testAssistantCardIsFullWidth503() throws {
        let chat = try sourceText("Sources/OneDayApp/ChatView.swift")
        XCTAssertTrue(chat.contains("AssistantProseLayout"))
        XCTAssertTrue(chat.contains("assistantBubbleMaxWidth"))
        XCTAssertFalse(
            chat.contains("capsProseWidth"),
            "2026-12-04 统一后限宽分类支路不许复活"
        )
        XCTAssertFalse(
            chat.contains("forAssistantText: livePublishedText"),
            "流式直播卡不再按快照分类判宽"
        )
        XCTAssertTrue(chat.contains("ChatBubbleBackground(user: false)"))
        XCTAssertTrue(chat.contains("bubbleFillColor: DesignTokens.UI.aiMessageBackground"))
        XCTAssertFalse(chat.contains("assistantTextWidthFraction"))
        XCTAssertFalse(chat.contains("assistantTextLeadingFraction"))
        XCTAssertFalse(chat.contains("columnCap"))
        // 限宽单源：比例与派生宽只许在 OneDayMetrics
        let metrics = try sourceText("Sources/OneDayDesign/DesignTokens.swift")
        XCTAssertTrue(metrics.contains("bubbleMaxWidthFraction"))
        XCTAssertTrue(metrics.contains("assistantProseTextWidth"))
        // 原生散文 cell 同规矩：封顶约束＋让位右缘
        let native = try sourceText("Sources/OneDayApp/ChatNativeList.swift")
        XCTAssertTrue(native.contains("assistantWidthCapConstraint"))
        XCTAssertTrue(native.contains("multiplier: OneDayMetrics.bubbleMaxWidthFraction"))
        XCTAssertTrue(native.contains("user ? DesignTokens.userBubbleFill : DesignTokens.aiMessageBackground"))
    }

    /// 文宽单源：量测三面同读 OneDayMetrics.
    /// assistantTextWidth，不许再各自拼算
    @MainActor
    func testTextWidthSingleSource503() throws {
        for width: CGFloat in [320, 402, 768] {
            let row = width - 2 * OneDayMetrics.chatMessageGutter
            let cap = row * 0.94
            let padding = 2 * OneDayMetrics.bubblePaddingH
            XCTAssertEqual(OneDayMetrics.assistantBubbleMaxWidth(screenWidth: width), cap, accuracy: 0.001)
            XCTAssertEqual(OneDayMetrics.assistantTextWidth(screenWidth: width), row - padding, accuracy: 0.001)
            XCTAssertEqual(OneDayMetrics.assistantProseTextWidth(screenWidth: width), cap - padding, accuracy: 0.001)
            XCTAssertEqual(LayoutProductService.textWidth(isUser: false, screenWidth: width),
                           cap - padding, accuracy: 0.001)
            XCTAssertEqual(LayoutProductService.textWidth(isUser: true, screenWidth: width),
                           row * 0.84 - padding, accuracy: 0.001)
        }
        let metrics = try sourceText("Sources/OneDayDesign/DesignTokens.swift")
        XCTAssertTrue(metrics.contains("static func assistantTextWidth"))
        let layout = try sourceText(
            "Sources/OneDayApp/LayoutProductService.swift")
        XCTAssertTrue(layout.contains(
            "OneDayMetrics.assistantProseTextWidth(screenWidth: screenWidth)"),
            "2026-12-04 统一后产物宽走封顶内文宽")
        let heights = try sourceText(
            "Sources/OneDayApp/ChatNativeRowHeight.swift")
        XCTAssertTrue(heights.contains(
            ".assistantTextWidth(screenWidth: screenWidth)"))
    }

    /// 预览可先试色，已应用时与聊天页共享主题、五项自定义色和页面背景规则。
    func testPreviewSharesLiveSources503() throws {
        let appearance = try sourceText("Sources/OneDayApp/AppearanceView.swift")
        let tokens = try sourceText("Sources/OneDayDesign/DesignTokens.swift")
        let chat = try sourceText("Sources/OneDayApp/ChatView.swift")
        for key in ["chatTheme", "pageBackgroundStyle", "chatBackgroundColorOverride",
                    "chatUserBubbleOverride", "chatAIBubbleOverride", "chatTextColorOverride",
                    "chatAITextColorOverride"] {
            XCTAssertTrue(appearance.contains("AppearanceStorageKeys." + key), key)
            XCTAssertTrue(tokens.contains("AppearanceStorageKeys." + key), key)
        }
        for call in ["bubbleFill(dark: dark)", "aiCardFill(dark: dark)", "bubbleText(dark: dark)",
                     "WCAGContrast.automaticText(on:"] {
            XCTAssertTrue(appearance.contains(call), call)
            XCTAssertTrue(tokens.contains(call), call)
        }
        XCTAssertTrue(appearance.contains("PageBackgroundStyle.selection(storedStyle, themeID: appliedID)"))
        XCTAssertTrue(tokens.contains("pageStyle: .selection(pageStyle, themeID: themeID)"))
        for marker in ["AppearanceThemePackSection()", "AppearancePageBackgroundSection()",
                       "ChatColorPreview(theme: previewID.map", "themeOption(item)",
                       ".background(Color(hex: paper))", "Color(hex: userInk)", "aiInk.map",
                       "userFill ?? base.bubbleFill", "aiFill ?? base.aiCardFill",
                       "if hasAnyCustomOverride { resetAllCustomizations() }"] {
            XCTAssertTrue(appearance.contains(marker), marker)
        }
        XCTAssertTrue(tokens.contains("case .accent: return palette.theme.linkColor(dark: dark)"))
        XCTAssertTrue(chat.contains("DesignTokens.chatBackground"))
        XCTAssertTrue(chat.contains("DesignTokens.userBubbleText"))
        XCTAssertFalse(appearance.contains("previewBubble"))
        XCTAssertFalse(appearance.contains("Palette.pageBG"))
        for theme in ChatThemes.all {
            for dark in [false, true] {
                let style = PageBackgroundStyle.selection(nil, themeID: theme.id)
                XCTAssertEqual(style.color(dark: dark, theme: theme), theme.chatBackground(dark: dark))
                XCTAssertEqual(style.color(dark: dark, theme: theme, custom: 0xABCDEF), 0xABCDEF)
            }
        }
    }

    /// 两页迁家：语言页承语言键与勾选行、互动页承
    /// 两反应键；外观页不再有两节残留
    func testLanguageAndReactionPagesMoved503() throws {
        let language = try sourceText(
            "Sources/OneDayApp/LanguageSettingsView.swift")
        XCTAssertTrue(language.contains("LanguageStorageKeys.appLanguage"))
        XCTAssertTrue(language.contains("AppLanguagePreference.allCases"))
        let reaction = try sourceText(
            "Sources/OneDayApp/ReactionSettingsView.swift")
        XCTAssertTrue(reaction.contains(
            "ChatReactionsFloatingBarFeature.defaultsKey"))
        XCTAssertTrue(reaction.contains(
            "ChatReactionsAISelfFeature.defaultsKey"))
        XCTAssertTrue(reaction.contains(
            "refreshSelfReactionsAvailability"))
        let appearance = try sourceText(
            "Sources/OneDayApp/AppearanceView.swift")
        XCTAssertFalse(appearance.contains("languageSection"))
        XCTAssertFalse(appearance.contains("replyPresentationSection"))
        XCTAssertFalse(appearance.contains(
            "ChatReactionsFloatingBarFeature"))
        XCTAssertFalse(appearance.contains(
            "ChatReactionsAISelfFeature"))
        // 路由与目录接线在位
        let settings = try sourceText(
            "Sources/OneDayApp/SettingsView.swift")
        XCTAssertTrue(settings.contains("LanguageSettingsView()"))
        XCTAssertTrue(settings.contains("ReactionSettingsView()"))
    }

    /// 文字大小接线：聊天页读 chatTextSize 键、映
    /// 射走 fixedDynamicTypeSize 单源、列表面施环
    /// 境覆盖；外观页有同键写口
    @MainActor
    func testTextSizeWiring503() throws {
        let chat = try sourceText("Sources/OneDayApp/ChatView.swift")
        XCTAssertTrue(chat.contains("AppearanceStorageKeys.chatTextSize"))
        XCTAssertTrue(chat.contains("fixedDynamicTypeSize"))
        XCTAssertTrue(chat.contains(".dynamicTypeSize(dynamicTypeSize)"))
        let appearance = try sourceText(
            "Sources/OneDayApp/AppearanceView.swift")
        XCTAssertTrue(appearance.contains(
            "AppearanceStorageKeys.chatTextSize"))
        let suite = "ThemePackage503." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sizes: [DynamicTypeSize?] = [nil, .small, .large, .xLarge, .xxLarge]
        XCTAssertEqual(ChatTextSizeTier.allCases.map { $0.fixedDynamicTypeSize }, sizes)
        for tier in ChatTextSizeTier.allCases {
            AppearancePreferences.setTextSizeTier(tier, in: defaults)
            XCTAssertEqual(AppearancePreferences.textSizeTier(in: defaults), tier)
        }
        // 旧偏好仍能持久化。当前界面强调色由主题提供，另在预览测试中核对。
        AppearancePreferences.setAccentOverride(0x456789, in: defaults)
        XCTAssertEqual(defaults.integer(forKey: AppearanceStorageKeys.chatAccentOverride), 0x456789)
        AppearancePreferences.setAccentOverride(nil, in: defaults)
        XCTAssertNil(defaults.object(forKey: AppearanceStorageKeys.chatAccentOverride))
    }
}
