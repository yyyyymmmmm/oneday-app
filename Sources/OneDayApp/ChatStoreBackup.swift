import Foundation

/// 本地库迁移前备份（根治版包 3，DESIGN §332）：
/// 容器带迁移链打开落盘库之前，把库文件整组（主
/// 文件＋-wal/-shm 边车）复制为带版本与时间戳的
/// 备份——迁移/打开失败时的回滚点（工程通则兜
/// 底，规格 §3.3）。保留最近 2 组，旧组整组清理。
/// 命名：<库文件名>.backup-<版本>-<yyyyMMddHHmmss>
/// （边车同名加 -wal/-shm 后缀，备份组可按原库
/// 方式直接打开）
///
/// 2026-12-12 性能批（冷启动）：旧口径每次打开落
/// 盘库都无条件整组复制——冷启动与账号切换重开
/// 都在主路径上同步拷一遍全库，库越大越慢，且同
/// 版本重开的复制不产生任何新回滚价值（迁移只发
/// 生在版本变化那一次）。现行口径：成功打开后在
/// 库旁落「已开标记」（版本＋库文件身份）；下次
/// 打开前标记与现行版本、当前库文件身份全对上
/// 才免复制。版本变化（将迁移）、标记缺失/损坏、
/// 库文件被换（恢复旧库/外部替换，身份对不上）
/// 一律照旧先备份——免复制只免已证明同版本打开
/// 过的同一文件。打开失败不写标记：下次启动仍先
/// 备份再重试迁移。存量用户首启无标记：复制一
/// 次、落标记，此后免复制。
enum ChatStoreBackup {
    static let retentionCount = 2

    /// 已开标记文件（库旁，与备份组命名不重叠、
    /// 不进轮转清理）
    static func openedMarkerURL(for storeURL: URL) -> URL {
        URL(fileURLWithPath: storeURL.path + ".opened-version")
    }

    /// 打开前是否需要备份：库不存在（首装）不需
    /// 要；标记证明同一库文件已按现行版本成功打
    /// 开过不需要；其余（将迁移/标记缺失损坏/库
    /// 文件身份变化）都需要
    static func needsBackup(
        at storeURL: URL, versionTag: String,
        fileManager: FileManager = .default
    ) -> Bool {
        guard fileManager.fileExists(atPath: storeURL.path)
        else { return false }
        guard let identity = storeIdentity(
            at: storeURL, fileManager: fileManager
        ),
            let marker = try? String(
                contentsOf: openedMarkerURL(for: storeURL),
                encoding: .utf8
            )
        else { return true }
        return marker != markerContents(
            versionTag: versionTag, identity: identity
        )
    }

    /// 成功打开后落已开标记（版本＋当前库文件身
    /// 份）。写失败不抛错——下次启动多复制一次而
    /// 已，标记不是打开的前置闸
    static func recordOpened(
        at storeURL: URL, versionTag: String,
        fileManager: FileManager = .default
    ) {
        guard let identity = storeIdentity(
            at: storeURL, fileManager: fileManager
        ) else { return }
        try? markerContents(
            versionTag: versionTag, identity: identity
        ).write(
            to: openedMarkerURL(for: storeURL),
            atomically: true, encoding: .utf8
        )
    }

    private static func markerContents(
        versionTag: String, identity: String
    ) -> String {
        "\(versionTag)\n\(identity)"
    }

    /// 库文件身份：设备号＋inode＋创建时间。正常
    /// 写入/检查点不换文件，身份稳定；整文件替换
    /// （恢复旧库）必换 inode 或创建时间。取不到
    /// 身份回 nil，调用方按需要备份处理（失效侧
    /// 安全）
    private static func storeIdentity(
        at storeURL: URL, fileManager: FileManager
    ) -> String? {
        guard let attributes = try? fileManager
            .attributesOfItem(atPath: storeURL.path),
            let device = attributes[.systemNumber] as? NSNumber,
            let inode = attributes[.systemFileNumber] as? NSNumber,
            let created = attributes[.creationDate] as? Date
        else { return nil }
        return "\(device.int64Value):\(inode.int64Value):"
            + "\(created.timeIntervalSince1970)"
    }

    /// 库文件不存在（首装）回 nil；存在则复制整组
    /// 并轮转保留，返回备份主文件 URL。复制失败抛
    /// 错——调用方留痕后继续打开原库：备份是兜底，
    /// 不是打开的前置闸，备份失败不许把 App 砖死
    @discardableResult
    static func backupStoreIfPresent(
        at storeURL: URL, versionTag: String,
        fileManager: FileManager = .default,
        now: Date = Date()
    ) throws -> URL? {
        guard fileManager.fileExists(atPath: storeURL.path)
        else { return nil }
        let directory = storeURL.deletingLastPathComponent()
        let storeName = storeURL.lastPathComponent
        let stamp = Self.stampFormatter.string(from: now)
        var baseName =
            "\(storeName).backup-\(versionTag)-\(stamp)"
        var mainBackup = directory
            .appendingPathComponent(baseName)
        var counter = 2
        while fileManager.fileExists(atPath: mainBackup.path) {
            baseName =
                "\(storeName).backup-\(versionTag)-\(stamp)-\(counter)"
            mainBackup = directory
                .appendingPathComponent(baseName)
            counter += 1
        }
        try fileManager.copyItem(at: storeURL, to: mainBackup)
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(
                fileURLWithPath: storeURL.path + suffix
            )
            if fileManager.fileExists(atPath: sidecar.path) {
                try fileManager.copyItem(
                    at: sidecar,
                    to: URL(
                        fileURLWithPath: mainBackup.path + suffix
                    )
                )
            }
        }
        pruneOldBackups(
            in: directory, storeName: storeName,
            fileManager: fileManager
        )
        return mainBackup
    }

    /// 保留最近 retentionCount 组：按备份主文件名
    /// 排序（时间戳定宽、字典序即时序），旧组主文
    /// 件与边车一并删
    private static func pruneOldBackups(
        in directory: URL, storeName: String,
        fileManager: FileManager
    ) {
        guard let names = try? fileManager
            .contentsOfDirectory(atPath: directory.path)
        else { return }
        let prefix = "\(storeName).backup-"
        let mains = names.filter {
            $0.hasPrefix(prefix)
                && !$0.hasSuffix("-wal")
                && !$0.hasSuffix("-shm")
        }.sorted()
        guard mains.count > retentionCount else { return }
        for name in mains.dropLast(retentionCount) {
            for suffix in ["", "-wal", "-shm"] {
                try? fileManager.removeItem(
                    atPath: directory
                        .appendingPathComponent(name + suffix)
                        .path
                )
            }
        }
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter
    }()
}
