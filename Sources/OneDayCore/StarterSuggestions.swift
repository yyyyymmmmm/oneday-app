import Foundation

/// §455 聊天空态建议分级：需要处理 > 未完事项 > 时段
/// 相关 > 冷启回落。数值越小越优先，装配按级序与精排得分取前三。
public enum StarterSuggestionTier: Int, Codable, Equatable, Sendable {
    case actionNeeded = 0
    case unfinished = 1
    case timeContext = 2
    case fallback = 3
}

/// 推荐任务意图类目（用于偏好学习权重与 MMR 类目多样性重排）
public enum StarterSuggestionCategory: String, Codable, CaseIterable, Equatable, Sendable {
    case urgent
    case continuity
    case planning
    case analysis
    case creation
    case technical
    case general
}

/// 一条空态建议：
/// - `title` / `subtitle`：大厂双行卡片呈现用的精炼标题与语境副标；
/// - `text`：点按后可直接发出的完整自然问句；
/// - `key`：稳定身份指纹（状态类带状态指纹，状态一变旧抑制自动失效）；
/// - `category` / `score` / `reasonTag`：用于偏好学习、多样性去重与推荐理由标签。
public struct StarterSuggestion: Equatable, Sendable, Identifiable {
    public let key: String
    public let title: String
    public let subtitle: String
    public let text: String
    public let symbol: String
    public let tier: StarterSuggestionTier
    public let category: StarterSuggestionCategory
    public let reasonTag: String?
    public enum Destination: Equatable, Sendable {
        case chat, approvals, goal(String), session(String), idea(String)
    }
    public let destination: Destination
    public let score: Double

    public var id: String { key }

    public init(
        key: String,
        text: String,
        symbol: String,
        tier: StarterSuggestionTier,
        title: String? = nil,
        subtitle: String? = nil,
        category: StarterSuggestionCategory = .general,
        reasonTag: String? = nil,
        destination: Destination = .chat, score: Double = 0
    ) {
        self.key = key
        self.text = text
        self.symbol = symbol
        self.tier = tier
        self.title = title ?? Self.defaultTitle(for: text, tier: tier)
        self.subtitle = subtitle ?? text
        self.category = category
        self.reasonTag = reasonTag
        self.destination = destination
        self.score = score
    }

    private static func defaultTitle(
        for text: String, tier: StarterSuggestionTier
    ) -> String {
        switch tier {
        case .actionNeeded: return "待处理事项"
        case .unfinished: return "继续推进"
        case .timeContext: return "当下节奏"
        case .fallback:
            return starterTitlePhraseCut(text, limit: 12)
        }
    }
}

/// 装配快照：每一项都对应 App 已经在同步的真实数据口，
/// nil/空＝该口暂无数据（没同步到/当下无此事），引擎据此不脑补用户状态。
public struct StarterContext: Equatable, Sendable {
    /// 待批请求（Hub 审核段 /pending 回读）：token 是
    /// 状态指纹（条数＋最新一条 id），新待批到达即换。
    public struct PendingApprovals: Equatable, Sendable {
        public let count: Int
        public let token: String

        public init(count: Int, token: String) {
            self.count = count
            self.token = token
        }
    }

    /// 卡住的目标（activity.state == blocked 或有失败
    /// 任务）：token 是状态指纹（卡住起始/最近活动时刻）。
    public struct BlockedGoal: Equatable, Sendable {
        public let id: String
        public let title: String
        public let token: String

        public init(id: String, title: String, token: String) {
            self.id = id
            self.title = title
            self.token = token
        }
    }

    /// 在推进中的目标（running/waiting，取最近活动一条）
    public struct ActiveGoal: Equatable, Sendable {
        public let id: String
        public let title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// 最近一次运行失败的定时任务（last_error 非空）：
    /// token 是状态指纹（last_run_at 原串），再跑即换。
    public struct FailedCronJob: Equatable, Sendable {
        public let id: String
        public let name: String
        public let token: String

        public init(id: String, name: String, token: String) {
            self.id = id
            self.name = name
            self.token = token
        }
    }

    /// 近期真实对话会话快照（来自服务端 sessionLedger，用于上下文延续召回）
    public struct RecentSession: Equatable, Sendable {
        public let id: String
        public let title: String
        /// 距今小时数（用于指数时间衰减）
        public let hoursAgo: Double
        public let messageCount: Int

