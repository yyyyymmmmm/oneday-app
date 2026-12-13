# 天天（Tiantian）角色与头像规格

天天是 Hodie（有天）的官方角色，也是 App 唯一的内置助手头像。[折纸飞燕](../../BRAND.md#品牌标记与-app-图标)用于 App 图标和品牌标记。品牌资产的使用范围及旧版角色的权利说明见 [BRAND.md](../../BRAND.md)。

## 形象与图像资源

天天是一只蓝白色的小燕子，冠羽和胸前围巾带有折纸般的折面。白色脸颊、深色眼睛和橙色小喙让表情在小尺寸下仍然清晰。

| 睁眼 | 眨眼 |
| --- | --- |
| <img src="../../App/Resources/Assets.xcassets/Tiantian.imageset/Tiantian.png" width="160" alt="天天睁眼"> | <img src="../../App/Resources/Assets.xcassets/TiantianBlink.imageset/TiantianBlink.png" width="160" alt="天天眨眼"> |
| [Tiantian.png](../../App/Resources/Assets.xcassets/Tiantian.imageset/Tiantian.png) | [TiantianBlink.png](../../App/Resources/Assets.xcassets/TiantianBlink.imageset/TiantianBlink.png) |

两张原图都是 1254 × 1254 像素的透明 PNG，在资源目录中均标记为 `3x`。更换图片时应保持画布、眼睛的位置和大小一致。[头像渲染组件](../../Sources/OneDayApp/TiantianAvatar.swift)只在眼睛区域叠加闭眼画面，使冠羽、翅膀和身形在眨眼时保持稳定。

## 配色与动作

振翅和转身由[离线生成脚本](../../Scripts/generate-tiantian-motion.sh)从原画和三维几何体生成。运行时 Core Animation 按顺序切换图集采样区域，手机无需实时渲染网格。两份透明图集每格 192 × 192 像素，每行 6 格。

| 动作 | 资源 | 用法 |
| --- | --- | --- |
| 振翅 | [24 帧](../../App/Resources/Assets.xcassets/TiantianFlight.imageset/TiantianFlight.png) | 每轮 0.63 秒。首次进入聊天时飞到顶栏，处理任务时会短暂连续振翅。 |
| 转身 | [30 帧](../../App/Resources/Assets.xcassets/TiantianSpin.imageset/TiantianSpin.png) | 每轮 1.08 秒。点按见面页或头像设置的大头像可以触发。聊天顶栏点按仍进入中枢，前台长回复完成时可播放一次。 |

- 「留白」和「信息蓝」保留原图的蓝色。其他[主题](../../Sources/OneDayCore/ChatTheme.swift)根据深浅外观调整蓝色羽毛，保留白色脸颊、眼睛和暖色喙足。
- 待命、连接、处理、生成、等待和完成状态使用不同的起伏幅度、倾角与节奏。切到后台、开启「减少动态效果」或请求静态画面时，头像停止起伏和眨眼。
- [头像设置](../../Sources/OneDayApp/AgentAvatarEditors.swift)可选择「天天」或「从相册选择」。点按大头像可让天天转一圈。自定义照片按圆形裁切显示，保留原色，不应用角色动效。

## 旧头像兼容

[预设目录](../../Sources/OneDayCore/AgentProfile.swift)保留服务端标识符 `yiriban`，界面显示「天天」。旧版的昼夜自动、太阳、月亮、星星及其他旧预设都显示为天天。用户自定义照片单独保存，[旧数据迁移](../../Sources/OneDayCore/IdentityCache.swift)保留照片选择。
