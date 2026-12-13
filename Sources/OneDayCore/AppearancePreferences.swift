import Foundation

/// 外观存储键：模式／主题／头像档／气泡形状／文字大小档＋四项自定义色覆盖
/// （用户泡／AI 泡／聊天背景／字色）。本枚举是键名的单一出处——AppStorage
/// 与 UserDefaults 读口都引此，不许再散写字面量。
public enum AppearanceStorageKeys {
    public static let pageBackgroundStyle = "pageBackgroundStyle"
    public static let appearanceMode = "appearanceMode"
    public static let chatTheme = "chatTheme"
    public static let avatarSize = "avatarSize"
    public static let showTopBarAvatar = "appearance.showTopBarAvatar"
    public static let showTopBarNameCapsule = "appearance.showTopBarNameCapsule"
    public static let chatBubbleStyle = "chatBubbleStyle"
    public static let chatTextSize = "chatTextSize"
    /// 自定义 AI 气泡背景色覆盖（hex 整数，未设＝跟随主题）
    public static let chatAIBubbleOverride = "chatAIBubbleOverride"
    /// 自定义用户气泡背景色覆盖（hex 整数，未设＝跟随主题）
    public static let chatUserBubbleOverride = "chatUserBubbleOverride"
    /// 自定义聊天背景色覆盖（hex 整数，未设＝跟随主题）
    public static let chatBackgroundColorOverride = "chatBackgroundColorOverride"
    /// 自定义聊天字体颜色覆盖（hex 整数，未设＝跟随主题自动对比）
    public static let chatTextColorOverride = "chatTextColorOverride"
    /// 助手字体颜色覆盖（hex 整数，未设＝按助手气泡底色自动适配可读色）
    public static let chatAITextColorOverride = "chatAITextColorOverride"
    /// Legacy keys retained so existing installations and archived settings tests decode safely.
    public static let chatAccentOverride = "chatAccentOverride"
    public static let chatBackground = "chatBackground"
    public static let chatBackgroundPattern = "chatBackgroundPattern"
}

/// Canvas shared by native lists and SwiftUI pages. The saved custom color takes priority.
public enum PageBackgroundStyle: String, CaseIterable, Sendable {
    case white, softWhite, lightGray, theme

    public static func selection(_ raw: String?, themeID: String?) -> Self {
        if let raw, let style = Self(rawValue: raw) { return style }
        // An installation with an explicitly selected theme already has a preferred canvas.
        if ChatThemes.registeredTheme(forID: themeID) != nil { return .theme }
        return .white
    }

    public func color(dark: Bool, theme: ChatTheme, custom: UInt32? = nil) -> UInt32 {
        if let custom { return custom }
        switch self {
        case .white: return dark ? 0x000000 : 0xFFFFFF
        case .softWhite: return dark ? 0x121212 : 0xFAFAFA
        case .lightGray: return dark ? 0x1C1C1E : 0xF2F2F2
        case .theme: return theme.chatBackground(dark: dark)
        }
    }
}

/// Legacy background choices accepted from older saved preferences.
public enum ChatBackgroundStyle: String, CaseIterable, Sendable {
    case standard, theme, warmPaper, mistBlue, sagePaper, mist, slate
    case wechatGray, gptGray, dots, grid, diagonal
}

/// 虚拟形象大小三档（0.26.0）：作用面＝聊天页顶部身
/// 份胶囊头像＋聊天空态形象（枢纽大头像 110 与连接页
/// 吉祥物不在辖区——那是品牌呈现面、非聊天形象）。
/// 中档 28＝现行胶囊头像边长锚（0.22.0 定版），小
/// 24/大 34 按胶囊 ViewThatFits 布局不破落值：名字
/// 恒 fixedSize＋最高优先级、胶囊宽随内容自适应，
/// 头像 ±6 不挤断名字（构造论证见 §53）。
public enum AvatarSizeTier: String, CaseIterable, Identifiable, Sendable {
    case small
    case medium
    case large

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        }
    }

    /// 身份胶囊头像边长（聊天胶囊与 IdentityAnchor
    /// 三面同源共用此档，见 §53 的同源顺带登记）
    public var capsulePointSize: CGFloat {
        switch self {
        case .small: return 24
        case .medium: return 28
        case .large: return 34
        }
    }

    /// 聊天空态形象边长：胶囊档的等比放大呈现
    /// （×2，同源同比例；随 ChatTheme 误删、323 接回）
    public var emptyStatePointSize: CGFloat {
        capsulePointSize * 2
    }
}

/// 外观偏好读口（UserDefaults 之上的类型化薄封装——未设/脏值一律回定版默认）。
public enum AppearancePreferences {
    /// 写外观模式；传 nil＝删键回跟随系统。
    public static func setAppearanceMode(
        _ raw: String?, in defaults: UserDefaults = .standard
    ) {
        if let raw {
            defaults.set(raw, forKey: AppearanceStorageKeys.appearanceMode)
        } else {
            defaults.removeObject(forKey: AppearanceStorageKeys.appearanceMode)
        }
    }

    public static func avatarTier(
        in defaults: UserDefaults = .standard
    ) -> AvatarSizeTier {
        let raw = defaults.string(forKey: AppearanceStorageKeys.avatarSize)
        return AvatarSizeTier(rawValue: raw ?? "") ?? .medium
    }

    public static func setAvatarTier(
        _ tier: AvatarSizeTier, in defaults: UserDefaults = .standard
    ) {
        defaults.set(
            tier.rawValue, forKey: AppearanceStorageKeys.avatarSize
        )
    }

