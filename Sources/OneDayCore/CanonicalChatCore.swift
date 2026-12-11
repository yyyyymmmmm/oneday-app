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
        var d: [String: Any] = ["path": path]
        if let mime { d["mime"] = mime }
        return d
    }
}

public enum CanonicalWire {
    public static func params(
        _ verb: CanonicalVerb, sessionID: String,
        submissionID: String? = nil, admissionID: String? = nil,
        text: String? = nil, generation: Int? = nil,
        holdQueue: Bool? = nil,
        attachments: [CanonicalAttachment] = []
    ) -> [String: Any] {
        var p: [String: Any] = ["session_id": sessionID]
        if let submissionID { p["submission_id"] = submissionID }
        if let admissionID { p["admission_id"] = admissionID }
        if let text { p["text"] = text }
        if let generation { p["execution_generation"] = generation }
        if let holdQueue { p["hold_queue"] = holdQueue }
        if !attachments.isEmpty { p["attachments"] = attachments.map(\.wire) }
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
        case "unknown": status = .unknown
        case "cancelled", "canceled": status = .cancelled
        case "steered": status = .steered
        default: status = .terminal
        }
        return CanonicalAdmission(
            admissionID: dict["admission_id"] as? String,
            submissionID: dict["submission_id"] as? String,
            status: status,
            userRowID: (dict["user_row_id"] as? String)
                ?? (dict["user_row_id"] as? NSNumber).map { "\($0)" },
            generation: (dict["execution_generation"] as? NSNumber)?.intValue
                ?? (dict["generation"] as? NSNumber)?.intValue,
            queueHeld: dict["queue_held"] as? Bool ?? false)
    }
}

/// Canonical rejection mapping. Only an explicit admission-layer rejection
/// proves "not accepted"; anything else is unknown-unconfirmed and must be
/// reconciled by same-key resend / prompt.receipt, never by text matching.
public enum CanonicalFailure {
    public static let provenNotAcceptedCodes: Set<String> = [
        "admission_conflict", "queue_full", "stale_generation",
        "session_busy", "invalid_submission", "attachment_rejected",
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
