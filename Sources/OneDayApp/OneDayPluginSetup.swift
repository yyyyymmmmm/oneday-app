import Combine
import Foundation
import OneDayCore

// MARK: - OneDay 插件代装核心逻辑（治本·插件安装线 B）
//
// 骨架对位 HQ（主动探测→一键代装→四步进度→装完回读
// 验证→失败逐情形文案），同意呈现归 UI 线。本文件只管
// 状态机与失败映射，不碰任何视图。
//
// 事实口径：
// - 探测真调 GET /api/plugins/oneday/context（纯 cookie，
//   getJSON 不带 Bearer，见 HermesClient.gatewayBearer 把关）；
//   404/405 = 插件未装或未启用，再查 pluginsHub 区分。
// - 安装走既有 POST /api/dashboard/agent-plugins/install
//   （installAgentPlugin），标识定版见 OneDayPluginSpec。
// - 装后不报假成功：回读 context 版本达标＋hub 确认已
//   启用才 done；重启慢给可重试失败态，不静默。

/// 插件规格单源：标识、插件名、目标版本只此一处。
enum OneDayPluginSpec {
    /// 可装标识（owner/repo/子目录）：服务端据此拉取。
    static let identifier = "yyyyymmmmm/oneday-app/plugin/oneday"
    /// 插件名（hub 列表与启停/卸载的 name 口径）。
    static let pluginName = "oneday"
    /// 本版 App 期望的插件版本；低于此判可更新。
    static let targetVersion = "0.2.0"
}

/// GET /api/plugins/oneday/context 回文（plugin/oneday/core.py
/// context()）。字段全可选容错：旧版插件少字段不该让探测
/// 整路崩掉，版本缺失由状态判定落 unknown。
struct OneDayPluginContext: Decodable, Sendable, Equatable {
    let plugin: String?
    let pluginVersion: String?
    /// 服务端已剔除 unavailable 的可用功能清单
    /// （plugin/oneday/core.py context()）。现行无
    /// 消费方、保留字段作兼容门证据，不许当死账删
    /// ——删了将来判功能可用性又得重解一遍
    let features: [String]?
    /// 功能→不可用原因码（真服形态
    /// {"push":"relay_not_configured"}，是字典不是
    /// 数组——旧口径按 [String] 解，unavailable 非
    /// 空时整份 context 解码失败、插件误判连不上）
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

/// 四步进度：检查 → 安装 → 重启 → 确认。
enum OneDayPluginPhase: Equatable, Sendable {
    case idle
    case checking
    case installing
    case restarting
    case verifying
    case done
    case failed
}

/// 失败呈现：标题＋一句人话（含出路）＋按钮文案；
/// detail 附服务端真因（状态码/错误码/原文），不吞。
struct OneDayPluginFailure: Equatable, Sendable {
    let title: String
    let message: String
    let actionTitle: String
    let detail: String?

    init(title: String, message: String, actionTitle: String, detail: String? = nil) {
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.detail = detail
    }
}

/// 失败分型（文案映射的输入；纯逻辑可钉测）。
enum OneDayPluginFailureKind: Equatable, Sendable {
    /// 拉不到源（仓库/网络出口拉取失败）。
    case sourceUnreachable
    /// Hermes 太旧，没有插件管理面。
    case hermesTooOld
    /// 无权限（未登录/非管理员/被拒 consent）。
    case noPermission
    /// 被 Hermes 安全扫描拒绝。
    case scanRejected
    /// 动作已发出但没能确认生效。
    case unconfirmed
    /// 重启/加载慢，等待超时仍未应答。
    case restartSlow
    /// 网络不可达。
    case network
    /// 其余未预料失败（detail 附真因）。
    case generic
}

/// 代装所需的窄客户端面：真实实现由 HermesClientProtocol
/// 适配，测试注入假响应。方法签名与既有协议逐字对齐。
protocol OneDayPluginSetupClient: Sendable {
    func oneDayPluginContext(config: ServerConfig) async throws -> OneDayPluginContext
    func pluginsHub(config: ServerConfig) async throws -> [AgentPluginItem]
    func installAgentPlugin(config: ServerConfig, identifier: String?, catalogName: String?, enable: Bool) async throws
    func setAgentPluginEnabled(config: ServerConfig, name: String, enabled: Bool) async throws
    func updateAgentPlugin(config: ServerConfig, name: String) async throws
    func deleteAgentPlugin(config: ServerConfig, name: String) async throws
}

/// HermesClientProtocol → 窄面的转发适配（不新增行为）。
private struct HermesPluginSetupClient: OneDayPluginSetupClient {
    let client: HermesClientProtocol

