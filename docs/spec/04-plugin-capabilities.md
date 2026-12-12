# 04 · OneDay 插件能力

聊天由 [Hermes Session Authority](01-ws-connection-handshake.md) 处理。OneDay 插件提供动态、点子、收件箱、活动、用量、头像、文件库、记忆、设备请求和可选推送。动态讨论与点子执行返回提交所需的信息，App 再通过同一聊天通道创建和提交会话。

## 读取能力

在 Dashboard 登录后请求 `GET /api/plugins/oneday/context`。

| 字段 | 含义 |
|---|---|
| `pluginVersion`、`identifier` | 已加载的插件版本和来源标识 |
| `minAppVersion`、`recommendedAppVersion`、`compatibleHermes` | 兼容性提示，见[版本契约](../version-compatibility-contract.md) |
| `operations` | 操作与功能的对应关系 |
| `features`、`unavailable` | 当前可用功能和不可用原因 |
| `storage` | 宿主提供的插件数据库或插件自己的 SQLite 文件 |

`context` 返回 404 时检查插件安装、启用和代理路径。单个资源返回 404 时先核对资源 ID。鉴权错误需要恢复登录，连接失败时保留未知状态。`push` 缺失时检查 `unavailable` 中的原因，个人签名构建没有 APNs 远程通知。

[安装与路由](../../plugin/oneday/README.md) · [能力实现](../../plugin/oneday/core.py) · [Dashboard 路由](../../plugin/oneday/dashboard/plugin_api.py) · [设备工具](../device-tools-plugin-design.md)
