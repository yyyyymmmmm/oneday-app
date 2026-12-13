# 有天与 Hermes 接口清单

聊天依赖 Hermes Dashboard 的登录会话和 Session Authority。主聊、旁聊、新会话与重连恢复使用同一协议。有天插件在服务器上的标识是 `oneday`。部署方式见[后端说明](../backend/README.md)。

## 连接与聊天

| 用途 | 入口 | 确认依据 |
|---|---|---|
| 登录与续期 | `POST /auth/password-login`、`POST /auth/native/refresh` | Dashboard 的登录会话 |
| WebSocket 取票 | `POST /api/auth/ws-ticket` | 每次连接使用一次性票据 |
| 会话握手 | `/api/ws` → `gateway.ready` → `client.hello` | 首帧启用 `session_authority` 与 `resumed_handshake`，hello 回执包含 `capabilities_result` |
| 新建和恢复 | `session.create`、`session.resume` | 区分持久会话标识与当前连接的运行时标识 |
| 发送和确认 | `prompt.submit`、`prompt.receipt`、`prompt.resolve_unknown` | 普通发送复用 `submission_id`，按 `admission_id` 查询结果 |
| 引导当前回复 | `session.redirect`、`session.steer` | 普通文字默认尝试引导。仅在前者明确返回 `rejected` 且 `delivered=false`，并再次确认同一执行代次后，才可调用后者 |
| 排队 | `prompt.submit` | 选择排队且会话仍忙时携带 `queued=true`。引导返回 `queued` 时须按方法区分归属，见下文 |
| 停止和队列 | `session.interrupt`、`prompt.cancel`、`prompt.resume_queue` | 运行中核对执行代次，排队撤回等待取消回执 |
| 图片 | `image.attach_bytes` | 将图片的 `path`、`mime` 放进 `prompt.submit.attachments`。没有图片时省略此字段 |
| 非图片文件 | `POST /api/files/upload` → `file.attach` | 用上传结果中的服务端路径暂存文件，将返回的 `ref_text` 加入 `api_text`。暂存失败时保留整条消息 |
| 平台配对 | `GET /api/pairing` | 在审核页单独加载，与会话内的工具审批分开 |
| 审批及澄清 | `approval.respond`、`clarify.lock`、`clarify.respond` 或原 JSON-RPC 请求的回复 | 核对会话、执行代次和请求标识 |
| 回放与历史 | `session.events.since`、`GET /api/sessions`、`GET /api/sessions/{id}/messages` | 按会话补帧，缺失或截断时重新核对历史 |

`session.redirect` 返回 `queued` 表示另起一轮，`session.steer` 返回 `queued` 则表示在当前轮下一步生效。两种情况都不能再投一次相同的内容。结果不明时先按会话、受理标识和执行代次核实，不自动补发。

可写会话由服务端创建。收到 `session_read_only` 时保留历史，提示用户选择可写会话。服务端拒绝发送和仍在确认中的请求分别处理。

[握手](spec/01-ws-connection-handshake.md) · [增量同步](spec/02-incremental-sync.md) · [提交与回执](chat-turn-contract.md) · [分段与思考](spec/03-segmentation.md)

## 维护入口与兼容边界

[原生接口调用索引](HERMES-API-INDEX.md)按文件列出可静态识别的 HTTP、WebSocket 和 RPC 调用。更新客户端后运行 `python3 -B Scripts/index-hermes-api.py --write`，持续集成会检查索引与代码是否一致。

| 范围 | 维护位置 | 验证方式 |
|---|---|---|
| Hermes 原生 Dashboard | [客户端协议](../Sources/OneDayApp/HermesClient.swift) 及各功能扩展 | 使用登录档案的服务器 URL 与会话，连接能力由握手和实际响应决定 |
| 实时聊天 | [会话方法和事件](../Sources/OneDayCore/CanonicalChatCore.swift)、[网关](../Sources/OneDayApp/GatewaySyncClient.swift) | 首次连接与重连都检查能力，明确区分运行时会话和持久会话 |
| 有天插件 HTTP | [路径与方法](../Sources/OneDayCore/HodiePluginRoutes.swift)、[服务端声明](../plugin/oneday/dashboard/plugin_api.py) | 修改任一端后执行 `python3 -B Scripts/verify-hodie-routes.py`，对照路由的方法、路径和路径参数 |
| 助手工具 | [工具注册](../plugin/oneday/__init__.py)、[工具声明](../plugin/oneday/plugin.yaml) | 检查 `/status`、实际会话的 `tools.show` 与工具回执。工具按需加载时通过 `tool_search` 查找 |
| 版本与分发 | [发布清单](../Distribution/Hodie/hodie-kit.json) | `python3 -B Scripts/verify-kit-zip.py` 核对归档、技能、插件固定提交及统一版本。插件源码先提交，再构建清单 |

