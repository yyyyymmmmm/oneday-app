import Foundation
import OneDayCore

/// Only the explicit "Start chatting" action can arm a greeting. The thread marker
/// survives history reloads, but suggestions belong to this first visit only.
struct FirstConversation {
    static let greetingRole = "firstGreeting"

    private(set) var claimed = false
    private(set) var threadID: UUID?

    mutating func claim() -> Bool {
        guard !claimed else { return false }
        claimed = true
        return true
    }

    mutating func opened(_ id: UUID) { threadID = id }
    mutating func dismissSuggestions() { threadID = nil }

    /// This localized request is also readable if an offline send needs retrying.
    /// Do not interpolate profile, device or calendar data into the first turn.
    static func request(locale: Locale = AppLocale.uiLocale) -> String {
        L10n.string("你好，第一次见面，先打个招呼，再问问我希望你怎么称呼我吧。", locale: locale)
    }

    static let suggestions: [StarterSuggestion] = [
        .init(key: "first.plan", text: "帮我规划今天", symbol: "calendar",
              tier: .fallback, title: "帮我规划今天", subtitle: "", category: .planning),
        .init(key: "first.help", text: "你能做些什么", symbol: "sparkles",
              tier: .fallback, title: "你能做些什么", subtitle: ""),
        .init(key: "first.talk", text: "陪我聊聊天", symbol: "bubble.left.and.bubble.right",
              tier: .fallback, title: "陪我聊聊天", subtitle: "")
    ]

    /// Only hide the app's request, never a user message with identical text.
    /// A failed or parked request needs the normal outbox controls.
    static func hidesRequest(_ entry: ChatEntry) -> Bool {
        entry.role == "user" && entry.turnPartRole == greetingRole
            && !entry.sendFailed && !entry.isPendingSend && entry.sendState != .failed
    }

    func offersSuggestions(in thread: ChatThread, busy: Bool) -> Bool {
        guard threadID == thread.id, !busy else { return false }
        let entries = thread.entries
        return !entries.contains { $0.role == "user" && $0.turnPartRole != Self.greetingRole }
            && entries.contains {
                $0.role == "assistant" && $0.toolCardData == nil
                    && ($0.turnPartRole == nil || $0.turnPartRole == "answer")
                    && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
    }
}
