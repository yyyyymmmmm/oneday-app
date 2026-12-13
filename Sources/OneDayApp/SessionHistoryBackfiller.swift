import Foundation
import OneDayCore
import SwiftData

extension ChatEntry {
    var isHistorySteer: Bool {
        role == "user" && (turnPartRole == "steer"
            || (steerTargetRunID != nil && turnPartRole != "requeuedSteer"))
    }

    fileprivate var needsSteerBinding: Bool {
        role == "user" && turnPartRole == "steer" && serverRowID == nil
            && turnOwnerID != nil && clientMessageID?.isEmpty == false && sendState == .delivered
    }

    /// 旧版本可能把模型输入写回已经送达的气泡。待发原文、普通消息和助手引用均不处理。
    var historyDisplayContent: String {
        guard role == "user", serverRowID != nil else { return content }
        if turnPartRole == "steer" { return SessionHistoryImport.steerBody(in: content) ?? content }
        return clientMessageID == nil && turnPartRole != "submitted"
            ? SessionHistoryImport.projectedUserBody(content) : content
    }
}

/// 导入落盘单点（§331 自 ChatView.insertImported-
/// Entries 收口）：富内容项 → ChatEntry 的组装只此
/// 一份——导入首开（ChatView 分页路）与后台回补
/// （SessionHistoryBackfiller）共用，组装口径漂移
/// 无处藏。口径（0.8.0 P1 不变）：工具调用成卡、
/// 图片标记剥成路径、服务端时刻落 createdAt；工
/// 具卡 role="tool" 不进发送上下文（send 组装只
/// 取 user/assistant 正文）。
enum SessionHistoryInserter {
    /// 中断补充可能只有 Hermes 的模型侧中断标记，且本页只剩工具、补充和答案。
    /// 先认领已送达的本地气泡，再做缺失补齐。普通同文消息不能单凭内容认领。
    @discardableResult
    static func bindInterruptedSteers(
        _ page: [SessionMessage], in thread: ChatThread, context: ModelContext
    ) -> Int {
        guard page.contains(where: { SessionHistoryImport.isSteerRow($0) || $0.displayKind == "hidden" }),
              thread.entries.contains(where: \.needsSteerBinding) else { return 0 }
        let entries = thread.entries.filter { !$0.isDeleted && $0.thread?.id == thread.id }
        let users = entries.filter { $0.role == "user" }
        let ordered = SessionHistoryPagePlanner.chronological(page)
        let interruptedRows = ordered.indices.filter { index in
            if SessionHistoryImport.isSteerRow(ordered[index]) { return true }
            return index > 0 && ordered[index].role == "user" && ordered[index].displayKind == nil
                && ordered[index - 1].role == "assistant" && ordered[index - 1].displayKind == "hidden"
                && ordered[index - 1].toolCalls.isEmpty
        }
        guard !interruptedRows.isEmpty else { return 0 }
        func plain(_ row: ChatEntry) -> Bool {
            !row.isSystemAnchored && row.vaultReceiptService == nil && row.quote == nil
                && row.sourceQuote == nil && row.remoteImagePaths.isEmpty && row.remoteFilePaths.isEmpty
                && row.imageData == nil && row.imageDatasData == nil
        }
        var changed = 0
        var previousPrompt: Int?
        for (offset, row) in ordered.enumerated() where row.role == "user" {
            guard let rowID = Int(exactly: row.id), rowID > 0 else { continue }
            let typed = SessionHistoryImport.isSteerRow(row)
            defer { if !typed { previousPrompt = rowID } }
            guard interruptedRows.contains(offset), row.attachments.isEmpty, !row.content.isEmpty,
                  ordered.filter({ $0.id == row.id }).count == 1 else { continue }
            let promptRow = users.lazy.filter { !$0.isDeleted && $0.startsChatTurn }.compactMap(\.serverRowID)
                .filter { $0 < rowID }.max()
            guard let promptRow, promptRow > 0,
                  previousPrompt == nil || previousPrompt == promptRow else { continue }
            // An untyped row still requires a unique adjacent hidden checkpoint.
            if !typed {
                guard offset > 0 else { continue }
                let checkpoint = ordered[offset - 1].id
                guard checkpoint > Double(promptRow), checkpoint < row.id,
                      ordered.filter({ $0.id == checkpoint }).count == 1,
                      previousPrompt != nil || checkpoint == Double(promptRow) + 1 else { continue }
            }
            let prompts = users.filter { $0.startsChatTurn && $0.serverRowID == promptRow }
            guard prompts.count == 1, let owner = prompts.first else { continue }
            let candidates = users.filter {
                $0.turnOwnerID == owner.id && $0.isHistorySteer && $0.content == row.content
            }
            guard candidates.count == 1, let original = candidates.first,
                  original.needsSteerBinding, plain(original),
                  row.submissionID == nil || row.submissionID == original.clientMessageID,
                  !entries.contains(where: {
                      $0.turnOwnerID == owner.id && $0.turnPartRole == "answer"
                          && ($0.serverRowID.map { $0 < rowID } ?? false)
                  }),
                  !interruptedRows.contains(where: {
                      $0 > offset && ordered[$0].content == row.content && ordered[$0].submissionID == row.submissionID
                  }),
                  !users.contains(where: {
                      $0.startsChatTurn && $0.serverRowID == nil && $0.createdAt >= owner.createdAt
                          && ($0.content == row.content || $0.createdAt <= original.createdAt)
                  }),
                  !ordered.contains(where: {
                      $0.id > Double(promptRow) && $0.id < row.id && $0.role == "user" && $0.content == row.content
                  }) else { continue }
            // A truncated page must not claim a steer from an unrelated turn outside the page.
            if typed, previousPrompt == nil, row.submissionID == nil {
                guard let date = row.date, abs(date.timeIntervalSince(original.createdAt)) <= 30 else { continue }
            }
            let cached = entries.filter { !$0.isDeleted && $0.serverRowID == rowID }
            guard cached.count <= 1 else { continue }
            if let copy = cached.first {
                guard copy.role == "user", copy.clientMessageID == nil, copy.turnOwnerID == nil,
                      copy.turnPartRole == nil, copy.steerTargetRunID == nil, copy.sendState == nil,
                      copy.content == original.content, plain(copy),
                      mergeInterruptedTools(entries, from: copy.id, into: owner.id, context: context)
                else { continue }
                context.delete(copy)
            }
            original.serverRowID = rowID
            original.applyReactions(row.reactions)
            changed += 1
        }
        return changed
    }

