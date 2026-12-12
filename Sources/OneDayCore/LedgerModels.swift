import Foundation

/// 中枢活动的显示模型。应用层将本机执行证据和 Dashboard 插件记录映射为 LedgerItem。

// MARK: - 时刻归一

public enum LedgerTime {
    /// epoch 秒归一：桥内时间戳本为 epoch 秒（float），
    /// 防御外来面混入毫秒级数值（>1e11 判毫秒，与桥
    /// 侧 _ledger_norm_ts 的阈值同值）
    public static func normalize(_ value: Double) -> Double {
        value > 1e11 ? value / 1000 : value
    }
}

// MARK: - 状态／类别／来源

/// 台账七态（规格 §3.1）：queued 排队／running 进行
/// 中／blocked_approval 待审批阻塞／completed 完成
/// ／failed 失败／cancelled 已取消／stale 失联待核。
/// 未知原文落 .other 保留，不许解码失败整表丢弃
public enum LedgerStatus: Equatable, Sendable {
    case queued
    case running
    case blockedApproval
    case completed
    case failed
    case cancelled
    case stale
    case other(String)

    public init(rawValue: String?) {
        switch rawValue {
        case "queued": self = .queued
        case "running": self = .running
        case "blocked_approval": self = .blockedApproval
        case "completed": self = .completed
        case "failed": self = .failed
        case "cancelled": self = .cancelled
        case "stale": self = .stale
        default: self = .other(rawValue ?? "")
        }
    }

    public var rawValue: String {
        switch self {
        case .queued: return "queued"
        case .running: return "running"
        case .blockedApproval: return "blocked_approval"
        case .completed: return "completed"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        case .stale: return "stale"
        case .other(let raw): return raw
        }
    }

    /// 活跃态：还在干／在等／在排——图标与已耗时通道
    /// 的判据（stale 是可逆非终态、单独成类不算活跃：
    /// 它已停转，见 §2.4）
    public var isActive: Bool {
        switch self {
        case .queued, .running, .blockedApproval: return true
        default: return false
        }
    }

    /// 终态（不可逆，除对账以更强证据纠正）
    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled, .other("interrupted"): return true
        default: return false
        }
    }
}

/// 条目类别（规格 §5.1 kind）
public enum LedgerKind: Equatable, Sendable {
    case run
    case kanban
    case job
    case approval
    case device
    /// 监测变化（§217 枢纽收段新增）：A-05 台账单流
    /// 起由服务端台账直供（伴生采集器监测源，见
    /// LedgerMonitorChange 的 id 契约）；此前客户端合
    /// 成（LedgerMonitorSynthesis）已退役
    case monitor
    case other(String)

    public init(rawValue: String?) {
        switch rawValue {
        case "run": self = .run
        case "kanban": self = .kanban
        case "job": self = .job
        case "approval": self = .approval
        case "device": self = .device
        case "monitor": self = .monitor
        default: self = .other(rawValue ?? "")
        }
    }

    public var rawValue: String {
        switch self {
        case .run: return "run"
        case .kanban: return "kanban"
        case .job: return "job"
        case .approval: return "approval"
        case .device: return "device"
        case .monitor: return "monitor"
        case .other(let raw): return raw
        }
    }
}

/// 监测变化条目的 id 契约（A-05 台账单流）：服务端
/// 台账直供的 kind=monitor 条目，id 恒为
/// `monitor-change:<变化 id>`，与服务端条目 id 空间
/// （run:/task:/appr:/job:）不相撞。两个消费点靠它：
/// 通知深链聚焦按 itemID(changeID:) 换算落点；详情
/// 分发按 isMonitorChange 识别「不走台账详情面」
/// （监测条目的详情本体是监测详情）。§217 的客户
/// 端合成（LedgerMonitorSynthesis）退役后，本契约
/// 是该 id 式的唯一持有处；条目本体由伴生
/// _ledger_monitor_item 按同式产出（字段真源在彼）
public enum LedgerMonitorChange {
    public static let itemIDPrefix = "monitor-change:"

    public static func itemID(changeID: String) -> String {
        itemIDPrefix + changeID
    }

    public static func isMonitorChange(itemID: String) -> Bool {
        itemID.hasPrefix(itemIDPrefix)
    }
}

