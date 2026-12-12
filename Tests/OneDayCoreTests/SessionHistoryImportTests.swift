import XCTest
@testable import OneDayCore

/// 0.4.0（审计 §3.4）：服务端会话历史导入口径——只取
/// user/assistant 有正文者、保原序；工具/系统消息与
/// 空正文不进本地线程（不渲染、不进上下文重放）。
final class SessionHistoryImportTests: XCTestCase {
    func testImageReplayMarkersNormalizeWithBothPathFormats() {
        for ref in ["[Image attached at: /tmp/photo.jpg]", "@image:`/tmp/photo.jpg`"] {
            for marker in ["[screenshot]", "[screenshot detail=low]", "[screenshot detail=high]", "[screenshot detail=auto]", "[image]"] {
                let value = SessionHistoryImport.normalizedUserContent("正文\n\n\(ref)\n\(marker)")
                XCTAssertEqual(value.text, "正文")
                XCTAssertEqual(value.imagePaths, ["/tmp/photo.jpg"])
            }
        }
        XCTAssertEqual(SessionHistoryImport.normalizedUserContent("字面原文\n[screenshot]").text,
                       "字面原文\n[screenshot]")
    }

    private func messages(_ json: String) throws -> [SessionMessage] {
        let data = Data(json.utf8)
        return try JSONDecoder()
            .decode(SessionMessagesResponse.self, from: data)
            .messages
    }

    func testKeepsOnlyUserAssistantWithContentInOrder() throws {
        let loaded = try messages("""
        {"messages": [
          {"id": 1, "role": "user", "content": "你好", "timestamp": 1762000000},
          {"id": 2, "role": "tool", "content": "{\\"a\\":1}", "timestamp": 1762000001},
          {"id": 3, "role": "assistant", "content": "在的", "timestamp": 1762000002},
          {"id": 4, "role": "system", "content": "sys", "timestamp": 1762000003},
          {"id": 5, "role": "assistant", "content": "  ", "timestamp": 1762000004},
          {"id": 6, "role": "user", "content": "", "timestamp": 1762000005},
          {"id": 7, "role": "assistant", "content": "继续", "timestamp": 1762000006}
        ]}
        """)
        let entries = SessionHistoryImport.importableEntries(from: loaded)
        XCTAssertEqual(entries.map(\.role), ["user", "assistant", "assistant"])
        XCTAssertEqual(entries.map(\.content), ["你好", "在的", "继续"])
        XCTAssertEqual(
            entries.first?.date,
            Date(timeIntervalSince1970: 1762000000)
        )
    }

