import Foundation

/// 中枢的消息记录合并服务器最近一页和本机存档。标为已读后仍可回看。
public enum ReportCardHistory {
    /// 留存上限：最近 200 条，超限丢最旧
    public static let retentionLimit = 200

    /// 合并现行与存档：同一 id 以现行（桥）为准——
    /// 内容与已读态皆服务端权威；只在存档里的（已
    /// 滑出桥窗口）保留存档最后所知状态。结果按
    /// createdAt 倒序（解析不了的垫后、彼此保入
    /// 序），最后截到留存上限
    public static func merge(
        live: [OverviewNotification],
        archived: [OverviewNotification]
    ) -> [OverviewNotification] {
        var seen = Set<String>()
        let combined = (live + archived).filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
        let dated = combined.enumerated().map {
            (offset: $0.offset, item: $0.element,
             date: NotificationGrouping.parseCreatedAt($0.element.createdAt))
        }
        let sorted = dated.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?):
                return x != y ? x > y : a.offset < b.offset
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.offset < b.offset
            }
        }
        return Array(sorted.map(\.item).prefix(retentionLimit))
    }
}
