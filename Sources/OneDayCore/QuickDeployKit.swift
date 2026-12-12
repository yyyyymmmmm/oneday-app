import CryptoKit
import Compression
import Foundation

// MARK: - 零依赖纯 Swift ZIP 解析器（基于 Apple Compression 框架）

public enum MinimalZipError: Error, LocalizedError, Sendable {
    case invalidArchive
    case unsupportedCompression(UInt16)
    case decompressionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive:
            return "压缩包格式无效或已损坏，请确认选择的是标准 ZIP 文件。"
        case .unsupportedCompression(let method):
            return "不支持的 ZIP 压缩方式（method \(method)）。"
        case .decompressionFailed(let path):
            return "解压文件失败：\(path)"
        }
    }
}

public struct MinimalZipEntry: Sendable, Equatable {
    public let path: String
    public let data: Data

    public init(path: String, data: Data) {
        self.path = path
        self.data = data
    }
}

public enum MinimalZipReader {
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let centralDirSignature: UInt32 = 0x02014b50
    private static let localHeaderSignature: UInt32 = 0x04034b50

    public static func extractFiles(from archiveData: Data) throws -> [MinimalZipEntry] {
        guard archiveData.count <= QuickDeployKitPackage.sizeLimit else { throw MinimalZipError.invalidArchive }
        let bytes = [UInt8](archiveData)
        guard bytes.count >= 22 else { throw MinimalZipError.invalidArchive }

        // 1. 从末尾反向查找 End of Central Directory (EOCD)
        let minOffset = max(0, bytes.count - 65_557)
        var eocdOffset: Int?
        var cursor = bytes.count - 22
        while cursor >= minOffset {
            if readUInt32LE(bytes, at: cursor) == eocdSignature {
                eocdOffset = cursor
                break
            }
            cursor -= 1
        }
        guard let eocd = eocdOffset else { throw MinimalZipError.invalidArchive }

        let totalEntries = Int(readUInt16LE(bytes, at: eocd + 10))
        let centralDirOffset = Int(readUInt32LE(bytes, at: eocd + 16))
        guard centralDirOffset >= 0, centralDirOffset < bytes.count else {
            throw MinimalZipError.invalidArchive
        }

        // 2. 遍历 Central Directory，提取每个非目录条目
        var entries: [MinimalZipEntry] = []
        guard totalEntries <= 4096 else { throw MinimalZipError.invalidArchive }
        var seen = Set<String>()
        var expanded = 0
        entries.reserveCapacity(totalEntries)
        var cdPos = centralDirOffset

        for _ in 0..<totalEntries {
            guard cdPos + 46 <= bytes.count,
                  readUInt32LE(bytes, at: cdPos) == centralDirSignature else {
                throw MinimalZipError.invalidArchive
            }
            let compressionMethod = readUInt16LE(bytes, at: cdPos + 10)
            let compressedSize = Int(readUInt32LE(bytes, at: cdPos + 20))
            let uncompressedSize = Int(readUInt32LE(bytes, at: cdPos + 24))
            let nameLen = Int(readUInt16LE(bytes, at: cdPos + 28))
            let extraLen = Int(readUInt16LE(bytes, at: cdPos + 30))
            let commentLen = Int(readUInt16LE(bytes, at: cdPos + 32))
            let localHeaderOffset = Int(readUInt32LE(bytes, at: cdPos + 42))

            let nameStart = cdPos + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= bytes.count else { throw MinimalZipError.invalidArchive }
            guard let rawPath = String(bytes: bytes[nameStart..<nameEnd], encoding: .utf8),
                  !rawPath.isEmpty, !rawPath.hasPrefix("/"), !rawPath.contains("\\"),
                  !rawPath.contains(":"), rawPath.rangeOfCharacter(from: .controlCharacters) == nil,
                  readUInt16LE(bytes, at: cdPos + 8) & 1 == 0,
                  readUInt16LE(bytes, at: cdPos + 40) & 0xf000 != 0xa000 else {
                throw MinimalZipError.invalidArchive
            }
            cdPos = nameEnd + extraLen + commentLen
            let directory = rawPath.hasSuffix("/")
            let normalized = directory ? String(rawPath.dropLast()) : rawPath
            guard normalized.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }),
                  seen.insert(normalized.lowercased()).inserted else { throw MinimalZipError.invalidArchive }
            expanded += uncompressedSize
            guard expanded <= 32 * 1024 * 1024, uncompressedSize <= 8 * 1024 * 1024,
                  compressionMethod != 0 || compressedSize == uncompressedSize else {
                throw MinimalZipError.invalidArchive
            }

