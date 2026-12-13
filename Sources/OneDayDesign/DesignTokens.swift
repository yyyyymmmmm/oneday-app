import OneDayCore
import SwiftUI

// MARK: - 共用设计令牌，使用说明见根目录 DESIGN.md

/// 基础圆角。页面和组件的专用间距与尺寸见 OneDayMetrics。
public enum CornerRadius {
    /// 同心圆角：内层元素圆角 = 容器圆角 − 内边距，下限 2pt。
    public static func concentric(container: CGFloat, padding: CGFloat) -> CGFloat {
        max(container - padding, 2)
    }
}

// MARK: - Elevation 阴影两档（§247.3 美化标尺细则）
// 0.4.0 废止的是「内容层通用阴影表」——内容层零阴影
// 的宪法不变。本节立的是全仓仅许的两档现行阴影，档
// 外新增阴影须先修本节入账（§247.3）：
// - 档 F 浮件档：浮动功能层小件（圆钮类）自浮纸面抬
//   起的唯一参数组，色走 DesignTokens.shadowBase 派生；
// - 档 D 抽屉缘档：抽屉右缘的系统近似档，参数在
//   DrawerMotion（App 层，DrawerContainerView 消费，
//   原例外 E5）——本节只登记其存在与唯一落点，不迁值。
// 另有例外 X1「字形影」：白色符号/文字的可读性背光
// （shadow 半径 ≤2、默认色、无偏移），仅许符号本体、
// 禁作卡面/容器 Elevation 使用，落点在 §247.3 登记。

public enum ElevationTokens {
    /// 档 F 浮件档·不透明度（配 DesignTokens.shadowBase）
    public static let floatingOpacity: Double = 0.12
    /// 档 F 浮件档·模糊半径
    public static let floatingRadius: CGFloat = 4
    /// 档 F 浮件档·纵向偏移
    public static let floatingY: CGFloat = 1

    /// Raised message snapshots and the attachment sheet share the same blur.
    public static let overlayRadius: CGFloat = 16
    public static let liftedMessageY: CGFloat = 6
    public static let sheetY: CGFloat = -4
    public static let glyphRadius: CGFloat = 2
}

// MARK: - 动效令牌与减弱动态效果适配

public enum MotionTokens {
    /// press：一切点按反馈（150ms 内出）。OneDay 定版值
    /// （审查 E-5 确认为强项：按下即响应、只动 opacity/
    /// transform）；礼记同档为 snappy 0.22，本 App 不跟
    /// ——档位对齐、取值按自家实测口径，如实记于 §17
    public static let press = Animation.easeOut(duration: 0.15)
    /// swap：内容替换、错误出现、步骤状态变化、折叠展开
    public static let swap = Animation.easeInOut(duration: 0.2)
    /// swap 的时长（UIView.animate 侧同源取用；查看器
    /// 卡↔沉浸换几何时 UIKit 自己动，不许另写字面量）
    public static let swapDuration: TimeInterval = 0.2
    /// disclosure（2026-12-04）：「已思考」／工具卡一族
    /// 行内展开收起专用。与 swap 同为 easeInOut，取 0.26
    /// ——这类展开**同时带动行高**（原生列表的失效冲刷
    /// 在同一曲线里跑），0.2 追不上行高合成的排空节拍，
    /// 真机读作「字先浮出来、行后硬跳」。时长另出
    /// disclosureDuration 供 UIView.animate 同源取用，
    /// 两侧不许各写一份字面量
    public static let disclosure = Animation.easeOut(duration: 0.28)
    public static let disclosureDuration: TimeInterval = 0.28
    /// sectionCollapse：分区折叠及箭头旋转，smooth
    /// 0.25/0.3s 按相差 ≤0.05s 收为同档。既有 swap/
    /// pageCrossfade 为 easeInOut，其余弹簧参数也非
    /// smooth 默认形状，故独立保留折叠面的 0.3s 观感。
    public static let sectionCollapse = Animation.smooth(duration: 0.3)
    /// systemDefault：原无参 withAnimation 的定位滚动与
    /// 提示退出，保留平台默认弹簧。它无显式时长可与
    /// 既有档比较，也非本册定制弹簧，不猜参数强行并档。
    public static let systemDefault = Animation.default
    /// liquidSpring：跟手位移、选择指示器滑移（礼记定版
    /// 值 interactiveSpring 0.34/0.72；0.3.2 起取代旧
    /// indicator 档，旧值 spring(0.35, 0.85) 退役）
    public static let liquidSpring = Animation.interactiveSpring(
        response: 0.34, dampingFraction: 0.72
    )
    /// entrance：偶发入场，每屏至多一次
    public static let entrance = Animation.easeOut(duration: 0.45)
    /// 页面交叉淡化（礼记定版值 0.25，0.3.2 对齐）
    public static let pageCrossfade = Animation.easeInOut(duration: 0.25)
    /// streamIn：流式词元渐显入场（§14 条 4 定版 120ms）
    public static let streamIn = Animation.easeOut(duration: 0.12)
    /// 条 9 定版弹簧·拖拽类（0.3.0，§14）：stiffness
    /// 1200 / damping 80——换算阻尼比 ζ≈1.15（过阻尼、
    /// 零回弹），抽屉拖动跟随与归位、一切拖拽类交互走它。
    /// 速度交接注（审查 E-2）：SwiftUI 无初速度参数，松手
    /// 瞬间以动量投影定去向＋本弹簧归位近似，为平台上限
    /// **0.7.1 注**：上句「平台上限」的自认已过时（iOS
    /// 17+ 弹簧重定向保速、interactiveSpring 专为手势交
    /// 接而设，chrome 裁决档 §2.4）；**抽屉用途自 0.7.1
    /// 起由 drawerSpring 取代**（裁决 §3.5 S7），本档其
    /// 余拖拽类用途暂不动、逐项另核
    public static let dragSpring = Animation.interpolatingSpring(
        stiffness: 1200, damping: 80
    )
    /// drawerSpring：抽屉归位弹簧的 SwiftUI 镜像
    /// （§313 换代立镜像；§322 随单源重定版；§351
    /// 再换代）：定版单源在 OneDayCore.Drawer-
    /// SpringTiming（response 0.27/ζ 0.90——
    /// 2026-11-22 Muse 真机视频轨迹拟合，见单源
    /// 注；§322 档 0.35/ζ 0.85 随之作废、其
    /// 2026-11-17 录屏拟合出处转沿革），本令牌只
    /// 以同字面值镜像供令牌册完整性（新壳层归位
    /// 走 UIKit 容器、无 SwiftUI 消费方），两处由
    /// 单测逐项对钉。再旧值 response 0.34/ζ 0.86
    /// （0.7.1 S7）早已作废
    public static let drawerSpring = Animation.interactiveSpring(
        response: 0.27, dampingFraction: 0.90
    )
    /// 条 9 定版弹簧·小动作（0.3.0，§14）：stiffness
    /// 380 / damping 18——换算阻尼比 ζ≈0.46（欠阻尼、
    /// 微弹），点赞类点按反馈、徽标与浮钮的出现/跳动走它
    public static let microSpring = Animation.interpolatingSpring(
        stiffness: 380, damping: 18
    )

