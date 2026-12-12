import Foundation
import OneDayCore
import SwiftData

/// 思考/工具过程保留单点（2026-12-12 思考整层）：
/// 失败轮、手动停止、状态落定、API 首轮、落定无正文
/// 只有工具——五路共用同一插入/挂载口径，照 HQ
/// complete status=error / Stop 本地落定：已产出的
/// thought 与工具步保留呈现，失败/停止标记另挂，
/// 不许因终局形态把过程整轮冲掉。
enum TurnProcessPreservation {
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
            case "partialText":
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
            return settled.contains(partial)
                ? settled : partial + "\n\n" + settled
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
        attachReasoning(
            reasoning, seconds: reasoningSeconds,
            thread: thread, ownerID: ownerID,
            date: nextDate(nil), context: context
        )
        thread.updatedAt = Date()
    }
}
