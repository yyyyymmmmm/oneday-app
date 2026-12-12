import XCTest
@testable import OneDayCore

/// 流式平滑队列钉测（2026-12-04 阶段一换代：去固
/// 定限速、改滞后预算制）。
///
/// 旧钉（速率常数 50/600、单拍步长上界、千字必须
/// 多拍才排空）随旧口径一并改判——那几条正是「回
/// 复出来很慢」的成因。新钉只钉三件事：
/// 1. 积压小时平滑逐字（速率 ≈ smoothRatePerSecond）；
/// 2. 积压大时按滞后预算加速，任一时刻显示落后已
///    收内容不超过 targetLagSeconds（+ 一拍容差）；
/// 3. 流结束时最后一字在 targetLagSeconds 内显完。
///
/// §494 不变量全部平移保留：已显恒为目标前缀、快
/// 照单调、flush 逐字一致、非前缀目标自重置、首拍
/// 只放一个词单元。
final class StreamingSmoothQueueTests: XCTestCase {

    private func text(_ n: Int) -> String {
        String(repeating: "字", count: n)
    }

    // MARK: - 首拍：立刻有字，非整段甩出（§494 平移）

    func testFirstReleaseIsSingleUnitOnly() {
        var queue = StreamingSmoothQueue()
        let snapshot = queue.offer("你好世界", now: 100)
        // CJK 一字一单元：首拍只「你」
        XCTAssertEqual(snapshot, "你")
        XCTAssertEqual(queue.publishedText, "你")
        XCTAssertEqual(queue.publishCount, 1)
        XCTAssertTrue(queue.hasUnpublished)
    }

    func testFirstReleaseDoesNotDumpLongChunk() {
        var queue = StreamingSmoothQueue()
        let snapshot = queue.offer(text(40), now: 0)
        XCTAssertEqual(snapshot, text(1))
        XCTAssertTrue(queue.hasUnpublished)
    }

    func testFirstReleaseLatinTakesWholeWordNotMidWord() {
        var queue = StreamingSmoothQueue()
        let snapshot = queue.offer("hello world", now: 0)
        XCTAssertEqual(snapshot, "hello ")
        XCTAssertEqual(queue.publishedText, "hello ")
    }

    func testFirstReleaseCapsPathologicalWord() {
        var queue = StreamingSmoothQueue()
        let snapshot = queue.offer(
            String(repeating: "a", count: 100), now: 0
        )
        XCTAssertEqual(
            snapshot?.count, StreamingSmoothQueue.firstReleaseCap)
    }

    func testLongLatinWordDoesNotStallForItsEntireCharacterCount() {
        var queue = StreamingSmoothQueue()
        XCTAssertEqual(queue.offer("Hello synchronization 再见", now: 0), "Hello ")
        XCTAssertNil(queue.tick(now: 0.08))
        XCTAssertEqual(queue.tick(now: 0.14), "Hello synchronization ")
        XCTAssertEqual(queue.unpublishedCount, 2)
    }

    func testHeadingAndBulletStartWithReadableContent() {
        var queue = StreamingSmoothQueue()
        XCTAssertEqual(queue.offer("## 测试标题", now: 0), "## 测")
        queue.reset()
        XCTAssertEqual(queue.offer("- first bullet", now: 0), "- first ")
        queue.reset()
        XCTAssertEqual(queue.offer("こんにちは", now: 0), "こ")
    }

    func testExtendedLiveGraphemeDoesNotReplayPreviousWords() {
        for (initial, joined) in [("家人👨", "家人👨‍👩‍👧‍👦"), ("中文e", "中文e\u{301}"), ("点赞👍", "点赞👍🏽")] {
            var queue = StreamingSmoothQueue()
            queue.offer(initial, now: 0)
            queue.flush()
            XCTAssertEqual(queue.offer(joined + "继续", now: 0.01), joined)
            XCTAssertEqual(queue.unpublishedCount, 2)
            XCTAssertEqual(queue.flush(), joined + "继续")
        }
    }

    func testLargeDrainCannotBeExtendedByDuplicateCompletionOrSparseFrames() {
        var queue = StreamingSmoothQueue()
        let full = String(repeating: "👩🏽‍💻", count: 5_000)
        queue.offer(full, now: 1)
        queue.beginDrain(now: 1)
        queue.tick(now: 1.1)
        XCTAssertTrue(queue.isDraining)
        queue.beginDrain(now: 1.2)
        XCTAssertEqual(queue.tick(now: 1.3), full)
        XCTAssertFalse(queue.hasUnpublished)
        XCTAssertFalse(queue.isDraining)
        XCTAssertNil(queue.flush())
    }

