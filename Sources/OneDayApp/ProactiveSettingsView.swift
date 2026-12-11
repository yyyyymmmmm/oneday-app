import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// 主动功能类型（纯官方 Hermes 原生技能 + 工作区文件 + 定时任务）
enum ProactiveFeatureKind: String, Identifiable, Sendable {
    case feed
    case ideas

    var id: String { rawValue }

    var title: String {
        switch self {
        case .feed: return L10n.string("每日主动动态")
        case .ideas: return L10n.string("每日点子提炼")
        }
    }

    var shortSubtitle: String {
        switch self {
        case .feed: return L10n.string("按你的关注方向自动联网调研，每天整理成精简可读的每日动态。")
        case .ideas: return L10n.string("结合你的长期目标与近期对话，每天提炼可落地执行的灵感点子。")
        }
    }

    var heroSymbol: String {
        switch self {
        case .feed: return "newspaper.fill"
        case .ideas: return "lightbulb.fill"
        }
    }

    var jobName: String {
        switch self {
        case .feed: return "Hodie 每日动态"
        case .ideas: return "Hodie 每日点子"
        }
    }

    /// Resolve our own schedule first, then an unambiguous historical preset.
    func scheduledJob(in jobs: [CronJob]) -> CronJob? {
        let current = jobs.filter { $0.name?.caseInsensitiveCompare(jobName) == .orderedSame }
        if !current.isEmpty { return current.count == 1 ? current[0] : nil }
        // 旧名留作历史别名：服务端改名前旧任务仍能认出，不重复创建
        let aliases = self == .feed
            ? ["每日早报（平替旧动态页）", "每日早报", "daily-briefing", "oneday-daily-briefing", "动态调研", "oneday 每日动态"]
            : ["每日点子生成", "每日点子", "idea-harvester", "oneday-idea-harvester", "oneday 每日点子"]
        let matches = jobs.filter { aliases.contains($0.name?.lowercased() ?? "") }
        return matches.count == 1 ? matches[0] : nil
    }

    var skillName: String {
        switch self {
        case .feed: return "hodie-daily-briefing"
        case .ideas: return "hodie-idea-harvester"
        }
    }

    var defaultHour: Int {
        switch self {
        case .feed: return 8
        case .ideas: return 21
        }
    }

    var defaultMinute: Int {
        switch self {
        case .feed: return 30
        case .ideas: return 0
        }
    }

    var defaultSchedule: String {
        "\(defaultMinute) \(defaultHour) * * *"
    }

    var defaultTimeText: String {
        L10n.format("每天 %02d:%02d", defaultHour, defaultMinute)
    }

    var cronPrompt: String {
        switch self {
        case .feed:
            return "先读工作区 taste/signals.md 口味账（点赞主题抬权、取消点赞/讨论说不要的降权）与根目录 FEED_BRIEF.md（旧版缺失时参考 PROACTIVE_PREFERENCES.md 的关注主题），再联网检索近 24 小时真实动态，写入 briefings/YYYY-MM-DD-morning.md：一帖一条、每条一个 ## 小节，标题≤30 字、正文 80–180 字且≤3 句、「为什么值得看：」≤60 字、链接逐字抄本轮检索结果、配图 0–2 张只许检索页里的图；事实只许来自本轮检索，材料里没有的一个字不许编，正文或链接出现检索结果之外的地址整条作废重写；读不到偏好或检索无结果宁可不写文件，禁止把说明文字写成简报条目；生成时间/数据源/检索窗口只写文件头 frontmatter、不进正文。"
        case .ideas:
            return "先读工作区 taste/signals.md 口味账（点赞主题抬权、讨论说不要的避开），再读 goals/INDEX.md、PROACTIVE_PREFERENCES.md、最近对话与 ideas/INBOX.md（避重复），提炼 2-3 个点子追加到 ideas/INBOX.md 的「## 待评估灵感」下：每卡必须指得出依据（哪条目标/哪段对话），指不出不产出、素材不足宁可少产；标题用第一人称承揽句式「我可以…」、扎在主人真实事务上；分类限七类（健康/人际关系/财务/事业/兴趣/效率提升/其他）、标签短语≤12 字、形态 chat/routine/goal 三选一、emoji 按每卡内容逐卡选；行格式：- [YYYY-MM-DD] #分类键 emoji 标题 ｜ 说明 ｜ 标签：短语 ｜ 依据：一句话 ｜ 交付物：名（说明）、名2 ｜ 形态：kind。"
        }
    }

