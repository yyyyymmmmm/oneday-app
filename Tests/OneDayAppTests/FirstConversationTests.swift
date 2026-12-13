import OneDayCore
import SwiftData
import XCTest
@testable import OneDayApp

@MainActor
final class FirstConversationTests: XCTestCase {
    private var mount = SwiftDataTestMount()

    func testGreetingIsClaimedOnlyOnceEvenAfterDismissingSuggestions() {
        var visit = FirstConversation()
        XCTAssertTrue(visit.claim())
        XCTAssertFalse(visit.claim())
        visit.opened(UUID())
        visit.dismissSuggestions()
        XCTAssertNil(visit.threadID)
        XCTAssertFalse(visit.claim())
    }

    func testOnlyAnAppGreetingCanBeHiddenAndRetriesRemainVisible() {
        let row = ChatEntry(role: "user", content: FirstConversation.request())
        XCTAssertFalse(FirstConversation.hidesRequest(row))
        row.turnPartRole = FirstConversation.greetingRole
        for state in [ChatSendState.pending, .failed] {
            row.sendStateRaw = state.rawValue
            XCTAssertFalse(FirstConversation.hidesRequest(row))
        }
        row.sendStateRaw = ChatSendState.delivered.rawValue
        XCTAssertTrue(FirstConversation.hidesRequest(row))
        row.sendFailed = true
        XCTAssertFalse(FirstConversation.hidesRequest(row))
    }

    func testOnlyTheFirstCompletedAnswerShowsTheThreeStarterCards() throws {
        let schema = Schema([ChatThread.self, ChatEntry.self])
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        mount.retain(container)
        let context = container.mainContext
        let thread = ChatThread()
        context.insert(thread)
        var visit = FirstConversation()
        XCTAssertTrue(visit.claim())
        visit.opened(thread.id)
        let request = ChatEntry(role: "user", content: FirstConversation.request(), thread: thread)
        request.turnPartRole = FirstConversation.greetingRole
        context.insert(request)
        try context.save()
        XCTAssertFalse(visit.offersSuggestions(in: thread, busy: false))
        let hello = ChatEntry(role: "assistant", content: "Hello!", thread: thread)
        hello.turnPartRole = "partialAnswer"
        context.insert(hello)
        try context.save()
        XCTAssertFalse(visit.offersSuggestions(in: thread, busy: false))
        hello.turnPartRole = "answer"
        XCTAssertFalse(visit.offersSuggestions(in: thread, busy: true))
        XCTAssertTrue(visit.offersSuggestions(in: thread, busy: false))
        XCTAssertFalse(FirstConversation().offersSuggestions(in: thread, busy: false))
        XCTAssertEqual(FirstConversation.suggestions.map(\.key), ["first.plan", "first.help", "first.talk"])
        context.insert(ChatEntry(role: "user", content: "Hello", thread: thread))
        try context.save()
        XCTAssertFalse(visit.offersSuggestions(in: thread, busy: false))
    }
}
