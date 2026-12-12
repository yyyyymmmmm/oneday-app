import Foundation

/// Canonical authority chat core (phase 2 items 4-8, 10-11).
/// One dialect only: prompt.submit is always queue intent; steer/redirect/
/// interrupt/cancel are separate verbs fenced by execution_generation.
/// clientMessageID is the submission_id, so resend after kill/reconnect
/// returns the same admission (exactly-once), never text reconciliation.
public enum CanonicalVerb: String, Sendable {
    case submit = "prompt.submit"
    case receipt = "prompt.receipt"
    case resolveUnknown = "prompt.resolve_unknown"
    case cancel = "prompt.cancel"
    case resumeQueue = "prompt.resume_queue"
    case replaceQueued = "prompt.replace_queued"
    case steerQueued = "prompt.steer_queued"
    case steer = "session.steer"
    case redirect = "session.redirect"
    case interrupt = "session.interrupt"
    case imageAttachBytes = "image.attach_bytes"
    case fileAttach = "file.attach"
}

public struct CanonicalAttachment: Equatable, Sendable {
    public var path: String
    public var mime: String?
    public init(path: String, mime: String? = nil) { self.path = path; self.mime = mime }
    public var wire: [String: Any] {
        // CanonicalAttachment.mime is required upstream.
        ["path": path, "mime": mime ?? "application/octet-stream"]
    }
}

public enum CanonicalWire {
    public static func params(
        _ verb: CanonicalVerb, sessionID: String,
        submissionID: String? = nil, admissionID: String? = nil,
        text: String? = nil, generation: Int? = nil,
        holdQueue: Bool? = nil,
        attachments: [CanonicalAttachment] = [],
        queued: Bool? = nil, apiText: String? = nil,
        model: String? = nil, provider: String? = nil
    ) -> [String: Any] {
        var p: [String: Any] = ["session_id": sessionID]
        if let submissionID { p["submission_id"] = submissionID }
        if let admissionID { p["admission_id"] = admissionID }
        if let text { p["text"] = text }
        if let generation { p["execution_generation"] = generation }
        if let holdQueue { p["hold_queue"] = holdQueue }
        if let queued { p["queued"] = queued }
        if let apiText, !apiText.isEmpty { p["api_text"] = apiText }
        if let model, !model.isEmpty {
            var override: [String: Any] = ["model": model]
            if let provider, !provider.isEmpty {
                override["provider"] = provider
            }
            p["model_override"] = override
        }
        // Real-server evidence (NAS v1.0.0, 2026-12-12): an explicit
        // empty attachments array is rejected 4001 invalid_params,
        // while omitting the key and a non-empty array both succeed.
        // Attachments are only staged at send time in this client, so
        // omitting the empty case cannot pick up a deleted paste.
        if verb == .submit, !attachments.isEmpty {
            p["attachments"] = attachments.map(\.wire)
        }
        return p
    }

    /// Busy verbs are chosen by the user, never encoded on submit.
    /// Default busy mode is steer (interrupt is too heavy as a default).
    public static let defaultBusyMode: BusyInputMode = .steer
    public static func verb(forBusy mode: BusyInputMode) -> CanonicalVerb {
        switch mode {
        case .queue: return .submit
        case .steer: return .steer
        case .interrupt: return .interrupt
        }
    }
}

public enum AdmissionStatus: String, Equatable, Sendable {
    case queued, started, unknown, terminal, cancelled, steered
    public var isTerminal: Bool { self == .terminal || self == .cancelled }
}

public struct CanonicalAdmission: Equatable, Sendable {
    public var admissionID: String?
    public var submissionID: String?
    public var status: AdmissionStatus
    public var userRowID: String?
    public var generation: Int?
    public var queueHeld: Bool
    public var outcome: String?
    public var sequence: Int?
    public var resultText: String?
    public var errorText: String?
    public var resultFailed: Bool
    public var resultInterrupted: Bool

    public func terminalKind(stopRequested: Bool = false) -> RunStatusKind? {
        guard status.isTerminal else { return nil }
        if status == .cancelled || outcome == "cancelled" || stopRequested {
            return .cancelled
        }
        if resultInterrupted || outcome == "interrupted" { return .interrupted }
        if resultFailed || outcome == "failed" || outcome == "error" {
            return .failed
        }
        return .completed
    }