    func oneDayPluginContext(config: ServerConfig) async throws -> OneDayPluginContext {
        try await client.oneDayPluginContext(config: config)
    }

    func pluginsHub(config: ServerConfig) async throws -> [AgentPluginItem] {
        try await client.pluginsHub(config: config)
    }

    func installAgentPlugin(config: ServerConfig, identifier: String?, catalogName: String?, enable: Bool) async throws {
        try await client.installAgentPlugin(config: config, identifier: identifier, catalogName: catalogName, enable: enable)
    }

    func setAgentPluginEnabled(config: ServerConfig, name: String, enabled: Bool) async throws {
        try await client.setAgentPluginEnabled(config: config, name: name, enabled: enabled)
    }

    func updateAgentPlugin(config: ServerConfig, name: String) async throws {
        try await client.updateAgentPlugin(config: config, name: name)
    }

    func deleteAgentPlugin(config: ServerConfig, name: String) async throws {
        try await client.deleteAgentPlugin(config: config, name: name)
    }
}

/// OneDay 插件代装状态机。UI 线契约：state/phase/failure
/// 只读发布，五动作 probe/install/enableExisting/update/
/// uninstall。同一时刻只跑一个动作，重入直接返回。
@MainActor
final class OneDayPluginSetupStore: ObservableObject {
    @Published private(set) var state: OneDayPluginState = .unknown
    @Published private(set) var phase: OneDayPluginPhase = .idle
    @Published private(set) var failure: OneDayPluginFailure?
    /// 最近一次 context 回文的 unavailable（功能→
    /// 原因码）：插件就绪但某功能不可用时呈现原因，
    /// 不许只报「已就绪」把不可用藏起来
    @Published private(set) var unavailableReasons: [String: String] = [:]

    /// unavailable 人话一行（呈现口）：已知功能/原因
    /// 译人话，未知码原文保留不吞；空表 nil
    var unavailableSummary: String? {
        guard !unavailableReasons.isEmpty else { return nil }
        let featureNames = ["push": L10n.string("推送")]
        let reasonNames = [
            "relay_not_configured": L10n.string("推送中继还没配置"),
            "seal_key_missing": L10n.string("推送封缄密钥还没配置"),
        ]
        return unavailableReasons.keys.sorted().map { feature in
            let reason = unavailableReasons[feature] ?? ""
            let name = featureNames[feature] ?? feature
            let why = reasonNames[reason] ?? reason
            return L10n.format("%@暂不可用（%@）", name, why)
        }.joined(separator: "；")
    }

    private let client: OneDayPluginSetupClient
    /// 重启等待轮询：间隔×次数 ≈ 60 秒（HQ 口径约一分钟）。
    private let verifyInterval: TimeInterval
    private let verifyAttempts: Int
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var isBusy = false
    /// 最近一次 probe 的失败分型（安装流程据此决定
    /// 是否在检查步就停，不靠文案标题比对）。
    private var probeFailureKind: OneDayPluginFailureKind?

    init(
        client: HermesClientProtocol = HermesClient(),
        verifyInterval: TimeInterval = 2,
        verifyAttempts: Int = 30,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.client = HermesPluginSetupClient(client: client)
        self.verifyInterval = verifyInterval
        self.verifyAttempts = max(1, verifyAttempts)
        self.sleep = sleep
    }

    /// 测试注入窄面假客户端。
    init(
        setupClient: OneDayPluginSetupClient,
        verifyInterval: TimeInterval = 0,
        verifyAttempts: Int = 3,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { _ in }
    ) {
        self.client = setupClient
        self.verifyInterval = verifyInterval
        self.verifyAttempts = max(1, verifyAttempts)
        self.sleep = sleep
    }

    // MARK: - 探测

