import Foundation

/// 一轮运行的可信状态单源（2026-12-12 先生亲审
/// 定版）：发送/排队/运行/等待批准/断线待确认/
/// 停止/终态只此一处派生，WS 直播、HTTP 首轮、
/// 补帧、历史四路同读。旧口径把对账中/结果未知
/// 一律报「思考中」＝误报，整删：思考文案只许在
/// 真有思考部件在跑时出现。
public enum TurnRunState: Equatable, Sendable {
    case sending
    case queued
    case running
    case thinking
    case toolRunning
    case waitingApproval
    case disconnectedPendingConfirm
    case stopping
    case terminal(Terminal)

    public enum Terminal: Equatable, Sendable {
        case completed
        case failed
        case stopped
    }

    public var label: String {
        switch self {
        case .sending: return "发送中"
        case .queued: return "排队中"
        case .running: return "运行中"
        case .thinking: return "思考中"
        case .toolRunning: return "工具运行中"
        case .waitingApproval: return "等待批准"
        case .disconnectedPendingConfirm:
            return "断线待确认"
        case .stopping: return "正在停止"
        case .terminal(.completed): return "已完成"
        case .terminal(.failed): return "已失败"
        case .terminal(.stopped): return "已停止"
        }
    }

    /// 终态只认服务端确认：本地发出停止只进
    /// .stopping，.terminal(.stopped) 须终态证据。
    public var isTerminal: Bool {
        if case .terminal = self { return true }
        return false
    }

    /// 派生入参全是事实，不许拿本地残留冒充：
    /// phase＝RunTurnStateMachine 相位；activity＝
    /// 有序部件派生活动；hasApproval＝待批请求在场；
    /// queued＝发件箱排队事实。
    public static func derive(
        phase: RunTurnPhase?,
        activity: TurnActivity,
        hasApproval: Bool,
        queued: Bool = false
    ) -> TurnRunState? {
        if hasApproval {
            return .waitingApproval
        }
        switch phase {
        case .submitting:
            return queued ? .queued : .sending
        case .generating(let stopping):
            if stopping { return .stopping }
            switch activity {
            case .thinking:
                return .thinking
            case .tool:
                return .toolRunning
            case .replying, .phase, .none:
                return .running
            }
        case .unknown, .reconciling:
            return .disconnectedPendingConfirm
        case .finished:
            return .terminal(.completed)
        case .failed:
            return .terminal(.failed)
        case .cancelled:
            return .terminal(.stopped)
        case nil:
            return queued ? .queued : nil
        }
    }
}

/// 一轮计时分账（2026-12-12 先生亲审）：排队、
/// 模型运行、思考、整轮四数分开记，不许拿整轮
/// 耗时冒充思考时长（无工具历史旧口径病根）。
public struct TurnTiming: Equatable, Sendable {
    public var queuedAt: TimeInterval?
    public var acceptedAt: TimeInterval?
    public var firstVisibleAt: TimeInterval?
    public var finishedAt: TimeInterval?
    /// 思考部件区间和（OrderedTurnParts 单源）
    public var thinkingSeconds: Double?

    public init(
        queuedAt: TimeInterval? = nil,
        acceptedAt: TimeInterval? = nil,
        firstVisibleAt: TimeInterval? = nil,
        finishedAt: TimeInterval? = nil,
        thinkingSeconds: Double? = nil
    ) {
        self.queuedAt = queuedAt
        self.acceptedAt = acceptedAt
        self.firstVisibleAt = firstVisibleAt
        self.finishedAt = finishedAt
        self.thinkingSeconds = thinkingSeconds
    }

    private func span(
        _ from: TimeInterval?, _ to: TimeInterval?
    ) -> Double? {
        guard let from, let to, to >= from else {
            return nil
        }
        return to - from
    }

    /// 排队：入队→受理
    public var queueSeconds: Double? {
        span(queuedAt, acceptedAt)
    }

    /// 模型运行：受理→终局
    public var modelRunningSeconds: Double? {
        span(acceptedAt, finishedAt)
    }

    /// 整轮：入队→终局
    public var turnSeconds: Double? {
        span(queuedAt, finishedAt)
    }

    /// 发送→受理延迟（探针口径一）
    public var acceptLatency: Double? {
        queueSeconds
    }

    /// 发送→首个可见输出（探针口径二）
    public var firstVisibleLatency: Double? {
        span(queuedAt, firstVisibleAt)
    }

    /// 发送→结束（探针口径三）
    public var finishLatency: Double? {
        turnSeconds
    }
}

/// 延迟分布（探针多轮出表用）：只报分布不报
/// 平均冒充——p50/p90/p99/max＋样本数。真机
/// 终判留先生，本型只保证口径可复算。
public struct LatencyDistribution: Equatable, Sendable {
    public let count: Int
    public let p50: Double
    public let p90: Double
    public let p99: Double
    public let max: Double

    public init?(samples: [Double]) {
        let sorted = samples.filter { $0 >= 0 }.sorted()
        guard !sorted.isEmpty else { return nil }
        count = sorted.count
        func percentile(_ p: Double) -> Double {
            let rank = Int(
                (p * Double(sorted.count)).rounded(.up)
            )
            return sorted[Swift.min(Swift.max(rank, 1), sorted.count) - 1]
        }
        p50 = percentile(0.50)
        p90 = percentile(0.90)
        p99 = percentile(0.99)
        max = sorted[sorted.count - 1]
    }
}

/// 思考展示分类（2026-12-12 先生亲审）：可展示
/// 摘要／工具事件／最终答案三类分开；无摘要不
/// 直接展示原文，原文只走「查看原文」二级入口
/// （322 口径）。不假设每模型同数据：无 reasoning
/// 的轮次不出思考行。
public enum ThoughtDisplayPolicy: Equatable, Sendable {
    /// 直播期占位（不露原文）
    case livePlaceholder
    /// 有服务端摘要：显摘要节
    case summary
    /// 无摘要：原文收二级入口
    case rawBehindToggle
    /// 本轮无思考数据：不出行
    case none

    public static func decide(
        isLive: Bool,
        hasSummary: Bool,
        hasRawThought: Bool
    ) -> ThoughtDisplayPolicy {
        if isLive {
            return hasRawThought || hasSummary
                ? .livePlaceholder : .none
        }
        if hasSummary { return .summary }
        return hasRawThought ? .rawBehindToggle : .none
    }
}

/// 深度档后端支持集（照 Hermes
/// VALID_REASONING_EFFORTS：none 为关，
/// minimal…ultra 七档）。本机已选与服务器已
/// 生效分开记，同步回执不等于生效核验。
public enum ReasoningEffortSyncState: Equatable, Sendable {
    /// 本机已选，未同步
    case localSelected
    case syncing
    /// 服务端已收同步请求，生效未回读核验
    case syncAcceptedUnverified
    case syncFailed(String)

    public var label: String {
        switch self {
        case .localSelected:
            return "本机已选，未同步服务器"
        case .syncing:
            return "正在同步服务器"
        case .syncAcceptedUnverified:
            return "已同步服务器，生效待核验"
        case .syncFailed(let message):
            return "已保存在本机，服务端同步失败：\(message)"
        }
    }
}