    /// Some history surfaces omit the model-only sidecar. Once confirmed, a local
    /// server row binding must have the same turn semantics on every replay.
    static func projectedSteers(
        _ rows: [SessionMessage], in thread: ChatThread
    ) -> [SessionMessage] {
        guard rows.contains(where: { $0.role == "user" && $0.displayKind == nil }) else { return rows }
        let bound = thread.entries.filter {
            !$0.isDeleted && $0.isHistorySteer && $0.serverRowID != nil && $0.thread?.id == thread.id
        }
        guard !bound.isEmpty else { return rows }
        let byID = Dictionary(grouping: bound, by: \.serverRowID)
        return rows.map { row in
            guard row.role == "user", row.displayKind == nil, let rowID = Int(exactly: row.id), rowID > 0,
                  let group = byID[rowID], group.count == 1, let original = group.first,
                  original.historyDisplayContent == row.content,
                  row.submissionID == nil || original.clientMessageID == row.submissionID else { return row }
            return row.asConfirmedSteer()
        }
    }

    /// 旧副本可能已成为工具的错误轮边界。只处理直接引用该副本的历史工具，
    /// 同轮同一调用保留原对象、补回结果和思考。遇到其他引用或身份冲突则整组保留。
    private static func mergeInterruptedTools(
        _ entries: [ChatEntry], from copyID: UUID, into ownerID: UUID, context: ModelContext
    ) -> Bool {
        let linked = entries.filter { !$0.isDeleted && $0.turnOwnerID == copyID }
        guard !linked.isEmpty else { return true }
        let tools = entries.filter {
            !$0.isDeleted && $0.turnOwnerID == ownerID && $0.role == "tool" && $0.turnPartRole == "tool"
        }
        var matched: [(ChatEntry, ChatEntry)] = []
        var moved: [ChatEntry] = []
        var seen = Set<String>()
        for source in linked {
            guard source.role == "tool", source.turnPartRole == "tool", source.serverRowID == nil,
                  !source.isSystemAnchored, let card = source.toolCard, !card.id.isEmpty,
                  seen.insert(card.id).inserted else { return false }
            let hits = tools.filter { $0.toolCard?.id == card.id }
            guard hits.count <= 1 else { return false }
            guard let target = hits.first else { moved.append(source); continue }
            guard target.toolCard?.toolName == card.toolName,
                  !entries.contains(where: { $0.turnOwnerID == source.id }) else { return false }
            matched.append((source, target))
        }
        for source in moved { source.turnOwnerID = ownerID }
        for (source, target) in matched {
            if target.reasoning?.isEmpty != false { target.reasoning = source.reasoning }
            if target.reasoningSeconds == nil { target.reasoningSeconds = source.reasoningSeconds }
            if let original = target.toolCard, let incoming = source.toolCard,
               (original.result == nil && incoming.result != nil)
                    || (original.arguments == nil && incoming.arguments != nil) {
                let combined = ToolCard(
                    id: original.id, toolName: original.toolName, category: original.category,
                    title: original.title, summary: original.summary, result: original.result ?? incoming.result,
                    resultFailed: original.result == nil ? incoming.resultFailed : original.resultFailed,
                    arguments: original.arguments ?? incoming.arguments)
                if let data = try? JSONEncoder().encode(combined) { target.toolCardData = data }
            }
            context.delete(source)
        }
        return true
    }

    /// 旧记录可能同时保留本机补充气泡和带包装的服务端副本。仅凭同轮唯一配对修复。
    @discardableResult
    static func repairCachedSteers(in thread: ChatThread, context: ModelContext) -> Int {
        struct Key: Hashable {
            let owner: UUID
            let text: String
        }
        var local: [Key: [ChatEntry]] = [:]
        var remote: [Key: [ChatEntry]] = [:]
        var owner: UUID?
        var changed = 0
        let entries = thread.sortedEntries
        let referenced = Set(entries.compactMap(\.turnOwnerID))
        for entry in entries {
            if entry.startsChatTurn { owner = entry.id; continue }
            guard entry.role == "user", entry.turnPartRole == "steer" else { continue }
            let text = entry.historyDisplayContent
            if entry.content != text {
                entry.content = text
                changed += 1
            }
            guard let turnID = entry.turnOwnerID ?? owner, !text.isEmpty,
                  entry.quote == nil, entry.sourceQuote == nil,
                  entry.remoteImagePaths.isEmpty, entry.remoteFilePaths.isEmpty,
                  entry.imageData == nil, entry.imageDatasData == nil else { continue }
            let key = Key(owner: turnID, text: text)
            if entry.serverRowID != nil {
                remote[key, default: []].append(entry)
            } else if entry.turnOwnerID != nil, entry.clientMessageID != nil,
                      entry.sendState == .delivered {
                local[key, default: []].append(entry)
            }
        }
        for (key, candidates) in local where candidates.count == 1 {
            guard let rows = remote[key], rows.count == 1, let copy = rows.first,
                  copy.clientMessageID == nil, !referenced.contains(copy.id) else { continue }
            let original = candidates[0]
            original.serverRowID = copy.serverRowID
            original.applyReactions(copy.reactions)
            context.delete(copy)
            changed += 1
        }
        return changed
    }

    /// One instance belongs to one thread/import walk. Call IDs can recur
    /// across turns. Old tools without owners are read in place, never edited.
    final class ToolTurnIndex {
        private var userByRow: [Int: UUID] = [:]
        private var userDates: [Date: Set<UUID>] = [:]
        private var calls: [UUID: Set<String>] = [:]
        private var ownerless: [String: Set<Date>] = [:]

        init(_ entries: [ChatEntry]) {
            for entry in entries where !entry.isDeleted {
                if entry.startsChatTurn {
                    registerUser(entry)
                } else if entry.isHistorySteer, let row = entry.serverRowID, let owner = entry.turnOwnerID {
                    // 工具页可能始于中断后补充的行号，仍归原轮所有。
                    userByRow[row] = owner
                } else if entry.role == "tool", let id = entry.toolCard?.id,
                          entry.turnPartRole?.hasPrefix("partial") != true {
                    if let owner = entry.turnOwnerID {
                        calls[owner, default: []].insert(id)
                    } else {
                        ownerless[id, default: []].insert(entry.createdAt)
                    }
                }
            }
        }

        func registerUser(_ user: ChatEntry) {
            guard user.startsChatTurn else { return }
            if let row = user.serverRowID { userByRow[row] = user.id }
            userDates[user.createdAt, default: []].insert(user.id)
        }