推送和合并检查会自动比对插件路由并校验部署包。路由校验不覆盖查询参数、请求体或返回字段，修改这些内容时需同步更新模型和插件测试。

插件版本见 [plugin.yaml](../plugin/oneday/plugin.yaml)，[兼容性声明](../plugin/oneday/core.py)指定 Hermes 1.0.2 及以上。实际功能还要核对当前 Dashboard、网关和会话各自加载的能力。旧插件可能只能读取订阅、发布动态和列出点子。检测到缺少管理工具时，保留已有列表，并从部署中心检查更新。连接中断、鉴权过期与未安装分别处理。

## 产品功能

以下路径以 `/api/plugins/oneday/` 为前缀。完整方法表见[插件说明](../plugin/oneday/README.md)，可用性判断见[插件能力](spec/04-plugin-capabilities.md)。

| 功能 | 路径 | 说明 |
|---|---|---|
| 能力与注册状态 | `context`、`status` | 前者列出功能和不可用原因，后者供部署中心核对工具注册与设备协议 |
| 收件箱 | `notifications`、`notifications/receipts` | 已读和移除状态独立于聊天回执 |
| 用量 | `analytics/usage`、`analytics/models` | 从会话数据估算，按会话开始时间归因 |
| 头像与文件库 | `identity/avatar`、`files/catalog`、`files/catalog/{id}/ticket`、`files/download` | 目录文件按文件标识申请票据。`DELETE files/catalog/{id}` 隐藏目录记录。工作区文件的下载与删除另走 Dashboard 文件接口 |
| SSH 电脑 | `computers/ssh-key`、`computers/ssh-key/{id}`、`computers/ssh-target` | 由当前档案保管密钥、核对公钥、保存目标或解除绑定。查询接口不回传私钥 |
| 动态和点子 | `feed/*`、`ideas/*` | 讨论和执行返回提交信息，App 通过会话协议发起聊天 |
| 中枢活动 | `activity/runs`、`activity/runs/{id}` | 会话聚合记录，详见[活动来源](hub-activity-retention.md) |
| 记忆 | `memory` | 支持 `memory` 和 `user` 两种目标 |
| 手机工具 | `device/requests` 及 `claim`、`result` | [授权与有效期](device-tools-plugin-design.md) |
| 远程推送 | `push/devices/{installation}` | 仅适用于具备 APNs 权限的签名，见[推送说明](../backend/PUSH.md) |

技能、配置、模型、定时任务和看板使用各自的 Hermes 接口。[工具集请求](../Sources/OneDayApp/HermesClient+AdminAndOps.swift)通过 Dashboard 的 `GET /api/tools/toolsets` 读取列表，通过 `PUT /api/tools/toolsets/{name}` 修改开关。工具集和房间成员管理不参与聊天握手。

## 电脑和模型的作用范围

| 操作 | 数据来源与效果 |
|---|---|
| 绑定托管云电脑 | 每个档案复用一个 Simular Box 记录。保存 API 密钥后启用并测试对应 MCP 服务。桌面状态、截图和接管通过 Box 接口取得，接管前核对当前账号和桌面标识 |
| 配置 SSH 主机或内网电脑 | 内网电脑通过 Tailscale 地址接入同一 SSH 流程。保存配置只核对目标与密钥。用户在目标机授权公钥后，需主动确认切换中枢电脑才能修改整个档案的终端配置。登录结果在新会话确认 |
| 选择聊天模型 | 从 Dashboard 的 `/api/config` 和 `/api/model/options` 获取默认值与候选。选择按会话保存，最近使用按账号记录服务商与模型组合。隐藏服务商只影响本机选择器。以上操作都不改服务器默认模型 |

