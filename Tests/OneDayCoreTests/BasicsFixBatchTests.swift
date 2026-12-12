import Foundation
import XCTest
@testable import OneDayCore

/// §237 基础正解批 Core 验收：待发附件跨实例重建、
/// 历史分页计划、上传进度聚合与发送状态恢复口径。
final class BasicsFixBatchTests: XCTestCase {

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "BasicsFixBatchTests-\(UUID().uuidString)",
                isDirectory: true
            )
    }

    func testEditedFilesWinOverPendingWriteAndPruneSnapshot() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = StagedSendAttachmentStore(rootURL: root)
        let id = UUID()
        let old = StagedSendPayload(name: "old.txt", data: Data("old".utf8))
        let new = StagedSendPayload(name: "new.txt", data: Data("new".utf8))
        store.stageDetached(entryID: id, payloads: [old])
        store.stageDetached(entryID: id, payloads: [new], replacing: true)
        XCTAssertEqual(try store.loadPayloads(entryID: id).first?.data, new.data)
        try store.prune(keeping: [], modifiedBefore: .distantPast)
        XCTAssertEqual(try store.loadPayloads(entryID: id).first?.name, new.name)
        store.stageDetached(entryID: id, payloads: [], replacing: true)
        XCTAssertTrue(try store.loadPayloads(entryID: id).isEmpty)
    }

    func testStagedFileWithSameLengthCorruptionIsRejected() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let store = StagedSendAttachmentStore(rootURL: root)
        let record = try store.stage(entryID: id, payloads: [.init(name: "a", data: Data("abc".utf8))])[0]
        let file = root.appendingPathComponent(id.uuidString).appendingPathComponent(record.relativePath)
        try Data("xyz".utf8).write(to: file)
        XCTAssertThrowsError(try store.loadPayloads(entryID: id)) {
            XCTAssertEqual($0 as? StagedSendAttachmentStoreError, .digestMismatch("a"))
        }
    }

    func testStagedAttachmentsSurviveStoreRecreation() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let entryID = UUID()
        let first = StagedSendAttachmentStore(rootURL: root)
        let records = try first.stage(
            entryID: entryID,
            payloads: [
                StagedSendPayload(
                    name: "报告.pdf", data: Data("pdf".utf8)
                ),
                StagedSendPayload(
                    name: "数据.bin", data: Data([0, 1, 2, 3])
                ),
            ]
        )
        XCTAssertEqual(records.map(\.byteCount), [3, 4])

        // 新实例等价于进程重启：只凭条目 id 与磁盘
        // manifest 必须把文件名和字节原样重建。
        let restarted = StagedSendAttachmentStore(rootURL: root)
        let loaded = try restarted.loadPayloads(entryID: entryID)
        XCTAssertEqual(loaded.map(\.name), ["报告.pdf", "数据.bin"])
        XCTAssertEqual(loaded.map(\.data.count), [3, 4])
        XCTAssertEqual(loaded.first?.data, Data("pdf".utf8))
    }

    func testStagedAttachmentsTransferAndRemove() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceID = UUID()
        let destinationID = UUID()
        let store = StagedSendAttachmentStore(rootURL: root)
        try store.stage(
            entryID: sourceID,
            payloads: [
                StagedSendPayload(name: "a.txt", data: Data("a".utf8))
            ]
        )

        try store.transfer(from: sourceID, to: destinationID)
        XCTAssertTrue(
            try store.loadPayloads(entryID: sourceID).isEmpty
        )
        XCTAssertEqual(
            try store.loadPayloads(entryID: destinationID).first?.name,
            "a.txt"
        )

        try store.remove(entryID: destinationID)
        XCTAssertTrue(
            try store.loadPayloads(entryID: destinationID).isEmpty
        )
    }

    func testStagedAttachmentByteMismatchIsNotSilent() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let entryID = UUID()
        let store = StagedSendAttachmentStore(rootURL: root)
        let records = try store.stage(
            entryID: entryID,
            payloads: [
                StagedSendPayload(name: "a.txt", data: Data("abc".utf8))
            ]
        )
        let file = root
            .appendingPathComponent(entryID.uuidString, isDirectory: true)
            .appendingPathComponent(records[0].relativePath)
        try Data("x".utf8).write(to: file)

        XCTAssertThrowsError(
            try store.loadPayloads(entryID: entryID)
        ) { error in
            XCTAssertEqual(
                error as? StagedSendAttachmentStoreError,
                .byteCountMismatch("a.txt")
            )
        }
    }

    func testHistoryPagePlannerAdvancesOnlyOnFullPage() {
        XCTAssertEqual(
            SessionHistoryPagePlanner.nextOffset(
                currentOffset: 0, receivedCount: 100
            ),
            100
        )
        XCTAssertEqual(
            SessionHistoryPagePlanner.nextOffset(
                currentOffset: 100, receivedCount: 100
            ),
            200
        )
        XCTAssertNil(
            SessionHistoryPagePlanner.nextOffset(
                currentOffset: 200, receivedCount: 37
            )
        )
    }

    func testHistoryPagePlannerChronologicalAndDedupes() throws {
        // SessionMessage 只有解码构造，按生产同路从
        // JSON 造（字段口径与服务端回包一致）
        let messages = try JSONDecoder().decode(
            [SessionMessage].self,
            from: Data("""
            [
                {"id": 3, "role": "user", "content": "三"},
                {"id": 1, "role": "user", "content": "一"},
                {"id": 2, "role": "assistant", "content": "二"}
            ]
            """.utf8)
        )
        XCTAssertEqual(
            SessionHistoryPagePlanner.chronological(messages).map(\.id),
            [1, 2, 3]
        )
        XCTAssertEqual(
            SessionHistoryPagePlanner.unseen(
                messages, seenIDs: [2]
            ).map(\.id),
            [3, 1]
        )
    }

    func testUploadProgressAggregatorUsesBytesAndNeverRegresses() {
        var progress = UploadProgressAggregator(
            fileSizes: [100, 300]
        )
        progress.beginFile(size: 100)
        XCTAssertEqual(
            progress.updateCurrentFile(fraction: 0.5),
            0.125, accuracy: 0.000_001
        )
        XCTAssertEqual(
            progress.finishCurrentFile(),
            0.25, accuracy: 0.000_001
        )
        progress.beginFile(size: 300)
        XCTAssertEqual(
            progress.updateCurrentFile(fraction: 0.5),
            0.625, accuracy: 0.000_001
        )
        // 当前文件的后续回调即使报了更小比例，总进
        // 度也不许倒退。
        XCTAssertEqual(
            progress.updateCurrentFile(fraction: 0.25),
            0.625, accuracy: 0.000_001
        )
        XCTAssertEqual(
            progress.finishCurrentFile(),
            1, accuracy: 0.000_001
        )
    }

    func testSendStateRestoresLegacyFields() {
        XCTAssertEqual(
            ChatSendState.restored(
                rawValue: ChatSendState.sending.rawValue,
                sendFailed: false, deliveryState: nil
            ),
            .sending
        )
        XCTAssertEqual(
            ChatSendState.restored(
                rawValue: nil, sendFailed: true, deliveryState: nil
            ),
            .failed
        )
        XCTAssertEqual(
            ChatSendState.restored(
                rawValue: nil, sendFailed: false,
                deliveryState: "pending"
            ),
            .pending
        )
        XCTAssertNil(
            ChatSendState.restored(
                rawValue: nil, sendFailed: false, deliveryState: nil
            )
        )
        XCTAssertTrue(ChatSendState.failed.remainsInQueue)
        XCTAssertFalse(ChatSendState.failed.mayAutoResume)
        XCTAssertTrue(ChatSendState.uploading.mayAutoResume)
    }

    /// 发送中标宽限（2026-12-12 对齐 HQ 两件套）：
    /// 2 秒内不亮、满 2 秒才亮、生成信号恒压过。
    func testSendingLabelGraceAndGenerationSignal() {
        XCTAssertEqual(SendingLabelPolicy.graceSeconds, 2)
        XCTAssertEqual(SendingLabelPolicy.wakeSeconds, 2.05)
        XCTAssertFalse(SendingLabelPolicy.showsSendingLabel(
            elapsed: 0, hasGenerationSignal: false))
        XCTAssertFalse(SendingLabelPolicy.showsSendingLabel(
            elapsed: 1.99, hasGenerationSignal: false))
        XCTAssertTrue(SendingLabelPolicy.showsSendingLabel(
            elapsed: 2, hasGenerationSignal: false))
        XCTAssertTrue(SendingLabelPolicy.showsSendingLabel(
            elapsed: 30, hasGenerationSignal: false))
        XCTAssertFalse(SendingLabelPolicy.showsSendingLabel(
            elapsed: 30, hasGenerationSignal: true))
        XCTAssertFalse(SendingLabelPolicy.showsSendingLabel(
            elapsed: 2, hasGenerationSignal: true))
    }

    /// 共用呈现判定（2026-12-12 362 复查单口
    /// 径）：排队/上传/等待连接各报各的，只有真
    /// 投递超宽限报发送中；受理/生成/宽限内不报
    func testPresentationLabelSingleCaliber() {
        func label(
            _ state: ChatSendState?, _ elapsed: TimeInterval,
            _ generation: Bool = false
        ) -> String? {
            SendingLabelPolicy.presentationLabel(
                state: state, elapsed: elapsed,
                hasGenerationSignal: generation)
        }
        XCTAssertEqual(label(.queued, 3), "排队中")
        XCTAssertEqual(label(.uploading, 3), "上传中")
        XCTAssertEqual(label(.linking, 3), "等待连接")
        XCTAssertEqual(label(.pending, 3), "等待连接")
        XCTAssertEqual(label(.sending, 3), "发送中")
        XCTAssertNil(label(.sending, 1))
        XCTAssertNil(label(.queued, 1))
        XCTAssertNil(label(.accepted, 30))
        XCTAssertNil(label(.delivered, 30))
        XCTAssertNil(label(.failed, 30))
        XCTAssertNil(label(nil, 30))
        XCTAssertNil(label(.sending, 30, true))
        XCTAssertNil(label(.queued, 30, true))
    }

    // MARK: - 历史分页走查（5b 重复页终止）

    func testHistoryPageWalkDuplicatePageStuck() {
        var walk = HistoryPageWalk(pageSize: 3, expectedTotal: 10)
        XCTAssertEqual(
            walk.accept(pageIDs: [1, 2, 3], currentOffset: 0),
            .advance(nextOffset: 3)
        )
        // 服务端忽略 offset：第二页与第一页全同
        XCTAssertEqual(
            walk.accept(pageIDs: [1, 2, 3], currentOffset: 3),
            .stuck
        )
        // 重复页不虚增处理量（不许冒充拉齐）
        XCTAssertEqual(walk.uniqueCount, 3)
    }

    func testHistoryPageWalkDriftOverlapContinuesAndShortPageExhausts() {
        var walk = HistoryPageWalk(pageSize: 3, expectedTotal: 0)
        XCTAssertEqual(
            walk.accept(pageIDs: [4, 5, 6], currentOffset: 0),
            .advance(nextOffset: 3)
        )
        // 窗口漂移部分重叠：有新 id 就继续
        XCTAssertEqual(
            walk.accept(pageIDs: [2, 3, 4], currentOffset: 3),
            .advance(nextOffset: 6)
        )
        XCTAssertEqual(
            walk.accept(pageIDs: [1], currentOffset: 6),
            .exhausted
        )
        XCTAssertEqual(walk.uniqueCount, 6)
    }

    func testHistoryPageWalkEmptyAndShortDuplicate() {
        var walk = HistoryPageWalk(pageSize: 3, expectedTotal: 0)
        XCTAssertEqual(
            walk.accept(pageIDs: [], currentOffset: 0),
            .exhausted
        )
        var dup = HistoryPageWalk(pageSize: 3, expectedTotal: 10)
        _ = dup.accept(pageIDs: [1, 2, 3], currentOffset: 0)
        // 短重复页同样是卡死、不是拉尽
        XCTAssertEqual(
            dup.accept(pageIDs: [2, 3], currentOffset: 3),
            .stuck
        )
    }

    func testHistoryPageWalkBudgetExhausted() {
        // 内核4期处理预算：单轮页数到顶终止，
        // 不冒充拉齐（调用方标 partial 续拉）
        var walk = HistoryPageWalk(
            pageSize: 2, expectedTotal: 0, maxPages: 2)
        XCTAssertEqual(
            walk.accept(pageIDs: [1, 2], currentOffset: 0),
            .advance(nextOffset: 2))
        XCTAssertEqual(
            walk.accept(pageIDs: [3, 4], currentOffset: 2),
            .budgetExhausted)
        XCTAssertEqual(walk.uniqueCount, 4)
    }

    func testHistoryPageWalkExpectedTotalHardCap() {
        var walk = HistoryPageWalk(pageSize: 2, expectedTotal: 4)
        // 服务端每页造新 id：超过总数＋两页余量终止
        XCTAssertEqual(
            walk.accept(pageIDs: [1, 2], currentOffset: 0),
            .advance(nextOffset: 2)
        )
        XCTAssertEqual(
            walk.accept(pageIDs: [3, 4], currentOffset: 2),
            .advance(nextOffset: 4)
        )
        XCTAssertEqual(
            walk.accept(pageIDs: [5, 6], currentOffset: 4),
            .advance(nextOffset: 6)
        )
        XCTAssertEqual(
            walk.accept(pageIDs: [7, 8], currentOffset: 6),
            .advance(nextOffset: 8)
        )
        XCTAssertEqual(
            walk.accept(pageIDs: [9, 10], currentOffset: 8),
            .stuck
        )
    }
}
