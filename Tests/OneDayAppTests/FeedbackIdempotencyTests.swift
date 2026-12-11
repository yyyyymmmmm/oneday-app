import XCTest
@testable import OneDayApp

/// 反馈提交幂等行为钉（2026-12-02，用户亲点；审计
/// oneday-receipt-reconcile-audit-20261202.md 第 5 条）：
/// 病象是提交 18s 超时即报「网络连接失败」、载荷无
/// 客户端提交 id——超时其实已达时重试必成第二张工
/// 单，且留底只在成功时写、那张单事后永远查不到。
/// 本组钉住：①判定表——超时（结果未知）后按提交
/// id 查得已收必须转正、查不到落未确认而不是报死、
/// 明确拒绝才删留底走兜底；②同 id 重发不双单的
/// App 侧证据——载荷恒带同一 client_submission_id、
/// 留底条目身份（id＝提交 id）跨确认稳定、upsert
/// 按 id 替换不产生第二条；③旧留底解码兜底
/// confirmed、无提交 id 不可重发
final class FeedbackIdempotencyTests: XCTestCase {

    private let cid = "123e4567-e89b-12d3-a456-426614174000"

    private func pendingEntry(
        submissionState: FeedbackSubmissionState = .pending
    ) -> FeedbackHistoryEntry {
        FeedbackHistoryEntry(
            ticketID: "OD-ABC123",
            category: .bug,
            excerpt: "测试摘要",
            includedDiagnostics: true,
            screenshotCount: 1,
            submittedAt: Date(timeIntervalSince1970: 800_000_000),
            id: cid,
            clientSubmissionID: cid,
            submissionState: submissionState,
            resendMessage: "测试正文全文",
            resendContact: nil
        )
    }

    // MARK: - 判定表

    func testRespondedWithTicketConfirmsDirectly() {
        let decision = FeedbackDeliveryReconcile.decide(
            attempt: .responded(ticketID: "OD-20261202-AAAA"),
            lookup: .failed
        )
        XCTAssertEqual(decision, .confirmed(ticketID: "OD-20261202-AAAA"))
    }

    func testTimeoutButServerReceivedConfirmsViaLookup() {
        // 核心钉：提交超时（结果未知），按客户端提交
        // id 查得服务端已收 → 转正，不许报失败
        let decision = FeedbackDeliveryReconcile.decide(
            attempt: .unknown,
            lookup: .found(ticketID: "OD-20261202-BBBB")
        )
        XCTAssertEqual(decision, .confirmed(ticketID: "OD-20261202-BBBB"))
    }

    func testRespondedWithoutTicketUsesLookup() {
        XCTAssertEqual(
            FeedbackDeliveryReconcile.decide(
                attempt: .responded(ticketID: nil),
                lookup: .found(ticketID: "OD-20261202-CCCC")
            ),
            .confirmed(ticketID: "OD-20261202-CCCC")
        )
        XCTAssertEqual(
            FeedbackDeliveryReconcile.decide(
                attempt: .responded(ticketID: nil),
                lookup: .notFound
            ),
            .unconfirmed
        )
    }

    func testUnknownWithoutLookupHitStaysUnconfirmed() {
        // 查无此单与查询失败都落未确认（保留同 id 重
        // 发），不许落 removeAndFallback 报死
        XCTAssertEqual(
            FeedbackDeliveryReconcile.decide(attempt: .unknown, lookup: .notFound),
            .unconfirmed
        )
        XCTAssertEqual(
            FeedbackDeliveryReconcile.decide(attempt: .unknown, lookup: .failed),
            .unconfirmed
        )
    }

    func testRejectedRemovesAndFallsBack() {
        XCTAssertEqual(
            FeedbackDeliveryReconcile.decide(
                attempt: .rejected(reason: "提交未成功（Message is required）"),
                lookup: .found(ticketID: "OD-20261202-DDDD")
            ),
            .removeAndFallback(reason: "提交未成功（Message is required）")
        )
    }

    // MARK: - 同 id 重发不双单（App 侧证据）

    func testPayloadCarriesClientSubmissionIDKey() throws {
        let payload = FeedbackSubmissionPayload(
            category: .bug,
            message: "正文",
            contact: nil,
            diagnostics: nil,
            screenshots: [],
            clientSubmissionID: cid,
            submittedAt: "2026-12-02T00:00:00Z"
        )
        let json = String(
            data: try JSONEncoder().encode(payload), encoding: .utf8
        )!
        // Worker 契约键名逐字：client_submission_id
        XCTAssertTrue(json.contains("\"client_submission_id\":\"\(cid)\""))
    }

    func testPayloadWithoutClientIDOmitsKey() throws {
        let payload = FeedbackSubmissionPayload(
            category: .bug,
            message: "正文",
            contact: nil,
            diagnostics: nil,
            screenshots: [],
            submittedAt: "2026-12-02T00:00:00Z"
        )
        let json = String(
            data: try JSONEncoder().encode(payload), encoding: .utf8
        )!
        XCTAssertFalse(json.contains("client_submission_id"))
    }

    func testEntryIdentityStableAcrossConfirmation() {
        // 条目 id＝客户端提交 id：确认换真工单号后 id
        // 不变，upsert 才能按 id 找到同一条替换
        var confirmed = pendingEntry()
        confirmed.ticketID = "OD-20261202-EEEE"
        confirmed.submissionState = .confirmed
        XCTAssertEqual(confirmed.id, cid)
        XCTAssertEqual(confirmed.clientSubmissionID, cid)
        XCTAssertEqual(confirmed.ticketID, "OD-20261202-EEEE")
    }

