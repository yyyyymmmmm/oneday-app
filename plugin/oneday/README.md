# OneDay 插件（治本一至三期）

官方原装 Hermes（钉 tag）+ 本插件，不改官方源码。只用文档化 PluginContext
（`register_tool`）与 dashboard 插件机制（`dashboard/manifest.json` +
`dashboard/plugin_api.py`，宿主挂 `/api/plugins/oneday/`、鉴权门之后）；
不 monkey-patch、不 import 宿主内部路径。存储优先官方 `plugin_db("oneday")`
SQLite；宿主无此 API 时用插件自带 sqlite（`ONEDAY_PLUGIN_DATA_DIR`，缺省
`~/.hermes/plugin-data/oneday/data.db`），能力串 `storage` 字段明示走哪条。

## 安装（三路，任选其一）

可装标识定版：`yyyyymmmmm/oneday-app/plugin/oneday`
（上游 `owner/repo/subdir` 简写，`plugins_cmd._resolve_git_url`
解析为克隆 `yyyyymmmmm/oneday-app` 后取子目录 `plugin/oneday`；
当前版本 0.2.0，兼容原装 Hermes `>=1.0.2`、App `>=1.0.19`）。

1. **一条命令（已有原装 Hermes，推荐）**：在 Hermes 宿主上跑

   ```sh
   hermes plugins install yyyyymmmmm/oneday-app/plugin/oneday --enable
   ```

   `--enable` 为上游官方开关（装完自动启用、跳过确认提示；
   见上游 `hermes_cli/subcommands/plugins.py` install 解析器）。
   装完重启 dashboard（及 gateway）使路由与工具生效，再以
   `hermes plugins doctor oneday` 复核零警告。
2. **App 内代装（不碰终端）**：OneDay App 首连后预检
   `GET /api/plugins/oneday/context`，404 即未装；用户在 App 内
   复核（版本/来源/重启影响）确认后，App 经官方
   `plugins.manage` RPC 代装同一标识
   （`action:"install", identifier:"yyyyymmmmm/oneday-app/plugin/oneday", enable:true`），
   装完回读 context + 路由探活才报成功。代装走官方安全扫描，
   扫描拒绝时 App 明示原因、不绕过。
3. **手动放目录（离线/自托管 compose）**：把本目录放进宿主
   `$HERMES_HOME/plugins/oneday`（或 compose 只读挂载到该路径，
   见 `backend/README.md`），`hermes plugins doctor oneday` 须零
   警告（工具/钩子须在 `plugin.yaml` 的
   provides_tools/provides_hooks 声明），再
   `hermes plugins enable oneday` 并重启 dashboard。

2026-12-12 已在 NAS 现行 v1.0.0 实例实装验收：context 实返
11 features、产品面 25 项路由检查全通
（push=relay_not_configured 明示）。
`GET /api/plugins/oneday/context` 一次返回 `pluginVersion`、
`identifier`（可装标识）、`minAppVersion` /
`recommendedAppVersion`（兼容门：低于 min 须提示升级 App、
低于 recommended 仅软提示）、`compatibleHermes`（已验证的
原装 Hermes 范围）、`features`、`unavailable`
（feature→原因码）、`operations`（operation→feature 绑定表）。
任一 `/api/plugins/oneday/*` 返回 404 = 插件未装/未启用，App 须按
`pluginRequired` 处理（给安装引导、不崩、不重试），不得当普通业务错误。

## 路由表（operation → feature）

| 路由 | operation | feature |
|---|---|---|
| GET /context | context.get | context |
| GET /notifications、POST /notifications/receipts | notifications.* | inbox |
| GET /analytics/usage、GET /analytics/models | analytics.* | analytics |
| GET/PUT /identity/avatar | avatar.* | avatar |
| GET /files/download、GET /files/catalog、POST /files/catalog/{id}/ticket、DELETE /files/catalog/{id} | files.* | files |
| PUT/DELETE /push/devices/{installation}（发送走 agent 工具 oneday_push_send） | push.* | push |
| GET /feed/status、GET /feed/units、GET /feed/brief | feed.* | feed |
| GET/POST /ideas | ideas.* | ideas |
| GET /activity/runs、GET /activity/runs/{id} | activity.* | activity |
| GET/POST/DELETE /memory | memory.* | memory |
| GET /device/requests、POST /device/requests/{id}/claim、POST /device/requests/{id}/result（建租约走 agent 设备工具） | device.* | device |
| POST /sessions/{id}/chat/stream | sessions.firstTurn | sessions |

口径明说：analytics 读 stock `sessions` 表只读聚合
（`basis:"estimate"`、session_started_at 归因，aux 用量可能漏计），
不是核心精确账；sessions 库路径 `ONEDAY_SESSIONS_DB` 或
`$HERMES_HOME/state.db`，缺失时明示 `sessions_db_missing`；files 根目录由 `ONEDAY_FILES_ROOT` 指定（缺省插件数据目录
下 `files/`），部署时须指向要暴露的工作区；官方原生 `/api/files`
（列举/上传/删除）不在补丁面、App 继续直连原生，本插件只承接原补丁面的
文件库 catalog 与其下载票据。activity/runs 由 sessions/messages
派生（无库时 hook 事件兜底，`basis:"approximate"`），不冒充精确账。卡片围栏由 agent 工具
`oneday_post_card` 校验（kind 白名单，options/connect/html/
vreq 拒绝），无 REST 校验路由；文本标记族已删，旧历史降级纯文本。memory 为
插件 CRUD（target=memory|user，按 id 幂等），App 记忆面
已切此面。device 为 wait-v1 租约：grant 在手机端、默认关，
App 轮询 waiting 列表 claim 后执行回执，首回执胜。

推送见 `backend/PUSH.md`（sealed 信封口径）。设备工具设计见
`docs/device-tools-plugin-design.md`。

测试：`python3 -m unittest discover -s plugin/oneday/tests -v`（纯标准库，
不依赖宿主）。

sessions.firstTurn：只读存量会话（canonical 吃 `session_read_only`）的
API 边首轮代理。dashboard 不代理网关 `/api/sessions/{id}/chat/stream`
（cookie 打过去 405，2026-12-12 NAS 实测），App 的 cookie/AT 也不是网关
Bearer；本路由在 dashboard 鉴权门之后收 App 的 cookie，服务端持
`$HERMES_HOME/.env` 的 `API_SERVER_KEY`（profile secret，容器 env 的
同名值可能陈旧、实测 401）打 loopback 网关 api_server（`ONEDAY_GATEWAY_API_URL`
/`API_SERVER_PORT` 可改址），SSE 原样透传。`submission_id` 幂等：完成
后重试回放终文、在跑重试 409（duplicate_in_flight）；结果无法证明
（上游断流/非 200/租约过期）驻留 unknown，同键重试恒 409
（submission_unknown）只对账、永不重跑第二遍，泵迟到落终文后同键
回放；claim 为 BEGIN IMMEDIATE 原子认领。App 断开不取消上游轮次。
通知已读只认 receipts 账（hub:<id>），notifications 表无 read_at。
feed brief 保存不触发任何生成（回执 generation.status=
not_triggered），下一次 oneday-feed-daily 定时跑才读新 brief；
ensure_named_job 注册失败打 ERROR 日志、不吞。
首轮落 binding 后 App 回 canonical 同 id 继续，不新开会话。
