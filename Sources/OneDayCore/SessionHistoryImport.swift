import Foundation

/// 服务端会话历史 → 本地线程的导入口径（0.4.0，审计
/// §3.4）：点服务端会话进聊天页续聊时，GET
/// /api/sessions/{id}/messages 拉回的消息先过本过滤
/// 才落本地线程。
///
/// 口径：只取 user／assistant 且正文非空（去首尾空白
/// 后非空）的消息、保持服务端原序；工具／系统消息不
/// 进本地线程——它们既不作聊天气泡渲染、也不进发送
/// 时的上下文重放（原文查看走「会话信息」页的工具调用
/// 摘要行＋DisclosureGroup，不在此处落盘）。
public enum SessionHistoryImport {
    // Hermes 0.23.5 session_rules/turns.py。固定控制帧按全文识别，普通引用保留。
    private static let recoveryMessages: Set<String> = [
        "[System: The previous response was cut off by a network error mid-stream — a transport interruption, NOT a change in your capabilities. Your tools are still fully available; call them as normal and ignore any earlier claim that you lack tool access. Continue the task from where you left off. Do not restart or repeat prior text.]",
        "[System: Your previous response was truncated by the output length limit. Continue exactly where you left off. Do not restart or repeat prior text. Finish the answer directly.]",
        "[System: The previous response was cut off by a network error mid-stream. Continue exactly where you left off. Do not restart or repeat prior text. Finish the answer directly.]",
        "[System: Your previous response contained only internal reasoning and never produced a visible answer or tool call. Do not keep thinking. Produce your final answer as plain text now (or make the tool call you were planning).]",
        "[System: Continue now. Execute the required tool calls and only send your final answer after completing the task.]",
        "[System: Your previous message ended the turn with a fragment that is not a usable answer. If the task is unfinished, continue it and then give the complete answer. If that fragment WAS your complete answer, send it again exactly as before.]",
        "Your previous turn indicated a tool call but none was included. Do not narrate a plan or restate intent — issue the actual tool call now to continue the task.",
        "You just executed tool calls but returned an empty response. Please process the tool results above and continue with the task.",
    ]

    public static func isRecoveryEnvelope(role: String, content: String) -> Bool {
        guard role == "user", let first = content.first(where: { !$0.isWhitespace }),
              first == "[" || first == "Y" else { return false }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if recoveryMessages.contains(text) { return true }
        if text.hasPrefix("[System:"), text.hasSuffix("]") {
            return text.hasPrefix("[System: Your previous tool call ")
                || text.hasPrefix("[System: The active model for this chat has changed to ")
                || text.hasPrefix("[System: This conversation is now being answered on a different interface: ")
                || text.hasPrefix("[System: The skills available in this conversation changed after its system prompt was built.")
        }
        return text.hasPrefix("[CONTEXT COMPACTION — REFERENCE ONLY] Earlier turns were compacted")
            || text.hasPrefix("[Your active task list was preserved across context compression]\n")
    }

    public static func isVisibleMessage(_ message: SessionMessage) -> Bool {
        message.displayKind != "hidden" && !isRecoveryEnvelope(role: message.role, content: message.content)
    }

    /// 忙时转向行（display_kind=steer）：轮内注入的
    /// user 行，正文带服务端标记包装——导入/补缺不
    /// 当普通用户条目（本地转向气泡已在场，导入会
    /// 双份且露标记原文）；落定段提取单独认它不截段
    public static func isSteerRow(_ message: SessionMessage) -> Bool {
        message.role == "user" && message.displayKind == "steer"
    }

    /// 重叠分页/重放出现同一行时只保留最新投影，保持首次出现的位置。
    public static func visibleTranscript(_ messages: [SessionMessage]) -> [SessionMessage] {
        var rows: [SessionMessage] = []
        var positions: [Double: Int] = [:]
        for message in messages {
            if message.id > 0, let index = positions[message.id] {
                rows[index] = message
            } else {
                if message.id > 0 { positions[message.id] = rows.count }
                rows.append(message)
            }
        }
        return rows.filter(isVisibleMessage)
    }

    /// 一条可导入消息（角色／正文／服务端时间戳换算的日期）
    public struct Entry: Equatable, Sendable {
        public let role: String
        public let content: String
        public let date: Date?

        public init(role: String, content: String, date: Date?) {
            self.role = role
            self.content = content
            self.date = date
        }
    }

