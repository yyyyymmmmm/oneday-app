import Foundation
import OneDayCore
import SwiftData

/// 同一轮的过程、临时保存和最终入库使用相同的部件顺序。
enum TurnProcessPreservation {
    /// Only user-facing summaries may cross a thread switch. A hidden delta
    /// can contribute elapsed time but its text must never be stored.
    struct Thought {
        var text: String?
        var seconds: Double?

        init(text: String? = nil, seconds: Double? = nil) {
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.text = trimmed?.isEmpty == false ? trimmed : nil
            self.seconds = seconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }

        mutating func append(_ other: Thought) {
            if let next = other.text {
                text = text.map { $0 + "\n\n" + next } ?? next
            }
            if let value = other.seconds { seconds = (seconds ?? 0) + value }
        }
    }

    /// A summary belongs immediately before the next tool, file or text.
    /// A trailing summary has its own invisible carrier until the next event.
    struct Checkpoint {
        var thought = Thought()
        var card: ToolCard?
        var file: FilePart?
        var text: String?

        static func capture(_ parts: [TurnPart], now: TimeInterval) -> [Checkpoint] {
            var rows: [Checkpoint] = []
            var pending = Thought()
            for part in parts {
                var row = Checkpoint(thought: pending)
                switch part.kind {
                case .thinking:
                    let elapsed = part.endedAt != nil || part.isOpen ? part.elapsedSeconds(now: now) : nil
                    pending.append(Thought(text: part.awaitingReasoningPreview ? nil : part.text, seconds: elapsed))
                    continue
                case .tool, .interactive:
                    guard let card = part.toolCard else { continue }
                    row.card = card
                case .file:
                    guard let file = part.file else { continue }
                    row.file = file
                case .narration, .final:
                    guard !part.text.isEmpty else { continue }
                    row.text = part.text
                }
                rows.append(row)
                pending = Thought()
            }
            if pending.text != nil || pending.seconds != nil { rows.append(Checkpoint(thought: pending)) }
            return rows
        }

        static func saved(in thread: ChatThread, ownerID: String) -> [ChatEntry] {
            thread.entries.filter {
                $0.turnOwnerID?.uuidString == ownerID && $0.turnPartRole?.hasPrefix("partial") == true
            }.sorted { $0.createdAt < $1.createdAt }
        }

        @MainActor
        static func restore(_ entries: [ChatEntry]) -> [OrderedTurnRestoreItem] {
            var items: [OrderedTurnRestoreItem] = []
            var index = 0
            for entry in entries.sorted(by: { $0.createdAt < $1.createdAt }) {
                if entry.reasoning?.isEmpty == false || entry.reasoningSeconds != nil {
                    items.append(.thinking(entry.reasoning ?? "", seconds: entry.reasoningSeconds))
                }
                if entry.role == "tool", let card = entry.toolCard {
                    items.append(.tool(card, interactive: ChatView.isUserFacingInteractiveToolCard(card)))
                } else if entry.turnPartRole == "partialFile" {
                    for block in MessageBlockCodec.decodeEnvelope(entry.content) ?? [] {
                        if case .file(let file) = block { items.append(.file(file)) }
                    }
                } else if entry.role == "assistant", !entry.content.isEmpty {
                    items.append(.text(segmentIndex: index, text: entry.content))
                    index += 1
                }
            }
            return items
        }

        @MainActor
        static func write(_ rows: [Checkpoint], thread: ChatThread, ownerID: UUID,
                          context: ModelContext, date: Date = Date()) -> [UUID] {
            guard !rows.isEmpty, thread.entries.contains(where: { $0.id == ownerID && $0.role == "user" }) else { return [] }
            var ids: [UUID] = []
            var lastText: ChatEntry?
            for row in rows {
                let content: String
                if let file = row.file {
                    guard let encoded = MessageBlockCodec.encode([.file(file)]) else { continue }
                    content = encoded
                } else {
                    content = row.text ?? ""
                }
                let item = ChatEntry(role: row.card == nil ? "assistant" : "tool",
                                     content: content, thread: thread, toolCard: row.card)
                item.reasoning = row.thought.text
                item.reasoningSeconds = row.thought.seconds
                item.createdAt = date.addingTimeInterval(Double(ids.count) * 0.001)
                item.turnOwnerID = ownerID
                if row.card != nil { item.turnPartRole = "partialTool" }
                else if row.file != nil { item.turnPartRole = "partialFile" }
                else if row.text != nil {
                    item.turnPartRole = "partialText"
                    lastText = item
                } else { item.turnPartRole = "partialThought" }
                context.insert(item)
                ids.append(item.id)
            }
            lastText?.turnPartRole = "partialAnswer"
            if !ids.isEmpty { thread.updatedAt = date }
            return ids
        }
    }

