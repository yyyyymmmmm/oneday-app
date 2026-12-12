import Foundation
import XCTest
@testable import OneDayCore

/// The activity detail uses real tool calls and results scoped to one session.
final class LedgerThreadStepsTests: XCTestCase {
    func testRepeatedCallAndResultBecomeOneStepWithoutFinalAssistantText() throws {
        let call = SessionMessage(id: 2, role: "assistant", content: "", timestamp: 101,
            toolCalls: [SessionToolCall(id: "call", name: "read_file", arguments: "{}")])
        let result = SessionMessage(id: 3, role: "tool", content: "ok", timestamp: 102,
            toolCallID: "call", toolName: "read_file")
        let steps = ActivityStepFactory.records(from: [call, call, result], sessionID: "main")
        XCTAssertEqual(steps.map(\.id), ["call"])
        let step = try XCTUnwrap(steps.first)
        XCTAssertEqual(step.status, .succeeded)
        XCTAssertEqual(step.sessionID, "main")
        XCTAssertNotNil(step.endedAt)
    }

    func testSameToolIDInAnotherSessionDoesNotInheritResult() throws {
        let call = SessionMessage(id: 1, role: "assistant", content: "", timestamp: 101,
            toolCalls: [SessionToolCall(id: "call", name: "read_file", arguments: "{}")])
        let result = SessionMessage(id: 2, role: "tool", content: "ok", timestamp: 102,
            toolCallID: "call", toolName: "read_file")
        let main = try XCTUnwrap(ActivityStepFactory.records(from: [call, result], sessionID: "main").first)
        let side = try XCTUnwrap(ActivityStepFactory.records(from: [call], sessionID: "side").first)
        XCTAssertEqual(main.status, .succeeded)
        XCTAssertEqual(side.sessionID, "side")
        XCTAssertNil(side.endedAt)
        XCTAssertEqual(side.status, .running)
        XCTAssertEqual(side.displayed(afterRunStopped: true).status, .unconfirmed)
    }

    func testChatOnlyAndOrphanResultDoNotCreateToolSteps() {
        let question = SessionMessage(id: 1, role: "user", content: "你好", timestamp: 101)
        let reply = SessionMessage(id: 2, role: "assistant", content: "你好！", timestamp: 102)
        let orphan = SessionMessage(id: 3, role: "tool", content: "ok", timestamp: 103,
            toolCallID: "unrelated", toolName: "read_file")
        XCTAssertTrue(ActivityStepFactory.records(from: [question, reply, orphan], sessionID: "side").isEmpty)
    }

    func testSummaryRemainsOptionalInStoredItems() throws {
        let plain = #"{"id":"r","kind":"run","status":"completed","startedAt":1764000000}"#
        let detailed = #"{"id":"r","kind":"run","status":"completed","startedAt":1764000000,"detailSummary":"完成读取"}"#
        XCTAssertNil(try JSONDecoder().decode(LedgerItem.self, from: Data(plain.utf8)).detailSummary)
        XCTAssertEqual(try JSONDecoder().decode(LedgerItem.self, from: Data(detailed.utf8)).detailSummary, "完成读取")
    }
}