    public static func importableEntries(
        from messages: [SessionMessage]
    ) -> [Entry] {
        visibleTranscript(messages).compactMap { message in
            guard !isSteerRow(message), message.displayKind != "failed_turn",
                  message.role == "user" || message.role == "assistant",
                  !message.content.trimmingCharacters(
                      in: .whitespacesAndNewlines
                  ).isEmpty
            else { return nil }
            return Entry(
                role: message.role,
                content: message.content,
                date: message.date
            )
        }
    }

    /// 富内容导入项（0.8.0，P1）：普通消息（正文已剥
    /// 图片附件标记、路径单列）与工具卡（role="tool"）
    /// 按服务端原序混排；过滤门与旧口径同：正文空且无
    /// 图的消息不进线程（其工具调用已成卡，不丢）
    public struct RichItem: Sendable {
        public let role: String
        public let content: String
        public let date: Date?
        public let imagePaths: [String]
        public let toolCard: ToolCard?
        /// Keep the original turn across filtering of already-cached user
        /// messages. Neither row is the tool's own reaction coordinate.
        public let toolTurnRowID: Int?
        public let toolSourceRowID: Int?
        /// 0.46.1（§116）：user 消息展开块里剥出的非图
        /// 片附件路径（呈现走用户气泡文件牌）；助手消
        /// 息恒空（其文件引用由正文探测出牌，旧口径）
        public let fileRefs: [String]
        /// 台账 187：服务端行 id（SessionMessage.id 的
        /// 整数形）——落盘钉进 ChatEntry.serverRowID
        /// 作反应寻址坐标；工具卡项与异常 id 恒 nil。
        /// 不进回补指纹（指纹口径一字不动）
        public let serverRowID: Int?
        /// 台账 187：服务端反应全集——落盘覆写条目
        /// 镜像（服务端唯一真源）；工具卡项恒空
        public let reactions: [MessageReaction]
        /// 总表 203／§441：选择框载荷——不进条目本
        /// 体（v1 瞬态覆盖层口径），由导入侧按尾位规
        /// 则播种覆盖层；工具卡项恒 nil
        public let options: MessageOptions?
        /// 0.51.2：凭据请求结构化块——与 options 同
        /// 式不进条目本体，由导入侧全量按行播种覆
        /// 盖层（凭据卡是行内历史构件、不走尾位规
        /// 则）；工具卡项恒 nil
        public let vaultRequest: MessageVaultRequest?
        /// 收敛包（2026-11-24，P3-1）：user 消息正文
        /// 首引用块拆出的引用槽位——落盘回填 Chat-
        /// Entry.quoteRole/quoteContent，正文只存干
        /// 净正文；非 user 项与无引用项恒 nil
        public let quote: MessageQuote?
        /// 可见漏出修复包（2026-12-02，审计 L2）：
        /// user 消息正文首来源引用块拆出的槽位——
        /// 落盘回填 ChatEntry 的来源引用字段组，正
        /// 文只存干净正文；与 quote 同槽互斥；非
        /// user 项与无来源引用项恒 nil
        public let sourceQuote: SourceQuote?
        /// 公开思考按步骤挂到首个工具或该步骤的正文，不在同轮重复。
        public let reasoning: String?
        /// 客户端 submission_id（历史行带才有）：
        /// 尾读未钉条目按此认领一次、认领即钉行号
        public let submissionID: String?
        public let isSteer: Bool

        public init(
            role: String, content: String, date: Date?,
            imagePaths: [String], toolCard: ToolCard?,
            fileRefs: [String] = [],
            serverRowID: Int? = nil,
            reactions: [MessageReaction] = [],
            options: MessageOptions? = nil,
            vaultRequest: MessageVaultRequest? = nil,
            quote: MessageQuote? = nil,
            sourceQuote: SourceQuote? = nil,
            reasoning: String? = nil,
            submissionID: String? = nil, isSteer: Bool = false,
            toolTurnRowID: Int? = nil, toolSourceRowID: Int? = nil
        ) {
            self.role = role
            self.content = content
            self.date = date
            self.imagePaths = imagePaths
            self.toolCard = toolCard
            self.toolTurnRowID = toolTurnRowID
            self.toolSourceRowID = toolSourceRowID
            self.fileRefs = fileRefs
            self.serverRowID = serverRowID
            self.reactions = reactions
            self.options = options
            self.vaultRequest = vaultRequest
            self.quote = quote
            self.sourceQuote = sourceQuote
            self.reasoning = reasoning
            self.submissionID = submissionID
            self.isSteer = isSteer
        }
    }

