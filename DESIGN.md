# Hodie iOS 界面设计

本页记录 OneDay 1.0.38（373）的源码现状。[设计原则](docs/DESIGN-PRINCIPLES.md)用于新页面和改版评审。

## 当前实现

| 项目 | 当前行为 |
|---|---|
| 底栏与顶部控件 | 原生 `TabView` 承载对话、动态、点子、目标、资源库五格。底栏图标保留无障碍名称。主要内容页共用页头，部分页头圆钮和聊天输入舱使用系统玻璃。见 [ContentView.swift](Sources/OneDayApp/ContentView.swift)、[共用页头](Sources/OneDayApp/ContentPageHeader.swift)和[聊天输入舱](Sources/OneDayApp/ChatBottomBarViews.swift)。 |
| 颜色与外观 | 主题管理页面背景、气泡、文字和操作色。用户可单独选背景或自选颜色。成功、警告、错误有各自的语义色。「留白」主题的助手消息底色可以和页面同色。见 [主题表](Sources/OneDayCore/ChatTheme.swift)、[背景规则](Sources/OneDayCore/AppearancePreferences.swift)和[颜色定义](Sources/OneDayDesign/DesignTokens.swift)。 |
| 字号 | 共用字阶映射到 iOS 文字样式，支持 Dynamic Type。外观页的字号滑杆作用于聊天消息和思考过程。应用锁按可用屏幕尺寸计算专用字号。见 [字阶角色](Sources/OneDayCore/TypeRoles.swift)、[外观设置](Sources/OneDayApp/AppearanceView.swift)和[应用锁](Sources/OneDayApp/AppLockPadlockView.swift)。 |
| 聊天列表 | UIKit `UICollectionView` 承载消息。气泡颜色跟随主题，思考与工具步骤按轮次组织。见 [聊天列表](Sources/OneDayApp/ChatNativeList.swift)及[气泡与思考过程](docs/spec/03-segmentation.md)。 |
| 共用组件与分隔线 | 共用页头、文件路径导航、读取失败和重试界面已有共用入口。设置用量详情等存量界面仍使用分隔线，聊天输入舱也用分隔线区分输入区和附加内容。见 [共用空态](Sources/OneDayDesign/EmptyState.swift)、[设置](Sources/OneDayApp/SettingsView.swift)和[文件路径导航](Sources/OneDayApp/FilesView.swift)。 |
| 品牌与角色 | App 图标使用几何环标。一日伴用于头像，预设包括昼夜自动、太阳、月亮和星星。见 [品牌说明](BRAND.md)和[一日伴规格](docs/brand/yiriban.md)。 |

[历史设计档案](docs/DESIGN-V4.md)保留源码注释引用的章节编号。历史条目中的底栏结构、气泡和配色数值对应当时的方案。
