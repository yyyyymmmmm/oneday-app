# 04 · OneDay 插件能力

聊天由 [Hermes Session Authority](01-ws-connection-handshake.md) 处理。OneDay 插件提供动态、点子、收件箱、活动、用量、头像、文件库、记忆、SSH 电脑绑定、设备请求和可选推送。动态讨论与点子执行返回提交所需的信息，App 再通过同一聊天通道创建和提交会话。

## 读取能力

在 Dashboard 登录后请求 `GET /api/plugins/oneday/context`。

| 字段 | 含义 |
|---|---|
| `pluginVersion`、`identifier` | 已加载的插件版本和来源标识 |
| `minAppVersion`、`recommendedAppVersion`、`compatibleHermes` | 兼容性提示，见[版本契约](../version-compatibility-contract.md) |
| `operations` | 操作与功能的对应关系 |
| `features`、`unavailable` | 当前可用功能和不可用原因 |
| `storage` | 宿主提供的插件数据库或插件自己的 SQLite 文件 |

App 的 [OneDayPluginContext](../../Sources/OneDayApp/OneDayPluginSetup.swift) 读取 `plugin`、`pluginVersion`、`features` 和 `unavailable`。其他字段供兼容性排查。部署中心还会单独核验插件和当前网关的状态。

## 部署与运行时核对

1. 比对安装清单中的插件版本与 `GET /api/plugins/oneday/status`。核对 `id=oneday`、`ok`、`dashboard_ready`、`device_protocol >= 2` 和工具列表。
2. [部署中心](../../Sources/OneDayApp/QuickDeployView.swift)的 `HodiePluginStatus.serves` 通常要求 Dashboard 与已安装版本一致。代码只为 4.3.0 路由和 4.3.1 插件保留过渡例外。该例外不适用于更新版本。升级后若 Dashboard 仍加载旧路由，需要重载并重新核对。
3. 通过运行中网关的 `plugins.list` 与当前会话的 `tools.show` 检查工具加载情况。支持按需加载工具的会话还可使用 `tool_search`。即使 HTTP 路由可用，当前会话仍可能缺少所需工具。
4. `computers` 负责 SSH 密钥与目标绑定。托管桌面使用 Simular Box 的 MCP 服务，另按[电脑连接流程](../API-SURFACE.md#电脑和模型的作用范围)测试。

`context` 返回 404 时检查插件安装、启用和代理路径。单个资源返回 404 时先核对资源 ID。鉴权错误需要恢复登录，连接失败时保留未知状态。`push` 缺失时检查 `unavailable` 中的原因，个人签名构建没有 APNs 远程通知。

[安装与路由](../../plugin/oneday/README.md) · [能力实现](../../plugin/oneday/core.py) · [Dashboard 路由](../../plugin/oneday/dashboard/plugin_api.py) · [设备工具](../device-tools-plugin-design.md)