    public func terminalHint(stopRequested: Bool = false)
        -> CanonicalTerminalHint? {
        guard let kind = terminalKind(stopRequested: stopRequested)
        else { return nil }
        return CanonicalTerminalHint(
            status: kind, output: resultText, error: errorText)
    }

    /// Three-way acceptance presentation (bighelp shape, our ledger):
    /// accepted without turn identity / bound to user row / unknown.
    public enum Presentation: Equatable, Sendable {
        case acceptedUnbound, bound(userRowID: String), unknownUnconfirmed
    }
    public var presentation: Presentation {
        if status == .unknown { return .unknownUnconfirmed }
        if let userRowID { return .bound(userRowID: userRowID) }
        return .acceptedUnbound
    }

    public static func parse(_ dict: [String: Any]) -> CanonicalAdmission? {
        let raw = (dict["status"] as? String)
            ?? (dict["admission_status"] as? String) ?? "queued"
        let status: AdmissionStatus
        switch raw.lowercased() {
        case "queued", "pending": status = .queued
        case "started", "running", "streaming": status = .started
        case "cancelled", "canceled": status = .cancelled
        case "steered": status = .steered
        case "terminal", "completed", "complete",
             "failed", "error", "interrupted":
            status = .terminal
        default:
            // 未知状态词不许冒充终局（旧口径 default
            // terminal：服务端新增状态即被误判落定、
            // 半截当成品）。落 unknown 交对账续查，
            // 真终局必有 terminal/cancelled 明示
            status = .unknown
        }
        let result = dict["result"] as? [String: Any]
        let outcome = dict["outcome"] as? String
        let resolvedStatus: AdmissionStatus =
            outcome == "cancelled" && status == .terminal
                ? .cancelled : status
        return CanonicalAdmission(
            admissionID: dict["admission_id"] as? String,
            submissionID: dict["submission_id"] as? String,
            status: resolvedStatus,
            userRowID: (dict["user_row_id"] as? String)
                ?? (dict["user_row_id"] as? NSNumber).map { "\($0)" },
            generation: (dict["execution_generation"] as? NSNumber)?.intValue
                ?? (dict["generation"] as? NSNumber)?.intValue,
            queueHeld: dict["queue_held"] as? Bool ?? false,
            outcome: outcome,
            sequence: (dict["sequence"] as? NSNumber)?.intValue,
            resultText: result?["final_response"] as? String
                ?? dict["output"] as? String,
            errorText: result?["error"] as? String
                ?? dict["error"] as? String,
            resultFailed: result?["failed"] as? Bool ?? false,
            resultInterrupted: result?["interrupted"] as? Bool ?? false)
    }
}

/// Terminal facts shared by foreground/background settlement.
/// Transcript remains the finished product; this only carries the
/// canonical receipt/event outcome and its saved result as fallback.
public struct CanonicalTerminalHint: Equatable, Sendable {
    public var status: RunStatusKind
    public var output: String?
    public var error: String?
    public init(status: RunStatusKind, output: String?, error: String?) {
        self.status = status
        self.output = output
        self.error = error
    }
}

/// Canonical rejection mapping. Only an explicit admission-layer rejection
/// proves "not accepted"; anything else is unknown-unconfirmed and must be
/// reconciled by same-key resend / prompt.receipt, never by text matching.
public enum CanonicalFailure {
    public static let provenNotAcceptedCodes: Set<String> = [
        "admission_conflict", "queue_full", "stale_generation",
        "session_busy", "invalid_submission", "attachment_rejected",
        "session_read_only", "not_found", "permission_denied",
        "invalid_params",
    ]
    public static func kind(code: String?) -> SendFailureKind {
        switch code {
        case "queue_full": return .queueFull
        case "admission_conflict", "stale_generation": return .sendConflict
        case "rate_limited": return .rateLimited
        case "unauthorized", "auth_rejected": return .authRejected
        case "billing_rejected": return .billingRejected
        case "model_rejected": return .modelRejected
        case "gateway_draining": return .gatewayDraining
        case "session_read_only": return .sessionReadOnly
        case .some: return .businessRejected
        case .none: return .unknown
        }
    }
    public static func provesNotAccepted(code: String?) -> Bool {
        guard let code else { return false }
        return provenNotAcceptedCodes.contains(code)
    }
}

