import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 将 UITextView 桥接到 SwiftUI。文本量测与输入卡共用 ComposerTextMetrics，焦点由 ComposerFocusHandle 转交给原生视图。
struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    /// 程序化焦点句柄：makeUIView 时登记文本视图本体，
    /// ChatView 经它收起键盘/演示自检聚焦，不经 SwiftUI 状态
    var focusHandle: ComposerFocusHandle
    /// 焦点观察回调（delegate 回写，只观察不把关）
    var onFocusChange: (Bool) -> Void
    /// 光标 caret 色（0.3.4，§19 变/不变表：caret 属
    /// 「跟主题变」一侧——由 ChatView 传入强调色令牌的
    /// UIKit 形态；输入框填充/边框则归中性，两事分开）
    var caretColor: UIColor
    var onHardwareReturn: ((Bool) -> Void)? = nil
    /// 未定稿尾段字数（0.36.6 语音输入，§71）：>0 时
    /// 把文本尾部这么多字染成次级色（流式识别的未定
    /// 稿段，整段替换不跳字）；只改渲染、不改文本本
    /// 体，落稿时传 0 即恢复全色。普通输入恒传 0
    var volatileTailLength: Int = 0
    /// 占位符文案（0.36.6）：普通态「发消息…」
    var placeholderText: String = L10n.string("发消息…")
    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    /// 正文口径：基准 16pt 系统字体——与 Muse 输入行
    /// 看齐（其文字行约 20pt）。字体单一来源在 OneDay-
    /// Core 的 ComposerTextMetrics（量测与渲染共用，
    /// 不许在此另立一份）；行高与字体同源（§13）。
    /// 0.43.0（无障碍专项 A11Y-D1）：字体随 Dynamic
    /// Type 档缩放——旧「不跟随、否则量高与排版脱
    /// 钩」的顾虑由档位贯穿解决：本视图一切量测都
    /// 显式带视图自身 traitCollection 的档位、布局
    /// 层带环境档，与排版档恒同源（DESIGN §112）
    private static var bodyFont: UIFont { ComposerTextMetrics.bodyFont }

    func makeUIView(context: Context) -> UITextView {
        // 0.3.3 工厂构造：以显式 TextKit-1 栈建视图并施
        // 加统一几何（ComposerTextMetrics.makeTextView，
        // 与量测栈同类同参——治光标逃逸/换行不对齐的
        // 几何同源，见该文件几何节与 §18）
        let textView = ComposerTextMetrics.makeTextView {
            ComposerHardwareTextView(frame: .zero, textContainer: $0)
        }
        textView.onSend = onHardwareReturn
        textView.delegate = context.coordinator
        // 可编辑与可交互是默认值，此处显式写死（§12.1 审计
        // 项④：配置层不给聚焦留任何含糊）
        textView.isEditable = true
        textView.isUserInteractionEnabled = true
        textView.backgroundColor = .clear
        textView.textColor = DesignTokens.UI.primaryText
        textView.typingAttributes = [
            .font: Self.bodyFont,
            .foregroundColor: DesignTokens.UI.primaryText,
        ]
        textView.isScrollEnabled = false
        textView.tintColor = caretColor
        textView.accessibilityIdentifier = "composerField"
        textView.text = text
        // 占位符：UITextView 没有占位符，用子 UILabel 承担
        // （经典 InputTextView 做法）。0.2.7 首轮曾以 SwiftUI
        // .overlay 盖在 representable 上——CI 实证点按聚焦被
        // 吃掉（field.tap 后键盘未起、焦点未获），占位层回
        // 视图内部后命中路径上再无外来层；UILabel 默认不
        // 接收触摸，亦显式关闭
        let placeholder = UILabel()
        placeholder.text = placeholderText
        placeholder.font = Self.bodyFont
        // 0.43.0（无障碍专项 A11Y-C3 收口）：占位符
        // 是字段的唯一说明、属「要读的信息」——退
        // 出弱墨档（.tertiaryLabel 合成约 1.9:1），
        // 改走文字级令牌 inkSecondary（对白面 4.97:
        // 1）；档位/明暗变化时在 updateUIView 随视
        // 图字体一并刷新（见彼处）
        placeholder.textColor = UIColor(DesignTokens.secondaryText)
        placeholder.isUserInteractionEnabled = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        textView.addSubview(placeholder)
        NSLayoutConstraint.activate([
            // 0.3.3：占位符原点走几何单一事实源（此前手
            // 写 constant 1 与量测口径是两套账）
            placeholder.leadingAnchor.constraint(
                equalTo: textView.leadingAnchor,
                constant: ComposerTextMetrics.textOriginX
            ),
            placeholder.topAnchor.constraint(
                equalTo: textView.topAnchor,
                constant: ComposerTextMetrics.textContainerInset.top
            ),
        ])
        context.coordinator.placeholderLabel = placeholder
        placeholder.isHidden = !(text.isEmpty)
        // 登记进焦点句柄：程序化聚焦/收起从此直达本体
        focusHandle.attach(textView)
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self
        (textView as? ComposerHardwareTextView)?.onSend = onHardwareReturn
        // 组合输入（marked text）进行中不回写，避免打断 IME
        if textView.text != text, textView.markedTextRange == nil {
            textView.text = text
        }
        context.coordinator.placeholderLabel?.text = placeholderText
        context.coordinator.placeholderLabel?.isHidden =
            !(textView.text?.isEmpty ?? true)
        applyVolatileTint(textView, coordinator: context.coordinator)
        // 0.3.3 几何兜底：每次更新重申统一几何（防系统
        // 在重排/旋转时改回默认 inset/padding）
        ComposerTextMetrics.applyGeometry(to: textView)
        // 0.43.0（A11Y-D1/C3）：几何重申后视图字体即
        // 当前档权威——占位符字体/颜色与打字属性同
        // 步刷新（占位符是 UILabel 子视图、不随文本
        // 视图字体自动变；打字属性是建视图时的快照，
        // 档位/明暗后开 App 不重启也会漂移）
        if let font = textView.font {
            context.coordinator.placeholderLabel?.font = font
            textView.typingAttributes[.font] = font
        }
        context.coordinator.placeholderLabel?.textColor =
            UIColor(DesignTokens.secondaryText)
        // 主题切换时 caret 跟随新强调色（0.3.4）
        textView.tintColor = caretColor
        // 0.2.8：updateUIView 不再碰第一响应者（焦点桥已拆，
        // 见文件头注）。聚焦/失焦只由 UIKit 原生通道与
        // focusHandle 决定，SwiftUI 更新永不批准也不驳回
        context.coordinator.refreshScroll(textView)
    }

    /// ComposerBarLayout supplies the measured text size for the current draft.
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView textView: UITextView,
        context: Context
    ) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height
        else { return nil }
        return CGSize(width: width, height: height)
    }

    /// 未定稿尾段染灰（0.36.6）：以当前文本重建属性
    /// 串——正文段恒 label 色、尾 volatileTailLength
    /// 字（Character 计）染 secondaryLabel；只动渲染
    /// 属性不动文本，程序化赋值不触发 textViewDid-
    /// Change、不回写绑定；IME 组合期跳过（不打断
    /// marked text）；选区原样保留。重建只在（文本,
    /// 尾长）键变化时发生（coordinator 缓存把守），
    /// 普通打字 tail 恒 0 且从未染过时零干预；染过后
    /// tail 回 0 只做一次恢复。NSRange 按 UTF-16 换算
    private func applyVolatileTint(
        _ textView: UITextView, coordinator: Coordinator
    ) {
        guard textView.markedTextRange == nil else { return }
        let current = textView.text ?? ""
        let tail = min(max(volatileTailLength, 0), current.count)
        if tail == 0, coordinator.tintTail <= 0 {
            coordinator.tintText = current
            return
        }
        if coordinator.tintText == current,
           coordinator.tintTail == tail {
            return
        }
        coordinator.tintText = current
        coordinator.tintTail = tail
        guard !current.isEmpty else { return }
        let selected = textView.selectedRange
        let attributed = NSMutableAttributedString(
            string: current,
            attributes: [
                // 字体取视图本体当前字体（applyGeometry
                // 已按视图档位施加的单一来源）——0.43.0
                // 前此处直读无参 bodyFont，D1 后档位以
                // 视图为准、不许再绕回全局口重建第二份
                .font: textView.font ?? Self.bodyFont,
                .foregroundColor: DesignTokens.UI.primaryText,
            ]
        )
        if tail > 0 {
            let tailUTF16 = current.suffix(tail).utf16.count
            let totalUTF16 = current.utf16.count
            attributed.addAttribute(
                .foregroundColor, value: DesignTokens.UI.secondaryText,
                range: NSRange(
                    location: totalUTF16 - tailUTF16,
                    length: tailUTF16))
        }
        textView.attributedText = attributed
        if selected.location + selected.length <= current.utf16.count {
            textView.selectedRange = selected
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerTextView
        private var scrollCache = ComposerTextMetrics.MeasurementCache<Bool>()
        /// 占位符子标签（makeUIView 时挂上）
        weak var placeholderLabel: UILabel?
        /// 染灰键缓存（0.36.6）：上次已施加染灰的
        /// （文本, 尾长），防每次 updateUIView 重建
        /// 属性串；tintTail<=0 表示当前未染
        var tintText: String?
        var tintTail: Int = 0

        init(parent: ComposerTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            // marked 段同样回写绑定：与 SwiftUI TextField 的
            // 行为一致（组合中发送键即亮，见真机截图口径）
            parent.text = textView.text ?? ""
            placeholderLabel?.isHidden = !(textView.text.isEmpty)
            refreshScroll(textView)
        }

        /// 输入回调和 updateUIView 常在同一轮触发。只复用滚动判断，
        /// 始终读取 UIKit 当前的组合文字和选区，让光标保持可见。
        func refreshScroll(_ textView: UITextView) {
            let width = textView.bounds.width
            guard width > 0 else { return }
            let text = textView.text ?? ""
            let category = textView.traitCollection.preferredContentSizeCategory
            let shouldScroll = scrollCache.value(for: text, width: width, category: category) {
                let fitted = ComposerTextMetrics.textHeight(
                    for: text, width: width, category: category
                )
                return ComposerLayout.shouldScroll(measured: fitted, category: category)
            }
            if textView.isScrollEnabled != shouldScroll {
                textView.isScrollEnabled = shouldScroll
            }
            if shouldScroll, textView.selectedRange.location != NSNotFound {
                textView.scrollRangeToVisible(textView.selectedRange)
            }
        }

        // 焦点只观察回写（0.2.8 拆桥）：delegate 是事实源，
        // SwiftUI 侧状态跟随它变，不反过来批准它
        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.onFocusChange(true)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            parent.onFocusChange(false)
        }
    }
}

