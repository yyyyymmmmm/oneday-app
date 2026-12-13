import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import OneDayApp

/// §329 验证重建（拟合一致性直测）：行高改
/// .absolute 回喂后，布局采用高与视图真实拟合
/// 高必须逐值相等——这正是定因点名的量（同
/// flush 内以采用高回喂再拟合、断言不变）。本
/// 文件逐 facet 以独立 UIHostingController 托
/// 管生产视图本体量拟合高，与高度合成器
/// （ChatNativeRowHeightComposer）的合成高对
/// 账（±1pt）；任一 facet 不一致即合成公式与
/// 视图几何分家、在此以 facet 名现形。
///
/// 覆盖：markdown 散文/引用/代码/表格 Grid/表
/// 格降级列表/任务清单、用户长文（含栈间距校
/// 准文本：候选列宽 278/286 行数须不同、校准
/// 由本例自验）、工具卡（收/展）、工具组
/// （收/展）、思考块（收/展）、文件牌。
/// 未直测 facet（诚实边界）：审批卡与交付卡
/// 的合成须经 AgentHubStore/DeliveryStore 的
/// 服务端状态播种（协议客户端＋服务器配置），
/// 实验室无播种口——其行在生产链压测里以加
/// 载/空形态在席，公式逐项对 ApprovalCard-
/// Face/DeliveryFileCard 几何落码、终判归用
/// 户真机（见 §329 与组版报告）。
@MainActor
final class ChatNativeRowHeightFittingTests: XCTestCase {

    private let screenW: CGFloat = 402
    private var contentW: CGFloat { screenW - 40 }
    private var textW: CGFloat {
        OneDayMetrics.assistantTextWidth(screenWidth: screenW)
    }

    private func makeComposer(
        ledger: ChatRowStateLedger
    ) -> ChatNativeRowHeightComposer {
        ChatNativeRowHeightComposer(
            screenWidth: screenW,
            horizontalPadding: OneDayMetrics.pageGutter,
            sizeCategory: .large,
            boldText: false,
            displayScale: 3,
            ledger: ledger,
            hubStore: AppState().sharedHubStore(),
            agentDisplayName: "Hermes",
            emptyStateAvatarSize: 72
        )
    }

    /// 独立拟合：无界高与「以采用高为提议高」两
    /// 读数——后者即定因的回喂再拟合（pass 间拟
    /// 合须不动点）
    private func fit(
        _ view: AnyView, width: CGFloat,
        proposedHeight: CGFloat? = nil
    ) -> CGFloat {
        let host = UIHostingController(rootView: view)
        return host.sizeThatFits(
            in: CGSize(
                width: width,
                height: proposedHeight
                    ?? .greatestFiniteMagnitude
            )
        ).height
    }

    private func assertFit(
        _ name: String, view: AnyView, width: CGFloat,
        expected: CGFloat,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let unbounded = fit(view, width: width)
        XCTAssertEqual(
            unbounded, expected, accuracy: 1.0,
            "\(name)：拟合高 \(unbounded) 与合成高 \(expected) 须逐值相等（±1）",
            file: file, line: line
        )
        let refed = fit(
            view, width: width, proposedHeight: expected
        )
        XCTAssertEqual(
            refed, expected, accuracy: 1.0,
            "\(name)：以采用高回喂再拟合须为不动点，\(refed) vs \(expected)",
            file: file, line: line
        )
    }

    /// 限宽类文宽（2026-12-02 气泡限宽包）：纯正
    /// 文气泡封顶 80% 后的内文宽，与合成器
    /// assistantProseTextWidth 同源
    private var cappedTextW: CGFloat {
        OneDayMetrics.assistantProseTextWidth(
            screenWidth: screenW
        )
    }

    /// 拟合文宽（2026-12-04 气泡限宽统一）：取消
    /// 「宽类」二分——所有助手正文一律走封顶后的
    /// 内文宽，与合成器 markdownHeight 同源
    private func fitTextWidth(for text: String) -> CGFloat {
        _ = text
        return cappedTextW
    }

    /// 助手正文泡形态（assistantBubble 的高度相
    /// 关几何：正文宽封顶＋纵内距；染色/背景不影
    /// 响高、不入拟合）。2026-12-02 气泡限宽包改
    /// 钉：拟合宽改走 fitTextWidth 分类口径——散
    /// 文/引用/任务清单例自此在限宽文宽下与合成
    /// 器对账（合成器 markdownHeight 同分类），
    /// 代码/表格例仍全宽逐值不变
    private func assistantBubbleView(
        _ text: String
    ) -> AnyView {
        AnyView(
            MarkdownText(text)
                .frame(
                    width: fitTextWidth(for: text),
                    alignment: .leading
                )
                .padding(
                    .vertical, OneDayMetrics.bubblePaddingV
                )
                .environment(\.dynamicTypeSize, .large)
        )
    }

    func testAssistantProseHugsShortRepliesAndWrapsLongReplies() {
        let cap: CGFloat = 300
        func measure(_ text: String, streaming: Bool) -> CGSize {
            let host = UIHostingController(rootView: AssistantProseLayout(maxWidth: cap) {
                Group {
                    if streaming {
                        StreamingLiveText(text: text, entrancePlan: .instant, publishGeneration: 1)
                    } else {
                        MarkdownText(text)
                    }
                }
                .padding(.horizontal, OneDayMetrics.bubblePaddingH)
            })
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
            window.rootViewController = host
            window.isHidden = false
            host.view.layoutIfNeeded()
            defer { window.isHidden = true }
            return host.sizeThatFits(in: CGSize(width: 390, height: 2000))
        }
        for streaming in [true, false] {
            let short = measure("行，之后我就直接说事。", streaming: streaming)
            XCTAssertGreaterThan(short.width, 60)
            XCTAssertLessThan(short.width, cap - 40)
            XCTAssertLessThan(measure("好。\nOK", streaming: streaming).width, short.width)
            let long = measure(String(repeating: "这是一条比较长的回复。", count: 12), streaming: streaming)
            XCTAssertEqual(long.width, cap, accuracy: 1)
            XCTAssertGreaterThan(long.height, short.height * 2)
        }
    }

    func testReusedNativeBubbleShrinksAfterLongReply() {
        let row = ChatNativeProseContentView(frame: CGRect(x: 0, y: 0, width: 350, height: 500))
        let window = UIWindow(frame: row.frame)
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(row)
        window.isHidden = false
        defer { window.isHidden = true }
        let font = UIFont.preferredFont(forTextStyle: .body)
        for isUser in [false, true] {
            for text in [String(repeating: "长回复。", count: 60), "行，之后我就直接说事。", "好。\nOK"] {
                let attributed = NSAttributedString(string: text, attributes: [.font: font])
                row.apply(ChatNativeProsePayload(isUser: isUser, attributedText: attributed, dividerText: nil,
                    bubbleFillColor: .white, linkColor: .blue, dividerTextColor: .gray, dividerFont: font,
                    bubbleCornerRadius: 16, bubblePaddingH: 12, bubblePaddingV: 8, bubbleSpacingBelowDivider: 0,
                    bubbleOpacity: 1, highlightBackgroundColor: nil, highlightCornerRadius: 0,
                    onSelectionChange: nil, onOpenURL: nil, onSwipeReply: nil))
                window.layoutIfNeeded()
                row.layoutIfNeeded()
                XCTAssertEqual(row.bubbleView.bounds.width,
                               min(ceil(attributed.size().width) + 24, 350 * (isUser ? OneDayMetrics.userBubbleMaxWidthFraction : OneDayMetrics.bubbleMaxWidthFraction)),
                               accuracy: 1)
            }
        }
    }

    private func assertMarkdownFit(
        _ name: String, _ text: String,
        composer: ChatNativeRowHeightComposer
    ) {
        assertFit(
            name,
            view: assistantBubbleView(text),
            width: fitTextWidth(for: text)
                + OneDayMetrics.bubblePaddingH * 2,
            expected: composer.markdownHeight(text)
                + OneDayMetrics.bubblePaddingV * 2
        )
    }

    // MARK: - Markdown facet 族