        public init(
            id: String, title: String, hoursAgo: Double, messageCount: Int = 2
        ) {
            self.id = id
            self.title = title
            self.hoursAgo = max(0, hoursAgo)
            self.messageCount = max(0, messageCount)
        }
    }

    public var pendingApprovals: PendingApprovals?
    public var failedCronJob: FailedCronJob?
    public var blockedGoal: BlockedGoal?
    public struct LinkedIdea: Equatable, Sendable {
        public let id: String
        public let title: String
        public let goalTitle: String
        public init(id: String, title: String, goalTitle: String) {
            self.id = id
            self.title = title
            self.goalTitle = goalTitle
        }
    }
    public var linkedIdea: LinkedIdea?
    public var reviewGoal: ActiveGoal?
    public var activeGoal: ActiveGoal?
    /// 未来 24 小时内有定时任务要跑的个数，0＝无
    public var upcomingCronCount: Int
    /// 近期活跃对话列表（按最近活跃排序，供上下文延续路召回）
    public var recentSessions: [RecentSession]
    /// 本地小时（0–23）；nil＝上下文整体未就绪（冷启首帧回落冷启三条）
    public var hour: Int?
    /// 本地星期（1=周日 … 7=周六），用于周末复盘/周一规划节律
    public var weekday: Int?
    /// 已用/已弃且在抑制窗内的 key 集
    public var suppressedKeys: Set<String>
    /// 在线学习得到的类目偏好分（点击 +1.0，不感兴趣 -0.75，范围 [-2.0, 6.0]）
    public var categoryAffinity: [StarterSuggestionCategory: Double]
    /// 曝光未点击次数（触发曝光疲劳惩罚，防止反复刷屏同一条）
    public var impressionCounts: [String: Int]
    /// 「换一批」探索种子（默认 0；递增时触发确定性探索轮换）
    public var explorationSeed: Int

    public init(
        pendingApprovals: PendingApprovals? = nil,
        failedCronJob: FailedCronJob? = nil,
        blockedGoal: BlockedGoal? = nil,
        activeGoal: ActiveGoal? = nil,
        upcomingCronCount: Int = 0,
        recentSessions: [RecentSession] = [],
        hour: Int? = nil,
        weekday: Int? = nil,
        suppressedKeys: Set<String> = [],
        categoryAffinity: [StarterSuggestionCategory: Double] = [:],
        impressionCounts: [String: Int] = [:],
        explorationSeed: Int = 0
    ) {
        self.pendingApprovals = pendingApprovals
        self.failedCronJob = failedCronJob
        self.blockedGoal = blockedGoal
        self.activeGoal = activeGoal
        self.upcomingCronCount = upcomingCronCount
        self.recentSessions = recentSessions
        self.hour = hour
        self.weekday = weekday
        self.suppressedKeys = suppressedKeys
        self.categoryAffinity = categoryAffinity
        self.impressionCounts = impressionCounts
        self.explorationSeed = explorationSeed
    }
}

/// 大厂级四段式空态推荐引擎（多源召回 → 多因子精排 → 类目多样性重排 → 兜底保底）：
/// 1. **多源召回**：紧急待办（待批/失败定时/卡住目标）> 近期上下文延续（72h 内对话）> 在办目标与定时 > 时段与星期节律 > 探索/冷启池；
/// 2. **多因子精排**：`FinalScore = Base × TimeDecay + AffinityBoost - ImpressionFatigue + ExplorationJitter`；
/// 3. **多样性重排**：除紧急告警外，同类目首轮最多占 1 席，避免满屏同质任务；
/// 4. **冷启保底**：上下文未就绪或全量被抑制时，无条件保底展示冷启三条，空态永不空白。
public enum StarterSuggestionsEngine {
    public static let maxCount = 3

    private struct Candidate {
        let suggestion: StarterSuggestion
        let baseScore: Double
        let finalScore: Double
    }