    // MARK: - 平滑档：积压小就逐字，不抢跑（新口径）

    func testCaughtUpPacesAtSmoothRate() {
        // 10 字积压远没逼近 0.3s 截止：走平滑档 60
        // 字/秒 ≈ 每 32ms 近两字，不整段追上
        var queue = StreamingSmoothQueue()
        _ = queue.offer(text(10), now: 0)
        XCTAssertEqual(queue.publishedText, text(1))
        XCTAssertEqual(
            queue.publishRate(backlog: 9, now: 0),
            StreamingSmoothQueue.smoothRatePerSecond,
            accuracy: 0.001)
        XCTAssertEqual(queue.tick(now: 0.032), text(2))
        XCTAssertEqual(queue.tick(now: 0.064), text(4))
    }

    func testNoBacklogNoPublish() {
        var queue = StreamingSmoothQueue()
        _ = queue.offer("abc", now: 0)
        XCTAssertEqual(queue.publishedText, "abc")
        XCTAssertNil(queue.tick(now: 10))
        XCTAssertNil(queue.offer("abc", now: 10))
        XCTAssertEqual(queue.publishCount, 1)
    }

    // MARK: - 滞后预算：积压大就加速，落后不超过 0.3s

    func testBurstIsSmoothedNotDumped() {
        // 2026-12-04 二修：服务端一次倾倒 1000 字时，
        // 屏幕必须**摊开**出字，不许一瞬甩完（旧钉
        // 「0.3 秒内显完」正是「一坨」的定因）。流式
        // 期速率封顶 maxRatePerSecond，故耗时下界约
        // 1000/240 秒
        var queue = StreamingSmoothQueue()
        let full = text(1000)
        _ = queue.offer(full, now: 0)
        XCTAssertEqual(queue.publishedText, text(1))
        var now = 0.0
        var ticks = 0
        var lastCount = 1
        while queue.hasUnpublished, ticks < 400 {
            now += 0.032
            let snapshot = queue.tick(now: now)
            XCTAssertNotNil(snapshot)
            let count = snapshot?.count ?? lastCount
            XCTAssertGreaterThan(
                count, lastCount, "每拍必须推进，不许原地等")
            XCTAssertTrue(
                full.hasPrefix(snapshot ?? ""),
                "快照恒为全文前缀")
            lastCount = count
            ticks += 1
        }
        XCTAssertFalse(queue.hasUnpublished)
        XCTAssertEqual(queue.publishedText, full)
        XCTAssertGreaterThanOrEqual(
            now,
            1000.0 / StreamingSmoothQueue.maxRatePerSecond - 0.1,
            "千字倾倒必须摊开成多秒出字，不许一瞬甩完")
        XCTAssertLessThanOrEqual(
            now,
            1000.0 / StreamingSmoothQueue.maxRatePerSecond + 1.0,
            "摊开也不许无限拖")
    }

    func testContinuousGenerationKeepsLagWithinBudget() {
        // 100 字/秒持续生成两秒：任一时刻显示落后
        // 已收内容都不许超过滞后预算
        var queue = StreamingSmoothQueue()
        var full = ""
        var now = 0.0
        var fed = 0
        var maxLagSeconds = 0.0
        while now < 2.0 {
            if now >= Double(fed) * 0.1 {
                full += text(10)
                fed += 1
                _ = queue.offer(full, now: now)
            }
            now += 0.032
            _ = queue.tick(now: now)
            let backlog = full.count - queue.publishedText.count
            maxLagSeconds = max(
                maxLagSeconds, Double(backlog) / 100.0)
        }
        XCTAssertLessThanOrEqual(
            maxLagSeconds,
            StreamingSmoothQueue.targetLagSeconds + 0.15,
            "持续生成下显示滞后须锁在预算内")
        XCTAssertGreaterThan(fed, 1)
    }

    func testFinalCharsAppearWithinLagBudget() {
        // 回复结束（不再来新字）时，最后一字必在到
        // 达后预算内显完
        var queue = StreamingSmoothQueue()
        _ = queue.offer(text(50), now: 0)
        var now = 0.0
        while queue.hasUnpublished, now < 1 {
            now += 0.032
            _ = queue.tick(now: now)
        }
        let arrival = 1.0
        _ = queue.offer(text(60), now: arrival)
        now = arrival
        var guardTicks = 0
        while queue.hasUnpublished, guardTicks < 100 {
            now += 0.032
            _ = queue.tick(now: now)
            guardTicks += 1
        }
        XCTAssertFalse(queue.hasUnpublished)
        XCTAssertLessThanOrEqual(
            now - arrival,
            StreamingSmoothQueue.targetLagSeconds + 0.032)
    }