/// Stop closure (HQ shape + canonical verbs): epoch invalidates in-flight
/// sends, queue parks until Resume, late frames are dropped, partial may
/// only extend what is already shown, a failed stop never drops a reply.
public struct CanonicalStopController: Equatable, Sendable {
    public private(set) var epoch = 0
    public private(set) var queueParked = false
    public private(set) var shownPartial = ""
    public init() {}
    public mutating func beginStop(shown: String) {
        epoch += 1; queueParked = true; shownPartial = shown
    }
    public func admits(epoch e: Int) -> Bool { e == epoch && !queueParked }
    public mutating func resume() { queueParked = false }
    /// Extend-only partial: returns the text to show, never a shrink.
    public mutating func extendPartial(_ candidate: String) -> String {
        if candidate.hasPrefix(shownPartial) { shownPartial = candidate }
        return shownPartial
    }
    public func isLateFrame(epoch e: Int) -> Bool { e < epoch }
}

/// Pending admissions join the queue card (no half-built surface):
/// queued entries are editable / withdrawable / send-now.
public struct CanonicalQueueEntry: Equatable, Sendable, Identifiable {
    public var id: String  // submission_id
    public var text: String
    public var admissionID: String?
    public var status: AdmissionStatus
    public init(id: String, text: String, admissionID: String? = nil,
                status: AdmissionStatus = .queued) {
        self.id = id; self.text = text
        self.admissionID = admissionID; self.status = status
    }
}
public enum CanonicalQueue {
    public static func withdraw(_ entries: [CanonicalQueueEntry], id: String)
        -> [CanonicalQueueEntry] { entries.filter { $0.id != id } }
    public static func edit(_ entries: [CanonicalQueueEntry], id: String, text: String)
        -> [CanonicalQueueEntry] {
        entries.map { var e = $0; if e.id == id { e.text = text }; return e }
    }
    /// Send Now = move to front; server FIFO does the rest after interrupt.
    public static func sendNow(_ entries: [CanonicalQueueEntry], id: String)
        -> [CanonicalQueueEntry] {
        guard let hit = entries.first(where: { $0.id == id }) else { return entries }
        return [hit] + entries.filter { $0.id != id }
    }
}

/// Single RowBuilder over canonical segments (live == history by construction).
public enum CanonicalRowBuilder {
    public static func rows(for turn: SegmentTurn) -> [SegmentRow] {
        SegmentProjection.rows(for: turn)
    }
    public static func rows(live: SegmentReducer) -> [SegmentRow] {
        SegmentProjection.rows(for: live)
    }
    public static func rows(history: [SegmentHistoryRow], turnID: String) -> [SegmentRow] {
        SegmentProjection.rows(for: SegmentReducer(history: history, turnID: turnID))
    }
    /// Whole-turn fold header: reasoning+tools collapse, non-interim text
    /// stays outside in order; header is human summary + real duration.
    public static func workedHeader(segments: [Segment]) -> String? {
        let activity = segments.filter(\.isVisibleActivity)
        guard !activity.isEmpty else { return nil }
        let tools = activity.filter { $0.kind == .tool }.count
        let start = activity.map(\.startedAt).min() ?? 0
        let end = activity.compactMap(\.endedAt).max() ?? start
        let secs = max(0, Int((end - start).rounded()))
        return tools > 0 ? "工作了 \(secs) 秒 · \(tools) 步" : "思考了 \(secs) 秒"
    }
}