    /// selectionSpring：选择指示器滑移（0.36.2 新增，
    /// 动效宪法默认档——spring(response 0.35,
    /// dampingFraction 1.0)）：点按触发、无手势来源
    /// 的滑移零回弹（宪法条 3），与 liquidSpring 的
    /// 跟手档（0.72 有回弹）分工；首个消费面＝文件页
    /// 分段控件药丸 matchedGeometry 滑移
    public static let selectionSpring = Animation.spring(
        response: 0.35, dampingFraction: 1.0
    )

    /// 回底滚动弹簧（手感 A 档，2026-11-13）：人发起
    /// 的回底滚动（回底钮／键盘锚底）专用档——参数
    /// 不在本册写死，单出 Core BottomScrollSpring
    /// （ζ＝1.0 无过冲、响应按滚动距离缩放封顶），
    /// 本工厂是其唯一 Design 出口：旧路 pageCross-
    /// fade（easeInOut 固定 0.25s、与距离无关的高速
    /// 甩动）自此退出回底路径（pageCrossfade 本档留
    /// 给页面交叉淡化原职）。调用方仍经 resolved()
    /// 出口（Reduce Motion 即瞬时）
    public static func scrollToBottomSpring(
        distance: CGFloat
    ) -> Animation {
        Animation.spring(
            response: BottomScrollSpring.response(
                forDistance: distance
            ),
            dampingFraction: BottomScrollSpring
                .dampingFraction
        )
    }

    /// Reduce Motion 降级口径：开启时返回 nil（调用方以
    /// withAnimation(resolved) 包裹，nil 即瞬时切换）；Reduce
    /// Transparency 的降级由系统玻璃自动回退实色，不在代码层处理。
    public static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

/// Localize animation to an actual page or pane selection; data refreshes do not trigger it.
private struct PageSelectionMotion<Value: Equatable>: ViewModifier {
    let selection: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(MotionTokens.resolved(MotionTokens.pageCrossfade, reduceMotion: reduceMotion),
                          value: selection)
    }
}

public extension View {
    func pageSelectionMotion<Value: Equatable>(_ selection: Value) -> some View {
        modifier(PageSelectionMotion(selection: selection))
    }
}

// MARK: - 图片查看器落值（卡态形态）

/// 图片查看器卡态的尺寸真源（0.36.4，体验三件规格
/// §3.5；Muse 录屏逐帧量测口径）：卡左右边距 16、
/// 卡圆角 16、关闭圆钮 44、工具胶囊高 40。沉浸态
/// 无尺寸面（黑底全幅、图面走 ZoomableImageView 的
/// aspect-fit 本体），不在本表。数值由 ImageViewer-
/// SpecTests 钉死防回潮。
public enum ImageViewerSpec {
    /// 卡左右边距（卡宽＝屏宽 − 2×本值）
    public static let cardHorizontalMargin: CGFloat = 16
    /// 卡态顶部让位：关闭钮 44 ＋ 呼吸 12（另加安全区，
    /// 由承载在 layoutSubviews 里叠）。OpenBot 查看器
    /// 的 box 同口径：顶部 chrome 的高度不进图区
    public static let cardChromeTop: CGFloat = 56
    /// 卡态底部让位：无底栏，只留呼吸；多图页码浮
    /// 在图上、不占位（对齐 OpenBot 的 CHROME_GAP）
    public static let cardChromeBottom: CGFloat = 24
    /// 卡圆角
    public static let cardCorner: CGFloat = 16
    /// 关闭圆钮直径（兼命中域，≥44 口径同值）
    public static let closeButtonDiameter: CGFloat = 44
    /// 工具胶囊高（内含下载＋更多两钮，命中高同值）
    public static let chromeCapsuleHeight: CGFloat = 40
    /// 胶囊内单钮宽（两钮并排＋间隙≈实测胶囊宽 93）
    public static let chromeButtonWidth: CGFloat = 44
}
public enum DesignTokens {

    // MARK: - 背景（HIG 语义色）

    /// 页面底：与聊天页底单源（主题纸底＋背景覆盖），全 App 同一纸底。
    public static var pageBackground: Color { chatBackground }
    /// 列表行底：与页面底同值（单源）。
    public static var rowBackground: Color { pageBackground }
    public static let settingsSurface = Color(ThemeColorRole.settingsSurface)
    /// A custom page can be dark while its settings cards remain light, or vice versa.
    public static let settingsText = Color(ThemeColorRole.settingsText)
    public static let settingsHint = Color(ThemeColorRole.settingsHint)
    public static let disabledActionFill = Color(ThemeColorRole.disabledActionFill)
    public static let disabledActionText = Color(ThemeColorRole.disabledActionText)
    /// Keep explanatory text visually distinct from selectable actions on the same form.
    public static let mutedPageText = Color(ThemeColorRole.formHint)
    public static let formHint = mutedPageText
    /// File actions use neutral paper and a quiet secondary capsule. Only
    /// the action hue comes from the selected palette.
    public static let filePaper = dynamicColor(light: 0xEDEEEF, dark: 0x454549)
    public static let fileFold = dynamicColor(light: 0xFFFFFF, dark: 0x77777B)
    public static let fileActionSurface = dynamicColor(light: 0xEAEAEA, dark: 0x2C2C2E)
    public static let fileActionFill = Color(ThemeColorRole.fileAction)
    public static let fileActionText = Color(ThemeColorRole.onFileAction)
    public static let formFieldHint = Color(ThemeColorRole.formFieldHint)
    /// Starter suggestions use the same theme tint and contrast pairing as settings cards.
    public static let promptSurface = settingsSurface
    public static let promptTitle = settingsText
    public static let promptSubtitle = settingsHint
    public static let selectionSurface = Color(ThemeColorRole.selectionSurface)
    public static let usageTrack = Color(ThemeColorRole.usageTrack)
    public static let attachmentSurface = Color(ThemeColorRole.attachmentSurface)
    public static let attachmentPanelSurface = Color(ThemeColorRole.attachmentPanelSurface)
    public static let attachmentHint = Color(ThemeColorRole.attachmentHint)
    public static let attachmentControlSurface = Color(ThemeColorRole.attachmentControlSurface)
    public static let attachmentControlText = Color(ThemeColorRole.attachmentControlText)
    /// 卡面：HIG secondarySystemBackground（浅 #F2F2F7／深 #1C1C1E）。
    public static let cardSurface = Color(.secondarySystemBackground)
    /// 聊天页底：与页面共享背景预设、主题色和自定义颜色的解析。
    public static let chatBackground = Color(ThemeColorRole.background)
    /// Sheet 底：HIG systemBackground（不许手铺 material）。
    public static let sheetBackground = Color(.systemBackground)
    /// 输入框／字段底：HIG secondarySystemBackground。
    public static let fieldFill = Color(.secondarySystemBackground)
    /// 分组表底：HIG systemGroupedBackground。
    public static let groupedBackground = Color(.systemGroupedBackground)
    /// 三级底：HIG tertiarySystemBackground。
    public static let tertiaryBackground = Color(.tertiarySystemBackground)

    // MARK: - 气泡（主题换值：同一套令牌、主题换值）

