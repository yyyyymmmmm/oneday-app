import Foundation

// MARK: - OneDay 插件动态帖

/// 帖子类别：digest＝段一确定性汇编（当日真实事件），
/// morning＝段二旧晨报（0.38.0 前，只读呈现），
/// research＝段二调研帖（0.38.0 起，简报驱动的外网
/// 调研五步链产出）。未知值按 unknown 收，呈现走
/// 通用形态、不猜。
public enum FeedPostKind: String, Sendable {
    case digest
    case morning
    case research
    /// 本地事件帖（§459 复活）：用户 OneDay 记录里的
    /// 实事（新点子/目标简报/监测变化/任务动态）成帖，
    /// 与研究帖同流混排；refs 指向事件源头实体
    case event
    /// FA-2 首次种子帖（App 内置、不进桥数据）：kind 只在
    /// 本地构造时出现，桥永不下发；label 即规格要求的
    /// kicker 明示——不冒充生成帖
    case seed
    case unknown

    public static func from(_ raw: String?) -> FeedPostKind {
        FeedPostKind(rawValue: raw ?? "") ?? .unknown
    }

    /// kind 瓷砖符号（SF Symbol outline 原名，设计档
    /// §3.4 落点：晨报＝日出；汇编帖取报纸形态；
    /// 调研帖取放大镜）
    public var symbolName: String {
        switch self {
        case .morning: return "sunrise"
        case .research: return "magnifyingglass"
        case .digest: return "doc.text"
        case .event: return "clock.arrow.circlepath"
        case .seed: return "sparkles"
        case .unknown: return "doc.text"
        }
    }

    public var label: String {
        switch self {
        case .morning: return "晨报"
        case .research: return "调研"
        case .digest: return "今日动态"
        case .event: return "本地动态"
        case .seed: return "上手指南"
        case .unknown: return "动态"
        }
    }

    /// 行首 emoji 缺省（0.47.0，§117）：桥帖带 emoji
    /// 时用桥值；旧帖无值按 kind 回本表
    public var fallbackEmoji: String {
        switch self {
        case .morning: return "🌅"
        case .research: return "🔍"
        case .digest: return "📰"
        case .event: return "📋"
        case .seed: return "🧭"
        case .unknown: return "📰"
        }
    }
}

/// 引用对象类别（桥侧落库前逐个验存在，假引用整帖
/// 不落；客户端只呈现认识的类别）
public enum FeedRefType: String, Sendable {
    case idea
    case goal
    case task
    case monitor
    case briefing

    public static func from(_ raw: String?) -> FeedRefType? {
        FeedRefType(rawValue: raw ?? "")
    }

    public var symbolName: String {
        switch self {
        case .idea: return "lightbulb"
        case .goal: return "checklist"
        case .task: return "checkmark.circle"
        case .monitor: return "antenna.radiowaves.left.and.right"
        case .briefing: return "envelope"
        }
    }

    public var label: String {
        switch self {
        case .idea: return "点子"
        case .goal: return "目标"
        case .task: return "任务"
        case .monitor: return "监测"
        case .briefing: return "简报"
        }
    }
}

/// 帖子引用：{type, id}；简报类另带 goalId（桥读时
/// 富化，App 点达所属目标的简报区，不靠猜）
public struct BridgeFeedRef: Decodable, Equatable, Hashable, Sendable {
    public let type: String
    public let id: String
    public let goalId: String?

    public var refType: FeedRefType? { FeedRefType.from(type) }

    public init(type: String, id: String, goalId: String? = nil) {
        self.type = type
        self.id = id
        self.goalId = goalId
    }

    private enum CodingKeys: String, CodingKey {
        case type, id, goalId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(
            String.self, forKey: .type
        ) ?? ""
        id = try container.decodeIfPresent(
            String.self, forKey: .id
        ) ?? ""
        goalId = try container.decodeIfPresent(
            String.self, forKey: .goalId
        )
    }
}

/// 晨报帖的外部链接（只许调研真返，桥侧已滤协议）
public struct BridgeFeedLink: Decodable, Equatable, Sendable {
    public let title: String
    public let url: String

    public init(title: String, url: String) {
        self.title = title
        self.url = url
    }