    /// 真调 context 判定状态；404 时查 hub 区分未装 /
    /// 已装未启用 / 已启用未生效。网络与权限失败落
    /// unreachable＋failure，不假装未装。
    func probe(config: ServerConfig) async {
        guard begin() else { return }
        defer { isBusy = false }
        phase = .checking
        failure = nil
        await probeLocked(config: config)
        if phase == .checking {
            phase = failure == nil ? .idle : .failed
        }
    }

    /// 探测本体（调用方已持 busy 并管 phase 收尾）。
    private func probeLocked(config: ServerConfig) async {
        probeFailureKind = nil
        do {
            let context = try await client.oneDayPluginContext(config: config)
            unavailableReasons = context.unavailable ?? [:]
            state = Self.state(forContextVersion: context.pluginVersion)
            if state == .unknown {
                probeFailureKind = .unconfirmed
                failure = Self.failure(kind: .unconfirmed, detail: L10n.string("插件有应答，但没报版本号。"))
            }
        } catch let error as HermesError where Self.isRouteMissing(error) {
            await probeHubLocked(config: config)
        } catch {
            let kind = Self.failureKind(for: error, operation: .probe)
            probeFailureKind = kind
            failure = Self.failure(kind: kind, detail: Self.detail(for: error))
            state = .unreachable(message: failure?.message ?? L10n.string("连不上服务器。"))
        }
    }

    /// context 404 后的 hub 分流。
    private func probeHubLocked(config: ServerConfig) async {
        do {
            let plugins = try await client.pluginsHub(config: config)
            guard let item = Self.oneDayItem(in: plugins) else {
                state = .notInstalled
                failure = nil
                return
            }
            if item.enabled {
                probeFailureKind = .restartSlow
                // 已启用但路由还没挂上：多半差一次重启，
                // 不许报成未装或未启用。
                failure = Self.failure(kind: .restartSlow, detail: L10n.string("插件已启用，但接口还没有应答。"))
                state = .unreachable(message: failure?.message ?? "")
            } else {
                state = .installedDisabled
                failure = nil
            }
        } catch let error as HermesError where Self.isRouteMissing(error) || Self.httpStatus(of: error) == 501 {
            // context 与 hub 双双不存在：这台 Hermes 还
            // 没有插件管理面，判太旧，不判未装。
            probeFailureKind = .hermesTooOld
            failure = Self.failure(kind: .hermesTooOld, detail: Self.detail(for: error))
            state = .unknown
        } catch {
            let kind = Self.failureKind(for: error, operation: .probe)
            probeFailureKind = kind
            failure = Self.failure(kind: kind, detail: Self.detail(for: error))
            state = .unreachable(message: failure?.message ?? L10n.string("连不上服务器。"))
        }
    }

    // MARK: - 安装 / 启用 / 更新 / 卸载

    /// 四步代装：检查 → 安装 → 重启 → 确认。
    /// 已达标直接 done；已装未启用转启用；旧版覆盖装。
    func install(config: ServerConfig) async {
        await runInstallFlow(config: config, isUpdate: false)
    }

    /// 更新同安装流程（标识覆盖装，对位 HQ/bighelp 的
    /// force 替换；服务端拒「已存在」时回落原生 update）。
    func update(config: ServerConfig) async {
        await runInstallFlow(config: config, isUpdate: true)
    }

    /// 已装未启用时只启用＋等生效，不重装。
    func enableExisting(config: ServerConfig) async {
        guard begin() else { return }
        defer { isBusy = false }
        failure = nil
        phase = .checking
        do {
            phase = .installing
            try await client.setAgentPluginEnabled(
                config: config, name: OneDayPluginSpec.pluginName, enabled: true
            )
        } catch {
            await failFromInstallError(error, config: config, operation: .enable)
            return
        }
        await waitUntilReadyLocked(config: config)
    }