    /// AI 消息底：主题 aiCard（正文独立成泡、泡色走主题；覆盖在位即固定色）。
    public static let aiMessageBackground = Color(ThemeColorRole.assistantFill)
    public static let userBubbleFill = Color(ThemeColorRole.userFill)
    public static let userBubbleText = Color(ThemeColorRole.userText)
    public static let aiMessageText = Color(ThemeColorRole.assistantText)

    // MARK: - 文字（HIG 四档灰＋语义色）

    /// 仅供直接绘制在主题页底上的文案使用。
    public static let pageText = Color(ThemeColorRole.pageText)
    public static let pageHint = Color(ThemeColorRole.pageHint)
    public static let primaryText = Color(.label)
    public static let secondaryText = Color(.secondaryLabel)
    public static let tertiaryText = Color(.tertiaryLabel)
    public static let quaternaryText = Color(.quaternaryLabel)
    /// 操作与链接取自全局主题；留白保留品牌蓝链接和中性发送键。
    public static let accent = Color(ThemeColorRole.accent)
    public static let linkText = linkText(on: pageBackground)

    /// Resolves a text link for the surface beneath it, including custom fills.
    public static func linkText(on background: Color) -> Color {
        Color(LinkTextStyle(background: background))
    }

    public static let sendActionFill = Color(ThemeColorRole.sendAction)
    public static let sendActionText = Color(ThemeColorRole.sendActionText)
    public static let success = Color(.systemGreen)
    public static let warning = Color(.systemOrange)
    public static let danger = Color(.systemRed)
    public static let separator = Color(.separator)
    /// 成功／警告／危险文字档：同色系（HIG 系统色，浅／深自适应）。
    public static let successText = Color(.systemGreen)
    public static let warningText = Color(.systemOrange)
    public static let dangerText = Color(.systemRed)

    // MARK: - 装饰（仅装饰，不进文字／按钮）

    /// 天象金（太阳／月亮／星星专用）：浅 #FFB800／深 #FFC93C。
    public static let celestialGold = dynamicColor(light: 0xFFB800, dark: 0xFFC93C)
    /// 潮汐聆听 crest 粉蓝 #BFD3EA（深档 α0.7）。
    public static let tideListeningCrest = dynamicColor(light: 0xBFD3EA, dark: 0xBFD3EA, darkAlpha: 0.7)
    /// 潮汐聆听 deep #9DB9DC（深档 α0.7）。
    public static let tideListeningDeep = dynamicColor(light: 0x9DB9DC, dark: 0x9DB9DC, darkAlpha: 0.7)

    // MARK: - 字号（HIG Dynamic Type 字阶，角色表；只许这 11 档）

    /// 聊天正文（用户＋AI）：.body 17。
    public static let chatMessage: Font = .body
    /// 正文：.body 17。
    public static let bodyText: Font = .body
    /// 列表行标题：.headline 17 semibold。
    public static let listRowTitle: Font = .headline
    /// 行详情／副文：.subheadline 15。
    public static let listRowDetail: Font = .subheadline
    /// 卡片标题：.title3 20。
    public static let cardTitle: Font = .title3
    /// 大号基础字阶（图形、展示文字等）；内容页题使用 Font.pageTitle。
    public static let largeTitleBase: Font = .largeTitle
    /// 章节标题：.title2 22。
    public static let sectionTitle: Font = .title2
    /// 时间戳／计数／注释：.footnote 13。
    public static let meta: Font = .footnote
    /// 配图注／细标签：.caption 12。
    public static let captionText: Font = .caption
    /// 最小标签：.caption2 11。
    public static let captionSmall: Font = .caption2
    /// 次正文：.callout 16。
    public static let calloutText: Font = .callout
    /// 栏标题：.headline 17 semibold。
    public static let barTitle: Font = .headline

    // MARK: - 图标尺寸（字形尺寸，非正文字号）

    /// 常规图标：16pt。
    public static let iconRegular: CGFloat = 16

    // MARK: - 间距（沿用既有值，单源）

    /// 页边距 26（无例外）。
    public static let pageMargin: CGFloat = 26
    /// 提示间距 22。
    public static let promptGap: CGFloat = 22

    // MARK: - 动效（沿用既有值）

    /// 按钮按压：透明度 0.6，无缩放弹跳。
    public static let pressedOpacity: Double = 0.6

    // MARK: - 文件类型色（分类色，集中定义）

    /// 文件类型双色（底／折角）。
    public struct FileTypePalette: Sendable {
        public let base: Color
        public let fold: Color
    }

    public enum FileTypeColors {
        public static let pdf = FileTypePalette(base: Color(hex: 0xD93A3A), fold: Color(hex: 0xB92C2C))
        public static let word = FileTypePalette(base: Color(hex: 0x4A7DC9), fold: Color(hex: 0x3A67AB))
        public static let sheet = FileTypePalette(base: Color(hex: 0x35A05A), fold: Color(hex: 0x2A8549))
        public static let slides = FileTypePalette(base: Color(hex: 0xE2703A), fold: Color(hex: 0xC75B2C))
        public static let archive = FileTypePalette(base: Color(hex: 0xA97B2F), fold: Color(hex: 0x8F6624))
        public static let image = FileTypePalette(base: Color(hex: 0x7D6BC4), fold: Color(hex: 0x6655AC))
        public static let video = FileTypePalette(base: Color(hex: 0x5856D6), fold: Color(hex: 0x4644B8))
        public static let audio = FileTypePalette(base: Color(hex: 0xC94F6D), fold: Color(hex: 0xAB3E58))
        public static let text = FileTypePalette(base: Color(hex: 0x64748B), fold: Color(hex: 0x52627A))
        public static let code = FileTypePalette(base: Color(hex: 0x2A9D8F), fold: Color(hex: 0x218276))
        public static let app = FileTypePalette(base: Color(hex: 0x5A5A5E), fold: Color(hex: 0x48484B))
        public static let folder = FileTypePalette(base: Color(hex: 0xEFC65C), fold: Color(hex: 0xE3B341))
        public static let document = FileTypePalette(base: Color(hex: 0x8A8D93), fold: Color(hex: 0x74777D))
        public static let generic = FileTypePalette(base: Color(hex: 0x9A9AA0), fold: Color(hex: 0x838388))
    }

    // MARK: - UIKit 镜像（原生文本管线用，HIG 语义色）

    public enum UI {
        public static let primaryText = UIColor.label
        public static let secondaryText = UIColor.secondaryLabel
        public static let tertiaryText = UIColor.tertiaryLabel
        public static let quaternaryText = UIColor.quaternaryLabel
        public static let pageHint = ThemeColorRole.pageHint.uiColor
        public static let settingsSurface = ThemeColorRole.settingsSurface.uiColor
        public static let settingsText = ThemeColorRole.settingsText.uiColor
        public static let accent = ThemeColorRole.accent.uiColor
        public static let success = UIColor.systemGreen
        public static let warning = UIColor.systemOrange
        public static let danger = UIColor.systemRed
        public static let separator = UIColor.separator
        public static var pageBackground: UIColor { chatBackground }
        public static let cardSurface = UIColor.secondarySystemBackground
        public static let userBubbleFill = ThemeColorRole.userFill.uiColor
        public static let userBubbleText = ThemeColorRole.userText.uiColor
        public static let aiMessageBackground = ThemeColorRole.assistantFill.uiColor
        public static let aiMessageText = ThemeColorRole.assistantText.uiColor
        public static let chatBackground = ThemeColorRole.background.uiColor
    }

