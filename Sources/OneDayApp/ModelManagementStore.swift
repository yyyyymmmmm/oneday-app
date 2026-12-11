import CryptoKit
import Foundation
import OneDayCore

/// 模型管理中枢（0.37.0 模型包）：模型页三层共用一个
/// 数据口——接入层（提供商名册＋网关渠道只读）、清单
/// 层（来源标注）、分配层（组合存取与激活）。写口纪
/// 律沿 ModelSettingsView 旧规：config 先读全量、只改
/// 目标键、整包写回，未知字段原样保留；提供商密钥先
/// 经 /api/env 落服务端、配置只存 key_env 引用，App
/// 本地永不留存密钥。
@MainActor
@Observable
final class ModelManagementStore {
    private var endpoints: [CustomModelEndpoint] = []
    private(set) var rawConfig: [String: JSONValue] = [:]
    /// §390：辅助端点贵模型待确认三元组（槽位＋服务商＋
    /// 模型）——用户再存一次同值即带确认重发
    var pendingAuxConfirm: (key: String, provider: String, model: String)?
    private var loadTask: Task<Void, Never>?
    var isLoading: Bool { loadTask != nil }
    private(set) var errorMessage: String?
    private(set) var accounts: [OAuthProviderItem]?
    private(set) var accountError: String?
    @ObservationIgnored private var accountsFreshness = FreshnessGate(ttl: FreshnessGate.standardListTTL)
    @ObservationIgnored private var latestAccountRead: UUID?
    var notice: String?

    // 预设（本地存储，第 5 项起）：comboDocument 是
    // PresetStore 本地文档的镜像，呈现只读本面
    private(set) var comboDocument: ModelComboDocument?

    // 辅助模型（§119）：自 rawConfig 派生的现行分配
    // 与两行 enabled 开关现值，load/写回后重算
    private(set) var auxAssignments: [String: AuxAssignment] = [:]
    private(set) var auxEnabled: [String: Bool] = [:]

    // 全局默认归属（§141）：自 /api/model/options 结构
    // 化回读派生——拍平 config 只给模型名、看不到
    // provider，默认在哪家只认这条回读；读不到时为
    // nil，呈现回落 §119 旧形态（主卡默认、无具名徽）
    private(set) var defaultAssignment: MainModelAssignment?

    private let presetStore = PresetStore()
    private let legacyComboReader = LegacyComboReader()

    // MARK: - 派生

    var currentModel: String? { rawConfig["model"]?.stringValue }

    var providers: [ProviderRegistry.Entry] {
        ProviderRegistry.entries(from: rawConfig["providers"], endpoints: endpoints)
    }

    /// 注册表里的网关具名条目（§141 服务端前置）：它
    /// 是主通道的具名身份、不是又一家服务商——卡面与
    /// 来源标注都并入默认服务商卡，不另立卡
    var gatewayEntry: ProviderRegistry.Entry? {
        providers.first {
            MainModelAssignment.isGatewayIdentity($0.name)
        }
    }

    /// 用户自建的服务商（卡面/标注/分配菜单枚举口径：
    /// 注册表全集减去网关具名条目）
    var userProviders: [ProviderRegistry.Entry] {
        providers.filter {
            !MainModelAssignment.isGatewayIdentity($0.name)
        }
    }

    /// 清单层：网关候选（AppState 管线）＋提供商直连
    /// 模型，来源标注、别名硬排除（Core 口径）
    func annotatedModels(appState: AppState) -> [AnnotatedModel] {
        ModelSourceAnnotation.annotate(
            gatewayCandidates: appState.availableModels,
            providers: userProviders,
            gatewayAliases: appState.gatewayAliases
        )
    }

    /// config 里实际存在的全部 aux 槽位键（编辑器据此
    /// 分常用/其他两组，不拿官方全量名单冒充本机现状）
    var presentAuxSlots: [String] {
        guard case .object(let aux) = rawConfig["auxiliary"] ?? .null
        else { return [] }
        return aux.keys.sorted()
    }

    // MARK: - 加载