    /// 0.46.1（§116）：user 消息的网关展开块在导入时
    /// 还原——content 只剩干净正文、附件路径进
    /// fileRefs，英文脚手架不进线程
    func testRichItemsNormalizesAttachedContextBlock() {
        let expanded = """
        你可以看到这是什么吗
        @file:/opt/data/attachments/三藏.zip

        --- Attached Context ---

        📎 @file:/opt/data/attachments/三藏.zip (application/zip, 660.6 KB) — binary file, not inlined as text. It is available on disk at `/opt/data/attachments/三藏.zip`. Use your tools to work with it (read or convert it, extract its text, or view/render it as needed); do not tell the user the file type is unsupported.
        """
        let items = SessionHistoryImport.richItems(from: [
            SessionMessage(
                id: 947, role: "user", content: expanded,
                timestamp: 1762000000, displayKind: nil
            ),
            SessionMessage(
                id: 948, role: "assistant",
                content: "这是一个压缩包。",
                timestamp: 1762000001, displayKind: nil
            ),
        ])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].role, "user")
        XCTAssertEqual(items[0].content, "你可以看到这是什么吗")
        XCTAssertEqual(
            items[0].fileRefs, ["/opt/data/attachments/三藏.zip"]
        )
        XCTAssertTrue(items[0].imagePaths.isEmpty)
        XCTAssertFalse(items[0].content.contains("Attached"))
        // assistant 不走规范化、正文原样、fileRefs 恒空
        XCTAssertEqual(items[1].content, "这是一个压缩包。")
        XCTAssertTrue(items[1].fileRefs.isEmpty)
    }

    func testEmptyWhenNothingImportable() throws {
        let loaded = try messages("""
        {"messages": [
          {"id": 1, "role": "tool", "content": "{}", "timestamp": 1762000000}
        ]}
        """)
        XCTAssertTrue(
            SessionHistoryImport.importableEntries(from: loaded).isEmpty
        )
    }

    func testThreadTitleFallsBackWithoutSession() {
        let entries = [
            SessionHistoryImport.Entry(
                role: "user", content: "帮我看看明天的安排", date: nil
            ),
        ]
        XCTAssertEqual(
            SessionHistoryImport.threadTitle(session: nil, entries: entries),
            "帮我看看明天的安排"
        )
        XCTAssertEqual(
            SessionHistoryImport.threadTitle(session: nil, entries: []),
            "未命名会话"
        )
    }

    // MARK: - 收敛包：引用块拆解（P3-1）

    /// 引用块随回流进来要在规范化里拆回槽位：正文只
    /// 剩亲笔正文、引用进 quote，不再直显原文
    func testNormalizedUserContentSplitsQuoteBlock() {
        let wire = MessageQuote.outgoingContent(
            userText: "就这条展开",
            quote: MessageQuote(role: "assistant", content: "旧回复")
        )
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "就这条展开")
        XCTAssertEqual(
            normalized.quote,
            MessageQuote(role: "assistant", content: "旧回复")
        )
    }

    func testNormalizedUserContentSplitsUserQuoteBlock() {
        let wire = "[引用 我 的消息]\n我之前说的\n\n对，就是这个"
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "对，就是这个")
        XCTAssertEqual(normalized.quote?.role, "user")
        XCTAssertEqual(normalized.quote?.content, "我之前说的")
    }

    /// 纯引用块（正文为空的发送）拆得正文为空、引用在位
    func testNormalizedUserContentQuoteOnlyBlock() {
        let wire = MessageQuote.outgoingContent(
            userText: "",
            quote: MessageQuote(role: "user", content: "只有引用")
        )
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "")
        XCTAssertEqual(normalized.quote?.content, "只有引用")
    }

    /// 改判（2026-12-02，审计 L2）：旧版此测把「动
    /// 态引用块不拆」钉成口径——正是漏出根源：回流
    /// 的整块载荷直达气泡、引用槽位永远为空。新口
    /// 径＝解回成（正文，来源引用槽位），与消息引用
    /// 同构；线格式不含动态 id，槽位 id 以空串占位
    func testNormalizedUserContentParsesFeedQuoteBlockBackToSlot() {
        let wire = "[引用动态：《某帖》]\n帖子正文\n\n我的看法"
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertNil(normalized.quote)
        XCTAssertEqual(normalized.text, "我的看法")
        XCTAssertEqual(
            normalized.sourceQuote,
            .feed(FeedPostQuote(
                postID: "", title: "某帖",
                body: "帖子正文", sourceLine: ""
            ))
        )
    }

    /// 无引用正文原样、quote 恒 nil（旧口径不回退）
    func testNormalizedUserContentPlainTextUnchanged() {
        let normalized = SessionHistoryImport
            .normalizedUserContent("普通消息")
        XCTAssertEqual(normalized.text, "普通消息")
        XCTAssertNil(normalized.quote)
    }

    /// richItems：带引用 user 消息落项时正文拆净、
    /// quote 在位；纯引用项不被空正文门吞掉
    func testRichItemsCarriesQuoteSlot() {
        let items = SessionHistoryImport.richItems(from: [
            SessionMessage(
                id: 11, role: "assistant", content: "被引用的回答",
                timestamp: 1762000100, displayKind: nil
            ),
            SessionMessage(
                id: 12, role: "user",
                content: "[引用 Hermes 的消息]\n被引用的回答\n\n展开讲讲",
                timestamp: 1762000101, displayKind: nil
            ),
            SessionMessage(
                id: 13, role: "user",
                content: "[引用 我 的消息]\n只有引用",
                timestamp: 1762000102, displayKind: nil
            ),
        ])
        XCTAssertEqual(items.count, 3)
        let quoted = items.first { $0.serverRowID == 12 }
        XCTAssertEqual(quoted?.content, "展开讲讲")
        XCTAssertEqual(quoted?.quote?.role, "assistant")
        XCTAssertEqual(quoted?.quote?.content, "被引用的回答")
        let quoteOnly = items.first { $0.serverRowID == 13 }
        XCTAssertEqual(quoteOnly?.content, "")
        XCTAssertEqual(quoteOnly?.quote?.content, "只有引用")
    }

    /// 校验集切分：被引长文含空行、正文也含空行时，
    /// 据同批已知消息定切点，不靠末界回落猜
    func testParsePrefersKnownQuoteTextSplit() {
        let longAnswer = "第一段\n\n第二段"
        let wire = "[引用 Hermes 的消息]\n\(longAnswer)\n\n正文一段\n\n正文二段"
        let parsed = MessageQuote.parse(
            wireContent: wire, knownQuoteTexts: [longAnswer]
        )
        XCTAssertEqual(parsed?.quote.content, longAnswer)
        XCTAssertEqual(parsed?.body, "正文一段\n\n正文二段")
    }

    /// parse 与 outgoingContent 互逆（无歧义样本）；
    /// 普通正文与同族块头不命中
    func testParseInvertsOutgoingContent() {
        let quote = MessageQuote(role: "assistant", content: "原回答")
        let wire = MessageQuote.outgoingContent(
            userText: "追问", quote: quote
        )
        let parsed = MessageQuote.parse(wireContent: wire)
        XCTAssertEqual(parsed?.quote, quote)
        XCTAssertEqual(parsed?.body, "追问")
        XCTAssertNil(MessageQuote.parse(wireContent: "普通正文"))
        XCTAssertNil(
            MessageQuote.parse(wireContent: "[引用动态：《x》]\n正文")
        )
    }

    // MARK: - 来源引用块解回（审计 L2，2026-12-02）

    /// 动态引用：正文含空行分段＋块尾来源行——解回
    /// 时切法唯一（块尾来源行评分），正文逐字回原话
    func testNormalizedUserContentParsesFeedQuoteWithSourceAndParagraphs() {
        let quote = FeedPostQuote(
            postID: "f_1", title: "标题帖",
            body: "第一段\n\n第二段",
            sourceLine: "出自动态《甲》"
        )
        let wire = FeedPostQuote.outgoingContent(
            userText: "我的看法是", feedQuote: quote
        )
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "我的看法是")
        XCTAssertEqual(
            normalized.sourceQuote,
            .feed(FeedPostQuote(
                postID: "", title: "标题帖",
                body: "第一段\n\n第二段",
                sourceLine: "出自动态《甲》"
            ))
        )
    }

    /// 点子引用解回：块头＋正文载荷＋亲笔正文
    func testNormalizedUserContentParsesIdeaQuoteBlock() {
        let wire = "[引用点子：《双11 清单》]\n给双十一列一份清单。\n\n先聊聊预算"
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "先聊聊预算")
        XCTAssertEqual(
            normalized.sourceQuote,
            .idea(IdeaQuote(
                ideaID: "", title: "双11 清单",
                body: "给双十一列一份清单。"
            ))
        )
    }

    /// 文件引用解回：载荷是三行话术，文件名与路径
    /// 从话术里提取回槽位
    func testNormalizedUserContentParsesFileQuoteBlock() {
        let quote = FileQuote(
            name: "报销单.pdf",
            path: "/opt/data/attachments/报销单.pdf"
        )
        let wire = FileQuote.outgoingContent(
            userText: "帮我看看这个文件", fileQuote: quote
        )
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "帮我看看这个文件")
        XCTAssertEqual(
            normalized.sourceQuote,
            .file(FileQuote(
                name: "报销单.pdf",
                path: "/opt/data/attachments/报销单.pdf"
            ))
        )
    }

    /// 目标引用解回：块头类别＋上下文载荷
    func testNormalizedUserContentParsesGoalQuoteBlock() {
        let quote = GoalQuote(category: .health)
        let wire = GoalQuote.outgoingContent(
            userText: "聊聊这个目标", goalQuote: quote
        )
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "聊聊这个目标")
        XCTAssertEqual(
            normalized.sourceQuote, .goal(GoalQuote(category: .health))
        )
    }

    /// 富条目带来源引用槽位；纯引用发送不被空正文门吞掉
    func testRichItemsCarriesSourceQuoteSlot() {
        let wire = "[引用动态：《某帖》]\n帖子正文"
        let items = SessionHistoryImport.richItems(from: [
            SessionMessage(
                id: 952, role: "user", content: wire,
                timestamp: 1762000000, displayKind: nil
            ),
        ])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].content, "")
        XCTAssertEqual(
            items[0].sourceQuote,
            .feed(FeedPostQuote(
                postID: "", title: "某帖",
                body: "帖子正文", sourceLine: ""
            ))
        )
    }

    // MARK: - 提及协议头解回（审计 L1，2026-12-02）

    /// 共享房间头（拼装格式与 ChatMentionPaletteView
    /// 发送侧逐字同形）解回：只剩原话
    func testNormalizedUserContentStripsRoomShareHeader() {
        let wire = "[房间共享上下文协议｜当前常驻成员：主助手、@小天（调研）。所有成员共享本对话上下文流、互相可见彼此历史发言与结论；引用或承接其他成员产出时请直接衔接协作。]\n今天聊什么"
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "今天聊什么")
    }

    /// 共享头＋全员头两层叠加：两层都解回
    func testNormalizedUserContentStripsStackedMentionHeaders() {
        let wire = "[房间共享上下文协议｜当前常驻成员：主助手、@小天（调研）。所有成员共享本对话上下文流、互相可见彼此历史发言与结论；引用或承接其他成员产出时请直接衔接协作。]\n[多体协同指令：@全员｜已召集全部常驻专家分身（小天）并行分工。请使用 delegate_task 并行拆解，并在最终回复中严格按以下结构输出：每位分身独立一段，以 `### @分身名` 作为小标题署名陈述观点（彼此可见并可互相补充）；最后以 `### 综合结论` 作为小标题由你给出统一可执行结论。]\n大家看看"
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "大家看看")
    }

    /// 定向头解回
    func testNormalizedUserContentStripsDirectedHeader() {
        let wire = "[分身定向指令：用户点名召唤 @小天。请优先按该分身专长（必要时通过 delegate_task，并共享当前房间上下文）处理，并在回复首行以 `### @分身名` 署名汇报。]\n帮我查一下"
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, "帮我查一下")
    }

    /// 半截头（行未以 ] 收尾）不是完整协议头：原文不动
    func testNormalizedUserContentKeepsHalfMentionHeader() {
        let wire = "[房间共享上下文协议｜当前常驻成员：主助手\n今天聊什么"
        let normalized = SessionHistoryImport
            .normalizedUserContent(wire)
        XCTAssertEqual(normalized.text, wire)
    }

    // MARK: - 判同用例（L1/L2：服务端行 vs 本地原话）

    /// L1 判同：服务端行带提及协议头、本地条目只有
    /// 原话——判同成功，缺失集为空（不再 heal 出
    /// 重复气泡）
    func testSettleMatchesServerRowWithMentionHeader() {
        let wire = "[房间共享上下文协议｜当前常驻成员：主助手、@小天（调研）。所有成员共享本对话上下文流、互相可见彼此历史发言与结论；引用或承接其他成员产出时请直接衔接协作。]\n今天聊什么"
        let messages = [
            SessionMessage(
                id: 11, role: "user", content: wire,
                timestamp: 1_700_000_000, displayKind: nil
            ),
            SessionMessage(
                id: 12, role: "assistant", content: "好，聊聊。",
                timestamp: 1_700_000_060, displayKind: nil
            ),
        ]
        let local = [
            (content: "今天聊什么",
                createdAt: Date(timeIntervalSince1970: 1_700_000_000)
            ),
        ]
        let missing = RunTranscriptSettle.missingUserMessages(
            messages: messages, localUserEntries: local
        )
        XCTAssertTrue(missing.isEmpty)
    }

    /// L2 判同：服务端行带来源引用块、本地条目只有
    /// 原话——判同成功，缺失集为空
    func testSettleMatchesServerRowWithSourceQuoteBlock() {
        let wire = "[引用动态：《某帖》]\n帖子正文\n\n我的看法"
        let messages = [
            SessionMessage(
                id: 13, role: "user", content: wire,
                timestamp: 1_700_000_100, displayKind: nil
            ),
            SessionMessage(
                id: 14, role: "assistant", content: "收到。",
                timestamp: 1_700_000_160, displayKind: nil
            ),
        ]
        let local = [
            (content: "我的看法",
                createdAt: Date(timeIntervalSince1970: 1_700_000_100)
            ),
        ]
        let missing = RunTranscriptSettle.missingUserMessages(
            messages: messages, localUserEntries: local
        )
        XCTAssertTrue(missing.isEmpty)
    }

}

