import Foundation
import OneDayCore

/// 读写当前 Hermes 实例的记忆：原生学习图谱读面
/// + OneDay 插件记忆 CRUD（新增/插件条目改删）。
/// 插件条目 id 带 plugin: 前缀与图谱节点分流。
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
    private(set) var memoryGateEnabled: Bool? = true
    private(set) var proposals: [MemoryProposal] = []
    private(set) var externalPending: [WriteGateRecord] = []
    private(set) var pendingDigests: Set<String> = []
    private(set) var proposing = false
    private(set) var proposeError: String?
    private(set) var notesOnDelete: String?

    private var loadInFlight = false
    private var freshness = FreshnessGate(ttl: FreshnessGate.standardListTTL)

    func entry(id: String) -> BridgeMemoryEntry? {
        entries.first { $0.id == id }
    }

    func hasPendingOperation(_ entry: BridgeMemoryEntry) -> Bool {
        false
    }

    func groupedEntries(
        query: String
    ) -> [(target: MemoryTarget, entries: [BridgeMemoryEntry])] {
        MemoryEntryPresentation.groups(
            MemoryEntryPresentation.filtered(entries, query: query)
        )
    }

    var hasProposalRows: Bool {
        !proposals.isEmpty || !externalPending.isEmpty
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
        guard !freshness.isFresh(
            configKey: appState.config?.baseString, now: now
        ) else { return }
        await load(appState: appState, now: now, fetchEntries: fetchEntries)
    }

    func load(
        appState: AppState, now: Date,
        fetchEntries: (ServerConfig) async throws -> [BridgeMemoryEntry]
    ) async {
        guard !loadInFlight else { return }
        guard let config = appState.config else {
            loadState = .failed(L10n.string("尚未连接服务器。"))
            return
        }
        loadInFlight = true
        defer { loadInFlight = false }
        do {
            let fetched = try await fetchEntries(config)
            entries = fetched
            let visible = Set(fetched.map(\.id))
            details = details.filter { visible.contains($0.key) }
            loadState = .ready
            lastRefreshFailed = false
            lastUpdatedAt = now
            freshness.stamp(configKey: config.baseString, now: now)
        } catch let error as WriteGateError {
            if loadState == .ready {
                lastRefreshFailed = true
                return
            }
            loadState = Self.state(for: error)
        } catch let error as HermesError {
            if loadState == .ready {
                lastRefreshFailed = true
                return
            }
            loadState = .failed(error.userMessage)
        } catch {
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
        let graph = try await appState.performAdmin { client, config in
            try await client.learningGraph(config: config)
        }
        // Plugin memories merge into the same list;
        // plugin absent (404) degrades to graph only.
        let pluginEntries = (try? await appState.performAdmin {
            client, config in
            try await client.pluginMemories(config: config)
        }) ?? []
        let pluginMapped = pluginEntries.map { entry in
            BridgeMemoryEntry(
                id: Self.pluginIDPrefix + entry.id,
                targetRaw: entry.target,
                title: String(entry.content.prefix(60)),
                summary: String(entry.content.prefix(120)),
                updatedAt: entry.updatedAt, digest: ""
            )
        }
        return pluginMapped + graph.memoryNodes.map { node in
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

    static func note(for status: MemoryProposalStatus) -> String? {
        switch status {
        case .pending: return L10n.string("正在写入工作区记忆文件…")
        case .landed: return nil
        case .approvedUnconfirmed: return L10n.string("已写入，请下拉刷新核对。")
        case .rejected: return L10n.string("写入被拒绝，记忆保持原样。")
        case .unresolved: return L10n.string("写入状态未确认。")
        }
    }

    static func state(for error: WriteGateError) -> LoadState {
        switch error {
        case .noKey: return .notConnected(L10n.string("尚未连接服务器。"))
        case .unauthorized: return .notConnected(L10n.string("服务器拒绝了这次登录。"))
        case .bridgeMissing: return .sourceNotOpened(L10n.string("工作区暂无记忆文件。"))
        case .recordGone: return .failed(L10n.string("这条记忆已经不在了，请刷新后重试。"))
        case .conflict: return .failed(L10n.string("内容已经变化，请刷新后重试。"))
        case .failed(let message): return .failed(message)
        }
    }

    static func message(for error: WriteGateError) -> String {
        switch error {
        case .noKey: return L10n.string("还没连上你的服务。")
        case .unauthorized: return L10n.string("服务器拒绝了这次登录。")
        case .bridgeMissing: return L10n.string("工作区暂无记忆文件。")
        case .recordGone: return L10n.string("这条记忆已经不在了。")
        case .conflict: return L10n.string("内容已经变化，请刷新后重试。")
        case .failed(let message): return message
        }
    }

    // MARK: - 详情

    func loadDetail(appState: AppState, id: String) async {
        guard let match = entry(id: id), detailLoading.insert(id).inserted else { return }
        defer { detailLoading.remove(id) }
        detailErrors[id] = nil
        do {
            if id.hasPrefix(Self.pluginIDPrefix) {
                let pluginID = String(
                    id.dropFirst(Self.pluginIDPrefix.count))
                let all = try await appState.performAdmin {
                    client, config in
                    try await client.pluginMemories(config: config)
                }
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
                detailLoading.remove(id)
                return
            }
            let node = try await appState.performAdmin { client, config in
                try await client.learningNode(config: config, id: id)
            }
            guard let content = node.content, node.id == nil || node.id == id else {
                throw WriteGateError.recordGone
            }
            details[id] = BridgeMemoryEntryDetail(
                id: id, targetRaw: match.targetRaw, title: match.title, summary: match.summary,
                updatedAt: match.updatedAt, digest: MemoryDigest.sha256Hex(content), content: content
            )
        } catch {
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
            try await appState.performAdmin { client, config in
                try await client.createPluginMemory(config: config, target: target, content: content, id: nil)
            }
            await load(appState: appState)
            return true
        } catch let error as HermesError where Self.isPluginMissing(error) {
            proposeError = L10n.string("OneDay 插件未安装，无法新增记忆。")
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
        guard !proposing else { return false }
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
            try await appState.performAdmin { client, config in
                if entry.id.hasPrefix(Self.pluginIDPrefix) {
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
        } catch {
            proposeError = (error as? HermesError)?.userMessage ?? L10n.string("更新记忆失败，请稍后再试。")
            return false
        }
    }

    func proposeDelete(
        appState: AppState, entry: BridgeMemoryEntry
    ) async -> Bool {
        guard !proposing else { return false }
        proposing = true
        proposeError = nil
        defer { proposing = false }
        do {
            try await appState.performAdmin { client, config in
                if entry.id.hasPrefix(Self.pluginIDPrefix) {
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
        } catch {
            notesOnDelete = (error as? HermesError)?.userMessage ?? L10n.string("删除记忆失败，请稍后再试。")
            return false
        }
    }

    func clearDeleteNote() {
        notesOnDelete = nil
    }
}