    func loadAccounts(appState: AppState, force: Bool = false) async {
        let key = appState.config?.baseString
        guard force || !accountsFreshness.isFresh(configKey: key, now: .now) else { return }
        let generation = appState.accountGeneration
        let read = UUID()
        latestAccountRead = read
        func isCurrent() -> Bool {
            !Task.isCancelled && latestAccountRead == read
                && generation == appState.accountGeneration && key == appState.config?.baseString
        }
        do {
            let fetched: [OAuthProviderItem]
            if appState.isDemo {
                #if DEBUG
                let fixture = ProcessInfo.processInfo.environment["OD_TEST_OAUTH_PROVIDERS"] ?? "[]"
                fetched = try JSONDecoder().decode([OAuthProviderItem].self, from: Data(fixture.utf8))
                #else
                fetched = []
                #endif
            } else {
                fetched = try await appState.performAdmin { client, config in
                    try await client.oauthProviders(config: config)
                }
            }
            guard isCurrent() else { return }
            if accounts != fetched { accounts = fetched }
            accountError = nil
            accountsFreshness.stamp(configKey: key, now: .now)
        } catch {
            guard isCurrent() else { return }
            accountsFreshness.invalidate()
            accountError = error.localizedDescription
        }
    }

    /// Finish a read even if the navigation destination disappears. A forced
    /// refresh waits for the previous read, then fetches again after the write.
    func load(appState: AppState, forceCatalog: Bool = false) async {
        let config = appState.config
        let generation = appState.accountGeneration
        while let loadTask {
            await loadTask.value
            if !forceCatalog { return }
        }
        guard !Task.isCancelled, config == appState.config, generation == appState.accountGeneration else { return }
        let task = Task {
            defer { loadTask = nil }
            await readSettings(appState: appState, forceCatalog: forceCatalog)
        }
        loadTask = task
        await task.value
    }

    private func readSettings(appState: AppState, forceCatalog: Bool) async {
        let config = appState.config
        let generation = appState.accountGeneration
        func isCurrent() -> Bool {
            generation == appState.accountGeneration && config == appState.config
        }

        if appState.isDemo {
            if forceCatalog {
                await appState.refreshModelCatalogForced()
            } else {
                await appState.refreshModelCatalog()
            }
            guard isCurrent() else { return }
            if let model = appState.defaultModel {
                rawConfig["model"] = .string(model)
                defaultAssignment = MainModelAssignment(owner: .gateway, model: model)
            }
            await loadPresets(config: config, isCurrent: isCurrent)
            guard isCurrent() else { return }
            recomputeAux()
            return
        }
        do {
            let fetched = try await appState.performAdmin { client, config in
                try await client.rawConfig(config: config)
            }
            guard isCurrent() else { return }
            rawConfig = fetched
            let receipt = try? await appState.performAdmin { client, config in
                try await client.customEndpoints(config: config)
            }
            guard isCurrent() else { return }
            if let receipt {
                endpoints = receipt.endpoints
            }
            errorMessage = nil
        } catch {
            guard isCurrent(), !(error is CancellationError) else { return }
            errorMessage = (error as? HermesError)?.userMessage ?? L10n.string("配置没读出来，可能是网络或服务暂时没响应")
        }
        // §368：目录取数收口 AppState 新鲜度门——冷口
        // 在 TTL 内 0 请求；下拉刷新经 forceCatalog 走
        // 强制口必真拉
        if forceCatalog {
            await appState.refreshModelCatalogForced()
        } else {
            await appState.refreshModelCatalog()
        }
        guard isCurrent() else { return }
        if let config {
            let names = providers.map(\.name)
            let fetched = try? await appState.performAdmin {
                client, config in
                try await client.mainModelAssignment(
                    config: config, providerNames: names
                )
            }
            guard isCurrent() else { return }
            if let fetched {
                defaultAssignment = fetched
            }
        }
        await loadPresets(config: config, isCurrent: isCurrent)
        guard isCurrent() else { return }
        recomputeAux()
    }

