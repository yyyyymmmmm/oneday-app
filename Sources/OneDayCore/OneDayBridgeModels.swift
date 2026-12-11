import Foundation

/// oneday-bridge 冻结契约模型（0.11.0，P4 目标＋P5 点子）：
/// 桥是同机 sidecar 的目标/点子仓，基址为当前服务器的
/// `/api/oneday-bridge`，鉴权复用 write-gate 钥匙（与
/// 总览桥同一把、用户零新增粘贴）。契约逐字冻结：
///
/// - GET    /goals → {items:[Goal]}；POST /goals → 201 Goal
/// - PATCH  /goals/{id}（标题/备注编辑）；DELETE → {ok:true}
/// - GET    /ideas → {items:[Idea]}；POST /ideas → 201 Idea
/// - DELETE /ideas/{id} → {ok:true}
/// - 时间一律 epoch 秒（float）；title 空 → 400、id 不存在 → 404
///
/// 本文件只放 DTO＋请求体组装＋纯派生（进度/勾选计划/
/// 转任务计划/本地已转标记编解码），网络与状态在 App 层。

// MARK: - 目标 DTO

/// G-6（2026-11-24）：里程碑整概念移除——Muse 数据模型
/// 里没有里程碑，目标的拆解靠子目标（一层）＋进展条目
/// 流。桥 1.0.71 起目标视图不再下发 milestones 字段；
/// 本模型同步摘除 BridgeMilestone 与全部勾选/进度派生
/// 目标状态（P2，设计档 §2.4 状态机）：只有 active/
/// completed 两态（学 Muse，无暂停态）；未知值按
/// active 收（宽容解码口径，与点子状态同纪律）
public enum GoalStatus: String, Sendable, Equatable, Codable {
    case active
    case completed

    public static func from(_ raw: String?) -> GoalStatus {
        GoalStatus(rawValue: raw ?? "") ?? .active
    }
}

/// 目标创建来源（P2）：manual＝App 内表单/子目标添加，
/// chat＝对话式创建（桥契约已落，App 入口待智能体侧
/// 写路径接通后开）。未知值按 manual 收
public enum GoalSource: String, Sendable, Equatable, Codable {
    case manual
    case chat

    public static func from(_ raw: String?) -> GoalSource {
        GoalSource(rawValue: raw ?? "") ?? .manual
    }
}

/// 进展条目来源（P2）：user＝用户手记，agent＝智能体
/// 记账。未知值按 user 收
public enum GoalEntrySource: String, Sendable, Equatable, Codable {
    case user
    case agent

    public static func from(_ raw: String?) -> GoalEntrySource {
        GoalEntrySource(rawValue: raw ?? "") ?? .user
    }
}

/// 目标活动状态词（GD-1，桥 _goal_activity 派生）：目标
/// 关联的任务眼下在干什么——running 正在办 / waiting
/// 等着 / blocked 卡住了（含失败折入）/ idle 闲置。未知
/// 串按 idle 收（宽容解码，与本文件各枚举同口径）
public enum GoalActivityState: String, Sendable, Equatable {
    case running
    case waiting
    case blocked
    case idle

    public static func from(_ raw: String?) -> GoalActivityState {
        GoalActivityState(rawValue: raw ?? "") ?? .idle
    }

    /// 用户面状态词（规格三页对标第四章 4.3 的四词）
    public var title: String {
        switch self {
        case .running: return L10n.string("正在办")
        case .waiting: return L10n.string("等着")
        case .blocked: return L10n.string("卡住了")
        case .idle: return L10n.string("闲置")
        }
    }
}

/// 目标活动派生（GD-1；桥 _goal_view.activity，读时派生
/// 不落存储）：关联任务的状态聚合＋一句人话 label＋驱动
/// 当前状态的那件任务（focusTask）。桥 0.50.39 前不带此
/// 字段——缺失整段按 nil 收，呈现层据此整段不显，不拿
/// 别的字段脑补活动态
public struct BridgeGoalActivity: Decodable, Equatable, Sendable {
    public struct FocusTask: Decodable, Equatable, Sendable {
        public let id: String
        public let title: String
        /// 任务板原生状态串（原样透传，呈现层不再加工）
        public let status: String

        public init(id: String, title: String, status: String) {
            self.id = id
            self.title = title
            self.status = status
        }

        private enum CodingKeys: String, CodingKey {
            case id, title, status
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(
                keyedBy: CodingKeys.self
            )
            id = try container.decodeIfPresent(
                String.self, forKey: .id
            ) ?? ""
            title = try container.decodeIfPresent(
                String.self, forKey: .title
            ) ?? ""
            status = try container.decodeIfPresent(
                String.self, forKey: .status
            ) ?? ""
        }
    }

    public struct LatestProgress: Decodable, Equatable, Sendable {
        public let text: String
        /// epoch 秒（float）
        public let at: Double

        public init(text: String, at: Double) {
            self.text = text
            self.at = at
        }

        private enum CodingKeys: String, CodingKey {
            case text, at
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(
                keyedBy: CodingKeys.self
            )
            text = try container.decodeIfPresent(
                String.self, forKey: .text
            ) ?? ""
            at = try container.decodeIfPresent(
                Double.self, forKey: .at
            ) ?? 0
        }
    }

    public let state: GoalActivityState
    /// 桥组装的人话一句（如「2 件任务进行中，1 件待开始」）
    public let label: String
    /// 当前状态的起始时刻（尽力值，桥事件环无记录时 nil）
    public let since: Double?
    public let focusTask: FocusTask?
    public let runningCount: Int
    public let blockedCount: Int
    public let failedCount: Int
    public let waitingCount: Int
    public let doneCount: Int
    public let cancelledCount: Int
    public let linkedCount: Int
    public let missingCount: Int
    public let latestProgress: LatestProgress?
    /// epoch 秒（float）
    public let lastActivityAt: Double
    /// 任务板最近一次轮询时刻；0＝尚未同步
    public let polledAt: Double
    /// 派生缺口的人话注记（如「1 件关联任务不在当前任务板上」）
    public let note: String?

    public init(
        state: GoalActivityState, label: String,
        since: Double? = nil, focusTask: FocusTask? = nil,
        runningCount: Int = 0, blockedCount: Int = 0,
        failedCount: Int = 0, waitingCount: Int = 0,
        doneCount: Int = 0, cancelledCount: Int = 0,
        linkedCount: Int = 0, missingCount: Int = 0,
        latestProgress: LatestProgress? = nil,
        lastActivityAt: Double = 0, polledAt: Double = 0,
        note: String? = nil
    ) {
        self.state = state
        self.label = label
        self.since = since
        self.focusTask = focusTask
        self.runningCount = runningCount
        self.blockedCount = blockedCount
        self.failedCount = failedCount
        self.waitingCount = waitingCount
        self.doneCount = doneCount
        self.cancelledCount = cancelledCount
        self.linkedCount = linkedCount
        self.missingCount = missingCount
        self.latestProgress = latestProgress
        self.lastActivityAt = lastActivityAt
        self.polledAt = polledAt
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case state, label, since, focusTask
        case runningCount, blockedCount, failedCount
        case waitingCount, doneCount, cancelledCount
        case linkedCount, missingCount, latestProgress
        case lastActivityAt, polledAt, note
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = GoalActivityState.from(
            try container.decodeIfPresent(String.self, forKey: .state)
        )
        label = try container.decodeIfPresent(
            String.self, forKey: .label
        ) ?? ""
        since = try container.decodeIfPresent(
            Double.self, forKey: .since
        )
        focusTask = try container.decodeIfPresent(
            FocusTask.self, forKey: .focusTask
        )
        runningCount = try container.decodeIfPresent(
            Int.self, forKey: .runningCount
        ) ?? 0
        blockedCount = try container.decodeIfPresent(
            Int.self, forKey: .blockedCount
        ) ?? 0
        failedCount = try container.decodeIfPresent(
            Int.self, forKey: .failedCount
        ) ?? 0
        waitingCount = try container.decodeIfPresent(
            Int.self, forKey: .waitingCount
        ) ?? 0
        doneCount = try container.decodeIfPresent(
            Int.self, forKey: .doneCount
        ) ?? 0
        cancelledCount = try container.decodeIfPresent(
            Int.self, forKey: .cancelledCount
        ) ?? 0
        linkedCount = try container.decodeIfPresent(
            Int.self, forKey: .linkedCount
        ) ?? 0
        missingCount = try container.decodeIfPresent(
            Int.self, forKey: .missingCount
        ) ?? 0
        latestProgress = try container.decodeIfPresent(
            LatestProgress.self, forKey: .latestProgress
        )
        lastActivityAt = try container.decodeIfPresent(
            Double.self, forKey: .lastActivityAt
        ) ?? 0
        polledAt = try container.decodeIfPresent(
            Double.self, forKey: .polledAt
        ) ?? 0
        note = try container.decodeIfPresent(
            String.self, forKey: .note
        )
    }
}