    /// user 消息规范化（0.46.1，§116 单点）：网关展开
    /// 块（AttachedContextRef）与图片标记（Attached
    /// ImageRef）一并剥离，还原（干净正文，图片路径，
    /// 文件路径）。收敛包（2026-11-24）补第三种剥离：
    /// 正文首的引用块（MessageQuote 线格式）拆回引用
    /// 槽位（quote），不再混在正文里。导入、对账补
    /// 缺、对账判同三处同走本口径，不许各写一份。
    /// 带外通道包（2026-12-02）补第四种剥离：本机实
    /// 时上下文块（DeviceContextBlock）——旧口径注
    /// 入器把时间/位置/日历/提醒方括号块拼进正文发
    /// 出、服务端原样落档的存量形态；新发送已改走
    /// runs 的 instructions 带外通道、正文只剩原
    /// 话，存量带块行在此剥净（判同随之成立、不再
    /// 补出双份，见 RunTranscriptSettle 配对口径）
    /// 可见漏出修复包（2026-12-02，审计 L1/L2）补
    /// 第五、六种：提及指令头（MentionDirective-
    /// Header，旁聊房间头/@全员/@点名头拼在正文
    /// 首）整行剥离；来源引用块（SourceQuote 线格
    /// 式，点子/文件/动态/目标整块载荷拼在正文首）
    /// 拆回来源引用槽位（sourceQuote）——两者此前
    /// 无解回，带头/带块行与本地原话配对永不成立、
    /// 被 heal 补成带脚手架的重复气泡
    public struct NormalizedUserContent: Equatable, Sendable {
        public let text: String
        public let imagePaths: [String]
        public let fileRefs: [String]
        /// 收敛包（2026-11-24，P3-1）：正文首引用块
        /// 拆出的引用槽位——与正文分开走，不再让
        /// 「[引用 …]」线格式原文混进正文；无引用
        /// 恒 nil
        public let quote: MessageQuote?
        /// 可见漏出修复包（2026-12-02，审计 L2）：
        /// 正文首来源引用块拆出的槽位——与 quote
        /// 同槽互斥（一发送至多一种引用，发送舱纪
        /// 律）；无来源引用恒 nil
        public let sourceQuote: SourceQuote?

        public init(
            text: String, imagePaths: [String], fileRefs: [String],
            quote: MessageQuote? = nil,
            sourceQuote: SourceQuote? = nil
        ) {
            self.text = text
            self.imagePaths = imagePaths
            self.fileRefs = fileRefs
            self.quote = quote
            self.sourceQuote = sourceQuote
        }

        /// 附件路径全集（图片＋文件）——判同的路径集口径
        public var allPaths: [String] { imagePaths + fileRefs }
    }