    /// 预设加载（第 5 项起走本地）：已迁移直接读本地
    /// 文档；未迁移时做一次性迁移——最后读一次桥上
    /// 旧档、Core 稠密化（A 案填跟随）、对账后落本地
    /// 并置标记。旧档确认不存在（端点 404）按空文档
    /// 迁移；网络/鉴权类失败本轮不置标记、下次加载
    /// 再试，不拿空文档冒充迁完、丢了用户旧预设。
    private func loadPresets(config: ServerConfig?, isCurrent: () -> Bool) async {
        if presetStore.migrated {
            comboDocument = presetStore.document
            return
        }
        var legacy: ModelComboDocument?
        if let config {
            do {
                legacy = try await legacyComboReader.loadDocument(
                    config: config
                )
            } catch let error as OneDayBridgeError
            where error == .bridgeMissing {
                legacy = .empty
            } catch {
                legacy = nil
            }
        }
        guard isCurrent() else { return }
        guard let legacy else {
            comboDocument = presetStore.document
            return
        }
        let result = PresetMigration.migrate(legacy)
        let stamp = SharedFormatterPool.shared.formatISO8601()
        let report = "条数 \(result.report.comboCount)"
            + "／填跟随 \(result.report.filledCount)"
            + "／对账 \(result.report.isConsistent ? "一致" : "不一致")"
            + "／\(stamp)"
        presetStore.completeMigration(result.document, report: report)
        comboDocument = result.document
    }

    // MARK: - 默认模型（旧行为平移：候选校验＋写回）

    private(set) var pendingDefault: DefaultPickSelection?
    private var queuedDefault: DefaultPickSelection?

    /// 先更新勾选，同一时间只写一个默认值；快速连点时继续提交最后的选择。
    @discardableResult
    func selectDefault(_ selection: DefaultPickSelection, appState: AppState) -> Task<Void, Never>? {
        let alreadySaving = pendingDefault != nil
        pendingDefault = selection
        queuedDefault = selection
        guard !alreadySaving else { return nil }
        let account = appState.accountGeneration
        return Task {
            defer {
                queuedDefault = nil
                pendingDefault = nil
            }
            while let next = queuedDefault, account == appState.accountGeneration {
                queuedDefault = nil
                switch next {
                case .gateway(let model):
                    switch defaultAssignment?.owner {
                    case .named, .other:
                        await setDefaultViaGateway(model: model, appState: appState)
                    case .gateway, .unknown, nil:
                        await setDefaultModel(model, appState: appState)
                    }
                case .builtin(let slug, let model):
                    await assignDefault(provider: slug, model: model, appState: appState)
                case .provider(let entry, let model):
                    await setDefaultModel(provider: entry, model: model, appState: appState)
                }
            }
        }
    }

    func setDefaultModel(_ model: String, appState: AppState) async {
        guard ModelCatalog.isWritable(
            model, candidates: appState.availableModels
        ) else {
            notice = HermesError.modelNotUpstream(model).userMessage
            return
        }
        do {
            try await writeBack(appState: appState) { $0["model"] = .string(model) }
            defaultAssignment = MainModelAssignment(owner: .gateway, model: model)
            appState.noteDefaultModel(model)
        } catch {
            notice = (error as? HermesError)?.userMessage ?? L10n.string("切换失败，请稍后再试。")
        }
    }

    func setDefaultModel(provider entry: ProviderRegistry.Entry, model: String, appState: AppState) async {
        guard let url = entry.baseURL else { return }
        do {
            let saved = try await appState.performAdmin { client, config in
                try await client.upsertCustomEndpoint(config: config, id: entry.id, name: entry.displayName,
                    baseURL: url, apiKey: nil, model: model, models: entry.models, discoverModels: entry.discoverModels, makeDefault: true)
            }
            guard saved.endpoints.contains(where: { $0.id == entry.id && $0.isCurrent }) else {
                throw HermesError.decodingFailed(endpoint: L10n.string("默认模型切换"))
            }
            appState.noteDefaultModel(model)
            await load(appState: appState, forceCatalog: true)
        } catch { notice = (error as? HermesError)?.userMessage ?? error.localizedDescription }
    }