    public static func suggestions(
        context: StarterContext
    ) -> [StarterSuggestion] {
        // 极端冷启未就绪（无真实上下文且无探索种子）：严格按冷启池顺序输出（保冷启首帧稳定）
        let hasLiveSignal = context.pendingApprovals != nil
            || context.failedCronJob != nil
            || context.blockedGoal != nil
            || context.activeGoal != nil || context.reviewGoal != nil || context.linkedIdea != nil
            || context.upcomingCronCount > 0
            || !context.recentSessions.isEmpty
            || context.hour != nil

        var rawCandidates: [(StarterSuggestion, Double)] = []

        // MARK: - Stage 1: 多源召回（Multi-Source Recall）

        // 1) 实时高优事件（Urgent / Actionable，基分 92–100）
        if let pending = context.pendingApprovals, pending.count > 0 {
            rawCandidates.append((
                StarterSuggestion(
                    key: "approvals/\(pending.token)",
                    text: L10n.format("有 %lld 条请求等我批，帮我逐条看看都要批什么", pending.count),
                    symbol: "checkmark.shield",
                    tier: .actionNeeded,
                    title: L10n.format("处理 %lld 条待审批", pending.count),
                    subtitle: "逐条查看内容与风险，快速决定放行或驳回",
                    category: .urgent,
                    reasonTag: "待处理", destination: .approvals
                ),
                100.0
            ))
        }
        if let job = context.failedCronJob {
            rawCandidates.append((
                StarterSuggestion(
                    key: "cronFailed/\(job.id)/\(job.token)",
                    text: L10n.format("定时任务「%@」上次运行失败了，帮我看看是什么原因", job.name),
                    symbol: "exclamationmark.triangle",
                    tier: .actionNeeded,
                    title: L10n.format("排查「%@」异常", job.name),
                    subtitle: "查看上次定时任务失败原因并给出修复方案",
                    category: .urgent,
                    reasonTag: "任务异常"
                ),
                96.0
            ))
        }
        if let goal = context.blockedGoal {
            rawCandidates.append((
                StarterSuggestion(
                    key: "goalBlocked/\(goal.id)/\(goal.token)",
                    text: L10n.format("目标「%@」卡住了，帮我看看卡在哪一步、怎么往下推进", goal.title),
                    symbol: "flag",
                    tier: .actionNeeded,
                    title: "疏通卡住的目标",
                    subtitle: L10n.format("诊断「%@」当前阻塞点与下一步动作", goal.title),
                    category: .urgent,
                    reasonTag: "受阻", destination: .goal(goal.id)
                ),
                92.0
            ))
        }

        // 2) 未完事项（在办目标 / 近期上下文延续 / 即将运行的定时，基分 66–78）
        if let idea = context.linkedIdea {
            rawCandidates.append((StarterSuggestion(
                key: "goalIdea/\(idea.id)", text: L10n.format("看看「%@」怎样推动「%@」。", idea.title, idea.goalTitle),
                symbol: "lightbulb", tier: .unfinished, title: idea.title,
                subtitle: L10n.format("为「%@」准备的下一步", idea.goalTitle), category: .planning,
                reasonTag: "相关点子", destination: .idea(idea.id)
            ), 82))
        }

        if let goal = context.reviewGoal {
            rawCandidates.append((StarterSuggestion(
                key: "goalReview/\(goal.id)", text: L10n.format("看看「%@」的交付结果。", goal.title),
                symbol: "checklist", tier: .actionNeeded, title: L10n.format("验收「%@」", goal.title),
                subtitle: "看板已进入待验收，打开查看结果", category: .urgent,
                reasonTag: "待验收", destination: .goal(goal.id)
            ), 98))
        }

        if let goal = context.activeGoal, goal.id != context.reviewGoal?.id, goal.id != context.blockedGoal?.id {
            rawCandidates.append((
                StarterSuggestion(
                    key: "goalActive/\(goal.id)",
                    text: L10n.format("目标「%@」现在进展到哪了？", goal.title),
                    symbol: "target",
                    tier: .unfinished,
                    title: L10n.format("跟进「%@」", goal.title),
                    subtitle: "汇总当前最新进展与下一步待办",
                    category: .planning,
                    reasonTag: "进行中", destination: .goal(goal.id)
                ),
                78.0
            ))
        }

        // 近期真实对话延续召回（指数时间衰减：1h→72，12h→55，24h→41，48h→22）
        let usableSessions = context.recentSessions
            .filter { session in
                let trimmed = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty
                    && trimmed != "主线"
                    && trimmed != "新对话"
                    && trimmed != "未命名对话"
                    && session.hoursAgo <= 72
            }
            .prefix(3)
        for (idx, session) in usableSessions.enumerated() {
            let decay = exp(-0.025 * session.hoursAgo)
            let base = (74.0 - Double(idx) * 4.0) * decay
            let shortTitle = starterTitlePhraseCut(session.title, limit: 13)
            let timeLabel: String
            if session.hoursAgo < 3 {
                timeLabel = "刚刚聊过"
            } else if session.hoursAgo < 24 {
                timeLabel = "今天聊过"
            } else {
                timeLabel = "近期对话"
            }
            rawCandidates.append((
                StarterSuggestion(
                    key: "recentSession/\(session.id)",
                    text: L10n.format("接着我们上次关于「%@」的讨论，帮我梳理一下现状和下一步最该先做什么", session.title),
                    symbol: "bubble.left.and.text.bubble.right",
                    tier: .unfinished,
                    title: L10n.format("继续「%@」", shortTitle),
                    subtitle: "承接上次上下文，梳理结论与下一步行动",
                    category: .continuity,
                    reasonTag: timeLabel, destination: .session(session.id)
                ),
                max(42.0, base)
            ))
        }

        if context.upcomingCronCount > 0 {
            rawCandidates.append((
                StarterSuggestion(
                    key: "cronUpcoming",
                    text: "接下来 24 小时有哪些定时任务要跑？帮我列一下",
                    symbol: "clock",
                    tier: .unfinished,
                    title: L10n.format("即将运行 %lld 个定时任务", context.upcomingCronCount),
                    subtitle: "查看未来 24 小时计划与执行时间",
                    category: .planning,
                    reasonTag: "定时"
                ),
                70.0
            ))
        }

        // 3) 时段与星期节律（基分 56–62）
        if let hour = context.hour,
           let time = timeSuggestion(hour: hour) {
            rawCandidates.append((time, 62.0))
        }
        if let weekday = context.weekday,
           let rhythm = weekdayRhythmSuggestion(weekday: weekday, hour: context.hour) {
            rawCandidates.append((rhythm, 55.0))
        }

        // 4) 冷启回落池（始终在召回池内，保证兜底与兼容性）
        for (index, text) in EmptyChatSuggestions.texts.enumerated() {
            let meta = fallbackMetadata(at: index, text: text)
            rawCandidates.append((
                StarterSuggestion(
                    key: "fallback/\(index)",
                    text: text,
                    symbol: EmptyChatSuggestions.symbols[index],
                    tier: .fallback,
                    title: meta.title,
                    subtitle: meta.subtitle,
                    category: meta.category,
                    reasonTag: nil
                ),
                38.0 - Double(index)
            ))
        }

        // 5) 偏好探索池（有上下文或点击「换一批」时启用，覆盖分析/写作/技术/效率四类）
        if hasLiveSignal || context.explorationSeed > 0 {
            for (index, item) in explorationPool.enumerated() {
                rawCandidates.append((item, 34.0 - Double(index) * 0.5))
            }
        }

        // MARK: - Stage 2: 过滤抑制 ＋ 多因子精排（Multi-Factor Scoring）

        var scored: [Candidate] = []
        var seenKeys = Set<String>()
        for (item, baseScore) in rawCandidates {
            guard seenKeys.insert(item.key).inserted else { continue }
            guard !context.suppressedKeys.contains(item.key) else { continue }

            let affinity = context.categoryAffinity[item.category] ?? 0
            // 偏好加成：最多 +27 / -9，绝不压过 92+ 的紧急待办
            let affinityBoost = max(-9.0, min(27.0, affinity * 4.5))

            // 曝光疲劳惩罚：非紧急条目连续曝光 >=2 次未点则逐步降权，避免死缠烂打
            let impressions = context.impressionCounts[item.key] ?? 0
            let fatiguePenalty: Double
            if item.tier == .actionNeeded || impressions < 2 {
                fatiguePenalty = 0
            } else {
                fatiguePenalty = min(Double(impressions - 1) * 8.0, 28.0)
            }

            // 探索轮换扰动：点击「换一批」(explorationSeed > 0) 时对非紧急条目做确定性轮换
            let exploreJitter: Double
            if context.explorationSeed > 0 && item.tier != .actionNeeded {
                let hash = stableHash("\(item.key)#\(context.explorationSeed)")
                exploreJitter = Double(hash % 24)
            } else {
                exploreJitter = 0
            }

            let finalScore = baseScore + affinityBoost - fatiguePenalty + exploreJitter
            let enriched = StarterSuggestion(
                key: item.key,
                text: item.text,
                symbol: item.symbol,
                tier: item.tier,
                title: item.title,
                subtitle: item.subtitle,
                category: item.category,
                reasonTag: item.reasonTag,
                destination: item.destination, score: finalScore
            )
            scored.append(Candidate(
                suggestion: enriched,
                baseScore: baseScore,
                finalScore: finalScore
            ))
        }

        // 无实时信号且无探索种子时，严格保持冷启顺序；否则按精排得分降序
        if hasLiveSignal || context.explorationSeed > 0 {
            scored.sort { lhs, rhs in
                if lhs.finalScore != rhs.finalScore {
                    return lhs.finalScore > rhs.finalScore
                }
                return lhs.baseScore > rhs.baseScore
            }
        }

        // MARK: - Stage 3: 类目多样性重排（Category Diversity Re-Ranking）

        var picked: [StarterSuggestion] = []
        var seenTexts = Set<String>()
        var categoryCounts: [StarterSuggestionCategory: Int] = [:]

        // 第一轮：非紧急类目同类至多 1 席，保证 3 张卡视角丰富不重复
        for candidate in scored where picked.count < maxCount {
            let item = candidate.suggestion
            if item.tier != .actionNeeded, (categoryCounts[item.category] ?? 0) >= 1 {
                continue
            }
            guard seenTexts.insert(item.text).inserted else { continue }
            picked.append(item)
            categoryCounts[item.category, default: 0] += 1
        }

        // 第二轮：若因类目去重不足 3 条，放宽类目上限按精排分补满
        if picked.count < maxCount {
            for candidate in scored where picked.count < maxCount {
                let item = candidate.suggestion
                guard !picked.contains(where: { $0.key == item.key }) else { continue }
                guard seenTexts.insert(item.text).inserted else { continue }
                picked.append(item)
            }
        }

        // MARK: - Stage 4: 极端保底（连回落全被抑制时整池原样出，空态永不空白）
        return picked
    }

