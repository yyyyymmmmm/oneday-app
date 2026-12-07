import Foundation
import OneDayCore
#if canImport(EventSource)
import EventSource
#endif

/// Hermes 服务端对接协议：连接页三步探活、总览与聊天走对话面，
/// 智能体/设置的总览外全部功能走 Dashboard 管理面（/api/*，
/// 会话 cookie 鉴权，401 由 AppState 自动重登兜底）。
/// 接口路径与请求体口径全部对 docs/hermes-0.23.0-openapi.json
/// 与 2026-11-08 GET 实测结构（见 docs/API-SURFACE.md）。
///
/// 【C-13 冻结·改本协议前必读】Demo 侧接口面已冻结
/// （overcomplexity-audit-20261114 C-13＋demo-surface-
/// freeze-20261111）：给本协议新增方法时，DemoHermes-
/// Client 只许加一行 `throw HermesError.demoLimitReached`
/// 桩（流式口许返回即时空流），不许再写种子实现——种子
/// 面以 2026-11-11 冻结清单为限，扩大须施工单点名；
/// 新增桥 Client 一律不建 Demo 对应物。
protocol HermesClientProtocol: Sendable {
    func activityRuns(config: ServerConfig, apiKey: String, cursor: String?) async throws -> ActivityRunPage
    func activityRunDetail(config: ServerConfig, apiKey: String, runID: String) async throws -> ActivityRunDetail

    /// 探活一：GET /health（免鉴权）
    func health(config: ServerConfig) async throws -> HealthResponse
    /// 探活二：POST /api/companion/web-login 验面板密码
    /// 拿会话 cookie（§244 一把密码统一：走伴生登录桥，
    /// 与网页端/伴生面板同一把用户密码；cookie 由
    /// URLSession 共享存储持有，本方法只判成败）
    func login(config: ServerConfig, username: String, password: String) async throws
    /// 密码登录并抽 AT/RT（新本体密码管全部）；旧服/
    /// 假客户端回 nil，调用方再按 capabilities 分流。
    func loginPasswordSession(
        config: ServerConfig, username: String, password: String
    ) async throws -> PasswordSessionTokens?
    func refreshPasswordSession(
        config: ServerConfig, tokens: PasswordSessionTokens
    ) async throws -> PasswordSessionTokens
    func logoutPasswordSession(
        config: ServerConfig, tokens: PasswordSessionTokens?, pushInstallation: UUID?
    ) async
    func currentPasswordSession(
        config: ServerConfig
    ) -> PasswordSessionTokens?
    /// GET /api/status（免登录）
    func status(config: ServerConfig) async throws -> ServerStatus
    /// GET /api/hermes/update/check（需会话）：自更新
    /// 感知只读切片（DESIGN §360，台账 36 案 A）；本
    /// 部署恒走 managed-runtime 分支，执行腿不做
    func updateCheck(config: ServerConfig) async throws -> UpdateCheckResponse
    /// GET /api/hermes/update/receipt（需会话）：无更
    /// 新运行记录时服务端回 404 → 抛
    /// UpdateReceiptError.absent（专属空态，不走通用
    /// 失败面，DESIGN §360）
    func updateReceipt(config: ServerConfig) async throws -> UpdateReceiptResponse
    /// GET /api/config（需会话；401 由调用方走重登重试）
    func configSummary(config: ServerConfig) async throws -> ServerConfigSummary
    /// 探活三：GET /v1/models（Bearer API 密钥），返回模型 id 列表
    func models(config: ServerConfig, apiKey: String) async throws -> [String]
    /// GET /v1/capabilities（Bearer）：能力发现正源
    /// ——静态旗标＋端点表（部署包补丁能力不在广告
    /// 内，靠下方探针补齐；DESIGN §357 连接自检）
    func capabilities(
        config: ServerConfig, apiKey: String
    ) async throws -> CapabilitiesResponse
    /// Dashboard 当前配置和原生 schema 提供设置行的生效值与可选项。
    func settingsRegistry(config: ServerConfig) async throws -> SettingsRegistryResponse
    /// GET /health/detailed（Bearer）：深度健康——
    /// readiness 逐项检查＋网关/平台/今日指标
    func healthDetailed(
        config: ServerConfig, apiKey: String
    ) async throws -> HealthDetailedResponse
    /// POST /v1/chat/completions 流式：逐段产出通道事件
    /// （正文增量／思考增量分开，0.5.1 §32）
    /// sessionID（0.21.0）：非 nil 时带 X-Hermes-Session-Id
    /// 头走会话模式（服务端持上下文、只发本轮新消息）。
    /// 0.27.0：ChatView 发送恒带会话头（未链接先链接、
    /// 失败整轮不发）；nil 只剩升级前旧待恢复账的兜底
    /// 路径，且恢复链已改判为带头重发或不发，不再产生
    /// 新的无头发送
    func chatStream(
        config: ServerConfig, apiKey: String, model: String, messages: [ChatMessage],
        sessionID: String?
    ) -> AsyncThrowingStream<ChatStreamEvent, Error>

    // MARK: 任务制生成（/v1/runs，0.31.0）

    /// POST /v1/runs：提交一轮生成、立即返回 run_id
    /// （生成与连接分家——提交成功后生成在服务端独
    /// 立跑完，断线不取消）。sessionID 绑定既有服务
    /// 端会话（历史以 state.db 为准）；idempotencyKey
    /// 为本轮提交的幂等键（同 key＋同体重复提交＝重
    /// 演原 run，不双跑）。instructions（带外通道，
    /// 2026-12-02）：本轮系统级指令——服务端作
    /// ephemeral_system_prompt 在 API 时拼进系统提
    /// 示、不落会话存档；本机实时上下文块走此字段，
    /// 正文 input 只留用户原话
    func submitRun(
        config: ServerConfig, apiKey: String, sessionID: String,
        input: RunInput, model: String, provider: String?,
        idempotencyKey: String, instructions: String?,
        busyMode: BusyInputMode?
    ) async throws -> RunSubmitResponse
    /// GET /v1/runs/{id}：run 状态轮询（终态带 out-
    /// put 全文）；404（记录过期/不存在）返回 nil，
    /// 由调用方转 transcript 定性
    func runStatus(
        config: ServerConfig, apiKey: String, runID: String
    ) async throws -> RunStatusResponse?
    /// GET /v1/runs/{id}/events：结构化事件流（可按
    /// lastSeq 重挂回放）。流自然结束/断开只 finish
    /// 不抛错——「没看到终态」与「轮次失败」是两回
    /// 事，定性归状态机＋status/transcript 对账。
    /// onEnd 报告缓冲 404／正常收尾／断线，供对账换快照。
    func runEvents(
        config: ServerConfig, apiKey: String, runID: String,
        lastSeq: Int,
        onEnd: (@Sendable (RunEventsEndReason) -> Void)?
    ) -> AsyncStream<RunEventEnvelope>
    /// POST /v1/runs/{id}/stop：真取消（服务端对本
    /// run 的 agent 发 hard interrupt，终态 cance-
    /// lled；与旧 chat 通道「断流假取消」本质不同）
    func stopRun(
        config: ServerConfig, apiKey: String, runID: String
    ) async throws
    /// POST /v1/runs/{id}/steer：向运行中的轮次注入纠偏指令
    func steerRun(
        config: ServerConfig, apiKey: String, runID: String, input: String
    ) async throws -> RunSteerReceipt
    /// POST /v1/runs/{id}/approval：响应运行中等待审批的工具请求（once/session/always/deny）
    func respondRunApproval(
        config: ServerConfig, apiKey: String, runID: String,
        requestID: String?, choice: String, executionGeneration: Int?
    ) async throws
    /// POST /v1/runs/{id}/clarify：回答运行中等待澄清的问题
    func respondRunClarify(
        config: ServerConfig, apiKey: String, runID: String,
        requestID: String, answer: String, executionGeneration: Int?
    ) async throws
    /// POST /v1/runs/{id}/client-tool：回客户端工具
    /// 请求的结果（客户端工具协议，设计稿 §1.2）——
    /// body 键集合严格等于 {request_id, execution_
    /// generation, result} 或 {request_id, execution_
    /// generation, error}，二者恰带其一。结果只进
    /// tool result，不走发送通道
    func respondRunClientTool(
        config: ServerConfig, apiKey: String, runID: String,
        requestID: String, executionGeneration: Int?,
        result: [String: JSONValue]?, error: String?
    ) async throws
    /// 分支克隆：Dashboard 读消息 + import 新会话（cookie）。
    /// 不走网关 `POST …/fork`（公网常 404）。
    func forkServerSession(
        config: ServerConfig, apiKey: String, id: String, title: String?
    ) async throws -> ServerSession
    /// POST /v1/diagnostics/crash-reports：批量上报本地崩溃诊断
    func uploadCrashReports(
        config: ServerConfig, apiKey: String, reports: [CrashReportRecord]
    ) async throws -> CrashReportsUploadReceipt
    /// GET /v1/diagnostics/crash-reports：回读服务端已上报崩溃列表
    func listServerCrashReports(
        config: ServerConfig, apiKey: String, limit: Int
    ) async throws -> [ServerCrashReportItem]
    /// GET /v1/memory/layers：获取四层记忆清单
    func memoryLayers(
        config: ServerConfig, apiKey: String
    ) async throws -> [MemoryLayerSummary]
    /// GET /v1/memory/search：跨层混合/语义检索记忆
    func searchLayeredMemory(
        config: ServerConfig, apiKey: String, query: String,
        limit: Int, mode: String
    ) async throws -> [MemorySearchHit]
    /// GET /v1/memory/insights：获取 ExpeL 洞察台账
    func memoryInsights(
        config: ServerConfig, apiKey: String
    ) async throws -> [MemoryInsightItem]
    /// 清除某服务器的全部会话 cookie（断开连接时调用）
    func clearCookies(config: ServerConfig)

    // MARK: 管理面（里程碑 2，IA v3）

    /// GET /api/memory
    func memoryStatus(config: ServerConfig) async throws -> MemoryStatus
    /// PUT /api/memory/provider {provider}
    func setMemoryProvider(config: ServerConfig, name: String) async throws
    /// GET /api/memory/providers/{name}/config
    func memoryProviderConfig(config: ServerConfig, name: String) async throws -> MemoryProviderConfig
    /// PUT /api/memory/providers/{name}/config {values}
    func updateMemoryProviderConfig(
        config: ServerConfig, name: String, values: [String: JSONValue]
    ) async throws
    /// POST /api/memory/reset {target}
    func resetMemory(config: ServerConfig, target: String) async throws

    /// GET /api/learning/graph（台账 164）：学到的
    /// 技能＋记忆块图谱（记忆真源在服务端，本面只
    /// 读呈现、写走 node 三口，不建本地第二真源）
    func createLearningMemory(config: ServerConfig, target: MemoryTarget, content: String) async throws
    func learningGraph(config: ServerConfig) async throws -> LearningGraph
    /// GET /api/learning/node?id=（台账 164）：节点
    /// 全文（编辑预填）；形态未钉死、宽容提取
    func learningNode(
        config: ServerConfig, id: String
    ) async throws -> LearningNodeContent
    /// PUT /api/learning/node {id, content}（台账
    /// 164）：改写节点全文（技能＝SKILL.md、记忆＝
    /// 记忆块）
    func updateLearningNode(
        config: ServerConfig, id: String, content: String
    ) async throws
    /// DELETE /api/learning/node {id}（台账 164）：
    /// 技能归档（可恢复）、记忆删除（不可恢复）——
    /// 服务端语义，呈现层确认文案据 kind 分流
    func deleteLearningNode(config: ServerConfig, id: String) async throws

    /// GET /api/skills（裸数组）
    func skills(config: ServerConfig) async throws -> [SkillItem]
    /// GET /api/skills/content?name=
    func skillContent(config: ServerConfig, name: String) async throws -> SkillContent
    /// PUT /api/skills/content {name, content}
    func updateSkillContent(config: ServerConfig, name: String, content: String) async throws
    /// PUT /api/skills/toggle {name, enabled}
    func toggleSkill(config: ServerConfig, name: String, enabled: Bool) async throws
    /// PUT /api/skills/lock {name, locked}
    func lockSkill(config: ServerConfig, name: String, locked: Bool) async throws
    /// POST /api/skills {name, content, category?}（Hermes v0.23.0 新建技能）
    func createSkill(config: ServerConfig, name: String, content: String, category: String?) async throws

    /// GET /api/skills/hub/sources（P10）——本部署实测
    /// 服务端抓注册表超时，调用方须容忍长耗时与失败
    func skillHubSources(config: ServerConfig) async throws -> [HubSource]
    /// GET /api/skills/hub/search?q=&source=&limit=
    func skillHubSearch(
        config: ServerConfig, query: String, source: String?
    ) async throws -> [HubSkill]
    /// GET /api/skills/hub/preview?identifier=
    func skillHubPreview(
        config: ServerConfig, identifier: String
    ) async throws -> HubPreview
    /// POST /api/skills/hub/install {identifier}（服务端
    /// 后台执行，落定靠回读技能列表对账，不认回执即成功）
    func skillHubInstall(config: ServerConfig, identifier: String) async throws
    /// POST /api/skills/hub/uninstall {name}
    func skillHubUninstall(config: ServerConfig, name: String) async throws

    /// GET /api/cron/jobs（裸数组）
    func cronJobs(config: ServerConfig) async throws -> [CronJob]
    /// POST /api/cron/jobs（schedule 传字符串表达式）
    func createCronJob(
        config: ServerConfig, name: String?, prompt: String, schedule: String, deliver: String?
    ) async throws -> CronJob
    /// PUT /api/cron/jobs/{id} {updates}
    func updateCronJob(config: ServerConfig, id: String, updates: [String: JSONValue]) async throws
    /// DELETE /api/cron/jobs/{id}
    func deleteCronJob(config: ServerConfig, id: String) async throws
    /// POST /api/cron/jobs/{id}/pause
    func pauseCronJob(config: ServerConfig, id: String) async throws
    /// POST /api/cron/jobs/{id}/resume
    func resumeCronJob(config: ServerConfig, id: String) async throws
    /// POST /api/cron/jobs/{id}/trigger（服务端同步等任务跑完，
    /// 官方桌面端为此单独放宽到 24h；App 侧放宽到 10 分钟）
    func triggerCronJob(config: ServerConfig, id: String) async throws
    /// POST /api/cron/jobs/{id}/cancel（取消正在执行的定时任务）
    func cancelCronJob(config: ServerConfig, id: String) async throws
    /// GET /api/cron/jobs/{id}/runs?limit=（{"runs": [会话同构行]}）
    func cronRuns(config: ServerConfig, id: String, limit: Int) async throws -> [ServerSession]
    /// GET /api/cron/blueprints（§388 H6；服务端单源目录，
    /// 内置＋插件蓝图，条目即表单模式）
    func cronBlueprints(config: ServerConfig) async throws -> [CronBlueprint]
    /// POST /api/cron/blueprints/instantiate {blueprint, values}
    /// （填空建任务；422 为字段级校验错，原文透传给表单）
    func instantiateBlueprint(
        config: ServerConfig, blueprint: String, values: [String: JSONValue]
    ) async throws
    /// GET /api/cron/delivery-targets（§388 H6；local 打头＋
    /// 已接网关平台，未设主频道者如实带 home_target_set=false）
    func cronDeliveryTargets(config: ServerConfig) async throws -> [CronDeliveryTarget]

