import Foundation

// MARK: - 动态订阅 GET / PUT /feed/brief
// text 是当前生效内容。编辑和重新整理只使用用户保存的原文。

/// 润色状态（§459 契约四值；未知值宽容折 idle）
public enum BriefPolishState: String, Sendable, Equatable {
    case done
    case pending
    case error
    case idle
}

/// 动态订阅的显示模型。旧版简报字段保留用于读取已有数据。
public struct BridgeBriefDoc: Decodable, Equatable, Sendable {
    /// 当前生效全文，可能是 AI 整理稿。
    public let text: String
    /// text 是否为润色稿（false＝用户原文）
    public let polished: Bool
    /// 润色状态原始值（BriefPolishState 解析）
    public let polishStateRaw: String
    public let polishHint: String?
    public let supportsPolish: Bool
    public var rawText: String { interest }
    /// 执行层（正式简报，旧字段、兼容保留）
    public let brief: String
    /// 兴趣层（用户原话，旧字段、兼容保留）
    public let interest: String
    public let briefUpdatedAt: Double?
    public let interestUpdatedAt: Double?
    /// 扩写进行中
    public let expanding: Bool
    /// 最近一次扩写失败原因（没有为 nil）
    public let expandError: String?
    /// 本次保存是否起了一轮扩写/调研（仅 PUT 回执）
    public let expandStarted: Bool?

    public init(
        brief: String, interest: String,
        briefUpdatedAt: Double? = nil,
        interestUpdatedAt: Double? = nil,
        expanding: Bool = false, expandError: String? = nil,
        expandStarted: Bool? = nil,
        text: String = "", polished: Bool = false,
        polishStateRaw: String = "idle", polishHint: String? = nil, supportsPolish: Bool = false
    ) {
        self.brief = brief
        self.interest = interest
        self.briefUpdatedAt = briefUpdatedAt
        self.interestUpdatedAt = interestUpdatedAt
        self.expanding = expanding
        self.expandError = expandError
        self.expandStarted = expandStarted
        self.text = text
        self.polished = polished
        self.polishStateRaw = polishStateRaw
        self.polishHint = polishHint
        self.supportsPolish = supportsPolish
    }

    /// 润色状态（未知/缺失一律 idle，不猜已润色）
    public var polishState: BriefPolishState {
        BriefPolishState(rawValue: polishStateRaw) ?? .idle
    }

    private enum CodingKeys: String, CodingKey {
        case brief, interest, briefUpdatedAt, interestUpdatedAt
        case expanding, expandError, expandStarted
        case text, polished, polishState, polishHint
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        brief = try container.decodeIfPresent(
            String.self, forKey: .brief
        ) ?? ""
        interest = try container.decodeIfPresent(
            String.self, forKey: .interest
        ) ?? ""
        briefUpdatedAt = try container.decodeIfPresent(
            Double.self, forKey: .briefUpdatedAt
        )
        interestUpdatedAt = try container.decodeIfPresent(
            Double.self, forKey: .interestUpdatedAt
        )
        expanding = try container.decodeIfPresent(
            Bool.self, forKey: .expanding
        ) ?? false
        expandError = try container.decodeIfPresent(
            String.self, forKey: .expandError
        )
        expandStarted = try container.decodeIfPresent(
            Bool.self, forKey: .expandStarted
        )
        text = try container.decodeIfPresent(
            String.self, forKey: .text
        ) ?? ""
        polished = try container.decodeIfPresent(
            Bool.self, forKey: .polished
        ) ?? false
        polishHint = try container.decodeIfPresent(String.self, forKey: .polishHint)
        supportsPolish = false
        polishStateRaw = try container.decodeIfPresent(
            String.self, forKey: .polishState
        ) ?? "idle"
    }
}

// MARK: - 简报呈现口径

public enum FeedBriefBoard {
    /// 动态页顶部摘要行：兴趣层首行优先（那是用户认
    /// 得的自己的话），没有兴趣层时回落执行层首行；
    /// 两层皆空为 nil（页面走引导态）
    public static func summaryLine(_ doc: BridgeBriefDoc) -> String? {
        for text in [doc.interest, doc.brief] {
            let first = text
                .split(separator: "\n", omittingEmptySubsequences: true)
                .first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if !first.isEmpty {
                return first
            }
        }
        return nil
    }

    /// 引导态：还没写过（生效全文与两层旧字段皆空）
    public static func isGuideState(_ doc: BridgeBriefDoc) -> Bool {
        effectiveText(doc).trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty
            && doc.interest.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
            && doc.brief.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
    }

    /// 真变更判定（与桥侧同口径：trim 后比较，纯空白
    /// 抖动不算改）
    public static func textChanged(_ old: String, _ new: String) -> Bool {
        old.trimmingCharacters(in: .whitespacesAndNewlines)
            != new.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 当前生效的订阅全文：服务端 text
    /// 优先；旧桥未出 text 时回落旧两层口径（兴趣层
    /// 优先、其次执行层），不许空白冒充已同步
    public static func effectiveText(_ doc: BridgeBriefDoc) -> String {
        if !doc.text.isEmpty { return doc.text }
        if !doc.interest.isEmpty { return doc.interest }
        return doc.brief
    }

    /// 列表摘要去掉 Markdown 装饰。编辑器只读写未经转换的原文。
    public static func displayText(_ raw: String) -> String {
        raw.components(separatedBy: "\n").map { original in
            var line = original
            var lead = Substring(line)
            // 行首引用标记（可多层）
            while lead.first == ">" {
                lead = lead.dropFirst()
                if lead.first == " " { lead = lead.dropFirst() }
            }
            // 行首标题标记
            if lead.first == "#" {
                while lead.first == "#" { lead = lead.dropFirst() }
                if lead.first == " " { lead = lead.dropFirst() }
            }
            line = String(lead)
            // 行内标记：粗体与行内代码
            line = line.replacingOccurrences(of: "**", with: "")
            line = line.replacingOccurrences(of: "`", with: "")
            return line
        }.joined(separator: "\n")
    }

    /// 编辑器中的整理状态与实际生效的内容保持一致。
    public static func polishHint(_ doc: BridgeBriefDoc) -> String? {
        switch doc.polishState {
        case .pending:
            return "AI 正在整理，当前使用原文。"
        case .error:
            let hint = doc.polishHint?.trimmingCharacters(in: .whitespacesAndNewlines)
            return hint.flatMap { $0.isEmpty ? nil : String($0.prefix(120)) }
                ?? "整理未完成，当前使用原文。"
        case .done:
            return doc.polished ? "AI 整理稿已生效，修改原文后可重新整理。" : nil
        case .idle:
            return nil
        }
    }
}

/// 简报保存请求（PUT /meta/brief）：§459 起编辑器
/// 只发 {text}（服务端折为 interest 保存）；interest
/// /brief 字段保留在契约里（服务端显式给出时优先），
/// App 不再混发
public struct BridgeBriefSaveRequest: Encodable, Sendable, Equatable {
    public let text: String?
    public let interest: String?
    public let brief: String?

    public init(
        text: String? = nil,
        interest: String? = nil, brief: String? = nil
    ) {
        self.text = text
        self.interest = interest
        self.brief = brief
    }

    private enum CodingKeys: String, CodingKey {
        case text, interest, brief
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(text, forKey: .text)
        try container.encodeIfPresent(interest, forKey: .interest)
        try container.encodeIfPresent(brief, forKey: .brief)
    }
}
