# 单用户实例与管理接口验收

验收日期为 2026-12-08。两个临时实例 A 和 B 各自使用独立的系统 HOME、HERMES_HOME、运行目录、登录密码和随机签名密钥。每组启动一个发现实际插件的 Hermes Dashboard 和一个 Gateway API Server adapter，通过四个本机 HTTP 端口读写。所有样本数据均在临时目录中生成。

| 能力 | 实际操作与结果 |
| --- | --- |
| 登录和实例隔离 | A、B 各自密码登录成功。将任一侧 Cookie 传到对方的 Dashboard 或 Gateway 均返回 401。匿名访问 Gateway 私有资源返回 401。在 Dashboard 注销后，Gateway 拒绝同一 Cookie。 |
| 文件持久性 | 两侧用上传接口写入同名的 owner.txt，内容各异。四个进程全部退出并重启后，两份文件分别通过各自的下载接口逐字节读回，原有效会话仍可用。 |
| 用户月用量 | 在 A 的真实记账入口录入 9 个输入、6 个输出、3 个辅助任务 token，通过两端 Dashboard 的月度接口读回 18 和 0。全部服务重启、重新登录后仍分别为 18 和 0。 |
| 设置与管理 | A、B 的 Dashboard 均可读取设置 schema、定时任务和蓝图、消息平台、通知、本地模型状态、用量、文件，Gateway 可读取模型目录。首次登录尚未创建会话时，两个实例的月度用量均为 0，查询保持只读。对于零字节数据库、失效链接、孤立 WAL 和损坏的 SQLite，接口返回故障。 |
| 模型与连接器 | 在两个实例中用同一 ID 创建锁模会话，分别指定不同模型；重启后各自读到自己的模型。辅助模型目录、本地模型状态、Gateway 模型目录、MCP 已装列表和市场目录均通过 HTTP 读取。 |
| 频道配对 | A 经原生 PairingStore 签发临时代码，Dashboard 完成批准、撤销及再次配对，B 中待审核和已批准列表始终为空。签发测试样本使用时间偏移模拟已过再申请间隔。 |
| 设置来源 | A、B 的原生 `/api/config` 返回生效值，`/api/config/schema` 返回字段类型和选项。实测两个实例默认的审批模式和终端后端都属于服务端公开的选项。iOS 在其支持的行中映射服务器数据，标题、图标和所属分组由客户端负责。 |
| 定时任务 | A 通过正式接口创建远期任务，B 访问相同任务 ID 收到 404；在 A 暂停、恢复、删除成功，删除后访问返回 404。测试期间未触发任务执行。 |
| 服务端备份 | 官方 backup 从 A 类临时 HOME 导出 ZIP，官方 import 恢复到另一空 HOME。工作区文件按字节一致，state.db 的 12 个已入账 token 也能读回。 |
| 活动已读与移除 | 通知有服务端持久化列表和按登录主体记录的回执。只移除未读条目时返回 removed，已读时间单独推进；旧库升级、重复提交、重开数据库和不同用户的未读数有回归测试。 |
| 活动账 | Gateway 将有工具、审批或结构化文件交付的运行写入 profile 私有 SQLite。活动详情只暴露生命周期事件、经过校验的工具标识和计数，不写入提示词、工具参数、模型文本或文件名。两端独立登录可以读到同一活动列表和详情，实例间隔离，重启后仍可读。纯文本对话不列为活动。 |

这些步骤覆盖应用进程和持久化目录。部署前还要用两个完整容器验证 Docker 卷重建、s6、反向代理主机与跨用户路由，在 iOS 真机验证重新安装和断网重连。外部 OAuth 提供方吊销、真实模型推理以及 APNs 到达需要各自的端到端验收。

## 月用量口径

Dashboard 的 `GET /api/analytics/usage?calendar_tz=Asia%2FShanghai` 根据客户端 IANA 时区计算公历月起点。总 token 延续现行接口的输入加输出定义。普通调用、辅助调用和 worker 回执在同一次 SQLite 事务内更新每秒用量汇总。队列可能合并相邻报告，跨月归属使用服务端入账时间。累计上报以该会话已确认的计数计算净增量，重复或倒序的累计报告不会再次计费。删除会话后仍可读取实例汇总。

第一次记账时，旧库的会话累计用量按原会话的开始时间导入。旧库缺少逐次调用时间，历史辅助任务的明细与主会话可能重合。接口以 `attribution` 返回覆盖情况，供客户端解释历史数字。iOS 的设置页和限额摘要会在包含旧账或使用旧端会话估算时标记「本月 Token 用量（含估算）」。

| 值 | 含义 |
| --- | --- |
| `recorded_at` | 在新账本的入账覆盖期内。 |
| `includes_session_start_estimates` | 查询起点落在升级之前或升级时，旧记录可能影响统计。 |
| `session_start_estimate` | 旧库已有用量且尚未发生第一笔新写入，或后端仅支持按会话创建时间估算。 |

## 仓库中的回归入口

在仓库根目录用已经安装 Hermes 依赖的 Python 运行双实例验收。脚本自行定位源码、分配四个本机端口和临时数据目录，退出时停止并回收所有测试实例。

```sh
python backend/verify_instances.py
```

在配置好官方测试环境的 `backend/hermes` 中运行存储与回执回归。

```sh
bash scripts/run_tests.sh \
  tests/persistence_sqlite/conversation_store/test_calendar_usage.py \
  tests/persistence_sqlite/workers/test_runtime_worker_usage.py \
  tests/hermes_cli/test_backup_retention_roundtrip.py \
  tests/hermes_cli/web_routers/test_oneday_inbox_receipts.py \
  tests/hermes_cli/test_web_analytics_corrupt_store.py
```

活动账接口与跨实例运行验收：

```sh
(cd backend/hermes && HERMES_PYTHON=/path/to/hermes-python \
  bash scripts/run_tests.sh tests/gateway/test_api_server_activity.py -q)
python backend/verify_instances.py
```

本地模型的并行下载使用回环 HTTP Range 测试服务，覆盖暂停、恢复、重复点击恢复和文件字节校验。测试服务为相应场景接纳完整的并发连接批次，下载用例使用专用临时目录。

```sh
bash scripts/run_tests.sh tests/hermes_cli/test_local_models_routes.py tests/pm/test_downloader.py
```