    /// GET /api/sessions?limit=
    func serverSessions(config: ServerConfig, limit: Int, includeChildren: Bool) async throws -> SessionsPage
    /// GET /api/sessions/{id}
    func serverSession(config: ServerConfig, id: String) async throws -> ServerSession
    /// 建会话：公网统一 Dashboard `POST /api/sessions/import`
    /// （cookie）落行；不再打网关 `POST /api/sessions`（Bearer），
    /// 避免 nginx 把 /api/* 打到面板导致 401/405。
    /// apiKey 保留协议签名，实现可忽略。
    func createServerSession(config: ServerConfig, apiKey: String, id: String?, title: String?) async throws -> ServerSession
    /// 建旁聊真会话：同上，import 落行并可带 model 锁。
    /// **不带 title**——服务端两段式标题须由首轮内容自生。
    func createLinkedServerSession(config: ServerConfig, apiKey: String, id: String, model: String) async throws -> ServerSession
    /// 网关直建会话行（Bearer 打网关 `POST /api/sessions`，属主
    /// 自家写口）：Dashboard import 是独占维护操作、网关运行中
    /// 被 Hermes 拒绝（503 owner_unavailable，源码
    /// gateway/runtime_ownership.py）时的回退路。只落行（可带
    /// model 锁），不带种子——种子仍走 import／后台同步。
    func fileCatalog(config: ServerConfig, apiKey: String, before: Int64?) async throws -> FileCatalogPage
    func fileCatalogTicket(config: ServerConfig, apiKey: String, fileID: String) async throws -> FilePart
    func hideCatalogFile(config: ServerConfig, apiKey: String, fileID: String) async throws
    func createGatewaySessionRow(config: ServerConfig, apiKey: String, id: String, title: String?, model: String?) async throws
    /// 种子导入（0.27.0）：POST /api/sessions/import
    /// （Dashboard 面 cookie 通道）一次落会话行＋全
    /// 量历史消息——带会话头的发送历史以服务端为
    /// 准、重放灌不进历史，有历史线程的链接只能走
    /// 导入落种。围栏：request_id §331 改稳定派生
    /// （SideChatLink.seedRequestID：同一一种子重试
    /// 恒同 id，收据重放＋导入前回读双层幂等；旧
    /// 「每发新铸」作废）、expectedRevision 取锚点
    /// 当前 runtime_revision（新锚 0、已存在锚先
    /// GET 读值），冲突 409 由调用方如实上抛。
    /// sessionBody 由 Core SideChatLink 组装
    func importServerSession(
        config: ServerConfig, requestID: String,
        expectedRevision: Int, sessionBody: [String: JSONValue]
    ) async throws
    /// 会话内切换模型（0.21.0）：POST /api/sessions/
    /// {id}/model——服务端自动按确认锁持久化；已链
    /// 接线程胶囊改选时推一次（口径见 SideChatLink
    /// .needsModelRelock）
    func updateServerSessionModel(config: ServerConfig, id: String, model: String) async throws
    /// 网关面重锁（Bearer）；公网 nginx 未转时会失败。
    func updateServerSessionModel(
        config: ServerConfig, apiKey: String?, id: String, model: String
    ) async throws
    /// GET /api/sessions/{id}/messages
    func sessionMessages(config: ServerConfig, id: String) async throws -> [SessionMessage]
    /// §237（P6）：GET /api/sessions/{id}/messages
    /// ?limit=&offset=&order=latest——§331 订正：
    /// 服务端两面（网关 8642/面板 9119）的 order 只
    /// 认 oldest/latest，旧注「OpenAPI 冻结三参数、
    /// desc 倒序」是错误假设，desc 已被新版服务端
    /// 以 400 invalid_pagination 拒（2026-11-18 重
    /// 装三连之三实锤）。latest＝从最新一页取起、
    /// 页内时序返回，调用方按消息 id 升序重排落
    /// 盘，先最新首屏、再向前补全
    func sessionMessagesPage(
        config: ServerConfig, id: String, limit: Int, offset: Int,
        afterRowID: Int?
    ) async throws -> [SessionMessage]
    /// GET /api/sessions/search?q=&limit=（P10；生产实样
    /// {"results":[…]}，2026-11-09 只读联调验过）
    func searchSessions(
        config: ServerConfig, query: String, limit: Int
    ) async throws -> [SessionSearchHit]
    /// GET /api/sessions/{id}/timeline?limit=&after_
    /// row_id=（台账 161）：prompt 元数据时间线，条
    /// 目 row_id 是 messages/around 的寻址坐标；响
    /// 应形态未被冻结件钉死，走 JSONValue 宽容提取
    func sessionTimeline(
        config: ServerConfig, id: String,
        afterRowID: Int64?, limit: Int
    ) async throws -> SessionTimelinePage
    /// GET /api/sessions/{id}/messages/around?row_
    /// id=&limit=（台账 161）：自某 prompt 起的有界
    /// 展示页（与 /messages 同投影）；row_id 不存在
    /// 时服务端 404（Prompt not found）
    func sessionMessagesAround(
        config: ServerConfig, id: String,
        rowID: Int64, limit: Int
    ) async throws -> SessionAroundPage
    /// GET /api/sessions/{id}/mutation-snapshot：围栏
    /// 身份的官方指定来源（删除 409 热修，报告 §1.2）
    func sessionMutationSnapshot(
        config: ServerConfig, id: String
    ) async throws -> SessionMutationSnapshot
    /// DELETE /api/sessions/{id}：围栏三参数走 query
    /// （官方契约，身份读 mutation-snapshot）；收口按
    /// 错误码分流，身份读不到不许裸发（报告 §1.4）
    func deleteServerSession(config: ServerConfig, id: String) async throws
    /// POST /api/sessions/{id}/rewind（D3/D2，DESIGN
    /// §352；部署包 1.1.0 批 0 实测契约）：把服务端
    /// transcript 截断到 target 行之前（target 及其后
    /// 全部移除）。身份走 mutation-snapshot 现读、
    /// request_id 每试新铸；409 先对账防回执丢失的二
    /// 次截断。predecessorRowID＝target 的前一行服务
    /// 端行 id（无前行传 nil＝截断后尾应为空），只供
    /// 对账比对。定性失败抛 RewindError，其余抛
    /// HermesError
    func rewindSession(
        config: ServerConfig, id: String,
        targetMessageID: Int, predecessorRowID: Int?
    ) async throws -> RewindReceipt
    /// GET /api/sessions/empty/count
    func emptySessionCount(config: ServerConfig) async throws -> Int
    // §241：DELETE /api/sessions/empty（无围栏裸删）与
    // POST /api/sessions/bulk-delete（无调用方残留）的
    // 客户端方法已摘除——删会话只许走围栏单删一条路，
    // 空会话清理走 EmptyCleanupSheet 安全处置（dry-run
    // ＋对账＋逐条围栏删＋审计＋核验）
    /// GET /api/sessions?limit=&offset=&archived=（0.18.0
    /// 「全部对话」管理面分页拉全；archived 取
    /// exclude/only/include，nil 不带参数走服务端默认）
    func serverSessionsPage(
        config: ServerConfig, limit: Int, offset: Int, archived: String?
    ) async throws -> SessionsPage
    /// PATCH /api/sessions/{id}（SessionRename 子集，
    /// 只带要改的字段）。0.27.0 口径修订：服务端现
    /// 行版本对无围栏 PATCH 必回 409 client_upgrade_
    /// required（本包生产实证，旧「不带守卫」口径就
    /// 此作废）——实现内先 GET 取 runtime_revision、
    /// 带 request_id＋expected_revision 发，409 冲突
    /// 重读修订号重试一次；落定仍靠调用方 GET 回读
    /// 对账（立项档 O-4），2xx 只算服务端受理。
    /// 删除 409 热修后：修订号改读 mutation-snapshot
    /// （官方身份源），读不到如实上抛、不再裸发回退
    func updateServerSession(
        config: ServerConfig, id: String,
        title: String?, pinned: Bool?, archived: Bool?
    ) async throws
    /// POST /api/sessions/prune（0.18.0 清理区）：
    /// dryRun 先行给数、用户确认才真跑；回执条数多
    /// 键宽容提取（SessionPruneReceipt），取不到返
    /// 回 nil、界面如实显「条数未回」
    func pruneSessions(
        config: ServerConfig, olderThanDays: Double, dryRun: Bool
    ) async throws -> Int?

    /// GET /api/profiles
    func profiles(config: ServerConfig) async throws -> [ProfileItem]
    /// GET /api/profiles/active
    func activeProfileName(config: ServerConfig) async throws -> String?
    /// GET /api/profiles/active 全形（active 与 current
    /// 分开）：H1-d 身份对账要认 current（本进程实际
    /// 所辖档案），activeProfileName 的合并口径
    /// （active ?? current）不够用
    func activeProfile(
        config: ServerConfig
    ) async throws -> ActiveProfileResponse
    /// POST /api/profiles/active {name}
    func setActiveProfile(config: ServerConfig, name: String) async throws
    /// GET /api/profiles/{name}/soul（回执 schema 未冻结，
    /// ProfileSoulDocument 宽容解码；三期枢纽页身份段）
    func profileSoul(config: ServerConfig, name: String) async throws -> ProfileSoulDocument
    /// PUT /api/profiles/{name}/soul {content}（编辑由
    /// ProfilesView 承载，枢纽页只读不调）
    func updateProfileSoul(config: ServerConfig, name: String, content: String) async throws
    /// POST /api/profiles {name, clone_from?}（P10）
    func createProfile(
        config: ServerConfig, name: String, cloneFrom: String?
    ) async throws
    /// DELETE /api/profiles/{name}（P10）
    func deleteProfile(config: ServerConfig, name: String) async throws
    /// POST /api/profiles/{name}/export（P10；档案包生成
    /// 在服务器上，回执多形收引用，见 ProfileExportResult）
    func exportProfile(
        config: ServerConfig, name: String
    ) async throws -> ProfileExportResult
    /// POST /api/profiles/import {archive, name?}（P10；
    /// archive 是服务器上的档案包路径——导出产物同机
    /// 恢复的正道，本机文件无上传通道、不假装能传）
    func importProfile(
        config: ServerConfig, archive: String, name: String?
    ) async throws
    /// PATCH /api/profiles/{name} {new_name}（重命名分身，default 分身改写 display_name）
    func renameProfile(
        config: ServerConfig, name: String, newName: String
    ) async throws
    /// PUT /api/profiles/{name}/description {description}（编辑分身职责简介）
    func updateProfileDescription(
        config: ServerConfig, name: String, description: String
    ) async throws
    /// POST /api/profiles/{name}/describe-auto {overwrite}（辅助模型一键生成分身简介）
    func autoDescribeProfile(
        config: ServerConfig, name: String, overwrite: Bool
    ) async throws -> ProfileAutoDescribeResult
    /// PUT /api/profiles/{name}/model {provider, model}（为单个分身绑定专属模型）
    func updateProfileModel(
        config: ServerConfig, name: String, provider: String, model: String
    ) async throws

    /// GET /api/tools/computer-use/status（回执 schema
    /// 未冻结，ComputerUseStatus 宽容提取；浏览器段留口）
    func computerUseStatus(config: ServerConfig) async throws -> ComputerUseStatus

    /// GET /api/mcp/servers（P10；生产实样 {"servers":[…]}，
    /// 2026-11-09 只读联调验过，含 box 插件预置行）
    func mcpServers(config: ServerConfig) async throws -> [MCPServerItem]
    /// PUT /api/mcp/servers/{name}/enabled {enabled}
    func setMCPServerEnabled(
        config: ServerConfig, name: String, enabled: Bool
    ) async throws
    /// POST /api/mcp/servers/{name}/test（回执多键宽容，
    /// 无显式信号不判成功，见 MCPTestResult）
    func testMCPServer(
        config: ServerConfig, name: String
    ) async throws -> MCPTestResult
    /// GET /api/mcp/catalog（§388 H7；Nous 批准目录＋本
    /// profile 的 installed/enabled 标注与诊断行）
    func mcpCatalog(config: ServerConfig) async throws -> MCPCatalogResponse
    /// POST /api/mcp/catalog/install {name, env, enable}
    /// （回执只当受理信号，落定靠回读目录对账）
    func installMCPCatalogEntry(
        config: ServerConfig, name: String, env: [String: String], enable: Bool
    ) async throws -> MCPInstallReceipt
    /// POST /api/mcp/servers（Hermes v0.23.0 添加自定义 Remote HTTP/SSE 或 stdio MCP 服务）
    func addMCPServer(
        config: ServerConfig, name: String, url: String?,
        command: String?, args: [String], env: [String: String],
        auth: String?, bearerToken: String?
    ) async throws
    /// DELETE /api/mcp/servers/{name}（移除自定义 MCP 服务）
    func deleteMCPServer(config: ServerConfig, name: String) async throws
    /// POST /api/mcp/servers/{name}/auth（发起 MCP OAuth 2.1 授权流，返回 authorization_url）
    func startMCPOAuthFlow(config: ServerConfig, name: String) async throws -> MCPOAuthFlowSnapshot
    /// GET /api/mcp/oauth/flows/{flow_id}（轮询 MCP OAuth 授权状态与工具发现）
    func pollMCPOAuthFlow(config: ServerConfig, flowID: String) async throws -> MCPOAuthFlowSnapshot
    /// DELETE /api/mcp/oauth/flows/{flow_id}（取消进行中的 MCP OAuth 授权流）
    func cancelMCPOAuthFlow(config: ServerConfig, flowID: String) async throws

    // MARK: - Agent Plugins 插件市场（Hermes v0.23.0 dashboard_ui.py）
    func pluginsHub(config: ServerConfig) async throws -> [AgentPluginItem]
    func pluginsCatalog(config: ServerConfig) async throws -> [AgentPluginCatalogEntry]
    func installAgentPlugin(config: ServerConfig, identifier: String?, catalogName: String?, enable: Bool) async throws
    func setAgentPluginEnabled(config: ServerConfig, name: String, enabled: Bool) async throws
    func updateAgentPlugin(config: ServerConfig, name: String) async throws
    func updateAllAgentPlugins(config: ServerConfig) async throws
    func deleteAgentPlugin(config: ServerConfig, name: String) async throws
    func pluginsAutoUpdate(config: ServerConfig) async throws -> PluginAutoUpdateState
    func setPluginsAutoUpdate(config: ServerConfig, enabled: Bool) async throws -> PluginAutoUpdateState
    /// GET /api/audio/voice-live/status
    func voiceLiveStatus(config: ServerConfig) async throws -> VoiceLiveStatus
    /// POST /api/audio/transcribe（服务端录音转写）
    func transcribeAudio(config: ServerConfig, dataURL: String, mimeType: String?) async throws -> AudioTranscribeReceipt

    // MARK: - 自定义模型端点与凭据池（Hermes v0.23.0 config_env.py / ops.py）
    func customEndpoints(config: ServerConfig) async throws -> CustomEndpointsResponse
    func upsertCustomEndpoint(config: ServerConfig, id: String?, name: String, baseURL: String, apiKey: String?, model: String, models: [String], discoverModels: Bool, makeDefault: Bool) async throws -> CustomEndpointsResponse
    func activateCustomEndpoint(config: ServerConfig, endpointID: String) async throws
    func deleteCustomEndpoint(config: ServerConfig, endpointID: String) async throws
    func validateCustomEndpoint(config: ServerConfig, baseURL: String, apiKey: String?, model: String?) async throws -> CustomEndpointValidationResult
    func credentialPool(config: ServerConfig) async throws -> [CredentialPoolProviderGroup]
    func addCredentialPoolEntry(config: ServerConfig, provider: String, apiKey: String, label: String?) async throws
    func deleteCredentialPoolEntry(config: ServerConfig, provider: String, index: Int) async throws

