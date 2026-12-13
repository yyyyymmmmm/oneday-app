import Foundation

/// 会话历史双向同步的纯判定（根治版包 2，DESIGN
/// §331）：发送解门后，历史不再是发送前置——服务
/// 端→本地靠后台分页回补、本地→服务端靠后台种子
/// 同步，两条都只剩「状态记账」问题。本文件收两件
/// 纯函数面：种子同步态的枚举口径、回补落盘的指纹
/// 去重。网络与落盘动作在 App 层（SessionHistory-
/// Backfiller / SessionSeedSyncer）。

/// 种子同步态（本地独有历史上行的义务账）：
/// - notOwed：无种子义务——线程出生即带服务端历
///   史（导入线程）或从未攒过本地独有历史；
/// - pending：待导入——义务在册、后台任务未跑或
///   排队中；
/// - importing：导入中；
/// - syncedTextOnly：种子已落定。种子转录天生只
///   留 user/assistant 纯文本（SideChatLink.seed-
///   Transcript 口径），落定即「仅文本」——与服务
///   端回补的全量历史严格区分、不许冒充全量；
/// - serverHeld：服务端已持该会话历史（认领/回读
///   确认），种子义务消解；
/// - localOnly：服务端已另有新内容（回读计数 >0
///   且非种子所落），种子不再上行——本地历史仅
///   保存在本机，如实标记、不许静默当已同步；
/// - failed：导入失败待重试（原因另有留痕面）。
public enum SeedSyncState: String, Equatable, Sendable {
    case notOwed
    case pending
    case importing
    case syncedTextOnly
    case serverHeld
    case localOnly
    case failed

    /// 落盘原文 → 态：未知原文一律回 notOwed（旧库
    /// 无此字段/原文损坏时不许把义务凭空造出来）
    public init(storedValue: String?) {
        self = storedValue.flatMap(
            SeedSyncState.init(rawValue:)
        ) ?? .notOwed
    }

    /// 本态下种子是否还欠一轮同步尝试（调度触发点
    /// 的统一判据：待导入、失败待重试、导入中断都
    /// 排队）。importing 落盘后进程身亡（杀后台/
    /// 崩溃/断电）时，磁盘上的 importing 只剩「上
    /// 一轮没跑完」一种解释——本进程内真在飞由调
    /// 度器 seedSyncTasks 在飞集挡重入，不靠本态
    /// 自锁；旧口径 importing 不欠账＝身亡即永不
    /// 重试、种子义务静默烂在盘上（状态残留实锤
    /// 一）。重跑安全：回读决策＋稳定 request_id
    /// 双层幂等，已落的种子认账不重导
    public var needsSyncAttempt: Bool {
        self == .pending || self == .failed
            || self == .importing
    }
}

/// 回补落盘指纹（服务端历史 → 既有本地线程的去重
/// 键）：角色＋服务端时刻（epoch 秒取整）＋正文＋
/// 附件路径集＋工具卡 id。拉回的富内容项（Session-
/// HistoryImport.RichItem）与本地已落盘条目（Chat-
/// Entry）两侧按同一口径组装才可比——组装单点在
/// SessionHistorySync.fingerprint(role:…)：两侧只
/// 许喂零件（干净正文＋引用槽位），content 在组装
/// 点收敛为规范线格式（MessageQuote.outgoing-
/// Content 重组），不许两侧各喂原文（收敛包，
/// 2026-11-24，P4-1）。
public struct HistoryFingerprint: Hashable, Sendable {
    public let role: String
    public let isSteer: Bool
    public let epochSeconds: Int
    public let content: String
    public let attachmentPaths: [String]
    public let toolCardID: String?

    public init(
        role: String, date: Date?, content: String,
        attachmentPaths: [String], toolCardID: String?, isSteer: Bool = false
    ) {
        self.role = role
        self.isSteer = isSteer
        // 无服务端时刻的条目以 0 记：这类条目回补重
        // 拉时同样无时刻、指纹仍可比；本地落盘时刻
        // 是插入时刻、与 0 不等——故无时刻条目在重
        // 补时可能重复落一次，是已知边界（服务端消
        // 息恒带时间戳，此路只在桩/异常数据上出现）
        self.epochSeconds = date.map {
            Int($0.timeIntervalSince1970.rounded())
        } ?? 0
        self.content = content
        self.attachmentPaths = attachmentPaths
        self.toolCardID = toolCardID
    }
}

