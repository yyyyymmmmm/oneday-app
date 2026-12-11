# OneDay 插件（治本一期）

官方原装 Hermes（钉 tag）+ 本插件，不改官方源码。只用文档化 PluginContext
（`register_tool`）与 dashboard 插件机制（`dashboard/manifest.json` +
`dashboard/plugin_api.py`，宿主挂 `/api/plugins/oneday/`、鉴权门之后）；
不 monkey-patch、不 import 宿主内部路径。存储优先官方 `plugin_db("oneday")`
SQLite；宿主无此 API 时用插件自带 sqlite（`ONEDAY_PLUGIN_DATA_DIR`，缺省
`~/.hermes/plugin-data/oneday/data.db`），能力串 `storage` 字段明示走哪条。

安装：把本目录放进宿主 plugins 目录（或 `hermes plugins install`）并启用；
`GET /api/plugins/oneday/context` 一次返回 `pluginVersion`、`features`、
`unavailable`（feature→原因码）、`operations`（operation→feature 绑定表）。
任一 `/api/plugins/oneday/*` 返回 404 = 插件未装/未启用，App 须按
`pluginRequired` 处理（隐藏入口、不崩、不重试），不得当普通业务错误。

## 路由表（operation → feature）

| 路由 | operation | feature |
|---|---|---|
| GET /context | context.get | context |
| GET /notifications、POST /notifications/read、POST /notifications/receipts | notifications.* | inbox |
| GET /analytics/usage、GET /analytics/models | analytics.* | analytics |
| GET/PUT /identity/avatar | avatar.* | avatar |
| GET /files、GET /files/download、GET /files/catalog、POST /files/catalog/{id}/ticket、DELETE /files/catalog/{id} | files.* | files |
| PUT/GET/DELETE /push/devices/{installation}、POST /push/send | push.* | push |

口径明说：analytics 是插件估算（`basis:"estimate"`，aux 用量可能漏计），
不是核心精确账；files 根目录由 `ONEDAY_FILES_ROOT` 指定（缺省插件数据目录
下 `files/`），部署时须指向要暴露的工作区；官方原生 `/api/files`
（列举/上传/删除）不在补丁面、App 继续直连原生，本插件只承接原补丁面的
文件库 catalog 与其下载票据。feed/ideas 本期不动（二期）。

推送见 `backend/PUSH.md`（sealed 信封口径）。设备工具设计见
`docs/device-tools-plugin-design.md`（三期落地）。

测试：`python3 -m unittest discover -s plugin/oneday/tests -v`（纯标准库，
不依赖宿主）。
