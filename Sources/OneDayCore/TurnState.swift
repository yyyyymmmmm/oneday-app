import Foundation

/// 用户轮次的排队、执行、等待输入、对账及终止状态。
public enum TurnPhase: String, Codable, Equatable, Sendable {
    case queued
    case running
    case waitingApproval
    case waitingChoice
    case reconciling
    case unknown
    case stopping
    case finished
    case failed
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .finished, .failed, .cancelled: return true
        default: return false
        }
    }
}

public struct TurnState: Codable, Equatable, Sendable {
    public var phase: TurnPhase
    public var queuedAt: Date?
    public var runStartedAt: Date?
    public var finishedAt: Date?
    /// 自动重试记账（旧重试账并入）
    public var retry: TurnRetryState

    public init(
        phase: TurnPhase = .queued,
        queuedAt: Date? = nil,
        runStartedAt: Date? = nil,
        finishedAt: Date? = nil,
        retry: TurnRetryState = TurnRetryState()
    ) {
        self.phase = phase
        self.queuedAt = queuedAt
        self.runStartedAt = runStartedAt
        self.finishedAt = finishedAt
        self.retry = retry
    }

    /// 排队耗时：入队→模型开跑；未开跑以 now 计
    public func queueSeconds(now: Date) -> TimeInterval? {
        guard let queuedAt else { return nil }
        return max(0, (runStartedAt ?? now)
            .timeIntervalSince(queuedAt))
    }

    /// 模型运行耗时：开跑→终局；未终局以 now 计
    public func modelSeconds(now: Date) -> TimeInterval? {
        guard let runStartedAt else { return nil }
        return max(0, (finishedAt ?? now)
            .timeIntervalSince(runStartedAt))
    }

    /// 整轮耗时：入队→终局；未终局以 now 计
    public func totalSeconds(now: Date) -> TimeInterval? {
        guard let queuedAt else { return nil }
        return max(0, (finishedAt ?? now)
            .timeIntervalSince(queuedAt))
    }

    /// 状态文案单派生（全 App 唯一口径）：「思考中」
    /// 只许模型真在跑且思考活跃时出现——对账中、未
    /// 知态、等待批准/选择、排队、停止一律各报其
    /// 实，绝不误报思考。工具短语由调用方在 running
    /// 且非思考时叠加，不改本派生。
    public func statusText(reasoningActive: Bool = false) -> String? {
        switch phase {
        case .queued: return "排队中"
        case .running: return reasoningActive ? "思考中" : "处理中"
        case .waitingApproval: return "等待批准"
        case .waitingChoice: return "等待选择"
        case .reconciling: return "对账中"
        case .unknown: return "状态确认中"
        case .stopping: return "正在停止"
        case .finished, .failed, .cancelled: return nil
        }
    }

    /// 相位推进（计时同点落账）：开跑记 runStartedAt
    /// （只记首次），终局记 finishedAt 。
    public mutating func advance(
        to next: TurnPhase, at date: Date
    ) {
        if queuedAt == nil, next == .queued {
            queuedAt = date
        }
        if next == .running, runStartedAt == nil {
            runStartedAt = date
            if queuedAt == nil { queuedAt = date }
        }
        if next.isTerminal {
            finishedAt = date
        }
        phase = next
    }

    /// 本账是否已无任何待办（可整条摘除）：终态、无
    /// 重试账空白
    public var isEmpty: Bool {
        phase.isTerminal
            && retry.attempts == 0
            && retry.lastFailureKind == nil
            && !retry.manualOnly
    }
}
