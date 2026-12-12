import Foundation
import OneDayCore

/// Hermes 原生记忆使用学习节点接口，有天插件笔记保存在插件数据库。
/// ID 前缀仅作本地路由，界面、修改和删除均按真实来源区分。
@MainActor
@Observable
final class MemoriesStore {
    enum LoadState: Equatable {
        case loading
        case notConnected(String)
        case sourceNotOpened(String)
        case failed(String)
        case ready
    }

    private(set) var loadState: LoadState = .loading
    private(set) var entries: [BridgeMemoryEntry] = []
    private(set) var details: [String: BridgeMemoryEntryDetail] = [:]
    private(set) var detailLoading: Set<String> = []
    private(set) var detailErrors: [String: String] = [:]
    private(set) var pluginAvailable = false
    private(set) var pluginNotice: String?
    private(set) var nativeNotice: String?
    private(set) var profileName: String?
    private var owner: UUID?
    private(set) var proposing = false
    private(set) var proposeError: String?
    private(set) var notesOnDelete: String?

    private var loadInFlight = false
    private var freshness = FreshnessGate(ttl: FreshnessGate.standardListTTL)

    func entry(id: String) -> BridgeMemoryEntry? {
        entries.first { $0.id == id }
    }

    static func isPlugin(_ entry: BridgeMemoryEntry) -> Bool {
        entry.id.hasPrefix(pluginIDPrefix)
    }

    static func sourceLabel(for entry: BridgeMemoryEntry) -> String {
        isPlugin(entry) ? L10n.string("有天插件") : L10n.string("Hermes 原生")
    }

