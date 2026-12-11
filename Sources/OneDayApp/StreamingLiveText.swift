import Observation
import OneDayCore
import OneDayDesign
import SwiftUI

/// 直播轮唯一容器（2026-12-05 有序部件重构）。
///
/// 一轮只有一个有序部件数组（Core `OrderedTurnParts`，
/// 照 ChatBox contentParts / LibreChat parts）：思考/
/// 旁白/工具/终条/交互卡同列一序，直播事件只追加部件
/// 或更新部件状态。旧三套并存（段装配器＋时间线＋工具
/// 卡数组＋落定序标记）整类退役——活动行由末部件状态
/// 派生、落定序即部件序，不再有第二本账。
///
/// 细粒度订阅：`@Observable` 按属性追踪。部件数组本体
/// 不进观察面（正文逐字增长只写它，不惊动列表）；观察
/// 面只有结构代次（行增删开闭）、过程代次（思考/工具
/// 步变化）、已发布正文快照（逐字，只文字视图订）与
/// 滚动标题。
@Observable
@MainActor
final class ChatLiveTurnStore {
    var machine = RunTurnStateMachine()
    var reasoningStartedAt: Date?
    @ObservationIgnored var lastEventSeq = -1
    /// Canonical part fold (live == history RowBuilder input).
    @ObservationIgnored var segmentReducer = SegmentReducer()
    @ObservationIgnored private var queue = StreamingSmoothQueue()
    @ObservationIgnored private var queuedPartID: String?
    @ObservationIgnored private var publishedStructure = -1
    @ObservationIgnored private var sealedPresentation: [String: String] = [:]
    @ObservationIgnored private var sealedCards: [String: [CardFence]] = [:]
    // MARK: 观察面

    /// 打开段已发布正文（逐字快照，呈现层平滑口径；
    /// 真值在部件数组的文本部件里）。**只许尾行文字视
    /// 图读**——列表 body 路径读它会让整页每拍重算
    /// （2026-12-06 卡顿主因），body 路径一律读下面的
    /// hasPublishedText / publishedSegmentsSnapshot
    private(set) var publishedText = ""
    /// 按正文部件 id 发布的可见文本。独立气泡各自订阅
    /// 对应段，思考/工具边界不会把多段拼回一个气泡。
    private(set) var publishedSegments: [String: String] = [:]
    /// 有无正文（布尔观察面）：只在空↔非空翻转时通知，
    /// 列表 body 判「出不出气泡」只读它
    private(set) var hasPublishedText = false
    private(set) var visibleTextPartIDs: Set<String> = []

    var hasOpenPublishedText: Bool {
        _ = structureGeneration
        return structureParts.contains { $0.kind.isText && $0.isOpen && visibleTextPartIDs.contains($0.id) }
    }

    var hasRunningTool: Bool {
        _ = structureGeneration
        return structureParts.contains { ($0.kind == .tool || $0.kind == .interactive) && $0.isOpen }
    }
    /// 发布代次（StreamingLiveText 入场计划用）
    private(set) var generation = 0
    private(set) var isFirstBatch = true

    /// 结构代次：行的增删与开闭。外层 body 只观察它
    private(set) var structureGeneration = 0
    /// 过程代次：思考原文/工具步变化（活动行展开区订）
    private(set) var processGeneration = 0

    /// 滚动标题（直播期思考的一行动态标题）：轮询
    /// 写入、活动行订阅。nil＝无标题，活动行回落
    /// 微光推理尾巴
    private(set) var liveTitle: String?

    // MARK: 非观察面

    /// 有序部件数组本体（单一真源）
    /// 已发布正文的非观察副本：行高估算等 body 路径
    /// 读它，读了不建立观察依赖（高度同步仍由外层的
    /// 高度桶 livePublishedBucket 驱动）
    @ObservationIgnored private(set) var publishedSegmentsSnapshot: [String: String] = [:]
    /// Card fences per text part (same extract as history;
    /// open part only yields complete fences)
    @ObservationIgnored private(set) var publishedCardsSnapshot: [String: [CardFence]] = [:]
    @ObservationIgnored private(set) var turnParts = OrderedTurnParts()
    /// 结构快照：行构建与行高估算的输入，只在结构/
    /// 过程变化时整体拷贝，正文逐字增长不碰
    @ObservationIgnored private(set) var structureParts: [TurnPart] = []
    @ObservationIgnored private var lastToken = ""
    /// 已上屏标题的 seq：只增不减，不增不换
    @ObservationIgnored private var liveTitleSeq = 0