实现见[电脑连接](../Sources/OneDayApp/ComputerConnectionsClient.swift)、[桌面接管](../Sources/OneDayApp/CloudComputerTakeoverView.swift)、[模型目录](../Sources/OneDayApp/AppState+ModelCatalog.swift)与[会话选择](../Sources/OneDayApp/AppState.swift)。

## 卡片与安全输入

[系统提示词](../hermes-native-skills-cn/standing-context/SYSTEM_PROMPT.md)说明选卡时机，[聊天卡片技能](../hermes-native-skills-cn/skills/claude-chat-cards/SKILL.md)列出字段与示例。Hermes 会按初始工具列表筛选可见技能。发卡工具可以按需加载，技能不能用 `requires_tools` 把自己隐藏。先在会话中查找可用工具，找不到时如实退回文字。可见性不授予工具权限。

[插件](../plugin/oneday/__init__.py)的 `oneday_post_card` 返回 `fence`。助手须将它原样写入最终回复。客户端只解析助手正文中的合法卡片块，不验证生成来源，也不会从工具日志自动补发。普通表格不会转成卡片。文件附件另有独立的交付路径。验收时分开检查自然语言请求是否选卡、工具是否成功、正文是否包含卡片和重开会话后能否显示。

见[类型校验](../Sources/OneDayCore/CardFence.swift)、[展示模型](../Sources/OneDayCore/CardFencePresentation.swift)和[文档预览](../Sources/OneDayCore/CardFenceDocuments.swift)。购物车复用商品协议的 `data.lines`。选项通过 `clarify` 发起。连接卡展示权限和目标站点，需用户核实后打开。HTML 仅做静态预览，禁止脚本和表单，文件引用使用登记的 SHA-256。

密码库交互只接收 Hermes 专用请求 `vault.save_login`、`vault.unlock_prompt` 和 `vault.code`。提交时核对原会话、连接、请求编号和服务器快照，仅通过加密连接向目标 Hermes 发送。拒绝用空字符串。敏感值不写进消息、发件箱或应用日志。新请求、撤回、重连与超时由[安全输入队列](../Sources/OneDayApp/HermesVaultPrompts.swift)处理。打开登录站点或发出响应都不能作为登录成功的证明。

## 内容刷新与更新提醒

页面打开和回到前台只同步列表。下拉时先读取列表，再由当前账号的无标题隐藏会话提交一次查新。动态依赖 `oneday_feed_brief`、`oneday_feed_manage` 和 `oneday_feed_publish`。点子依赖 `oneday_ideas_list`、`oneday_feed_brief` 和 `oneday_idea_propose`。会话标识和提交回执按账号与页面保存，断线后优先核对上次提交。完成后重新读取列表，以新增记录数显示结果。明细编辑走 `oneday_feed_manage` 或 `oneday_idea_manage`。写操作由用户授权，`confirm` 是工具参数，不能当成独立的系统审批凭证。

下拉不会建立计划。定时运行时间和时区以 Hermes 当前档案的计划为准。后台版本和插件版本分别核对，应用内更新提醒按服务器与账号去重。部署清单的版本号不替代服务器实际运行版本。

## 部署中心的增量更新

[部署流程](../Sources/OneDayApp/QuickDeployView.swift)使用[部署指纹和配置补丁](../Sources/OneDayCore/QuickDeployDeployConfig.swift)。发布清单校验完整压缩包，服务器写入按文件和配置键计算差异。技能按实际目标目录和相对路径比对。提示词的工作区副本、家目录副本和配置各自核对，保留自改内容。配置只提交待写入的嵌套字段，Hermes 在当前档案内合并，客户端回读验证。没有新增定时任务的默认动作。

官方包、推荐范围、工作区已有记录、插件与网关已核验且版本符合时，可直接更新有变化的工作区项。确认后如果服务器档案、部署标记或插件状态改变，应停止本次更新。首次部署、替换插件代码、自定义范围和新增任务仍需确认。插件由 Hermes 按固定提交整体安装。Dashboard 可能继续使用旧路由，已加载版本的判定见[插件能力](spec/04-plugin-capabilities.md)。