    /// A terminal snapshot can contain only a single combined summary. Keep
    /// a split only if the corresponding tool identities and text agree.
    struct Placement {
        var byToolID: [String: Thought] = [:]
        var remaining: Thought

        init(summary: String?, seconds: Double?, observed: [Checkpoint], settled: SettledRunTurn) {
            var before = [String: Thought]()
            var pending = Thought()
            var total = Thought()
            for item in observed {
                total.append(item.thought)
                pending.append(item.thought)
                if let id = item.card?.id, !id.isEmpty {
                    before[id] = pending
                    pending = Thought()
                }
            }
            let duration = seconds ?? total.seconds
            remaining = Thought(text: summary, seconds: duration)
            guard !settled.toolCards.isEmpty else { return }
            for card in settled.toolCards {
                let recorded = before[card.id]
                var next = recorded ?? Thought()
                if let serverText = settled.reasoningByToolID[card.id] {
                    next = Thought(text: serverText, seconds: recorded?.seconds)
                }
                if let prefix = next.text {
                    guard let whole = remaining.text else { break }
                    if whole == prefix {
                        remaining.text = nil
                    } else if whole.hasPrefix(prefix + "\n\n") {
                        remaining.text = String(whole.dropFirst(prefix.count + 2))
                    } else {
                        // No reliable boundary for this summary. Leave it intact.
                        break
                    }
                } else if next.seconds == nil {
                    continue
                }
                if let elapsed = next.seconds, let value = remaining.seconds {
                    remaining.seconds = value > elapsed ? value - elapsed : nil
                }
                byToolID[card.id] = next
            }
        }

        /// Populate matched tools first. If a tool was already imported with a
        /// different owner, preserve any unplaced text on this turn instead.
        mutating func bind(to thread: ChatThread, ownerID: UUID?, cards: [ToolCard]) {
            guard let ownerID, !byToolID.isEmpty else { return }
            var unmatched = Thought()
            let tools = thread.entries.filter { $0.turnOwnerID == ownerID && $0.role == "tool" }
            for card in cards {
                guard let value = byToolID.removeValue(forKey: card.id) else { continue }
                guard let item = tools.first(where: { $0.toolCard?.id == card.id }),
                      item.reasoning == nil || item.reasoning == value.text else {
                    unmatched.append(value)
                    continue
                }
                item.reasoning = value.text
                item.reasoningSeconds = item.reasoningSeconds ?? value.seconds
            }
            unmatched.append(remaining)
            remaining = unmatched
        }
    }

    /// 半截条目原地晋升为正式条目（失败/中断且服务端
    /// 段无过程可替换时，半截是唯一副本）。返回是否
    /// 有条目被晋升。
    @discardableResult
    static func promotePartials(
        in thread: ChatThread, ownerID: String
    ) -> Bool {
        var promoted = false
        for row in thread.entries
        where row.turnOwnerID?.uuidString == ownerID {
            switch row.turnPartRole {
            case "partialText", "partialThought":
                row.turnPartRole = "narration"
                promoted = true
            case "partialAnswer":
                row.turnPartRole = "answer"
                promoted = true
            case "partialTool":
                row.turnPartRole = "tool"
                promoted = true
            case "partialFile":
                row.turnPartRole = "file"
                promoted = true
            default:
                break
            }
        }
        return promoted
    }