    /// 时段条：一句不编造事实的时段问句（只依赖钟点本身）
    static func timeSuggestion(hour: Int) -> StarterSuggestion? {
        switch hour {
        case 6..<11:
            return StarterSuggestion(
                key: "time/morning",
                text: "帮我过一遍今天的安排：日程、待办，还有在跑的任务",
                symbol: "sun.max",
                tier: .timeContext,
                title: "今日早间梳理",
                subtitle: "快速过一遍今天的日程、待办与在跑任务",
                category: .planning,
                reasonTag: "早间"
            )
        case 11..<18:
            return StarterSuggestion(
                key: "time/day",
                text: "帮我看看手头在推进的几件事都到哪一步了",
                symbol: "clock",
                tier: .timeContext,
                title: "手头事项进度",
                subtitle: "盘点当前推进中的任务，挑出最优先的一项",
                category: .planning,
                reasonTag: "午间"
            )
        case 18..<23:
            return StarterSuggestion(
                key: "time/evening",
                text: "帮我复盘一下今天，再看看明天有什么要提前准备的",
                symbol: "moon",
                tier: .timeContext,
                title: "今日复盘与明日准备",
                subtitle: "总结今天产出，提前标出明天关键事项",
                category: .analysis,
                reasonTag: "晚间"
            )
        default:
            return StarterSuggestion(
                key: "time/night",
                text: "帮我看看还有什么没收尾的事",
                symbol: "moon.stars",
                tier: .timeContext,
                title: "睡前收尾清单",
                subtitle: "检查遗留事项，把未完的安心排到明天",
                category: .planning,
                reasonTag: "夜间"
            )
        }
    }

