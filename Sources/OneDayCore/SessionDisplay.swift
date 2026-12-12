import Foundation

// 0.42.0 国际化包：旧版钉 zh_CN 的两个固定格式器
// 退役——月日与时刻改走 DisplayDate 同源系统格式
// 器（钉注入 locale），相对日词走目录取词。

/// 「日 + 时刻」单段时间文本（今天/昨天 HH:mm、更早
/// M月d日 HH:mm）：服务端副题、本地副题与 0.17.0 抽
/// 屉单行行尾时间同源同口径，单一实现防三处漂移。
/// 今天/昨天按与 now 的自然日差判（startOfDay 对齐，
/// 与 SidebarGrouping 同口径；不许用 Calendar
/// .isDateInToday——它锚真实系统时钟、忽略注入的
/// now，0.3.6 单测实证）。
private func sessionDayTimeText(
    for date: Date, now: Date, calendar: Calendar,
    locale: Locale = AppLocale.uiLocale,
    dropsTodayPrefix: Bool = false
) -> String {
    let dayDiff = DisplayDate.dayDifference(of: date, now: now, calendar: calendar)
    let time = DisplayDate.timeText(of: date, calendar: calendar, locale: locale)
    // §157 紧凑口径：今天不带日标——行尾只剩 HH:mm，
    // 给标题让宽（抽屉行尾专用，见 LocalThread-
    // Subtitle.compactTimeText）
    if dayDiff == 0, dropsTodayPrefix {
        return time
    }
    let day: String
    switch dayDiff {
    case 0:
        day = L10n.string("今天", locale: locale)
    case 1:
        day = L10n.string("昨天", locale: locale)
    default:
        day = DisplayDate.absoluteDate(of: date, now: now, calendar: calendar, locale: locale)
    }
    return "\(day) \(time)"
}

/// 来源人话标签的目录取词形（0.42.0）：public 的
/// sourceLabel 计算属性保持旧口径不动（单测钉死、
/// 无 locale 入参面），副题函数经本形按注入语言
/// 取词，两处措辞同源（键即旧字面量）
private func sessionSourceLabel(_ source: String?, locale: Locale) -> String {
    switch source?.lowercased() {
    case "api_server": return L10n.string("其他应用", locale: locale)
    case "dashboard": return L10n.string("控制台", locale: locale)
    case "cli": return L10n.string("命令行", locale: locale)
    case "cron", "cron_job", "scheduler": return L10n.string("定时任务", locale: locale)
    default: return L10n.string("服务端", locale: locale)
    }
}

/// 服务端会话的屏上文案（0.3.6 立 §21.4，0.3.7 按卡
/// 16/18 完成标准收紧）：服务端原始命名永不上屏。
/// 0.3.6 的落点（无名时拿「时间＋条数」当标题）被用户
/// 真机纠正否决——时间条数是副信息、不配当标题。收
/// 紧后口径（抽屉/服务端会话页/会话详情/总览/状态屏
/// 同源同轮）：
/// - 标题只有内容名：人话 display_name，或调用方拿
///   得到的首条用户消息摘要（contentTitle）；都没有
///   就「未命名会话」，不许拿时间当标题。
/// - 副题承载全部副信息：时间 · 条数 · 来源人话
///   标签（0.3.8 第 18 条改序：来源退副题末尾、先给
///   时间与条数）。0.6.1 起副题不再写「进行中」：
///   Hermes 不写 ended_at，isActive 恒真、据此标进
///   行中是假数据（用户真机点名），状态只在状态行
///   以可证事实呈现（在线/待审批/联系不上）。
/// - 来源：原始 source 标识一律译成人话标签，未知
///   来源只给「服务端」；原名只留设置详情页元信息组。
/// 标题单管线核心（第 67 条包二，2026-11-15）：全
/// App 标题优先级只此一处实现——本地手改名＞服务
/// 端标题＞本地快照＞首条消息派生＞人话名兜底。旧
/// 两条管线（ServerSession.resolvedTitle 的服务端
/// 段与 DrawerThreadTitle 的本地线程段）自本包起
/// 都是本核心的入参适配：服务端行喂（服务端标题、
/// 派生、人话名），本地线程行喂（手改名、服务端标
/// 题、本地快照），优先级不在各面重写。入参口径：
/// serverTitle 须已清洗（空串归 nil，见 cleaned-
/// ServerTitle）；localSnapshot 原样直通（旧本地段
/// 末位回落逐字不变、空串也不改道派生）。
public enum SessionTitlePipeline {
    public static func resolve(
        manualLocalTitle: String?,
        serverTitle: String?,
        localSnapshotTitle: String?,
        derivedTitle: String?,
        humanFallback: String
    ) -> String {
        if let manualLocalTitle {
            return manualLocalTitle
        }
        // Hermes 标题员/短语员等辅助会话会把 system prompt
        // 写进 title 或首条 user——客户端壳层丢弃，不落人话标题
        if let serverTitle = SessionTitleSanitizer.usableTitle(serverTitle) {
            return serverTitle
        }
        // 本地快照原样直通（管线头注既定口径）：旧本
        // 地段末位回落逐字不变、空串也不改道派生；
        // 消毒只管服务端段（标题员提示词泄漏面）
        if let localSnapshotTitle {
            return localSnapshotTitle
        }
        if let derivedTitle = SessionTitleSanitizer.usableTitle(derivedTitle) {
            return derivedTitle
        }
        return humanFallback
    }
}

