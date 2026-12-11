import Foundation
import OneDayCore

/// 预设本地存储：预设定义完全保存在 App 本地 UserDefaults JSON 文档中，
/// 不再请求已废除的旧伴生桥 `/api/oneday-bridge/meta/model-combos`。
/// 旧桥一次性迁移已整删：无本地文档即空文档起步。
@MainActor
@Observable
final class PresetStore {
    private(set) var document: ModelComboDocument

    private let defaults: UserDefaults

    private enum Key {
        static let document = "presets.document"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Key.document),
           let decoded = try? JSONDecoder().decode(
               ModelComboDocument.self, from: data
           ) {
            document = decoded
        } else {
            document = .empty
        }
    }

    func replace(_ document: ModelComboDocument) {
        self.document = document
        if let data = try? JSONEncoder().encode(document) {
            defaults.set(data, forKey: Key.document)
        }
    }
}
