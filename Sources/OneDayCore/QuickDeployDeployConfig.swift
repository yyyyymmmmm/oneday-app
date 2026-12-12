import CryptoKit
import Foundation

// MARK: - 部署包写配置清单（config-templates/deploy-config.json）

/// 一键部署「写配置」清单：随包分发，声明哪些 Hermes 配置键由部署包托管。
/// 此前 App 一键部署只传文件、从不写 config，底座提示词 `agent.system_prompt`
/// 永远不生效（SYSTEM_PROMPT.md 只被当普通文件传上去，Hermes 不读它）；
/// 本清单就是写配置步骤的单一数据源，脚本安装路径的口径与此对齐。
///
/// - `agent.system_prompt`：底座提示词。正文不内嵌进清单，部署时从包内
///   standing-context 模板文件现取（清单只记来源标记），保证提示词正文单源。
/// - `agent.coding_context`：固定值 "off"，关掉 Hermes 本体的编程代理段。
/// - `platform_hints.api_server.replace`：平台提示覆盖全文
///   （与 config-recommended.yaml 第 4 节同源，改一处必须两处同步）。
public struct QuickDeployDeployConfig: Sendable, Equatable {
    public let version: Int
    /// `agent.system_prompt` 的来源模板相对路径（standing-context 内，如 "SYSTEM_PROMPT.md"）
    public let systemPromptTemplatePath: String
    /// `agent.coding_context` 的固定值
    public let codingContext: String
    /// `platform_hints.api_server.replace` 全文
    public let platformHintsAPIServerReplace: String

    public init(
        version: Int,
        systemPromptTemplatePath: String,
        codingContext: String,
        platformHintsAPIServerReplace: String
    ) {
        self.version = version
        self.systemPromptTemplatePath = systemPromptTemplatePath
        self.codingContext = codingContext
        self.platformHintsAPIServerReplace = platformHintsAPIServerReplace
    }
}

extension QuickDeployDeployConfig: Decodable {
    private struct AgentSection: Decodable {
        struct SystemPromptSource: Decodable {
            let fromTemplateFile: String

            enum CodingKeys: String, CodingKey {
                case fromTemplateFile = "from_template_file"
            }
        }

        let systemPrompt: SystemPromptSource
        let codingContext: String

        enum CodingKeys: String, CodingKey {
            case systemPrompt = "system_prompt"
            case codingContext = "coding_context"
        }
    }

    private struct PlatformHintsSection: Decodable {
        struct APIServer: Decodable {
            let replace: String
        }

        let apiServer: APIServer

        enum CodingKeys: String, CodingKey {
            case apiServer = "api_server"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case agent
        case platformHints = "platform_hints"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version == 1 || version == 2 else { throw QuickDeployKitError.invalidKitStructure }
        let agent = try container.decode(AgentSection.self, forKey: .agent)
        systemPromptTemplatePath = agent.systemPrompt.fromTemplateFile
        codingContext = agent.codingContext
        platformHintsAPIServerReplace = version == 2 ? "" : try container
            .decode(PlatformHintsSection.self, forKey: .platformHints)
            .apiServer.replace
    }
}

// MARK: - 托管配置项（清单解析后的可执行形态）

/// 一条待托管的配置写入：键路径（点分）＋人话名＋新值（均为字符串口径）。
public struct QuickDeployConfigItem: Sendable, Equatable, Identifiable {
    public let keyPath: String
    public let label: String
    public let newValue: String

    public var id: String { keyPath }