    func writable(_ entry: BridgeMemoryEntry) -> Bool {
        guard !proposing, profileName != nil, entry.target != .unknown,
              self.entry(id: entry.id) == entry else { return false }
        if Self.isPlugin(entry) {
            let id = entry.id.dropFirst(Self.pluginIDPrefix.count)
            return pluginAvailable && !id.isEmpty && id.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
            }
        }
        return entry.id.hasPrefix("memory:memory:") || entry.id.hasPrefix("memory:profile:")
    }

    func groupedEntries(query: String) -> [(title: String, entries: [BridgeMemoryEntry])] {
        let filtered = MemoryEntryPresentation.filtered(entries, query: query)
        var groups: [(title: String, entries: [BridgeMemoryEntry])] = []
        for plugin in [false, true] {
            let matching = filtered.filter { Self.isPlugin($0) == plugin }
            for group in MemoryEntryPresentation.groups(matching) {
                guard let first = group.entries.first else { continue }
                groups.append((Self.sourceLabel(for: first) + " · " + group.target.label, group.entries))
            }
        }
        return groups
    }

    private func requireCurrentScope(_ app: AppState) async throws {
        guard owner == app.accountGeneration, let name = profileName,
              (try? await app.dashboardProfileName()) == name, profileName == name,
              owner == app.accountGeneration, !Task.isCancelled else {
            throw WriteGateError.failed(L10n.string("无法确认当前档案，请刷新记忆列表后重试。"))
        }
    }

    // MARK: - 学习图谱

    private(set) var lastRefreshFailed = false
    private(set) var lastUpdatedAt: Date?

    func load(appState: AppState) async {
        await load(appState: appState, now: Date())
    }

    func load(appState: AppState, now: Date) async {
        await load(
            appState: appState, now: now,
            fetchEntries: { _ in
                try await self.fetchNativeEntries(appState: appState)
            }
        )
    }

    func loadIfNeeded(appState: AppState) async {
        await loadIfNeeded(appState: appState, now: Date())
    }

    func loadIfNeeded(appState: AppState, now: Date) async {
        await loadIfNeeded(appState: appState, now: now) { _ in
            try await self.fetchNativeEntries(appState: appState)
        }
    }

    func loadIfNeeded(
        appState: AppState, now: Date,
        fetchEntries: (ServerConfig) async throws -> [BridgeMemoryEntry]
    ) async {
        guard owner != appState.accountGeneration || !freshness.isFresh(
            configKey: appState.config?.baseString, now: now
        ) else { return }
        await load(appState: appState, now: now, fetchEntries: fetchEntries)
    }

    func load(
        appState: AppState, now: Date,
        fetchEntries: (ServerConfig) async throws -> [BridgeMemoryEntry]
    ) async {
        let generation = appState.accountGeneration
        if owner != generation {
            owner = generation
            loadInFlight = false
            loadState = .loading
            entries = []
            details = [:]
            detailErrors = [:]
            detailLoading = []
            profileName = nil
            pluginAvailable = false
            pluginNotice = nil
            nativeNotice = nil
            notesOnDelete = nil
            proposeError = nil
            lastUpdatedAt = nil
        }
        guard !loadInFlight else { return }
        guard let config = appState.config else {
            loadState = .failed(L10n.string("尚未连接服务器。"))
            return
        }
        loadInFlight = true
        defer { if generation == owner { loadInFlight = false } }
        do {
            let fetched = try await fetchEntries(config)
            guard owner == generation, appState.accountGeneration == generation else { return }
            let unchanged = Set(fetched.filter { entry(id: $0.id) == $0 }.map(\.id))
            entries = fetched
            details = details.filter { unchanged.contains($0.key) }
            loadState = .ready
            lastRefreshFailed = false
            lastUpdatedAt = now
            freshness.stamp(configKey: config.baseString, now: now)
        } catch let error as WriteGateError {
            guard owner == generation, appState.accountGeneration == generation else { return }
            if loadState == .ready {
                lastRefreshFailed = true
                return
            }
            loadState = Self.state(for: error)
        } catch let error as HermesError {
            guard owner == generation, appState.accountGeneration == generation else { return }
            if loadState == .ready {
                lastRefreshFailed = true
                return
            }
            loadState = .failed(error.userMessage)
        } catch {
            guard owner == generation, appState.accountGeneration == generation else { return }
            if loadState == .ready {
                lastRefreshFailed = true
                return
            }
            loadState = .failed(L10n.string("记忆条目没读出来，可能是网络或服务暂时没响应"))
        }
    }

    static let pluginIDPrefix = "plugin:"

    /// 插件未装判定认两种错误形态（裸 404 与带 code
    /// 的 serverError），同 DeliverablesView 口径
    static func isPluginMissing(_ error: HermesError) -> Bool {
        switch error {
        case .unexpectedStatus(_, let status),
             .serverError(_, let status, _):
            return [404, 405, 501].contains(status)
        default:
            return false
        }
    }

    private func fetchNativeEntries(appState: AppState) async throws -> [BridgeMemoryEntry] {
        let generation = appState.accountGeneration
        let profile = try? await appState.dashboardProfileName()
        guard generation == appState.accountGeneration else { throw CancellationError() }
        let graph = try? await appState.performAdmin { client, config in
            try await client.learningGraph(config: config)
        }
        guard generation == appState.accountGeneration else { throw CancellationError() }
        var pluginEntries: [PluginMemoryEntry] = []
        var pluginError: String?
        do {
            pluginEntries = try await appState.performAdmin { client, config in
                try await client.pluginMemories(config: config)
            }
        } catch let error as HermesError where Self.isPluginMissing(error) {
            pluginError = L10n.string("有天插件记忆接口不可用，可在「部署包」中检查安装状态。")
        } catch {
            pluginError = L10n.string("暂时无法读取有天插件记忆，请下拉重试。")
        }
        guard generation == appState.accountGeneration, !Task.isCancelled else { throw CancellationError() }
        if profileName != profile {
            details = [:]
            detailErrors = [:]
            entries = []
        }
        profileName = profile
        pluginAvailable = pluginError == nil
        nativeNotice = graph == nil ? L10n.string("暂时无法读取 Hermes 原生记忆，请下拉重试。") : nil
        pluginNotice = pluginError
        if graph == nil, let pluginError {
            throw WriteGateError.failed(L10n.string("Hermes 原生记忆读取失败。") + pluginError)
        }
        let pluginMapped = pluginEntries.map { entry in
            BridgeMemoryEntry(
                id: Self.pluginIDPrefix + entry.id,
                targetRaw: entry.target,
                title: String(entry.content.prefix(60)),
                summary: String(entry.content.prefix(120)),
                updatedAt: entry.updatedAt, digest: MemoryDigest.sha256Hex(entry.content)
            )
        }
        guard let graph else { return pluginMapped }
        return pluginMapped + graph.memoryNodes.filter { $0.id.hasPrefix("memory:") }.map { node in
            let card = graph.card(for: node)
            let source = node.memorySource ?? card?.source
            let summary = String((card?.body ?? node.label).prefix(120))
            return BridgeMemoryEntry(
                id: node.id,
                targetRaw: source == "profile" ? "user" : (source ?? ""),
                title: card?.title ?? node.label, summary: summary,
                updatedAt: node.timestamp ?? 0, digest: ""
            )
        }
    }

    static func state(for error: WriteGateError) -> LoadState {
        switch error {
        case .noKey: return .notConnected(L10n.string("尚未连接服务器。"))
        case .unauthorized: return .notConnected(L10n.string("服务器拒绝了这次登录。"))
        case .bridgeMissing: return .sourceNotOpened(L10n.string("当前服务未提供该记忆接口。"))
        case .recordGone: return .failed(L10n.string("这条记忆已经不在了，请刷新后重试。"))
        case .conflict: return .failed(L10n.string("内容已经变化，请刷新后重试。"))
        case .failed(let message): return .failed(message)
        }
    }

    static func message(for error: WriteGateError) -> String {
        switch error {
        case .noKey: return L10n.string("还没连上你的服务。")
        case .unauthorized: return L10n.string("服务器拒绝了这次登录。")
        case .bridgeMissing: return L10n.string("当前服务未提供该记忆接口。")
        case .recordGone: return L10n.string("这条记忆已经不在了。")
        case .conflict: return L10n.string("内容已经变化，请刷新后重试。")
        case .failed(let message): return message
        }
    }

    // MARK: - 详情

    func loadDetail(appState: AppState, id: String) async {
        let generation = appState.accountGeneration
        guard owner == generation, let match = entry(id: id), detailLoading.insert(id).inserted else { return }
        let profile = profileName
        defer { if generation == owner { detailLoading.remove(id) } }
        detailErrors[id] = nil
        do {
            if id.hasPrefix(Self.pluginIDPrefix) {
                let pluginID = String(
                    id.dropFirst(Self.pluginIDPrefix.count))
                let all = try await appState.performAdmin {
                    client, config in
                    try await client.pluginMemories(config: config)
                }
                guard generation == owner, profile == profileName, entry(id: id) == match else { return }
                guard let found = all.first(
                    where: { $0.id == pluginID })
                else { throw WriteGateError.recordGone }
                details[id] = BridgeMemoryEntryDetail(
                    id: id, targetRaw: match.targetRaw,
                    title: match.title, summary: match.summary,
                    updatedAt: match.updatedAt,
                    digest: MemoryDigest.sha256Hex(found.content),
                    content: found.content
                )
                return
            }
            let node = try await appState.performAdmin { client, config in
                try await client.learningNode(config: config, id: id)
            }
            guard generation == owner, profile == profileName, entry(id: id) == match else { return }
            guard let content = node.content, node.id == nil || node.id == id else {
                throw WriteGateError.recordGone
            }
            details[id] = BridgeMemoryEntryDetail(
                id: id, targetRaw: match.targetRaw, title: match.title, summary: match.summary,
                updatedAt: match.updatedAt, digest: MemoryDigest.sha256Hex(content), content: content
            )
        } catch {
            guard generation == owner, profile == profileName else { return }
            details[id] = nil
            detailErrors[id] = (error as? HermesError)?.userMessage ?? L10n.string("读取记忆全文失败，请刷新后重试。")
        }
    }

    func clearProposeError() {
        proposeError = nil
    }

    func proposeCreate(
        appState: AppState, target: MemoryTarget, content: String
    ) async -> Bool {
        guard !proposing else { return false }
        if let problem = MemoryProposalValidation.problem(
            operation: .create, content: content
        ) {
            proposeError = problem
            return false
        }
        proposing = true
        proposeError = nil
        defer { proposing = false }
        do {
            guard pluginAvailable else { throw WriteGateError.bridgeMissing }
            try await requireCurrentScope(appState)
            try await appState.performAdmin { client, config in
                try await client.createPluginMemory(config: config, target: target, content: content, id: nil)
            }
            await load(appState: appState)
            return true
        } catch let error as HermesError where Self.isPluginMissing(error) {
            proposeError = L10n.string("有天插件记忆接口不可用，无法新增记忆。")
            return false
        } catch let error as WriteGateError {
            proposeError = Self.message(for: error)
            return false
        } catch {
            proposeError = (error as? HermesError)?.userMessage ?? L10n.string("写入记忆失败，请稍后再试。")
            return false
        }
    }

    func proposeUpdate(
        appState: AppState, entry: BridgeMemoryEntry,
        currentContent: String, newContent: String
    ) async -> Bool {
        guard writable(entry) else { return false }
        if let problem = MemoryProposalValidation.problem(
            operation: .update, content: newContent,
            originalContent: currentContent
        ) {
            proposeError = problem
            return false
        }
        proposing = true
        proposeError = nil
        defer { proposing = false }
        do {
            try await requireCurrentScope(appState)
            guard self.entry(id: entry.id) == entry else { throw WriteGateError.recordGone }
            try await appState.performAdmin { client, config in
                if Self.isPlugin(entry) {
                    try await client.createPluginMemory(
                        config: config, target: entry.target,
                        content: newContent,
                        id: String(entry.id.dropFirst(
                            Self.pluginIDPrefix.count)))
                } else {
                    try await client.updateLearningNode(
                        config: config, id: entry.id,
                        content: newContent)
                }
            }
            await load(appState: appState)
            return true
        } catch let error as WriteGateError {
            proposeError = Self.message(for: error)
            return false
        } catch {
            proposeError = (error as? HermesError)?.userMessage ?? L10n.string("更新记忆失败，请稍后再试。")
            return false
        }
    }

    func proposeDelete(
        appState: AppState, entry: BridgeMemoryEntry
    ) async -> Bool {
        guard writable(entry) else { return false }
        proposing = true
        proposeError = nil
        defer { proposing = false }
        do {
            try await requireCurrentScope(appState)
            guard self.entry(id: entry.id) == entry else { throw WriteGateError.recordGone }
            try await appState.performAdmin { client, config in
                if Self.isPlugin(entry) {
                    try await client.deletePluginMemory(
                        config: config,
                        id: String(entry.id.dropFirst(
                            Self.pluginIDPrefix.count)))
                } else {
                    try await client.deleteLearningNode(
                        config: config, id: entry.id)
                }
            }
            await load(appState: appState)
            return true
        } catch let error as WriteGateError {
            notesOnDelete = Self.message(for: error)
            return false
        } catch {
            notesOnDelete = (error as? HermesError)?.userMessage ?? L10n.string("删除记忆失败，请稍后再试。")
            return false
        }
    }

    func clearDeleteNote() {
        notesOnDelete = nil
    }
}
