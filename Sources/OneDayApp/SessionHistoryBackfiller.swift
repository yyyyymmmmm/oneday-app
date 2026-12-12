import Foundation
import OneDayCore
import SwiftData

/// 导入落盘单点（§331 自 ChatView.insertImported-
/// Entries 收口）：富内容项 → ChatEntry 的组装只此
/// 一份——导入首开（ChatView 分页路）与后台回补
/// （SessionHistoryBackfiller）共用，组装口径漂移
/// 无处藏。口径（0.8.0 P1 不变）：工具调用成卡、
/// 图片标记剥成路径、服务端时刻落 createdAt；工
/// 具卡 role="tool" 不进发送上下文（send 组装只
/// 取 user/assistant 正文）。
/// 历史自动清理总闸（2026-12-12 先生定版协调
/// 序：保留 UI 历史数据，先关误删自动清理，
/// 真机三场景跑通再删旧路径）。关闸期：合并/
/// 转移照做，删除一律不执行——重复行宁可多留，
/// 不许自动清理误删历史。开闸须真机三场景
/// （正常/切后台/停止）跑通后另行拍板。
enum HistoryAutoCleanupPolicy {
    static let isEnabled = false
}

enum SessionHistoryInserter {
    /// 同一线程的 user 服务端行号唯一。优先保留本机发送对象及其草稿/发件箱身份。
    static func repairUserImageRows(in thread: ChatThread, context: ModelContext) {
        var rows: [Int: ChatEntry] = [:]
        var changed = false
        for entry in thread.entries where entry.role == "user" {
            if entry.clientMessageID == nil, !entry.remoteImagePaths.isEmpty,
               entry.content.contains("[screenshot") || entry.content.contains("[image]") {
                let cleaned = SessionHistoryImport.removingImagePlaceholders(
                    entry.content, imageCount: entry.remoteImagePaths.count)
                if cleaned != entry.content { entry.content = cleaned; changed = true }
            }
            guard let id = entry.serverRowID else { continue }
            guard let previous = rows[id] else { rows[id] = entry; continue }
            let keepEntry = entry.clientMessageID != nil && previous.clientMessageID == nil
                || (entry.clientMessageID == previous.clientMessageID && entry.imageData != nil && previous.imageData == nil)
            let (keeper, duplicate) = keepEntry ? (entry, previous) : (previous, entry)
            rows[id] = keeper
            if keeper.imageData == nil { keeper.imageData = duplicate.imageData }
            if keeper.imageDatasData == nil { keeper.imageDatasData = duplicate.imageDatasData }
            if keeper.remoteImagePaths.isEmpty { keeper.remoteImagePathsData = duplicate.remoteImagePathsData }
            if keeper.remoteFilePaths.isEmpty { keeper.remoteFilePathsData = duplicate.remoteFilePathsData }
            if keeper.reactions.isEmpty { keeper.applyReactions(duplicate.reactions) }
            if HistoryAutoCleanupPolicy.isEnabled {
                context.delete(duplicate)
            }
            changed = true
        }
        if changed { try? context.save() }
    }

    /// 先按行号合并最新版本，再处理正文、附件与选项；已缓存的普通气泡也服从 hidden。
    static func visiblePage(_ messages: [SessionMessage], thread: ChatThread, context: ModelContext) -> [SessionMessage] {
        let visible = SessionHistoryImport.visibleTranscript(messages)
        let hidden = Set(messages.lazy.filter { $0.displayKind == "hidden" }.compactMap { Int(exactly: $0.id) })
            .subtracting(visible.compactMap { Int(exactly: $0.id) })
        if !hidden.isEmpty {
            var removed = false
            for entry in thread.entries where !entry.isSystemAnchored && (entry.role == "user" || entry.role == "assistant") {
                if let id = entry.serverRowID, id > 0, hidden.contains(id) {
                    if HistoryAutoCleanupPolicy.isEnabled {
                        context.delete(entry)
                        removed = true
                    }
                }
            }
            if removed {
                thread.historyLoadedCount = thread.entries.count
                try? context.save()
            }
        }
        return visible
    }

    /// 首次导入同样先执行可见性规则。
    @discardableResult
    static func insert(
        messages: [SessionMessage], into thread: ChatThread,
        context: ModelContext
    ) -> Int {
        let visible = visiblePage(messages, thread: thread, context: context)
        let attachments = visible.flatMap(\.attachments)
        if !attachments.isEmpty {
            Task { @MainActor in
                DeliveryStore.shared.ingest(attachments)
            }
        }
        return insert(
            items: SessionHistoryImport.richItems(from: visible),
            into: thread, context: context
        )
    }