    var skillMarkdown: String {
        switch self {
        case .feed:
            return """
            ---
            name: hodie-daily-briefing
            description: 读取口味账与关注偏好，联网检索后按一帖一条硬规格生成每日简报写入 briefings/ 目录，供 Hodie 动态页展示。
            ---
            # Hodie 每日动态简报技能

            ## 步骤
            0. 先读工作区 `taste/signals.md` 口味账（不存在跳过）：点赞过的主题本轮抬权；取消点赞、讨论里说不要的主题降权避开；点赞帖若源自某个点子主题，围绕该主题深挖。
            1. 从 `FEED_BRIEF.md` 读取关注主题和排除项；旧版缺失时读取 `PROACTIVE_PREFERENCES.md` 的主题。投递设置仍取主动协作偏好。
            2. 联网检索近 24 小时动态，筛选 3-5 条。**事实只许来自本轮真实检索结果，材料里没有的一个字不许编。**

            ## 硬规格（一帖一条）
            - 文件头先写 YAML frontmatter（`---` 包裹），只放账目：生成时间、数据源、检索窗口；其后正文首行 `# YYYY-MM-DD 每日动态`。
            - 每条新闻独立成帖：一个 `## 标题` 小节，标题 ≤30 字；正文 80–180 字、≤3 句；其后一行「为什么值得看：…」≤60 字。
            - 链接逐字抄本轮检索结果；配图 0–2 张，只许用检索页里出现的图、写成 `![](图片地址)`。
            - 审计口径：正文或链接出现本轮检索结果之外的地址，整条作废重写；写完逐条自查字数与句数。
            - 元信息（生成时间/数据源/检索窗口）只许进 frontmatter，禁止写成正文小节。

            ## 空转禁令
            读不到偏好/记忆、或检索无结果时，宁可不写文件；禁止把「记忆尚未加载完成」这类说明文字写成简报条目。
            """
        case .ideas:
            return """
            ---
            name: hodie-idea-harvester
            description: 结合口味账、用户目标与近期对话提炼扎在真实事务上的点子，按结构化行格式写入 ideas/INBOX.md，供 Hodie 点子页展示。
            ---
            # Hodie 每日点子提炼技能

            ## 步骤
            0. 先读工作区 `taste/signals.md` 口味账（不存在跳过）：点赞主题方向抬权、讨论说不要的避开；点赞帖主题对应 INBOX 里某个点子的，同类点子优先（已验证受欢迎）。
            1. 读工作区 `goals/INDEX.md`、`PROACTIVE_PREFERENCES.md`、最近对话与 `ideas/INBOX.md`（避免重复）。

            ## 素材门（硬规矩）
            - 每卡必须指得出依据：来自哪条目标、哪段对话，写进「依据：」段；指不出依据就不产出。
            - 内容必须扎在主人真实事务上（真实项目、真实数字、真实进展）；素材不足宁可少产或不产，禁止放之四海的空泛卡。

            ## 文案与字段规格
            - 标题用第一人称承揽句式「我可以…」（如「我可以查清首页下滑和 504 原因并修复」），不用话题短语。
            - 分类限七类，行内写键：health 健康 / relationships 人际关系 / finance 财务 / career 事业 / interest 兴趣 / efficiency 效率提升 / other 其他。
            - 标签：分类下的自由短语 ≤12 字（如「服务器运维」）。
            - 形态：chat 对话 / routine 例行 / goal 目标，三选一。
            - emoji 按每卡内容逐卡选、与主题对应（数据📊／商城🏪／文档📄／计划📅／住户🏠／清单📋），不许整批同图。
            - 交付物：这张卡做成后包含哪些东西，以「名（说明）」式列出。

            ## 产出格式（v2 行，追加到 `## 待评估灵感` 下）
            `- [YYYY-MM-DD] #<分类键> <emoji> <标题> ｜ <说明> ｜ 标签：<短语> ｜ 依据：<一句话> ｜ 交付物：<名（说明）、名2> ｜ 形态：<chat|routine|goal>`
            说明之后各段按有无省略（形态为 chat 时可省）；旧一行式 `- [日期] #分类 标题 ｜ 说明` 仍兼容，不要改写存量行。
            """
        }
    }