/// 发送舱焦点句柄（0.2.8，#25 收口为 @MainActor 消除 Swift 6 并发告警）：
/// ChatView 与文本视图本体之间的程序化焦点通道，保留 UITextView 规避真机中文拼音组合态撕裂。
@MainActor
final class ComposerFocusHandle {
    private weak var textView: UITextView?
    private var pendingFocus = false

    func attach(_ textView: UITextView) {
        self.textView = textView
        if pendingFocus {
            pendingFocus = false
            textView.becomeFirstResponder()
        }
    }

    func focus() {
        if let textView {
            textView.becomeFirstResponder()
        } else {
            pendingFocus = true
        }
    }

    func focusAtEnd() {
        if let textView {
            textView.becomeFirstResponder()
            let tv = textView
            DispatchQueue.main.async {
                let len = (tv.text as NSString).length
                tv.selectedRange = NSRange(location: len, length: 0)
            }
        } else {
            pendingFocus = true
        }
    }

    func dismiss() {
        textView?.resignFirstResponder()
    }
}

/// 仅接收外接键盘的回车，软键盘、输入法选词以及 Shift+回车保持 UIKit 行为。
private final class ComposerHardwareTextView: UITextView {
    var onSend: ((Bool) -> Void)?

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if markedTextRange == nil, let onSend,
           let key = presses.first?.key, presses.count == 1,
           key.keyCode == .keyboardReturnOrEnter || key.keyCode == .keypadEnter,
           key.modifierFlags.intersection([.shift, .alternate, .control]).isEmpty {
            onSend(key.modifierFlags.contains(.command))
            return
        }
        super.pressesBegan(presses, with: event)
    }
}
