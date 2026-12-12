import Foundation

/// The queue owns presentation only. A new turn or a server correction
/// replaces its target. All other publications grow by complete Characters.
/// A burst shares a lag budget. A successful completion has a separate,
/// non-renewable deadline. Neither clock is tied to a device's frame rate.
public struct StreamingSmoothQueue: Equatable {
    /// 平滑档速率（字/秒）：积压不逼近截止时的匀
    /// 速，≈ 每 32ms 两字，肉眼为逐字
    public static let smoothRatePerSecond: Double = 60
    /// 允许的显示滞后（秒）：积压里最早那一字的
    /// 显示截止 ＝ 到达时刻 ＋ 本值。
    /// 2026-12-04 二修：由 0.3 抬到 0.9——0.3 秒的
    /// 预算会把服务端每一批增量都压成一瞬之内甩完，
    /// 观感是「一坨一坨」而不是流。滞后预算只负责
    /// 「不许无限拖」，不负责「必须立刻追平」
    public static let targetLagSeconds: Double = 0.9
    /// 流式期追赶速率上限（字/秒）：真正的观感阀门。
    /// 旧值 6000 ＝ 不设限，而滞后预算在 0.3 秒后永久
    /// 处于「已过期」状态，rate 恒触顶——那才是「一坨」
    /// 的定因。现在即使预算过期，也只按人眼可读的
    /// 240 字/秒摊开出字；只有终态 drain 才放开
    /// 2026-12-06：240 → 1500。旧上限低于常见模型生成
    /// 速率，积压只增不减、越到后面越慢；摊开出字的观
    /// 感改由 targetLagSeconds 的滞后窗口负责
    public static let maxRatePerSecond: Double = 1500
    /// 封段 drain 速率上限（字/秒）
    public static let drainRateCapPerSecond: Double = 6000
    /// 封段 drain 目标排空时长（秒）
    public static let drainTargetSeconds: Double = 0.3
    /// 单拍时刻差钳顶（秒）：挂起/断流恢复后首
    /// 拍不许按真实间隔暴吐
    public static let maxTickInterval: Double = 0.1
    /// 首拍释放上限（字）：病理长首词不许整段甩出
    public static let firstReleaseCap = 24
    /// 原子单元上限（字）：超此长度的单元（无空
    /// 白长串）按字消费，不许整单元憋住或整吞
    public static let maxAtomicUnit = 32
    /// 预算结转上限（字）：够买最长原子单元即可，
    /// 多余不囤
    public static let budgetCarryCap: Double = 40

    /// 当前已显快照（呈现侧唯一读口）
    public private(set) var publishedText = ""
    /// 已发布拍数（入场计划的批次判读输入）
    public private(set) var publishCount = 0
    /// 是否处于封段 drain（排空即自动退出）
    public private(set) var isDraining = false
    /// 最新累积全文（当前打开段）
    private var targetText = ""
    // Avoid walking a long Swift String from its start for every output word.
    // The cursor belongs to targetText and is rebuilt when that String changes.
    private var cursor: String.Index = "".startIndex
    private var targetCount = 0
    private var publishedCount = 0

    public var unpublishedCount: Int { max(0, targetCount - publishedCount) }

    /// 上一拍时刻（注入时刻系）
    private var lastTickAt: TimeInterval?
    /// 未消费的出队预算（字，可带小数结转）
    private var budget: Double = 0
    /// 积压里最早那一字的到达时刻（滞后预算的起
    /// 点）；积压排空即清，下一段新文本从当前时刻
    /// 重新起算
    private var oldestUnpublishedAt: TimeInterval?
    /// 封段 drain 的排空截止时刻；beginDrain 后首拍
    /// 落地
    private var drainDeadline: TimeInterval?
    /// 句读微停顿的解除时刻
    private var pauseUntil: TimeInterval?

    /// 句读微停顿只在「几乎追平」时生效：积压超过
    /// 本值一律不停（停顿会把只剩几十字的窗口吃
    /// 掉，反而制造新的滞后）
    private static let pauseBacklogLimit = 8

    private static func pause(after ch: Character) -> TimeInterval? {
        if "。！？.!?…".contains(ch) { return 0.10 }
        if "，；：,;:" .contains(ch) { return 0.05 }
        return nil
    }

    public init() {}

    /// 是否还有未显积压
    public var hasUnpublished: Bool {
        unpublishedCount > 0
    }

    /// 本轮是否已发布过任何快照
    public var hasPublished: Bool { publishCount > 0 }