    var consentItems: [(symbol: String, title: String, detail: String)] {
        switch self {
        case .feed:
            return [
                (
                    "sparkles",
                    L10n.string("按你的关注自动调研整理"),
                    L10n.string("在你的 Hermes 上启用每日动态能力，只读取你写下的关注偏好，按规范生成精简简报。")
                ),
                (
                    "clock.arrow.2.circlepath",
                    L10n.string("默认每天 08:30 后台定时执行"),
                    L10n.string("全程在你自己的 Hermes 服务器后台静默运行，随时可以调整推送时间或一键暂停。")
                ),
                (
                    "shield.checkered",
                    L10n.string("不覆盖已有内容，随时可控"),
                    L10n.string("仅在首次开启时初始化偏好模板，绝不覆写你已有笔记；关闭开关只暂停任务，保留全部历史动态。")
                ),
            ]
        case .ideas:
            return [
                (
                    "sparkles",
                    L10n.string("结合目标与对话自动提炼灵感"),
                    L10n.string("在你的 Hermes 上启用点子提炼能力，从近期上下文与目标中筛选真正可落地的建议。")
                ),
                (
                    "clock.arrow.2.circlepath",
                    L10n.string("默认每天 21:00 后台定时执行"),
                    L10n.string("全程在你自己的 Hermes 服务器后台静默运行，随时可以调整时间或手动触发一轮。")
                ),
                (
                    "shield.checkered",
                    L10n.string("与手动记录双向同步，随时可控"),
                    L10n.string("仅在首次开启时创建收集箱文件，绝不覆盖已有内容；关闭开关仅暂停定时任务，绝不删除历史点子。")
                ),
            ]
        }
    }
}

/// 主动动态与点子自动化中枢（全局单例 · 100% 官方原生 Hermes API）：
/// 大厂异步状态机原则：
/// 1. 「功能开关态（enabled）」与「后台生成态（generatingKinds）」彻底解耦：
///    开启/恢复定时任务成功后立刻乐观置为开启，绝不等待耗时 1 分钟的后台生成任务；
/// 2. 后台生成不阻塞开关、不禁用时间选择器，并在动态页/点子页全局实时同步「生成中…」状态。
@MainActor
@Observable
final class ProactiveAutomationStore {
    static let shared = ProactiveAutomationStore()

    private(set) var isLoading = false
    /// 仅在执行“创建/恢复/暂停/改时间”的短请求（~0.5s）期间占位，绝不因后台生成置位
    private(set) var togglingKinds: Set<ProactiveFeatureKind> = []
    /// 后台异步生成中的功能集合（与开关完全正交，供设置页 / 动态页 / 点子页共享）
    private(set) var generatingKinds: Set<ProactiveFeatureKind> = []
    private(set) var generationStartedAt: [ProactiveFeatureKind: Date] = [:]
    /// 乐观开关态覆盖：开启/关闭接口成功后立即生效，避免接口回读滞后导致开关回弹
    private var optimisticEnabled: [ProactiveFeatureKind: Bool] = [:]
    private var lastRefreshedAt: Date?

    private(set) var feedJob: CronJob?
    private(set) var ideasJob: CronJob?
    private(set) var notice: String?
    private(set) var errorText: String?

    // MARK: - job 快照落盘（路径乙，2026-12-02）

    /// job 内存值所属的连接配置键；与快照键不符即
    /// 弃用（换服不串读）
    private var jobsConfigKey: String?
    /// 快照里的 job 拉取时刻；isEnabled 只认「成功
    /// 拉到／落盘种到」的 job，失败沿用上次值、不
    /// 回落默认 false
    private(set) var jobsSnapshotAt: Date?
    /// 快照文件（可注入，钉测以临时文件隔离）
    var snapshotFileURL: URL =
        ProactiveAutomationStore.defaultSnapshotFileURL

    nonisolated static var defaultSnapshotFileURL: URL {
        ContentSnapshotFile.fileURL(
            "ProactiveJobsSnapshot-v1.json"
        )
    }