    private func assignDefault(provider: String, model: String, appState: AppState) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.setMainModel(config: config, provider: provider, model: model)
            }
            appState.noteDefaultModel(model)
            await load(appState: appState, forceCatalog: true)
        } catch { notice = (error as? HermesError)?.userMessage ?? error.localizedDescription }
    }

    /// 默认在具名服务商时，从主卡把默认切回网关：
    /// 以注册表里的 Gateway 具名条目为指派目标（与
    /// 具名卡同一条 /api/model/set 写路，双向互切）；
    /// 服务器没登记该条目时如实说明，不拿改名写回
    /// 冒充切回（provider 不动、路其实没换）
    func setDefaultViaGateway(model: String, appState: AppState) async {
        guard let gateway = gatewayEntry else {
            notice = L10n.string("这台服务器还没登记网关服务商，暂时切不回默认服务商。")
            return
        }
        await setDefaultModel(
            provider: gateway, model: model, appState: appState
        )
    }

    // MARK: - 提供商（接入层）

    /// 探针：拉对方模型列表（添加表单的连通性检查，
    /// 密钥只过手不留存）
    func probeProviderModels(baseURL: String, apiKey: String, appState: AppState) async throws -> [String] {
        let result = try await appState.performAdmin { client, config in
            try await client.validateCustomEndpoint(config: config, baseURL: baseURL, apiKey: apiKey, model: nil)
        }
        guard result.ok else { throw HermesError.unreachable(result.message) }
        return result.models
    }

    /// Hermes normalizes new non-ASCII IDs to "custom". Keep the display name
    /// and use a deterministic ASCII ID so retries target the same connection.
    static func newEndpointID(_ name: String) -> String {
        let slug = MainModelAssignment.slug(forProviderName: name)
        if !slug.isEmpty && slug.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
            && slug.first != "-" && slug.last != "-" { return slug }
        return "oneday-" + SHA256.hash(data: Data(name.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    func addProvider(name: String, baseURL: String, apiKey: String, models: [String], makeDefault: Bool = false, appState: AppState) async -> Bool {
        let id = Self.newEndpointID(name)
        guard !providers.contains(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) else {
            notice = L10n.string("已经有一家同名的服务商了，换个名字。")
            return false
        }
        return await saveConnection(id: id, name: name, baseURL: baseURL, key: apiKey,
                                    previous: [], models: models, makeDefault: makeDefault, appState: appState)
    }

    private func saveConnection(id: String, name: String, baseURL: String, key: String?,
                                previous: [String], models: [String], discoverModels: Bool = true,
                                makeDefault: Bool = false, appState: AppState) async -> Bool {
        guard let primary = models.first else {
            notice = ProviderRegistry.DraftProblem.noModels.message
            return false
        }
        do {
            let result = try await appState.performAdmin { client, config in
                try await client.upsertCustomEndpoint(config: config, id: id, name: name, baseURL: baseURL,
                    apiKey: key, model: primary, models: models, discoverModels: discoverModels, makeDefault: makeDefault)
            }
            guard let saved = result.endpoints.first(where: { $0.id == id }) else {
                throw HermesError.decodingFailed(endpoint: L10n.string("保存自定义地址"))
            }
            // Hermes 0.23 merges model metadata. Prune only explicitly removed IDs.
            let removed = Set(previous).subtracting(models).intersection(saved.models)
            if !removed.isEmpty {
                try await writeBack(appState: appState) { config in
                    guard case .object(var providers) = config["providers"],
                          case .object(var entry) = providers[id] else { return }
                    switch entry["models"] {
                    case .object(let rows): entry["models"] = .object(rows.filter { !removed.contains($0.key) })
                    case .array(let rows): entry["models"] = .array(rows.filter { !removed.contains($0.stringValue ?? "") })
                    default: return
                    }
                    providers[id] = .object(entry)
                    config["providers"] = .object(providers)
                }
            }
            await load(appState: appState, forceCatalog: true)
            return true
        } catch {
            notice = (error as? HermesError)?.userMessage ?? error.localizedDescription
            return false
        }
    }

    /// 删除服务商：先查引用——有辅助模型或预设还指着
    /// 它就拦下并点名（§119 报告 3.1），不许删出悬空
    /// 引用；无引用才摘条目＋删 env 钥（删钥失败不回
    /// 滚条目删除——孤儿钥在服务端 env 里无引用、不生
    /// 效，notice 如实带一句）
    func deleteProvider(_ entry: ProviderRegistry.Entry, appState: AppState) async {
        let references = providerReferences(entry.name)
        if !references.isEmpty {
            notice = L10n.format(
                "「%@」正被这些地方用着：%@。先去改掉，再回来删。",
                entry.name, references.joined(separator: "、")
            )
            return
        }
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteCustomEndpoint(config: config, endpointID: entry.id)
            }
            await load(appState: appState, forceCatalog: true)
            notice = L10n.format("服务商 %@ 已删除。", entry.displayName)
        } catch { notice = (error as? HermesError)?.userMessage ?? error.localizedDescription }
    }

    // MARK: - 组合（分配层）

    /// 保存一套组合（新建/编辑同口：按 id 替换或追加；
    /// 第 5 项起落本地 PresetStore，不再写服务端）
    func saveCombo(_ combo: ModelCombo, appState: AppState) async -> Bool {
        var document = comboDocument ?? presetStore.document
        if let index = document.combos.firstIndex(where: { $0.id == combo.id }) {
            document.combos[index] = combo
        } else {
            document.combos.append(combo)
        }
        presetStore.replace(document)
        comboDocument = document
        notice = L10n.format("预设「%@」已保存。", combo.name)
        return true
    }

    func deleteCombo(_ combo: ModelCombo, appState: AppState) async {
        var document = comboDocument ?? presetStore.document
        document.combos.removeAll { $0.id == combo.id }
        if document.activeComboID == combo.id {
            document.activeComboID = nil
        }
        presetStore.replace(document)
        comboDocument = document
        notice = L10n.format("预设「%@」已删除。", combo.name)
    }

    /// 把当前设置存为一份预设（§119 快照口径：默认
    /// 模型＋全部用途的整套分配，跟随项也显式记下；
    /// 用户点名保存、可删改，不称推荐）
    func saveCurrentAsPreset(appState: AppState) async {
        let preset = PresetSnapshot.capture(
            config: rawConfig,
            namedProviders: providers.map(\.name),
            id: UUID().uuidString, name: L10n.string("当前配置"),
            updatedAt: Date().timeIntervalSince1970
        )
        await saveCombo(preset, appState: appState)
    }

    /// 激活：读最新 config → Core 拼装 → 整包写回 →
    /// meta 标记激活。主模型若不在网关候选内（直连专
    /// 属模型）拦下不写——全局默认只有名字没有路，
    /// 写了也是坏的，如实说明。
    func activateCombo(_ combo: ModelCombo, appState: AppState) async {
        if let mainModel = combo.mainModel,
           !ModelCatalog.isWritable(mainModel, candidates: appState.availableModels) {
            notice = L10n.format("这套预设的主模型 %@ 不在网关可用的模型里，没法设为全局默认；先在编辑里换一个，或在辅助模型里给某个用途指定它。", mainModel)
            return
        }
        do {
            let fresh = try await appState.performAdmin { client, config in
                try await client.rawConfig(config: config)
            }
            let mutated = ComboActivation.apply(combo, to: fresh)
            try await appState.performAdmin { client, config in
                try await client.updateConfig(config: config, newConfig: mutated)
            }
            rawConfig = mutated
            if let mainModel = combo.mainModel {
                appState.noteDefaultModel(mainModel)
            }
            var document = comboDocument ?? presetStore.document
            document.activeComboID = combo.id
            presetStore.replace(document)
            comboDocument = document
            notice = L10n.format("预设「%@」已启用。辅助模型若没立刻变，随服务下次重启生效。", combo.name)
        } catch {
            notice = (error as? HermesError)?.userMessage ?? L10n.string("启用失败，请稍后再试。")
        }
    }

    // MARK: - 写回底座（先读全量在本 store 的 rawConfig
    // 上改、整包写回；与旧页同纪律）

    private func writeBack(
        appState: AppState,
        _ mutate: (inout [String: JSONValue]) -> Void
    ) async throws {
        var updated = try await appState.performAdmin { client, config in
            try await client.rawConfig(config: config)
        }
        let previousProviders = updated["providers"]
        mutate(&updated)
        try await appState.performAdmin { client, config in
            try await client.updateConfig(config: config, newConfig: updated)
        }
        rawConfig = updated
        // §368：config 写成功即失效目录（服务商增删/
        // 辅助分配都经此底座，目录分组随注册表变）
        if previousProviders != updated["providers"] {
            await appState.refreshModelCatalogForced()
        } else {
            appState.invalidateModelCatalog()
        }
    }
}