    /// 星期节律条（周一规划 / 周末周报）
    private static func weekdayRhythmSuggestion(
        weekday: Int, hour: Int?
    ) -> StarterSuggestion? {
        if weekday == 2, let hour, hour < 12 {
            return StarterSuggestion(
                key: "rhythm/monday",
                text: "帮我梳理这周最核心的 3 件事，按优先级排个节奏",
                symbol: "calendar",
                tier: .timeContext,
                title: "本周核心优先级",
                subtitle: "聚焦本周最重要的 3 件事并排好推进节奏",
                category: .planning,
                reasonTag: "周一"
            )
        }
        if weekday == 1 || weekday == 7 {
            return StarterSuggestion(
                key: "rhythm/weekend",
                text: "帮我总结一下这周完成的关键进展和值得沉淀的经验",
                symbol: "sparkles",
                tier: .timeContext,
                title: "本周进展回顾",
                subtitle: "沉淀这周的成果与经验，轻松迎接下周",
                category: .analysis,
                reasonTag: "周末"
            )
        }
        return nil
    }

    private static func fallbackMetadata(
        at index: Int, text: String
    ) -> (title: String, subtitle: String, category: StarterSuggestionCategory) {
        switch index {
        case 0:
            return ("理清当下待办", text, .planning)
        case 1:
            return ("拆解复杂问题", text, .analysis)
        case 2:
            return ("快速起草与润色", text, .creation)
        default:
            return ("开始新对话", text, .general)
        }
    }