/// Streaming feel: adaptive apply interval + layout throttle + windowing.
public enum CanonicalStreamPolicy {
    public static func applyIntervalMs(pendingChars: Int, thermalThrottled: Bool = false) -> Int {
        if thermalThrottled { return pendingChars > 2000 ? 200 : 140 }
        if pendingChars > 4000 { return 150 }
        if pendingChars > 800 { return 90 }
        return 50
    }
    /// Layout throttle: keep only latest, wait 50ms after layout,
    /// freeze the batch while dragging/decelerating (drag wins).
    public static func shouldApplyLayout(dragging: Bool, decelerating: Bool,
                                         msSinceLayout: Int) -> Bool {
        !dragging && !decelerating && msSinceLayout >= 50
    }
    public static let tailWindow = 160
    public static func window<T>(_ items: [T]) -> (tail: [T], hiddenOlder: Int) {
        guard items.count > tailWindow else { return (items, 0) }
        return (Array(items.suffix(tailWindow)), items.count - tailWindow)
    }
    /// Precise change set: only touched row ids rebuild.
    public static func changedIDs(old: [String: String], new: [String: String]) -> Set<String> {
        var out = Set<String>()
        for (k, v) in new where old[k] != v { out.insert(k) }
        for k in old.keys where new[k] == nil { out.insert(k) }
        return out
    }
    /// Anchor/follow: stop following when the reader scrolls up / reads top.
    public static func shouldFollow(distanceFromBottom: Double,
                                    userScrolledUp: Bool) -> Bool {
        !userScrolledUp && distanceFromBottom <= 48
    }
}


/// One canonical live frame, parsed once for both the segment fold
/// (SegmentReducer) and the existing live presentation store.
/// Wire shape (upstream contracts/events.py + phase-0 capture):
/// {method:"event", params:{type, session_id, seq, payload,
/// admission_id?, execution_generation?, replay_epoch?}}
public struct CanonicalLiveEvent: Sendable {
    public var type: String
    public var sessionID: String
    public var seq: Int?
    public var admissionID: String?
    public var generation: Int?
    public var segment: SegmentEvent?
    public var envelope: RunEventEnvelope?
    public var completeText: String?
    public var completeStatus: String?
    public var running: Bool?
    public var userRowID: String?
    public var isTerminal: Bool {
        type == "message.complete"
            || (type == "session.info" && running == false)
            || type == "error"
    }
}

