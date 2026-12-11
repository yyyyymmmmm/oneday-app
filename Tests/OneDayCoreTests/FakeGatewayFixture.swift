import Foundation
@testable import OneDayCore

/// Minimal fake gateway (phase-4 core fixture): an in-memory
/// stand-in for stock Hermes speaking the four main-chain
/// surfaces the client depends on, so contract drift is caught
/// without a live instance:
///  1. handshake — gateway.ready frame + client.hello result
///  2. canonical submit — submission_id idempotency, admission
///  3. incremental sync — per-session replay windows/events
///  4. plugin context — capability string + unavailable reasons
/// Shapes mirror the parsers in GatewaySyncCore/CanonicalChatCore
/// and the plugin's native/context route; when upstream or the
/// plugin changes a shape, update this fixture in the same PR
/// (parity ledger rule).
final class FakeGateway {
    let epoch = "fake-epoch-1"
    private(set) var admissionsBySubmission: [String: [String: Any]] = [:]
    private(set) var turnCount = 0
    private var eventsBySession: [String: [[String: Any]]] = [:]
    private var nextSeq: [String: Int] = [:]

    // MARK: 1. Handshake

    func readyFrame() -> Data {
        json([
            "method": "event",
            "params": [
                "type": "gateway.ready",
                "payload": [
                    "session_authority": true,
                    "resumed_handshake": true,
                    "change_events": true,
                    "replay_epoch": epoch,
                ],
            ],
        ])
    }

    func helloResult(watermarks: [String: Int]) -> [String: Any] {
        let windows: [[String: Any]] = watermarks.map { sessionID, seq in
            let events = (eventsBySession[sessionID] ?? []).filter {
                (($0["seq"] as? NSNumber)?.intValue ?? 0) > seq
            }
            return [
                "session_id": sessionID,
                "events": events,
                "latest_seq": nextSeq[sessionID] ?? 0,
                "replay_epoch": epoch,
                "truncated": false,
                "snapshot_required": false,
            ]
        }
        return [
            "capabilities_result": [
                "server_requests": ["approval.request", "clarify.request"],
                "canonical_clarify_batch": true,
                "device_bridge": true,
                "client_activity": true,
            ],
            "per_session_replay": windows,
            "open_requests": [],
        ]
    }

    // MARK: 2. Canonical submit (exactly-once by submission_id)

    @discardableResult
    func submit(sessionID: String, submissionID: String, text: String) -> [String: Any] {
        if let existing = admissionsBySubmission[submissionID] {
            return existing
        }
        turnCount += 1
        let admission: [String: Any] = [
            "admission_id": "adm-\(turnCount)",
            "submission_id": submissionID,
            "status": "started",
            "user_row_id": "\(turnCount)",
            "execution_generation": 1,
        ]
        admissionsBySubmission[submissionID] = admission
        appendEvent(sessionID: sessionID, type: "message.start")
        appendEvent(sessionID: sessionID, type: "message.complete")
        return admission
    }

    // MARK: 3. Incremental sync

    @discardableResult
    func appendEvent(sessionID: String, type: String) -> [String: Any] {
        let seq = (nextSeq[sessionID] ?? 0) + 1
        nextSeq[sessionID] = seq
        let event: [String: Any] = [
            "type": type,
            "session_id": sessionID,
            "seq": seq,
            "replay_epoch": epoch,
            "payload": [:],
        ]
        eventsBySession[sessionID, default: []].append(event)
        return event
    }

    func liveFrame(_ event: [String: Any]) -> Data {
        json(["method": "event", "params": event])
    }

    func sessionsChangedFrame(sessionID: String, changeSeq: Int) -> Data {
        json([
            "method": "event",
            "params": [
                "type": "sessions.changed",
                "payload": [
                    "broadcast_id": "fake-broadcast-\(changeSeq)",
                    "changes": [[
                        "profile": "default",
                        "seq": changeSeq,
                        "session_ids": [sessionID],
                        "deleted_ids": [],
                        "full_refresh": false,
                    ]],
                ],
            ],
        ])
    }

    // MARK: 4. Plugin context

    func pluginContext(pushConfigured: Bool = false) -> [String: Any] {
        [
            "plugin": "oneday",
            "pluginVersion": "0.1.0",
            "features": ["feed", "ideas", "memory", "device", "cards"]
                + (pushConfigured ? ["push"] : []),
            "unavailable": pushConfigured
                ? [:]
                : ["push": "relay_not_configured"],
            "storage": "plugin_db",
            "notFoundSemantics": "pluginRequired",
        ]
    }

    private func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }
}
