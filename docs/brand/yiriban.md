# 一日伴（Day Companion）角色规格

一日伴是 Hodie 的视觉角色，主要用于聊天和分身头像。角色的使用许可见[品牌说明](../../BRAND.md)，造型参考见[角色表](yiriban/character-sheet.jpg)。

## 角色要点

- 暖米白毛毡、圆头短肢、一对软耳、墨色眼睛。
- 胸口保留小日轮。换装沿用同一角色的脸和比例。
- 品牌图标使用独立的几何环标，详见[品牌标记](../../BRAND.md#品牌标记与-app-图标2026-12-01-定版)。

## App 内头像预设

预设 ID 和迁移规则见 [AgentProfile.swift](../../Sources/OneDayCore/AgentProfile.swift)。

| 预设 | ID | 打包图 |
|---|---|---|
| 昼夜自动 | `yiriban` | [YiribanDefault](../../App/Resources/Assets.xcassets/YiribanDefault.imageset/outfit-default.jpg) |
| 太阳 | `yiriban-sun` | [YiribanDefault](../../App/Resources/Assets.xcassets/YiribanDefault.imageset/outfit-default.jpg) |
| 月亮 | `yiriban-moon` | [YiribanSleep](../../App/Resources/Assets.xcassets/YiribanSleep.imageset/outfit-sleep.jpg) |
| 星星 | `yiriban-star` | [YiribanFocus](../../App/Resources/Assets.xcassets/YiribanFocus.imageset/outfit-focus.jpg) |

旧的 `yiriban-sleep` 和 `yiriban-work` 映射到月亮，`yiriban-travel` 和 `yiriban-focus` 映射到星星。未知的旧预设回到昼夜自动。
