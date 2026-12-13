import OneDayCore
import XCTest

/// 检查音频样本统计和并发读写。
final class DictationTapFeedBoxTests: XCTestCase {

    /// 并发队列 256 次喂入：计数一笔不差、末帧电平可读
    func testIngestFromConcurrentQueues() {
        let box = DictationAudioFeedBox()
        DispatchQueue.concurrentPerform(iterations: 256) { index in
            box.ingest(samples: [Float(index % 5) * 0.1, -0.2, 0.05])
            _ = box.latestRMS
        }
        XCTAssertEqual(box.ingestedBufferCount, 256)
        XCTAssertGreaterThanOrEqual(box.latestRMS, 0)
    }

    /// detached 任务（无任何 actor 上下文）里喂入大声
    /// 样本：RMS 应为 1.0（±1.0 满幅方波）
    func testIngestFromDetachedTask() async {
        let box = DictationAudioFeedBox()
        await Task.detached {
            box.ingest(samples: [1.0, -1.0, 1.0, -1.0])
        }.value
        XCTAssertEqual(box.ingestedBufferCount, 1)
        XCTAssertEqual(box.latestRMS, 1.0, accuracy: 0.0001)
    }

    /// 空样本喂入不崩、电平归零、计数照记
    func testIngestEmptySamples() {
        let box = DictationAudioFeedBox()
        box.ingest(samples: [])
        XCTAssertEqual(box.ingestedBufferCount, 1)
        XCTAssertEqual(box.latestRMS, 0)
    }

    /// reset 后电平与计数双清
    func testResetClearsState() {
        let box = DictationAudioFeedBox()
        box.ingest(samples: [0.5, -0.5])
        box.reset()
        XCTAssertEqual(box.latestRMS, 0)
        XCTAssertEqual(box.ingestedBufferCount, 0)
    }
}
