# 01 · Dashboard 登录与会话握手

主聊与旁聊使用同一条会话通道。连接状态由 [GatewaySyncClient](../../Sources/OneDayApp/GatewaySyncClient.swift) 管理，握手格式见 [GatewaySyncCore](../../Sources/OneDayCore/GatewaySyncCore.swift)。

1. 使用 Dashboard 地址与账号密码登录 `POST /auth/password-login`。需要续期时用 `POST /auth/native/refresh`。续期令牌会轮换。
2. 登录后向同一 Dashboard 发 `POST /api/auth/ws-ticket`，请求体为 `{}`。每次重连申请新票据。
3. 对 `/api/ws` 发起 WebSocket 升级。HTTPS 地址使用 WSS。`Sec-WebSocket-Protocol` 同时携带 `hermes-gateway-v1` 和 `hermes-gateway-ticket.<一次性票据>`。代理需要透传升级和子协议头，日志应隐去票据与 Cookie。
4. 等待 `gateway.ready` 事件。只有 `payload.session_authority` 和 `payload.resumed_handshake` 都为 `true` 时才继续。任一能力缺失时，App 保留待发消息并提示服务器未启用会话协议。
5. 第一条客户端请求为 JSON-RPC 文本帧 `client.hello`，其中已包括 `capabilities.server_requests`、客户端信息、`watermarks`、`session_epochs` 及可用的 `replay_epoch`。能力在同一请求中声明。
6. `gateway.ready` 双能力为真且 hello 帧已发出，客户端即 publish 就绪开放会话操作，不等 hello 应答。hello 应答异步处理 `per_session_replay` 和 `open_requests`；单次等待 10 秒，超时/失败在同一连接上重试（共 3 次），耗尽只降级（游标会话转快照对账）不关连接。连接断开后重新取票、握手和挂接会话。

## 连接恢复

同一服务器和账号复用连接循环。网络不可用时暂停拨号，恢复后重新握手。使用中的网络接口全部更换时重新连接，仍保留部分接口时先检查连接是否存活。路径变化触发的重连 15 秒至多一次，窗内多次合并为窗末一次。入站静默满 45 秒且心跳连 miss 3 次才判死，单次探活失败不关连接，后续入站帧清零计数。注销或切换账号会停止原循环。

进入后台后保留最长 25 秒的连接宽限期，系统可能提前收回后台执行时间。回到前台后检查现有连接，已暂停的连接重新拨号。宽限到期时刷新空闲 HTTP 连接，保留登录凭据和未完成的请求。恢复时优先办理票据和握手，身份信息等辅助刷新最多让行 5 秒。中枢和服务器详情反映当前连接状态，聊天页对普通重试延迟 4 秒再显示横幅，明确的故障立即显示。

| 状态 | 处理 |
|---|---|
| 等待网络恢复 | 检查本机网络。恢复前不反复重试 |
| 服务器连接中断 | 查看重试倒计时。退避期间可点「立即重试」 |
| 登录已失效 | 打开服务器详情重新登录。网络超时本身不能证明凭据过期 |
| 服务器未启用新版会话协议 | 核对首帧声明和服务端版本，保留待发消息 |

状态判定见[连接状态](../../Sources/OneDayApp/AgentHubStore.swift)，横幅见[聊天顶栏](../../Sources/OneDayApp/ChatView+HeaderAndActions.swift)。

排障时先确认登录和取票，再检查 WebSocket 升级、首帧能力与 hello 回执。Dashboard 首页可访问或插件已安装，只能证明对应服务可用。聊天还需要完成以上握手。

[增量同步](02-incremental-sync.md) · [聊天契约](../chat-turn-contract.md) · [部署](../deploy.md)

## NAS 分容器部署时的消息平台状态

服务器详情和网关页都读取 Dashboard 的 `GET /api/status`。按 `gateway_running`、`gateway_state` 和 `components.gateway.state` 交叉判断。相矛盾时提示“待确认”并禁用启停操作，刷新失败后撤下旧状态。聊天能正常收发只证明会话连接可用。

Hermes 1.0.2 的 Dashboard 与网关即使共享数据卷，也可能隔离进程列表。只读核对两个容器中的进程可见性、网关状态文件和 API Server 的健康响应。若进程存活、健康响应正常，Dashboard 却持续报告停止，检查 Dashboard 是否配置跨容器健康地址。

两个服务都使用 host 网络且 API Server 仅绑定宿主机回环地址时，在 Dashboard 服务的 `environment` 中增加 `GATEWAY_HEALTH_URL=http://127.0.0.1:8642`。桥接网络要填写从 Dashboard 容器可达的网关服务地址。只使用当前部署可信的内网地址，不把 Dashboard 登录凭据发给健康接口。该环境变量适用于当前版本，升级后应核对 Hermes 随版本提供的配置入口。

修改前备份原 Compose 文件，核对服务名、镜像与渲染后的配置差异。空闲时仅重建 Dashboard，复查无参数及当前档案的状态接口与实际渠道列表，并确认网关没有重启。回滚时恢复原配置并只重建 Dashboard。客户端不探测额外端口。