    private static let explorationPool: [StarterSuggestion] = [
        StarterSuggestion(
            key: "explore/decision",
            text: "我手头有个拿不准的决定，帮我按利弊和长期风险做个结构化对比",
            symbol: "scale.3d",
            tier: .fallback,
            title: "结构化决策分析",
            subtitle: "从收益、成本与长期风险拆解二选一难题",
            category: .analysis
        ),
        StarterSuggestion(
            key: "explore/writing",
            text: "帮我润色一段文字，让它更简洁有力、逻辑清晰，适合发给重要对象",
            symbol: "pencil.line",
            tier: .fallback,
            title: "文案精炼润色",
            subtitle: "提炼重点、优化语气，快速成稿",
            category: .creation
        ),
        StarterSuggestion(
            key: "explore/debug",
            text: "帮我排查一个技术问题或评审一段代码架构，直接指出隐患和改进方案",
            symbol: "chevron.left.forwardslash.chevron.right",
            tier: .fallback,
            title: "代码与架构评审",
            subtitle: "定位根因、指出潜在边界问题与最优解法",
            category: .technical
        ),
        StarterSuggestion(
            key: "explore/plan",
            text: "帮我把一个模糊的想法拆成可执行的三步行动计划和验收标准",
            symbol: "checklist",
            tier: .fallback,
            title: "想法拆成行动计划",
            subtitle: "把目标细化为可执行步骤与里程碑",
            category: .planning
        ),
    ]

    private static func stableHash(_ input: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}

/// 在线反馈与抑制记账本（纯值，落盘归 App 侧）：
/// - `used` / `dismissed`：按分级冷却窗抑制（状态类 7 天、时段类 20 小时、回落类 3 天）；
/// - `categoryAffinity`：在线学习用户对各类目任务的偏好权重（点击 +1.0、不感兴趣 -0.75）；
/// - `impressions`：记录未点击曝光次数，驱动曝光疲劳降权（点击后清零）。
public struct StarterSuggestionMarkBook: Codable, Equatable, Sendable {
    public struct Mark: Codable, Equatable, Sendable {
        public var tier: StarterSuggestionTier
        public var at: Date

        public init(tier: StarterSuggestionTier, at: Date) {
            self.tier = tier
            self.at = at
        }
    }

    public private(set) var used: [String: Mark] = [:]
    public private(set) var dismissed: [String: Mark] = [:]
    public private(set) var categoryAffinityRaw: [String: Double] = [:]
    public private(set) var impressions: [String: Int] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case used, dismissed, categoryAffinityRaw, impressions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        used = try container.decodeIfPresent([String: Mark].self, forKey: .used) ?? [:]
        dismissed = try container.decodeIfPresent([String: Mark].self, forKey: .dismissed) ?? [:]
        categoryAffinityRaw = try container.decodeIfPresent([String: Double].self, forKey: .categoryAffinityRaw) ?? [:]
        impressions = try container.decodeIfPresent([String: Int].self, forKey: .impressions) ?? [:]
    }