/// 历史正文、工具、公开思考按对应步骤导入，保留服务器顺序。
final class HistorySegmentsImportTests: XCTestCase {
    private func interleavedMessages() -> [SessionMessage] {
        [
            SessionMessage(
                id: 10, role: "user", content: "明天天气如何",
                timestamp: 1762000000
            ),
            SessionMessage(
                id: 11, role: "assistant",
                content: "我先查一下天气",
                timestamp: 1762000001,
                reasoningContent: "先想第一步"
            ),
            SessionMessage(
                id: 12, role: "assistant", content: "",
                timestamp: 1762000002,
                toolCalls: [SessionToolCall(
                    id: "call-1", name: "web_search",
                    arguments: "{}"
                )],
                reasoningContent: "再想第二步"
            ),
            SessionMessage(
                id: 13, role: "tool",
                content: "{\"ok\":true}",
                timestamp: 1762000003,
                toolCallID: "call-1", toolName: "web_search"
            ),
            SessionMessage(
                id: 14, role: "assistant",
                content: "明天晴，最高 18 度。",
                timestamp: 1762000004,
                reasoningContent: "最后想第三步"
            ),
        ]
    }

    func testRichItemsKeepSegmentAndToolOrder() {
        let items = SessionHistoryImport.richItems(
            from: interleavedMessages()
        )
        XCTAssertEqual(
            items.map(\.role),
            ["user", "assistant", "tool", "assistant"]
        )
        XCTAssertEqual(
            items.map(\.content),
            ["明天天气如何", "我先查一下天气", "",
             "明天晴，最高 18 度。"]
        )
        XCTAssertEqual(
            items.map(\.serverRowID), [10, 11, nil, 14]
        )
        // 与工具同一步的思考只出现一次，工具之后的思考不提前。
        XCTAssertNil(items[1].reasoning)
        XCTAssertEqual(items[2].reasoning, "先想第一步\n\n再想第二步")
        XCTAssertEqual(items[3].reasoning, "最后想第三步")
        // 对账守恒：段拼接与服务端全文逐字一致
        let joined = items
            .filter { $0.role == "assistant" }
            .map(\.content)
            .joined(separator: "\n\n")
        XCTAssertEqual(
            joined, "我先查一下天气\n\n明天晴，最高 18 度。"
        )
    }