    // MARK: - Bot Mode 多智能体房间协作与授权（Hermes v0.23.0 api_server_room_grants.py）
    func createRoomInvitation(config: ServerConfig, apiKey: String, roomID: String, homeInstallID: String, authorityGatewayID: String, authorityEpoch: Int, memberID: String, ttlSeconds: Int) async throws -> RoomMemberInvitationReceipt
    func roomMemberCapabilities(config: ServerConfig, grantToken: String) async throws -> RoomMemberCapabilitiesResponse
    func refreshRoomGrant(config: ServerConfig, grantToken: String, ttlSeconds: Int) async throws -> RoomGrantRefreshReceipt
    func revokeRoomGrant(config: ServerConfig, grantToken: String) async throws -> RoomGrantRevokeReceipt

    // MARK: - Wave 8: Git & Worktree 评审工作台（Hermes v0.23.0 git.py）
    func gitStatus(config: ServerConfig, path: String) async throws -> GitRepoStatus
    func gitWorktrees(config: ServerConfig, path: String) async throws -> [GitWorktreeItem]
    func gitBranches(config: ServerConfig, path: String) async throws -> [GitBranchItem]
    func gitReviewList(config: ServerConfig, path: String, scope: String) async throws -> [GitReviewFileItem]
    func gitReviewDiff(config: ServerConfig, path: String, file: String, staged: Bool) async throws -> String
    func gitStageFile(config: ServerConfig, path: String, file: String?) async throws
    func gitUnstageFile(config: ServerConfig, path: String, file: String?) async throws
    func gitRevertFile(config: ServerConfig, path: String, file: String) async throws
    func gitCommit(config: ServerConfig, path: String, message: String, push: Bool) async throws
    func gitPush(config: ServerConfig, path: String) async throws
    func gitSwitchBranch(config: ServerConfig, path: String, branch: String) async throws
    func gitAddWorktree(config: ServerConfig, path: String, name: String?, branch: String?) async throws
    func gitRemoveWorktree(config: ServerConfig, path: String, worktreePath: String, force: Bool) async throws

    // MARK: - Wave 8: 本地模型管理器（Hermes v0.23.0 local_models.py）
    func localModelsStatus(config: ServerConfig) async throws -> LocalModelsStatusResponse
    func localModelsHardware(config: ServerConfig) async throws -> LocalModelsHardwareResponse
    func localModelsCatalog(config: ServerConfig) async throws -> [LocalModelCatalogEntry]
    func downloadLocalModel(config: ServerConfig, modelID: String) async throws
    func activateLocalModel(config: ServerConfig, modelID: String) async throws
    func ejectLocalModel(config: ServerConfig, modelID: String?) async throws
    func deleteLocalModel(config: ServerConfig, modelID: String) async throws
    func localModelsServerAction(config: ServerConfig, action: String) async throws

    // MARK: - Wave 8: 消息平台连通性测试与运维高级操作
    func testMessagingPlatform(config: ServerConfig, platform: String) async throws -> MessagingPlatformTestResult
    func createOpsHook(config: ServerConfig, event: String, command: String, matcher: String?, approve: Bool) async throws
    func deleteOpsHook(config: ServerConfig, event: String, command: String) async throws
    func downloadOpsBackup(config: ServerConfig, archive: String) async throws -> Data
    func pruneOpsCheckpoints(config: ServerConfig) async throws -> OpsCheckpointsPruneReceipt

    /// GET /api/config 全量（动态 JSON，原样保留未知字段）
    func rawConfig(config: ServerConfig) async throws -> [String: JSONValue]
    /// PUT /api/config {config}（全量写回，调用方负责先读后改）
    func updateConfig(config: ServerConfig, newConfig: [String: JSONValue]) async throws

    /// GET /api/env（顶层字典，解码层已排序）
    func envVars(config: ServerConfig) async throws -> [EnvVarEntry]
    /// PUT /api/env {key, value}
    func setEnvVar(config: ServerConfig, key: String, value: String) async throws
    /// DELETE /api/env {key}（带 body 的 DELETE）
    func deleteEnvVar(config: ServerConfig, key: String) async throws
    /// POST /api/env/reveal {key} → 明文（响应形态宽容提取）
    func revealEnvVar(config: ServerConfig, key: String) async throws -> String

    /// GET /api/analytics/usage?days=
    func usageAnalytics(config: ServerConfig, days: Int) async throws -> UsageAnalytics
    /// GET /api/analytics/models?days=
    func modelAnalytics(config: ServerConfig, days: Int) async throws -> ModelAnalytics
    /// GET /api/model/options：上游提供商＋精选模型列表（官方
    /// ModelPickerDialog 同源端点）；回执未定型，经
    /// ModelCatalog.extractModelIDs 宽容提取为 id 列表
    func modelOptions(config: ServerConfig) async throws -> [String]
    /// GET /api/model/options 的原始回执整树（§153）：
    /// 顶栏全量分组（ChatModelGroups）与默认回读共用
    /// 一次取数——结构已于 2026-11-11 生产定型（顶层
    /// {provider, model, providers:[{slug, is_current,
    /// models}]}），不再只宽容提取 id 把分组扔掉
    func modelOptionsRaw(config: ServerConfig) async throws -> JSONValue
    /// POST /api/model/set {scope:"main", provider, model}：
    /// 全局默认指派的官方写面（§141）。具名服务商靠它落盘
    /// provider: custom:<名>；拍平的 config PUT 改不了
    /// provider，不许拿那条路冒充
    func setMainModel(
        config: ServerConfig, provider: String, model: String
    ) async throws
    /// POST /api/model/set 完整形态（支持附带 custom 端点的 base_url 与 api_key，彻底脱离 auto 默认模型）
    func setMainModel(
        config: ServerConfig, provider: String, model: String,
        baseURL: String?, apiKey: String?
    ) async throws
    /// GET /api/model/options 的结构化回读（§141）：当前
    /// 默认的归属（哪家服务商＋哪个模型），Core
    /// MainModelAssignment 解析、回读为准
    func mainModelAssignment(
        config: ServerConfig, providerNames: [String]
    ) async throws -> MainModelAssignment
    /// GET /api/logs?level=&search=&lines=
    func logs(
        config: ServerConfig, level: String?, search: String?, lines: Int
    ) async throws -> LogsResponse
    /// GET /api/egress/status
    func egressStatus(config: ServerConfig) async throws -> EgressStatus

    /// GET /api/messaging/platforms（频道直连，API 直连 B 包）：
    /// Dashboard 原生频道状态全量载荷，映射口径在 OneDayCore
    /// MessagingStatusMapping；走 performAdmin（登录失效自动续登）
    func messagingPlatforms(config: ServerConfig) async throws -> MessagingPlatformsResponse
    /// PUT /api/messaging/platforms/{id}（频道凭据编排直连）：
    /// 只写 env 编排结果与启用位；服务端按平台目录校验 env 键，
    /// 非法键 400（detail 原文经 HermesError 上抛）。写后生效
    /// 由调用方再调 gatewayRestart 触发（桥时代同一时序）
    func updateMessagingPlatform(
        config: ServerConfig, platform: String, enabled: Bool,
        env: [String: String], clearEnv: [String]
    ) async throws

    /// POST /api/gateway/restart
    func gatewayRestart(config: ServerConfig) async throws
    /// POST /api/gateway/start
    func gatewayStart(config: ServerConfig) async throws
    /// POST /api/gateway/stop
    func gatewayStop(config: ServerConfig) async throws

    // MARK: 运维体检（H1-a，台账 158；契约据 H1-0 探活冻结）

    /// POST /api/ops/doctor：只触发后台自检动作、立即
    /// 回执 {ok,pid,name}——检查结果不在本响应里，走
    /// opsActionStatus 轮询日志解析（两段式）
    func opsDoctor(config: ServerConfig) async throws -> OpsSpawnResponse
    /// POST /api/ops/security-audit：同上两段式
    func opsSecurityAudit(config: ServerConfig) async throws -> OpsSpawnResponse
    /// GET /api/actions/{name}/status?lines=：动作状态
    /// ＋追加式共享日志尾（消费前须按 started 标记切
    /// 本轮，见 OneDayCore.OpsActionLog）
    func opsActionStatus(
        config: ServerConfig, name: String, lines: Int
    ) async throws -> OpsActionStatus
    /// POST /api/ops/backup：同上两段式，回执额外带
    /// archive 产物路径；服务端要 JSON body（Backup-
    /// Request{output?}），output 不填、服务端定名
    func opsBackup(config: ServerConfig) async throws -> OpsSpawnResponse
    /// GET /api/ops/checkpoints：同步结构化（现役实例
    /// 恒空，如实呈现）；prune 删除行为未知，不接
    func opsCheckpoints(
        config: ServerConfig
    ) async throws -> CheckpointsResponse

    // MARK: 服务端语音（H2-a，台账 159；契约据 H2-0
    // 探活＋开通复探冻结，见 OneDayCore.VoiceSpeech）

    /// GET /api/audio/voice-config：语音配置读面（可
    /// 用性总闸的数据源；判定口径在 Core VoiceAvai-
    /// lability，不许只读 mode/reason 判可用）
    func voiceConfig(config: ServerConfig) async throws -> VoiceConfigResponse
    /// POST /api/audio/speak {text}：服务端合成，回
    /// 执 JSON 内嵌 base64 data_url（非二进制流）；
    /// provider 未开通时 400 detail 明示， 实现映射
    /// 为 HermesError.speechProviderUnavailable
    func speak(config: ServerConfig, text: String) async throws -> SpeakResponse
    /// GET /api/audio/elevenlabs/voices：只读（现役
    /// 实例未配该 provider；音色展示不以它为准，
    /// 见 VoiceSpeech 头注）
    func elevenLabsVoices(config: ServerConfig) async throws -> ElevenLabsVoicesResponse

    // MARK: 设备认领（配对一期，台账 153/160）

    /// POST /v1/enrollment/codes（Bearer）：已登录侧
    /// 出码——领一次性认领码（5 分钟、待领上限 3），
    /// 给新设备扫码入驻（设置「添加设备」面）
    func issueEnrollmentCode(
        config: ServerConfig, apiKey: String
    ) async throws -> EnrollmentIssue
    /// POST /v1/enrollment/claim（免鉴权，码即凭据）：
    /// 扫码侧认领——成功回登录密钥＋服务器指纹；失
    /// 败按网关错误码分型（无效/过期/锁定）
    func claimEnrollment(
        config: ServerConfig, code: String
    ) async throws -> EnrollmentClaim
    /// 原生 Dashboard 负责当前登录用户的设备登记。
    func registerPushToken(
        config: ServerConfig, body: PushTokenRegistrationBody
    ) async throws -> PushTokenRegisteredResponse
    func removePushDevice(config: ServerConfig, installation: UUID) async throws

    // MARK: 短时票据与会话管理（#1 短时票据）

    /// POST /v1/auth/token（Bearer 长期登录钥）：换取 24h 短时访问票据＋30d 滑动换票凭据
    func exchangeShortLivedToken(
        config: ServerConfig, apiKey: String,
        deviceName: String?, appVersion: String?
    ) async throws -> ShortLivedTokenPair
    /// POST /v1/auth/refresh（免 Bearer，凭 refresh_token 轮换）：返回新票据对
    func refreshShortLivedToken(
        config: ServerConfig, refreshToken: String
    ) async throws -> ShortLivedTokenPair
    /// GET /v1/auth/sessions（Bearer）：列出当前已签发的设备会话
    func listAuthSessions(
        config: ServerConfig, apiKey: String
    ) async throws -> [AuthSessionSummary]
    /// DELETE /v1/auth/sessions/{session_id}（Bearer）：立即撤销指定设备会话
    func revokeAuthSession(
        config: ServerConfig, apiKey: String, sessionID: String
    ) async throws -> AuthRevokeReceipt

    // MARK: 命令授权（批 5，DESIGN §355；网关 Bearer 面）

    /// GET /v1/grants（Bearer）：统一授权清单——exec
    /// 命令授权＋写闸规则只读投影两源拼合（部署包
    /// 1.3.0）；双源皆败服务端回 503（不回假空清单），
    /// 单源败回 partial＋失败半边计数 null，模型如实
    /// 承接（GrantsListResponse）
    func listGrants(
        config: ServerConfig, apiKey: String
    ) async throws -> GrantsListResponse
    /// POST /v1/grants/revoke（Bearer）{source:"exec",
    /// pattern_key}：撤销一条 exec 命令授权（服务端
    /// 连别名一并删、端点内双自检）；写闸条目不走本
    /// 端点（服务端 400 wrong_channel，客户端结构上
    /// 不发）。非 2xx 以 serverError 连码上行供
    /// GrantRevokeDirective 分型；成败终局以事后清
    /// 单回读为准、不认回执自报
    func revokeGrant(
        config: ServerConfig, apiKey: String, patternKey: String
    ) async throws -> GrantRevocationReceipt

    // MARK: 待批聚合与只读探针（部署包批 2；DESIGN §357 连接自检）

    /// GET /v1/approvals（Bearer）：跨会话待批聚合
    /// ——待批计数＋账本降级旗＋逐条记录（部署包）；
    /// 投影模块不可用回 503 approval_projection_
    /// unavailable，连码上行供呈现层分型
    func listApprovals(
        config: ServerConfig, apiKey: String
    ) async throws -> ApprovalsListResponse
    /// POST /v1/approvals/{request_id} {choice, reason?}：
    /// 跨会话执行批准裁决（中枢审核段用；对话内仍走
    /// /v1/runs/{id}/approval）
    func resolveApproval(
        config: ServerConfig, apiKey: String,
        requestID: String, choice: String, reason: String?
    ) async throws
    /// 只读路由探针（连接自检专用）：GET 指定路径，
    /// 只回状态码＋服务端错误码、永不抛错——传输失
    /// 败回 nil（呈现层据此显「未探」，不下结论）。
    /// 判据按部署包 CAPABILITIES 探针法（405＝POST
    /// 路由在位；404 结合错误码分流）。apiKey 为 nil
    /// 时不带 Bearer（免鉴权路由照探）
    func routeProbe(
        config: ServerConfig, apiKey: String?, path: String
    ) async -> RouteProbeResult?

    // MARK: 平台用户配对（H5，DESIGN §359；Dashboard cookie 面）

    /// GET /api/pairing（cookie）：消息平台用户配对
    /// 两列——待批（永不回码本体、只回 request_id）
    /// ＋已批准白名单。与设备 enrollment 是两物（见
    /// PairingModels 头注）。401 由 performAdmin 自动
    /// 重登兜底、终局 sessionExpired
    func pairingList(
        config: ServerConfig
    ) async throws -> PairingListResponse
    /// POST /api/pairing/approve {platform, request_id}：
    /// 按申请编号批准（不经手配对码本体）；404＝已过
    /// 期/已被处理、429＝平台锁定，均以 unexpected-
    /// Status 连码上行供 PairingActionDirective 分型；
    /// 成败终局以事后清单回读为准、不认回执自报
    func pairingApprove(
        config: ServerConfig, platform: String, requestID: String
    ) async throws -> PairingApproveReceipt
    /// POST /api/pairing/revoke {platform, user_id}：
    /// 把用户移出平台白名单（服务端同步镜像 allow-
    /// list）；404＝不在名单，同上行分型、回读为准
    func pairingRevoke(
        config: ServerConfig, platform: String, userID: String
    ) async throws
    /// POST /api/pairing/clear-pending：清空全部平台
    /// 待批（无按平台参数）；回执 cleared 为实清条数，
    /// 回读待批列为空才算清干净
    func pairingClearPending(
        config: ServerConfig
    ) async throws -> PairingClearPendingReceipt

    // MARK: 工具集治理（台账 34，DESIGN §358）

