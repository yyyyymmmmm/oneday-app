import Foundation
import LocalAuthentication
import OneDayCore
import SwiftUI

// MARK: - 应用锁（设置 → 服务与安全 → 应用锁）
//
// 开启后：冷启动与回前台都须先过面容（系统弹层先走 Face ID，
// Face ID 失败/不可用时系统自动退回设备密码——.deviceOwnerAuthentication
// 策略本就是这个行为，不会把人锁死在门外）。开关本身的开/关也要
// 先通过一次验证，防止别人拿到已解锁的手机顺手关掉锁。
// 偏好键沿 AppPreferences 先例收口：appLockEnabled.v1。

@MainActor @Observable final class AppLockStore {
    static let shared = AppLockStore()

    private static let enabledKey = "appLockEnabled.v1"

    /// 开关态：不用 @AppStorage——它写在 @Observable 类里不触发
    /// 界面刷新；didSet 直写 UserDefaults，@Observable 照常追踪。
    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
    }

    /// 门面是否正在盖住主界面（冷启动上锁 / 回后台上锁后为真）。
    private(set) var isLocked: Bool
    private(set) var lockGeneration = UUID()
    @ObservationIgnored private var activeContext: LAContext?
    /// 本机生物识别可用性（开关置灰与否、面容按钮文案都看它）。
    var biometryKind: LABiometryType = .none
    var biometryAvailable = false
    /// 最近一次验证失败的人话原因（门面/设置行共用展示）。
    var lastFailureText: String?

    /// 设置行状态文案：面容 ID 可用 / 触控 ID 可用 / 不支持原因。
    var biometryStatusText: String {
        guard biometryAvailable else {
            return L10n.string("此设备不支持生物识别，无法开启应用锁。")
        }
        switch biometryKind {
        case .faceID: return L10n.string("面容 ID 可用")
        case .touchID: return L10n.string("触控 ID 可用")
        default: return L10n.string("生物识别可用")
        }
    }

    private init() {
        let enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        isEnabled = enabled
        isLocked = enabled
        refreshBiometry()
    }

    func refreshBiometry() {
        let context = LAContext()
        var error: NSError?
        biometryAvailable = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
        biometryKind = context.biometryType
    }

    /// 一次验证：Face ID 优先，失败自动退回设备密码。
    /// - Returns: 验证是否通过（用户取消/失败都返回 false，不抛错）。
    func evaluate() async -> Bool {
        guard UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable, activeContext == nil else { return false }
        let context = LAContext()
        activeContext = context
        defer { if activeContext === context { activeContext = nil } }
        lastFailureText = nil
        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: L10n.string("确认是你本人在打开有天")
            ) && activeContext === context
        } catch {
            guard activeContext === context, !Task.isCancelled else { return false }
            switch (error as? LAError)?.code {
            case .userCancel, .appCancel, .systemCancel, .notInteractive, .invalidContext:
                break
            case .authenticationFailed:
                lastFailureText = L10n.string("验证失败，请再试一次。")
            case .passcodeNotSet:
                lastFailureText = L10n.string("请先在系统设置中设置设备密码。")
            default:
                lastFailureText = L10n.string("暂时无法启动设备验证，请再试一次。")
            }
            return false
        }
    }

    /// 开锁：验证通过才把开关置真。
    func requestEnable() async -> Bool {
        refreshBiometry()
        guard biometryAvailable else {
            lastFailureText = L10n.string("此设备不支持生物识别，无法开启应用锁。")
            return false
        }
        guard await evaluate() else { return false }
        isEnabled = true
        return true
    }

    /// 关锁：同样先验证，防止别人顺手关掉。
    func requestDisable() async -> Bool {
        guard await evaluate() else { return false }
        isEnabled = false
        isLocked = false
        return true
    }

    func finishUnlock(generation: UUID) {
        guard generation == lockGeneration, UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return }
        isLocked = false
    }

    func noteWentBackground() {
        activeContext?.invalidate()
        activeContext = nil
        lastFailureText = nil
        lockGeneration = UUID()
        if isEnabled { isLocked = true }
    }
}
