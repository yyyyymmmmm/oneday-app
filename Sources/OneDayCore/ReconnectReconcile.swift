import Foundation

/// 七件之4-5＋补1-3（2026-12-13）：重连对账自愈与
/// 手动出口的纯判定层。服务端快照（session.resume
/// pending/running）为真值清本地残账；receipt 作第
/// 二证据独立证明受理/终局，不只等直播帧；attach
/// 见终局即停等待；manualOnly 只许用户手动作为新
/// 消息重发（新 submission_id），自动链永不重发不
/// 确定投递。网络/落盘动作在 App 层，本文件只算
/// 账、可单测钉死。

/// 本地账本一条对快照的分类（重连对账摘账判定）
public enum SnapshotLedgerVerdict: Equatable, Sendable {
    /// admission 仍在服务端 pending：账本保留，继续跟随
    case stillPending(AdmissionStatus)
    /// 无 admission ID、pending 里以原 submission_id
    /// 唯一命中：回执丢失的账按原提交 ID 重绑
    case rebindable(admissionID: String, status: AdmissionStatus)
    /// admission 不在 pending 且会话空闲：终局候选，
    /// attach 等待即停，改走 receipt 第二证据定案
    case absentIdle
    /// admission 不在 pending 但会话在跑（别的轮）：
    /// 本轮可能已终局，同样走 receipt 定案，不等帧
    case absentRunning
    /// 无 admission ID 且 pending 无原 submission_id
    /// 命中：记录恢复跳过分支——不误判终局、不发
    /// 停止收口（补2），保持未知等手动/下轮对账
    case noAdmissionRecord
}

public enum SnapshotLedgerPolicy {
    public static func verdict(
        admissionID: String?,
        submissionID: String?,
        pending: [CanonicalPendingAdmission],
        running: Bool
    ) -> SnapshotLedgerVerdict {
        if let admissionID, !admissionID.isEmpty {
            if let hit = pending.first(where: { $0.admissionID == admissionID }) {
                // 同 admission 却挂着别人的 submission_id：
                // 身份对不上，不认这条 pending 为本轮证据
                if let submissionID, let hitSubmission = hit.submissionID,
                   hitSubmission != submissionID {
                    return running ? .absentRunning : .absentIdle
                }
                return .stillPending(hit.status)
            }
            return running ? .absentRunning : .absentIdle
        }
        // 无受理 ID：只认原 submission_id 唯一命中重绑
        guard let submissionID, !submissionID.isEmpty else {
            return .noAdmissionRecord
        }
        let matches = pending.filter { $0.submissionID == submissionID }
        guard matches.count == 1, let hit = matches.first,
              !hit.admissionID.isEmpty, !hit.steering,
              hit.status == .queued || hit.status == .started
        else { return .noAdmissionRecord }
        return .rebindable(admissionID: hit.admissionID, status: hit.status)
    }
}

/// receipt 第二证据：回执可独立证明受理/终局；
/// 明确拒绝（not_found 等）＋快照 absentIdle 双证
/// 才许摘本地残账，单证不摘（保数据闸）
public enum ReceiptEvidenceVerdict: Equatable, Sendable {
    /// 回执证明已受理且未终局：绑账继续跟随
    case acceptedActive(AdmissionStatus)
    /// 回执证明终局：立即落定摘账，不等直播帧
    case terminal
    /// 回执未知/无回执：保持未知，重连后再核
    case unknownKeep
    /// 回执明确拒绝不存在＋快照空闲无此轮：本地
    /// 残账摘除，条目浮现手动出口，不删条目
    case retireResidual
}

public enum ReceiptEvidencePolicy {
    /// 证明服务端无此 admission 的拒绝码（与
    /// CanonicalRPCRefusal.provesNotAccepted 的
    /// not_found 族同口径，另加 admission_not_found）
    public static let absentRefusalCodes: Set<String> = [
        "not_found", "session_not_found", "admission_not_found", "4007",
    ]

    public static func verdict(
        receiptStatus: AdmissionStatus?,
        refusalCode: String?,
        snapshotVerdict: SnapshotLedgerVerdict?
    ) -> ReceiptEvidenceVerdict {
        if let receiptStatus {
            if receiptStatus.isTerminal { return .terminal }
            if receiptStatus == .unknown { return .unknownKeep }
            return .acceptedActive(receiptStatus)
        }
        if let refusalCode, absentRefusalCodes.contains(refusalCode),
           snapshotVerdict == .absentIdle {
            return .retireResidual
        }
        return .unknownKeep
    }
}

/// attach 终局停止：终局帧已见、或快照证明本轮不
/// 在 pending（absent*），即停 attach/直播等待，
/// 改走 receipt 定案，不在死等里耗满跟随窗
public enum AttachWaitVerdict: Equatable, Sendable {
    case waitForFrames
    case stopWaitUseReceipt
    case stopWaitTerminal
}

public enum AttachWaitPolicy {
    public static func verdict(
        terminalFrameSeen: Bool,
        snapshotVerdict: SnapshotLedgerVerdict?
    ) -> AttachWaitVerdict {
        if terminalFrameSeen { return .stopWaitTerminal }
        switch snapshotVerdict {
        case .absentIdle, .absentRunning:
            return .stopWaitUseReceipt
        case .stillPending, .rebindable, .noAdmissionRecord, nil:
            return .waitForFrames
        }
    }
}

