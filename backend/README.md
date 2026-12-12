# 有天 · Hodie 的 Hermes 后端

本仓使用官方 `nousresearch/hermes-agent:v1.0.2` 镜像和 有天插件。聊天通过 Dashboard 登录和 Session Authority 运行。个人签名构建无需部署 APNs 中继。

[接口清单](../docs/API-SURFACE.md) · [部署](../docs/deploy.md) · [推送](PUSH.md) · [验收](TASKS.md)

## 实例形态

每位用户使用独立实例、数据卷、私有凭据和路由。[compose.yaml](compose.yaml) 使用官方镜像启动 Gateway 与 Dashboard。宿主端口只绑定回环地址，反向代理将已认证用户转到所属实例。每个实例应分别生成并持久保存 32 字节随机签名密钥，Dashboard 和 Gateway 共用。升级前先备份数据卷。需要回滚时使用旧镜像和原数据卷备份。

### 使用有天部署包

对于已有 Hermes 实例，在有天的「设置 → 部署中心」选择部署内容。部署包内含插件，安装时由 Hermes 的原生 CLI 启用。离线安装和检查方式见[插件说明](../plugin/oneday/README.md)。

### 使用仓库的 Compose 配置

Compose 将插件目录只读挂载到 \`$HERMES_HOME/plugins/oneday\`。这类实例需由部署方在宿主机更新挂载源并重建服务，客户端无法覆盖只读目录。SOUL 模板和三个基础技能分别挂载到官方镜像的模板目录与技能目录。首启由 \`plugin-init\` 启用有天插件和 Dashboard 密码认证。不要把密码写进工作区、部署提示词或插件记忆。

### 核对安装

\`GET /api/plugins/oneday/context\` 返回当前可用能力。\`GET /api/plugins/oneday/status\` 返回插件版本、设备协议以及当前进程能核验的工具注册结果。Dashboard 和网关使用不同进程时，应另行核对当前会话的工具列表。

## 业务归属

| 功能 | 实现归属 |
| --- | --- |
| 聊天、审批、会话 | `/api/ws` 会话握手后，使用 `session.create` 或 `session.resume`。普通发送用 `prompt.submit`，回执用 `prompt.receipt`，引导用 `session.redirect` |
| 登录 | Dashboard 密码登录和 `POST /api/auth/ws-ticket` 一次性票据。反向代理把 `/auth/` 和 `/api/` 交给同一 Dashboard，保留 WebSocket 升级和子协议 |
| 动态、点子、台账、回执 | 有天插件使用 plugin_db SQLite，定时生成按需选择 Hermes 原生任务 |
| 记忆 | Hermes 原生记忆独立保存。有天插件条目由天天按需检索，工作区 MEMORY.md 和 INBOX.md 为用户可编辑笔记 |
| 文件、头像 | 交付文件从当前档案工作区或插件资料库登记，凭目录票据下载。入站附件走原生结构化附件 |
| 卡片 | 插件 `oneday_post_card` 校验声明式围栏，App 复验并原生渲染，交互选项使用 clarify |
| 设备工具 | 位置、日历、提醒和外观按手机独立授权。设备协议 v2 绑定安装和认领 ID，写操作需要独立授权及幂等键 |
| 活动、用量 | 插件近似/估算口径并在页面标注：活动由 sessions/messages 派生（basis=approximate），用量读 stock sessions 聚合（estimate，aux 可能漏计） |
| 云电脑 | 当前档案的电脑清单与选择只返回安全摘要。Simular Box 走 MCP，SSH 的身份与目标由 Dashboard 鉴权后写入当前档案的受保护目录 |
| 推送 | 个人签名构建无 APNs。其他构建需配置推送权限和[中继](PUSH.md) |
| Web 面 | 官方 Webapp；自研 web shell 已退役 |
| 技能与设置 | Hermes 保存技能/配置/模型；App 原生管理页，值以服务端为准 |

## 验证聊天

检查[握手](../docs/spec/01-ws-connection-handshake.md)后，在主聊和旁聊各发送一条不同内容，确认回复分别落在原会话。断线重连时核对[回执与历史](../docs/chat-turn-contract.md)。普通消息不依赖插件安装状态。
