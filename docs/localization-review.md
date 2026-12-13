# 界面本地化改动记录

## 英文界面与复查入口

下表列出 iOS 客户端需要复核的界面文字与动态状态。应用语言沿用设置中的「语言」，和 iOS 系统语言可分别设置。

| 功能 | 覆盖内容 | 主要源码 |
|---|---|---|
| 聊天与文件 | 聊天推荐、发送状态和失败提示、独立窗口的附件面板、附件计数、文件操作和预览提示 | [ChatView.swift](../Sources/OneDayApp/ChatView.swift)、[AttachmentPanelView.swift](../Sources/OneDayApp/AttachmentPanelView.swift)、[FileOpenView.swift](../Sources/OneDayApp/FileOpenView.swift)、[FileActionPolicy.swift](../Sources/OneDayCore/FileActionPolicy.swift) |
| 动态、点子、目标和资源库 | 页面空态、筛选与搜索、刷新与删除提示、目标表单、资源库操作与消息记录 | [FeedView.swift](../Sources/OneDayApp/FeedView.swift)、[IdeasView.swift](../Sources/OneDayApp/IdeasView.swift)、[GoalsView.swift](../Sources/OneDayApp/GoalsView.swift)、[DeliverablesView.swift](../Sources/OneDayApp/DeliverablesView.swift)、[NotificationsView.swift](../Sources/OneDayApp/NotificationsView.swift) |
| 设置、设备权限和登录 | 外观设置、设备权限详情、保存服务器、登录和欢迎页、可选的模型配置、测试结果与表单错误 | [SettingsView.swift](../Sources/OneDayApp/SettingsView.swift)、[AppearanceView.swift](../Sources/OneDayApp/AppearanceView.swift)、[DeviceViews.swift](../Sources/OneDayApp/DeviceViews.swift)、[MultiGatewayStore.swift](../Sources/OneDayApp/MultiGatewayStore.swift)、[ConnectView.swift](../Sources/OneDayApp/ConnectView.swift)、[FirstRunOnboardingView.swift](../Sources/OneDayApp/FirstRunOnboardingView.swift) |
| 云电脑和部署 | 宿主机和远程主机列表、添加和连接表单、接管、工作区、终端及部署进度 | [CloudComputerViews.swift](../Sources/OneDayApp/CloudComputerViews.swift)、[CloudComputerTakeoverView.swift](../Sources/OneDayApp/CloudComputerTakeoverView.swift)、[HermesNativeCapabilitiesViews.swift](../Sources/OneDayApp/HermesNativeCapabilitiesViews.swift)、[ConnectionsStore.swift](../Sources/OneDayApp/ConnectionsStore.swift)、[QuickDeployView.swift](../Sources/OneDayApp/QuickDeployView.swift) |
| 中枢、连接器和技能 | 中枢活动和审核、浏览器状态、连接器目录及授权流程、技能安装和插件状态 | [AgentHubView.swift](../Sources/OneDayApp/AgentHubView.swift)、[HubIdentityCapsule.swift](../Sources/OneDayApp/HubIdentityCapsule.swift)、[HubAuditSection.swift](../Sources/OneDayApp/HubAuditSection.swift)、[ConnectorsView.swift](../Sources/OneDayApp/ConnectorsView.swift)、[SkillsViews.swift](../Sources/OneDayApp/SkillsViews.swift)、[SkillHubViews.swift](../Sources/OneDayApp/SkillHubViews.swift) |
| 聊天卡片和授权提示 | 密码管理器与验证码表单、网页授权确认、HTML 预览及文件异常、地图和图片操作 | [HermesVaultPromptView.swift](../Sources/OneDayApp/HermesVaultPromptView.swift)、[HermesVaultPrompts.swift](../Sources/OneDayApp/HermesVaultPrompts.swift)、[CardFenceDocumentView.swift](../Sources/OneDayApp/CardFenceDocumentView.swift)、[MuseChatCardsView.swift](../Sources/OneDayApp/MuseChatCardsView.swift) |
| 共用组件和应用导航 | 列表组标题、空状态、确认框、侧栏搜索结果与会话入口的旁白标签 | [Components.swift](../Sources/OneDayDesign/Components.swift)、[EmptyState.swift](../Sources/OneDayDesign/EmptyState.swift)、[ConfirmAction.swift](../Sources/OneDayDesign/ConfirmAction.swift)、[DrawerView.swift](../Sources/OneDayApp/DrawerView.swift)、[ContentPageHeader.swift](../Sources/OneDayApp/ContentPageHeader.swift) |

翻译保存在 [Localizable.xcstrings](../App/Resources/Localizable.xcstrings)。动态文案使用完整句子的占位符，让译文可以调整语序。由 iOS 提供的相册和文件选择器使用系统语言。聊天正文、文件名和服务端返回的内容按原样呈现。

