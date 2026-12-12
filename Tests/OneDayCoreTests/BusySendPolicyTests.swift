import XCTest
@testable import OneDayCore

final class BusySendPolicyTests: XCTestCase {
    private var run: RunLedgerEntry {
        var entry = RunLedgerEntry(
            threadID: "chat", sessionID: "session", runID: "running",
            idempotencyKey: "submission", userEntryID: "user", submittedAt: .distantPast)
        entry.executionGeneration = 4
        return entry
    }

    private var active: CanonicalPendingAdmission {
        CanonicalPendingAdmission.parse([
            "admission_id": "running", "input_id": "submission", "status": "started", "execution_generation": 4
        ])!
    }

    func testOnlyAUniqueMatchingStartedAdmissionRepairsMissingGeneration() {
        var queued = run
        queued.executionGeneration = nil
        func resolve(_ pending: [CanonicalPendingAdmission], running: Bool = true, held: Bool = false,
                     generation: Int? = 4) -> RunLedgerEntry? {
            BusySendPolicy.redirectTarget(
                target: "running", session: "session", generation: generation,
                running: running, queueHeld: held, pending: pending, run: queued)
        }
        XCTAssertEqual(resolve([active]), run)
        XCTAssertNil(resolve([]))
        XCTAssertNil(resolve([active], running: false))
        XCTAssertNil(resolve([active], held: true))
        XCTAssertNil(resolve([active], generation: nil))
        var another = active
        another.admissionID = "other"
        XCTAssertNil(resolve([another]))
        XCTAssertNil(resolve([active, another]))
        another.steering = true
        XCTAssertEqual(resolve([active, another]), run)
        var pending = active
        pending.status = .queued
        XCTAssertNil(resolve([pending]))
        XCTAssertNil(resolve([active, pending]))
        pending.admissionID = "queued"
        XCTAssertEqual(resolve([active, another, pending]), run)
        pending = active
        pending.generation = 7
        XCTAssertNil(resolve([pending]))
        pending = active
        pending.submissionID = "different"
        XCTAssertNil(resolve([pending]))
    }

    func testOnlyPlainTextWithReadyLiveTargetIsEligible() {
        func target(_ text: String, attachments: Bool = false, ready: Bool = true,
                    mode: BusyInputMode = .default) -> String? {
            BusySendPolicy.targetRunID(mode: mode, text: text, hasAttachments: attachments,
                                       ready: ready, run: run)
        }
        XCTAssertEqual(target("补充一点"), "running")
        XCTAssertEqual(target("/tmp/report.txt"), "running")
        XCTAssertNil(target(" /retry now"))
        XCTAssertNil(target(" / "))
        XCTAssertNil(target("  "))
        XCTAssertNil(target("补充一点", attachments: true))
        XCTAssertNil(target("补充一点", ready: false))
        XCTAssertNil(target("补充一点", mode: .queue))
        XCTAssertEqual(target("再补充一句"), "running")
        XCTAssertNil(BusySendPolicy.targetRunID(mode: .steer, text: "abc", hasAttachments: false,
                                               ready: true, run: nil))
    }

    func testStaleGenerationOtherSessionAndStopNeverSteer() {
        func allowed(_ entry: RunLedgerEntry) -> Bool {
            BusySendPolicy.redirectTarget(
                target: "running", session: "session", generation: 4, running: true, queueHeld: false,
                pending: [active], run: entry) != nil
        }
        XCTAssertTrue(allowed(run))
        var stale = run
        stale.executionGeneration = 3
        XCTAssertFalse(allowed(stale))
        var next = run
        next.runID = "later"
        XCTAssertFalse(allowed(next))
        var other = run
        other.sessionID = "side"
        XCTAssertFalse(allowed(other))
        var held = run
        held.queueHeld = true
        XCTAssertFalse(allowed(held))
        var stopping = run
        stopping.stopRequested = true
        XCTAssertFalse(allowed(stopping))
    }
}
