import Foundation

// MARK: - Hermes 本体动态/点子原生契约
//
// 服务端正源：hermes_cli/web_routers/feed_ideas.py。
// App 现形态继续消费 BridgeFeedPost/BridgeIdea，本文件
// 只做原生 DTO 解码与诚实映射，不编造服务端没有的
// 分类、分数、删除或创建时间。

public enum NativeFeedIdeasID {
    public static let feedPrefix = "native-feed:"
    public static let ideaPrefix = "native-idea:"
    public static let sessionPrefix = "native-session:"

    public static func feed(_ id: Int) -> String { feedPrefix + String(id) }
    public static func idea(_ id: Int) -> String { ideaPrefix + String(id) }
    public static func sessionTask(_ id: String) -> String {
        sessionPrefix + id
    }

    public static func feedID(_ raw: String) -> Int? {
        guard raw.hasPrefix(feedPrefix) else { return nil }
        return Int(raw.dropFirst(feedPrefix.count))
    }

    public static func ideaID(_ raw: String) -> Int? {
        guard raw.hasPrefix(ideaPrefix) else { return nil }
        return Int(raw.dropFirst(ideaPrefix.count))
    }

    public static func isNativeFeed(_ raw: String) -> Bool {
        feedID(raw) != nil
    }

    public static func isNativeIdea(_ raw: String) -> Bool {
        ideaID(raw) != nil
    }

    public static func sessionID(taskID: String?) -> String? {
        guard let taskID, taskID.hasPrefix(sessionPrefix) else {
            return nil
        }
        let value = String(taskID.dropFirst(sessionPrefix.count))
        return value.isEmpty ? nil : value
    }
}

/// 讨论/点子派活意图（插件 discuss/run 回执）：插件
/// 不派活、不建会话，只回 canonical 意图——客户端
/// 须真建 canonical 会话并 prompt.submit 本 text
/// （submission_id 幂等键随意图下发）。session_id
/// 恒 null：旧插件曾回虚构 `oneday-feed-{id}` 并被
/// 客户端落盘冒充真会话（假动作扫查 1.1/4.3），
/// 本类型不再把任何 session_id 当真会话消费。
public struct NativeDispatchReceipt: Decodable, Equatable, Sendable {
    public struct Canonical: Decodable, Equatable, Sendable {
        public let method: String
        public let submissionID: String
        public let text: String

        private enum CodingKeys: String, CodingKey {
            case method, text
            case submissionID = "submission_id"
        }

        public init(method: String, submissionID: String, text: String) {
            self.method = method
            self.submissionID = submissionID
            self.text = text
        }
    }

    public let runID: String?
    public let canonical: Canonical?

    private enum CodingKeys: String, CodingKey {
        case canonical
        case runID = "run_id"
    }

    public init(runID: String? = nil, canonical: Canonical? = nil) {
        self.runID = runID
        self.canonical = canonical
    }

    /// 可派活意图：method 须 prompt.submit 且 text
    /// 非空；缺意图（旧插件/形态漂移）回 nil，调用
    /// 方如实报错、不许开空线程冒充已派活。
    public var dispatchIntent: Canonical? {
        guard let canonical,
              canonical.method == "prompt.submit",
              !canonical.text.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              !canonical.submissionID.isEmpty
        else { return nil }
        return canonical
    }

    /// 存量虚构会话 id（旧 discuss/run 落盘）：服务端
    /// 查无此会话，绑定须清扫/改绑真 canonical 会话，
    /// 不许继续当真会话发送或对账。
    public static func isFabricatedSessionID(_ id: String?) -> Bool {
        guard let id else { return false }
        return id.hasPrefix("oneday-feed-")
            || id.hasPrefix("oneday-idea-")
    }
}

enum NativeFeedIdeasDate {
    static func epoch(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if let number = Double(value) { return number }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) {
            return date.timeIntervalSince1970
        }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: value) {
            return date.timeIntervalSince1970
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(secondsFromGMT: 0)
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: value)?.timeIntervalSince1970
    }
}

public struct NativeFeedSource: Decodable, Equatable, Sendable {
    public let title: String?
    public let url: String?