    /// 富内容项落盘（回补口径：指纹过滤在调用方，
    /// 此处只管组装插入）
    @discardableResult
    static func insert(
        items: [SessionHistoryImport.RichItem],
        into thread: ChatThread, context: ModelContext
    ) -> Int {
        var knownUsers = Set(thread.entries.compactMap { $0.role == "user" ? $0.serverRowID : nil })
        var inserted = 0
        for item in items {
            if item.role == "user", let id = item.serverRowID, !knownUsers.insert(id).inserted { continue }
            inserted += 1
            let chatEntry = ChatEntry(
                role: item.role, content: item.content,
                thread: thread, sourceQuote: item.sourceQuote,
                reasoning: item.reasoning,
                toolCard: item.toolCard,
                remoteImagePaths: item.imagePaths,
                remoteFilePaths: item.fileRefs
            )
            if let date = item.date {
                chatEntry.createdAt = date
            }
            // 台账 187：落盘同点钉桩＋反应镜像（坐标
            // 与真源镜像随条目出生即在位，呈现构建时
            // 同步已知、无异步补钉翻转）
            chatEntry.serverRowID = item.serverRowID
            // 收敛包（P3-1）：引用槽位随落盘回填——
            // 正文已是拆净的干净正文，引用走槽位呈
            // 现，不再把线格式原文直写 content
            if let quote = item.quote {
                chatEntry.quoteRole = quote.role
                chatEntry.quoteContent = quote.content
            }
            chatEntry.applyReactions(item.reactions)
            context.insert(chatEntry)
        }
        return inserted
    }

    /// 回补对账（台账 187）：拉回项与既有条目按回补
    /// 指纹配对——命中且未钉桩则补钉 serverRowID；
    /// 反应镜像恒以服务端值覆写（真源覆写自愈，
    /// applyReactions 同值不落写）。同指纹多条目按
    /// 序逐个配对（队列消费）：一条项只配一条目，
    /// 不许覆写两处。指纹口径与去重同源（Session-
    /// HistorySync.fingerprint），不另起配对口径
    static func reconcileReactions(
        items: [SessionHistoryImport.RichItem],
        entries: [ChatEntry]
    ) {
        var byFingerprint: [HistoryFingerprint: [ChatEntry]] = [:]
        for entry in entries {
            byFingerprint[fingerprint(of: entry), default: []]
                .append(entry)
        }
        for item in items {
            guard let rowID = item.serverRowID else { continue }
            let print = SessionHistorySync.fingerprint(of: item)
            guard var queue = byFingerprint[print],
                  !queue.isEmpty
            else { continue }
            guard let match = queue.firstIndex(where: { $0.serverRowID == rowID })
                ?? queue.firstIndex(where: { $0.serverRowID == nil }) else { continue }
            let entry = queue.remove(at: match)
            byFingerprint[print] = queue
            if entry.serverRowID == nil {
                entry.serverRowID = rowID
            }
            // 历史成段二期：存量条目思考缺席时以服
            // 务端聚合回填（已有思考不覆写——直播落
            // 定带时长口径优先）
            if entry.reasoning == nil,
               let reasoning = item.reasoning,
               !reasoning.isEmpty {
                entry.reasoning = reasoning
            }
            entry.applyReactions(item.reactions)
        }
    }