    func testMarkdownFacetsFitComposer() {
        let composer = makeComposer(
            ledger: ChatRowStateLedger()
        )
        assertMarkdownFit(
            "散文多段",
            """
            # 结论先行

            这是第一段正文，长度中等，包含一些需要折行的中文内容用来覆盖多行排版形态。

            - 列表项一
            - 列表项二，文字更长一些

            最后一段收尾，确认段间节奏与合成口径一致。
            """,
            composer: composer
        )
        assertMarkdownFit(
            "引用块",
            """
            先看这条引用。

            > 引用第一行
            > 引用第二行，内容稍长一点用来折行

            引用之后还有正文。
            """,
            composer: composer
        )
        assertMarkdownFit(
            "代码块",
            """
            代码如下：

            ```swift
            func greet(_ name: String) -> String {
                let message = "hello, \\(name)"
                print(message)
                return message
            }
            ```

            以上。
            """,
            composer: composer
        )
        assertMarkdownFit(
            "表格Grid",
            """
            | 项目 | 状态 | 备注 |
            | --- | --- | --- |
            | 构建 | 通过 | 两轮 CI 全绿 |
            | 真机 | 待验 | 长会话上翻到顶三遍往返不崩才算治愈 |
            | 文档 | 已更新 | 设计节与待办总表都已落账 |
            """,
            composer: composer
        )
        assertMarkdownFit(
            "表格Grid长格封顶折行",
            """
            | 项目 | 状态 | 备注 |
            | --- | --- | --- |
            | 换引擎 | 收官 | 步骤四五六全部合入组版，停滚落定跟手度与流式滑动结清帧率都留了真机门，等用户醒来逐项验收之后才算真正关账 |
            | 草稿 |  | 短注 |
            """,
            composer: composer
        )
        assertMarkdownFit(
            "表格降级列表",
            """
            | 甲 | 乙 | 丙 | 丁 | 戊 | 己 |
            | --- | --- | --- | --- | --- | --- |
            | 一行甲 | 一行乙 | 一行丙 | 一行丁 | 一行戊 | 一行己 |
            | 二行甲列长一点 | 二行乙 | 二行丙 | 二行丁 | 二行戊 | 二行己 |
            """,
            composer: composer
        )
        assertMarkdownFit(
            "任务清单",
            """
            - [x] 已完成的一项
            - [ ] 待办的一项，文字长一点需要折行验证行高
            - [ ] 最后一项
            """,
            composer: composer
        )
    }

    // MARK: - 用户行（栈间距校准）

    /// 用户正文文本视图（与 ChatView 用户泡同构
    /// 造：plainRuns 整形拼装＋气泡内距）
    private func userTextView(
        _ text: String, width: CGFloat?
    ) -> AnyView {
        let inner = SelectableInlineText(
            paragraphs: [
                InlineTextParagraph(
                    runs: TextShaping.shapeRuns(
                        InlineRunBuilder.plainRuns(text)
                    )
                ),
            ],
            textStyle: .body,
            foreground: Palette.userBubbleText
        )
        if let width {
            return AnyView(
                inner.frame(width: width)
                    .environment(\.dynamicTypeSize, .large)
            )
        }
        return AnyView(
            inner.environment(\.dynamicTypeSize, .large)
        )
    }

    func testUserRowFitAndStackGapCalibration() {
        let composer = makeComposer(
            ledger: ChatRowStateLedger()
        )
        // 校准文本自验：在候选正文宽 278（栈间距
        // 8）与 286（栈间距 0）下行数必须不同——
        // 否则本例对 stackGap 无判别力。从一族等
        // 长词文本里挑出有判别力的一条
        var calibration: String?
        for tokenLength in 4...9 {
            let token = String(
                repeating: "a", count: tokenLength
            )
            let candidate = Array(
                repeating: token, count: 64
            ).joined(separator: " ")
            let narrow = fit(
                userTextView(candidate, width: 278),
                width: 278
            )
            let wide = fit(
                userTextView(candidate, width: 286),
                width: 286
            )
            if abs(narrow - wide) > 1 {
                calibration = candidate
                break
            }
        }
        let text = try? XCTUnwrap(
            calibration,
            "校准文本族内须存在对列宽敏感的一条（278 vs 286 行数不同）"
        )
        guard let text else { return }
        let entry = ChatEntry(
            role: "user", content: text, thread: nil
        )
        // 真实用户行结构拟合：HStack{Spacer(min
        // 44)＋VStack(trailing, spacingXS){正文
        // 泡}}——栈间距由系统默认决定、与合成器
        // 的 stackGap 假设无关，是独立读数
        let rowView = AnyView(
            HStack(spacing: 0) {
                Spacer(minLength: contentW - OneDayMetrics.userBubbleMaxWidth(contentWidth: contentW))
                VStack(
                    alignment: .trailing,
                    spacing: OneDayMetrics.spacingXS
                ) {
                    SelectableInlineText(
                        paragraphs: [
                            InlineTextParagraph(
                                runs: TextShaping.shapeRuns(
                                    InlineRunBuilder.plainRuns(
                                        text
                                    )
                                )
                            ),
                        ],
                        textStyle: .body,
                        foreground: Palette.userBubbleText
                    )
                    .padding(
                        .horizontal,
                        OneDayMetrics.bubblePaddingH
                    )
                    .padding(
                        .vertical,
                        OneDayMetrics.bubblePaddingV
                    )
                }
            }
            .environment(\.dynamicTypeSize, .large)
        )
        assertFit(
            "用户长文行",
            view: rowView, width: contentW,
            expected: composer.entryHeight(
                entry, dividerText: nil
            )
        )
    }

    // MARK: - 工具卡/组、思考块、文件牌

    private func sampleCard(
        id: String = "tc-fit-1"
    ) -> ToolCard {
        ToolCard(
            id: id, toolName: "terminal",
            category: .terminal,
            title: "运行命令",
            summary: "ls -la /opt/data",
            result: "total 8\n-rw-r--r-- report.xlsx\n-rw-r--r-- notes.md",
            resultFailed: false,
            arguments: "{\"command\":\"ls -la /opt/data\"}"
        )
    }

