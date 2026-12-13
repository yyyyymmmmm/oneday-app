import Combine
import Foundation
import OneDayCore

/// 插件名用于匹配 Hermes 注册表。安装和升级统一使用部署包。
enum OneDayPluginSpec {
    static let pluginName = "oneday"
    static let targetVersion = "4.3.2"

    static func isBundled(_ identifier: String?) -> Bool {
        guard let identifier else { return false }
        let source = (identifier.removingPercentEncoding ?? identifier)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let clean = source.split(separator: "?", maxSplits: 1).first.map(String.init) ?? source
        let components = clean.split(whereSeparator: { "/#:\\".contains($0) })
            .map { $0.split(separator: "@", maxSplits: 1).first.map(String.init) ?? "" }
        guard let last = components.last, last == pluginName || last == "\(pluginName).git" else {
            return false
        }
        return components.count == 1 || ["plugin", "plugins"].contains(components.dropLast().last ?? "")
    }
}

/// 首装不覆盖已有文件。固定版本的升级要求用户确认、官方清单以及相同来源的安装记录。
enum HodieReleaseInstall {
    enum Problem: LocalizedError, Equatable {
        case invalidRevision, consent, blocked, caution, permission, unsupported, alreadyInstalled
        case unknownSource, modifiedFiles
        case rejected, disabled, needsRestart, loadFailed, unconfirmed, versionMismatch, interrupted

        var errorDescription: String? {
            switch self {
            case .invalidRevision: return "部署清单缺少有效的插件提交版本，请重新下载。"
            case .consent: return "Hermes 要求确认插件权限，请前往 Dashboard 核对授权。"
            case .unknownSource: return "无法确认插件的安装来源和版本，已停止更新。请在 Hermes 中检查安装记录。"
            case .modifiedFiles: return "插件目录有自定义或无法核对的文件，已保留原版。请先备份并核对修改。"
            case .caution: return "Hermes 扫描发现需要确认的风险，已停止安装。请在 Dashboard 查看详情。"
            case .blocked: return "Hermes 的安全检查未通过，请在 Dashboard 查看详情。"
            case .permission: return "当前登录无权安装插件，请确认 Dashboard 登录和管理权限。"
            case .unsupported: return "当前 Hermes 未提供插件安装接口。"
            case .alreadyInstalled: return "服务器已存在同名插件，未覆盖。请刷新部署状态。"
            case .rejected: return "Hermes 未接受安装，请检查服务器能否访问插件仓库及指定版本。"
            case .disabled: return "插件尚未启用，请在服务器的插件管理中检查。"
            case .needsRestart: return "有天插件已安装，需重启 Hermes 服务后重新检查。"
            case .loadFailed: return "Hermes 未能加载有天插件，请核对依赖和服务日志。"
            case .unconfirmed: return "暂时无法确认有天插件的安装结果，请刷新部署状态。"
            case .versionMismatch: return "插件文件与运行中的版本不一致，或版本过低。请重启服务后复查。"
            case .interrupted: return "未收到完整的安装回执，请先刷新状态，避免重复安装。"
            }
        }
    }

    struct Upgrade: Equatable, Sendable {
        static let previousVersion = "4.3.0"
        static let previousRevision = "6bf634e24def148cef1141a3a07447acfd81c480"
        static let source = "https://github.com/yyyyymmmmm/oneday-app.git#plugin/oneday"
        private static let baselines: [String: [String: String]] = [
            "4.3.0": [previousRevision: "2d89ad492372fe86ebc57a889ce99d510cf0dde7494ddf853390ff381fdeecce"],
            "4.3.1": ["26a8dc67db13b63495eb4eef4cb62608ce15fefc": "6f0df41b1cc5203427bb14de61f6f039d3403b1b43c2d471aab3caa99279ac76", "7ccd7dadf707a0ac09eba4e547fcf76a55eb7114": "380ee6c0eefce9ec772c1f71ea792eefe71e1903997dfea1824337e45df0e006"]
        ]
        let home: String
        let revision: String
        let version: String
        let installedVersion: String
        let installedRevision: String

        private struct Metadata: Decodable {
            struct Entry: Decodable {
                let source, revision: String
                let pinned: Bool
            }
            let oneday: Entry
        }