    /// 历史成段二期（2026-12-05）：未钉桩段绑定
    /// transcript 行身份。状态 output 兜底落定的
    /// 旁白段/终条段先以未钉桩条目在位，拉回服
    /// 务端行后按 Core HistorySegmentBinder 三相
    /// 判定逐段绑回自己的行（逐字→双向唯一前缀
    /// →单对时间窗），原位钉桩＋服务端真源覆写；
    /// 配不上的段保持未钉桩等下轮，绝不贪心误绑
    /// 把旁白气泡覆写成终条。尾对账与回补共用本
    /// 单点。返回已绑条目 id（调用方清待核验标）
    @discardableResult
    static func bindUnpinnedSegments(
        items: [SessionHistoryImport.RichItem],
        entries: [ChatEntry],
        isUnverified: (UUID) -> Bool
    ) -> [UUID] {
        let pinnedRowIDs = Set(
            entries.compactMap(\.serverRowID)
        )
        let serverItems = items.filter {
            $0.role == "assistant"
                && $0.serverRowID != nil
                && !pinnedRowIDs.contains($0.serverRowID!)
        }
        guard !serverItems.isEmpty else { return [] }
        let localEntries = entries.filter {
            $0.role == "assistant"
                && $0.serverRowID == nil
                && $0.toolCard == nil
                && !$0.isSystemAnchored
                && !$0.content.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ).isEmpty
        }.sorted { $0.createdAt < $1.createdAt }
        guard !localEntries.isEmpty else { return [] }
        let bindings = HistorySegmentBinder.bindings(
            local: localEntries.map {
                HistorySegmentBinder.LocalSegment(
                    content: $0.content,
                    createdAt: $0.createdAt,
                    isUnverified: isUnverified($0.id)
                )
            },
            server: serverItems.map {
                HistorySegmentBinder.ServerSegment(
                    rowID: $0.serverRowID!,
                    content: $0.content,
                    date: $0.date
                )
            }
        )
        var boundIDs: [UUID] = []
        for binding in bindings {
            let entry = localEntries[binding.localIndex]
            let item = serverItems[binding.serverIndex]
            entry.serverRowID = item.serverRowID
            if item.content != entry.content {
                entry.content = item.content
            }
            if !item.imagePaths.isEmpty
                && entry.remoteImagePaths.isEmpty {
                entry.remoteImagePathsData = try? JSONEncoder()
                    .encode(item.imagePaths)
            }
            if !item.fileRefs.isEmpty
                && entry.remoteFilePaths.isEmpty {
                entry.remoteFilePathsData = try? JSONEncoder()
                    .encode(item.fileRefs)
            }
            if entry.reasoning == nil,
               let reasoning = item.reasoning,
               !reasoning.isEmpty {
                entry.reasoning = reasoning
            }
            entry.applyReactions(item.reactions)
            boundIDs.append(entry.id)
        }
        return boundIDs
    }

    /// 本地条目 → 回补指纹（组装单点在 Core
    /// SessionHistorySync.fingerprint(role:…)，本
    /// 处只喂零件：干净正文＋引用槽位＋附件路径
    /// 集——与拉回项同口径，见 P4-1）
    static func fingerprint(
        of entry: ChatEntry
    ) -> HistoryFingerprint {
        SessionHistorySync.fingerprint(
            role: entry.role, date: entry.createdAt,
            content: entry.content, quote: entry.quote,
            attachmentPaths: entry.remoteImagePaths
                + entry.remoteFilePaths,
            toolCardID: entry.toolCard?.id
        )
    }

    /// 存量收敛（收敛包，2026-11-24）：修复前落盘的
    /// 线格式原文行在下一次回补时就地治，不等新数据
    /// 触发。三步（③为 2026-12-02 同轮去重包增补：
    /// 累积快照链收敛，判定见函数尾）：
    /// ①原地规范化：user 行、无引用槽位、正文能拆出
    /// 引用块的（修复前回补落的原文行），就地拆回
    /// （干净正文＋引用槽位）；单行无孪生也治——换
    /// 机导入的孤行靠这步回正呈现；
    /// ②同指纹合并（计数配对）：留存数＝max(不同
    /// serverRowID 数, 不同 clientMessageID 数, 1)
    /// ——同文同秒连发两条（两行号或两本地发送身
    /// 份）全保留，只合并超出计数者（导入孪生行）。
    /// 留存序：有引用槽位者胜（结构在位）→
    /// serverRowID 在位者胜（服务端锚）→ createdAt
    /// 早者胜。被并条目的 serverRowID 转移给首留
    /// 存者（已有则不动）；反应镜像只在首留存者为
    /// 空时接（镜像下轮对账以服务端真源覆写自
    /// 愈，不在此拼凑）；被并条目删除。返回删除条
    /// 数（观测/钉测用）
    @discardableResult
    static func convergeStockDuplicates(
        entries: [ChatEntry], context: ModelContext
    ) -> Int {
        // ① 原地规范化（校验集＝本线程各行正文：被
        // 引消息多半同线程在场）。可见漏出修复包
        // （2026-12-02，审计 L1/L2）扩围：规范化口
        // 径统一走 SessionHistoryImport.normalized-
        // UserContent——消息引用拆槽之外，来源引用
        // 块拆回来源槽位、提及指令头/本机上下文块
        // 剥净正文（修复前落盘的带头/带块行就地回
        // 正，不再把整块载荷当原话渲染）；附件路径
        // 本地未持有时一并回填（与 heal 同口径）
        let knownQuoteTexts = Set(entries.map(\.content))
        for entry in entries
        where entry.role == "user" && entry.quote == nil
            && entry.sourceQuote == nil {
            let normalized = SessionHistoryImport
                .normalizedUserContent(
                    entry.content,
                    knownQuoteTexts: knownQuoteTexts
                )
            if let quote = normalized.quote {
                entry.content = normalized.text
                entry.quoteRole = quote.role
                entry.quoteContent = quote.content
            } else if let sourceQuote = normalized.sourceQuote {
                entry.content = normalized.text
                switch sourceQuote {
                case .feed(let quote):
                    entry.feedPostID = quote.postID
                    entry.feedPostTitle = quote.title
                    entry.feedPostBody = quote.body
                    entry.feedPostSource = quote.sourceLine
                case .idea(let quote):
                    entry.ideaQuoteID = quote.ideaID
                    entry.ideaQuoteTitle = quote.title
                    entry.ideaQuoteBody = quote.body
                case .file(let quote):
                    entry.fileQuoteName = quote.name
                    entry.fileQuotePath = quote.path
                case .goal(let quote):
                    entry.goalQuoteCategory = quote.category.rawValue
                }
            } else if normalized.text != entry.content {
                entry.content = normalized.text
            } else {
                continue
            }
            if entry.remoteFilePaths.isEmpty,
               !normalized.fileRefs.isEmpty {
                entry.remoteFilePathsData =
                    try? JSONEncoder().encode(normalized.fileRefs)
            }
            if entry.remoteImagePaths.isEmpty,
               !normalized.imagePaths.isEmpty {
                entry.remoteImagePathsData =
                    try? JSONEncoder().encode(normalized.imagePaths)
            }
        }
        // ② 同指纹合并＋删除被并条目
        var groups: [HistoryFingerprint: [ChatEntry]] = [:]
        for entry in entries {
            groups[fingerprint(of: entry), default: []]
                .append(entry)
        }
        var removed = 0
        for group in groups.values where group.count > 1 {
            // 计数配对：不同行号/不同本地发送身份都
            // 是真实连发计数，留存数取两者较大者
            let keepCount = max(
                Set(group.compactMap(\.serverRowID)).count,
                Set(group.compactMap(\.clientMessageID)).count,
                1
            )
            guard group.count > keepCount else { continue }
            let ranked = group.sorted { lhs, rhs in
                if (lhs.quote != nil) != (rhs.quote != nil) {
                    return lhs.quote != nil
                }
                if (lhs.serverRowID != nil)
                    != (rhs.serverRowID != nil) {
                    return lhs.serverRowID != nil
                }
                // 带思考/轮归属的份优先留（2026-12-12：
                // 排名不看 reasoning 时思考随删份消失）
                let lhsThought = lhs.reasoning?.isEmpty == false
                let rhsThought = rhs.reasoning?.isEmpty == false
                if lhsThought != rhsThought {
                    return lhsThought
                }
                if (lhs.turnOwnerID != nil)
                    != (rhs.turnOwnerID != nil) {
                    return lhs.turnOwnerID != nil
                }
                return lhs.createdAt < rhs.createdAt
            }
            let keeper = ranked[0]
            for duplicate in ranked.dropFirst(keepCount) {
                if keeper.serverRowID == nil {
                    keeper.serverRowID = duplicate.serverRowID
                }
                if keeper.reactions.isEmpty,
                   !duplicate.reactions.isEmpty {
                    keeper.applyReactions(duplicate.reactions)
                }
                // 被删份的思考/归属转移给 keeper（与③
                // 累积链收敛同纪律：缺者才接）
                if keeper.reasoning?.isEmpty != false,
                   let reasoning = duplicate.reasoning,
                   !reasoning.isEmpty {
                    keeper.reasoning = reasoning
                    if keeper.reasoningSeconds == nil {
                        keeper.reasoningSeconds =
                            duplicate.reasoningSeconds
                    }
                }
                if keeper.turnOwnerID == nil {
                    keeper.turnOwnerID = duplicate.turnOwnerID
                    keeper.turnPartRole = duplicate.turnPartRole
                }
                if HistoryAutoCleanupPolicy.isEnabled {
                    context.delete(duplicate)
                    removed += 1
                }
            }
        }
        // ③ 累积快照链收敛（2026-12-02 同轮去重
        // 包）：修复前流式期状态口累积快照逐拍晋
        // 级落盘的「前条全文＋续写」条目对——指纹
        // 不等、②收不了。判定单源在 Core Cumula-
        // tiveEntryConverger（身份优先：已钉桩永
        // 不删；未钉桩靠前缀链＋同轮＋相邻三条件
        // 兜底），本处只喂事实（按 sortedEntries
        // 同序：行号优先、次 createdAt）并执行删
        // 除。被删条目的反应/思考若留存者缺，转
        // 移给其后最近的留存助手条目（与②的转移
        // 纪律同向：镜像不拼凑、缺者才接）
        let ordered = entries.sorted { a, b in
            switch (a.serverRowID, b.serverRowID) {
            case let (x?, y?):
                if x != y { return x < y }
                return a.createdAt < b.createdAt
            default:
                return a.createdAt < b.createdAt
            }
        }
        let facts = ordered.map { entry in
            ConvergeEntryFact(
                role: entry.role,
                content: entry.content,
                isPinned: entry.serverRowID != nil,
                isAnchored: entry.isSystemAnchored,
                hasToolCard: entry.toolCard != nil
            )
        }
        let doomed = CumulativeEntryConverger
            .indicesToDelete(facts)
        if !doomed.isEmpty {
            let doomedSet = Set(
                doomed.map { ordered[$0].id }
            )
            for index in doomed.sorted() {
                let duplicate = ordered[index]
                let survivor = ordered[(index + 1)...]
                    .first {
                        $0.role == "assistant"
                            && !doomedSet.contains($0.id)
                    }
                if let survivor {
                    if survivor.reactions.isEmpty,
                       !duplicate.reactions.isEmpty {
                        survivor.applyReactions(
                            duplicate.reactions
                        )
                    }
                    if survivor.reasoning == nil,
                       let reasoning = duplicate.reasoning,
                       !reasoning.isEmpty {
                        survivor.reasoning = reasoning
                    }
                }
                if HistoryAutoCleanupPolicy.isEnabled {
                    context.delete(duplicate)
                    removed += 1
                }
            }
        }
        return removed
    }
}