    /// 卸载：delete 后回读确认 context 不再应答、
    /// hub 不再列出，才报 notInstalled＋done。
    func uninstall(config: ServerConfig) async {
        guard begin() else { return }
        defer { isBusy = false }
        failure = nil
        phase = .checking
        do {
            phase = .installing
            try await client.deleteAgentPlugin(
                config: config, name: OneDayPluginSpec.pluginName
            )
        } catch let error as HermesError where Self.isRouteMissing(error) {
            // 服务端说没有这个插件：按已卸载继续回读确认。
        } catch {
            let kind = Self.failureKind(for: error, operation: .uninstall)
            failure = Self.failure(kind: kind, detail: Self.detail(for: error))
            phase = .failed
            return
        }
        phase = .restarting
        let attempts = min(verifyAttempts, 15)
        var sawContext = false
        for attempt in 0..<attempts {
            if attempt > 0 { await sleep(verifyInterval) }
            do {
                _ = try await client.oneDayPluginContext(config: config)
                sawContext = true
                // 还在应答：可能差一次重启才真正卸下。
                continue
            } catch let error as HermesError where Self.isRouteMissing(error) {
                phase = .verifying
                await probeLocked(config: config)
                if state == .notInstalled {
                    failure = nil
                    phase = .done
                } else if failure == nil {
                    failure = Self.failure(kind: .unconfirmed, detail: nil)
                    phase = .failed
                } else {
                    phase = .failed
                }
                return
            } catch {
                // 重启中连不上属正常等待，不判失败。
                continue
            }
        }
        failure = Self.failure(
            kind: .restartSlow,
            detail: sawContext
                ? L10n.string("卸载已发出，但插件接口还在应答。")
                : L10n.string("卸载已发出，但服务器一直没有应答。")
        )
        phase = .failed
    }

    // MARK: - 安装流程本体

    private func runInstallFlow(config: ServerConfig, isUpdate: Bool) async {
        guard begin() else { return }
        defer { isBusy = false }
        failure = nil

        // 第一步：检查。先探现状，避免无谓重装。
        phase = .checking
        await probeLocked(config: config)
        switch state {
        case .ready:
            failure = nil
            phase = .done
            return
        case .installedDisabled where !isUpdate:
            // 已装未启用：启用即可，不必重拉一遍。
            do {
                phase = .installing
                try await client.setAgentPluginEnabled(
                    config: config, name: OneDayPluginSpec.pluginName, enabled: true
                )
            } catch {
                await failFromInstallError(error, config: config, operation: .enable)
                return
            }
            await waitUntilReadyLocked(config: config)
            return
        case .unreachable:
            // 检查步就连不上/无权限：如实失败，不盲装。
            phase = .failed
            return
        case .unknown where probeFailureKind == .hermesTooOld:
            phase = .failed
            return
        default:
            break
        }
        failure = nil

        // 第二步：安装（标识代装并直接启用）。
        phase = .installing
        do {
            try await client.installAgentPlugin(
                config: config,
                identifier: OneDayPluginSpec.identifier,
                catalogName: nil,
                enable: true
            )
        } catch {
            if isUpdate, Self.looksAlreadyInstalled(error) {
                // 覆盖装被拒「已存在」：回落原生 update。
                do {
                    try await client.updateAgentPlugin(
                        config: config, name: OneDayPluginSpec.pluginName
                    )
                } catch {
                    await failFromInstallError(error, config: config, operation: .update)
                    return
                }
            } else {
                await failFromInstallError(
                    error, config: config,
                    operation: isUpdate ? .update : .install
                )
                return
            }
        }

        // 第三、四步：等重启生效并回读确认。
        await waitUntilReadyLocked(config: config)
    }

    /// 重启等待＋确认：轮询 context，版本达标再以 hub
    /// 已启用作第二证据。超时分两种失败：从未应答＝
    /// 重启慢；应答但版本/启用未确认＝未确认。
    private func waitUntilReadyLocked(config: ServerConfig) async {
        phase = .restarting
        var sawContext = false
        var lastDetail: String?
        for attempt in 0..<verifyAttempts {
            if attempt > 0 { await sleep(verifyInterval) }
            do {
                let context = try await client.oneDayPluginContext(config: config)
                sawContext = true
                let probed = Self.state(forContextVersion: context.pluginVersion)
                if case .ready(let version) = probed {
                    phase = .verifying
                    if await hubConfirmsEnabledLocked(config: config) {
                        unavailableReasons = context.unavailable ?? [:]
                        state = .ready(version: version)
                        failure = nil
                        phase = .done
                        return
                    }
                    lastDetail = L10n.string("插件接口已应答，但插件列表里还没确认启用。")
                    phase = .restarting
                } else {
                    lastDetail = L10n.format(
                        "插件接口已应答，版本还是 %@。",
                        context.pluginVersion ?? L10n.string("未知")
                    )
                }
            } catch {
                // 404/连不上在重启窗口内属正常等待。
                lastDetail = Self.detail(for: error)
                continue
            }
        }
        failure = Self.failure(
            kind: sawContext ? .unconfirmed : .restartSlow,
            detail: lastDetail
        )
        phase = .failed
    }

