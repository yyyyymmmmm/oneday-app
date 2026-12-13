import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// One decision per settled reply. Foreground previews never post a system alert.
@MainActor
@Observable
final class ReplyCompletedNotifier {
    struct Preview: Identifiable {
        let id = UUID()
        let scope: String
        let threadID: UUID
        let sessionID: String
        let message: String
    }

    private(set) var preview: Preview?
    @ObservationIgnored private var viewers: [UUID: UUID] = [:]
    private static let alertedRunIDsKey = "notify.reply.alertedRunIDs"
    private static let alertedRunIDsCap = 200

    /// A hidden chat tab can keep receiving state changes. Only mounted,
    /// active chat surfaces register, independently for each window.
    func view(_ threadID: UUID?, in viewerID: UUID) {
        viewers[viewerID] = threadID
        if let threadID, threadID == preview?.threadID { preview = nil }
    }

    func reset() {
        viewers.removeAll()
        preview = nil
    }

    func dismiss(_ id: UUID) {
        if preview?.id == id { preview = nil }
    }

    func notifyIfNeeded(
        threadID: UUID, title: String, sessionID: String, runID: String,
        finalText: String, appIsActive: Bool, defaults: UserDefaults = .standard
    ) {
        @MainActor func shouldNotify(active: Bool) -> Bool {
            ReplyNotificationPreferences.shouldNotify(
                mode: ReplyNotificationPreferences.mode(defaults: defaults),
                appIsActive: active, viewingThisRun: viewers.values.contains(threadID)
            )
        }

        guard !sessionID.isEmpty, !runID.isEmpty,
              !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              shouldNotify(active: appIsActive) else { return }

        // Reserve before any suspension. Session-local admission IDs may
        // repeat on other servers or in a different conversation.
        let scope = ServerStorageScope.shared.activeHash
        let key = ScopedUserDefaults.scopePrefix(forHash: scope) + Self.alertedRunIDsKey
        let token = "\(sessionID.utf8.count):\(sessionID)\(runID)"
        var alerted = defaults.stringArray(forKey: key) ?? []
        guard !alerted.contains(token) else { return }
        alerted.append(token)
        defaults.set(Array(alerted.suffix(Self.alertedRunIDsCap)), forKey: key)

        @MainActor func showPreview() {
            guard !AppLockStore.shared.isLocked else { return }
            let name = Self.safePreview(title)
            preview = Preview(
                scope: scope, threadID: threadID, sessionID: sessionID,
                message: name.isEmpty ? L10n.string("有新回复") : L10n.format("新回复 · %@", name)
            )
        }

        if appIsActive {
            showPreview()
            return
        }

        Task { @MainActor in
            let state = await NotificationPermissionGate.currentState()
            // The user may have returned while the system checked permission.
            // Re-evaluate in-app delivery without reserving this run twice.
            let active = UIApplication.shared.applicationState == .active
            guard ServerStorageScope.shared.activeHash == scope,
                  shouldNotify(active: active) else { return }
            if active {
                showPreview()
                return
            }
            guard state.isUsable else { return }
            let content = UNMutableNotificationContent()
            content.title = L10n.string("天天")
            let snippet = AppLockStore.shared.isEnabled ? "" : Self.safePreview(finalText)
            content.body = snippet.isEmpty ? L10n.string("有新回复") : snippet
            content.threadIdentifier = "oneday-reply-\(scope)"
            content.interruptionLevel = .timeSensitive
            content.sound = .default
            content.userInfo = [
                "kind": "reply_completed", "session_id": sessionID, "ref_id": sessionID,
                "reply_scope": scope
            ]
            let request = UNNotificationRequest(
                identifier: "oneday-reply-\(scope)-\(token)", content: content, trigger: nil
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    static func safePreview(_ text: String) -> String {
        let folded = text.prefix(512).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard SessionRedactor.redact(folded).count == 0 else { return "" }
        return String(folded.prefix(60))
    }
}

struct ReplyPreviewOverlay: View {
    let chatSelected: Bool
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ReplyNotificationPreferences.key) private var mode: ReplyNotificationMode = .backgroundOnly

    private var notifier: ReplyCompletedNotifier { appState.router.replyNotifications }

    var body: some View {
        let preview = notifier.preview
        ZStack {
            if let preview, preview.scope == ServerStorageScope.shared.activeHash,
               scenePhase == .active, !AppLockStore.shared.isLocked, mode == .always,
               !(chatSelected && appState.chatGatewayRecovery.shouldShowBanner) {
                FloatingToastView(
                    message: preview.message,
                    actionTitle: L10n.string("查看"),
                    onAction: { open(preview) },
                    onDismiss: { notifier.dismiss(preview.id) }
                )
                .padding(.top, OneDayMetrics.spacingS)
                .onTapGesture { open(preview) }
                .accessibilityIdentifier("notifications.replyPreview")
                .task(id: preview.id) {
                    try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 8 : 4))
                    guard !Task.isCancelled else { return }
                    notifier.dismiss(preview.id)
                }
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: preview?.id)
        .onChange(of: mode) { _, mode in
            if mode != .always, let preview { notifier.dismiss(preview.id) }
        }
        .onChange(of: AppLockStore.shared.isLocked) { _, locked in
            if locked, let preview { notifier.dismiss(preview.id) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, UIApplication.shared.applicationState != .active,
               let preview { notifier.dismiss(preview.id) }
        }
    }

    private func open(_ preview: ReplyCompletedNotifier.Preview) {
        guard notifier.preview?.id == preview.id else { return }
        notifier.dismiss(preview.id)
        guard scenePhase == .active, !AppLockStore.shared.isLocked,
              preview.scope == ServerStorageScope.shared.activeHash else { return }
        let id = preview.threadID
        var query = FetchDescriptor<ChatThread>(predicate: #Predicate { $0.id == id })
        query.fetchLimit = 1
        guard let thread = try? modelContext.fetch(query).first, !thread.isPendingDeletion,
              appState.ownsRunSession(preview.sessionID, thread: thread, context: modelContext) else { return }
        appState.router.drawerPresented = false
        appState.router.drawerThreadSelection = id
        appState.router.mainTabSwitchRequest = .chat
    }
}