        private func owner(at date: Date) -> UUID? {
            guard let boundary = userDates.keys.filter({ $0 <= date }).max(),
                  let ids = userDates[boundary], ids.count == 1 else { return nil }
            return ids.first
        }

        func owner(for item: SessionHistoryImport.RichItem, pageOwner: UUID?) -> UUID? {
            if let row = item.toolTurnRowID { return userByRow[row] }
            if let pageOwner { return pageOwner }
            // A page can begin halfway through a turn.
            if let source = item.toolSourceRowID,
               let userRow = userByRow.keys.filter({ $0 < source }).max() {
                return userByRow[userRow]
            }
            return item.date.flatMap { owner(at: $0) }
        }

        func userID(row: Int) -> UUID? { userByRow[row] }

        func admit(_ card: ToolCard, ownerID: UUID?, date: Date?) -> Bool {
            guard !card.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
            guard let ownerID else {
                // With no reliable boundary match only the exact timestamp.
                guard let date else { return true }
                return ownerless[card.id, default: []].insert(date).inserted
            }
            guard calls[ownerID, default: []].insert(card.id).inserted else { return false }
            return ownerless[card.id]?.contains(where: { owner(at: $0) == ownerID }) != true
        }
    }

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
            context.delete(duplicate)
            changed = true
        }
        if changed { try? context.save() }
    }

    /// 同一条回调在旧缓存里可能仍是 user。按本线程服务端行号原位纠正，
    /// 不按同文匹配，也不动用户自己发出的本地消息。
    @MainActor
    static func syncDelegationReceipts(
        _ items: [SessionHistoryImport.RichItem], in thread: ChatThread,
        context: ModelContext, insertMissing: Bool = true
    ) -> Bool {
        let receipts = items.filter {
            $0.role == "system" && ($0.serverRowID ?? 0) > 0
                && SessionHistoryImport.isDelegationReceipt($0.content)
        }
        guard !receipts.isEmpty else { return false }
        var labels = [Int: String]()
        for item in receipts {
            if let id = item.serverRowID { labels[id] = item.content }
        }
        var repaired = false
        for entry in thread.entries where !entry.isDeleted && !entry.isSystemAnchored {
            guard let id = entry.serverRowID, let label = labels[id],
                  entry.clientMessageID == nil, entry.role == "user" || entry.role == "system",
                  entry.role != "system" || entry.content != label else { continue }
            entry.role = "system"
            entry.content = label
            entry.turnOwnerID = nil
            entry.turnPartRole = nil
            entry.reasoning = nil
            entry.reasoningSeconds = nil
            entry.remoteFilePathsData = nil
            entry.remoteImagePathsData = nil
            entry.applyReactions([])
            repaired = true
        }
        // 落定对账只调用 visiblePage，不会再走整页插入。这里同样以行号幂等。
        return (insertMissing && insert(items: receipts, into: thread, context: context) > 0) || repaired
    }

    /// 先按行号合并最新版本，再处理正文、附件与选项；已缓存的普通气泡也服从 hidden。
    @MainActor
    static func visiblePage(
        _ messages: [SessionMessage], thread: ChatThread, context: ModelContext,
        insertReceipts: Bool = true
    ) -> [SessionMessage] {
        let visible = SessionHistoryImport.visibleTranscript(messages)
        // Bind inline file metadata before rendering the same page, including
        // searches and reconnects. Do not enqueue an unowned cross-account task.
        DeliveryStore.shared.ingest(visible.flatMap { $0.role == "system" ? [] : $0.attachments })
        let receipts = visible.filter { SessionHistoryImport.isDelegationReceipt($0) }
        let repaired = !receipts.isEmpty && syncDelegationReceipts(
            SessionHistoryImport.richItems(from: receipts), in: thread, context: context,
            insertMissing: insertReceipts
        )
        let hidden = hiddenRowIDs(messages: messages, visible: visible)
        let bound = bindInterruptedSteers(messages, in: thread, context: context)
        if deleteHiddenEntries(
            hidden, entries: thread.entries, context: context
        ) > 0 || bound > 0 || repaired {
            thread.historyLoadedCount = thread.entries.count
            try? context.save()
        }
        return projectedSteers(visible, in: thread)
    }

    /// hidden 行号集（纯判定，可离主线程算）：本页
    /// 标 hidden 且不在可见集里的行
    static func hiddenRowIDs(
        messages: [SessionMessage], visible: [SessionMessage]
    ) -> Set<Int> {
        func excluded(_ row: SessionMessage) -> Bool {
            row.displayKind == "hidden" || (row.role == "system" && SessionHistoryImport.isNotice(row.displayKind)
                && !SessionHistoryImport.isDelegationReceipt(row))
        }
        return Set(messages.filter(excluded).compactMap { Int(exactly: $0.id) })
            .subtracting(visible.filter { !excluded($0) }.compactMap { Int(exactly: $0.id) })
    }

    /// 删本地已缓存的 hidden 普通气泡，返回删除
    /// 数。不保存——保存时机归调用方（visiblePage
    /// 即时存、回补走查合并存）
    @discardableResult
    static func deleteHiddenEntries(
        _ hidden: Set<Int>, entries: [ChatEntry],
        context: ModelContext
    ) -> Int {
        guard !hidden.isEmpty else { return 0 }
        var removed = 0
        for entry in entries where !entry.isSystemAnchored && (entry.role == "user" || entry.role == "assistant"
            || (entry.role == "system" && SessionHistoryImport.isDelegationReceipt(entry.content))) {
            if let id = entry.serverRowID, id > 0, hidden.contains(id) {
                context.delete(entry)
                removed += 1
            }
        }
        return removed
    }

    /// 首次导入同样先执行可见性规则。
    @MainActor @discardableResult
    static func insert(
        messages: [SessionMessage], into thread: ChatThread,
        context: ModelContext
    ) -> Int {
        let visible = visiblePage(messages, thread: thread, context: context, insertReceipts: false)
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
        into thread: ChatThread, context: ModelContext,
        knownRowIDs: Set<Int>? = nil
    ) -> Int {
        insertReturningEntries(
            items: items, into: thread, context: context,
            knownRowIDs: knownRowIDs
        ).count
    }

    /// 同上并返回新落条目（分页回补跨页维护本地快
    /// 照/索引，不再每页重读 thread.entries 关系）。
    /// knownRowIDs：调用方已维护的消息行号集，
    /// 免每页全表扫一遍判重；缺席时现场组装（旧口
    /// 径）
    @discardableResult
    static func insertReturningEntries(
        items: [SessionHistoryImport.RichItem],
        into thread: ChatThread, context: ModelContext,
        knownRowIDs: Set<Int>? = nil,
        toolIndex: ToolTurnIndex? = nil
    ) -> [ChatEntry] {
        let tools = items.contains(where: { $0.toolCard != nil })
            ? (toolIndex ?? ToolTurnIndex(thread.entries)) : toolIndex
        var pageOwner: UUID?
        var knownRows = knownRowIDs ?? Set(thread.entries.compactMap(\.serverRowID))
        var inserted: [ChatEntry] = []
        for item in items {
            if let id = item.serverRowID, !knownRows.insert(id).inserted {
                if item.role == "user", !item.isSteer { pageOwner = tools?.userID(row: id) }
                continue
            }
            var ownerID: UUID?
            if let card = item.toolCard, let tools {
                ownerID = tools.owner(for: item, pageOwner: pageOwner)
                guard tools.admit(card, ownerID: ownerID, date: item.date) else { continue }
            }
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
            if item.isSteer {
                chatEntry.turnPartRole = "steer"
            } else if item.role == "user", item.submissionID?.isEmpty == false,
                      SessionHistoryImport.isRecoveryEnvelope(role: "user", content: item.content) {
                // 明确提交的协议样例跨重启仍是用户原话，不将远端提交号写入本机发件箱。
                chatEntry.turnPartRole = "submitted"
            }
            if item.toolCard != nil {
                chatEntry.turnOwnerID = ownerID
                chatEntry.turnPartRole = "tool"
            } else if chatEntry.startsChatTurn {
                tools?.registerUser(chatEntry)
                pageOwner = chatEntry.id
            }
            // 收敛包（P3-1）：引用槽位随落盘回填——
            // 正文已是拆净的干净正文，引用走槽位呈
            // 现，不再把线格式原文直写 content
            if let quote = item.quote {
                chatEntry.quoteRole = quote.role
                chatEntry.quoteContent = quote.content
            }
            chatEntry.applyReactions(item.reactions)
            context.insert(chatEntry)
            inserted.append(chatEntry)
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
    /// 返回本轮对账新钉的行号（分页回补并入行号
    /// 索引，5b；旧调用方忽略）
    @discardableResult
    static func reconcileReactions(
        items: [SessionHistoryImport.RichItem],
        entries: [ChatEntry],
        didRepairProjection: () -> Void = {}
    ) -> [Int] {
        // 候选预筛（5b）：指纹含正文全文，旧口径每
        // 页对全表条目逐个算指纹（含正文哈希）。先
        // 以（角色，时刻秒）廉价键圈候选——指纹必
        // 含此二字段，圈外条目不可能命中——只对候
        // 选算全指纹。配对语义不变
        struct CandidateKey: Hashable {
            let role: String
            let epochSeconds: Int
        }
        let candidateKeys = Set(items.compactMap { item -> CandidateKey? in
            guard item.serverRowID != nil else { return nil }
            let print = SessionHistorySync.fingerprint(of: item)
            return CandidateKey(
                role: print.role, epochSeconds: print.epochSeconds
            )
        })
        guard !candidateKeys.isEmpty else { return [] }
        var usersByRow: [Int: SessionHistoryImport.RichItem] = [:]
        for item in items where item.role == "user" {
            if let row = item.serverRowID { usersByRow[row] = item }
        }
        var byFingerprint: [HistoryFingerprint: [ChatEntry]] = [:]
        for entry in entries {
            // 旧气泡可能保留了更长的模型正文。同一行的展示投影先原位修正，再算指纹。
            if entry.role == "user", let row = entry.serverRowID, let item = usersByRow[row],
               (entry.clientMessageID == nil || item.isSteer), !entry.isSystemAnchored,
               entry.quote == nil, entry.sourceQuote == nil, item.quote == nil, item.sourceQuote == nil,
               !item.content.isEmpty, entry.content != item.content {
                entry.content = item.content
                if item.isSteer { entry.turnPartRole = "steer" }
                didRepairProjection()
            }
            let key = CandidateKey(
                role: entry.role,
                epochSeconds: Int(
                    entry.createdAt.timeIntervalSince1970.rounded()
                )
            )
            guard candidateKeys.contains(key) else { continue }
            byFingerprint[fingerprint(of: entry), default: []]
                .append(entry)
        }
        var newlyPinned: [Int] = []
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
                newlyPinned.append(rowID)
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
        return newlyPinned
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
    /// pinnedRowIDs/localCandidates：分页回补跨页
    /// 维护的索引（5b），传入则免每页全表扫；缺席
    /// 时现场组装（旧口径）。localCandidates 须为
    /// 已按下方同口径过滤的未钉桩助手段（本函数仍
    /// 按 createdAt 排序、判定口径不变）
    @discardableResult
    static func bindUnpinnedSegments(
        items: [SessionHistoryImport.RichItem],
        entries: [ChatEntry],
        isUnverified: (UUID) -> Bool,
        pinnedRowIDs: Set<Int>? = nil,
        localCandidates: [ChatEntry]? = nil
    ) -> [UUID] {
        let pinnedRowIDs = pinnedRowIDs ?? Set(
            entries.compactMap(\.serverRowID)
        )
        let serverItems = items.filter {
            $0.role == "assistant"
                && $0.serverRowID != nil
                && !pinnedRowIDs.contains($0.serverRowID!)
        }
        guard !serverItems.isEmpty else { return [] }
        // 候选恒以未钉桩为准：调用方缓存的候选表
        // 可能已被对账钉桩，误绑会覆写已钉条目
        let localEntries = (localCandidates ?? entries).filter {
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
            content: entry.historyDisplayContent, quote: entry.quote,
            attachmentPaths: entry.remoteImagePaths
                + entry.remoteFilePaths,
            toolCardID: entry.toolCard?.id, isSteer: entry.isHistorySteer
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
    /// ②同指纹仅合并身份相容的副本，思考和计时一起保留。
    /// ③累计快照按线程、用户边界和明确的轮归属分别处理。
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
        let knownQuoteTexts = Set(entries.map(\.historyDisplayContent))
        for entry in entries
        where entry.role == "user" && entry.quote == nil
            && entry.sourceQuote == nil {
            let normalized = SessionHistoryImport
                .normalizedUserContent(
                    entry.historyDisplayContent,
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
        // ② 秒级指纹只提供候选。遇到多条真实消息或不同轮次，不凭时间猜归属。
        struct Candidate: Hashable {
            let thread: UUID?
            let boundary: UUID?
            let fingerprint: HistoryFingerprint
        }
        let ordered = entries.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            if let x = a.serverRowID, let y = b.serverRowID, x != y { return x < y }
            if (a.serverRowID != nil) != (b.serverRowID != nil) { return a.serverRowID != nil }
            return a.id.uuidString < b.id.uuidString
        }
        var boundary: UUID?
        var groups: [Candidate: [ChatEntry]] = [:]
        let referenced = Set(entries.compactMap(\.turnOwnerID))
        for entry in ordered {
            if entry.role == "user" { boundary = entry.id }
            guard !entry.isSystemAnchored else { continue }
            let key = Candidate(thread: entry.thread?.id,
                                boundary: entry.role == "user" ? nil : boundary,
                                fingerprint: fingerprint(of: entry))
            groups[key, default: []].append(entry)
        }

        // 冲突时两份都保留。只有能完整接收元数据的同轮副本才允许删除。
        func transfer(_ source: ChatEntry, to target: ChatEntry) -> Bool {
            if let a = source.turnOwnerID, let b = target.turnOwnerID, a != b { return false }
            if let a = source.turnPartRole, let b = target.turnPartRole, a != b { return false }
            if let a = source.reasoning, !a.isEmpty,
               let b = target.reasoning, !b.isEmpty, a != b { return false }
            if let a = source.reasoningSeconds, let b = target.reasoningSeconds, a != b { return false }
            if target.reasoning?.isEmpty != false { target.reasoning = source.reasoning }
            if target.reasoningSeconds == nil { target.reasoningSeconds = source.reasoningSeconds }
            if target.turnOwnerID == nil { target.turnOwnerID = source.turnOwnerID }
            if target.turnPartRole == nil { target.turnPartRole = source.turnPartRole }
            if target.reactions.isEmpty, !source.reactions.isEmpty { target.applyReactions(source.reactions) }
            return true
        }

        var removedIDs = Set<UUID>()
        for (candidate, group) in groups where group.count > 1 {
            if let boundary = candidate.boundary,
               group.contains(where: { $0.turnOwnerID == nil }),
               group.contains(where: { $0.turnOwnerID != nil && $0.turnOwnerID != boundary }) {
                continue
            }
            guard Set(group.compactMap(\.serverRowID)).count <= 1,
                  Set(group.compactMap(\.clientMessageID)).count <= 1,
                  Set(group.compactMap(\.turnOwnerID)).count <= 1,
                  Set(group.compactMap(\.steerTargetRunID)).count <= 1 else { continue }
            let ranked = group.sorted { lhs, rhs in
                if referenced.contains(lhs.id) != referenced.contains(rhs.id) {
                    return referenced.contains(lhs.id)
                }
                if (lhs.clientMessageID != nil) != (rhs.clientMessageID != nil) {
                    return lhs.clientMessageID != nil
                }
                if (lhs.quote != nil) != (rhs.quote != nil) { return lhs.quote != nil }
                if (lhs.serverRowID != nil) != (rhs.serverRowID != nil) { return lhs.serverRowID != nil }
                return lhs.createdAt < rhs.createdAt
            }
            let keeper = ranked[0]
            for duplicate in ranked.dropFirst() {
                guard !referenced.contains(duplicate.id), keeper.id != duplicate.id,
                      duplicate.steerTargetRunID == keeper.steerTargetRunID,
                      duplicate.vaultReceiptService == keeper.vaultReceiptService,
                      transfer(duplicate, to: keeper) else { continue }
                if keeper.serverRowID == nil { keeper.serverRowID = duplicate.serverRowID }
                if keeper.clientMessageID == nil { keeper.clientMessageID = duplicate.clientMessageID }
                removedIDs.insert(duplicate.id)
                context.delete(duplicate)
            }
        }

        // ③ 显式轮归属不同即截断。旧数据没有轮标记时，仍允许在同一用户行下收敛。
        // 不能沿用已删除条目。正文拼接的重述没有唯一接收者，带思考时宁可保留。
        func converge(_ chain: [ChatEntry]) {
            guard chain.count > 1 else { return }
            let facts = chain.map {
                ConvergeEntryFact(role: $0.role, content: $0.content, isPinned: $0.serverRowID != nil,
                                  isAnchored: $0.isSystemAnchored, hasToolCard: $0.toolCard != nil)
            }
            let doomed = CumulativeEntryConverger.indicesToDelete(facts)
            var next: ChatEntry?
            for index in chain.indices.reversed() {
                let row = chain[index]
                guard doomed.contains(index) else {
                    next = row
                    continue
                }
                if let next, next.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    .hasPrefix(row.content.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    guard transfer(row, to: next) else { continue }
                } else if row.reasoning?.isEmpty == false || row.reasoningSeconds != nil || !row.reactions.isEmpty {
                    continue
                }
                removedIDs.insert(row.id)
                context.delete(row)
            }
        }
        var chain: [ChatEntry] = []
        for row in ordered where !removedIDs.contains(row.id) {
            if row.role != "assistant" || row.isSystemAnchored || row.toolCard != nil
                || row.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !row.remoteFilePaths.isEmpty || !row.remoteImagePaths.isEmpty {
                converge(chain)
                chain.removeAll(keepingCapacity: true)
                continue
            }
            if let previous = chain.last,
               previous.thread?.id != row.thread?.id || previous.turnOwnerID != row.turnOwnerID
                || previous.turnPartRole != row.turnPartRole {
                converge(chain)
                chain.removeAll(keepingCapacity: true)
            }
            chain.append(row)
        }
        converge(chain)
        return removedIDs.count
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

/// 请求只属于发起时的账号、模型上下文和服务器会话。切换前台线程不影响
/// 仍然有效的后台回补，退出账号、删除线程或重新绑定会话则丢弃在途结果。
@MainActor
struct SessionHistoryTarget {
    private let account: UUID
    private let appState: AppState
    private let thread: ChatThread
    private let context: ModelContext
    let sessionID: String

    init?(appState: AppState, thread: ChatThread, context: ModelContext) {
        guard !Task.isCancelled, appState.config != nil, thread.modelContext === context,
              !thread.isDeleted, let sessionID = thread.serverSessionID,
              !sessionID.isEmpty else { return nil }
        self.account = appState.accountGeneration
        self.appState = appState
        self.thread = thread
        self.context = context
        self.sessionID = sessionID
    }

    var isCurrent: Bool {
        !Task.isCancelled && appState.accountGeneration == account && appState.config != nil
            && thread.modelContext === context && !thread.isDeleted && thread.serverSessionID == sessionID
    }
}

/// 服务端历史后台回补（根治版包 2，DESIGN §331）：
/// §190 大厂对位——历史是渐进补齐的后台义务、不
/// 是打开/发送的前置（Muse／ChatGPT 同形态：
/// 先给可用会话、历史随后到齐）。一轮＝从头分页
/// 全拉（order=latest，无向后游标、offset 走查见
/// Core HistoryPageWalk），逐页按指纹去重落盘到
/// 既有线程；指纹对账使重拉天然幂等：已落条目
/// 不重复落、分页窗口漂移不丢不重、重复页终止
/// 不空转。本地索引整轮组装一遍逐页增量、纯解
/// 析离主线程、保存分批、存量收敛整轮一次（5b）。
/// 状态落线程三字段
/// （historyUnsynced/historyServerCount/history-
/// LoadedCount），呈现层据此安静标记、不弹窗。
@MainActor
final class SessionHistoryBackfiller {
    private let appState: AppState

    init(appState: AppState) {
        self.appState = appState
    }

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

    @discardableResult
    func backfill(
        thread: ChatThread, context: ModelContext
    ) async -> HistoryPullOutcome {
        guard let target = SessionHistoryTarget(appState: appState, thread: thread, context: context),
              !SideChatLink.isMergeBucket(target.sessionID) else { return .failed }
        let sessionID = target.sessionID
        // 分母先行：回读会话行刷新服务端总数（失败
        // 不拦拉取——总数未知时以分页拉尽判齐）
        let session = try? await appState.performAdmin(
            { client, config in
                try await client.serverSession(
                    config: config, id: sessionID
                )
            }
        )
        guard target.isCurrent else { return .failed }
        if let session { thread.historyServerCount = session.messageCount ?? 0 }
        // 5b 走查与增量索引：/messages 无向后游标
        // （口径见 Core HistoryPageWalk 注），offset
        // 翻页的终止/重复页判定收口走查状态机；本地
        // 索引（快照/指纹计数/行号集/未钉桩段）整轮
        // 只组装一遍、逐页增量维护——旧口径每页重扫
        // 全表算指纹、跑存量收敛、保存一次，长历史
        // 是页数×全表的平方账且全在主线程
        var walk = HistoryPageWalk(
            expectedTotal: thread.historyServerCount
        )
        var localEntries = thread.entries
        var fingerprintCounts: [HistoryFingerprint: Int] = [:]
        var knownRowIDs: Set<Int> = []
        var unpinnedAssistants: [ChatEntry] = []
        var toolIndex: SessionHistoryInserter.ToolTurnIndex?
        func rebuildIndex() {
            toolIndex = nil
            localEntries = thread.entries
            fingerprintCounts = [:]
            knownRowIDs = []
            unpinnedAssistants = []
            for entry in localEntries {
                fingerprintCounts[
                    SessionHistoryInserter.fingerprint(of: entry),
                    default: 0
                ] += 1
                if let rowID = entry.serverRowID {
                    knownRowIDs.insert(rowID)
                } else if entry.role == "assistant",
                          entry.toolCard == nil,
                          !entry.isSystemAnchored,
                          !entry.content.trimmingCharacters(
                              in: .whitespacesAndNewlines
                          ).isEmpty {
                    unpinnedAssistants.append(entry)
                }
            }
        }
        rebuildIndex()
        var offset = 0
        var pagesIngested = 0
        var pagesSinceSave = 0
        var walkStuck = false
        var walkExhausted = false
        // 台账 117 降级（§389）：分页被服务端以 400
        // invalid_pagination 拒时，本轮只许降级一次
        // 无参全量拉取（与打开链 §331 首屏降级同口
        // 径）；全量也失败才走既有部分/失败收尾
        var paginationFallbackUsed = false
        // §441：选择框播种候选——逐页按尾位规则
        // 更新（后页更新、末页为准）；收尾时再对
        // 本地线程尾位复核才入覆盖层
        var seedCandidate: (serverRowID: Int, options: MessageOptions)?
        // 一页（或全量降级的一整批）的落盘单点：纯
        // 解析（可见集/时序/富内容项/播种候选）离主
        // 线程算，主线程只做对账→绑定→去重→落新项
        // 的模型写入；分页与降级共用、不许两份漂移
        func ingest(_ page: [SessionMessage]) async {
            let prep = await Task.detached(priority: .utility) {
                let visible = SessionHistoryImport
                    .visibleTranscript(page)
                let ordered = SessionHistoryPagePlanner
                    .chronological(visible)
                return (
                    hidden: SessionHistoryInserter.hiddenRowIDs(
                        messages: page, visible: visible
                    ),
                    seed: OptionsCardLogic.seedCandidate(
                        in: ordered
                    ),
                    items: SessionHistoryImport.richItems(
                        from: ordered
                    )
                )
            }.value
            guard target.isCurrent else { return }
            // 网络和解析期间，尾同步或实时落定可能已写入同一页。
            if thread.entries.count != localEntries.count { rebuildIndex() }
            seedCandidate = prep.seed
            // hidden 删除是稀有路：删了就重建索引
            // （计数/行号/快照与删除后实况对齐）
            let bound = SessionHistoryInserter.bindInterruptedSteers(page, in: thread, context: context)
            let items: [SessionHistoryImport.RichItem]
            if bound > 0 && prep.items.contains(where: { $0.role == "user" && !$0.isSteer }) {
                let normalized = SessionHistoryInserter.projectedSteers(page, in: thread)
                items = SessionHistoryImport.richItems(from: SessionHistoryPagePlanner.chronological(
                    SessionHistoryImport.visibleTranscript(normalized)))
            } else {
                items = prep.items
            }
            let repairedReceipt = SessionHistoryInserter.syncDelegationReceipts(items, in: thread, context: context)
            if SessionHistoryInserter.deleteHiddenEntries(
                prep.hidden, entries: localEntries,
                context: context
            ) > 0 || bound > 0 || repairedReceipt {
                rebuildIndex()
            }
            // 台账 187：先对账（既有条目补钉＋镜像覆
            // 写）再落新项——新项落盘自带钉桩/镜像，
            // 不走对账口（防同页内自配）。对账新钉的
            // 行号并入行号集，后续页行号过滤认它
            var repairedProjection = false
            let newlyPinned = SessionHistoryInserter
                .reconcileReactions(
                    items: items, entries: localEntries,
                    didRepairProjection: { repairedProjection = true }
                )
            if repairedProjection { rebuildIndex() }
            knownRowIDs.formUnion(newlyPinned)
            for item in items where item.role == "user" {
                if let rowID = item.serverRowID,
                   newlyPinned.contains(rowID) {
                    toolIndex = nil
                }
            }
            // 历史成段二期：指纹含时刻秒，兜底落定
            // 段的合成时刻与服务端行时刻不等、指纹
            // 配不上——先按段绑定钉桩，再以行号＋指
            // 纹双过滤落新项，防同段重复落一份。未
            // 钉桩段只减不增（新落项自带行号），绑
            // 完即不再逐页扫。候选表先剔除刚被对账
            // 钉桩者——缓存候选若不刷新，已钉条目会
            // 被误绑到另一行、覆写正文并吞掉那行新
            // 项（149/150 实证）
            unpinnedAssistants.removeAll {
                $0.serverRowID != nil
            }
            if !unpinnedAssistants.isEmpty {
                let printsBeforeBind = Dictionary(
                    uniqueKeysWithValues: unpinnedAssistants.map {
                        ($0.id, SessionHistoryInserter.fingerprint(of: $0))
                    }
                )
                let boundIDs = SessionHistoryInserter
                    .bindUnpinnedSegments(
                        items: items, entries: localEntries,
                        isUnverified: {
                            UnverifiedEntryStore.shared
                                .contains($0)
                        },
                        pinnedRowIDs: knownRowIDs,
                        localCandidates: unpinnedAssistants
                    )
                if !boundIDs.isEmpty {
                    let bound = Set(boundIDs)
                    for entry in unpinnedAssistants
                    where bound.contains(entry.id) {
                        if let rowID = entry.serverRowID {
                            knownRowIDs.insert(rowID)
                        }
                        // 绑定覆写正文＝指纹变化：计数
                        // 旧减新增，与条目实况对齐
                        if let oldPrint = printsBeforeBind[entry.id] {
                            fingerprintCounts[oldPrint, default: 0] -= 1
                            fingerprintCounts[
                                SessionHistoryInserter
                                    .fingerprint(of: entry),
                                default: 0
                            ] += 1
                        }
                    }
                    unpinnedAssistants.removeAll {
                        bound.contains($0.id)
                    }
                    for id in boundIDs {
                        UnverifiedEntryStore.shared.clear(id)
                    }
                }
            }
            // 计数配对先行、行号过滤在后（见 unseenItems 注）
            let unseen = SessionHistorySync.unseenItems(
                items, existingCounts: fingerprintCounts
            ).filter { item in
                guard let rowID = item.serverRowID
                else { return true }
                return !knownRowIDs.contains(rowID)
            }
            if toolIndex == nil, unseen.contains(where: { $0.toolCard != nil }) {
                toolIndex = SessionHistoryInserter.ToolTurnIndex(localEntries)
            }
            let inserted = SessionHistoryInserter
                .insertReturningEntries(
                    items: unseen, into: thread,
                    context: context,
                    knownRowIDs: knownRowIDs, toolIndex: toolIndex
                )
            localEntries.append(contentsOf: inserted)
            // 索引只增实落条目（批内同行被 insert 判
            // 重跳过的项不预增计数，防吞后续同指纹项）
            for entry in inserted {
                fingerprintCounts[
                    SessionHistoryInserter.fingerprint(of: entry),
                    default: 0
                ] += 1
                if let rowID = entry.serverRowID {
                    knownRowIDs.insert(rowID)
                }
            }
            pagesIngested += 1
            pagesSinceSave += 1
            // 进度分子＝本地现有条目数（用户屏幕上实
            // 有的量）；处理量判据走 walk.uniqueCount
            thread.historyLoadedCount = localEntries.count
            // 保存分批：每 5 页落一次盘（中途被杀最
            // 多丢 4 页、指纹对账使重拉幂等），收尾
            // 必存；旧口径每页保存是主线程平方账一环
            if pagesSinceSave >= 5 {
                try? context.save()
                pagesSinceSave = 0
            }
            if ChatView.richItemsAffectFileLibrary(unseen) {
                appState.noteFileLibraryChanged()
            }
            // 页间让出主线程一拍：长走查不许把界面
            // 连续占满（解析已离主线程，模型写入按
            // 页分批）
            await Task.yield()
        }
        // 收尾单点：存量收敛整轮只跑一次（旧口径每
        // 页跑全表规范化＋合并）、计数据实、保存。
        // 一页都没落时不收敛（与旧口径首屏失败同）
        func finalizeRound() {
            if pagesIngested > 0 {
                SessionHistoryInserter.convergeStockDuplicates(
                    entries: localEntries, context: context
                )
                if localEntries.contains(where: { $0.isHistorySteer && $0.serverRowID == nil }) {
                    SessionHistoryInserter.repairCachedSteers(in: thread, context: context)
                }
            }
            thread.historyLoadedCount = thread.entries.count
            try? context.save()
            finalizeOptionsSeed(
                thread: thread, candidate: seedCandidate
            )
        }
        while true {
            guard target.isCurrent else { return .failed }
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
                guard target.isCurrent else { return .failed }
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
                    guard target.isCurrent else { return .failed }
                    paginationFallbackUsed = true
                    _ = walk.accept(
                        pageIDs: full.map(\.id),
                        currentOffset: offset
                    )
                    walkExhausted = true
                    await ingest(full)
                    break
                }
                guard target.isCurrent else { return .failed }
                // 降级口径：已落部分保留、未同步标记
                // 在位，整段失败呈现就此退役（§331）
                thread.historyUnsynced = true
                finalizeRound()
                return walk.uniqueCount > 0 ? .partial : .failed
            }
            guard target.isCurrent else { return .failed }
            // 重复页先判后落：整页已见的页不重复入
            // 库（去重本会全滤掉，但对账/收敛/保存的
            // 全表账照付）——走查终止、按未拉齐收尾
            let decision = walk.accept(
                pageIDs: page.map(\.id), currentOffset: offset
            )
            if decision == .stuck {
                walkStuck = true
                break
            }
            await ingest(page)
            switch decision {
            case .advance(let next):
                offset = next
            case .exhausted:
                walkExhausted = true
            case .stuck, .budgetExhausted:
                // 预算耗尽：本页已落、余量下轮续拉，
                // walkStuck 使收尾判 partial 不冒充齐
                walkStuck = true
            }
            if walkExhausted || walkStuck { break }
        }
        // 拉齐判据：唯一处理量对齐已知总数；总数未
        // 知时以短页拉尽为准。重复页卡死且未对齐＝
        // partial（保持未同步、下轮再对账），不许
        // 按页长累加冒充拉齐
        guard target.isCurrent else { return .failed }
        let complete = thread.historyServerCount > 0
            ? walk.uniqueCount >= thread.historyServerCount
            : walkExhausted && !walkStuck
        thread.historyUnsynced = !complete
        finalizeRound()
        return complete ? .complete : .partial
    }

    /// 轻量增量尾对账（消息可靠性三件套：服务端唯一真源＋按行号原位覆写＋待核验自愈）：
    /// 1) 尾增量拉取：若无待核验/未钉桩的本地助手条目，传 `afterRowID`（待服务端接入 `after_row_id` 后零开销）；
    ///    若存在待核验或未钉桩条目，则拉最近一页最新消息，确保能覆写半截兜底条目；
    /// 2) 按行号 upsert 唯一合并口（HQ graft）：
    ///    - 已钉桩条目（同 `serverRowID`）：若正文短于服务端或处于待核验集，原位覆盖为服务端全文并清标；
    ///    - 未钉桩条目（`serverRowID == nil`，如兜底落定的旁白段/终条段）：按段绑定判定（逐字→双向唯一前缀→单对时间窗）
    ///      原位钉桩并覆写为服务端全文，杜绝「指纹不同导致半截＋全文双份并存」；
    /// 3) 补插漏收轮次：剩余未命中 `serverRowID` 与指纹的服务端消息（如智能体主动发起的旁聊/服务端写入）
    ///    按序补插进聊天流。幂等无副作用，不弹窗不打断阅读。
    @discardableResult
    func syncTail(
        thread: ChatThread, context: ModelContext, limit: Int = 20
    ) async -> Int {
        guard let target = SessionHistoryTarget(appState: appState, thread: thread, context: context),
              !SideChatLink.isMergeBucket(target.sessionID) else { return 0 }
        let sessionID = target.sessionID

        let unverifiedStore = UnverifiedEntryStore.shared
        let hasPendingRepair = thread.entries.contains { entry in
            entry.needsSteerBinding || entry.role == "assistant"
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
            guard target.isCurrent else { return 0 }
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
        guard target.isCurrent, !page.isEmpty else { return 0 }
        let ordered = SessionHistoryPagePlanner.chronological(SessionHistoryInserter.visiblePage(page, thread: thread, context: context))
        let seedCandidate = OptionsCardLogic.seedCandidate(in: ordered)
        let items = SessionHistoryImport.richItems(from: ordered)

        // 历史按 ID 合并唯一口（HQ graft，1.0.36/371）：
        // 行号 upsert → submission_id 认领 → 顺序文本
        // 认领（跨秒同文只认原气泡）→ 真漏收才新插。
        // 指纹认领/指纹 unseen 整删出尾读（指纹
        // 含秒取整跨秒失配新插孪生即旧病）；段认领
        // 已收回规划器⑤（状态落定段与服务端全文不
        // 等时绑原段，2026-12-13 双份根因），存量双
        // 份由规划器⑥删未钉残留。存量回补
        // （backfill）仍走指纹一次性迁移，不进日常尾读。
        // 判定单点 Core HistoryMergePlanner，本处只执行
        let localFacts = thread.sortedEntries.map {
            HistoryMergePlanner.Local(
                id: $0.id, role: $0.role, content: $0.historyDisplayContent,
                serverRowID: $0.serverRowID,
                submissionID: $0.clientMessageID, isSteer: $0.isHistorySteer,
                createdAt: $0.createdAt,
                isUnverified: unverifiedStore.contains($0.id))
        }
        let serverFacts = items.map {
            HistoryMergePlanner.Server(
                role: $0.role, content: $0.content,
                serverRowID: $0.serverRowID,
                submissionID: $0.submissionID, isSteer: $0.isSteer,
                date: $0.date)
        }
        let actions = HistoryMergePlanner.plan(
            local: localFacts, server: serverFacts)
        var healedCount = 0
        var unseen: [SessionHistoryImport.RichItem] = []
        let entriesByID = Dictionary(
            uniqueKeysWithValues: thread.entries.map { ($0.id, $0) })
        for action in actions {
            switch action {
            case .insert(let serverIndex):
                unseen.append(items[serverIndex])
            case .deleteDuplicate(let localID):
                // 存量双份未钉残留：删之只留已钉份，
                // 同回复只出现一次（规划器⑥判定）
                if let duplicate = entriesByID[localID] {
                    unverifiedStore.clear(localID)
                    context.delete(duplicate)
                    healedCount += 1
                }
            case .upsert(let localID, let serverIndex),
                 .claimBySubmission(let localID, let serverIndex),
                 .claimByOrderedText(let localID, let serverIndex),
                 .claimBySegment(let localID, let serverIndex):
                guard let existing = entriesByID[localID]
                else { continue }
                let item = items[serverIndex]
                let isClaim = existing.serverRowID == nil
                if isClaim, let rowID = item.serverRowID {
                    existing.serverRowID = rowID
                    if let date = item.date {
                        existing.createdAt = date
                    }
                    healedCount += 1
                }
                let isUnverified = unverifiedStore.contains(existing.id)
                if item.isSteer, existing.role == "user", existing.turnPartRole != "steer" {
                    existing.turnPartRole = "steer"
                    healedCount += 1
                }
                if item.role == existing.role,
                   (item.content.count > existing.content.count
                    || item.isSteer
                    || (item.role == "user" && existing.clientMessageID == nil)
                    || isClaim
                    || (isUnverified && item.content != existing.content)) {
                    if existing.content != item.content {
                        existing.content = item.content
                        healedCount += 1
                    }
                    if !item.imagePaths.isEmpty && existing.remoteImagePaths.isEmpty {
                        existing.remoteImagePathsData = try? JSONEncoder().encode(item.imagePaths)
                    }
                    if !item.fileRefs.isEmpty && existing.remoteFilePaths.isEmpty {
                        existing.remoteFilePathsData = try? JSONEncoder().encode(item.fileRefs)
                    }
                    existing.applyReactions(item.reactions)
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
        }
        let inserted = SessionHistoryInserter.insert(
            items: unseen, into: thread, context: context
        )
        if inserted > 0 || healedCount > 0 {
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