    /// 播种：refresh 入口（未连接守卫之前）调用，
    /// 使弱网／未连时 isEnabled 也沿用上次落盘值；
    /// 换键先清外来货、键不符弃用、解码失败按无快
    /// 照处理
    func seedJobsIfNeeded(configKey: String?) {
        guard let configKey,
              jobsConfigKey != configKey
        else { return }
        jobsConfigKey = configKey
        feedJob = nil
        ideasJob = nil
        optimisticEnabled = [:]
        jobsSnapshotAt = nil
        guard let payload = ContentSnapshotFile.load(
            ProactiveJobsCachePayload.self,
            from: snapshotFileURL
        ), payload.configKey == configKey else { return }
        feedJob = payload.feedJob?.job
        ideasJob = payload.ideasJob?.job
        optimisticEnabled = Dictionary(
            uniqueKeysWithValues: payload.optimisticEnabled
                .compactMap { key, value in
                    ProactiveFeatureKind(
                        rawValue: key
                    ).map { ($0, value) }
                }
        )
        jobsSnapshotAt = payload.savedAt
    }

    /// 整份覆写 job 快照（savedAt＝job 拉取时刻）；
    /// 无归属键不动磁盘
    func persistJobsSnapshot(configKey: String?) {
        guard let configKey else { return }
        jobsConfigKey = configKey
        let payload = ProactiveJobsCachePayload(
            configKey: configKey,
            savedAt: jobsSnapshotAt ?? Date(),
            feedJob: feedJob.map(CronJobCacheDTO.init),
            ideasJob: ideasJob.map(CronJobCacheDTO.init),
            optimisticEnabled: Dictionary(
                uniqueKeysWithValues: optimisticEnabled.map {
                    ($0.key.rawValue, $0.value)
                }
            )
        )
        ContentSnapshotFile.save(
            payload, to: snapshotFileURL
        )
    }

    /// 兼容旧调用方
    var isMutating: Bool { !togglingKinds.isEmpty }
    var feedEnabled: Bool { isEnabled(.feed) }
    var ideasEnabled: Bool { isEnabled(.ideas) }

    func isToggling(_ kind: ProactiveFeatureKind) -> Bool {
        togglingKinds.contains(kind)
    }

    func isGenerating(_ kind: ProactiveFeatureKind) -> Bool {
        guard generatingKinds.contains(kind) else { return false }
        // 超过 4 分钟自动收敛，避免网络中断导致永久停留在「生成中」
        if let started = generationStartedAt[kind],
           Date().timeIntervalSince(started) > 240 {
            generatingKinds.remove(kind)
            generationStartedAt.removeValue(forKey: kind)
            return false
        }
        return true
    }

    func markGenerationCompleted(for kind: ProactiveFeatureKind) {
        generatingKinds.remove(kind)
        generationStartedAt.removeValue(forKey: kind)
    }

    func job(for kind: ProactiveFeatureKind) -> CronJob? {
        switch kind {
        case .feed: return feedJob
        case .ideas: return ideasJob
        }
    }

    private func setJob(_ job: CronJob?, for kind: ProactiveFeatureKind) {
        switch kind {
        case .feed: feedJob = job
        case .ideas: ideasJob = job
        }
    }

    func isEnabled(_ kind: ProactiveFeatureKind) -> Bool {
        if let override = optimisticEnabled[kind] {
            return override
        }
        return job(for: kind)?.enabled == true
    }

    func scheduledTime(for kind: ProactiveFeatureKind) -> Date {
        if let schedule = job(for: kind).flatMap(Self.cronExpression(from:)),
           let parsed = Self.parseDailyCronTime(schedule) {
            return parsed
        }
        return Self.date(hour: kind.defaultHour, minute: kind.defaultMinute)
    }

    func scheduleSummary(for kind: ProactiveFeatureKind) -> String {
        if let job = job(for: kind) {
            if !isEnabled(kind) {
                return L10n.string("已暂停")
            }
            if let display = job.scheduleDisplay, !display.isEmpty {
                return display
            }
            if let schedule = Self.cronExpression(from: job),
               let date = Self.parseDailyCronTime(schedule) {
                let f = DateFormatter()
                f.dateFormat = "HH:mm"
                return L10n.format("每天 %@", f.string(from: date))
            }
            return job.scheduleText
        }
        return isEnabled(kind) ? kind.defaultTimeText : L10n.string("未开启")
    }

    /// 轻量刷新：动态页/点子页进入时按 30 秒 TTL 刷新开关真值，避免重复打请求
    func refreshIfNeeded(appState: AppState) async {
        if let last = lastRefreshedAt, Date().timeIntervalSince(last) < 30 {
            return
        }
        await refresh(appState: appState)
    }

