# OneDay 维护手册

发版、验收与构建陷阱的唯一口径。回退见 [release-rollback-runbook.md](release-rollback-runbook.md)，出包门真机路径清单见 [lifecycle-acceptance-checklist.md](lifecycle-acceptance-checklist.md)。

## 出包口径（2026-12-12 改版，2026-12-05「构建即出」作废）

**真机路径清单逐项实测才许出包**（lifecycle-acceptance-checklist.md
A–D，覆盖升级装包连真服逐项勾选留痕）；定向测试只跑改过套件
（全限定名＋xcresult 项数对账），全量定期跑不卡包，但不许拿
模拟器绿/定向绿替代真机清单。机器门
`Scripts/ci/release_gate.py` 每包必绿，合 main 前 `--strict`。

一包的固定动作：

1. 各线分支合入整合树，冲突逐处说明；语义抽查（同文件多线改动时核关键接缝在位）。
2. 机器门：`Scripts/ci/release_gate.py` 与 `check_symbol_motion.py` EXIT=0；真机清单 A–D 逐项勾选留痕。
3. 构建：模拟器 Debug、Release（generic iOS 无签名），两构建绿。
4. 升版单独一笔：`Project.swift` 四处版本号（`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` 与两处 Info.plist 镜像值）同步改。
5. 无签名 Release IPA 既定配方打包，**四点验读 IPA 本体**（不看日志打印）：
   - `CFBundleVersion` / `CFBundleShortVersionString` 与目标一致；
   - 备用图标齐全（现 8 个）；
   - 权限串无乱码（`�` 计数为 0）；
   - 二进制标记在（如「晨蓝」；中文串用 `LC_ALL=C grep -a` 查，`strings` 查不到 Swift 中文串）。
6. 落交付目录后回读 MD5＋字节数与打包机一致，才算交付。
7. 先生真机裁决后合 `main` 并推送，删已合分支与 worktree。

## 真机验收（每包必看）

- 边思考边回复：多步任务活动行标题滚动、旁白气泡与工具行交织、不攒大气泡。
- 思考行：进行中带 chevron＋已用时、整行可点原地展开；落定「已思考（用时 X）· N 步」，摘要就绪后换整理稿；**最终答复下方无状态行**。
- 键盘升起时离底位置不跳；视口宽度变化（旋转/分屏）离底不被拽走。
- 登录：密码登录直达（新服无钥匙交接）；旧服 capabilities 分流不回退。
- 抽屉、设置、外观各开一遍无闪退；深色模式与最大字号各看一帧。

## 常见坑

- **Tuist generate 污染 Derived plist**：经隧道远程 generate 偶发把 `Derived/InfoPlists/OneDayApp-Info.plist` 的中文串写坏。打包后必须读 IPA 本体 plist 验 `�=0`；污染则从干净源修复后重打。
- **打包前不许还原 `Derived/`**：仓库内提交的 Derived plist 是陈旧生成物，generate 后工作区副本才是当前版；generate 与打包之间 `git checkout -- Derived/` 会把版本戳打回旧版，出包版本号悄悄变旧。
- **新 worktree 先 `tuist install` 再 generate**，且 generate 带 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`、PATH 含 `/opt/homebrew/bin`。
- **测试计数看 xcresult 包，不看日志**：`xcodebuild -only-testing` 套件名不匹配会静默跳过还报 SUCCEEDED。验证集名单从上一版 xcresult 提取全限定名（目标/套件），并以总项数对账。
- **模拟器 UI 探针先设定位**（`simctl location set`），否则 App 卡在设备会话初始化。
- **构建机磁盘**：DerivedData 与模拟器是磁盘大头；每线收工清自家 DerivedData、关自家模拟器。
- **服务端重启纪律**：重启 Hermes 容器前查在飞会话为 0，不在用户对话中途重启。
- **配置回滚只摘自己加的行**，不整份恢复 config 备份（并发线可能已更新其他行）。

## 分支与 worktree 纪律

- `main` 唯一长命分支，永远可构建。
- 一线一分支一 worktree（`work/<topic>`），同分支同时只有一个写者；并行靠 worktree 隔离。
- 合 main 后删分支＋worktree；不留无主分支。
- 本体（Hermes 服务端）改动在开发容器里做、逐笔 commit，定版以补丁包回迁主服；生产服不原地改。

## 目录地图

| 路径 | 内容 |
| :--- | :--- |
| `Sources/OneDayApp` | SwiftUI App：连接、聊天、抽屉、中枢、动态/点子、文件、设置、外观 |
| `Sources/OneDayCore` | API 模型、SSE/run 事件、传输、部署包解析（无 UI） |
| `Sources/OneDayDesign` | 设计令牌与共享组件（数值走令牌不直写） |
| `Sources/OneDayWidgets` | 小组件 |
| `App/Resources` | 资产目录（图标、角色、连接器品牌图）＋部署包 zip |
| `Tests/` | OneDayAppTests / OneDayCoreTests / OneDayUITests |
| `hermes-native-skills-cn/` | 部署包母本（技能、提示词、模板）——改动走母本同步流程 |
| `docs/` | 用户/工程/运维文档与设计定版（`DESIGN-V4.md` 为编号定版账，代码注释引用其节号） |
| `Scripts/` | CI 校验、i18n、部署包校验等脚本 |