public struct BridgeGoal: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    /// 契约全形带 note；缺失/null 按空串收（不因备注
    /// 字段漂移整表解码失败）
    public let note: String
    /// G-3a（2026-11-24）：条目指纹（桥 _goal_view 按条目
    /// 数＋最新条目＋目标 updatedAt 现算的 sha1 短串）；
    /// App 在面期间拿它做条件重验——指纹变了才全量重
    /// 拉。旧桥载荷缺失时为 nil（重验自然不触发）
    public let entriesFingerprint: String?
    /// epoch 秒（float）
    public let createdAt: Double
    public let updatedAt: Double
    /// P2 四字段：旧载荷（0.33.0 前桥）缺失时按
    /// 「active/未完成/顶层目标/manual」收
    public let status: GoalStatus
    /// 完成时刻（epoch 秒）；未完成为 nil。由桥在状态
    /// 流转时落字，客户端永不自写
    public let completedAt: Double?
    /// 父目标 id；顶层目标为 nil。子目标恰好一层
    public let parentId: String?
    public let source: GoalSource
    /// 分类（0.40.0）：用户创建/编辑时自己选的七类之一；
    /// 存量目标与未选时为 nil（未分类）——未知枚举串同样
    /// 按 nil 收，任何层都不许推断补位
    public let category: GoalCategory?
    /// 最新一条进展条目（桥在 goal 视图里只读嵌入，供
    /// 列表行摘要免 N+1 拉取）；无条目为 nil。它是条目
    /// 流的读穿呈现、不是第二份存储
    public let latestEntry: BridgeGoalEntry?
    /// 活动派生（GD-1）：关联任务的状态聚合（正在办/
    /// 等着/卡住了/闲置＋人话 label）；桥读时派生、
    /// 不落存储。旧桥载荷缺失时为 nil，呈现整段不显
    public let activity: BridgeGoalActivity?

    public init(
        id: String, title: String, note: String,
        entriesFingerprint: String? = nil,
        createdAt: Double, updatedAt: Double,
        status: GoalStatus = .active, completedAt: Double? = nil,
        parentId: String? = nil, source: GoalSource = .manual,
        category: GoalCategory? = nil,
        latestEntry: BridgeGoalEntry? = nil,
        activity: BridgeGoalActivity? = nil
    ) {
        self.id = id
        self.title = title
        self.note = note
        self.entriesFingerprint = entriesFingerprint
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.status = status
        self.completedAt = completedAt
        self.parentId = parentId
        self.source = source
        self.category = category
        self.latestEntry = latestEntry
        self.activity = activity
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, note, entriesFingerprint, createdAt, updatedAt
        case status, completedAt, parentId, source, latestEntry
        case category, activity
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        entriesFingerprint = try container.decodeIfPresent(
            String.self, forKey: .entriesFingerprint
        )
        createdAt = try container.decodeIfPresent(
            Double.self, forKey: .createdAt
        ) ?? 0
        updatedAt = try container.decodeIfPresent(
            Double.self, forKey: .updatedAt
        ) ?? 0
        status = GoalStatus.from(
            try container.decodeIfPresent(String.self, forKey: .status)
        )
        completedAt = try container.decodeIfPresent(
            Double.self, forKey: .completedAt
        )
        parentId = try container.decodeIfPresent(
            String.self, forKey: .parentId
        )
        source = GoalSource.from(
            try container.decodeIfPresent(String.self, forKey: .source)
        )
        category = GoalCategory.from(
            try container.decodeIfPresent(String.self, forKey: .category)
        )
        latestEntry = try container.decodeIfPresent(
            BridgeGoalEntry.self, forKey: .latestEntry
        )
        activity = try container.decodeIfPresent(
            BridgeGoalActivity.self, forKey: .activity
        )
    }

    /// 状态流转的本地乐观副本（§233）：completedAt
    /// 由桥在流转时落字，乐观期由调用方以本地时刻占
    /// 位（重开传 nil），回读后以桥值为准
    public func withStatus(
        _ status: GoalStatus, completedAt: Double?
    ) -> BridgeGoal {
        BridgeGoal(
            id: id, title: title, note: note,
            entriesFingerprint: entriesFingerprint,
            createdAt: createdAt, updatedAt: updatedAt,
            status: status, completedAt: completedAt,
            parentId: parentId, source: source,
            category: category, latestEntry: latestEntry
        )
    }
}

public struct BridgeGoalsResponse: Decodable, Equatable, Sendable {
    public let items: [BridgeGoal]

    public init(items: [BridgeGoal]) {
        self.items = items
    }
}

// MARK: - 点子 DTO

/// 点子来源（P1，设计档 §1.4）：generated＝生成管道产出，
/// manual＝用户手记。未知值按 manual 收（宽容解码口径）
public enum IdeaSource: String, Sendable, Equatable {
    case generated
    case manual

    public static func from(_ raw: String?) -> IdeaSource {
        IdeaSource(rawValue: raw ?? "") ?? .manual
    }
}

/// 点子状态机（P1，设计档 §1.4）：pending 待阅 →
/// adopted 已采纳（taskId 落字）/ dismissed 已忽略 /
/// expired 已过期，三者皆终态；done 不落字段、由
/// taskId 指向的任务状态在呈现层派生。未知值按 pending 收
public enum IdeaStatus: String, Sendable, Equatable {
    case pending
    case adopted
    case dismissed
    case expired

    public static func from(_ raw: String?) -> IdeaStatus {
        IdeaStatus(rawValue: raw ?? "") ?? .pending
    }
}

/// 点子交付物一条（0.47.0，§117）：详情 sheet「包含
/// 哪些内容」清单的 {name, summary}；桥生成时按内容
/// 给出，旧记录无此字段（空数组收，清单整段不出现）
public struct BridgeIdeaDeliverable: Decodable, Equatable, Sendable {
    public let name: String
    public let summary: String

    public init(name: String, summary: String = "") {
        self.name = name
        self.summary = summary
    }

    private enum CodingKeys: String, CodingKey {
        case name, summary
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(
            String.self, forKey: .name
        ) ?? ""
        summary = try container.decodeIfPresent(
            String.self, forKey: .summary
        ) ?? ""
    }
}