    private enum CodingKeys: String, CodingKey {
        case title, url
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(
            String.self, forKey: .title
        ) ?? ""
        url = try container.decodeIfPresent(
            String.self, forKey: .url
        ) ?? ""
    }
}

/// 调研帖配图比例口径（2026-12-04）：配图预览不许
/// 恒定一个比例再把图 scaledToFill 进去——固定 16:9
/// 装 3:4 竖图要裁掉五成多高，真机读作「只显示中
/// 间一块」。大厂同一口径：**先按原图比例出框、只
/// 在极端比例处钳制**（X 取 2:1↔3:4，Instagram 取
/// 1.91:1↔4:5）；钳制内的比例完整呈现，超出才裁。
/// 图未到时骨架仍按 16:9 占位，图到换真比例（尺寸
/// 未知时先用骨架、不猜）
public enum FeedImageAspect {
    /// 装载前的骨架比例（尺寸未知时的占位）
    public static let placeholder: CGFloat = 16.0 / 9.0
    /// 最宽允许（横向长图到此为止）
    public static let widest: CGFloat = 1.91
    /// 最高允许（竖长图到此为止）
    public static let tallest: CGFloat = 3.0 / 4.0

    /// 卡比例＝原图宽高比钳进 [tallest, widest]；
    /// 非正尺寸回 nil（调用方保留骨架比例）
    public static func clamped(
        width: CGFloat, height: CGFloat
    ) -> CGFloat? {
        guard width > 0, height > 0 else { return nil }
        return min(max(width / height, tallest), widest)
    }
}

/// 动态图片和来源页。旧帖子使用 sourceUrl，插件使用 source_url。
public struct BridgeFeedImage: Decodable, Equatable, Sendable {
    public let url: String
    public let sourceUrl: String

    public init(url: String, sourceUrl: String) {
        self.url = url
        self.sourceUrl = sourceUrl
    }

    private enum CodingKeys: String, CodingKey {
        case url, sourceUrl
        case source = "source_url"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(String.self, forKey: .url)
        sourceUrl = try container.decodeIfPresent(String.self, forKey: .source)
            ?? container.decodeIfPresent(String.self, forKey: .sourceUrl) ?? ""
    }

    /// 旧插件允许任意 JSON。损坏的图片不影响同帖的其他图片或相邻帖子。
    static func decodeImages<Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>, forKey key: Key
    ) -> [Self] {
        let items = try? container.decode([LossyDecodableElement<Self>].self, forKey: key)
        return items?.compactMap(\.value).filter { publicURL($0.url) != nil } ?? []
    }

    /// 动态由服务端生成，会自动加载，不能把内网、鉴权链接或文件路径当公开图片。
    public static func publicURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 2048, raw.lowercased().hasPrefix("https://"),
              !raw.contains("\\"), !raw.contains("#"),
              raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              var parts = URLComponents(string: raw), let host = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              !parts.path.isEmpty, !parts.path.hasSuffix("/"),
              host.contains("."), let last = host.split(separator: ".").last,
              last.allSatisfy({ $0.isASCII && $0.isLetter }),
              host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }),
              !blockedSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              let once = raw.removingPercentEncoding else { return nil }
        let decoded = once.removingPercentEncoding ?? once
        guard !decoded.contains("\\"), decoded.rangeOfCharacter(from: .controlCharacters) == nil,
              decoded.range(of: privateQuery, options: [.regularExpression, .caseInsensitive]) == nil
        else { return nil }
        parts.scheme = "https"
        parts.host = host
        parts.port = nil
        return parts.url
    }

    private static let blockedSuffixes = [
        "localhost", "local", "localdomain", "internal", "intranet", "lan", "home", "corp",
        "private", "arpa", "onion", "invalid", "test", "nip.io", "sslip.io", "localtest.me", "lvh.me"
    ]
    private static let privateQuery = #"[?&;](?:[^?&;=]*(?:password|passwd|token|credential|secret|signature|api[_-]?key|access[_-]?key|authorization|session|cookie|x-amz-|x-goog-)[^?&;=]*|user|username|pass|pwd|auth|bearer|key|sig|sid|jwt|code|policy)="#
}