    // MARK: - 私有构造

    /// 浅／深双值色（仅装饰色用；界面色一律走 HIG 语义色）。
    static func dynamicColor(light: UInt32, dark: UInt32, darkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: traits.userInterfaceStyle == .dark ? darkAlpha : 1
            )
        })
    }

    // MARK: - 主题解析（323：同一套令牌、主题换值）

    fileprivate static func uiColor(hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    /// 浅 hex／暗系统色双值色（暗档为 UIKit 系统色时用，如 secondarySystemFill）。
    static func dynamicColor(light: UInt32, dark: UIColor, darkAlpha: CGFloat = 1) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? dark.withAlphaComponent(darkAlpha)
                : UIColor(
                    red: CGFloat((light >> 16) & 0xFF) / 255,
                    green: CGFloat((light >> 8) & 0xFF) / 255,
                    blue: CGFloat(light & 0xFF) / 255,
                    alpha: 1
                )
        })
    }

}

extension DesignTokens {
    /// 强调面前景随当前主题的明暗色决定。
    public static var onAccent: Color { Color(ThemeColorRole.onAccent) }
    /// 危险面：系统红 12%（错误底）。
    public static var dangerSurface: Color { danger.opacity(0.12) }
    /// 成功面：系统绿 12%。
    public static var successSurface: Color { success.opacity(0.12) }
    /// 警告面：系统橙 14%。
    public static var warningSurface: Color { warning.opacity(0.14) }
    /// HIG 系统色全表（正当的系统色调用走这里，不许另造）。
    public static var systemIndigo: Color { Color(.systemIndigo) }
    public static var systemTeal: Color { Color(.systemTeal) }
    public static var systemPurple: Color { Color(.systemPurple) }
    public static var systemPink: Color { Color(.systemPink) }
    public static var systemYellow: Color { Color(.systemYellow) }
    public static var systemMint: Color { Color(.systemMint) }
    public static var systemGray: Color { Color(.systemGray) }
    public static var systemBrown: Color { Color(.systemBrown) }
    public static var systemCyan: Color { Color(.systemCyan) }
    /// 阴影底色：黑（用量处叠 opacity）。
    public static var shadowBase: Color { DesignTokens.scrimBlack }
    /// 摘要句：.title 28。
    public static var titleText: Font { .title }
}

extension DesignTokens {
    /// 代码面：浅 #E2E4E7／暗 secondarySystemFill。
    public static var codeFill: Color { dynamicColor(light: 0xE2E4E7, dark: .secondarySystemFill) }
    /// 代码关键词：浅 #A626A4／暗 #D0A6F0。
    public static var codeKeyword: Color { dynamicColor(light: 0xA626A4, dark: 0xD0A6F0) }
    /// 代码字符串：浅 #116329／暗 #98C379。
    public static var codeString: Color { dynamicColor(light: 0x116329, dark: 0x98C379) }
    /// 代码数字：浅 #0550AE／暗 #79B8FF。
    public static var codeNumber: Color { dynamicColor(light: 0x0550AE, dark: 0x79B8FF) }
    /// 危险填充（角标底，白字可读）：浅 #AA4A45／暗 #D92B1F。
    public static var dangerFill: Color { dynamicColor(light: 0xAA4A45, dark: 0xD92B1F) }
    /// 查找当前命中：浅 #F9D84A／暗系统黄 55%。
    public static var findMatchCurrent: Color { dynamicColor(light: 0xF9D84A, dark: 0xFFCC00, darkAlpha: 0.55) }
    /// 查找其他命中：浅 #FBE38A／暗系统黄 20%。
    public static var findMatchOther: Color { dynamicColor(light: 0xFBE38A, dark: 0xFFCC00, darkAlpha: 0.20) }
    /// 状态点色（网关状态→语义色）。
    public static func stateColor(_ state: String?) -> Color {
        switch state?.lowercased() {
        case "connected", "running", "ok", "ready": return success
        case "error", "failed", "disconnected", "stopped": return danger
        case "degraded", "warning", "restarting": return warning
        default: return tertiaryText
        }
    }
    /// 状态文字色（文字位用 successText／warningText，不用 success／warning）。
    public static func stateTextColor(_ state: String?) -> Color {
        switch state?.lowercased() {
        case "connected", "running", "ok", "ready": return successText
        case "error", "failed", "disconnected", "stopped": return danger
        case "degraded", "warning", "restarting": return warningText
        default: return secondaryText
        }
    }
}

/// Color 十六进制便捷构造（0xRRGGBB、不透明；UInt32 为唯一规范型）。
/// 原住 Palette.swift:9（全仓唯一一份），随令牌统一直迁至此。
public extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

extension DesignTokens {
    /// 事件默认色（系统灰 #8E8E93，CGColor 无分量时的回落）。
    public static let systemGrayHex: UInt32 = 0x8E8E93
    /// CSS 回落 hex（非 UIKit 分支用；值与系统底近似）。
    public static func cssFallbackHex(dark: Bool) -> String { dark ? "#1C1C1E" : "#FFFFFF" }
}

extension DesignTokens {
    /// 高光白（装饰性白光／渐变／辉光，非文字）。
    public static var highlightWhite: Color { Color.white }
    /// 遮罩黑（全屏遮罩／图片查看器底／暗角）。
    public static var scrimBlack: Color { Color.black }
    /// Text and controls over a dark video, desktop or photo scrim, regardless of accent.
    public static var onMedia: Color { Color.white }
}

extension DesignTokens.UI {
    public static var onAccent: UIColor { ThemeColorRole.onAccent.uiColor }
    /// 阴影底色（UIKit 镜像）：黑。
    public static var shadowBase: UIColor { UIColor(DesignTokens.scrimBlack) }
}

extension DesignTokens {
    /// 代码字（等宽，HIG 字阶＋monospaced）。
    public static var codeBody: Font { .system(.body, design: .monospaced) }
    public static var codeCallout: Font { .system(.callout, design: .monospaced) }
    public static var codeFootnote: Font { .system(.footnote, design: .monospaced) }
    public static var codeCaption: Font { .system(.caption, design: .monospaced) }
    public static var codeCaption2: Font { .system(.caption2, design: .monospaced) }
}

// MARK: - 布局度量（原 Palette.OneDayMetrics，整表迁入）

public enum OneDayMetrics {
    /// 触摸目标下限 44pt
    public static let minTapTarget: CGFloat = 44