/// 条目来源（规格 §5.1 source）
public enum LedgerSource: Equatable, Sendable {
    case app
    case dashboard
    case cron
    case api
    case bridge
    case device
    case other(String)

    public init(rawValue: String?) {
        switch rawValue {
        case "app": self = .app
        case "dashboard": self = .dashboard
        case "cron": self = .cron
        case "api": self = .api
        case "bridge": self = .bridge
        case "device": self = .device
        default: self = .other(rawValue ?? "")
        }
    }

    public var rawValue: String {
        switch self {
        case .app: return "app"
        case .dashboard: return "dashboard"
        case .cron: return "cron"
        case .api: return "api"
        case .bridge: return "bridge"
        case .device: return "device"
        case .other(let raw): return raw
        }
    }
}

// MARK: - 条目部件

/// 下钻目标（桥侧恒为 {kind, targetId}；kind 取值
/// session／kanban／approval／device 等，原文保留）
public struct LedgerLink: Equatable, Sendable {
    public let kind: String
    public let targetId: String

    public init(kind: String, targetId: String) {
        self.kind = kind
        self.targetId = targetId
    }
}

/// 失败／取消原因（规格 §4.4）：category 是桥侧已
/// 分类的六类之一（上游出错／超时／被审批中止／
/// 用户停止／执行被打断／原因未明），excerpt 是原
/// 始错误摘录（桥侧 ≤160 字）。客户端不二次分类
public struct LedgerFailReason: Equatable, Sendable {
    public let category: String
    public let excerpt: String?

    public init(category: String, excerpt: String?) {
        self.category = category
        self.excerpt = excerpt
    }
}

/// 状态变迁流水一行（详情面）：from 为 nil 是建账行；
/// corrected＝对账纠正、conflict＝弱证据冲突被拒留痕
public struct LedgerHistoryEntry: Equatable, Sendable {
    public let at: Double
    public let from: String?
    public let to: String?
    public let by: String?
    public let note: String?
    public let corrected: Bool
    public let conflict: Bool

    public init(
        at: Double, from: String?, to: String?, by: String?,
        note: String?, corrected: Bool, conflict: Bool
    ) {
        self.at = at
        self.from = from
        self.to = to
        self.by = by
        self.note = note
        self.corrected = corrected
        self.conflict = conflict
    }
}

// MARK: - 条目