    /// GET /v1/toolsets（Bearer）：api_server 平台真值
    /// 清单——手机会话实际能用的工具集逐行 enabled/
    /// configured/tools（9119 的 /api/tools/toolsets 是
    /// 配置面视图、enabled 按 cli 等配置平台计，不作
    /// 本面真源）
    func toolsets(
        config: ServerConfig, apiKey: String
    ) async throws -> ToolsetsListResponse
    /// PUT /v1/toolsets/{name}（Bearer，34-S 新端点，
    /// 部署包 1.4.0）{enabled}：启停写 platform_
    /// toolsets.api_server（config-only 集镜像写自家
    /// config 节 enabled）；对新构建的 run 立即生效、
    /// 存量 run 不受影响。未知集 400 unknown_toolset
    /// 等错误连码上行供 ToolsetToggleDirective 分型；
    /// 成败终局以事后清单回读为准、不认回执自报
    func setToolsetEnabled(
        config: ServerConfig, apiKey: String,
        name: String, enabled: Bool
    ) async throws -> ToolsetToggleReceipt
    /// GET /api/tools/toolsets/{name}/config（9119 会
    /// 话）：细调面板——provider 矩阵＋各 provider 的
    /// env 密钥状态（只回 is_set、永不回值）
    func toolsetConfig(
        config: ServerConfig, name: String
    ) async throws -> ToolsetConfigPanel
    /// PUT /api/tools/toolsets/{name}/provider（9119
    /// 会话）{provider}：选服务商，写全局 config、全
    /// 平台生效；成败以事后回读面板为准
    func selectToolsetProvider(
        config: ServerConfig, name: String, provider: String
    ) async throws
    /// GET /api/tools/toolsets/{name}/models（9119 会
    /// 话）：后端模型目录（仅有目录的集 has_models）
    func toolsetModels(
        config: ServerConfig, name: String
    ) async throws -> ToolsetModelCatalog
    /// PUT /api/tools/toolsets/{name}/model（9119 会
    /// 话）{model}：选后端模型，写全局 config、全平台
    /// 生效；成败以事后回读目录为准
    func selectToolsetModel(
        config: ServerConfig, name: String, model: String
    ) async throws
    /// GET /api/tools/terminal/backends（9119 会话）：
    /// 终端后端清单＋健康状态（ready/needs_setup/
    /// unavailable 原样承接）
    func terminalBackends(
        config: ServerConfig
    ) async throws -> TerminalBackends
    /// PUT /api/tools/terminal/backend（9119 会话）
    /// {backend}：选终端后端，写全局 config ter-
    /// minal.backend、全平台生效；成败以事后回读为准
    func selectTerminalBackend(
        config: ServerConfig, backend: String
    ) async throws

    // MARK: 高级能力面（H8 委派路由／H9 MoA＋辅助端点／H11
    // Webhooks／H13 小件，DESIGN §390；Dashboard cookie 面，
    // 契约见 OneDayCore.HermesAdvancedModels 头注）

    /// GET /api/delegation/routing：委派路由全量——现行后端
    /// （含跑不了的原因）＋已注册后端＋模型路由＋档案路由
    func delegationRouting(
        config: ServerConfig
    ) async throws -> DelegationRouting
    /// PUT /api/delegation/backend {backend}：切换委派后端；
    /// 成败终局以 delegationRouting 回读为准、不认回执自报
    func setDelegationBackend(
        config: ServerConfig, backend: String
    ) async throws
    /// PUT /api/delegation/backends/model_map {options,
    /// default}：模型路由整块替换（服务端逐条校验）
    func setDelegationModelMap(
        config: ServerConfig, routes: [DelegationModelRoute],
        defaultRoute: String?
    ) async throws
    /// PUT /api/delegation/backends/profile_routes
    /// {profiles, default}：档案路由整块替换
    func setDelegationProfileRoutes(
        config: ServerConfig, routes: [DelegationProfileRoute],
        defaultRoute: String?
    ) async throws
    /// GET /api/model/moa：MoA 预设全图（normalize 形）
    func moaConfig(config: ServerConfig) async throws -> MoaConfig
    /// PUT /api/model/moa：MoA 整图写回；回执即服务端
    /// normalize 后的真值（写后回读同体，不另拉）
    func setMoaConfig(
        config: ServerConfig, moa: MoaConfig
    ) async throws -> MoaConfig
    /// GET /api/model/auxiliary：辅助用途现行分配（专用
    /// 端点，与 config 的 auxiliary 节同源同值）
    func auxiliaryTasks(
        config: ServerConfig
    ) async throws -> AuxiliaryTasksResponse
    /// POST /api/model/set {scope, task?, provider, model,
    /// confirm_expensive_model}：主槽或单个辅助槽赋值；
    /// 贵模型未确认回 ok=false＋confirm_required（非错误）
    func setModelAssignment(
        config: ServerConfig, scope: String, task: String?,
        provider: String, model: String, confirmExpensive: Bool
    ) async throws -> ModelSetReceipt
    /// GET /api/webhooks：平台开关＋订阅清单（摘要无密钥）
    func webhooksPage(config: ServerConfig) async throws -> WebhooksPage
    /// POST /api/webhooks：建订阅；回执带一次性密钥（只此一次）
    func createWebhook(
        config: ServerConfig, input: WebhookCreateInput
    ) async throws -> WebhookCreateReceipt
    /// DELETE /api/webhooks/{name}：删订阅（成败以回读为准）
    func deleteWebhook(config: ServerConfig, name: String) async throws
    /// PUT /api/webhooks/{name}/enabled {enabled}：启停一条
    /// （热生效、不重启网关）
    func setWebhookEnabled(
        config: ServerConfig, name: String, enabled: Bool
    ) async throws
    /// POST /api/webhooks/enable：开 webhook 平台（服务端
    /// 伴随网关重启编排，回 needs_restart 供呈现如实交代）
    func enableWebhooks(
        config: ServerConfig
    ) async throws -> WebhooksEnableReceipt
    /// GET /api/curator：技能策展状态（启用/暂停/节奏/上次运行）
    func curatorStatus(config: ServerConfig) async throws -> CuratorStatus
    /// PUT /api/curator/paused {paused}：暂停/恢复策展
    func setCuratorPaused(config: ServerConfig, paused: Bool) async throws
    /// POST /api/curator/run：立即跑一次策展（后台动作；
    /// profile 非空时带 ?profile= 指名，多档案在役时服务端
    /// 拒绝对无名目标执行）
    func runCurator(
        config: ServerConfig, profile: String?
    ) async throws -> OpsSpawnResponse
    /// GET /api/sessions/stats：会话存储统计（名单折行同口径）
    func sessionStoreStats(
        config: ServerConfig
    ) async throws -> SessionStoreStats
    /// GET /api/ops/hooks：已配置 shell 钩子＋同意状态（只读）
    func opsHooks(config: ServerConfig) async throws -> OpsHooksPage

    // MARK: 消息反应（台账 187；网关 Bearer 面，与认领同族）

    /// PUT /v1/reactions/{session_id}/{row_id} {emoji}：
    /// 给一条服务端消息行点反应——服务端 Tapback 语
    /// 义（一人一条、异点替换）＋handler 幂等归一（同
    /// 值重试不撤回）；回执是该行写后反应全集，客户
    /// 端以它覆写镜像。行不在会话谱系→404 message_
    /// not_found，映射 HermesError.reactionTargetGone
    func setReaction(
        config: ServerConfig, apiKey: String,
        sessionID: String, rowID: Int, emoji: String
    ) async throws -> ReactionUpdate
    /// DELETE /v1/reactions/{session_id}/{row_id}：撤
    /// 回自己的反应——无反应时服务端同样回 200 空集
    /// （幂等），回执同上
    func clearReaction(
        config: ServerConfig, apiKey: String,
        sessionID: String, rowID: Int
    ) async throws -> ReactionUpdate

    // MARK: 工作区文件与系统（0.2.1）

    /// GET /api/files?path=（path 为 nil 时服务端回默认根，
    /// 2026-11-08 实查根被 locked_root 锁在 /opt/data）
    func files(config: ServerConfig, path: String?) async throws -> FilesListing
    /// GET /api/notifications?limit=50（需会话）：中枢
    /// 通知账本，与网页端同源。旧服无此端点时抛错，
    /// 调用方降级为只显简报，不打失败面。
    func serverNotifications(
        config: ServerConfig
    ) async throws -> ServerNotificationListResponse
    /// POST /api/notifications/read {ids:[Int]}：账本
    /// 已读回写，网页与 App 同消。
    func markServerNotificationsRead(
        config: ServerConfig, ids: [Int]
    ) async throws
    func inboxReceipts(config: ServerConfig, lookup: [String], read: [String], removed: [String]) async throws -> InboxReceipts
    /// DELETE /api/files {path, recursive}
    func deleteFile(config: ServerConfig, path: String, recursive: Bool) async throws
    /// GET /api/files/download?path= → 原始字节（预览/下载共用）
    func fileData(config: ServerConfig, path: String) async throws -> Data
    /// 同端点带字节进度版（§452 聊天文件卡下载态）：
    /// onProgress 实报 (已收字节, 预计总字节)，预计
    /// 未知时 expected ≤ 0
    func fileDataWithProgress(
        config: ServerConfig, path: String,
        onProgress: @escaping @Sendable (_ received: Int64, _ expected: Int64) -> Void
    ) async throws -> Data
    /// POST /api/files/upload {path, data_url, overwrite}
    /// （openapi ManagedFileUpload，2026-11-09 据 docs 内
    /// OpenAPI 组件 schema 实查；与列表/删除同一 9119 会话
    /// 通道、同一 locked_root 约束。回执形态不依赖，调用
    /// 方以回读列表对账落定）
    func uploadFile(
        config: ServerConfig, path: String, dataURL: String, overwrite: Bool
    ) async throws
    /// 同端点解码版（0.36.29 文件真发送）：发送拼装
    /// 要回执 entry.path 拼 @file 引用，不能走「回读
    /// 对账」的哑版；契约见 file-upload-contract-
    /// 20261111（attachments/ 落点＋回执形态实测冻结）
    func uploadAttachment(
        config: ServerConfig, path: String, dataURL: String
    ) async throws -> ManagedFileUploadReceipt
    /// §237（P7）：同端点带真实字节进度版——进度
    /// 回调收到的是本次请求体的已发送比例（0...1，
    /// 由 URLSession 的 didSendBodyData 实报，不许
    /// 定时器估算）；取消经 Swift Task 取消传导，
    /// 取消错误以 CancellationError 形态上抛。
    func uploadAttachment(
        config: ServerConfig, path: String, dataURL: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> ManagedFileUploadReceipt
    /// §410：原始字节版——data_url 与请求体组包在客
    /// 户端内后台完成（流式写临时文件），调用方（主
    /// actor 发送链）不再付 base64＋JSON 体的同步成
    /// 形成本与 ≈2.7× 瞬时内存。语义与 dataURL 版一
    /// 致（同端点/同请求体/同进度口径）
    func uploadAttachment(
        config: ServerConfig, path: String, fileName: String,
        data: Data,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> ManagedFileUploadReceipt
    /// POST /api/files/mkdir {path}（openapi
    /// ManagedDirectoryCreate，同上口径，回读确认）
    func makeDirectory(config: ServerConfig, path: String) async throws
    /// GET /api/system/stats
    func systemStats(config: ServerConfig) async throws -> SystemStats

    // MARK: 任务（P3：kanban 薄适配，9119 插件面）

    /// GET /api/plugins/kanban/workflow（版本探针：列集合校验）
    func kanbanWorkflow(config: ServerConfig) async throws -> KanbanWorkflow
    /// GET /api/plugins/kanban/boards → 板 slug 清单（专属板存在性判定）
    func kanbanBoards(config: ServerConfig) async throws -> [String]
    /// POST /api/plugins/kanban/boards（自助开通专属板，幂等，2026-12-05 方案 A）
    func kanbanCreateBoard(config: ServerConfig) async throws
    /// GET /api/plugins/kanban/board?board=
    func kanbanBoard(config: ServerConfig, board: String) async throws -> KanbanBoardSnapshot
    /// GET /api/plugins/kanban/tasks/{id}?board=
    func kanbanTaskDetail(config: ServerConfig, board: String, id: String) async throws -> KanbanTaskDetail
    /// POST /api/plugins/kanban/tasks?board=（建卡，初始 ready）
    func kanbanCreateTask(
        config: ServerConfig, board: String, title: String, body: String,
        idempotencyKey: String
    ) async throws -> KanbanTask
    func kanbanCreatePersonalTask(config: ServerConfig, board: String, title: String, body: String,
                                  idempotencyKey: String) async throws -> KanbanTask
    /// POST /api/plugins/kanban/dispatch?board=（催派）
    func kanbanDispatch(config: ServerConfig, board: String) async throws -> KanbanDispatchReceipt
    /// PATCH /api/plugins/kanban/tasks/{id}?board= {status}
    func kanbanCompleteTask(config: ServerConfig, board: String, id: String,
                            result: String, summary: String) async throws
    func kanbanPatchTaskStatus(
        config: ServerConfig, board: String, id: String, status: String
    ) async throws
    /// PATCH /api/plugins/kanban/tasks/{id}?board= {title, body}
    func kanbanUpdateTask(
        config: ServerConfig, board: String, id: String,
        title: String, body: String
    ) async throws
    func kanbanAssignTask(
        config: ServerConfig, board: String, id: String, assignee: String
    ) async throws
    /// DELETE /api/plugins/kanban/tasks/{id}?board=
    func kanbanDeleteTask(config: ServerConfig, board: String, id: String) async throws
    /// POST /api/plugins/kanban/tasks/{id}/comments?board=（答题注入）
    func kanbanComment(
        config: ServerConfig, board: String, id: String, body: String
    ) async throws
    /// POST /api/plugins/kanban/tasks/{id}/reclaim?board=（急停释放 claim）
    func kanbanReclaimTask(config: ServerConfig, board: String, id: String) async throws
    /// POST /api/plugins/kanban/tasks/{id}/decompose?board=
    /// （H8 附带，DESIGN §390）：把一张 triage 任务用辅助
    /// 模型拆成子任务；非 ok 不是 HTTP 错误——回执 reason
    /// 是服务端原文，成败以回执＋看板回读为准
    func kanbanDecompose(config: ServerConfig, board: String, id: String) async throws -> KanbanDecomposeReceipt
    /// POST /api/plugins/kanban/runs/{run_id}/terminate?board=（停止当前运行）
    func kanbanTerminateRun(config: ServerConfig, board: String, runID: Int) async throws

    // MARK: 思考摘要（thinking-summary 插件面）

    /// GET /api/plugins/thinking-summary/turn?session_id=&reply_message_id=
    /// （dashboard 登录鉴权；展开思考时取整理稿）
    func thinkingSummary(
        config: ServerConfig, sessionID: String, replyMessageID: Int
    ) async throws -> ThinkingSummaryResponse
    /// GET /api/plugins/thinking-summary/live?session_id=&turn_id=
    /// （dashboard 登录鉴权；直播期轮询滚动标题。
    /// 精确键接缝：run 事件面现行不带 turn_id，
    /// 本体将来带上时可切回此路）
    func thinkingLiveTitle(
        config: ServerConfig, sessionID: String, turnID: String
    ) async throws -> ThinkingLiveTitleResponse
    /// GET /api/plugins/thinking-summary/live/current?session_id=
    /// （dashboard 登录鉴权；按会话取当前 live 行，
    /// 轮次认领走 OneDayCore.LiveTitleGate）
    func thinkingLiveTitleCurrent(
        config: ServerConfig, sessionID: String
    ) async throws -> ThinkingLiveTitleResponse
}

/// URLSession 实现。会话 cookie 走 .shared 存储：登录一次，
/// 后续 /api/* 自动带上；进程重启后 cookie 仍在（系统持久化），
/// 过期则由 AppState 的自动重登兜底。
struct InboxReceipts: Codable, Sendable {
    var read: [String] = []
    var removed: [String] = []
}

extension HermesClientProtocol {
    func removePushDevice(config: ServerConfig, installation: UUID) async throws {
        throw HermesError.pushEndpointNotReady
    }


    func createLearningMemory(config: ServerConfig, target: MemoryTarget, content: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("新增记忆"), status: 501)
    }


    func inboxReceipts(config: ServerConfig, lookup: [String], read: [String], removed: [String]) async throws -> InboxReceipts {
        throw HermesError.unexpectedStatus(endpoint: "通知同步", status: 501)
    }
    func serverNotifications(
        config: ServerConfig
    ) async throws -> ServerNotificationListResponse {
        throw HermesError.unexpectedStatus(
            endpoint: L10n.string("通知账本"), status: 501
        )
    }

    func markServerNotificationsRead(
        config: ServerConfig, ids: [Int]
    ) async throws {
        throw HermesError.unexpectedStatus(
            endpoint: L10n.string("通知已读"), status: 501
        )
    }

    func thinkingSummary(
        config: ServerConfig, sessionID: String, replyMessageID: Int
    ) async throws -> ThinkingSummaryResponse {
        throw HermesError.unexpectedStatus(
            endpoint: L10n.string("思考摘要"), status: 501
        )
    }

    func thinkingLiveTitle(
        config: ServerConfig, sessionID: String, turnID: String
    ) async throws -> ThinkingLiveTitleResponse {
        throw HermesError.unexpectedStatus(
            endpoint: L10n.string("滚动标题"), status: 501
        )
    }

    func thinkingLiveTitleCurrent(
        config: ServerConfig, sessionID: String
    ) async throws -> ThinkingLiveTitleResponse {
        throw HermesError.unexpectedStatus(
            endpoint: L10n.string("滚动标题"), status: 501
        )
    }

    func kanbanCompleteTask(config: ServerConfig, board: String, id: String,
                            result: String, summary: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("完成任务"), status: 501)
    }