public struct BridgeIdea: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    /// 契约全形带 detail；缺失/null 按空串收（同 note 口径）
    public let detail: String
    /// 内容 emoji（0.47.0，§117）：桥按内容选定；旧记
    /// 录为 nil，呈现走 IdeaEmoji 统一兜底（§177 改判：
    /// 不再按锚点来源分，见 IdeaPresentation）
    public let emoji: String?
    /// 主题分类（§177，用户 2026-11-12 亲定「点子必
    /// 须有分类、照 Muse 分法」）：桥按内容归类下发
    /// （键或中文名），App 只读分组、不自判；§459 起
    /// 只作存量折算兜底，不再作分节键（见 IdeaBoard
    /// .domainSections）
    public let category: String?
    /// 领域（§459，IDEAS_DOMAINS 十二值）：分节唯一
    /// 键；服务端恒非 null 出数，旧桥/旧记录为 nil
    /// 时由 IdeaDomain.resolve 走 category 折算兜底
    public let domain: String?
    /// 卡面自由短语 chip（§459，如「服务器运维」）：
    /// 服务端可 null；为 null 不渲染，不许拿 domain
    /// 名冒充
    public let categoryLabel: String?
    /// 落地形态（§459）：chat 对话／routine 例行／
    /// goal 目标，决定详情主钮分形；存量恒 chat，
    /// 未知值折 chat
    public let kind: IdeaKind
    /// 交付物清单（0.47.0，§117）：旧记录为空数组
    public let deliverables: [BridgeIdeaDeliverable]
    /// 挂靠目标 id；未挂为 nil
    public let goalId: String?
    /// epoch 秒（float）
    public let createdAt: Double
    /// P1 五字段：旧载荷缺失时按「manual/空依据/pending/
    /// 无任务/不过期」收（0.32.0 前桥不回这些字段）
    public let source: IdeaSource
    /// 服务端来源原值 verbatim（2026-12-06 点子 why
    /// 节）：IdeaSource 只剩 generated/manual 两档、
    /// 原值会被折叠丢掉；本字段留原串供「为什么推这
    /// 条」节原样呈现，旧载荷缺失时回落到 source 原串
    public let sourceRaw: String?
    /// 生成卡的依据一句；手记卡为空串
    public let evidence: String
    /// 依据指向的素材编号（S/G/M/K/R 编号，轮内编号），可空
    public let evidenceRef: String?
    /// 0.39.0 新增：evidenceRef 解析出的真实锚点
    /// （"<源字母>:<对象 id>"），跨轮去重的键在桥侧；
    /// 旧载荷/手记卡为 nil
    public let anchorId: String?
    /// 0.39.0 新增：忽略原因（目前只有 "tooGeneric"＝用户
    /// 标了「太泛了」）；未标为 nil
    public let dismissReason: String?
    public let status: IdeaStatus
    /// 采纳后回写的 kanban 任务 id；未采纳为 nil。
    /// 这是「已转任务」的服务端真源（取代旧本地标记）
    public let resultGoalID: String?
    public let resultBoard: String?
    public let taskId: String?
    /// 生成卡的过期时刻（epoch 秒）；手记卡为 nil＝不过期
    public let expiresAt: Double?

    public init(
        id: String, title: String, detail: String,
        goalId: String?, createdAt: Double,
        source: IdeaSource = .manual, evidence: String = "",
        evidenceRef: String? = nil, anchorId: String? = nil,
        dismissReason: String? = nil,
        status: IdeaStatus = .pending,
        taskId: String? = nil, resultGoalID: String? = nil, resultBoard: String? = nil, expiresAt: Double? = nil,
        emoji: String? = nil, category: String? = nil,
        deliverables: [BridgeIdeaDeliverable] = [],
        domain: String? = nil, categoryLabel: String? = nil,
        kind: IdeaKind = .chat, sourceRaw: String? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.emoji = emoji
        self.category = category
        self.domain = domain
        self.categoryLabel = categoryLabel
        self.kind = kind
        self.sourceRaw = sourceRaw
        self.deliverables = deliverables
        self.goalId = goalId
        self.createdAt = createdAt
        self.source = source
        self.evidence = evidence
        self.evidenceRef = evidenceRef
        self.anchorId = anchorId
        self.dismissReason = dismissReason
        self.status = status
        self.resultGoalID = resultGoalID
        self.resultBoard = resultBoard
        self.taskId = taskId
        self.expiresAt = expiresAt
    }

    /// 已采纳的呈现判定：状态或任务 id 任一落字即算
    public var isAdopted: Bool {
        status == .adopted || taskId != nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, detail, goalId, createdAt
        case source, sourceRaw, evidence, evidenceRef, anchorId, dismissReason
        case resultGoalID, resultBoard
        case status, taskId, expiresAt
        case emoji, deliverables, category
        case domain, categoryLabel, kind
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decodeIfPresent(
            String.self, forKey: .detail
        ) ?? ""
        emoji = try container.decodeIfPresent(
            String.self, forKey: .emoji
        )
        category = try container.decodeIfPresent(
            String.self, forKey: .category
        )
        domain = try container.decodeIfPresent(
            String.self, forKey: .domain
        )
        categoryLabel = try container.decodeIfPresent(
            String.self, forKey: .categoryLabel
        )
        kind = IdeaKind.from(
            try container.decodeIfPresent(String.self, forKey: .kind)
        )
        deliverables = try container.decodeIfPresent(
            [BridgeIdeaDeliverable].self, forKey: .deliverables
        ) ?? []
        goalId = try container.decodeIfPresent(String.self, forKey: .goalId)
        createdAt = try container.decodeIfPresent(
            Double.self, forKey: .createdAt
        ) ?? 0
        let rawSource = try container.decodeIfPresent(
            String.self, forKey: .source
        )
        source = IdeaSource.from(rawSource)
        // sourceRaw：有键取键、无键回落到 source 原串，
        // 旧载荷也不丢原值
        sourceRaw = try container.decodeIfPresent(
            String.self, forKey: .sourceRaw
        ) ?? rawSource
        evidence = try container.decodeIfPresent(
            String.self, forKey: .evidence
        ) ?? ""
        evidenceRef = try container.decodeIfPresent(
            String.self, forKey: .evidenceRef
        )
        anchorId = try container.decodeIfPresent(
            String.self, forKey: .anchorId
        )
        dismissReason = try container.decodeIfPresent(
            String.self, forKey: .dismissReason
        )
        status = IdeaStatus.from(
            try container.decodeIfPresent(String.self, forKey: .status)
        )
        resultGoalID = try container.decodeIfPresent(String.self, forKey: .resultGoalID)
        resultBoard = try container.decodeIfPresent(String.self, forKey: .resultBoard)
        taskId = try container.decodeIfPresent(
            String.self, forKey: .taskId
        )
        expiresAt = try container.decodeIfPresent(
            Double.self, forKey: .expiresAt
        )
    }
}

/// PATCH /ideas/{id} 请求体：桥只许改 status、taskId 与
/// dismissReason 三项；nil 字段不落键（不带＝不改）。回写
/// taskId 时桥侧同时把 status 置 adopted（采纳是事实、
/// 不是请求）；dismissReason 只在转 dismissed 时可带
/// （"tooGeneric"＝用户标「太泛了」，桥计入生成避让）
public struct BridgeIdeaPatchRequest: Encodable, Equatable, Sendable {
    public let status: IdeaStatus?
    public let resultGoalID: String?
    public let resultBoard: String?
    public let taskId: String?
    public let dismissReason: String?

    public init(
        status: IdeaStatus? = nil, taskId: String? = nil, resultGoalID: String? = nil, resultBoard: String? = nil,
        dismissReason: String? = nil
    ) {
        self.status = status
        self.resultGoalID = resultGoalID
        self.resultBoard = resultBoard
        self.taskId = taskId
        self.dismissReason = dismissReason
    }

    private enum CodingKeys: String, CodingKey {
        case resultGoalID, resultBoard
        case status, taskId, dismissReason
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(status?.rawValue, forKey: .status)
        try container.encodeIfPresent(resultGoalID, forKey: .resultGoalID)
        try container.encodeIfPresent(resultBoard, forKey: .resultBoard)
        try container.encodeIfPresent(taskId, forKey: .taskId)
        try container.encodeIfPresent(
            dismissReason, forKey: .dismissReason
        )
    }
}

// MARK: - 生成管道信息（GET /ideas/generation）

/// 一轮生成记录（桥 meta.ideasGen.history 的行）：状态
/// ok（有产出）/empty（跑空）/failed/skipped 均只记账、
/// 不落卡（设计档 §1.4）
public struct BridgeGenerationRun: Decodable, Equatable, Sendable {
    public let at: Double
    public let trigger: String
    public let status: String
    public let produced: Int
    public let dropped: Int

    private enum CodingKeys: String, CodingKey {
        case at, trigger, status, produced, dropped
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        at = try container.decodeIfPresent(Double.self, forKey: .at) ?? 0
        trigger = try container.decodeIfPresent(
            String.self, forKey: .trigger
        ) ?? ""
        status = try container.decodeIfPresent(
            String.self, forKey: .status
        ) ?? ""
        produced = try container.decodeIfPresent(
            Int.self, forKey: .produced
        ) ?? 0
        dropped = try container.decodeIfPresent(
            Int.self, forKey: .dropped
        ) ?? 0
    }

