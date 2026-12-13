# 版本兼容与能力协商

| 组件 | 判断依据 | 检查方式 |
|---|---|---|
| OneDay | 对应安装包的版本和构建号 | 读取包内 `CFBundleShortVersionString` 与 `CFBundleVersion`，源配置见 [Project.swift](../Project.swift) |
| Hermes | 当前连接实际支持的会话能力 | 核对 `gateway.ready` 和 `client.hello` 回执，见[握手规范](spec/01-ws-connection-handshake.md) |
| 有天插件 | 当前档案的 Dashboard 与网关实际加载状态 | 用 `context` 查看功能与不可用原因，用 `status` 核对设备协议与工具列表，再检查网关和会话，见[插件规范](spec/04-plugin-capabilities.md) |
| 部署包 | [发布清单](../Distribution/Hodie/hodie-kit.json)的版本、校验值和插件提交 | 用 `python3 -B Scripts/verify-kit-zip.py` 只读核对分发包和源码。当前 [iOS 目标](../Project.swift)未内置部署 ZIP。分别核查下载或导入的包和服务器实际加载的插件 |
| 推送 | 构建签名和推送服务配置 | 个人签名无 APNs。具备权限的构建另验[推送链路](../backend/PUSH.md) |

[插件声明](../plugin/oneday/core.py)中的 `minAppVersion`、`recommendedAppVersion` 和 `compatibleHermes` 可用于人工核对兼容范围。App 的[插件探测](../Sources/OneDayApp/OneDayPluginSetup.swift)依据功能与可用性判断，未将这三个字段作为聊天登录的前置条件。

排查升级时，对照本地清单、线上清单和客户端的 `OneDayPluginSpec.targetVersion`。客户端用这个常量判断是否提示升级，自动升级还会校验来源、版本、提交和已安装文件。仅更新仓库中的 ZIP 不会同步改变客户端的判断。下载和验证步骤见[部署指南](deploy.md)。

升级时先备份实例数据卷，并记录镜像标签、插件版本和客户端构建号。验证主聊与旁聊的发送、重连、正在回复时的引导与排队。服务器缺少必要会话能力时，客户端保留待发消息。插件不可用时单独核查受影响的功能。

[部署](deploy.md) · [验收清单](lifecycle-acceptance-checklist.md) · [回退](release-rollback-runbook.md)
