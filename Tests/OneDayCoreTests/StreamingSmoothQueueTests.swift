import XCTest
@testable import OneDayCore

final class StreamingSmoothQueueTests: XCTestCase {
    func testFirstPacketIsCompleteEvenForLongWordsOrMarkdown() {
        for text in ["你好，世界。", "hello world", "# 标题\n\n- 清单", String(repeating: "a", count: 100_000)] {
            var queue = StreamingSmoothQueue()
            XCTAssertEqual(queue.publish(text, on: .delta, now: 1), text)
            XCTAssertFalse(queue.hasPendingFrame)
            XCTAssertNil(queue.publish(text, on: .frame, now: 2))
        }
    }

    func testBurstPublishesOnlyTheLatestFullSnapshotAtNextFrame() {
        var queue = StreamingSmoothQueue()
        var full = "开始。"
        XCTAssertEqual(queue.publish(full, on: .delta, now: 1), full)
        for _ in 0..<80 {
            full += "字"
            XCTAssertNil(queue.publish(full, on: .delta, now: 1.01))
        }
        XCTAssertTrue(queue.hasPendingFrame)
        XCTAssertEqual(queue.publish(full, on: .frame, now: 1.033), full)
        XCTAssertFalse(queue.hasPendingFrame)
        XCTAssertNil(queue.publish(full, on: .frame, now: 1.066))
    }

    func testShortMessagesFollowEveryDisplayFrameWithoutPunctuationPauses() {
        var queue = StreamingSmoothQueue()
        var text = "第一句。"
        XCTAssertEqual(queue.publish(text, on: .delta, now: 0), text)
        for (index, delta) in ["下一句，", "第三句！", "再见。"].enumerated() {
            let now = Double(index + 1) / 30
            text += delta
            XCTAssertNil(queue.publish(text, on: .delta, now: now - 0.01))
            XCTAssertEqual(queue.publish(text, on: .frame, now: now), text)
        }
    }

    func testUnicodeExtensionsDoNotReplayOrSplitPreviouslyPublishedText() throws {
        for (prefix, extensionText) in [("文字e", "\u{301}"), ("文字👩", "🏽"), ("文字👨", "\u{200D}👧")] {
            var queue = StreamingSmoothQueue()
            XCTAssertEqual(queue.publish(prefix, on: .delta, now: 0), prefix)
            let full = prefix + extensionText + "继续"
            XCTAssertNil(queue.publish(full, on: .delta, now: 0.01))
            let shown = try XCTUnwrap(queue.publish(full, on: .frame, now: 0.033))
            XCTAssertTrue(shown.utf8.elementsEqual(full.utf8))
        }
    }

    func testLongAndPowerSavingFramesCoalesceWithoutLosingPendingText() {
        for (bytes, saving, interval) in [(1_501, false, 0.06), (5_001, false, 0.09),
                                          (100, true, 0.09), (5_001, true, 0.15)] {
            var queue = StreamingSmoothQueue()
            let first = String(repeating: "a", count: bytes)
            XCTAssertEqual(queue.publish(first, on: .delta, now: 0, saving: saving), first)
            XCTAssertNil(queue.publish(first + "甲", on: .delta, now: 0.01, saving: saving))
            XCTAssertNil(queue.publish(first + "甲", on: .frame, now: interval - 0.001, saving: saving))
            XCTAssertTrue(queue.hasPendingFrame)
            let full = first + "甲乙"
            XCTAssertNil(queue.publish(full, on: .delta, now: interval, saving: saving))
            XCTAssertEqual(queue.publish(full, on: .frame, now: interval, saving: saving), full)
            XCTAssertFalse(queue.hasPendingFrame)
        }
    }

    func testBoundaryAndFinalOnlyOutputBypassPowerSavingAndPacing() {
        var queue = StreamingSmoothQueue()
        let full = String(repeating: "最终输出", count: 10_000)
        XCTAssertEqual(queue.publish("首批", on: .delta, now: 1), "首批")
        XCTAssertNil(queue.publish("首批和积压", on: .delta, now: 1.001))
        XCTAssertEqual(queue.publish(full, on: .flush, now: 1.002, saving: true), full)
        XCTAssertFalse(queue.hasPendingFrame)
        XCTAssertNil(queue.publish(full, on: .frame, now: 1.5))
        var finalOnly = StreamingSmoothQueue()
        XCTAssertEqual(finalOnly.publish(full, on: .flush, now: 1, saving: true), full)
    }

    func testFollowingSegmentStartsImmediatelyAndOldTickCannotReplay() {
        var queue = StreamingSmoothQueue()
        XCTAssertEqual(queue.publish("原文", on: .delta, now: 1), "原文")
        XCTAssertNil(queue.publish("原文尚在增长", on: .delta, now: 1.01))
        XCTAssertEqual(queue.publish("", on: .flush, now: 1.02), "")
        XCTAssertEqual(queue.publish("新段", on: .delta, now: 1.021), "新段")
        XCTAssertNil(queue.publish("新段", on: .frame, now: 1.03))
    }

    func testAuthoritativeCorrectionAndClockRollbackNeverStall() {
        var queue = StreamingSmoothQueue()
        XCTAssertEqual(queue.publish("初始回复", on: .delta, now: 100), "初始回复")
        XCTAssertNil(queue.publish("更正后的回复", on: .delta, now: 101))
        XCTAssertEqual(queue.publish("更正后的回复", on: .frame, now: 1, saving: true), "更正后的回复")
    }

    func testPublishedSnapshotsFollowAssemblerAcrossSealAndRestore() {
        var parts = OrderedTurnParts()
        var queue = StreamingSmoothQueue()
        var shown: [String] = []
        for (index, delta) in ["第一段", "，继续", "工具之后", "，收尾"].enumerated() {
            let now = Double(index)
            parts.appendTextDelta(delta, now: now)
            if let batch = queue.publish(parts.mergedFullText, on: .delta, now: now) {
                shown.append(batch)
            }
            if index == 1 { XCTAssertNotNil(parts.sealCurrentText(now: now)) }
            if let batch = queue.publish(parts.mergedFullText, on: index == 1 ? .flush : .frame, now: now + 0.1) {
                shown.append(batch)
            }
        }
        XCTAssertEqual(shown, ["第一段", "第一段，继续", "第一段，继续\n\n工具之后", "第一段，继续\n\n工具之后，收尾"])
        for pair in zip(shown, shown.dropFirst()) {
            XCTAssertTrue(pair.1.hasPrefix(pair.0))
        }
        var restored = OrderedTurnParts()
        restored.restoreTextSegments(sealed: ["第一段，继续"], current: "工具之后", now: 0)
        restored.appendTextDelta("，收尾", now: 1)
        var restoredQueue = StreamingSmoothQueue()
        XCTAssertEqual(restoredQueue.publish(restored.mergedFullText, on: .delta, now: 1), shown.last)
    }
}
