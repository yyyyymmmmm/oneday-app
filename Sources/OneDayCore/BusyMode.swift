import Foundation

/// 发送只选择引导或排队。停止由单独的轮次操作处理。
public enum BusyInputMode: String, Codable, CaseIterable, Sendable, Equatable {
    case steer
    case queue

    public static let `default`: BusyInputMode = .steer
}

/// 发送意图在点击时决定，延迟上传或断线恢复后不能改投到新一轮。
public enum BusySendPolicy {
    public static func isPlainText(_ text: String, hasAttachments: Bool) -> Bool {
        guard !hasAttachments else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // 以 / 起头的路径（如 /tmp/a）仍是普通文本。
        if trimmed.first == "/" {
            return trimmed.dropFirst().prefix { !$0.isWhitespace }.contains("/")
        }
        return true
    }

    public static func eligibleRunID(ready: Bool, run: RunLedgerEntry?) -> String? {
        guard ready, let run, !run.stopRequested, !run.queueHeld,
              run.pendingApprovals.isEmpty, run.pendingClarify == nil, run.remainingClarifications.isEmpty,
              let id = run.runID, !id.isEmpty else { return nil }
        return id
    }

    public static func targetRunID(
        mode: BusyInputMode, text: String, hasAttachments: Bool,
        ready: Bool, run: RunLedgerEntry?
    ) -> String? {
        guard mode == .steer, isPlainText(text, hasAttachments: hasAttachments)
        else { return nil }
        return eligibleRunID(ready: ready, run: run)
    }

    /// session.resume 里只有唯一正在执行的原始 admission 可以接收引导。
    /// 排队回执没有代次，必须以同一条 admission 已启动的证据补全。
    public static func redirectTarget(
        target: String?, session: String, generation: Int?, running: Bool, queueHeld: Bool,
        pending: [CanonicalPendingAdmission], run: RunLedgerEntry?
    ) -> RunLedgerEntry? {
        guard let target, var run, running, !queueHeld, let generation,
              run.sessionID == session, eligibleRunID(ready: true, run: run) == target,
              run.executionGeneration == nil || run.executionGeneration == generation
        else { return nil }
        // prompt.steer_queued 的临时转交项也标记 started，但不是独立的回答。
        let active = pending.filter { $0.status == .started && !$0.steering }
        guard active.count == 1, let row = active.first, row.admissionID == target,
              pending.filter({ $0.admissionID == target }).count == 1,
              row.submissionID == nil || row.submissionID == run.idempotencyKey,
              row.generation == nil || row.generation == generation
        else { return nil }
        run.executionGeneration = generation
        return run
    }
}

/// 没有拿到引导回执时，空闲和历史暂时为空都不能证明未送达。
/// 仅凭对应的用户引导行确认成功，不从未知状态换路重发。
public enum SteerUnknownReconcile {
    public enum Decision: Equatable, Sendable {
        case absorbed
        case park
        case unconfirmed
    }

    public static func decision(
        messages: [SessionMessage]?,
        text: String,
        entryCreatedAt: Date,
        targetBusy: Bool
    ) -> Decision {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let floor = entryCreatedAt.timeIntervalSince1970.rounded(.down)
        if !needle.isEmpty, let messages {
            let matches = messages.filter { message in
                guard SessionHistoryImport.isSteerRow(message),
                      let date = message.date, date.timeIntervalSince1970 >= floor else { return false }
                let content = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if content == needle || content == "[steer] " + needle { return true }
                let closing = "[/OUT-OF-BAND USER MESSAGE]"
                guard content.hasPrefix("[OUT-OF-BAND USER MESSAGE"),
                      let openingEnd = content.firstIndex(of: "]"), content.hasSuffix(closing)
                else { return false }
                return content[content.index(after: openingEnd)...].dropLast(closing.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines) == needle
            }
            if matches.count == 1 { return .absorbed }
        }
        return targetBusy ? .park : .unconfirmed
    }
}