    // MARK: - 封段 drain：窗口内排空，不整块跳

    func testSealDrainCompletesWithinTarget() {
        var queue = StreamingSmoothQueue()
        let full = text(400)
        _ = queue.offer(full, now: 0)
        var now = 0.0
        for _ in 0..<2 {
            now += 0.032
            _ = queue.tick(now: now)
        }
        XCTAssertTrue(queue.hasUnpublished)
        let preSealCount = queue.publishedText.count
        XCTAssertGreaterThan(preSealCount, 1)
        XCTAssertLessThan(preSealCount, 400)
        queue.beginDrain()
        XCTAssertTrue(queue.isDraining)
        let drainStart = now
        var drainTicks = 0
        while queue.hasUnpublished, drainTicks < 100 {
            now += 0.032
            let snapshot = queue.tick(now: now)
            XCTAssertNotNil(snapshot)
            XCTAssertTrue(full.hasPrefix(snapshot ?? ""))
            drainTicks += 1
        }
        XCTAssertGreaterThanOrEqual(
            drainTicks, 3,
            "封段余量须多拍排空，不许一拍整段到位")
        XCTAssertLessThanOrEqual(
            now - drainStart,
            StreamingSmoothQueue.drainTargetSeconds + 0.032,
            "drain 须在目标窗口内排空")
        XCTAssertEqual(queue.publishedText, full)
        XCTAssertFalse(queue.isDraining)
    }

    // MARK: - 速率函数

    func testPublishRateGrowsWithBacklogAndCaps() {
        var queue = StreamingSmoothQueue()
        _ = queue.offer(text(2000), now: 0)
        // 未逼近截止（now = 0，截止 0.3）：积压越大
        // 速率越高，且恒不低于平滑档
        let small = queue.publishRate(backlog: 30, now: 0)
        let large = queue.publishRate(backlog: 600, now: 0)
        XCTAssertEqual(
            small, StreamingSmoothQueue.smoothRatePerSecond,
            accuracy: 0.001, "小积压不加速，走平滑档")
        XCTAssertGreaterThan(large, small)
        XCTAssertEqual(
            queue.publishRate(backlog: 100_000, now: 0),
            StreamingSmoothQueue.maxRatePerSecond)
        // 已过截止：按一帧窗口全速追
        XCTAssertEqual(
            queue.publishRate(backlog: 100, now: 1.0),
            StreamingSmoothQueue.maxRatePerSecond)
    }

    // MARK: - 闲置不囤预算（§494 平移）

    func testIdleDoesNotHoardBudget() {
        var queue = StreamingSmoothQueue()
        _ = queue.offer(text(10), now: 0)
        var now = 0.0
        var guardTicks = 0
        while queue.hasUnpublished, guardTicks < 100 {
            now += 0.032
            _ = queue.tick(now: now)
            guardTicks += 1
        }
        XCTAssertEqual(queue.publishedText, text(10))
        // 长闲置（100 秒无新文本）：心跳只清预算
        XCTAssertNil(queue.tick(now: 100))
        // 新文本到达：从当前拍起算，不许把闲置时长
        // 折算成预算暴吐
        let first = queue.offer(text(110), now: 100)
        XCTAssertNil(first)
        let second = queue.tick(now: 100.032)
        XCTAssertGreaterThan(second?.count ?? 0, 10)
        XCTAssertLessThanOrEqual(second?.count ?? 0, 26)
        XCTAssertTrue(queue.hasUnpublished)
    }

    // MARK: - 句读微停顿只在追平时生效

    func testPunctuationPauseOnlyWhenCaughtUp() {
        // 只剩两字：句号后停 0.1s，然后才继续
        var queue = StreamingSmoothQueue()
        XCTAssertEqual(queue.offer("好。继续", now: 0), "好")
        XCTAssertEqual(queue.tick(now: 0.05), "好。")
        XCTAssertNil(queue.tick(now: 0.10))
        // 积分压时不停顿：每拍都推进
        var busy = StreamingSmoothQueue()
        let punctuated = String(repeating: "字。", count: 30)
        _ = busy.offer(punctuated, now: 0)
        let step = busy.tick(now: 0.032)
        XCTAssertNotNil(step)
        XCTAssertGreaterThan(step?.count ?? 0, 1)
    }

    // MARK: - 前缀单调＋落定逐字一致（§494 平移）