    func kanbanCreatePersonalTask(config: ServerConfig, board: String, title: String, body: String,
                                  idempotencyKey: String) async throws -> KanbanTask {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("创建个人待办"), status: 501)
    }

    func setMainModel(
        config: ServerConfig, provider: String, model: String,
        baseURL: String?, apiKey: String?
    ) async throws {
        try await setMainModel(config: config, provider: provider, model: model)
    }

    func kanbanUpdateTask(
        config: ServerConfig, board: String, id: String,
        title: String, body: String
    ) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("任务更新"), status: 501)
    }

    func kanbanAssignTask(
        config: ServerConfig, board: String, id: String, assignee: String
    ) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("任务指派"), status: 501)
    }

    /// §410 默认实现（测试替身/演示客户端用）：拼
    /// data_url 后转调既有 dataURL 版，行为与旧链一
    /// 致；真实客户端覆盖为后台流式组包版
    func uploadAttachment(
        config: ServerConfig, path: String, fileName: String,
        data: Data,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> ManagedFileUploadReceipt {
        try await uploadAttachment(
            config: config, path: path,
            dataURL: FileSendAssembly.dataURL(
                fileName: fileName, data: data
            ),
            onProgress: onProgress
        )
    }

    /// 兼容旧调用方（未传 afterRowID 时默认为 nil）
    func sessionMessagesPage(
        config: ServerConfig, id: String, limit: Int, offset: Int
    ) async throws -> [SessionMessage] {
        try await sessionMessagesPage(
            config: config, id: id, limit: limit, offset: offset,
            afterRowID: nil
        )
    }

    func steerRun(
        config: ServerConfig, apiKey: String, runID: String, input: String
    ) async throws -> RunSteerReceipt {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("纠偏接口"), status: 501)
    }

    func respondRunApproval(
        config: ServerConfig, apiKey: String, runID: String,
        requestID: String?, choice: String, executionGeneration: Int?
    ) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("运行审批接口"), status: 501)
    }

    func respondRunClarify(
        config: ServerConfig, apiKey: String, runID: String,
        requestID: String, answer: String, executionGeneration: Int?
    ) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("运行澄清接口"), status: 501)
    }

    func respondRunClientTool(
        config: ServerConfig, apiKey: String, runID: String,
        requestID: String, executionGeneration: Int?,
        result: [String: JSONValue]?, error: String?
    ) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("客户端工具答复接口"), status: 501)
    }

    func forkServerSession(
        config: ServerConfig, apiKey: String, id: String, title: String?
    ) async throws -> ServerSession {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("会话分支接口"), status: 501)
    }

    func uploadCrashReports(
        config: ServerConfig, apiKey: String, reports: [CrashReportRecord]
    ) async throws -> CrashReportsUploadReceipt {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("崩溃上报接口"), status: 501)
    }

    func listServerCrashReports(
        config: ServerConfig, apiKey: String, limit: Int
    ) async throws -> [ServerCrashReportItem] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("崩溃上报列表"), status: 501)
    }

    func memoryLayers(
        config: ServerConfig, apiKey: String
    ) async throws -> [MemoryLayerSummary] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("记忆分层接口"), status: 501)
    }

    func searchLayeredMemory(
        config: ServerConfig, apiKey: String, query: String,
        limit: Int, mode: String
    ) async throws -> [MemorySearchHit] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("记忆语义检索"), status: 501)
    }

    func memoryInsights(
        config: ServerConfig, apiKey: String
    ) async throws -> [MemoryInsightItem] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("记忆洞察接口"), status: 501)
    }

    /// §452 默认实现（测试替身用）：无增量进度，
    /// 完成后回一次满格；真实客户端覆盖为带进
    /// 度回调版。
    func fileDataWithProgress(
        config: ServerConfig, path: String,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> Data {
        let data = try await fileData(config: config, path: path)
        onProgress(Int64(data.count), Int64(data.count))
        return data
    }

    func exchangeShortLivedToken(
        config: ServerConfig, apiKey: String,
        deviceName: String?, appVersion: String?
    ) async throws -> ShortLivedTokenPair {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("短时票据签发"), status: 501)
    }

    func refreshShortLivedToken(
        config: ServerConfig, refreshToken: String
    ) async throws -> ShortLivedTokenPair {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("短时票据刷新"), status: 501)
    }

    func listAuthSessions(
        config: ServerConfig, apiKey: String
    ) async throws -> [AuthSessionSummary] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("登录会话列表"), status: 501)
    }

    func revokeAuthSession(
        config: ServerConfig, apiKey: String, sessionID: String
    ) async throws -> AuthRevokeReceipt {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("撤销登录会话"), status: 501)
    }

    func addMCPServer(
        config: ServerConfig, name: String, url: String?,
        command: String?, args: [String], env: [String: String],
        auth: String?, bearerToken: String?
    ) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("添加 MCP 服务"), status: 501)
    }

    func deleteMCPServer(config: ServerConfig, name: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("删除 MCP 服务"), status: 501)
    }

    func renameProfile(config: ServerConfig, name: String, newName: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("分身重命名"), status: 501)
    }

    func updateProfileDescription(config: ServerConfig, name: String, description: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("分身简介"), status: 501)
    }

    func autoDescribeProfile(config: ServerConfig, name: String, overwrite: Bool) async throws -> ProfileAutoDescribeResult {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("自动生成分身简介"), status: 501)
    }

    func updateProfileModel(config: ServerConfig, name: String, provider: String, model: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("分身模型绑定"), status: 501)
    }

    func startMCPOAuthFlow(config: ServerConfig, name: String) async throws -> MCPOAuthFlowSnapshot {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("MCP OAuth 授权"), status: 501)
    }

    func pollMCPOAuthFlow(config: ServerConfig, flowID: String) async throws -> MCPOAuthFlowSnapshot {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("MCP OAuth 状态"), status: 501)
    }

    func cancelMCPOAuthFlow(config: ServerConfig, flowID: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("取消 MCP OAuth"), status: 501)
    }

    func createSkill(config: ServerConfig, name: String, content: String, category: String?) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("新建技能"), status: 501)
    }

    func cancelCronJob(config: ServerConfig, id: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("取消定时任务"), status: 501)
    }

    func pluginsHub(config: ServerConfig) async throws -> [AgentPluginItem] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("插件中心"), status: 501)
    }

    func pluginsCatalog(config: ServerConfig) async throws -> [AgentPluginCatalogEntry] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("插件目录"), status: 501)
    }

    func installAgentPlugin(config: ServerConfig, identifier: String?, catalogName: String?, enable: Bool) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("安装插件"), status: 501)
    }

    func setAgentPluginEnabled(config: ServerConfig, name: String, enabled: Bool) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("插件开关"), status: 501)
    }

    func updateAgentPlugin(config: ServerConfig, name: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("更新插件"), status: 501)
    }

    func updateAllAgentPlugins(config: ServerConfig) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("全部更新插件"), status: 501)
    }

    func deleteAgentPlugin(config: ServerConfig, name: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("卸载插件"), status: 501)
    }

    func pluginsAutoUpdate(config: ServerConfig) async throws -> PluginAutoUpdateState {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("插件自动更新状态"), status: 501)
    }

    func setPluginsAutoUpdate(config: ServerConfig, enabled: Bool) async throws -> PluginAutoUpdateState {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("插件自动更新设置"), status: 501)
    }

    func voiceLiveStatus(config: ServerConfig) async throws -> VoiceLiveStatus {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("实时语音状态"), status: 501)
    }

    func transcribeAudio(config: ServerConfig, dataURL: String, mimeType: String?) async throws -> AudioTranscribeReceipt {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("音频转写"), status: 501)
    }

    func customEndpoints(config: ServerConfig) async throws -> CustomEndpointsResponse {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("自定义模型地址"), status: 501)
    }

    func upsertCustomEndpoint(config: ServerConfig, id: String?, name: String, baseURL: String, apiKey: String?, model: String, models: [String], discoverModels: Bool, makeDefault: Bool) async throws -> CustomEndpointsResponse {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("保存自定义地址"), status: 501)
    }

    func activateCustomEndpoint(config: ServerConfig, endpointID: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("启用自定义地址"), status: 501)
    }

    func deleteCustomEndpoint(config: ServerConfig, endpointID: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("删除自定义地址"), status: 501)
    }

    func validateCustomEndpoint(config: ServerConfig, baseURL: String, apiKey: String?, model: String?) async throws -> CustomEndpointValidationResult {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("校验自定义地址"), status: 501)
    }

    func credentialPool(config: ServerConfig) async throws -> [CredentialPoolProviderGroup] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("凭据池"), status: 501)
    }

    func addCredentialPoolEntry(config: ServerConfig, provider: String, apiKey: String, label: String?) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("添加凭据池密钥"), status: 501)
    }

    func deleteCredentialPoolEntry(config: ServerConfig, provider: String, index: Int) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("删除凭据池密钥"), status: 501)
    }

    func createRoomInvitation(config: ServerConfig, apiKey: String, roomID: String, homeInstallID: String, authorityGatewayID: String, authorityEpoch: Int, memberID: String, ttlSeconds: Int) async throws -> RoomMemberInvitationReceipt {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("创建房间邀请"), status: 501)
    }

    func roomMemberCapabilities(config: ServerConfig, grantToken: String) async throws -> RoomMemberCapabilitiesResponse {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("房间成员能力"), status: 501)
    }

    func refreshRoomGrant(config: ServerConfig, grantToken: String, ttlSeconds: Int) async throws -> RoomGrantRefreshReceipt {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("续期房间授权"), status: 501)
    }

    func revokeRoomGrant(config: ServerConfig, grantToken: String) async throws -> RoomGrantRevokeReceipt {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("撤销房间授权"), status: 501)
    }

    func gitStatus(config: ServerConfig, path: String) async throws -> GitRepoStatus {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git 状态"), status: 501)
    }
    func gitWorktrees(config: ServerConfig, path: String) async throws -> [GitWorktreeItem] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git Worktrees"), status: 501)
    }
    func gitBranches(config: ServerConfig, path: String) async throws -> [GitBranchItem] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git 分支"), status: 501)
    }
    func gitReviewList(config: ServerConfig, path: String, scope: String) async throws -> [GitReviewFileItem] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git 变更列表"), status: 501)
    }
    func gitReviewDiff(config: ServerConfig, path: String, file: String, staged: Bool) async throws -> String {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git Diff"), status: 501)
    }
    func gitStageFile(config: ServerConfig, path: String, file: String?) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git 暂存"), status: 501)
    }
    func gitUnstageFile(config: ServerConfig, path: String, file: String?) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git 取消暂存"), status: 501)
    }
    func gitRevertFile(config: ServerConfig, path: String, file: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git 还原文件"), status: 501)
    }
    func gitCommit(config: ServerConfig, path: String, message: String, push: Bool) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git 提交"), status: 501)
    }
    func gitPush(config: ServerConfig, path: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git 推送"), status: 501)
    }
    func gitSwitchBranch(config: ServerConfig, path: String, branch: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("Git 切换分支"), status: 501)
    }
    func gitAddWorktree(config: ServerConfig, path: String, name: String?, branch: String?) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("新增 Worktree"), status: 501)
    }
    func gitRemoveWorktree(config: ServerConfig, path: String, worktreePath: String, force: Bool) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("移除 Worktree"), status: 501)
    }
    func localModelsStatus(config: ServerConfig) async throws -> LocalModelsStatusResponse {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("本地模型状态"), status: 501)
    }
    func localModelsHardware(config: ServerConfig) async throws -> LocalModelsHardwareResponse {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("本地模型硬件"), status: 501)
    }
    func localModelsCatalog(config: ServerConfig) async throws -> [LocalModelCatalogEntry] {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("本地模型目录"), status: 501)
    }
    func downloadLocalModel(config: ServerConfig, modelID: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("下载本地模型"), status: 501)
    }
    func activateLocalModel(config: ServerConfig, modelID: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("启用本地模型"), status: 501)
    }
    func ejectLocalModel(config: ServerConfig, modelID: String?) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("卸载本地模型"), status: 501)
    }
    func deleteLocalModel(config: ServerConfig, modelID: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("删除本地模型"), status: 501)
    }
    func localModelsServerAction(config: ServerConfig, action: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("本地模型服务控制"), status: 501)
    }
    func testMessagingPlatform(config: ServerConfig, platform: String) async throws -> MessagingPlatformTestResult {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("频道连通性测试"), status: 501)
    }
    func createOpsHook(config: ServerConfig, event: String, command: String, matcher: String?, approve: Bool) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("新增运维钩子"), status: 501)
    }
    func deleteOpsHook(config: ServerConfig, event: String, command: String) async throws {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("删除运维钩子"), status: 501)
    }
    func downloadOpsBackup(config: ServerConfig, archive: String) async throws -> Data {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("下载备份包"), status: 501)
    }
    func pruneOpsCheckpoints(config: ServerConfig) async throws -> OpsCheckpointsPruneReceipt {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("清理检查点"), status: 501)
    }
}