    public var bridgeLink: BridgeFeedLink? {
        guard let url, !url.isEmpty else { return nil }
        return BridgeFeedLink(title: title ?? url, url: url)
    }
}

public struct NativeFeedUnit: Decodable, Equatable, Sendable {
    public let id: Int
    public let kind: String?
    public let kicker: String?
    public let category: String?
    public let title: String?
    public let summary: String?
    public let bodyMD: String?
    public let why: String?
    public let sources: [NativeFeedSource]
    public let images: [BridgeFeedImage]
    public let loved: Bool
    public let seen: Bool
    public let deadlineAt: String?
    public let actionRequired: Bool
    public let ideaID: Int?
    public let runID: String?
    public let createdAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, kind, kicker, category, title, summary, why, sources
        case loved, seen, images
        case bodyMD = "body_md"
        case deadlineAt = "deadline_at"
        case actionRequired = "action_required"
        case ideaID = "idea_id"
        case runID = "run_id"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        kicker = try c.decodeIfPresent(String.self, forKey: .kicker)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        bodyMD = try c.decodeIfPresent(String.self, forKey: .bodyMD)
        why = try c.decodeIfPresent(String.self, forKey: .why)
        images = BridgeFeedImage.decodeImages(c, forKey: .images)
        sources = try c.decodeIfPresent(
            [NativeFeedSource].self, forKey: .sources
        ) ?? []
        loved = try c.decodeIfPresent(Bool.self, forKey: .loved) ?? false
        seen = try c.decodeIfPresent(Bool.self, forKey: .seen) ?? false
        deadlineAt = try c.decodeIfPresent(String.self, forKey: .deadlineAt)
        actionRequired = try c.decodeIfPresent(
            Bool.self, forKey: .actionRequired
        ) ?? false
        ideaID = try c.decodeIfPresent(Int.self, forKey: .ideaID)
        runID = try c.decodeIfPresent(String.self, forKey: .runID)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
    }

    public var bridgePost: BridgeFeedPost {
        let created = NativeFeedIdeasDate.epoch(createdAt) ?? 0
        let rawKind = (kind ?? "post").lowercased()
        let postKind: FeedPostKind
        switch rawKind {
        case "onboarding": postKind = .seed
        case "idea": postKind = .event
        default: postKind = .research
        }
        let label = [category, kicker]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let refs: [BridgeFeedRef] = ideaID.map {
            [BridgeFeedRef(type: "idea", id: NativeFeedIdeasID.idea($0))]
        } ?? []
        return BridgeFeedPost(
            id: NativeFeedIdeasID.feed(id),
            kind: postKind,
            title: title ?? "",
            body: bodyMD ?? "",
            refs: refs,
            links: sources.compactMap(\.bridgeLink),
            why: why,
            images: images,
            direction: label,
            createdAt: created,
            expiresAt: NativeFeedIdeasDate.epoch(deadlineAt),
            // 原生契约只给 seen/loved 布尔，不给时刻；
            // true 时以帖子创建时间占位只表达状态，
            // 不冒充真实已读/点赞时刻。
            readAt: seen ? created : nil,
            emoji: rawKind == "onboarding" ? "🧭" : nil,
            likedAt: loved ? created : nil,
            category: label,
            usefulness: nil,
            eventKind: rawKind == "idea" ? "idea" : nil, summary: summary
        )
    }
}

public struct NativeFeedUnitsResponse: Decodable, Sendable {
    public let units: [NativeFeedUnit]
}

public struct NativeFeedBrief: Decodable, Sendable {
    public let text: String
    public let rawText: String
    public let edited: Bool
    public let updatedAt: String?
    public let polished: Bool
    public let polishState: BriefPolishState
    public let supportsPolish: Bool
    public let polishHint: String?

