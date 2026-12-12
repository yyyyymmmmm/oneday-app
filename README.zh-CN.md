# Hodie（有天）— 开源版 Muse，跑在你自己的 Hermes 上

[English](README.md) · **简体中文**

![iOS 26](https://img.shields.io/badge/iOS-26-black)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-blue)
![License: MIT](https://img.shields.io/badge/License-MIT-green)
![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen)

**Hodie（有天）是开源版 Muse：住在你自己的 [Hermes](https://github.com/NousResearch/hermes-agent) 服务器上的个人 AI 助手。**

原生 iOS App，跑在**官方原装 Hermes（镜像版本见 [Compose](backend/compose.yaml)）+ 本仓 有天插件**（`plugin/oneday`）之上——不改官方源码、无补丁、无自建镜像。助手名叫**天天**——记住你说过的每一句「有天我会……」，在合适的时候把它递回你手边，陪你把「有天」过成「这一天」。

品牌标记是蓝色几何环标：环没有合拢，像一句没说完的「有天……」，缺口旁一点是落下的句号。视觉角色**一日伴**（胸口日轮的毛毡角色）用于头像与空态，不作 App 图标。品牌故事与权利边界见 [`BRAND.md`](BRAND.md)。

> App 版本和构建号见 [Project.swift](Project.swift)，插件兼容范围见[插件说明](plugin/oneday/README.md)。

## 功能

- **边思考边回复**。点按过程行可以展开或收起。展开后跟随新步骤，向上翻阅时暂停跟随。
- **主聊和旁聊**。生成中发送普通文本时默认尝试引导当前回复。长按发送按钮可为本条选择「排队发送」。
- **中枢**。查看审批、待处理事项和有执行记录的任务。普通问候留在聊天页。
- **登录**。使用 Hermes Dashboard 地址、账号和密码。个人签名构建可正常聊天，不启用 APNs 远程通知。
- **部署中心** 从 GitHub 获取[发布包与校验清单](Distribution/Hodie/)，按需安装插件、技能、模板和定时任务。
- 自带模型与提供商、语音听写、设备连接器（按数据集隐私开关）、备用 App 图标、iOS 26 Liquid Glass、EN / 简 / 繁 / FR。

## 架构

| 目录 | 职责 |
|---|---|
| `Sources/OneDayApp` | 登录、发件箱、聊天、中枢、设置和原生列表 |
| `Sources/OneDayCore` | 会话事件与回执、忙时发送策略、气泡分段 |
| `Sources/OneDayDesign`、`Sources/OneDayWidgets` | 通用组件和小组件 |
| `hermes-native-skills-cn`、`plugin/oneday` | 统一部署包的源文件 |

## 服务端契约

登录 [Hermes Dashboard](backend/README.md) 后，App 取得一次性票据，连接 `/api/ws`。`gateway.ready` 确认 Session Authority，`client.hello` 成功后建立或恢复会话。普通消息用 `prompt.submit` 提交，以 `prompt.receipt` 核对回执。符合条件的补充消息通过 `session.redirect` 引导当前回复。

有天插件在 `/api/plugins/oneday/` 下提供动态、点子、收件箱、活动和记忆等服务。`context` 返回功能可用性。基础聊天直接走 Dashboard。

[接口清单](docs/API-SURFACE.md) · [聊天契约](docs/chat-turn-contract.md) · [分段与思考](docs/spec/03-segmentation.md)

## 快速开始

1. 按[后端开发与部署](backend/README.md)安装 Hermes。

2. 构建 Hodie（有天）：`tuist install && tuist generate`（Xcode 26＋Tuist，方案 OneDayApp）
3. 填写 Dashboard 的 HTTPS 地址、账号和密码，点「验证并连接」。也可以先点「先体验一下（无需服务器）」。
4. 可选：**设置 → 部署中心** 安装所需功能。

**完整路径：** [Getting started](docs/getting-started.md) · [Deploy](docs/deploy.md)

## 构建与发版

- 对照[真机验收清单](docs/lifecycle-acceptance-checklist.md)验证安装包，测试通知时记录签名类型。
- 版本号在 `Project.swift`，升版单独一笔。
- 发版清单、真机验收、构建产物与测试结果的验读方法见 [`docs/MAINTENANCE.md`](docs/MAINTENANCE.md)；回退见 [release-rollback-runbook.md](docs/release-rollback-runbook.md)。

## 分支纪律

- `main` 唯一长命分支，永远可构建。
- 一线一分支一 worktree（`work/<topic>`），同分支同时只有一个写者。
- 构建绿才合 main；合后删分支与 worktree，不留无主分支。
- Hermes 本体永不打补丁：服务端 有天功能只进插件（`plugin/oneday`）；升级 = 换钉住的原装 tag + 跑 parity 审计。

## 文档

| 文档 | 用途 |
| :--- | :--- |
| [docs/](docs/README.md) | 索引（用户/工程/运维/存档） |
| [Getting started](docs/getting-started.md) | 首次连接与首聊 |
| [Deploy](docs/deploy.md) | Hermes＋App＋部署包 |
| [API surface](docs/API-SURFACE.md) | 客户端↔Hermes 契约 |
| [Maintenance](docs/MAINTENANCE.md) | 发版清单、验收、构建陷阱 |
| [Release / rollback](docs/release-rollback-runbook.md) | 故障恢复、IPA、服务端回退 |
| [隐私政策](docs/PRIVACY-POLICY.md) · [用户协议](docs/USER-AGREEMENT.md) | 法务 |
| [CONTRIBUTING.md](CONTRIBUTING.md) | 贡献者构建 |
| [hermes-native-skills-cn/](hermes-native-skills-cn/) | kit 母本＋[5 分钟上手](hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md) |

## 环境要求

- 设备可达的 Hermes 服务器
- iPhone **iOS 26+**
- 构建：**Xcode 26**＋[Tuist](https://tuist.dev)

## 贡献

见 [CONTRIBUTING.md](CONTRIBUTING.md)，优先 `good first issue` / `help wanted`。

## 许可

- **源代码：** [MIT](LICENSE)
- **品牌 / 一日伴：** 保留权利——[BRAND.md](BRAND.md)（MIT 不转授这些资产）