    // 注：合成高改指 toolCardHeightUncached——899ed837 删的只是
    // 备忘包装 toolCardHeight，计算本体（同签名同口径）存续。
    func testToolCardFitsComposer() {
        let ledger = ChatRowStateLedger()
        let composer = makeComposer(ledger: ledger)
        let card = sampleCard()
        let key = ChatRowStateKeys.toolEntry(
            UUID()
        )
        // 结构归位·对话页（活动线）：样本卡已落定
        // ——收起态合成高须恰为活动线头行高
        // minTapTarget（压线成立的数值钉）
        XCTAssertEqual(
            composer.toolCardHeightUncached(
                card: card, width: contentW,
                expanded: false, plain: false
            ),
            OneDayMetrics.minTapTarget, accuracy: 0.5,
            "落定独立卡收起态应压成活动线（44），而非卡面高"
        )
        assertFit(
            "工具卡收起",
            view: AnyView(
                ToolCardView(
                    card: card, expansionKey: key,
                    ledger: ledger
                )
                .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: composer.toolCardHeightUncached(
                card: card, width: contentW,
                expanded: false, plain: false
            )
        )
        ledger.setExpansion(true, for: key)
        assertFit(
            "工具卡展开",
            view: AnyView(
                ToolCardView(
                    card: card, expansionKey: key,
                    ledger: ledger
                )
                .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: composer.toolCardHeightUncached(
                card: card, width: contentW,
                expanded: true, plain: false
            )
        )
    }

    /// 活动线的另一向：进行中卡不压线——保持卡
    /// 面（过程反馈在场），合成高与视图拟合一致
    /// 且大于活动线高
    func testRunningToolCardKeepsCardForm() {
        let ledger = ChatRowStateLedger()
        let composer = makeComposer(ledger: ledger)
        let running = ToolCard(
            id: "tc-fit-running", toolName: "terminal",
            category: .terminal,
            title: "运行命令",
            summary: "ls -la /opt/data",
            result: nil,
            resultFailed: false,
            arguments: "{\"command\":\"ls -la /opt/data\"}"
        )
        let height = composer.toolCardHeightUncached(
            card: running, width: contentW,
            expanded: false, plain: false
        )
        XCTAssertGreaterThan(
            height, OneDayMetrics.minTapTarget,
            "进行中卡应保持卡面高（>活动线 44），实得 \(height)"
        )
        assertFit(
            "进行中工具卡",
            view: AnyView(
                ToolCardView(
                    card: running,
                    expansionKey: ChatRowStateKeys.toolEntry(
                        UUID()
                    ),
                    ledger: ledger
                )
                .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: height
        )
    }

    /// 276 第 0 件：分身委派卡（SubagentDelegation-
    /// CardView）——275 真机重合的当事卡：合成器旧
    /// 口径只有 ToolCardView 通用公式（落定 44），
    /// 本例逐形态对拍委派卡专属公式（头行＋逐任务
    /// 行＋产出尾行）
    func testDelegationCardFitsComposer() {
        let ledger = ChatRowStateLedger()
        let composer = makeComposer(ledger: ledger)

        // 形态一：截图同形——2 个短目标任务、已落
        // 定、有产出尾行
        let batchCard = ToolCard(
            id: "tc-fit-delegate-1",
            toolName: "delegate_task",
            category: .task,
            title: "分身委派",
            summary: "已派出 2 个并行分身",
            result: "两个分身均已完成汇报。",
            resultFailed: false,
            arguments: "{\"tasks\":[{\"goal\":\"设计一个现代、简洁的界面原型\"},{\"goal\":\"调研同类产品的做法并汇总成表\"}]}"
        )
        let parsedBatch = SubagentDelegationParser.parse(
            from: batchCard
        )
        XCTAssertNotNil(parsedBatch)
        assertFit(
            "委派卡·双任务带产出",
            view: AnyView(
                SubagentDelegationCardView(card: parsedBatch!)
                    .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: composer.delegationCardHeight(
                parsedBatch!, width: contentW
            )
        )

        // 形态二：单任务带 profile＋工具集标签行、
        // 无产出
        let singleCard = ToolCard(
            id: "tc-fit-delegate-2",
            toolName: "delegate_task",
            category: .task,
            title: "分身委派",
            summary: "已派出专属分身",
            result: nil,
            resultFailed: false,
            arguments: "{\"goal\":\"核查服务端日志并定位 401 的来源链路\",\"profile\":\"运维分身\",\"toolsets\":[\"terminal\",\"files\"]}"
        )
        let parsedSingle = SubagentDelegationParser.parse(
            from: singleCard
        )
        XCTAssertNotNil(parsedSingle)
        assertFit(
            "委派卡·单任务带标签行",
            view: AnyView(
                SubagentDelegationCardView(card: parsedSingle!)
                    .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: composer.delegationCardHeight(
                parsedSingle!, width: contentW
            )
        )

        // 形态三：3 个任务、其一目标长文折行
        let tripleCard = ToolCard(
            id: "tc-fit-delegate-3",
            toolName: "delegate_task",
            category: .task,
            title: "分身委派",
            summary: "已派出 3 个并行分身",
            result: "全部完成。",
            resultFailed: false,
            arguments: "{\"tasks\":[{\"goal\":\"写周报\"},{\"goal\":\"把活动列表与详情页的全部文案逐条核对一遍，找出与服务端字段对不上的地方并列成清单交回来\"},{\"goal\":\"出图\"}]}"
        )
        let parsedTriple = SubagentDelegationParser.parse(
            from: tripleCard
        )
        XCTAssertNotNil(parsedTriple)
        assertFit(
            "委派卡·三任务长目标折行",
            view: AnyView(
                SubagentDelegationCardView(card: parsedTriple!)
                    .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: composer.delegationCardHeight(
                parsedTriple!, width: contentW
            )
        )
    }

    /// 276 第 0 件：分身回告卡（AsyncDelegation-
    /// ResultCardView）——旧口径把原始回报全文当纯
    /// 文本用户泡量高（恒虚高留白），本例对拍回告
    /// 卡专属公式（头行＋逐分身行＋常驻尾行）
    func testDelegationResultCardFitsComposer() {
        let ledger = ChatRowStateLedger()
        let composer = makeComposer(ledger: ledger)
        let content = """
        [ASYNC DELEGATION BATCH COMPLETE — batch-276fit]
        Dispatched: 2026-11-29 00:40
        Model: claude-sonnet
        Total duration: 3m 20s

        --- Subagent 1: UI 设计 ---
        设计完成，界面原型已出，包含首页与详情页两屏，细节在阅读页里。

        --- Subagent 2: 调研 ---
        汇总了三家同类产品的做法与取舍，结论清单附后逐条可查。
        """
        let parsed = AsyncDelegationCallbackParser.parse(
            from: content
        )
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.individualReports.count, 2)
        assertFit(
            "回告卡·双分身",
            view: AnyView(
                AsyncDelegationResultCardView(
                    data: parsed!, onPinAsResident: {}
                )
                .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: composer.delegationResultCardHeight(
                parsed!
            )
        )
        // 校准三形态（276 探针分解后定版）：单分身带
        // 副题／无副题（头部落图标框 28）／短摘要单行
        let shapes: [(String, String)] = [
            ("回告卡·单分身带副题", """
            [ASYNC DELEGATION BATCH COMPLETE — batch-s1]
            Model: claude-sonnet
            Total duration: 3m 20s

            --- Subagent 1: UI 设计 ---
            设计完成，界面原型已出，包含首页与详情页两屏，细节在阅读页里。
            """),
            ("回告卡·单分身无副题", """
            [ASYNC DELEGATION BATCH COMPLETE — batch-s2]

            --- Subagent 1: UI 设计 ---
            设计完成，界面原型已出，包含首页与详情页两屏，细节在阅读页里。
            """),
            ("回告卡·单分身短摘要", """
            [ASYNC DELEGATION BATCH COMPLETE — batch-s3]
            Model: claude-sonnet

            --- Subagent 1: UI 设计 ---
            已完成。
            """),
        ]
        for (name, shapeContent) in shapes {
            let shapeParsed = AsyncDelegationCallbackParser
                .parse(from: shapeContent)
            XCTAssertNotNil(shapeParsed, name)
            assertFit(
                name,
                view: AnyView(
                    AsyncDelegationResultCardView(
                        data: shapeParsed!,
                        onPinAsResident: {}
                    )
                    .environment(\.dynamicTypeSize, .large)
                ),
                width: contentW,
                expected: composer
                    .delegationResultCardHeight(shapeParsed!)
            )
        }
    }

    /// 276 第 0 件自验场景（截图证据）：按原生列表
    /// 几何复刻皇上截图同形场景——委派卡行（喂入高
    /// ＋行间 spacingL）下紧随一条长助手气泡，卡的
    /// 托管视图不裁剪（与生产 cell 同：视图按自身
    /// 高绘制、下一行按喂入高落位压上）。修前口径
    /// （通用公式 44）与修后口径（委派卡专属公式）
    /// 各渲一张 PNG 落盘 tmp，供人工核对重合/不重
    /// 合；断言只钉两口径的喂入高之差与修后高等于
    /// 拟合高（±1），像素判读留给人眼
    func testDelegationOverlapSceneSnapshots() throws {
        let ledger = ChatRowStateLedger()
        let composer = makeComposer(ledger: ledger)
        let batchCard = ToolCard(
            id: "tc-scene-delegate",
            toolName: "delegate_task",
            category: .task,
            title: "分身委派",
            summary: "已派出 2 个并行分身",
            result: "两个分身均已完成汇报。",
            resultFailed: false,
            arguments: "{\"tasks\":[{\"goal\":\"设计一个现代、简洁的界面原型\"},{\"goal\":\"调研同类产品的做法并汇总成表\"}]}"
        )
        let parsed = try XCTUnwrap(
            SubagentDelegationParser.parse(from: batchCard)
        )
        let fitted = fit(
            AnyView(
                SubagentDelegationCardView(card: parsed)
                    .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW
        )
        let afterHeight = composer.delegationCardHeight(
            parsed, width: contentW
        )
        XCTAssertEqual(
            afterHeight, fitted, accuracy: 1.0,
            "修后喂入高须等于卡拟合高"
        )
        let beforeHeight = OneDayMetrics.minTapTarget
        XCTAssertGreaterThan(
            fitted, beforeHeight + 60,
            "截图同形卡真高须显著大于旧通用公式 44（重合前提）"
        )

        let bubbleText = """
        已创建 2 个分身，正在后台运行：UI 设计分身专注界面设计和原型制作；调研分析分身专注信息收集和市场调研。它们已就位等待具体任务，完成后会自动返回结果。
        """
        func renderScene(fedHeight: CGFloat) -> Data? {
            let bubbleHeight: CGFloat = 190
            let totalHeight = fedHeight
                + OneDayMetrics.spacingL + bubbleHeight + 16
            let container = UIView(
                frame: CGRect(
                    x: 0, y: 0, width: contentW,
                    height: totalHeight
                )
            )
            container.backgroundColor = .systemBackground
            let cardHost = UIHostingController(
                rootView: SubagentDelegationCardView(
                    card: parsed
                )
                .environment(\.dynamicTypeSize, .large)
            )
            cardHost.view.backgroundColor = .clear
            cardHost.view.frame = CGRect(
                x: 0, y: 0, width: contentW,
                height: fitted
            )
            container.addSubview(cardHost.view)
            let bubbleHost = UIHostingController(
                rootView: Text(bubbleText)
                    .font(.body)
                    .foregroundStyle(Palette.ink)
                    .frame(
                        width: contentW
                            - OneDayMetrics.bubblePaddingH * 2,
                        alignment: .leading
                    )
                    .padding(OneDayMetrics.bubblePaddingH)
                    .background(
                        Palette.bubbleFill,
                        in: RoundedRectangle(
                            cornerRadius: OneDayMetrics
                                .bubbleCorner,
                            style: .continuous
                        )
                    )
                    .environment(\.dynamicTypeSize, .large)
            )
            bubbleHost.view.backgroundColor = .clear
            bubbleHost.view.frame = CGRect(
                x: 0,
                y: fedHeight + OneDayMetrics.spacingL,
                width: contentW, height: bubbleHeight
            )
            container.addSubview(bubbleHost.view)
            // 托管视图须入窗才完成 SwiftUI 布局/绘制
            let window = UIWindow(frame: container.bounds)
            window.addSubview(container)
            window.makeKeyAndVisible()
            container.layoutIfNeeded()
            let renderer = UIGraphicsImageRenderer(
                size: container.bounds.size
            )
            let image = renderer.image { _ in
                container.drawHierarchy(
                    in: container.bounds,
                    afterScreenUpdates: true
                )
            }
            return image.pngData()
        }

        let dir = FileManager.default.temporaryDirectory
        if let before = renderScene(fedHeight: beforeHeight) {
            try before.write(
                to: dir.appendingPathComponent(
                    "scene276-before44.png"
                )
            )
        }
        if let after = renderScene(fedHeight: afterHeight) {
            try after.write(
                to: dir.appendingPathComponent(
                    "scene276-after.png"
                )
            )
        }
        print(
            "SCENE276_DIR \(dir.path) fitted=\(fitted) after=\(afterHeight)"
        )
    }

    // MARK: - 结构化卡族横扫（277）

    /// 277 分流断言：entryHeightCore 对结构化卡
    /// 条目须走专属公式（与 bubble 同序解析），
    /// 不许落回通用公式
    private func assertRouting(
        _ name: String, card: ToolCard, dedicated: CGFloat,
        composer: ChatNativeRowHeightComposer,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let entry = ChatEntry(
            role: "assistant", content: "", thread: nil,
            toolCard: card
        )
        let snapshot = ChatEntryHeightSnapshot(entry)
        XCTAssertEqual(
            composer.entryHeightCore(
                snapshot, dividerText: nil
            ),
            dedicated, accuracy: 1.0,
            "\(name)：分流须命中专属公式",
            file: file, line: line
        )
    }

    private func structuredCard(
        _ id: String, _ tool: String, title: String = "",
        summary: String = "", result: String? = nil,
        failed: Bool = false, arguments: String? = nil
    ) -> ToolCard {
        ToolCard(
            id: id, toolName: tool, category: .task,
            title: title, summary: summary, result: result,
            resultFailed: failed, arguments: arguments
        )
    }

    /// 277：Todo 清单卡——旧通用公式落定 44/运
    /// 行 66，真高随项数 82–202；专属公式逐形态
    /// 对拍（默认展开形态）
    func testTodoCardFitsComposer() {
        let composer = makeComposer(
            ledger: ChatRowStateLedger()
        )
        let forms: [(String, String)] = [
            ("单项短", #"{"todos":[{"content":"写周报","status":"pending"}]}"#),
            ("三项混合", #"{"todos":[{"content":"查日志","status":"completed"},{"content":"改配置","status":"in_progress"},{"content":"重启服务","status":"pending"}]}"#),
            ("单项长文折行", #"{"todos":[{"content":"把活动列表与详情页的全部文案逐条核对一遍，找出与服务端字段对不上的地方并列成清单交回来确认后再统一修正","status":"pending"}]}"#),
            ("六项", #"{"todos":[{"content":"一","status":"completed"},{"content":"二","status":"completed"},{"content":"三","status":"in_progress"},{"content":"四","status":"pending"},{"content":"五","status":"pending"},{"content":"六","status":"cancelled"}]}"#),
        ]
        for (index, form) in forms.enumerated() {
            let card = structuredCard(
                "fit-todo-\(index)", "todo",
                arguments: form.1
            )
            let items = TodoChecklistParser.parse(from: card)!
            assertFit(
                "Todo卡·\(form.0)",
                view: AnyView(
                    TodoChecklistCardView(items: items)
                        .environment(\.dynamicTypeSize, .large)
                ),
                width: contentW,
                expected: composer.todoCardHeight(
                    items, width: contentW
                )
            )
            if index == 0 {
                assertRouting(
                    "Todo卡", card: card,
                    dedicated: composer.todoCardHeight(
                        items, width: contentW
                    ),
                    composer: composer
                )
            }
        }
    }

    /// 277：Clarify 澄清卡——真高随问长与选项数
    /// 42–210，专属公式逐形态对拍（含长选项折行）
    func testClarifyCardFitsComposer() {
        let composer = makeComposer(
            ledger: ChatRowStateLedger()
        )
        let forms: [(String, String)] = [
            ("短问无选项", #"{"question":"继续吗？"}"#),
            ("短问两选项", #"{"question":"要现在部署吗？","choices":["好的，现在部署","先等等"]}"#),
            ("长问三选项", #"{"question":"这条记录在服务端有两份口径不一致的副本，一份是上周部署时留下的旧账，一份是今天新写的，你希望我以哪一份为准继续处理？","choices":["以今天新写的为准","以旧账为准","先把两份都导出给我看一遍再决定"]}"#),
            ("长选项折行", #"{"question":"选哪种处理方式？","choices":["直接删掉旧的那一份记录，不再保留任何备份"]}"#),
        ]
        for (index, form) in forms.enumerated() {
            let card = structuredCard(
                "fit-clarify-\(index)", "clarify",
                arguments: form.1
            )
            let prompt = ClarifyPromptParser.parse(from: card)!
            assertFit(
                "Clarify卡·\(form.0)",
                view: AnyView(
                    ClarifyPromptCardView(prompt: prompt) { _ in }
                        .environment(\.dynamicTypeSize, .large)
                ),
                width: contentW,
                expected: composer.clarifyCardHeight(
                    prompt, width: contentW
                )
            )
            if index == 0 {
                assertRouting(
                    "Clarify卡", card: card,
                    dedicated: composer.clarifyCardHeight(
                        prompt, width: contentW
                    ),
                    composer: composer
                )
            }
        }
    }

    /// 277：Terminal 终端卡——默认收起形态对拍
    /// （命令限 2 行、有产出多一行切换行）
    func testTerminalCardFitsComposer() {
        let composer = makeComposer(
            ledger: ChatRowStateLedger()
        )
        let forms: [(String, ToolCard)] = [
            ("短命令运行中", structuredCard(
                "fit-term-0", "terminal",
                arguments: #"{"command":"ls"}"#
            )),
            ("长命令带输出", structuredCard(
                "fit-term-1", "terminal",
                result: "line1\nline2\nline3\nline4",
                arguments: #"{"command":"docker logs hermes --since 2026-11-29T00:00:00 --tail 200 | grep -E \"error|401\" | head -50"}"#
            )),
            ("短命令失败带输出", structuredCard(
                "fit-term-2", "terminal", result: "boom",
                failed: true,
                arguments: #"{"command":"systemctl restart hermes"}"#
            )),
            ("短命令落定无输出", structuredCard(
                "fit-term-3", "terminal", result: "",
                arguments: #"{"command":"pwd"}"#
            )),
        ]
        for form in forms {
            let parsed = TerminalExecutionParser.parse(
                from: form.1
            )!
            assertFit(
                "Terminal卡·\(form.0)",
                view: AnyView(
                    TerminalExecutionCardView(card: parsed)
                        .environment(\.dynamicTypeSize, .large)
                ),
                width: contentW,
                expected: composer.terminalCardHeight(
                    parsed, width: contentW
                )
            )
            if form.0 == "短命令运行中" {
                assertRouting(
                    "Terminal卡", card: form.1,
                    dedicated: composer.terminalCardHeight(
                        parsed, width: contentW
                    ),
                    composer: composer
                )
            }
        }
    }

    /// 云电脑折叠卡首屏按图标与两行标题的较大值预留高度。
    func testCloudCardFitsComposer() {
        for output in ["private: 请完成安全验证" as Any, ["output": "private: 请完成安全验证"] as Any] {
            let event = CanonicalEventParser.parse(["method": "event", "params": [
                "type": "tool.complete", "session_id": "test", "payload": [
                    "tool_id": "example", "tool_name": "browser_exec", "result": output
                ] as [String: Any]
            ] as [String: Any]])
            guard case .toolCompleted(_, _, let preview, _) = event?.envelope?.event else {
                return XCTFail("Missing browser completion")
            }
            XCTAssertEqual(preview, "请完成安全验证")
        }
        let ordinary = structuredCard("field", "browser_exec", title: "浏览网页",
                                      summary: "请完成安全验证", result: "普通登录页，密码或验证码登录")
        XCTAssertNil(CloudComputerActionParser.parse(from: ordinary))
        let verification = structuredCard("blocked", "browser_exec", title: "浏览网页",
                                          summary: "", result: "百度安全验证，请完成验证后继续")
        let stale = CanonicalEventParser.parse(["method": "event", "params": [
            "type": "tool.complete", "session_id": "test", "payload": [
                "tool_id": "t", "tool_name": "browser_exec", "result": ["captcha_required": false],
                "summary": "请完成安全验证"
            ] as [String: Any]
        ] as [String: Any]])
        guard case .toolCompleted(_, _, let preview, _) = stale?.envelope?.event else {
            return XCTFail("Missing browser completion")
        }
        XCTAssertTrue(preview.isEmpty)
        let dock = ChatLiveRunDockView(
            interactiveCards: [structuredCard("box", "box_view", title: "云电脑", summary: "打开", result: "done"), verification],
            pendingApproval: nil, pendingClarify: nil, onRespondApproval: { _, _ in }, onRespondClarify: { _, _ in })
        XCTAssertEqual(dock.latestComputer?.id, verification.id)
        XCTAssertTrue(dock.latestComputer?.card.browserVerificationOnly == true)
        XCTAssertTrue(dock.remainingCards.isEmpty)
        let notice = CloudComputerActionParser.parse(from: verification)
        XCTAssertEqual(notice?.needsTakeover, false)
        XCTAssertEqual(notice?.browserVerificationOnly, true)
        XCTAssertTrue(notice?.detail.isEmpty == true)
        let composer = makeComposer(
            ledger: ChatRowStateLedger()
        )
        let forms: [(String, ToolCard)] = [
            ("无桌面验证", verification),
            ("短题短详情", structuredCard(
                "fit-cloud-0", "box_view",
                title: "打开电脑画面",
                summary: "请登录后继续", result: "done"
            )),
            ("长题长详情", structuredCard(
                "fit-cloud-1", "computer_act",
                title: "在云电脑上打开电子表格并把第三季度的汇总数据逐行核对一遍",
                summary: "页面出现验证码，需要你完成人机验证",
                result: "done"
            )),
            ("运行中", structuredCard(
                "fit-cloud-2", "box_view",
                title: "打开电脑画面",
                summary: "等待你接管登录"
            )),
        ]
        for form in forms {
            let parsed = CloudComputerActionParser.parse(
                from: form.1
            )!
            let expected = composer.cloudCardHeight(
                parsed, width: contentW
            )
            // 默认折叠，只显示浏览器摘要，点击预览才增加桌面高度。
            assertFit(
                "Cloud卡·\(form.0)",
                view: AnyView(
                    CloudComputerActionCardView(card: parsed) { _ in }
                        .environment(AppState(demoMode: .connectPage))
                        .environment(\.dynamicTypeSize, .large)
                ),
                width: contentW, expected: expected
            )
            if form.0 == "短题短详情" {
                assertRouting(
                    "Cloud卡", card: form.1,
                    dedicated: expected,
                    composer: composer
                )
            }
        }
    }

    /// 277：Code 代码卡——默认形态（代码收起、
    /// 输出展开）对拍；输出块内距 20 与截断口径
    /// （stdout 1200/stderr 800）入公式
    func testCodeCardFitsComposer() {
        let composer = makeComposer(
            ledger: ChatRowStateLedger()
        )
        let forms: [(String, ToolCard)] = [
            ("短代码运行中", structuredCard(
                "fit-code-0", "python_repl",
                arguments: #"{"code":"print(1)"}"#
            )),
            ("两行输出", structuredCard(
                "fit-code-1", "python_repl",
                result: #"{"stdout":"hello\nworld"}"#,
                arguments: #"{"code":"print('hello')\nprint('world')"}"#
            )),
            ("长输出带错误带产物", structuredCard(
                "fit-code-2", "python_repl",
                result: #"{"stdout":"row1 ok\nrow2 ok\nrow3 ok\nrow4 ok\nrow5 ok\nrow6 ok\nrow7 ok\nrow8 ok","stderr":"warn: slow query\nwarn: retry once","note":"saved to /tmp/out/report.pdf"}"#,
                arguments: #"{"code":"import pandas as pd\ndf = pd.read_csv('q3.csv')\nprint(df.head(8))"}"#
            )),
            ("无代码一段输出", structuredCard(
                "fit-code-3", "python_repl",
                result: #"{"stdout":"42"}"#,
                arguments: ""
            )),
        ]
        for form in forms {
            let parsed = CodeExecutionParser.parse(
                from: form.1
            )!
            assertFit(
                "Code卡·\(form.0)",
                view: AnyView(
                    CodeExecutionCardView(card: parsed)
                        .environment(\.dynamicTypeSize, .large)
                ),
                width: contentW,
                expected: composer.codeCardHeight(
                    parsed, width: contentW
                )
            )
            if form.0 == "短代码运行中" {
                assertRouting(
                    "Code卡", card: form.1,
                    dedicated: composer.codeCardHeight(
                        parsed, width: contentW
                    ),
                    composer: composer
                )
            }
        }
    }

    /// 277：Elicitation 表单卡——未提交默认形态
    /// 对拍；四字段全型与开关/菜单单型形态共同
    /// 钉住两件控件定高常数（开关 31/菜单 27.33）
    func testElicitationCardFitsComposer() {
        let composer = makeComposer(
            ledger: ChatRowStateLedger()
        )
        let forms: [(String, ToolCard)] = [
            ("兜底单字段", structuredCard(
                "fit-eli-0", "mcp_elicitation",
                arguments: "plain"
            )),
            ("四字段全型", structuredCard(
                "fit-eli-1", "mcp_elicitation",
                result: #"{"server":"filesvc","title":"文件服务参数确认","message":"请补齐以下参数。","requestedSchema":{"type":"object","required":["name","token"],"properties":{"name":{"type":"string","title":"文件名","description":"要处理的文件名"},"token":{"type":"string","format":"password","title":"访问令牌"},"agree":{"type":"boolean","title":"是否覆盖","description":"覆盖已有文件"},"mode":{"type":"string","title":"模式","enum":["快速","完整"]}}}}"#
            )),
            ("长消息两字段", structuredCard(
                "fit-eli-2", "mcp_elicitation",
                result: #"{"server":"db","message":"这个操作会改动生产库里的一张表，需要你确认目标库名与执行窗口，两项都填好才能继续往下走。","requestedSchema":{"type":"object","properties":{"db":{"type":"string","title":"目标库名"},"window":{"type":"string","title":"执行窗口"}}}}"#
            )),
            ("开关单型", structuredCard(
                "fit-eli-3", "mcp_elicitation",
                result: #"{"server":"svc","message":"请确认。","requestedSchema":{"type":"object","properties":{"agree":{"type":"boolean","title":"是否覆盖","description":"覆盖已有文件"}}}}"#
            )),
            ("菜单单型", structuredCard(
                "fit-eli-4", "mcp_elicitation",
                result: #"{"server":"svc","message":"请确认。","requestedSchema":{"type":"object","properties":{"mode":{"type":"string","title":"模式","enum":["快速","完整"]}}}}"#
            )),
        ]
        for form in forms {
            let parsed = MCPElicitationParser.parse(
                from: form.1
            )!
            assertFit(
                "Elicitation卡·\(form.0)",
                view: AnyView(
                    MCPElicitationCardView(
                        prompt: parsed
                    ) { _ in }
                    .environment(\.dynamicTypeSize, .large)
                ),
                width: contentW,
                expected: composer.elicitationCardHeight(
                    parsed, width: contentW
                )
            )
            if form.0 == "兜底单字段" {
                assertRouting(
                    "Elicitation卡", card: form.1,
                    dedicated: composer.elicitationCardHeight(
                        parsed, width: contentW
                    ),
                    composer: composer
                )
            }
        }
    }

    func testToolGroupFitsComposer() {
        let ledger = ChatRowStateLedger()
        let composer = makeComposer(ledger: ledger)
        let cards = [
            sampleCard(id: "tc-fit-g1"),
            ToolCard(
                id: "tc-fit-g2", toolName: "read_file",
                category: .file,
                title: "读取文件",
                summary: "notes.md",
                result: "文件内容摘要一行",
                resultFailed: false,
                arguments: nil
            ),
        ]
        let groupKey = "toolgroup-fit"
        assertFit(
            "工具组收起",
            view: AnyView(
                ToolCardGroupView(
                    cards: cards, expansionKey: groupKey,
                    ledger: ledger
                )
                .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: composer.toolGroupHeight(
                cards: cards, groupKey: groupKey
            )
        )
        ledger.setExpansion(true, for: groupKey)
        ledger.setExpansion(
            true,
            for: ChatRowStateKeys.toolGroupCard(
                groupKey: groupKey, cardID: cards[1].id
            )
        )
        assertFit(
            "工具组展开（含内卡展开）",
            view: AnyView(
                ToolCardGroupView(
                    cards: cards, expansionKey: groupKey,
                    ledger: ledger
                )
                .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: composer.toolGroupHeight(
                cards: cards, groupKey: groupKey
            )
        )
    }

    func testFileChipFitsComposer() {
        let composer = makeComposer(
            ledger: ChatRowStateLedger()
        )
        let path = "/opt/data/report.xlsx"
        assertFit(
            "文件牌",
            view: AnyView(
                FileChip(path: path) {}
                    .environment(AppState())
                    .environment(\.dynamicTypeSize, .large)
            ),
            width: contentW,
            expected: composer.fileChipHeight(
                path: path, width: contentW
            )
        )
    }

    // MARK: - 台账 185：间距跳变三落点

    /// 快照形态合成器（facet 手工注入——存在性/
    /// 交付 meta 逐值可控，不经实时 Store）
    private func makeSnapshotComposer(
        facets: ChatNativeRowFacets
    ) -> ChatNativeRowHeightComposer {
        ChatNativeRowHeightComposer(
            screenWidth: screenW,
            horizontalPadding: OneDayMetrics.pageGutter,
            sizeCategory: .large,
            boldText: false,
            displayScale: 3,
            agentDisplayName: "Hermes",
            emptyStateAvatarSize: 72,
            facets: facets
        )
    }

    /// 图片/交付/文件牌占位（清扫改钉，2026-11-
    /// 30）：图片槽三态恒按卡高占位——确证 missing
    /// 不再塌高（11b3538f「fix image row height」
    /// 定版摘除塌陷、循环注释为旧文）；交付 meta
    /// 未到改紧凑卡 64 占位（源码定版注释：不再
    /// 用 0 或 190 造成空白或隐身）
    func testUnverifiedSlotsReserveCardHeight() {
        // 路径须在下载根内（媒体行摘行门：
        // 根外路径整行留作纯文本、不进图片槽）
        let path = "/opt/data/cache/images/pic-185.png"
        let entry = ChatEntry(
            role: "assistant",
            // 远端图片现由 remoteImagePaths 给图卡。纯文本中的旧标记只走文件探测。
            content: "图在下面：",
            thread: nil, remoteImagePaths: [path]
        )
        var unverifiedFacets = ChatNativeRowFacets()
        unverifiedFacets.fileExistences = [:]
        let unverified = makeSnapshotComposer(
            facets: unverifiedFacets
        )
        var existsFacets = ChatNativeRowFacets()
        existsFacets.fileExistences = [path: .exists]
        let exists = makeSnapshotComposer(
            facets: existsFacets
        )
        var missingFacets = ChatNativeRowFacets()
        missingFacets.fileExistences = [path: .missing]
        let missing = makeSnapshotComposer(
            facets: missingFacets
        )
        let hUnverified = unverified.entryHeight(
            entry, dividerText: nil
        )
        let hExists = exists.entryHeight(
            entry, dividerText: nil
        )
        let hMissing = missing.entryHeight(
            entry, dividerText: nil
        )
        XCTAssertGreaterThanOrEqual(hExists, ChatImageSizing.cardHeight)
        XCTAssertEqual(
            hUnverified, hExists, accuracy: 0.5,
            "未定态行高须＝确证存在态（占位不翻转），"
                + "\(hUnverified) vs \(hExists)"
        )
        XCTAssertEqual(
            hMissing, hExists, accuracy: 0.5,
            "确证不存在不再塌高（11b3538f 定版），"
                + "差 \(hExists - hMissing)"
        )
        // 交付槽：meta 未到＝紧凑卡 64 占位
        XCTAssertEqual(
            unverified.deliveryItemHeight(id: "d-185"),
            64,
            "交付 meta 未到须按紧凑卡 64 占位"
        )
        // 文件牌：未定按牌高、确证不存在落文本高
        XCTAssertEqual(
            unverified.assistantFileChipHeight(path: path),
            exists.assistantFileChipHeight(path: path),
            accuracy: 0.5,
            "文件牌未定态须＝确证存在态（牌高占位）"
        )
        XCTAssertLessThan(
            missing.assistantFileChipHeight(path: path),
            exists.assistantFileChipHeight(path: path),
            "文件牌确证不存在须落文本高（小于牌高）"
        )
    }


}

/// §329 验证重建（生产链压测）：种子线程经真
/// ChatView 生产链造行（ChatEntry→nativeEntry-
/// Row 全 facet＋极端高差相邻排布），连续小步
/// 滚动（≈40pt/步＋部分 drain）自底向顶再回
/// 底——断言：不崩（跑完即证据）、滚动全程布
/// 局提供者零新增调用（无重建/无失效源）、
/// contentSize 逐值稳态、采用高与帧高逐行相
/// 等、间隙 24±2。旧 BTIER 压测（R3 ⑮′）保
/// 留对照、本例是其生产链替代门。
@MainActor
// MARK: - 生产链压测（§329／§374.3）
//
// 滚动稳定性断言口径（2026-12-05 改口径，滚动
// 重拟合诊断线定性 A）：滚动中的改高是设计内
// 一次性收敛——未入窗行持临界估算高，入窗
// 时由 settleProvisionalHeight 就地量测换确
// 高，每行恰 1 次、收敛后零反复
// （诊断 TRACE 实证：全行收敛后至 476 步终点
// 再无改高）。旧断言「装配后滚动全程零提供者
// 调用＋contentSize 逐值不动」与该设计正面冲
// 突——首趟滚动必然伴随收敛改高（基线实测：
// 主例提供者 168→546、contentSize −24），属
// 期望过期。现行口径：断言前先全程预滚动令全
// 行收敛（判据＝连续两趟全程滚动零提供者调用
// ＋高谱逐值不变＋contentSize 逐值不变，即
// provisional 全清的可观察等价信号——任一行
// 仍持临界高，入窗即触发就地量测、三信号必
// 动），其后取快照，断言窗内断言零新增提供者
// 调用＋contentSize 逐值不变＋高谱逐值不变。
// C 类估算校准（量级 ≤2pt）不在本口径内。
final class ChatNativeRowHeightProductionChainTests: XCTestCase {

    private final class DeviceWindow: UIWindow {
        override var safeAreaInsets: UIEdgeInsets {
            UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        }
    }

    private var window: DeviceWindow!
    private var swiftDataMount = SwiftDataTestMount()
    private var container: ModelContainer!

    override func tearDown() async throws {
        window?.rootViewController = nil
        window?.isHidden = true
        window = nil
        container = nil
        await swiftDataMount.release()
        try await super.tearDown()
    }

    // MARK: - facet 种子（一轮 14 行、极端高差相邻）

    private func facetEntries(
        thread: ChatThread, cycle: Int
    ) -> [ChatEntry] {
        let longMarkdown = (0..<8).map { i in
            """
            ## 第 \(i + 1) 节

            这是长回复的第 \(i + 1) 段正文，用来把行高拉到数百 pt 量级，与相邻的短行形成极端高差——真机崩溃正是发生在这种行集的上翻滚动里。

            - 要点一：量测与呈现同源
            - 要点二：行高回喂后框架不再修正
            """
        }.joined(separator: "\n\n")
        let codeLines = (0..<18).map {
            "let value\($0) = compute(\($0))"
        }.joined(separator: "\n")
        let codeText = """
        代码段：

        ```swift
        \(codeLines)
        ```

        代码之后一行收尾。
        """
        let tableGrid = """
        | 项目 | 状态 | 备注 |
        | --- | --- | --- |
        | 构建 | 通过 | 两轮 CI 全绿 |
        | 真机 | 待验 | 长会话上翻到顶三遍往返 |
        """
        let tableList = """
        | 甲 | 乙 | 丙 | 丁 | 戊 | 己 |
        | --- | --- | --- | --- | --- | --- |
        | 一 | 二 | 三 | 四 | 五 | 六 |
        """
        let taskText = """
        - [x] 已完成项
        - [ ] 待办项，文字长一点
        - [ ] 最后一项
        """
        let latin = Array(
            repeating: "abcd", count: 64
        ).joined(separator: " ")
        let card = ToolCard(
            id: "tc-chain-\(cycle)",
            toolName: "terminal", category: .terminal,
            title: "运行命令", summary: "ls",
            result: "done", resultFailed: false,
            arguments: nil
        )
        return [
            ChatEntry(
                role: "user", content: "嗯", thread: thread
            ),
            ChatEntry(
                role: "assistant", content: longMarkdown,
                thread: thread
            ),
            ChatEntry(
                role: "user", content: latin,
                thread: thread
            ),
            ChatEntry(
                role: "assistant", content: codeText,
                thread: thread
            ),
            ChatEntry(
                role: "assistant", content: tableGrid,
                thread: thread
            ),
            ChatEntry(
                role: "assistant", content: tableList,
                thread: thread
            ),
            ChatEntry(
                role: "assistant", content: taskText,
                thread: thread
            ),
            ChatEntry(
                role: "assistant", content: "结论一行。",
                thread: thread,
                reasoning: "思考过程第一行。\n思考过程第二行，稍长一点用来撑开折叠区。\n思考过程第三行收尾。",
                reasoningSeconds: 3
            ),
            ChatEntry(
                role: "tool", content: "", thread: thread,
                toolCard: card
            ),
            ChatEntry(
                role: "assistant", content: "",
                thread: thread,
                remoteImagePaths: ["/opt/data/img.png"]
            ),
            ChatEntry(
                role: "assistant",
                content: CardFence.fileDeliveryText(
                    deliveryID: "dlv_chain_\(cycle)", name: "chain", path: "") ?? "",
                thread: thread
            ),
            ChatEntry(
                role: "assistant", content: "",
                thread: thread, traceKey: "trace-\(cycle)",
                traceSnapshot: TraceEchoSnapshot(
                    headline: "Hermes 已完成检索",
                    targetLabel: "会话甲",
                    openableSessionID: nil,
                    outcome: "找到 3 条结果",
                    isFailed: false
                )
            ),
            ChatEntry(
                role: "assistant",
                content: "目标进度已更新",
                thread: thread, echoKey: "goal-\(cycle)"
            ),
            ChatEntry(
                role: "assistant", content: "",
                thread: thread,
                approvalKey: "wg:skills:rec-chain-\(cycle)"
            ),
        ]
    }

    // 每轮 14 个条目。terminal 与检索回告合入同一过程行，审批锚点仍占历史行。
    private let cycleCount = 3
    private let rowsPerCycle = 13

    private func checkGaps(
        in vc: ChatRootViewController,
        frame: (Int) throws -> CGRect
    ) throws {
        let processPrefix = ChatRowBuilder.processKey(token: "")
        XCTAssertEqual(vc.testSnapshotKeyOrder.filter { $0.hasPrefix(processPrefix) }.count, cycleCount)
        for cycle in 0..<cycleCount {
            // 用户与回答、跨卡片使用轮间距，连续正文使用组内距。
            for offset in [0, 2, 4, 5, 7, 11] {
                let index = cycle * rowsPerCycle + offset
                let gap = try frame(index + 1).minY - frame(index).maxY
                let expected = (offset == 4 || offset == 5)
                    ? OneDayMetrics.chatGroupGap : OneDayMetrics.chatTurnGap
                XCTAssertEqual(gap, expected, accuracy: 2, "行 \(index) 间距不符")
            }
        }
    }

    private func assembleSeededPage(
        entryCount: inout Int
    ) throws {
        let schema = Schema([ChatThread.self, ChatEntry.self])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true
            )]
        )
        swiftDataMount.retain(container)
        self.container = container

        let context = ModelContext(container)
        let thread = ChatThread(title: "主线")
        context.insert(thread)
        var total = 0
        for cycle in 0..<cycleCount {
            for entry in facetEntries(
                thread: thread, cycle: cycle
            ) {
                context.insert(entry)
                total += 1
            }
        }
        try context.save()
        entryCount = total

        let appState = AppState(
            client: DemoHermesClient(), demoMode: .connected
        )
        appState.router.drawerThreadSelection = thread.id
        appState.chatProcessVisibility = .init(showReasoning: true, showToolProgress: true)
        let host = UIHostingController(
            rootView: ChatView(overviewStore: nil)
                .environment(appState)
                .environment(\.locale, AppLocale.uiLocale)
                .modelContainer(container)
        )
        window = DeviceWindow(
            frame: CGRect(x: 0, y: 0, width: 402, height: 874)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    private func findNativeRootController()
        -> ChatRootViewController? {
        var found: ChatRootViewController?
        func walk(_ vc: UIViewController) {
            if let hit = vc as? ChatRootViewController {
                found = hit
            }
            for child in vc.children { walk(child) }
        }
        if let root = window.rootViewController { walk(root) }
        return found
    }

    private func waitUntil(
        timeout: TimeInterval = 25,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(
                until: Date().addingTimeInterval(0.1)
            )
        }
        return condition()
    }

    // MARK: - 预滚动收敛（2026-12-05 改口径）

    /// 全程滚动一趟：自当前位小步到顶、再小步
    /// 回底（40pt 一步、每 5 步部分 drain，与断
    /// 言滚动同式）——让每一行至少入窗一次，触
    /// 发设计内的入窗量测收敛
    private func fullScrollSweep(
        cv: UICollectionView
    ) {
        var y = cv.contentOffset.y
        var step = 0
        while y > 0 {
            y = max(0, y - 40)
            cv.contentOffset = CGPoint(x: 0, y: y)
            window.layoutIfNeeded()
            step += 1
            if step % 5 == 0 {
                RunLoop.main.run(
                    until: Date().addingTimeInterval(0.02)
                )
            }
        }
        // 回底目标在到顶后按当下 contentSize 重
        // 算（收敛改高会移动底位）
        let downTarget = max(
            0, cv.contentSize.height - cv.bounds.height
        )
        while y < downTarget {
            y = min(downTarget, y + 40)
            cv.contentOffset = CGPoint(x: 0, y: y)
            window.layoutIfNeeded()
            step += 1
            if step % 5 == 0 {
                RunLoop.main.run(
                    until: Date().addingTimeInterval(0.02)
                )
            }
        }
        // 趟末 drain：让就地量测引发的落定拍与异
        // 步回填 flush 干净再采样
        RunLoop.main.run(
            until: Date().addingTimeInterval(0.1)
        )
        window.layoutIfNeeded()
    }

    /// 等全行收敛：反复全程预滚动，直到连续两
    /// 趟全程滚动都不再引发任何收敛动静——趟
    /// 前趟后采用高谱逐值相同、提供者计数不
    /// 变、contentSize 高逐值不变（provisional
    /// 全清的可观察等价信号）
    private func awaitHeightConvergence(
        vc: ChatRootViewController,
        cv: UICollectionView
    ) -> Bool {
        var cleanSweeps = 0
        for _ in 0..<8 {
            let heightsBefore = vc.testAdoptedRowHeights
            let passesBefore =
                vc.testSectionProviderCallCount
            let sizeBefore = cv.contentSize.height
            fullScrollSweep(cv: cv)
            if vc.testAdoptedRowHeights == heightsBefore,
                vc.testSectionProviderCallCount
                    == passesBefore,
                abs(cv.contentSize.height - sizeBefore)
                    <= 0.5
            {
                cleanSweeps += 1
                if cleanSweeps >= 2 { return true }
            } else {
                cleanSweeps = 0
            }
        }
        return false
    }

    // MARK: - 主例

    func testProductionChainContinuousScrollIsStable()
        throws
    {
        // 组织钉死（清扫 G6 台账卫生，2026-11-30）：
        // 本例按多 section 组织写成；单 section 旗
        // 现行缺省开且跨测试进程残留会污染本例——
        // 显式置 false、收工清键（SingleSection
        // 变体同式置 true）
        UserDefaults.standard.set(
            false,
            forKey: ChatListSingleSectionFeature
                .defaultsKey
        )
        defer {
            UserDefaults.standard.removeObject(
                forKey: ChatListSingleSectionFeature
                    .defaultsKey
            )
        }
        var entryCount = 0
        try assembleSeededPage(entryCount: &entryCount)
        XCTAssertEqual(entryCount, 14 * cycleCount)
        let expectedSections = cycleCount * rowsPerCycle

        var controller: ChatRootViewController?
        let mounted = waitUntil {
            guard let hit = self.findNativeRootController()
            else { return false }
            self.window.layoutIfNeeded()
            controller = hit
            return hit.collectionView.numberOfSections
                == expectedSections
        }
        XCTAssertTrue(
            mounted,
            "生产链行集须装配齐（期望 \(expectedSections) 行）"
        )
        let vc = try XCTUnwrap(controller)
        let cv = vc.collectionView
        window.layoutIfNeeded()

        // 落定相位（§329 续修）：异步 facet（审
        // 批区 overview 就绪等）会在装配后改写采
        // 用高并触发合法重召——滚动断言只对稳态
        // 成立，故先等采用高谱与提供者计数连续
        // 三采样不变再取快照
        var stableSamples = 0
        var lastHeights = vc.testAdoptedRowHeights
        var lastPasses = vc.testSectionProviderCallCount
        let settled = waitUntil(timeout: 20) {
            window.layoutIfNeeded()
            let heights = vc.testAdoptedRowHeights
            let passes = vc.testSectionProviderCallCount
            if heights == lastHeights, passes == lastPasses,
                heights.count == expectedSections
            {
                stableSamples += 1
            } else {
                stableSamples = 0
                lastHeights = heights
                lastPasses = passes
            }
            return stableSamples >= 3
        }
        XCTAssertTrue(
            settled,
            "生产链行集须在滚动前落定（采用高谱与提供者计数稳定）"
        )

        // 预滚动收敛（2026-12-05 改口径，见类头
        // 注）：静止落定只覆盖已入窗行——未入窗行
        // 仍持临界估算高，断言滚动一开即被入窗量
        // 测改高。故先全程预滚动令全行收敛，快照
        // 与断言窗自此开始
        let converged = awaitHeightConvergence(
            vc: vc, cv: cv
        )
        XCTAssertTrue(
            converged,
            "生产链行集须在断言前全行收敛（连续两趟全程滚动零收敛动静）"
        )

        // 采用高谱：极端高差在席（长 markdown 行
        // 数百 pt、短行数十 pt）
        let adopted = vc.testAdoptedRowHeights
        XCTAssertEqual(adopted.count, expectedSections)
        XCTAssertGreaterThan(
            adopted.max() ?? 0, 500,
            "长 markdown 行采用高须成规模，实测最大 \(adopted.max() ?? -1)"
        )
        XCTAssertLessThan(
            adopted.min() ?? .infinity, 90,
            "短行/空形态行采用高须小，实测最小 \(adopted.min() ?? -1)"
        )

        // 采用高＝帧高（逐行）：.absolute 下布局不
        // 得再改写任何一行的高度
        func frame(at index: Int) throws -> CGRect {
            let attrs = cv.layoutAttributesForItem(
                at: IndexPath(item: 0, section: index)
            )
            return try XCTUnwrap(attrs).frame
        }
        for index in 0..<expectedSections {
            XCTAssertEqual(
                try frame(at: index).height,
                adopted[index], accuracy: 0.5,
                "行 \(index) 帧高须＝采用高（布局零修正）"
            )
        }
        try checkGaps(in: vc, frame: frame(at:))

        // 连续小步滚动（断言窗）：自底向顶、再回
        // 底（≈40pt 一步、每 5 步部分 drain 一
        // 次）——全行已在预滚动中收敛确高，窗内布
        // 局提供者零新增调用、contentSize 逐值不
        // 动、高谱逐值不变（无失效源、无再收敛）
        let steadySize = cv.contentSize
        let passesBefore = vc.testSectionProviderCallCount
        let maxOffset = max(
            0, steadySize.height - cv.bounds.height
        )
        var y = maxOffset
        var step = 0
        while y > 0 {
            y = max(0, y - 40)
            cv.contentOffset = CGPoint(x: 0, y: y)
            window.layoutIfNeeded()
            step += 1
            if step % 5 == 0 {
                RunLoop.main.run(
                    until: Date().addingTimeInterval(0.02)
                )
            }
        }
        while y < maxOffset {
            y = min(maxOffset, y + 40)
            cv.contentOffset = CGPoint(x: 0, y: y)
            window.layoutIfNeeded()
            step += 1
            if step % 5 == 0 {
                RunLoop.main.run(
                    until: Date().addingTimeInterval(0.02)
                )
            }
        }
        XCTAssertEqual(
            vc.testSectionProviderCallCount, passesBefore,
            "连续滚动全程布局提供者不得再被调用（无重建），\(passesBefore) → \(vc.testSectionProviderCallCount)"
        )
        XCTAssertEqual(
            cv.contentSize.height, steadySize.height,
            accuracy: 0.5,
            "滚动往返后 contentSize 须逐值不变"
        )
        XCTAssertEqual(
            vc.testAdoptedRowHeights, adopted,
            "滚动往返后采用高谱须逐值不变（确高行不再改高）"
        )
        for index in [0, 7, 21, expectedSections - 1] {
            XCTAssertEqual(
                try frame(at: index).height,
                adopted[index], accuracy: 0.5,
                "滚动后行 \(index) 帧高仍须＝采用高"
            )
        }
        print(
            "CHAIN-PASSES passes=\(vc.testSectionProviderCallCount) sections=\(expectedSections) content=\(steadySize.height)"
        )
    }

    // MARK: - §374.3 单 section 构造的生产链压测
    //
    /// §329 压测的单 section 变体：同一种子页、
    /// 同一生产链（真 ChatView 挂窗取行），仅布
    /// 局构造经 ChatListSingleSectionFeature 旗
    /// 翻为单 section——断言同口径：落定相位＋预
    /// 滚动收敛后采用高＝帧高逐行、间隙双令牌抽
    /// 样、收敛后断言窗内连续小步滚动往返提供者
    /// 零新增调用、contentSize 与高谱逐值不动
    /// （§329 成环在新构造下不复现的生
    /// 产链证据；托管内容与新构造的相互作用在
    /// 本例射程内、真机观察期仍归组版清单）
    func testProductionChainContinuousScrollIsStableSingleSection()
        throws
    {
        UserDefaults.standard.set(
            true,
            forKey: ChatListSingleSectionFeature
                .defaultsKey
        )
        defer {
            UserDefaults.standard.removeObject(
                forKey: ChatListSingleSectionFeature
                    .defaultsKey
            )
        }
        var entryCount = 0
        try assembleSeededPage(entryCount: &entryCount)
        XCTAssertEqual(entryCount, 14 * cycleCount)
        let expectedRows = cycleCount * rowsPerCycle

        var controller: ChatRootViewController?
        let mounted = waitUntil {
            guard let hit = self.findNativeRootController()
            else { return false }
            self.window.layoutIfNeeded()
            controller = hit
            return hit.collectionView.numberOfSections
                == 1
                && hit.collectionView
                    .numberOfItems(inSection: 0)
                    == expectedRows
        }
        XCTAssertTrue(
            mounted,
            "单 section 生产链行集须装配齐（期望 1 节 \(expectedRows) 行）"
        )
        let vc = try XCTUnwrap(controller)
        let cv = vc.collectionView
        window.layoutIfNeeded()

        // 落定相位（同 §329 续修口径）
        var stableSamples = 0
        var lastHeights = vc.testAdoptedRowHeights
        var lastPasses = vc.testSectionProviderCallCount
        let settled = waitUntil(timeout: 20) {
            window.layoutIfNeeded()
            let heights = vc.testAdoptedRowHeights
            let passes = vc.testSectionProviderCallCount
            if heights == lastHeights, passes == lastPasses,
                heights.count == expectedRows
            {
                stableSamples += 1
            } else {
                stableSamples = 0
                lastHeights = heights
                lastPasses = passes
            }
            return stableSamples >= 3
        }
        XCTAssertTrue(
            settled,
            "单 section 生产链行集须在滚动前落定（采用高谱与提供者计数稳定）"
        )

        // 预滚动收敛（同主例，2026-12-05 改口
        // 径）：断言前先全程预滚动令全行收敛
        let converged = awaitHeightConvergence(
            vc: vc, cv: cv
        )
        XCTAssertTrue(
            converged,
            "单 section 生产链行集须在断言前全行收敛（连续两趟全程滚动零收敛动静）"
        )

        let adopted = vc.testAdoptedRowHeights
        XCTAssertEqual(adopted.count, expectedRows)
        XCTAssertGreaterThan(
            adopted.max() ?? 0, 500,
            "长 markdown 行采用高须成规模，实测最大 \(adopted.max() ?? -1)"
        )
        XCTAssertLessThan(
            adopted.min() ?? .infinity, 90,
            "短行/空形态行采用高须小，实测最小 \(adopted.min() ?? -1)"
        )

        func frame(at index: Int) throws -> CGRect {
            let attrs = cv.layoutAttributesForItem(
                at: IndexPath(item: index, section: 0)
            )
            return try XCTUnwrap(attrs).frame
        }
        for index in 0..<expectedRows {
            XCTAssertEqual(
                try frame(at: index).height,
                adopted[index], accuracy: 0.5,
                "行 \(index) 帧高须＝采用高（单 section 布局零修正）"
            )
        }
        try checkGaps(in: vc, frame: frame(at:))

        let steadySize = cv.contentSize
        let passesBefore = vc.testSectionProviderCallCount
        let maxOffset = max(
            0, steadySize.height - cv.bounds.height
        )
        var y = maxOffset
        var step = 0
        while y > 0 {
            y = max(0, y - 40)
            cv.contentOffset = CGPoint(x: 0, y: y)
            window.layoutIfNeeded()
            step += 1
            if step % 5 == 0 {
                RunLoop.main.run(
                    until: Date().addingTimeInterval(0.02)
                )
            }
        }
        while y < maxOffset {
            y = min(maxOffset, y + 40)
            cv.contentOffset = CGPoint(x: 0, y: y)
            window.layoutIfNeeded()
            step += 1
            if step % 5 == 0 {
                RunLoop.main.run(
                    until: Date().addingTimeInterval(0.02)
                )
            }
        }
        XCTAssertEqual(
            vc.testSectionProviderCallCount, passesBefore,
            "单 section 连续滚动全程布局提供者不得再被调用（无重建），\(passesBefore) → \(vc.testSectionProviderCallCount)"
        )
        XCTAssertEqual(
            cv.contentSize.height, steadySize.height,
            accuracy: 0.5,
            "单 section 滚动往返后 contentSize 须逐值不变"
        )
        XCTAssertEqual(
            vc.testAdoptedRowHeights, adopted,
            "单 section 滚动往返后采用高谱须逐值不变（确高行不再改高）"
        )
        for index in [0, 7, 21, expectedRows - 1] {
            XCTAssertEqual(
                try frame(at: index).height,
                adopted[index], accuracy: 0.5,
                "滚动后行 \(index) 帧高仍须＝采用高"
            )
        }
        print(
            "CHAIN-PASSES-SINGLE passes=\(vc.testSectionProviderCallCount) rows=\(expectedRows) content=\(steadySize.height)"
        )
    }

}