    public init(keyPath: String, label: String, newValue: String) {
        self.keyPath = keyPath
        self.label = label
        self.newValue = newValue
    }
}

public extension QuickDeployDeployConfig {
    /// 由清单＋包内模板解析出本次托管的配置项（顺序固定：底座 → 编程段 → 平台提示）。
    /// `dashboard.public_url` 不在清单内：它是部署界面选填项，由 Store 单独追加。
    /// systemPromptContent 为 nil（包内缺模板文件）时跳过底座项，不拿空值冒充。
    func resolvedItems(systemPromptContent: String?) -> [QuickDeployConfigItem] {
        var items: [QuickDeployConfigItem] = []
        if let systemPromptContent, !systemPromptContent.isEmpty {
            items.append(QuickDeployConfigItem(
                keyPath: "agent.system_prompt",
                label: "底座提示词",
                newValue: systemPromptContent
            ))
        }
        items.append(QuickDeployConfigItem(
            keyPath: "agent.coding_context",
            label: "编程代理段（关闭）",
            newValue: codingContext
        ))
        if !platformHintsAPIServerReplace.isEmpty {
            items.append(QuickDeployConfigItem(
                keyPath: "platform_hints.api_server.replace",
                label: "平台提示覆盖",
                newValue: platformHintsAPIServerReplace
            ))
        }
        return items
    }
}

// MARK: - /api/config 点分键路径读写（纯函数）

public enum QuickDeployConfigAccess {
    /// 按点分键路径读嵌套对象中的值；任一层缺失或不是对象返回 nil。
    public static func value(in config: [String: JSONValue], keyPath: String) -> JSONValue? {
        let parts = keyPath.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return nil }
        var current: JSONValue? = .object(config)
        for part in parts {
            guard case .object(let dict)? = current, let next = dict[part] else {
                return nil
            }
            current = next
        }
        return current
    }

    /// 按点分键路径写入嵌套对象：中间层缺失自动建空对象，
    /// 已有兄弟键原样保留（写回 PUT /api/config 时不许丢未知字段）。
    public static func setValue(
        _ newValue: JSONValue,
        in config: inout [String: JSONValue],
        keyPath: String
    ) {
        let parts = keyPath.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return }
        setValue(newValue, in: &config, parts: parts[...])
    }

    /// 部署界面「公网域名」选填值的规范化：去空白、缺协议补 https://、
    /// 去尾随斜杠；空输入返回 nil（＝不写 dashboard.public_url）。
    public static func normalizedPublicURL(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("://") {
            value = "https://" + value
        }
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    private static func setValue(
        _ newValue: JSONValue,
        in dict: inout [String: JSONValue],
        parts: ArraySlice<String>
    ) {
        guard let head = parts.first else { return }
        if parts.count == 1 {
            dict[head] = newValue
            return
        }
        var child = dict[head]?.objectValue ?? [:]
        setValue(newValue, in: &child, parts: parts.dropFirst())
        dict[head] = .object(child)
    }
}

// MARK: - 托管指纹标记（.oneday-kit-managed.json）

/// 部署指纹标记：记录部署包亲手写入的每个配置键与每个模板文件的 SHA-256，
/// 下次部署靠它区分「包的旧版（用户没改）」与「用户改过」——dpkg conffile 同款逻辑。
/// 标记文件放在部署工作区根目录，随部署回读/回写，不进配置包本体。
public struct QuickDeployManagedMarker: Codable, Sendable, Equatable {
    public struct Entry: Codable, Sendable, Equatable {
        /// 部署包上次写入值的哈希；现值与它一致＝包的旧版原样，可静默升级
        public var writtenHash: String?
        /// 用户在弹窗里选「保留我的」时，其现值的哈希
        public var keptHash: String?
        /// 当时包内新值的哈希；与 keptHash 成对，用于判断「同一版本别再问」
        public var keptAgainstHash: String?

        public init(
            writtenHash: String? = nil,
            keptHash: String? = nil,
            keptAgainstHash: String? = nil
        ) {
            self.writtenHash = writtenHash
            self.keptHash = keptHash
            self.keptAgainstHash = keptAgainstHash
        }
    }

    public var kitVersion: String
    public var config: [String: Entry]
    public var files: [String: Entry]

    public init(
        kitVersion: String = "",
        config: [String: Entry] = [:],
        files: [String: Entry] = [:]
    ) {
        self.kitVersion = kitVersion
        self.config = config
        self.files = files
    }

    public static let fileName = ".oneday-kit-managed.json"

    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(self)
    }

    public static func decoded(from data: Data) -> QuickDeployManagedMarker? {
        try? JSONDecoder().decode(QuickDeployManagedMarker.self, from: data)
    }
}

// MARK: - 增量部署

