# Hodie（有天）— 开源版 Muse，跑在你自己的 Hermes 上

[English](README.md) · **简体中文**

![iOS 26](https://img.shields.io/badge/iOS-26-black)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-blue)
![License: MIT](https://img.shields.io/badge/License-MIT-green)
![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen)

**Hodie（有天）是开源版 Muse：住在你自己的 [Hermes](https://github.com/NousResearch/hermes-agent) 服务器上的个人 AI 助手。**

原生 iOS App，基于 Hermes Agent 0.23.5 开发。助手名叫**天天**——记住你说过的每一句「有天我会……」，在合适的时候把它递回你手边，陪你把「有天」过成「这一天」。

品牌标记是蓝色几何环标：环没有合拢，像一句没说完的「有天……」，缺口旁一点是落下的句号。视觉角色**一日伴**（胸口日轮的毛毡角色）用于头像与空态，不作 App 图标。品牌故事与权利边界见 [`BRAND.md`](BRAND.md)。

> **状态：** 1.0.7，build 342。MIT。欢迎 issue、PR 与共同维护者。

## 截图

<p>
  <img src="docs/shots/login.jpg" width="250" alt="密码登录与免服务器体验入口">
  <img src="docs/shots/home.jpg" width="250" alt="天天聊天首页与会话建议">
  <img src="docs/shots/settings.jpg" width="250" alt="设置中的本月用量、估算费用和连接器">
</p>

从左到右依次是登录、聊天和设置。可以先体验演示，再连接自己的 Hermes；在聊天首页接着上次的话题聊，在设置中查看本月 Token 用量、估算费用和连接器。

## 功能

- **边思考边回复**：多步任务中旁白气泡与工具行交织；思考行带滚动摘要标题、已用时、点按原地展开推理；落定收成一行「已思考（用时 X）· N 步」，展开是服务端整理好的摘要。
- **主线聊天＋旁聊**：抽屉里旁聊按时间分组；动态、点子、目标、资源库各自成页。
- **中枢**：点头像打开审批与活动记录。
- **密码登录**：Hodie 服务端（改本体版）密码管全部，面板密码会话直接授权网关、不交接 API 钥匙；原装 Hermes 仍走旧钥匙交接，App 自动探测分流，过渡期双轨（见「服务端契约」）。
- **快速部署包**：内置中文技能/模板/定时任务（`hermes-native-skills-cn/`，16 项核心技能、46 项按需启用），App 内一键部署。
- 自带模型与提供商、语音听写、设备连接器（按数据集隐私开关）、备用 App 图标、iOS 26 Liquid Glass、EN / 简 / 繁 / FR。

## 架构

```
Sources/OneDayApp     SwiftUI App：连接、聊天、中枢、动态/点子、文件、设置
Sources/OneDayCore    API 模型、SSE/run 事件、传输、部署包解析
Sources/OneDayDesign  设计令牌与共享组件
Sources/OneDayWidgets 小组件
App/Resources         资产目录＋部署包 zip
hermes-native-skills-cn/  部署包母本（技能、提示词）
        │ HTTPS：面板会话＋网关 API
Hermes 服务器（自托管）网关 :8642、仪表盘 :9119
        智能体轮次 · 会话 · 工具 · 定时任务 · 思考摘要插件
        动态/点子原生模块 · 审批/活动枢纽
```

聊天渲染按段装配：旁白、工具调用、最终答复在流式中依次封段，直播与历史同一序。设计决定记在 [`docs/DESIGN-V4.md`](docs/DESIGN-V4.md) 编号节中，代码注释引用节号。

## 服务端契约

每位用户使用独立 Hermes 实例和私有数据卷。后端基于官方 v0.23.5，当前仓库包含与线上基线的差异、后续修改和实例部署模板。[后端开发与部署](backend/README.md)

客户端接口全表见 [`docs/API-SURFACE.md`](docs/API-SURFACE.md)，承重契约：

- **鉴权——密码管全部。** `POST /auth/password-login` 发会话（访问令牌 12 小时、刷新 30 天），同时授权仪表盘与网关（对话、runs＋事件流、会话、文件）。`API_SERVER_KEY` 只作可选机器凭据，永不交给客户端；不支持密码会话的旧服经 `/v1/capabilities` 探测、过渡期走旧钥匙路。
- **轮次**以 run 事件流式下发（`message.delta`、`message.interim`、`tool.started/completed`、`reasoning.available`、`approval.request`）；步间旁白是独立段，不是终条的一部分。
- **思考摘要**：服务端在落定后把推理整理成带小标题的摘要（`GET /api/plugins/thinking-summary/turn`），思考中发布滚动一行标题（`.../live/current`）；客户端原地展开，原文兜底。
- **动态与点子是服务端原生模块**：提示词引导的后台撰写发动态帖；点子卡在服务端运行、忽略、过期。客户端只渲染与发动作。

## 快速开始

1. 按[后端开发与部署](backend/README.md)部署 OneDay 版本的 **Hermes**——[官方仓库](https://github.com/NousResearch/hermes-agent)，冒烟：`curl -fsS https://YOUR_HOST/health`
2. 构建 Hodie（有天）：`tuist install && tuist generate`（Xcode 26＋Tuist，方案 OneDayApp）
3. 在「密码登录」中填写服务器地址、面板账号和密码，点「验证并连接」。也可以先点「先体验一下（无需服务器）」。
4. 可选：**设置 → 搜索「部署包」**装中文 kit。

**完整路径：** [Getting started](docs/getting-started.md) · [Deploy](docs/deploy.md)

## 构建与发版

- **每包合＋构建即出**：合并、构建（Debug/Release＋Mac 方案）、打无签名 IPA、按 IPA 本体四点验（版本、备用图标、权限串乱码、二进制标记）后交付；全量测试定期跑、不卡包。
- 版本号在 `Project.swift`，升版单独一笔。
- 发版清单、真机验收、构建陷阱（Tuist 污染 Derived、打包不还原 Derived、xcresult 计数）见 [`docs/MAINTENANCE.md`](docs/MAINTENANCE.md)；回退见 [release-rollback-runbook.md](docs/release-rollback-runbook.md)。

## 分支纪律

- `main` 唯一长命分支，永远可构建。
- 一线一分支一 worktree（`work/<topic>`），同分支同时只有一个写者。
- 构建绿才合 main；合后删分支与 worktree，不留无主分支。
- 本体（Hermes 服务端）改动在开发容器做，定版以补丁包回迁主服；生产服不原地改。

## 文档

| 文档 | 用途 |
| :--- | :--- |
| [docs/](docs/README.md) | 索引（用户/工程/运维/存档） |
| [Getting started](docs/getting-started.md) | 首次连接与首聊 |
| [Deploy](docs/deploy.md) | Hermes＋App＋部署包 |
| [API surface](docs/API-SURFACE.md) | 客户端↔Hermes 契约 |
| [Maintenance](docs/MAINTENANCE.md) | 发版清单、验收、构建陷阱 |
| [Release / rollback](docs/release-rollback-runbook.md) | 开关、IPA、服务端回退 |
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
