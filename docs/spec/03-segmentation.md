# Spec 03 · 分段（segment reducer）

> 体例：wire behavior / client policy / limitations 分明，含已知缺口。
> 依据：治本施工图一期第 5 条、专题对位一/三。状态以「实现状态」
> 表为准；直播与历史同一行构建是二期收口，一期只立地基。

## 实现状态

| 项 | 所属期 | 状态 |
|---|---|---|
| segment reducer（事件定段）+ sourceOrder 投影 | 一期 | 施工中（线 C），未在本线验证 |
| interim 位置推断标记（约 116 行近原样学 bighelp） | 一期 | 施工中 |
| 历史映射接线决策（`init(history:)` 接上产 parts 或删之重写） | 一期 | 二选一同批落定，不许悬空；结论回填本表 |
| 分段 fixture 四场景 | 一期 | 验收项，未回填 |
| fold 改 canonical part 事件、单一 RowBuilder、双行构建删除 | 二期 | 单一 RowBuilder 核心已落（CanonicalRowBuilder，直播=历史 fixture）；双行构建删除待主链切换 |
| 整 turn 折叠 / workedSinceWords 静默合并 / 连续工具 run 聚合 | 二期 | 未实现，只选一种样式 |
| 标记扫描族删除、旧历史卡降级纯文本 | 三期 | 未实现，须降级清单先行 |

## Wire behavior（线上行为）

- 硬分段由服务端事件决定，客户端不猜文本切泡：
  `message.start` 开 turn；delta 累计文本 upsert 同一稳定行；
  interim 事件封段；`message.complete` 只终结段、不结束 turn；
  turn 结束看 `session.info.running=false`。
- 推理分 phase、工具按 tool_id 一行 upsert、subagent 按 id
  一行；不产生行的事件类型不得制造永久 running 噪音行。
- 消息与 activity 共用单调 sourceOrder 投影合并排序；
  相邻 activity 合组，任何消息打断该组。

## Client policy（客户端策略）

- interim（过程话 vs 答案）服务端不说，客户端按位置推断：
  其后还有工作且非最后一条回复 → interim 弱化呈现；
  endsTurn 永不降级。推断是呈现标记，不改事件真值。
- 历史与直播共用同一投影/行构建口径是收口目标；一期地基期
  若历史映射未接线，须在状态表明说，不宣称已统一。
- 保留自家强项：账本层、OrderedTurnParts 折叠语义等价迁移、
  打字机平滑队列、Markdown 闭合块冻结、三通道观察隔离。
- 流式节流点在布局不在模型（二期）：pending 只留最新、布局后
  等 50ms、拖动/减速冻结整批、停稳上最新；拖动优先于新内容。

## Limitations（限制）

- interim 定性是启发式：位置推断可能误判，弱化呈现不得
  隐藏内容或改变可达性。
- 一期 reducer 核心约 380 行、适配 300–500 行的量级估计来自
  bighelp 对位，不是本仓实测行数。

## 已知缺口

- fixture 四场景（text→tool→text、静默工具合并、连续工具 run、
  interim 封口）未回填；同 turn 直播/回读行序列一致是二期验收。
- 现行双行构建与死代码五件的删除进度归线 C/二期，本篇只记
  契约，不记删除完成。