    // MARK: 部件读口（事件处理用，不进观察面）

    var sealedTextSegments: [String] { turnParts.sealedTextSegments }
    var currentText: String { turnParts.currentText }
    var hasCurrentText: Bool { turnParts.hasCurrentText }
    var fullTextSegments: [String] { turnParts.fullTextSegments }
    var mergedFullText: String { turnParts.mergedFullText }
    var toolCards: [ToolCard] { turnParts.toolCards }

    /// 活动派生（活动行成行与否的唯一判据）：终条在流
    /// 为 replying、不成行——气泡下不再挂状态行
    func activity() -> TurnActivity {
        turnParts.activity(
            liveTitle: liveTitle,
            hasPublishedText: hasOpenPublishedText
        )
    }

    func reset() {
        segmentReducer = SegmentReducer()
        turnParts.reset()
        publishedText = ""
        publishedSegments = [:]
        queue.reset()
        queuedPartID = nil
        publishedStructure = -1
        sealedPresentation = [:]
        sealedCards = [:]
        publishedSegmentsSnapshot = [:]
        publishedCardsSnapshot = [:]
        visibleTextPartIDs = []
        hasPublishedText = false
        generation = 0
        isFirstBatch = true
        structureParts = []
        lastToken = ""
        liveTitle = nil
        liveTitleSeq = 0
        structureGeneration += 1
        processGeneration += 1
    }

    /// 滚动标题落账：只收带标题且 seq 递增的响应；
    /// generating 的空标题、absent/failed、重复 seq
    /// 一律不写——已上屏标题不因空响应消失、不回退。
    /// resettingSeq＝门认领到新一轮：先清旧轮标题与
    /// seq 基线（旧标题不许在新轮赖着），再按守卫
    /// 收本响应
    func applyLiveTitle(
        _ response: ThinkingLiveTitleResponse,
        resettingSeq: Bool = false
    ) {
        if resettingSeq {
            liveTitleSeq = 0
            liveTitle = nil
        }
        guard let title = response.title, !title.isEmpty,
              response.seq > liveTitleSeq
        else { return }
        liveTitleSeq = response.seq
        liveTitle = title
    }

    /// Smooth only the open text part. Sealed text is published in full once per structure change.
    func publish(now: TimeInterval, flush: Bool = false, tick: Bool = false) {
        let open = turnParts.parts.last { $0.kind.isText && $0.isOpen }
        if queuedPartID != open?.id {
            queuedPartID = open?.id
            queue.reset()
        }
        let structureChanged = publishedStructure != structureGeneration
        if structureChanged {
            publishedStructure = structureGeneration
            sealedPresentation = [:]
            sealedCards = [:]
            for part in turnParts.parts where part.kind.isText && !part.isOpen {
                let fence = CardFence.extract(
                    from: CitationMarker.strip(in: part.text))
                if !fence.strippedText.isEmpty {
                    sealedPresentation[part.id] = fence.strippedText
                }
                if !fence.cards.isEmpty {
                    sealedCards[part.id] = fence.cards
                }
            }
        }
        let snapshot: String?
        if let open {
            if tick, !flush {
                snapshot = queue.tick(now: now)
            } else {
                let offered = queue.offer(open.text, now: now)
                snapshot = flush ? queue.flush() ?? offered : offered
            }
        } else {
            snapshot = nil
        }
        guard structureChanged || snapshot != nil else { return }
        let openFence = open == nil
            ? (cards: [CardFence](), strippedText: "")
            : CardFence.extract(
                from: CitationMarker.strip(
                    in: snapshot ?? queue.publishedText))
        let openText = openFence.strippedText
        var segments = sealedPresentation
        if let open, !openText.isEmpty { segments[open.id] = openText }
        var cards = sealedCards
        if let open, !openFence.cards.isEmpty {
            cards[open.id] = openFence.cards
        }
        publishedCardsSnapshot = cards
        guard segments != publishedSegmentsSnapshot else { return }
        publishedText = openText
        publishedSegments = segments
        publishedSegmentsSnapshot = segments
        let visible = Set(segments.keys)
        if visible != visibleTextPartIDs { visibleTextPartIDs = visible }
        isFirstBatch = queue.publishCount <= 1
        generation += 1
        refreshTextFlag()
    }

    private static func displayText(_ text: String) -> String {
        CardFence.extract(from: CitationMarker.strip(in: text)).strippedText
    }

