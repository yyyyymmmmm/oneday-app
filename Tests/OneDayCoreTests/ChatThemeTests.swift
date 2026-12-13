import OneDayCore
import XCTest

/// 聊天主题与外观偏好：注册表完整性、气泡字/强调对比闸
/// （WCAGContrast 同式实算）、默认行、持久化默认/回落/
/// round-trip。表源以 ChatTheme.swift 为准。
final class ChatThemeTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "oneday.tests.chattheme"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suiteName)
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testIndependentPageBackgrounds() {
        let theme = ChatThemes.theme(forID: "sage")
        XCTAssertEqual(PageBackgroundStyle.selection(nil, themeID: nil), .white)
        XCTAssertEqual(PageBackgroundStyle.selection(nil, themeID: "unknown"), .white)
        XCTAssertEqual(PageBackgroundStyle.selection(nil, themeID: theme.id), .theme)
        XCTAssertEqual(PageBackgroundStyle.selection("softWhite", themeID: theme.id), .softWhite)
        let pairs: [(PageBackgroundStyle, UInt32, UInt32)] = [
            (.white, 0xFFFFFF, 0x000000),
            (.softWhite, 0xFAFAFA, 0x121212),
            (.lightGray, 0xF2F2F2, 0x1C1C1E),
            (.theme, theme.backgroundLight, theme.backgroundDark)
        ]
        for (style, light, dark) in pairs {
            XCTAssertEqual(style.color(dark: false, theme: theme), light)
            XCTAssertEqual(style.color(dark: true, theme: theme), dark)
            XCTAssertEqual(style.color(dark: true, theme: theme, custom: 0x123456), 0x123456)
        }
    }

    func testRegistryShape() {
        XCTAssertEqual(ChatThemes.collections.map { $0.themes.count }, [5, 5, 5])
        XCTAssertEqual(ChatThemes.all.count, 15)
        XCTAssertEqual(Set(ChatThemes.all.map(\.id)).count, 15)
        XCTAssertEqual(ChatThemes.defaultTheme.id, ChatThemes.defaultID)
        XCTAssertEqual(ChatThemes.defaultTheme.displayName, "留白")
    }

    func testLookupFallbackAndLegacySelections() {
        XCTAssertEqual(ChatThemes.theme(forID: nil).id, "plain")
        XCTAssertEqual(ChatThemes.theme(forID: "").id, "plain")
        XCTAssertEqual(ChatThemes.theme(forID: "unknown").id, "plain")
        let aliases = [
            "ivoryTide": "linenBlue",
            "tencentBlue": "messageBlue",
            "iceBlue": "messageBlue",
            "obsidian": "midnightIndigo",
            "sage": "pineInk",
            "yiriban": "terracotta",
            "greige": "ebony",
            "sangou": "graphite",
            "rose": "mauve",
        ]
        for (old, new) in aliases {
            XCTAssertEqual(ChatThemes.registeredTheme(forID: old)?.id, new)
            XCTAssertEqual(PageBackgroundStyle.selection(nil, themeID: old), .theme)
        }
    }

    /// 全款：气泡字对气泡 ≥4.5（可读底线，旧款也须守）
    func testBubbleTextContrastGate() {
        for theme in ChatThemes.all {
            let light = WCAGContrast.ratio(
                hexForeground: theme.bubbleTextLight,
                hexBackground: theme.bubbleLight
            )
            let dark = WCAGContrast.ratio(
                hexForeground: theme.bubbleTextDark,
                hexBackground: theme.bubbleDark
            )
            XCTAssertGreaterThanOrEqual(
                light, 4.5, "\(theme.id) 浅档气泡字对比 \(light)"
            )
            XCTAssertGreaterThanOrEqual(
                dark, 4.5, "\(theme.id) 暗档气泡字对比 \(dark)"
            )
        }
    }

    func testAccentAndCardTextContrast() {
        for theme in ChatThemes.all {
            for dark in [false, true] {
                let card = theme.aiCardFill(dark: dark)
                let ink: UInt32 = dark ? 0xFFFFFF : 0x191919
                let accent = dark ? theme.accentDark : theme.accentLight
                for surface in [card, theme.chatBackground(dark: dark), dark ? theme.tintDark : theme.tintLight] {
                    XCTAssertGreaterThanOrEqual(WCAGContrast.ratio(hexForeground: accent, hexBackground: surface), 4.5, theme.id)
                }
                XCTAssertGreaterThanOrEqual(WCAGContrast.ratio(hexForeground: ink, hexBackground: card), 4.5, theme.id)
            }
        }
    }

    func testLinkTextAdaptsToThemePagesAndBubbleFills() {
        for theme in ChatThemes.all {
            for dark in [false, true] {
                let backgrounds = PageBackgroundStyle.allCases.map { $0.color(dark: dark, theme: theme) }
                    + [theme.bubbleFill(dark: dark), theme.aiCardFill(dark: dark),
                       theme.linkColor(dark: dark), 0xFFFFFF, 0x000000, 0x777777, 0xD584BA, 0x17384A]
                for background in backgrounds {
                    for increased in [false, true] {
                        let link = theme.linkColor(on: background, dark: dark, increasedContrast: increased)
                        let maxContrast = WCAGContrast.ratio(
                            hexForeground: WCAGContrast.automaticText(on: background), hexBackground: background
                        )
                        let minimum = increased ? min(7, maxContrast) : WCAGContrast.minimumBodyTextRatio
                        XCTAssertGreaterThanOrEqual(
                            WCAGContrast.ratio(hexForeground: link, hexBackground: background), minimum,
                            "\(theme.id) dark=\(dark) background=\(background) increased=\(increased)"
                        )
                    }
                }
            }
        }

        let blue = ChatThemes.theme(forID: "messageBlue")
        let olive = ChatThemes.theme(forID: "olive")
        XCTAssertEqual(blue.linkColor(on: 0xFFFFFF, dark: false), blue.linkColor(dark: false))
        XCTAssertEqual(olive.linkColor(on: 0xFFFFFF, dark: false), olive.linkColor(dark: false))
        XCTAssertNotEqual(blue.linkColor(on: 0xFFFFFF, dark: false), olive.linkColor(on: 0xFFFFFF, dark: false))
    }

    func testHubHintFollowsThemeEvenWhenPageStyleIsFixed() {
        for dark in [false, true] {
            let page: UInt32 = dark ? 0x121212 : 0xFFFFFF
            let blue = ChatThemes.theme(forID: "messageBlue").pageHintColor(on: page, dark: dark)
            let green = ChatThemes.theme(forID: "pineInk").pageHintColor(on: page, dark: dark)
            XCTAssertNotEqual(blue, green)
        }
    }

    func testHubHintContrastOnEveryPageStyleAndCustomBackground() {
        for theme in ChatThemes.all {
            for dark in [false, true] {
                let backgrounds = PageBackgroundStyle.allCases.map { $0.color(dark: dark, theme: theme) }
                    + [theme.tintLight, theme.tintDark, 0xFFFFFF, 0x000000, 0x777777, 0xD584BA, 0x17384A]
                for page in backgrounds {
                    for increased in [false, true] {
                        let hint = theme.pageHintColor(on: page, dark: dark, increasedContrast: increased)
                        let best = WCAGContrast.ratio(
                            hexForeground: WCAGContrast.automaticText(on: page), hexBackground: page
                        )
                        let target = increased ? min(7.0, best) : WCAGContrast.minimumBodyTextRatio
                        XCTAssertGreaterThanOrEqual(
                            WCAGContrast.ratio(hexForeground: hint, hexBackground: page), target,
                            "\(theme.id) dark=\(dark) page=\(page) increased=\(increased)"
                        )
                    }
                }
            }
        }
    }

    func testAvatarTierMapping() {
        XCTAssertEqual(
            AvatarSizeTier.allCases, [.small, .medium, .large]
        )
        XCTAssertEqual(AvatarSizeTier.small.capsulePointSize, 24)
        XCTAssertEqual(AvatarSizeTier.medium.capsulePointSize, 28)
        XCTAssertEqual(AvatarSizeTier.large.capsulePointSize, 34)
        XCTAssertEqual(AvatarSizeTier.small.emptyStatePointSize, 48)
        XCTAssertEqual(AvatarSizeTier.medium.emptyStatePointSize, 56)
        XCTAssertEqual(AvatarSizeTier.large.emptyStatePointSize, 68)
        for tier in AvatarSizeTier.allCases {
            XCTAssertEqual(
                tier.emptyStatePointSize, tier.capsulePointSize * 2
            )
            XCTAssertEqual(AvatarSizeTier(rawValue: tier.rawValue), tier)
            XCTAssertFalse(tier.displayName.isEmpty)
        }
    }

    /// 持久化：未设＝默认象牙；写入 round-trip；脏值回落
    func testPersistenceDefaultsAndRoundTrip() {
        XCTAssertEqual(
            AppearancePreferences.chatTheme(in: defaults).id, "plain"
        )
        XCTAssertEqual(
            AppearancePreferences.avatarTier(in: defaults), .medium
        )
        AppearancePreferences.setChatTheme(id: "greige", in: defaults)
        XCTAssertEqual(
            AppearancePreferences.chatTheme(in: defaults).id, "ebony"
        )
        XCTAssertEqual(
            defaults.string(forKey: AppearanceStorageKeys.chatTheme),
            "greige"
        )
        AppearancePreferences.setAvatarTier(.large, in: defaults)
        XCTAssertEqual(
            AppearancePreferences.avatarTier(in: defaults), .large
        )
        XCTAssertEqual(
            defaults.string(forKey: AppearanceStorageKeys.avatarSize),
            "large"
        )
        defaults.set("junk", forKey: AppearanceStorageKeys.chatTheme)
        defaults.set("junk", forKey: AppearanceStorageKeys.avatarSize)
        XCTAssertEqual(
            AppearancePreferences.chatTheme(in: defaults).id, "plain"
        )
        XCTAssertEqual(
            AppearancePreferences.avatarTier(in: defaults), .medium
        )
    }

    func testStorageKeysPinned() {
        XCTAssertEqual(AppearanceStorageKeys.appearanceMode, "appearanceMode")
        XCTAssertEqual(AppearanceStorageKeys.chatTheme, "chatTheme")
        XCTAssertEqual(AppearanceStorageKeys.avatarSize, "avatarSize")
    }
}

