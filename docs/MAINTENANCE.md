# OneDay 维护手册

本手册说明发版检查、构建和产物核对。每次发版按[真机验收清单](lifecycle-acceptance-checklist.md)逐项记录结果。故障处理见[回退手册](release-rollback-runbook.md)。

## 1. 合入前检查

1. 核对本次变更范围、分支和工作区状态。多人同时修改同一文件时，合并后复核调用处、测试和资源是否匹配。
2. 从仓库根目录执行以下检查。发版时运行 `release_gate.py`，合入 `main` 前加 `--strict`。

```sh
python3 -B Scripts/ci/release_gate.py
python3 -B Scripts/ci/check_symbol_motion.py
python3 -B Scripts/ci/check_design_tokens.py
python3 -B Scripts/validate_i18n.py --check-code
```

[发版检查脚本](../Scripts/ci/release_gate.py)校验版本号、清单中的关键项目及部分硬编码和旧接口。严格模式还会检查 `ChatRowBuilder.rows` 在流式和落定两种状态下的调用。脚本只检查清单内容，真机结果由测试人员填写。若改动清单关键项，同步核对脚本中的 `required`。

涉及部署包时另跑 `python3 -B Scripts/verify-kit-zip.py`，检查当前工作区源码、清单与对应 ZIP。线上发布时间和插件升级条件见[部署说明](deploy.md)。

## 2. 构建与测试

- 在 [Project.swift](../Project.swift) 同步维护 `MARKETING_VERSION`、`CURRENT_PROJECT_VERSION` 以及 App 和扩展各自的 `CFBundleShortVersionString`、`CFBundleVersion`。工程与 `Derived/InfoPlists` 由 Tuist 生成。
- 新工作区先运行 `tuist install`，再运行 `tuist generate --no-open`。打开 `OneDay.xcworkspace`，选择 `OneDayApp`，验证模拟器 Debug 与通用 iOS 设备的无签名 Release 构建。
- 对改动涉及的套件执行定向测试。使用 `-only-testing:测试目标/套件名` 时，从 `.xcresult` 核对套件、执行数、跳过项与失败项。构建成功或测试命令退出正常时，仍需确认目标用例实际执行。
- [iOS 工作流](../.github/workflows/ios-native.yml)区分构建测试包和运行测试。定时或手动触发时运行测试，手动触发时另产出无签名 IPA。实际验证范围以对应任务和结果包为准。

## 3. 真机与交付

1. 按[验收清单 A–D](lifecycle-acceptance-checklist.md)在存量设备覆盖升级并连接真实服务。记录构建号、日期、设备、服务版本和结果。重点检查存量主聊与旁聊、引导和排队、离线重连、附件与本次改动的页面。个人签名包验证前台恢复，具备推送权限的构建另验 [APNs](../backend/PUSH.md)。
2. 核对深色外观、大字号、键盘与旋转时的阅读位置。图标调整时检查默认「信息蓝」和所有备用主题。主题列表、备用图标声明、缩略图与编译后的图标信息应一致，详见[图标测试](../Tests/OneDayAppTests/AppIconBitmapTests.swift)。
3. 解压最终 IPA，验读主应用与扩展的 `Info.plist`。检查包标识、版本号、构建号、图标清单和权限文案，排查乱码和缺失资源。交付后复核文件大小与校验值。
4. 保留签名包、对应代码版本及 dSYM。重启 Hermes 前确认没有正在执行的会话。涉及实例配置的调整应保留其他并行变更，按[服务端说明](../backend/README.md)备份数据。

## 目录索引

| 路径 | 内容 |
| --- | --- |
| [Sources/OneDayApp](../Sources/OneDayApp/) | SwiftUI 应用、页面与交互状态 |
| [Sources/OneDayCore](../Sources/OneDayCore/) | API 模型、会话事件与回执、传输、部署包解析 |
| [Sources/OneDayDesign](../Sources/OneDayDesign/) | 设计令牌和共享组件，参见[设计规范](../DESIGN.md) |
| [Sources/OneDayWidgets](../Sources/OneDayWidgets/) | 实时活动扩展 |
| [App/Resources](../App/Resources/) | 图标、角色、品牌图等资源及本地化文件 |
| [Tests](../Tests/) | OneDayAppTests、OneDayCoreTests、OneDayUITests |
| [Scripts](../Scripts/) | CI、翻译、反馈接收及部署包检查 |
| [Distribution/Hodie](../Distribution/Hodie/) | 部署包清单和各版本 ZIP |
| [hermes-native-skills-cn](../hermes-native-skills-cn/) 与 [plugin/oneday](../plugin/oneday/) | 部署包与插件源码 |
| [docs](README.md) | 使用指南、开发和运维文档 |
