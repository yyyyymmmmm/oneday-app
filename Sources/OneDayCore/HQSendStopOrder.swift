import Foundation

/// HQ 发送/停止事件序整层换抄（2026-12-12，1.0.36/371）。
/// 正本：protocol-compare hq-events-raw.md 两张全序表 +
/// ours-send-stop-raw.md §6 落点。本文件只放纯判定，
/// App 层接线（泵/消费环/账本/呈现）只读本判定，
/// 不许各写一份。HQ 序一句话：本地同步落标在前、
/// 网络确认在后、帧只管回复不管发送标；回执绑原
/// 气泡靠本地身份（闭包 localId 同义），不靠正文猜。

// MARK: - 1 单入口投递

/// 投递单入口门：泵是唯一投递者。账本在受理前落账
/// 只作恢复/停止凭据（runID=nil），对消费环不可见——
/// 消费环只驱动已受理轮（runID 在席且未 park）。
/// 旧形态账本自订阅见新增即踢消费环、消费环对
/// runID=nil 再调 performSubmit，与泵并发同投一条
/// （双投/状态高频翻转/闪屏同源），整删该分支。
public enum SingleEntryDelivery {
    /// 消费环可驱动：已受理（runID 在席）且未被停止 park
    public static func consumerMayDrive(
        runID: String?, queueHeld: Bool
    ) -> Bool {
        guard let runID, !runID.isEmpty else { return false }
        return !queueHeld
    }

    /// 账本新增是否踢消费环：只有已受理轮新增才踢；
    /// 受理前账本（runID=nil）新增只登记、不踢投递
    public static func ledgerAdditionKicksConsumer(
        runID: String?
    ) -> Bool {
        guard let runID else { return false }
        return !runID.isEmpty
    }

    /// 车道「已受理」口径：账本在席不等于已受理，
    /// runID 在席才算。受理前账本条目仍归泵同键续投
    /// （杀进程/未知态恢复路），不占已受理格
    public static func isAdmitted(runID: String?) -> Bool {
        ledgerAdditionKicksConsumer(runID: runID)
    }
}

// MARK: - 2 回执绑原气泡

/// 回执钉桩判定：admission/receipt/事件/落定四处
/// 收口到同一绑定点——回执带 rowID 时钉回原气泡
/// （本地身份定位），已钉同值幂等、已钉异值不覆写
/// （先到钉桩为准，异值是串轮信号、只留痕不换桩）。
public enum ReceiptRowBinding {
    public enum Decision: Equatable, Sendable {
        /// 钉上（原未钉）
        case pin(Int)
        /// 已钉同值 / 回执无行号：无动作
        case alreadyBound
        case noRowID
        /// 已钉异值：不覆写
        case conflict(existing: Int, incoming: Int)
    }

    public static func decision(
        existingRowID: Int?, incomingRowID: Int?
    ) -> Decision {
        guard let incomingRowID else { return .noRowID }
        guard let existingRowID else { return .pin(incomingRowID) }
        return existingRowID == incomingRowID
            ? .alreadyBound
            : .conflict(existing: existingRowID, incoming: incomingRowID)
    }

    /// 字符串行号形态（admission/receipt/帧同口）
    public static func decision(
        existingRowID: Int?, incomingRowID: String?
    ) -> Decision {
        decision(
            existingRowID: existingRowID,
            incomingRowID: incomingRowID.flatMap(Int.init))
    }
}

// MARK: - 3 历史按 ID 合并（HQ graft）

/// 尾读合并规划（HQ TranscriptMerge 同构）：
/// ①行号精确键优先——服务端行 rowID 已钉本地条目
///   即原位 upsert，显示身份（本地条目 id）永不换；
/// ②submission_id 次之——未钉本地条目以
///   clientMessageID==submission_id 认领并钉行号
///   （存量一次性，认领后恒走①）；
/// ③顺序约束文本兜底（HQ 无 rowId 时的兜底）——
///   未钉本地条目按序、角色+扁平正文相等认领，
///   不看时刻：跨秒同文服务端一条只认领原气泡、
///   不新插孪生（指纹含秒取整是旧病，整删出尾读）；
/// ④以上皆无才新插（服务端真漏收行）。
/// 每条服务端行至多认领一条本地条目、每条本地
/// 条目至多被认领一次（计数配对，连发同文保序）。
public enum HistoryMergePlanner {
    public struct Local: Equatable, Sendable {
        public let id: UUID
        public let role: String
        public let content: String
        public let serverRowID: Int?
        public let submissionID: String?
        public let isSteer: Bool
        /// 段认领/存量双份判定用：本地落盘时刻与
        /// 待核验标（状态 output 兜底落定段）
        public let createdAt: Date?
        public let isUnverified: Bool
        public init(
            id: UUID, role: String, content: String,
            serverRowID: Int?, submissionID: String?, isSteer: Bool = false,
            createdAt: Date? = nil, isUnverified: Bool = false
        ) {
            self.id = id
            self.role = role
            self.content = content
            self.serverRowID = serverRowID
            self.submissionID = submissionID
            self.isSteer = isSteer
            self.createdAt = createdAt
            self.isUnverified = isUnverified
        }
    }

