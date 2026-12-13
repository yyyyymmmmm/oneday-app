import Foundation

/// 聊天主题（323 接回）：一款主题＝一整套聊天呈现——用户气泡底/字、
/// AI 底衬卡面、聊天背景、强调色、弱面（tint）全由本表一处辖；呈现层
/// 只读解析结果。主题只是给同一套令牌（DesignTokens）换值，不另起
/// 第二套令牌。
///
/// 用户可调参数收敛为 6 维：基主题（本表）、强调色、用户泡色（随基主
/// 题）、AI 卡色（随基主题）、背景（跟随主题档读本表背景行）、圆角
/// （气泡样式键）；其余细节色锁入骨架令牌、不散成开关。
///
/// 明暗预设来自有天配色手册，用户覆盖由外观偏好层单独解析。
public struct ChatTheme: Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    /// 用户气泡底（浅/暗）
    public let bubbleLight: UInt32
    public let bubbleDark: UInt32
    /// 用户气泡字（浅/暗）
    public let bubbleTextLight: UInt32
    public let bubbleTextDark: UInt32
    /// 强调色（浅/暗）：链接、引用竖线、选中态、胶囊状态点等全 App 强调面的单源
    public let accentLight: UInt32
    public let accentDark: UInt32
    /// 弱面（浅/暗）：强调的低强度版本——图标盒底、胶囊信息底、选中行底一类「强调弱面」的单源
    public let tintLight: UInt32
    public let tintDark: UInt32
    /// AI 底衬卡面（浅/暗）：助手消息全宽卡的底色
    public let aiCardLight: UInt32
    public let aiCardDark: UInt32
    /// 聊天背景（浅/暗）：背景选择取「跟随主题」时消费
    public let backgroundLight: UInt32
    public let backgroundDark: UInt32

    public init(
        id: String, displayName: String,
        bubbleLight: UInt32, bubbleDark: UInt32,
        bubbleTextLight: UInt32, bubbleTextDark: UInt32,
        accentLight: UInt32, accentDark: UInt32,
        tintLight: UInt32, tintDark: UInt32,
        aiCardLight: UInt32, aiCardDark: UInt32,
        backgroundLight: UInt32, backgroundDark: UInt32
    ) {
        self.id = id
        self.displayName = displayName
        self.bubbleLight = bubbleLight
        self.bubbleDark = bubbleDark
        self.bubbleTextLight = bubbleTextLight
        self.bubbleTextDark = bubbleTextDark
        self.accentLight = accentLight
        self.accentDark = accentDark
        self.tintLight = tintLight
        self.tintDark = tintDark
        self.aiCardLight = aiCardLight
        self.aiCardDark = aiCardDark
        self.backgroundLight = backgroundLight
        self.backgroundDark = backgroundDark
    }
}

