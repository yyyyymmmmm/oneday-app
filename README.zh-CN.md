<img src="docs/reference/oneday-mark.svg" width="88" alt="有天折纸飞燕">

# Hodie（有天）

[English](README.md) · **简体中文** · [文档索引](docs/README.md) · [贡献指南](CONTRIBUTING.md)

有天是连接自有 [Hermes](https://github.com/NousResearch/hermes-agent) 服务器的原生 iPhone 客户端。在对话里交代任务，随时查看进度，决定是否批准操作，再从资源库取回文件。需要亲自操作时，可以接管云电脑桌面。

**iOS 26 及以上** · 简体中文、繁体中文、英文、法文 · [部署服务器](docs/deploy.md) · [从源码构建](docs/deploy.md#2-build-the-ios-app)

<table>
  <tr>
    <th>对话</th>
    <th>动态</th>
    <th>资源库</th>
  </tr>
  <tr>
    <td><a href="docs/screenshots/chat.png"><img src="docs/screenshots/chat.png" width="224" alt="对话首页显示天天、继续上次对话和快捷建议"></a></td>
    <td><a href="docs/screenshots/feed.png"><img src="docs/screenshots/feed.png" width="224" alt="按订阅主题整理的动态列表"></a></td>
    <td><a href="docs/screenshots/library.png"><img src="docs/screenshots/library.png" width="224" alt="资源库以网格显示文件，并可按类型和来源筛选"></a></td>
  </tr>
</table>

<sub>iPhone 真机截图。点图查看原图。</sub>

<details>
<summary>更多界面</summary>

<table>
  <tr>
    <th>点子</th>
    <th>目标</th>
    <th>中枢</th>
  </tr>
  <tr>
    <td><a href="docs/screenshots/ideas.png"><img src="docs/screenshots/ideas.png" width="224" alt="按主题分类的点子和推荐理由入口"></a></td>
    <td><a href="docs/screenshots/goals.png"><img src="docs/screenshots/goals.png" width="224" alt="目标页面包含待办入口和分类清单"></a></td>
    <td><a href="docs/screenshots/hub.png"><img src="docs/screenshots/hub.png" width="224" alt="天天的中枢页面显示连接状态和预定任务"></a></td>
  </tr>
</table>

<table>
  <tr>
    <th>连接检查</th>
    <th>设置</th>
    <th>关于</th>
  </tr>
  <tr>
    <td><a href="docs/screenshots/connecting.png"><img src="docs/screenshots/connecting.png" width="224" alt="服务器连接页显示地址、可达性、凭据和服务信息的检查进度"></a></td>
    <td><a href="docs/screenshots/settings.png"><img src="docs/screenshots/settings.png" width="224" alt="设置页面显示 Token 用量、应用偏好和连接选项"></a></td>
    <td><a href="docs/screenshots/about.png"><img src="docs/screenshots/about.png" width="224" alt="关于页面显示有天的版本、发布记录和项目链接"></a></td>
  </tr>
</table>

</details>

## 连接自己的 Hermes

1. 确认手机可以访问 [Hermes Dashboard](backend/README.md)，服务器已开启密码登录和 WebSocket。官方镜像版本见 [Compose 示例](backend/compose.yaml)。
2. 输入域名或 IP，例如 `hermes.example.com`。可以加端口，也可以粘贴完整网址。默认使用 HTTPS。填写账号和密码，点「验证并连接」。
3. 首次连接后点「开始对话」。如果还没有默认模型，选择「配置模型」或「稍后设置」。稍后设置会跳过首次问候。之后登录同一台服务器会直接进入工作台。

聊天使用 Dashboard 自带的接口。动态、点子和手机设备请求等功能需要在「设置 → 部署中心」选装。请先核对服务器和档案，再从 GitHub 获取[发布清单](Distribution/Hodie/hodie-kit.json)及部署包，或导入可信的本地包。只读挂载的更新方式见[后端说明](backend/README.md)。

[上手指南](docs/getting-started.md) · [手动安装中文部署包](hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md)

## 常用功能

- **聊天**。主聊和旁聊分别保留记录。展开过程行可查看工具调用。回复过程中发送符合条件的文字可以引导当前回答。想让天天稍后单独处理这条消息，长按发送按钮，选「排队发送」。
- **中枢**。查看待审批的操作和活动记录，切换本次对话使用的模型。选择器优先显示服务器默认、当前选择和此账号最近手选的最多三个可用模型。
- **回复提醒**。进入「设置 → 通知 → 回复完成通知」，将默认的「仅后台」改为「始终」，在其他页面也能收到新回复提示。点按提示可返回对应对话。
- **头像**。在中枢点头像，选「更换虚拟形象」，可使用[天天](docs/brand/tiantian.md)或从相册选择照片。天天的羽色随主题变化，开启「减少动态效果」时静止。助手名称优先使用服务器上的名字，未设置时显示「天天」。
- **设备权限**。聊天中询问日历、提醒事项或位置时，输入框旁可能出现管理访问权限的入口。也可以在「设置 → 设备权限」分别管理系统权限和助手访问权限。
- **资源库**。聊天附件和资源库文件共用文件页。可直接预览文档。遇到 ZIP 等无法预览的文件，点「保存到“文件”」或「分享」。
- **云电脑**。在设置中填写 Simular Box API 密钥连接托管云电脑，或添加 SSH 主机。从聊天接管托管桌面后，可将操作交还给天天。
- **App 图标**。打开「设置 → 外观 → App 图标」，左右滑动或点选三排缩略图预览。15 款图标都使用折纸飞燕造型，默认配色为「信息蓝」。点「使用此图标」才会更换主屏幕图标。切换聊天主题时保留当前图标。

<p>
  <img src="App/Resources/Assets.xcassets/IconThumb-Default.imageset/thumb-504.png" width="56" alt="信息蓝">
  <img src="App/Resources/Assets.xcassets/IconThumb-PineInk.imageset/thumb-504.png" width="56" alt="松烟">
  <img src="App/Resources/Assets.xcassets/IconThumb-Wheat.imageset/thumb-504.png" width="56" alt="麦穗">
  <img src="App/Resources/Assets.xcassets/IconThumb-Mauve.imageset/thumb-504.png" width="56" alt="藕荷">
  <img src="App/Resources/Assets.xcassets/IconThumb-MidnightIndigo.imageset/thumb-504.png" width="56" alt="午夜靛">
  <img src="App/Resources/Assets.xcassets/IconThumb-Ebony.imageset/thumb-504.png" width="56" alt="乌木">
</p>

## 服务器兼容性

基础聊天直接使用 Dashboard。App 获取一次性票据后连接 `/api/ws`，在 `gateway.ready` 中确认 Session Authority，并完成 `client.hello` 握手，再创建或恢复会话。普通消息通过 `prompt.submit` 提交，符合条件的引导消息使用 `session.redirect`。断线后通过 `prompt.receipt` 核对受理状态。详见[握手规范](docs/spec/01-ws-connection-handshake.md)、[聊天契约](docs/chat-turn-contract.md)和[消息渲染](docs/spec/03-segmentation.md)。

[有天插件](plugin/oneday/README.md)通过 `/api/plugins/oneday/context` 返回可用功能。升级时请核对[兼容性说明](docs/version-compatibility-contract.md)和[接口清单](docs/API-SURFACE.md)。个人签名构建可正常聊天，不支持 APNs 远程推送。远程推送需要具备推送权限的签名和[推送服务](backend/PUSH.md)。

## 从源码构建

在 macOS 上安装 Xcode 26 和 [Tuist](https://github.com/tuist/tuist)，然后在仓库根目录运行以下命令。

```sh
tuist install
tuist generate --no-open
open OneDay.xcworkspace
```

选择 **OneDayApp** 方案和 iOS 26 的 iPhone 模拟器，运行 App。真机安装需要为 App 和实时活动扩展配置签名。构建目标、Swift 版本和构建号见 [Project.swift](Project.swift)。

[工程结构与测试](CONTRIBUTING.md) · [界面设计](DESIGN.md) · [维护手册](docs/MAINTENANCE.md) · [真机验收](docs/lifecycle-acceptance-checklist.md) · [回退指南](docs/release-rollback-runbook.md)

## 许可与政策

- 源代码使用 [MIT 许可](LICENSE)。
- 折纸飞燕、天天及旧版角色一日伴的使用范围见[品牌说明](BRAND.md)。源代码许可不涵盖品牌图形。
- 来自 LobeHub 的图标适用[第三方许可](App/Resources/LobeHub-Icons-LICENSE.txt)。
- [隐私政策](docs/PRIVACY-POLICY.md) · [用户协议](docs/USER-AGREEMENT.md)