    func testReusedToolCallIDsOnlyReceiveResultsFromTheirOwnTurn() {
        let call = SessionToolCall(id: "repeat", name: "terminal", arguments: "{}")
        let transcript = [
            SessionMessage(id: 1, role: "user", content: "第一轮"),
            SessionMessage(id: 2, role: "assistant", content: "", toolCalls: [call]),
            SessionMessage(id: 3, role: "user", content: "补充", displayKind: "steer"),
            SessionMessage(id: 4, role: "tool", content: "first", toolCallID: call.id),
            SessionMessage(id: 5, role: "user", content: "第二轮"),
            SessionMessage(id: 6, role: "assistant", content: "", toolCalls: [call]),
            SessionMessage(id: 7, role: "tool", content: "second", toolCallID: call.id)
        ]
        let steps = ActivityStepFactory.records(from: transcript, sessionID: "s")
        XCTAssertEqual(steps.compactMap(\.output), ["first", "second"])
        XCTAssertEqual(Set(steps.map(\.id)).count, 2)
        let items = SessionHistoryImport.richItems(from: transcript)
        XCTAssertEqual(items.compactMap(\.toolTurnRowID), [1, 5])
        XCTAssertEqual(items.compactMap(\.toolSourceRowID), [2, 6])
        XCTAssertEqual(items.compactMap { $0.toolCard?.result }, ["first", "second"])
    }

