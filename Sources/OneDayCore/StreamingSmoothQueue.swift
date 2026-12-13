import Foundation

/// 只记录是否有尚未显示的增量。正文归有序部件所有，显示帧直接取最新全文，
/// 无需暂存待播字符串，也不会把旧段的内容带到新段。
public struct StreamingSmoothQueue: Sendable {
    public enum Trigger: Sendable {
        case delta
        case frame
        case flush
    }

    public private(set) var hasPendingFrame = false
    private var lastFrameTime: TimeInterval?

    public init() {}

    /// 首批和边界立即显示。普通增量合并到下一次显示刷新。
    /// 长 Markdown、低电量和过热时减少重排，仍一次显示全部已收到的文字。
    public mutating func publish(
        _ latest: String, on trigger: Trigger, now: TimeInterval, saving: Bool = false
    ) -> String? {
        switch trigger {
        case .delta:
            if lastFrameTime != nil {
                hasPendingFrame = true
                return nil
            }
        case .frame:
            guard hasPendingFrame else { return nil }
            if let lastFrameTime, now >= lastFrameTime,
               now - lastFrameTime < Self.interval(bytes: latest.utf8.count, saving: saving) {
                return nil
            }
        case .flush:
            break
        }
        hasPendingFrame = false
        lastFrameTime = latest.isEmpty ? nil : now
        return latest
    }

    private static func interval(bytes: Int, saving: Bool) -> TimeInterval {
        if saving { return bytes > 5_000 ? 0.15 : 0.09 }
        if bytes > 5_000 { return 0.09 }
        if bytes > 1_500 { return 0.06 }
        // 短回复跟随显示帧。无需再用一个计时器判断是否到了下一帧。
        return 0
    }
}