    public init(
        at: Double, trigger: String, status: String,
        produced: Int, dropped: Int
    ) {
        self.at = at
        self.trigger = trigger
        self.status = status
        self.produced = produced
        self.dropped = dropped
    }
}

public struct BridgeGenerationInfo: Decodable, Equatable, Sendable {
    public let lastRunAt: Double?
    public let nextRunAt: Double?
    public let running: Bool
    public let history: [BridgeGenerationRun]

    private enum CodingKeys: String, CodingKey {
        case lastRunAt, nextRunAt, running, history
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastRunAt = try container.decodeIfPresent(
            Double.self, forKey: .lastRunAt
        )
        nextRunAt = try container.decodeIfPresent(
            Double.self, forKey: .nextRunAt
        )
        running = try container.decodeIfPresent(
            Bool.self, forKey: .running
        ) ?? false
        history = try container.decodeIfPresent(
            [BridgeGenerationRun].self, forKey: .history
        ) ?? []
    }

    public init(
        lastRunAt: Double?, nextRunAt: Double?,
        running: Bool, history: [BridgeGenerationRun]
    ) {
        self.lastRunAt = lastRunAt
        self.nextRunAt = nextRunAt
        self.running = running
        self.history = history
    }
}

// MARK: - 点子页呈现口径（P1，设计档 §1.4 视觉落点）

public enum IdeaBoard {
    /// 待阅分区：pending 才呈现；生成卡在前、手记在后，
    /// 各按 createdAt 倒序（设计档分区顺序定版）
    public static func pendingList(_ ideas: [BridgeIdea]) -> [BridgeIdea] {
        ideas
            .filter { $0.status == .pending }
            .sorted { a, b in
                if (a.source == .generated) != (b.source == .generated) {
                    return a.source == .generated
                }
                return a.createdAt > b.createdAt
            }
    }

    /// 已采纳分区：近 30 天的 adopted，按 createdAt 倒序
    public static func adoptedList(
        _ ideas: [BridgeIdea], now: Double
    ) -> [BridgeIdea] {
        ideas
            .filter {
                $0.status == .adopted
                    && $0.createdAt >= now - 30 * 24 * 3600
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// 空态分法：从没生成过（无任何点子且无一轮生成记录）
    /// 与「生成后被清完」（有过记录/有过卡、当前待阅为空）
    /// 是两句不同的话（设计档 §1.4 空态口径）
    public enum EmptyKind: Equatable, Sendable {
        case neverProduced
        case cleared
    }

    public static func emptyKind(
        totalIdeas: Int, lastRunAt: Double?
    ) -> EmptyKind {
        (totalIdeas == 0 && lastRunAt == nil) ? .neverProduced : .cleared
    }

    /// 距过期的整天数（向上取整：还剩不足一天算 1 天）；
    /// 无过期时刻或已过期回 nil/0 由调用方分流
    public static func expiryDaysLeft(
        _ idea: BridgeIdea, now: Double
    ) -> Int? {
        guard let expiresAt = idea.expiresAt else { return nil }
        let seconds = expiresAt - now
        if seconds <= 0 { return 0 }
        return Int(ceil(seconds / 86400))
    }

    /// 采纳行尾的任务状态派生文案：任务列名 done＝已完成，
    /// 其余在办列一律「进行中」；任务读不到（板未拉/已删）
    /// 回 nil、只显「已转任务」不编状态
    public static func taskStatusText(
        idea: BridgeIdea, taskStatusRaw: String?
    ) -> String? {
        guard idea.isAdopted else { return nil }
        guard let raw = taskStatusRaw else { return nil }
        return raw == "done" ? "任务已完成" : "任务进行中"
    }

    /// 点子列表的分类小节（§177）：自上而下全程「分
    /// 类标题＋其下卡片」，不设无分类区。可见面沿旧
    /// 口径（待阅全量＋已转近 30 天；已忽略/已过期不
    /// 呈现——状态只决定进不进列表，页面不再出现
    /// 「待阅/已采纳」分区与状态字，用户 2026-11-12
    /// 亲定）；其中**无分类（桥未下发/空串）的卡不进
    /// 列表**——归类是桥的职责，App 不代判、不留散卡
    /// 区。小节序：已知七类按定表序，未知分类（桥扩
    /// 展的集合，如「购物」）排已知之后、按标题字典
    /// 序；小节内按 createdAt 倒序（与动态单条时间
    /// 流同口径，不再有待阅段的生成优先规则）
    public static func categorySections(
        _ ideas: [BridgeIdea], now: Double
    ) -> [IdeaCategorySection] {
        let visible = ideas.filter {
            $0.status == .pending
                || ($0.status == .adopted
                    && $0.createdAt >= now - 30 * 24 * 3600)
        }
        var byTitle: [String: (IdeaCategory, [BridgeIdea])] = [:]
        for idea in visible {
            guard let category = IdeaCategory.resolve(
                idea.category
            ) else { continue }
            var entry = byTitle[category.title] ?? (category, [])
            entry.1.append(idea)
            byTitle[category.title] = entry
        }
        return byTitle.values
            .map { category, cards in
                IdeaCategorySection(
                    category: category,
                    ideas: cards.sorted {
                        $0.createdAt > $1.createdAt
                    }
                )
            }
            .sorted { a, b in
                switch (a.category.knownOrder, b.category.knownOrder) {
                case let (x?, y?):
                    return x != y
                        ? x < y
                        : a.category.title < b.category.title
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return a.category.title
                        .localizedCompare(b.category.title)
                        == .orderedAscending
                }
            }
    }

    /// 点子列表的领域分节（§459，取代 categorySections
    /// 的分节键）：可见面口径与 §177 同（待阅全量＋已
    /// 转近 30 天；已忽略/已过期不呈现）；分节键＝
    /// IdeaDomain.resolve（卡面 domain 优先、旧
    /// category 折算兜底、恒有落点——新口径下无卡因
    /// 缺分类被丢）；节序＝十二域定序，空节不出；
    /// 节内按 createdAt 倒序（与 categorySections 同）
    public static func domainSections(
        _ ideas: [BridgeIdea], now: Double
    ) -> [IdeaDomainSection] {
        let visible = ideas.filter {
            $0.status == .pending
                || ($0.status == .adopted
                    && $0.createdAt >= now - 30 * 24 * 3600)
        }
        var byDomain: [IdeaDomain: [BridgeIdea]] = [:]
        for idea in visible {
            byDomain[IdeaDomain.resolve(idea), default: []]
                .append(idea)
        }
        return IdeaDomain.allCases.compactMap { domain in
            guard let cards = byDomain[domain],
                  !cards.isEmpty else { return nil }
            return IdeaDomainSection(
                domain: domain,
                ideas: cards.sorted {
                    $0.createdAt > $1.createdAt
                }
            )
        }
    }
}

/// 点子主题分类（§177）：分类集合归桥下发，App 只做
/// 「键/名 → 小节标题」的对齐与定序，不自创分类。
/// 已知七类与桥的目标分类同表（GOAL_CATEGORIES：
/// health/relationships/finance/career/interest/
/// efficiency/other），桥下发英文键或中文名都收；
/// 表外的值（如 Muse 截图实证的「购物」）原样成段、
/// 排在已知七类之后。Muse 分类的全集与小节全序未
/// 核全（对标规格只实证到人际关系/购物/财务/健康四
/// 类），桥侧 category 通道落地时以桥枚举为单一真源
/// 再对齐本表——本表在此之前只是呈现对齐、不是分
/// 类定义
public struct IdeaCategory: Equatable, Sendable {
    /// 小节标题（已知类一律中文名；未知类为桥原文）
    public let title: String
    /// 已知七类的定序位；未知分类为 nil
    public let knownOrder: Int?

    private static let knownTable: [(key: String, title: String)] = [
        ("health", "健康"),
        ("relationships", "人际关系"),
        ("finance", "财务"),
        ("career", "事业"),
        ("interest", "兴趣"),
        ("efficiency", "效率提升"),
        ("other", "其他"),
    ]

    /// 新建点子表单的分类选项（键＋中文名，与桥目标
    /// 分类同表）；表单必选——无分类的卡不进列表，
    /// 入口处就不能产出无分类卡
    public static var pickerOptions: [IdeaCategoryOption] {
        knownTable.map {
            IdeaCategoryOption(key: $0.key, title: $0.title)
        }
    }

    /// 桥原文 → 分类：nil/空白回 nil（＝无分类）；键
    /// 或中文名命中已知表归已知类；其余原样归未知类
    public static func resolve(_ raw: String?) -> IdeaCategory? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !value.isEmpty else { return nil }
        for (index, entry) in knownTable.enumerated() {
            if value == entry.key || value == entry.title {
                return IdeaCategory(
                    title: entry.title, knownOrder: index
                )
            }
        }
        return IdeaCategory(title: value, knownOrder: nil)
    }
}

/// 新建点子表单的一条分类选项（§177）
public struct IdeaCategoryOption: Equatable, Sendable, Identifiable {
    public let key: String
    public let title: String