/// §410：/api/files/upload 请求体的流式拼装器（纯
/// Foundation、无网络）：先以占位串编码信封——path
/// 的 JSON 转义仍由 JSONEncoder 负责、与旧链同口
/// 径；再把占位段替换为 data: 头＋分片 base64 写
/// 出。源 Data 只被分片读，不整份转串、不整份成
/// JSON 体，组包段瞬时内存从 ≈2.7× 文件大小降到
/// 分片量级（64KB）
enum UploadBodyFile {
    static func make(
        path: String, fileName: String, data: Data
    ) throws -> URL {
        // 占位段：纯 ASCII、JSONEncoder 不转义，信封
        // 编码后按字节定位替换；§410 接管修：每次调
        // 用 UUID 化——固定串若恰出现在 path 内会命
        // 中错位、静默写坏请求体，UUID 化整类消除
        let placeholder = "ODUPLOAD-\(UUID().uuidString)"
        let header = "data:"
            + FileBrowserLogic.mimeType(forFileName: fileName)
            + ";base64,"
        let envelope = try JSONEncoder().encode([
            "path": JSONValue.string(path),
            "data_url": JSONValue.string(header + placeholder),
            "overwrite": JSONValue.bool(true),
        ])
        let marker = Data(placeholder.utf8)
        guard let markerRange = envelope.range(of: marker)
        else {
            throw HermesError.decodingFailed(
                endpoint: L10n.string("文件上传")
            )
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "od-upload-\(UUID().uuidString).json"
            )
        FileManager.default.createFile(
            atPath: url.path, contents: nil
        )
        let handle = try FileHandle(forWritingTo: url)
        do {
            try handle.write(
                contentsOf: envelope[..<markerRange.lowerBound]
            )
            // 分片 base64：片长取 3 的倍数，非末片编码
            // 无填充、与整份编码逐字一致；末片填充由
            // base64EncodedData 按标准补齐
            let chunkSize = 57 * 1_024
            var offset = 0
            while offset < data.count {
                let end = min(offset + chunkSize, data.count)
                try handle.write(
                    contentsOf: data
                        .subdata(in: offset..<end)
                        .base64EncodedData()
                )
                offset = end
            }
            try handle.write(
                contentsOf: envelope[markerRange.upperBound...]
            )
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return url
    }
}

final class HermesClient: HermesClientProtocol, @unchecked Sendable {
    /// 短请求会话（探活/提交/状态/会话面等普通请求）
    let session: URLSession
    /// 流式会话（0.36.20，§86.5）：只供 events 订阅与
    /// 遗留 chatStream——会话级空闲超时与请求级同为
    /// 600，把「会话级 30 与请求级 600 谁支配流空闲判
    /// 死」的口径之争从构造上掐死（见 §86.5 定谳）
    let streamSession: URLSession
    let decoder = JSONDecoder()
    let encoder = JSONEncoder()

    /// 业务成功信号（0.36.20，§86.2）：任一业务端点
    /// 收到完整 HTTP 响应（任何状态码——收到响应本身
    /// 即证明通道可达）时回调一次，供 AppState 转给
    /// 在线判定清零（治审计 R4：业务与探活互不作证）。
    /// /health 不在此列（探活有自己的记账，别让探活
    /// 的响应先把失败计数洗掉）。回调在 URLSession 队
    /// 列触发、非隔离，转手方须自行跳回主隔离
    var onTransportSuccess: (@Sendable () -> Void)? {
        get { OneDayNetworkTransport.shared.onTransportSuccess }
        set { OneDayNetworkTransport.shared.onTransportSuccess = newValue }
    }

    var onGatewayAuthRejected: (@Sendable (_ endpoint: String) -> Void)? {
        get { OneDayNetworkTransport.shared.onGatewayAuthRejected }
        set { OneDayNetworkTransport.shared.onGatewayAuthRejected = newValue }
    }

    init() {
        // 第五批 #2：HermesClient 与所有 BridgeClient 共用同一 OneDayNetworkTransport 连接池与传输通道
        session = OneDayNetworkTransport.shared.standardSession
        streamSession = OneDayNetworkTransport.shared.streamSession
    }

    // MARK: - 基础请求

    /// 网络层错误统一映射（0.20.0 收敛）：分型表归
    /// OneDayCore.HermesError.fromURLError 单测把守——
    /// 瞬断类（连接丢失/系统报无网/超时/连不上主机）
    /// 归 transientNetwork（文案只提示重试、不许甩锅
    /// 查地址），只有主机名解析失败留 unreachable 查
    /// 地址档。旧映射把瞬断全塞进 unreachable「网络
    /// 不可用＋检查地址」是 23:35「词与事实打架」的
    /// 出处，本版废止
    func mapNetworkError(_ error: Error) -> HermesError {
        if let hermesError = error as? HermesError {
            return hermesError
        }
        guard let urlError = error as? URLError else {
            return .unreachable(L10n.string("网络错误"))
        }
        return HermesError.fromURLError(urlError)
    }

    func dataRequest(
        _ request: URLRequest,
        retryIdempotent: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            if retryIdempotent {
                return try await OneDayNetworkTransport.shared.performHTTPWithRetry(
                    request, using: session
                )
            }
            return try await OneDayNetworkTransport.shared.performHTTP(
                request, using: session
            )
        } catch let error as HermesError {
            throw error
        } catch {
            throw mapNetworkError(error)
        }
    }