    /// hub 第二证据：列得出且已启用才算确认；hub 本身
    /// 报错时不推翻 context 的应答（context 路由探活
    /// 已是主证据），返回 true 放行。
    private func hubConfirmsEnabledLocked(config: ServerConfig) async -> Bool {
        do {
            let plugins = try await client.pluginsHub(config: config)
            guard let item = Self.oneDayItem(in: plugins) else { return false }
            return item.enabled
        } catch {
            return true
        }
    }

    /// 安装步失败收尾：映射文案，并回读一次现状，
    /// 免得失败后状态还停在旧值误导 UI。
    private func failFromInstallError(
        _ error: Error, config: ServerConfig, operation: OneDayPluginOperation
    ) async {
        let kind = Self.failureKind(for: error, operation: operation)
        let mapped = Self.failure(kind: kind, detail: Self.detail(for: error))
        await probeLocked(config: config)
        // probe 可能改写 failure；安装失败的真因优先保留，
        // 仅当 probe 判出 Hermes 太旧时才让位（出路不同）。
        if probeFailureKind != .hermesTooOld || failure == nil {
            failure = mapped
        }
        phase = .failed
    }

    private func begin() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        return true
    }

    // MARK: - 纯逻辑：状态判定

    /// context 版本 → 状态。版本缺失判 unknown，不假绿。
    static func state(forContextVersion version: String?) -> OneDayPluginState {
        guard let version, !version.isEmpty else { return .unknown }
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
        return core.split(separator: ".").map { part in
            Int(part.filter(\.isNumber)) ?? 0
        }
    }

    /// hub 列表里找自家插件：名字对位，或来源含标识。
    static func oneDayItem(in plugins: [AgentPluginItem]) -> AgentPluginItem? {
        plugins.first { item in
            item.name.lowercased() == OneDayPluginSpec.pluginName
                || (item.source?.contains(OneDayPluginSpec.identifier) ?? false)
        }
    }

    // MARK: - 纯逻辑：失败映射

    enum OneDayPluginOperation: Sendable {
        case probe, install, enable, update, uninstall
    }

    /// 路由不存在判定：404/405 两种错误形态都认
    /// （同 NativeFeedIdeasClient 口径）。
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

    /// 真因原文：状态码＋错误码＋端点名，不吞。
    static func detail(for error: Error) -> String {
        guard let hermesError = error as? HermesError else {
            return error.localizedDescription
        }
        switch hermesError {
        case .serverError(let endpoint, let status, let code):
            return "\(endpoint) · HTTP \(status) · \(code)"
        case .unexpectedStatus(let endpoint, let status):
            return "\(endpoint) · HTTP \(status)"
        case .unreachable(let message):
            return message
        default:
            return hermesError.userMessage
        }
    }

    static func looksAlreadyInstalled(_ error: Error) -> Bool {
        let text = detail(for: error).lowercased()
        return text.contains("already") || text.contains("exists")
            || text.contains("已存在") || text.contains("已安装")
    }