    /// 喂入最新累积全文并按当前拍裁定推进
    @discardableResult
    public mutating func offer(
        _ fullText: String, now: TimeInterval
    ) -> String? {
        if !fullText.utf8.elementsEqual(targetText.utf8) {
            let hadTarget = !targetText.isEmpty
            targetText = fullText
            targetCount = fullText.count
            let byteCount = publishedText.utf8.count
            if fullText.utf8.starts(with: publishedText.utf8),
               let boundary = fullText.utf8.index(fullText.utf8.startIndex, offsetBy: byteCount)
                    .samePosition(in: fullText) {
                cursor = boundary
            } else if fullText.utf8.starts(with: publishedText.utf8), publishedCount > 0 {
                // A combining mark, skin tone or ZWJ can extend the last
                // published grapheme. Repair that glyph without replaying
                // the entire response or slicing through a grapheme.
                cursor = fullText.index(fullText.startIndex, offsetBy: publishedCount)
                let corrected = commit(through: cursor, count: publishedCount)
                if hasUnpublished, oldestUnpublishedAt == nil { oldestUnpublishedAt = now }
                return corrected
            } else {
                publishedText = ""
                publishedCount = 0
                cursor = fullText.startIndex
                lastTickAt = nil
                publishCount = 0
                budget = 0
                isDraining = false
                drainDeadline = nil
                pauseUntil = nil
                oldestUnpublishedAt = nil
            }
            if hasUnpublished && oldestUnpublishedAt == nil {
                oldestUnpublishedAt = now
            }
            if hadTarget && fullText.isEmpty { return "" }
        }
        return advance(now: now)
    }

    /// 心跳拍：无新入队时按速率继续排空积压
    @discardableResult
    public mutating func tick(
        now: TimeInterval
    ) -> String? {
        advance(now: now)
    }

    /// A duplicate completion must not extend the original deadline.
    public mutating func beginDrain(now: TimeInterval? = nil) {
        guard hasUnpublished, !isDraining else { return }
        pauseUntil = nil
        isDraining = true
        drainDeadline = (now ?? lastTickAt).map { $0 + Self.drainTargetSeconds }
    }

    /// Stop, switch, resync and the hard completion deadline bypass pacing.
    @discardableResult
    public mutating func flush() -> String? {
        pauseUntil = nil
        oldestUnpublishedAt = nil
        drainDeadline = nil
        isDraining = false
        budget = 0
        guard hasUnpublished else { return nil }
        return commit(through: targetText.endIndex, count: targetCount)
    }

    /// 新一轮流开始时归零
    public mutating func reset() {
        self = StreamingSmoothQueue()
    }

    // MARK: - 速率

    /// 当前积压、当前时刻下的出队速率（字/秒）。
    /// 平滑档与滞后截止取大：没逼近截止就匀速，逼近
    /// 就按剩余窗口均摊——B(t) 线性收敛，恰在截止
    /// 时刻归零。
    public func publishRate(
        backlog: Int, now: TimeInterval
    ) -> Double {
        let deadline: TimeInterval?
        let cap: Double
        if isDraining {
            deadline = drainDeadline
                ?? (now + Self.drainTargetSeconds)
            cap = Self.drainRateCapPerSecond
        } else {
            deadline = oldestUnpublishedAt
                .map { $0 + Self.targetLagSeconds }
            cap = Self.maxRatePerSecond
        }
        guard let deadline else {
            return Self.smoothRatePerSecond
        }
        // 已过截止：按一帧窗口全速追赶，绝不返回负速率
        let remaining = max(
            deadline - now, 1.0 / 60.0
        )
        let needed = Double(max(backlog, 0)) / remaining
        return min(cap, max(Self.smoothRatePerSecond, needed))
    }