    // 圆角梯队（同心推导的锚点，内层走 CornerRadius.concentric）
    /// 分组容器（0.6.1 改挂 OpenMuse card 圆角 23，
    /// ui.tsx:49）
    public static let containerCorner: CGFloat = 24
    /// 抽屉内容左右边距（0.3.6：名字/组标签/行标题/
    /// 发丝线同一条 20 线）
    public static let drawerInset: CGFloat = 20
    /// 抽屉旁聊会话行高。沿革：0.20.0 按当时 Muse 图
    /// 推算取 58；2026-11-21 抽屉样板对齐包改 44——
    /// 用户亲递现行版截图五连行＋空间五行逐行实测
    /// 行距恒 44.0pt（选中胶囊高＝行高 44），全抽屉
    /// 行档自此统一 44（导航簇同值，见下）；仍是
    /// minHeight 语义，大字体时随内容增长
    public static let drawerRowHeight: CGFloat = 44
    /// 顶栏圆钮直径（OpenBot 样式采纳包）：会话列表
    /// 页顶栏按钮改 48 圆钮（OpenBot 首页栏钮 48 口
    /// 径），画法走现行圆钮式（glassEffect 圆＋
    /// odPressable，字形走 FrameworkIcon
    /// .barButtonGlyphSize）
    public static let barRoundButtonDiameter: CGFloat = 48
    /// 会话列表页（全部对话）两行行最小高（OpenBot
    /// 样式采纳包）：本页去分隔线、改靠留白分行，需
    /// 比现行内容实高（题 22＋stackGap 3＋副题 20
    /// ≈45）多一档呼吸——取 68（内容＋约 23 纵向留
    /// 白）；不照搬 OpenBot 的 80（那是 54 头像＋三
    /// 行字之设，本页两行制、密度优先，68 档一屏约
    /// 多一行），本值供全部对话页的会话行与频道行共用。
    public static let sessionListRowMinHeight: CGFloat = 68
    /// 抽屉导航簇行高（§157，用户 2026-11-11 21:01 补
    /// 充方案②）：导航行/频道行/管理行的最小行高。
    /// 沿革：§157 取 54（设计起点值、非实测）；2026-
    /// 11-21 样板对齐包改 44——样板导航行与会话行
    /// 同距 44.0pt 实测，两档自此同值（量测全表见
    /// 交卷报告）；仍是 minHeight 语义
    public static let drawerNavRowHeight: CGFloat = 44
    /// 设置页行最小高（对齐 Apple HIG / ChatGPT iOS 原生分组列表行高 48pt）
    public static let settingsRowHeight: CGFloat = 48
    public static let settingsNavigationRowHeight: CGFloat = 56
    public static let settingsIconColumnWidth: CGFloat = 28
    /// 设置页组间距（样式线 2026-12-05：对齐参照设置页
    /// 段间距 28——SettingsContent 段间 gap 口径；旧值
    /// 20 为 iOS 原生 insetGrouped 组距，自此让位）
    public static let settingsSectionSpacing: CGFloat = 28
    /// 设置页统一行盒（对齐 Apple iOS 原生 insetGrouped 卡片内边距 16pt）
    public static var settingsRowInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)
    }
    /// 设置页横边距（样式线 2026-12-05：对齐参照设置页
    /// 页容器横边距 16；旧布局函数写死 20 自此收编）
    public static let settingsPageHorizontalMargin: CGFloat = 16
    /// 设置页顶部留白（样式线 2026-12-05：对齐参照设置
    /// 页容器顶部 20）
    public static let settingsPageTopMargin: CGFloat = 20
    /// 设置段卡圆角（样式线 2026-12-05：对齐参照 grouped
    /// 圆角 16；全 App 通用 odGroup 的 containerCorner
    /// 23 不动，本值只供 odSettingsGroup 消费）
    public static let settingsGroupCorner: CGFloat = 16
    /// 分区标题上方与页末的外距。标题下方间距使用 spacingS。
    public static let sectionOuterSpacing: CGFloat = 28
    /// 名单行图标字形（0.23.0 单源化：改引用 Core
    /// FrameworkIcon，本处只留别名、不再自带数值）
    public static let navGlyph: CGFloat = FrameworkIcon.navGlyphSize
    /// 底栏字形（0.23.0 单源化：同上，值 22 不变）
    public static let tabGlyph: CGFloat = FrameworkIcon.tabGlyphSize
    /// 抽屉底部浮动条圆钮边长（搜索胶囊同高）。沿
    /// 革：0.3.6 取 52；2026-11-21 样板对齐包改
    /// 45——样板圆钮 Ø45pt、搜索胶囊高 45 实测（±1）；
    /// 控件居中于 52 行盒（Core DrawerGeometry.
    /// bottomBarRowHeight），落位中心距屏底 64.0 与
    /// 样板 64.2 同归一线
    public static let drawerBarButton: CGFloat = 45
    /// 输入字段（0.6.1 改挂 OpenMuse input 圆角 19，
    /// ui.tsx:58）
    public static let fieldCorner: CGFloat = 19
    /// 按钮（0.6.1 改挂 OpenMuse button 圆角 24 近胶囊，
    /// ui.tsx:74）
    public static let buttonCorner: CGFloat = 24
    /// 消息气泡（0.6.1：与 OpenMuse 气泡圆角 22 同值，
    /// chat.tsx:590，出处自本版换为它的令牌）
    /// 台账 179（OB-I1，DESIGN §391）：改现读个性化档
    /// ——未设（定版 standard）时逐值回 22、与旧常量恒
    /// 等；用户在外观页改选后新求值即新值（读口与
    /// currentChatTheme 同制：现读 UserDefaults）
    public static var bubbleCorner: CGFloat {
        AppearancePreferences.bubbleStyle().bubbleCorner
    }
    /// 助手消息气泡（0.6.1：改同 22——OpenMuse 双泡同
    /// 圆角，旧「助手略收 18」口径让位）；§391 同上现读
    public static var assistantBubbleCorner: CGFloat {
        AppearancePreferences.bubbleStyle()
            .assistantBubbleCorner
    }
    /// 气泡尾角（0.6.1 新增：OpenMuse 靠己侧底角收 7，
    /// chat.tsx:591-592）；§391 同上现读
    public static var bubbleTailCorner: CGFloat {
        AppearancePreferences.bubbleStyle().bubbleTailCorner
    }
    /// 输入区胶囊（多行态圆角矩形的圆角，单行态走 Capsule）
    public static let composerCorner: CGFloat = 24
    /// 代码块（正文区内的内容面）
    public static let codeCorner: CGFloat = 10

    // —— 圆角角色令牌（0.41.0 收口批 C15：散值 6/9/12/
    // 14/16 按角色收编；旧「梯队 {7,10,28}」与卡面实
    // 际形态脱节，本表即新梯队——同心推导面（气泡/容
    // 器/字段等上方专名令牌）不在此列、不受影响）——
    /// 小符号瓷砖（34–36pt 方砖：类型砖/工具类砖）
    public static let radiusTile: CGFloat = 9
    /// 缩略图（54pt 级图面）
    public static let radiusThumb: CGFloat = 10
    /// 一般卡面（来源卡/正文卡/状态卡/链接卡）
    public static let radiusCard: CGFloat = 12
    /// 大卡/预览面（文档预览卡/横幅行/终端卡；图片查
    /// 看器卡圆角 16 与此同值、走 ImageViewerSpec）
    public static let radiusPreview: CGFloat = 16

    /// 页面左右边距（内容页）
    public static let pageGutter: CGFloat = 20
    /// 中枢页局部边距（§477，2026-11-24 全抄参照量
    /// 测 ≈16–17）：只许中枢页头/分段条/三子页消费，
    /// pageGutter 全局口径不动、不许外溢其他页面
    public static let hubGutter: CGFloat = 16
    /// 中枢段头与行标题字号（§477 立、§500 订正：
    /// §477 注记的参照量测 ≈20 系误记——用户参照截
    /// 图逐像素实测 ≈17 semibold（Headline 档），见
    /// hub-type-measurement-20261124.md；段头三页单
    /// 源、行标题同档）
    public static let hubTitleSize: CGFloat = 17
    /// 中枢页头大名字号（§477 立、§500 订正：§477
    /// 注记的参照 ≈32 系误记，实测 ≈25 bold；仅页
    /// 头 hero 消费）
    public static let hubHeroNameSize: CGFloat = 25
    /// 设置和抽屉的列表行图标槽宽。
    public static let iconSlot: CGFloat = 30
    /// 智能体头像尺寸三档（§224，头像呈现 harmonize）：
    /// 全 App 渲染智能体头像的位点只许取这三档，不许
    /// 再散写字面量——页头档＝枢纽页头与身份详情页
    /// hero（110/88 两处旧值收敛至 90，对齐 Muse 档
    /// 案页页头盘实测）；段头档＝枢纽身份段段头（52
    /// 沿用 §218 定版）；列表行档＝抽屉身份行/设置身
    /// 份卡/编辑器行（36/44 两值收敛至 44）。用户自选
    /// 的形象档（Core AvatarSizeTier，顶簇/空态/锚点
    /// 三面）是用户偏好、不在此列。
    public static let avatarPageHead: CGFloat = 90
    public static let avatarSectionHead: CGFloat = 45
    public static let avatarListRow: CGFloat = 44
    /// 页头改版档（§434，参照截图工具采样定值）：
    /// 聊天页居中身份区头像 67／中枢页 hero 头像
    /// 85——照抄参照量测，不与页头盘 90 档混用
    /// §477（2026-11-24 全抄复量）：中枢 hero 头像
    /// 85→95（参照档案页大头实测 ≈95），仅本档改值
    public static let avatarChatHero: CGFloat = 67
    public static let avatarHubHero: CGFloat = 95
    /// 分隔线起点（0.36.0，宪法 §3／审计 C1 定版）：
    /// 整行贯通——起点＝容器左缘、全 App 一个 x
    /// 值，恒 0。旧值 62（边距 20＋槽 30＋间距 12、
    /// 对齐文字）与定版几何相反，自本版退役；显式
    /// 传 inset 的消费点是详情正文内的段落分隔、不
    /// 在此列（各自上下文里核过）
    public static let dividerInset: CGFloat = 0
    /// 内容行最小高（0.3.3 按礼记行口径放大：礼记
    /// MeView.entryLabel minHeight 44＋List 行内边距的实
    /// 效行高约 56；OneDay 自 52 提到 56，行不再挤）
    public static let rowHeight: CGFloat = 56
    /// 主按钮高（0.6.1 改挂 OpenMuse button minHeight
    /// 42，ui.tsx:72）
    public static let primaryButtonHeight: CGFloat = 58
    /// 卡内边距（0.6.1 新增：OpenMuse card padding 20，
    /// ui.tsx:52）
    public static let cardPadding: CGFloat = 20
    /// 枢纽分段条高（§222，2026-11-14 对 Muse 智能
    /// 体页真机图量测：整条胶囊 ≈48；系统 segmented
    /// 轨道 32 不可调、自绘条按此值落）
    public static let hubSegBarHeight: CGFloat = 48
    /// 枢纽分段选中胶囊高（§222，同上量测 ≈36；条内
    /// 上下各留 6）
    public static let hubSegCapsuleHeight: CGFloat = 36
    /// 枢纽分段图标字形（§222，同上量测 ≈22）
    public static let hubSegGlyphSize: CGFloat = 22

    // —— 气泡内边距（0.6.1 改挂 OpenMuse 气泡内边距
    // 16/13，chat.tsx:588-589；0.3.2 收编的 14/10 让位）——
    /// 气泡横向内边距（用户泡与助手泡共用）
    public static let bubblePaddingH: CGFloat = 16
    /// 气泡纵向内边距
    public static let bubblePaddingV: CGFloat = 13
    /// 气泡靠边让位：对侧 Spacer 的最小让宽（用户泡左让/
    /// 助手泡右让同值，0.2.5 对齐口径）
    public static let bubbleSideInset: CGFloat = 44
    /// 相邻普通行之间留 10 pt，同角色连续气泡收紧到 4 pt。
    public static let chatTurnGap: CGFloat = 10
    public static let chatGroupGap: CGFloat = spacingXS
    /// 助手正文段间额外距（§263：对齐 Muse 同机实测
    /// 16pt；消费单源＝MarkdownText.proseParagraphs 的
    /// 段后距，不再借间距梯队的 spacingSM）
    public static let paragraphSpacing: CGFloat = 16
    /// 助手正文左缘占屏比（§263 沿革值）：§503 起助
    /// 手面改全宽卡（卡缘＝pageGutter），本比不再有
    /// 布局消费方——保留仅作 §263 量测沿革档案，新
    /// 代码禁读（文宽走 assistantTextWidth 单源）
    public static let assistantTextLeadingFraction: CGFloat = 0.082
    /// 消息列表左右边距。两侧文字气泡按扣除边距后的行宽设上限。
    public static let chatMessageGutter: CGFloat = 16
    /// Muse 参考图在 402 pt 屏上，气泡从 x=16 到 x=364。
    /// UIKit 绘制、Markdown 和行高预排版共用同一宽度。
    public static let bubbleMaxWidthFraction: CGFloat = 0.94
    public static let userBubbleMaxWidthFraction: CGFloat = 0.84

    public static func userBubbleMaxWidth(contentWidth: CGFloat) -> CGFloat {
        contentWidth * userBubbleMaxWidthFraction
    }

    /// 可用行宽已经扣除列表两侧留白；UIKit 实绘、行高估算和后台预排版共用。
    public static func proseTextWidth(
        contentWidth: CGFloat, isUser: Bool, horizontalPadding: CGFloat = bubblePaddingH
    ) -> CGFloat {
        let fraction = isUser ? userBubbleMaxWidthFraction : bubbleMaxWidthFraction
        return max(1, contentWidth * fraction - 2 * horizontalPadding)
    }

    /// 代码块、表格等宽内容可使用整行。
    public static func assistantTextWidth(
        screenWidth: CGFloat
    ) -> CGFloat {
        screenWidth - chatMessageGutter * 2 - bubblePaddingH * 2
    }
    /// 402 pt 屏宽时，助手气泡上限约 348 pt。
    public static func assistantBubbleMaxWidth(
        screenWidth: CGFloat
    ) -> CGFloat {
        (screenWidth - chatMessageGutter * 2)
            * bubbleMaxWidthFraction
    }
    /// 正文排版宽度从气泡外宽中扣除两侧内距。
    public static func assistantProseTextWidth(
        screenWidth: CGFloat
    ) -> CGFloat {
        proseTextWidth(contentWidth: screenWidth - chatMessageGutter * 2, isUser: false)
    }

    // —— 梯外具名值（审查 T-4 收编：光学/手势/设备驱动）——
    /// 抽屉左缘唤出热区宽（手势值：够拇指起滑、不挡正文滚动）
    public static let drawerEdgeZone: CGFloat = 24

    /// 间距梯队：4/8/12/16/20/24/32/48，只许取梯队值
    public static let spacingXS: CGFloat = 4
    public static let spacingS: CGFloat = 8
    public static let spacingSM: CGFloat = 12
    public static let spacingM: CGFloat = 16
    public static let spacingL: CGFloat = 24
    public static let spacingXL: CGFloat = 32
    public static let spacingXXL: CGFloat = 48

    // —— 组件内微距（0.41.0 收口批 C5 收编：题/副题紧
    // 排、字形与文字的贴身间隙等组件内部量，不作页
    // 面布局间距使用；数值与收编前字面量逐一相同、
    // 版式零变化，变的只是出处归一到本表）——
    /// 贴身微距（同组两行字/字形与计数等的最紧间隙）
    public static let spacingMicro: CGFloat = 2
    /// 题副紧排（行内标题与副题的纵向贴合）
    public static let stackGap: CGFloat = 3
    /// 图文贴身（小图标/状态点与相邻文字）
    public static let iconTextGap: CGFloat = 5
    /// 行内小组（行内两三个元素成组时的组内距）
    public static let rowInnerGap: CGFloat = 6
    /// 卡内一组（横幅行/卡内图标与文字列的间距）
    public static let cardInnerGap: CGFloat = 10
}