    func testHistoryStoreUpsertReplacesByID() {
        // 与 FeedbackHistoryStore 同键同口径地备份/还原，
        // 不污染用户真实留底
        let key = "oneday.feedback.history.v1"
        let backup = UserDefaults.standard.data(forKey: key)
        defer {
            if let backup {
                UserDefaults.standard.set(backup, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        FeedbackHistoryStore.save([])
        FeedbackHistoryStore.upsert(pendingEntry())
        var confirmed = pendingEntry()
        confirmed.ticketID = "OD-20261202-FFFF"
        confirmed.submissionState = .confirmed
        FeedbackHistoryStore.upsert(confirmed)
        let loaded = FeedbackHistoryStore.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.ticketID, "OD-20261202-FFFF")
        XCTAssertEqual(loaded.first?.submissionState, .confirmed)
        FeedbackHistoryStore.remove(id: cid)
        XCTAssertTrue(FeedbackHistoryStore.load().isEmpty)
    }

    func testCanResendOnlyForUnconfirmedWithPayload() {
        XCTAssertTrue(pendingEntry(submissionState: .unconfirmed).canResend)
        XCTAssertFalse(pendingEntry(submissionState: .pending).canResend)
        XCTAssertFalse(pendingEntry(submissionState: .confirmed).canResend)
    }

    // MARK: - 送达对账（纯函数）

    func testResolveDeliveriesConfirmsPendingEntry() {
        let resolution = FeedbackDeliveryResolution(
            ticketID: "OD-20261202-GGGG", status: .received
        )
        let (entries, fetched) = FeedbackStatusSync.resolveDeliveries(
            entries: [pendingEntry(submissionState: .unconfirmed)],
            resolutions: [cid: resolution]
        )
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].ticketID, "OD-20261202-GGGG")
        XCTAssertEqual(entries[0].submissionState, .confirmed)
        XCTAssertEqual(entries[0].id, cid)
        XCTAssertEqual(fetched, ["OD-20261202-GGGG": .received])
    }

    func testResolveDeliveriesLeavesOthersUntouched() {
        let confirmedEntry = FeedbackHistoryEntry(
            ticketID: "OD-20261201-OLD1",
            category: .other,
            excerpt: "旧单",
            includedDiagnostics: false,
            screenshotCount: 0,
            submittedAt: Date(timeIntervalSince1970: 800_000_000)
        )
        let (entries, fetched) = FeedbackStatusSync.resolveDeliveries(
            entries: [pendingEntry(submissionState: .unconfirmed), confirmedEntry],
            resolutions: [:]
        )
        XCTAssertEqual(entries[0].submissionState, .unconfirmed)
        XCTAssertEqual(entries[1], confirmedEntry)
        XCTAssertTrue(fetched.isEmpty)
    }

    func testRefreshListsSplitByDeliveryState() {
        let entries = [
            pendingEntry(submissionState: .unconfirmed),
            FeedbackHistoryEntry(
                ticketID: "OD-20261201-OLD2",
                category: .other,
                excerpt: "已确认单",
                includedDiagnostics: false,
                screenshotCount: 0,
                submittedAt: Date(timeIntervalSince1970: 800_000_000)
            ),
        ]
        // 未确认条目的占位工单号不许进状态刷新名单
        XCTAssertEqual(
            FeedbackStatusSync.refreshableIDs(from: entries),
            ["OD-20261201-OLD2"]
        )
        XCTAssertEqual(
            FeedbackStatusSync.unconfirmedClientIDs(from: entries),
            [cid]
        )
    }

    // MARK: - 留底兼容

    func testLegacyEntryDecodesAsConfirmedWithoutClientID() throws {
        let legacy = """
        [{"id":"OD-OLD","ticketID":"OD-OLD","category":"bug",\
        "excerpt":"旧版留底","includedDiagnostics":true,\
        "screenshotCount":1,"submittedAt":800000000,\
        "lastStatus":"received","hasUnseenStatusChange":false}]
        """
        let decoded = try JSONDecoder().decode(
            [FeedbackHistoryEntry].self, from: Data(legacy.utf8)
        )
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0].submissionState, .confirmed)
        XCTAssertNil(decoded[0].clientSubmissionID)
        XCTAssertFalse(decoded[0].canResend)
    }

    func testDeliveryStateContractRawValues() {
        XCTAssertEqual(FeedbackSubmissionState.pending.rawValue, "pending")
        XCTAssertEqual(FeedbackSubmissionState.confirmed.rawValue, "confirmed")
        XCTAssertEqual(FeedbackSubmissionState.unconfirmed.rawValue, "unconfirmed")
        XCTAssertEqual(FeedbackSubmissionState.unconfirmed.displayName, "未确认送达")
    }

    // MARK: - 接线结构钉

    func testSubmitWiresIdempotency() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let service = try String(
            contentsOf: root.appendingPathComponent(
                "Sources/OneDayApp/FeedbackService.swift"
            ),
            encoding: .utf8
        )
        // 先留底后发送：upsert(pendingEntry) 必须在 deliver 之前
        let upsertRange = service.range(of: "FeedbackHistoryStore.upsert(pendingEntry)")
        let deliverRange = service.range(of: "await deliver(")
        XCTAssertNotNil(upsertRange)
        XCTAssertNotNil(deliverRange)
        if let upsertRange, let deliverRange {
            XCTAssertTrue(upsertRange.lowerBound < deliverRange.lowerBound)
        }
        // 重发复用同一提交 id
        XCTAssertTrue(service.contains("clientSubmissionID: clientSubmissionID"))
        let status = try String(
            contentsOf: root.appendingPathComponent(
                "Sources/OneDayApp/FeedbackStatusService.swift"
            ),
            encoding: .utf8
        )
        XCTAssertTrue(status.contains("URLQueryItem(name: \"client_id\""))
        XCTAssertTrue(status.contains("FeedbackDeliveryReconcile"))
    }
}