public enum CanonicalEventParser {
    public static func parse(_ root: [String: Any]) -> CanonicalLiveEvent? {
        guard root["method"] as? String == "event",
              let params = root["params"] as? [String: Any],
              let type = params["type"] as? String,
              let sessionID = params["session_id"] as? String
        else { return nil }
        let payload = params["payload"] as? [String: Any] ?? [:]
        func str(_ key: String) -> String? { payload[key] as? String }
        var event = CanonicalLiveEvent(
            type: type, sessionID: sessionID,
            seq: (params["seq"] as? NSNumber)?.intValue,
            admissionID: params["admission_id"] as? String
                ?? payload["admission_id"] as? String,
            generation: (params["execution_generation"] as? NSNumber)?.intValue,
            segment: nil, envelope: nil,
            completeText: nil, completeStatus: nil,
            running: nil, userRowID: nil)
        func envelope(_ e: RunStreamEvent) {
            event.envelope = RunEventEnvelope(seq: event.seq, event: e)
        }
        switch type {
        case "message.start":
            event.segment = .messageStart(turnID: str("turn_id"))
        case "message.delta":
            if str("display_kind") == "hidden"
                || str("phase") == "analysis" {
                // Hidden analysis never becomes visible text.
                envelope(.other(name: type))
            } else if let text = str("text") {
                event.segment = .messageDelta(text)
                envelope(.contentDelta(text))
                event.envelope?.deltaOffset =
                    (payload["offset"] as? NSNumber)?.intValue
                event.envelope?.deltaSegment =
                    (payload["segment"] as? NSNumber)?.intValue
                event.envelope?.textPhase = switch str("phase") {
                case "commentary": .narration
                case "final_answer": .final
                default: nil
                }
            } else {
                // null text = segment boundary before tool lines
                event.segment = .messageInterim("")
                envelope(.interimBoundary)
            }
        case "message.interim":
            let text = str("text") ?? ""
            event.segment = .messageInterim(text)
            envelope(payload["already_streamed"] as? Bool == true
                ? .interimBoundary : .interim(text))
        case "message.complete":
            let text = str("text")
            event.completeText = text
            event.completeStatus = str("status")
                ?? str("outcome")
                ?? (payload["error"] != nil ? "error" : "complete")
            event.segment = .messageComplete(text)
            if let persisted = payload["persisted_turn"] as? [String: Any] {
                event.userRowID = (persisted["user_row_id"] as? NSNumber)
                    .map { "\($0.intValue)" }
            }
            let kind: RunStatusKind = switch event.completeStatus {
            case "interrupted": .interrupted
            case "cancelled", "canceled": .cancelled
            case "error", "failed": .failed
            default: .completed
            }
            envelope(.terminal(kind: kind, output: text))
        case "reasoning.delta", "thinking.delta":
            // 真服每步首尾发空 thinking.delta：空帧
            // 不许触发「思考中」短语与思考计时起点
            let text = str("text") ?? ""
            if text.isEmpty {
                envelope(.other(name: type))
            } else {
                event.segment = .reasoningDelta(text)
                envelope(.reasoningDelta(text))
            }
        case "reasoning.available":
            let text = str("text") ?? ""
            if text.isEmpty {
                envelope(.other(name: type))
            } else {
                event.segment = .reasoningAvailable(text)
                envelope(.reasoningAvailable(text))
            }
        case "tool.start":
            let id = str("tool_id") ?? ""
            let name = str("name") ?? ""
            let preview = str("context") ?? str("preview") ?? ""
            event.segment = .toolStart(
                id: id, name: name, title: nil,
                summary: preview, silent: false)
            envelope(.toolStarted(id: id, name: name, preview: preview))
        case "tool.complete":
            let id = str("tool_id") ?? ""
            let name = str("name") ?? ""
            let preview = str("summary") ?? str("result_text") ?? ""
            // 真服 tool.complete 失败标记是 is_error
            // （2026-12-12 实测字段表），旧口径只认
            // result.error/error，失败工具恒显成功
            let failed = (payload["is_error"] as? Bool) == true
                || (payload["result"] as? [String: Any])?["error"] != nil
                || (payload["error"] as? Bool) == true
            event.segment = .toolComplete(
                id: id, failed: failed, summary: preview)
            envelope(.toolCompleted(
                id: id, name: name, preview: preview, failed: failed))
        case "session.info":
            event.running = payload["running"] as? Bool
            if let running = event.running {
                event.segment = .sessionInfo(running: running)
            }
        case "error":
            event.completeStatus = "error"
            event.completeText = str("message") ?? str("text")
            envelope(.terminal(kind: .failed, output: event.completeText))
        default:
            envelope(.other(name: type))
        }
        return event
    }

    /// Server→client request frame (approval / clarify): the answer
    /// goes back as approval.respond / clarify.respond RPCs fenced
    /// by execution_generation, not as a socket reply.
    public static func parseServerRequest(
        _ root: [String: Any]
    ) -> (method: String, sessionID: String, params: [String: Any])? {
        guard let method = root["method"] as? String,
              method == "approval" || method == "clarify",
              let params = root["params"] as? [String: Any],
              let sessionID = params["session_id"] as? String
        else { return nil }
        return (method, sessionID, params)
    }
}

/// 缓冲回放判定：只回放带 seq 的帧。无 seq 内容
/// 帧下游游标去重认不出（seq 缺席恒放行），重订
/// 阅回放会重复 fold（增量文本翻倍）；带 seq 帧
/// 由消费者游标去重、回放安全。无 seq 帧只走直
/// 播一次，不进回放
public enum CanonicalReplayPolicy {
    public static func shouldReplay(
        _ event: CanonicalLiveEvent
    ) -> Bool {
        event.seq != nil
    }
}

/// Cross-turn guard for live frames. Real-server evidence
/// (NAS v1.0.0, 2026-12-12): every content/tool/complete frame
/// carries admission_id; the only admission-less frames seen are
/// session.info idle notices. A content frame without an
/// admission therefore cannot be attributed to this turn and is
/// dropped, as is any frame for another admission or at/behind
/// the per-session sequence cursor.
public enum CanonicalEventGuard {
    public static func admits(
        _ event: CanonicalLiveEvent, admissionID: String,
        cursor: Int = -1
    ) -> Bool {
        if let seq = event.seq, seq <= cursor { return false }
        if let frameAdmission = event.admissionID {
            return frameAdmission == admissionID
        }
        return event.type == "session.info"
    }
}