public struct LedgerItem: Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: LedgerKind
    public let source: LedgerSource
    public let title: String
    /// 标题来源原文（server_llm／user_excerpt／
    /// job_name／task_title／record_excerpt／fallback）
    public let titleSource: String
    /// 人话标题（服务端生成，客户端优先渲染；缺省时
    /// 回退 title 原样）
    public let titleHuman: String?
    /// 人话摘要（<=120 字，服务端生成；缺省时回退现
    /// 行 rowParts 拼装副题）
    public let summary: String?
    public let status: LedgerStatus
    /// epoch 秒（已归一）
    public let startedAt: Double
    public let endedAt: Double?
    public let lastEvidenceAt: Double?
    /// 记账来源原文（reported／bridge_self／reconciled）
    public let origin: String
    public let link: LedgerLink?
    /// 子计数原典（toolCalls／subTasks 等）：桥侧拿
    /// 不到时整段缺省——缺省即不显示，不填 0 冒充
    public let counts: [String: Int]
    public let failReason: LedgerFailReason?
    /// 证据迟滞标（§2.4：45 秒无新证据，状态不变只标龄）
    public let evidenceLagging: Bool
    /// 账内序（增量游标的对账位）
    public let lastSeq: Int
    public let sessionId: String?
    public let runId: String?
    public let correctedBy: String?
    /// 仅详情面带（列表面桥侧剥除）
    public let history: [LedgerHistoryEntry]
    /// Optional summary from the underlying receipt.
    public let detailSummary: String?

    /// 内部系统任务判定（§名下状态行改造 2026-11-26 定规）：
    /// 动态调研/内部系统流程等不进活动流水——按标题特征判别
    /// （含"动态"/"调研"关键词且来源为 bridge/cron 的条目）；
    /// 另：Hermes 标题员/短语员等辅助会话 prompt 泄漏也不进流水。
    public var isInternalSystemTask: Bool {
        // 定时任务本体即内部系统任务（2026-11-26 定
        // 版）：不进活动流水，与标题关键词无关
        if source == .cron {
            return true
        }
        if SessionTitleSanitizer.looksLikeInternalPrompt(title) {
            return true
        }
        if let titleHuman, SessionTitleSanitizer.looksLikeInternalPrompt(titleHuman) {
            return true
        }
        let keywords = ["动态", "调研"]
        let matchesKeyword = keywords.contains { title.contains($0) }
            || (titleHuman.map { humanTitle in
                keywords.contains { humanTitle.contains($0) }
            } ?? false)
        let isSystemSource = source == .bridge || source == .cron
        return matchesKeyword && isSystemSource
    }

    public init(
        id: String, kind: LedgerKind, source: LedgerSource,
        title: String, titleSource: String,
        titleHuman: String? = nil, summary: String? = nil,
        status: LedgerStatus,
        startedAt: Double, endedAt: Double?,
        lastEvidenceAt: Double?, origin: String,
        link: LedgerLink?, counts: [String: Int],
        failReason: LedgerFailReason?, evidenceLagging: Bool,
        lastSeq: Int, sessionId: String?, runId: String?,
        correctedBy: String?, history: [LedgerHistoryEntry],
        detailSummary: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.source = source
        self.title = title
        self.titleSource = titleSource
        self.titleHuman = titleHuman
        self.summary = summary
        self.status = status
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.lastEvidenceAt = lastEvidenceAt
        self.origin = origin
        self.link = link
        self.counts = counts
        self.failReason = failReason
        self.evidenceLagging = evidenceLagging
        self.lastSeq = lastSeq
        self.sessionId = sessionId
        self.runId = runId
        self.correctedBy = correctedBy
        self.history = history
        self.detailSummary = detailSummary
    }

    /// 工具调用子计数（缺省 nil＝未结算，不显示）
    public var toolCalls: Int? { counts["toolCalls"] }
    /// 子任务子计数（缺省 nil＝未结算，不显示）
    public var subTasks: Int? { counts["subTasks"] }
    /// 是否对账补记条目（列表面小标「补记」的判据）
    public var isReconciled: Bool { origin == "reconciled" }
}

// MARK: - 计数摘要

/// 活动计数摘要。
public struct LedgerSummary: Equatable, Sendable {
    /// 正在进行（queued＋running，桥侧口径；待审批
    /// 不混入，见规格 §4.2）
    public let inProgress: Int
    public let blockedApproval: Int
    public let stale: Int
    public let todayCompleted: Int
    public let todayFailed: Int
    public let todayCancelled: Int
    public let total: Int
    public let byStatus: [String: Int]
    /// 台账降级（事件账损坏隔离中）——仅 summary 面带
    public let degraded: Bool
    public let collectorHeartbeatAt: Double?
    public let ledgerUpdatedAt: Double?
    public let serverNow: Double?
    /// 采集器最后一轮对账时刻（仅 summary 面带）
    public let collectorLastRunAt: Double?

    public init(
        inProgress: Int, blockedApproval: Int, stale: Int,
        todayCompleted: Int, todayFailed: Int,
        todayCancelled: Int, total: Int,
        byStatus: [String: Int], degraded: Bool,
        collectorHeartbeatAt: Double?,
        ledgerUpdatedAt: Double?, serverNow: Double?,
        collectorLastRunAt: Double?
    ) {
        self.inProgress = inProgress
        self.blockedApproval = blockedApproval
        self.stale = stale
        self.todayCompleted = todayCompleted
        self.todayFailed = todayFailed
        self.todayCancelled = todayCancelled
        self.total = total
        self.byStatus = byStatus
        self.degraded = degraded
        self.collectorHeartbeatAt = collectorHeartbeatAt
        self.ledgerUpdatedAt = ledgerUpdatedAt
        self.serverNow = serverNow
        self.collectorLastRunAt = collectorLastRunAt
    }
}

/// 混合活动列表的存储快照。
public struct LedgerListResponse: Equatable, Sendable {
    public let items: [LedgerItem]
    public let snapshotSeq: Int
    public let ledgerUpdatedAt: Double?
    public let collectorHeartbeatAt: Double?
    public let serverNow: Double?
    public let counts: LedgerSummary?