/// 停止口径（补2＋补3，更严）：「停止未确认」与
/// 「任务仍运行」分开呈现；拿不到快照不报仍生成、
/// 也不当已结束；只对快照确认仍在跑/排队的轮发
/// 停止；无 admission ID 的记录恢复跳过停止收口
public enum StopRecoveryVerdict: Equatable, Sendable {
    /// 无受理 ID：跳过停止收口分支，不误判终局、
    /// 不发 interrupt，等重连按原 submission_id 核对
    case skipNoAdmission
    /// 快照确认本轮仍在 pending（started/queued）：
    /// 唯一许发停止的形态
    case sendStop
    /// 快照证明本轮不在 pending 且会话空闲：已终
    /// 局候选，走 receipt 落定，不再发停止
    case alreadyAbsentIdle
    /// 拿不到快照/身份对不上：呈现未确认态，重连
    /// 后按原提交 ID 再核，不报仍生成不当已结束
    case unconfirmedWaitReconnect
}

public enum StopRecoveryPolicy {
    public static func verdict(
        admissionID: String?,
        submissionID: String?,
        snapshot: (pending: [CanonicalPendingAdmission], running: Bool)?
    ) -> StopRecoveryVerdict {
        guard let admissionID, !admissionID.isEmpty else {
            // 无受理 ID 时先看能否按原 submission_id 在
            // 快照里唯一重绑——重绑成功才有停止对象；
            // 否则跳过收口（补2），绝不凭空发停止
            if let snapshot,
               case .rebindable = SnapshotLedgerPolicy.verdict(
                   admissionID: nil, submissionID: submissionID,
                   pending: snapshot.pending, running: snapshot.running) {
                return .sendStop
            }
            return .skipNoAdmission
        }
        guard let snapshot else { return .unconfirmedWaitReconnect }
        switch SnapshotLedgerPolicy.verdict(
            admissionID: admissionID, submissionID: submissionID,
            pending: snapshot.pending, running: snapshot.running) {
        case .stillPending(let status):
            return (status == .started || status == .queued)
                ? .sendStop : .unconfirmedWaitReconnect
        case .absentIdle:
            return .alreadyAbsentIdle
        case .absentRunning, .rebindable, .noAdmissionRecord:
            // 本轮不在 pending 但会话在跑：可能是别的
            // 轮，不许对本轮发停止冒充确认
            return .unconfirmedWaitReconnect
        }
    }

    /// 停止呈现三态：只有快照实证在跑才报「仍运
    /// 行」；无快照只报「未确认」；快照空闲无此轮
    /// 才报已结束候选（终局仍由 receipt/帧落定）
    public enum Presentation: Equatable, Sendable {
        case stillRunning
        case unconfirmed
        case endedCandidate
    }

    public static func presentation(
        verdict: StopRecoveryVerdict
    ) -> Presentation {
        switch verdict {
        case .sendStop: return .stillRunning
        case .alreadyAbsentIdle: return .endedCandidate
        case .skipNoAdmission, .unconfirmedWaitReconnect:
            return .unconfirmed
        }
    }
}

/// manualOnly 手动出口（七件之5）：钉死条目不许自
/// 动重发，但用户手动可作为新消息重发——新条目、
/// 新 submission_id，原条目不被自动链再投；普通
/// 失败条目维持原条目重发口径
public enum ManualResendVerdict: Equatable, Sendable {
    /// 作为新消息重发（新 submission_id）
    case asNewMessage
    /// 原条目重发（既有口径）
    case sameEntry
    /// 不许手动重发（账本在飞/泵在提交/准备中）
    case blocked
}

public enum ManualResendPolicy {
    public static func verdict(
        state: ChatSendState?,
        manualOnly: Bool,
        hasLedgerEntry: Bool,
        pumpInFlight: Bool,
        preparing: Bool
    ) -> ManualResendVerdict {
        guard !pumpInFlight, !preparing else { return .blocked }
        guard let state, state.remainsInQueue else { return .blocked }
        // 已受理在飞（sending/accepted 且账本在席）归
        // 对账链，手动重发会重复投递——挡住
        if hasLedgerEntry, state == .sending || state == .accepted {
            return .blocked
        }
        if manualOnly {
            // 钉死条目的唯一出口：新消息新 submission_id。
            // sending/accepted 无账本的孤儿同走此口——
            // 投递不确定，用户显式裁决才许再投
            return .asNewMessage
        }
        switch state {
        case .pending, .queued, .uploading, .linking, .failed:
            return .sameEntry
        case .sending, .accepted, .delivered:
            return .blocked
        }
    }
}

/// 发件箱标记清理范围（补1）：旧条目移出发送队列
/// 时的标记清理只许清旧条目自己的标记，新入队消
/// 息的标记受保护、不得误清；新消息在车道里先走
/// （manualOnly 补充被车道跳过，见 SubmissionLane）
public enum QueueMarkerPolicy {
    /// 可清标记的条目集：待清 ∩ 非保护。保护集＝
    /// 新入队/已登记工单/仍在队列的条目
    public static func clearable<EntryID: Hashable>(
        removing: Set<EntryID>,
        protected: Set<EntryID>
    ) -> Set<EntryID> {
        removing.subtracting(protected)
    }

    /// 补充未确认标记（steerUnknown/manualOnly）不
    /// 许被泵的存量解除逻辑清掉：清了等于把不确定
    /// 投递放回自动链，且会堵住新消息先走
    public static func mayClearManualOnly(
        steerUnknown: Bool,
        unverifiedPreviousDelivery: Bool
    ) -> Bool {
        !steerUnknown && !unverifiedPreviousDelivery
    }
}