    private enum CodingKeys: String, CodingKey {
        case text, edited, polished
        case rawText = "raw_text"
        case polishState = "polish_state"
        case polishHint = "polish_hint"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let effective = try c.decode(String.self, forKey: .text)
        let original = try c.decodeIfPresent(String.self, forKey: .rawText)
        let reportedState = try c.decodeIfPresent(String.self, forKey: .polishState)
            .flatMap(BriefPolishState.init(rawValue:))
        let state = reportedState ?? .idle
        let applied = try c.decodeIfPresent(Bool.self, forKey: .polished) ?? false
        // Older plugins have just text. Never send a polished document back as the user's original.
        if applied && original == nil {
            throw DecodingError.dataCorruptedError(
                forKey: .rawText, in: c, debugDescription: "Missing original subscription"
            )
        }
        rawText = original ?? effective
        supportsPolish = original != nil && reportedState != nil
        polished = applied && state == .done && !effective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        polishState = original == nil ? .idle : state
        polishHint = try c.decodeIfPresent(String.self, forKey: .polishHint)
        text = polished ? effective : rawText
        edited = try c.decodeIfPresent(Bool.self, forKey: .edited) ?? false
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    public func bridgeDoc(expandStarted: Bool? = nil) -> BridgeBriefDoc {
        let epoch = NativeFeedIdeasDate.epoch(updatedAt)
        return BridgeBriefDoc(
            brief: text,
            interest: rawText,
            briefUpdatedAt: epoch,
            interestUpdatedAt: epoch,
            expanding: false,
            expandStarted: expandStarted,
            text: text,
            polished: polished,
            polishStateRaw: polishState.rawValue,
            polishHint: polishHint,
            supportsPolish: supportsPolish
        )
    }
}

public struct NativeFeedBriefSaveResponse: Decodable, Sendable {
    public let changed: Bool
    public let brief: NativeFeedBrief?
    public let generation: NativeGenerationReceipt?

    private enum CodingKeys: String, CodingKey { case changed, generation, brief }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        changed = try c.decodeIfPresent(Bool.self, forKey: .changed) ?? false
        brief = try c.decodeIfPresent(NativeFeedBrief.self, forKey: .brief)
        generation = try c.decodeIfPresent(
            NativeGenerationReceipt.self, forKey: .generation
        )
    }
}

public struct NativeGenerationReceipt: Decodable, Sendable {
    public let status: String?
}

public struct NativeFeedStatus: Decodable, Sendable {
    public struct LastGeneration: Decodable, Sendable {
        public let status: String?
        public let triggerKind: String?
        public let startedAt: String?
        public let finishedAt: String?
        public let unitID: Int?

        private enum CodingKeys: String, CodingKey {
            case status
            case triggerKind = "trigger_kind"
            case startedAt = "started_at"
            case finishedAt = "finished_at"
            case unitID = "unit_id"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            status = try c.decodeIfPresent(String.self, forKey: .status)
            triggerKind = try c.decodeIfPresent(
                String.self, forKey: .triggerKind
            )
            startedAt = try c.decodeIfPresent(
                String.self, forKey: .startedAt
            )
            finishedAt = try c.decodeIfPresent(
                String.self, forKey: .finishedAt
            )
            unitID = try c.decodeIfPresent(Int.self, forKey: .unitID)
        }
    }

    public let manualIdeaCapture: Bool
    public let postCount: Int
    public let generating: Bool
    public let lastGeneration: LastGeneration?
    public let lastSuccessAt: String?
    public let unreadNotifications: Int
    public let nextGenerationEstimate: String?

    private enum CodingKeys: String, CodingKey {
        case generating
        case manualIdeaCapture = "manual_idea_capture"
        case postCount = "post_count"
        case lastGeneration = "last_generation"
        case lastSuccessAt = "last_success_at"
        case unreadNotifications = "unread_notifications"
        case nextGenerationEstimate = "next_generation_estimate"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        manualIdeaCapture = try c.decodeIfPresent(Bool.self, forKey: .manualIdeaCapture) ?? false
        postCount = try c.decodeIfPresent(Int.self, forKey: .postCount) ?? 0
        generating = try c.decodeIfPresent(
            Bool.self, forKey: .generating
        ) ?? false
        lastGeneration = try c.decodeIfPresent(
            LastGeneration.self, forKey: .lastGeneration
        )
        lastSuccessAt = try c.decodeIfPresent(
            String.self, forKey: .lastSuccessAt
        )
        unreadNotifications = try c.decodeIfPresent(
            Int.self, forKey: .unreadNotifications
        ) ?? 0
        nextGenerationEstimate = try c.decodeIfPresent(
            String.self, forKey: .nextGenerationEstimate
        )
    }

