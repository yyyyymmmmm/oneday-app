import CryptoKit
import Foundation
import OneDayCore

/// 工作区只作电脑清单和选择偏好。SSH 目标和凭据通过已认证 Dashboard 访问，保存在相应档案的 vault 内。
final class ComputerConnectionsClient: @unchecked Sendable {
    private let hermes: HermesClient

    private let expected: QuickDeployLocation?
    private typealias Terminal = HubActiveComputer.Terminal
    private typealias Selection = HubActiveComputer.Selection
    private struct Inventory {
        let scope: QuickDeployLocation
        var items: [ComputerConnection]
        let selection: Selection
    }
    static let defaultSimularMCPURL = "https://mcp.box.simular.ai/mcp"
    private static let boxEnvKey = "MCP_BOX_API_KEY"
    private static let boxMCPName = "simular_box"

    init(hermes: HermesClient = HermesClient(), expected: QuickDeployLocation? = nil) {
        self.hermes = hermes
        self.expected = expected
    }

    private func location(_ config: ServerConfig) async throws -> QuickDeployLocation {
        async let root = hermes.files(config: config, path: nil)
        async let current = hermes.activeProfile(config: config)
        async let profiles = hermes.profiles(config: config)
        let scope = try await QuickDeployLocation.resolve(root: root, current: current.current, profiles: profiles)
        if let expected, scope != expected {
            throw OneDayBridgeError.failed("Hermes 档案已更改，请刷新电脑列表后再操作。")
        }
        return scope
    }

    private func directory(_ path: String, config: ServerConfig, create: Bool) async throws -> Bool {
        do {
            try QuickDeployLocation.check(try await hermes.files(config: config, path: path), expected: path)
        } catch HermesError.unexpectedStatus(_, 404), HermesError.serverError(_, 404, _) {
            guard create else { return false }
            try await hermes.makeDirectory(config: config, path: path)
            try QuickDeployLocation.check(try await hermes.files(config: config, path: path), expected: path)
        }
        return true
    }

    private func read<T: Decodable>(_ type: T.Type, at path: String, config: ServerConfig) async throws -> T? {
        do {
            let data = try await hermes.fileData(config: config, path: path, revalidate: true)
            return try JSONDecoder().decode(type, from: data)
        } catch HermesError.unexpectedStatus(_, 404) {
            return nil
        }
    }

