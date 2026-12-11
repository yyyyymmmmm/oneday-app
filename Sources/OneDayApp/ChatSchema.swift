import Foundation
import OneDayCore
import SwiftData

/// 本地库版本化迁移链（根治版包 3，DESIGN §332；
/// 待办第 122 条 G-05）：自本版起本地库的 schema
/// 演进只许走版本链——任何结构变更必须新开下一
/// 版本并在 ChatMigrationPlan 追加迁移段，不许原
/// 地改已冻结版本的模型定义。指纹由 SchemaFoun-
/// dationAppTests 钉死（各版的存储属性全集逐一
/// 登记，原地改动必然触发红）。
///
/// 版本沿革：
/// - V1（1.0.0）：§332 冻结时的现行两模型。台账
///   187 升版时已按规程复制冻结为独立定义（Chat-
///   SchemaV1Models.swift，嵌套于本枚举、实体名
///   不变），永不再改。
/// - V2（2.0.0）：台账 187 消息反应——ChatEntry
///   加 serverRowID（服务端行 id 钉桩）与 reac-
///   tionsData（反应镜像）两可选字段（均带默认
///   值，V1→V2 走轻量迁移段）。§383 升版时已按
///   规程复制冻结为独立定义（ChatSchemaV2-
///   Models.swift，嵌套于本枚举），永不再改。
/// - V3（3.0.0）：台账 154 消息级幂等——Chat-
///   Entry 加 clientMessageID（发件箱出队幂等
///   身份，可选带默认值，V2→V3 走轻量迁移
///   段）。凭据回执升版时已按规程复制冻结为独
///   立定义（ChatSchemaV3Models.swift，嵌套于
///   本枚举），永不再改。
/// - V4（4.0.0）：凭据回执呈现——ChatEntry 加
///   vaultReceiptService。
/// - V5（5.0.0）：turn ownership 三字段。
/// - V6（6.0.0）：删除旧待发双写字段；V5 pending
///   经自定义迁移映射为 ChatSendState.pending。
///   现行模型本体在 ChatStore.swift。
enum ChatSchemaV1: VersionedSchema {
    static var versionIdentifier: Schema.Version {
        Schema.Version(1, 0, 0)
    }

    /// 备份命名用的版本字面（与 versionIdentifier
    /// 同值，改版时两处同拍更新）
    static let versionTag = "1.0.0"

    static var models: [any PersistentModel.Type] {
        // 嵌套冻结副本（ChatSchemaV1Models.swift）：
        // 无限定名在本枚举作用域内先解到嵌套类型
        [ChatThread.self, ChatEntry.self]
    }
}

enum ChatSchemaV2: VersionedSchema {
    static var versionIdentifier: Schema.Version {
        Schema.Version(2, 0, 0)
    }

    /// 备份命名用的版本字面（同 V1 口径）
    static let versionTag = "2.0.0"

    static var models: [any PersistentModel.Type] {
        // 嵌套冻结副本（ChatSchemaV2Models.swift）：
        // 无限定名在本枚举作用域内先解到嵌套类型
        [ChatThread.self, ChatEntry.self]
    }
}

enum ChatSchemaV3: VersionedSchema {
    static var versionIdentifier: Schema.Version {
        Schema.Version(3, 0, 0)
    }

    /// 备份命名用的版本字面（同 V1 口径）
    static let versionTag = "3.0.0"

    static var models: [any PersistentModel.Type] {
        // 嵌套冻结副本（ChatSchemaV3Models.swift）：
        // 无限定名在本枚举作用域内先解到嵌套类型
        [ChatThread.self, ChatEntry.self]
    }
}

enum ChatSchemaV4: VersionedSchema {
    static var versionIdentifier: Schema.Version {
        Schema.Version(4, 0, 0)
    }

    /// 备份命名用的版本字面（同 V1 口径）
    static let versionTag = "4.0.0"

    static var models: [any PersistentModel.Type] {
        // 嵌套冻结副本（ChatSchemaV4Models.swift）
        [ChatThread.self, ChatEntry.self]
    }
}

enum ChatSchemaV5: VersionedSchema {
    static let versionIdentifier = Schema.Version(5, 0, 0)
    static let versionTag = "5.0.0"
    static var models: [any PersistentModel.Type] {
        // Nested frozen copy (ChatSchemaV5Models.swift).
        [ChatThread.self, ChatEntry.self]
    }
}

enum ChatSchemaV6: VersionedSchema {
    static let versionIdentifier = Schema.Version(6, 0, 0)
    static let versionTag = "6.0.0"
    static var models: [any PersistentModel.Type] {
        // Current models in ChatStore.swift.
        [ChatThread.self, ChatEntry.self]
    }
}

/// Current-version alias: container factory references
/// only this alias; bump by retargeting one line.
typealias CurrentChatSchema = ChatSchemaV6

/// Carries V5 parked-entry IDs across the custom stage.
/// Migration stages run sequentially in one process.
private final class PendingSendMigrationBox: @unchecked Sendable {
    static let shared = PendingSendMigrationBox()
    var entryIDs: Set<UUID> = []
}

/// 迁移计划（§332）：版本序列与逐级迁移段的唯一
/// 声明处。V1→V2、V2→V3、V3→V4 都只有带默认
/// 值的可选字段新增，走轻量迁移段（SwiftData 推
/// 断迁移）——不许绕过计划直接换 Schema 打开旧库
enum ChatMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] {
        [ChatSchemaV1.self, ChatSchemaV2.self, ChatSchemaV3.self, ChatSchemaV4.self, ChatSchemaV5.self, ChatSchemaV6.self]
    }

    static var stages: [MigrationStage] {
        [
            .lightweight(
                fromVersion: ChatSchemaV1.self,
                toVersion: ChatSchemaV2.self
            ),
            .lightweight(
                fromVersion: ChatSchemaV2.self,
                toVersion: ChatSchemaV3.self
            ),
            .lightweight(
                fromVersion: ChatSchemaV3.self,
                toVersion: ChatSchemaV4.self
            ),
            .lightweight(fromVersion: ChatSchemaV4.self, toVersion: ChatSchemaV5.self),
            .custom(
                fromVersion: ChatSchemaV5.self,
                toVersion: ChatSchemaV6.self,
                willMigrate: { context in
                    let entries = try context.fetch(
                        FetchDescriptor<ChatSchemaV5.ChatEntry>())
                    PendingSendMigrationBox.shared.entryIDs = Set(
                        entries.filter { $0.isPendingSend }.map(\.id))
                },
                didMigrate: { context in
                    let ids = PendingSendMigrationBox.shared.entryIDs
                    guard !ids.isEmpty else { return }
                    let entries = try context.fetch(
                        FetchDescriptor<ChatEntry>())
                    for entry in entries where ids.contains(entry.id) {
                        entry.sendStateRaw =
                            ChatSendState.pending.rawValue
                        entry.sendFailed = false
                    }
                    try context.save()
                    PendingSendMigrationBox.shared.entryIDs = []
                }
            ),
        ]
    }
}