    /// 同刻工具项序钉：同消息两工具卡与消息同秒
    /// 时，工具项 date 微偏移严格递增（落盘排序不
    /// 靠 UUID 随机序），且指纹秒取整不变
    func testRichItemsToolDatesMicroOffsetInOrder() {
        let items = SessionHistoryImport.richItems(from: [
            SessionMessage(
                id: 30, role: "assistant", content: "查两处",
                timestamp: 1762000200,
                toolCalls: [
                    SessionToolCall(
                        id: "call-a", name: "web_search",
                        arguments: "{}"),
                    SessionToolCall(
                        id: "call-b", name: "web_search",
                        arguments: "{}"),
                ]
            ),
        ])
        XCTAssertEqual(items.map(\.role),
                       ["assistant", "tool", "tool"])
        let dates = items.compactMap(\.date)
        XCTAssertEqual(dates.count, 3)
        XCTAssertLessThan(dates[0], dates[1])
        XCTAssertLessThan(dates[1], dates[2])
        XCTAssertEqual(
            dates.map { Int($0.timeIntervalSince1970.rounded()) },
            [1762000200, 1762000200, 1762000200])
    }

    func testSameTimestampHistoryKeepsUnpinnedToolBeforeFinalThought() throws {
        let stamp = 1_762_000_200.0
        let call = SessionToolCall(id: "read", name: "read_file", arguments: "{}")
        let rows = SessionHistoryImport.richItems(from: [
            SessionMessage(id: 1, role: "user", content: "请查看", timestamp: stamp),
            SessionMessage(id: 2, role: "assistant", content: "", timestamp: stamp,
                           toolCalls: [call], reasoningContent: "查询"),
            SessionMessage(id: 3, role: "assistant", content: "结果", timestamp: stamp, reasoningContent: "整理")
        ])
        let timeline = try rows.map { item in
            (entry: item, id: UUID(), row: item.serverRowID, date: try XCTUnwrap(item.date))
        }
        let ordered = ChatTimelineOrder.ordered(timeline)
        XCTAssertEqual(ordered.map(\.role), ["user", "tool", "assistant"])
        XCTAssertEqual(ordered.compactMap(\.reasoning), ["查询", "整理"])
        XCTAssertEqual(ordered.compactMap(\.date).map { Int($0.timeIntervalSince1970) },
                       Array(repeating: Int(stamp), count: 3))
    }

