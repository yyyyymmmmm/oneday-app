import XCTest
@testable import OneDayCore

/// API 边首轮 + 主线误切改绑钉测（2026-12-12 主线续用）
final class APIFirstTurnTests: XCTestCase {
    func testSSEDeltaAndCompleted() {
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "assistant.delta",
                data: #"{"delta":"pong"}"#),
            .delta("pong"))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "assistant.completed",
                data: #"{"content":"pong","completed":true}"#),
            .completed(content: "pong", replayed: false))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "assistant.completed",
                data: #"{"content":"pong","completed":true,"replayed":true}"#),
            .completed(content: "pong", replayed: true))
    }

    func testSSEErrorAndUnknown() {
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "error",
                data: #"{"status":404,"upstream":"no session"}"#),
            .failed(message: "API 边首轮失败（HTTP 404）：no session"))
        XCTAssertEqual(
            APIFirstTurnSSE.parse(
                event: "run.started", data: "{}"),
            .ignored)
        XCTAssertEqual(
            APIFirstTurnSSE.parse(event: "done", data: "{}"),
            .done)
    }

    func testRebindSingleCandidate() {
        XCTAssertEqual(
            MainlineRebindDirective.directive(
                currentSessionID: "local-019eafe7",
                candidates: [
                    (id: "oneday-main-387c4ae6", messageCount: 19),
                    (id: "oneday-side-x", messageCount: 5),
                    (id: "local-019eafe7", messageCount: 2),
                ]),
            .rebind(
                sessionID: "oneday-main-387c4ae6",
                messageCount: 19))
    }

    func testRebindAmbiguousAndNone() {
        XCTAssertEqual(
            MainlineRebindDirective.directive(
                currentSessionID: "local-a",
                candidates: [
                    (id: "oneday-main-1", messageCount: 3),
                    (id: "oneday-main-2", messageCount: 4),
                ]),
            .ambiguous(candidateCount: 2))
        XCTAssertEqual(
            MainlineRebindDirective.directive(
                currentSessionID: "local-a",
                candidates: [
                    (id: "oneday-main-1", messageCount: 0),
                ]),
            .noCandidate)
        XCTAssertEqual(
            MainlineRebindDirective.directive(
                currentSessionID: "oneday-main-1",
                candidates: [
                    (id: "oneday-main-2", messageCount: 4),
                ]),
            .notMisrouted)
    }
}