            // 3. 定位 Local File Header 读取压缩数据
            guard localHeaderOffset + 30 <= bytes.count,
                  readUInt32LE(bytes, at: localHeaderOffset) == localHeaderSignature else {
                throw MinimalZipError.invalidArchive
            }
            let localNameLen = Int(readUInt16LE(bytes, at: localHeaderOffset + 26))
            let localExtraLen = Int(readUInt16LE(bytes, at: localHeaderOffset + 28))
            let dataStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let dataEnd = dataStart + compressedSize
            guard dataEnd <= centralDirOffset, localNameLen == nameLen,
                  bytes[(localHeaderOffset + 30)..<(localHeaderOffset + 30 + localNameLen)]
                    .elementsEqual(bytes[nameStart..<nameEnd]) else {
                throw MinimalZipError.invalidArchive
            }

            if directory || normalized.hasPrefix("__MACOSX/") ||
                normalized.hasSuffix("/.DS_Store") || normalized == ".DS_Store" { continue }
            let fileData: Data
            switch compressionMethod {
            case 0: // STORE
                fileData = Data(bytes[dataStart..<dataEnd])
            case 8: // DEFLATE (raw RFC 1951 -> COMPRESSION_ZLIB)
                if uncompressedSize == 0 {
                    fileData = Data()
                } else {
                    fileData = try inflateRaw(
                        bytes: bytes,
                        start: dataStart,
                        length: compressedSize,
                        expectedSize: uncompressedSize,
                        path: normalized
                    )
                }
            default:
                throw MinimalZipError.unsupportedCompression(compressionMethod)
            }

            entries.append(MinimalZipEntry(path: normalized, data: fileData))
        }

        return entries
    }

    private static func inflateRaw(
        bytes: [UInt8], start: Int, length: Int, expectedSize: Int, path: String
    ) throws -> Data {
        let capacity = max(expectedSize + 64, 1024)
        var dst = [UInt8](repeating: 0, count: capacity)
        let decodedCount: Int = bytes.withUnsafeBufferPointer { srcBuf in
            guard let base = srcBuf.baseAddress else { return 0 }
            return dst.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return 0 }
                return compression_decode_buffer(
                    dstBase,
                    capacity,
                    base.advanced(by: start),
                    length,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == expectedSize else {
            throw MinimalZipError.decompressionFailed(path)
        }
        return Data(dst.prefix(decodedCount))
    }

    private static func readUInt16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}

// MARK: - Hermes 中文配置包解析模型

public enum QuickDeployKitError: Error, LocalizedError, Sendable {
    case invalidKitStructure

    public var errorDescription: String? {
        switch self {
        case .invalidKitStructure:
            return "未在该压缩包中检测到 skills/ 或 standing-context/ 目录，请确认选择了正确的 Hermes 配置包。"
        }
    }
}

public enum QuickDeployInstallMode: String, CaseIterable, Identifiable, Sendable {
    case core
    case full

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .core: return "精简档（推荐）"
        case .full: return "全量档"
        }
    }
}

public struct QuickDeploySkillBundle: Sendable, Identifiable, Equatable {
    public struct FileItem: Sendable, Equatable {
        /// 相对技能目录的路径，例如 `SKILL.md` 或 `references/schemas.md`
        public let relativePath: String
        public let data: Data
    }

    public var id: String { folderName }
    public let folderName: String
    public let displayName: String
    public let isCore: Bool
    public let files: [FileItem]
}

public struct QuickDeployTemplateFile: Sendable, Identifiable, Equatable {
    public var id: String { relativePath }
    /// 相对工作区根目录路径，例如 `SOUL.md`、`goals/INDEX.md`、`PROACTIVE_PREFERENCES.md`
    public let relativePath: String
    public let data: Data
}

public struct QuickDeployCronPreset: Decodable, Sendable, Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let schedule: String
    public let timezone: String?
    public let silent: Bool?
    public let prompt: String
}

private struct CronPresetsEnvelope: Decodable {
    let presets: [QuickDeployCronPreset]
}

public struct QuickDeployKitPackage: Sendable {
    public static let sizeLimit = 16 * 1024 * 1024
    public let pluginVersion: String?
    /// Only populated after the release manifest, archive and contents agree.
    public let pluginRevision: String?
    public let containsInstaller: Bool
    public var sha256: String { HodieKitManifest.digest(archiveData) }

    private static let coreManifestPath = "config-templates/core-skills.txt"

    public let sourceName: String
    public let versionLabel: String
    public let archiveData: Data
    public let skills: [QuickDeploySkillBundle]
    public let templateFiles: [QuickDeployTemplateFile]
    public let cronPresets: [QuickDeployCronPreset]
    /// 写配置清单（config-templates/deploy-config.json）；旧包没有此文件时为 nil，
    /// 部署的写配置步骤据此跳过（公网地址选填项仍可单独写）。
    public let deployConfig: QuickDeployDeployConfig?

    public var coreSkills: [QuickDeploySkillBundle] {
        skills.filter(\.isCore)
    }