// MARK: - §119 简化形态（服务商卡面＋辅助模型）

extension ModelManagementStore {

    /// 辅助面派生态重算（呈现只读本表，不各行现算）
    func recomputeAux() {
        let names = providers.map(\.name)
        auxAssignments = AuxAssignments.allAssignments(
            in: rawConfig, namedProviders: names
        )
        var enabled: [String: Bool] = [:]
        for slot in AuxSlotCatalog.all where slot.hasEnabledSwitch {
            enabled[slot.key] = AuxAssignments.enabled(
                in: rawConfig, slot: slot.key
            )
        }
        auxEnabled = enabled
    }

    /// 当前启用的预设是否含 MoA 分配（MoA 行显隐）
    var activePresetUsesMoA: Bool {
        guard let document = comboDocument,
              let active = document.combos.first(where: {
                  $0.id == document.activeComboID
              })
        else { return false }
        return PresetSnapshot.usesMoA(active)
    }

    /// 保存一行辅助分配（§390 H9 对齐，取代 §119 写路）：
    /// provider/model 改走 Hermes 本体专用端点
    /// POST /api/model/set（scope=auxiliary，与网页端同
    /// 一写口；§119「不给伴生加新端点」是伴生口径、本体
    /// 专用端点不在此列）；写后以 GET /api/model
    /// /auxiliary 回读该行对账，本地 rawConfig 只做镜像
    /// 同步、不再发第二次网络写。贵模型未确认时端点回
    /// confirm_required——原话提示、再存一次同值即确认。
    /// enabled 开关端点无此字段，仍走 config 写回（两
    /// 个带开关的槽才走这条罕见路径，且写在端点写之前、
    /// 端点是 provider/model 的最后写者，不互相覆盖）
    func saveAux(
        slot key: String, assignment: AuxAssignment,
        enabled: Bool?, appState: AppState
    ) async {
        let staged = AuxAssignments.applying(
            assignment, enabled: enabled, slot: key, to: rawConfig
        )
        let choice = assignment.slotChoice
        let confirming = pendingAuxConfirm.map {
            $0.key == key && $0.provider == choice.provider
                && $0.model == choice.model
        } ?? false
        do {
            if enabled != nil {
                try await writeBack(appState: appState) { config in
                    config["auxiliary"] = staged["auxiliary"]
                }
            }
            let receipt = try await appState.performAdmin { client, config in
                try await client.setModelAssignment(
                    config: config, scope: "auxiliary", task: key,
                    provider: choice.provider, model: choice.model,
                    confirmExpensive: confirming
                )
            }
            if receipt.confirmRequired {
                pendingAuxConfirm = (
                    key: key, provider: choice.provider, model: choice.model
                )
                notice = (receipt.confirmMessage ?? L10n.string("这个模型比较贵。"))
                    + L10n.string("确认要用，再点一次保存。")
                return
            }
            pendingAuxConfirm = nil
            let page = try await appState.performAdmin { client, config in
                try await client.auxiliaryTasks(config: config)
            }
            // 本地镜像同步（端点已写服务端 config 同一
            // 文件；这里只让呈现层跟上，不发第二次写）
            rawConfig = staged
            recomputeAux()
            let readBack = page.tasks.first { $0.task == key }?
                .assignment(namedProviders: providers.map(\.name))
            if readBack == assignment {
                notice = L10n.string("已保存，新会话起生效。")
            } else {
                notice = L10n.string("服务端受理了保存，但重新读取后对不上，先按服务端原样显示。")
            }
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? L10n.string("保存失败，请稍后再试。")
        }
    }

