import Foundation

/// Canonical admission 轮次的本地状态机与账本。
/// 生成与连接分家：prompt.submit 返回 admission，
/// 生成在服务端独立跑完、结果落 transcript；客户端
/// 断线/切后台/被杀都不取消生成，回来以 prompt.receipt
/// 定命运、canonical 事件直播、transcript 落定成品。
/// 本文件只放纯值类型/纯函数；网络动作在
/// GatewaySyncClient，驱动在 ChatView/AppState。

// MARK: - Run 状态

/// 本地呈现/落定共用的轮次状态词表。canonical
/// receipt/event 映射到此词表；未知词归 .unknown。
public enum RunStatusKind: String, Sendable, Equatable {
    case queued
    case running
    case waitingForApproval = "waiting_for_approval"
    case stopping
    case completed
    case failed
    case cancelled
    case interrupted
    case unknown

    public static func from(_ raw: String?) -> RunStatusKind {
        guard let raw, let kind = RunStatusKind(rawValue: raw)
        else { return .unknown }
        return kind
    }

    /// 服务端终态：轮次命运已定，可进对账落定
    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled, .interrupted:
            return true
        case .queued, .running, .waitingForApproval,
             .stopping, .unknown:
            return false
        }
    }

    /// 仍在生成系（含等待审批与停止中）：不可当完成、
    /// 也不可当失败
    public var isActive: Bool {
        switch self {
        case .queued, .running, .waitingForApproval,
             .stopping:
            return true
        case .completed, .failed, .cancelled, .interrupted,
             .unknown:
            return false
        }
    }
}

// MARK: - Canonical 提示载荷

/// 运行中工具审批请求载荷（canonical approval server request）
public struct RunApprovalPrompt: Codable, Sendable, Equatable, Identifiable {
    public let requestID: String
    public let command: String
    public let description: String
    public let choices: [String]
    public let executionGeneration: Int?
    /// Bare JSON-RPC server requests are answered by their frame id, not the tool's request_id.
    public let serverRequestID: String?

    public var id: String { requestID }

    public init(
        requestID: String, command: String, description: String,
        choices: [String], executionGeneration: Int?, serverRequestID: String? = nil
    ) {
        self.requestID = requestID
        self.command = command
        self.description = description
        self.choices = choices
        self.executionGeneration = executionGeneration
        self.serverRequestID = serverRequestID
    }
}

/// 运行中多选澄清请求载荷（canonical clarify server request）
public struct RunClarifyPrompt: Codable, Sendable, Equatable, Identifiable {
    public let requestID: String
    public let question: String
    public let options: [String]
    public let executionGeneration: Int?
    public let serverRequestID: String?
    public let multiSelect: Bool?

    public var id: String { requestID }

    public init(
        requestID: String, question: String, options: [String],
        executionGeneration: Int?, serverRequestID: String? = nil, multiSelect: Bool? = nil
    ) {
        self.requestID = requestID
        self.question = question
        self.options = options
        self.executionGeneration = executionGeneration
        self.serverRequestID = serverRequestID
        self.multiSelect = multiSelect
    }

