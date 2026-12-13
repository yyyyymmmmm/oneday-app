// 发送舱量测链是 iOS 输入面专属（UIFont/TextKit）。
import Foundation
import UIKit

/// 输入卡的高度、圆角与宽度计算。文字量测由文本视图和 ComposerTextMetrics 提供。
public enum ComposerLayout {
    /// 正文行高·基准档（.large）：基准字体（现 17pt，
    /// §265）的行高——0.2.9 在 16pt 的 CI 帧实测
    /// 19.17 线性缩放，与 ComposerTextView 的量高一
    /// 致。本常数自 0.43.0 起只是基准档的锚——实际
    /// 行高按档派生（lineHeight(for:)），.large 档下
    /// 派生值与本常数逐字相同
    public static let lineHeight: CGFloat = 20.37

    /// 正文行高（按 Dynamic Type 档，0.43.0 无障碍
    /// 专项 A11Y-D1）：基准行高 × 该档字体缩放比
    /// （缩放比＝该档 bodyFont 字号／基准字号）——行
    /// 高与字体同源派生、不许另立档位表；封顶行数
    /// 不变（6 行），大字档下胶囊随行高长高、超封
    /// 顶内滚，与小字档同一套形态规则
    public static func lineHeight(
        for category: UIContentSizeCategory
    ) -> CGFloat {
        lineHeight
            * ComposerTextMetrics.bodyFont(for: category).pointSize
            / ComposerTextMetrics.basePointSize
    }

    /// 多行上限：实测高超过封顶后文本视图内滚
    public static let maxLines = 6
    /// 文本封顶高（6 行，当前档）
    public static var maxTextHeight: CGFloat {
        maxTextHeight(for: ComposerTextMetrics.currentCategory)
    }
    /// 文本封顶高（6 行，按档）
    public static func maxTextHeight(
        for category: UIContentSizeCategory
    ) -> CGFloat {
        lineHeight(for: category) * CGFloat(maxLines)
    }
    /// 多行判据阈值：实测高跨过 1.5 行即视为多行形态
    /// （当前档）
    public static var multilineThreshold: CGFloat {
        multilineThreshold(for: ComposerTextMetrics.currentCategory)
    }
    /// 多行判据阈值（按档）
    public static func multilineThreshold(
        for category: UIContentSizeCategory
    ) -> CGFloat {
        lineHeight(for: category) * 1.5
    }
    /// 文本视图纵向 padding 合计（5×2，ChatView.composerRow
    /// 施加于 ComposerTextView）
    public static let textVerticalInsets: CGFloat = 10
    /// 内容行纵向 padding 合计（spacingS 8×2，composerRow
    /// 本体的纵向边距）
    public static let rowVerticalInsets: CGFloat = 16
    /// 两键（＋／发送／停止／麦克风）直径：胶囊高的下限
    /// 锚——单行时文本侧与键侧同高，键再大胶囊必超规格
    public static let buttonHeight: CGFloat = 30

    /// 从输入卡宽度扣除控件和留白所占的横向空间。
    public static let horizontalChrome: CGFloat = 132

    /// inputBar 横向边距合计（12×2，含在 horizontalChrome
    /// 的 132 内）：布局层（ComposerBarLayout）拿到的是
    /// 行宽（容器宽−24），换算回容器宽时用它
    public static let inputBarChrome: CGFloat = 24

    /// 横向 chrome 合计·多行形态（0.3.3 上文下钮，§18）：
    /// 按钮行沉底后文字区全宽——inputBar 24＋row 横向
    /// 边距 16＋字段横向边距 16＝56（无两键与行内间距）
    public static let horizontalChromeMultiline: CGFloat = 56

    /// 多行形态下文字区与按钮行之间的间距（0.3.3）
    public static let buttonRowSpacing: CGFloat = 4

    /// 文本视图宽（量测与布局同源的那个宽度；单行形态）
    public static func textWidth(forContainerWidth width: CGFloat) -> CGFloat {
        max(width - horizontalChrome, 0)
    }

    /// 文本视图宽（按形态）：单行＝两键夹住的窄宽、多行
    /// ＝全宽。形态判据恒以窄宽量测为准（见 capsuleHeight
    /// 注），两宽分工不许混用
    public static func textWidth(
        forContainerWidth width: CGFloat, multiline: Bool
    ) -> CGFloat {
        max(
            width - (multiline
                ? horizontalChromeMultiline : horizontalChrome),
            0
        )
    }

    /// 空文本也按一行计：量高下限为一行（当前档）
    public static func effectiveTextHeight(measured: CGFloat) -> CGFloat {
        effectiveTextHeight(
            measured: measured,
            category: ComposerTextMetrics.currentCategory
        )
    }

    /// 空文本也按一行计：量高下限为一行（按档）
    public static func effectiveTextHeight(
        measured: CGFloat, category: UIContentSizeCategory
    ) -> CGFloat {
        max(measured, lineHeight(for: category))
    }

    /// 封顶后的文本高（高度权威的返回值口径，当前档）
    public static func cappedTextHeight(measured: CGFloat) -> CGFloat {
        cappedTextHeight(
            measured: measured,
            category: ComposerTextMetrics.currentCategory
        )
    }