    public var id: String { key }

    public init(key: String, title: String) {
        self.key = key
        self.title = title
    }
}

/// 分类小节（§177）：标题＋其下卡片，点子列表的唯
/// 一结构单位
public struct IdeaCategorySection: Equatable, Identifiable {
    public let category: IdeaCategory
    public let ideas: [BridgeIdea]

    public var id: String { category.title }

    public init(category: IdeaCategory, ideas: [BridgeIdea]) {
        self.category = category
        self.ideas = ideas
    }
}

/// 点子落地形态（§459）：决定详情主钮分形——chat
/// 开始对话／routine 建为例行／goal 立为目标。存量
/// 与未知值一律 chat（与服务端 _clean_idea_kind 同
/// 口径）
public enum IdeaKind: String, Sendable, Equatable {
    case chat
    case routine
    case goal

    public static func from(_ raw: String?) -> IdeaKind {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "routine": return .routine
        case "goal": return .goal
        default: return .chat
        }
    }
}

/// 点子领域（§459）：服务端 IDEAS_DOMAINS 十二值，
/// 节序与中文节名以服务端 DOMAIN_LABELS 为准、App
/// 侧映射表与目标分类中文名同源维护（本表即该映射
/// 的 App 落点）。CaseIterable 声明序＝节序
public enum IdeaDomain: String, Sendable, Equatable, CaseIterable {
    case personalProductivity = "personal_productivity"
    case entertainment
    case shopping
    case finance
    case relationships
    case health
    case career
    case homeAutomation = "home_automation"
    case connectDevices = "connect_devices"
    case creationMedia = "creation_media"
    case family
    case goalScoped = "goal_scoped"

    /// 中文节名（服务端 DOMAIN_LABELS 同值）
    public var title: String {
        switch self {
        case .personalProductivity: return "个人效率"
        case .entertainment: return "娱乐"
        case .shopping: return "购物"
        case .finance: return "财务"
        case .relationships: return "人际关系"
        case .health: return "健康"
        case .career: return "事业"
        case .homeAutomation: return "智能家居"
        case .connectDevices: return "设备连接"
        case .creationMedia: return "创作媒体"
        case .family: return "家庭"
        case .goalScoped: return "目标相关"
        }
    }

    /// 旧 category（§177 七类，键或中文名）→ domain
    /// 折算表（与服务端 _clean_idea_domain 的 legacy
    /// 折算同口径；§177 表外自由类如「购物」按同名
    /// 域收，其余未知值回默认域）
    private static func foldLegacyCategory(
        _ raw: String
    ) -> IdeaDomain {
        switch raw {
        case "health", "健康": return .health
        case "relationships", "人际关系": return .relationships
        case "finance", "财务": return .finance
        case "career", "事业": return .career
        case "efficiency", "效率提升", "other", "其他":
            return .personalProductivity
        case "interest", "兴趣": return .entertainment
        case "shopping", "购物": return .shopping
        default: return .personalProductivity
        }
    }

    /// 卡 → 域：卡面 domain 是已知十二值直接用；未
    /// 知/缺失时以旧 category 折算兜底；再缺回默认
    /// 域 personal_productivity（与服务端缺省同值）
    /// ——恒有落点，不丢卡
    public static func resolve(_ idea: BridgeIdea) -> IdeaDomain {
        if let raw = idea.domain?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           let domain = IdeaDomain(rawValue: raw) {
            return domain
        }
        if let category = idea.category?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !category.isEmpty {
            return foldLegacyCategory(category)
        }
        return .personalProductivity
    }
}

/// 领域小节（§459）：点子列表的结构单位（取代
/// IdeaCategorySection 的页面角色；旧结构保留供
/// categorySections 兼容口径）
public struct IdeaDomainSection: Equatable, Identifiable {
    public let domain: IdeaDomain
    public let ideas: [BridgeIdea]

    public var id: String { domain.rawValue }

    public init(domain: IdeaDomain, ideas: [BridgeIdea]) {
        self.domain = domain
        self.ideas = ideas
    }
}

public struct BridgeIdeasResponse: Decodable, Equatable, Sendable {
    public let items: [BridgeIdea]

    public init(items: [BridgeIdea]) {
        self.items = items
    }
}

public struct BridgeOKResponse: Decodable, Equatable, Sendable {
    public let ok: Bool

    public init(ok: Bool) {
        self.ok = ok
    }
}

// MARK: - 请求体（POST 新建目标）

/// POST /goals 请求体：{title, note?,
/// parentId?, source?, category?}——可选字段为 nil 时不
/// 落键（合成 Encodable 对 Optional 走 encodeIfPresent）
public struct BridgeGoalCreateRequest: Encodable, Equatable, Sendable {
    public let title: String
    public let note: String?
    /// P2：子目标创建带父 id（桥校验父存在且为顶层）
    public let parentId: String?
    public let idempotencyKey: String?
    /// P2：创建来源；App 表单/子目标添加恒 manual，
    /// chat 只由未来的对话式创建路径带
    public let source: GoalSource?
    /// 0.40.0：分类——分类创建流预置进表单的值（用户在
    /// 表单里可改/可清）；子目标创建不带（恒未分类）
    public let category: GoalCategory?

    public init(
        title: String, note: String?,
        parentId: String? = nil, source: GoalSource? = nil,
        category: GoalCategory? = nil, idempotencyKey: String? = nil
    ) {
        self.title = title
        self.idempotencyKey = idempotencyKey
        self.note = note
        self.parentId = parentId
        self.source = source
        self.category = category
    }

    /// 表单口径收口：标题/备注去首尾空白，备注空→不带字段
    public static func make(
        title: String, note: String,
        parentId: String? = nil, category: GoalCategory? = nil, idempotencyKey: String? = nil
    ) -> BridgeGoalCreateRequest {
        let trimmedNote = note.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        return BridgeGoalCreateRequest(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            note: trimmedNote.isEmpty ? nil : trimmedNote,
            parentId: parentId,
            source: parentId == nil ? nil : .manual,
            category: category, idempotencyKey: idempotencyKey
        )
    }
}

/// PATCH /goals/{id} 状态流转专用体：{status}——状态是
/// 独立动作（列表勾选/详情按钮），不与全量编辑体混发；
/// completedAt 由桥落字，客户端不送时间
public struct BridgeGoalStatusPatchRequest: Encodable, Equatable, Sendable {
    public let status: GoalStatus

    public init(status: GoalStatus) {
        self.status = status
    }
}

/// PATCH /goals/{id} 分类专用体：{category}——与状态同
/// 纪律，分类变更是独立动作（编辑 sheet 里改类别），不
/// 与全量编辑体混发。注意 nil 必须显式编码为 JSON null
/// （「清除分类」是合法动作），不能靠合成 Encodable 的
/// encodeIfPresent 把键省掉——省键在桥侧是「不改」
public struct BridgeGoalCategoryPatchRequest: Encodable, Equatable,
    Sendable {
    public let category: GoalCategory?

    public init(category: GoalCategory?) {
        self.category = category
    }

    private enum CodingKeys: String, CodingKey {
        case category
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let category {
            try container.encode(category, forKey: .category)
        } else {
            try container.encodeNil(forKey: .category)
        }
    }
}