    public static func window(
        for tier: StarterSuggestionTier
    ) -> TimeInterval {
        switch tier {
        case .actionNeeded, .unfinished: return 7 * 24 * 3600
        case .timeContext: return 20 * 3600
        case .fallback: return 3 * 24 * 3600
        }
    }

    public var categoryAffinity: [StarterSuggestionCategory: Double] {
        var result: [StarterSuggestionCategory: Double] = [:]
        for (raw, value) in categoryAffinityRaw {
            if let cat = StarterSuggestionCategory(rawValue: raw) {
                result[cat] = value
            }
        }
        return result
    }

    public mutating func markUsed(
        key: String,
        tier: StarterSuggestionTier,
        category: StarterSuggestionCategory = .general,
        at: Date
    ) {
        used[key] = Mark(tier: tier, at: at)
        impressions[key] = nil
        let next = min(6.0, (categoryAffinityRaw[category.rawValue] ?? 0) + 1.0)
        categoryAffinityRaw[category.rawValue] = next
    }

    public mutating func markDismissed(
        key: String,
        tier: StarterSuggestionTier,
        category: StarterSuggestionCategory = .general,
        at: Date
    ) {
        dismissed[key] = Mark(tier: tier, at: at)
        impressions[key] = nil
        let next = max(-2.0, (categoryAffinityRaw[category.rawValue] ?? 0) - 0.75)
        categoryAffinityRaw[category.rawValue] = next
    }

    /// 记录本轮曝光的 key（未点击时累计曝光次数，触发后续疲劳衰减）
    public mutating func recordImpressions(keys: [String]) {
        for key in keys {
            let current = impressions[key] ?? 0
            impressions[key] = min(20, current + 1)
        }
    }

    /// 当下仍在抑制窗内的 key 集（用过与弃过同等对待）
    public func suppressedKeys(now: Date) -> Set<String> {
        var keys = Set<String>()
        for (key, mark) in used
        where now.timeIntervalSince(mark.at) < Self.window(for: mark.tier) {
            keys.insert(key)
        }
        for (key, mark) in dismissed
        where now.timeIntervalSince(mark.at) < Self.window(for: mark.tier) {
            keys.insert(key)
        }
        return keys
    }

    /// 清掉已过窗的旧标记并轻度衰减过老偏好（账本不膨胀）
    public mutating func prune(now: Date) {
        used = used.filter {
            now.timeIntervalSince($0.value.at)
                < Self.window(for: $0.value.tier)
        }
        dismissed = dismissed.filter {
            now.timeIntervalSince($0.value.at)
                < Self.window(for: $0.value.tier)
        }
        if impressions.count > 64 {
            impressions = Dictionary(
                uniqueKeysWithValues: impressions
                    .sorted { $0.value > $1.value }
                    .prefix(32)
                    .map { ($0.key, $0.value) }
            )
        }
    }
}

/// 标题短截：按短语边界切不断句（2026-12-06 空态重做，
/// ChatGPT 单行标题口径）。限长内有闭标点就贴着闭标点切
/// （含标点收尾、不用 …）；无闭标点、有开括号就贴着开括
/// 号前切（不留悬空的「（」）；两者皆无才硬切＋…。
/// 如「夜间对齐与记忆整理（静默轻…」→「夜间对齐与记忆整理」。
private func starterTitlePhraseCut(_ text: String, limit: Int) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > limit else { return trimmed }
    let head = String(trimmed.prefix(limit))
    let close: Set<Character> = ["，", "。", "、", "；", "：", "！", "？", " ", "\n", "）", "」", "…"]
    if let idx = head.lastIndex(where: { close.contains($0) }),
       head.distance(from: head.startIndex, to: idx) >= 4 {
        return String(head[...idx])
    }
    let open: Set<Character> = ["（", "「", "【", "("]
    if let idx = head.lastIndex(where: { open.contains($0) }),
       head.distance(from: head.startIndex, to: idx) >= 4 {
        return String(head[..<idx])
    }
    return String(trimmed.prefix(max(1, limit - 2))) + "…"
}
