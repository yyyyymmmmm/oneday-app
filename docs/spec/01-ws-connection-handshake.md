# 01 · Dashboard 登录与会话握手

主聊与旁聊使用同一条会话通道。连接状态由 [GatewaySyncClient](../../Sources/OneDayApp/GatewaySyncClient.swift) 管理，握手格式见 [GatewaySyncCore](../../Sources/OneDayCore/GatewaySyncCore.swift)。

1. 使用 Dashboard 地址与账号密码登录 `POST /auth/password-login`。需要续期时用 `POST /auth/native/refresh`。续期令牌会轮换。
2. 登录后向同一 Dashboard 发 `POST /api/auth/ws-ticket`，请求体为 `{}`。每次重连申请新票据。
3. 对 `/api/ws` 发起 WebSocket 升级。HTTPS 地址使用 WSS。`Sec-WebSocket-Protocol` 同时携带 `hermes-gateway-v1` 和 `hermes-gateway-ticket.<一次性票据>`。代理需要透传升级和子协议头，日志应隐去票据与 Cookie。
4. 等待 `gateway.ready` 事件。只有 `payload.session_authority` 和 `payload.resumed_handshake` 都为 `true` 时才继续。任一能力缺失时，App 保留待发消息并提示服务器未启用会话协议。
5. 第一条客户端请求为 JSON-RPC 文本帧 `client.hello`，其中已包括 `capabilities.server_requests`、客户端信息、`watermarks`、`session_epochs` 及可用的 `replay_epoch`。能力在同一请求中声明。
6. 收到有效 `capabilities_result` 后，客户端才开放会话操作，并处理 `per_session_replay` 和 `open_requests`。连接断开后重新取票、握手和挂接会话。

排障时先确认登录和取票，再检查 WebSocket 升级、首帧能力与 hello 回执。Dashboard 首页可访问或插件已安装，只能证明对应服务可用。聊天还需要完成以上握手。

[增量同步](02-incremental-sync.md) · [聊天契约](../chat-turn-contract.md) · [部署](../deploy.md)