        static func matches(_ data: Data, revision: String) -> Bool {
            guard let entry = try? JSONDecoder().decode(Metadata.self, from: data).oneday else { return false }
            return entry.pinned && entry.source == source && entry.revision == revision
        }

        // The pinned subdirectory has no .git. Hermes cannot distinguish local edits to
        // tracked files in this layout. Compare the 4.3.0 tree before replacing any code.
        static let previousFiles = [
            "README.md", "__init__.py", "core.py", "dashboard/manifest.json", "dashboard/plugin_api.py",
            "feed_ideas.py", "phase3.py", "plugin.yaml", "ssh_storage.py", "tests/test_core.py",
            "tests/test_installer.py", "tests/test_release.py", "tests/test_ssh_storage.py"
        ]

        static func unchanged(_ hashes: [String: String], version: String = previousVersion, revision: String = previousRevision) -> Bool {
            guard Set(hashes.keys) == Set(previousFiles) else { return false }
            let manifest = previousFiles.sorted().compactMap { hashes[$0] }.joined()
            return HodieKitManifest.digest(Data(manifest.utf8)) == baselines[version]?[revision]
        }

        func verifyFiles(client: HermesClient, config: ServerConfig) async throws {
            let root = home + "/plugins/oneday"
            var observed: Set<String> = []
            for directory in ["", "dashboard/", "tests/"] {
                let path = directory.isEmpty ? root : root + "/" + String(directory.dropLast())
                let listing = try await client.files(config: config, path: path)
                guard listing.path == path else { throw Problem.modifiedFiles }
                for item in listing.entries {
                    guard item.path == path + "/" + item.name else { throw Problem.modifiedFiles }
                    if item.isDirectory {
                        guard item.name == "__pycache__" ||
                              (directory.isEmpty && ["dashboard", "tests"].contains(item.name))
                        else { throw Problem.modifiedFiles }
                        continue
                    }
                    guard let size = item.size, (0...65536).contains(size) else { throw Problem.modifiedFiles }
                    observed.insert(directory + item.name)
                }
            }
            guard observed == Set(Self.previousFiles) else { throw Problem.modifiedFiles }

            // Read only the known release paths and retain only their hashes.
            let hashes = try await withThrowingTaskGroup(of: (String, String).self) { group in
                var values: [String: String] = [:]
                for (index, name) in Self.previousFiles.enumerated() {
                    group.addTask {
                        try Task.checkCancellation()
                        let bytes = try await client.fileData(
                            config: config, path: root + "/" + name, revalidate: true
                        )
                        return (name, HodieKitManifest.digest(bytes))
                    }
                    if index >= 3,
                       let (key, hash) = try await group.next() { values[key] = hash }
                }
                for try await (key, hash) in group { values[key] = hash }
                return values
            }
            guard Self.unchanged(hashes, version: installedVersion, revision: installedRevision) else { throw Problem.modifiedFiles }
        }

        init?(home: String, installed: String, metadata: Data, kit: QuickDeployKitPackage, official: Bool) {
            guard official, let candidates = Self.baselines[installed], let version = kit.pluginVersion,
                  version == OneDayPluginSpec.targetVersion, version != installed, kit.versionLabel == "v" + version,
                  let revision = kit.pluginRevision,
                  let prior = candidates.keys.first(where: { Self.matches(metadata, revision: $0) }),
                  revision != prior else { return nil }
            self.home = home
            self.installedVersion = installed
            self.installedRevision = prior
            self.revision = revision
            self.version = version
        }
    }

    static func body(revision: String, upgrade: Upgrade? = nil) throws -> [String: JSONValue] {
        guard revision.utf8.count == 40, upgrade == nil || upgrade?.revision == revision,
              revision.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { throw Problem.invalidRevision }
        return [
            "identifier": .string("yyyyymmmmm/oneday-app/plugin/oneday"),
            "ref": .string(revision.lowercased()), "enable": .bool(true), "force": .bool(upgrade != nil)
        ]
    }

    private struct Receipt: Decodable {
        struct Activation: Decodable {
            let name, key, load_error: String?
            let missing_dependencies: [String]?
            let deferred: [String: [String]]?
        }
        let ok, enabled, kept_disabled, gateway_reloaded, restart_required: Bool?
        let consent_required, scan_blocked: Bool?
        let scan_verdict: String?
        let plugin_name, backend_error, error: String?
        let missing_env: [String]?
        let activation: Activation?
    }