/// 识别 Hermes 内部辅助会话泄漏到标题位的提示词，
/// 供标题管线与中枢工作列表共用（不改 Hermes 本体）。
public enum SessionTitleSanitizer: Sendable {
    public static func looksLikeInternalPrompt(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        // 内部常量／管道标签当标题（如 feed_const）——
        // 真机常见「OneDay 动态报社宪法 (feed_const…」
        // 夹在标题中间，不能只认整串／前缀
        if lower == "feed_const"
            || lower.hasPrefix("feed_const ")
            || lower.hasPrefix("feed_const:")
            || lower.hasPrefix("feed_const：")
            || lower.contains("feed_const") {
            return true
        }
        // 产品壳系统任务名（动态报社／点子生成器／会话
        // 摘要器等）：工作台只留用户任务，这些不进流水
        if trimmed.contains("动态报社")
            || trimmed.contains("点子生成器")
            || trimmed.contains("会话摘要器")
            || trimmed.contains("标题员")
            || trimmed.contains("短语员") {
            return true
        }
        if trimmed.hasPrefix("你是一个") {
            return trimmed.contains("员")
                || trimmed.contains("助手")
                || trimmed.contains("下面给你")
        }
        // 「你是 OneDay…」「你是 Hermes…」产品壳提示
        // （标题员消毒漏网：不以「一个…员」起句）
        if trimmed.hasPrefix("你是") {
            let rest = trimmed.dropFirst(2)
                .trimmingCharacters(in: .whitespaces)
            let head = rest.prefix(32)
            if head.contains("OneDay") || head.contains("Hermes")
                || head.contains("有天") || head.lowercased().hasPrefix("hodie")
                || head.contains("一天") || head.contains("助手")
                || head.contains("智能体") || head.contains("Agent")
                || head.contains("点子") || head.contains("摘要")
                || head.lowercased().hasPrefix("oneday")
                || head.lowercased().hasPrefix("hermes") {
                return true
            }
        }
        // 「OneDay xxx宪法／生成器…」无「你是」前缀的壳标题
        if trimmed.hasPrefix("有天 ") || lower.hasPrefix("hodie ") || lower.hasPrefix("oneday") {
            if trimmed.contains("宪法")
                || trimmed.contains("生成器")
                || trimmed.contains("摘要")
                || trimmed.contains("调研")
                || trimmed.contains("(") {
                return true
            }
        }
        return lower.hasPrefix("you are a ")
            || lower.hasPrefix("you are an ")
            || lower.hasPrefix("you are oneday")
            || lower.hasPrefix("you are hodie")
            || lower.hasPrefix("you are hermes")
    }

    /// 路径形判定（可见漏出修复，2026-12-02，审
    /// 计 L6）：CLI/Hermes 侧会话常以 cwd 为题
    /// （如 `/Users/…/build/oneday-deploy291`），
    /// 不是内容名、不许进标题位。判定口径与活动
    /// 面 ActivityRunTitle.isPathLike（活动改造分
    /// 支）逐项同源——两分支合并后须收敛为一处
    /// 实现，不许漂移：以 `/`、`~/`、`file://`
    /// 起头恒判路径；否则须是无空白单串、含 `/`，
    /// 且（首段为已知根目录名／含 build、Sources、
    /// src 段／末段带扩展名点号）任一成立
    public static func isPathShapedTitle(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("/")
            || trimmed.hasPrefix("~/")
            || trimmed.hasPrefix("file://") {
            return true
        }
        if trimmed.contains(" ") || trimmed.contains("\n") {
            return false
        }
        guard trimmed.contains("/") else { return false }
        let segments = trimmed.split(separator: "/")
        let knownRoots: Set<String> = [
            "Users", "home", "opt", "var", "tmp", "Volumes",
            "usr", "etc", "private",
        ]
        if let first = segments.first,
           knownRoots.contains(String(first)) {
            return true
        }
        if segments.contains("build")
            || segments.contains("Sources")
            || segments.contains("src") {
            return true
        }
        if let last = segments.last,
           last.contains("."), !last.hasPrefix(".") {
            return true
        }
        return false
    }