### 启动、登录、见面与授权

| 页面 | 各语言复查重点 |
|---|---|
| [启动](../Sources/OneDayApp/OneDayApp.swift)与[登录](../Sources/OneDayApp/ConnectView.swift) | 慢启动的工作区准备提示、恢复登录状态、账号和密码占位文字、连接校验、重试、自检、体验模式和连接指南。 |
| [首次见面](../Sources/OneDayApp/FirstMeetingView.swift)和[模型配置](../Sources/OneDayApp/FirstRunOnboardingView.swift) | 欢迎语中保留服务器返回的助手名称原文。昵称为空时，中文显示「天天」，英文显示「Tiantian」。核对「开始对话」「配置模型」「稍后设置」及暂时无法确认默认模型的说明。 |
| [首聊](../Sources/OneDayApp/FirstConversation.swift)和[聊天推荐](../Sources/OneDayApp/ChatView.swift) | 「初次见面」会话标题、首轮问候请求、发送失败时可读的请求文字、三条推荐和填入输入框后的文本。助手实际回复由模型生成。 |
| [头像](../Sources/OneDayApp/AgentAvatarEditors.swift) | 「天天」「从相册选择」及选中状态的旁白、读取和保存失败提示、点按天天转身的无障碍标签。 |
| [设备访问](../Sources/OneDayApp/DeviceViews.swift)和[通知](../Sources/OneDayApp/NotificationSettingsView.swift) | 「管理%@访问权限」中的数据类型、系统权限和助手授权的区别、首次申请通知和已拒绝时的按钮。 |

### App 图标和云电脑

| 入口 | 本轮文案与状态 |
|---|---|
| [外观 → App 图标](../Sources/OneDayApp/AppIconPickerView.swift) | 15 款折纸飞燕图标沿用[主题名称](../Sources/OneDayCore/ChatTheme.swift)，默认「信息蓝」。检查滑动和缩略图点选、首尾图标、应用后再次打开、预览名称和旁白中的位置与总数。 |
| [添加远程主机 → 托管云电脑](../Sources/OneDayApp/CloudComputerViews.swift) | 选择后直接进入「配置凭据」。核对 API 密钥说明、输入提示、已有凭据的替换说明，以及「保存并测试连接」「稍后再填」「关闭」等操作。 |
| [添加远程主机 → SSH 主机或内网电脑](../Sources/OneDayApp/CloudComputerViews.swift) | 主机名称示例、内网接入说明、系统与登录字段、生成和替换密钥、公钥授权说明及「保存 SSH 配置」。保留用户输入的主机名、地址、账号和服务器返回的命令原文。 |
| [云电脑接管](../Sources/OneDayApp/CloudComputerTakeoverView.swift) | 「实时画面」「直接操作」两种模式，加载和重试提示、桌面控制按钮、交还给天天及交还中状态。 |

## 页面入口复查

从 [AppRouter.swift](../Sources/OneDayApp/AppRouter.swift)、[ContentView.swift](../Sources/OneDayApp/ContentView.swift) 和 [SettingsCatalog.swift](../Sources/OneDayCore/SettingsCatalog.swift) 核对入口与目的地。源码检查包含常用标题、操作、空状态和错误提示。以下列出另外需要进入详情、弹层或特定状态才能看到的内容。

| 页面 | 已核对的子页和状态 |
|---|---|
| 聊天与侧栏 | 主线和旁聊、全部对话、搜索和结果数、输入与排队、发送与失败、推理档位、附件与授权、文件与图片预览、安全登录卡片、HTML 卡片和网页授权确认 |
| 动态 | 入门引导、简报与关注话题、搜索、刷新、帖子详情、关于展开、关联内容、图片和网络异常 |
| 点子 | 分类、空状态、详情、证据和采纳状态、删除确认、从动态跳转、从点子进入定时任务表单 |
| 目标 | 分组、已完成清单、快速添加、创建和编辑、分类和移动、详情与简报、看板任务和指派 |
| 资源库 | 搜索、筛选、列表和网格、排序、大小与文件数、上传与覆盖、删除确认、工作区及共用文件页 |
| 通知 | 全部与未读、通知组、清空和撤销、详情、反馈回复、技能和操作入口 |
| 通用设置 | 外观和 App 图标、语言、交互、通知、语音、用量、帮助、反馈、关于、隐私与条款 |
| 设备与账户 | 设备权限总览和详情、定位、日历、提醒、外观权限、身份、档案、服务器列表与登录、首次连接和首次引导 |
| 模型、记忆和私密数据 | 模型与辅助模型、服务商与凭据、档案导入导出、本地模型、工作区和记忆、密码库、锁与安全设置 |
| 云电脑与部署 | 宿主机、远程主机、添加和凭据、实时桌面、终端与后端配置、工作区文件、部署选项、进度、日志和安装提示 |
| 中枢、连接器和技能 | 中枢工作、审核、身份、电脑与浏览器、活动详情、连接器目录与自定义连接、OAuth、技能目录、创建技能和插件状态 |
| 开发者与运维 | 定时任务、模板和关系图、外部事件和钩子、监测详情、日志与诊断、网关和连接自检、Git 工作台、委派、工具预算、多智能体、编辑器桥接、外部会话导入和配对 |

