# 界面评审清单

[界面设计](../DESIGN.md)按页面记录当前行为。改动交互时，在设备或模拟器上对照下面的场景复查。

## 颜色与文字

- 从 [DesignTokens](../Sources/OneDayDesign/DesignTokens.swift) 选取页面、卡片、正文、辅助文字和操作色。在实际底色上核对可读性，至少覆盖浅色、深色和一个自选背景。
- 正文链接保留下划线。主按钮的文字使用与填充色配对的前景色。禁用、处理中和失败三种状态都要能辨认，禁用文字不能仅靠降低透明度处理。
- 设置表单的说明和禁用操作使用中性文字。云电脑全屏控件叠在暗色遮罩上，使用媒体前景色。成功、警告和失败使用各自的语义色并提供文字说明。
- 使用系统文字样式和[共用字阶](../Sources/OneDayCore/TypeRoles.swift)。在大字号、较长的英文和法文、简繁中文下检查标题、按钮换行、键盘遮挡和滚动范围。另见[本地化复查](localization-review.md)。

## 操作与反馈

- 按钮整行可点。图标按钮提供旁白名称，常规触控目标至少为 44 pt。检查返回、关闭、取消和提交后的页面状态。
- 全宽主按钮使用共用样式，文案居中并保留左右边距。测试输入为空、输入有效、清空、重复提交、失败重试和完成六种状态。
- 使用 [SF Symbols 动效登记](../Sources/OneDayDesign/SymbolMotionRegistry.swift) 和共用动效令牌。开启「减弱动态效果」后，确认状态变化仍可看懂。缩放来源不可用时按[转场规则](../Sources/OneDayCore/ZoomTransitionPolicy.swift)回落。
- 首次连接的欢迎页等待用户选择。开启「减弱动态效果」时保留相同按钮。切换到[模型配置](../Sources/OneDayApp/FirstRunOnboardingView.swift)后，靠文字和静态图标区分读取、连接测试、成功和失败。
- 触感遵循应用开关。刷新、收到新回复、删除和撤销都有可见反馈。旁白开启时验证提示可读和操作可达。
- 更换图标先预览再确认。检查首尾两款、网格点选、滑动、旁白调节、重新打开选择页和返回默认图标。

## 自动检查

在仓库根目录运行以下命令。脚本仅检查各自声明的文件和规则，页面布局仍需实际打开验证。

```sh
python3 Scripts/ci/check_design_tokens.py
python3 Scripts/ci/check_symbol_motion.py
python3 Scripts/validate_i18n.py --check-code
```