    func testHistoryKeepsDistinctServerDatesEvenWhenAnOlderRowArrivesLater() {
        let rows = SessionHistoryImport.richItems(from: [
            SessionMessage(id: 1, role: "user", content: "问题", timestamp: 1_762_000_200),
            SessionMessage(id: 2, role: "assistant", content: "正文", timestamp: 1_762_000_180),
            SessionMessage(id: 3, role: "assistant", content: "未标时间")
        ])
        XCTAssertEqual(rows.map { $0.date?.timeIntervalSince1970 }, [1_762_000_200, 1_762_000_180, nil])
    }

    func testHistoryAndSettlementAgreeOnParallelToolsReplayAndSteer() {
        let a = SessionToolCall(id: "a", name: "read_file", arguments: "{}")
        let b = SessionToolCall(id: "b", name: "read_file", arguments: "{}")
        let c = SessionToolCall(id: "c", name: "web_search", arguments: "{}")
        let messages = [
            SessionMessage(id: 1, role: "user", content: "比较"),
            SessionMessage(id: 2, role: "assistant", content: "", toolCalls: [a, b], reasoningContent: "旧摘要"),
            SessionMessage(id: 2, role: "assistant", content: "", toolCalls: [a, b], reasoningContent: "并行查看"),
            SessionMessage(id: 3, role: "user", content: "补充", displayKind: "steer"),
            SessionMessage(id: 4, role: "assistant", content: "", reasoningContent: "不可见", displayKind: "hidden"),
            SessionMessage(id: 5, role: "assistant", content: "", reasoningContent: "核对资料"),
            SessionMessage(id: 6, role: "assistant", content: "", toolCalls: [c]),
            SessionMessage(id: 7, role: "assistant", content: "答复", reasoningContent: "总结")
        ]
        let history = SessionHistoryImport.richItems(from: messages)
        XCTAssertEqual(history.compactMap { $0.toolCard?.id }, ["a", "b", "c"])
        XCTAssertEqual(history.compactMap(\.reasoning), ["并行查看", "核对资料", "总结"])
        XCTAssertEqual(history.filter { $0.toolCard != nil }.map(\.reasoning), ["并行查看", nil, "核对资料"])
        let settled = RunTranscriptSettle.settle(messages: messages)
        XCTAssertEqual(settled.reasoningByToolID, ["a": "并行查看", "c": "核对资料"])
        XCTAssertEqual(settled.reasoning, "并行查看\n\n核对资料\n\n总结")
    }