    static func checkReceipt(_ data: Data, status: Int) throws {
        let decoded = try? JSONDecoder().decode(Receipt.self, from: data)
        // Some Dashboard versions return the same refusal object with HTTP 400.
        if decoded?.scan_verdict == "caution" { throw Problem.caution }
        if decoded?.scan_blocked == true || decoded?.scan_verdict == "dangerous" { throw Problem.blocked }
        if decoded?.consent_required == true { throw Problem.consent }
        switch status {
        case 401, 403: throw Problem.permission
        case 404, 405, 501: throw Problem.unsupported
        case 200...299: break
        default:
            let message = HermesErrorCodeCatalog.extractMessage(from: data)?.lowercased() ?? ""
            // Hermes 拒绝安装时也可能只转发扫描报告的文本。报告内容中出现
            // “already exists” 不能视作升级的许可。
            if message.contains("security scan") || message.contains("scan_blocked") {
                throw message.contains("caution") ? Problem.caution : Problem.blocked
            }
            if message.contains("consent") { throw Problem.consent }
            if status == 400,
               let refusal = try? JSONDecoder().decode([String: String].self, from: data),
               refusal.count == 1, refusal["detail"]?.lowercased() == message,
               message.hasPrefix("plugin 'oneday' already exists.") || message == "plugin already exists." {
                throw Problem.alreadyInstalled
            }
            throw Problem.rejected
        }

        guard let receipt = decoded else { throw Problem.unconfirmed }
        guard receipt.ok == true, receipt.plugin_name == OneDayPluginSpec.pluginName,
              receipt.error?.isEmpty != false else { throw Problem.unconfirmed }
        guard receipt.enabled == true, receipt.kept_disabled != true else { throw Problem.disabled }
        guard receipt.backend_error?.isEmpty != false,
              receipt.activation?.load_error?.isEmpty != false,
              receipt.missing_env?.isEmpty != false else { throw Problem.loadFailed }
        if receipt.restart_required == true || receipt.gateway_reloaded == false
            || receipt.activation?.missing_dependencies?.isEmpty == false {
            throw Problem.needsRestart
        }
        guard receipt.restart_required == false, receipt.gateway_reloaded == true,
              let activation = receipt.activation,
              (activation.name ?? activation.key) == OneDayPluginSpec.pluginName,
              activation.deferred?["tools"]?.contains(where: { $0.hasPrefix("oneday_") }) == true
        else { throw Problem.unconfirmed }
    }

    @MainActor
    static func confirmedMessage(plugins: [AgentPluginItem], context: OneDayPluginContext) throws -> String {
        let matches = plugins.filter { $0.name.lowercased() == OneDayPluginSpec.pluginName }
        guard matches.count == 1, let plugin = matches.first,
              context.plugin?.lowercased() == OneDayPluginSpec.pluginName else { throw Problem.unconfirmed }
        guard plugin.enabled else { throw Problem.disabled }
        guard let version = plugin.version, let loaded = context.pluginVersion,
              case .ready = OneDayPluginSetupStore.state(forContextVersion: version),
              OneDayPluginSetupStore.compareVersion(loaded, to: version) == 0 else {
            throw Problem.versionMismatch
        }
        return "有天插件已启用，工具将在新会话加载。"
    }
}

struct OneDayPluginContext: Decodable, Sendable, Equatable {
    let plugin: String?
    let pluginVersion: String?
    let features: [String]?
    let unavailable: [String: String]?

    enum CodingKeys: String, CodingKey {
        case plugin, id, features, unavailable
        case pluginVersion
        case version
        case pluginVersionSnake = "plugin_version"
    }

