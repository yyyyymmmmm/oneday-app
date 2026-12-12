import Foundation
import OneDayCore
import SwiftUI

// MARK: - AppState 模型目录与默认模型管理领域（大厂模块化拆分）

extension AppState {
    // MARK: - 模型目录（0.2.2 获取制）

    /// §368 新鲜度门 TTL：300 秒。定档理由（§368.2）：
    /// 模型目录的变更源最窄——本机写全部走显式失效、
    /// 不靠 TTL 兜底；服务端侧变更低频且后果轻（目录
    /// 晚换新，顶栏回退链兜底、已选会话执行不受影响）。
    /// 仓内先例（身份 30s／伴生探测 60s／名单类 60s）
    /// 都是变更源更宽的面，不可比照短定
    static let modelCatalogTTL: TimeInterval = 300

    /// §368 目录失效：模型写路径的成功点与强制刷新
    /// 调用；只动取数时机，目录消费语义一字不变
    func invalidateModelCatalog() {
        modelCatalogEpoch += 1
        modelCatalogLoadedAt = nil
    }

/// §416 新鲜度普查豁免：§368 已是门同口径（TTL＋配置键＋只许成功落账＋写失效），判定与 epoch/单飞焊死且有专属钉测，机械替换无口径收益（判定表见 DESIGN §416）
    private var modelCatalogIsFresh: Bool {
        guard modelCatalogLoadedEpoch == modelCatalogEpoch,
              modelCatalogLoadedForConfig == config?.baseString,
              let modelCatalogLoadedAt
        else { return false }
        return Date().timeIntervalSince(modelCatalogLoadedAt)
            < Self.modelCatalogTTL
    }

    /// 冷口（§368）：新鲜即 0 请求返回；过期/配置键
    /// 变才起一轮；在飞则搭在飞的一轮
    func refreshModelCatalog() async {
        guard phase == .connected else { return }
        if modelCatalogIsFresh { return }
        await awaitOneModelCatalogLoad()
    }

    /// 强制口（§368）：手动刷新/测连通走它——先失效，
    /// 再确保「失效后的一轮」落地，不许被 TTL 吞、
    /// 也不许被失效前已在飞的旧轮冒充
    func refreshModelCatalogForced() async {
        guard phase == .connected else { return }
        invalidateModelCatalog()
        let target = modelCatalogEpoch
        while modelCatalogLoadedEpoch != target,
              modelCatalogAttemptEpoch < target {
            await awaitOneModelCatalogLoad()
            guard phase == .connected else { return }
        }
    }

    /// 起一轮（或搭在飞的一轮）并等它落地；落 stamp
    /// 只在本轮有应答时（成功口径见 fetchModelCatalog）
    private func awaitOneModelCatalogLoad() async {
        if let task = modelCatalogLoadTask {
            await task.value
            return
        }
        let epochAtStart = modelCatalogEpoch
        let keyAtStart = config?.baseString
        modelCatalogAttemptEpoch = epochAtStart
        let task = Task { @MainActor in
            let answered = await self.fetchModelCatalog()
            if answered {
                self.modelCatalogLoadedAt = Date()
                self.modelCatalogLoadedForConfig = keyAtStart
                self.modelCatalogLoadedEpoch = epochAtStart
            }
        }
        modelCatalogLoadTask = task
        await task.value
        modelCatalogLoadTask = nil
    }

    /// Profiles share the dashboard endpoint. Invalidate before fetching the new display flags.
    func refreshAfterProfileSwitch() {
        chatProcessVisibility = .init(showReasoning: false)
        invalidateModelCatalog()
        let owner = accountGeneration
        Task {
            if let task = modelCatalogLoadTask { await task.value }
            guard owner == accountGeneration else { return }
            await refreshModelCatalogForced()
        }
    }