    /// Hermes 保存多模态输入时为每张图写一个占位行。只消费有附件佐证的尾行，
    /// 保留用户在普通文本、引用或代码中书写的相同字样。
    public static func removingImagePlaceholders(_ text: String, imageCount: Int) -> String {
        guard imageCount > 0, text.contains("[") else { return text }
        let markers: Set<String> = ["[screenshot]", "[screenshot detail=low]",
            "[screenshot detail=high]", "[screenshot detail=auto]", "[image]"]
        var cleaned = text
        for _ in 0..<imageCount {
            let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            let line = trimmed.split(separator: "\n", omittingEmptySubsequences: false).last
            guard let line, markers.contains(line.trimmingCharacters(in: .whitespacesAndNewlines)) else { break }
            cleaned = String(trimmed.dropLast(line.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    public static func normalizedUserContent(
        _ content: String, knownQuoteTexts: Set<String> = []
    ) -> NormalizedUserContent {
        // 本机上下文块先剥（脚手架恒在正文首或引用块
        // 之后，剥离函数按行扫描、位置无关；无块原文
        // 直通，不影响其余剥离的输入）；提及指令头
        // 紧随其后剥（恒在正文最首、整行完整才剥）
        let attached = AttachedContextRef.parse(
            MentionDirectiveHeader.stripping(from:
                DeviceContextBlock.stripping(from: content)
            )
        )
        let imageParsed = AttachedImageRef.parse(attached.text)
        var imagePaths = attached.imagePaths
        for path in imageParsed.paths
        where !imagePaths.contains(path) {
            imagePaths.append(path)
        }
        // 收敛包（2026-11-24，P3-1）：引用块是第三种
        // 脚手架——发送时由 MessageQuote.outgoing-
        // Content 拼在线格式首、落服务端历史后随回
        // 流进来；在此拆回（正文，引用槽位），不许
        // 再让线格式原文混进正文直进气泡
        let body = removingImagePlaceholders(imageParsed.text, imageCount: imagePaths.count)
        if let parsed = MessageQuote.parse(
            wireContent: body,
            knownQuoteTexts: knownQuoteTexts
        ) {
            return NormalizedUserContent(
                text: parsed.body,
                imagePaths: imagePaths,
                fileRefs: attached.fileRefs,
                quote: parsed.quote
            )
        }
        // 可见漏出修复包（2026-12-02，审计 L2）：来
        // 源引用块是第六种脚手架——发送时由 Source-
        // Quote.outgoingContent 拼在线格式首，与消息
        // 引用同槽互斥（消息引用不命中才试本族）；
        // 在此拆回（正文，来源引用槽位）
        if let sourceParsed = SourceQuote.parse(
            wireContent: body
        ) {
            return NormalizedUserContent(
                text: sourceParsed.body,
                imagePaths: imagePaths,
                fileRefs: attached.fileRefs,
                sourceQuote: sourceParsed.quote
            )
        }
        return NormalizedUserContent(
            text: body,
            imagePaths: imagePaths,
            fileRefs: attached.fileRefs
        )
    }

    /// 服务端行 id 的整数形（台账 187）：id 是 JSON 数
    /// （Double 承载）——整数且为正才成钉桩；0/负/小数
    /// 是异常数据，宁可不钉（不可反应）也不钉错行
    private static func serverRowID(
        of message: SessionMessage
    ) -> Int? {
        guard message.id > 0 else { return nil }
        return Int(exactly: message.id)
    }

    /// 工具卡紧跟发起它的消息。按有序项定位，避免不同轮复用调用 ID 时串线。
    /// 同一步的多个工具共用一次思考。转向消息不结束本轮。
    static func reasoningByItem(_ items: [RichHistoryItem]) -> [Int: String] {
        var result: [Int: String] = [:]
        var summaries: [String] = []
        var firstVisible: Int?
        var firstThought: Int?
        var sourceIsAssistant = false

        func flush(beforeTool tool: Int? = nil) {
            if let index = tool ?? firstVisible ?? firstThought, !summaries.isEmpty {
                result[index] = summaries.joined(separator: "\n\n")
            }
            summaries.removeAll(keepingCapacity: true)
            firstVisible = nil
            firstThought = nil
        }

        for (index, item) in items.enumerated() {
            switch item {
            case .message(let message):
                if message.displayKind == "failed_turn" {
                    flush()
                    sourceIsAssistant = false
                    continue
                }
                sourceIsAssistant = message.role == "assistant" && message.displayKind != "hidden"
                if message.role == "user", !isSteerRow(message) { flush() }
                guard sourceIsAssistant else { continue }
                let thought = (message.reasoningContent ?? message.reasoning ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !thought.isEmpty {
                    summaries.append(thought)
                    if firstThought == nil, serverRowID(of: message) != nil { firstThought = index }
                }
                if firstVisible == nil, serverRowID(of: message) != nil,
                   !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !message.attachments.isEmpty {
                    firstVisible = index
                }
            case .toolCard:
                if sourceIsAssistant { flush(beforeTool: index) }
            }
        }
        flush()
        return result
    }

    public static func richItems(
        from messages: [SessionMessage]
    ) -> [RichItem] {
        // 收敛包：引用拆解的校验集＝本批消息的呈现正
        // 文集——被引消息多半同批在场，拆解可据实校
        // 验切点（MessageQuote.parse 的歧义口径）
        // 保留失败边界划分步骤，错误文本不参与引用识别、正文或工具呈现。
        let messages = visibleTranscript(messages)
        let knownQuoteTexts = Set(messages.lazy.filter { $0.displayKind != "failed_turn" }.map { message in
            message.role == "user"
                ? normalizedUserContent(message.content).text
                : AttachedImageRef.parse(message.content).text
        })
        let items = ToolCardBuilder.build(from: messages)
        let reasoning = reasoningByItem(items)
        var turnRowID: Int?
        var sourceRowID: Int?
        var sourceIsFailure = false
        // 工具卡沿用来源时间的毫秒偏移。同秒的后续正文也必须排在卡片后面。
        var sourceDate: Date?
        var previousDate: Date?
        func orderedDate(_ date: Date?) -> Date? {
            guard let date else { return nil }
            let minimum = previousDate.map {
                Date(timeIntervalSinceReferenceDate: $0.timeIntervalSinceReferenceDate.nextUp)
            } ?? date
            previousDate = max(minimum, date)
            return previousDate
        }
        return items.enumerated().compactMap { index, item in
            switch item {
            case .toolCard(let card, let date):
                guard !sourceIsFailure else { return nil }
                return RichItem(
                    role: "tool", content: "", date: orderedDate(date),
                    imagePaths: [], toolCard: card, reasoning: reasoning[index],
                    toolTurnRowID: turnRowID, toolSourceRowID: sourceRowID
                )
            case .message(let message):
                sourceIsFailure = message.displayKind == "failed_turn"
                guard !sourceIsFailure else { return nil }
                if sourceDate != message.date {
                    // 真正不同的服务端时间（包括旧记录）原样保留。
                    sourceDate = message.date
                    previousDate = nil
                }
                sourceRowID = Self.serverRowID(of: message)
                if message.role == "user", !isSteerRow(message) {
                    turnRowID = sourceRowID
                }
                // 0.46.1（§116）：user 消息先过规范化
                // ——网关展开块还原成正文＋文件牌路径，
                // 不再把给模型的英文脚手架当用户原话
                // 渲染；assistant 维持图片标记旧口径
                if message.role == "user" {
                    let normalized = normalizedUserContent(
                        message.content,
                        knownQuoteTexts: knownQuoteTexts
                    )
                    // 收敛包：纯引用发送（正文空、只有引
                    // 用块）拆后正文为空——引用在位即算可
                    // 导入，不许被空正文门吞掉整条（来源
                    // 引用同口径，审计 L2 补）
                    guard !normalized.text.isEmpty
                            || !normalized.imagePaths.isEmpty
                            || !normalized.fileRefs.isEmpty
                            || normalized.quote != nil
                            || normalized.sourceQuote != nil
                    else { return nil }
                    return RichItem(
                        role: message.role,
                        content: normalized.text,
                        date: orderedDate(message.date),
                        imagePaths: normalized.imagePaths,
                        toolCard: nil,
                        fileRefs: normalized.fileRefs,
                        serverRowID: Self.serverRowID(
                            of: message
                        ),
                        reactions: message.reactions,
                        options: message.options,
                        vaultRequest: message.vaultRequest,
                        quote: normalized.quote,
                        sourceQuote: normalized.sourceQuote,
                        submissionID: message.submissionID,
                        isSteer: isSteerRow(message)
                    )
                }
                let parsed = AttachedImageRef.parse(message.content)
                var mergedText = parsed.text
                for att in message.attachments {
                    guard let fence = CardFence.fileDeliveryText(
                        deliveryID: att.id, name: att.name,
                        path: att.path)
                    else { continue }
                    if !mergedText.contains(att.id) {
                        mergedText = mergedText.isEmpty
                            ? fence
                            : "\(mergedText)\n\(fence)"
                    }
                }
                guard !mergedText.isEmpty || !parsed.paths.isEmpty || reasoning[index] != nil
                else { return nil }
                return RichItem(
                    role: message.role, content: mergedText,
                    date: orderedDate(message.date), imagePaths: parsed.paths,
                    toolCard: nil,
                    serverRowID: Self.serverRowID(of: message),
                    reactions: message.reactions,
                    options: message.options,
                    vaultRequest: message.vaultRequest,
                    reasoning: reasoning[index]
                )
            }
        }
    }

    /// 导入线程的标题口径与会话详情同源：首条用户消息
    /// 摘要（ServerSession.contentTitle），无会话元信息
    /// 时回落「未命名会话」
    public static func threadTitle(
        session: ServerSession?,
        entries: [Entry]
    ) -> String {
        let firstUser = entries.first { $0.role == "user" }?.content
        guard let session else {
            return ServerSession.contentSummaryTitle(firstUser)
                ?? "未命名会话"
        }
        return session.contentTitle(firstUserMessage: firstUser)
    }
}