    /// 气泡样式（形状：定版／圆润／利落，未设/脏值回定版 standard）
    public static func bubbleStyle(
        in defaults: UserDefaults = .standard
    ) -> ChatBubbleStyle {
        let raw = defaults.string(
            forKey: AppearanceStorageKeys.chatBubbleStyle
        )
        return ChatBubbleStyle(rawValue: raw ?? "") ?? .standard
    }

    public static func setBubbleStyle(
        _ style: ChatBubbleStyle,
        in defaults: UserDefaults = .standard
    ) {
        defaults.set(
            style.rawValue,
            forKey: AppearanceStorageKeys.chatBubbleStyle
        )
    }

    public static func textSizeTier(
        in defaults: UserDefaults = .standard
    ) -> ChatTextSizeTier {
        let raw = defaults.string(
            forKey: AppearanceStorageKeys.chatTextSize
        )
        return ChatTextSizeTier(rawValue: raw ?? "") ?? .system
    }

    public static func setTextSizeTier(
        _ tier: ChatTextSizeTier,
        in defaults: UserDefaults = .standard
    ) {
        defaults.set(
            tier.rawValue, forKey: AppearanceStorageKeys.chatTextSize
        )
    }

    /// 当前主题（未设/脏值回默认留白）。
    public static func chatTheme(
        in defaults: UserDefaults = .standard
    ) -> ChatTheme {
        ChatThemes.theme(
            forID: defaults.string(forKey: AppearanceStorageKeys.chatTheme)
        )
    }

    public static func setChatTheme(
        id: String, in defaults: UserDefaults = .standard
    ) {
        defaults.set(id, forKey: AppearanceStorageKeys.chatTheme)
    }

    public static func backgroundStyle(
        in defaults: UserDefaults = .standard
    ) -> ChatBackgroundStyle {
        ChatBackgroundStyle(
            rawValue: defaults.string(forKey: AppearanceStorageKeys.chatBackground)
                ?? ""
        ) ?? .standard
    }

    public static func setBackgroundStyle(
        _ style: ChatBackgroundStyle,
        in defaults: UserDefaults = .standard
    ) {
        defaults.set(style.rawValue, forKey: AppearanceStorageKeys.chatBackground)
    }

    public static func setAccentOverride(
        _ hex: UInt32?, in defaults: UserDefaults = .standard
    ) {
        setHexOverride(hex, forKey: AppearanceStorageKeys.chatAccentOverride, in: defaults)
    }

    /// 自定义色覆盖读口（未设＝nil，跟随主题；存量值按 hex 整数读回，范围外脏值回 nil）。
    public static func aiBubbleOverride(
        in defaults: UserDefaults = .standard
    ) -> UInt32? {
        hexOverride(forKey: AppearanceStorageKeys.chatAIBubbleOverride, in: defaults)
    }

    public static func setAIBubbleOverride(
        _ hex: UInt32?, in defaults: UserDefaults = .standard
    ) {
        setHexOverride(hex, forKey: AppearanceStorageKeys.chatAIBubbleOverride, in: defaults)
    }

    public static func userBubbleOverride(
        in defaults: UserDefaults = .standard
    ) -> UInt32? {
        hexOverride(forKey: AppearanceStorageKeys.chatUserBubbleOverride, in: defaults)
    }

    public static func setUserBubbleOverride(
        _ hex: UInt32?, in defaults: UserDefaults = .standard
    ) {
        setHexOverride(hex, forKey: AppearanceStorageKeys.chatUserBubbleOverride, in: defaults)
    }

    public static func backgroundColorOverride(
        in defaults: UserDefaults = .standard
    ) -> UInt32? {
        hexOverride(forKey: AppearanceStorageKeys.chatBackgroundColorOverride, in: defaults)
    }

    public static func setBackgroundColorOverride(
        _ hex: UInt32?, in defaults: UserDefaults = .standard
    ) {
        setHexOverride(hex, forKey: AppearanceStorageKeys.chatBackgroundColorOverride, in: defaults)
    }

    public static func textColorOverride(
        in defaults: UserDefaults = .standard
    ) -> UInt32? {
        hexOverride(forKey: AppearanceStorageKeys.chatTextColorOverride, in: defaults)
    }

    public static func setTextColorOverride(
        _ hex: UInt32?, in defaults: UserDefaults = .standard
    ) {
        setHexOverride(hex, forKey: AppearanceStorageKeys.chatTextColorOverride, in: defaults)
    }

    public static func aiTextColorOverride(
        in defaults: UserDefaults = .standard
    ) -> UInt32? {
        hexOverride(forKey: AppearanceStorageKeys.chatAITextColorOverride, in: defaults)
    }

    public static func setAITextColorOverride(
        _ hex: UInt32?, in defaults: UserDefaults = .standard
    ) {
        setHexOverride(hex, forKey: AppearanceStorageKeys.chatAITextColorOverride, in: defaults)
    }

    private static func hexOverride(
        forKey key: String, in defaults: UserDefaults
    ) -> UInt32? {
        guard defaults.object(forKey: key) != nil else { return nil }
        let value = defaults.integer(forKey: key)
        guard value >= 0, value <= 0xFFFFFF else { return nil }
        return UInt32(value)
    }

    private static func setHexOverride(
        _ hex: UInt32?, forKey key: String, in defaults: UserDefaults
    ) {
        if let hex {
            defaults.set(Int(hex), forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