    public struct Server: Equatable, Sendable {
        public let role: String
        public let content: String
        public let serverRowID: Int?
        public let submissionID: String?
        public let isSteer: Bool
        public let date: Date?
        public init(
            role: String, content: String,
            serverRowID: Int?, submissionID: String?, isSteer: Bool = false,
            date: Date? = nil
        ) {
            self.role = role
            self.content = content
            self.serverRowID = serverRowID
            self.submissionID = submissionID
            self.isSteer = isSteer
            self.date = date
        }
    }

    public enum Action: Equatable, Sendable {
        /// 行号已钉：原位 upsert 本地条目
        case upsert(localID: UUID, serverIndex: Int)
        /// submission_id 认领未钉条目并钉行号
        case claimBySubmission(localID: UUID, serverIndex: Int)
        /// 顺序文本认领未钉条目并钉行号（跨秒同文走此）
        case claimByOrderedText(localID: UUID, serverIndex: Int)
        /// 段认领：状态落定段与服务端全文不等（半截/
        /// 前缀/单对时间窗）时绑回原段，不新插双份
        case claimBySegment(localID: UUID, serverIndex: Int)
        /// 存量双份：同轮内已钉行与未钉段逐字同文，
        /// 未钉份是历史双插残留，删之只留已钉份
        case deleteDuplicate(localID: UUID)
        /// 无本地对应：新插服务端行
        case insert(serverIndex: Int)
    }