    /// 结构指纹变了才刷新快照并抬结构代次——正文
    /// 增长不进指纹、不抬代次
    private func syncStructure() {
        let token = turnParts.structureToken
        guard token != lastToken else { return }
        lastToken = token
        structureParts = turnParts.parts
        structureGeneration += 1
        refreshTextFlag()
    }

    /// 过程变化（思考原文/工具步）：刷新快照并抬过程
    /// 代次，结构代次只在指纹变化时同抬
    private func syncProcess() {
        structureParts = turnParts.parts
        processGeneration += 1
        syncStructure()
    }

    /// 布尔观察面单点：只在「有无正文」翻转时写——
    /// Swift 6.2 起 @Observable 对 Equatable 同值赋值不
    /// 发通知，加守卫是为了兼容更早的编译器
    private func refreshTextFlag() {
        let has = !publishedSegmentsSnapshot.isEmpty
        if hasPublishedText != has { hasPublishedText = has }
    }

    func appendThinking(_ delta: String, now: TimeInterval) {
        turnParts.appendThinking(delta, now: now)
        syncProcess()
    }

    /// 正文增量：只写部件数组，不抬任何代次（新段首
    /// 字建部件时指纹变化、结构代次自抬）
    func appendTextDelta(_ delta: String, now: TimeInterval, phase: TurnPartKind? = nil, offset: Int? = nil) {
        turnParts.appendTextDelta(delta, now: now, phase: phase, offset: offset)
        syncStructure()
    }

    /// `message.interim`（未流尽）：本步正文整体替换（见
    /// OrderedTurnParts.applyInterim）
    func applyInterim(_ text: String, now: TimeInterval) {
        turnParts.applyInterim(text, now: now)
        syncProcess()
    }

    /// `reasoning.available`：本步思考快照，插在本步正文前
    func applyStepReasoning(_ text: String, now: TimeInterval) {
        turnParts.applyStepReasoning(text, now: now)
        syncProcess()
    }

    func openTextSegment(index: Int, now: TimeInterval) {
        // 已在同一段打开：彻底静默（每增量一次的调用
        // 点，正文逐字走 publishedText 独立通道）
        if let open = turnParts.parts.last(where: {
            $0.kind.isText && $0.status == .running
        }), open.segmentIndex == index {
            return
        }
        turnParts.openTextSegment(index: index, now: now)
        syncStructure()
    }

    /// 段边界封存：返回封存段全文（空段 nil）
    @discardableResult
    func sealCurrentText(now: TimeInterval) -> String? {
        let sealed = turnParts.sealCurrentText(now: now)
        if sealed != nil { syncProcess() }
        return sealed
    }

    func appendTool(
        card: ToolCard, interactive: Bool, now: TimeInterval
    ) {
        turnParts.appendTool(
            card: card, interactive: interactive, now: now
        )
        syncProcess()
    }

    /// 文件部件到达（`message.part`）：即入有序部件
    /// 数组（恒在过程折叠外）；结构代次同抬，直播行
    /// 原位长出文件卡
    func appendFile(_ file: FilePart, now: TimeInterval) {
        turnParts.appendFile(file, now: now)
        syncProcess()
    }

    /// 本轮文件部件（直播行渲染用）
    var fileParts: [FilePart] { turnParts.fileParts }

    func updateTool(
        card: ToolCard, interactive: Bool, now: TimeInterval
    ) {
        turnParts.updateTool(
            card: card, interactive: interactive, now: now
        )
        syncProcess()
    }

    /// 续屏补卡：transcript 里有、部件数组里没有的
    /// 工具卡按到达序补进数组（已有同 id 不重起）
    func appendMissingToolCards(
        _ cards: [ToolCard],
        interactive: (ToolCard) -> Bool,
        now: TimeInterval
    ) {
        var changed = false
        for card in cards
        where !turnParts.parts.contains(where: {
            $0.toolID == card.id
        }) {
            turnParts.appendTool(
                card: card, interactive: interactive(card),
                now: now
            )
            changed = true
        }
        if changed { syncProcess() }
    }

    /// 累积快照续屏：对账通过且打开段变长才落账，
    /// 返回落账后的打开段全文（拒收 nil、一字不动）
    func applyCumulativeSnapshotIfLonger(
        _ snapshot: String, now: TimeInterval
    ) -> String? {
        var candidate = turnParts
        guard candidate.applyCumulativeSnapshot(
            snapshot, now: now
        ), candidate.currentText.count > turnParts.currentText.count
        else { return nil }
        turnParts = candidate
        syncProcess()
        return turnParts.currentText
    }