// MARK: - 品牌渐变（原 Palette.BrandTint / BadgeGradient，整表迁入）

public enum BrandTint {
    public static let blue = (light: UInt32(0x38A3FF), dark: UInt32(0x007AFF))
    public static let purple = (light: UInt32(0x7C5CFF), dark: UInt32(0x5856D6))
    public static let green = (light: UInt32(0x34C759), dark: UInt32(0x1F9D55))
    public static let amber = (light: UInt32(0xFF9F0A), dark: UInt32(0xFF6B00))

    /// 给定一对值，按当前外观取色。
    public static func color(_ pair: (light: UInt32, dark: UInt32)) -> Color {
        DesignTokens.dynamicColor(light: pair.light, dark: pair.dark)
    }
}

public enum BadgeGradient {
    public static let red = (top: Color(hex: 0xFF5E57), bottom: Color(hex: 0xE53935))
    public static let orange = (top: Color(hex: 0xFF7A45), bottom: Color(hex: 0xE84118))
    public static let blue = (top: Color(hex: 0x38A3FF), bottom: Color(hex: 0x007AFF))
    public static let sky = (top: Color(hex: 0x38B6FF), bottom: Color(hex: 0x007AFF))
    public static let purple = (top: Color(hex: 0x7C5CFF), bottom: Color(hex: 0x5856D6))
    public static let green = (top: Color(hex: 0x34C759), bottom: Color(hex: 0x1F9D55))
    public static let inkPair = (top: Color(hex: 0x2F3640), bottom: Color(hex: 0x1C1C1E))
    public static let pink = (top: Color(hex: 0xFF5E7E), bottom: Color(hex: 0xFA243C))
    public static let amber = (top: Color(hex: 0xFF9F0A), bottom: Color(hex: 0xFF6B00))
    public static let violet = (top: Color(hex: 0x9B59B6), bottom: Color(hex: 0x6C3483))
    public static let rose = (top: Color(hex: 0xFF6B81), bottom: Color(hex: 0xE84393))
    public static let cyan = (top: Color(hex: 0x5AC8FA), bottom: Color(hex: 0x007AFF))
}