    /// 谁在引用这家服务商：现行辅助分配（扫 config
    /// auxiliary 原始 provider 值，含注册表外用途）＋
    /// 已存预设。删卡前点名用
    func providerReferences(_ name: String) -> [String] {
        var out: [String] = []
        if case .object(let aux) = rawConfig["auxiliary"] ?? .null {
            for (key, value) in aux {
                guard case .object(let slotObject) = value,
                      slotObject["provider"]?.stringValue == name
                else { continue }
                out.append(L10n.format(
                    "辅助模型 · %@", AuxSlotCatalog.title(forKey: key)
                ))
            }
        }
        for combo in comboDocument?.combos ?? []
        where combo.aux.values.contains(where: { $0.provider == name }) {
            out.append(L10n.format("预设「%@」", combo.name))
        }
        return out.sorted()
    }

    // MARK: 测连接（三态；密钥经 reveal 只过手不留存）

    func testConnection(
        entry: ProviderRegistry.Entry, appState: AppState
    ) async -> ProviderConnectionOutcome {
        await fetchRefreshedModels(entry: entry, appState: appState).outcome
    }

    /// 默认服务商（主通道）测连接：以目录刷新结果
    /// 为准——读到清单即连通
    func testMainEndpoint(
        appState: AppState
    ) async -> ProviderConnectionOutcome {
        // §368：测连通以目录刷新结果为准，走强制口——
        // 被 TTL 吞了就是拿旧清单冒充连通
        await appState.refreshModelCatalogForced()
        return appState.availableModels.isEmpty
            ? .failed(message: L10n.string("没能读到网关的模型清单，检查网络与登录状态后再试。"))
            : .connected(modelCount: appState.availableModels.count)
    }

