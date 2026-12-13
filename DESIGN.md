# Hodie iOS 界面设计

本页描述当前 iOS 客户端。版本号见 [Project.swift](Project.swift)。[设计原则](docs/DESIGN-PRINCIPLES.md)用于新页面和改版评审。

## 启动与首次登录

[系统启动画面](Project.swift)使用适配深浅色的 `LaunchBackground`。App 打开后，[工作区准备页](Sources/OneDayApp/OneDayApp.swift)沿用当前主题底色，按账号异步打开本地数据。准备超过 0.8 秒才显示「正在准备你的工作区…」。数据就绪即可进入，快速启动没有最低停留时间。

### 登录和见面

1. [登录页](Sources/OneDayApp/ConnectView.swift)显示折纸飞燕、Dashboard 地址、账号和密码。地址支持域名、IP、端口和完整网址，默认使用 HTTPS。添加服务器和重新登录共用同一输入组件。用户可以点「验证并连接」，也可直接体验示例数据。「连接指南」提供部署说明与反馈入口。连接失败时可修改信息、重试或查看连接自检。
2. [首次连接判断](Sources/OneDayCore/FirstRunOnboarding.swift)比较服务器地址和上次连接记录，跳过已完成引导的服务器。[见面页](Sources/OneDayApp/FirstMeetingView.swift)显示当前助手的头像和名称。动画结束后仍等待用户操作。
3. 已确认有默认模型时显示「开始对话」。没有默认模型或暂时无法确认时，可以[配置模型](Sources/OneDayApp/FirstRunOnboardingView.swift)后返回，也可以点「稍后设置」直接进入工作台。稍后设置会跳过首聊问候。
4. [头像转场](Sources/OneDayApp/FirstMeetingTransition.swift)使用见面页和[聊天顶栏](Sources/OneDayApp/HubIdentityCapsule.swift)中头像的实际位置。聊天就绪且两端位置可用时，头像缩小并移动到顶栏。隐藏顶栏头像、开启「减少动态效果」、使用辅助功能字号或无法取得位置时，画面淡出。工作区准备较慢时先撤去遮罩，显示真实加载状态。

### 首次对话

点「开始对话」后，若账号、导航目标与会话状态仍匹配，[聊天页](Sources/OneDayApp/ChatView+MainlineAndSync.swift)会新建「初次见面」旁聊，请助手问候并询问用户希望如何被称呼。[问候请求](Sources/OneDayApp/FirstConversation.swift)使用当前界面语言，不附带日历、提醒事项和定位数据。正常发送的请求不显示用户气泡，待发和失败状态保留处理入口。

首次收到助手的文字回复后，当输入框和附件区为空且没有发过自己的消息时，[聊天页](Sources/OneDayApp/ChatView.swift)提供「帮我规划今天」「你能做些什么」「陪我聊聊天」。点选会填入输入框，用户可以编辑后再发送。

## 导航与外观

| 项目 | 当前行为 |
|---|---|
| 底栏与顶部控件 | 原生 `TabView` 承载对话、动态、点子、目标、资源库五格。底栏图标保留无障碍名称，手动切换栏位遵循 App 的触感反馈开关。主要内容页共用页头，部分页头圆钮和聊天输入舱使用系统玻璃。头像和姓名胶囊可独立隐藏。单独显示时按顶栏圆钮对齐，两项隐藏后保留图标形式的中枢入口。聊天页姓名胶囊显示当前活动，右上角铃铛打开消息记录。资源库右上角的搜索和更多菜单共用一个玻璃胶囊，各自保留点击区域。见 [ContentView.swift](Sources/OneDayApp/ContentView.swift)、[共用页头](Sources/OneDayApp/ContentPageHeader.swift)和[聊天输入舱](Sources/OneDayApp/ChatBottomBarViews.swift)。 |
| 会话抽屉 | [抽屉](Sources/OneDayApp/DrawerView.swift)负责会话入口、操作和搜索。时间分组按本地自然日计算，[分组函数](Sources/OneDayCore/SidebarGrouping.swift)区分今天、昨天、过去 7 天、过去 30 天及更早的月份。搜索结果单独处理。 |
| 颜色与外观 | 主题管理页面背景、气泡、文字和操作色。用户可单独选背景或自选颜色。成功、警告、错误有各自的语义色。正文链接共用独立的链接色，随主题取色并按页面或气泡底色校正对比度，行内链接保留下划线。聊天空态推荐使用主题弱色卡面，标题和副标题按卡面计算对比度。「留白」主题的助手消息底色可以和页面同色。见 [主题表](Sources/OneDayCore/ChatTheme.swift)、[背景规则](Sources/OneDayCore/AppearancePreferences.swift)和[颜色定义](Sources/OneDayDesign/DesignTokens.swift)。 |
| 界面语言 | 设置中的「语言」控制 App 文案和格式化。静态标签和动态文案共用 String Catalog。改动范围和繁体中文后续检查见 [界面本地化改动记录](docs/localization-review.md)。 |
| 字号 | 共用字阶映射到 iOS 文字样式，支持 Dynamic Type。外观页的字号滑杆作用于聊天消息和思考过程。应用锁按可用屏幕尺寸计算专用字号。见 [字阶角色](Sources/OneDayCore/TypeRoles.swift)、[外观设置](Sources/OneDayApp/AppearanceView.swift)和[应用锁](Sources/OneDayApp/AppLockPadlockView.swift)。 |