    /// 本轮半截条目里已落盘的思考原文（落定合并用：
    /// 状态 output 路的直播思考可能只是后半截，
    /// 半截载体里是前半截，两边拼齐不许只留一半）
    static func partialReasoning(
        in thread: ChatThread, ownerID: String
    ) -> String? {
        let parts = thread.entries
            .filter {
                $0.turnOwnerID?.uuidString == ownerID
                    && ($0.turnPartRole?.hasPrefix("partial") == true)
            }
            .sorted { $0.createdAt < $1.createdAt }
            .compactMap { entry -> String? in
                guard let reasoning = entry.reasoning,
                      !reasoning.trimmingCharacters(
                          in: .whitespacesAndNewlines
                      ).isEmpty
                else { return nil }
                return reasoning
            }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    /// 落定思考合并：服务端段思考为准；半截思考不在
    /// 其中时拼在前面（状态路后半截＋半截前半截）。
    static func mergedReasoning(
        settled: String?, partial: String?
    ) -> String? {
        let settled = settled?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let partial = partial?.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        switch (settled?.isEmpty == false ? settled : nil,
                partial?.isEmpty == false ? partial : nil) {
        case let (settled?, partial?):
            if settled.contains(partial) { return settled }
            if partial.hasSuffix(settled) { return partial }
            return partial + "\n\n" + settled
        case let (settled?, nil):
            return settled
        case let (nil, partial?):
            return partial
        case (nil, nil):
            return nil
        }
    }

    /// 把 reasoning 挂到本轮已有条目上：优先正文条目，
    /// 次工具条目，都没有才建纯思考载体（content 空、
    /// 只出思考行不出空泡）。已有条目带思考则不覆写
    /// （双落定幂等补写只填缺）。candidates 供调用方
    /// 把同服务端行已入账条目（owner 可能为空）一并
    /// 纳入挂载面。
    static func attachReasoning(
        _ reasoning: String?,
        seconds: Double? = nil,
        thread: ChatThread,
        ownerID: UUID?,
        candidates: [ChatEntry] = [],
        carrierRole: String = "narration",
        includeTools: Bool = true,
        date: Date = Date(),
        context: ModelContext
    ) {
        guard let reasoning,
              !reasoning.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty
        else { return }
        var pool = candidates
        if let ownerID {
            let candidateIDs = Set(candidates.map(\.id))
            pool += thread.entries.filter {
                $0.turnOwnerID == ownerID
                    && !candidateIDs.contains($0.id)
            }
        }
        if !includeTools { pool.removeAll { $0.role == "tool" } }
        if pool.contains(where: {
            ($0.reasoning?.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty == false)
        }) { return }
        let sorted = pool.sorted { $0.createdAt < $1.createdAt }
        let host = sorted.first {
            $0.role == "assistant" && $0.toolCardData == nil
                && $0.content.contains(where: { !$0.isWhitespace })
        } ?? sorted.first { $0.role == "tool" }
            ?? sorted.first { $0.role == "assistant" }
        if let host {
            host.reasoning = reasoning
            if host.reasoningSeconds == nil {
                host.reasoningSeconds = seconds
            }
            return
        }
        let carrier = ChatEntry(
            role: "assistant", content: "", thread: thread,
            reasoning: reasoning, reasoningSeconds: seconds
        )
        carrier.createdAt = date
        carrier.turnOwnerID = ownerID
        carrier.turnPartRole = carrierRole
        context.insert(carrier)
    }

    /// 失败/停止轮过程入账：工具卡＋已流正文段＋思考
    /// 按序落盘（与正常落定同形，呈现走同一思考行）。
    /// 同服务端行已入账的正文不重复插。
    static func insertProcessEntries(
        thread: ChatThread,
        ownerID: UUID?,
        toolCards: [ToolCard],
        toolCardDates: [Date?] = [],
        texts: [String],
        textRowIDs: [Int?] = [],
        reasoning: String?,
        reasoningSeconds: Double? = nil,
        placement: Placement? = nil,
        baseDate: Date = Date(),
        context: ModelContext
    ) {
        var slot = 0
        func nextDate(_ serverDate: Date?) -> Date {
            defer { slot += 1 }
            return serverDate
                ?? baseDate.addingTimeInterval(Double(slot) * 0.001)
        }
        for (index, card) in toolCards.enumerated() {
            if thread.entries.contains(where: {
                $0.turnOwnerID == ownerID
                    && $0.toolCard?.id == card.id
                    && $0.turnPartRole == "tool"
            }) { continue }
            let cardEntry = ChatEntry(
                role: "tool", content: "", thread: thread,
                toolCard: card
            )
            cardEntry.createdAt = nextDate(
                index < toolCardDates.count
                    ? toolCardDates[index] : nil
            )
            context.insert(cardEntry)
            cardEntry.turnOwnerID = ownerID
            cardEntry.turnPartRole = "tool"
        }
        let visibleTexts = texts.filter {
            !$0.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
        }
        for (index, text) in visibleTexts.enumerated() {
            let rowID = index < textRowIDs.count
                ? textRowIDs[index] : nil
            if let rowID,
               thread.entries.contains(where: {
                   $0.role == "assistant"
                       && $0.serverRowID == rowID
               }) {
                continue
            }
            let entry = ChatEntry(
                role: "assistant", content: text, thread: thread
            )
            entry.createdAt = nextDate(nil)
            context.insert(entry)
            entry.turnOwnerID = ownerID
            entry.turnPartRole = index == visibleTexts.count - 1
                ? "answer" : "narration"
            entry.serverRowID = rowID
        }
        var ordered = placement
        let split = ordered?.byToolID.isEmpty == false
        ordered?.bind(to: thread, ownerID: ownerID, cards: toolCards)
        let remainder = ordered?.remaining ?? Thought(text: reasoning, seconds: reasoningSeconds)
        attachReasoning(
            remainder.text, seconds: remainder.seconds,
            thread: thread, ownerID: ownerID,
            includeTools: !split, date: nextDate(nil), context: context
        )
        thread.updatedAt = Date()
    }
}
