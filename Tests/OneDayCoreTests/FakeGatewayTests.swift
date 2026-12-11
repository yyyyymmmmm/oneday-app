import XCTest
@testable import OneDayCore

/// Core fake-gateway contract tests: the four main-chain
/// surfaces against FakeGateway shapes, parsed by the real
/// client parsers. Drift in either direction fails here first.
final class FakeGatewayTests: XCTestCase {
    func testHandshakeReadyAndHello() {
        let gw = FakeGateway()
        let ready = GatewayReadyFrame.parse(gw.readyFrame())
        XCTAssertEqual(ready?.sessionAuthority, true)
        XCTAssertEqual(ready?.resumedHandshake, true)
        XCTAssertEqual(ready?.replayEpoch, gw.epoch)

        gw.appendEvent(sessionID: "s1", type: "message.start")
        let hello = GatewayHelloResult.parse(
            result: gw.helloResult(watermarks: ["s1": 0]))
        XCTAssertEqual(hello?.canonicalClarifyBatch, true)
        XCTAssertEqual(hello?.deviceBridge, true)
        XCTAssertEqual(hello?.windows.first?.events.count, 1)
        XCTAssertEqual(hello?.windows.first?.latestSeq, 1)
    }

    func testSubmitExactlyOnceBySubmissionID() {
        let gw = FakeGateway()
        let params = CanonicalWire.params(
            .submit, sessionID: "s1", submissionID: "cm-1", text: "hi")
        XCTAssertNil(params["busy_mode"])
        let first = CanonicalAdmission.parse(
            gw.submit(sessionID: "s1", submissionID: "cm-1", text: "hi"))
        let again = CanonicalAdmission.parse(
            gw.submit(sessionID: "s1", submissionID: "cm-1", text: "hi"))
        XCTAssertEqual(first?.admissionID, again?.admissionID)
        XCTAssertEqual(gw.turnCount, 1)
        XCTAssertEqual(first?.presentation, .bound(userRowID: "1"))
    }

    func testReplayWindowAndSessionsChangedGate() {
        let gw = FakeGateway()
        gw.submit(sessionID: "s1", submissionID: "cm-1", text: "hi")
        let hello = GatewayHelloResult.parse(
            result: gw.helloResult(watermarks: ["s1": 1]))!
        let decision = GatewayReplayEvaluator.evaluate(
            window: hello.windows[0],
            watermark: GatewayWatermark(seq: 1, epoch: gw.epoch))
        guard case .applied(let events, let newWatermark) = decision else {
            return XCTFail("expected applied, got \(decision)")
        }
        XCTAssertEqual(events.map(\.seq), [2])
        XCTAssertEqual(newWatermark, 2)

        var gate = GatewaySessionsChangedGate()
        let frame = GatewaySessionsChanged.parse(
            gw.sessionsChangedFrame(sessionID: "s1", changeSeq: 7))!
        XCTAssertEqual(
            gate.admit(frame),
            .sync(sessionIDs: ["s1"], deletedIDs: [], fullRefresh: false))
        XCTAssertEqual(gate.admit(frame), .duplicate)
    }

    func testPluginContextCapabilityString() {
        let gw = FakeGateway()
        let ctx = gw.pluginContext()
        XCTAssertEqual(ctx["pluginVersion"] as? String, "0.1.0")
        XCTAssertEqual(ctx["notFoundSemantics"] as? String, "pluginRequired")
        XCTAssertEqual(
            (ctx["unavailable"] as? [String: String])?["push"],
            "relay_not_configured")
        XCTAssertFalse(
            (ctx["features"] as? [String] ?? []).contains("push"))
        let configured = gw.pluginContext(pushConfigured: true)
        XCTAssertTrue(
            (configured["features"] as? [String] ?? []).contains("push"))
    }
}