/// One pending admission from a session.resume snapshot
/// (real shape: admission_id/status/input_id/text/controls).
/// input_id is the client's submission_id, so a ledger entry
/// killed before its receipt can be re-bound by that key.
public struct CanonicalPendingAdmission: Equatable, Sendable {
    public var admissionID: String
    public var submissionID: String?
    public var status: AdmissionStatus
    public var text: String?
    public var controls: [String]
    public var sequence: Int?
    public var generation: Int?
    public static func parse(_ dict: [String: Any])
        -> CanonicalPendingAdmission? {
        guard let admissionID = dict["admission_id"] as? String
        else { return nil }
        let raw = (dict["status"] as? String ?? "queued").lowercased()
        let status: AdmissionStatus = switch raw {
        case "started", "running", "streaming": .started
        case "unknown": .unknown
        case "cancelled", "canceled": .cancelled
        case "steered": .steered
        case "terminal": .terminal
        default: .queued
        }
        return CanonicalPendingAdmission(
            admissionID: admissionID,
            submissionID: dict["input_id"] as? String
                ?? dict["submission_id"] as? String,
            status: status,
            text: dict["text"] as? String,
            controls: dict["controls"] as? [String] ?? [],
            sequence: (dict["sequence"] as? NSNumber)?.intValue,
            generation: (dict["execution_generation"] as? NSNumber)?
                .intValue)
    }
}

/// session.resume snapshot: runtime identity, generation,
/// running/queue-held, and the pending admissions still owed.
public struct CanonicalSessionSnapshot: Equatable, Sendable {
    public var runtimeID: String?
    public var storedID: String?
    public var generation: Int?
    public var running: Bool
    public var queueHeld: Bool
    public var lastSequence: Int?
    public var pending: [CanonicalPendingAdmission]
    public static func parse(_ dict: [String: Any])
        -> CanonicalSessionSnapshot {
        CanonicalSessionSnapshot(
            runtimeID: dict["session_id"] as? String,
            storedID: dict["stored_session_id"] as? String,
            generation: (dict["execution_generation"] as? NSNumber)?
                .intValue,
            running: dict["running"] as? Bool ?? false,
            queueHeld: dict["queue_held"] as? Bool ?? false,
            lastSequence: (dict["last_sequence"] as? NSNumber)?
                .intValue,
            pending: (dict["pending"] as? [[String: Any]] ?? [])
                .compactMap(CanonicalPendingAdmission.parse))
    }
    /// Pending entry for a ledger row, by admission id first and
    /// by submission key (input_id) when the receipt was lost.
    public func pending(
        admissionID: String?, submissionID: String?
    ) -> CanonicalPendingAdmission? {
        if let admissionID,
           let hit = pending.first(
               where: { $0.admissionID == admissionID }) {
            return hit
        }
        guard let submissionID else { return nil }
        return pending.first { $0.submissionID == submissionID }
    }
}

/// Explicit RPC refusal vs unknown: only a refusal frame proves
/// not-accepted; timeout/disconnect stays unknown-unconfirmed.
public struct CanonicalRPCRefusal: Equatable, Sendable {
    public var code: String
    public var message: String
    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
    public static func parse(_ error: [String: Any]) -> CanonicalRPCRefusal {
        let data = error["data"] as? [String: Any]
        let code = (data?["code"] as? String)
            ?? (data?["reason"] as? String)
            ?? (error["code"] as? NSNumber).map { "\($0.intValue)" }
            ?? "unknown"
        return CanonicalRPCRefusal(
            code: code,
            message: error["message"] as? String ?? code)
    }
    public var provesNotAccepted: Bool {
        CanonicalFailure.provesNotAccepted(code: code)
            || ["4001", "4007", "4009", "permission_denied",
                "session_not_found", "not_found"].contains(code)
    }
}