    public init(
        items: [LedgerItem], snapshotSeq: Int,
        ledgerUpdatedAt: Double?,
        collectorHeartbeatAt: Double?, serverNow: Double?,
        counts: LedgerSummary?
    ) {
        self.items = items
        self.snapshotSeq = snapshotSeq
        self.ledgerUpdatedAt = ledgerUpdatedAt
        self.collectorHeartbeatAt = collectorHeartbeatAt
        self.serverNow = serverNow
        self.counts = counts
    }
}

// MARK: - 宽容解码底座

/// 动态键容器：同一字段多键候选（camelCase 为桥侧
/// 正形，snake_case 为防御候选）取第一个命中的
private struct LedgerAnyKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil

    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private func ledgerContainer(
    _ decoder: Decoder
) throws -> KeyedDecodingContainer<LedgerAnyKey> {
    try decoder.container(keyedBy: LedgerAnyKey.self)
}

private func ledgerString(
    _ container: KeyedDecodingContainer<LedgerAnyKey>,
    _ keys: [String]
) -> String? {
    for key in keys {
        if let value = try? container.decode(
            String.self, forKey: LedgerAnyKey(key)
        ) {
            return value
        }
    }
    return nil
}

private func ledgerDouble(
    _ container: KeyedDecodingContainer<LedgerAnyKey>,
    _ keys: [String]
) -> Double? {
    for key in keys {
        if let value = try? container.decode(
            Double.self, forKey: LedgerAnyKey(key)
        ) {
            return value
        }
        if let value = try? container.decode(
            Int.self, forKey: LedgerAnyKey(key)
        ) {
            return Double(value)
        }
    }
    return nil
}

private func ledgerInt(
    _ container: KeyedDecodingContainer<LedgerAnyKey>,
    _ keys: [String]
) -> Int? {
    for key in keys {
        if let value = try? container.decode(
            Int.self, forKey: LedgerAnyKey(key)
        ) {
            return value
        }
        if let value = try? container.decode(
            Double.self, forKey: LedgerAnyKey(key)
        ) {
            return Int(value)
        }
    }
    return nil
}

private func ledgerBool(
    _ container: KeyedDecodingContainer<LedgerAnyKey>,
    _ keys: [String]
) -> Bool? {
    for key in keys {
        if let value = try? container.decode(
            Bool.self, forKey: LedgerAnyKey(key)
        ) {
            return value
        }
    }
    return nil
}

private func ledgerEpoch(
    _ container: KeyedDecodingContainer<LedgerAnyKey>,
    _ keys: [String]
) -> Double? {
    ledgerDouble(container, keys).map(LedgerTime.normalize)
}

// MARK: - Decodable 实现

extension LedgerLink: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try ledgerContainer(decoder)
        kind = ledgerString(container, ["kind", "type"]) ?? ""
        targetId = ledgerString(
            container, ["targetId", "target_id", "id"]
        ) ?? ""
    }
}

extension LedgerFailReason: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try ledgerContainer(decoder)
        let raw = ledgerString(container, ["category"]) ?? ""
        category = raw.isEmpty ? "原因未明" : raw
        excerpt = ledgerString(container, ["excerpt"])
    }
}

extension LedgerHistoryEntry: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try ledgerContainer(decoder)
        at = ledgerEpoch(container, ["at"]) ?? 0
        from = ledgerString(container, ["from"])
        to = ledgerString(container, ["to"])
        by = ledgerString(container, ["by"])
        note = ledgerString(container, ["note"])
        corrected = ledgerBool(container, ["corrected"]) ?? false
        conflict = ledgerBool(container, ["conflict"]) ?? false
    }
}

