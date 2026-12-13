import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 智能体身份缓存存储（§253 身份包，复杂化审计 C-2
/// 收敛）：名字与头像的真值只有服务端一份（名字＝
/// SOUL、头像＝伴生头像仓），本店只存带时间戳的缓
/// 存副本——呈现读副本、刷新整份替换副本，不存
/// 「覆盖」语义、不做双账裁决。用户在 App 里改名/
/// 换头像＝写穿服务端（AppState 编排），成功后以服
/// 务端回读刷新副本。
///
/// 落盘口径：
/// - 缓存值（Core IdentityNameCache/IdentityAvatar-
///   Cache）JSON 进 UserDefaults，与既有偏好同层。
/// - 头像图本体进 Application Support/AgentProfile/
///   avatar-cache.jpg（512 边长 JPEG）——图数据不进
///   UserDefaults、不进 Keychain（不是凭据）。
/// - 升级迁移：旧账键组（改名覆盖/来源/双槽头像/
///   时刻账）在 init 里经 Core IdentityLegacyMigra-
///   tion 最后一判播种新缓存后全量删除；本机侧胜出
///   的值置待推标记，首次连通刷新时写穿服务端。
@MainActor
@Observable
/// §416 新鲜度普查豁免：名字/头像本地缓存＋serverUpdatedAt 自有时刻口径，非名单面（判定表见 DESIGN §416）
final class AgentProfileStore {
    private enum Keys {
        static let nameCache = "identity.nameCache"
        static let avatarCache = "identity.avatarCache"
        static let namePushPending = "identity.namePushPending"
        static let avatarPushPending = "identity.avatarPushPending"
        // 旧账键组（§253 迁移读后即删，勿再写）
        static let legacyNameOverride =
            "agentProfile.displayNameOverride"
        static let legacyNameOverrideProvenance =
            "agentProfile.displayNameOverrideProvenance"
        static let legacyLastKnownSoulName =
            "agentProfile.lastKnownSoulName"
        static let legacyLastKnownSoulUpdatedAt =
            "agentProfile.lastKnownSoulUpdatedAt"
        static let legacyAvatarPresetID =
            "agentProfile.avatarPresetID"
        static let legacyUsesCustomAvatar =
            "agentProfile.usesCustomAvatar"
        static let legacyAIItemID = "agentProfile.aiAvatarItemID"
        static let legacyAIPresetID =
            "agentProfile.aiAvatarPresetID"
        static let legacyAIUpdatedAt =
            "agentProfile.aiAvatarUpdatedAt"
        static let legacyAvatarSelectedAt =
            "agentProfile.avatarSelectedAt"
        static let legacyUserAvatarLocked =
            "agentProfile.userAvatarLocked"
    }

    /// 名字缓存（服务端现行身份名的副本）；从未刷新
    /// 到为 nil，呈现回落 Hermes
    private(set) var nameCache: IdentityNameCache?

    /// 头像缓存（头像仓当前指针的副本）；仓从未设过
    /// 当前头像/从未同步到为 nil，呈现回落缺省预置
    private(set) var avatarCache: IdentityAvatarCache?

    /// 迁移待推：本机旧选择胜出但尚未写穿服务端。
    /// true 时刷新链先推后读（AgentAvatarSync/名字刷
    /// 新），推成功即清；推失败保留缓存原样、不许以
    /// 服务端读数覆盖掉用户胜出值
    private(set) var namePushPending = false
    private(set) var avatarPushPending = false

    /// 变更修订号：每次缓存变更 +1——分享名片图等派
    /// 生渲染以此为重算键
    private(set) var revision = 0

    /// 当前头像图（解析缓存）：缓存图缺失/损坏时回
    /// 落缺省预置，不让任何露脸面开天窗
    private(set) var avatarUIImage: UIImage

    private var cachedAvatarImage: UIImage?

    private let defaults: UserDefaults
    private let imageURL: URL

    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        imageURL = (directory ?? Self.profileDirURL).appendingPathComponent("avatar-cache.jpg")
        let decoder = JSONDecoder()
        var loadedName: IdentityNameCache?
        var loadedAvatar: IdentityAvatarCache?
        var loadedImage: UIImage?
        var namePush = false
        var avatarPush = false