    func refresh(appState: AppState) async {
        // 路径乙：先播种落盘 job——未连接／演示守卫
        // 之前执行，isEnabled 在弱网冷启也沿用上次
        // 成功值，不许回落默认 false 冒充「未开启」
        seedJobsIfNeeded(
            configKey: appState.config?.baseString
        )
        guard appState.phase == .connected else { return }
        if appState.isDemo { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let jobs = try await appState.performAdmin { client, config in
                try await client.cronJobs(config: config)
            }
            let matchedFeed = ProactiveFeatureKind.feed.scheduledJob(in: jobs)
            let matchedIdeas = ProactiveFeatureKind.ideas.scheduledJob(in: jobs)
            feedJob = matchedFeed
            ideasJob = matchedIdeas
            // 仅当未在短操作中时，用服务端真实值对齐乐观覆盖
            if !togglingKinds.contains(.feed) {
                optimisticEnabled.removeValue(forKey: .feed)
            }
            if !togglingKinds.contains(.ideas) {
                optimisticEnabled.removeValue(forKey: .ideas)
            }
            lastRefreshedAt = Date()
            errorText = nil
            // 只有成功拉取才许更新落盘状态（含 job
            // 为 nil 的真未开启结论）；失败分支不动
            // job 与快照
            jobsSnapshotAt = Date()
            persistJobsSnapshot(
                configKey: appState.config?.baseString
            )
        } catch {
            errorText = (error as? HermesError)?.userMessage ?? L10n.string("读取定时任务状态失败，请稍后重试。")
        }
    }

    /// 知情同意后一键开启：
    /// 1) 创建/恢复官方定时任务成功后**立即**点亮本地开关（不等待后台生成）；
    /// 2) 若勾选立即生成，则在独立后台任务中触发并点亮全局「生成中」状态，绝不阻塞开关。
    @discardableResult
    func enable(kind: ProactiveFeatureKind, appState: AppState, triggerImmediately: Bool = false) async -> Bool {
        guard !togglingKinds.contains(kind) else { return false }
        togglingKinds.insert(kind)
        errorText = nil
        notice = nil
        defer { togglingKinds.remove(kind) }

        do {
            let targetJobID: String
            if let existing = job(for: kind) {
                try await appState.performAdmin { client, config in
                    try await client.resumeCronJob(config: config, id: existing.id)
                }
                targetJobID = existing.id
                // 立即乐观置为开启，关掉弹层后开关立刻显示「已开启」
                optimisticEnabled[kind] = true
            } else {
                // 1. 安装官方格式技能（若已存在则忽略）
                _ = try? await appState.performAdmin { client, config in
                    try await client.createSkill(
                        config: config,
                        name: kind.skillName,
                        content: kind.skillMarkdown,
                        category: "oneday"
                    )
                }

                // 2. 初始化工作区文件（不覆盖已有内容）
                await ensureWorkspaceTemplates(for: kind, appState: appState)

                // 3. 创建官方定时任务并立即写入本地状态
                let created = try await appState.performAdmin { client, config in
                    try await client.createCronJob(
                        config: config,
                        name: kind.jobName,
                        prompt: kind.cronPrompt,
                        schedule: kind.defaultSchedule,
                        deliver: "local"
                    )
                }
                setJob(created, for: kind)
                optimisticEnabled[kind] = true
                targetJobID = created.id
            }

            notice = triggerImmediately
                ? L10n.format("「%@」已开启，正在请求生成第一轮内容。", kind.title)
                : L10n.format("「%@」已开启（%@）。", kind.title, scheduleSummary(for: kind))
            // 开启结论落盘（路径乙）：冷启弱网时开关
            // 沿用此值，不回落默认 false
            jobsSnapshotAt = Date()
            persistJobsSnapshot(
                configKey: appState.config?.baseString
            )
            Haptics.success()

            // 与后台生成彻底解耦：立即并行回读真实任务列表
            Task { await self.refresh(appState: appState) }

            // 若勾选立即生成，在独立后台任务中运行，不影响任何开关或页面操作
            if triggerImmediately {
                launchBackgroundGeneration(kind: kind, jobID: targetJobID, appState: appState)
            }
            return true
        } catch {
            errorText = (error as? HermesError)?.userMessage ?? L10n.format("开启「%@」失败，请检查 Hermes 服务连接。", kind.title)
            Haptics.error()
            return false
        }
    }