## 对话与连接

| 项目 | 当前行为 |
|---|---|
| 聊天列表 | UIKit `UICollectionView` 承载消息。气泡颜色跟随主题，思考与工具步骤按轮次组织。见 [聊天列表](Sources/OneDayApp/ChatNativeList.swift)及[气泡与思考过程](docs/spec/03-segmentation.md)。 |
| AI 回复完成触感 | 用户在当前对话连续等待实时回复至少 10 秒，且本轮成功落定新回复时，轻触一次。短回复、手动停止和历史补载无完成触感。触感跟随 App 的触感反馈开关。见 [聊天落定](Sources/OneDayApp/ChatView+SendAndOutbox.swift)。 |
| 断线恢复 | 聊天顶栏与服务器详情共用连接状态。手机离线时等待网络，连接中断时显示重试倒计时，可点「立即重试」。登录失效时可进入服务器详情重新登录，或选择其他已保存的服务器。见 [状态判断](Sources/OneDayApp/AgentHubStore.swift)和[服务器详情](Sources/OneDayApp/ServerDetailView.swift)。 |
| 其他对话的回复 | 「设置 → 通知 → 回复完成通知」默认选「仅后台」。选择「始终」后，在前台查看其他页面也能收到提示。点按可返回对话，向上滑动或点关闭可收起。前台仅显示会话名，常规停留 4 秒，旁白开启时为 8 秒。见 [回复提示](Sources/OneDayApp/ReplyCompletedNotifier.swift)。 |
| 本对话模型 | 从聊天中枢打开选择器，首先显示服务器默认、当前选择及最多三个最近手选的可用模型。记录按服务器和账号保存。展开「全部模型」可浏览服务商，搜索直接匹配全部可见模型。见 [模型选择器](Sources/OneDayApp/ChatModelPickerView.swift)。 |
| 使用指南 | 「设置 → 支持 → 常见问题」和聊天共用文章。直接询问如何添加服务器、开启设备权限或保存文件时，客户端会把匹配的说明作为本轮参考发给模型。消息气泡保留原文。见 [使用指南](Sources/OneDayApp/SettingsSupportViews.swift)。 |

## 内容与文件

| 项目 | 当前行为 |
|---|---|
| 共用组件与分隔线 | 共用页头、文件路径导航、读取失败和重试界面已有共用入口。设置用量详情等存量界面仍使用分隔线，聊天输入舱也用分隔线区分输入区和附加内容。见 [共用空态](Sources/OneDayDesign/EmptyState.swift)、[设置](Sources/OneDayApp/SettingsView.swift)和[文件路径导航](Sources/OneDayApp/FilesView.swift)。 |
| 动态与点子反馈 | 下拉指示跟随列表请求，附加信息继续加载。普通成功提示约 2.2 秒，刷新失败保留重试入口，通常显示 6 秒，旁白开启时延长。侧滑删除的撤销条显示 4 秒。见 [刷新反馈](Sources/OneDayApp/ContentRefreshFeedback.swift)和[撤销条](Sources/OneDayApp/SpringSwipeRow.swift)。 |
| 动态「关于」 | 从帖子动作行下方原地展开，标题、正文和动作行保持原位。只在展开区使用从顶部锚定的缩放和高度变化，减少动态效果开启时直接切换。各条动态独立展开。见 [动态页](Sources/OneDayApp/FeedView.swift)。 |
| 文件打开页 | 聊天附件、工作区和资源库的普通文件共用文件页。支持的内容在页内预览，ZIP 等不可预览文件居中显示折角图标、文件名、大小、预览状态和「保存到“文件”」「分享」两个胶囊按钮。长文件名在中间省略，保留扩展名，导出时使用完整名称，敏感文件仅显示锁定说明。保存直接调起系统文件选择器。见 [文件打开页](Sources/OneDayApp/FileOpenView.swift)。 |
| 添加附件 | 聊天底部浮层将相机与最近照片放在横向照片条，把文件和视频入口放在同一组。授权后当前面板立即刷新最近照片，选中后显示带数量的确认按钮。面板底色、入口底色和选中态通过主题令牌解析。见 [添加附件](Sources/OneDayApp/AttachmentPanelView.swift)。 |

