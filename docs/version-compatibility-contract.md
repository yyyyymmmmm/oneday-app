# 版本兼容与能力协商

| 组件 | 判断依据 | 检查方式 |
|---|---|---|
| OneDay | 对应安装包的版本和构建号 | 读取包内 `CFBundleShortVersionString` 与 `CFBundleVersion`，源配置见 [Project.swift](../Project.swift) |
| Hermes | 当前连接实际支持的会话能力 | 核对 `gateway.ready` 和 `client.hello` 回执，见[握手规范](spec/01-ws-connection-handshake.md) |
| OneDay 插件 | `context` 返回的功能、可用性与兼容版本 | 检查 `features`、`unavailable`、`minAppVersion`、`recommendedAppVersion` 和 `compatibleHermes`，见[插件规范](spec/04-plugin-capabilities.md) |
| 推送 | 构建签名和推送服务配置 | 个人签名无 APNs。具备权限的构建另验[推送链路](../backend/PUSH.md) |

升级时先备份实例数据卷，并记录镜像标签、插件版本和客户端构建号。验证主聊与旁聊的发送、重连、正在回复时的引导与排队。服务器缺少必要会话能力时，客户端保留待发消息。插件不可用时单独核查受影响的功能。

[部署](deploy.md) · [验收清单](lifecycle-acceptance-checklist.md) · [回退](release-rollback-runbook.md)
