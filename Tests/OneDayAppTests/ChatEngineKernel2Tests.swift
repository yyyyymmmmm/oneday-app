import XCTest
@testable import OneDayApp
import OneDayCore

/// 内核2期钉测：引擎单驱槽、忙碌单源、旧泵/认领集零残留
@MainActor
final class ChatEngineKernel2Tests: XCTestCase {
    func testHistoricalCredentialReceiptsAreNeverResentOrSeeded() {
        let chat = ChatView()
        let receipt = ChatEntry(role: "user", content: "旧版自动回执")
        receipt.vaultReceiptService = "legacy"
        let visible = ChatEntry(role: "user", content: "用户原话")
        for state in ChatSendState.allCases {
            receipt.sendStateRaw = state.rawValue
            XCTAssertFalse(chat.isOutboxEntry(receipt))
            XCTAssertFalse(chat.canManuallyRetryOutboxEntry(receipt))
            XCTAssertEqual(ChatView.seedEntries(sorted: [receipt, visible]).map(\.content), ["用户原话"])
        }
        let context = chat.outgoingContext(
            history: [receipt, visible], text: "继续", quote: nil, sourceQuote: nil)
        XCTAssertEqual(context.map(\.content), ["用户原话", "继续"])
        XCTAssertEqual(receipt.vaultReceiptService, "legacy")
        XCTAssertEqual(receipt.content, "旧版自动回执")
        visible.sendStateRaw = ChatSendState.pending.rawValue
        XCTAssertTrue(chat.isOutboxEntry(visible))
    }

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

    func testWaitingBeforeFirstEventOnlyTracksThisSessionsAdmittedHead() {
        let id = UUID()
        var entry = RunLedgerEntry(threadID: id.uuidString, sessionID: "s", runID: "a", idempotencyKey: "k",
                                   userEntryID: UUID().uuidString, submittedAt: Date())
        XCTAssertEqual(ChatEngine.awaitingResponse(threadID: id, entries: [entry])?.runID, "a")
        XCTAssertNil(ChatEngine.awaitingResponse(threadID: UUID(), entries: [entry]))
        entry.stopRequested = true
        XCTAssertNil(ChatEngine.awaitingResponse(threadID: id, entries: [entry]))
        entry.stopRequested = false
        entry.queueHeld = true
        XCTAssertNil(ChatEngine.awaitingResponse(threadID: id, entries: [entry]))
        entry.queueHeld = false
        entry.runID = nil
        XCTAssertNil(ChatEngine.awaitingResponse(threadID: id, entries: [entry]))
    }

    func testSceneActivationIsNotCapturedByHost() {
        let engine = ChatEngine()
        for active in [false, true, false, true] {
            engine.setSceneActive(active)
            XCTAssertEqual(engine.sceneIsActive, active)
        }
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

extension ChatEngineKernel2Tests {
    func testLateAuthorityFramesCannotReachNextConversation() {
        let engine = ChatEngine(), a = UUID(), b = UUID()
        engine.activeRunThreadID = a
        engine.activeRunUserEntryID = "one"
        let first = engine.foregroundStore
        first.appendTextDelta("A", now: 0)
        engine.focusThread(b)
        XCTAssertFalse(engine.ownsPresentation(threadID: b))
        XCTAssertFalse(engine.ownsPresentation(threadID: nil))
        XCTAssertTrue(engine.foregroundStore.mergedFullText.isEmpty)
        engine.activeRunThreadID = b
        engine.activeRunUserEntryID = "two"
        engine.foregroundStore.appendTextDelta("B", now: 1)
        first.appendTextDelta(" delayed", now: 2)
        XCTAssertTrue(engine.ownsPresentation(threadID: b, entryID: "two"))
        XCTAssertFalse(engine.ownsPresentation(threadID: b, entryID: "one"))
        XCTAssertEqual(engine.foregroundStore.mergedFullText, "B")
        engine.focusThread(a)
        XCTAssertTrue(engine.foregroundStore.mergedFullText.isEmpty)
        XCTAssertFalse(engine.foregroundStore === first)
    }

    func testPickedMovieRejectsOversizedFileBeforeLoadingIt() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([1, 2, 3]).write(to: url)
        XCTAssertEqual(try ChatPickedMovie.read(from: url).data, Data([1, 2, 3]))
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(FileIntake.maxFileBytes) + 1)
        try file.close()
        XCTAssertNil(try ChatPickedMovie.read(from: url).data)
    }

    func testNewFilesAlongsideAnExistingRemoteReceipt() {
        let entry = ChatEntry(role: "user", content: "review")
        entry.setPendingFiles(1, retaining: ["old.txt"])
        XCTAssertEqual(entry.pendingFileCount, 1)
        XCTAssertEqual(entry.remoteFilePaths, ["old.txt"])
        entry.setPendingFiles(0, retaining: ["old.txt", "new.txt"])
        XCTAssertEqual(entry.remoteFilePaths, ["old.txt", "new.txt"])
        XCTAssertEqual(entry.pendingFileCount, 0)
    }

    func testSeedOnlyIncludesConfirmedHistoryPriorToTarget() {
        let rows = ["prior", "upload", "target", "later"].map { ChatEntry(role: "user", content: $0) }
        rows[1].sendStateRaw = ChatSendState.uploading.rawValue
        let seed = ChatView.seedEntries(sorted: rows, excluding: rows[2].id)
        XCTAssertEqual(seed.map(\.content), ["prior"])
    }

    func testReleaseOnlyClearsTheCorrectDrive() {
        let engine = ChatEngine()
        XCTAssertTrue(engine.beginDrive(entryID: "old"))
        XCTAssertTrue(engine.beginDrive(entryID: "new"))
        engine.endDrive(entryID: "old")
        XCTAssertTrue(engine.isDriving(entryID: "new"))
    }

    func testStopIsScopedToSelectedConversation() {
        let engine = ChatEngine(), a = UUID(), b = UUID()
        engine.stopOrders[a, default: StopOrderMachine()].beginStop()
        XCTAssertTrue(engine.stopOrders[a]!.isVoided(sendEpoch: 0))
        XCTAssertFalse(engine.stopOrders[b, default: StopOrderMachine()].isVoided(sendEpoch: 0))
    }
}