    /// 封顶后的文本高（按档）
    public static func cappedTextHeight(
        measured: CGFloat, category: UIContentSizeCategory
    ) -> CGFloat {
        // 内容高钳制：非有限量测按触顶（内滚），不许
        // NaN 透传进布局把胶囊高毒成 NaN。
        if measured.isNaN || measured == .infinity {
            return maxTextHeight(for: category)
        }
        return min(
            effectiveTextHeight(measured: measured, category: category),
            maxTextHeight(for: category)
        )
    }

    /// 实测高过封顶才内滚（当前档）
    public static func shouldScroll(measured: CGFloat) -> Bool {
        shouldScroll(
            measured: measured,
            category: ComposerTextMetrics.currentCategory
        )
    }

    /// 实测高过封顶才内滚（按档）
    public static func shouldScroll(
        measured: CGFloat, category: UIContentSizeCategory
    ) -> Bool {
        measured > maxTextHeight(for: category)
    }

    /// 多行形态判据（玻璃形状 Capsule ↔ 固定圆角矩形，
    /// 当前档）
    public static func isMultiline(measured: CGFloat) -> Bool {
        isMultiline(
            measured: measured,
            category: ComposerTextMetrics.currentCategory
        )
    }

    /// 多行形态判据（按档）
    public static func isMultiline(
        measured: CGFloat, category: UIContentSizeCategory
    ) -> Bool {
        effectiveTextHeight(measured: measured, category: category)
            > multilineThreshold(for: category)
    }

    /// 胶囊高度硬上限（当前档）：6 行文本封顶＋全部
    /// 纵向 chrome。内容高与容器高双钳都认这一个值，
    /// 不许各处另算一份上限。
    public static var maxCapsuleHeight: CGFloat {
        maxCapsuleHeight(for: ComposerTextMetrics.currentCategory)
    }

    /// 胶囊高度硬上限（按档）：.large 档＝122.22＋60
    /// ＝182.22。大字档随行高同源放大，仍是硬上限——
    /// 超出部分文本内滚，不许胶囊继续长。
    public static func maxCapsuleHeight(
        for category: UIContentSizeCategory
    ) -> CGFloat {
        maxTextHeight(for: category)
            + textVerticalInsets + buttonRowSpacing
            + buttonHeight + rowVerticalInsets
    }

    /// 容器高钳制：任意来源的容器/实测高一律钳进
    /// [0, 硬上限]。非有限值（NaN/＋inf）按触顶处置、
    /// −inf 按 0——量测异常不许把胶囊撑爆或撑没。
    public static func clampedCapsuleHeight(_ height: CGFloat) -> CGFloat {
        clampedCapsuleHeight(
            height, category: ComposerTextMetrics.currentCategory
        )
    }

    /// 容器高钳制（按档）。
    public static func clampedCapsuleHeight(
        _ height: CGFloat, category: UIContentSizeCategory
    ) -> CGFloat {
        if height.isNaN || height == .infinity {
            return maxCapsuleHeight(for: category)
        }
        return min(max(height, 0), maxCapsuleHeight(for: category))
    }

    /// 按当前文本高度与控件布局计算输入卡高度。
    public static func capsuleHeight(
        narrowMeasured: CGFloat, fullMeasured: CGFloat
    ) -> CGFloat {
        capsuleHeight(
            narrowMeasured: narrowMeasured, fullMeasured: fullMeasured,
            category: ComposerTextMetrics.currentCategory
        )
    }

    /// 胶囊总高（按档）：公式与无参口逐字同构，行高
    /// 系数按档派生——单行规格在 .large 档仍为 46。
    /// 内容高先经 cappedTextHeight 封顶（第一钳），
    /// 总高再经 clampedCapsuleHeight 硬钳（第二钳）：
    /// 常数日后漂移也不许越过硬上限。
    public static func capsuleHeight(
        narrowMeasured: CGFloat, fullMeasured: CGFloat,
        category: UIContentSizeCategory
    ) -> CGFloat {
        let raw: CGFloat
        if isMultiline(measured: narrowMeasured, category: category) {
            raw = cappedTextHeight(measured: fullMeasured, category: category)
                + textVerticalInsets + buttonRowSpacing
                + buttonHeight + rowVerticalInsets
        } else {
            raw = max(
                cappedTextHeight(measured: narrowMeasured, category: category)
                    + textVerticalInsets,
                buttonHeight
            ) + rowVerticalInsets
        }
        return clampedCapsuleHeight(raw, category: category)
    }

    /// 行数→文本高（规格推导与测试用）；行数下限 1
    public static func textHeight(forLineCount lines: Int) -> CGFloat {
        textHeight(
            forLineCount: lines,
            category: ComposerTextMetrics.currentCategory
        )
    }

    /// 行数→文本高（按档）；行数下限 1
    public static func textHeight(
        forLineCount lines: Int, category: UIContentSizeCategory
    ) -> CGFloat {
        lineHeight(for: category) * CGFloat(max(lines, 1))
    }

    /// 根据输入卡尺寸计算圆角，避免多行输入时过度弯曲。
    public static func cornerRadius(
        forCapsuleHeight height: CGFloat, cap: CGFloat
    ) -> CGFloat {
        min(max(height, 0) / 2, cap)
    }
}