    init(
        plugin: String? = nil,
        pluginVersion: String? = nil,
        features: [String]? = nil,
        unavailable: [String: String]? = nil
    ) {
        self.plugin = plugin
        self.pluginVersion = pluginVersion
        self.features = features
        self.unavailable = unavailable
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        plugin = try container.decodeIfPresent(String.self, forKey: .plugin)
            ?? container.decodeIfPresent(String.self, forKey: .id)
        pluginVersion = try container.decodeIfPresent(String.self, forKey: .pluginVersion)
            ?? container.decodeIfPresent(String.self, forKey: .version)
            ?? container.decodeIfPresent(String.self, forKey: .pluginVersionSnake)
        features = try container.decodeIfPresent([String].self, forKey: .features)
        if let names = try? container.decode([String].self, forKey: .unavailable) {
            unavailable = Dictionary(uniqueKeysWithValues: Set(names).map { ($0, "unavailable") })
        } else {
            unavailable = try container.decodeIfPresent([String: String].self, forKey: .unavailable)
        }
    }
}

/// 插件在当前服务器上的状态（UI 按此决定呈现哪一面）。
enum OneDayPluginState: Equatable, Sendable {
    /// 已装、已启用、版本达标。
    case ready(version: String)
    /// 已装已启用，但版本低于目标，可更新。
    case updateAvailable(current: String, target: String)
    /// 磁盘版本已达标，但 Dashboard 仍在运行旧代码。重启服务后重新探测。
    case dashboardRestartRequired(installed: String, running: String)
    /// 未安装。
    case notInstalled
    /// 已安装但未启用（hub 列得出、context 404）。
    case installedDisabled
    /// 连不上或状态确认不了（附一句人话）。
    case unreachable(message: String)
    /// 尚未探测，或回文不足以判定。
    case unknown
}

protocol OneDayPluginSetupClient: Sendable {
    func oneDayPluginContext(config: ServerConfig) async throws -> OneDayPluginContext
    func pluginsHub(config: ServerConfig) async throws -> [AgentPluginItem]
    func deleteAgentPlugin(config: ServerConfig, name: String) async throws
}

private struct HermesPluginSetupClient: OneDayPluginSetupClient {
    let client: HermesClientProtocol

    func oneDayPluginContext(config: ServerConfig) async throws -> OneDayPluginContext {
        if let native = client as? HermesClient {
            return try await native.freshHodieJSON(
                config: config, path: HodiePluginRoutes.context.path, endpoint: L10n.string("有天插件状态")
            )
        }
        return try await client.oneDayPluginContext(config: config)
    }

    func pluginsHub(config: ServerConfig) async throws -> [AgentPluginItem] {
        try await client.pluginsHub(config: config)
    }

    func deleteAgentPlugin(config: ServerConfig, name: String) async throws {
        try await client.deleteAgentPlugin(config: config, name: name)
    }
}

/// 动态和点子只探测 Dashboard 功能。实际工具注册与部署结果由部署中心核验。
@MainActor
final class OneDayPluginSetupStore: ObservableObject {
    @Published private(set) var state: OneDayPluginState = .unknown
    @Published private(set) var unavailableReasons: [String: String] = [:]
    private let client: OneDayPluginSetupClient
    private var generation = UUID()
    private var lastProbedConfig: ServerConfig?
    private var removing = Set<String>()

    init(client: HermesClientProtocol = HermesClient()) {
        self.client = HermesPluginSetupClient(client: client)
    }

    init(setupClient: OneDayPluginSetupClient) {
        self.client = setupClient
    }

    func reset() {
        generation = UUID()
        lastProbedConfig = nil
        unavailableReasons = [:]
        state = .unknown
    }

    private func readState(config: ServerConfig) async -> (OneDayPluginState, [String: String]) {
        do {
            let context = try await client.oneDayPluginContext(config: config)
            guard context.plugin?.lowercased() == OneDayPluginSpec.pluginName else {
                return (.unknown, [:])
            }
            let running = Self.state(forContextVersion: context.pluginVersion)
            let unavailable = context.unavailable ?? [:]
            guard case .updateAvailable(let version, _) = running else { return (running, unavailable) }
            // The Dashboard can keep its previously imported Python module after a
            // successful upgrade. Check the on-disk manifest before suggesting another install.
            let state = await checkInstalledVersion(config: config, running: version)
            return (state, unavailable)
        } catch let error as HermesError where Self.isRouteMissing(error) {
            do {
                let plugins = try await client.pluginsHub(config: config)
                guard let plugin = Self.oneDayItem(in: plugins) else { return (.notInstalled, [:]) }
                guard plugin.enabled else { return (.installedDisabled, [:]) }
                return (.unreachable(message: L10n.string("插件已启用，接口尚未就绪。")), [:])
            } catch let error as HermesError where Self.isRouteMissing(error) || Self.httpStatus(of: error) == 501 {
                return (.unknown, [:])
            } catch {
                return (.unreachable(message: Self.message(error)), [:])
            }
        } catch {
            return (.unreachable(message: Self.message(error)), [:])
        }
    }