    /// 关闭开关：仅暂停官方定时任务，绝不删除历史动态或点子文件。
    func disable(kind: ProactiveFeatureKind, appState: AppState) async {
        guard !togglingKinds.contains(kind) else { return }
        if job(for: kind) == nil {
            await refresh(appState: appState)
        }
        guard let existing = job(for: kind) else {
            optimisticEnabled[kind] = false
            // 无 job 的关闭结论同样落盘（路径乙）
            persistJobsSnapshot(
                configKey: appState.config?.baseString
            )
            return
        }
        togglingKinds.insert(kind)
        errorText = nil
        notice = nil
        optimisticEnabled[kind] = false
        defer { togglingKinds.remove(kind) }
        do {
            try await appState.performAdmin { client, config in
                try await client.pauseCronJob(config: config, id: existing.id)
            }
            notice = L10n.format("已暂停「%@」，历史记录均已保留。", kind.title)
            // 暂停结论落盘（路径乙）
            jobsSnapshotAt = Date()
            persistJobsSnapshot(
                configKey: appState.config?.baseString
            )
            Haptics.success()
            Task { await self.refresh(appState: appState) }
        } catch {
            optimisticEnabled[kind] = true
            // 回滚后的开启态同样落盘，不许冷启读到
            // 假暂停
            persistJobsSnapshot(
                configKey: appState.config?.baseString
            )
            errorText = (error as? HermesError)?.userMessage ?? L10n.string("暂停失败，请稍后重试。")
            Haptics.error()
        }
    }

    /// 修改每日定时时间（仅更新小时与分钟，用户无需碰 cron 语法）
    func updateTime(kind: ProactiveFeatureKind, to date: Date, appState: AppState) async {
        guard !togglingKinds.contains(kind), let existing = job(for: kind) else { return }
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        let hour = comps.hour ?? kind.defaultHour
        let minute = comps.minute ?? kind.defaultMinute
        let expr = "\(minute) \(hour) * * *"
        togglingKinds.insert(kind)
        errorText = nil
        defer { togglingKinds.remove(kind) }
        do {
            try await appState.performAdmin { client, config in
                try await client.updateCronJob(
                    config: config,
                    id: existing.id,
                    updates: ["schedule": .string(expr)]
                )
            }
            notice = L10n.format("「%@」已调整为每天 %02d:%02d。", kind.title, hour, minute)
            Haptics.success()
            Task { await self.refresh(appState: appState) }
        } catch {
            errorText = (error as? HermesError)?.userMessage ?? L10n.string("更新时间失败，请稍后重试。")
            Haptics.error()
        }
    }

    /// 显式「立即生成」：纯后台异步触发，绝不阻塞开关与页面操作
    func triggerNow(kind: ProactiveFeatureKind, appState: AppState) async {
        guard !isGenerating(kind) else { return }
        if job(for: kind) == nil {
            await refresh(appState: appState)
        }
        guard let existing = job(for: kind) else {
            errorText = L10n.format("请先开启「%@」后再手动生成。", kind.title)
            return
        }
        errorText = nil
        notice = L10n.format("正在请求生成「%@」…", kind.title)
        launchBackgroundGeneration(kind: kind, jobID: existing.id, appState: appState)
    }

    private func launchBackgroundGeneration(
        kind: ProactiveFeatureKind,
        jobID: String,
        appState: AppState
    ) {
        generatingKinds.insert(kind)
        generationStartedAt[kind] = Date()
        Task {
            do {
                try await appState.performAdmin { client, config in
                    try await client.triggerCronJob(config: config, id: jobID)
                }
                notice = L10n.format("「%@」已收到服务端回执，可刷新查看内容。", kind.title)
            } catch {
                notice = nil
                errorText = (error as? HermesError)?.userMessage ?? L10n.string("生成请求未得到确认，请查看运行记录。")
            }
            self.generatingKinds.remove(kind)
            self.generationStartedAt.removeValue(forKey: kind)
            await self.refresh(appState: appState)
        }
    }