    private static func flat(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func plan(
        local: [Local], server: [Server]
    ) -> [Action] {
        // Reserve explicit identities before matching an earlier identical text.
        let explicit = Set(server.compactMap(\.submissionID).filter { !$0.isEmpty })
        var claimedLocal = Set<UUID>()
        var actions: [Action] = []
        // 顺序兜底游标：认领位置单调前进（HQ
        // j>lastFreshIndex 同义），防后行认领前条
        // 直播时补充在助手正文前，服务端可能在正文后才写入它。两类消息单独保序。
        var textCursor = 0
        var steerCursor = 0
        for (index, item) in server.enumerated() {
            // ① 行号精确
            if let rowID = item.serverRowID,
               let hit = local.first(where: {
                   $0.serverRowID == rowID
                       && !claimedLocal.contains($0.id)
               }) {
                claimedLocal.insert(hit.id)
                actions.append(.upsert(localID: hit.id, serverIndex: index))
                continue
            }
            // ② submission_id 认领未钉
            if let submissionID = item.submissionID,
               !submissionID.isEmpty,
               let hit = local.first(where: {
                   $0.serverRowID == nil
                       && $0.role == item.role
                       // 用户行 steer 分类两边漂移（本地
                       // requeuedSteer/服务端 steer 行）不
                       // 许挡认领：submission_id 已是身份
                       && ($0.isSteer == item.isSteer
                           || item.role == "user")
                       && $0.submissionID == submissionID
                       && !claimedLocal.contains($0.id)
               }) {
                claimedLocal.insert(hit.id)
                actions.append(
                    .claimBySubmission(localID: hit.id, serverIndex: index))
                continue
            }
            // ③ 顺序文本认领未钉（不看时刻）
            var claimed: Local?
            var scan = item.isSteer ? steerCursor : textCursor
            while scan < local.count {
                let candidate = local[scan]
                scan += 1
                guard candidate.serverRowID == nil,
                      !claimedLocal.contains(candidate.id),
                      candidate.role == item.role,
                      // 同②：用户补充分类漂移不挡顺序
                      // 文本认领，否则历史行新插孪生
                      // 用户气泡（2026-12-13 截图双份）
                      candidate.isSteer == item.isSteer
                          || item.role == "user",
                      candidate.submissionID.map({ $0.isEmpty || !explicit.contains($0) }) ?? true,
                      item.submissionID?.isEmpty != false || candidate.submissionID?.isEmpty != false,
                      flat(candidate.content) == flat(item.content),
                      !flat(item.content).isEmpty
                else { continue }
                claimed = candidate
                if item.isSteer { steerCursor = scan } else { textCursor = scan }
                break
            }
            if let claimed {
                claimedLocal.insert(claimed.id)
                actions.append(
                    .claimByOrderedText(localID: claimed.id, serverIndex: index))
                continue
            }
            // ④ 新插（段认领后处理可改判认领）
            actions.append(.insert(serverIndex: index))
        }
        // ⑤ 段认领（2026-12-13 主线双份根因）：终局
        // 帧状态落定的助手段未钉行号、正文与服务端
        // 全文常不等（半截/分段/围栏差），③逐字认领
        // 失配后旧口径直接新插，直播段＋历史行双份
        // 并存。371 把段绑定整删出尾读即此回归；现
        // 收回规划器单点：待新插的助手行与未认领未
        // 钉助手段走 HistorySegmentBinder 三相（逐字
        // →双向唯一前缀→单对待核验时间窗），绑上改
        // 判认领原段并钉行号，只出现一次。
        let insertIndices = actions.compactMap { action -> Int? in
            if case .insert(let i) = action,
               server[i].role == "assistant",
               server[i].serverRowID != nil,
               !flat(server[i].content).isEmpty { return i }
            return nil
        }
        let freeLocal = local.filter {
            $0.role == "assistant" && $0.serverRowID == nil
                && !claimedLocal.contains($0.id)
                && !flat($0.content).isEmpty
        }
        if !insertIndices.isEmpty, !freeLocal.isEmpty {
            let bindings = HistorySegmentBinder.bindings(
                local: freeLocal.map {
                    .init(content: $0.content,
                          createdAt: $0.createdAt ?? .distantPast,
                          isUnverified: $0.isUnverified)
                },
                server: insertIndices.map {
                    .init(rowID: server[$0].serverRowID!,
                          content: server[$0].content,
                          date: server[$0].date)
                })
            for binding in bindings {
                let serverIndex = insertIndices[binding.serverIndex]
                let localID = freeLocal[binding.localIndex].id
                claimedLocal.insert(localID)
                if let at = actions.firstIndex(of: .insert(serverIndex: serverIndex)) {
                    actions[at] = .claimBySegment(
                        localID: localID, serverIndex: serverIndex)
                }
            }
        }
        // ⑥ 存量双份收敛：同轮边界内（两条 user 之
        // 间）已钉助手行与未认领未钉助手段逐字同文
        // 且时刻相近——未钉份是双插残留，删之。真连
        // 发同文在不同轮（user 边界隔开）不碰；同轮
        // 多份同文计数不唯一时宁留不删。
        var boundary = 0
        var boundaries: [Int] = []
        for item in local {
            if item.role == "user" { boundary += 1 }
            boundaries.append(boundary)
        }
        for (index, item) in local.enumerated()
        where item.role == "assistant" && item.serverRowID == nil
            && !claimedLocal.contains(item.id)
            && !flat(item.content).isEmpty {
            let pinned = local.indices.filter {
                local[$0].role == "assistant"
                    && local[$0].serverRowID != nil
                    && boundaries[$0] == boundaries[index]
                    && flat(local[$0].content) == flat(item.content)
            }
            let unpinned = local.indices.filter {
                local[$0].role == "assistant"
                    && local[$0].serverRowID == nil
                    && boundaries[$0] == boundaries[index]
                    && flat(local[$0].content) == flat(item.content)
            }
            guard pinned.count == 1, unpinned.count == 1,
                  let keeper = pinned.first else { continue }
            if let a = item.createdAt, let b = local[keeper].createdAt,
               abs(a.timeIntervalSince(b)) > 180 { continue }
            claimedLocal.insert(item.id)
            actions.append(.deleteDuplicate(localID: item.id))
        }
        // ⑦ 存量用户双份收敛：已钉用户行与未钉无
        // submission_id 的同文用户条目（历史双插
        // 副本，无本地发送身份）时刻相近且计数唯
        // 一——删副本只留已钉份。带 submission_id
        // 的未钉份是真待发/在飞，恒不碰（真连发
        // 同文保命）。
        for (index, item) in local.enumerated()
        where item.role == "user" && item.serverRowID == nil
            && (item.submissionID?.isEmpty ?? true)
            && !claimedLocal.contains(item.id)
            && !flat(item.content).isEmpty {
            let pinned = local.indices.filter {
                local[$0].role == "user"
                    && local[$0].serverRowID != nil
                    && flat(local[$0].content) == flat(item.content)
            }
            let unpinned = local.indices.filter {
                local[$0].role == "user"
                    && local[$0].serverRowID == nil
                    && (local[$0].submissionID?.isEmpty ?? true)
                    && flat(local[$0].content) == flat(item.content)
            }
            guard pinned.count == 1, unpinned.count == 1,
                  let keeper = pinned.first else { continue }
            if let a = item.createdAt, let b = local[keeper].createdAt,
               abs(a.timeIntervalSince(b)) > 180 { continue }
            _ = index
            claimedLocal.insert(item.id)
            actions.append(.deleteDuplicate(localID: item.id))
        }
        return actions
    }
}

// MARK: - 5 停止序（HQ 表二）

/// 停止序状态机（纯判定）：epoch 作废在飞、本地先
/// 落标、interrupt 回执不落定、终局帧确认、迟到帧
/// 只许延长。App 层呈现/网络只读本判定执行。
public struct StopOrderMachine: Equatable, Sendable {
    /// 停止纪元：每次点击停止 +1，此前起飞的发送/
    /// steer 凭 epoch 对照自动作废
    public private(set) var stopEpoch = 0
    /// 本地停止标（点击同步段落下，先于网络）
    public private(set) var interrupted = false
    /// 终局待确认（interrupt 回执到也不清，终局帧才清）
    public private(set) var terminalPending = false
    /// interrupt 未送达待补发（失败分叉，屏幕保持已停）
    public private(set) var stopPending = false

