# Hodie（有天）brand assets

Hodie（有天，工程代号 OneDay）的源代码按仓库根目录 [`LICENSE`](LICENSE) 授权。本文件单独说明**品牌与角色资产**的权利边界：开源代码许可**不**自动转授下列角色与品牌图形。

Copyright (c) Hodie contributors. All rights reserved for brand assets described here, to the extent the law protects these works.

## 命名体系（2026-12-01 定版）

| 名称 | 指什么 | 口径 |
| --- | --- | --- |
| **Hodie** | 英文/国际名（App 显示名，拉丁语「今天/这一天」） | 用户可见面英文一律 Hodie |
| **有天** | 中文名与品牌故事 | 中文用户可见面用「有天」 |
| **OneDay** | 工程/仓库代号 | 只用于仓库名、代码标识符、工程内部，不上用户可见面 |
| **天天（Tiantian）** | 住在 Hodie（有天）里的助手 | **对外正式名**：介绍、文档、部署包统一称「天天」 |
| **一日伴（Day Companion）** | 视觉角色 | 只作头像、空态、贴纸与插画，不是助手的名字，也不作 App 图标（见下节） |

## 品牌故事

**有天，就是这一天。**（One Day is Today.）

「有天我会把那本书写完。」「有天我要去看看海。」「有天，等我不忙了……」

每个人心里都攒着一串「有天」。它是最温柔的许诺，也是最体面的拖延——日子一天天过，那个「有天」永远不在日历上。

Hodie（有天）就是为这句话造的。我们不信「有天」该是一个遥遥无期的将来：它可以是今天——今天写下第一页，今天订下那张票，今天把拖了三年的事开个头。Hodie（有天）做你的个人助手：记得你说过的每一句「有天我会」，在合适的时候把它递回你手边，陪你把它过成一句「今天，我做了」。

一句话版：你随口说过的每一句「有天我会」，Hodie（有天）都记得——它陪你把「有天」，过成「这一天」。

## 品牌标记与 App 图标（2026-12-01 定版）

- **App 图标定版**：蓝色几何环标——蓝底（#0052D9）圆角方形，白色的粗环留一个缺口，缺口右上方一枚圆点。标记本体见 [`docs/reference/oneday-mark.svg`](docs/reference/oneday-mark.svg)（该文件为蓝标透明底版，图标呈现为其反白版），成品位于 `App/Resources/Assets.xcassets/AppIcon.appiconset`。
- **寓意**：环没有合拢，像一句没说完的「有天……」；缺口旁那一点，是落下的句号——就是这一天。图标与品牌故事同源。
- 一日伴与 IP 熊是**角色资产**（头像、空态、贴纸、插画），**不作 App 图标**；此前「IP 熊当图标」的口径（2026-11-29）就此作废。

## 一日伴（Day Companion）

「一日伴」是 Hodie（有天）的主视觉角色（口语可称「大宝」）。本声明保护的是角色本身，不限于某一文件：造型、面部与表情、胸口日轮标记、程序化渲染外观、以及据此衍生的插画、位图、动画与简化剪影。

| 要点 | 说明 |
| --- | --- |
| 正式名 | 一日伴（英文展示：Day Companion） |
| 造型 | 暖米白毛毡 Q 版全身；墨色眼；胸口小日轮（每套服装必显） |
| 变体规则 | **同一角色**换服饰/姿态（日常/工作/专注/出行/休息），不换物种 |
| App 资产 | `YiribanDefault`、`YiribanSleep` 和 `YiribanFocus` |
| 规格与角色表 | [`docs/brand/yiriban.md`](docs/brand/yiriban.md) · [`docs/brand/yiriban/`](docs/brand/yiriban/) |

## 其他品牌资产

| What | Where |
| --- | --- |
| 一日伴角色定义与导出规格 | [`docs/brand/yiriban.md`](docs/brand/yiriban.md) |
| OneDay 几何标记 | [`docs/reference/oneday-mark.svg`](docs/reference/oneday-mark.svg) |
| App Icon（现网） | [`App/Resources/Assets.xcassets/AppIcon.appiconset`](App/Resources/Assets.xcassets/AppIcon.appiconset) |

在本文件中，“brand assets” 指一日伴角色、上表资产、蓝色几何环标（App 图标），以及后续以一日伴为主角的空态图、加载图与通知贴纸。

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
