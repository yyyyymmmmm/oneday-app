# OneDay 的 Hermes 后端

形态定版（2026-12-11 治本施工图，2026-12-12 四期清仓落地）：
**官方原装 Hermes 钉 release tag v1.0.2（官方镜像
`nousresearch/hermes-agent:v1.0.2`）+ 一个 OneDay 插件
（`plugin/oneday`）+ App + 自营 sealed 推送 relay**。
不动官方源码、无补丁、无自建镜像；自创产品面全在插件命名空间
`/api/plugins/oneday/…`。接口清单见
[../docs/API-SURFACE.md](../docs/API-SURFACE.md)，契约 spec 见
`../docs/spec/`，推送见 [PUSH.md](PUSH.md)，验收清单见
[TASKS.md](TASKS.md)。

## 实例形态

每位用户一个独立实例：独立数据卷、私有凭据、独立路由。
[compose.yaml](compose.yaml) 即现行跑法——官方镜像双服务
（gateway + dashboard，各自官方命令），插件目录只读挂载到
`HERMES_HOME/plugins/oneday`，SOUL 模板与三个基础技能
（聊天卡片、Markdown 文档、点子捕捉）只读挂到官方镜像模板目录，
首启由 Hermes 写入数据卷、技能由 `skills_sync` 管指纹更新。
宿主端口只绑回环，公网入口由部署方反代已认证用户到所属实例。
每实例单独生成并持久保存 32 字节随机签名密钥，Dashboard 与
Gateway 共用；密码哈希按上游 basic_auth 格式生成。
备份与恢复的单位是实例数据卷（升级前必备，DB schema 升上去
回不去，备份是唯一回滚）。

首启后启用插件一次（dashboard 插件页或容器内
`hermes plugins enable oneday`）并重启；App 以
`GET /api/plugins/oneday/context` 能力串预检，
插件缺席时给安装引导不崩。已有原装 Hermes（非 compose
整包）则一条命令装插件：
`hermes plugins install yyyyymmmmm/oneday-app/plugin/oneday --enable`，
或在 App 内代装同一标识（见 `../plugin/oneday/README.md`）。

升级 = 换官方镜像 tag + 跑 parity 审计看契约 diff + 插件能力串
降级判定 + 数据卷备份后重建容器；回滚 = 旧 tag + 备份恢复。
不再整树重建镜像、不钉 main 漂移头。

## 业务归属

| 功能 | 实现归属 |
| --- | --- |
| 聊天、审批、会话 | 上游 canonical WS（`/api/ws`，submission_id 幂等、steer/stop/resolve-unknown 原生动词）；App 保发件箱/账本/未知态，只换投递口 |
| 登录 | Dashboard basic 原生 + WS 一次性票据；App 不静默取网关钥匙，网关 Bearer 只认用户自备密钥 |
| 动态、点子、台账、回执 | OneDay 插件（plugin_db SQLite）；生成走原生 cron + 插件工具 |
| 记忆 | 上游 learning 原生图谱 + 插件 memory CRUD（import 幂等迁移存量） |
| 文件、头像 | 插件 files/catalog 面 + 围栏 file 卡；入站附件走结构化附件/file.attach 原生 |
| 卡片 | 声明式围栏块：插件 `oneday_post_card` 校验后随历史落盘，App 复验原生渲染；选项走 clarify、连接走 connection.request |
| 设备工具 | 插件四件（location/calendar/reminders/appearance），grant 属手机默认关，wait-v1 租约等待 |
| 活动、用量 | 插件近似/估算口径并在页面标注：活动由 sessions/messages 派生（basis=approximate），用量读 stock sessions 聚合（estimate，aux 可能漏计） |
| 云电脑 | 上游原生插件目录 `simular-box`（目录安装 + MCP 注册表状态 + `MCP_BOX_API_KEY` 存实例 .env） |
| 推送 | 插件登记 + sealed 信封发送端，APNs 钥匙只在自营 relay（见 PUSH.md） |
| Web 面 | 官方 Webapp；自研 web shell 已退役 |
| 技能与设置 | Hermes 保存技能/配置/模型；App 原生管理页，值以服务端为准 |

## 历史口径（冻结，仅供追溯）

2026-12-12 前实例跑自建镜像 + 11 个补丁；补丁已整删清零，
功能去向逐件：feed/ideas/inbox/analytics/activity/memory/
files/avatar/push 进插件，Box 改原生目录，busy/steer/stop/
unknown 改 canonical 原生，webui 改官方 Webapp，静默取钥匙
整删。旧历史文本标记（`[[card:]]`/`[[deliver:]]`/`[[vreq:]]`）
降级纯文本显示，内容不丢。新补丁、新自建镜像一律不许。