/// 历史回补一轮的结果：complete＝分页拉尽且处理
/// 量对齐服务端总数；partial＝中途失败/处理量未
/// 对齐，已落部分保留、待下轮续补；failed＝一页
/// 都没拉动（多为未登录/未连接，状态原样待触发）
enum HistoryPullOutcome: Equatable {
    case complete
    case partial
    case failed
}

/// 服务端历史后台回补（根治版包 2，DESIGN §331）：
/// §190 大厂对位——历史是渐进补齐的后台义务、不
/// 是打开/发送的前置（Muse／ChatGPT 同形态：
/// 先给可用会话、历史随后到齐）。一轮＝从头分页
/// 全拉（order=latest），逐页按指纹去重落盘到既
/// 有线程；指纹对账使重拉天然幂等：已落条目不重
/// 复落、分页窗口漂移不丢不重。状态落线程三字段
/// （historyUnsynced/historyServerCount/history-
/// LoadedCount），呈现层据此安静标记、不弹窗。
@MainActor
final class SessionHistoryBackfiller {
    private let appState: AppState

    init(appState: AppState) {
        self.appState = appState
    }

    /// 回补一轮。调用方负责触发时机与防重入（同一
    /// 线程同时只许一轮）；本函数只管拉与落
    @discardableResult
    /// 选择框播种收尾（§441）：候选行已落本地线
    /// 程且其后无 user 条目才入覆盖层——服务端是
    /// 唯一真源，本机只持瞬态呈现；线程尾位已变
    /// （本地更新）则不播种，失效侧安全
    private func finalizeOptionsSeed(
        thread: ChatThread,
        candidate: (serverRowID: Int, options: MessageOptions)?
    ) {
        guard let candidate else { return }
        let entries = thread.sortedEntries
        guard let index = entries.firstIndex(where: {
            $0.serverRowID == candidate.serverRowID
        }), !entries[(index + 1)...].contains(where: {
            $0.role == "user"
        }) else { return }
        appState.optionsOverlay.seed(
            threadID: thread.id,
            card: .init(
                serverRowID: candidate.serverRowID,
                options: candidate.options
            )
        )
    }