private struct ThemePalette: Equatable, Sendable {
    var theme: ChatTheme
    var pageStyle: PageBackgroundStyle
    var background: UInt32?
    var userFill: UInt32?
    var assistantFill: UInt32?
    var userText: UInt32?
    var assistantText: UInt32?

    // Standalone renderers and previews may resolve a color outside the app's window.
    static var stored: Self {
        let themeID = UserDefaults.standard.string(forKey: AppearanceStorageKeys.chatTheme)
        return Self(theme: ChatThemes.theme(forID: themeID),
             pageStyle: .selection(UserDefaults.standard.string(forKey: AppearanceStorageKeys.pageBackgroundStyle), themeID: themeID),
             background: AppearancePreferences.backgroundColorOverride(),
             userFill: AppearancePreferences.userBubbleOverride(),
             assistantFill: AppearancePreferences.aiBubbleOverride(),
             userText: AppearancePreferences.textColorOverride(),
             assistantText: AppearancePreferences.aiTextColorOverride())
    }
}

private struct ThemePaletteTrait: UITraitDefinition {
    static let defaultValue: ThemePalette? = nil
    static let affectsColorAppearance = true
}

private struct ThemePaletteKey: EnvironmentKey {
    static let defaultValue: ThemePalette? = nil
}

private struct UIKitThemePaletteKey: UITraitBridgedEnvironmentKey {
    static let defaultValue: ThemePalette? = nil

    static func read(from traits: UITraitCollection) -> ThemePalette? {
        traits[ThemePaletteTrait.self]
    }

    static func write(to traits: inout UIMutableTraits, value: ThemePalette?) {
        traits[ThemePaletteTrait.self] = value
    }
}

private extension EnvironmentValues {
    var themePalette: ThemePalette? {
        get { self[ThemePaletteKey.self] }
        set { self[ThemePaletteKey.self] = newValue }
    }

    var uiKitThemePalette: ThemePalette? {
        get { self[UIKitThemePaletteKey.self] }
        set { self[UIKitThemePaletteKey.self] = newValue }
    }
}

public extension EnvironmentValues {
    /// Resolve in the current view before passing the color to a native List row.
    var settingsRowSurface: Color {
        Color(DesignTokens.settingsSurface.resolve(in: self))
    }
}

private struct LinkTextStyle: Hashable, ShapeStyle {
    let background: Color

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let palette = environment.themePalette ?? .stored
        let fill = background.resolve(in: environment)
        func byte(_ component: Float) -> UInt32 {
            UInt32((min(1, max(0, component)) * 255).rounded())
        }
        let hex = (byte(fill.red) << 16) | (byte(fill.green) << 8) | byte(fill.blue)
        let color = palette.theme.linkColor(
            on: hex, dark: environment.colorScheme == .dark,
            increasedContrast: environment.colorSchemeContrast == .increased
        )
        return Color(hex: color).resolve(in: environment)
    }
}

private enum ThemeColorRole: Hashable, ShapeStyle {
    case fileAction, onFileAction
    case settingsSurface, settingsText, settingsHint, selectionSurface, usageTrack
    case disabledActionFill, disabledActionText, formHint, formFieldHint
    case attachmentSurface, attachmentPanelSurface, attachmentHint, attachmentControlSurface, attachmentControlText
    case background, pageText, pageHint, userFill, assistantFill, userText, assistantText, accent, onAccent, sendAction, sendActionText

