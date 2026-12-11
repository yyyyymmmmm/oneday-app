import XCTest
@testable import OneDayCore

final class CanonicalChatCoreTests: XCTestCase {
    func testSubmitWireHasNoBusyModeAndCarriesSubmissionID() {
        let p = CanonicalWire.params(.submit, sessionID: "s1",
            submissionID: "cm-1", text: "hi",
            attachments: [CanonicalAttachment(path: "/tmp/a.png", mime: "image/png")])
        XCTAssertEqual(p["submission_id"] as? String, "cm-1")
        XCTAssertNil(p["busy_mode"])
        XCTAssertEqual((p["attachments"] as? [[String: Any]])?.first?["path"] as? String, "/tmp/a.png")
        XCTAssertEqual(CanonicalWire.defaultBusyMode, .steer)
        XCTAssertEqual(CanonicalWire.verb(forBusy: .queue), .submit)
        XCTAssertEqual(CanonicalWire.verb(forBusy: .steer), .steer)
        XCTAssertEqual(CanonicalWire.verb(forBusy: .interrupt), .interrupt)
    }
    func testAdmissionThreeWayPresentation() {
        let bound = CanonicalAdmission.parse(["admission_id": "a1", "status": "started",
                                              "user_row_id": "42", "execution_generation": 3])!
        XCTAssertEqual(bound.presentation, .bound(userRowID: "42"))
        XCTAssertEqual(bound.generation, 3)
        let unknown = CanonicalAdmission.parse(["status": "unknown"])!
        XCTAssertEqual(unknown.presentation, .unknownUnconfirmed)
        let queued = CanonicalAdmission.parse(["status": "queued", "queue_held": true])!
        XCTAssertEqual(queued.presentation, .acceptedUnbound)
        XCTAssertTrue(queued.queueHeld)
    }
    func testFailureMappingProvenVsUnknown() {
        XCTAssertTrue(CanonicalFailure.provesNotAccepted(code: "queue_full"))
        XCTAssertTrue(CanonicalFailure.provesNotAccepted(code: "stale_generation"))
        XCTAssertFalse(CanonicalFailure.provesNotAccepted(code: nil))
        XCTAssertFalse(CanonicalFailure.provesNotAccepted(code: "weird"))
        XCTAssertEqual(CanonicalFailure.kind(code: "admission_conflict"), .sendConflict)
        XCTAssertEqual(CanonicalFailure.kind(code: nil), .unknown)
    }
    func testStopEpochParkExtendOnly() {
        var c = CanonicalStopController()
        let before = c.epoch
        c.beginStop(shown: "hello")
        XCTAssertTrue(c.isLateFrame(epoch: before))
        XCTAssertTrue(c.queueParked)
        XCTAssertEqual(c.extendPartial("hel"), "hello")       // never shrink
        XCTAssertEqual(c.extendPartial("hello world"), "hello world")
        XCTAssertFalse(c.admits(epoch: c.epoch))               // parked
        c.resume()
        XCTAssertTrue(c.admits(epoch: c.epoch))
    }
    func testQueueCardOps() {
        let q = [CanonicalQueueEntry(id: "1", text: "a"),
                 CanonicalQueueEntry(id: "2", text: "b")]
        XCTAssertEqual(CanonicalQueue.sendNow(q, id: "2").map(\.id), ["2", "1"])
        XCTAssertEqual(CanonicalQueue.withdraw(q, id: "1").map(\.id), ["2"])
        XCTAssertEqual(CanonicalQueue.edit(q, id: "1", text: "z").first?.text, "z")
    }
    func testRowBuilderLiveEqualsHistory() {
        var r = SegmentReducer()
        r.apply(.messageStart(turnID: "t1"), now: 0)
        r.apply(.messageDelta("first"), now: 1)
        r.apply(.toolStart(id: "x", name: "search", title: nil, summary: nil, silent: false), now: 2)
        r.apply(.toolComplete(id: "x", failed: false, summary: nil), now: 3)
        r.apply(.messageDelta("second"), now: 4)
        r.apply(.sessionInfo(running: false), now: 5)
        let live = CanonicalRowBuilder.rows(live: r)
        let history = CanonicalRowBuilder.rows(history: [
            SegmentHistoryRow(id: "h1", kind: .text, text: "first", at: 1),
            SegmentHistoryRow(id: "h2", kind: .tool, toolID: "x", toolName: "search", at: 2),
            SegmentHistoryRow(id: "h3", kind: .text, text: "second", at: 3),
        ], turnID: "t1")
        XCTAssertEqual(live.count, history.count)
        XCTAssertEqual(live.count, 3)
    }
    func testStreamPolicy() {
        XCTAssertEqual(CanonicalStreamPolicy.applyIntervalMs(pendingChars: 10), 50)
        XCTAssertEqual(CanonicalStreamPolicy.applyIntervalMs(pendingChars: 1000), 90)
        XCTAssertEqual(CanonicalStreamPolicy.applyIntervalMs(pendingChars: 9000), 150)
        XCTAssertFalse(CanonicalStreamPolicy.shouldApplyLayout(dragging: true, decelerating: false, msSinceLayout: 999))
        XCTAssertTrue(CanonicalStreamPolicy.shouldApplyLayout(dragging: false, decelerating: false, msSinceLayout: 50))
        let w = CanonicalStreamPolicy.window(Array(0..<500))
        XCTAssertEqual(w.tail.count, 160); XCTAssertEqual(w.hiddenOlder, 340)
        XCTAssertEqual(CanonicalStreamPolicy.changedIDs(old: ["a": "1", "b": "2"], new: ["a": "1", "b": "3"]),
                       ["b"])
        XCTAssertFalse(CanonicalStreamPolicy.shouldFollow(distanceFromBottom: 0, userScrolledUp: true))
    }
}