    public static func usableTitle(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !looksLikeInternalPrompt(trimmed) else { return nil }
        // 路径形（cwd 当标题）不是内容名，拒收、
        // 回落下一层（派生/人话名/未命名）
        guard !isPathShapedTitle(trimmed) else { return nil }
        return trimmed
    }

    /// Hermes 标题员/短语员等辅助会话：标题或首条
    /// user 是提示词壳。消毒后会落成「未命名会话」，
    /// 必须整行剔除，不许以未命名壳留在工作流水。
    public static func isInternalHelperSession(
        serverTitle: String?,
        firstUserMessage: String?
    ) -> Bool {
        looksLikeInternalPrompt(serverTitle ?? "")
            || looksLikeInternalPrompt(firstUserMessage ?? "")
    }
}

public extension ServerSession {
    /// 来源的人话标签（原始标识不上屏）
    var sourceLabel: String {
        sourceLabel(locale: AppLocale.uiLocale)
    }

    /// 来源标签的目录取词形（0.42.1 国际化长尾包）：
    /// 与文件内私有 sessionSourceLabel 同表同键（副
    /// 题函数早已走该形），两处措辞恒同源。0.4.1 第
    /// 10 修口径在此表：api_server 不说「API 接口」
    /// （未翻译的实现口径，用户点名）——经接口从别
    /// 的应用/设备开的会话，人话说「其他应用」；
    /// ServerLabels.platformName 的同名词是平台管理
    /// 面口径（命名服务端组件本身）、不在此列
    func sourceLabel(locale: Locale) -> String {
        sessionSourceLabel(source, locale: locale)
    }

    /// display_name 是否人话标题：非空、且不是标识符
    /// 形态（纯 ASCII 单 token、字母数字下划线组成、
    /// 字母开头——如 api_server 一类实体名）
    var hasHumanName: Bool {
        guard let raw = displayName else { return false }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        let identifierShaped = name.unicodeScalars.allSatisfy {
            $0.isASCII
                && (CharacterSet.alphanumerics.contains($0) || $0 == "_")
        } && name.first?.isLetter == true
        return !identifierShaped
    }

    /// 人话标题：只有内容名——人话 display_name 优先；
    /// 无内容可名时「未命名会话」（时间条数在副题，
    /// 不许当标题，0.3.7 卡 18 钉死）。
    var humanTitle: String {
        humanTitle(locale: AppLocale.uiLocale)
    }