    private func ensureWorkspaceTemplates(for kind: ProactiveFeatureKind, appState: AppState) async {
        let templates: [(path: String, content: String)]
        switch kind {
        case .feed:
            templates = [
                (
                    "PROACTIVE_PREFERENCES.md",
                    "# 我的关注偏好\n\n- 关注领域：AI 产品、科技趋势、个人效率\n- 风格要求：简洁直接、附真实来源链接、过滤水文与营销号\n"
                ),
            ]
        case .ideas:
            templates = [
                (
                    "ideas/INBOX.md",
                    "# 灵感收集箱（ideas/INBOX.md）\n\n## 待评估灵感\n- （暂无）\n\n## 已转为调研或目标\n- （暂无）\n\n## 已归档 / 暂不推进\n- （暂无）\n"
                ),
            ]
        }
        for item in templates {
            let absolutePath = (try? await appState.performAdmin { client, config in
                let root = try await HermesWorkspaceRoot.resolve(using: client, config: config)
                let clean = item.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                return root.isEmpty ? clean : "\(root)/\(clean)"
            }) ?? item.path
            let exists = (try? await appState.performAdmin { client, config in
                try await client.fileData(config: config, path: absolutePath)
            }) != nil
            if !exists {
                let dataURL = "data:text/markdown;base64," + Data(item.content.utf8).base64EncodedString()
                _ = try? await appState.performAdmin { client, config in
                    try await client.uploadFile(
                        config: config,
                        path: absolutePath,
                        dataURL: dataURL,
                        overwrite: false
                    )
                }
            }
        }
    }

    private static func parseDailyCronTime(_ expr: String) -> Date? {
        let parts = expr.split(whereSeparator: { $0.isWhitespace })
        guard parts.count >= 2,
              let minute = Int(parts[0]),
              let hour = Int(parts[1]),
              (0...59).contains(minute),
              (0...23).contains(hour) else {
            return nil
        }
        return date(hour: hour, minute: minute)
    }

    private static func cronExpression(from job: CronJob) -> String? {
        switch job.scheduleRaw {
        case .string(let value):
            return value
        case .object(let object):
            for key in ["expression", "expr", "cron"] {
                if let value = object[key]?.stringValue, !value.isEmpty {
                    return value
                }
            }
            return nil
        default:
            return nil
        }
    }

    private static func date(hour: Int, minute: Int) -> Date {
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = hour
        comps.minute = minute
        return Calendar.current.date(from: comps) ?? Date()
    }
}


@MainActor @Observable
final class ContentRefreshFeedback {
    enum Phase: Equatable {
        case requesting, reading, finished(Int), failed(String)
    }
    private(set) var phase: Phase?
    private(set) var token = UUID()
    /// 本轮进行态起始时刻（begin/转 reading 时记）：
    /// begin 自愈判陈旧用，见 staleInProgressLimit
    private var phaseStartedAt: Date?

    /// 进行态陈旧上限：生成等待上限 30 秒＋重拉读数
    /// 余量（waitUntilSettled 硬上限 32 秒同族）。超
    /// 此仍停在 requesting/reading＝本轮所有者已早
    /// 退/身亡（切账号 guard return 曾把相位永久卡
    /// 死、begin 恒 nil 再也刷不动——状态残留实锤
    /// 三），begin 见陈旧进行态直接接管自愈，不等
    /// 90 秒视图兜底（视图不在场时兜底根本不跑）
    static let staleInProgressLimit: TimeInterval = 40

    func begin(now: Date = Date()) -> UUID? {
        if phase == .requesting || phase == .reading {
            let started = phaseStartedAt ?? .distantPast
            guard now.timeIntervalSince(started)
                >= Self.staleInProgressLimit
            else { return nil }
            // 陈旧进行态：旧轮 token 作废（其迟到
            // update 被 token 围栏挡下），新轮接管
        }
        token = UUID()
        phase = .requesting
        phaseStartedAt = now
        return token
    }

    func update(_ value: Phase, token: UUID, now: Date = Date()) {
        guard self.token == token else { return }
        phase = value
        // 转 reading 重新起算陈旧钟（生成段与读取段
        // 各自有界）；落定清钟
        phaseStartedAt = value == .reading ? now : nil
    }

    /// 本轮所有者早退复位（切账号/换配置 guard）：
    /// 相位立即回 nil、token 作废，下一记 begin 不
    /// 被上一轮残留卡死。只认本轮 token，不许误清
    /// 已被新轮接管的相位
    func abandon(token: UUID) {
        guard self.token == token,
              phase == .requesting || phase == .reading
        else { return }
        self.token = UUID()
        phase = nil
        phaseStartedAt = nil
    }

    func failIfHung(token: UUID) {
        guard self.token == token, phase == .requesting || phase == .reading else { return }
        // 这次请求失去前台进度所有权。底层网络任务即使
        // 稍后返回，也不能把失败提示覆写成永久转圈。
        self.token = UUID()
        phase = .failed(L10n.string("更新等待时间较长，当前进度无法确认。可以重试。"))
        phaseStartedAt = nil
    }

