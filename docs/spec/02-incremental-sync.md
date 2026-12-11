# Spec 02 · 增量同步

> 体例：wire behavior / client policy / limitations 分明，含已知缺口。
> 依据：治本施工图一期第 4、6、7 条。状态以「实现状态」表为准，
> 本篇不把施工中写成已实现。

## 实现状态

| 项 | 所属期 | 状态 |
|---|---|---|
| hello watermarks + replay 补帧 | 一期 | 施工中（线 B），未在本线验证 |
| `sessions.changed` 驱动同步替代轮询 | 一期 | 施工中 |
| 补帧 / gap repair / truncated 三场景 fixture | 一期 | 验收项，未回填 |
| 看板 kanban WS `/events`、定时 `cron.changed` 去轮询 | 一期 | 施工中（线 C）；目标只认 kanban 板 |
| 恢复三段夹逼（events.since / activate 快照 / 尾部 events.since） | 一期 | 施工中（学 bighelp） |
| 发送未知态服务端对账（receipt / resolve_unknown） | 二期 | 未实现；本篇同步不替代发送对账 |

## Wire behavior（线上行为）

- 握手时 `client.hello` 携带各会话水位（watermarks），服务端
  按水位 replay 缺失事件；水位形态与握手帧见 spec 01。
- 运行期以 `sessions.changed` 事件驱动会话列表与内容同步，
  不再靠客户端定时轮询拉取。
- replay 覆盖不了的缺口走 gap repair；服务端明示 truncated 时
  转快照重读，不把截断流当完整历史。
- 看板走上游 kanban WS `/events`、定时走 `cron.changed`，
  端点按需补上游现成面，不做自家插件。

## Client policy（客户端策略）

- 同步以服务端事件与历史为准：回前台重挂重读、杀进程/断网
  回来内容与历史一致（一期第 6 条验收三场景）。
- cache-first：先挂缓存 transcript，未就绪排队不阻塞输入；
  stagedSends 底部排队显示、25 秒宽限超时整批退回输入框
  （呈现学 bighelp，持久化用自家发件箱，不学只存内存）。
- 删轮询哨兵、事件总线演示面、伴生探测恒 missing 段；
  工作区回落路与空桩接口随看板去轮询同批删，回落 grep 零命中
  为验收线（线 C）。
- 事件应用保持每会话串行与 seq 去重；hydrating 期间事件暂存，
  待覆盖证明后再应用，不抢跑覆盖本地状态。

## Limitations（限制）

- 同步旁路先行、发送仍 runs 的并存期，发送侧未知态仍靠旧
  对账；exactly-once 发送语义二期才收口，本篇不承诺。
- replay 窗口与 truncated 阈值是服务端行为，客户端只能按
  明示信号转快照，不能自造补帧完整性。

## 已知缺口

- 三场景 fixture（补帧/gap repair/truncated）与零轮询 grep
  验收未回填；回填前状态表保持「施工中」。
- 活动账改 hook 近似记账后极端断线可能缺一轮（二期降级项），
  同步层不为活动账提供权威保证。
