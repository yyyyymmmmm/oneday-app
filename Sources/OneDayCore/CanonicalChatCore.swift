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
    case redirect = "session.redirect"
    case steer = "session.steer"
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
        guard let raw = dict["status"] as? String, !raw.isEmpty else { return nil }
        let status: AdmissionStatus
        switch raw.lowercased() {
        case "queued", "pending": status = .queued
        case "started", "running", "streaming": status = .started
        case "cancelled", "canceled": status = .cancelled
        case "steered": status = .steered
        case "terminal", "completed", "complete",
             "failed", "error", "interrupted", "partial", "incomplete":
            status = .terminal
        default:
            // 未知状态词不许冒充终局（旧口径 default
            // terminal：服务端新增状态即被误判落定、
            // 半截当成品）。落 unknown 交对账续查，
            // 真终局必有 terminal/cancelled 明示
            status = .unknown
        }
        let result = dict["result"] as? [String: Any]
        // A prompt.receipt with include_result carries the committed turn
        // inside the saved result even if message.complete was lost.
        let persisted = result?["persisted_turn"] as? [String: Any]
        func rowID(_ value: Any?) -> String? {
            (value as? String) ?? (value as? NSNumber)?.stringValue
        }
        let row = rowID(dict["user_row_id"])
        let committedRow = rowID(persisted?["user_row_id"])
        let submission = dict["submission_id"] as? String
        let committedSubmission = persisted?["submission_id"] as? String
        if let row, let committedRow, row != committedRow { return nil }
        if let submission, let committedSubmission, submission != committedSubmission { return nil }
        let outcome = (dict["outcome"] as? String)?.lowercased()
        let statuses = [raw.lowercased(), outcome ?? "", (result?["status"] as? String)?.lowercased() ?? ""]
        func flag(_ key: String) -> Bool {
            dict[key] as? Bool == true || result?[key] as? Bool == true
        }
        let cancelled = flag("cancelled") || flag("canceled")
            || statuses.contains { ["cancelled", "canceled"].contains($0) }
        let hidden = [dict, result ?? [:]].contains {
            SessionHistoryImport.hidesLiveContent($0)
        }
        let resolvedStatus: AdmissionStatus =
            cancelled && status == .terminal
                ? .cancelled : status
        return CanonicalAdmission(
            admissionID: dict["admission_id"] as? String,
            submissionID: submission ?? committedSubmission,
            status: resolvedStatus,
            userRowID: row ?? committedRow,
            generation: (dict["execution_generation"] as? NSNumber)?.intValue
                ?? (dict["generation"] as? NSNumber)?.intValue,
            queueHeld: dict["queue_held"] as? Bool ?? false,
            outcome: outcome,
            sequence: (dict["sequence"] as? NSNumber)?.intValue,
            resultText: hidden ? nil : (result?["final_response"] as? String ?? dict["output"] as? String),
            errorText: hidden ? nil : (result?["error"] as? String ?? dict["error"] as? String),
            resultFailed: flag("failed") || flag("partial") || dict["completed"] as? Bool == false
                || result?["completed"] as? Bool == false
                || statuses.contains { ["error", "failed", "partial", "incomplete"].contains($0) },
            resultInterrupted: flag("interrupted") || statuses.contains("interrupted"))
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





/// Two different contracts share the same cards. Only a bare JSON-RPC request
/// carries a serverRequestID. A canonical prompt is fenced by its generation.
public enum CanonicalPendingPrompt: Sendable, Equatable {
    case approval(RunApprovalPrompt)
    case clarify(RunClarifyPrompt)

    public var generation: Int? {
        switch self {
        case .approval(let prompt): prompt.executionGeneration
        case .clarify(let prompt): prompt.executionGeneration
        }
    }