    private mutating func advance(
        now: TimeInterval
    ) -> String? {
        let backlog = unpublishedCount
        guard backlog > 0 else {
            // 饿死态：预算清零、时刻锚更新、滞后起
            // 点清空——下一段新文本从到达时刻重新起
            // 算，不继承闲置时长
            budget = 0
            lastTickAt = now
            oldestUnpublishedAt = nil
            isDraining = false
            drainDeadline = nil
            return nil
        }
        if isDraining, drainDeadline == nil {
            drainDeadline = now + Self.drainTargetSeconds
        }
        if let deadline = drainDeadline, now >= deadline {
            return flush()
        }
        var elapsedFrom = lastTickAt
        if let deadline = pauseUntil {
            if backlog <= Self.pauseBacklogLimit && !isDraining {
                if now < deadline {
                    lastTickAt = now
                    return nil
                }
                elapsedFrom = max(elapsedFrom ?? deadline, deadline)
            }
            pauseUntil = nil
        }
        guard let last = elapsedFrom else {
            // 首拍：只释放第一个词单元，立刻有字、
            // 不整段甩出（§494 旧钉规矩平移）
            lastTickAt = now
            let unit = Self.unit(in: targetText, from: cursor)
            let count = min(unit.count, Self.firstReleaseCap)
            let end = targetText.index(cursor, offsetBy: count)
            notePunctuation(in: targetText[cursor..<end], backlog: backlog, now: now)
            return commit(through: end, count: count)
        }
        let dt = min(max(now - last, 0), Self.maxTickInterval)
        lastTickAt = now
        let rate = publishRate(backlog: backlog, now: now)
        budget = min(budget, Self.budgetCarryCap) + rate * dt
        guard budget >= 1 else { return nil }

        var end = cursor
        var count = publishedCount
        var remaining = budget
        while end < targetText.endIndex && remaining >= 1 {
            let unit = Self.unit(in: targetText, from: end)
            if unit.count > Self.maxAtomicUnit {
                let take = min(Int(remaining), unit.count)
                targetText.formIndex(&end, offsetBy: take)
                count += take
                remaining -= Double(take)
                continue
            }
            // A long English word, identifier or Markdown link shouldn't
            // hold the line still for half a second. Keep the word whole,
            // charging at most 8 letters of reading time per unit.
            let cost = Double(min(unit.count, 8))
            guard remaining >= cost else { break }
            let start = end
            end = unit.end
            count += unit.count
            remaining -= cost
            if backlog <= Self.pauseBacklogLimit && !isDraining {
                notePunctuation(in: targetText[start..<end], backlog: backlog, now: now)
                if pauseUntil != nil { remaining = 0; break }
            }
        }
        guard end != cursor else { return nil }
        budget = remaining
        return commit(through: end, count: count)
    }

    private mutating func notePunctuation(
        in unit: Substring, backlog: Int, now: TimeInterval
    ) {
        guard backlog <= Self.pauseBacklogLimit, !isDraining,
              let last = unit.last(where: {
                  !$0.isWhitespace && !"”’）)]}".contains($0)
              }),
              let duration = Self.pause(after: last) else { return }
        pauseUntil = now + duration
    }

    private mutating func commit(through end: String.Index, count: Int) -> String {
        cursor = end
        publishedCount = count
        publishedText = end == targetText.endIndex ? targetText : String(targetText[..<end])
        publishCount += 1
        if !hasUnpublished {
            isDraining = false
            drainDeadline = nil
            oldestUnpublishedAt = nil
            budget = 0
        }
        return publishedText
    }

    /// Bound lookahead even for a single 100 KB URL or base64 line.
    private static func unit(in text: String, from start: String.Index) -> (end: String.Index, count: Int) {
        var end = start
        var length = 0
        func take() {
            text.formIndex(after: &end)
            length += 1
        }
        func takeSpace() {
            while length <= maxAtomicUnit, end < text.endIndex, text[end].isWhitespace { take() }
        }
        let first = text[start]
        if first.isWhitespace {
            takeSpace()
        } else if isCJK(first) {
            take()
        } else {
            while length <= maxAtomicUnit, end < text.endIndex,
                  !text[end].isWhitespace, !isCJK(text[end]) { take() }
            let marker = length <= 6 && "#>-*+".contains(first)
                && text[start..<end].allSatisfy { $0 == first }
            let afterMarker = end
            takeSpace()
            // A standalone heading/list marker flashes as a literal glyph
            // for a frame. Include the first word of the same line.
            if marker && end > afterMarker && length <= 8 && end < text.endIndex
                && !text[afterMarker..<end].contains(where: { $0.isNewline }) {
                if isCJK(text[end]) { take() }
                else {
                    while length <= maxAtomicUnit, end < text.endIndex,
                          !text[end].isWhitespace, !isCJK(text[end]) { take() }
                    takeSpace()
                }
            }
        }
        return (end, length)
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let value = ch.unicodeScalars.first?.value else { return false }
        switch value {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF,
             0xF900...0xFAFF, 0xFF01...0xFF65, 0x20000...0x323AF:
            return true
        default: return false
        }
    }
}