    // MARK: 清单刷新（先报差异，确认后才写）

    /// 拉新清单但不落盘：回结局＋新清单（连通时）
    func fetchRefreshedModels(
        entry: ProviderRegistry.Entry, appState: AppState
    ) async -> (outcome: ProviderConnectionOutcome, models: [String]?) {
        guard let baseURL = entry.baseURL, !baseURL.isEmpty else {
            return (.failed(message: L10n.string("这家服务商还没填接口地址。")), nil)
        }
        do {
            var key = ""
            if let keyEnv = entry.keyEnv, !keyEnv.isEmpty {
                key = try await appState.performAdmin { client, config in
                    try await client.revealEnvVar(config: config, key: keyEnv)
                }
            }
            let models = try await probeProviderModels(baseURL: baseURL, apiKey: key, appState: appState)
            return (.connected(modelCount: models.count), models)
        } catch let error as ProviderProbeClient.ProbeFailure {
            let outcome = error.connectionOutcome
            return (outcome, nil)
        } catch HermesError.demoLimitReached {
            return (.failed(message: HermesError.demoLimitReached.userMessage), nil)
        } catch {
            return (.failed(message: L10n.string("拉取没能完成，请稍后再试。")), nil)
        }
    }

    private func stashKey(for providerName: String) -> String {
        "providerPrevModels.\(providerName)"
    }

    /// 上一份清单（本机存模型名清单，非敏感；刷新
    /// 落盘时暂存，供「恢复上一份」）
    func previousModels(for entry: ProviderRegistry.Entry) -> [String]? {
        guard let data = ScopedUserDefaults.shared.data(
            forKey: stashKey(for: entry.name)
        ),
        let models = try? JSONDecoder().decode([String].self, from: data),
        models != entry.models
        else { return nil }
        return models
    }

    /// 确认后落盘新清单：先把现清单暂存为「上一份」
    func applyRefreshedModels(
        entry: ProviderRegistry.Entry, models: [String],
        appState: AppState
    ) async {
        if let data = try? JSONEncoder().encode(entry.models) {
            ScopedUserDefaults.shared.set(
                data, forKey: stashKey(for: entry.name)
            )
        }
        var updated = entry
        updated.models = models
        do {
            try await writeProviderEntry(updated, appState: appState)
            notice = L10n.format("「%@」的模型清单已更新，共 %lld 个。", entry.name, models.count)
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? L10n.string("清单没能保存，请稍后再试。")
        }
    }

    /// 恢复上一份清单（与现清单互换，恢复本身可再撤）
    func restorePreviousModels(
        entry: ProviderRegistry.Entry, appState: AppState
    ) async {
        guard let previous = previousModels(for: entry) else { return }
        if let data = try? JSONEncoder().encode(entry.models) {
            ScopedUserDefaults.shared.set(
                data, forKey: stashKey(for: entry.name)
            )
        }
        var updated = entry
        updated.models = previous
        do {
            try await writeProviderEntry(updated, appState: appState)
            notice = L10n.format("「%@」的模型清单已恢复到上一份，共 %lld 个。", entry.name, previous.count)
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? L10n.string("恢复没能保存，请稍后再试。")
        }
    }

    // MARK: 编辑服务商

    func updateProvider(entry: ProviderRegistry.Entry, baseURL: String, newKey: String,
                        models: [String], appState: AppState) async -> Bool {
        await saveConnection(id: entry.id, name: entry.displayName, baseURL: baseURL,
                             key: newKey.isEmpty ? nil : newKey, previous: entry.models,
                             models: models, discoverModels: entry.discoverModels, appState: appState)
    }

    private func writeProviderEntry(_ entry: ProviderRegistry.Entry, appState: AppState) async throws {
        guard let old = providers.first(where: { $0.id == entry.id }), let url = entry.baseURL else {
            throw HermesError.modelNotUpstream(entry.name)
        }
        let saved = await updateProvider(entry: old, baseURL: url, newKey: "", models: entry.models, appState: appState)
        if !saved { throw HermesError.unreachable(notice ?? L10n.string("清单没能保存，请稍后再试。")) }
    }
}
