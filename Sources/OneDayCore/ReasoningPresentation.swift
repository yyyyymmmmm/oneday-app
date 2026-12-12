import Foundation

/// 思考（reasoning）折叠单元的呈现判定（0.5.1，
/// DESIGN-V4 §32；B 案拆解清单 4.5 照改）：标题文案与
/// 展开口径收进纯函数单测把守，视图层
/// 只消费结论。
///
/// 形态口径（对照 Fullmoon／Enchanted 两家成型单元）：
/// 流式期展开显示思考原文＋实时计时；落盘后默认折叠，
/// 标题给「已思考 · 约 Xs」，点按才展开。秒数来自流内
/// 实测（首个思考增量→首个正文增量或流结束），无数据
/// （历史导入等）只显「已思考」不编数。
/// 思考呈现相位（0.20.0，用户 2026-11-09 23:36 硬规
/// 格）：默认展开态只许在「纯思考期」——正文一旦起
/// 流（contentStarted）或本轮结束（finished，含历史
/// 载入的一切落盘条目）一律默认收起，用户点按的覆
/// 盖态优先于相位默认（覆盖存视图侧、Core 只裁默认）
public enum ReasoningPhase: Sendable {
    /// 流式中且尚无正文/工具产出
    case streaming
    /// 流式中但正文（或工具卡）已开始产出
    case contentStarted
    /// 本轮结束／落盘条目（含历史载入）
    case finished
}

public enum ReasoningPresentation {
    /// 相位默认展开态：只有纯思考期默认展开；
    /// contentStarted 与 finished（含全部历史条目）
    /// 默认收起——0.20.0 钉死，单测把守（用户截图：
    /// 旧会话一打开满屏思考原文即此条要防的形态）
    public static func defaultExpanded(phase: ReasoningPhase) -> Bool {
        // 2026-12-12 先生令：思考过程不要卡片、改为折叠行
        // （大厂式）——全相位默认折叠，只出动态文案行，
        // 点击才自然展开详情。
        false
    }

    /// 思考正文区高度上限（pt）：主流聊天 App 的思考
    /// 区量级不超过视高约三分之一——iPhone 视高约
    /// 730–870pt，三分之一约 243–290，取 240 保守落
    /// 在带内；区内独立滚动跟随最新一行，思考再长也
    /// 不许把答案与输入舱顶出屏外（0.20.0 硬规格 1/2）
    public static let maxBodyHeight: Double = 240

    // MARK: - HQ 思考呈现状态机（2026-12-12 照
    // hermes-hq-app 正本抄核心生命周期面，中文文案
    // 结构照抄；glyph/三点胶囊/卡边框/英文按先生
    // 既令不抄。参数：计时 10s 起显、60s still、
    // shimmer 2s（视图侧）、步截断 >12 显最后 10）

    /// HQ `formatElapsed`：<60「7s」、<3600「4:05」、
    /// 否则「1:02:03」。
    public static func formatElapsed(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s < 60 { return "\(s)s" }
        if s < 3600 {
            return String(format: "%d:%02d", s / 60, s % 60)
        }
        return String(
            format: "%d:%02d:%02d",
            s / 3600, (s / 60) % 60, s % 60
        )
    }

    /// 直播等待行文案（计时另走 `waitingTimer`）：
    /// 「<agent> 正在思考…」／「<agent> 正在<工具短语>…」；
    /// ≥60s 且无 running 步换 still 文案——已跑过步
    /// 「仍在工作…」、未跑步「仍在思考…」（HQ
    /// longLabel 同判：doing 时永不换）。
    public static func waitingWords(
        agentName: String,
        toolPhrase: String?,
        hasSteps: Bool,
        elapsed: TimeInterval
    ) -> String {
        let seconds = max(0, Int(elapsed))
        if seconds >= 60, toolPhrase == nil {
            return hasSteps
                ? "\(agentName) 仍在工作…"
                : "\(agentName) 仍在思考…"
        }
        if let toolPhrase, !toolPhrase.isEmpty {
            var phrase = toolPhrase
            if phrase.hasPrefix("正在") {
                phrase = String(phrase.dropFirst(2))
            }
            if phrase.hasSuffix("…") {
                phrase = String(phrase.dropLast())
            }
            return "\(agentName) 正在\(phrase)…"
        }
        return "\(agentName) 正在思考…"
    }

    /// 等待行计时：前 10s 不显，≥10s「· M:SS」
    /// （HQ elapsed 同式，分钟位不跳宽）。
    public static func waitingTimer(
        elapsed: TimeInterval
    ) -> String? {
        let seconds = max(0, Int(elapsed))
        guard seconds >= 10 else { return nil }
        return String(
            format: "· %d:%02d", seconds / 60, seconds % 60
        )
    }

    /// thought 标题（HQ thoughtTitle）：直播「思考中」；
    /// 实测整秒 0「略作思考」、≥1「思考了 7s」；
    /// 历史无秒数「已思考」。
    public static func thoughtTitle(
        live: Bool, seconds: Double?
    ) -> String {
        if live { return "思考中" }
        guard let seconds else { return "已思考" }
        let whole = Int(max(0, seconds))
        return whole == 0
            ? "略作思考"
            : "思考了 \(formatElapsed(whole))"
    }

    /// 落定 oneLine 标题＋meta（HQ oneLineRow）：
    /// 无步走 thoughtTitle；有步有秒「工作了 4:05 ·
    /// 14 步」（整秒<1「略作工作」，步数>1 才缀步数）；
    /// 有步无秒走过去时摘要、步数>1 进 meta。
    /// 失败数进 meta（视图红字「N 失败」）。
    public struct OneLine: Equatable, Sendable {
        public let title: String
        public let meta: String?
        public init(title: String, meta: String?) {
            self.title = title
            self.meta = meta
        }
    }

    public static func oneLine(
        seconds: Double?,
        stepCount: Int,
        failedCount: Int = 0,
        pastSummary: String? = nil
    ) -> OneLine {
        var title: String
        var metaParts: [String] = []
        if stepCount <= 0 {
            title = thoughtTitle(live: false, seconds: seconds)
        } else if let seconds {
            let whole = Int(max(0, seconds).rounded())
            title = whole < 1
                ? "略作工作"
                : "工作了 \(formatElapsed(whole))"
            if stepCount > 1 {
                title += " · \(stepCount) 步"
            }
        } else if let pastSummary, !pastSummary.isEmpty {
            title = pastSummary
            if stepCount > 1 {
                metaParts.append("\(stepCount) 步")
            }
        } else {
            title = stepCount > 1
                ? "工作了 · \(stepCount) 步" : "已工作"
        }
        if failedCount > 0 {
            metaParts.append("\(failedCount) 失败")
        }
        return OneLine(
            title: title,
            meta: metaParts.isEmpty
                ? nil : metaParts.joined(separator: " · ")
        )
    }

    /// 展开卡步截断（HQ）：>12 步只显最后 10，
    /// Show All/Less 切换；≤12 全显、无切换钮。
    public static func visibleStepCount(
        total: Int, showAll: Bool
    ) -> Int {
        total > 12 && !showAll ? 10 : total
    }

    public static func showAllTitle(
        total: Int, showAll: Bool
    ) -> String? {
        guard total > 12 else { return nil }
        return showAll ? "收起" : "显示全部 \(total) 步"
    }
}
