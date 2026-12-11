# WS 同步规格（一期第 3/4/6 条，2026-12-11）

发送本期仍走 runs；本规格只管只读同步连接层。
实现：`Sources/OneDayCore/GatewaySyncCore.swift`（纯判定）、
`Sources/OneDayApp/GatewaySyncClient.swift`（socket 本体）。

## Wire behavior

- 连接：`POST /api/auth/ws-ticket` 铸一次性票据，升级
  `/api/ws` 时子协议带 `hermes-gateway-v1` +
  `hermes-gateway-ticket.<ticket>`（canonical authority 方言）。
- 首帧 `gateway.ready`（method=event）：判 authority 只认
  `payload.session_authority`，`/api/status` 的 gateway
  stopped 是误导信号（零期实证）。
- 每 socket 必发两帧（流水线连发）：`client.capabilities`
  （`server_requests:true` + client 身份；不发则
  approval/clarify 等 server→client 请求被 fail-fast）与
  `client.hello`（capabilities + watermarks +
  session_epochs，单往返拿 `capabilities_result`、
  `per_session_replay`、`open_requests`）。hello 被拒
  （无 authority 的旧后端 -32601）时同 socket 已有
  capabilities，降级只收 `sessions.changed`，不重拨。
- 回放窗判定：连续补帧 applied；首帧/窗内跳号 gapRepair
  （再发 `session.events.since` 从水位补）；truncated /
  snapshot_required / epoch 变更转快照（历史重读）；
  `not_found` 删水位，其余错误保水位下次再问。
- `sessions.changed`：per-profile 单调 seq +
  broadcast_id 去重，驱动名单同步；legacy 空 payload
  按 full_refresh。直播会话帧（params 带
  session_id/seq）推进水位账（上限 256 会话，落盘
  UserDefaults 按服务器规范地址分键）。
- 重连梯：full-jitter，基 0.3s 翻倍、15s 封顶。

真实例对照（2026-12-11 NAS 直连 127.0.0.1:9119，
Hermes v1.0.0）：ready 帧 session_authority /
resumed_handshake / change_events / heartbeat 均为 true；
capabilities 与 hello 流水线连发均正常回帧，
server_requests 20 项、canonical_clarify_batch /
device_bridge / client_activity 均为 true；
watermark=0 的旧会话回放窗为 truncated +
snapshot_required（events 空、latest_seq 0），与本规格
truncated 转快照判定一致。

## Client policy

- 恢复三段夹逼：events.since 补帧 → activate 快照
  （历史为准，走既有对账/尾同步）→ 尾部 events.since
  收口；整轮重走有界（3 次），不原地死等。
- 切后台：立即 flush 落盘，连接 grace 25 秒，超限断开；
  回前台重挂（hello 水位补帧）+ 既有对账重读。
- cache-first：冷启先挂本地 transcript、输入不阻塞，
  WS 后台握手；未就绪时发件箱排队条目底部显示
  「排队发送中」，25 秒宽限内就绪按序 drain，超时
  整批退回输入框（持久化用现发件箱）。
- 僵尸删除（同批）：轮询哨兵（runStatus 2.5 秒轮询）、
  事件总线演示面（/api/events 手动连接页）、伴生探测
  恒 missing 段（probeCompanion / gatewayChannels /
  CompanionProbe 全套）。

## 已知缺口

- 发送/停止/审批仍走 runs 与既有回控，canonical 发送
  迁移在二期；open_requests 本期只解析不消费。
- 快照段只发信号给既有对账，不直接用回放事件重建
  transcript（分段 reducer 在一期第 5 条）。
- multiplex_profiles 多 profile 水位未分账，hello 未带
  session_profiles（一用户一实例拓扑下暂不需要）。