public enum SessionHistorySync {
    /// 指纹组装单点（收敛包，2026-11-24，P4-1）：两
    /// 侧（拉回项／本地条目）只许经本函数组装——
    /// content 口径在此一处定死为规范线格式：由
    /// MessageQuote.outgoingContent 从（干净正文，
    /// 引用槽位）重组。旧口径两侧各喂原文：拉回项
    /// 喂含引用块的线格式、本地条目喂干净正文，带
    /// 引用消息指纹恒不等、回补必再插一行（P4-1
    /// 原病）。走重组后，导入侧解析的切分歧义不入
    /// 指纹：任何切法拼回去都是同一线格式（见
    /// MessageQuote.parse 注），判同稳、呈现另议
    public static func fingerprint(
        role: String, date: Date?, content: String,
        quote: MessageQuote?,
        attachmentPaths: [String], toolCardID: String?, isSteer: Bool = false
    ) -> HistoryFingerprint {
        HistoryFingerprint(
            role: role, date: date,
            content: MessageQuote.outgoingContent(
                userText: content, quote: quote
            ),
            attachmentPaths: attachmentPaths,
            toolCardID: toolCardID, isSteer: isSteer
        )
    }

    /// 拉回项 → 指纹（富内容项口径：附件集＝图片＋
    /// 文件引用，工具卡以其稳定 id 记）
    public static func fingerprint(
        of item: SessionHistoryImport.RichItem
    ) -> HistoryFingerprint {
        fingerprint(
            role: item.role, date: item.date,
            content: item.content, quote: item.quote,
            attachmentPaths: item.imagePaths + item.fileRefs,
            toolCardID: item.toolCard?.id, isSteer: item.isSteer
        )
    }

    /// 一批拉回项里本地还没有的（回补落盘的过滤
    /// 口：已落盘指纹多重集由调用方从线程条目组装）。
    /// 计数配对而非集合去重：同指纹按出现次数逐个
    /// 抵扣——同文同秒连发两条、本地已有一条时第二
    /// 条仍入选，本地一条没有时两条全入选（集合口
    /// 径把第二条当自重吞掉即此病）。批内同行重复
    /// 已由 visibleTranscript 按行号去重，不在此吞。
    /// 调用方若另有行号过滤，须在配对之后过滤（先
    /// 滤行号会少抵扣一次、把连发第二条误判已在）
    public static func unseenItems(
        _ items: [SessionHistoryImport.RichItem],
        existing: [HistoryFingerprint]
    ) -> [SessionHistoryImport.RichItem] {
        var counts: [HistoryFingerprint: Int] = [:]
        for print in existing { counts[print, default: 0] += 1 }
        return unseenItems(items, existingCounts: counts)
    }

    /// 计数口（2026-12-12 性能批 5b）：分页回补的
    /// 调用方跨页维护指纹计数（初始一遍组装、每页
    /// 只增新落项），不再每页拿全表指纹数组重建计
    /// 数表。抵扣语义与数组口逐字一致（计数配对、
    /// 行号过滤在配对之后）。注意：本函数只读计数、
    /// 不回写——新落项的计数增补由调用方在落盘后
    /// 做（落盘失败/被行号滤掉的项不许预增）
    public static func unseenItems(
        _ items: [SessionHistoryImport.RichItem],
        existingCounts: [HistoryFingerprint: Int]
    ) -> [SessionHistoryImport.RichItem] {
        var remaining = existingCounts
        return items.filter { item in
            let print = fingerprint(of: item)
            guard let count = remaining[print], count > 0
            else { return true }
            remaining[print] = count - 1
            return false
        }
    }

    /// 回补进度文案口径：分子＝本地现有条目数、分
    /// 母＝服务端原始消息总数（含工具/系统行，与分
    /// 子不同单位）——两数分开报、不许拼成同单位
    /// 比例冒充精确进度；总数未知（0）时只报已载入
    public static func progressText(
        loaded: Int, serverTotal: Int
    ) -> String {
        if serverTotal > 0 {
            return L10n.format(
                "已载入 %lld 条（服务端共 %lld 条）", Int64(loaded), Int64(serverTotal)
            )
        }
        return L10n.format("已载入 %@ 条", loaded.formatted(.number.locale(AppLocale.uiLocale)))
    }
}