    func testSnapshotsArePrefixesAndFinalFlushMatchesAssembler() {
        var assembler = OrderedTurnParts()
        var queue = StreamingSmoothQueue()
        let deltas = [
            "第一段", "继续生长", "，直到工具打断",
            "新段开始", "，收尾",
        ]
        var now = 0.0
        var snapshots: [String] = []
        for (index, delta) in deltas.enumerated() {
            assembler.appendTextDelta(delta, now: 0)
            now += 0.1
            if let snapshot = queue.offer(
                assembler.mergedFullText, now: now
            ) {
                snapshots.append(snapshot)
            }
            if index == 2 {
                XCTAssertNotNil(assembler.sealCurrentText(now: 0))
                // 封段不再 flush——drain 排空后已显与封
                // 段全文一致
                queue.beginDrain()
                var drainGuard = 0
                while queue.hasUnpublished, drainGuard < 500 {
                    now += 0.032
                    if let snapshot = queue.tick(now: now) {
                        snapshots.append(snapshot)
                    }
                    drainGuard += 1
                }
                XCTAssertEqual(
                    queue.publishedText, "第一段继续生长，直到工具打断")
            }
        }
        if let final = queue.flush() {
            snapshots.append(final)
        }
        let expected = assembler.mergedFullText
        XCTAssertEqual(snapshots.last, expected)
        XCTAssertEqual(
            expected, "第一段继续生长，直到工具打断\n\n新段开始，收尾")
        for snapshot in snapshots {
            XCTAssertTrue(
                expected.hasPrefix(snapshot),
                "快照必须是最终全文的前缀：\(snapshot)")
        }
        for pair in zip(snapshots, snapshots.dropFirst()) {
            XCTAssertTrue(
                pair.1.hasPrefix(pair.0),
                "快照序列必须单调生长")
        }
        XCTAssertEqual(queue.publishedText, expected)
    }

    // MARK: - 断流恢复回放拼接（§494 平移）

    func testReplaySpliceAfterRestoreConvergesToSameText() {
        var continuous = OrderedTurnParts()
        var continuousQueue = StreamingSmoothQueue()
        let partA = ["甲段起手", "，继续"]
        let partB = ["，工具后新段", "，收尾"]
        for delta in partA { continuous.appendTextDelta(delta, now: 0) }
        continuous.sealCurrentText(now: 0)
        for delta in partB { continuous.appendTextDelta(delta, now: 0) }
        _ = continuousQueue.offer(continuous.mergedFullText, now: 0)
        _ = continuousQueue.flush()

        var restored = OrderedTurnParts()
        restored.restoreTextSegments(
            sealed: ["甲段起手，继续"], current: "", now: 0)
        _ = restored.sealCurrentText(now: 0)
        for delta in partB { restored.appendTextDelta(delta, now: 0) }
        var restoredQueue = StreamingSmoothQueue()
        _ = restoredQueue.offer(restored.mergedFullText, now: 0)
        _ = restoredQueue.flush()

        XCTAssertEqual(
            restored.mergedFullText, continuous.mergedFullText)
        XCTAssertEqual(
            restoredQueue.publishedText,
            continuousQueue.publishedText)
    }

    func testQueueKeepsPrefixAcrossRehangContinuation() {
        var queue = StreamingSmoothQueue()
        _ = queue.offer("前半段", now: 0)
        // 首拍只一字「前」
        XCTAssertEqual(queue.publishedText, "前")
        let snapshot = queue.offer("前半段后半段", now: 0.1)
        XCTAssertNotNil(snapshot)
        XCTAssertTrue("前半段后半段".hasPrefix(queue.publishedText))
        XCTAssertTrue(queue.publishedText.hasPrefix("前"))
        _ = queue.flush()
        XCTAssertEqual(queue.publishedText, "前半段后半段")
    }

    // MARK: - 非追加形态自重置（§494 平移）

    func testDivergentTargetResetsAndRepublishes() {
        var queue = StreamingSmoothQueue()
        _ = queue.offer("原文一段", now: 0)
        let snapshot = queue.offer("完全不同的新文", now: 0.01)
        XCTAssertEqual(snapshot, "完")
        XCTAssertEqual(queue.publishedText, "完")
        XCTAssertTrue(queue.hasUnpublished)
    }

    func testResetClearsEverything() {
        var queue = StreamingSmoothQueue()
        _ = queue.offer(text(50), now: 0)
        queue.beginDrain()
        queue.reset()
        XCTAssertEqual(queue.publishedText, "")
        XCTAssertEqual(queue.publishCount, 0)
        XCTAssertFalse(queue.hasUnpublished)
        XCTAssertFalse(queue.isDraining)
        XCTAssertEqual(queue.offer("新轮", now: 1), "新")
    }
}
