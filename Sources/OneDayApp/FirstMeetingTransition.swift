import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// The connection screen and the chat header live in different hosting
/// controllers. Keep the handoff with the current account, outside both trees.
@MainActor @Observable
final class FirstMeetingTransition {
    struct Request: Identifiable {
        let id = UUID()
        let owner: UUID
        let greet: Bool
        let source: CGRect?
    }

    private(set) var request: Request?
    private(set) var destination: CGRect?
    private(set) var chatReady = false
    private(set) var hidesHeaderAvatar = false

    func begin(owner: UUID, greet: Bool, source: CGRect?) {
        guard request == nil else { return }
        let visibleSource = source.flatMap { $0.isEmpty || $0.isInfinite ? nil : $0 }
        request = Request(owner: owner, greet: greet, source: visibleSource)
        hidesHeaderAvatar = visibleSource != nil
    }

    func chatAppeared() {
        if request != nil { chatReady = true }
    }

    func reportDestination(_ frame: CGRect, id: UUID) {
        guard request?.id == id, !frame.isEmpty, !frame.isInfinite else { return }
        destination = frame
        chatAppeared()
    }

    func revealHeader(id: UUID) {
        guard request?.id == id else { return }
        hidesHeaderAvatar = false
    }

    func finish(id: UUID, owner: UUID) -> Bool {
        guard let request, request.id == id else { return false }
        defer { reset() }
        return chatReady && request.owner == owner && request.greet
    }

    func reset() {
        request = nil
        destination = nil
        chatReady = false
        hidesHeaderAvatar = false
    }
}

/// Both endpoints report in window coordinates. In particular, SwiftUI's
/// .global inside TopBarGuideHost is relative to the embedded hosting view.
struct MeetingFrameReader: UIViewRepresentable {
    let report: (CGRect) -> Void

    final class Anchor: UIView {
        var report: ((CGRect) -> Void)?
        private var lastFrame = CGRect.zero
        override func didMoveToWindow() {
            super.didMoveToWindow()
            measure()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
        }
        func measure() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window, !bounds.isEmpty else { return }
                let frame = convert(bounds, to: window)
                guard frame != lastFrame, window.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return }
                lastFrame = frame
                report?(frame)
            }
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        return anchor
    }
    func updateUIView(_ view: Anchor, context: Context) {
        view.report = report
        view.measure()
    }
}

struct FirstMeetingOverlay: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let request: FirstMeetingTransition.Request
    @State private var landed: CGRect?
    @State private var backgroundVisible = true
    @State private var avatarVisible = true
    @State private var expired = false
    private var transition: FirstMeetingTransition { appState.router.firstMeeting }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                DesignTokens.pageBackground.opacity(backgroundVisible ? 1 : 0)
                if let source = request.source, !reduceMotion {
                    let frame = landed ?? source
                    let bounds = proxy.frame(in: .global)
                    MeetingAvatar(diameter: source.width, flying: true)
                        .scaleEffect(frame.width / source.width)
                        .position(x: frame.midX - bounds.minX, y: frame.midY - bounds.minY)
                        .opacity(avatarVisible ? 1 : 0)
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(!expired)
        .task(id: transition.chatReady) {
            if transition.chatReady {
                await handOff()
            } else {
                // If local storage is slow, reveal its actual progress and retry UI.
                // A delayed header can still consume the intent exactly once.
                do { try await Task.sleep(for: .milliseconds(1350)) } catch { return }
                guard transition.request?.id == request.id, !transition.chatReady else { return }
                expired = true
                transition.revealHeader(id: request.id)
                fadeOut()
            }
        }
    }

    private func fadeOut() {
        withAnimation(.easeOut(duration: 0.2)) {
            backgroundVisible = false
            avatarVisible = false
        }
    }

    private func handOff() async {
        if !expired, !reduceMotion, request.source != nil {
            // Let the embedded UIKit header finish its safe-area layout.
            for _ in 0..<10 {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                if transition.destination != nil { break }
            }
        }
        guard transition.request?.id == request.id else { return }
        if !expired, !reduceMotion, request.source != nil, let destination = transition.destination {
            withAnimation(.easeInOut(duration: 0.56)) { landed = destination }
            withAnimation(.easeOut(duration: 0.36).delay(0.07)) { backgroundVisible = false }
            do { try await Task.sleep(for: .milliseconds(560)) } catch { return }
        } else if !expired {
            transition.revealHeader(id: request.id)
            fadeOut()
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        let router = appState.router
        guard transition.finish(id: request.id, owner: appState.accountGeneration),
              appState.phase == .connected, router.hubDestinationRequest == nil,
              router.pendingChatSessionID == nil, router.pendingOpenChannelID == nil,
              !router.hubOpenRequested else { return }
        router.pendingFirstWowOnboarding = true
    }
}