extension LedgerItem: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try ledgerContainer(decoder)
        id = ledgerString(container, ["id"]) ?? ""
        kind = LedgerKind(rawValue: ledgerString(container, ["kind"]))
        source = LedgerSource(
            rawValue: ledgerString(container, ["source"])
        )
        title = ledgerString(container, ["title"]) ?? ""
        titleSource = ledgerString(
            container, ["titleSource", "title_source"]
        ) ?? ""
        titleHuman = ledgerString(
            container, ["titleHuman", "title_human"]
        )
        summary = ledgerString(container, ["summary"])
        status = LedgerStatus(
            rawValue: ledgerString(container, ["status"])
        )
        startedAt = ledgerEpoch(
            container, ["startedAt", "started_at"]
        ) ?? 0
        endedAt = ledgerEpoch(container, ["endedAt", "ended_at"])
        lastEvidenceAt = ledgerEpoch(
            container, ["lastEvidenceAt", "last_evidence_at"]
        )
        origin = ledgerString(container, ["origin"]) ?? ""
        if container.contains(LedgerAnyKey("link")),
           !(try container.decodeNil(forKey: LedgerAnyKey("link"))) {
            link = try container.decode(
                LedgerLink.self, forKey: LedgerAnyKey("link")
            )
        } else {
            link = nil
        }
        counts = (try? container.decode(
            [String: Int].self, forKey: LedgerAnyKey("counts")
        )) ?? [:]
        if container.contains(LedgerAnyKey("failReason")),
           !(try container.decodeNil(
               forKey: LedgerAnyKey("failReason")
           )) {
            failReason = try container.decode(
                LedgerFailReason.self, forKey: LedgerAnyKey("failReason")
            )
        } else {
            failReason = nil
        }
        evidenceLagging = ledgerBool(
            container, ["evidenceLagging", "evidence_lagging"]
        ) ?? false
        lastSeq = ledgerInt(container, ["lastSeq", "seq"]) ?? 0
        sessionId = ledgerString(
            container, ["sessionId", "session_id"]
        )
        runId = ledgerString(container, ["runId", "run_id"])
        correctedBy = ledgerString(container, ["correctedBy"])
        history = (try? container.decode(
            [LedgerHistoryEntry].self, forKey: LedgerAnyKey("history")
        )) ?? []
        detailSummary = ledgerString(
            container, ["detailSummary", "detail_summary"]
        )
    }
}

extension LedgerSummary: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try ledgerContainer(decoder)
        inProgress = ledgerInt(container, ["inProgress"]) ?? 0
        blockedApproval = ledgerInt(
            container, ["blockedApproval"]
        ) ?? 0
        stale = ledgerInt(container, ["stale"]) ?? 0
        todayCompleted = ledgerInt(
            container, ["todayCompleted"]
        ) ?? 0
        todayFailed = ledgerInt(container, ["todayFailed"]) ?? 0
        todayCancelled = ledgerInt(
            container, ["todayCancelled"]
        ) ?? 0
        total = ledgerInt(container, ["total"]) ?? 0
        byStatus = (try? container.decode(
            [String: Int].self, forKey: LedgerAnyKey("byStatus")
        )) ?? [:]
        degraded = ledgerBool(container, ["degraded"]) ?? false
        collectorHeartbeatAt = ledgerEpoch(
            container, ["collectorHeartbeatAt"]
        )
        ledgerUpdatedAt = ledgerEpoch(
            container, ["ledgerUpdatedAt"]
        )
        serverNow = ledgerEpoch(container, ["serverNow"])
        if container.contains(LedgerAnyKey("collector")) {
            let nested = try? container.nestedContainer(
                keyedBy: LedgerAnyKey.self,
                forKey: LedgerAnyKey("collector")
            )
            collectorLastRunAt = nested.flatMap {
                ledgerEpoch($0, ["lastRunAt"])
            }
        } else {
            collectorLastRunAt = nil
        }
    }
}

extension LedgerListResponse: Decodable {
    public init(from decoder: Decoder) throws {
        let container = try ledgerContainer(decoder)
        items = (try? container.decode(
            [LedgerItem].self, forKey: LedgerAnyKey("items")
        )) ?? []
        snapshotSeq = ledgerInt(
            container, ["snapshotSeq", "seq"]
        ) ?? 0
        ledgerUpdatedAt = ledgerEpoch(
            container, ["ledgerUpdatedAt"]
        )
        collectorHeartbeatAt = ledgerEpoch(
            container, ["collectorHeartbeatAt"]
        )
        serverNow = ledgerEpoch(container, ["serverNow"])
        if container.contains(LedgerAnyKey("counts")),
           !(try container.decodeNil(forKey: LedgerAnyKey("counts"))) {
            counts = try container.decode(
                LedgerSummary.self, forKey: LedgerAnyKey("counts")
            )
        } else {
            counts = nil
        }
    }
}