    func testHistoryNeverCarriesThinkingAcrossTurnsOrRepeatedCallIDs() {
        let call = SessionToolCall(id: "shared", name: "read_file", arguments: "{}")
        let messages = [
            SessionMessage(id: 1, role: "user", content: "第一轮"),
            SessionMessage(id: 2, role: "assistant", content: "", toolCalls: [call], reasoningContent: "第一步"),
            SessionMessage(id: 3, role: "assistant", content: "", reasoningContent: "余下思考"),
            SessionMessage(id: 4, role: "user", content: "第二轮"),
            SessionMessage(id: 5, role: "assistant", content: "", toolCalls: [call], reasoningContent: "第二步")
        ]
        let history = SessionHistoryImport.richItems(from: messages)
        XCTAssertEqual(history.map(\.role), ["user", "tool", "assistant", "user", "tool"])
        XCTAssertEqual(history.compactMap(\.reasoning), ["第一步", "余下思考", "第二步"])
        XCTAssertEqual(history.filter { $0.toolCard != nil }.map(\.toolTurnRowID), [1, 4])
        XCTAssertEqual(RunTranscriptSettle.settle(messages: messages, anchorRowID: 1).reasoningByToolID,
                       ["shared": "第一步"])
        XCTAssertEqual(RunTranscriptSettle.settle(messages: messages, anchorRowID: 4).reasoningByToolID,
                       ["shared": "第二步"])
    }

    func testSettleKeepsSegmentsAndOrigins() {
        let settled = RunTranscriptSettle.settle(
            messages: interleavedMessages()
        )
        XCTAssertEqual(
            settled.finalTexts,
            ["我先查一下天气", "明天晴，最高 18 度。"]
        )
        XCTAssertEqual(
            settled.textOrigins.map(\.rowID), [11, 14]
        )
        XCTAssertEqual(settled.toolCards.count, 1)
        XCTAssertEqual(settled.reasoningByToolID, ["call-1": "先想第一步\n\n再想第二步"])
        XCTAssertEqual(settled.reasoning, "先想第一步\n\n再想第二步\n\n最后想第三步")
        XCTAssertEqual(
            settled.finalText,
            "我先查一下天气\n\n明天晴，最高 18 度。"
        )
    }

    /// 无旁白轮：单行整条导入，正文逐字不变、不硬拆
    func testNoNarrationTurnStaysWholeVerbatim() {
        let items = SessionHistoryImport.richItems(from: [
            SessionMessage(
                id: 20, role: "user", content: "在吗",
                timestamp: 1762000100
            ),
            SessionMessage(
                id: 21, role: "assistant",
                content: "在的。\n\n有什么事？",
                timestamp: 1762000101,
                reasoningContent: "简单想想"
            ),
        ])
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[1].content, "在的。\n\n有什么事？")
        XCTAssertEqual(items[1].reasoning, "简单想想")
        XCTAssertEqual(items[1].serverRowID, 21)
    }
}