    /// 拼 query 的 URL：path 里已带路径参数时用 URLComponents 挂参
    func url(
        config: ServerConfig, path: String, query: [URLQueryItem] = []
    ) -> URL {
        let base = config.endpoint(path)
        guard !query.isEmpty,
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base
        }
        components.queryItems = query
        return components.url ?? base
    }

    func getJSON<T: Decodable>(
        config: ServerConfig, path: String, endpoint: String,
        query: [URLQueryItem] = [], bearer: String? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        var request = URLRequest(url: url(config: config, path: path, query: query))
        if let timeout {
            request.timeoutInterval = timeout
        }
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        let (data, http) = try await dataRequest(request)
        guard http.statusCode == 200 else {
            throw HermesError.fromHTTPResponse(
                endpoint: endpoint,
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw HermesError.decodingFailed(endpoint: endpoint)
        }
    }

    /// Bearer GET＋解码（网关面只读三式：能力发现/深
    /// 度健康/待批聚合）：401/403 → apiKeyRejected；
    /// 其余非 200 统一经 HermesError.fromHTTPResponse 拦截
    func bearerGetJSON<T: Decodable>(
        config: ServerConfig, apiKey: String, path: String,
        endpoint: String
    ) async throws -> T {
        var request = URLRequest(url: config.endpoint(path))
        request.setValue(
            "Bearer \(apiKey)", forHTTPHeaderField: "Authorization"
        )
        let (data, http) = try await dataRequest(request)
        guard http.statusCode == 200 else {
            if http.statusCode == 401 || http.statusCode == 403 {
                OneDayNetworkTransport.shared.notifyGatewayAuthRejected(endpoint: endpoint)
                throw HermesError.apiKeyRejected
            }
            throw HermesError.fromHTTPResponse(
                endpoint: endpoint,
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw HermesError.decodingFailed(endpoint: endpoint)
        }
    }

    /// Bearer POST＋编码请求体＋解码响应：401/403 → apiKeyRejected；
    /// 其余非 2xx 统一经 HermesError.fromHTTPResponse 拦截
    func bearerPostJSON<T: Decodable, B: Encodable>(
        config: ServerConfig, apiKey: String, path: String,
        body: B, endpoint: String
    ) async throws -> T {
        var request = URLRequest(url: config.endpoint(path))
        request.httpMethod = "POST"
        request.setValue(
            "Bearer \(apiKey)", forHTTPHeaderField: "Authorization"
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(body)
        let (data, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                OneDayNetworkTransport.shared.notifyGatewayAuthRejected(endpoint: endpoint)
                throw HermesError.apiKeyRejected
            }
            throw HermesError.fromHTTPResponse(
                endpoint: endpoint,
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw HermesError.decodingFailed(endpoint: endpoint)
        }
    }

    /// 带 JSON body 的写请求：2xx 即成功；非 2xx 统一经错误码拦截器解析人话。
    func sendJSON(
        config: ServerConfig, path: String, method: String, endpoint: String,
        body: [String: JSONValue]? = nil, timeout: TimeInterval? = nil,
        query: [URLQueryItem] = [], bearer: String? = nil,
        gatewaySurface: Bool = false
    ) async throws {
        let target: URL
        if gatewaySurface {
            var components = URLComponents(
                url: config.gatewayEndpoint(path),
                resolvingAgainstBaseURL: false
            )
            if !query.isEmpty { components?.queryItems = query }
            target = components?.url ?? config.gatewayEndpoint(path)
        } else {
            target = url(config: config, path: path, query: query)
        }
        var request = URLRequest(url: target)
        request.httpMethod = method
        if let timeout {
            request.timeoutInterval = timeout
        }
        if let bearer, !bearer.isEmpty {
            request.setValue(
                "Bearer \(bearer)", forHTTPHeaderField: "Authorization"
            )
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(body)
        }
        let (data, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            throw HermesError.fromHTTPResponse(
                endpoint: endpoint,
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
    }

    /// 写请求并解码回执（创建类接口返回新建对象时使用）；
    /// 非 2xx 统一经 HermesError.fromHTTPResponse 提取结构化错误码与人话映射。
    func sendJSONDecoding<T: Decodable>(
        config: ServerConfig, path: String, method: String, endpoint: String,
        body: [String: JSONValue], bearer: String? = nil
    ) async throws -> T {
        var request = URLRequest(url: config.endpoint(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try encoder.encode(body)
        let (data, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            throw HermesError.fromHTTPResponse(
                endpoint: endpoint,
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw HermesError.decodingFailed(endpoint: endpoint)
        }
    }

    // MARK: - 探活与接口

    func health(config: ServerConfig) async throws -> HealthResponse {
        var request = URLRequest(url: config.endpoint("/health"))
        request.timeoutInterval = 15
        let (data, http) = try await dataRequest(request)
        guard http.statusCode == 200 else {
            throw HermesError.healthCheckFailed(status: http.statusCode)
        }
        do {
            let health = try decoder.decode(HealthResponse.self, from: data)
            // 客户端工具能力缓存的版本信标：服务器
            // 换版后旧 accepted 结论作废（设计稿
            // §3.1），下一轮回执重新落账
            ClientToolCapabilityStore.shared.noteServerVersion(
                health.version, serverKey: config.baseString
            )
            return health
        } catch {
            throw HermesError.decodingFailed(endpoint: L10n.string("健康检查"))
        }
    }

    func login(config: ServerConfig, username: String, password: String) async throws {
        _ = try await loginPasswordSession(
            config: config, username: username, password: password
        )
    }

    /// 查询官方 /api/auth/providers 提取密码认证 provider 标识；
    /// 服务端未开启认证或探测失败时回落默认 "local"。
    func resolvePasswordAuthProvider(config: ServerConfig) async -> String {
        var request = URLRequest(url: config.endpoint("/api/auth/providers"))
        request.timeoutInterval = 10
        guard let (data, http) = try? await dataRequest(request),
              http.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) else {
            return "local"
        }
        let items: [[String: Any]]
        if let arr = root as? [[String: Any]] {
            items = arr
        } else if let dict = root as? [String: Any],
                  let arr = dict["providers"] as? [[String: Any]] {
            items = arr
        } else {
            return "local"
        }
        if let passwordProvider = items.first(where: { item in
            let kind = (item["type"] as? String ?? item["kind"] as? String ?? "").lowercased()
            let supportsPassword = (item["supports_password"] as? Bool) == true
            return kind == "password" || kind == "local" || supportsPassword
        }), let id = passwordProvider["id"] as? String ?? passwordProvider["name"] as? String,
           !id.isEmpty {
            return id
        }
        // 部分服务端只返回 providers[{name, supports_password}]。
        if let fallbackName = items.first?["name"] as? String, !fallbackName.isEmpty {
            return fallbackName
        }
        return "local"
    }

    func status(config: ServerConfig) async throws -> ServerStatus {
        try await getJSON(config: config, path: "/api/status", endpoint: L10n.string("状态接口"))
    }

    func updateCheck(config: ServerConfig) async throws -> UpdateCheckResponse {
        try await getJSON(
            config: config, path: "/api/hermes/update/check",
            endpoint: L10n.string("更新检查")
        )
    }

    func updateReceipt(config: ServerConfig) async throws -> UpdateReceiptResponse {
        // 404 是本部署常态（从不在容器内跑 update）：
        // 映射专属空态，不走 unexpectedStatus 通用失败面
        var request = URLRequest(url: config.endpoint("/api/hermes/update/receipt"))
        let (data, http) = try await dataRequest(request)
        if http.statusCode == 404 {
            throw UpdateReceiptError.absent
        }
        guard http.statusCode == 200 else {
            throw HermesError.unexpectedStatus(
                endpoint: L10n.string("更新回执"), status: http.statusCode
            )
        }
        do {
            return try decoder.decode(UpdateReceiptResponse.self, from: data)
        } catch {
            throw HermesError.decodingFailed(endpoint: L10n.string("更新回执"))
        }
    }

    func configSummary(config: ServerConfig) async throws -> ServerConfigSummary {
        try await getJSON(config: config, path: "/api/config", endpoint: L10n.string("配置接口"))
    }

    func models(config: ServerConfig, apiKey: String) async throws -> [String] {
        var request = URLRequest(url: config.endpoint("/v1/models"))
        // 鉴权探活禁止吃缓存：否则旧 200 会把坏钥判成仍有效，
        // 进而把 /v1/runs 真 401 误映射成 gateway_route_rejected。
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, http) = try await dataRequest(request)
        switch http.statusCode {
        case 200:
            break
        case 401, 403:
            throw HermesError.apiKeyRejected
        default:
            throw HermesError.unexpectedStatus(endpoint: L10n.string("模型接口"), status: http.statusCode)
        }
        do {
            return try decoder.decode(ModelsResponse.self, from: data).ids
        } catch {
            throw HermesError.decodingFailed(endpoint: L10n.string("模型接口"))
        }
    }

    func capabilities(
        config: ServerConfig, apiKey: String
    ) async throws -> CapabilitiesResponse {
        try await bearerGetJSON(
            config: config, apiKey: apiKey, path: "/v1/capabilities",
            endpoint: L10n.string("能力接口")
        )
    }

    func settingsRegistry(config: ServerConfig) async throws -> SettingsRegistryResponse {
        async let configValues = rawConfig(config: config)
        async let schema: [String: JSONValue] = getJSON(
            config: config, path: "/api/config/schema", endpoint: L10n.string("设置")
        )
        let (values, metadata) = try await (configValues, schema)
        guard let fields = metadata["fields"]?.objectValue else {
            throw HermesError.decodingFailed(endpoint: L10n.string("设置"))
        }
        return SettingsRegistryResponse(config: values, fields: fields)
    }

    func healthDetailed(
        config: ServerConfig, apiKey: String
    ) async throws -> HealthDetailedResponse {
        try await bearerGetJSON(
            config: config, apiKey: apiKey, path: "/health/detailed",
            endpoint: L10n.string("深度健康接口")
        )
    }

    // MARK: - 流式聊天

    func chatStream(
        config: ServerConfig, apiKey: String, model: String, messages: [ChatMessage],
        sessionID: String?
    ) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: config.endpoint("/v1/chat/completions"))
                    request.httpMethod = "POST"
                    // 0.21.0 会话模式：带上会话头，服务端
                    // 从 state.db 续该会话历史并把本轮交
                    // 换落进同一会话（研究档两轮记忆探针
                    // 实测背书）；nil 时请求与旧链逐字同
                    if let sessionID {
                        request.setValue(
                            sessionID, forHTTPHeaderField: "X-Hermes-Session-Id"
                        )
                    }
                    // 长回复逐字到达：单请求超时放宽到 10 分钟，
                    // 停止生成走 task.cancel()（onTermination 承接）
                    request.timeoutInterval = 600
                    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    // 0.8.0 修复（P1 实查）：消息按 ChatMessage
                    // 的 Codable 形态序列化——此前手工拼
                    // role/content 两字段，多模态消息的
                    // image_url parts 在出门前被丢弃、图片
                    // 从未真正发出去（模型层 parts 已落地、
                    // 客户端接线漏了这一环）
                    let messageObjects: [[String: Any]] = try messages.map { message in
                        let data = try JSONEncoder().encode(message)
                        let object = try JSONSerialization
                            .jsonObject(with: data)
                        return object as? [String: Any]
                            ?? ["role": message.role,
                                "content": message.content]
                    }
                    var payload: [String: Any] = [
                        "model": model,
                        "stream": true,
                        "messages": messageObjects,
                    ]
                    // 逐请求切上游（0.3.0 接线，DESIGN-V4 §15）：
                    // 清单内模型带 provider=custom——网关裸
                    // model 不认、带此字段才按名落上游渠道
                    // （服务器实测口径，见 ChatModels 文件头）
                    if let provider = ChatModels.providerField(for: model) {
                        payload["provider"] = provider
                    }
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    // 流式走流式会话（§86.5：会话级空闲
                    // 超时同为 600，不与短请求共用 30 的会话）
                    let (bytes, response) = try await streamSession.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw HermesError.unreachable(L10n.string("无响应"))
                    }
                    guard http.statusCode == 200 else {
                        var errorBytes = Data()
                        errorBytes.reserveCapacity(4096)
                        for try await byte in bytes {
                            errorBytes.append(byte)
                            if errorBytes.count >= 16_384 { break }
                        }
                        let mapped = HermesError.fromChatHTTPResponse(
                            endpoint: L10n.string("聊天接口"),
                            status: http.statusCode,
                            data: errorBytes,
                            retryAfterSeconds: Self.retryAfterSeconds(from: http)
                        )
                        if case .apiKeyRejected = mapped {
                            OneDayNetworkTransport.shared.notifyGatewayAuthRejected(endpoint: "/v1/chat/completions")
                        }
                        throw mapped
                    }
                    let parser = SSEParser()
                    // 0.8.0：工具调用分片累积——拼装完成即
                    // 以整卡事件下发，流收尾 flush 余量
                    var toolAccumulator = ToolCallStreamAccumulator()
                    #if canImport(EventSource)
                    // #22 真切流：使用 RFC 8895 标准 mattt/EventSource 逐事件解析字节流
                    for try await sse in bytes.events {
                        if Task.isCancelled {
                            throw HermesError.cancelled
                        }
                        switch parser.consume(dataPayload: sse.data) {
                        case .delta(let text):
                            continuation.yield(.content(text))
                        case .reasoning(let text):
                            continuation.yield(.reasoning(text))
                        case .toolCalls(let fragments):
                            for card in toolAccumulator.ingest(fragments) {
                                continuation.yield(.toolCall(card))
                            }
                        case .done:
                            for card in toolAccumulator.flush() {
                                continuation.yield(.toolCall(card))
                            }
                            continuation.finish()
                            return
                        case nil:
                            continue
                        }
                    }
                    #else
                    for try await line in bytes.lines {
                        if Task.isCancelled {
                            throw HermesError.cancelled
                        }
                        switch parser.consume(line: line) {
                        case .delta(let text):
                            continuation.yield(.content(text))
                        case .reasoning(let text):
                            continuation.yield(.reasoning(text))
                        case .toolCalls(let fragments):
                            for card in toolAccumulator.ingest(fragments) {
                                continuation.yield(.toolCall(card))
                            }
                        case .done:
                            for card in toolAccumulator.flush() {
                                continuation.yield(.toolCall(card))
                            }
                            continuation.finish()
                            return
                        case nil:
                            continue
                        }
                    }
                    #endif
                    // 服务端未发 [DONE] 就收尾：已产出内容照常成篇
                    for card in toolAccumulator.flush() {
                        continuation.yield(.toolCall(card))
                    }
                    continuation.finish()
                } catch let error as HermesError {
                    continuation.finish(throwing: error)
                } catch is CancellationError {
                    continuation.finish(throwing: HermesError.cancelled)
                } catch {
                    continuation.finish(throwing: mapNetworkError(error))
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - 任务制生成（/v1/runs，0.31.0）

    func submitRun(
        config: ServerConfig, apiKey: String, sessionID: String,
        input: RunInput, model: String, provider: String?,
        idempotencyKey: String, instructions: String?,
        busyMode: BusyInputMode?
    ) async throws -> RunSubmitResponse {
        var request = URLRequest(url: config.endpoint("/v1/runs"))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue(
            "Bearer \(apiKey)", forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type"
        )
        request.setValue(
            idempotencyKey, forHTTPHeaderField: "Idempotency-Key"
        )
        var payload: [String: Any] = [
            "session_id": sessionID,
            "input": try input.encodedValue(),
            "model": model,
            // 台账 154（§383）：与 Idempotency-Key 头同值
            // 双带消息级幂等身份——hermes-deploy 1.5.0 起
            // 服务端在头缺失时按 body 的 client_message_
            // id 回原 run；旧服务端忽略未知字段、行为不
            // 变，无能力探测开关
            "client_message_id": idempotencyKey,
            // 客户端工具协议声明（2026-12-02 试点，
            // 设计稿 §1.3）：只传工具名、不传 schema；
            // 原装服务端忽略未知字段、行为不变，增
            // 强版回 202 带 client_tools.accepted 子
            // 集——回执落能力缓存（下方 decode 后），
            // 发送链据此分流（accepted 的类目只走现
            // 调、未 accepted 才注入）
            "client_tools": ClientToolDeclaration.payload,
        ]
        // 带外指令（2026-12-02）：非空才带——旧服务
        // 端忽略未知字段、行为不变；新服务端作
        // ephemeral_system_prompt 本轮生效、不落档
        if let instructions,
           !instructions.trimmingCharacters(
               in: .whitespacesAndNewlines
           ).isEmpty {
            payload["instructions"] = instructions
        }
        // Hermes `_request_agent_overrides`：显式 provider 会当真上游渠道解析。
        // OneDay UI 的 "custom" 只表示「经网关」，不是真实 provider——带上去会在
        // /v1/runs 准入里炸掉（常见表现：HTTP 500 / storage 类错误）。
        // 仅透传真实渠道（如 custom:xxx / moa / deepseek 等）。
        let wireProvider: String? = {
            guard let provider else { return nil }
            let trimmed = provider.trimmingCharacters(in: .whitespacesAndNewlines)
            // Hermes 的 "custom" = OpenAI 兼容自定义端点渠道；
            // OneDay 网关组的 "custom" = UI「经网关」、应按 model 走网关默认路由。
            // 裸 custom 必须剥离，否则 `_request_agent_overrides` 会当真 provider 解析。
            if trimmed.isEmpty || trimmed == "custom" {
                return nil
            }
            return trimmed
        }()
        if let wireProvider {
            payload["provider"] = wireProvider
        }
        // 忙时三选（2026-12-05）：调用方已按
        // capabilities 门控——nil 不带字段（旧服务
        // 端/重演/直驱），非 nil 才进 body
        if let busyMode {
            payload["busy_mode"] = busyMode.rawValue
        }
        request.httpBody = try JSONSerialization.data(
            withJSONObject: payload
        )
        let keyHint = apiKey.count <= 8
            ? apiKey
            : "\(apiKey.prefix(4))…\(apiKey.suffix(4))"
        let inputHint: String = {
            switch input {
            case .text(let text):
                return "text[\(min(text.count, 80))]"
            case .message:
                return "message"
            }
        }()
        ChatDiagTrace.record(
            "POST /v1/runs session=\(sessionID) model=\(model) "
                + "provider=\(wireProvider ?? "nil") input=\(inputHint) key=\(keyHint)"
        )
        let (data, http) = try await dataRequest(request, retryIdempotent: false)
        let bodyText = String(data: data, encoding: .utf8) ?? ""
        guard (200...299).contains(http.statusCode) else {
            let snippet = String(bodyText.prefix(600))
            ChatDiagTrace.record(
                "发送失败 HTTP \(http.statusCode) model=\(model) "
                    + "provider=\(wireProvider ?? "nil") session=\(sessionID) \(snippet)"
            )
            let mapped = HermesError.fromChatHTTPResponse(
                endpoint: L10n.string("发送接口"),
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
            if case .apiKeyRejected = mapped {
                OneDayNetworkTransport.shared.notifyGatewayAuthRejected(endpoint: "/v1/runs")
            }
            // 5xx 且无结构化码时，把响应体摘要塞进 serverError.code，
            // 让横幅「详情」能直接看到 Hermes 原文（用户主文案仍是人话）。
            if case .unexpectedStatus(let endpoint, let status) = mapped,
               (500...599).contains(status) {
                let bodyHint = HermesErrorCodeCatalog.extractMessage(from: data)
                    ?? String(snippet.prefix(160))
                let code = bodyHint.isEmpty
                    ? "http_\(status)"
                    : String(bodyHint.prefix(160))
                throw HermesError.serverError(
                    endpoint: endpoint, status: status, code: code
                )
            }
            throw mapped
        }
        do {
            let decoded = try decoder.decode(
                RunSubmitResponse.self, from: data
            )
            // 客户端工具能力落账：回执带 accepted＝
            // 支持（含空集），字段缺席（nil）＝不支
            // 持——分流判定只认这本实测账，不猜
            ClientToolCapabilityStore.shared.recordSubmitReceipt(
                serverKey: config.baseString,
                accepted: decoded.clientToolsAccepted
            )
            ChatDiagTrace.record(
                "发送成功 HTTP \(http.statusCode) run_id=\(decoded.runID) "
                    + "status=\(decoded.statusRaw)"
            )
            return decoded
        } catch {
            let snippet = String(bodyText.prefix(400))
            ChatDiagTrace.record("发送响应解码失败 HTTP \(http.statusCode) \(snippet)")
            throw HermesError.decodingFailed(endpoint: L10n.string("发送接口"))
        }
    }

    /// Retry-After 头解析（秒数形；HTTP 日期形不解、
    /// 回 nil 由调用方走缺省等待）
    static func retryAfterSeconds(
        from http: HTTPURLResponse
    ) -> Double? {
        guard let raw = http.value(
            forHTTPHeaderField: "Retry-After"
        ), let seconds = Double(raw), seconds >= 0
        else { return nil }
        return seconds
    }

    func runStatus(
        config: ServerConfig, apiKey: String, runID: String
    ) async throws -> RunStatusResponse? {
        var request = URLRequest(
            url: config.endpoint("/v1/runs/\(runID)")
        )
        request.timeoutInterval = 30
        request.setValue(
            "Bearer \(apiKey)", forHTTPHeaderField: "Authorization"
        )
        let (data, http) = try await dataRequest(request)
        switch http.statusCode {
        case 200:
            break
        case 404:
            return nil
        case 401, 403:
            throw HermesError.apiKeyRejected
        default:
            throw HermesError.unexpectedStatus(
                endpoint: L10n.string("生成状态接口"), status: http.statusCode
            )
        }
        do {
            var decoded = try decoder.decode(
                RunStatusResponse.self, from: data
            )
            if decoded.status == .waitingForApproval,
               decoded.approvalRequestID == nil,
               let object = try? JSONSerialization.jsonObject(with: data),
               let recovered = Self.recoverApprovalPrompt(from: object) {
                decoded = RunStatusResponse(
                    runID: decoded.runID,
                    status: decoded.status,
                    output: decoded.output,
                    error: decoded.error,
                    sessionID: decoded.sessionID,
                    approvalRequestID: recovered.requestID,
                    approvalCommand: recovered.command,
                    approvalDescription: recovered.description,
                    approvalChoices: recovered.choices,
                    approvalExecutionGeneration: recovered.executionGeneration,
                    pendingControls: decoded.pendingControls,
                    pendingSteer: decoded.pendingSteer
                )
            }
            return decoded
        } catch {
            throw HermesError.decodingFailed(
                endpoint: L10n.string("生成状态接口")
            )
        }
    }

    private static func recoverApprovalPrompt(
        from root: Any
    ) -> (requestID: String?, command: String?, description: String?, choices: [String]?, executionGeneration: Int?)? {
        let requestID = findString(
            in: root,
            keys: ["request_id", "approval_request_id", "pending_request_id", "prompt_id", "approval_id", "id"]
        )
        let command = findString(
            in: root,
            keys: ["command", "cmd"]
        )
        let description = findString(
            in: root,
            keys: ["description", "reason", "prompt", "message"]
        )
        let choices = findStringArray(
            in: root,
            keys: ["choices", "allowed_choices", "options"]
        )
        let executionGeneration = findInt(
            in: root,
            keys: ["execution_generation", "generation"]
        )
        if requestID == nil && choices == nil && executionGeneration == nil {
            return nil
        }
        return (requestID, command, description, choices, executionGeneration)
    }

    private static func findString(in node: Any, keys: [String]) -> String? {
        if let dict = node as? [String: Any] {
            for key in keys {
                if let value = dict[key] as? String, !value.isEmpty {
                    return value
                }
            }
            for value in dict.values {
                if let hit = findString(in: value, keys: keys) {
                    return hit
                }
            }
        } else if let array = node as? [Any] {
            for value in array {
                if let hit = findString(in: value, keys: keys) {
                    return hit
                }
            }
        }
        return nil
    }

    private static func findStringArray(in node: Any, keys: [String]) -> [String]? {
        if let dict = node as? [String: Any] {
            for key in keys {
                if let values = dict[key] as? [String], !values.isEmpty {
                    return values
                }
                if let values = dict[key] as? [Any] {
                    let strings = values.compactMap { $0 as? String }
                    if !strings.isEmpty {
                        return strings
                    }
                }
            }
            for value in dict.values {
                if let hit = findStringArray(in: value, keys: keys) {
                    return hit
                }
            }
        } else if let array = node as? [Any] {
            for value in array {
                if let hit = findStringArray(in: value, keys: keys) {
                    return hit
                }
            }
        }
        return nil
    }

    private static func findInt(in node: Any, keys: [String]) -> Int? {
        if let dict = node as? [String: Any] {
            for key in keys {
                if let value = dict[key] as? Int {
                    return value
                }
                if let value = dict[key] as? NSNumber {
                    return value.intValue
                }
                if let value = dict[key] as? String, let parsed = Int(value) {
                    return parsed
                }
            }
            for value in dict.values {
                if let hit = findInt(in: value, keys: keys) {
                    return hit
                }
            }
        } else if let array = node as? [Any] {
            for value in array {
                if let hit = findInt(in: value, keys: keys) {
                    return hit
                }
            }
        }
        return nil
    }

    func runEvents(
        config: ServerConfig, apiKey: String, runID: String,
        lastSeq: Int,
        onEnd: (@Sendable (RunEventsEndReason) -> Void)? = nil
    ) -> AsyncStream<RunEventEnvelope> {
        AsyncStream { continuation in
            let task = Task {
                var endReason = RunEventsEndReason.disconnected
                defer { onEnd?(endReason) }
                do {
                    var request = URLRequest(
                        url: config.endpoint(
                            "/v1/runs/\(runID)/events"
                        )
                    )
                    // 事件缓冲只保留约 300 秒且终态后流自
                    // 关：单次订阅超时放宽到 10 分钟与旧
                    // 流同口径，靠服务端关流/终态事件收尾
                    request.timeoutInterval = 600
                    request.setValue(
                        "Bearer \(apiKey)",
                        forHTTPHeaderField: "Authorization"
                    )
                    request.setValue(
                        "text/event-stream",
                        forHTTPHeaderField: "Accept"
                    )
                    if lastSeq >= 0 {
                        request.setValue(
                            String(lastSeq),
                            forHTTPHeaderField: "Last-Event-ID"
                        )
                    }
                    let (bytes, response) = try await streamSession.bytes(
                        for: request
                    )
                    guard let http = response as? HTTPURLResponse,
                          http.statusCode == 200 else {
                        // 404＝缓冲已扫：明确告知上层改走
                        // 状态／transcript 快照，勿空转重挂
                        endReason = .bufferUnavailable
                        continuation.finish()
                        return
                    }
                    var parser = RunEventParser()
                    #if canImport(EventSource)
                    // #22 真切流：/v1/runs/{id}/events 走 RFC 8895 EventSource。
                    // 事件名在 JSON data.event 内（非 SSE event: 行）；
                    // 必须 yield consume(data:) 的返回值——旧写法把
                    // data 行结果丢弃、再用空行 dispatch，导致整路
                    // tool.started / message.delta 全灭，胶囊卡在
                    // 「正在处理」、终端卡只能落定后攒批发。
                    for try await sse in bytes.events {
                        if Task.isCancelled { break }
                        let payload = sse.data
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !payload.isEmpty, payload != "[DONE]" else {
                            continue
                        }
                        if let envelope = parser.consume(
                            line: "data: \(payload)"
                        ) {
                            continuation.yield(envelope)
                        }
                    }
                    #else
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if let envelope = parser.consume(line: line) {
                            continuation.yield(envelope)
                        }
                    }
                    #endif
                    endReason = .liveEnded
                    continuation.finish()
                } catch {
                    // 流断（切后台被掐/网络抖动）只收尾：
                    // 状态机据「未见终态」进结果未知，绝
                    // 不在此映射成网络错误（0.31.0 铁律）
                    endReason = .disconnected
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func stopRun(
        config: ServerConfig, apiKey: String, runID: String
    ) async throws {
        var request = URLRequest(
            url: config.endpoint("/v1/runs/\(runID)/stop")
        )
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue(
            "Bearer \(apiKey)", forHTTPHeaderField: "Authorization"
        )
        request.setValue(
            "application/json", forHTTPHeaderField: "Content-Type"
        )
        request.httpBody = Data("{}".utf8)
        let (_, http) = try await dataRequest(request)
        switch http.statusCode {
        case 200...299, 404, 409:
            // 404/409＝run 已不在活动态（已终态/记录过
            // 期）：停止的目的已达或无从施加，均按受理
            // 处理，终局由对账定性
            break
        case 401, 403:
            throw HermesError.apiKeyRejected
        default:
            throw HermesError.unexpectedStatus(
                endpoint: L10n.string("停止接口"), status: http.statusCode
            )
        }
    }

    func steerRun(
        config: ServerConfig, apiKey: String, runID: String, input: String
    ) async throws -> RunSteerReceipt {
        try await sendJSONDecoding(
            config: config,
            path: "/v1/runs/\(runID)/steer",
            method: "POST",
            endpoint: L10n.string("纠偏接口"),
            body: ["input": .string(input)],
            bearer: apiKey
        )
    }

    func respondRunApproval(
        config: ServerConfig, apiKey: String, runID: String,
        requestID: String?, choice: String, executionGeneration: Int?
    ) async throws {
        // authority 路径要求 body 键集合严格等于
        // {request_id, execution_generation, choice}，因此这两键
        // 必须始终带上（未知时显式 null；有值时再填实值）。
        var payload: [String: Any] = [
            "choice": choice,
            "request_id": requestID ?? NSNull(),
            "execution_generation": executionGeneration ?? NSNull(),
        ]
        var request = URLRequest(url: config.endpoint("/v1/runs/\(runID)/approval"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw HermesError.apiKeyRejected
            }
            throw HermesError.fromHTTPResponse(
                endpoint: L10n.string("运行审批接口"),
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
    }

    func respondRunClarify(
        config: ServerConfig, apiKey: String, runID: String,
        requestID: String, answer: String, executionGeneration: Int?
    ) async throws {
        var payload: [String: Any] = [
            "request_id": requestID,
            "answer": answer,
        ]
        if let executionGeneration {
            payload["execution_generation"] = executionGeneration
        }
        var request = URLRequest(url: config.endpoint("/v1/runs/\(runID)/clarify"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw HermesError.apiKeyRejected
            }
            throw HermesError.fromHTTPResponse(
                endpoint: L10n.string("运行澄清接口"),
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
    }

    func respondRunClientTool(
        config: ServerConfig, apiKey: String, runID: String,
        requestID: String, executionGeneration: Int?,
        result: [String: JSONValue]?, error: String?
    ) async throws {
        // authority 路径的严格形状（设计稿 §1.2）：
        // body 键集合恰为 {request_id, execution_
        // generation, result|error}——result 与
        // error 恰带其一，不许多带、不少带
        var payload: [String: Any] = [
            "request_id": requestID,
            "execution_generation": executionGeneration ?? NSNull(),
        ]
        if let result {
            // JSONValue 对象 → 基础 JSON 对象（往返
            // 一次序列化，保证线上形状与执行器产物
            // 逐字一致、不夹 Swift 侧类型）
            let encoded = try JSONEncoder().encode(
                JSONValue.object(result)
            )
            guard let object = try JSONSerialization.jsonObject(
                with: encoded
            ) as? [String: Any] else {
                throw HermesError.decodingFailed(
                    endpoint: L10n.string("客户端工具答复接口")
                )
            }
            payload["result"] = object
        } else {
            payload["error"] = error
                ?? ClientToolErrorCode.executionFailed
        }
        var request = URLRequest(url: config.endpoint("/v1/runs/\(runID)/client-tool"))
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, http) = try await dataRequest(request)
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw HermesError.apiKeyRejected
            }
            throw HermesError.fromHTTPResponse(
                endpoint: L10n.string("客户端工具答复接口"),
                status: http.statusCode,
                data: data,
                retryAfterSeconds: Self.retryAfterSeconds(from: http)
            )
        }
    }

    func forkServerSession(
        config: ServerConfig, apiKey: String, id: String, title: String?
    ) async throws -> ServerSession {
        // 网关 `POST …/fork`（Bearer）在公网 nginx 常 404。
        // 统一：Dashboard GET 消息 → import 新会话（cookie）。
        _ = apiKey
        let messages = try await sessionMessages(config: config, id: id)
        let source = try? await serverSession(config: config, id: id)
        let seeds = SideChatLink.seedTranscript(
            from: messages.map {
                SeedEntry(
                    role: $0.role,
                    content: $0.content,
                    timestamp: $0.timestamp
                )
            }
        )
        let newID = "oneday-fork-\(UUID().uuidString.lowercased())"
        let forkTitle = title
            ?? source?.serverTitle.map { "\($0)（分支）" }
        let body = SideChatLink.importSessionBody(
            id: newID,
            title: forkTitle,
            model: source?.model,
            messages: seeds,
            lockUpdatedAt: Date().timeIntervalSince1970
        )
        try await importServerSession(
            config: config,
            requestID: SideChatLink.seedRequestID(
                sessionID: newID, messages: seeds
            ),
            expectedRevision: 0,
            sessionBody: body
        )
        return try await serverSession(config: config, id: newID)
    }

    /// 纯原生崩溃日志归档：持久化至工作区 `oneday/crash_reports.json`（零 `/v1/diagnostics/crash-reports` 404）
    func uploadCrashReports(
        config: ServerConfig, apiKey: String, reports: [CrashReportRecord]
    ) async throws -> CrashReportsUploadReceipt {
        guard !reports.isEmpty else { return CrashReportsUploadReceipt(accepted: 0, rejected: 0) }
        let root = (try? await HermesWorkspaceRoot.resolve(using: self, config: config)) ?? ""
        let path = root.isEmpty ? "oneday/crash_reports.json" : "\(root)/oneday/crash_reports.json"
        let isoEncoder = JSONEncoder()
        isoEncoder.dateEncodingStrategy = .iso8601
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601
        var existing: [CrashReportRecord] = []
        if let data = try? await fileData(config: config, path: path),
           let decoded = try? isoDecoder.decode([CrashReportRecord].self, from: data) {
            existing = decoded
        }
        for r in reports.reversed() where !existing.contains(where: { $0.hasSameContent(as: r) }) {
            existing.insert(r, at: 0)
        }
        let trimmed = Array(existing.prefix(50))
        if let encoded = try? isoEncoder.encode(trimmed) {
            let dataURL = "data:application/json;base64,\(encoded.base64EncodedString())"
            try await uploadFile(config: config, path: path, dataURL: dataURL, overwrite: true)
        }
        return CrashReportsUploadReceipt(accepted: reports.count, rejected: 0)
    }

    func listServerCrashReports(
        config: ServerConfig, apiKey: String, limit: Int
    ) async throws -> [ServerCrashReportItem] {
        let root = (try? await HermesWorkspaceRoot.resolve(using: self, config: config)) ?? ""
        let path = root.isEmpty ? "oneday/crash_reports.json" : "\(root)/oneday/crash_reports.json"
        guard let data = try? await fileData(config: config, path: path),
              let decoded = try? JSONDecoder().decode([ServerCrashReportItem].self, from: data)
        else {
            return []
        }
        return Array(decoded.prefix(max(1, limit)))
    }

    /// 纯原生记忆分层：聚合原生 `GET /api/memory` + `GET /api/learning/graph`（零 `/v1/memory/layers` 404）
    func memoryLayers(
        config: ServerConfig, apiKey: String
    ) async throws -> [MemoryLayerSummary] {
        let status = try? await memoryStatus(config: config)
        let graph = (try? await learningGraph(config: config)) ?? .empty
        let memCards = graph.memoryCards.filter { $0.source == "memory" }
        let userCards = graph.memoryCards.filter { $0.source != "memory" }
        let memBytes = Int(status?.builtinFiles["memory"] ?? Double(memCards.reduce(0) { $0 + $1.body.utf8.count }))
        let userBytes = Int(status?.builtinFiles["user"] ?? Double(userCards.reduce(0) { $0 + $1.body.utf8.count }))
        var layers: [MemoryLayerSummary] = [
            MemoryLayerSummary(
                layer: "memory",
                files: memBytes > 0 || !memCards.isEmpty ? 1 : 0,
                entries: memCards.count,
                bytes: memBytes
            ),
            MemoryLayerSummary(
                layer: "user",
                files: userBytes > 0 || !userCards.isEmpty ? 1 : 0,
                entries: userCards.count,
                bytes: userBytes
            ),
            MemoryLayerSummary(
                layer: "procedural",
                files: graph.skillNodes.count,
                entries: graph.skillNodes.count,
                bytes: 0
            ),
        ]
        layers = layers.filter { $0.entries > 0 || $0.bytes > 0 || $0.layer == "memory" || $0.layer == "user" }
        return layers
    }

    /// 纯原生记忆检索：检索原生学习图谱记忆卡 + 技能节点 + 原生会话全文搜索（零 `/v1/memory/search` 404）
    func searchLayeredMemory(
        config: ServerConfig, apiKey: String, query: String,
        limit: Int, mode: String
    ) async throws -> [MemorySearchHit] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        let graph = (try? await learningGraph(config: config)) ?? .empty
        var hits: [MemorySearchHit] = []
        for (idx, card) in graph.memoryCards.enumerated() {
            let titleMatch = card.title.lowercased().contains(needle)
            let bodyMatch = card.body.lowercased().contains(needle)
            guard titleMatch || bodyMatch else { continue }
            hits.append(MemorySearchHit(
                id: "mem:\(card.source):\(idx)",
                title: card.title.isEmpty ? (card.source == "memory" ? "长期记忆" : "用户画像") : card.title,
                layer: card.source == "memory" ? "memory" : "user",
                file: card.source == "memory" ? "MEMORY.md" : "USER.md",
                score: titleMatch ? 0.95 : 0.78,
                recency: card.timestamp,
                snippet: String(card.body.prefix(240)),
                plain: true
            ))
        }
        for node in graph.skillNodes where node.label.lowercased().contains(needle) {
            hits.append(MemorySearchHit(
                id: "skill:\(node.id)",
                title: node.label,
                layer: "procedural",
                file: "SKILL.md",
                score: 0.85,
                recency: node.timestamp,
                snippet: node.category ?? "已学习的技能",
                plain: true
            ))
        }
        if hits.count < limit,
           let sessionHits = try? await searchSessions(config: config, query: query, limit: max(5, limit - hits.count)) {
            for sh in sessionHits {
                hits.append(MemorySearchHit(
                    id: "session:\(sh.id)",
                    title: sh.displayTitle,
                    layer: "episodic",
                    file: nil,
                    score: 0.65,
                    recency: nil,
                    snippet: sh.snippet ?? "",
                    plain: true
                ))
            }
        }
        return Array(hits.prefix(max(1, limit)))
    }

    /// 纯原生记忆洞察：从原生 `GET /api/learning/graph` 映射已学技能与记忆条（零 `/v1/memory/insights` 404）
    func memoryInsights(
        config: ServerConfig, apiKey: String
    ) async throws -> [MemoryInsightItem] {
        let graph = (try? await learningGraph(config: config)) ?? .empty
        var items: [MemoryInsightItem] = []
        for node in graph.skillNodes {
            items.append(MemoryInsightItem(
                id: "skill:\(node.id)",
                rule: node.label,
                scope: node.category ?? "skill",
                votesUp: node.useCount,
                votesDown: 0,
                relapseCount: 0,
                status: (node.state?.lowercased() == "archived") ? "retired" : "active",
                src: node.createdBy ?? "learning_graph"
            ))
        }
        for (idx, card) in graph.memoryCards.prefix(30).enumerated() {
            let summary = card.title.isEmpty ? String(card.body.prefix(80)) : card.title
            guard !summary.isEmpty else { continue }
            items.append(MemoryInsightItem(
                id: "card:\(card.source):\(idx)",
                rule: summary,
                scope: card.source,
                votesUp: 1,
                votesDown: 0,
                relapseCount: 0,
                status: "active",
                src: card.source == "memory" ? "MEMORY.md" : "USER.md"
            ))
        }
        return items
    }

    // MARK: - Cookie

    func clearCookies(config: ServerConfig) {
        guard let storage = session.configuration.httpCookieStorage,
              let host = config.endpoint("/").host else {
            return
        }
        let cookies = storage.cookies ?? []
        for cookie in cookies where cookie.domain.contains(host) || host.contains(cookie.domain) {
            storage.deleteCookie(cookie)
        }
    }

}

enum RewindError: Error {
    /// 400 invalid_params：target 非本会话 active 的
    /// user 行（assistant 行/未知 id/已回收/归档行）
    case invalidTarget
    /// 409 冲突对账后仍未截断、新围栏重试耗尽
    case conflictExhausted
}

/// 空响应类型：用于无返回体的 POST 端点（如发送邮件）
struct EmptyResponse: Decodable {}


/// 密码会话默认实现：Demo 与测试假客户端只走旧
/// login，清 cookie 即登出；真客户端在
/// HermesClient+PasswordSession 覆写全链。
extension HermesClientProtocol {
    func loginPasswordSession(
        config: ServerConfig, username: String, password: String
    ) async throws -> PasswordSessionTokens? {
        try await login(config: config, username: username, password: password)
        return nil
    }

    func refreshPasswordSession(
        config: ServerConfig, tokens: PasswordSessionTokens
    ) async throws -> PasswordSessionTokens {
        throw HermesError.sessionExpired
    }

    func logoutPasswordSession(
        config: ServerConfig, tokens: PasswordSessionTokens?, pushInstallation: UUID?
    ) async {
        clearCookies(config: config)
    }

    func currentPasswordSession(
        config: ServerConfig
    ) -> PasswordSessionTokens? { nil }
}
