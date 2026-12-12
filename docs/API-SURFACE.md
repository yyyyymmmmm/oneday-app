# OneDay 与 Hermes 接口清单

聊天依赖 Hermes Dashboard 的登录会话和 Session Authority。主聊、旁聊、新会话与重连恢复使用同一协议。OneDay 插件提供附加功能。部署方式见[后端说明](../backend/README.md)。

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
| 审批及澄清 | `approval.respond`、`clarify.respond` 或原 JSON-RPC 请求的回复 | 核对会话、执行代次和请求标识 |
| 回放与历史 | `session.events.since`、`GET /api/sessions`、`GET /api/sessions/{id}/messages` | 按会话补帧，缺失或截断时重新核对历史 |

`session.redirect` 返回 `queued` 表示另起一轮，`session.steer` 返回 `queued` 则表示在当前轮下一步生效。两种情况都不能再投一次相同的内容。结果不明时先按会话、受理标识和执行代次核实，不自动补发。

可写会话由服务端创建。收到 `session_read_only` 时保留历史，提示用户选择可写会话。服务端拒绝发送和仍在确认中的请求分别处理。

[握手](spec/01-ws-connection-handshake.md) · [增量同步](spec/02-incremental-sync.md) · [提交与回执](chat-turn-contract.md) · [分段与思考](spec/03-segmentation.md)

## 产品功能

以下路径以 `/api/plugins/oneday/` 为前缀。完整方法表见[插件说明](../plugin/oneday/README.md)，可用性判断见[插件能力](spec/04-plugin-capabilities.md)。

| 功能 | 路径 | 说明 |
|---|---|---|
| 能力 | `context` | 版本、可用功能、不可用原因及操作表 |
| 收件箱 | `notifications`、`notifications/receipts` | 已读和移除状态独立于聊天回执 |
| 用量 | `analytics/usage`、`analytics/models` | 从会话数据估算，按会话开始时间归因 |
| 头像与文件库 | `identity/avatar`、`files/catalog`、`files/catalog/{id}/ticket`、`files/download` | 目录文件按文件标识申请票据。工作区路径文件使用 Dashboard 的 `/api/files/download`。本地已有副本可继续查看 |
| 动态和点子 | `feed/*`、`ideas/*` | 讨论和执行返回提交信息，App 通过会话协议发起聊天 |
| 中枢活动 | `activity/runs`、`activity/runs/{id}` | 会话聚合记录，详见[活动来源](hub-activity-retention.md) |
| 记忆 | `memory` | 支持 `memory` 和 `user` 两种目标 |
| 手机工具 | `device/requests` 及 `claim`、`result` | [授权与有效期](device-tools-plugin-design.md) |
| 远程推送 | `push/devices/{installation}` | 仅适用于具备 APNs 权限的签名，见[推送说明](../backend/PUSH.md) |

技能、配置、模型、定时任务和看板使用各自的 Hermes 接口。工具集和房间成员管理等独立服务按需配置，不参与聊天握手。