    func clear() {
        token = UUID()
        phase = nil
        phaseStartedAt = nil
    }

    /// 下拉刷新服务端生成等待上限：工作区路径触发定时任务同步回执、超时 600 秒，
    /// 原生路径默认 60 秒；前台手势不等那么久，超时即按失败收口（服务端任务继续
    /// 跑，文件落盘后下次下拉即读到新内容）。视图侧 90 秒兜底是第二道网。
    nonisolated static let generationTimeout: Duration = .seconds(30)

    /// 生成超时哨兵：只用于把“等太久”与服务端报错区分开。
    enum GenerationTimeoutError: Error { case timedOut }

    /// 在上限内跑一次服务端生成；超时取消底层请求并抛 GenerationTimeoutError。
    /// 两个子任务都不把取消当错误往外抛，组退出时不改写胜负。
    nonisolated static func awaitGeneration(
        _ work: @escaping @Sendable () async throws -> Void
    ) async throws {
        let finished = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    try await work()
                    return true
                } catch is CancellationError {
                    return false
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(for: generationTimeout)
                    return false
                } catch {
                    return true
                }
            }
            let first = try await group.next() ?? true
            group.cancelAll()
            return first
        }
        if !finished { throw GenerationTimeoutError.timedOut }
    }

    /// 等本轮刷新落到 finished/failed 再返回，供胶囊
    /// 水滴 onRefresh 等真实完成（指示随本轮落点消失）。
    /// 生成上限 30 秒＋重拉读数，硬上限 32 秒必返回——
    /// 账号切换等早退路径（相位停在 requesting 不再更
    /// 新）也不许指示常转；90 秒视图兜底是第二道网。
    func waitUntilSettled() async {
        let deadline = Date().addingTimeInterval(32)
        while phase == .requesting || phase == .reading {
            if Date() >= deadline { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
}

struct ContentRefreshNotice: View {
    let feedback: ContentRefreshFeedback
    var onRetry: () -> Void = {}
    /// 水滴指示期间压住进行中行：下拉刷新由胶囊水滴自带
    /// 「正在刷新…」指示，toast 的「正在请求更新…／正在读取
    /// 最新内容…」再同时出现即两套提示重叠。只压进行中行；
    /// 落定行（已更新／失败）仍由 toast 报。
    var suppressInProgress: Bool = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    @ViewBuilder var body: some View {
        if let phase = feedback.phase,
           !(suppressInProgress && (phase == .requesting || phase == .reading)) {
            // 2026-12-07 改版：整宽横幅改顶部浮层 toast。锚点
            // 零高不占版面、内容不被推挤；胶囊带阴影浮在内容
            // 之上。落定（完成／失败）都自动消失（约 4 秒，
            // VoiceOver 例外与旧口径同），不再留手动 ✕ 与
            // 常驻失败行。
            Color.clear
                .frame(height: 0)
                .overlay(alignment: .top) {
                    toastCapsule(phase)
                        .padding(.top, 8)
                }
                .task(id: phase) {
                    let token = feedback.token
                    switch phase {
                    case .requesting, .reading:
                        try? await Task.sleep(for: .seconds(90))
                        if !Task.isCancelled { feedback.failIfHung(token: token) }
                    case .finished, .failed:
                        guard !voiceOver else { return }
                        try? await Task.sleep(for: .seconds(4))
                        if !Task.isCancelled && feedback.token == token { feedback.clear() }
                    }
                }
        }
    }

    private func toastCapsule(_ phase: ContentRefreshFeedback.Phase) -> some View {
        HStack(spacing: 8) {
            switch phase {
            case .requesting, .reading:
                ProgressView().controlSize(.small)
                Text(phase == .reading ? L10n.string("正在读取最新内容…") : L10n.string("正在请求更新…"))
            case .finished(let count):
                Image(systemName: "checkmark.circle")
                Text(count > 0 ? L10n.format("已更新，新增 %@ 条", String(count)) : L10n.string("已检查，暂无新增内容"))
            case .failed(let message):
                Image(systemName: "exclamationmark.circle")
                Text(message)
                Button(L10n.string("重试"), action: onRetry)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .font(.subheadline)
        .foregroundStyle(DesignTokens.primaryText)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(DesignTokens.cardSurface, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