/// 历史成段二期（2026-12-05）：直播封段身份绑定
/// transcript 行身份的纯判定。落定走状态 output
/// 兜底时，旁白段/终条段先以未钉桩条目落盘（行
/// 号缺席）；尾对账/回补拉回服务端行后，须把每
/// 段绑回它自己的行——绑错一段，旁白气泡会被终
/// 条全文覆写、历史段序就此串位。旧口径逐行贪
/// 心取首个前缀/时间窗命中者：终条行先到（尾页
/// 截断）时旁白段（终条前缀或同窗）会被误绑。
/// 本判定三相、宁缺毋滥：
/// ①逐字相等先全集配对（同文多段按序消费）；
/// ②前缀关系只在双向唯一时配对（迭代收敛）；
/// ③待核验时间窗只在全集仅剩一对时配对。
/// 配不上的段保持未钉桩，等下一轮对账，不硬绑。
public enum HistorySegmentBinder {
    /// 本地未钉桩段（直播封段落盘形态）
    public struct LocalSegment: Equatable, Sendable {
        public let content: String
        public let createdAt: Date
        public let isUnverified: Bool

        public init(
            content: String, createdAt: Date,
            isUnverified: Bool
        ) {
            self.content = content
            self.createdAt = createdAt
            self.isUnverified = isUnverified
        }
    }

    /// 服务端 assistant 行（transcript 真源）
    public struct ServerSegment: Equatable, Sendable {
        public let rowID: Int
        public let content: String
        public let date: Date?

        public init(rowID: Int, content: String, date: Date?) {
            self.rowID = rowID
            self.content = content
            self.date = date
        }
    }

    /// 一对绑定（下标对输入序）
    public struct Binding: Equatable, Sendable {
        public let localIndex: Int
        public let serverIndex: Int

        public init(localIndex: Int, serverIndex: Int) {
            self.localIndex = localIndex
            self.serverIndex = serverIndex
        }
    }

    public static func bindings(
        local: [LocalSegment], server: [ServerSegment]
    ) -> [Binding] {
        func trimmed(_ text: String) -> String {
            text.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
        }
        let localTexts = local.map { trimmed($0.content) }
        let serverTexts = server.map { trimmed($0.content) }
        var localTaken = Set<Int>()
        var serverTaken = Set<Int>()
        var result: [Binding] = []
        func bind(_ l: Int, _ s: Int) {
            localTaken.insert(l)
            serverTaken.insert(s)
            result.append(
                Binding(localIndex: l, serverIndex: s)
            )
        }
        // ① 逐字相等：服务端序消费本地序，同文段
        // 不串位（旁白与终条同文时先来先绑）
        for s in server.indices where !serverTexts[s].isEmpty {
            if let l = local.indices.first(where: {
                !localTaken.contains($0)
                    && localTexts[$0] == serverTexts[s]
            }) {
                bind(l, s)
            }
        }
        // ② 前缀：双向唯一才绑，迭代到不动点。半
        // 截段（本地是服务端前缀）与服务端截断
        // （反之）同口径；任一侧有第二个候选即
        // 歧义，留待下轮，不许贪心首命中
        func isPrefixPair(_ l: Int, _ s: Int) -> Bool {
            let a = localTexts[l]
            let b = serverTexts[s]
            guard !a.isEmpty, !b.isEmpty, a != b else {
                return false
            }
            return b.hasPrefix(a) || a.hasPrefix(b)
        }
        var progressed = true
        while progressed {
            progressed = false
            for s in server.indices
            where !serverTaken.contains(s) {
                let candidates = local.indices.filter {
                    !localTaken.contains($0)
                        && isPrefixPair($0, s)
                }
                guard candidates.count == 1,
                      let l = candidates.first
                else { continue }
                let rivals = server.indices.filter {
                    !serverTaken.contains($0)
                        && isPrefixPair(l, $0)
                }
                guard rivals.count == 1 else { continue }
                bind(l, s)
                progressed = true
            }
        }
        // ③ 待核验时间窗：全集仅剩一对未绑且本地
        // 段在待核验账、时刻差 ≤180 秒才绑——多
        // 段在场时时间窗分不清谁是谁，宁可不绑
        let freeLocal = local.indices.filter {
            !localTaken.contains($0)
                && !localTexts[$0].isEmpty
        }
        let freeServer = server.indices.filter {
            !serverTaken.contains($0)
                && !serverTexts[$0].isEmpty
        }
        if freeLocal.count == 1, freeServer.count == 1,
           let l = freeLocal.first, let s = freeServer.first,
           local[l].isUnverified, let date = server[s].date,
           abs(local[l].createdAt.timeIntervalSince(date))
               <= 180 {
            bind(l, s)
        }
        return result.sorted {
            $0.serverIndex < $1.serverIndex
        }
    }
}
