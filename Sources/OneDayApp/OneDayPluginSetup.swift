import Combine
import Foundation
import OneDayCore

/// 插件名用于匹配 Hermes 注册表。安装和升级统一使用部署包。
enum OneDayPluginSpec {
    static let pluginName = "oneday"
    static let targetVersion = "0.3.0"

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

struct OneDayPluginContext: Decodable, Sendable, Equatable {
    let plugin: String?
    let pluginVersion: String?
    let features: [String]?
    let unavailable: [String: String]?

    enum CodingKeys: String, CodingKey {
        case plugin, features, unavailable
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
        pluginVersion = try container.decodeIfPresent(String.self, forKey: .pluginVersion)
            ?? container.decodeIfPresent(String.self, forKey: .version)
            ?? container.decodeIfPresent(String.self, forKey: .pluginVersionSnake)
        features = try container.decodeIfPresent([String].self, forKey: .features)
        unavailable = try container.decodeIfPresent([String: String].self, forKey: .unavailable)
    }
}

/// 插件在当前服务器上的状态（UI 按此决定呈现哪一面）。
enum OneDayPluginState: Equatable, Sendable {
    /// 已装、已启用、版本达标。
    case ready(version: String)
    /// 已装已启用，但版本低于目标，可更新。
    case updateAvailable(current: String, target: String)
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
        try await client.oneDayPluginContext(config: config)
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
    private var removing = Set<String>()

    init(client: HermesClientProtocol = HermesClient()) {
        self.client = HermesPluginSetupClient(client: client)
    }

    init(setupClient: OneDayPluginSetupClient) {
        self.client = setupClient
    }

    func reset() {
        generation = UUID()
        unavailableReasons = [:]
        state = .unknown
    }

    private func readState(config: ServerConfig) async -> (OneDayPluginState, [String: String]) {
        do {
            let context = try await client.oneDayPluginContext(config: config)
            guard context.plugin?.lowercased() == OneDayPluginSpec.pluginName else {
                return (.unknown, [:])
            }
            return (Self.state(forContextVersion: context.pluginVersion), context.unavailable ?? [:])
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

    private static func message(_ error: Error) -> String {
        (error as? HermesError)?.userMessage ?? L10n.string("暂时无法连接服务器。")
    }

    func probe(config: ServerConfig) async {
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