    /// 凭据卡播种（0.51.2）：与选择框的尾位规则不
    /// 同——凭据卡是行内历史构件，拉到的全部块按
    /// 行落位（过期/已处理态照样呈现）；块的呈现
    /// 以本地条目在位为前提，行未落地的块播了也
    /// 无行可挂、无副作用
    private func seedVaultBlocks(
        thread: ChatThread,
        items: [SessionHistoryImport.RichItem]
    ) {
        let entries: [(serverRowID: Int, block: MessageVaultRequest)] =
            items.compactMap { item in
                guard let block = item.vaultRequest,
                      let rowID = item.serverRowID
                else { return nil }
                return (serverRowID: rowID, block: block)
            }
        guard !entries.isEmpty else { return }
        appState.vaultRequestOverlay.seedAll(
            threadID: thread.id, entries: entries
        )
    }

    func backfill(
        thread: ChatThread, context: ModelContext
    ) async -> HistoryPullOutcome {
        guard let sessionID = thread.serverSessionID,
              !sessionID.isEmpty,
              !SideChatLink.isMergeBucket(sessionID),
              appState.config != nil
        else { return .failed }
        // 分母先行：回读会话行刷新服务端总数（失败
        // 不拦拉取——总数未知时以分页拉尽判齐）
        if let session = try? await appState.performAdmin(
            { client, config in
                try await client.serverSession(
                    config: config, id: sessionID
                )
            }
        ) {
            thread.historyServerCount = session.messageCount ?? 0
        }
        var offset = 0
        var processed = 0
        // 台账 117 降级（§389）：分页被服务端以 400
        // invalid_pagination 拒时，本轮只许降级一次
        // 无参全量拉取（与打开链 §331 首屏降级同口
        // 径）；全量也失败才走既有部分/失败收尾
        var paginationFallbackUsed = false
        // 一页（或全量降级的一整批）的落盘单点：对账
        // →指纹去重→落新项，分页与降级共用、不许两
        // 份实现漂移
        // §441：选择框播种候选——逐页按尾位规则
        // 更新（后页更新、末页为准）；收尾时再对
        // 本地线程尾位复核才入覆盖层
        var seedCandidate: (serverRowID: Int, options: MessageOptions)?
        func ingest(_ page: [SessionMessage]) {
            let ordered = SessionHistoryPagePlanner.chronological(SessionHistoryInserter.visiblePage(page, thread: thread, context: context))
            seedCandidate = OptionsCardLogic
                .seedCandidate(in: ordered)
            let items = SessionHistoryImport.richItems(
                from: ordered
            )
            seedVaultBlocks(thread: thread, items: items)
            // 台账 187：先对账（既有条目补钉＋镜像覆
            // 写）再落新项——新项落盘自带钉桩/镜像，
            // 不走对账口（防同页内自配）
            SessionHistoryInserter.reconcileReactions(
                items: items, entries: thread.entries
            )
            // 历史成段二期：指纹含时刻秒，兜底落定
            // 段的合成时刻与服务端行时刻不等、指纹
            // 配不上——先按段绑定钉桩，再以行号＋指
            // 纹双过滤落新项，防同段重复落一份
            let boundIDs = SessionHistoryInserter
                .bindUnpinnedSegments(
                    items: items, entries: thread.entries,
                    isUnverified: {
                        UnverifiedEntryStore.shared
                            .contains($0)
                    }
                )
            for id in boundIDs {
                UnverifiedEntryStore.shared.clear(id)
            }
            let knownRowIDs = Set(
                thread.entries.compactMap(\.serverRowID)
            )
            let existing = thread.entries.map {
                SessionHistoryInserter.fingerprint(of: $0)
            }
            // 计数配对先行、行号过滤在后（见 unseenItems 注）
            let unseen = SessionHistorySync.unseenItems(
                items, existing: existing
            ).filter { item in
                guard let rowID = item.serverRowID
                else { return true }
                return !knownRowIDs.contains(rowID)
            }
            SessionHistoryInserter.insert(
                items: unseen, into: thread, context: context
            )
            // 收敛包：存量原文行/重复行每页落盘后顺
            // 手收敛（原地规范化＋同指纹合并）——修
            // 复前落的账不许等新数据触发才治；下方
            // 计数在收敛后取、据实
            SessionHistoryInserter.convergeStockDuplicates(
                entries: thread.entries, context: context
            )
            processed += page.count
            // 进度分子＝本地现有条目数（用户屏幕上实
            // 有的量）；处理量只作下方对齐判据
            thread.historyLoadedCount = thread.entries.count
            try? context.save()
            if ChatView.richItemsAffectFileLibrary(unseen) {
                appState.noteFileLibraryChanged()
            }
        }
        while true {
            let page: [SessionMessage]
            do {
                page = try await appState.performAdmin { client, config in
                    try await client.sessionMessagesPage(
                        config: config, id: sessionID,
                        limit: SessionHistoryPagePlanner.pageSize,
                        offset: offset
                    )
                }
            } catch {
                // 台账 117：分页契约被拒（400 invalid_
                // pagination）先降级全量——服务端分页
                // 口径漂移不许让历史回补整轮瘫痪
                if !paginationFallbackUsed,
                   let hermesError = error as? HermesError,
                   hermesError.isPaginationRejected,
                   let full = try? await appState.performAdmin(
                       { client, config in
                           try await client.sessionMessages(
                               config: config, id: sessionID
                           )
                       }
                   ) {
                    paginationFallbackUsed = true
                    ingest(full)
                    break
                }
                // 降级口径：已落部分保留、未同步标记
                // 在位，整段失败呈现就此退役（§331）
                thread.historyUnsynced = true
                thread.historyLoadedCount = thread.entries.count
                try? context.save()
                finalizeOptionsSeed(thread: thread, candidate: seedCandidate)
                return processed > 0 ? .partial : .failed
            }
            ingest(page)
            guard let next = SessionHistoryPagePlanner.nextOffset(
                currentOffset: offset, receivedCount: page.count
            ) else { break }
            offset = next
        }
        finalizeOptionsSeed(thread: thread, candidate: seedCandidate)
        // 拉齐判据：分页已尽，且处理量对齐已知总数
        // （总数未知时以拉尽为准）。未对齐多因拉取
        // 期间会话又长了——保持未同步、下轮再对账
        if thread.historyServerCount == 0
            || processed >= thread.historyServerCount {
            thread.historyUnsynced = false
            thread.historyLoadedCount = thread.entries.count
            try? context.save()
            return .complete
        }
        thread.historyUnsynced = true
        try? context.save()
        return .partial
    }