/// The appearance picker and both renderers use the approved Hodie palette book.
public enum ChatThemes {
    public static let defaultID = "plain"
    public static let collections: [(name: String, themes: [ChatTheme])] = [
        ("清爽", [
            ChatTheme(
                id: "plain", displayName: "留白",
                bubbleLight: 0xF2F2F2, bubbleDark: 0x2B2B2B,
                bubbleTextLight: 0x181818, bubbleTextDark: 0xF3F3F3,
                accentLight: 0x222222, accentDark: 0xEBEBEB,
                tintLight: 0xFFFFFF, tintDark: 0x121212,
                aiCardLight: 0xFFFFFF, aiCardDark: 0x121212,
                backgroundLight: 0xFFFFFF, backgroundDark: 0x121212
            ),
            ChatTheme(
                id: "messageBlue", displayName: "信息蓝",
                bubbleLight: 0x0052D9, bubbleDark: 0x234F90,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFFFFFF,
                accentLight: 0x0052D9, accentDark: 0x88B6FF,
                tintLight: 0xF1F1F4, tintDark: 0x27272B,
                aiCardLight: 0xF1F1F4, aiCardDark: 0x27272B,
                backgroundLight: 0xFFFFFF, backgroundDark: 0x101012
            ),
            ChatTheme(
                id: "layeredWhite", displayName: "分层白",
                bubbleLight: 0xEDEDED, bubbleDark: 0x303030,
                bubbleTextLight: 0x191919, bubbleTextDark: 0xF2F2F2,
                accentLight: 0x087347, accentDark: 0x69D99C,
                tintLight: 0xF7F7F7, tintDark: 0x212121,
                aiCardLight: 0xF7F7F7, aiCardDark: 0x212121,
                backgroundLight: 0xFFFFFF, backgroundDark: 0x151515
            ),
            ChatTheme(
                id: "mintWhite", displayName: "薄荷白",
                bubbleLight: 0xE7F5EE, bubbleDark: 0x20382D,
                bubbleTextLight: 0x213E32, bubbleTextDark: 0xE2F6EB,
                accentLight: 0x17644D, accentDark: 0x87D5B4,
                tintLight: 0xFFFFFF, tintDark: 0x101613,
                aiCardLight: 0xFFFFFF, aiCardDark: 0x101613,
                backgroundLight: 0xFFFFFF, backgroundDark: 0x101613
            ),
            ChatTheme(
                id: "silver", displayName: "银灰",
                bubbleLight: 0xE4E8EC, bubbleDark: 0x323A43,
                bubbleTextLight: 0x2A333D, bubbleTextDark: 0xEDF0F4,
                accentLight: 0x455C72, accentDark: 0xABC4DC,
                tintLight: 0xFFFFFF, tintDark: 0x1F2328,
                aiCardLight: 0xFFFFFF, aiCardDark: 0x1F2328,
                backgroundLight: 0xF4F5F6, backgroundDark: 0x16191D
            ),
        ]),
        ("纸本", [
            ChatTheme(
                id: "linenBlue", displayName: "亚麻蓝",
                bubbleLight: 0x294A79, bubbleDark: 0x364F78,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0x0052D9, accentDark: 0x7199FF,
                tintLight: 0xE2E4EA, tintDark: 0x23252C,
                aiCardLight: 0xF1E7DE, aiCardDark: 0x26231F,
                backgroundLight: 0xFBF4EC, backgroundDark: 0x1A1815
            ),
            ChatTheme(
                id: "terracotta", displayName: "陶朱",
                bubbleLight: 0x8E3C2C, bubbleDark: 0x773D30,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0xA63826, accentDark: 0xF18A73,
                tintLight: 0xF3E0D9, tintDark: 0x37231E,
                aiCardLight: 0xF3E3D9, aiCardDark: 0x30231F,
                backgroundLight: 0xFCF3ED, backgroundDark: 0x221815
            ),
            ChatTheme(
                id: "wheat", displayName: "麦穗",
                bubbleLight: 0x6A5024, bubbleDark: 0x645025,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0x795511, accentDark: 0xE2BA64,
                tintLight: 0xEEE6D2, tintDark: 0x342D1C,
                aiCardLight: 0xF1E8D0, aiCardDark: 0x2E291C,
                backgroundLight: 0xFBF6E7, backgroundDark: 0x211D14
            ),
            ChatTheme(
                id: "olive", displayName: "橄榄笺",
                bubbleLight: 0x465830, bubbleDark: 0x475430,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0x506522, accentDark: 0xB0C779,
                tintLight: 0xE5E7D5, tintDark: 0x2A2F20,
                aiCardLight: 0xE8E9D7, aiCardDark: 0x282D21,
                backgroundLight: 0xF6F5E9, backgroundDark: 0x1B1E16
            ),
            ChatTheme(
                id: "mauve", displayName: "藕荷",
                bubbleLight: 0x72495F, bubbleDark: 0x664156,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0x87446B, accentDark: 0xD79DBC,
                tintLight: 0xEFE1E6, tintDark: 0x342630,
                aiCardLight: 0xF1E2E8, aiCardDark: 0x30232C,
                backgroundLight: 0xFBF2F4, backgroundDark: 0x221920
            ),
        ]),
        ("浓墨", [
            ChatTheme(
                id: "graphite", displayName: "石墨",
                bubbleLight: 0x353533, bubbleDark: 0x494946,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0x353533, accentDark: 0xD7D7CF,
                tintLight: 0xE2E2E1, tintDark: 0x282826,
                aiCardLight: 0xE6E6E4, aiCardDark: 0x242423,
                backgroundLight: 0xF5F5F4, backgroundDark: 0x141413
            ),
            ChatTheme(
                id: "midnightIndigo", displayName: "午夜靛",
                bubbleLight: 0x333D6B, bubbleDark: 0x3E486E,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0x404887, accentDark: 0x9FAEF4,
                tintLight: 0xE0E2ED, tintDark: 0x20253A,
                aiCardLight: 0xE2E5F1, aiCardDark: 0x21263A,
                backgroundLight: 0xF2F3F8, backgroundDark: 0x121625
            ),
            ChatTheme(
                id: "pineInk", displayName: "松烟",
                bubbleLight: 0x294C40, bubbleDark: 0x355342,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0x265B46, accentDark: 0x92C5A6,
                tintLight: 0xDCE5DF, tintDark: 0x1F2C25,
                aiCardLight: 0xE0E8E2, aiCardDark: 0x202D26,
                backgroundLight: 0xF0F4F0, backgroundDark: 0x121B17
            ),
            ChatTheme(
                id: "burgundy", displayName: "酒红",
                bubbleLight: 0x652D46, bubbleDark: 0x64364D,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0x7B304F, accentDark: 0xDC94AD,
                tintLight: 0xECDFE2, tintDark: 0x33222B,
                aiCardLight: 0xEDE1E2, aiCardDark: 0x30212A,
                backgroundLight: 0xF8F2F2, backgroundDark: 0x20151C
            ),
            ChatTheme(
                id: "ebony", displayName: "乌木",
                bubbleLight: 0x60432F, bubbleDark: 0x5B4534,
                bubbleTextLight: 0xFFFFFF, bubbleTextDark: 0xFAF7F1,
                accentLight: 0x744525, accentDark: 0xD9AC83,
                tintLight: 0xE9E1D9, tintDark: 0x2F2720,
                aiCardLight: 0xEBE3D9, aiCardDark: 0x2D251E,
                backgroundLight: 0xF6F2ED, backgroundDark: 0x1C1815
            ),
        ]),
    ]
    public static let all = collections.flatMap { $0.themes }
    public static var defaultTheme: ChatTheme { all[0] }

