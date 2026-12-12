import Foundation

/// 服务端思考摘要契约（2026-12-05 先生定版：摘要过
/// 的思考对标大厂；插件 thinking-summary 承载，本体
/// 不改）。展开思考时按 (session_id, reply_message_id)
/// 取一轮的整理稿：ready 显节数组，generating 显示
/// 「正在整理…」占位，failed/absent/not_applicable
/// 只给「查看原文」二级入口——折叠永不直接摊原文
/// （322 改判，旧「先显原文／恒显原文」口径作废）。
public struct ThinkingSummarySection: Codable, Equatable, Sendable {
    public let title: String
    public let body: String

    public init(title: String, body: String) {
        self.title = title
        self.body = body
    }
}

public enum ThinkingSummaryStatus: String, Equatable, Sendable {
    case ready
    case generating
    case failed
    case notApplicable = "not_applicable"
    case absent
    /// 服务端新状态或契约漂移：按缺席处理（显原文）
    case unknown
}

public struct ThinkingSummaryResponse: Decodable, Equatable, Sendable {
    public let sessionID: String?
    public let replyMessageID: Int?
    public let userMessageID: Int?
    public let status: ThinkingSummaryStatus
    public let sections: [ThinkingSummarySection]
    public let model: String?
    public let generatedAt: String?
    public let sourceMessageIDs: [Int]
    public let sourceChars: Int?
    public let summaryChars: Int?

    private enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case replyMessageID = "reply_message_id"
        case userMessageID = "user_message_id"
        case status
        case sections
        case model
        case generatedAt = "generated_at"
        case sourceMessageIDs = "source_message_ids"
        case sourceChars = "source_chars"
        case summaryChars = "summary_chars"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decodeIfPresent(
            String.self, forKey: .sessionID
        )
        replyMessageID = try container.decodeIfPresent(
            Int.self, forKey: .replyMessageID
        )
        userMessageID = try container.decodeIfPresent(
            Int.self, forKey: .userMessageID
        )
        let rawStatus = try container.decodeIfPresent(
            String.self, forKey: .status
        )
        status = rawStatus.flatMap(ThinkingSummaryStatus.init(rawValue:))
            ?? .unknown
        sections = try container.decodeIfPresent(
            [ThinkingSummarySection].self, forKey: .sections
        ) ?? []
        model = try container.decodeIfPresent(
            String.self, forKey: .model
        )
        generatedAt = try container.decodeIfPresent(
            String.self, forKey: .generatedAt
        )
        sourceMessageIDs = try container.decodeIfPresent(
            [Int].self, forKey: .sourceMessageIDs
        ) ?? []
        sourceChars = try container.decodeIfPresent(
            Int.self, forKey: .sourceChars
        )
        summaryChars = try container.decodeIfPresent(
            Int.self, forKey: .summaryChars
        )
    }
}