    /// 人话标题的目录取词形（0.42.1 国际化长尾包）：
    /// display_name 是内容原样直通不译，只「未命名
    /// 会话」兜底词走目录
    func humanTitle(locale: Locale) -> String {
        if hasHumanName, let raw = displayName {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return L10n.string("未命名会话", locale: locale)
    }

    /// 内容总结标题：首条用户消息摘要（详情页等已拉
    /// 到消息的调用方用）优先于 display_name 之外的
    /// 一切；摘要为空回落 humanTitle。0.18.0 起本方
    /// 法降为 resolvedTitle 的回落层（服务端标题在
    /// 其上），单独调用的口径不变。
    func contentTitle(
        firstUserMessage: String?,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        if let summary = Self.contentSummaryTitle(firstUserMessage) {
            return summary
        }
        return humanTitle(locale: locale)
    }

    /// 服务端标题清洗值：title 字段去首尾空白、空串
    /// 归 nil（标题来源分层看 titleSource）
    var cleanedServerTitle: String? {
        guard let raw = serverTitle else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 是否已有服务端标题（user/llm/derived 任一）——
    /// 有则本地派生不再是标题来源（SessionTitle-
    /// Resolver 据此跳过无谓的消息拉取）
    var hasServerTitle: Bool { cleanedServerTitle != nil }

    /// 是否已有**可用**服务端标题：提示词壳不算——
    /// 仍要拉首条 user 做派生，或整行当辅助会话剔除
    var hasUsableServerTitle: Bool {
        SessionTitleSanitizer.usableTitle(cleanedServerTitle) != nil
    }

    /// 是否 Hermes 内部辅助会话（标题员/短语员等）
    func isInternalHelperSession(
        firstUserMessage: String? = nil
    ) -> Bool {
        SessionTitleSanitizer.isInternalHelperSession(
            serverTitle: cleanedServerTitle,
            firstUserMessage: firstUserMessage
        )
    }

    /// 统一标题管线（0.18.0，旁聊立项档专题二方案
    /// 序①；抽屉行/管理页行/会话页标题全 App 同源）：
    /// 手动改名（title_source=user 的服务端标题）＞
    /// llm 标题 ＞ derived 占位（三者同存于 title 字
    /// 段、按 titleSource 区分，本层只认字段在场）＞
    /// 本地派生（首条消息摘要，contentTitle）＞
    /// display_name 人话名 ＞「未命名会话」。
    /// 红线：任一层不许拿空串或 id 前缀充标题；Qwen
    /// 会话的 llm 升级被 vLLM 拒后 title 为空——按本
    /// 管线落本地派生/未命名，派生摘要只是回落、不
    /// 冒充 AI 名（来源以 titleSource 为据可查）。
    func resolvedTitle(
        firstUserMessage: String?,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        // 第 67 条包二：优先级走单管线核心，本方法
        // 只做服务端行入参适配（派生与人话名同旧
        // contentTitle 两层）
        SessionTitlePipeline.resolve(
            manualLocalTitle: nil,
            serverTitle: cleanedServerTitle,
            localSnapshotTitle: nil,
            derivedTitle: Self.contentSummaryTitle(
                firstUserMessage
            ),
            humanFallback: humanTitle(locale: locale)
        )
    }

    /// 首条用户消息 → 单行摘要：取首个非空行、压平
    /// 空白、剥行首 Markdown 标记，超 24 字截断加省略号。
    /// 空/纯空白返回 nil（调用方回落未命名会话）。
    /// 可见漏出修复（2026-12-02，审计 L7）：派生前
    /// 先过 user 规范化（SessionHistoryImport.
    /// normalizedUserContent）——线格式首行可能是
    /// 本机上下文块/提及指令头/引用块头等脚手架，
    /// 不许直接当标题；规范化后取干净正文首行，
    /// 纯脚手架消息（纯引用发送等）派生不出标题、
    /// 回落未命名
    static func contentSummaryTitle(_ message: String?) -> String? {
        guard let message else { return nil }
        let normalized = SessionHistoryImport
            .normalizedUserContent(message).text
        let firstLine = normalized
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard var line = firstLine else { return nil }
        // 剥行首标记（标题/引用/列表符），只剥一层语义
        while let first = line.first, "#>-*•".contains(first) {
            line.removeFirst()
            line = line.trimmingCharacters(in: .whitespaces)
        }
        // 压平内部连续空白
        let collapsed = line
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        // 辅助会话 prompt 不作派生标题（完整句与截断前缀都拦）
        if SessionTitleSanitizer.looksLikeInternalPrompt(collapsed) {
            return nil
        }
        if collapsed.count > 24 {
            return String(collapsed.prefix(24)) + "…"
        }
        return collapsed
    }

    /// 人话副题：时间 · 条数 · 来源标签——
    /// 0.3.6 当标题用的「时间＋条数」自 0.3.7 起只活
    /// 在这里；0.3.8 第 18 条把来源从首位移到末尾
    /// （出处信息垫后）；0.6.1 起不写状态段（见文件
    /// 头注：ended_at 缺失使「进行中」成假数据）。
    /// 今天/昨天按与 now 的自然日差判（startOfDay 对
    /// 齐，与 SidebarGrouping 同口径；不许用
    /// Calendar.isDateInToday——它锚真实系统时钟、忽
    /// 略注入的 now，0.3.6 单测实证）。
    func humanSubtitle(
        now: Date, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        var parts: [String] = []
        if let date = startedDate {
            parts.append(
                sessionDayTimeText(for: date, now: now, calendar: calendar, locale: locale)
            )
        }
        if let messageCount {
            parts.append(L10n.format("%lld 条", locale: locale, messageCount))
        }
        parts.append(sessionSourceLabel(source, locale: locale))
        return parts.joined(separator: " · ")
    }

    /// 单行行尾时间（0.17.0 抽屉名单单行化）：只给时
    /// 间段（与副题首段逐字一致），条数/来源不上行；
    /// 无开始时间返回 nil（行尾留空，不编造）
    func listTimeText(
        now: Date, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> String? {
        guard let date = startedDate else { return nil }
        return sessionDayTimeText(for: date, now: now, calendar: calendar, locale: locale)
    }

    /// 首条用户消息（0.6.1 立、0.18.0 降为回落层素
    /// 材）：服务端标题（title 字段）已直达后，本值
    /// 只在服务端无标题时作本地派生（resolvedTitle
    /// 的回落层）——按需拉单会话消息取首条 user 内容。
    /// 取数组序首条 role=user 且去空白后非空者（接口
    /// 返回即时序）；调用方负责请求预算与缓存，不许
    /// 逐行无界拉取。
    static func firstUserMessage(in messages: [SessionMessage]) -> String? {
        for message in messages where message.role.lowercased() == "user" {
            let content = message.content
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty { return message.content }
        }
        return nil
    }
}

/// 本地会话副题（0.3.8 第 19 条：抽屉名单全员两行制，
/// 本地会话与服务端会话同行型）：时间 · 条数。时间口
/// 径与服务端副题同源（今天/昨天 HH:mm、更早 M月d日）。
public enum LocalThreadSubtitle {
    public static func text(
        updatedAt: Date, messageCount: Int,
        now: Date, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        var parts = [
            sessionDayTimeText(for: updatedAt, now: now, calendar: calendar, locale: locale)
        ]
        if messageCount > 0 {
            parts.append(L10n.format("%lld 条", locale: locale, messageCount))
        }
        return parts.joined(separator: " · ")
    }

    /// 单行行尾时间（0.17.0 抽屉名单单行化）：只有时
    /// 间段、条数不上行（与 text() 首段逐字一致）
    public static func timeText(
        updatedAt: Date,
        now: Date, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        sessionDayTimeText(for: updatedAt, now: now, calendar: calendar, locale: locale)
    }

    /// 抽屉行尾紧凑时间（§157，用户 2026-11-11 21:01
    /// 补充方案④）：今天只给 HH:mm（「19:43」），不
    /// 再让「今天」二字与标题争宽；跨日沿现行相对日
    /// 期规则收敛——昨天仍「昨天 HH:mm」、更早仍绝
    /// 对日期＋时间，与 timeText 只差今天一段。只许
    /// 抽屉会话行消费，管理页等其余面仍走 timeText
    public static func compactTimeText(
        updatedAt: Date,
        now: Date, calendar: Calendar = .current,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        sessionDayTimeText(
            for: updatedAt, now: now, calendar: calendar,
            locale: locale, dropsTodayPrefix: true
        )
    }
}

/// 抽屉旁聊区行显过滤（0.19.0 返工，用户 2026-11-09
/// 22:45 口径纠正）：抽屉只留**用户本人在 App 里开
/// 的旁聊**；Hermes 内部的 worker/kanban 会话、验收
/// 测试会话、微信/TG 等外部平台通道进来的会话一律
/// 不进抽屉（它们仍在「全部对话」页全量可见）。
///
/// 2026-11-09 只读实查（生产 state.db，28 条会话）
/// 的字段事实：
/// - source=kanban 共 9 条（origin.platform=local、
///   user_id=uid:10000），全是 P3TEST/SPIKE 验收任
///   务会话——字段可分，本函数按 source 直接撤；
/// - source=api_server 共 19 条（user_id=api、
///   origin.platform=api_server），与用户经 App 续
///   聊的会话元数据完全同构、不可逐条分——但用户
///   在 App 里新建的旁聊根本不产生服务端行（本地
///   线程 serverSessionID 恒 nil，见 ChatThread 注），
///   故抽屉名单本体收敛为本地线程即无误伤；服务端
///   会话只经本地线程的关联 id 间接出现，本函数管
///   的就是这条关联的来源判定；
/// - 平台来源（whatsapp/telegram/feishu 等）现存为
///   零，Hermes 启用通道数为零（旁聊立项档实查）；
///   一旦出现，source 即平台名，按「非用户通道」
///   撤——用户通道集合只认 api_server/api/dashboard
///   /web 四值，其余非空 source 一律撤。
///
/// 输入是本地线程的呈现判定：isMainThread（钦定主
/// 线，由导航组「主线聊天」行覆盖）、isLocally-
/// Archived（本地归档位，管理页已归档段管）、
/// linkedSource（关联服务端会话的 source；无关联
/// 或服务端数据未拉到时为 nil——nil 恒放行，不因
/// 服务端不可达藏掉本人旁聊）。
public enum DrawerSideChatFilter {
    /// 用户通道来源集合（App API 与控制台）：除此
    /// 之外的非空 source（kanban/平台/其他内部来源）
    /// 一律判撤。0.36.29 起本集合的单一真源收敛为
    /// SessionSources.userChannels（频道规格 §2 施
    /// 工约束：分类规则的系统源判定与本过滤同源、
    /// 防漂移）——此处只留引用，本体值一字不变
    public static let userChannelSources: Set<String> =
        SessionSources.userChannels

    public static func threadListed(
        isMainThread: Bool,
        isLocallyArchived: Bool,
        linkedSource: String?,
        linkedSessionID: String? = nil
    ) -> Bool {
        if isMainThread || isLocallyArchived { return false }
        guard let linkedSource, !linkedSource.isEmpty else {
            return true
        }
        if userChannelSources.contains(linkedSource) {
            return true
        }
        // canonical 本地会话首轮后 source=local
        // （2026-12-12 真机实锤）：id 形态双认才放行，
        // kanban 回落 local 不借此进抽屉
        if let linkedSessionID,
           SessionSources.isCanonicalLocalSession(
               id: linkedSessionID, source: linkedSource
           ) {
            return true
        }
        return false
    }
}

/// 抽屉旁聊区「未收养」行（2026-11-13 P2 真机判红
/// 修复）：出生证明在服务端、本地尚无线程的「我的
/// 对话」会话——AI 经伴生门面自开的旁聊（R3b，
/// oneday-ai- 前缀）与本地线程已删的 App 铸旁聊
/// （R3，oneday-side- 前缀）。0.50.28 的断点：分类
/// 器 R3b 已把它们现算进 .mine，但全仓只有全部对
/// 话页消费 .mine 筐；抽屉旁聊区行源是纯本地线程
/// （@Query ChatThread），这类会话没人点达就永不
/// 物化本地线程、抽屉永不显（用户在主线让 AI 开了
/// 「爱的定义」，回话说已建、抽屉里找不到）。
///
/// 本函数是呈现层现算（不落库、不物化）：入参两路
/// 拉取并集——全量目录（catalog，与管理页同源）＋
/// 抽屉开时刚拉的第一页（latestPage，新鲜度优先、
/// 同 id 覆盖目录旧值：目录冷缓存只补拉一轮，刚建
/// 的会话可能只在第一页里）；逐条过 SessionClassifier
/// 只收 .mine，再剔已关联本地线程者（那些由本地行
/// 承载，重复出即双行）。点行走既有续聊通道导入收
/// 养（pendingChatSessionID，与回响卡/管理页同路），
/// 收养后 linked 集变化、本行现算自动消失。
public enum DrawerUnadoptedSideChats {
    /// 活动时间：已结束取结束时间、否则开始时间；
    /// 两者皆无为 nil（排序垫底、行尾不编造时间）
    public static func activityDate(of session: ServerSession) -> Date? {
        session.endedDate ?? session.startedDate
    }

    /// 未收养行集：并集去重（latestPage 覆盖）→ 分
    /// 类 .mine → 剔已关联 → 活动时间倒序（无日期
    /// 垫底；同刻保并集原序——目录序在前、第一页新
    /// 增序在后）
    public static func sessions(
        catalog: [ServerSession],
        latestPage: [ServerSession],
        mainServerSessionID: String?,
        linkedThreadSessionIDs: Set<String>
    ) -> [ServerSession] {
        var byID: [String: ServerSession] = [:]
        var order: [String] = []
        for session in catalog + latestPage {
            if byID[session.id] == nil {
                order.append(session.id)
            }
            byID[session.id] = session
        }
        var picked: [(index: Int, session: ServerSession)] = []
        for (index, id) in order.enumerated() {
            guard let session = byID[id],
                  !linkedThreadSessionIDs.contains(id) else { continue }
            let layer = SessionClassifier.classify(
                session: session,
                mainServerSessionID: mainServerSessionID,
                linkedThreadSessionIDs: linkedThreadSessionIDs
            )
            if layer == .mine {
                picked.append((index, session))
            }
        }
        return picked
            .sorted { lhs, rhs in
                let lDate = activityDate(of: lhs.session)
                let rDate = activityDate(of: rhs.session)
                switch (lDate, rDate) {
                case let (l?, r?):
                    if l != r { return l > r }
                    return lhs.index < rhs.index
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): return lhs.index < rhs.index
                }
            }
            .map(\.session)
    }
}
