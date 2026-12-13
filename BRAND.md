# Hodie（有天）brand assets

Hodie（有天，工程代号 OneDay）的源代码按仓库根目录 [`LICENSE`](LICENSE) 授权。本文件单独说明**品牌与角色资产**的权利边界：开源代码许可**不**自动转授下列角色与品牌图形。

Copyright (c) Hodie contributors. All rights reserved for brand assets described here, to the extent the law protects these works.

## 名称与用途

| 名称 | 含义 | 使用场景 |
| --- | --- | --- |
| **Hodie** | 国际名称，来自拉丁语「今天」 | 英文和法文的 App 显示名 |
| **有天** | 中文名称 | 简体和繁体中文的 App 显示名 |
| **OneDay** | 工程代号 | 仓库、构建目标及代码标识符 |
| **天天（Tiantian）** | 助手名称与当前官方角色 | 首次见面、聊天和头像设置中的内置形象 |
| **一日伴（Day Companion）** | 旧版视觉角色 | 旧版作品的权利说明见下文 |

## 品牌故事

**有天，就是这一天。**（One Day is Today.）

「有天我会把那本书写完。」「有天我要去看看海。」「有天，等我不忙了……」

每个人心里都攒着一串「有天」。它是最温柔的许诺，也是最体面的拖延——日子一天天过，那个「有天」永远不在日历上。

有天想陪你把「有天我会」变成「今天，我做了」。今天写下第一页，订下那张票，或者把拖了三年的事开个头。

## 品牌标记与 App 图标

有天的品牌标记是一只**折纸飞燕**。[矢量标记](docs/reference/oneday-mark.svg)采用蓝色图形和透明背景。

App 图标默认使用「信息蓝」。15 款图标沿用同一只飞燕的轮廓与折面，配色对应 [15 个主题](Sources/OneDayCore/ChatTheme.swift)。陶朱和酒红两款分别取陶褐和梅紫，保留主题的底色。每款均有浅色和深色版本，主图标另有供 iOS 着色的 `tinted` 版本。

[图标生成脚本](Scripts/generate-app-icons.swift)保留[信息蓝浅色母版](App/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png)，生成其他外观、预览图、关于页备用位图和透明 SVG。锁屏和灵动岛的实时活动使用同一套[飞燕轮廓](Sources/OneDayDesign/SwallowMark.swift)。需要重新导出时，在 macOS 的仓库根目录执行脚本开头给出的命令。

打开「设置 → 外观 → App 图标」，左右滑动[预览区](Sources/OneDayApp/AppIconPickerView.swift)，或直接点选下方三排缩略图中的任意一款。点「使用此图标」才会更换主屏幕图标。更改聊天主题时保留当前图标。

## 天天（Tiantian）

天天是有天当前的官方角色，也是 App 唯一的内置助手头像。蓝白色的小燕子有一对深色眼睛、橙色小喙和折纸形的冠羽。首次见面和聊天中使用的形象、主题配色、眨眼、振翅与转身动效见[天天角色与头像规格](docs/brand/tiantian.md)。

## 一日伴（Day Companion）

「一日伴」是 Hodie（有天）的旧版视觉角色（口语可称「大宝」）。原有权利说明继续适用。

本声明保护的是角色本身，不限于某一文件：造型、面部与表情、胸口日轮标记、程序化渲染外观、以及据此衍生的插画、位图、动画与简化剪影。

一日伴采用暖米白毛毡全身造型，眼睛为墨色，胸口有小日轮。日常、工作、专注、出行和休息造型沿用同一角色，每套服装均保留日轮。

## 其他品牌资产

| 资产 | 位置 |
| --- | --- |
| 天天角色与头像规格 | [`docs/brand/tiantian.md`](docs/brand/tiantian.md) |
| 折纸飞燕矢量标记 | [`docs/reference/oneday-mark.svg`](docs/reference/oneday-mark.svg) |
| App 主图标（信息蓝） | [`App/Resources/Assets.xcassets/AppIcon.appiconset`](App/Resources/Assets.xcassets/AppIcon.appiconset) |

在本文件中，“brand assets” 指一日伴角色、上表资产、折纸飞燕（App 图标），以及后续以一日伴为主角的空态图、加载图与通知贴纸。

## 不是品牌资产

- **源代码**（含绘制一日伴的 SwiftUI 代码）仍按根目录 `LICENSE` 授权。
- **第三方商标与图标**（通道图标、MCP 品牌图等）归各自权利人。
- **用户自上传头像**不属于 OneDay 品牌资产。

## 不经另行书面许可即可做的事

- 构建并运行本仓库，品牌资产保持原样，供自己或团队使用。
- Fork 本仓库以开发并向本项目提交 pull request。
- 分享未改动的本仓库副本或官方发布构建。
- 使用未改动的截图、录屏与应用图标撰写评测、教程或介绍 OneDay。
- 如实说明某项目「基于 OneDay」或「OneDay 的 fork」。

## 需要书面许可的事

- 在自有应用、网站、商品或营销中使用「一日伴」、其日轮造型或极易被认作一日伴的仿作。
- 发布一日伴的改绘、描摹、新姿态/表情包、3D 模型，或足以让人误认为官方角色的变体。
- 以暗示官方背书的方式使用「一日伴」「OneDay」「天天」名称或角色。

## 若发布 fork

源代码许可允许复制与修改代码；**不**附赠品牌资产转授。在发布改版或对外构建前：

1. 将一日伴、专用 App Icon 与其它 brand assets 替换为自有作品；
2. 使用不同于 OneDay / 一日伴 的产品名与 bundle id；
3. 保留 `LICENSE` 要求的版权与许可声明。

## 申请许可

在 issue 标题中使用 `Brand asset request`，说明用途与展示位置。仅书面同意有效。