    private func inventory(_ config: ServerConfig) async throws -> Inventory {
        let scope = try await location(config)
        let path = scope.home + "/workspace/oneday"
        var records: [ComputerConnection]?
        var selection: Selection?
        if try await directory(path, config: config, create: false) {
            records = try await read([ComputerConnection].self, at: path + "/computers.json", config: config)
            selection = try await read(Selection.self, at: path + "/computer-selection.json", config: config)
        }
        // 兼容旧版以当前档案目录为文件根的记录，不到系统用户目录或其他档案寻找。
        if records == nil, case .fullDirectWrite = scope.capability,
           try await directory(scope.home + "/oneday", config: config, create: false) {
            records = try await read([ComputerConnection].self, at: scope.home + "/oneday/computers.json", config: config)
        }
        var items = records ?? []
        if !items.contains(where: { $0.provider == Self.boxMCPName }) {
            items.insert(defaultBoxConnection(), at: 0)
        }
        guard (selection?.version ?? 1) == 1, Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ !$0.id.isEmpty && $0.id != HubActiveComputer.nativeHostID }),
              items.filter({ $0.provider == Self.boxMCPName }).count == 1 else {
            throw OneDayBridgeError.failed("电脑清单存在冲突，请检查当前档案。")
        }
        return Inventory(scope: scope, items: items, selection: selection ?? Selection(HubActiveComputer.nativeHostID))
    }

    private func write<T: Codable & Equatable>(
        _ value: T, name: String, scope: QuickDeployLocation, config: ServerConfig
    ) async throws {
        guard try await location(config) == scope else { throw QuickDeployLocation.Problem.changed }
        let workspace = scope.home + "/workspace"
        _ = try await directory(workspace, config: config, create: true)
        _ = try await directory(workspace + "/oneday", config: config, create: true)
        let path = workspace + "/oneday/" + name
        let data = try JSONEncoder().encode(value)
        try await hermes.uploadFile(config: config, path: path,
                                    dataURL: "data:application/json;base64," + data.base64EncodedString(), overwrite: true)
        guard try await read(T.self, at: path, config: config) == value else {
            throw OneDayBridgeError.failed("未能确认电脑清单已保存，请刷新后重试。")
        }
    }

    private func save(_ registry: Inventory, config: ServerConfig) async throws {
        try await write(registry.items, name: "computers.json", scope: registry.scope, config: config)
    }

    private func defaultBoxConnection() -> ComputerConnection {
        return ComputerConnection(
            id: "box",
            kind: "cloud_computer",
            provider: "simular_box",
            name: "托管云电脑",
            configured: false,
            lastVerify: nil,
            effective: nil,
            note: "直连 Simular Box MCP，支持实时桌面预览与全屏接管。",
            meta: .init(mcpUrl: Self.defaultSimularMCPURL)
        )
    }

    func snapshot(config: ServerConfig) async throws -> (
        scope: QuickDeployLocation, items: [ComputerConnection], selectedID: String, warning: String?
    ) {
        let registry = try await inventory(config)
        var items = registry.items
        var selected = registry.selection.selected_id
        var warning: String?
        if HubActiveComputer.isNativeHost(selected), items.contains(where: HubActiveComputer.isSSH),
           let current = try? await terminal(config),
           let previous = items.first(where: { current.belongs(to: $0, home: registry.scope.home) }) {
            // 旧版只保存了全局终端。显示实际占用者，让用户显式切回本地；不在浏览时写配置。
            selected = previous.id
            warning = "检测到此档案的 SSH 终端仍在使用，请先切回宿主机再更改绑定。"
        }
        for i in items.indices {
            if items[i].provider == Self.boxMCPName {
                let state = try? await boxBinding(config: config)
                items[i].configured = state?.ready
                items[i].effective = state?.presentation
                items[i].lastVerify = nil
            } else if HubActiveComputer.isSSH(items[i]) {
                do {
                    let key = try await keyStatus(items[i], scope: registry.scope, config: config)
                    if !key.configured, items[i].configured == true {
                        warning = "请在主机详情重新绑定 SSH 密钥。旧凭据不会自动迁移。"
                    }
                    items[i] = key.applying(to: items[i])
                    if items[i].id == selected {
                        let target = Terminal(items[i], keyPath: key.path ?? "", home: registry.scope.home)
                        if try await terminal(config) != target {
                            warning = "当前选择与 Hermes 终端配置不一致。请检查后重新选择电脑。"
                        }
                    }
                } catch {
                    items[i].configured = nil
                    items[i].lastVerify = nil
                    items[i].effective = nil
                    items[i].meta?.publicKey = nil
                    warning = "未能核对 SSH 凭据，请检查连接和有天部署版本。"
                }
            }
        }
        if !HubActiveComputer.isNativeHost(selected),
           items.first(where: { $0.id == selected })?.configured != true {
            warning = warning ?? "已选电脑当前不可用，请检查配置或切回宿主机。"
        }
        return (registry.scope, items, selected, warning)
    }

    @discardableResult
    func createConnection(
        config: ServerConfig, provider: String, name: String, osType: String? = nil
    ) async throws -> (connection: ComputerConnection, pairing: ReverseNodePairing?) {
        var registry = try await inventory(config)
        if provider == Self.boxMCPName {
            return (registry.items.first(where: { $0.provider == Self.boxMCPName }) ?? defaultBoxConnection(), nil)
        }
        let normalizedProvider = provider == "reverse_node" ? "vps_ssh" : provider
        guard ["vps_ssh", "vps_agent"].contains(normalizedProvider) else {
            throw OneDayBridgeError.failed("不支持这种电脑类型。")
        }
        let id = "\(normalizedProvider)-\(UUID().uuidString.lowercased())"
        let note: String? = provider == "reverse_node"
            ? "内网主机请先在目标机安装 Tailscale 获取 100.x 内网地址，再通过标准 SSH 接入。"
            : nil
        let created = ComputerConnection(
            id: id,
            kind: "cloud_computer",
            provider: normalizedProvider,
            name: name,
            configured: false,
            lastVerify: nil,
            effective: nil,
            note: note,
            meta: .init(
                osType: osType ?? "linux", authType: "ssh_key"
            )
        )
        registry.items.append(created)
        try await save(registry, config: config)
        return (created, nil)
    }

    // Box 走上游原生插件目录（plugin-catalog/simular-box，社区插件
    // simular-ai/box-plugin）：目录安装注册远程 MCP（mcp.box.simular.ai），
    // 密钥是实例 .env 的 MCP_BOX_API_KEY。自家 /api/mcp/simular-box
    // 补丁面（0004）已退役，绑定状态只读原生 MCP 注册表 + env 名单。
    private static let boxCatalogName = "simular-box"
    private static let boxServerNames = ["box", "simular_box", "simular-box"]
    private static let boxCredentialKeys = ["MCP_BOX_API_KEY", "MCP_SIMULAR_BOX_API_KEY"]

    private struct BoxBinding {
        let serverName: String?
        let registered: Bool
        let credential_present: Bool
        let credential_key: String
        let enabled: Bool
        var presentation: String? {
            if ready { return "已配置" }
            if credential_present { return "已保存密钥，待生效" }
            return nil
        }
        var ready: Bool { registered && enabled && credential_present }
    }

    static func approvedBoxServer(_ servers: [MCPServerItem]) throws -> MCPServerItem? {
        // 同名的自建 MCP 不应获得 Simular 凭据或在解除绑定时被停用。
        let matches = servers.filter { Self.boxServerNames.contains($0.name) }
        guard !matches.isEmpty else { return nil }
        guard matches.count == 1, let match = matches.first,
              match.url == defaultSimularMCPURL || match.url == defaultSimularMCPURL + "/" else {
            throw OneDayBridgeError.failed("Hermes 中存在同名或地址不同的 MCP 服务，请先核对 Simular Box 配置。")
        }
        return match
    }

    private func boxServer(config: ServerConfig) async throws -> MCPServerItem? {
        try Self.approvedBoxServer(try await hermes.mcpServers(config: config))
    }

    private func boxBinding(config: ServerConfig) async throws -> BoxBinding {
        let server = try await boxServer(config: config)
        let keys = try await hermes.envVars(config: config).filter {
            $0.isSet && Self.boxCredentialKeys.contains($0.key)
        }
        return BoxBinding(
            serverName: server?.name,
            registered: server != nil,
            credential_present: !keys.isEmpty,
            credential_key: Self.boxCredentialKeys.first(where: { name in keys.contains { $0.key == name } }) ?? "",
            enabled: server?.enabled == true
        )
    }

    func hasSavedBoxCredential(config: ServerConfig) async throws -> Bool {
        try await boxBinding(config: config).credential_present
    }

    func fetchBoxKey(config: ServerConfig) async throws -> String {
        // 用户主动接管桌面时取自家 Box 密钥直连 Simular SDK；
        // 与网关 API_SERVER_KEY 无关，走上游原生 env reveal。
        let state = try await boxBinding(config: config)
        guard state.ready, Self.boxCredentialKeys.contains(state.credential_key) else {
            throw BoxMCPError.noKey
        }
        return try await hermes.revealEnvVar(config: config, key: state.credential_key)
    }

    func bindBox(config: ServerConfig, key: String?) async throws -> String {
        let owner = try await BoxMCPClientFactory.owner(config: config)
        if try await boxServer(config: config) == nil {
            // 原生目录安装：consent/scan 拦截由服务端回执如实上抛，
            // 不绕过官方安全扫描。
            try await hermes.installAgentPlugin(
                config: config, identifier: nil,
                catalogName: Self.boxCatalogName, enable: true)
        }
        guard let server = try await boxServer(config: config),
              try await BoxMCPClientFactory.owner(config: config) == owner else {
            throw OneDayBridgeError.failed("请检查当前档案的 Simular Box 插件安装结果。")
        }
        if let key, !key.isEmpty {
            try await hermes.setEnvVar(config: config, key: Self.boxEnvKey, value: key)
            await BoxMCPClientFactory.reset()
        }
        if !server.enabled {
            try await hermes.setMCPServerEnabled(config: config, name: server.name, enabled: true)
        }
        try await verifyBox(config: config)
        await BoxMCPClientFactory.reset()
        let state = try await boxBinding(config: config)
        guard try await BoxMCPClientFactory.owner(config: config) == owner else { throw CancellationError() }
        // 对话内的凭据表单也会直接调用此方法。统一同步绑定，避免两处清单状态不同。
        var registry = try await inventory(config)
        guard registry.scope.profile == owner.profile, registry.scope.home == owner.home,
              let idx = registry.items.firstIndex(where: { $0.provider == Self.boxMCPName }) else {
            throw OneDayBridgeError.failed("托管云电脑已绑定，但档案已切换。请返回原档案刷新。")
        }
        registry.items[idx].configured = state.ready
        registry.items[idx].lastVerify = nil
        registry.items[idx].effective = nil
        try await save(registry, config: config)
        return state.credential_key.isEmpty ? Self.boxEnvKey : state.credential_key
    }

    private func verifyBox(config: ServerConfig) async throws {
        let state = try await boxBinding(config: config)
        guard state.ready, let name = state.serverName else {
            throw OneDayBridgeError.failed("请先在 Hermes 中绑定云电脑。")
        }
        // Hermes 的默认测试可命中旧工具缓存。更换密钥后必须要求重新握手。
        var request = URLRequest(url: hermes.url(
            config: config, path: "/api/mcp/servers/\(name)/test",
            query: [URLQueryItem(name: "refresh", value: "true")]))
        request.httpMethod = "POST"
        let (data, response) = try await hermes.dataRequest(request)
        guard response.statusCode == 200, let receipt = try? JSONDecoder().decode(MCPTestResult.self, from: data),
              receipt.succeeded, (receipt.toolCount ?? 0) > 0 else {
            throw OneDayBridgeError.failed("Hermes 未能读取云电脑工具目录，请检查密钥和服务器网络。")
        }
    }

    // MARK: - SSH 凭据和目标只走当前档案的 Dashboard，不提供私钥读取接口。

    private struct KeyStatus: Decodable {
        let configured: Bool
        let path: String?
        let public_key: String?
        let host: String?
        let port: Int?
        let username: String?

        func applying(to source: ComputerConnection) -> ComputerConnection {
            var item = source
            var meta = source.meta ?? .init()
            meta.publicKey = public_key
            item.lastVerify = nil
            item.configured = false
            item.effective = nil
            if configured {
                meta.authType = "ssh_key"
                if let host, let port, let username,
                   HubActiveComputer.validTarget(host: host, port: port, user: username) {
                    meta.host = host
                    meta.port = port
                    meta.username = username
                    item.configured = true
                    item.effective = "已配置，未测试登录"
                }
            }
            item.meta = meta
            return item
        }

        func checked(id: String, home: String) throws -> Self {
            guard configured else {
                guard path == nil, public_key == nil else { throw OneDayBridgeError.recordGone }
                return self
            }
            guard let path, HubActiveComputer.validKeyPath(path, home: home, id: id),
                  let public_key, !public_key.isEmpty else {
                throw OneDayBridgeError.failed("返回的 SSH 密钥与当前档案不符，已停止操作。")
            }
            return self
        }
    }

    private func keyStatus(_ item: ComputerConnection, scope: QuickDeployLocation, config: ServerConfig) async throws -> KeyStatus {
        guard HubActiveComputer.isSSH(item) else { throw OneDayBridgeError.recordGone }
        do {
            let result: KeyStatus = try await hermes.getJSON(
                config: config, path: HodiePluginRoutes.sshKey(item.id).path, endpoint: "核对 SSH 密钥",
                query: [URLQueryItem(name: "profile_home", value: scope.home)])
            return try result.checked(id: item.id, home: scope.home)
        } catch {
            throw OneDayBridgeError.failed("未能核对 SSH 密钥，请检查当前档案和有天部署版本。")
        }
    }

    private func storeKey(_ key: String, item: ComputerConnection, scope: QuickDeployLocation, config: ServerConfig) async throws -> KeyStatus {
        guard HubActiveComputer.isSSH(item), !key.isEmpty, key.utf8.count <= 65536 else {
            throw OneDayBridgeError.failed("请提供有效的 SSH 私钥。")
        }
        do {
            let result: KeyStatus = try await hermes.sendJSONDecoding(
                config: config, path: HodiePluginRoutes.storeSSHKey.path, method: HodiePluginRoutes.storeSSHKey.method, endpoint: "保管 SSH 密钥",
                body: ["id": .string(item.id), "private_key": .string(key), "profile_home": .string(scope.home)])
            guard result.configured else { throw OneDayBridgeError.recordGone }
            return try result.checked(id: item.id, home: scope.home)
        } catch {
            throw OneDayBridgeError.failed("未能保存 SSH 密钥。请检查有天部署版本，并使用无口令的 OpenSSH 或 PEM 私钥。")
        }
    }

    private func terminal(_ config: ServerConfig) async throws -> Terminal {
        let raw = try await hermes.rawConfig(config: config)
        return Terminal(raw["terminal"]?.objectValue ?? [:])
    }

    private func ensureEditable(_ item: ComputerConnection, in registry: Inventory, config: ServerConfig) async throws {
        guard HubActiveComputer.isSSH(item) else { throw OneDayBridgeError.recordGone }
        let current = try await terminal(config)
        guard registry.selection.selected_id != item.id, !current.belongs(to: item, home: registry.scope.home) else {
            throw OneDayBridgeError.failed("这台电脑正在使用中。请先切回 Hermes 宿主机，再更改 SSH 凭据。")
        }
    }

    /// 工作区不存主机地址、端口、SSH 用户、公私钥或测试详情。
    static func publicRecord(_ item: ComputerConnection) -> ComputerConnection {
        var result = item
        if HubActiveComputer.isSSH(item) {
            result.meta = .init(osType: item.meta?.osType, authType: "ssh_key")
            result.lastVerify = nil
            result.effective = nil
        }
        return result
    }

    func submitCredential(
        config: ServerConfig, id: String, body: [String: JSONValue]
    ) async throws -> (ok: Bool, detail: String, connection: ComputerConnection?, pairing: ReverseNodePairing?) {
        var registry = try await inventory(config)
        guard let idx = registry.items.firstIndex(where: { $0.id == id }) else { throw OneDayBridgeError.recordGone }
        var item = registry.items[idx]
        if item.provider == Self.boxMCPName {
            let apiKey = body["apiKey"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !apiKey.isEmpty else {
                return (false, "请填写有效的 Simular Box API 密钥。", item, nil)
            }
            _ = try await bindBox(config: config, key: apiKey)
            item.configured = true
            let detail = "Hermes 已验证云电脑工具，新会话可以使用。"
            item.effective = "已连接"
            item.lastVerify = .init(at: SharedFormatterPool.shared.formatISO8601(), ok: true, detail: detail)
            return (true, detail, item, nil)
        }

        guard let host = body["host"]?.stringValue, let port = body["port"]?.intValue,
              let user = body["username"]?.stringValue,
              HubActiveComputer.validTarget(host: host, port: port, user: user),
              body["authType"]?.stringValue == "ssh_key", body["password"] == nil else {
            return (false, "请检查地址、端口和用户名。Hermes 的 SSH 后端需要密钥认证。", nil, nil)
        }
        try await ensureEditable(item, in: registry, config: config)
        let key: KeyStatus
        if let privateKey = body["privateKey"]?.stringValue, !privateKey.isEmpty {
            key = try await storeKey(privateKey, item: item, scope: registry.scope, config: config)
        } else {
            key = try await keyStatus(item, scope: registry.scope, config: config)
            guard key.public_key == body["expectedPublicKey"]?.stringValue else {
                throw OneDayBridgeError.failed("SSH 密钥已变更，请刷新后重新确认。")
            }
        }
        guard let publicKey = key.public_key, key.configured else {
            return (false, "请先生成或粘贴 SSH 私钥。", nil, nil)
        }
        let target: KeyStatus = try await hermes.sendJSONDecoding(
            config: config, path: HodiePluginRoutes.saveSSHTarget.path, method: HodiePluginRoutes.saveSSHTarget.method, endpoint: "绑定 SSH 主机",
            body: ["id": .string(id), "profile_home": .string(registry.scope.home), "host": .string(host),
                   "port": .number(Double(port)), "username": .string(user), "public_key": .string(publicKey)])
        guard target.path == key.path, target.public_key == publicKey, target.host == host,
              target.username == user, target.port == port, target.configured else {
            throw OneDayBridgeError.failed("SSH 主机绑定未通过核对，请刷新后重试。")
        }
        item = target.applying(to: item)
        item.meta?.osType = body["osType"]?.stringValue == "windows" ? "windows" : "linux"
        registry.items[idx] = Self.publicRecord(item)
        try await save(registry, config: config)
        return (true, "已保存 SSH 配置，尚未测试登录。设为中枢电脑后，Hermes 的终端工具才会使用此配置。", item, nil)
    }

    func generateSSHKeypair(config: ServerConfig, id: String) async throws -> SSHKeygenReceipt {
        var registry = try await inventory(config)
        guard let idx = registry.items.firstIndex(where: { $0.id == id }) else { throw OneDayBridgeError.recordGone }
        let item = registry.items[idx]
        try await ensureEditable(item, in: registry, config: config)
        let pair = Self.generateOpenSSHEd25519Keypair(comment: "hodie-\(id)@hermes")
        let key = try await storeKey(pair.privateKeyPEM, item: item, scope: registry.scope, config: config)
        guard let publicKey = key.public_key, pair.publicKeyLine.hasPrefix(publicKey + " ") else {
            throw OneDayBridgeError.failed("服务端返回的 SSH 公钥不匹配，请重新生成。")
        }
        let updated = key.applying(to: item)
        registry.items[idx] = Self.publicRecord(updated)
        try await save(registry, config: config)
        let command = "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '\(pair.publicKeyLine)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
        return SSHKeygenReceipt(publicKey: publicKey, installCommand: command, connection: updated)
    }

    // MARK: - 只在用户明确选择时切换原生终端。查看、恢复、编辑表单均不切换。

    private func putTerminal(_ target: Terminal, config: ServerConfig, scope: QuickDeployLocation) async throws {
        guard try await location(config) == scope else { throw QuickDeployLocation.Problem.changed }
        try await hermes.sendJSON(config: config, path: "/api/config", method: "PUT", endpoint: "切换 SSH 终端",
                                  body: ["config": .object(["terminal": .object(target.patch)]),
                                         "profile": .string(scope.profile)])
        guard try await terminal(config) == target else {
            throw OneDayBridgeError.failed("Hermes 未确认终端配置生效，请检查服务器。")
        }
    }

    func select(config: ServerConfig, id: String, expectedItem: ComputerConnection?) async throws {
        let registry = try await inventory(config)
        let current = try await terminal(config)
        let owner = registry.items.first { current.belongs(to: $0, home: registry.scope.home) }
        var next = current
        if let owner {
            guard owner.id == registry.selection.selected_id || HubActiveComputer.isNativeHost(registry.selection.selected_id) else {
                throw OneDayBridgeError.failed("终端与已选电脑不一致。请先在 Hermes 中检查终端配置。")
            }
            if HubActiveComputer.validKeyPath(current.key, home: registry.scope.home, id: owner.id) {
                let key = try await keyStatus(owner, scope: registry.scope, config: config)
                guard let path = key.path,
                      Terminal(key.applying(to: owner), keyPath: path, home: registry.scope.home) == current else {
                    throw OneDayBridgeError.failed("此终端的 SSH 目标已在其他位置更改，请先在 Hermes 中核对。")
                }
            }
            next = .local
        } else if current.backend == "ssh" {
            throw OneDayBridgeError.failed("当前 SSH 终端由其他配置管理，无法自动替换。请先在 Hermes 中切回本地终端。")
        }
        if !HubActiveComputer.isNativeHost(id) {
            guard let item = registry.items.first(where: { $0.id == id }), let expectedItem,
                  expectedItem.id == id, expectedItem.configured == true, expectedItem.name == item.name,
                  expectedItem.provider == item.provider else { throw OneDayBridgeError.recordGone }
            if item.provider == Self.boxMCPName {
                try await verifyBox(config: config)
            } else {
                guard next == .local else {
                    throw OneDayBridgeError.failed("当前终端已有其他配置，请先在 Hermes 中切换至本地终端。")
                }
                let key = try await keyStatus(item, scope: registry.scope, config: config)
                let verified = key.applying(to: item)
                guard verified.meta == expectedItem.meta, let path = key.path,
                      let target = Terminal(verified, keyPath: path, home: registry.scope.home) else {
                    throw OneDayBridgeError.failed("SSH 主机信息已变更，请刷新后重新确认。")
                }
                next = target
            }
        }

        if let expectedItem, let idx = registry.items.firstIndex(where: { $0.id == id }),
           registry.items[idx].configured != true {
            // 其他客户端或原生插件已建立的绑定，在用户确认采用时才登记。
            var prepared = registry
            prepared.items[idx] = Self.publicRecord(expectedItem)
            prepared.items[idx].effective = nil
            prepared.items[idx].lastVerify = nil
            try await save(prepared, config: config)
        }
        if next != current {
            let overrides = ["TERMINAL_ENV", "TERMINAL_SSH_HOST", "TERMINAL_SSH_USER", "TERMINAL_SSH_PORT", "TERMINAL_SSH_KEY"]
            let env = try await hermes.envVars(config: config)
            guard !env.contains(where: { $0.isSet && overrides.contains($0.key) }) else {
                throw OneDayBridgeError.failed("Hermes 环境变量正在指定终端，请先检查终端设置。")
            }
            guard try await terminal(config) == current else { throw QuickDeployLocation.Problem.changed }
        }
        do {
            if next != current { try await putTerminal(next, config: config, scope: registry.scope) }
            try await write(Selection(id), name: "computer-selection.json", scope: registry.scope, config: config)
        } catch {
            // 外部配置已改变时不盲目回滚。网络异常也可能发生在实际落盘之后。
            if next != current, (try? await terminal(config)) == next {
                let saved = try? await inventory(config)
                if saved?.scope == registry.scope, saved?.selection == registry.selection {
                    try await putTerminal(current, config: config, scope: registry.scope)
                }
            }
            throw error
        }
    }

    func verify(
        config: ServerConfig, id: String
    ) async throws -> (ok: Bool, detail: String, connection: ComputerConnection?) {
        let registry = try await inventory(config)
        guard var item = registry.items.first(where: { $0.id == id }) else { throw OneDayBridgeError.recordGone }
        if item.provider == Self.boxMCPName {
            try await verifyBox(config: config)
            let detail = "Hermes 已验证云电脑工具目录。"
            item.configured = true
            item.effective = "已连接"
            item.lastVerify = .init(at: SharedFormatterPool.shared.formatISO8601(), ok: true, detail: detail)
            return (true, detail, item)
        }
        let key = try await keyStatus(item, scope: registry.scope, config: config)
        item = key.applying(to: item)
        guard let path = key.path, let target = Terminal(item, keyPath: path, home: registry.scope.home) else {
            return (false, "请先绑定 SSH 密钥并保存主机信息。", item)
        }
        if registry.selection.selected_id == id, try await terminal(config) != target {
            return (false, "当前 SSH 终端与已选电脑不符，请检查 Hermes 终端配置。", item)
        }
        return (true, "已核对 SSH 密钥与主机配置。尚未测试登录。", item)
    }

    func disconnect(
        config: ServerConfig, id: String, deleting: Bool = false
    ) async throws -> ComputerConnection? {
        var registry = try await inventory(config)
        guard let idx = registry.items.firstIndex(where: { $0.id == id }) else { throw OneDayBridgeError.recordGone }
        var item = registry.items[idx]
        let current = try await terminal(config)
        if registry.selection.selected_id == id || current.belongs(to: item, home: registry.scope.home) {
            try await select(config: config, id: HubActiveComputer.nativeHostID, expectedItem: nil)
        }
        if item.provider == Self.boxMCPName {
            guard !deleting else { throw OneDayBridgeError.failed("托管云电脑只能解除绑定。") }
            let state = try await boxBinding(config: config)
            if let name = state.serverName, state.enabled {
                try await hermes.setMCPServerEnabled(config: config, name: name, enabled: false)
            }
            if state.credential_present {
                try await hermes.deleteEnvVar(config: config, key: state.credential_key)
            }
            await BoxMCPClientFactory.reset()
        } else if HubActiveComputer.isSSH(item) {
            let key = try await keyStatus(item, scope: registry.scope, config: config)
            if key.configured {
                guard !(try await terminal(config)).belongs(to: item, home: registry.scope.home) else {
                    throw OneDayBridgeError.failed("SSH 凭据仍在使用，请先切回宿主机。")
                }
                let route = try HodiePluginRoutes.deleteSSHKey(id)
                try await hermes.sendJSON(
                    config: config, path: route.path, method: route.method, endpoint: "解除 SSH 绑定",
                    query: [URLQueryItem(name: "profile_home", value: registry.scope.home)])
                guard !(try await keyStatus(item, scope: registry.scope, config: config)).configured else {
                    throw OneDayBridgeError.failed("SSH 绑定尚未解除。")
                }
            }
            item = Self.publicRecord(item)
        } else if !deleting {
            throw OneDayBridgeError.failed("此电脑需要重新添加。")
        }
        item.configured = false
        item.effective = nil
        item.lastVerify = nil
        if deleting { registry.items.remove(at: idx) } else { registry.items[idx] = item }
        try await save(registry, config: config)
        return item
    }

    func deleteConnection(config: ServerConfig, id: String) async throws {
        _ = try await disconnect(config: config, id: id, deleting: true)
    }

    // MARK: - OpenSSH Ed25519 密钥对编码器（纯本地 CryptoKit）

    private static func generateOpenSSHEd25519Keypair(
        comment: String
    ) -> (publicKeyLine: String, privateKeyPEM: String) {
        let privateKey = Curve25519.Signing.PrivateKey()
        let pubRaw = Data(privateKey.publicKey.rawRepresentation) // 32 bytes
        let seedRaw = Data(privateKey.rawRepresentation)          // 32 bytes
        let keyType = Data("ssh-ed25519".utf8)

        func sshString(_ d: Data) -> Data {
            var out = Data()
            var len = UInt32(d.count).bigEndian
            out.append(Data(bytes: &len, count: 4))
            out.append(d)
            return out
        }

        // OpenSSH public key blob
        var pubBlob = Data()
        pubBlob.append(sshString(keyType))
        pubBlob.append(sshString(pubRaw))
        let publicKeyLine = "ssh-ed25519 \(pubBlob.base64EncodedString()) \(comment)"

        // OpenSSH private key (openssh-key-v1, cipher=none, kdf=none)
        let checkInt = UInt32.random(in: 1...UInt32.max)
        var privBlock = Data()
        var checkBE = checkInt.bigEndian
        privBlock.append(Data(bytes: &checkBE, count: 4))
        privBlock.append(Data(bytes: &checkBE, count: 4))
        privBlock.append(sshString(keyType))
        privBlock.append(sshString(pubRaw))
        var combined = Data()
        combined.append(seedRaw)
        combined.append(pubRaw)
        privBlock.append(sshString(combined))
        privBlock.append(sshString(Data(comment.utf8)))
        var pad: UInt8 = 1
        while privBlock.count % 8 != 0 {
            privBlock.append(pad)
            pad &+= 1
        }

        var full = Data("openssh-key-v1\0".utf8)
        full.append(sshString(Data("none".utf8))) // ciphername
        full.append(sshString(Data("none".utf8))) // kdfname
        full.append(sshString(Data()))            // kdfoptions
        var numKeys = UInt32(1).bigEndian
        full.append(Data(bytes: &numKeys, count: 4))
        full.append(sshString(pubBlob))
        full.append(sshString(privBlock))

        let b64 = full.base64EncodedString()
        var pemLines = ["-----BEGIN OPENSSH PRIVATE KEY-----"]
        var idx = b64.startIndex
        while idx < b64.endIndex {
            let next = b64.index(idx, offsetBy: 70, limitedBy: b64.endIndex) ?? b64.endIndex
            pemLines.append(String(b64[idx..<next]))
            idx = next
        }
        pemLines.append("-----END OPENSSH PRIVATE KEY-----")
        let pem = pemLines.joined(separator: "\n") + "\n"
        return (publicKeyLine, pem)
    }
}
