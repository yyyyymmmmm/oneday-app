import OneDayCore
import SwiftUI

struct AppLockGateView: View {
    let generation: UUID

    let canInteract: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var store: AppLockStore { .shared }

    @State private var driver = PadlockUnlockDriver()
    @State private var attempted = false
    @State private var verified = false
    @State private var isVerifying = false
    @State private var gateOpacity = 1.0
    @State private var attemptTask: Task<Void, Never>?
    @State private var unlockTask: Task<Void, Never>?

    var body: some View {
        PadlockLockScreen(
            driver: driver,
            isVerifying: isVerifying || verified,
            failureText: store.lastFailureText,
            unlockButtonTitle: unlockButtonTitle,
            onUnlockTap: beginVerification
        )
        .opacity(gateOpacity)
        .onChange(of: canInteract, initial: true) { _, active in
            guard active else {
                unlockTask?.cancel()
                unlockTask = nil
                gateOpacity = 1
                driver.reset()
                return
            }
            if verified {
                revealIfReady()
            } else if !attempted {
                beginVerification()
            }
        }
        .onChange(of: verified) { _, passed in
            if passed { revealIfReady() }
        }
        .onDisappear {
            attemptTask?.cancel()
            unlockTask?.cancel()
            driver.reset()
        }
    }

    private var unlockButtonTitle: String {
        switch store.biometryKind {
        case .faceID: return L10n.string("使用面容解锁")
        case .touchID: return L10n.string("使用触控 ID 解锁")
        default: return L10n.string("使用设备密码解锁")
        }
    }

    private func beginVerification() {
        guard canInteract, !isVerifying, !verified, store.isLocked,
              generation == store.lockGeneration else { return }
        attempted = true
        isVerifying = true
        attemptTask = Task {
            defer { isVerifying = false }
            guard !Task.isCancelled, await store.evaluate(), !Task.isCancelled, generation == store.lockGeneration else { return }
            verified = true
        }
    }

    private func revealIfReady() {
        guard verified, canInteract, generation == store.lockGeneration,
              unlockTask == nil else { return }
        Haptics.success()
        if reduceMotion {
            store.finishUnlock(generation: generation)
            return
        }
        driver.beginUnlock()
        unlockTask = Task {
            try? await Task.sleep(for: .seconds(1.7))
            guard !Task.isCancelled, generation == store.lockGeneration else { return }
            withAnimation(.easeOut(duration: 0.6)) { gateOpacity = 0 }
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            store.finishUnlock(generation: generation)
        }
    }
}

/// A scene-level window also covers sheets, document previews and the attachment panel.
struct AppLockWindowAnchor: UIViewRepresentable {
    let enabled: Bool
    let locked: Bool

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) { view.refresh() }

    final class Anchor: UIView {
        private var shield: UIWindow?
        private let curtain = UIView()
        private var active = false
        private var protectedData = false
        private var controller: UIHostingController<Gate>?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            shield?.isHidden = true
            shield = nil
            controller = nil
            guard let scene = window?.windowScene else { return }
            center.addObserver(self, selector: #selector(activate), name: UIScene.didActivateNotification, object: scene)
            center.addObserver(self, selector: #selector(deactivate), name: UIScene.willDeactivateNotification, object: scene)
            center.addObserver(self, selector: #selector(background), name: UIScene.didEnterBackgroundNotification, object: scene)
            center.addObserver(self, selector: #selector(protectionLost), name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
            center.addObserver(self, selector: #selector(protectionRestored), name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
            active = scene.activationState == .foregroundActive
            protectedData = UIApplication.shared.isProtectedDataAvailable
            refresh()
        }

        @objc private func activate() {
            active = true
            protectedData = UIApplication.shared.isProtectedDataAvailable
            refresh()
        }

        @objc private func deactivate() {
            active = false
            refresh()
        }

        @objc private func background() {
            active = false
            AppLockStore.shared.noteWentBackground()
            refresh()
        }

        @objc private func protectionLost() {
            protectedData = false
            AppLockStore.shared.noteWentBackground()
            refresh()
        }

        @objc private func protectionRestored() {
            protectedData = UIApplication.shared.isProtectedDataAvailable
            refresh()
        }

        func refresh() {
            let store = AppLockStore.shared
            guard let scene = window?.windowScene, store.isEnabled else {
                shield?.isHidden = true
                return
            }
            let interactive = active && protectedData && scene.activationState == .foregroundActive
            let gate = Gate(canInteract: interactive)
            if shield == nil {
                let overlay = UIWindow(windowScene: scene)
                overlay.windowLevel = .alert + 1
                let host = UIHostingController(rootView: gate)
                host.view.backgroundColor = .systemBackground
                overlay.rootViewController = host
                curtain.backgroundColor = .systemBackground
                curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                curtain.frame = host.view.bounds
                host.view.addSubview(curtain)
                host.view.accessibilityViewIsModal = true
                controller = host
                shield = overlay
            } else {
                controller?.rootView = gate
            }
            shield?.overrideUserInterfaceStyle = window?.overrideUserInterfaceStyle ?? .unspecified
            curtain.isHidden = interactive
            controller?.view.bringSubviewToFront(curtain)
            shield?.isHidden = interactive && !store.isLocked
        }
    }

    struct Gate: View {
        let canInteract: Bool
        var body: some View {
            if AppLockStore.shared.isLocked {
                AppLockGateView(generation: AppLockStore.shared.lockGeneration, canInteract: canInteract)
                    .id(AppLockStore.shared.lockGeneration)
            }
        }
    }
}
