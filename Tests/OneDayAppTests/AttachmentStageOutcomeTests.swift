import XCTest
import OneDayCore
@testable import OneDayApp

/// 保留暂存拒绝码。只读会话不能重投，网络中断时保留待发状态。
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

final class PendingDeliveryMigrationTests: XCTestCase {
    @MainActor
    func testUpgradeDoesNotResendUnverifiedDelivery() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let data = try JSONEncoder().encode(TurnState(phase: .queued))
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["firstTurnOwed"] = true
        defaults.set(try JSONSerialization.data(withJSONObject: [id.uuidString: old]), forKey: "turnState.records")
        let store = TurnStateStore(defaults: defaults)
        XCTAssertEqual(store.state(for: id)?.phase, .queued)
        XCTAssertTrue(BusyModeStore.hasUnverifiedPreviousDelivery(id, defaults: defaults))
        BusyModeStore.clearEntryMode(id, defaults: defaults)
        _ = TurnStateStore(defaults: defaults)
        XCTAssertFalse(BusyModeStore.hasUnverifiedPreviousDelivery(id, defaults: defaults))
    }
}
