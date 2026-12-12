import Foundation
import OneDayCore

/// 上次打开记录的宿主持久化（0.36.31，文件页 v2
/// §4.3）：纯值表 FileOpenHistory 落 UserDefaults
/// （JSON），打开动作即记即存。仅本机有效——排序辅
/// 助而已，丢了不伤数据（规格 §六切割声明）。
@MainActor
@Observable
/// §416 新鲜度普查豁免：本地打开历史落盘店，无远端新鲜度问题（判定表见 DESIGN §416）
final class FileOpenHistoryStore {
    private(set) var history: FileOpenHistory

    private static let defaultsKey = "files.openHistory.v1"

    init() {
        history = FileOpenHistory.deserialize(
            ScopedUserDefaults.shared.data(forKey: Self.defaultsKey)
        )
    }

    func record(path: String) {
        history.record(path: path, at: Date())
        if let data = history.serialized() {
            ScopedUserDefaults.shared.set(data, forKey: Self.defaultsKey)
        }
    }

    /// 排序入口（Core LibraryOrdering 的 openedAt 形态）
    var openedAtMap: [String: TimeInterval] {
        history.openedAtByPath
    }


}
