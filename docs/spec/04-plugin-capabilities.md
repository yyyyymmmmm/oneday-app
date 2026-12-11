# Spec 04 · 插件能力串

> 体例：wire behavior / client policy / limitations 分明，含已知缺口。
> 依据：治本施工图一期第 1、2 条、专题对位三/五（bighelp 插件层）。
> 状态以「实现状态」表为准；能力串存在不等于对应功能已落地。

## 实现状态

| 项 | 所属期 | 状态 |
|---|---|---|
| OneDay 插件骨架（plugin.yaml + `__init__.py` + `dashboard/plugin_api.py`） | 一期 | 施工中（线 A），未在本线验证 |
| `GET /api/plugins/oneday/context` 一次返回 pluginVersion+identifier+兼容门+features+unavailable 原因码表 | 一期 | 已落地（插件 0.2.0）；验收以原装 v1.0.2 零补丁实返一证 |
| 路由表每 operation 绑 feature、请求前预检、404→pluginRequired | 一期 | 施工中 |
| 产品面迁入（回执/analytics/头像/文件库/推送登记） | 一期 | 施工中，见 API-SURFACE 插件面表 |
| feed/ideas 能力串 | 二期 | 未实现，能力串不得提前宣称可用 |
| 设备工具能力（含 wait-v1 等待语义） | 三期 | 设计定版，未落地 |

## Wire behavior（线上行为）

- 插件经官方机制安装，可装标识定版
  `yyyyymmmmm/oneday-app/plugin/oneday`（上游
  `owner/repo/subdir` 简写），三路任选：①一条命令
  `hermes plugins install yyyyymmmmm/oneday-app/plugin/oneday --enable`；
  ②App 内代装——首连预检 context（404=未装），用户复核
  （版本/来源/扫描/重启影响）确认后 App 经 `plugins.manage`
  RPC 以同一标识 `enable:true` 代装，经官方安全扫描，装完
  回读 context+路由探活才报成功；③手动把 `plugin/oneday/`
  放进 `$HERMES_HOME/plugins/oneday` 后 doctor+enable+重启。
  路由挂 `/api/plugins/oneday/…`，在 Dashboard 鉴权门之后。
  agent 侧经 `register(ctx)` 注册工具/命令/hook，WS 上
  `plugin.<id>.<name>` RPC 可反向问客户端。
- `GET /api/plugins/oneday/context` 一次返回：pluginVersion、
  identifier、minAppVersion / recommendedAppVersion /
  compatibleHermes 兼容门、features 能力串集合、unavailable
  原因码表、operations 绑定表。兼容判定以能力串为主、兼容门
  兜底（低于 minAppVersion 提示升级 App、低于
  recommendedAppVersion 仅软提示），与 parity 台账钉 tag 管
  跟随是两条腿，不互相替代。
- 每个 operation 绑一个 feature；能力缺失时服务端以
  unavailable 原因码明说为什么不可用，不静默 404 冒充无此功能。
- 持久化用官方 plugin-data SQLite（`plugin_db()`）。

## Client policy（客户端策略）

- 请求前预检：operation 对应 feature 不在 context 里就不发
  请求，入口隐藏不崩；收到 404 映射 pluginRequired，提示
  装/升级插件，不重试轰炸。
- 判定语义保三态（可用/不可用/未知）：context 拉取失败是
  未知态，不等于插件未装，不据此隐藏全部入口或宣称可用。
- 不留半装状态：插件未装、装一半、能力串与路由表对不上时，
  以 context 实返为准降级，不猜。
- 设备工具授权（定版，三期落地）：逐项开关默认关、connect
  card 就地开启、grant 属手机不属 host、手机不在前台时
  hub 挂起等待（wait-v1 租约保活），工具守四件不扩。

## Limitations（限制）

- 插件只能加、不能改核心语义；校验器拦运行时改绑核心函数。
  精确月用量、活动账权威性插件承载不了，降级口径见
  API-SURFACE，不许用能力串把降级包装成等价。
- 插件是同进程全权 Python：不动源码不等于权限小，信任靠
  官方安全扫描 + 用户同意；只用文档化 PluginContext、
  不 monkey-patch 核心、不 import 内部路径。吃上游内部面
  （cron/middleware 类）的耦合靠 parity 台账 + 假网关盯。
- 能力协商防崩防不了僵尸：插件删了能力而客户端还留入口，
  须靠文档同批 + 僵尸硬门，不靠能力串兜底。

## 已知缺口

- 插件机制在目标 tag v1.0.2 上逐项复验未完成（零期证据取自
  main 包）；复验结果回填本表前，安装/能力串状态为施工中。
- ETag + 请求 ID 防陈旧上下文（bighelp 做法）是否纳入一期，
  以线 A 落地为准，本篇不预先承诺。