        if let data = defaults.data(forKey: Keys.nameCache) {
            loadedName = try? decoder.decode(
                IdentityNameCache.self, from: data
            )
        }
        if let data = defaults.data(forKey: Keys.avatarCache) {
            loadedAvatar = try? decoder.decode(
                IdentityAvatarCache.self, from: data
            )
        }
        if loadedName != nil || loadedAvatar != nil
            || defaults.object(forKey: Keys.nameCache) != nil
            || defaults.object(forKey: Keys.avatarCache) != nil {
            // 新账已立：直接读缓存元数据；自定义头像磁盘读取推迟到后台异步任务，
            // 避免冷启动 init() 阻塞主线程（P2 流畅度根治）。
            namePush = defaults.bool(forKey: Keys.namePushPending)
            avatarPush = defaults.bool(
                forKey: Keys.avatarPushPending
            )
        } else if directory == nil && Self.hasLegacyLedger(defaults) {
            // 旧账迁移（§253 一次性）：最后一判在 Core
            let migration = Self.migrateLegacy(defaults)
            loadedName = migration.nameCache
            loadedAvatar = migration.avatarCache
            loadedImage = migration.image
            namePush = migration.namePushPending
            avatarPush = migration.avatarPushPending
        }

        nameCache = loadedName
        avatarCache = loadedAvatar
        cachedAvatarImage = loadedImage
        namePushPending = namePush
        avatarPushPending = avatarPush
        avatarUIImage = Self.resolveAvatar(cache: loadedAvatar, cachedImage: loadedImage)
        if case .image = loadedAvatar?.selection, loadedImage == nil {
            scheduleDeferredAvatarHydration()
        }
    }

    private func scheduleDeferredAvatarHydration() {
        let currentCache = avatarCache
        let url = imageURL
        Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                Self.loadCachedAvatarFile(at: url)
            }.value
            if let self, self.avatarCache?.selection == currentCache?.selection,
               self.cachedAvatarImage == nil, let loaded {
                self.cachedAvatarImage = loaded
                self.avatarUIImage = loaded
                self.revision += 1
            }
        }
    }

    /// 对外头像（SwiftUI 图）：资产图与解析图同形，
    /// 消费面原有的 resizable/frame/clip 修饰链不变
    var avatarImage: Image {
        Image(uiImage: avatarUIImage)
    }

    /// 缓存里的现行名（呈现单一出口的上游）
    var cachedName: String? { nameCache?.name }

    /// 编辑器选中态：当前头像选择（缓存口径）——预
    /// 置看 id、图片看形态；无缓存回 nil（编辑器无
    /// 勾，呈现回落缺省但那不是「已选」）
    var currentAvatarSelection: AgentAvatarSelection? {
        switch avatarCache?.selection {
        case .preset: return .default
        case .image(_): return .custom
        case nil: return nil
        }
    }

    // MARK: - 名字缓存

    /// 刷新替换名字缓存（服务端回读确认后调用）：整
    /// 份替换、cachedAt 记当下。值没变不惊动修订号
    func applyName(_ name: String, serverUpdatedAt: Date?) {
        let cache = IdentityNameCache(
            name: name, serverUpdatedAt: serverUpdatedAt,
            cachedAt: Date()
        )
        guard cache.name != nameCache?.name
                || cache.serverUpdatedAt != nameCache?.serverUpdatedAt
        else {
            nameCache = cache
            persistName()
            return
        }
        nameCache = cache
        persistName()
        revision += 1
    }

    /// 待推写穿成功后清标记（AppState 名字刷新链在推
    /// 成功后调用，随后以服务端回读整份替换缓存）
    func markNamePushed() {
        guard namePushPending else { return }
        namePushPending = false
        defaults.set(
            false, forKey: Keys.namePushPending
        )
    }

    /// 后台写穿失败置待推（AppState 改名写链的失败口
    /// 调用，2026-12-02 接通）：本机名自此为待推真
    /// 源——刷新链（adoptFetchedIdentityName）先推后
    /// 读、推失败不许以服务端旧值盖回；推成由刷新链
    /// 或写链回读核实后 markNamePushed 清标
    func markNamePushPending() {
        guard !namePushPending else { return }
        namePushPending = true
        defaults.set(
            true, forKey: Keys.namePushPending
        )
    }

    private func persistName() {
        if let nameCache,
           let data = try? JSONEncoder().encode(nameCache) {
            defaults.set(data, forKey: Keys.nameCache)
        }
    }

    // MARK: - 头像缓存

    /// 同步/写穿后的头像缓存整份替换（AgentAvatar-
    /// Sync 与写穿链共用唯一入口）：imageData 非 nil
    /// 时制备落盘为缓存图；为 nil 且新缓存仍是图片
    /// 形态时保留既有缓存图（同条目只刷时刻不重下
    /// 载）。cache 为 nil＝仓明确没有当前头像，清缓
    /// 存、呈现回落缺省预置
    @discardableResult
    func applyAvatarFromSync(
        cache: IdentityAvatarCache?, imageData: Data?
    ) -> Bool {
        var newImage = cachedAvatarImage
        if let imageData {
            guard let prepared = Self.preparedCustomAvatar(
                from: imageData
            ),
                  let jpeg = prepared.jpegData(
                      compressionQuality: 0.85
                  )
            else {
                // 图制备失败：整份不动（保上次缓存），
                // 不许拿坏图把呈现打空
                return false
            }
            do {
                try FileManager.default.createDirectory(at: imageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try jpeg.write(
                    to: imageURL, options: .atomic
                )
            } catch {
                return false
            }
            newImage = prepared
        }
        let previousSelection = avatarCache?.selection
        let changed = previousSelection != cache?.selection || imageData != nil
        avatarCache = cache
        if case .image(_) = cache?.selection {
            cachedAvatarImage = newImage
        } else {
            cachedAvatarImage = nil
            if cache?.selection != nil || imageData == nil {
                try? FileManager.default.removeItem(
                    at: imageURL
                )
            }
        }
        if let cache,
           let data = try? JSONEncoder().encode(cache) {
            defaults.set(data, forKey: Keys.avatarCache)
        } else if cache == nil {
            defaults.removeObject(forKey: Keys.avatarCache)
        }
        if changed {
            refreshAvatarImage()
            revision += 1
        }
        if case .image = cache?.selection, cachedAvatarImage == nil {
            scheduleDeferredAvatarHydration()
        }
        return true
    }

    /// 待推写穿成功后清标记（AgentAvatarSync 在推成
    /// 功、整份替换缓存前调用）
    func markAvatarPushed() {
        guard avatarPushPending else { return }
        avatarPushPending = false
        defaults.set(
            false, forKey: Keys.avatarPushPending
        )
    }

    /// 后台写穿失败置待推（AppState 换头像两口的失败
    /// 口调用，2026-12-02 接通）：本机选择自此为待推
    /// 真源——同步链（AgentAvatarSync）先推后读、推
    /// 失败保留缓存原样不被仓旧指针盖回；推成由同步
    /// 链 markAvatarPushed 清标
    func markAvatarPushPending() {
        guard !avatarPushPending else { return }
        avatarPushPending = true
        defaults.set(
            true, forKey: Keys.avatarPushPending
        )
    }

    /// 待推写穿用的缓存图原始字节（已是制备过的
    /// JPEG，直接上仓）；无图回 nil
    func cachedAvatarImageData() -> Data? {
        try? Data(contentsOf: imageURL)
    }

    /// 缓存图在盘（同条目免重下载的判据）
    var hasCachedAvatarImage: Bool {
        cachedAvatarImage != nil
    }

    /// 切换不同服务器时清空旧服务器的名字与头像缓存，避免把旧服身份带入新服
    func resetForServerSwitch() {
        nameCache = nil
        avatarCache = nil
        cachedAvatarImage = nil
        namePushPending = false
        avatarPushPending = false
        defaults.removeObject(forKey: Keys.nameCache)
        defaults.removeObject(forKey: Keys.avatarCache)
        defaults.removeObject(forKey: Keys.namePushPending)
        defaults.removeObject(forKey: Keys.avatarPushPending)
        try? FileManager.default.removeItem(at: imageURL)
        refreshAvatarImage()
        revision += 1
    }

    private func refreshAvatarImage() {
        avatarUIImage = Self.resolveAvatar(
            cache: avatarCache, cachedImage: cachedAvatarImage
        )
    }

    // MARK: - 头像解析

    /// 解析顺序：缓存预置→目录图；缓存图片→缓存图
    /// （缺失回落缺省预置）；无缓存→缺省预置。不空
    /// 白、不猜别的来源——服务端单真值、缓存是唯一
    /// 本地副本
    private static func resolveAvatar(
        cache: IdentityAvatarCache?, cachedImage: UIImage?
    ) -> UIImage {
        if case .image = cache?.selection, let cachedImage { return cachedImage }
        return UIImage(named: AgentAvatarPreset.tiantian.assetName) ?? UIImage()
    }

    // MARK: - 迁移（§253 一次性）

    private struct MigrationResult {
        var nameCache: IdentityNameCache?
        var avatarCache: IdentityAvatarCache?
        var image: UIImage?
        var namePushPending: Bool
        var avatarPushPending: Bool
    }

    private static func hasLegacyLedger(
        _ defaults: UserDefaults
    ) -> Bool {
        defaults.object(forKey: Keys.legacyNameOverride) != nil
            || defaults.object(forKey: Keys.legacyAvatarPresetID) != nil
            || defaults.object(forKey: Keys.legacyAIItemID) != nil
            || defaults.bool(forKey: Keys.legacyUsesCustomAvatar)
            || defaults.object(forKey: Keys.legacyLastKnownSoulName) != nil
    }

    /// 旧账最后一判→播种新缓存→旧账键与旧图文件全
    /// 清。裁决语义在 Core IdentityLegacyMigration，
    /// 这里只做键/文件的搬运。
    private static func migrateLegacy(
        _ defaults: UserDefaults
    ) -> MigrationResult {
        let now = Date()
        var result = MigrationResult(
            nameCache: nil, avatarCache: nil, image: nil,
            namePushPending: false, avatarPushPending: false
        )

        // —— 名字 ——
        let override = defaults.string(forKey: Keys.legacyNameOverride)
        let provenance: LegacyNameOverrideProvenance?
        if let data = defaults.data(
            forKey: Keys.legacyNameOverrideProvenance
        ) {
            provenance = try? JSONDecoder().decode(
                LegacyNameOverrideProvenance.self, from: data
            )
        } else {
            provenance = nil
        }
        let soulName = defaults.string(
            forKey: Keys.legacyLastKnownSoulName
        )
        let soulAt: Date? = defaults.object(
            forKey: Keys.legacyLastKnownSoulUpdatedAt
        ) != nil
            ? Date(timeIntervalSince1970: defaults.double(
                forKey: Keys.legacyLastKnownSoulUpdatedAt))
            : nil
        let nameOutcome = IdentityLegacyMigration.effectiveName(
            override: override, provenance: provenance,
            soulName: soulName, soulUpdatedAt: soulAt
        )
        if let name = nameOutcome.name {
            result.nameCache = IdentityNameCache(
                name: name, serverUpdatedAt: soulAt, cachedAt: now
            )
            result.namePushPending = nameOutcome.needsPush
        }

        // —— 头像 ——
        let usesCustom = defaults.bool(
            forKey: Keys.legacyUsesCustomAvatar
        )
        let presetID = defaults.string(
            forKey: Keys.legacyAvatarPresetID
        ) ?? AgentAvatarPreset.defaultID
        let userSelection: AgentAvatarSelection = usesCustom
            ? .custom : .preset(id: presetID)
        let selectedAt: Date? = defaults.object(
            forKey: Keys.legacyAvatarSelectedAt
        ) != nil
            ? Date(timeIntervalSince1970: defaults.double(
                forKey: Keys.legacyAvatarSelectedAt))
            : nil
        let userEverSelected = selectedAt != nil
            || defaults.object(forKey: Keys.legacyAvatarPresetID) != nil
            || usesCustom
        let aiItemID = defaults.string(forKey: Keys.legacyAIItemID)
        let aiPresetID = defaults.string(forKey: Keys.legacyAIPresetID)
        let aiAt: Date? = defaults.object(
            forKey: Keys.legacyAIUpdatedAt
        ) != nil
            ? Date(timeIntervalSince1970: defaults.double(
                forKey: Keys.legacyAIUpdatedAt))
            : nil
        let avatarOutcome = IdentityLegacyMigration.effectiveAvatar(
            aiPresetID: aiPresetID, aiItemID: aiItemID,
            aiUpdatedAt: aiAt, user: userSelection,
            userSelectedAt: selectedAt,
            userEverSelected: userEverSelected
        )
        if let selection = avatarOutcome.selection {
            // 胜出方的图源文件：AI 胜→avatar-ai.jpg；
            // 用户胜→avatar.jpg。图片形态才搬图
            let winnerIsAI = !avatarOutcome.userWon
            let sourceURL = winnerIsAI
                ? legacyAIFileURL : legacyUserFileURL
            var image: UIImage?
            if selection == .custom,
               let data = try? Data(contentsOf: sourceURL),
               let loaded = UIImage(data: data) {
                try? FileManager.default.createDirectory(
                    at: cachedAvatarFileURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? data.write(to: cachedAvatarFileURL, options: .atomic)
                image = loaded
            }
            let cacheSelection: IdentityAvatarSelection
            switch selection {
            case .preset(let id):
                cacheSelection = .preset(id: id)
            case .custom:
                cacheSelection = .image(
                    itemID: avatarOutcome.aiItemID ?? ""
                )
            }
            result.avatarCache = IdentityAvatarCache(
                selection: cacheSelection,
                itemID: avatarOutcome.userWon
                    ? nil : avatarOutcome.aiItemID,
                serverUpdatedAt: avatarOutcome.userWon
                    ? nil : avatarOutcome.aiUpdatedAt,
                cachedAt: now
            )
            result.image = image
            result.avatarPushPending = avatarOutcome.userWon
        }

        // —— 落盘新账、清旧账 ——
        if let nameCache = result.nameCache,
           let data = try? JSONEncoder().encode(nameCache) {
            defaults.set(data, forKey: Keys.nameCache)
        }
        if let avatarCache = result.avatarCache,
           let data = try? JSONEncoder().encode(avatarCache) {
            defaults.set(data, forKey: Keys.avatarCache)
        }
        defaults.set(
            result.namePushPending, forKey: Keys.namePushPending
        )
        defaults.set(
            result.avatarPushPending, forKey: Keys.avatarPushPending
        )
        for key in [
            Keys.legacyNameOverride, Keys.legacyNameOverrideProvenance,
            Keys.legacyLastKnownSoulName,
            Keys.legacyLastKnownSoulUpdatedAt,
            Keys.legacyAvatarPresetID, Keys.legacyUsesCustomAvatar,
            Keys.legacyAIItemID, Keys.legacyAIPresetID,
            Keys.legacyAIUpdatedAt, Keys.legacyAvatarSelectedAt,
            Keys.legacyUserAvatarLocked,
        ] {
            defaults.removeObject(forKey: key)
        }
        try? FileManager.default.removeItem(at: legacyUserFileURL)
        try? FileManager.default.removeItem(at: legacyAIFileURL)
        return result
    }

    // MARK: - 图文件与制备

    nonisolated private static var profileDirURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        let dir = base.appendingPathComponent(
            "AgentProfile", isDirectory: true
        )
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        return dir
    }

    /// 缓存图文件（§253 单图）：头像仓当前图片在本机
    /// 的唯一副本
    nonisolated private static var cachedAvatarFileURL: URL {
        profileDirURL.appendingPathComponent("avatar-cache.jpg")
    }

    /// 旧图文件（迁移读后即删）
    nonisolated private static var legacyUserFileURL: URL {
        profileDirURL.appendingPathComponent("avatar.jpg")
    }

    nonisolated private static var legacyAIFileURL: URL {
        profileDirURL.appendingPathComponent("avatar-ai.jpg")
    }

    nonisolated private static func loadCachedAvatarFile(at url: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: url)
        else { return nil }
        return UIImage(data: data)
    }

    /// 相册图制备：按 UIImage 方向居中裁方（draw 居中
    /// 覆盖），边长超 512 再等比压到 512——头像最大
    /// 呈现是分享名片 132pt（§224 审计），512 足够
    /// @3x 富余。写穿上传与缓存落盘共用同一制备。
    static func preparedCustomAvatar(from data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let side = min(size.width, size.height)
        guard side > 512 else {
            return UIGraphicsImageRenderer(
                size: CGSize(width: side, height: side)
            ).image { _ in
                image.draw(in: CGRect(
                    x: (side - size.width) / 2,
                    y: (side - size.height) / 2,
                    width: size.width, height: size.height
                ))
            }
        }
        // 迟钝治理：原先先按原图边长物化整幅方形位图
        // （如 3024×3024）再压到 512，全程主线程同步、
        // 纯属浪费。现按同一居中裁方口径直接等比画进
        // 512 画布，产物同为 512×512 居中裁方图。
        let scale = 512 / side
        let scaled = CGSize(
            width: size.width * scale, height: size.height * scale
        )
        return UIGraphicsImageRenderer(
            size: CGSize(width: 512, height: 512)
        ).image { _ in
            image.draw(in: CGRect(
                x: (512 - scaled.width) / 2,
                y: (512 - scaled.height) / 2,
                width: scaled.width, height: scaled.height
            ))
        }
    }

    /// 写穿上传用的制备 JPEG（编辑器选图→AppState 写
    /// 穿链取字节）：制备失败回 nil、调用方如实报错
    static func preparedAvatarJPEG(from data: Data) -> Data? {
        preparedCustomAvatar(from: data)?
            .jpegData(compressionQuality: 0.85)
    }
}