    // Resolve old preferences at read time, including preferences restored from backups.
    private static let legacyIDs = [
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

    public static func registeredTheme(forID id: String?) -> ChatTheme? {
        guard let id else { return nil }
        let currentID = legacyIDs[id] ?? id
        return all.first { $0.id == currentID }
    }

    public static func theme(forID id: String?) -> ChatTheme {
        registeredTheme(forID: id) ?? defaultTheme
    }
}

extension ChatTheme {
    /// Shared by the app icon exporter and Tiantian’s feathers. Keep the
    /// two warm palettes in bronze and plum without changing UI action colors.
    public var brandInks: (base: UInt32, light: UInt32) {
        switch id {
        case "terracotta": (0x805638, 0xDEB58E)
        case "burgundy": (0x5D396C, 0xCBA4DD)
        default: (accentLight, accentDark)
        }
    }

    public func actionFill(dark: Bool) -> UInt32 { dark ? accentDark : accentLight }

    public func linkColor(dark: Bool) -> UInt32 {
        if id == ChatThemes.defaultID { return dark ? 0x85B0FF : 0x0052D9 }
        return actionFill(dark: dark)
    }

    /// Resolve the theme's link hue against the surface under the text.
    public func linkColor(on background: UInt32, dark: Bool, increasedContrast: Bool = false) -> UInt32 {
        let preferred = linkColor(dark: dark)
        let minimum = increasedContrast ? 7.0 : WCAGContrast.minimumBodyTextRatio
        if WCAGContrast.ratio(hexForeground: preferred, hexBackground: background) >= minimum {
            return preferred
        }

        let ink = WCAGContrast.automaticText(on: background)
        for step in UInt32(1)..<16 {
            func channel(_ shift: UInt32) -> UInt32 {
                let source = (preferred >> shift) & 255
                let target = (ink >> shift) & 255
                return ((source * (16 - step) + target * step) / 16) << shift
            }

            let adjusted = channel(16) | channel(8) | channel(0)
            if WCAGContrast.ratio(hexForeground: adjusted, hexBackground: background) >= minimum {
                return adjusted
            }
        }
        return ink
    }

    /// 用户泡底解析（明暗的唯一出口）：浅档＝同款 bubbleLight；暗档＝同款 bubbleDark
    public func bubbleFill(dark: Bool) -> UInt32 {
        dark ? bubbleDark : bubbleLight
    }

    /// 用户泡字解析（与 bubbleFill 同出口成对）
    public func bubbleText(dark: Bool) -> UInt32 {
        dark ? bubbleTextDark : bubbleTextLight
    }

    /// AI 卡面解析：浅档＝同款 aiCardLight；暗档＝同款 aiCardDark
    public func aiCardFill(dark: Bool) -> UInt32 {
        dark ? aiCardDark : aiCardLight
    }

    /// 页底上的提示文字保持次要层级，并根据实际背景校正对比度。
    /// 自选背景可能与系统明暗相反，因此由背景亮度决定提亮还是压暗。
    public func pageHintColor(on background: UInt32, dark: Bool, increasedContrast: Bool = false) -> UInt32 {
        let ink = WCAGContrast.automaticText(on: background)
        let neutral: UInt32 = ink == 0 ? 0x666666 : 0xAAAAAA
        let accent = actionFill(dark: dark)
        let target = increasedContrast ? 7.0 : WCAGContrast.minimumBodyTextRatio
        for step in 0..<4 {
            func channel(_ shift: UInt32) -> UInt32 {
                let muted = (2 * ((neutral >> shift) & 255) + ((accent >> shift) & 255)) / 3
                let corrected = muted * UInt32(4 - step) + ((ink >> shift) & 255) * UInt32(step)
                return (corrected / 4) << shift
            }
            let color = channel(16) | channel(8) | channel(0)
            if WCAGContrast.ratio(hexForeground: color, hexBackground: background) >= target {
                return color
            }
        }
        return ink
    }

    /// 主题背景解析：背景选择取「跟随主题」档时消费本出口
    public func chatBackground(dark: Bool) -> UInt32 {
        dark ? backgroundDark : backgroundLight
    }
}