    /// 轻量增量尾对账（消息可靠性三件套：服务端唯一真源＋按行号原位覆写＋待核验自愈）：
    /// 1) 尾增量拉取：若无待核验/未钉桩的本地助手条目，传 `afterRowID`（待服务端接入 `after_row_id` 后零开销）；
    ///    若存在待核验或未钉桩条目，则拉最近一页最新消息，确保能覆写半截兜底条目；
    /// 2) 按行号覆写＋未钉桩原位自愈：
    ///    - 已钉桩条目（同 `serverRowID`）：若正文短于服务端或处于待核验集，原位覆盖为服务端全文并清标；
    ///    - 未钉桩条目（`serverRowID == nil`，如兜底落定的旁白段/终条段）：按段绑定判定（逐字→双向唯一前缀→单对时间窗）
    ///      原位钉桩并覆写为服务端全文，杜绝「指纹不同导致半截＋全文双份并存」；
    /// 3) 补插漏收轮次：剩余未命中 `serverRowID` 与指纹的服务端消息（如智能体主动发起的旁聊/服务端写入）
    ///    按序补插进聊天流。幂等无副作用，不弹窗不打断阅读。
    @discardableResult
    func syncTail(
        thread: ChatThread, context: ModelContext, limit: Int = 20
    ) async -> Int {
        guard let sessionID = thread.serverSessionID,
              !sessionID.isEmpty,
              !SideChatLink.isMergeBucket(sessionID),
              appState.config != nil
        else { return 0 }

        let unverifiedStore = UnverifiedEntryStore.shared
        let hasPendingRepair = thread.entries.contains { entry in
            entry.role == "assistant"
                && entry.toolCard == nil
                && !entry.isSystemAnchored
                && (unverifiedStore.contains(entry.id) || entry.serverRowID == nil)
        }
        // 水位判定单点在 Core（2026-12-12）：回补
        // 未齐时不带水位——混排线程（local-* 时代
        // 大行号＋原主线旧行）带水位会把旧行与新
        // 回复挡在尾页外，回复落定后对账拉不到
        let maxKnownRowID = MainlineRebindPresentation
            .tailAfterRowID(
                pinnedRowIDs: thread.entries
                    .compactMap(\.serverRowID),
                hasPendingRepair: hasPendingRepair,
                historyUnsynced: thread.historyUnsynced)

        let page: [SessionMessage]
        do {
            page = try await appState.performAdmin { client, config in
                try await client.sessionMessagesPage(
                    config: config, id: sessionID,
                    limit: limit, offset: 0,
                    afterRowID: maxKnownRowID
                )
            }
        } catch {
            if let hermesError = error as? HermesError,
               hermesError.isPaginationRejected,
               let full = try? await appState.performAdmin({ client, config in
                   try await client.sessionMessages(
                       config: config, id: sessionID
                   )
               }) {
                page = Array(full.suffix(limit))
            } else {
                return 0
            }
        }
        guard !page.isEmpty else { return 0 }
        let ordered = SessionHistoryPagePlanner.chronological(SessionHistoryInserter.visiblePage(page, thread: thread, context: context))
        let seedCandidate = OptionsCardLogic.seedCandidate(in: ordered)
        let items = SessionHistoryImport.richItems(from: ordered)
        seedVaultBlocks(thread: thread, items: items)

        // 1) 对账既有条目：完全同指纹者补钉 serverRowID、同步反应
        SessionHistoryInserter.reconcileReactions(
            items: items, entries: thread.entries
        )

        var healedCount = 0
        var entriesByRowID: [Int: ChatEntry] = [:]
        for entry in thread.entries {
            if let rowID = entry.serverRowID {
                entriesByRowID[rowID] = entry
            }
        }

        // 2) 已钉桩条目按 serverRowID 原位覆写（修复截断或待核验条目）
        for item in items {
            guard let rowID = item.serverRowID,
                  let existing = entriesByRowID[rowID]
            else { continue }
            let isUnverified = unverifiedStore.contains(existing.id)
            if item.role == existing.role,
               (item.content.count > existing.content.count
                || (isUnverified && item.content != existing.content)) {
                existing.content = item.content
                if !item.imagePaths.isEmpty && existing.remoteImagePaths.isEmpty {
                    existing.remoteImagePathsData = try? JSONEncoder().encode(item.imagePaths)
                }
                if !item.fileRefs.isEmpty && existing.remoteFilePaths.isEmpty {
                    existing.remoteFilePathsData = try? JSONEncoder().encode(item.fileRefs)
                }
                existing.applyReactions(item.reactions)
                healedCount += 1
            }
            if existing.reasoning == nil,
               let reasoning = item.reasoning,
               !reasoning.isEmpty {
                existing.reasoning = reasoning
            }
            if isUnverified {
                unverifiedStore.clear(existing.id)
            }
        }

        // 3) 未钉桩段绑定行身份＋原位覆写（历史成
        // 段二期：判定单点 HistorySegmentBinder——
        // 逐字先行、双向唯一前缀、单对时间窗；旧
        // 逐行贪心首命中会把旁白段误绑终条行覆写
        // 成全文，段序串位）
        let boundIDs = SessionHistoryInserter
            .bindUnpinnedSegments(
                items: items, entries: thread.entries,
                isUnverified: {
                    unverifiedStore.contains($0)
                }
            )
        if !boundIDs.isEmpty {
            for id in boundIDs {
                unverifiedStore.clear(id)
            }
            healedCount += boundIDs.count
            for entry in thread.entries {
                if let rowID = entry.serverRowID {
                    entriesByRowID[rowID] = entry
                }
            }
        }

        // 4) 过滤掉已存在的 serverRowID 与指纹，补插服务端完整但手机端漏收的消息
        let knownRowIDs = Set(entriesByRowID.keys)
        let existingPrints = thread.entries.map {
            SessionHistoryInserter.fingerprint(of: $0)
        }
        // 计数配对先行、行号过滤在后（见 unseenItems 注）
        let unseen = SessionHistorySync.unseenItems(
            items, existing: existingPrints
        ).filter { item in
            guard let rowID = item.serverRowID else { return true }
            return !knownRowIDs.contains(rowID)
        }
        let inserted = SessionHistoryInserter.insert(
            items: unseen, into: thread, context: context
        )
        if inserted > 0 || healedCount > 0 {
            SessionHistoryInserter.convergeStockDuplicates(
                entries: thread.entries, context: context
            )
            thread.historyLoadedCount = thread.entries.count
            thread.updatedAt = Date()
            try? context.save()
        }
        if ChatView.richItemsAffectFileLibrary(unseen) {
            appState.noteFileLibraryChanged()
        }
        finalizeOptionsSeed(thread: thread, candidate: seedCandidate)
        return inserted + healedCount
    }
}

/// 兜底落定条目的持久化「待核验」账本（UserDefaults 存储 UUID 集合，零 SwiftData 迁移风险）：
/// 当某轮生成走兜底路径（未能从服务端 transcript 拉到全文、先拿本地流式拼接文本落定）时标记；
/// 下一次尾对账成功后原位覆写为服务端完整真源并清除标记。
@MainActor
final class UnverifiedEntryStore {
    static let shared = UnverifiedEntryStore()
    private static let storageKey = "oneday.chat.unverifiedEntryIDs"
    private var ids: Set<String>

    private init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.storageKey) ?? []
        self.ids = Set(saved)
    }

    func mark(_ id: UUID) {
        if ids.insert(id.uuidString).inserted {
            persist()
        }
    }

    func clear(_ id: UUID) {
        if ids.remove(id.uuidString) != nil {
            persist()
        }
    }

    func contains(_ id: UUID) -> Bool {
        ids.contains(id.uuidString)
    }

    private func persist() {
        // 保持有界，避免长期膨胀
        if ids.count > 200 {
            ids = Set(ids.prefix(200))
        }
        UserDefaults.standard.set(Array(ids), forKey: Self.storageKey)
    }
}