    public var librarySkills: [QuickDeploySkillBundle] {
        skills.filter { !$0.isCore }
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(archiveData.count), countStyle: .file)
    }

    public static func parse(archiveData: Data, sourceName: String) throws -> QuickDeployKitPackage {
        try parse(archiveData: archiveData, sourceName: sourceName, verifiedPluginRevision: nil)
    }

    fileprivate static func parse(
        archiveData: Data, sourceName: String, verifiedPluginRevision: String?
    ) throws -> QuickDeployKitPackage {
        let rawEntries = try MinimalZipReader.extractFiles(from: archiveData)

        // 兼容压缩包外层包了一层顶层文件夹（如 hermes-kit-cn-v3.9/skills/...）
        let strippedEntries = stripCommonTopFolderIfNeeded(rawEntries)

        var skillFilesByFolder: [String: [QuickDeploySkillBundle.FileItem]] = [:]
        var templates: [QuickDeployTemplateFile] = []
        var cronPresets: [QuickDeployCronPreset] = []
        var deployConfig: QuickDeployDeployConfig?
        var versionLabel = ""
        var declaredCore: Set<String>?

        for entry in strippedEntries {
            if entry.path == coreManifestPath {
                guard declaredCore == nil, let text = String(data: entry.data, encoding: .utf8) else {
                    throw QuickDeployKitError.invalidKitStructure
                }
                let names = text.split(whereSeparator: \.isNewline).map(String.init)
                guard !names.isEmpty, names.count == Set(names).count else {
                    throw QuickDeployKitError.invalidKitStructure
                }
                declaredCore = Set(names)
                continue
            }
            if entry.path == "README.md",
               let text = String(data: entry.data, encoding: .utf8),
               let detected = extractVersion(from: text) {
                versionLabel = detected
                continue
            }

            if entry.path.hasPrefix("skills/") {
                let rest = String(entry.path.dropFirst("skills/".count))
                let parts = rest.split(separator: "/", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let folder = String(parts[0])
                let rel = String(parts[1])
                skillFilesByFolder[folder, default: []].append(
                    QuickDeploySkillBundle.FileItem(relativePath: rel, data: entry.data)
                )
                continue
            }

            if entry.path.hasPrefix("standing-context/") {
                let rel = String(entry.path.dropFirst("standing-context/".count))
                guard !rel.isEmpty else { continue }
                templates.append(QuickDeployTemplateFile(relativePath: rel, data: entry.data))
                continue
            }

            if entry.path == "config-templates/PROACTIVE_PREFERENCES.md" {
                templates.append(QuickDeployTemplateFile(relativePath: "PROACTIVE_PREFERENCES.md", data: entry.data))
                continue
            }

            if entry.path == "config-templates/profiles-presets.json" {
                templates.append(QuickDeployTemplateFile(relativePath: "profiles-presets.json", data: entry.data))
                continue
            }

            if entry.path == "config-templates/cron-presets.json" {
                let envelope = try JSONDecoder().decode(CronPresetsEnvelope.self, from: entry.data)
                guard Set(envelope.presets.map(\.name)).count == envelope.presets.count else {
                    throw QuickDeployKitError.invalidKitStructure
                }
                cronPresets = envelope.presets
                continue
            }

            if entry.path == "config-templates/deploy-config.json" {
                deployConfig = try JSONDecoder().decode(
                    QuickDeployDeployConfig.self,
                    from: entry.data
                )
                continue
            }
        }

        guard !skillFilesByFolder.isEmpty || !templates.isEmpty else {
            throw QuickDeployKitError.invalidKitStructure
        }

        if let declaredCore {
            guard declaredCore.allSatisfy({ folder in
                skillFilesByFolder[folder]?.contains(where: { $0.relativePath == "SKILL.md" }) == true
            }) else { throw QuickDeployKitError.invalidKitStructure }
        }
        // 未声明档位的自选包只自动启用已知基础项，其余保留在技能库。
        let coreSkillFolders = declaredCore ?? ["claude-wide-research", "claude-delivery-qa", "claude-chat-cards"]
        let skills: [QuickDeploySkillBundle] = skillFilesByFolder.keys.sorted().map { folder in
            let files = (skillFilesByFolder[folder] ?? []).sorted { $0.relativePath < $1.relativePath }
            let displayName = extractSkillDisplayName(from: files) ?? folder
            return QuickDeploySkillBundle(
                folderName: folder,
                displayName: displayName,
                isCore: coreSkillFolders.contains(folder),
                files: files
            )
        }

        let paths = Set(rawEntries.map(\.path))
        let installer = paths.contains("install-to-hermes.sh")
        let plugin = rawEntries.first { $0.path == "plugin/oneday/plugin.yaml" }
        var pluginVersion: String?
        if installer, paths.contains("plugin/oneday/__init__.py"),
           paths.contains("plugin/oneday/dashboard/plugin_api.py"),
           let plugin, let manifest = String(data: plugin.data, encoding: .utf8),
           manifest.contains("name: oneday"),
           let line = manifest.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("version:") }),
           let range = line.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) {
            let bundledVersion = String(line[range])
            guard versionLabel == "v" + bundledVersion else { throw QuickDeployKitError.invalidKitStructure }
            pluginVersion = bundledVersion
        }
        return QuickDeployKitPackage(
            pluginVersion: pluginVersion,
            pluginRevision: verifiedPluginRevision,
            containsInstaller: installer,
            sourceName: sourceName,
            versionLabel: versionLabel,
            archiveData: archiveData,
            skills: skills,
            templateFiles: templates.sorted { $0.relativePath < $1.relativePath },
            cronPresets: cronPresets,
            deployConfig: deployConfig
        )
    }

    private static func stripCommonTopFolderIfNeeded(_ entries: [MinimalZipEntry]) -> [MinimalZipEntry] {
        let hasDirectMarkers = entries.contains {
            $0.path.hasPrefix("skills/") || $0.path.hasPrefix("standing-context/")
        }
        if hasDirectMarkers { return entries }
        guard let firstSlash = entries.first?.path.firstIndex(of: "/") else { return entries }
        let prefix = String(entries.first!.path[...firstSlash])
        let allShare = entries.allSatisfy { $0.path.hasPrefix(prefix) }
        guard allShare else { return entries }
        return entries.map {
            MinimalZipEntry(path: String($0.path.dropFirst(prefix.count)), data: $0.data)
        }
    }

    private static func extractVersion(from readme: String) -> String? {
        guard let range = readme.range(of: #"v\d+\.\d+(\.\d+)?"#, options: .regularExpression) else {
            return nil
        }
        return String(readme[range])
    }

    private static func extractSkillDisplayName(from files: [QuickDeploySkillBundle.FileItem]) -> String? {
        guard let skillMD = files.first(where: { $0.relativePath == "SKILL.md" }),
              let text = String(data: skillMD.data, encoding: .utf8) else {
            return nil
        }
        for line in text.components(separatedBy: .newlines).prefix(12) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("name:") {
                let raw = String(trimmed.dropFirst(5))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                if !raw.isEmpty { return raw }
            }
        }
        return nil
    }
}