## 设备与品牌

| 项目 | 当前行为 |
|---|---|
| 设备权限 | 登录及配置模型时跳过设备授权。用户在[聊天输入框](Sources/OneDayApp/ChatBottomBarViews.swift)明确询问日历、提醒事项或位置时，如果尚缺授权，输入框旁可能显示权限入口。识别草稿不会读取这些数据或改变授权。[访问设置](Sources/OneDayApp/DeviceViews.swift)分开管理 iOS 系统权限和助手读取权限。修改日历和提醒事项需在设备权限详情另行开启。 |
| 通知授权 | 「设置 → 通知」按当前权限提供「允许通知」或「去系统设置开启」。已授权时隐藏申请入口。回复完成提醒的显示偏好与系统授权分别管理。见[通知设置](Sources/OneDayApp/NotificationSettingsView.swift)。 |
| 云电脑 | 设备列表把 Hermes 宿主机和远程主机分开。宿主机提供桌面、工作区和终端入口。托管桌面接管页可在「实时画面」和「直接操作」之间切换，从聊天接管后可「交还给天天」。见 [云电脑](Sources/OneDayApp/CloudComputerViews.swift)和[桌面接管](Sources/OneDayApp/CloudComputerTakeoverView.swift)。 |
| 添加远程主机 | 先选接入方式，再配置凭据。每个 Hermes 档案有一台预置托管云电脑，直接填写 Simular Box API 密钥后点「保存并测试连接」。SSH 主机和内网电脑先填名称，再配置系统、地址、用户名、端口与密钥，点「保存 SSH 配置」。说明文字和禁用按钮按实际底色调整对比度，主操作居中。输入不完整时保存按钮禁用，添加流程也可选择「稍后再填」。见 [添加和凭据表单](Sources/OneDayApp/CloudComputerViews.swift)。 |
| App 图标 | 15 款配色共用折纸飞燕造型，默认「信息蓝」。各款均有浅色、深色版本，主图标另有系统着色版。「设置 → 外观 → App 图标」中滑动或点按缩略图预览，点「使用此图标」应用。聊天主题和主屏幕图标分别设置。见 [图标选择器](Sources/OneDayApp/AppIconPickerView.swift)和[图标生成脚本](Scripts/generate-app-icons.swift)。 |
| 品牌与角色 | [折纸飞燕](docs/reference/oneday-mark.svg)是品牌标记，[天天](docs/brand/tiantian.md)是官方角色和唯一内置头像。[助手名称](Sources/OneDayCore/AgentProfile.swift)优先取服务器缓存，空名称在界面上显示为「天天」，不会因此改写服务器名称。 |
| 头像选择 | 在中枢点头像，选「更换虚拟形象」。[头像设置](Sources/OneDayApp/AgentAvatarEditors.swift)提供「天天」和「从相册选择」。[动态头像](Sources/OneDayApp/TiantianAvatar.swift)按主题调整羽色，支持眨眼、振翅和转身，减少动态效果时保留静态画面。自定义照片保留原色并按圆形裁切。 |

## 复查与维护

运行 `python3 Scripts/ci/check_design_tokens.py` 可检查聊天、附件、模型选择、设置、服务器、云电脑和资源库等界面的直接配色、固定字号、圆角和阴影。检查范围见 [界面清单](Scripts/ci/check_design_tokens.py)，CI 运行同一脚本。

[评审清单](docs/DESIGN-PRINCIPLES.md)覆盖外观、字号、动效和可达性。图标、反馈时机和云电脑表单的模拟器回归见 [SettingsSheetLocaleTests.swift](Tests/OneDayUITests/SettingsSheetLocaleTests.swift)。
