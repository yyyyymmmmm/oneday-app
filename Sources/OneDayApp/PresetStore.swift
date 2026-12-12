import Foundation
import OneDayCore

/// 预设只保存在本机 UserDefaults 中，首次使用从空文档开始。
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