    private func hex(in palette: ThemePalette, dark: Bool, increasedContrast: Bool) -> UInt32? {
        switch self {
        case .settingsSurface, .settingsText, .settingsHint:
            let card = settingsSurface(in: palette, dark: dark)
            if self == .settingsSurface { return card }
            if self == .settingsText { return WCAGContrast.automaticText(on: card) }
            return palette.theme.pageHintColor(on: card, dark: dark, increasedContrast: increasedContrast)
        case .formHint, .formFieldHint:
            let surface = self == .formHint
                ? palette.pageStyle.color(dark: dark, theme: palette.theme, custom: palette.background)
                : settingsSurface(in: palette, dark: dark)
            return Self.mutedText(on: surface, increasedContrast: increasedContrast)
        case .disabledActionFill, .disabledActionText:
            let surface = settingsSurface(in: palette, dark: dark)
            let fill = Self.mix(surface, with: WCAGContrast.automaticText(on: surface), amount: 0.08)
            if self == .disabledActionFill { return fill }
            return Self.mutedText(on: fill, increasedContrast: increasedContrast)
        case .selectionSurface:
            let page = palette.pageStyle.color(dark: dark, theme: palette.theme, custom: palette.background)
            return Self.mix(page, with: palette.theme.actionFill(dark: dark), amount: dark ? 0.20 : 0.14)
        case .usageTrack:
            return Self.mix(settingsSurface(in: palette, dark: dark),
                            with: palette.theme.actionFill(dark: dark), amount: 0.18)
        case .attachmentSurface, .attachmentPanelSurface, .attachmentHint, .attachmentControlSurface, .attachmentControlText:
            let neutral: UInt32 = dark ? 0x252527 : 0xF5F5F6
            let tint = settingsSurface(in: palette, dark: dark)
            if self == .attachmentSurface { return Self.mix(neutral, with: tint, amount: 0.45) }
            let panel = Self.mix(neutral, with: tint, amount: 0.24)
            if self == .attachmentPanelSurface { return panel }
            if self == .attachmentHint {
                return palette.theme.pageHintColor(on: panel, dark: dark, increasedContrast: increasedContrast)
            }
            let control = Self.mix(dark ? 0x343437 : 0xFFFFFF, with: panel, amount: 0.50)
            return self == .attachmentControlSurface ? control : WCAGContrast.automaticText(on: control)
        case .fileAction, .onFileAction:
            let ink = palette.theme.linkColor(dark: dark)
            let usesBrandBlue = palette.theme.id == ChatThemes.defaultID || palette.theme.id == "messageBlue"
            let fill: UInt32 = usesBrandBlue && !dark && !increasedContrast ? 0x206DE5 : ink
            return self == .fileAction ? fill : WCAGContrast.automaticText(on: fill)
        case .accent: return palette.theme.linkColor(dark: dark)
        case .onAccent: return WCAGContrast.automaticText(on: palette.theme.linkColor(dark: dark))
        case .sendAction: return palette.theme.actionFill(dark: dark)
        case .sendActionText: return WCAGContrast.automaticText(on: palette.theme.actionFill(dark: dark))
        case .background: return palette.pageStyle.color(dark: dark, theme: palette.theme, custom: palette.background)
        case .pageText, .pageHint:
            let page = palette.pageStyle.color(dark: dark, theme: palette.theme, custom: palette.background)
            if self == .pageText { return WCAGContrast.automaticText(on: page) }
            return palette.theme.pageHintColor(on: page, dark: dark, increasedContrast: increasedContrast)
        case .userFill: return palette.userFill ?? palette.theme.bubbleFill(dark: dark)
        case .assistantFill: return palette.assistantFill ?? palette.theme.aiCardFill(dark: dark)
        case .userText:
            return palette.userText ?? palette.userFill.map { WCAGContrast.automaticText(on: $0) }
                ?? palette.theme.bubbleText(dark: dark)
        case .assistantText:
            return palette.assistantText ?? palette.assistantFill.map { WCAGContrast.automaticText(on: $0) }
        }
    }

    private func settingsSurface(in palette: ThemePalette, dark: Bool) -> UInt32 {
        let tint = dark ? palette.theme.tintDark : palette.theme.tintLight
        let page = palette.pageStyle.color(dark: dark, theme: palette.theme, custom: palette.background)
        guard tint == page else { return tint }
        return Self.mix(tint, with: palette.theme.actionFill(dark: dark), amount: dark ? 0.08 : 0.045)
    }

    private static func mutedText(on surface: UInt32, increasedContrast: Bool) -> UInt32 {
        let ink = WCAGContrast.automaticText(on: surface)
        let minimum = increasedContrast ? 7.0 : WCAGContrast.minimumBodyTextRatio
        for amount in [0.58, 0.66, 0.74, 0.83, 0.92] {
            let candidate = mix(surface, with: ink, amount: amount)
            if WCAGContrast.ratio(hexForeground: candidate, hexBackground: surface) >= minimum { return candidate }
        }
        return ink
    }

    private static func mix(_ base: UInt32, with accent: UInt32, amount: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let from = Double((base >> shift) & 0xFF)
            let to = Double((accent >> shift) & 0xFF)
            return UInt32((from + (to - from) * amount).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let hex = hex(in: environment.themePalette ?? .stored, dark: environment.colorScheme == .dark,
                      increasedContrast: environment.colorSchemeContrast == .increased)
        return (hex.map(Color.init(hex:)) ?? Color(uiColor: .label)).resolve(in: environment)
    }

    var uiColor: UIColor {
        UIColor { traits in
            let hex = hex(in: traits[ThemePaletteTrait.self] ?? .stored,
                          dark: traits.userInterfaceStyle == .dark,
                          increasedContrast: traits.accessibilityContrast == .high)
            return hex.map(DesignTokens.uiColor(hex:)) ?? UIColor.label.resolvedColor(with: traits)
        }
    }
}

public struct ThemedPageBackground: View {
    public init() {}

    public var body: some View {
        DesignTokens.pageBackground.ignoresSafeArea()
    }
}

/// Publishes the applied colors without replacing the navigation or hosting controllers.
public struct ThemeRefreshModifier: ViewModifier {
    @AppStorage(AppearanceStorageKeys.chatTheme) private var themeID: String?
    @AppStorage(AppearanceStorageKeys.pageBackgroundStyle) private var pageStyle: String?
    @AppStorage(AppearanceStorageKeys.chatBackgroundColorOverride) private var background = -1
    @AppStorage(AppearanceStorageKeys.chatUserBubbleOverride) private var userFill = -1
    @AppStorage(AppearanceStorageKeys.chatAIBubbleOverride) private var assistantFill = -1
    @AppStorage(AppearanceStorageKeys.chatTextColorOverride) private var userText = -1
    @AppStorage(AppearanceStorageKeys.chatAITextColorOverride) private var assistantText = -1

    public init() {}

    private func rgb(_ raw: Int) -> UInt32? {
        (0...0xFFFFFF).contains(raw) ? UInt32(raw) : nil
    }

    public func body(content: Content) -> some View {
        let palette = ThemePalette(theme: ChatThemes.theme(forID: themeID),
                                   pageStyle: .selection(pageStyle, themeID: themeID),
                                   background: rgb(background), userFill: rgb(userFill),
                                   assistantFill: rgb(assistantFill), userText: rgb(userText),
                                   assistantText: rgb(assistantText))
        content
            .environment(\.themePalette, palette)
            .environment(\.uiKitThemePalette, palette)
    }
}

public extension View {
    /// 换主题整页跟随（325）：主页面根统一挂载。
    func themeRefresh() -> some View {
        modifier(ThemeRefreshModifier())
    }
}
