import XCTest
import OneDayCore
@testable import OneDayApp

/// 附件暂存三分钉测（2026-12-12 逻辑总图⑤）：
/// 暂存失败只认明确 session_read_only 才换 API
/// 首轮，其余停泊同路——前提是拒绝码原样透出、
/// 未知不冒充拒绝。本测钉 GatewaySyncClient 两
/// 暂存口的三分形态，调用方分流在
/// ChatView+SendAndOutbox 暂存段。
@MainActor
final class AttachmentStageOutcomeTests: XCTestCase {

    private func client(
        fileOutcome: GatewaySyncClient.RPCOutcome
    ) -> GatewaySyncClient {
        let client = GatewaySyncClient()
        client.rpcResponderOverride = { method, _ in
            switch method {
            case "session.resume":
                return .result([
                    "session_id": "s1",
                    "runtime_session_id": "s1",
                ])
            default:
                return fileOutcome
            }
        }
        return client
    }

    func testAttachFileReadOnlyRefusalKeepsCode() async {
        let client = client(fileOutcome: .refused(
            CanonicalRPCRefusal(
                code: "session_read_only", message: "read only")))
        let outcome = await client.attachFile(
            storedSessionID: "s1", path: "/tmp/a.txt")
        guard case .refused(let code) = outcome else {
            return XCTFail("明确拒绝应透出拒绝码，实得 \(outcome)")
        }
        XCTAssertEqual(code, "session_read_only")
    }

    func testAttachFileOtherRefusalIsNotReadOnly() async {
        let client = client(fileOutcome: .refused(
            CanonicalRPCRefusal(
                code: "permission_denied", message: "no")))
        let outcome = await client.attachFile(
            storedSessionID: "s1", path: "/tmp/a.txt")
        guard case .refused(let code) = outcome else {
            return XCTFail("明确拒绝应透出拒绝码，实得 \(outcome)")
        }
        XCTAssertNotEqual(code, "session_read_only")
    }

    func testAttachFileUnknownStaysUnknown() async {
        let client = client(fileOutcome: .unknown)
        let outcome = await client.attachFile(
            storedSessionID: "s1", path: "/tmp/a.txt")
        guard case .unknown = outcome else {
            return XCTFail("传输未知不许冒充拒绝，实得 \(outcome)")
        }
    }

    func testAttachFileStagedReturnsRef() async {
        let client = client(fileOutcome: .result([
            "attached": true, "ref_text": "@file:a.txt",
        ]))
        let outcome = await client.attachFile(
            storedSessionID: "s1", path: "/tmp/a.txt")
        guard case .staged(let ref) = outcome else {
            return XCTFail("暂存成功应回引用，实得 \(outcome)")
        }
        XCTAssertEqual(ref, "@file:a.txt")
    }

    func testAttachImageBytesRefusalKeepsCode() async {
        let client = client(fileOutcome: .refused(
            CanonicalRPCRefusal(
                code: "session_read_only", message: "read only")))
        let outcome = await client.attachImageBytes(
            storedSessionID: "s1", base64: "AAAA")
        guard case .refused(let code) = outcome else {
            return XCTFail("明确拒绝应透出拒绝码，实得 \(outcome)")
        }
        XCTAssertEqual(code, "session_read_only")
    }
}

/// FirstTurnOwed 记账卫生钉测（逻辑总图③）：
/// prune 按 validIDs 整清残账、活账保留。
final class FirstTurnOwedPruneTests: XCTestCase {
    func testPruneDropsDeadEntriesKeepsLive() {
        let live = UUID()
        let dead = UUID()
        FirstTurnOwedStore.mark(live)
        FirstTurnOwedStore.mark(dead)
        defer {
            FirstTurnOwedStore.clear(live)
            FirstTurnOwedStore.clear(dead)
        }
        XCTAssertTrue(FirstTurnOwedStore.owes(live))
        XCTAssertTrue(FirstTurnOwedStore.owes(dead))
        FirstTurnOwedStore.prune(
            validEntryIDs: [live.uuidString])
        XCTAssertTrue(FirstTurnOwedStore.owes(live))
        XCTAssertFalse(FirstTurnOwedStore.owes(dead))
    }
}