    @discardableResult
    func applyCumulativeSnapshot(
        _ snapshot: String, now: TimeInterval
    ) -> Bool {
        guard turnParts.applyCumulativeSnapshot(
            snapshot, now: now
        ) else { return false }
        syncProcess()
        return true
    }

    func applyTerminalOutput(
        _ output: String, now: TimeInterval
    ) {
        turnParts.applyTerminalOutput(output, now: now)
        syncProcess()
    }

    /// 终态定格：全部部件定格、末文本晋升终条，活动
    /// 自此恒为 none（终条下无活动行的机制保证）
    func settle(now: TimeInterval) {
        turnParts.settle(now: now)
        syncProcess()
    }

    func closeAll(now: TimeInterval) {
        turnParts.closeAll(now: now)
        syncProcess()
    }

    /// 断线恢复/续屏回填：整轮事件序一次性重建部件
    func restore(
        _ items: [OrderedTurnRestoreItem], now: TimeInterval
    ) {
        turnParts.restore(items, now: now)
        structureParts = turnParts.parts
        lastToken = turnParts.structureToken
        structureGeneration += 1
        processGeneration += 1
    }
}

/// 尾行局部观察壳：只订阅 `publishedText`，父级 ChatView
/// 不因逐字增量失效
struct StreamingLiveStoreView: View {
    let store: ChatLiveTurnStore
    var partID: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        StreamingLiveText(
            text: partID.map { store.publishedSegments[$0] ?? "" }
                ?? store.publishedText,
            entrancePlan: StreamingEntrance.plan(
                typewriterEnabled: true,
                reduceMotion: reduceMotion,
                isFirstBatchOfGeneration: store.isFirstBatch
            ),
            publishGeneration: store.generation
        )
        #if DEBUG
        .onChange(of: store.generation, initial: true) { _, generation in
            if generation > 0, generation <= 8,
               ProcessInfo.processInfo.arguments.contains("-odLiveReplyProbe") {
                ChatDiagTrace.record("live-reply-view batch=\(generation) chars=\(store.publishedText.count)")
            }
        }
        #endif
    }
}

/// §494 流式正文块级呈现：已闭合块走落定同路
/// MarkdownText；尾块 2026-12-05 起同走
/// MarkdownText（落定不抖收口：旧散文尾块走纯
/// 文本 Text(verbatim:)＋尖端淡入，与落定渲染
/// 两套度量、接缝必跳；尖端淡入依赖纯文本拼
/// 接、与 MarkdownText 冲突，随之整支退役——
/// 其曲线 150ms／bezier(0.23, 1, 0.32, 1) 与
/// 参照源码 REVEAL_TIMING 同值，退役只因载体
/// 冲突、非参数之误）。
struct StreamingLiveText: View {
    let text: String
    /// 入场计划（首批／Reduce Motion＝直显全量）；
    /// 2026-12-05 尖端淡入退役后本视图不再消费，
    /// 仅留作调用方契约（组装侧仍按其口径备参）
    let entrancePlan: StreamingEntrance.Plan
    /// 发布代次：变化即队列又推了一截目标正文
    let publishGeneration: Int

    var body: some View {
        let blocks = StreamingBlockSegmenter.blocks(for: text)
        let parts = Self.closedParts(of: blocks)
        let tail = StreamingBlockSegmenter.tailSource(of: blocks)
        let tailKind = tail.isEmpty
            ? nil
            : blocks.last(where: { $0.isTail })?.kind
        VStack(alignment: .leading, spacing: 0) {
            ForEach(
                Array(parts.enumerated()),
                id: \.element.block.index
            ) { pair in
                FrozenMarkdownBlock(source: pair.element.source)
                    .equatable()
                    .padding(
                        .bottom,
                        pair.offset == parts.count - 1
                            && tail.isEmpty
                            ? 0
                            : Self.gapAfter(
                                index: pair.offset,
                                parts: parts,
                                tailKind: tailKind
                            )
                    )
            }
            if !tail.isEmpty {
                tailView(for: tail)
            }
        }
    }

    /// 尾块呈现（2026-12-05 落定不抖收口）：散文
    /// 尾块改走 MarkdownText——与落定同渲染器同
    /// 度量，流式结束只是停住、无换装。旧纯文本
    /// Text(verbatim:)＋尖端淡入支整支退役（见
    /// 文件头注）
    private func tailView(for tail: String) -> some View {
        MarkdownText(tail)
    }