/// The release directory can move without changing the manifest or its archive.
public struct HodieKitManifest: Decodable, Sendable {
    public struct Plugin: Decodable, Sendable {
        public let id, version: String
        public let revision: String?
    }
    public let schema, size, skills, coreSkills, scheduledTasks: Int
    public let product, version, file, sha256: String
    public let plugin: Plugin

    public enum Problem: LocalizedError {
        case invalidSource, invalidManifest, mismatch, download
        public var errorDescription: String? {
            switch self {
            case .invalidSource: return "请填写可信的 HTTPS 清单地址，不要包含账号、密码或令牌。"
            case .invalidManifest: return "清单内容或版本不受支持。请检查发布文件。"
            case .mismatch: return "部署包与清单不一致，已停止加载。"
            case .download: return "下载失败。请检查网络、文件大小、地址和访问权限。"
            }
        }
    }
    public static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func source(_ string: String) throws -> URL {
        guard let url = URL(string: string), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, url.pathExtension.lowercased() == "json" else {
            throw Problem.invalidSource
        }
        return url
    }

    public func archiveURL(relativeTo url: URL) throws -> URL {
        _ = try Self.source(url.absoluteString)
        try validate()
        return url.deletingLastPathComponent().appendingPathComponent(file)
    }

    private func validate() throws {
        guard plugin.version == version, plugin.revision != nil else { throw Problem.invalidManifest }
        if let revision = plugin.revision {
            guard revision.utf8.count == 40, revision.contains(where: { $0 != "0" }),
                  revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw Problem.invalidManifest }
        }
        guard schema == 1, product == "Hodie", plugin.id == "oneday",
              (1...QuickDeployKitPackage.sizeLimit).contains(size),
              version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
              file == "hodie-kit-cn-v\(version).zip",
              sha256.count == 64, sha256.allSatisfy(\.isHexDigit) else { throw Problem.invalidManifest }
    }

    public func verifiedPackage(_ data: Data) throws -> QuickDeployKitPackage {
        try validate()
        guard data.count == size, Self.digest(data) == sha256 else { throw Problem.mismatch }
        let kit = try QuickDeployKitPackage.parse(
            archiveData: data, sourceName: file, verifiedPluginRevision: plugin.revision
        )
        guard kit.versionLabel == "v" + version, kit.pluginVersion == plugin.version,
              kit.skills.count == skills, kit.coreSkills.count == coreSkills,
              kit.cronPresets.count == scheduledTasks else { throw Problem.mismatch }
        return kit
    }
}
