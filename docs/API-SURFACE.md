# Hermes 接口面对接清单（官方原装 v1.0.2 + OneDay 插件）

> 口径定版（2026-12-11 治本施工图一期第 10 条）：官方原装钉 release tag
> **v1.0.2**（`750c82d8c6ea`）+ 一个 OneDay 插件，**不动官方源码**。
> 自创产品面一律收进插件命名空间 `/api/plugins/oneday/…`（Dashboard
> 鉴权门之后）；聊天迁 canonical authority 方言。实例已于 2026-12-12 升官方
> 镜像 v1.0.2 并复验（health/context/路由/ready 帧），插件同批在位。旧版 OpenAPI 快照已整删，不再作为接口依据；
> 上游契约以 parity 台账 + 审计脚本对目标 tag 的实跑清单为准。

## 鉴权与通道

| 面 | 通道 | 鉴权 | 状态 |
|---|---|---|---|
| 管理/产品面 | Dashboard REST `/api/…` | Dashboard 会话（basic provider 上游原生） | 现行 |
| 聊天/同步 | WS `/api/ws`（canonical authority） | 同 Dashboard 鉴权门 | 二期已迁：prompt.submit/admission/忙时三选/停-取消-续跑/结构化附件，真服验收全项实证 |
| 插件产品面 | `/api/plugins/oneday/…` | 同 Dashboard 鉴权门 | 已实装 NAS 实例（v1.0.2 复验），context/activity/analytics 实通；push 待 relay 配置 |
| 看板 | 上游 kanban 插件 `/api/plugins/kanban/…` + WS `/events` | 同上 | 去轮询已落地，不做自家插件 |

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
| 能力串 context | `GET context` 返回 pluginVersion+features+unavailable 原因码表 | 一期 | NAS 实返：11 features，push=relay_not_configured |
| inbox 回执 | `notifications` 插件路由 | 一期 | NAS 实通 |
| analytics | `analytics/usage`、`analytics/models` | 一期 | 插件读 sessions 只读聚合（NAS 实返真实数），estimate 口径标注、aux 可能漏计 |
| 头像 | `avatar` 插件路由+plugin_db 存储 | 一期 | NAS 实通（无状态时 404） |
| 文件库下载 | `files/download`、`files/catalog`（列举走官方原生 `/api/files`）；入站走结构化附件 | 一期 | NAS 实通 |
| 推送登记+发送端 | `push/devices/{id}` 登记/注销，发送走 agent 工具 `oneday_push_send`；APNs 钥匙在自营 relay | 一期 | 路由实通，sender_available=false（relay 未配置） |
| 动态 feed | `feed/status`、`feed/units`、`feed/brief` | 二期 | NAS 实通 |
| 点子 ideas | `ideas` 插件 SQLite+REST+agent 工具 | 二期 | NAS 实通 |
| 活动账（降级版） | `activity/runs[/{id}]` sessions/messages 派生，basis=approximate | 二期 | NAS 实通真实记录；App 活动页已切插件面 |
| 月用量（降级版） | analytics 估算口径 | 二期 | sessions 聚合 month_to_date，session_started_at 归因标注 |
| 记忆 CRUD | `memory` list/create/delete（target=memory\|user，按 id 幂等） | 三期 | NAS 实通；App 已切插件 CRUD，图谱/节点详情仍走上游 learning 原生 |
| 设备工具 | `device/requests` wait-v1 租约（list/claim/result，建租约走四件 agent 工具，首回执胜） | 三期 | NAS 实通；App grant/connect card+租约轮询已接线，真机续跑待真机验 |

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
| env reveal（含收窄逻辑） | App 静默取 API_SERVER_KEY 整删；余用户主动 reveal 走上游原生 | 已退役（2026-12-12） |
| `POST /v1/runs` 投递及 runs 事件/状态/steer（已退役） | WS canonical `prompt.submit` + `submission_id` 幂等；事件/控制走 canonical verbs | 二期已删 App 投递/事件/状态/控制面；服务端旧面四期清仓 |
| `/api/feed`、点子补丁面 | 插件命名空间（见上表） | 二期 |
| 文本标记族（卡片/交付/凭据/媒体标记） | 声明式围栏块 `oneday-card` + clarify/connection.request 分流 | 三期已删（2026-12-12）：围栏呈现层接通后整族删除，旧历史降级纯文本 |
| Box 自家实现 | 上游插件目录 `simular-box` 原生（目录安装+MCP_BOX_API_KEY） | 已退役（2026-12-12，旧路由 NAS 实查 404） |

## 契约 spec 索引

- [spec/01-ws-connection-handshake.md](spec/01-ws-connection-handshake.md) — WS 连接与握手
- [spec/02-incremental-sync.md](spec/02-incremental-sync.md) — 增量同步
- [spec/03-segmentation.md](spec/03-segmentation.md) — 分段
- [spec/04-plugin-capabilities.md](spec/04-plugin-capabilities.md) — 插件能力串