/// 来源嵌入卡的一条事实（如仓库卡的星标数）
public struct BridgeFeedCardFact: Decodable, Equatable, Sendable {
    public let label: String
    public let value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }

    private enum CodingKeys: String, CodingKey {
        case label, value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decodeIfPresent(
            String.self, forKey: .label
        ) ?? ""
        value = try container.decodeIfPresent(
            String.self, forKey: .value
        ) ?? ""
    }
}

/// 来源嵌入卡（0.38.0）：数据与图均自来源真抓（如
/// GitHub 仓库卡＝仓库接口原样字段）；桥抓不到就不
/// 带卡，App 不自拼、不假造
public struct BridgeFeedSourceCard: Decodable, Equatable, Sendable {
    public let kind: String
    public let name: String
    public let description: String
    public let url: String
    public let imageUrl: String?
    public let facts: [BridgeFeedCardFact]

    public init(
        kind: String, name: String, description: String,
        url: String, imageUrl: String? = nil,
        facts: [BridgeFeedCardFact] = []
    ) {
        self.kind = kind
        self.name = name
        self.description = description
        self.url = url
        self.imageUrl = imageUrl
        self.facts = facts
    }

    private enum CodingKeys: String, CodingKey {
        case kind, name, description, url, imageUrl, facts
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(
            String.self, forKey: .kind
        ) ?? ""
        name = try container.decodeIfPresent(
            String.self, forKey: .name
        ) ?? ""
        description = try container.decodeIfPresent(
            String.self, forKey: .description
        ) ?? ""
        url = try container.decodeIfPresent(
            String.self, forKey: .url
        ) ?? ""
        imageUrl = try container.decodeIfPresent(
            String.self, forKey: .imageUrl
        )
        facts = try container.decodeIfPresent(
            [BridgeFeedCardFact].self, forKey: .facts
        ) ?? []
    }
}

