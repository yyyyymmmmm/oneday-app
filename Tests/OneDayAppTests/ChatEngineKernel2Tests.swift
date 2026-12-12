import XCTest
@testable import OneDayApp
import OneDayCore

/// 内核2期钉测：引擎单驱槽、忙碌单源、旧泵/认领集零残留
@MainActor
final class ChatEngineKernel2Tests: XCTestCase {
    func testDriveSlotSerialisesSameTurn() {
        let engine = ChatEngine()
        XCTAssertTrue(engine.beginDrive(entryID: "a"))
        XCTAssertFalse(engine.beginDrive(entryID: "a"))
        XCTAssertTrue(engine.beginDrive(entryID: "b"))
        engine.endDrive(entryID: "a")
        XCTAssertTrue(engine.beginDrive(entryID: "a"))
    }

    func testBusySingleSourceIsLedgerInFlight() {
        let threadID = UUID()
        XCTAssertFalse(ChatEngine.isBusy(threadID: threadID, ledger: []))
        let entry = RunLedgerEntry(
            threadID: threadID.uuidString,
            sessionID: "s1", runID: "r1",
            idempotencyKey: "k1",
            userEntryID: UUID().uuidString,
            submittedAt: Date())
        XCTAssertTrue(ChatEngine.isBusy(
            threadID: threadID, ledger: [entry]))
        XCTAssertFalse(ChatEngine.isBusy(
            threadID: UUID(), ledger: [entry]))
    }

    func testResetClearsEngineState() {
        let engine = ChatEngine()
        _ = engine.beginDrive(entryID: "a")
        engine.isDrivingRun = true
        engine.activeRunThreadID = UUID()
        engine.reset()
        XCTAssertTrue(engine.beginDrive(entryID: "a"))
        XCTAssertFalse(engine.isDrivingRun)
        XCTAssertNil(engine.activeRunThreadID)
    }
}
