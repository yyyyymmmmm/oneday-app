import Foundation

/// 聊天内核1期事件归约同入口（2026-12-12）：WS 实
/// 时、HTTP 首轮、断线补帧、历史回读的直播事件只
/// 许经本入口进 OrderedTurnParts 一本部件账——旧
/// 双 fold（影子 SegmentReducer 直播写-only＋部件
/// 账）整删，直播不再有第二套在算。
///
/// reasoning 两路分家（旧同进替换入口互相覆盖）：
/// - reasoningDelta：增量累加进运行中思考部件；
/// - reasoningAvailable：整块快照对账本步思考（替
///   换本步、排正文前），不累加、不覆盖别步。
/// 摘要/工具/最终答案分开：思考原文只进思考部件，
/// 落定呈现只读服务端摘要（无摘要不摊原文，见
/// ThinkingSummary 契约）；工具只进工具部件；正文
/// 增量只进文本部件，interim 全文替换本步旁白。
public struct TurnEventReducer: Equatable, Sendable {
    /// 部件账本体（直播容器桥接读写；事件只许经 apply 进）
    public var parts = OrderedTurnParts()
    /// 本轮思考是否已活跃（首个非空 reasoning 事件）
    public private(set) var reasoningActive = false
    private var lastDeltaSegment: Int?

    public init() {}

    public mutating func reset() {
        parts.reset()
        reasoningActive = false
        lastDeltaSegment = nil
    }

    /// 归约副作用：呈现层（短语/工具栈/落定）只读它，
    /// 不再自己 switch 事件改部件账
    public enum Effect: Equatable, Sendable {
        case none
        case textGrew
        case structureChanged
        case reasoning
        case toolStarted(id: String, name: String, preview: String)
        case toolCompleted(
            id: String, name: String, preview: String, failed: Bool)
        case terminal(kind: RunStatusKind, output: String?)
        case approval(RunApprovalPrompt)
        case approvalDone(requestID: String?, choice: String?)
        case clarify(RunClarifyPrompt)
        case clarifyDone
        case file(FilePart)
    }

    @discardableResult
    public mutating func apply(
        _ envelope: RunEventEnvelope, now: TimeInterval
    ) -> Effect {
        switch envelope.event {
        case .contentDelta(let delta):
            guard !delta.isEmpty else { return .none }
            if let seg = envelope.deltaSegment {
                if let last = lastDeltaSegment, seg != last {
                    _ = parts.sealCurrentText(now: now)
                }
                lastDeltaSegment = seg
            }
            parts.appendTextDelta(
                delta, now: now, phase: envelope.textPhase,
                offset: envelope.deltaOffset)
            return .textGrew
        case .interim(let text):
            parts.applyInterim(text, now: now)
            return .structureChanged
        case .interimBoundary:
            _ = parts.sealCurrentText(now: now)
            return .structureChanged
        case .reasoningDelta(let text):
            guard !text.isEmpty else { return .none }
            reasoningActive = true
            parts.appendThinking(text, now: now)
            return .reasoning
        case .reasoningAvailable(let text):
            guard !text.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty
            else { return .none }
            reasoningActive = true
            parts.applyStepReasoning(text, now: now)
            return .reasoning
        case .toolStarted(let id, let name, let preview):
            return .toolStarted(id: id, name: name, preview: preview)
        case .toolCompleted(let id, let name, let preview, let failed):
            return .toolCompleted(
                id: id, name: name, preview: preview, failed: failed)
        case .approvalRequest(let prompt):
            return .approval(prompt)
        case .approvalResponded(let requestID, let choice):
            return .approvalDone(requestID: requestID, choice: choice)
        case .clarifyRequest(let prompt):
            return .clarify(prompt)
        case .clarifyResponded:
            return .clarifyDone
        case .filePart(let part):
            parts.appendFile(part, now: now)
            return .file(part)
        case .terminal(let kind, let output):
            if kind == .completed {
                if let output, !output.isEmpty {
                    parts.applyTerminalOutput(output, now: now)
                }
                parts.settle(now: now)
            } else {
                parts.closeAll(now: now)
            }
            return .terminal(kind: kind, output: output)
        case .other:
            return .none
        }
    }

    /// HTTP 首轮事件同入口：首轮 SSE 先译成本入口的
    /// envelope 再归约，不另开 fold。reasoning 文本
    /// 不再丢弃（旧口径只置思考起点、原文全丢）。
    @discardableResult
    public mutating func applyFirstTurn(
        _ event: APIFirstTurnEvent, now: TimeInterval
    ) -> Effect {
        switch event {
        case .reasoningDelta(let text):
            return apply(
                RunEventEnvelope(
                    seq: nil, event: .reasoningDelta(text)),
                now: now)
        case .reasoningAvailable(let text):
            return apply(
                RunEventEnvelope(
                    seq: nil, event: .reasoningAvailable(text)),
                now: now)
        case .delta(let text), .commentary(let text):
            return apply(
                RunEventEnvelope(
                    seq: nil, event: .contentDelta(text)),
                now: now)
        case .accepted, .toolProgress, .completed,
             .failed, .runFailed, .done, .ignored:
            return .none
        }
    }
}