// MARK: - 进展条目与简报 DTO（P2）

/// 目标进展条目：append-only 的事实流（桥
/// /goals/{id}/entries）。条目不可编辑，纠错靠删单条
/// 或补新条（设计档 §2.4 状态机口径）
public struct BridgeGoalEntry: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let goalId: String
    public let body: String
    public let source: GoalEntrySource
    /// G-2（2026-11-24）：条目标题（桥 1.0.70 起可选下
    /// 发——后台提炼记账与迁移历史带的题）；详情时间线
    /// 在正文上方以半粗呈现，无题为 nil
    public let title: String?
    /// G-2：条目来源标记（如 bookkeeping＝日结提炼）；
    /// 呈现不直接用，只作数据完整——旧载荷为 nil
    public let origin: String?
    /// epoch 秒（float）
    public let createdAt: Double

    public init(
        id: String, goalId: String, body: String,
        source: GoalEntrySource, createdAt: Double,
        title: String? = nil, origin: String? = nil
    ) {
        self.id = id
        self.goalId = goalId
        self.body = body
        self.source = source
        self.createdAt = createdAt
        self.title = title
        self.origin = origin
    }

    private enum CodingKeys: String, CodingKey {
        case id, goalId, body, source, createdAt, title, origin
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        goalId = try container.decode(String.self, forKey: .goalId)
        body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        source = GoalEntrySource.from(
            try container.decodeIfPresent(String.self, forKey: .source)
        )
        createdAt = try container.decodeIfPresent(
            Double.self, forKey: .createdAt
        ) ?? 0
        title = try container.decodeIfPresent(String.self, forKey: .title)
        origin = try container.decodeIfPresent(String.self, forKey: .origin)
    }
}

public struct BridgeGoalEntriesResponse: Decodable, Equatable, Sendable {
    public let items: [BridgeGoalEntry]

    public init(items: [BridgeGoalEntry]) {
        self.items = items
    }
}

/// POST /goals/{id}/entries 请求体：{body, source?}
public struct BridgeGoalEntryCreateRequest: Encodable, Equatable, Sendable {
    public let body: String
    public let source: GoalEntrySource?

    public init(body: String, source: GoalEntrySource? = nil) {
        self.body = body
        self.source = source
    }

    /// 用户手记口径：正文去首尾空白、来源恒 user
    public static func userNote(_ raw: String) -> BridgeGoalEntryCreateRequest {
        BridgeGoalEntryCreateRequest(
            body: raw.trimmingCharacters(in: .whitespacesAndNewlines),
            source: .user
        )
    }
}

/// 目标周简报：桥简报管道每周一封的「信」（桥
/// /goals/{id}/briefings，createdAt 降序）。正文是信件
/// 体、只读呈现，客户端永不改写
public struct BridgeBriefing: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let goalId: String
    /// ISO 周次（如 2026-W46，Asia/Shanghai 口径）
    public let period: String
    public let title: String
    public let body: String
    /// epoch 秒（float）
    public let createdAt: Double
    /// GD-3 短注：桥按本信素材三类计数拼装的一行
    /// （如「依据近 7 天2 条进展、1 项任务变化」），
    /// 信尾安静呈现；GD-3 前的旧信与三类全零时为 nil
    public let note: String?
    /// GD-3 打开时刻（epoch 秒）：用户打开这封信时
    /// 桥落下的记录，只供台账看「写了没看」，App 不
    /// 拿它做任何催读呈现；未打开过为 nil
    public let lastOpenedAt: Double?

    public init(
        id: String, goalId: String, period: String,
        title: String, body: String, createdAt: Double,
        note: String? = nil, lastOpenedAt: Double? = nil
    ) {
        self.id = id
        self.goalId = goalId
        self.period = period
        self.title = title
        self.body = body
        self.createdAt = createdAt
        self.note = note
        self.lastOpenedAt = lastOpenedAt
    }
}

/// GD-2 读面一：一个目标的关联任务实时行（桥把任务的
/// goalId 字段与任务板现况拼好下发：归属/题/原生状态/
/// 状态分桶/最近变化时刻）。status 为 nil＝任务不在
/// 当前任务板上；updatedAt 为 nil＝桥没有观察到过它的
/// 状态变化，两者都如实留空、不猜。§308 单轨后行身份
/// 就是任务本身：linkId/linkedAt 是 1.0.65 前链接记录
/// 的合成兼容字段，只容忍解码、不再作身份
public struct BridgeGoalTask: Decodable, Equatable, Identifiable, Sendable {
    public let taskId: String
    /// §308：行自带的归属真值（任务的 goalId 字段投影）
    public let goalId: String?
    /// 兼容字段（桥合成 "gt_<taskId>"，旧行才有真值）
    public let linkId: String?
    public let title: String
    public let status: String?
    public let bucket: String?
    public let updatedAt: Double?
    /// 兼容字段：与 assignedAt 同值（旧链接的 createdAt）
    public let linkedAt: Double?
    /// §308：归属落字时刻（epoch 秒）
    public let assignedAt: Double?
    /// 桥侧完成落戳（epoch 秒）：桥的事实进展条目写下
    /// 后才有值，回响规划的完成判定只认它（§123 纪律
    /// 不变，只是载体从链接记录换成行的派生字段）
    public let completionEntryAt: Double?
    public let milestoneId: String?

    public var id: String { taskId }

    public init(
        taskId: String, goalId: String? = nil,
        linkId: String? = nil, title: String,
        status: String?, bucket: String?, updatedAt: Double?,
        linkedAt: Double? = nil, assignedAt: Double? = nil,
        completionEntryAt: Double? = nil,
        milestoneId: String?
    ) {
        self.taskId = taskId
        self.goalId = goalId
        self.linkId = linkId
        self.title = title
        self.status = status
        self.bucket = bucket
        self.updatedAt = updatedAt
        self.linkedAt = linkedAt
        self.assignedAt = assignedAt
        self.completionEntryAt = completionEntryAt
        self.milestoneId = milestoneId
    }
}

public struct BridgeGoalTasksResponse: Decodable, Equatable, Sendable {
    public let items: [BridgeGoalTask]

    public init(items: [BridgeGoalTask]) {
        self.items = items
    }
}

/// GD-2 读面二：未归类任务（用户发起类——点子采纳 /
/// 对话派发——且还没有归到任何目标的任务板任务）。
/// 纯系统/定时/探针任务不在此面（调和读法定版）
public struct BridgeUngroupedTask: Decodable, Equatable, Identifiable, Sendable {
    /// 发起来源：adopted＝点子采纳生成、chat＝对话里派发
    public enum Origin: String, Decodable, Equatable, Sendable {
        case adopted
        case chat
    }

    public let taskId: String
    public let title: String
    public let status: String?
    public let bucket: String?
    public let origin: Origin
    /// origin == adopted 时的点子 id
    public let ideaId: String?
    /// origin == chat 时的归属会话 id
    public let ownerSessionId: String?
    public let createdAt: Double
    public let updatedAt: Double?

    public var id: String { taskId }