    private func checkInstalledVersion(config: ServerConfig, running: String) async -> OneDayPluginState {
        do {
            let plugins = try await client.pluginsHub(config: config)
            let matches = plugins.filter { $0.name.lowercased() == OneDayPluginSpec.pluginName }
            guard matches.count == 1, let plugin = matches.first else { return .unknown }
            guard plugin.enabled else { return .installedDisabled }
            let installed = Self.state(forContextVersion: plugin.version)
            if case .ready(let version) = installed {
                return .dashboardRestartRequired(installed: version, running: running)
            }
            return installed
        } catch let error as HermesError where Self.isRouteMissing(error) || Self.httpStatus(of: error) == 501 {
            return .unknown
        } catch {
            return .unreachable(message: Self.message(error))
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? HermesError)?.userMessage ?? L10n.string("暂时无法连接服务器。")
    }

    func refreshAfterInstall(config: ServerConfig) async {
        // 安装可能发生在后台，且安装期间用户可能已切到另一台服务器。
        guard lastProbedConfig == config else { return }
        await probe(config: config)
    }

    func probe(config: ServerConfig) async {
        lastProbedConfig = config
        let request = UUID()
        generation = request
        let (newState, unavailable) = await readState(config: config)
        guard !Task.isCancelled, request == generation else { return }
        unavailableReasons = unavailable
        state = newState
    }

    /// 删除接口成功后再次核对路由和插件列表。尚未重启时不能宣称已卸载。
    @discardableResult
    func uninstall(config: ServerConfig) async -> Bool {
        let server = config.canonicalAddress
        guard removing.insert(server).inserted else { return false }
        defer { removing.remove(server) }
        let request = UUID()
        generation = request
        do {
            try await client.deleteAgentPlugin(config: config, name: OneDayPluginSpec.pluginName)
        } catch let error as HermesError where Self.httpStatus(of: error) == 404 {
            // 服务端也可能已卸载。只有两条读取结果都确认缺席才算完成。
        } catch {
            return false
        }
        guard !Task.isCancelled, request == generation else { return false }
        let (newState, unavailable) = await readState(config: config)
        guard !Task.isCancelled, request == generation else { return false }
        unavailableReasons = unavailable
        state = newState
        return newState == .notInstalled
    }

    static func state(forContextVersion version: String?) -> OneDayPluginState {
        guard let version, !versionComponents(version).isEmpty else { return .unknown }
        if compareVersion(version, to: OneDayPluginSpec.targetVersion) >= 0 {
            return .ready(version: version)
        }
        return .updateAvailable(current: version, target: OneDayPluginSpec.targetVersion)
    }

    /// 版本比较：逐段数值比，容忍 v 前缀与 -/+ 后缀，
    /// 缺段按 0（0.2 == 0.2.0）。返回 -1/0/1。
    static func compareVersion(_ lhs: String, to rhs: String) -> Int {
        let left = versionComponents(lhs)
        let right = versionComponents(rhs)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a < b ? -1 : 1 }
        }
        return 0
    }

    private static func versionComponents(_ version: String) -> [Int] {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("v") { text.removeFirst() }
        let core = text.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? text
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        return numbers.count == parts.count ? numbers : []
    }

    static func oneDayItem(in plugins: [AgentPluginItem]) -> AgentPluginItem? {
        plugins.first { $0.name.lowercased() == OneDayPluginSpec.pluginName }
    }

    static func isRouteMissing(_ error: HermesError) -> Bool {
        guard let status = httpStatus(of: error) else { return false }
        return status == 404 || status == 405
    }

    static func httpStatus(of error: HermesError) -> Int? {
        switch error {
        case .unexpectedStatus(_, let status),
             .serverError(_, let status, _):
            return status
        default:
            return nil
        }
    }
}
