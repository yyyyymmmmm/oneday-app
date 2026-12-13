import Foundation

/// 共用文字角色与系统样式的映射。设计层 FontRoles 读取这些定义，字号和粗细由对应的测试核对。
public enum TypeRole: String, CaseIterable {
    case screenName
    case rowTitleL
    case rowTitle
    case bodyText
    case rowSubtitle
    case meta
    case sectionLabel
    case captionText
    case badgeOnly
    case drawerNavTitle
    case drawerRowTitle
    case drawerRowTitleCurrent
    case drawerTitle
    case contentListTitle
    case pageTitle
    case groupHeader

    /// SwiftUI 文本样式名（与 FontRoles 落法同名对账）
    public enum TextStyle: String {
        case largeTitle, title, title2, title3, body, subheadline, footnote, caption
    }

    public var textStyleName: String { textStyle.rawValue }

    public var textStyle: TextStyle {
        switch self {
        case .screenName: return .title
        case .drawerTitle: return .title2
        case .pageTitle: return .largeTitle
        case .contentListTitle, .groupHeader: return .title3
        case .rowTitleL, .rowTitle, .bodyText,
             .drawerNavTitle, .drawerRowTitle,
             .drawerRowTitleCurrent: return .body
        case .rowSubtitle: return .subheadline
        case .meta, .captionText: return .footnote
        case .sectionLabel, .badgeOnly: return .caption
        }
    }

    /// 默认字号（pt，Dynamic Type 默认档的系统值）
    public var defaultPointSize: CGFloat {
        switch self {
        case .screenName: return 28
        case .drawerTitle: return 24
        case .pageTitle: return 34
        case .contentListTitle: return 20
        case .groupHeader: return 20
        case .rowTitleL, .rowTitle, .bodyText,
             .drawerNavTitle, .drawerRowTitle,
             .drawerRowTitleCurrent: return 17
        case .rowSubtitle: return 15
        case .meta, .captionText: return 13
        case .sectionLabel, .badgeOnly: return 12
        }
    }

    /// 字重档名。0.24.0 起 bold 只许 screenName（Tit-
    /// le1，抽屉身份名＝大标题/身份名配额）；其余全
    /// regular——Semi 角色已退役、Headline 不再作行题
    /// §157：medium/semibold 两档只许抽屉局部三角色
    /// （见枚举头注），不许其他角色跟进
    /// 2026-11-21：bold 配额增 drawerTitle 一席——同
    /// 为身份名（抽屉内专用、Title2 档），仍属身份
    /// 名配额内、不外溢行题
    public var weightName: String {
        switch self {
        case .screenName: return "bold"
        case .drawerTitle: return "bold"
        // §485：bold 配额增 pageTitle 一席——同为
        // 大标题类（一级页页题），仍属
        // 大标题配额内、不外溢行题；groupHeader
        // 的 semibold 与 contentListTitle 同档（局
        // 部例外、只许目标页分组头）
        case .pageTitle: return "bold"
        case .contentListTitle: return "semibold"
        case .groupHeader: return "semibold"
        case .drawerNavTitle: return "medium"
        case .drawerRowTitleCurrent: return "semibold"
        default: return "regular"
        }
    }
}

/// WCAG 对比度纯函数（0.23.0，视觉审计 G1 的实算口
/// 径）：相对亮度按 WCAG 2.x 公式（sRGB 分量先做伽马
/// 展开），比值＝(L1＋0.05)/(L2＋0.05)。审计报告里的
/// 2.75:1／4.84:1／5.2:1 皆出自此式，单测以同式复算
/// Palette 角色对，防令牌值漂移后文字对比静默跌破线。
public enum WCAGContrast {
    public static let minimumBodyTextRatio = 4.5

    public static func automaticText(on background: UInt32) -> UInt32 {
        ratio(hexForeground: 0, hexBackground: background) >= ratio(hexForeground: 0xFFFFFF, hexBackground: background) ? 0 : 0xFFFFFF
    }
    public static func relativeLuminance(
        red: Double, green: Double, blue: Double
    ) -> Double {
        func channel(_ c: Double) -> Double {
            c <= 0.03928
                ? c / 12.92
                : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red)
            + 0.7152 * channel(green)
            + 0.0722 * channel(blue)
    }

    /// 两色对比（入参为 sRGB 分量 0–1，不分主次）
    public static func ratio(
        foreground: (red: Double, green: Double, blue: Double),
        background: (red: Double, green: Double, blue: Double)
    ) -> Double {
        let l1 = relativeLuminance(
            red: foreground.red,
            green: foreground.green,
            blue: foreground.blue
        )
        let l2 = relativeLuminance(
            red: background.red,
            green: background.green,
            blue: background.blue
        )
        let (lighter, darker) = l1 >= l2 ? (l1, l2) : (l2, l1)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// hex 便捷口（0xRRGGBB）
    public static func ratio(
        hexForeground: UInt32, hexBackground: UInt32
    ) -> Double {
        func parts(_ hex: UInt32) -> (red: Double, green: Double, blue: Double) {
            (
                red: Double((hex >> 16) & 0xFF) / 255.0,
                green: Double((hex >> 8) & 0xFF) / 255.0,
                blue: Double(hex & 0xFF) / 255.0
            )
        }
        return ratio(
            foreground: parts(hexForeground),
            background: parts(hexBackground)
        )
    }
}