public extension QuickDeployManagedMarker.Entry {
    /// 只判断此版本是否已处理。用户保留的内容仅对当时的目标版本生效。
    func includes(_ targetHash: String) -> Bool {
        guard !targetHash.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if writtenHash == targetHash { return true }
        guard keptAgainstHash == targetHash, let keptHash else { return false }
        return !keptHash.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public extension QuickDeployConfigAccess {
    /// 从空对象组装本次选择的配置项，其余字段由 Hermes 在服务端合并时保留。
    static func patch(_ items: [QuickDeployConfigItem]) -> [String: JSONValue] {
        items.reduce(into: [:]) { changes, item in
            setValue(.string(item.newValue), in: &changes, keyPath: item.keyPath)
        }
    }
}

public extension QuickDeploySkillBundle {
    /// 同名技能可分别安装在常驻目录与技能库，按实际目标路径逐文件比对。
    func filesToUpdate(root: String, marker: QuickDeployManagedMarker) -> [FileItem] {
        let prefix = root.isEmpty || root.hasSuffix("/") ? root : root + "/"
        let directory = prefix + folderName + "/"
        return files.filter { file in
            guard let entry = marker.files[directory + file.relativePath] else { return true }
            return !entry.includes(QuickDeployTierPlanner.sha256Hex(data: file.data))
        }
    }
}

// MARK: - 三档覆盖决策（纯函数）

/// 单个托管对象（配置键或模板文件）在本次部署的处置档位。
public enum QuickDeployTierDecision: String, Sendable, Equatable {
    /// 现值不存在 → 直接补写
    case fillMissing
    /// 现值已是包内新值（或用户上次保留的版本且包未再变）→ 跳过，不打扰
    case alreadyCurrent
    /// 现值与指纹一致（包的旧版、用户没改）但与新值不同 → 静默升级为新版
    case silentUpgrade
    /// 现值存在且无法证明是包的旧版（用户改过，或无指纹可对）→ 不写，进待确认弹窗
    case needsUserDecision
}

public enum QuickDeployTierPlanner {
    public static func sha256Hex(data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(string: String) -> String {
        sha256Hex(data: Data(string.utf8))
    }

    /// 三档决策唯一入口：
    /// - currentHash 为 nil（现值不存在）→ fillMissing
    /// - 现值哈希 == 新值哈希 → alreadyCurrent
    /// - 现值哈希 == 上次「保留我的」哈希且当时包内新值未变 → alreadyCurrent（同版本别再问）
    /// - 现值哈希 == 指纹里我们写入过的哈希 → silentUpgrade
    /// - 其余一律 needsUserDecision（宁可问，不许覆盖用户改过的内容）
    public static func decide(
        currentHash: String?,
        entry: QuickDeployManagedMarker.Entry?,
        newHash: String
    ) -> QuickDeployTierDecision {
        guard let currentHash else { return .fillMissing }
        if currentHash == newHash { return .alreadyCurrent }
        if let entry,
           let keptHash = entry.keptHash,
           currentHash == keptHash,
           entry.keptAgainstHash == newHash {
            return .alreadyCurrent
        }
        if let entry,
           let writtenHash = entry.writtenHash,
           currentHash == writtenHash {
            return .silentUpgrade
        }
        return .needsUserDecision
    }
}

// MARK: - 待确认项（部署后弹窗逐项问）

/// 一条「用户改过、部署没敢动」的待确认项：弹窗逐项给
/// 「换成新版 / 保留我的」，差异查看展示新旧各前若干行。
public struct QuickDeployPendingChange: Sendable, Equatable, Identifiable {
    public enum Target: Sendable, Equatable {
        case configKey(keyPath: String)
        case templateFile(relativePath: String)
    }

    public let target: Target
    public let label: String
    public let currentPreview: String
    public let newPreview: String
    /// 包内新值的完整哈希（落「保留我的」指纹时要记 keptAgainstHash）
    public let newHash: String

    public var id: String {
        switch target {
        case .configKey(let keyPath): return "config:\(keyPath)"
        case .templateFile(let path): return "file:\(path)"
        }
    }

    public init(
        target: Target,
        label: String,
        currentPreview: String,
        newPreview: String,
        newHash: String
    ) {
        self.target = target
        self.label = label
        self.currentPreview = currentPreview
        self.newPreview = newPreview
        self.newHash = newHash
    }

    /// 差异预览：取前 maxLines 行，超出以 … 收尾
    public static func preview(of text: String, maxLines: Int = 6) -> String {
        let lines = text.components(separatedBy: .newlines)
        guard lines.count > maxLines else { return text }
        return lines.prefix(maxLines).joined(separator: "\n") + "\n…"
    }
}