    public func answer(selected: Set<String>, text: String) -> String? {
        let other = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard multiSelect == true else { return other.isEmpty ? nil : other }
        var values = options.filter(selected.contains)
        if !other.isEmpty && !values.contains(other) { values.append(other) }
        guard !values.isEmpty, let data = try? JSONEncoder().encode(values) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

public enum RunStreamEvent: Sendable, Equatable {
    case contentDelta(String)
    case interim(String)
    case interimBoundary
    case toolStarted(id: String, name: String, preview: String)
    case toolCompleted(
        id: String, name: String, preview: String, failed: Bool
    )
    /// reasoning 增量（累加）与整块快照（对账替换本步）
    /// 分家（内核1期）：旧同进替换入口互相覆盖
    case reasoningDelta(String)
    case reasoningAvailable(String)
    /// 文件部件到达（`message.part`，part.type ==
    /// "file"）：引用已齐，客户端即渲染文件卡、
    /// 下载走独立传输，不等流结束
    case filePart(FilePart)
    case approvalRequest(RunApprovalPrompt)
    case approvalResponded(requestID: String?, choice: String?)
    case clarifyRequest(RunClarifyPrompt)
    case clarifyResponded
    case terminal(kind: RunStatusKind, output: String?)
    case other(name: String)
}

/// Lifecycle events forwarded by Hermes for a delegated worker.
public struct RunChildProgress: Sendable, Equatable {
    public let id: String
    public let goal: String
    public let summary: String?
    public let state: String?
    public let sessionID: String?
    public init(
        id: String, goal: String, summary: String?,
        state: String?, sessionID: String?
    ) {
        self.id = id
        self.goal = goal
        self.summary = summary
        self.state = state
        self.sessionID = sessionID
    }
}

public struct RunEventEnvelope: Sendable, Equatable {
    public let seq: Int?
    public let event: RunStreamEvent
    public var timestamp: Double?
    public var textPhase: TurnPartKind?
    public var child: RunChildProgress?
    /// canonical message.delta 的段内偏移/段号
    /// （真服实测：offset 为本段已流字符数、segment
    /// 跨 interim/工具递增且 offset 归零）。重放/补帧
    /// 去重靠它，不许只靠 seq——缓冲回放与半截回填
    /// 叠加时 seq 游标已重置，offset 是唯一重叠证据
    public var deltaOffset: Int?
    public var deltaSegment: Int?

    public init(seq: Int?, event: RunStreamEvent) {
        self.seq = seq
        self.event = event
    }
}

// MARK: - 轮次状态机

/// 一轮 run 在客户端的相位（0.31.0，与 0.20.0 的
/// 切后台对账合并为一套——旧 PendingStreamRecovery
/// 与「删半截重发」整类退役，见 §58）。铁律：生成
/// 阶段的流断/切后台永远先进 .unknown（结果未知），
/// 绝不映射成网络错误、绝不自动重发；落定只认
/// transcript。
public enum RunTurnPhase: Sendable, Equatable {
    /// 提交中（POST 未回执，含同 key 重演提交）
    case submitting
    /// 生成中（已受理；stopping＝已发停止、等终态）
    case generating(stopping: Bool)
    /// 结果未知（流断/后台/进程中断后待对账）
    case unknown
    /// 对账中（查状态/拉 transcript 落定）
    case reconciling
    /// 完成（成品已落定本地）
    case finished
    /// 失败（服务端终态 failed 或提交被拒）
    case failed
    /// 真取消（stop 落定/中断终态）
    case cancelled
}

public enum RunTurnEvent: Sendable, Equatable {
    case submitAccepted
    /// 提交被明确拒绝（鉴权/参数/状态码类真失败）
    case submitRejected
    /// 提交结果不明（超时/瞬断：服务端可能已受理，
    /// 靠同 Idempotency-Key 重演或对账定性）
    case submitAmbiguous
    /// events 流断开（切后台被系统掐断同路）
    case streamLost
    case foregrounded
    /// 对账得知仍在生成
    case statusRunning
    /// 对账/事件得知服务端终态
    case statusTerminal(RunStatusKind)
    /// 状态记录查不到（过期/404：转 transcript 定性）
    case statusMissing
    /// transcript 已含本轮落定段
    case transcriptSettled
    /// transcript 尚无本轮落定段
    case transcriptPending
    case stopRequested
    /// 对账预算耗尽：停在未知（体面出口，非错误）
    case settleExhausted
}

public struct RunTurnStateMachine: Sendable, Equatable {
    public private(set) var phase: RunTurnPhase = .submitting
    /// 已知的服务端终态（落定走向据此分 finished/
    /// failed/cancelled）；nil＝尚无终态证据
    public private(set) var terminalKind: RunStatusKind?
    public private(set) var stopRequested = false

    public init() {}

    public var isSettled: Bool {
        switch phase {
        case .finished, .failed, .cancelled: return true
        case .submitting, .generating, .unknown,
             .reconciling: return false
        }
    }

    @discardableResult
    public mutating func apply(
        _ event: RunTurnEvent
    ) -> RunTurnPhase {
        if isSettled { return phase }
        switch (phase, event) {
        // MARK: 提交中
        case (.submitting, .submitAccepted):
            phase = .generating(stopping: stopRequested)
        case (.submitting, .submitRejected):
            phase = .failed
        case (.submitting, .submitAmbiguous),
             (.submitting, .streamLost):
            phase = .unknown
        case (.submitting, .stopRequested):
            stopRequested = true
        // MARK: 生成中
        case (.generating, .streamLost):
            phase = .unknown
        case (.generating, .stopRequested):
            stopRequested = true
            phase = .generating(stopping: true)
        case (.generating, .statusTerminal(let kind)):
            terminalKind = kind
            phase = .reconciling
        case (.generating, .transcriptSettled):
            // 部分落定路径未先经 statusTerminal 进
            // reconciling；直接 settled 以免相位卡在
            // generating，胶囊长期「正在回复」
            phase = settledPhase
        case (.generating, .statusRunning):
            break
        // MARK: 未知
        case (.unknown, .foregrounded),
             (.unknown, .submitAccepted):
            phase = .reconciling
        case (.unknown, .statusRunning):
            phase = .generating(stopping: stopRequested)
        case (.unknown, .statusTerminal(let kind)):
            terminalKind = kind
            phase = .reconciling
        case (.unknown, .stopRequested):
            stopRequested = true
        case (.unknown, .statusMissing),
             (.unknown, .settleExhausted):
            break
        // MARK: 对账中
        case (.reconciling, .statusRunning):
            phase = .generating(stopping: stopRequested)
        case (.reconciling, .statusTerminal(let kind)):
            terminalKind = kind
        case (.reconciling, .transcriptSettled):
            phase = settledPhase
        case (.reconciling, .settleExhausted):
            phase = .unknown
        case (.reconciling, .stopRequested):
            stopRequested = true
        case (.reconciling, .transcriptPending),
             (.reconciling, .statusMissing),
             (.reconciling, .foregrounded):
            break
        default:
            break
        }
        return phase
    }

    /// transcript 落定时的终局相位：优先服务端终态，
    /// 其次停止意图，最后按完成处理（transcript-only
    /// 定性路径）
    private var settledPhase: RunTurnPhase {
        switch terminalKind {
        case .completed, .none: return .finished
        case .failed: return .failed
        case .cancelled, .interrupted: return .cancelled
        case .queued, .running, .waitingForApproval,
             .stopping, .unknown:
            return stopRequested ? .cancelled : .finished
        }
    }
}

// MARK: - 待对账账本

/// 一轮未落定 run 的持久记账（杀进程可恢复）：提交
/// 前先落账（runID 可后补）、落定即删。重演提交与
/// 对账所需的全部凭据在此——Idempotency-Key＋服务
/// 端会话＋本轮用户条目锚点。落盘在 App 层
/// （UserDefaults JSON，与 SideChatStore 同模式）。
public struct PendingRunApproval: Codable, Sendable, Equatable {
    public let prompt: RunApprovalPrompt
    public let createdAt: Date
    public init(prompt: RunApprovalPrompt, createdAt: Date) {
        self.prompt = prompt
        self.createdAt = createdAt
    }
}

public struct RunLedgerEntry: Codable, Sendable, Equatable {
    /// The cursor is valid only together with the saved rows of this exact admission.
    public struct PartialCursor: Codable, Sendable, Equatable {
        public let sessionID: String
        public let admissionID: String
        public let epoch: String
        public let firstRow: UUID
        public let lastRow: UUID
        public let count: Int
        public let sequence: Int
    }
    public var partialCursor: PartialCursor?

    public mutating func recordCheckpoint(_ rows: [UUID], sequence: Int, epoch: String) {
        guard let first = rows.first, let last = rows.last, let runID,
              !runID.isEmpty, sequence >= 0 else { partialCursor = nil; return }
        partialCursor = .init(sessionID: sessionID, admissionID: runID, epoch: epoch,
                              firstRow: first, lastRow: last, count: rows.count, sequence: sequence)
    }

    public func checkpointSequence(_ rows: [UUID], epoch: String) -> Int {
        guard let mark = partialCursor, mark.sessionID == sessionID, mark.admissionID == runID,
              mark.epoch == epoch, mark.count == rows.count, mark.firstRow == rows.first,
              mark.lastRow == rows.last else { return -1 }
        return mark.sequence
    }

    public var executionGeneration: Int?
    public var userRowID: String?
    /// An admission may be first on this client while an automation owns the server.
    /// queueHeld pauses consumption. A queued admission still needs its subscription.
    public private(set) var admissionStatus: AdmissionStatus?
    /// Set immediately before writing prompt.submit. A restart between the write
    /// and its receipt must look up the submission before doing anything else.
    public var awaitingSubmitReceipt = false

    public mutating func observeAdmission(_ status: AdmissionStatus, for admissionID: String?) {
        guard let runID, !runID.isEmpty, runID == admissionID,
              status != .unknown, admissionStatus?.isTerminal != true else { return }
        // A queued receipt may have been requested before the first live frame.
        if status == .queued, admissionStatus == .started || admissionStatus == .steered { return }
        admissionStatus = status
    }

    public mutating func observeExecution(_ event: CanonicalLiveEvent) {
        guard admissionStatus == nil || admissionStatus == .queued,
              event.sessionID == sessionID, event.admissionID == runID else { return }
        switch event.type {
        case "message.start", "message.delta", "message.interim",
             "reasoning.delta", "reasoning.available", "tool.start", "tool.progress", "tool.complete",
             "approval.request", "clarify.request":
            observeAdmission(.started, for: event.admissionID)
        default:
            break
        }
    }

    public var queueHeld: Bool = false
    public var pendingApprovals: [PendingRunApproval] = []
    public var pendingClarify: RunClarifyPrompt?
    public var remainingClarifications: [RunClarifyPrompt] = []
    public var clarifyEventSeq: Int?
    public var approvalEventSeq: Int?
    public var threadID: String
    public var sessionID: String
    public var runID: String?
    public var idempotencyKey: String
    public var userEntryID: String
    /// 本轮用户消息原文（287 件一）：活动流水本轮行
    /// 的标题摘句素材——账本是客户端唯一握有本轮原
    /// 话的地方。旧落盘账无此字段，解码缺省 nil
    public var userText: String?
    public var submittedAt: Date
    public var stopRequested: Bool
    /// run 丢失对账累计（发送失败机制包·语义 7）：
    /// status 真查不到（404）且 transcript 无迹的
    /// 对账访问次数＋首次查不到的时刻，跨访问落盘
    /// 累计。旧口径 600s 期限只在单次调用内——run
    /// 被服务端丢失后每次访问重磨 600s、永无终局
    /// （断环 B2），账本成活账。此二字段是终局裁
    /// 决（RunLedger.missingRunIsLost）的唯一材料
    public var missingReconcileCount: Int
    public var firstMissingAt: Date?

    public init(
        threadID: String, sessionID: String, runID: String?,
        idempotencyKey: String, userEntryID: String,
        userText: String? = nil,
        submittedAt: Date, stopRequested: Bool = false,
        missingReconcileCount: Int = 0,
        firstMissingAt: Date? = nil
    ) {
        self.threadID = threadID
        self.sessionID = sessionID
        self.runID = runID
        self.idempotencyKey = idempotencyKey
        self.userEntryID = userEntryID
        self.userText = userText
        self.submittedAt = submittedAt
        self.stopRequested = stopRequested
        self.missingReconcileCount = missingReconcileCount
        self.firstMissingAt = firstMissingAt
    }

    private enum CodingKeys: String, CodingKey {
        case threadID, sessionID, runID, idempotencyKey, executionGeneration, userRowID, queueHeld, admissionStatus
        case userEntryID, userText, submittedAt, awaitingSubmitReceipt
        case stopRequested
        case pendingApprovals, pendingClarify, approvalEventSeq, missingReconcileCount, firstMissingAt
        case remainingClarifications, clarifyEventSeq, partialCursor
    }

    /// 存量落盘 JSON 无丢失累计二字段：缺键按零账
    /// 解，不许整账解码失败连坐全部未落定轮
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(
            keyedBy: CodingKeys.self
        )
        partialCursor = try container.decodeIfPresent(PartialCursor.self, forKey: .partialCursor)
        approvalEventSeq = try container.decodeIfPresent(Int.self, forKey: .approvalEventSeq)
        executionGeneration = try container.decodeIfPresent(Int.self, forKey: .executionGeneration)
        userRowID = try container.decodeIfPresent(String.self, forKey: .userRowID)
        awaitingSubmitReceipt = try container.decodeIfPresent(Bool.self, forKey: .awaitingSubmitReceipt) ?? false
        admissionStatus = try container.decodeIfPresent(String.self, forKey: .admissionStatus)
            .flatMap(AdmissionStatus.init(rawValue:))
        queueHeld = try container.decodeIfPresent(Bool.self, forKey: .queueHeld) ?? false
        pendingApprovals = try container.decodeIfPresent([PendingRunApproval].self, forKey: .pendingApprovals) ?? []
        pendingClarify = try container.decodeIfPresent(RunClarifyPrompt.self, forKey: .pendingClarify)
        remainingClarifications = try container.decodeIfPresent([RunClarifyPrompt].self, forKey: .remainingClarifications) ?? []
        clarifyEventSeq = try container.decodeIfPresent(Int.self, forKey: .clarifyEventSeq)
        threadID = try container.decode(
            String.self, forKey: .threadID
        )
        sessionID = try container.decode(
            String.self, forKey: .sessionID
        )
        runID = try container.decodeIfPresent(
            String.self, forKey: .runID
        )
        idempotencyKey = try container.decode(
            String.self, forKey: .idempotencyKey
        )
        userEntryID = try container.decode(
            String.self, forKey: .userEntryID
        )
        userText = try container.decodeIfPresent(
            String.self, forKey: .userText
        )
        submittedAt = try container.decode(
            Date.self, forKey: .submittedAt
        )
        stopRequested = try container.decodeIfPresent(
            Bool.self, forKey: .stopRequested
        ) ?? false
        missingReconcileCount = try container
            .decodeIfPresent(
                Int.self, forKey: .missingReconcileCount
            ) ?? 0
        firstMissingAt = try container.decodeIfPresent(
            Date.self, forKey: .firstMissingAt
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(
            keyedBy: CodingKeys.self
        )
        try container.encodeIfPresent(partialCursor, forKey: .partialCursor)
        try container.encodeIfPresent(approvalEventSeq, forKey: .approvalEventSeq)
        try container.encodeIfPresent(executionGeneration, forKey: .executionGeneration)
        try container.encodeIfPresent(userRowID, forKey: .userRowID)
        try container.encodeIfPresent(admissionStatus?.rawValue, forKey: .admissionStatus)
        if awaitingSubmitReceipt { try container.encode(true, forKey: .awaitingSubmitReceipt) }
        if queueHeld { try container.encode(queueHeld, forKey: .queueHeld) }
        if !pendingApprovals.isEmpty { try container.encode(pendingApprovals, forKey: .pendingApprovals) }
        try container.encodeIfPresent(pendingClarify, forKey: .pendingClarify)
        if !remainingClarifications.isEmpty { try container.encode(remainingClarifications, forKey: .remainingClarifications) }
        try container.encodeIfPresent(clarifyEventSeq, forKey: .clarifyEventSeq)
        try container.encode(threadID, forKey: .threadID)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encodeIfPresent(runID, forKey: .runID)
        try container.encode(
            idempotencyKey, forKey: .idempotencyKey
        )
        try container.encode(userEntryID, forKey: .userEntryID)
        try container.encodeIfPresent(userText, forKey: .userText)
        try container.encode(submittedAt, forKey: .submittedAt)
        try container.encode(stopRequested, forKey: .stopRequested)
        try container.encode(
            missingReconcileCount, forKey: .missingReconcileCount
        )
        try container.encodeIfPresent(
            firstMissingAt, forKey: .firstMissingAt
        )
    }
}

public enum RunLedger {
    /// §451（发送机制换代）：同线程多条并存——身份
    /// 键＝(threadID, userEntryID)。提交可先行多轮
    /// （服务端 FIFO 排班），账本逐条记各轮凭据；同
    /// 键 upsert 原位更新（提交前落账→受理后补
    /// runID 是同一条的两写，不许换位改序）。旧单
    /// 条口径（同线程只留一条、新轮覆盖旧账）随发
    /// 送互斥退役而作废；存量落盘数据同为数组、读
    /// 入天然兼容。
    public static func upsert(
        _ entries: [RunLedgerEntry], _ entry: RunLedgerEntry
    ) -> [RunLedgerEntry] {
        var next = entries
        if let index = next.firstIndex(where: {
            $0.threadID == entry.threadID
                && $0.userEntryID == entry.userEntryID
        }) {
            next[index] = entry
        } else {
            next.append(entry)
        }
        return next
    }

    /// 线程内最早一条未落定账（提交序 FIFO 头）：
    /// 恢复/对账的接管点恒取它——后条再急也不许越
    /// 过头条落定（消费按提交序，§451 App-3）
    public static func entry(
        forThreadID id: String, in entries: [RunLedgerEntry]
    ) -> RunLedgerEntry? {
        RunLedger.entries(forThreadID: id, in: entries).first
    }

    /// 线程内全部未落定账，按提交序（submittedAt）
    public static func entries(
        forThreadID id: String, in entries: [RunLedgerEntry]
    ) -> [RunLedgerEntry] {
        entries
            .filter { $0.threadID == id }
            .sorted { $0.submittedAt < $1.submittedAt }
    }

    /// 整线程清账（线程删除等全清口径才用；单轮落
    /// 定清账走 removing(userEntryID:)——多条并存
    /// 后按线程删会误清同线程其他未落定轮）
    public static func removing(
        threadID: String, from entries: [RunLedgerEntry]
    ) -> [RunLedgerEntry] {
        entries.filter { $0.threadID != threadID }
    }

    /// 单轮清账：只删本轮这一条
    public static func removing(
        userEntryID: String, from entries: [RunLedgerEntry]
    ) -> [RunLedgerEntry] {
        entries.filter { $0.userEntryID != userEntryID }
    }

    /// run 丢失终局裁决（发送失败机制包·语义 7）：
    /// 查不到的对账访问累计达 3 次，或首次查不到
    /// 距今满 24h——给「结果丢失」终局（条目落可
    /// 重发失败面、账本摘除），不许活账本无限续磨。
    /// 次数与时长双闸取或：勤访问的用户三次见分
    /// 晓，久不打开的用户 24h 后一进线程即裁决
    public static let lostRunMissingVisitLimit = 3
    public static let lostRunMissingAgeLimit: TimeInterval =
        24 * 3600

    public static func missingRunIsLost(
        missingCount: Int, firstMissingAt: Date?, now: Date
    ) -> Bool {
        if missingCount >= lostRunMissingVisitLimit {
            return true
        }
        if let firstMissingAt,
           now.timeIntervalSince(firstMissingAt)
               >= lostRunMissingAgeLimit {
            return true
        }
        return false
    }
}

// MARK: - Transcript 落定

/// 本轮在服务端 transcript 里的落定段（对账提取）：
/// 锚点＝transcript 最后一条 user 行之后的段（同会
/// 话同时至多一轮在飞，末尾 user 行必属本轮）。工
/// 具卡走 ToolCardBuilder 既有配对拼装；思考取各
/// assistant 行 reasoning_content 拼接（实测思考挂
/// 在工具调用行上、终答行常为空）；正文取段内全部
/// 非空 assistant 正文按序拼接（与直播合并成一条
/// 的现行呈现同构）；failed_turn 行＝服务端失败边
/// 界（不当答案呈现）；hidden 行不呈现。
public struct SettledRunTurn: Sendable, Equatable {
    /// 段内已有本轮产物（工具行/正文/思考/失败行任一）
    public var found: Bool
    public var toolCards: [ToolCard]
    public var reasoning: String?
    /// 每个工具步骤前的公开思考。并行工具只以首个调用为锚，汇总全文仍保留在 reasoning。
    public var reasoningByToolID: [String: String] = [:]
    public var finalText: String?
    /// 按段分条的正文（一条助理泡一段）；空＝无正文。
    /// finalText 仍为 "\n\n" 拼接，供朗读/旧调用方。
    public var finalTexts: [String]
    public struct TextOrigin: Sendable, Equatable {
        public let rowID: Int?
        public let date: Date
    }
    /// 服务端只有最终 output 时，沿用直播有序部件的
    /// 先后顺序，供本地时间线排序（2026-12-05 有序
    /// 部件重构：落定序即部件序，不再有中间排序账本）
    public mutating func applyOrderedParts(
        _ turn: OrderedTurnParts, at start: Date
    ) {
        var textDates: [Int: Date] = [:]
        var cardDates: [String: Date] = [:]
        var slot = 0
        func nextDate() -> Date {
            defer { slot += 1 }
            return start.addingTimeInterval(Double(slot) * 0.001)
        }
        for part in turn.parts {
            switch part.kind {
            case .narration, .final:
                if let index = part.segmentIndex {
                    textDates[index] = nextDate()
                }
            case .tool, .interactive:
                if let id = part.toolID {
                    cardDates[id] = nextDate()
                }
            case .thinking, .file:
                // 思考与文件不参与正文/工具卡的时刻
                // 账本：文件卡随其条目落位，不另占时序
                break
            }
        }
        textOrigins = finalTexts.enumerated().compactMap { index, text in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return TextOrigin(rowID: nil, date: textDates[index] ?? nextDate())
        }
        toolCardDates = toolCards.map { cardDates[$0.id] ?? nextDate() }
    }
    public var textOrigins: [TextOrigin] = []
    /// Only already visible text segments owned by this turn may be supplied.
    /// A transcript can still be missing the beginning, middle or end. Match
    /// complete segments in order, never a short prefix of an earlier step.
    public mutating func retainObservedPrefix(_ observed: [String], fallbackDate: Date, finalStepOnly: Bool = false) {
        guard found, !failed, !observed.isEmpty else { return }
        func key(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // A stored in-flight segment can end halfway through a card. Only
        // the prose and complete cards above that boundary were visible.
        let live = observed.map { CardFence.withoutPendingFence(in: $0) }.filter { !key($0).isEmpty }
        guard !live.isEmpty else { return }
        let keys = live.map(key)
        let original = displayTexts
        let server = original.map(key)
        if server == keys || server.joined(separator: "\n\n").hasPrefix(keys.joined(separator: "\n\n")) {
            return
        }
        // Keep server row IDs attached to the server text alone. Missing
        // client segments occupy gaps, including the gap after the last row.
        var gaps = Array(repeating: [String](), count: original.count + 1)
        var cursor = 0
        for i in server.indices where cursor < live.count {
            if let match = keys[cursor...].firstIndex(of: server[i]) {
                gaps[i].append(contentsOf: live[cursor..<match])
                cursor = match + 1
                continue
            }
            // A single transcript row may cover multiple sealed paragraphs.
            var remaining = server[i][...]
            while cursor < keys.count, remaining.hasPrefix(keys[cursor] + "\n\n") {
                remaining = remaining.dropFirst(keys[cursor].count + 2)
                cursor += 1
            }
            if cursor < keys.count, remaining == keys[cursor] {
                cursor += 1
                continue
            }
            guard i == server.count - 1, cursor < live.count else { continue }
            let last = live.count - 1
            // A divergent final snapshot can correct the open tail. It
            // cannot replace earlier, separately sealed public narration.
            if finalStepOnly || server.count == 1 || cursor > 0 || remaining.hasPrefix(keys[last]) {
                gaps[i].append(contentsOf: live[cursor..<last])
            }
            if let body = CardFence.missingBody(before: String(remaining), observed: live[last]),
               gaps[i].last.map(key) != key(body), i == 0 || server[i - 1] != key(body) {
                gaps[i].append(body)
            }
            cursor = live.count
        }
        if cursor < live.count {
            gaps[server.count].append(contentsOf: live[cursor...])
        }
        guard gaps.contains(where: { !$0.isEmpty }) else { return }
        let base = assistantRowDate ?? fallbackDate
        let toolDates = toolCardDates.compactMap { $0 }
        var texts: [String] = []
        var origins: [TextOrigin] = []
        for i in gaps.indices {
            let originalOrigin = textOrigins.indices.contains(i) ? textOrigins[i] : nil
            // If the transcript stops at a pre-tool narration the missing
            // tail belongs after the tool, and conversely for a missing intro.
            var upper = originalOrigin?.date ?? (i < server.count ? base : nil)
            var lower = origins.last?.date ?? userRowDate
            if i == 0, let next = upper, let first = toolDates.min(), first < next {
                upper = first
            } else if i == server.count, let last = toolDates.max(), last > (lower ?? .distantPast) {
                lower = last
            }
            let count = gaps[i].count
            let space = upper?.timeIntervalSince(lower ?? .distantPast) ?? 1
            let stride = min(0.001, max(0, space / Double(count + 1)))
            for (offset, text) in gaps[i].enumerated() {
                let date = upper?.addingTimeInterval(-Double(count - offset) * stride)
                    ?? (lower ?? base).addingTimeInterval(Double(offset + 1) * 0.001)
                texts.append(text)
                origins.append(.init(rowID: nil, date: date))
            }
            if i < original.count {
                texts.append(original[i])
                origins.append(originalOrigin ?? .init(rowID: original.count == 1 ? assistantRowID : nil, date: base))
            }
        }
        finalTexts = texts
        finalText = finalTexts.joined(separator: "\n\n")
        textOrigins = origins
        assistantRowID = nil
    }
    /// 落定后用户能看见的内容（正文/工具卡/附件任一）。
    /// 只有思考的段 found=true 但无可见内容：拿它落定
    /// 会清直播区、删半截、摘账本却不插任何条目——已
    /// 上屏的回复就此消失（2026-12-12 真机报）。落定
    /// 方须以此为门：无可见内容且直播已有正文时不许
    /// 落定，回对账等 transcript/状态 output 补齐。
    public var hasVisibleContent: Bool {
        !displayTexts.isEmpty || !toolCards.isEmpty
            || !attachments.isEmpty
    }

    public var displayTexts: [String] {
        let parts = finalTexts.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if parts.isEmpty, let finalText, !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [finalText]
        }
        return parts
    }

    public var failed: Bool
    /// 服务端失败边界行原文（横幅文案兜底）
    public var failureText: String?
    /// 台账 187：本轮锚点 user 行的服务端行 id（段
    /// 定位键：§451 起即入参锚行本身、无锚口径下
    /// 为末条 user 行——恒精确）：
    /// 落定点据此给本地 user 条目钉 serverRowID（反
    /// 应寻址坐标）；取不到（异常 id）为 nil
    public var userRowID: Int?
    /// 台账 187：终答正文的服务端行 id——仅当正文
    /// 恰出自段内一条 assistant 行时给出；多行拼接
    /// 成文时钉任一行都是错址，恒 nil（那类条目的
    /// 钉桩留给导入/回补路径，行被拆开落盘后各自成
    /// 条目、坐标自明）
    public var assistantRowID: Int?
    /// 总表 203／§441：本轮最终 assistant 行的选
    /// 择框载荷与行 id——提取口在段内取带 options
    /// 的最后一条 assistant 行（终态 attach 每轮
    /// 至多挂一行）；落定点据此播种本机覆盖层。
    /// 失败轮恒 nil（失败分支先行返回）
    public var options: MessageOptions?
    public var optionsRowID: Int?
    /// 服务端内联交付附件（2.6.1+：供落定时预灌 DeliveryStore）
    public var attachments: [BridgeDelivery]
    /// 0.51.2 修复（真机三报之三·消息乱序）：落定
    /// 条目的行级服务端时刻——锚点 user 行／终答
    /// 正文末行／每张工具卡各自来源行。落定据此
    /// 写 createdAt，废除旧「本地 endDate＋毫秒偏
    /// 移」重盖戳（双时钟混排正是乱序病灶）；取
    /// 不到为 nil、落定回落旧口径兜底
    public var userRowDate: Date?
    public var assistantRowDate: Date?
    public var toolCardDates: [Date?]

    public init(
        found: Bool, toolCards: [ToolCard], reasoning: String?,
        finalText: String?, failed: Bool, failureText: String?,
        userRowID: Int? = nil, assistantRowID: Int? = nil,
        options: MessageOptions? = nil, optionsRowID: Int? = nil,
        attachments: [BridgeDelivery] = [],
        userRowDate: Date? = nil, assistantRowDate: Date? = nil,
        toolCardDates: [Date?] = [],
        finalTexts: [String]? = nil
    ) {
        self.found = found
        self.toolCards = toolCards
        self.reasoning = reasoning
        self.finalText = finalText
        if let finalTexts {
            self.finalTexts = finalTexts
        } else if let finalText, !finalText.isEmpty {
            self.finalTexts = [finalText]
        } else {
            self.finalTexts = []
        }
        self.failed = failed
        self.failureText = failureText
        self.userRowID = userRowID
        self.assistantRowID = assistantRowID
        self.options = options
        self.optionsRowID = optionsRowID
        self.attachments = attachments
        self.userRowDate = userRowDate
        self.assistantRowDate = assistantRowDate
        self.toolCardDates = toolCardDates
    }

    public static let notFound = SettledRunTurn(
        found: false, toolCards: [], reasoning: nil,
        finalText: nil, failed: false, failureText: nil
    )
}

public enum RunTranscriptSettle {
    public static func settle(
        messages: [SessionMessage]
    ) -> SettledRunTurn {
        settle(messages: messages, anchorRowID: nil)
    }

    /// §451（发送机制换代）锚定提取：本轮 user 行以
    /// 服务端行 id 定位，段＝锚行之后、下一条 user
    /// 行之前——多轮已受理时，后轮的 user/assistant
    /// 行不许串进本轮段（旧「末条 user 行」锚在多
    /// 轮并存、对账迟到时必串段，本函数是其替代）。
    /// 锚已给出但 transcript 无此行＝本轮段尚未落
    /// 盘：回 .notFound 由对账重试，绝不回落末条锚
    /// （宁迟勿错）。anchorRowID 为 nil 沿旧口径
    /// （锚＝末条 user 行、段至 transcript 末尾），
    /// 供尚无服务端行 id 的调用方兼容。
    public static func settle(
        messages: [SessionMessage], anchorRowID: Int?
    ) -> SettledRunTurn {
        let messages = SessionHistoryImport.visibleTranscript(messages)
        let anchorIndex: Int
        if let anchorRowID {
            guard let index = messages.firstIndex(where: {
                $0.role == "user" && Self.rowID($0) == anchorRowID
            }) else { return .notFound }
            anchorIndex = index
        } else {
            guard let index = messages.lastIndex(
                where: { $0.role == "user" && !SessionHistoryImport.isSteerRow($0) }
            ) else { return .notFound }
            anchorIndex = index
        }
        // 忙时转向行（display_kind=steer）是本轮内的
        // 注入、不是下一轮起点——段界只认普通 user
        // 行，否则转向后的终条会被截在本轮之外丢失
        // 异步委派在主轮结束后另开自动轮。回执虽然投影为系统提示，仍是执行边界。
        let segmentEnd = messages[(anchorIndex + 1)...].firstIndex {
            ($0.role == "user" && $0.displayKind != "steer") || SessionHistoryImport.isDelegationReceipt($0)
        } ?? messages.endIndex
        // 失败边界的正文只用于错误分类。其后的补帧、重试和下一轮都不属于本次过程。
        let failedIndex = messages[(anchorIndex + 1)..<segmentEnd].firstIndex {
            $0.displayKind == "failed_turn"
        }
        let failedRow = failedIndex.map { messages[$0] }
        let segment = Array(messages[(anchorIndex + 1)..<(failedIndex ?? segmentEnd)])
        let hasTurnRows = segment.contains {
            $0.role == "assistant" || $0.role == "tool"
        }
        guard hasTurnRows || failedRow != nil else { return .notFound }

        // 工具卡与各自来源行的服务端时刻成对提取
        // （0.51.2：落定写行级时刻用，见 Settled-
        // RunTurn.toolCardDates）
        let items = ToolCardBuilder.build(from: segment)
        let reasoningByItem = SessionHistoryImport.reasoningByItem(items)
        var reasoningByToolID: [String: String] = [:]
        var seenToolIDs: Set<String> = []
        var texts: [String] = []
        var origins: [SettledRunTurn.TextOrigin] = []
        var cards: [ToolCard] = []
        var cardDates: [Date?] = []
        // 保留有效时间戳；同刻和缺时刻条目按 transcript 顺序打破平局。
        let firstDate = segment.compactMap(\.date).first ?? Date()
        var previousDate = messages[anchorIndex].date
            ?? firstDate.addingTimeInterval(-Double(items.count + 1) * 0.001)
        func nextDate(_ serverDate: Date?) -> Date {
            let minimum = Date(timeIntervalSinceReferenceDate:
                previousDate.timeIntervalSinceReferenceDate.nextUp)
            previousDate = max(serverDate ?? minimum, minimum)
            return previousDate
        }
        for (index, item) in items.enumerated() {
            switch item {
            case .message(let row):
                guard row.role == "assistant", row.displayKind != "hidden",
                      !row.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { continue }
                texts.append(row.content)
                origins.append(.init(rowID: Self.rowID(row), date: nextDate(row.date)))
            case .toolCard(let card, let date):
                cards.append(card)
                cardDates.append(nextDate(date))
                // 同一轮重用调用 ID 时无法唯一定位，保留全文，不猜挂载位置。
                if seenToolIDs.insert(card.id).inserted {
                    reasoningByToolID[card.id] = reasoningByItem[index]
                } else {
                    reasoningByToolID.removeValue(forKey: card.id)
                }
            }
        }
        let reasoningParts = segment
            .filter { $0.role == "assistant" && $0.displayKind != "hidden" }
            .map {
                ($0.reasoningContent ?? $0.reasoning ?? "")
                    .trimmingCharacters(
                        in: .whitespacesAndNewlines
                    )
            }
            .filter { !$0.isEmpty }
        let reasoning = reasoningParts.isEmpty ? nil : reasoningParts.joined(separator: "\n\n")
        if let failedRow {
            let text = failedRow.content.trimmingCharacters(in: .whitespacesAndNewlines)
            var failure = SettledRunTurn(
                found: true, toolCards: cards, reasoning: reasoning,
                finalText: nil, failed: true,
                failureText: text.isEmpty ? nil : text,
                userRowID: Self.rowID(messages[anchorIndex]),
                userRowDate: messages[anchorIndex].date,
                toolCardDates: cardDates
            )
            failure.reasoningByToolID = reasoningByToolID
            return failure
        }
        var turnAttachments: [BridgeDelivery] = []
        var seenAttachmentIDs: Set<String> = []
        for row in segment where row.role == "assistant" && row.displayKind != "hidden" {
            for att in row.attachments where seenAttachmentIDs.insert(att.id).inserted {
                turnAttachments.append(att)
            }
        }
        var textParts = texts
        let joinedBase = textParts.joined(separator: "\n\n")
        var extraFences: [String] = []
        for att in turnAttachments {
            guard let fence = CardFence.fileDeliveryText(
                deliveryID: att.id, name: att.name,
                path: att.path)
            else { continue }
            if !joinedBase.contains(att.id) {
                extraFences.append(fence)
            }
        }
        if !extraFences.isEmpty {
            textParts.append(extraFences.joined(separator: "\n"))
        }
        guard !cards.isEmpty || !textParts.isEmpty
                || !reasoningParts.isEmpty
        else { return .notFound }
        var result = SettledRunTurn(
            found: true,
            toolCards: cards,
            reasoning: reasoning,
            finalText: textParts.isEmpty
                ? nil : textParts.joined(separator: "\n\n"),
            failed: false, failureText: nil,
            userRowID: Self.rowID(messages[anchorIndex]),
            assistantRowID: origins.count == 1 ? origins[0].rowID : nil,
            options: segment.last(where: {
                $0.role == "assistant" && $0.options != nil
            })?.options,
            optionsRowID: segment.last(where: {
                $0.role == "assistant" && $0.options != nil
            }).flatMap { Self.rowID($0) },
            attachments: turnAttachments,
            userRowDate: messages[anchorIndex].date,
            // 保留末段时刻供缺少来源的合成条目回落。
            assistantRowDate: origins.last?.date,
            toolCardDates: cardDates,
            finalTexts: textParts
        )
        result.textOrigins = origins
        result.reasoningByToolID = reasoningByToolID
        return result
    }

    /// 服务端行 id 的整数形（台账 187，与 Session-
    /// HistoryImport 的钉桩口径同）：正整数才成坐标
    private static func rowID(_ message: SessionMessage) -> Int? {
        guard message.id > 0 else { return nil }
        return Int(exactly: message.id)
    }

    /// 落定对账补缺（0.36.29，题 B 自愈）：服务端存档
    /// 里有、本地线程里缺的 user 条目清单——新建旁聊
    /// 首发出现过「服务端存档完好、本地线程只剩助手
    /// 回复」的丢失（诊断定案等级中：发送/落盘/导入/
    /// 落定四链静态排除，时序缝未证死），落定时以存
    /// 档为锚自愈，不依赖先证死竞态。
    /// 匹配口径：内容（去首尾空白）＋时间窗——服务
    /// 端 user 行与本地 user 条目按时间序贪心配对，
    /// 同文重复发送（如连发两句「你好」）靠配对消耗
    /// 区分、不误补不漏补；hidden 行与空白行不作锚
    /// （与服务端读面口径同）；**只补 user**——助手
    /// 条目由 settle 段落定自理，此处永不补造
    /// 0.46.1（§116）规范形判同：比对键不再用原文——
    /// 服务端 user 行存的是网关展开全文、本地条目是
    /// 干净正文，原文永不相等会把已在场的条目判缺、
    /// 再补一份展开块进来双份并存（用户截图实证）。
    /// 两边同过 user 规范化（SessionHistoryImport.
    /// normalizedUserContent）比（干净正文＋附件路径
    /// 集）：任一侧路径集为空时只比正文（本地发送条
    /// 目不落文件路径、集恒空，不因缺记录判异），两
    /// 侧都有路径时须全等，防同文异附件错配
    public static func missingUserMessages(
        messages: [SessionMessage],
        localUserEntries: [(content: String, createdAt: Date)],
        timeWindow: TimeInterval = 600
    ) -> [SessionMessage] {
        reconcileUserMessages(
            messages: messages,
            localUserEntries: localUserEntries.map {
                (content: $0.content, createdAt: $0.createdAt,
                 filePaths: [String](), imagePaths: [String]())
            },
            timeWindow: timeWindow
        ).missing
    }

    /// 对账回填（§121 题二 a）：配上对的本地条目缺
    /// 服务端附件路径时，产出一条回填指令——App 侧
    /// 据（text=本地条目规范正文、createdAt）定位条
    /// 目，把服务端路径集写入其落盘字段。发送链已于
    /// §121 改为发送即回填，本结构管存量与导入外条
    /// 目（下一次落定对账自动补牌）
    public struct PathBackfill: Equatable {
        /// 本地条目的规范正文（去首尾空白）
        public let text: String
        /// 本地条目的创建时间（配对锚，与 App 侧传入
        /// 的 createdAt 同值）
        public let createdAt: Date
        /// 服务端条目的文件路径集（规范化 fileRefs）
        public let filePaths: [String]
        /// 服务端条目的图片路径集（规范化 imagePaths）
        public let imagePaths: [String]

        public init(
            text: String, createdAt: Date,
            filePaths: [String], imagePaths: [String]
        ) {
            self.text = text
            self.createdAt = createdAt
            self.filePaths = filePaths
            self.imagePaths = imagePaths
        }
    }

    /// 对账结果：判缺清单＋路径回填清单（互斥——回
    /// 填只对配上对的条目产出）
    public struct UserMessageReconcile {
        public let missing: [SessionMessage]
        public let pathBackfills: [PathBackfill]

        public init(
            missing: [SessionMessage],
            pathBackfills: [PathBackfill]
        ) {
            self.missing = missing
            self.pathBackfills = pathBackfills
        }
    }

    /// 落定对账全量版（§121）：判同口径与 missing-
    /// UserMessages 完全一致（规范形正文＋路径集＋
    /// 时间窗、贪心配对消耗），两点扩围——①本地条
    /// 目已落盘的附件路径（filePaths/imagePaths 入
    /// 参）并入配对路径集：发送回填后本地与服务端
    /// 路径全等、配对更严（同文异附件双非空仍判
    /// 异、不错配）；②配上对但本地缺服务端路径时
    /// 产出 PathBackfill（本地已全持有则不产出）
    public static func reconcileUserMessages(
        messages: [SessionMessage],
        localUserEntries: [(
            content: String, createdAt: Date,
            filePaths: [String], imagePaths: [String]
        )],
        timeWindow: TimeInterval = 600
    ) -> UserMessageReconcile {
        pairUserMessages(
            messages: messages,
            localUserEntries: localUserEntries,
            timeWindow: timeWindow
        ) { _, _ in }
    }

    /// §451：配对图——本地条目下标（入参序位）→ 服
    /// 务端 user 行 id。与 reconcileUserMessages 共
    /// 用同一贪心配对回路（pairUserMessages），判同
    /// 口径逐字一致：落定提取改锚时 App 凭本地条目
    /// 查本轮 user 行 id（条目 serverRowID 尚未回填
    /// 时的解析路）。配不上（服务端尚无此行）即无键。
    public static func pairedRowIDs(
        messages: [SessionMessage],
        localUserEntries: [(
            content: String, createdAt: Date,
            filePaths: [String], imagePaths: [String]
        )],
        timeWindow: TimeInterval = 600
    ) -> [Int: Int] {
        var result: [Int: Int] = [:]
        _ = pairUserMessages(
            messages: messages,
            localUserEntries: localUserEntries,
            timeWindow: timeWindow
        ) { localIndex, server in
            if let rowID = Self.rowID(server) {
                result[localIndex] = rowID
            }
        }
        return result
    }

    /// 贪心配对回路本体：服务端 user 行（滤隐藏/
    /// 空文）按 transcript 序，本地条目按时间序逐
    /// 条配对（规范化正文全等＋路径集规则＋时间窗
    /// 内）。产出缺行与路径回填（对账口径），每配
    /// 上一对回调 onPair（本地入参序位，服务端行）。
    private static func pairUserMessages(
        messages: [SessionMessage],
        localUserEntries: [(
            content: String, createdAt: Date,
            filePaths: [String], imagePaths: [String]
        )],
        timeWindow: TimeInterval,
        onPair: (Int, SessionMessage) -> Void
    ) -> UserMessageReconcile {
        let serverUsers = messages.filter {
            $0.role == "user" && $0.displayKind != "steer"
                && SessionHistoryImport.isVisibleMessage($0)
                && !$0.content.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).isEmpty
        }
        var locals = localUserEntries.enumerated().map {
            offset, entry in
            let normalized = SessionHistoryImport
                .normalizedUserContent(entry.content)
            return (
                text: normalized.text.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ),
                paths: Set(normalized.allPaths)
                    .union(entry.filePaths)
                    .union(entry.imagePaths),
                filePaths: Set(normalized.fileRefs)
                    .union(entry.filePaths),
                imagePaths: Set(normalized.imagePaths)
                    .union(entry.imagePaths),
                createdAt: entry.createdAt,
                originalIndex: offset
            )
        }.sorted { $0.createdAt < $1.createdAt }
        var missing: [SessionMessage] = []
        var backfills: [PathBackfill] = []
        for server in serverUsers {
            let normalized = SessionHistoryImport
                .normalizedUserContent(server.content)
            let serverText = normalized.text.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            let serverPaths = Set(normalized.allPaths)
            let pairedIndex = locals.firstIndex { local in
                guard local.text == serverText else {
                    return false
                }
                guard serverPaths.isEmpty || local.paths.isEmpty
                        || serverPaths == local.paths
                else { return false }
                guard let serverDate = server.date else {
                    return true
                }
                return abs(
                    local.createdAt.timeIntervalSince(serverDate)
                ) <= timeWindow
            }
            if let pairedIndex {
                let local = locals.remove(at: pairedIndex)
                onPair(local.originalIndex, server)
                // 配上对：服务端路径本地未全持有才回填
                // （fileRefs/imagePaths 分开核，任一缺
                // 即整条产出，App 侧按字段各自补缺）
                if !Set(normalized.fileRefs)
                        .isSubset(of: local.filePaths)
                    || !Set(normalized.imagePaths)
                        .isSubset(of: local.imagePaths) {
                    backfills.append(PathBackfill(
                        text: local.text,
                        createdAt: local.createdAt,
                        filePaths: normalized.fileRefs,
                        imagePaths: normalized.imagePaths
                    ))
                }
            } else {
                missing.append(server)
            }
        }
        return UserMessageReconcile(
            missing: missing, pathBackfills: backfills
        )
    }
}
