# Spec 01 · WS 连接与握手

> 体例：wire behavior / client policy / limitations 分明，含已知缺口。
> 依据：治本施工图一期第 3 条、零期 ready 帧实抓（phase0-ready）。
> 本篇是契约，不是实现证明；状态以「实现状态」表为准。

## 实现状态

| 项 | 所属期 | 状态 |
|---|---|---|
| 每 socket 发 `client.capabilities` | 一期 | 施工中（线 B），未在本线验证 |
| `client.hello` 单往返握手（能力+水位） | 一期 | 施工中；零期真实例（v1.0.0）已实抓 ready 帧与 hello 接受形态 |
| WS 重连梯（full-jitter 0.3s 基、15s 封顶） | 一期 | 施工中（学 HQ） |
| 发送迁 canonical `prompt.submit` | 二期 | 二期核心+WS RPC 已落（CanonicalChatCore/GatewaySyncClient 动词）；主发送链切换待 canonical 事件消费接线，见 docs/chat-turn-contract.md 已知缺口 |
| multiplex_profiles 与一用户一实例相冲的关/绕实证 | 一期 | 待同批验，未结论 |

## Wire behavior（线上行为）

- 通道：Dashboard 鉴权门之后的 WS `/api/ws`，canonical authority
  方言；不迁 legacy sidecar（无幂等键）。
- 每条 socket 必须发 `client.capabilities`：不发则 approval/clarify
  类 server 请求被拒（官方 breaking 变更）。
- `client.hello` 单往返完成握手：客户端报能力与同步水位
  （watermarks，见 spec 02），服务端回 ready 帧。
- ready 帧判 authority：`session_authority:true`、
  `resumed_handshake:true`（零期实抓）；hello 回帧含
  server_requests 全集（零期实抓 20 项）与
  `canonical_clarify_batch` / `device_bridge` 能力位。
- 同 `submission_id` 两次 `prompt.submit` 返回同一 admission、
  只跑一轮（零期真实例 exactly-once 实证）；发送面正式迁移在
  二期，一期不得据此宣称 App 已走 canonical 发送。

## Client policy（客户端策略）

- 判 authority 只认 ready 帧；`/api/status` 的 gateway 状态
  （如 stopped）是误导信号，不作连接判定。
- 断线重连走 full-jitter 退避梯：0.3s 基、15s 封顶；重连后
  重新发 capabilities + hello 带水位，不假设旧 socket 状态存活。
- 能力判定保三态（可用 / 不可用 / 未知），字段缺失不默认可用；
  不学单布尔 manifest、无 unknown 态的做法。
- 恢复三段夹逼与后台 grace 属一期第 6 条，与本篇握手衔接：
  切后台立即 flush、回前台重挂重读、历史为准。

## Limitations（限制）

- 插件机制与握手形态的零期证据取自 v1.0.0 实例与上游 main 包；
  目标 tag v1.0.2 上须逐项复验，复验前本篇形态为「据零期实抓」。
- 一期 WS 只承载连接/同步旁路，发送、忙时、停止语义仍是旧链，
  两套语义并存期以施工图分期为准，不在本篇收口。

## 已知缺口

- multiplex_profiles 默认开与一用户一实例拓扑相冲，实例内
  关/绕的实证未出（一期连接层同批验）。
- 断线重连不丢帧 fixture、真实例 hello 回帧与零期形态一致性
  验收未回填本篇；验收后同批更新状态表，不留过期「施工中」。