    // MARK: - 行高／块几何（流式分类口径）

    /// 估算宽口径注（2026-12-04 气泡限宽统一，
    /// 用户亲点）：取消「宽类」二分——整段在飞
    /// 文本与落定同走气泡封顶
    /// （bubbleMaxWidthFraction）后的内文宽，段
    /// 片量测一律以 wide＝false 钉死
    /// （composer.markdownHeight(_:wide:)）。呈现
    /// 与估算同读已发布快照、同拍翻转，落定换装
    /// 后行高由落定 markdownHeight 接管、同宽不
    /// 跳变。前身恒全宽口径（markdownHeightFull-
    /// Width）已于 2026-12-02 删除，勿复活
    static func estimatedHeight(
        for text: String,
        composer: ChatNativeRowHeightComposer
    ) -> CGFloat {
        let wide = false
        let blocks = StreamingBlockSegmenter.blocks(for: text)
        let parts = closedParts(of: blocks)
        let tail = StreamingBlockSegmenter.tailSource(of: blocks)
        let tailKind = tail.isEmpty
            ? nil
            : blocks.last(where: { $0.isTail })?.kind
        // 尾块同源化（2026-12-05 落定不抖收口）：
        // 尾块与前一闭合块同属散文并段集时，落定
        // 量测（markdownHeight 整段口径）会把两者
        // 并成一段量——紧排段（列表项等）的段距在
        // 装配层走 tight 口径、不是本函数的
        // paragraphSpacing，分开量再加段距必与落
        // 定差一截、接缝跳。故此界改合并量测（两
        // 源以空行连接、与闭合前缀同形态），界距
        // 不再另加；noteSeamHeight 桥保留兜底不变
        let tailMergesWithLastPart = !tail.isEmpty
            && tailKind?.isProseMergeable == true
            && parts.last?.block.kind.isProseMergeable == true
        var total: CGFloat = 0
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            if isLast && tailMergesWithLastPart {
                total += composer.markdownHeight(
                    part.source + "\n\n" + tail, wide: wide
                )
            } else {
                total += composer.markdownHeight(
                    part.source, wide: wide
                )
            }
            total += isLast
                    && (tail.isEmpty || tailMergesWithLastPart)
                ? 0
                : gapAfter(
                    index: index, parts: parts,
                    tailKind: tailKind
                )
        }
        if !tail.isEmpty && !tailMergesWithLastPart {
            total += composer.markdownHeight(tail, wide: wide)
        }
        return total
    }

    static func closedParts(
        of blocks: [StreamingBlock]
    ) -> [(block: StreamingBlock, source: String)] {
        blocks.compactMap { block in
            guard !block.isTail else { return nil }
            let source = StreamingBlockSegmenter
                .closedPrefix(of: [block])
            return source.isEmpty
                ? nil : (block: block, source: source)
        }
    }

    static func gapAfter(
        index: Int,
        parts: [(block: StreamingBlock, source: String)],
        tailKind: StreamingBlockKind? = nil
    ) -> CGFloat {
        guard index < parts.count - 1 else {
            if let tailKind,
               parts[index].block.kind.isProseMergeable,
               tailKind.isProseMergeable {
                return OneDayMetrics.paragraphSpacing
            }
            return OneDayMetrics.spacingSM
        }
        let here = parts[index].block.kind
        let next = parts[index + 1].block.kind
        return here.isProseMergeable && next.isProseMergeable
            ? OneDayMetrics.paragraphSpacing
            : OneDayMetrics.spacingSM
    }
}


/// 气泡先取内容自然宽度，再按行宽上限折行。背景与长按区域共用最终尺寸。
struct AssistantProseLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let width = min(maxWidth, proposal.width ?? maxWidth, ceil(content.sizeThatFits(.unspecified).width))
        let fitted = content.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: fitted.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}


/// 已闭合块冻结壳（2026-12-06 卡顿治本）：追加式增长下
/// 闭合块内容不再变化，按源文本判等让 SwiftUI 跳过其
/// body——每拍只重算尾块，不再整段重排版。MarkdownText
/// 带闭包、SwiftUI 无从判等，故包一层值语义壳
struct FrozenMarkdownBlock: View, @MainActor Equatable {
    let source: String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source
    }

    var body: some View {
        MarkdownText(source)
    }
}