extension ChatThemeTests {
    /// 整包解析出口成对钉
    func testThemePackageResolution() {
        for theme in ChatThemes.all {
            XCTAssertEqual(
                theme.aiCardFill(dark: false), theme.aiCardLight, theme.id
            )
            XCTAssertEqual(
                theme.aiCardFill(dark: true), theme.aiCardDark, theme.id
            )
            XCTAssertEqual(
                theme.chatBackground(dark: false),
                theme.backgroundLight, theme.id
            )
            XCTAssertEqual(
                theme.chatBackground(dark: true),
                theme.backgroundDark, theme.id
            )
            XCTAssertEqual(
                theme.bubbleFill(dark: false), theme.bubbleLight, theme.id
            )
            XCTAssertEqual(
                theme.bubbleText(dark: false), theme.bubbleTextLight, theme.id
            )
            XCTAssertEqual(
                theme.bubbleFill(dark: true), theme.bubbleDark, theme.id
            )
            XCTAssertEqual(
                theme.bubbleText(dark: true), theme.bubbleTextDark, theme.id
            )
        }
    }

    func testTextSizeTier503() {
        XCTAssertEqual(
            AppearancePreferences.textSizeTier(in: defaults), .system
        )
        AppearancePreferences.setTextSizeTier(.large, in: defaults)
        XCTAssertEqual(
            AppearancePreferences.textSizeTier(in: defaults), .large
        )
        defaults.set("junk", forKey: AppearanceStorageKeys.chatTextSize)
        XCTAssertEqual(
            AppearancePreferences.textSizeTier(in: defaults), .system
        )

        XCTAssertEqual(ChatTextSizeTier.allCases.count, 5)
    }

    func testThemeBubbleLightPinned() {
        let expected: [String: UInt32] = [
            "plain": 0xF2F2F2,
            "messageBlue": 0x0052D9,
            "layeredWhite": 0xEDEDED,
            "mintWhite": 0xE7F5EE,
            "silver": 0xE4E8EC,
            "linenBlue": 0x294A79,
            "terracotta": 0x8E3C2C,
            "wheat": 0x6A5024,
            "olive": 0x465830,
            "mauve": 0x72495F,
            "graphite": 0x353533,
            "midnightIndigo": 0x333D6B,
            "pineInk": 0x294C40,
            "burgundy": 0x652D46,
            "ebony": 0x60432F,
        ]
        XCTAssertEqual(Set(ChatThemes.all.map(\.id)), Set(expected.keys))
        for theme in ChatThemes.all {
            XCTAssertEqual(
                theme.bubbleLight, expected[theme.id],
                "\(theme.id) bubbleLight 漂移"
            )
        }
    }
}