    /// 刷新默认模型与可切换目录（0.2.4）：当前值来自
    /// /api/config；候选只来自上游（ModelCatalog 口径）：
    /// /api/model/options 优先，为空回落近 30 天用量 ∪
    /// 当前值。内置的代理别名只用于排除，不向独立 API 服务探测。
    /// §368：本函数只管取数与落值，新鲜度门/单飞在
    /// refreshModelCatalog 两口；返回本轮是否有应答
    /// （rawConfig 与 modelOptionsRaw 任一成功）——两
    /// 口全灭（离线）不落 stamp，下次触发照旧重试，
    /// 失败恢复与修前一致
    private func fetchModelCatalog() async -> Bool {
        let owner = accountGeneration
        let generation = modelCatalogEpoch
        var answered = false
        var registryEntries: [ProviderRegistry.Entry] = []
        let rawResult = try? await performAdmin { client, config in
            try await client.rawConfig(config: config)
        }
        guard owner == accountGeneration, generation == modelCatalogEpoch else { return false }
        if rawResult != nil { answered = true }
        if let raw = rawResult {
            updateDashboardCapabilities(raw["capabilities"])
            chatProcessVisibility = ChatProcessVisibility(config: raw)
            if let current = raw["model"]?.stringValue { defaultModel = current }
            // §119 未配模型判定输入：具名服务商的模型
            // 总数（读到配置才有值；未知时判定不报）
            let endpoints = try? await performAdmin { client, config in
                try await client.customEndpoints(config: config)
            }
            guard owner == accountGeneration, generation == modelCatalogEpoch else { return false }
            registryEntries = ProviderRegistry.entries(from: raw["providers"], endpoints: endpoints?.endpoints ?? [])
            providerModelTotal = registryEntries
                .reduce(0) { $0 + $1.models.count }
        }
        let aliases: Set<String> = ["hermes-agent"]
        gatewayAliases = aliases
        var options: [String] = []
        var optionsRoot: JSONValue?
        if let root = try? await performAdmin({ client, config in
            try await client.modelOptionsRaw(config: config)
        }) {
            answered = true
            optionsRoot = root
            options = ModelCatalog.extractModelIDs(from: root)
        }
        guard owner == accountGeneration, generation == modelCatalogEpoch else { return false }
        var usage: [String] = []
        if let analytics = try? await performAdmin({ client, config in
            try await client.modelAnalytics(config: config, days: 30)
        }) {
            usage = analytics.models.map(\.model)
        }
        guard owner == accountGeneration, generation == modelCatalogEpoch else { return false }
        let merged = ModelCatalog.candidates(
            options: options, usage: usage,
            current: defaultModel, gatewayAliases: aliases
        )
        if !merged.isEmpty {
            availableModels = merged
        }
        // §153 B1：顶栏全量分组同源重建（网关组回执
        // 分组＋注册表具名组）；拼装失败/全空不覆盖
        // 已有分组（离线保旧清单，与 availableModels
        // 同纪律）
        let groups = ChatModelGroups.build(
            optionsRoot: optionsRoot,
            providers: registryEntries,
            gatewayCandidates: merged,
            defaultModel: defaultModel,
            gatewayAliases: aliases
        )
        if !groups.isEmpty {
            // §158：隐藏名单过滤只作用于呈现清单——
            // chatModelGroups 本体保留全量（枢纽模型
            // 区/恢复名单/默认解析都要拿全量对账），
            // 选择器消费端过 Core visibleGroups；含默
            // 认的组结构上不许被滤掉（Core 闸）
            chatModelGroups = groups
            // §390 H9：会商组同轮追加——拉到 MoA 配置
            // 且有预设时在目录尾加「多模型会商」组
            // （逐请求 provider=moa）；拉不到/无预设
            // 就不加，不拖垮目录（同拼装失败不覆盖）
            if !isDemo {
                let moa = try? await performAdmin { client, config in
                    try await client.moaConfig(config: config)
                }
                guard owner == accountGeneration, generation == modelCatalogEpoch else { return false }
                if let moa, !moa.presets.isEmpty {
                    chatModelGroups = groups + [moa.pickerGroup()]
                }
            }
        }
        // §153 旧全局选择一次性迁移：chatModelID 旧值
        // 播种给主线会话键（升级不丢用户既有选择）；
        // 此后旧键只读不写
        if !isDemo, !legacyChatModelMigrated {
            legacyChatModelMigrated = true
            if let legacy = AppPreferences.legacyChatModelID,
               ChatModels.contains(legacy),
               sessionModelChoices[Self.sessionModelKey(
                   serverSessionID: nil, threadID: nil
               )] == nil {
                sessionModelChoices[Self.sessionModelKey(
                    serverSessionID: nil, threadID: nil
                )] = ChatModelChoice(
                    model: legacy, providerField: "custom"
                )
                persistSessionModelChoices()
            }
        }
        return answered
    }

    /// 切换服务端默认模型：读全量 config → 只改 model 键 →
    /// 整包写回（PUT /api/config 既有写接口，演示/单测验证，
    /// 不对生产执行）
    func setDefaultModel(_ model: String) async throws {
        // 写入校验（0.2.4）：不在上游候选集内的值一律拦截，
        // 不许把网关别名等非法值写进生产配置
        guard ModelCatalog.isWritable(model, candidates: availableModels) else {
            throw HermesError.modelNotUpstream(model)
        }
        var raw = try await performAdmin { client, config in
            try await client.rawConfig(config: config)
        }
        raw["model"] = .string(model)
        try await performAdmin { client, config in
            try await client.updateConfig(config: config, newConfig: raw)
        }
        defaultModel = model
        if !availableModels.contains(model) {
            availableModels.insert(model, at: 0)
        }
        // §368：写后失效——下次触发必真拉（新值已同步
        // 进内存，失效只影响取数时机）
        invalidateModelCatalog()
    }

    /// 设置页在本页内写回 config 后同步内存态（避免两处口径漂移）。
    /// 网关别名不回填候选（它不是可选的上游模型）。
    func noteDefaultModel(_ model: String) {
        defaultModel = model
        if !availableModels.contains(model), !gatewayAliases.contains(model) {
            availableModels.insert(model, at: 0)
        }
        // §368：本口是写回后的同步口（三处调用全为写
        // 后），同步内存态的同时失效目录新鲜度
        invalidateModelCatalog()
    }

    /// 拉配置摘要（总览旧路径，走统一通道）
    func configSummary() async throws -> ServerConfigSummary {
        try await performAdmin { client, config in
            try await client.configSummary(config: config)
        }
    }

}
