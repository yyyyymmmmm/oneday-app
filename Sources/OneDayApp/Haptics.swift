import OneDayDesign
#if canImport(UIKit)
import UIKit
#endif

/// 触觉反馈（对齐 OpenBot haptics.ts 口径，2026-12-05 触感替换第 0 批）：
/// - 唯一封装：无节流、无 prepare 预热，由偏好总开关单闸控制
/// - 任务成功（发送/保存/连接/复制/采纳/批准/目标达成）＝ notification .success
/// - 操作失败/报错＝ notification .error
/// - 需注意未失败（结果未确认、驳回类决定）＝ notification .warning
/// - 离散值变化（分段切换/单选/分档）＝ selection
/// - 设置行与一般点按＝ impact .soft；长按＝ impact .medium（longPress）
/// - 删除确认落锤＝ impact .heavy；发送/录音/右滑引用/抽屉吸附＝ impact .light
@MainActor
enum Haptics {
    /// 触感总开关持久化键（默认开启，设置·偏好页单一总闸）
    static let enabledStorageKey = HapticPreference.storageKey

    static var isEnabled: Bool {
        HapticPreference.isEnabled
    }

    #if canImport(UIKit)
    private static let notificationGenerator = UINotificationFeedbackGenerator()
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static var impactGenerators: [UIImpactFeedbackGenerator.FeedbackStyle: UIImpactFeedbackGenerator] = [:]

    private static func impactGenerator(
        for style: UIImpactFeedbackGenerator.FeedbackStyle
    ) -> UIImpactFeedbackGenerator {
        if let cached = impactGenerators[style] {
            return cached
        }
        let generator = UIImpactFeedbackGenerator(style: style)
        impactGenerators[style] = generator
        return generator
    }
    #endif

    /// 任务成功（通知型反馈）
    static func success() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        notificationGenerator.notificationOccurred(.success)
        #endif
    }

    /// 需注意未失败（通知型反馈）
    static func warning() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        notificationGenerator.notificationOccurred(.warning)
        #endif
    }

    /// 操作失败/报错（通知型反馈）
    static func error() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        notificationGenerator.notificationOccurred(.error)
        #endif
    }

    /// 离散值变化（选择型反馈）
    static func selection() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        selectionGenerator.selectionChanged()
        #endif
    }

    /// 轻触（合并接缝修复：v23 调用点按 Haptics.light() 取
    /// 轻击反馈，本体只有 impact(_:) 原语——按 .light 补语义别名）
    static func light() {
        impact(.light)
    }

    /// 长按确认（影响型反馈 .medium；对齐 OpenBot 封装 longPress 档）
    static func longPress() {
        impact(.medium)
    }

    /// 物理落锤（影响型反馈，不节流）
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat? = nil) {
        guard isEnabled else { return }
        #if canImport(UIKit)
        let generator = impactGenerator(for: style)
        if let intensity {
            generator.impactOccurred(intensity: intensity)
        } else {
            generator.impactOccurred()
        }
        #endif
    }
}