    /// 错误 → 失败分型。关键词先行（扫描/权限/拉源），
    /// 状态码兜底；安装步的 404 在检查步已确认管理面
    /// 存在的前提下判拉不到源。
    static func failureKind(
        for error: Error, operation: OneDayPluginOperation
    ) -> OneDayPluginFailureKind {
        guard let hermesError = error as? HermesError else { return .generic }
        switch hermesError {
        case .unreachable, .transientNetwork, .notSentOffline, .runNetworkInterrupted, .runTimedOut:
            return .network
        case .loginRejected, .apiKeyRejected, .sessionExpired:
            return .noPermission
        case .demoLimitReached:
            return .generic
        default:
            break
        }
        let text = detail(for: error).lowercased()
        if containsAny(text, [
            "scan", "dangerous", "security", "blocked_by", "caution",
            "扫描", "危险",
        ]) {
            return .scanRejected
        }
        if containsAny(text, [
            "permission", "forbidden", "unauthorized", "not_allowed",
            "consent", "权限", "无权",
        ]) {
            return .noPermission
        }
        if containsAny(text, [
            "too_old", "unsupported", "upgrade_hermes", "版本太旧", "不支持",
        ]) {
            return .hermesTooOld
        }
        if containsAny(text, [
            "clone", "fetch", "download", "repository", "repo_not_found",
            "source", "github", "拉取", "来源",
        ]) {
            return .sourceUnreachable
        }
        switch httpStatus(of: hermesError) {
        case 401, 403:
            return .noPermission
        case 501:
            return .hermesTooOld
        case 404, 405:
            switch operation {
            case .install, .update:
                return .sourceUnreachable
            case .enable, .uninstall:
                return .unconfirmed
            case .probe:
                return .hermesTooOld
            }
        default:
            return .generic
        }
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        needles.contains { text.contains($0) }
    }

    /// 分型 → 人话文案＋出路按钮。detail 附真因原文。
    static func failure(
        kind: OneDayPluginFailureKind, detail: String?
    ) -> OneDayPluginFailure {
        switch kind {
        case .sourceUnreachable:
            return OneDayPluginFailure(
                title: L10n.string("没能拉到插件"),
                message: L10n.string("服务器没能从来源拉到 OneDay 插件，可能是网络或来源暂时不可用。稍等一会儿再试；一直不行的话，检查服务器能不能访问外网。"),
                actionTitle: L10n.string("重试"),
                detail: detail
            )
        case .hermesTooOld:
            return OneDayPluginFailure(
                title: L10n.string("Hermes 版本太旧"),
                message: L10n.string("这台 Hermes 还不支持在 App 里安装插件。先把 Hermes 更新到最新版，再回来安装。"),
                actionTitle: L10n.string("重新检查"),
                detail: detail
            )
        case .noPermission:
            return OneDayPluginFailure(
                title: L10n.string("没有安装权限"),
                message: L10n.string("当前登录的账号没有在这台服务器上安装插件的权限。用管理员账号重新登录后再试。"),
                actionTitle: L10n.string("重新检查"),
                detail: detail
            )
        case .scanRejected:
            return OneDayPluginFailure(
                title: L10n.string("被安全扫描拦下了"),
                message: L10n.string("Hermes 的安全扫描没有放行这个插件，所以没有装上。不要绕过扫描；确认插件来源无误后，可在服务器上查看扫描结果。"),
                actionTitle: L10n.string("重新检查"),
                detail: detail
            )
        case .unconfirmed:
            return OneDayPluginFailure(
                title: L10n.string("还没确认装好"),
                message: L10n.string("安装动作已经发出，但没能确认插件真的生效。点重新检查再确认一次；一直这样的话，重启 Hermes 后再看。"),
                actionTitle: L10n.string("重新检查"),
                detail: detail
            )
        case .restartSlow:
            return OneDayPluginFailure(
                title: L10n.string("重启还没完成"),
                message: L10n.string("插件已经装上，Hermes 还在重启或还没把插件加载起来。等一会儿点重新检查；超过几分钟还不行，重启 Hermes 再试。"),
                actionTitle: L10n.string("重新检查"),
                detail: detail
            )
        case .network:
            return OneDayPluginFailure(
                title: L10n.string("连不上服务器"),
                message: L10n.string("没能连上这台服务器，所以没法确认插件状态。检查网络和服务器是否在线，再重试。"),
                actionTitle: L10n.string("重试"),
                detail: detail
            )
        case .generic:
            return OneDayPluginFailure(
                title: L10n.string("这一步没完成"),
                message: L10n.string("服务器返回了没预料到的结果。稍后再试一次；一直不行的话，把下面的详情发给维护者。"),
                actionTitle: L10n.string("重试"),
                detail: detail
            )
        }
    }
}