    public init() {}

    /// 点击停止（同步段）：epoch 作废在飞＋本地落标。
    /// 返回新 epoch 供在飞发送对照
    @discardableResult
    public mutating func beginStop() -> Int {
        stopEpoch += 1
        interrupted = true
        terminalPending = true
        stopPending = false
        return stopEpoch
    }

    /// 在飞发送是否已被停止作废（epoch 对照）
    public func isVoided(sendEpoch: Int) -> Bool {
        sendEpoch < stopEpoch
    }

    /// interrupt 回执：只记送达，不落定、不清标
    /// （HQ 表二第 6 步：回执≠终局）
    public mutating func interruptReceipt(ok: Bool) {
        if !ok { stopPending = true }
        // ok 时什么都不清：interrupted/terminalPending
        // 恒留到终局帧
    }

    /// 终局帧确认（complete/info running=false/error
    /// 终局/快照 not-running 任一）：清待确认，唤醒
    /// 停后等待的发送；interrupted 标留到下一轮发送
    /// 放行（迟到帧长期被闸的机制，HQ 表二第 10 步）
    public mutating func terminalFrameReached() {
        terminalPending = false
        stopPending = false
    }

    /// 下一轮发送放行（终局已到或新发送非 hold）：
    /// 清 interrupted 标，帧归新轮
    public mutating func releaseForNextSend() {
        interrupted = false
        terminalPending = false
        stopPending = false
    }

    /// 迟到帧处置（interrupted 期间）：
    /// - delta/reasoning/tool/start：丢弃，屏幕冻结
    /// - complete interrupted：只许延长——partial 须
    ///   以已显文本为前缀且更长才写入被停气泡
    /// - complete 非 interrupted 且 stopPending：
    ///   停止从未送达，整篇保留落定并清标
    public enum LateFrame: Equatable, Sendable {
        case drop
        case extendOnly
        case settleWholeReply
        case admit
    }

    public func lateFrame(
        isComplete: Bool,
        completeInterrupted: Bool,
        shownText: String,
        incomingText: String
    ) -> LateFrame {
        guard interrupted else { return .admit }
        guard isComplete else { return .drop }
        if completeInterrupted {
            return incomingText.count > shownText.count
                && incomingText.hasPrefix(shownText)
                ? .extendOnly : .drop
        }
        return stopPending ? .settleWholeReply : .drop
    }
}

// MARK: - 6 闪屏节流

/// 呈现翻转节流判定：同一行状态文案在短窗内反复
/// 翻转（排队↔发送中）只许落最后一次，中间翻转
/// 不重建行。配合 ChangeSet 只重建触碰行：状态
/// 高频翻转的源头（双投环）已整删，本判定是第二
/// 道闸——同值重复发布恒不触发重建。
public enum PresentationFlipGate {
    /// 是否应发布新呈现值：与上次已发布值相同恒否；
    /// 不同且距上次发布未满最小间隔时暂扣（调用方
    /// 到点以最新值再问），满间隔才放行
    public static func shouldPublish(
        newValue: String,
        lastPublished: String?,
        secondsSinceLastPublish: TimeInterval,
        minimumInterval: TimeInterval = 0.25
    ) -> Bool {
        guard newValue != lastPublished else { return false }
        guard lastPublished != nil else { return true }
        return secondsSinceLastPublish >= minimumInterval
    }
}
