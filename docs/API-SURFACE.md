# Hermes 接口面对接清单（官方原装 v1.0.2 + OneDay 插件）

> 口径定版（2026-12-11 治本施工图一期第 10 条）：官方原装钉 release tag
> **v1.0.2**（`750c82d8c6ea`）+ 一个 OneDay 插件，**不动官方源码**。
> 自创产品面一律收进插件命名空间 `/api/plugins/oneday/…`（Dashboard
> 鉴权门之后）；聊天迁 canonical authority 方言。实例现跑 v1.0.0，
> 升 v1.0.2 与插件安装在一期同批验收，未验收前不得把下表「一期」
> 行读作线上已通。旧版 OpenAPI 快照已整删，不再作为接口依据；
> 上游契约以 parity 台账 + 审计脚本对目标 tag 的实跑清单为准。

## 鉴权与通道

| 面 | 通道 | 鉴权 | 状态 |
|---|---|---|---|
| 管理/产品面 | Dashboard REST `/api/…` | Dashboard 会话（basic provider 上游原生） | 现行 |
| 聊天/同步 | WS `/api/ws`（canonical authority） | 同 Dashboard 鉴权门 | 一期连接层+增量同步施工中；发送二期迁入，一期发送仍走 runs |
| 插件产品面 | `/api/plugins/oneday/…` | 同 Dashboard 鉴权门 | 一期迁移中 |
| 看板 | 上游 kanban 插件 `/api/plugins/kanban/…` + WS `/events` | 同上 | 一期去轮询施工中，不做自家插件 |

判 authority 只认 WS ready 帧（`session_authority:true`、
`resumed_handshake:true`，零期在 v1.0.0 真实例实抓）；`/api/status`
的 gateway 状态是误导信号，不作判定依据。

## OneDay 插件面（`/api/plugins/oneday/…`）

每条 operation 绑一个 feature 能力串，请求前预检；插件未装/能力
缺失时 App 隐藏入口不崩，404 映射为 pluginRequired 提示装/升级
插件（体例见 [spec/04-plugin-capabilities.md](spec/04-plugin-capabilities.md)）。
存储用官方 plugin-data SQLite（`plugin_db()`），不改核心表。

| 能力 | 路径（命名空间下） | 所属期 | 状态 |
|---|---|---|---|
| 能力串 context | `native/context` 一次返回 pluginVersion+features+unavailable 原因码表 | 一期 | 施工中，验收以原装 v1.0.2 实返为准 |
| inbox 回执 | 插件路由（原回执面迁入） | 一期 | 施工中 |
| analytics | 插件路由（原产品面迁入） | 一期 | 施工中 |
| 头像 | 插件路由+存储 | 一期 | 施工中 |
| 文件库列举/下载 | 插件路由；入站改 WS `file.attach` 原生 | 一期 | 施工中 |
| 推送登记+发送端 | 插件路由；APNs 钥匙在自营 relay，插件只交 sealed 信封 | 一期 | 施工中，不留发送端桩 |
| 动态 feed | `feed…`（生成管线进插件 Python，周期靠原生 cron） | 二期 | 未实现；一期不动旧面 |
| 点子 ideas | 插件 SQLite+REST+agent 工具，派发改 WS canonical | 二期 | 未实现；一期不动旧面 |
| 活动账（降级版） | hook + `sessions.changed` 近似记账，页面标注近似口径 | 二期 | 未实现；权威性降级明说 |
| 月用量（降级版） | 读 sessions 聚合估算，页面标注估算口径，或整删该面 | 二期 | 未实现；精确口径不冒充 |
| 记忆 CRUD 补面 | 切上游 learning 原生 + 插件补 CRUD，存量迁移 | 三期 | 未实现 |
| 设备工具 | plugin.request + 双通道兜底，四件不扩，wait-v1 等待语义 | 三期 | 设计定版，未落地 |

插件纪律：只用文档化 PluginContext，不 monkey-patch 核心、
不 import 内部路径；插件是同进程全权 Python，信任靠官方安全
扫描 + 用户同意，安全扫描拦截不许绕过。

## 官方原生面（不自创、不包一层）

会话、技能、档案、配置、定时（cron jobs/blueprints）、看板
（kanban）、learning 记忆、模型目录等一律走上游原生 REST/WS；
忙时 steer/stop/resolve-unknown、文件入站 `file.attach`、
basic 登录均为上游原生，不再有自家等价实现。逐项覆盖与判定
见 parity 台账（仓外 `parity/upstream-parity.md`），本文件不复制
上游全量路由表——全量清单由审计脚本对目标 tag 机器生成。

## 旧补丁面退役表（标注退役期，不许新代码引用）

| 旧面 | 去向 | 退役期 |
|---|---|---|
| 11 个补丁整体（改官方本体） | 产品面进插件、平台面删改原生、僵尸整删 | 一至四期分批，四期补丁集整删 |
| password_session 网关放行 | WS 走 Dashboard 鉴权门 + basic 原生 | 二期 |
| busy 三选 / dead-epoch | steer/stop/resolve-unknown 原生，发送恒 queue intent | 二期 |
| 自家 webui 本体与视觉层 | 官方 Webapp 为 Web 入口 | 二期 |
| 文件入站 transfer tier、票据 TTL 改核心部 | WS `file.attach` 原生 | 二期 |
| env reveal（含收窄逻辑） | 删；WS 鉴权后不再需要静默取密钥 | 二期 |
| `POST /v1/runs` 投递及 runs 事件/状态/steer（已退役） | WS canonical `prompt.submit` + `submission_id` 幂等；事件/控制走 canonical verbs | 二期已删 App 投递/事件/状态/控制面；服务端旧面四期清仓 |
| `/api/feed`、点子补丁面 | 插件命名空间（见上表） | 二期 |
| 文本标记族（卡片/交付/凭据标记） | 声明式围栏块 + clarify/connection.request 分流 | 三期 |
| Box 自家实现 | 上游插件目录原生 | 二至三期随文件面收口 |

## 契约 spec 索引

- [spec/01-ws-connection-handshake.md](spec/01-ws-connection-handshake.md) — WS 连接与握手
- [spec/02-incremental-sync.md](spec/02-incremental-sync.md) — 增量同步
- [spec/03-segmentation.md](spec/03-segmentation.md) — 分段
- [spec/04-plugin-capabilities.md](spec/04-plugin-capabilities.md) — 插件能力串