/// 一篇动态帖（桥 feedPosts 的读视图）：已读以服务
/// 端 readAt 为真源；expiresAt 过期帖桥端列表不回。
public struct BridgeFeedPost: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: FeedPostKind
    public let title: String
    public let summary: String?
    /// 正文（Markdown）
    public let body: String
    public let refs: [BridgeFeedRef]
    public let links: [BridgeFeedLink]
    /// 「为什么选这篇」（晨报/调研帖才有）
    public let why: String?
    /// 配图（调研帖才有；只含来源页真图）
    public let images: [BridgeFeedImage]
    /// 来源嵌入卡（调研帖可选）
    public let sourceCard: BridgeFeedSourceCard?
    /// 所属简报方向名（调研帖才有）
    public let direction: String?
    /// 话题分类（§459）：简报方向原文（如「GitHub
    /// 热门」）；事件帖/小结帖为 nil——卡面 chip 与
    /// 详情呈现的数据源，与 direction 旧字段并行下
    /// 发（服务端 category 缺失时以 direction 折算）
    public let category: String?
    /// 有用度（§459）：服务端按点赞/讨论/已读/新鲜
    /// 度算的分（列表近三日序的依据）；App 只作弱
    /// 提示呈现（详情一行），不许拿它本地再排序
    public let usefulness: Double?
    /// 行首内容 emoji（0.47.0，§117）：research 由桥
    /// 按主题选定、digest 固定 📰；旧帖为 nil，呈现
    /// 走 kind 缺省（displayEmoji）
    public let emoji: String?
    /// 事件类别（2.22.0，点子卡定 B）：event 帖带
    /// eventKind 字段，值域 idea/briefing/monitor/task；
    /// 旧帖为 nil（服务端已按 eventKey 前缀回填）
    public let eventKind: String?
    /// epoch 秒（float）
    public let createdAt: Double
    public let expiresAt: Double?
    /// 已读时刻；nil＝未读
    public let readAt: Double?
    /// 点赞时刻（epoch 秒）；nil＝未赞（FA-1，契约
    /// rev2 §1.9 冻结：桥 `_feed_view` 下发、桥为最
    /// 终真源；§233 起呈现走乐观翻面＋回执对账，见
    /// withLikedAt）
    public let likedAt: Double?

    public var isRead: Bool { readAt != nil }

    /// 已赞判定：唯一口径＝桥下发的 likedAt 非空
    public var isLiked: Bool { likedAt != nil }

    /// 行首 emoji 呈现值：桥值优先、kind 缺省兜底
    public var displayEmoji: String {
        if let emoji {
            let trimmed = emoji.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return kind.fallbackEmoji
    }

    public init(
        id: String, kind: FeedPostKind, title: String,
        body: String, refs: [BridgeFeedRef] = [],
        links: [BridgeFeedLink] = [], why: String? = nil,
        images: [BridgeFeedImage] = [],
        sourceCard: BridgeFeedSourceCard? = nil,
        direction: String? = nil,
        createdAt: Double, expiresAt: Double? = nil,
        readAt: Double? = nil, emoji: String? = nil,
        likedAt: Double? = nil,
        category: String? = nil, usefulness: Double? = nil,
        eventKind: String? = nil, summary: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.summary = summary
        self.body = body
        self.refs = refs
        self.links = links
        self.why = why
        self.images = images
        self.sourceCard = sourceCard
        self.direction = direction
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.readAt = readAt
        self.emoji = emoji
        self.likedAt = likedAt
        self.category = category
        self.usefulness = usefulness
        self.eventKind = eventKind
    }

    /// 本地已读副本（回执到达前的呈现不回退用；真源
    /// 仍是服务端回执，FeedStore 以回执为准对账）
    public func markedRead(at ts: Double) -> BridgeFeedPost {
        BridgeFeedPost(
            id: id, kind: kind, title: title, body: body,
            refs: refs, links: links, why: why,
            images: images, sourceCard: sourceCard,
            direction: direction,
            createdAt: createdAt, expiresAt: expiresAt,
            readAt: ts, emoji: emoji, likedAt: likedAt,
            category: category, usefulness: usefulness,
            eventKind: eventKind, summary: summary
        )
    }

    /// 点赞态副本（§233 起改口径）：轻动作乐观化——
    /// 点按即以本副本翻呈现，后台回执到达再整帖替换
    /// 对账，失败以原帖副本恢复＋轻提醒；桥仍是最终
    /// 真源，只是呈现不再等回执（旧口径「不许本地
    /// 先翻」就此退役）
    public func withLikedAt(_ ts: Double?) -> BridgeFeedPost {
        BridgeFeedPost(
            id: id, kind: kind, title: title, body: body,
            refs: refs, links: links, why: why,
            images: images, sourceCard: sourceCard,
            direction: direction,
            createdAt: createdAt, expiresAt: expiresAt,
            readAt: readAt, emoji: emoji, likedAt: ts,
            category: category, usefulness: usefulness,
            eventKind: eventKind, summary: summary
        )
    }

    /// 原生 /why 回读后只换理由与来源链接，其余帖面
    /// 字段原样保留（不拿半份回执重构整帖）。
    public func withWhy(
        _ why: String?, links: [BridgeFeedLink]
    ) -> BridgeFeedPost {
        BridgeFeedPost(
            id: id, kind: kind, title: title, body: body,
            refs: refs, links: links, why: why,
            images: images, sourceCard: sourceCard,
            direction: direction,
            createdAt: createdAt, expiresAt: expiresAt,
            readAt: readAt, emoji: emoji, likedAt: likedAt,
            category: category, usefulness: usefulness,
            eventKind: eventKind, summary: summary
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, summary, body, refs, links, why
        case images, sourceCard, direction
        case createdAt, expiresAt, readAt, emoji, likedAt
        case category, usefulness, eventKind
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = FeedPostKind.from(
            try container.decodeIfPresent(String.self, forKey: .kind)
        )
        title = try container.decodeIfPresent(
            String.self, forKey: .title
        ) ?? ""
        summary = try container.decodeIfPresent(String.self, forKey: .summary)
        body = try container.decodeIfPresent(
            String.self, forKey: .body
        ) ?? ""
        refs = try container.decodeIfPresent(
            [BridgeFeedRef].self, forKey: .refs
        ) ?? []
        links = try container.decodeIfPresent(
            [BridgeFeedLink].self, forKey: .links
        ) ?? []
        why = try container.decodeIfPresent(String.self, forKey: .why)
        images = BridgeFeedImage.decodeImages(container, forKey: .images)
        sourceCard = try container.decodeIfPresent(
            BridgeFeedSourceCard.self, forKey: .sourceCard
        )
        direction = try container.decodeIfPresent(
            String.self, forKey: .direction
        )
        createdAt = try container.decodeIfPresent(
            Double.self, forKey: .createdAt
        ) ?? 0
        expiresAt = try container.decodeIfPresent(
            Double.self, forKey: .expiresAt
        )
        readAt = try container.decodeIfPresent(
            Double.self, forKey: .readAt
        )
        emoji = try container.decodeIfPresent(
            String.self, forKey: .emoji
        )
        likedAt = try container.decodeIfPresent(
            Double.self, forKey: .likedAt
        )
        category = try container.decodeIfPresent(
            String.self, forKey: .category
        )
        usefulness = try container.decodeIfPresent(
            Double.self, forKey: .usefulness
        )
        eventKind = try container.decodeIfPresent(
            String.self, forKey: .eventKind
        )
    }
}

public struct BridgeFeedPostsResponse: Decodable, Sendable {
    public let items: [BridgeFeedPost]
}

/// 点赞请求（POST /feed/{id}/like，契约 rev2 §1.9
/// 冻结）：{liked:bool} 幂等，回执为帖视图全形
public struct BridgeFeedLikeRequest: Encodable, Sendable, Equatable {
    public let liked: Bool

    public init(liked: Bool) {
        self.liked = liked
    }
}

/// 讨论信号请求（POST /feed/{id}/signal，契约 rev2
/// §1.9 冻结）：type 只许 "discuss"（其余桥回 400）；
/// note 为用户自述偏好句，无则整键不发（桥按弱信号
/// 记账），讨论正文永不进 note
public struct BridgeFeedSignalRequest: Encodable, Sendable, Equatable {
    public let type: String
    public let note: String?

    public init(type: String, note: String? = nil) {
        self.type = type
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case type, note
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(note, forKey: .note)
    }
}

// MARK: - 生成账面（GET /feed/generation）

/// 段一汇编账面：今日事件数与轮询通道状态（通道注记
/// 只供诊断呈现，不编事件）
public struct BridgeFeedAssembly: Decodable, Equatable, Sendable {
    public let date: String?
    public let digestPostId: String?
    public let eventsToday: Int
    public let lastAssemblyAt: Double?
    public let kanbanNote: String?
    public let approvalTotal: Int?
    public let approvalsNote: String?

    private enum CodingKeys: String, CodingKey {
        case date, digestPostId, eventsToday, lastAssemblyAt
        case kanbanNote, approvalTotal, approvalsNote
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decodeIfPresent(
            String.self, forKey: .date
        )
        digestPostId = try container.decodeIfPresent(
            String.self, forKey: .digestPostId
        )
        eventsToday = try container.decodeIfPresent(
            Int.self, forKey: .eventsToday
        ) ?? 0
        lastAssemblyAt = try container.decodeIfPresent(
            Double.self, forKey: .lastAssemblyAt
        )
        kanbanNote = try container.decodeIfPresent(
            String.self, forKey: .kanbanNote
        )
        approvalTotal = try container.decodeIfPresent(
            Int.self, forKey: .approvalTotal
        )
        approvalsNote = try container.decodeIfPresent(
            String.self, forKey: .approvalsNote
        )
    }

    public init(
        date: String?, digestPostId: String?, eventsToday: Int,
        lastAssemblyAt: Double?, kanbanNote: String?,
        approvalTotal: Int?, approvalsNote: String?
    ) {
        self.date = date
        self.digestPostId = digestPostId
        self.eventsToday = eventsToday
        self.lastAssemblyAt = lastAssemblyAt
        self.kanbanNote = kanbanNote
        self.approvalTotal = approvalTotal
        self.approvalsNote = approvalsNote
    }
}

/// 动态账面全形：段一汇编＋段二账面（与点子生成账
/// 面同形 BridgeGenerationInfo）＋未读数。段二账面
/// 桥侧双键同指一份：morning＝0.38.0 前的键名（兼容
/// 旧读法），research＝0.38.0 起的正名；解码两键都
/// 收，新代码读 research，缺 research 时回落 morning
public struct BridgeFeedGeneration: Decodable, Equatable, Sendable {
    public let assembly: BridgeFeedAssembly?
    public let morning: BridgeGenerationInfo?
    public let research: BridgeGenerationInfo?
    public let unread: Int

    /// 段二账面正读口径：research 优先、morning 兜底
    public var segmentTwo: BridgeGenerationInfo? {
        research ?? morning
    }

    private enum CodingKeys: String, CodingKey {
        case assembly, morning, research, unread
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        assembly = try container.decodeIfPresent(
            BridgeFeedAssembly.self, forKey: .assembly
        )
        morning = try container.decodeIfPresent(
            BridgeGenerationInfo.self, forKey: .morning
        )
        research = try container.decodeIfPresent(
            BridgeGenerationInfo.self, forKey: .research
        )
        unread = try container.decodeIfPresent(
            Int.self, forKey: .unread
        ) ?? 0
    }

    public init(
        assembly: BridgeFeedAssembly?,
        morning: BridgeGenerationInfo?,
        research: BridgeGenerationInfo? = nil, unread: Int
    ) {
        self.assembly = assembly
        self.morning = morning
        self.research = research
        self.unread = unread
    }
}

// MARK: - 动态页呈现口径（P3，设计档第三章）

public enum FeedBoard {
    /// 时间倒序工具（同刻以 id 定序，保证稳定）：
    /// §459 起动态列表不再消费本函数——列表序照单
    /// 全收服务端序（近三日已按 usefulness 排好，
    /// 见 FeedListSnapshot）；本函数只余枢纽台账段
    /// dayGroups 的入参口径（FeedStore.sortedPosts）
    public static func sorted(_ posts: [BridgeFeedPost]) -> [BridgeFeedPost] {
        posts.sorted {
            if $0.createdAt != $1.createdAt {
                return $0.createdAt > $1.createdAt
            }
            return $0.id > $1.id
        }
    }

    public struct DayGroup: Equatable {
        public let title: String
        public let posts: [BridgeFeedPost]

        public init(title: String, posts: [BridgeFeedPost]) {
            self.title = title
            self.posts = posts
        }
    }

    /// 按日分组（入参须已倒序）：组头口径与聊天时间
    /// 系统同族（今天/昨天/星期X/本年 M月d日/跨年
    /// yyyy年M月d日），只到日、不带时刻
    public static func dayGroups(
        _ posts: [BridgeFeedPost], now: Date,
        calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> [DayGroup] {
        var groups: [DayGroup] = []
        for post in posts {
            let date = Date(timeIntervalSince1970: post.createdAt)
            let title = groupTitle(for: date, now: now, calendar: calendar, locale: locale)
            if var last = groups.last, last.title == title {
                last = DayGroup(
                    title: last.title, posts: last.posts + [post]
                )
                groups[groups.count - 1] = last
            } else {
                groups.append(DayGroup(title: title, posts: [post]))
            }
        }
        return groups
    }

    public static func groupTitle(
        for date: Date, now: Date, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        // 0.42.0：档位不变，文案走 DisplayDate 同源格
        // 式器与目录取词（未来侧恒「今天」，与
        // DisplayDate.dateOnly 的明天档分工不变）
        let dayDiff = DisplayDate.dayDifference(of: date, now: now, calendar: calendar)
        switch dayDiff {
        case ..<1:
            return L10n.string("今天", locale: locale)
        case 1:
            return L10n.string("昨天", locale: locale)
        case 2...6:
            return DisplayDate.weekdayText(of: date, calendar: calendar, locale: locale)
        default:
            return DisplayDate.absoluteDate(of: date, now: now, calendar: calendar, locale: locale)
        }
    }

    /// 动作行相对时间（对标 Muse 动态：7分钟/1小时
    /// 式；过日界走日期口径，与 ChatTimeline 五档同族）
    public static func relativeText(
        for ts: Double, now: Date, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        // 0.42.0：分/时紧凑档走目录模板（"%@分钟"/
        // "%@小时"），过日界各档与 ChatTimeline 同源
        let date = Date(timeIntervalSince1970: ts)
        let diff = now.timeIntervalSince(date)
        if diff < 60 {
            return L10n.string("刚刚", locale: locale)
        }
        let dayDiff = DisplayDate.dayDifference(of: date, now: now, calendar: calendar)
        if dayDiff <= 0 {
            if diff < 3600 {
                return L10n.format("%@分钟", locale: locale, String(Int(diff / 60)))
            }
            return L10n.format("%@小时", locale: locale, String(Int(diff / 3600)))
        }
        let time = DisplayDate.timeText(of: date, calendar: calendar, locale: locale)
        switch dayDiff {
        case 1:
            return L10n.format("昨天 %@", locale: locale, time)
        case 2...6:
            let weekday = DisplayDate.weekdayText(of: date, calendar: calendar, locale: locale)
            return "\(weekday) \(time)"
        default:
            let absolute = DisplayDate.absoluteDate(of: date, now: now, calendar: calendar, locale: locale)
            return "\(absolute) \(time)"
        }
    }

    /// 动作行短相对时间（§453 对 Muse 动态卡底
    /// 定版）：刚刚／N分钟／N小时／N天，满 7 天走
    /// 日期（无时刻）；恒短式单行——卡面不带精确
    /// 时刻，精确时刻住「关于」展开节（preciseText）
    public static func relativeShortText(
        for ts: Double, now: Date, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        let date = Date(timeIntervalSince1970: ts)
        let diff = now.timeIntervalSince(date)
        if diff < 60 {
            return L10n.string("刚刚", locale: locale)
        }
        let dayDiff = DisplayDate.dayDifference(
            of: date, now: now, calendar: calendar
        )
        if dayDiff <= 0 {
            if diff < 3600 {
                return L10n.format(
                    "%@分钟", locale: locale,
                    String(Int(diff / 60))
                )
            }
            return L10n.format(
                "%@小时", locale: locale,
                String(Int(diff / 3600))
            )
        }
        if dayDiff <= 6 {
            return L10n.format(
                "%@天", locale: locale, String(dayDiff)
            )
        }
        return DisplayDate.absoluteDate(
            of: date, now: now, calendar: calendar, locale: locale
        )
    }

    /// 「关于」展开节底部精确时刻（§453 对 Muse
    /// 定版：星期六08:22 式——星期＋HH:mm 连写）
    public static func preciseText(
        for ts: Double, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        let date = Date(timeIntervalSince1970: ts)
        let weekday = DisplayDate.weekdayText(
            of: date, calendar: calendar, locale: locale
        )
        let time = DisplayDate.timeText(
            of: date, calendar: calendar, locale: locale
        )
        return "\(weekday)\(time)"
    }

    /// 「关于」展开节内容裁决（§453）：有生成理由
    /// （why 真字段）→标题＋理由＋精确时刻；无理由
    /// →只给精确时刻，不许编理由
    public struct AboutSection: Equatable, Sendable {
        public let showsHeading: Bool
        public let reason: String?
        public let preciseTime: String
    }

    public static func aboutSection(
        for post: BridgeFeedPost, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> AboutSection {
        let reason = post.why?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let hasReason = !(reason?.isEmpty ?? true)
        return AboutSection(
            showsHeading: hasReason,
            reason: hasReason ? reason : nil,
            preciseTime: preciseText(
                for: post.createdAt, calendar: calendar,
                locale: locale
            )
        )
    }

    public static func unreadCount(_ posts: [BridgeFeedPost]) -> Int {
        posts.count { !$0.isRead }
    }

    /// 列表顶部避让政策（§126）：顶距只为
    /// 「真的有浮层压在列表顶部」而存在——无重叠
    /// （overlayHeight 为 nil 或 ≤0）恒 0，不许留一
    /// 个无条件小数字冒充条件化（§122 的无条件
    /// 64pt 即此病：胶囊不在场也照收、压出死空）；
    /// 真重叠时＝实测重叠高度＋gap（视图侧传令牌
    /// spacingS）。重叠高度必须由浮层的宿主实测喂
    /// 入，不许在列表侧反推或写死
    public static func topClearance(
        overlayHeight: CGFloat?, gap: CGFloat
    ) -> CGFloat {
        guard let overlayHeight, overlayHeight > 0 else { return 0 }
        return overlayHeight + gap
    }

    /// 简报胶囊落点：今日汇编帖优先，其次今日晨报，
    /// 再其次最近未读，最后最近一篇（全读时胶囊仍
    /// 指最新动态）；无帖为 nil（胶囊显「今日暂无」）
    public static func capsulePost(
        _ posts: [BridgeFeedPost], now: Date,
        calendar: Calendar = .current
    ) -> BridgeFeedPost? {
        let ordered = sorted(posts)
        let todayStart = calendar.startOfDay(for: now)
        let todays = ordered.filter {
            Date(timeIntervalSince1970: $0.createdAt) >= todayStart
        }
        if let digest = todays.first(where: { $0.kind == .digest }) {
            return digest
        }
        if let morning = todays.first(where: { $0.kind == .morning }) {
            return morning
        }
        if let unread = ordered.first(where: { !$0.isRead }) {
            return unread
        }
        return ordered.first
    }

    public enum EmptyKind: Equatable {
        /// 从未产出（无晨报记录、今日零事件）
        case neverProduced
        /// 产过但当前列表为空（过期/已清/今日无素材）
        case quiet
    }

    public static func emptyKind(
        hasAnyPost: Bool, morningLastRunAt: Double?,
        eventsToday: Int
    ) -> EmptyKind {
        if !hasAnyPost, morningLastRunAt == nil, eventsToday == 0 {
            return .neverProduced
        }
        return .quiet
    }

    /// 列表行正文呈现判定：用户新口径「列表卡正文恒全文
    /// 显示，截断机制退役」——不再按字符数截断或挂「展开
    /// 全文」，完整正文直接在列表卡内联展示。
    public static func rowShowsFullBody(_ post: BridgeFeedPost) -> Bool {
        true
    }

    /// 历史兼容常量（已不再触发截断，保留符号免破坏调用方）
    public static let rowBodyCharacterLimit = Int.max

    /// 行内正文呈现：恒为全文、不截断
    public struct RowBodyPresentation: Equatable, Sendable {
        public let text: String
        public let isTruncated: Bool

        public init(text: String, isTruncated: Bool) {
            self.text = text
            self.isTruncated = isTruncated
        }
    }

    /// 行内正文呈现（截断退役）：原样返回完整正文，isTruncated 恒为 false
    public static func rowBodyPresentation(
        _ body: String
    ) -> RowBodyPresentation {
        RowBodyPresentation(text: body, isTruncated: false)
    }

    /// 正文摘（0.47.0 起行内退役）：剥 Markdown 结构
    /// 符后压平空白、截断——只余胶囊/通知一类真摘要
    /// 位可用，帖行不许再走它
    public static func excerpt(_ body: String, maxLength: Int = 120) -> String {
        var text = body
        text = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines: [String] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            while line.hasPrefix("#") || line.hasPrefix("-")
                    || line.hasPrefix(">") {
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespaces)
            }
            line = line.replacingOccurrences(of: "**", with: "")
            line = line.replacingOccurrences(of: "`", with: "")
            if !line.isEmpty {
                lines.append(line)
            }
        }
        let flat = lines.joined(separator: " ")
        if flat.count <= maxLength {
            return flat
        }
        return String(flat.prefix(maxLength)) + "…"
    }
}

/// List copy is independent of the full article and its recommendation reason.
public enum FeedCardCopy {
    private static let linkPattern = #"!?\[([^\]]*)\]\([^\n)]*\)"#

    public static func summary(_ summary: String?, body: String) -> String {
        if let summary, !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return summary
        }

        // Existing posts have no summary. Read the opening prose and stop at a
        // complete sentence, keeping technical words, versions and URLs intact.
        let lines = body.components(separatedBy: .newlines).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let opening = lines.first(where: {
            !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("![")
                && !$0.hasPrefix("配图：") && !$0.hasPrefix("配图:")
                && !$0.hasPrefix("来源：") && !$0.hasPrefix("来源:")
                && !$0.hasPrefix("Source:") && !$0.hasPrefix("http")
        }) else { return "" }
        let plain = opening.replacingOccurrences(of: linkPattern, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
        let matches = plain.matches(of: #/[。！？!?]+|\.(?=\s|$)/#)
        let longestOpening = matches.prefix(2).last { plain[..<$0.range.upperBound].count <= 120 }
        if let end = longestOpening ?? matches.first {
            return String(plain[..<end.range.upperBound])
        }
        return plain
    }
}
