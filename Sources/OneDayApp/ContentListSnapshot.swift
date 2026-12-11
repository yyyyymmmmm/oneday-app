import Foundation
import OneDayCore

/// 三内容面（动态／点子／目标）落盘快照层（缓存优先
/// 修复，2026-12-02）：桥模型只有 Decodable、没有
/// Encodable，本层照 LibraryListStore 先例在 App 层
/// 做 DTO 镜像——逐字段对映桥模型、经其公开构造器
/// 还原，不动 Core 的可编码性。
///
/// 落盘口径（三面一致，照 §369 资源库快照定版）：
/// - 载体：Caches/Servers/<服务器哈希>/ContentLists/
///   下每面一份 JSON——可重建缓存，系统清了只是退
///   回冷拉、不伤真值；
/// - 键：载荷内嵌连接配置键（ServerConfig.base-
///   String）；当前键与快照键不符即弃用——快照不得
///   跨服务器串用；
/// - 容量：只保留最近一次全量，成功拉取整份覆写，
///   不做版本堆积；
/// - 落盘失败（编码／写盘）一律静默：退化为纯内存
///   呈现，不崩、不弹窗。

// MARK: - 文件底座

enum ContentSnapshotFile {
    /// 读一份快照载荷；文件缺失／损坏／解码失败一律
    /// 按无快照处理（nil），不崩、不冒充
    static func load<Payload: Decodable>(
        _ type: Payload.Type, from url: URL
    ) -> Payload? {
        guard let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// 整份覆写（原子写）；失败静默
    static func save<Payload: Encodable>(
        _ payload: Payload, to url: URL
    ) {
        guard let data = try? JSONEncoder().encode(payload)
        else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func remove(from url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// 三面共用的落盘目录（服务器隔离子目录，与资
    /// 源库快照同底座）
    static func directory() -> URL {
        let dir = ServerStorageScope.shared.cachesDirectory(
            subdirectory: "ContentLists"
        )
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        return dir
    }

    static func fileURL(_ name: String) -> URL {
        directory().appendingPathComponent(name)
    }
}

// MARK: - 新鲜度提示文案

/// 缓存优先的新鲜度一行（列表顶安静小字）：内容未
/// 与服务端对齐（落盘种子尚未刷新成功／最近一轮刷
/// 新失败）时呈现；时刻只到分（HH:mm），与审计口
/// 径一致
enum ContentFreshnessText {
    static func line(
        updatedAt: Date, refreshFailed: Bool
    ) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let time = f.string(from: updatedAt)
        if refreshFailed {
            return L10n.format(
                "上次更新 %@ · 网络异常，显示上次内容", time
            )
        }
        return L10n.format("上次更新 %@", time)
    }
}

// MARK: - 生成账面 DTO（三面共用：动态账面与点子账面同形）

struct GenerationInfoCacheDTO: Codable, Equatable {
    var lastRunAt: Double?
    var nextRunAt: Double?
    var running: Bool
    var history: [GenerationRunCacheDTO]

    struct GenerationRunCacheDTO: Codable, Equatable {
        var at: Double
        var trigger: String
        var status: String
        var produced: Int
        var dropped: Int

        init(_ run: BridgeGenerationRun) {
            at = run.at
            trigger = run.trigger
            status = run.status
            produced = run.produced
            dropped = run.dropped
        }

        var run: BridgeGenerationRun {
            BridgeGenerationRun(
                at: at, trigger: trigger, status: status,
                produced: produced, dropped: dropped
            )
        }
    }

    init(_ info: BridgeGenerationInfo) {
        lastRunAt = info.lastRunAt
        nextRunAt = info.nextRunAt
        running = info.running
        history = info.history.map(GenerationRunCacheDTO.init)
    }

    var info: BridgeGenerationInfo {
        BridgeGenerationInfo(
            lastRunAt: lastRunAt, nextRunAt: nextRunAt,
            running: running, history: history.map(\.run)
        )
    }
}

// MARK: - 动态快照

struct FeedListCachePayload: Codable, Equatable {
    var configKey: String
    /// 内容的服务端拉取时刻（＝新鲜度提示的「上次
    /// 更新」）；本地乐观变更回写快照时不推进本值，
    /// 不拿本地动作冒充服务端新鲜度
    var savedAt: Date
    var posts: [FeedPostCacheDTO]
    var generation: FeedGenerationCacheDTO?
}

struct FeedGenerationCacheDTO: Codable, Equatable {
    var assembly: FeedAssemblyCacheDTO?
    var morning: GenerationInfoCacheDTO?
    var research: GenerationInfoCacheDTO?
    var unread: Int

    init(_ generation: BridgeFeedGeneration) {
        assembly = generation.assembly.map(
            FeedAssemblyCacheDTO.init
        )
        morning = generation.morning.map(
            GenerationInfoCacheDTO.init
        )
        research = generation.research.map(
            GenerationInfoCacheDTO.init
        )
        unread = generation.unread
    }

    var generation: BridgeFeedGeneration {
        BridgeFeedGeneration(
            assembly: assembly?.assembly,
            morning: morning?.info,
            research: research?.info,
            unread: unread
        )
    }
}

struct FeedAssemblyCacheDTO: Codable, Equatable {
    var date: String?
    var digestPostId: String?
    var eventsToday: Int
    var lastAssemblyAt: Double?
    var kanbanNote: String?
    var approvalTotal: Int?
    var approvalsNote: String?

    init(_ assembly: BridgeFeedAssembly) {
        date = assembly.date
        digestPostId = assembly.digestPostId
        eventsToday = assembly.eventsToday
        lastAssemblyAt = assembly.lastAssemblyAt
        kanbanNote = assembly.kanbanNote
        approvalTotal = assembly.approvalTotal
        approvalsNote = assembly.approvalsNote
    }

    var assembly: BridgeFeedAssembly {
        BridgeFeedAssembly(
            date: date, digestPostId: digestPostId,
            eventsToday: eventsToday,
            lastAssemblyAt: lastAssemblyAt,
            kanbanNote: kanbanNote,
            approvalTotal: approvalTotal,
            approvalsNote: approvalsNote
        )
    }
}

struct FeedPostCacheDTO: Codable, Equatable {
    var id: String
    var kind: String
    var title: String
    var summary: String?
    var body: String
    var refs: [RefDTO]
    var links: [LinkDTO]
    var why: String?
    var images: [ImageDTO]
    var sourceCard: SourceCardDTO?
    var direction: String?
    var category: String?
    var usefulness: Double?
    var emoji: String?
    var eventKind: String?
    var createdAt: Double
    var expiresAt: Double?
    var readAt: Double?
    var likedAt: Double?

    struct RefDTO: Codable, Equatable {
        var type: String
        var id: String
        var goalId: String?

        init(_ ref: BridgeFeedRef) {
            type = ref.type
            id = ref.id
            goalId = ref.goalId
        }

        var ref: BridgeFeedRef {
            BridgeFeedRef(type: type, id: id, goalId: goalId)
        }
    }

    struct LinkDTO: Codable, Equatable {
        var title: String
        var url: String

        init(_ link: BridgeFeedLink) {
            title = link.title
            url = link.url
        }

        var link: BridgeFeedLink {
            BridgeFeedLink(title: title, url: url)
        }
    }

    struct ImageDTO: Codable, Equatable {
        var url: String
        var sourceUrl: String

        init(_ image: BridgeFeedImage) {
            url = image.url
            sourceUrl = image.sourceUrl
        }

        var image: BridgeFeedImage {
            BridgeFeedImage(url: url, sourceUrl: sourceUrl)
        }
    }

    struct FactDTO: Codable, Equatable {
        var label: String
        var value: String

        init(_ fact: BridgeFeedCardFact) {
            label = fact.label
            value = fact.value
        }

        var fact: BridgeFeedCardFact {
            BridgeFeedCardFact(label: label, value: value)
        }
    }

    struct SourceCardDTO: Codable, Equatable {
        var kind: String
        var name: String
        var description: String
        var url: String
        var imageUrl: String?
        var facts: [FactDTO]

        init(_ card: BridgeFeedSourceCard) {
            kind = card.kind
            name = card.name
            description = card.description
            url = card.url
            imageUrl = card.imageUrl
            facts = card.facts.map(FactDTO.init)
        }

        var card: BridgeFeedSourceCard {
            BridgeFeedSourceCard(
                kind: kind, name: name,
                description: description, url: url,
                imageUrl: imageUrl, facts: facts.map(\.fact)
            )
        }
    }

    init(_ post: BridgeFeedPost) {
        id = post.id
        kind = post.kind.rawValue
        title = post.title
        summary = post.summary
        body = post.body
        refs = post.refs.map(RefDTO.init)
        links = post.links.map(LinkDTO.init)
        why = post.why
        images = post.images.map(ImageDTO.init)
        sourceCard = post.sourceCard.map(SourceCardDTO.init)
        direction = post.direction
        category = post.category
        usefulness = post.usefulness
        emoji = post.emoji
        eventKind = post.eventKind
        createdAt = post.createdAt
        expiresAt = post.expiresAt
        readAt = post.readAt
        likedAt = post.likedAt
    }

    var post: BridgeFeedPost {
        BridgeFeedPost(
            id: id, kind: FeedPostKind.from(kind),
            title: title, body: body,
            refs: refs.map(\.ref), links: links.map(\.link),
            why: why, images: images.map(\.image),
            sourceCard: sourceCard?.card,
            direction: direction,
            createdAt: createdAt, expiresAt: expiresAt,
            readAt: readAt, emoji: emoji, likedAt: likedAt,
            category: category, usefulness: usefulness,
            eventKind: eventKind, summary: summary
        )
    }
}

// MARK: - 点子快照

struct IdeaListCachePayload: Codable, Equatable {
    var configKey: String
    var savedAt: Date
    var ideas: [IdeaCacheDTO]
    /// 点子面的附带目标列表（关联名解析／新建 picker
    /// 的数据源，与点子本体同批落盘）
    var goals: [GoalCacheDTO]
    var generationInfo: GenerationInfoCacheDTO?
}

struct IdeaCacheDTO: Codable, Equatable {
    var id: String
    var title: String
    var detail: String
    var emoji: String?
    var category: String?
    var domain: String?
    var categoryLabel: String?
    var kind: String
    var deliverables: [DeliverableDTO]
    var goalId: String?
    var createdAt: Double
    var source: String
    var evidence: String
    var evidenceRef: String?
    var anchorId: String?
    var dismissReason: String?
    var status: String
    var taskId: String?
    var expiresAt: Double?

    struct DeliverableDTO: Codable, Equatable {
        var name: String
        var summary: String

        init(_ deliverable: BridgeIdeaDeliverable) {
            name = deliverable.name
            summary = deliverable.summary
        }

        var deliverable: BridgeIdeaDeliverable {
            BridgeIdeaDeliverable(name: name, summary: summary)
        }
    }

    init(_ idea: BridgeIdea) {
        id = idea.id
        title = idea.title
        detail = idea.detail
        emoji = idea.emoji
        category = idea.category
        domain = idea.domain
        categoryLabel = idea.categoryLabel
        kind = idea.kind.rawValue
        deliverables = idea.deliverables.map(
            DeliverableDTO.init
        )
        goalId = idea.goalId
        createdAt = idea.createdAt
        source = idea.source.rawValue
        evidence = idea.evidence
        evidenceRef = idea.evidenceRef
        anchorId = idea.anchorId
        dismissReason = idea.dismissReason
        status = idea.status.rawValue
        taskId = idea.taskId
        expiresAt = idea.expiresAt
    }

    var idea: BridgeIdea {
        BridgeIdea(
            id: id, title: title, detail: detail,
            goalId: goalId, createdAt: createdAt,
            source: IdeaSource.from(source),
            evidence: evidence, evidenceRef: evidenceRef,
            anchorId: anchorId, dismissReason: dismissReason,
            status: IdeaStatus.from(status),
            taskId: taskId, expiresAt: expiresAt,
            emoji: emoji, category: category,
            deliverables: deliverables.map(\.deliverable),
            domain: domain, categoryLabel: categoryLabel,
            kind: IdeaKind.from(kind)
        )
    }
}

// MARK: - 目标快照

struct GoalListCachePayload: Codable, Equatable {
    var configKey: String
    var savedAt: Date
    var goals: [GoalCacheDTO]
    /// 数据源模式（"kanban:<board>"／"markdown"）：
    /// 种子只认与当前协商口径相符的模式——看板模式
    /// 须连 board 一并对上才许上屏（见 GoalsStore
    /// 播种口）
    var dataSourceMode: String
    var activeBoardSlug: String
    var availableBoards: [String]
}

struct GoalCacheDTO: Codable, Equatable {
    var id: String
    var title: String
    var note: String
    var entriesFingerprint: String?
    var createdAt: Double
    var updatedAt: Double
    var status: GoalStatus
    var completedAt: Double?
    var parentId: String?
    var source: GoalSource
    var category: GoalCategory?
    var latestEntry: GoalEntryCacheDTO?
    var activity: GoalActivityCacheDTO?

    init(_ goal: BridgeGoal) {
        id = goal.id
        title = goal.title
        note = goal.note
        entriesFingerprint = goal.entriesFingerprint
        createdAt = goal.createdAt
        updatedAt = goal.updatedAt
        status = goal.status
        completedAt = goal.completedAt
        parentId = goal.parentId
        source = goal.source
        category = goal.category
        latestEntry = goal.latestEntry.map(
            GoalEntryCacheDTO.init
        )
        activity = goal.activity.map(GoalActivityCacheDTO.init)
    }

    var goal: BridgeGoal {
        BridgeGoal(
            id: id, title: title, note: note,
            entriesFingerprint: entriesFingerprint,
            createdAt: createdAt, updatedAt: updatedAt,
            status: status, completedAt: completedAt,
            parentId: parentId, source: source,
            category: category,
            latestEntry: latestEntry?.entry,
            activity: activity?.activity
        )
    }
}

struct GoalEntryCacheDTO: Codable, Equatable {
    var id: String
    var goalId: String
    var body: String
    var source: GoalEntrySource
    var title: String?
    var origin: String?
    var createdAt: Double

    init(_ entry: BridgeGoalEntry) {
        id = entry.id
        goalId = entry.goalId
        body = entry.body
        source = entry.source
        title = entry.title
        origin = entry.origin
        createdAt = entry.createdAt
    }

    var entry: BridgeGoalEntry {
        BridgeGoalEntry(
            id: id, goalId: goalId, body: body,
            source: source, createdAt: createdAt,
            title: title, origin: origin
        )
    }
}

struct GoalActivityCacheDTO: Codable, Equatable {
    var state: String
    var label: String
    var since: Double?
    var focusTask: FocusTaskDTO?
    var runningCount: Int
    var blockedCount: Int
    var failedCount: Int
    var waitingCount: Int
    var doneCount: Int
    var cancelledCount: Int
    var linkedCount: Int
    var missingCount: Int
    var latestProgress: LatestProgressDTO?
    var lastActivityAt: Double
    var polledAt: Double
    var note: String?

    struct FocusTaskDTO: Codable, Equatable {
        var id: String
        var title: String
        var status: String

        init(_ task: BridgeGoalActivity.FocusTask) {
            id = task.id
            title = task.title
            status = task.status
        }

        var task: BridgeGoalActivity.FocusTask {
            BridgeGoalActivity.FocusTask(
                id: id, title: title, status: status
            )
        }
    }

    struct LatestProgressDTO: Codable, Equatable {
        var text: String
        var at: Double

        init(_ progress: BridgeGoalActivity.LatestProgress) {
            text = progress.text
            at = progress.at
        }

        var progress: BridgeGoalActivity.LatestProgress {
            BridgeGoalActivity.LatestProgress(text: text, at: at)
        }
    }

    init(_ activity: BridgeGoalActivity) {
        state = activity.state.rawValue
        label = activity.label
        since = activity.since
        focusTask = activity.focusTask.map(FocusTaskDTO.init)
        runningCount = activity.runningCount
        blockedCount = activity.blockedCount
        failedCount = activity.failedCount
        waitingCount = activity.waitingCount
        doneCount = activity.doneCount
        cancelledCount = activity.cancelledCount
        linkedCount = activity.linkedCount
        missingCount = activity.missingCount
        latestProgress = activity.latestProgress.map(
            LatestProgressDTO.init
        )
        lastActivityAt = activity.lastActivityAt
        polledAt = activity.polledAt
        note = activity.note
    }

    var activity: BridgeGoalActivity {
        BridgeGoalActivity(
            state: GoalActivityState.from(state),
            label: label, since: since,
            focusTask: focusTask?.task,
            runningCount: runningCount,
            blockedCount: blockedCount,
            failedCount: failedCount,
            waitingCount: waitingCount,
            doneCount: doneCount,
            cancelledCount: cancelledCount,
            linkedCount: linkedCount,
            missingCount: missingCount,
            latestProgress: latestProgress?.progress,
            lastActivityAt: lastActivityAt,
            polledAt: polledAt, note: note
        )
    }
}