    public var generationInfo: BridgeGenerationInfo {
        let lastRun = NativeFeedIdeasDate.epoch(lastSuccessAt)
            ?? NativeFeedIdeasDate.epoch(lastGeneration?.finishedAt)
            ?? NativeFeedIdeasDate.epoch(lastGeneration?.startedAt)
        var history: [BridgeGenerationRun] = []
        if let lastGeneration,
           let started = NativeFeedIdeasDate.epoch(lastGeneration.startedAt) {
            history = [BridgeGenerationRun(
                at: started,
                trigger: lastGeneration.triggerKind ?? "",
                status: lastGeneration.status ?? "",
                produced: lastGeneration.unitID == nil ? 0 : 1,
                dropped: 0
            )]
        }
        return BridgeGenerationInfo(
            lastRunAt: lastRun,
            nextRunAt: NativeFeedIdeasDate.epoch(nextGenerationEstimate),
            running: generating,
            history: history
        )
    }

    public var bridgeFeedGeneration: BridgeFeedGeneration {
        BridgeFeedGeneration(
            assembly: nil,
            morning: nil,
            research: generationInfo,
            unread: unreadNotifications
        )
    }
}

public struct NativeIdea: Decodable, Equatable, Sendable {
    public let id: Int
    public let title: String?
    public let body: String?
    public let why: String?
    public let status: String?
    public let source: String?
    public let createdAt: String?
    public let expiresAt: String?
    public let builtSessionID: String?

    public let category: String?
    public let goalID: String?
    public let taskID: String?
    public let resultGoalID: String?
    public let resultBoard: String?
    public let dismissReason: String?
    public let legacyID: String?
    public let evidenceRef: String?
    public let anchorID: String?
    public let emoji: String?
    public let kind: String?
    public let categoryLabel: String?
    public let deliverables: [BridgeIdeaDeliverable]?

    private enum CodingKeys: String, CodingKey {
        case id, title, body, why, status, source, category, emoji, kind, deliverables
        case goalID = "goal_id"
        case taskID = "task_id"
        case resultGoalID = "result_goal_id"
        case resultBoard = "result_board"
        case dismissReason = "dismiss_reason"
        case legacyID = "legacy_id"
        case evidenceRef = "evidence_ref"
        case anchorID = "anchor_id"
        case categoryLabel = "category_label"
        case createdAt = "created_at"
        case expiresAt = "expires_at"
        case builtSessionID = "built_session_id"
    }

    public var bridgeIdea: BridgeIdea {
        let mappedStatus: IdeaStatus
        switch (status ?? "active").lowercased() {
        case "built": mappedStatus = .adopted
        case "dismissed", "retired": mappedStatus = .dismissed
        case "expired": mappedStatus = .expired
        default: mappedStatus = .pending
        }
        let rawSource = (source ?? "").lowercased()
        let mappedSource: IdeaSource =
            rawSource == "manual" ? .manual : .generated
        return BridgeIdea(
            id: NativeFeedIdeasID.idea(id),
            title: title ?? "",
            detail: body ?? "",
            goalId: goalID,
            createdAt: NativeFeedIdeasDate.epoch(createdAt) ?? 0,
            source: mappedSource,
            evidence: why ?? "",
            evidenceRef: evidenceRef, anchorId: anchorID, dismissReason: dismissReason,
            status: mappedStatus,
            taskId: taskID ?? builtSessionID.map(NativeFeedIdeasID.sessionTask),
            resultGoalID: resultGoalID, resultBoard: resultBoard,
            expiresAt: NativeFeedIdeasDate.epoch(expiresAt),
            emoji: emoji, category: category ?? "other", deliverables: deliverables ?? [],
            categoryLabel: categoryLabel, kind: IdeaKind.from(kind),
            sourceRaw: source
        )
    }
}

public struct NativeIdeasResponse: Decodable, Sendable {
    public let ideas: [NativeIdea]
}