模拟器采用中文系统语言并将 App 单独设为英文。真实 Hermes 连接下的 OAuth 回跳、SSH 与桌面接管、安装与更新回执、网关和监测实测、真实会话导入与配对，以及系统权限的全部组合，需用对应环境复查。

独立「语音」页的源码已核对。当前设置目录没有该入口，逐页导航测试使用实际可达的「通知」页。

使用 `python3 Scripts/validate_i18n.py --check-code` 可重新核对目录的四语覆盖、占位符和 Swift 源码中的候选漏项。源码提取检查覆盖构建工具能识别的界面字面量，动态运行状态由逐页检查补足。

## 验证结果

- `Localizable.xcstrings` 和 `InfoPlist.xcstrings` 一起校验。检查四种语言的覆盖率、格式参数和 SwiftUI 提取器报告的候选漏项。当前数量以脚本输出为准。
- 中文系统语言下启用英文，模拟器验证五个底栏入口、英文附件面板、资源库 ZIP 文件页、中枢审核，以及从英文设置搜索打开云电脑和添加远程主机表单。
- 设置逐页测试从英文搜索分别打开外观、语言、设备权限、连接器、技能、通知、部署中心和关于，逐页核对英文标题及返回路径。语言切换和设置目录的单元测试一起通过。
- 主要回归用例见 [SettingsSheetLocaleTests.swift](../Tests/OneDayUITests/SettingsSheetLocaleTests.swift)、[HubPresentationProbeTests.swift](../Tests/OneDayUITests/HubPresentationProbeTests.swift)、[FeedIdeasProbeUITests.swift](../Tests/OneDayUITests/FeedIdeasProbeUITests.swift) 和 [LibraryLayoutPinUITests.swift](../Tests/OneDayUITests/LibraryLayoutPinUITests.swift)。

## 繁体中文后续检查

### 入口与状态

| 入口 | 复查重点 |
|---|---|
| [首次见面](../Sources/OneDayApp/FirstMeetingView.swift)与[头像设置](../Sources/OneDayApp/AgentAvatarEditors.swift) | 检查繁体欢迎语与长昵称换行、默认模型未知和稍后设置、头像来源及辅助功能字号下的状态菜单。 |
| [聊天设备提示](../Sources/OneDayApp/ChatBottomBarViews.swift) | 日历、提醒事项和定位的权限入口在繁体中文下与设备详情页用词一致。 |
| [聊天顶栏](../Sources/OneDayApp/ChatView+HeaderAndActions.swift)和[服务器](../Sources/OneDayApp/ServerDetailView.swift) | 等待网络、重试秒数、重新登录、切换服务器及排队条数 |
| [通知设置](../Sources/OneDayApp/NotificationSettingsView.swift)和[新回复提示](../Sources/OneDayApp/ReplyCompletedNotifier.swift) | 「始终」选项的说明、会话名和无标题提示 |
| [对话模型](../Sources/OneDayApp/ChatModelPickerView.swift) | 最近使用、失效的模型选择、全部模型及搜索 |
| [常见问题](../Sources/OneDayApp/SettingsSupportViews.swift) | 添加服务器、设备权限和保存文件的入口名称，聊天使用同一份译文 |
| [App 图标](../Sources/OneDayApp/AppIconPickerView.swift) | 图标与主题列表的同名配色、选中项名称、旁白计数和切换按钮 |
| [云电脑](../Sources/OneDayApp/CloudComputerViews.swift)和[桌面接管](../Sources/OneDayApp/CloudComputerTakeoverView.swift) | 托管与 SSH 两种保存操作、密钥替换确认、内网提示、桌面控制和交还状态，复查大字号下的换行 |

文件大小共用 [L10n.fileSize](../Sources/OneDayCore/AppLocale.swift)，应用语言和系统语言不同时也按应用语言显示单位。另补齐了中枢的预定任务计数、加载失败提示和活动图标的旁白，以及分身数量、发送回执、云电脑确认和动态刷新说明。

词条库已有繁体中文。本轮新增的词条也随目录补齐繁体，后续沿用上表逐页检查繁体界面，重点核对附件和文件术语、服务器登录提示、动态计数，以及长文字在系统大字号下的换行。
