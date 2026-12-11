# 有序部件架构对位表（2026-12-05）

> **2026-12-11 治本一期线 C 更新**：历史映射与渲染投影的未接线部（`init(history:)`/`renderItems`/`processFold`）已删除重写，分段真源改 `SegmentReducer`＋`SegmentProjection`，正本见 `docs/spec/segment-reducer.md`；本文其余内容为历史设计记录。


## 结论
现聊天呈现不是单一模型：`LiveTurnTimeline` 管行序、`StreamSegmentAssembler` 管正文段、`ChatLiveTurnStore.publishedText` 管上屏快照、`liveToolCards` 管交互卡、落定后 `ChatEntry + traceGroup + settledProcessUnitRow` 再重排一次。活动行虽已派生文案，仍是 `nativeRows()` 尾部独立实体行；正文气泡与活动行分属两套行装配，故会出现终条气泡已出、尾部仍挂「正在回复」。

重构照 ChatBox `contentParts` / LibreChat parts / Open WebUI display items：一轮一个有序部件数组为呈现真源；直播事件只追加部件或更新部件状态；渲染器只走部件投影。持久化仍用既有 `ChatEntry`（不迁库），历史读入时映射为同一部件数组。

## 部件模型
`OrderedTurnParts`（OneDayCore）：
- `TurnPartKind`: `narration`（旁白文本）/ `thinking` / `tool` / `final`（终条文本）/ `interactive`（交互卡）。
- `TurnPartStatus`: `running` / `completed` / `failed`。
- 每部件带稳定 `id`、起止时刻、正文/思考文本、工具元数据、交互卡载荷或历史来源 id。
- 直播正文先以 `narration` 入列；工具/交互边界封存当前文本；落定时最后一个文本部件晋升 `final`，其余文本定格 `narration`。单文本轮落定即终条。
- 累积快照、终态 output、恢复回填沿用现装配器的段身份对账算法，但操作对象改为文本部件，不再维护第二套段数组。

## 现机制 → 新模型
| 现机制 | 新落点 | 处置 |
|---|---|---|
| `LiveTurnTimeline.parts`（reasoning/tool/text） | `OrderedTurnParts.parts`（thinking/tool/narration/final/interactive） | 替换并删除旧类型 |
| `StreamSegmentAssembler.sealedSegments/currentGate` | 文本部件自身 `text/status`；封段＝关闭当前文本部件 | 逻辑迁入部件模型，删除装配器 |
| `ChatLiveTurnStore.timeline + structureParts` | `ChatLiveTurnStore.turnParts`；结构快照由部件数组派生 | 单容器保留，字段收敛 |
| `publishedText` 平滑发布快照 | 当前文本部件的呈现快照（非第二真源） | 保留，仅作逐字调速 |
| `liveToolCards` | `interactive` 部件携带 `ToolCard`；dock 从部件派生 | 删除独立数组真源 |
| `LiveActivityRowView.derive` + `livePlaceholderRow` 尾行实体 | `OrderedTurnParts.activity` 纯派生；渲染投影决定是否成行 | 删除独立尾行装配口径 |
| `orderItems/applyLiveOrder` | 部件数组本身即序；落定映射按部件序 | 删除 OrderItem 中间账 |
| 落定 `pendingProcessTraces + settledProcessUnitRow` | 历史部件投影的 process fold | 改走同一投影 |
| 历史 `ChatEntry/traceGroup` | 按轮映射为 settled `OrderedTurnParts` | 不迁库、不回退历史成段 |

## 活动派生
- 无部件/等待相位：`phase`（发送、同步等轮外相位仍由 App 提供文案）。
- 末个运行部件为 thinking：动态标题优先，其次思考尾巴。
- 末个运行部件为 tool：工具人话短语优先于标题。
- 末个运行部件为 narration/final 文本：活动状态为 `replying`，但**不生成独立尾行**；文本部件本身是尾元素，杜绝终条气泡下挂「正在回复」。
- settled：活动恒为 `none`；终条落定与活动消失同拍。

## 整轮过程折叠
- settled 投影把连续 `thinking/tool/narration` 收为一个 process fold 表头「已处理（用时 X）· N 步」＋ chevron（折叠朝右、展开朝下，先生 DeepSeek 定版）。
- `final` 与 `interactive` 恒在折叠外；交互卡打断过程段，前后过程各自成 fold。
- 用户展开过则投影展开，不强行折；展开区按部件原序呈现思考、工具、旁白。
- 只有旁白、无思考/工具时不制造空过程头；旁白按原气泡呈现。
- 思考摘要、滚动标题、旁白气泡形态不变，只换底座。

## 历史映射
- user 条目为轮边界；assistant 文本条目按原序入列，最后一个文本晋升 final，其余 narration。
- reasoning/reasoningSeconds 挂到首个文本部件之前形成 thinking 部件（与历史成段的思考聚合口径一致）。
- trace 条目与普通工具卡形成 tool 部件；用户可交互工具卡形成 interactive 部件并留在折叠外。
- serverRowID、条目 id、createdAt 保留在部件来源字段，摘要锚与行键不回退。

## 删除清单（证死后执行）
- `Sources/OneDayCore/LiveTurnTimeline.swift`
- `Sources/OneDayCore/StreamSegmentAssembler.swift`
- `StreamSegmentAssembler.OrderItem` 与 `ChatLiveTurnStore.orderItems`
- 活动行独立尾行实体口径（在飞恒出尾行）；行构建改由 activity().rendersAsRow 门控，replying/settled 不成行
- `liveToolCards` 独立状态数组（改部件派生）
- 落定过程的 `pendingProcessTraces` 二次重排缓冲（改历史部件投影）

## 五态序
1. 思考中：`[thinking(running)] + activity(thinking)`，活动行带 chevron/已用时。
2. 工具中：`[thinking(done), narration(done)?, tool(running)] + activity(tool)`。
3. 旁白后：`[thinking, narration, tool, narration/final(running)]`，无独立活动尾行。
4. 落定：`[processFold(thinking/tool/narration), interactive?, final]`，activity=none。
5. 历史：服务端行映射为同上 settled 数组，序与直播落定一致。

## 施工步
1. Core 部件模型＋活动派生＋fold 投影＋历史映射单测。
2. 直播 store/事件接线切到部件，删 timeline/assembler。
3. 渲染行装配切到投影（直播与落定/历史），删尾行实体与二次重排。
4. 注册表、相关测试组、构建；五态装配证据。

## 落地证据（2026-12-05 本线）
- 五态序由 Core 钉测逐态断言：思考中活动行、工具期短语优先、终条在流无活动行（先生缺陷场景）、落定 fold＋终条/交互卡在外、历史映射同序；旧时间线/段装配语义（顺序守恒、段身份、快照对账、恢复往返、事故回放）迁入 OrderedTurnPartsLegacySemanticsTests。
- 相关测试组：OrderedTurnParts/Legacy/ChatTurnGrouping/StreamingSmoothQueue/ProcessInline/LiveTitle/ChatSimplified/StreamingPresentation 共 78 项全过；RunTurn/HistorySegments/SessionHistorySync/Import/Binder 共 98 项全过。全量门按先生新节奏不跑。
- 注册表 12 条核查通过（12 处接入点全在册）。
- 保留非排序机制：publishedText 逐字调速快照、匀速队列、封段 drain、思考落盘累积器、胶囊短语栈——均不持有呈现序。
