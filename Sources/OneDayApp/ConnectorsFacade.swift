import Foundation
import OneDayCore

/// 连接器目录、MCP 服务与云电脑状态。本机权限在设备权限页单独管理。
@MainActor
@Observable
final class ConnectorsFacade {
    // MARK: - MCP 已连接面（与既有 MCP 页同源数据链）

    private(set) var servers: [MCPServerItem] = []
    private(set) var serversError: String?
    private(set) var isLoadingServers = false
    var notice: String?
    private(set) var toggling: Set<String> = []
    private(set) var testing: Set<String> = []
    private(set) var testResults: [String: MCPTestResult] = [:]
    private(set) var isAddingServer = false
    private(set) var deletingServers: Set<String> = []
    private(set) var startingOAuth: Set<String> = []
    private(set) var oauthFlows: [String: MCPOAuthFlowSnapshot] = [:]
    /// 已验证真实持有 OAuth Token 的服务名（防止仅写入 config.yaml 但未完成 OAuth 授权的服务误显示为「已连接」）
    private(set) var verifiedOAuthServers: Set<String> = []
    /// 工具数缓存（进页显示缓存值，测连/刷新时更新）
    private(set) var cachedToolCounts: [String: Int] = [:]
    /// 最近一次静默 OAuth 错误原文（供授权底弹页用原生 Alert 友好展示，不污染父页横幅）
    private(set) var lastOAuthError: String?

    /// 判断某个 MCP 服务是否真正已连接：OAuth 服务必须已拿到真实 Token，非 OAuth 服务在册即可
    func isTrulyConnected(_ server: MCPServerItem) -> Bool {
        guard server.requiresOAuth else { return true }
        let key = server.name.lowercased()
        if verifiedOAuthServers.contains(key) { return true }
        if oauthFlows[server.name]?.isSuccess == true { return true }
        if testResults[server.name]?.succeeded == true { return true }
        return false
    }
    // MARK: - MCP 目录（§388 H7，服务端单源）

    private(set) var catalogEntries: [MCPCatalogEntry] = []
    private(set) var catalogDiagnostics: [MCPCatalogDiagnostic] = []
    private(set) var catalogError: String?
    private(set) var isLoadingCatalog = false
    private(set) var installingCatalog: Set<String> = []
    var catalogNotice: String?

