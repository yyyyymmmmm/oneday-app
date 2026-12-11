# 分段 spec 首版（治本一期第 5 条，2026-12-11）

实现：`Sources/OneDayCore/SegmentReducer.swift`；
fixture：`Tests/OneDayCoreTests/SegmentReducerTests.swift`。
依据：topic-bighelp.md §1、topic-bubble-stream.md、PLAN.md 一期第 5 条。

## Wire behavior（事件定段，客户端不猜文本）

| 事件 | 语义 |
|---|---|
| `message.start` | 开 turn；未落定 turn 内重复 start 幂等不重开 |
| `message.delta` | 累计进打开文本段（稳定行身份）；可见 activity 之后的新文本新起段 |
| `message.interim` | 全文替换打开段并封口，标 explicit interim；绝不当增量拼接 |
| `message.complete` | 只终结当前段（可选全文替换）；**不结束 turn** |
| `reasoning.delta` / `reasoning.available` | 增量累计 / 快照替换封口；推理是 activity，不进正文 |
| tool start/complete | 按 tool_id upsert 一段；start 封打开文本与推理段 |
| `session.info.running=false` | turn 结束唯一信号：全段封口、末文本段标 endsTurn、turn 落定 |

## Client policy（投影）

- 消息段与 activity 共用单调 `sourceOrder`，投影只按它排序。
- 相邻可见 activity（推理/工具）合成一个 run 行；任何消息段打断该组。
- 只隔静默工具、空文本或隐藏推理的相邻文本段合并为一泡
  （`\n\n` 连接，workedSinceWords 口径）；静默工具不成行。
- interim 位置推断：explicit interim 恒弱化；其后还有可见工作
  且非最后一条回复的文本段推断 interim；endsTurn 段永不降级。
  complete 后又有新工作到达时 endsTurn 标清除、重新按位置判。
- 历史映射决策（落定，不悬空）：旧
  `OrderedTurnParts.init(history:)` 与未接线
  `renderItems`/`processFold` 整删；历史改走
  `SegmentReducer(history:)` 产出同一 segment 模型，
  与直播共用 `SegmentProjection`。二期单一 RowBuilder
  消费本投影，现行 runs 直播链一期不动。

## 已知缺口

- 本 reducer 尚未接 canonical WS 事件源（连接层为一期
  线 B、发送迁移为二期）；一期以 fixture 四场景
  （text→tool→text、静默工具合并、连续工具 run、
  interim 封口）钉语义，Mac/CI 跑单测为准。
- 整 turn 折叠、run 行样式、interim 弱化呈现形态在
  二期呈现重做定版，本 spec 只定段与投影语义。
- 卡片/文件段不在本模型内：三期卡片围栏收口时以
  typed content 扩展，不回加文本标记扫描。