    public static func parse(_ payload: [String: Any], kind: String? = nil,
                             generation: Int? = nil, serverRequestID: String? = nil)
        -> CanonicalPendingPrompt? {
        let gen = (payload["execution_generation"] as? NSNumber)?.intValue ?? generation
        if let generation, gen != generation { return nil }
        switch kind ?? payload["kind"] as? String {
        case "approval":
            guard let id = (payload["prompt_id"] ?? payload["request_id"]) as? String, !id.isEmpty
            else { return nil }
            let choices = (payload["choices"] as? [String] ?? ["once", "deny"]).filter {
                switch $0 {
                case "once", "deny": return true
                case "session": return payload["smart_denied"] as? Bool != true && payload["allow_session"] as? Bool != false
                case "always": return payload["smart_denied"] as? Bool != true && payload["allow_permanent"] as? Bool != false
                default: return false
                }
            }
            guard !choices.isEmpty else { return nil }
            let command = (payload["command"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? payload["path"] as? String ?? payload["host"] as? String ?? ""
            let description = (payload["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? payload["risk"] as? String ?? "需要你确认执行此操作"
            return .approval(RunApprovalPrompt(
                requestID: id, command: command, description: description,
                choices: choices, executionGeneration: gen, serverRequestID: serverRequestID))
        case "clarify":
            guard let id = (payload["prompt_id"] ?? payload["qid"] ?? payload["request_id"]) as? String,
                  !id.isEmpty, let question = payload["question"] as? String,
                  !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return .clarify(RunClarifyPrompt(
                requestID: id, question: question, options: payload["choices"] as? [String] ?? [],
                executionGeneration: gen, serverRequestID: serverRequestID,
                multiSelect: payload["multi_select"] as? Bool))
        default: return nil
        }
    }
}

/// The outer JSON-RPC id is distinct from a tool request_id or an individual qid.
public struct GatewayOpenRequest: Equatable, Sendable {
    public var sessionID: String
    public var admissionID: String?
    public var id: String?
    public var prompts: [CanonicalPendingPrompt]

    public static func parse(_ root: [String: Any]) -> GatewayOpenRequest? {
        guard let (method, session, params) = CanonicalEventParser.parseServerRequest(root),
              !session.isEmpty, params["owner"] as? String == nil else { return nil }
        let id = root["id"] as? String
        guard root["id"] == nil || (id?.isEmpty == false) else { return nil }
        let gen = (params["execution_generation"] as? NSNumber)?.intValue
        let locked = params["answers"] as? [String: Any] ?? [:]
        let inputs = method == "clarify" ? params["questions"] as? [[String: Any]] ?? [params] : [params]
        var prompts: [CanonicalPendingPrompt] = []
        for input in inputs {
            // A null value is an already locked skip.
            if let qid = input["qid"] as? String, locked.keys.contains(qid) { continue }
            guard let prompt = CanonicalPendingPrompt.parse(
                input, kind: method, generation: gen, serverRequestID: id) else { return nil }
            prompts.append(prompt)
        }
        return GatewayOpenRequest(sessionID: session, admissionID: params["admission_id"] as? String,
                                  id: id, prompts: prompts)
    }
}

/// One canonical live frame, parsed once for the event
/// reducer (内核 1 期同入口；影子 segment fold 已整删）。
/// Wire shape (upstream contracts/events.py + phase-0 capture):
/// {method:"event", params:{type, session_id, seq, payload,
/// admission_id?, execution_generation?, replay_epoch?}}
public struct CanonicalLiveEvent: Sendable {
    public var type: String
    public var sessionID: String
    public var seq: Int?
    public var admissionID: String?
    public var generation: Int?
    public var envelope: RunEventEnvelope?
    public var completeText: String?
    public var completeStatus: String?
    public var running: Bool?
    public var userRowID: String?
    public var settledPromptID: String?
    public var cancelledRequestMethod: String?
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
        let admission = params["admission_id"] as? String
        let payloadAdmission = payload["admission_id"] as? String
        if let admission, let payloadAdmission, admission != payloadAdmission { return nil }
        var event = CanonicalLiveEvent(
            type: type, sessionID: sessionID,
            seq: (params["seq"] as? NSNumber)?.intValue,
            admissionID: admission ?? payloadAdmission,
            generation: (params["execution_generation"] as? NSNumber)?.intValue,
            envelope: nil,
            completeText: nil, completeStatus: nil,
            running: nil, userRowID: nil)
        func envelope(_ e: RunStreamEvent) {
            event.envelope = RunEventEnvelope(seq: event.seq, event: e)
        }
        // 用户补充沿用本机气泡，由 transcript 核对。分片不能当作助手新增正文。
        let hidden = SessionHistoryImport.hidesLiveContent(payload)
            || SessionHistoryImport.hidesLiveContent(params)
        if hidden, type == "message.interim" || type.hasPrefix("reasoning.") || type.hasPrefix("tool.") {
            envelope(.other(name: type))
            return event
        }
        switch type {
        case "approval.request", "clarify.request":
            let kind = type == "approval.request" ? "approval" : "clarify"
            guard let prompt = CanonicalPendingPrompt.parse(payload, kind: kind, generation: event.generation)
            else { return nil }
            event.generation = prompt.generation
            switch prompt {
            case .approval(let value): envelope(.approvalRequest(value))
            case .clarify(let value): envelope(.clarifyRequest(value))
            }
        case "approval.settled", "clarify.settled", "approval.responded", "clarify.responded", "request.cancel":
            let cancel = type == "request.cancel"
            guard let id = cancel ? str("id") : (str("prompt_id") ?? str("request_id")), !id.isEmpty
            else { return nil }
            if let gen = (payload["execution_generation"] as? NSNumber)?.intValue {
                guard event.generation == nil || event.generation == gen else { return nil }
                event.generation = gen
            }
            event.settledPromptID = id
            if cancel {
                guard let method = str("method"), ["approval", "clarify"].contains(method) else { return nil }
                event.cancelledRequestMethod = method
            }
            if type.hasPrefix("approval.") || event.cancelledRequestMethod == "approval" {
                envelope(.approvalResponded(requestID: id, choice: cancel ? nil : str("choice")))
            } else {
                envelope(.clarifyResponded)
            }
        case "message.start":
            event.userRowID = str("user_row_id") ?? (payload["user_row_id"] as? NSNumber)?.stringValue
            envelope(.other(name: type))
        case "message.delta":
            if hidden {
                // Hidden analysis never becomes visible text.
                envelope(.other(name: type))
            } else if let text = str("text") {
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
                envelope(.interimBoundary)
            }
        case "message.interim":
            let text = str("text") ?? ""
            envelope(payload["already_streamed"] as? Bool == true
                ? .interimBoundary : .interim(text))
        case "message.complete":
            let text = hidden ? nil : (str("display_content") ?? str("text"))
            event.completeText = text
            let status = (str("status") ?? "complete").lowercased()
            let statuses = [status, str("outcome")?.lowercased() ?? ""]
            let kind: RunStatusKind
            if payload["cancelled"] as? Bool == true || payload["canceled"] as? Bool == true
                || statuses.contains(where: { ["cancelled", "canceled"].contains($0) }) {
                kind = .cancelled
                event.completeStatus = "cancelled"
            } else if payload["interrupted"] as? Bool == true || statuses.contains("interrupted") {
                kind = .interrupted
                event.completeStatus = "interrupted"
            } else if payload["partial"] as? Bool == true || payload["failed"] as? Bool == true
                || payload["completed"] as? Bool == false || !(str("error") ?? "").isEmpty
                || payload["error"] is [String: Any]
                || statuses.contains(where: { ["error", "failed", "partial", "incomplete"].contains($0) }) {
                kind = .failed
                event.completeStatus = "failed"
            } else {
                kind = .completed
                event.completeStatus = status
            }
            if let persisted = payload["persisted_turn"] as? [String: Any] {
                event.userRowID = persisted["user_row_id"] as? String
                    ?? (persisted["user_row_id"] as? NSNumber)?.stringValue
            }
            envelope(.terminal(kind: kind, output: text))
        case "thinking.delta":
            // Hermes sends transient waits and spinner updates through this channel.
            envelope(.other(name: type))
        case "reasoning.delta":
            let text = str("text") ?? ""
            if text.isEmpty {
                envelope(.other(name: type))
            } else {
                envelope(.reasoningDelta(text))
            }
        case "reasoning.available":
            let text = str("text") ?? ""
            if text.isEmpty {
                envelope(.other(name: type))
            } else {
                envelope(.reasoningAvailable(text))
            }
        case "tool.progress":
            let name = str("tool_name") ?? str("name") ?? ""
            let progress = str("delta") ?? str("preview") ?? ""
            if name == "_thinking", !progress.isEmpty {
                envelope(.reasoningAvailable(progress))
            } else {
                envelope(.other(name: type))
            }
        case "tool.start":
            let id = str("tool_id") ?? ""
            let name = str("name") ?? str("tool_name") ?? ""
            let preview = str("context") ?? str("preview") ?? ""
            envelope(.toolStarted(id: id, name: name, preview: preview))
        case "tool.complete":
            let id = str("tool_id") ?? ""
            let name = str("name") ?? str("tool_name") ?? ""
            var preview = str("summary") ?? str("result_text") ?? ""
            // Only propagate the verification signal. Page text can contain private account data.
            if ToolCardClassifier.shortName(forToolName: name).lowercased() == "browser_exec" {
                let output = payload["result"]
                let raw = (output as? String) ?? (output as? [String: Any]).flatMap {
                    try? JSONSerialization.data(withJSONObject: $0)
                }.map { String(decoding: $0, as: UTF8.self) }
                // 有实际结果时，旧摘要不得覆盖“无需验证”或已完成的状态。
                if let result = [raw, str("result_text"), str("summary")].compactMap({ $0 })
                    .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    if CloudComputerActionParser.requiresBrowserVerification(result) {
                        preview = "请完成安全验证"
                    } else if CloudComputerActionParser.requiresBrowserVerification(preview) {
                        preview = ""
                    }
                }
            }
            // 背景派发只传展示所需字段，不把控制说明、内部日志路径塞入聊天。
            if ToolCardClassifier.shortName(forToolName: name).lowercased() == "delegate_task" {
                let raw = payload["result"]
                let delegated = raw as? [String: Any] ?? ((raw as? String) ?? preview).data(using: .utf8)
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if let delegated, delegated["status"] as? String == "dispatched" {
                    let allowed = ["action", "status", "mode", "count", "delegation_id", "goals", "subagent_ids"]
                    let fields = delegated.filter { allowed.contains($0.key) }
                    if let data = try? JSONSerialization.data(withJSONObject: fields) {
                        preview = String(decoding: data, as: UTF8.self)
                    }
                }
            }
            // 真服 tool.complete 失败标记是 is_error
            // （2026-12-12 实测字段表），旧口径只认
            // result.error/error，失败工具恒显成功
            let failed = (payload["is_error"] as? Bool) == true
                || (payload["result"] as? [String: Any])?["error"] != nil
                || (payload["error"] as? Bool) == true
            envelope(.toolCompleted(
                id: id, name: name, preview: preview, failed: failed))
        case "session.info":
            event.running = payload["running"] as? Bool
            envelope(.other(name: type))
        case "error":
            event.completeStatus = "error"
            event.completeText = hidden ? nil : str("message") ?? str("text")
            envelope(.terminal(kind: .failed, output: event.completeText))
        default:
            envelope(.other(name: type))
        }
        return event
    }

    /// The outer request id is retained separately by GatewayOpenRequest.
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
    public var steering: Bool = false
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
                .intValue,
            steering: dict["steering"] as? Bool ?? false)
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
    /// nil means this server did not provide a complete list. [] actively retires old cards.
    public var prompts: [CanonicalPendingPrompt]?
    public var openRequests: [GatewayOpenRequest]?
    public static func parse(_ dict: [String: Any])
        -> CanonicalSessionSnapshot {
        let generation = (dict["execution_generation"] as? NSNumber)?.intValue
        let raw = dict["prompts"] as? [[String: Any]]
        let prompts = raw?.compactMap { CanonicalPendingPrompt.parse($0, generation: generation) }
        return CanonicalSessionSnapshot(
            runtimeID: dict["session_id"] as? String,
            storedID: dict["stored_session_id"] as? String,
            generation: (dict["execution_generation"] as? NSNumber)?
                .intValue,
            running: dict["running"] as? Bool ?? false,
            queueHeld: dict["queue_held"] as? Bool ?? false,
            lastSequence: (dict["last_sequence"] as? NSNumber)?
                .intValue,
            pending: (dict["pending"] as? [[String: Any]] ?? [])
                .compactMap(CanonicalPendingAdmission.parse),
            prompts: prompts?.count == raw?.count ? prompts : nil,
            openRequests: (dict["open_requests"] as? [[String: Any]])?.compactMap(GatewayOpenRequest.parse))
    }
    /// Pending entry for a ledger row, by admission id first and
    /// by submission key (input_id) when the receipt was lost.
    public func pendingAdmission(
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