    func loadCatalog(appState: AppState) async {
        guard !isLoadingCatalog else { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        do {
            let response = try await appState.performAdmin { client, config in
                try await client.mcpCatalog(config: config)
            }
            catalogEntries = response.entries
            catalogDiagnostics = response.diagnostics
            catalogError = nil
        } catch {
            catalogError = (error as? HermesError)?.userMessage
                ?? "MCP 目录没读出来，可能是网络或服务暂时没响应"
        }
    }

    /// 安装：回执只当受理信号——同步条目回读目录见
    /// installed 才算落定、并顺带刷新已连接名单；后台
    /// 条目（git 自举）只报「已开始」，不假装已装好
    /// （skillHubInstall 回读对账先例同口径）
    @discardableResult
    func installCatalogEntry(
        _ entry: MCPCatalogEntry, env: [String: String],
        enable: Bool, appState: AppState, silent: Bool = false
    ) async -> Bool {
        installingCatalog.insert(entry.name)
        defer { installingCatalog.remove(entry.name) }
        do {
            let receipt = try await appState.performAdmin { client, config in
                try await client.installMCPCatalogEntry(
                    config: config, name: entry.name, env: env, enable: enable
                )
            }
            await loadCatalog(appState: appState)
            await loadServers(appState: appState)
            if !silent {
                if receipt.background {
                    catalogNotice =
                        "「\(entry.name)」已开始在后台安装，装完会在目录里标为已安装。"
                } else if catalogEntries.first(
                    where: { $0.name == entry.name }
                )?.installed == true {
                    catalogNotice = "「\(entry.name)」已安装。"
                } else {
                    catalogNotice =
                        "「\(entry.name)」已受理，但回读暂未见装好，稍后下拉刷新目录确认。"
                }
            }
            return receipt.ok
        } catch {
            let msg = (error as? HermesError)?.userMessage ?? "安装失败，请稍后再试。"
            if !silent {
                catalogNotice = msg
                notice = msg
            } else {
                lastOAuthError = msg
            }
            return false
        }
    }



    // MARK: - 本机服务探活（0.29.0）

    /// 状态字典进页首帧全为读取中、探活回来逐条落
    /// 定；客户端与各功能页同一批类，基址与钥匙全
    /// 走既有 ServerConfig＋Keychain 单源
    private(set) var localStates: [LocalServiceID: LocalServiceProbeState] = [:]
    private(set) var lastProbeAt: Date?
    private(set) var gateSnapshot: WriteGateStatus?
    private(set) var overviewGeneratedAt: String?
    @ObservationIgnored
    private var localProbing = false

    // MARK: - 云电脑（0.37.0，规格 §6.1）

    /// 连接记录走伴生 connections 契约的子店由门面
    /// 单实例持有，View 与详情 sheet 只经门面取用
    let connectionsStore = ConnectionsStore()

    // MARK: - 客户端（纯原生 Hermes 适配层，零私有伴生桥）

    private let feedIdeasClient = NativeFeedIdeasClient()

    // MARK: - 目录派生（单源）

    var connectedConnectors: [ConnectedConnector] {
        // 0.37.0（云电脑规格 §6.1 收敛）：Simular Box
        // 迁入「云电脑」组单独呈现，同一台电脑只许
        // 出现一处——已连接组滤掉 box 在册行（连接
        // 记录里有这台时才滤，避免记录没读到时两处皆空）
        let entries = ConnectorDirectory.connectedEntries(from: servers)
        guard connectionsStore.cloudComputers.contains(
            where: { $0.provider == "simular_box" }
        ) else { return entries }
        return entries.filter { $0.id != "box" }
    }

    var availableConnectors: [ConnectorCatalogEntry] {
        ConnectorDirectory.availableEntries(connected: connectedConnectors)
    }

    // MARK: - 整批刷新（进页/下拉同一序）

    func refresh(appState: AppState) async {
        await loadServers(appState: appState)
        await probeLocals(appState: appState)
        await connectionsStore.load(appState: appState)
    }

    func loadConnections(appState: AppState) async {
        await connectionsStore.load(appState: appState)
    }

    // MARK: - MCP 数据链（与既有 MCP 页同源，语义不变）

    func loadServers(appState: AppState) async {
        guard !isLoadingServers else { return }
        isLoadingServers = true
        defer { isLoadingServers = false }
        do {
            servers = try await appState.performAdmin { client, config in
                try await client.mcpServers(config: config)
            }
            serversError = nil
            await verifyOAuthServers(appState: appState)
        } catch {
            serversError = (error as? HermesError)?.userMessage
                ?? "连接状态没读出来，可能是网络或服务暂时没响应"
        }
    }

    /// 对 config.yaml 中声明为 auth=oauth 的服务做真实 Token 校验，避免未授权成功的残留配置被误判为「已连接」
    private func verifyOAuthServers(appState: AppState) async {
        let oauthServers = servers.filter { $0.requiresOAuth }
        guard !oauthServers.isEmpty else { return }
        for server in oauthServers {
            let key = server.name.lowercased()
            if oauthFlows[server.name]?.isSuccess == true {
                verifiedOAuthServers.insert(key)
                continue
            }
            if let result = try? await appState.performAdmin({ client, config in
                try await client.testMCPServer(config: config, name: server.name)
            }) {
                testResults[server.name] = result
                if result.succeeded {
                    verifiedOAuthServers.insert(key)
                    if let count = result.toolCount {
                        cachedToolCounts[server.name] = count
                    }
                } else {
                    verifiedOAuthServers.remove(key)
                }
            }
        }
    }

    /// 开关：乐观更新，PUT 失败回滚＋提示（旧页先例）
    func setEnabled(
        _ server: MCPServerItem, to newValue: Bool, appState: AppState
    ) async {
        guard let index = servers.firstIndex(where: { $0.id == server.id })
        else { return }
        let original = servers[index]
        servers[index] = MCPServerItem(
            name: original.name, transport: original.transport,
            url: original.url, command: original.command,
            auth: original.auth, enabled: newValue,
            source: original.source, plugin: original.plugin,
            tools: original.tools
        )
        toggling.insert(server.name)
        defer { toggling.remove(server.name) }
        do {
            try await appState.performAdmin { client, config in
                try await client.setMCPServerEnabled(
                    config: config, name: server.name, enabled: newValue
                )
            }
            testResults.removeValue(forKey: server.name)
        } catch {
            // 回执不明先回读名单定性（审计 9d 同
            // 族）：服务端已是目标值就是已生效，不
            // 回滚、不报失败；证实没生效或回读失败
            // 才回滚本地乐观值，后者文案改未确认
            if ReceiptAmbiguity.isAmbiguous(error) {
                await loadServers(appState: appState)
                if serversError == nil,
                   let fresh = servers.first(where: { $0.id == server.id }),
                   fresh.enabled == newValue {
                    testResults.removeValue(forKey: server.name)
                    return
                }
                if let current = servers.firstIndex(where: { $0.id == server.id }) {
                    servers[current] = original
                }
                notice = serversError != nil
                    ? "开关回执未确认，名单也没读回来，请下拉刷新核对。"
                    : ((error as? HermesError)?.userMessage ?? "开关切换失败。")
            } else {
                if let current = servers.firstIndex(where: { $0.id == server.id }) {
                    servers[current] = original
                }
                notice = (error as? HermesError)?.userMessage ?? "开关切换失败。"
            }
        }
    }

    func test(_ server: MCPServerItem, appState: AppState) async {
        testing.insert(server.name)
        defer { testing.remove(server.name) }
        do {
            let result = try await appState.performAdmin {
                client, config in
                try await client.testMCPServer(
                    config: config, name: server.name
                )
            }
            testResults[server.name] = result
            if result.succeeded {
                verifiedOAuthServers.insert(server.name.lowercased())
            } else if server.requiresOAuth {
                verifiedOAuthServers.remove(server.name.lowercased())
            }
            if let toolCount = result.toolCount {
                cachedToolCounts[server.name] = toolCount
            }
        } catch {
            testResults[server.name] = MCPTestResult(
                ok: false, status: nil,
                message: (error as? HermesError)?.userMessage
                    ?? "测试请求失败",
                toolCount: nil
            )
        }
    }

    /// 添加自定义 Remote HTTP/SSE 或 stdio MCP 服务，写后回读列表对账
    func addCustomServer(
        name: String, url: String?, command: String?, args: [String],
        env: [String: String], auth: String?, bearerToken: String?,
        appState: AppState, silent: Bool = false
    ) async -> Bool {
        isAddingServer = true
        defer { isAddingServer = false }
        do {
            try await appState.performAdmin { client, config in
                try await client.addMCPServer(
                    config: config, name: name, url: url,
                    command: command, args: args, env: env,
                    auth: auth, bearerToken: bearerToken
                )
            }
            await loadServers(appState: appState)
            let confirmed = servers.contains { $0.name.lowercased() == name.lowercased() }
            if !silent {
                notice = confirmed
                    ? "已添加 MCP 服务「\(name)」。"
                    : "已提交添加「\(name)」，请下拉刷新核对。"
            }
            return confirmed
        } catch {
            let msg = (error as? HermesError)?.userMessage ?? "添加 MCP 服务失败，请检查配置。"
            if !silent {
                notice = msg
            } else {
                lastOAuthError = msg
            }
            return false
        }
    }

    /// 移除自定义 MCP 服务，写后回读列表确认消失
    func deleteServer(_ server: MCPServerItem, appState: AppState) async -> Bool {
        await deleteServer(name: server.name, appState: appState, silent: false)
    }

    @discardableResult
    func deleteServer(name: String, appState: AppState, silent: Bool = false) async -> Bool {
        deletingServers.insert(name)
        defer { deletingServers.remove(name) }
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteMCPServer(config: config, name: name)
            }
            await loadServers(appState: appState)
            await loadCatalog(appState: appState)
            let gone = !servers.contains { $0.name.lowercased() == name.lowercased() }
            if gone {
                testResults.removeValue(forKey: name)
                cachedToolCounts.removeValue(forKey: name)
                oauthFlows.removeValue(forKey: name)
            }
            if !silent {
                notice = gone
                    ? "已移除 MCP 服务「\(name)」。"
                    : "已提交移除「\(name)」，但列表里仍在，请下拉刷新核对。"
            }
            return gone
        } catch {
            if !silent {
                notice = (error as? HermesError)?.userMessage ?? "移除 MCP 服务失败。"
            }
            return false
        }
    }

    /// 发起 MCP OAuth 2.1 授权流，返回服务端下发的授权链接（供界面拉起浏览器）
    func startOAuth(for server: MCPServerItem, appState: AppState, silent: Bool = false) async -> URL? {
        await startOAuth(serverName: server.name, appState: appState, silent: silent)
    }

    func startOAuth(serverName: String, appState: AppState, silent: Bool = false) async -> URL? {
        startingOAuth.insert(serverName)
        lastOAuthError = nil
        defer { startingOAuth.remove(serverName) }
        do {
            let snapshot = try await appState.performAdmin { client, config in
                try await client.startMCPOAuthFlow(config: config, name: serverName)
            }
            oauthFlows[serverName] = snapshot
            if let raw = snapshot.authorizationURL, let authURL = URL(string: raw) {
                return authURL
            }
            if snapshot.isSuccess {
                verifiedOAuthServers.insert(serverName.lowercased())
                await loadServers(appState: appState)
                if !silent { notice = "「\(serverName)」已完成 OAuth 授权。" }
            } else if let err = snapshot.error, !err.isEmpty {
                let human = MCPOAuthErrorHumanizer.userMessage(
                    raw: err, displayName: serverName
                )
                lastOAuthError = human
                if !silent { notice = human }
            }
            return nil
        } catch {
            let msg = (error as? HermesError)?.userMessage ?? "发起 OAuth 授权失败。"
            let human = MCPOAuthErrorHumanizer.userMessage(
                raw: msg, displayName: serverName
            )
            lastOAuthError = human
            if !silent { notice = human }
            return nil
        }
    }

    /// 轮询进行中的 MCP OAuth 流，直到完成/失败/取消或超时
    /// 前 30 秒每 500ms 快轮询，后续 1.5s 轮询，确保即便切换 Safari 也能第一时间自动收口。
    func pollOAuthUntilSettled(serverName: String, flowID: String, appState: AppState, silent: Bool = false) async {
        for attempt in 0..<140 {
            if Task.isCancelled { return }
            let interval: Duration = attempt < 60 ? .milliseconds(500) : .milliseconds(1500)
            try? await Task.sleep(for: interval)
            if Task.isCancelled { return }
            do {
                let snapshot = try await appState.performAdmin { client, config in
                    try await client.pollMCPOAuthFlow(config: config, flowID: flowID)
                }
                oauthFlows[serverName] = snapshot
                if snapshot.isTerminal {
                    if snapshot.isSuccess {
                        verifiedOAuthServers.insert(serverName.lowercased())
                        if let tools = snapshot.tools {
                            cachedToolCounts[serverName] = tools.count
                        }
                        await loadServers(appState: appState)
                        if !silent { notice = "「\(serverName)」OAuth 授权成功。" }
                    }
                    return
                }
            } catch {
                return
            }
        }
    }

    /// 浏览器关掉后收尾：Hermes 回调页只写「Authorization
    /// received」、不回调 App scheme——必须以轮询＋
    /// /test 判定是否真连上，禁止把「关页」当成失败回滚。
    func settleOAuthAfterBrowserDismiss(
        serverName: String,
        flowID: String?,
        appState: AppState
    ) async -> Bool {
        if oauthFlows[serverName]?.isSuccess == true {
            verifiedOAuthServers.insert(serverName.lowercased())
            return true
        }
        if let flowID {
            // 给予后端最多 25 秒（50 × 500ms）完成 Token 交换 + 远端 MCP 握手拉工具，
            // 防止海外服务慢响应时被客户端提前误判失败并触发回滚删除。
            for _ in 0..<50 {
                if Task.isCancelled { break }
                do {
                    let snapshot = try await appState.performAdmin { client, config in
                        try await client.pollMCPOAuthFlow(
                            config: config, flowID: flowID
                        )
                    }
                    oauthFlows[serverName] = snapshot
                    if snapshot.isSuccess {
                        verifiedOAuthServers.insert(serverName.lowercased())
                        if let tools = snapshot.tools {
                            cachedToolCounts[serverName] = tools.count
                        }
                        await loadServers(appState: appState)
                        return true
                    }
                    if snapshot.isTerminal { break }
                } catch {
                    break
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        // Token 可能已写入 Hermes，flow 状态却未对齐——测连兜底
        if let result = try? await appState.performAdmin({ client, config in
            try await client.testMCPServer(config: config, name: serverName)
        }) {
            testResults[serverName] = result
            if result.succeeded {
                verifiedOAuthServers.insert(serverName.lowercased())
                if let count = result.toolCount {
                    cachedToolCounts[serverName] = count
                }
                await loadServers(appState: appState)
                return true
            }
        }
        await loadServers(appState: appState)
        if let server = servers.first(where: {
            $0.name.lowercased() == serverName.lowercased()
        }), isTrulyConnected(server) {
            return true
        }
        return oauthFlows[serverName]?.isSuccess == true
            || verifiedOAuthServers.contains(serverName.lowercased())
    }

    /// 取消进行中的 MCP OAuth 流，释放服务端占用的并发槽位
    func cancelOAuth(for serverName: String, appState: AppState) async {
        guard let flow = oauthFlows[serverName] else { return }
        do {
            try await appState.performAdmin { client, config in
                try await client.cancelMCPOAuthFlow(config: config, flowID: flow.flowID)
            }
        } catch {
            // 忽略过期取消错误
        }
        oauthFlows.removeValue(forKey: serverName)
    }

    // MARK: - 本机服务探活（0.29.0，只读 GET、不写生产）

    /// 四条并行探活：进页/下拉整批重探，按名册序逐
    /// 条落定（一条慢不拖住已回的）；状态只存本面生
    /// 命周期——重进页门面随 View 重建、必从读取中
    /// 重探，不存在跨页缓存的绿色
    func probeLocals(appState: AppState) async {
        guard !localProbing else { return }
        guard let config = appState.config else {
            for id in LocalServiceID.allCases {
                localStates[id] = .down(message: "尚未连接服务器。")
            }
            lastProbeAt = Date()
            return
        }
        localProbing = true
        defer { localProbing = false }
        if localStates.isEmpty {
            for id in LocalServiceID.allCases {
                localStates[id] = .loading
            }
        }
        async let hermes = probeHermes(appState: appState, config: config)
        async let gate = probeWriteGate(appState: appState, config: config)
        async let goals = probeOneDayBridge(config: config)
        async let overview = probeOverviewBridge(appState: appState, config: config)
        localStates[.hermes] = LocalServiceProbeMapping.state(
            from: await hermes
        )
        localStates[.writeGate] = LocalServiceProbeMapping.state(
            from: await gate
        )
        localStates[.oneDayBridge] = LocalServiceProbeMapping.state(
            from: await goals
        )
        localStates[.overviewBridge] = LocalServiceProbeMapping.state(
            from: await overview
        )
        lastProbeAt = Date()
    }

    /// Hermes 本体：GET /health（既有 HermesClient
    /// 探活一，与连接页同源）；版本读数取健康回执
    private func probeHermes(
        appState: AppState, config: ServerConfig
    ) async -> LocalServiceProbeOutcome {
        do {
            let health = try await appState.client.health(config: config)
            if ServiceHealth.from(health: health) == .up {
                return .success(
                    metric: health.version.map { "版本 \($0)" }
                )
            }
            return .failure("健康检查返回状态：\(health.status)")
        } catch {
            return .failure(
                (error as? HermesError)?.userMessage ?? "健康检查请求失败"
            )
        }
    }

    /// 记忆与技能：纯原生读取官方 /api/memory 与 /api/skills
    private func probeWriteGate(
        appState: AppState, config: ServerConfig
    ) async -> LocalServiceProbeOutcome {
        let skillCount = (try? await appState.performAdmin { client, config in
            try await client.skills(config: config)
        })?.count
        let memStatus = try? await appState.performAdmin { client, config in
            try await client.memoryStatus(config: config)
        }
        var parts: [String] = []
        if let provider = memStatus?.active?.trimmingCharacters(in: .whitespacesAndNewlines),
           !provider.isEmpty {
            parts.append("记忆 \(provider)")
        }
        if let skillCount { parts.append("技能 \(skillCount)") }
        // 双路皆败不许假绿（假动作扫查 1.17）
        guard !parts.isEmpty else {
            return .failure("记忆与技能都读不到")
        }
        return .success(metric: parts.joined(separator: " · "))
    }

    /// 使用点子页的同一读取路径（目标只认 kanban 板，
    /// 不在本探针面内）。
    private func probeOneDayBridge(
        config: ServerConfig
    ) async -> LocalServiceProbeOutcome {
        do {
            let ideas = try await feedIdeasClient.ideas(config: config)
            return .success(metric: "点子 \(ideas.count)")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// 总览数据：纯原生读取官方 /api/sessions 会话
    /// 数（真发请求，失败如实报，不无条件假绿——
    /// 假动作扫查 1.17）
    private func probeOverviewBridge(
        appState: AppState, config: ServerConfig
    ) async -> LocalServiceProbeOutcome {
        do {
            let page = try await appState.performAdmin { client, config in
                try await client.serverSessions(config: config, limit: 1, includeChildren: false)
            }
            overviewGeneratedAt = SharedFormatterPool.shared.formatISO8601()
            return .success(metric: "会话 \(page.total ?? page.sessions.count)")
        } catch {
            return .failure(
                (error as? HermesError)?.userMessage ?? "会话列表读不到"
            )
        }
    }
}