    public init(
        taskId: String, title: String, status: String?,
        bucket: String?, origin: Origin, ideaId: String?,
        ownerSessionId: String?, createdAt: Double,
        updatedAt: Double?
    ) {
        self.taskId = taskId
        self.title = title
        self.status = status
        self.bucket = bucket
        self.origin = origin
        self.ideaId = ideaId
        self.ownerSessionId = ownerSessionId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct BridgeUngroupedTasksResponse: Decodable, Equatable, Sendable {
    public let items: [BridgeUngroupedTask]
    /// 桥最近一次读到任务板的时刻（epoch 秒）：此面
    /// 的新鲜度出处，0＝还没读到过
    public let polledAt: Double

    public init(items: [BridgeUngroupedTask], polledAt: Double) {
        self.items = items
        self.polledAt = polledAt
    }
}

public struct BridgeBriefingsResponse: Decodable, Equatable, Sendable {
    public let items: [BridgeBriefing]

    public init(items: [BridgeBriefing]) {
        self.items = items
    }
}

// MARK: - 请求体（PATCH 目标：标题＋备注）

/// PATCH /goals/{id} 请求体：标题＋备注（G-6 起里程
/// 碑整概念移除，编辑保存一次 PATCH 只送这两项；桥
/// 侧对 milestones 键已转忽略，旧版 App 的全量体不会
/// 再把里程碑写回）
public struct BridgeGoalPatchRequest: Encodable, Equatable, Sendable {
    public let title: String
    public let note: String

    public init(title: String, note: String) {
        self.title = title
        self.note = note
    }

    /// 编辑保存口径：标题/备注去首尾空白（与新建同口径）
    public static func edited(
        title: String, note: String
    ) -> BridgeGoalPatchRequest {
        BridgeGoalPatchRequest(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

extension BridgeGoal {
    public func withOrganization(parentId: String?, category: GoalCategory?) -> BridgeGoal {
        BridgeGoal(id: id, title: title, note: note, entriesFingerprint: entriesFingerprint,
                   createdAt: createdAt, updatedAt: updatedAt, status: status,
                   completedAt: completedAt, parentId: parentId, source: source,
                   category: category, latestEntry: latestEntry, activity: activity)
    }

    public func withCategory(_ category: GoalCategory?) -> BridgeGoal {
        withOrganization(parentId: parentId, category: category)
    }

}

// MARK: - 目标呈现口径（P2）

/// 目标列表/详情的呈现派生（纯函数，单测钉死）：分组、
/// 子目标、进展摘要、折叠——视图只渲染这里的结果。
/// 数据真源恒为桥：这里不存任何状态、不做本地标记
/// （审计 R 档口径：不在 App 侧再建副本账）

public enum GoalBoard {
    /// 列表折叠阈值（照 Muse 目标行实测形态：先给 4
    /// 条、余者收进「显示另外N项」）
    public static let foldThreshold = 4

    /// 顶层目标（子目标只在父目标详情里出现，不进列表）
    public static func topLevel(_ goals: [BridgeGoal]) -> [BridgeGoal] {
        goals.filter { $0.parentId == nil }
    }

    /// 某目标的子目标（保持桥的 createdAt 升序）
    public static func children(
        of goalID: String, in goals: [BridgeGoal]
    ) -> [BridgeGoal] {
        goals.filter { $0.parentId == goalID }
    }

    /// 列表分组：进行中/已完成（仅顶层，各组保持桥序）
    public static func grouped(
        _ goals: [BridgeGoal]
    ) -> (active: [BridgeGoal], completed: [BridgeGoal]) {
        let top = topLevel(goals)
        return (
            active: top.filter { $0.status == .active },
            completed: top.filter { $0.status == .completed }
        )
    }

    /// 折叠裁切：未展开时只给前 foldThreshold 条＋隐藏数
    public static func folded<T>(
        _ items: [T], expanded: Bool
    ) -> (visible: [T], hiddenCount: Int) {
        guard !expanded, items.count > foldThreshold else {
            return (items, 0)
        }
        return (
            Array(items.prefix(foldThreshold)),
            items.count - foldThreshold
        )
    }

    /// 行内进展摘要的来源（设计档 §2.4）：最新一条进展
    /// 条目优先；无条目时回备注；全无则空串（行只剩
    /// 标题，不编造近况）。G-6 后里程碑兜底分支随概念
    /// 一并移除
    public static func summary(
        for goal: BridgeGoal, latestEntry: BridgeGoalEntry?
    ) -> String {
        if let latestEntry, !latestEntry.body.isEmpty {
            return latestEntry.body
        }
        if !goal.note.isEmpty {
            return goal.note
        }
        return ""
    }
}

// MARK: - 请求体（POST 新建点子）

/// POST /ideas 请求体：{title, detail?, goalId?,
/// category?}——可选字段为 nil 时不落键。category
/// （§177）值为分类键（IdeaCategory.pickerOptions）；
/// 桥侧通道未落地前桥忽略未知键、按无分类存——该卡
/// 在桥回填分类前不进列表（硬口径见 IdeaBoard
/// 的 categorySections），桥落地后同键即生效
public struct BridgeIdeaCreateRequest: Encodable, Equatable, Sendable {
    public let title: String
    public let detail: String?
    public let goalId: String?
    public let category: String?
    /// Native request identity; legacy workspace and bridge requests retain their original wire format.
    public var requestID: UUID?
    private enum CodingKeys: String, CodingKey { case title, detail, goalId, category }

    public init(
        title: String, detail: String?, goalId: String?,
        category: String? = nil
    ) {
        self.title = title
        self.detail = detail
        self.goalId = goalId
        self.category = category
    }

    /// 表单口径收口：标题/详情去首尾空白，详情空→不带字段
    public static func make(
        title: String, detail: String, goalId: String?,
        category: String? = nil
    ) -> BridgeIdeaCreateRequest {
        let trimmedDetail = detail.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        return BridgeIdeaCreateRequest(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            detail: trimmedDetail.isEmpty ? nil : trimmedDetail,
            goalId: goalId,
            category: category
        )
    }
}

// MARK: - 点子转任务计划

/// 点子 → kanban 任务的载荷组装（纯函数，单测钉死）：
/// 标题直用点子标题；正文＝详情（有才带行）＋关联目标
/// 行（挂了且目标名可解析才带）＋来源行。任务本体经
/// P3 KanbanStore.createTask 落板并回读确认，本计划
/// 只管「建成什么样」，不管成没成
public enum IdeaTaskPlan {
    public static func make(
        idea: BridgeIdea, goalTitle: String?
    ) -> (title: String, body: String) {
        var lines: [String] = []
        let detail = idea.detail.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if !detail.isEmpty {
            lines.append(detail)
        }
        if idea.goalId != nil, let goalTitle, !goalTitle.isEmpty {
            lines.append("关联目标：\(goalTitle)")
        }
        let evidence = idea.evidence.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        if !evidence.isEmpty {
            lines.append("依据：\(evidence)")
        }
        lines.append("来源：点子")
        return (title: idea.title, body: lines.joined(separator: "\n"))
    }
}

// MARK: - 已转任务本地标记

/// 【0.32.0 退役为真源】「已转任务」标记曾只存本地
/// （旧冻结合约无此字段）；P1 起桥 idea 带 taskId/
/// status，服务端为唯一真源，IdeasStore 不再读写本
/// 标记。类型与编解码保留（单测仍钉其行为），仅作
/// 历史口径存档，不再有生产调用方。原口径：UserDefaults
/// 落排序后的 id 数组（去重＋排序＋容脏）
public enum IdeaConversionMarks {
    public static func encode(_ ids: Set<String>) -> [String] {
        ids.sorted()
    }

    public static func decode(_ raw: [String]?) -> Set<String> {
        guard let raw else { return [] }
        return Set(raw.filter { !$0.isEmpty })
    }
}

// MARK: - 文件交付登记（§146，规格 delivery-registry-spec-20261111 §5）

/// 登记元数据（GET /deliveries/{id} 回执）：全部
/// 字段由登记端点回读实文件生成（名/大小/指纹/
/// 图片宽高/封面有无），App 不采信正文自述——这
/// 是登记制与「正文写路径」的根本区别。status 是
/// 桥在每次 GET 时按指纹实时复核的读时状态：
/// ok＝与登记时全符；stale＝登记后被改过（照常
/// 渲染、不加警示）；gone＝文件已不在（降级一
/// 行文本）。kind 与 App FileItemCategory 对齐。
public struct BridgeDelivery: Decodable, Equatable, Sendable {
    public struct Cover: Decodable, Equatable, Sendable {
        /// 360 档缩略快照在不在（登记时生成）
        public let thumb: Bool
        /// 封面快照在不在（图片 1080/文档纸面渲染等）
        public let cover: Bool

        public init(thumb: Bool, cover: Bool) {
            self.thumb = thumb
            self.cover = cover
        }
    }

    public enum Status: String, Decodable, Equatable, Sendable {
        case ok
        case stale
        case gone
    }

    public let id: String
    public let status: Status
    public let name: String
    public let path: String
    public let size: Int64
    public let mime: String?
    public let kind: String

    /// Registered-delivery id shape (dlv_ + 20 lowercase
    /// hex); only ids the registry issues have this form.
    public static func isValidID(_ id: String) -> Bool {
        guard id.hasPrefix("dlv_") else { return false }
        let hex = id.dropFirst(4)
        guard hex.count == 20 else { return false }
        return hex.allSatisfy { "0123456789abcdef".contains($0) }
    }

    /// Plugin file-catalog id shape: the file's SHA-256
    /// as 64 lowercase hex (oneday_deliver_file registers
    /// under it and the catalog ticket endpoint keys on
    /// it). Distinct from the legacy dlv_ registry id —
    /// both are valid delivery_id values in a file fence,
    /// they just resolve through different endpoints.
    public static func isCatalogSHAID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    /// Catalog ticket part carried alongside the meta
    /// when the delivery resolved through the plugin
    /// file catalog (SHA id). Not on the wire: excluded
    /// from CodingKeys, so legacy registry payloads
    /// decode with it nil. Presentation renders it via
    /// FilePartCardView/FileDownloadStore (ticket
    /// download + QuickLook preview + share).
    public var catalogPart: FilePart? = nil

    private enum CodingKeys: String, CodingKey {
        case id, status, name, path, size, mime, kind
        case width, height, sha256, registeredAt, cover
    }

    /// Meta synthesized from a catalog ticket part:
    /// name/size/mime are the catalog's measured values,
    /// path is the catalog reference form ("file:<sha>",
    /// same as DeliverablesView catalog entries), kind
    /// follows mime/extension so image deliveries are
    /// known to be images even though they render as
    /// file cards.
    public init(catalogPart part: FilePart) {
        let ext = part.fileExtension
        let isImage = (part.mimeType?.hasPrefix("image/") ?? false)
            || ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif"]
                .contains(ext)
        self.init(
            id: part.fileID, status: .ok, name: part.fileName,
            path: "file:" + part.fileID,
            size: part.fileSize ?? 0, mime: part.mimeType,
            kind: isImage ? "image" : "file",
            sha256: part.sha256 ?? part.fileID,
            cover: Cover(thumb: false, cover: false)
        )
        catalogPart = part
    }

    /// The FilePart to render/download for a catalog
    /// (SHA-id) delivery: the ticket part when present,
    /// otherwise synthesized from the meta itself (e.g.
    /// meta ingested from a settled message projection
    /// without a ticket round-trip — FileDownloadStore
    /// renews the ticket on start). Nil for non-catalog
    /// deliveries.
    public var resolvedCatalogPart: FilePart? {
        guard Self.isCatalogSHAID(id) else { return nil }
        if let catalogPart { return catalogPart }
        return FilePart(
            fileID: id, fileName: name, fileSize: size,
            mimeType: mime, sha256: sha256 ?? id,
            isCatalogFile: true
        )
    }
    public let width: Int?
    public let height: Int?
    public let sha256: String?
    public let registeredAt: String?
    public let cover: Cover

    public init(
        id: String, status: Status, name: String, path: String,
        size: Int64, mime: String?, kind: String,
        width: Int? = nil, height: Int? = nil,
        sha256: String? = nil, registeredAt: String? = nil,
        cover: Cover
    ) {
        self.id = id
        self.status = status
        self.name = name
        self.path = path
        self.size = size
        self.mime = mime
        self.kind = kind
        self.width = width
        self.height = height
        self.sha256 = sha256
        self.registeredAt = registeredAt
        self.cover = cover
    }

    /// 图片的实测像素尺寸（登记端点 Pillow 实测、
    /// 已校正 EXIF 方向）；非图片或未测得为 nil。
    /// §130 定高卡的卡宽由它先行算出，图未到版式
    /// 已定、不跳动
    public var imagePixelSize: CGSize? {
        guard let width, let height, width > 0, height > 0
        else { return nil }
        return CGSize(width: width, height: height)
    }
}

/// 登记快照图档位（GET /deliveries/{id}/<档位>）：
/// thumb＝360 档、cover＝封面档，与 §33 变体阶
/// 梯同名同义、不另起口径
public enum DeliveryImageVariant: String, Sendable {
    case thumb
    case cover
}

// MARK: - 桥错误口径（§139 自 App 层 OneDayBridgeClient 下沉 Core）

/// oneday-bridge 错误口径：与总览桥同分法——「没有钥匙」
/// 「钥匙被拒（401）」是桥未连接（钥匙问题），要在面
/// 上如实露；集合端点 404 是「桥未开通」；条目端点
/// 404 是记录已不在；其余失败给人话、不混报。
/// §139 起定义在 Core：错误→加载态的映射（StoreLoadState）
/// 与本类型同层共置，App 层客户端只负责抛出。
public enum OneDayBridgeError: Error, Sendable, Equatable {
    case noKey
    case unauthorized
    case bridgeMissing
    case recordGone
    case failed(String)
}

// MARK: - 留痕 DTO（P0 留痕底座，2026-11-13）

/// 留痕指向的对象（桥 _trace_view 的 target 原形）：
/// kind 决定点达路（session→进该会话续聊），id/label/
/// ref 缺失按空串收（不因单字段漂移整表解码失败）
public struct BridgeTraceTarget: Decodable, Equatable, Sendable {
    public let kind: String
    public let id: String
    public let label: String
    public let ref: String

    public init(kind: String, id: String, label: String, ref: String) {
        self.kind = kind
        self.id = id
        self.label = label
        self.ref = ref
    }

    private enum CodingKeys: String, CodingKey {
        case kind, id, label, ref
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(
            String.self, forKey: .kind) ?? ""
        id = try container.decodeIfPresent(
            String.self, forKey: .id) ?? ""
        label = try container.decodeIfPresent(
            String.self, forKey: .label) ?? ""
        ref = try container.decodeIfPresent(
            String.self, forKey: .ref) ?? ""
    }
}

/// 一条留痕（P0 契约五要素：动作／对象／时间／结果或
/// 失败原文／状态）：AI 的每个内部动作在伴生留痕账里
/// 的一行，append-only。ok 必带 result、failed 必带
/// error 原文（桥门口校验，App 侧原样呈现不改写）
public struct BridgeTrace: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    /// 动作名（点分命名，如 sessions.create / goals.create）
    public let action: String
    /// 动作者（本期恒 agent；用户亲手动作将来同账记 user）
    public let actor: String
    public let target: BridgeTraceTarget
    /// 发生时刻（epoch 秒，与全桥时间口径一致）
    public let at: Double
    /// "ok" 或 "failed"（未知值按失败收——留痕宁可显眼不许装没事）
    public let status: String
    public let result: String?
    public let error: String?

    public var isFailed: Bool { status != "ok" }
    public var date: Date { Date(timeIntervalSince1970: at) }

    public init(
        id: String, action: String, actor: String,
        target: BridgeTraceTarget, at: Double, status: String,
        result: String?, error: String?
    ) {
        self.id = id
        self.action = action
        self.actor = actor
        self.target = target
        self.at = at
        self.status = status
        self.result = result
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case id, action, actor, target, at, status, result, error
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        action = try container.decodeIfPresent(
            String.self, forKey: .action) ?? ""
        actor = try container.decodeIfPresent(
            String.self, forKey: .actor) ?? "agent"
        target = try container.decodeIfPresent(
            BridgeTraceTarget.self, forKey: .target)
            ?? BridgeTraceTarget(kind: "", id: "", label: "", ref: "")
        at = try container.decodeIfPresent(
            Double.self, forKey: .at) ?? 0
        status = try container.decodeIfPresent(
            String.self, forKey: .status) ?? "failed"
        result = try container.decodeIfPresent(
            String.self, forKey: .result)
        error = try container.decodeIfPresent(
            String.self, forKey: .error)
    }
}

public struct BridgeTracesResponse: Decodable, Sendable {
    public let items: [BridgeTrace]

    public init(items: [BridgeTrace]) {
        self.items = items
    }
}
