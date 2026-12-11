# OneDay 的 Hermes 后端

> 口径定版（2026-12-11 治本施工图）：**官方原装钉 tag v1.0.2
> （`750c82d8c6ea`）+ 一个 OneDay 插件**，不动官方源码；自创产品面
> 收进插件命名空间 `/api/plugins/oneday/…`，推送走自营 sealed relay。
> 实例现跑 v1.0.0，升 v1.0.2 与插件安装在一期同批验收。11 个旧补丁
> 分期整删（产品面进插件、平台面删改上游原生），补丁集与自建镜像
> 四期整删；在此之前 `patches/` 仅为退役中的存量，不许新增补丁、
> 不许按旧口径扩面。接口清单见 [../docs/API-SURFACE.md](../docs/API-SURFACE.md)，
> 契约 spec 见 `../docs/spec/`。

安装形态：原装 Hermes（官方镜像/官方安装，钉 release tag、不钉
main 漂移头）+ OneDay 插件（独立目录/仓，`hermes plugins install
… --enable` 或 App 内 `plugins.manage` 代装、能力串预检）+ App +
推送 relay。每用户一实例可保留为托管形态，但实例内是原装+插件。
升级 = 换官方 tag + 跑 parity 审计脚本看契约 diff + 插件能力串
降级；不再整树自建镜像。快速部署包（技能/模板）保留，与插件
分工不变。

下文 compose、实例隔离与业务归属段落描述的是迁移期存量形态，
与上文定版冲突处以上文为准；四期随补丁集整删同批重写本文件。

每位用户分配独立实例、私有数据卷、服务凭据和路由。在该用户的实例内，Dashboard 管配置和管理操作，Gateway 管会话执行，iOS 管系统授权与展示。SQLite、配置和工作区归实例所有。生产数据、环境文件和凭据不进入补丁。

[逐项验收清单](TASKS.md)记录源码、隔离测试、运行验证和客户端切换进度。

[compose.yaml](compose.yaml) 使用项目级卷和网络，每个用户选择唯一 Compose 项目名和一对宿主端口。注入该实例的 INSTANCE_LOGIN、INSTANCE_PASSWORD_HASH、INSTANCE_SESSION_SECRET、INSTANCE_DASHBOARD_PORT 和 INSTANCE_GATEWAY_PORT 后，通过 `docker compose -p <实例名> -f backend/compose.yaml up -d --build` 启动。两端口只监听宿主回环，公网入口由部署方将已认证用户路由至所属实例。每个实例单独生成并持久保存 32 字节随机签名密钥，Dashboard 与 Gateway 使用同一值。密码哈希按上游 basic_auth 提供方的格式生成。备份与恢复的单位是实例数据卷。

[box_connection.py](box_connection.py) 在目标实例 Hermes 环境中运行。无参数只返回凭据是否存在、是否已注册、API 网关是否启用。显式指定 `--enable` 可用已保存密钥注册官方 Simular MCP，`--probe` 发起工具目录探测。现有自定义配置会保留。

### 首次启动与已有用户

Compose 将已有部署包里的 SOUL 模板和三个基础技能（聊天卡片、Markdown 文档、点子捕捉）只读挂到官方镜像的模板目录。Hermes 的首启逻辑把 SOUL 写入新数据卷，`skills_sync` 管技能指纹与更新。新用户的记忆库从空内容开始。卡片格式由技能向模型说明，Swift 负责解析与显示。技能描述与实际连接器授权分别管理。

旧客户端曾将手记写入 Dashboard 文件根目录的 MEMORY.md / USER.md。Hermes 记忆首次读取时，将这两个文件幂等导入实例私有的 `memories/memory.sqlite3`，后续 Agent 与原生 `/api/learning/memories` 接口读写稳定 ID 的结构化记录。Markdown 文件继续由后端维护，供系统提示词、旧版本读取和人工检查使用。兼容镜像被外部编辑时，后端按摘要检测并同步内容，既有条目尽可能保留 ID。升级前在目标实例的 Python 环境运行 `python import_legacy_memories.py <旧文件目录>` 预览计数，再用 `--apply` 导入旧 App 写入的列表项。原文件保留；退出码 1 表示有未识别行或条目被当前记忆策略拒绝，需要检查这部分内容。已存在的条目跳过。没有旧文件的新实例可直接使用。

### 客户端、服务端和技能各自负责什么

```text
OneDay iOS（SwiftUI）
├─ iOS 系统权限、通知授权、手势、缓存和上传进度
├─ 账户的 Hermes 实例
│  ├─ Gateway：密码会话鉴权、对话执行、事件流、中断、工具发现、文件目录与下载票据
│  ├─ Dashboard：配置和面板登录、MCP、技能、频道、看板、记忆、头像、上传、动态与点子
│  └─ 私有数据卷：会话与用量、文件对象、点子、记忆、配置、技能、身份
└─ 外部服务：技能市场目录；用户接管云电脑时的 Simular SDK
```

| 功能 | 实现归属及其边界 |
| --- | --- |
| 聊天、审批、会话 | Hermes 执行任务并判定审批。OneDay 在该上游版本上维护密码会话贯通、消息分段、交付文件等差异。设备负责重连、恢复显示、取消和审批操作。会话 import 的明确维护门错误允许空会话走 Gateway 创建。 |
| 工具与电脑 | MCP 管理、发现、OAuth 和权限复用 Hermes。OneDay 提供 Box 绑定和凭据卡。聊天由 Hermes 调工具；用户打开桌面、文件或终端接管时，iOS SDK 仍会直连供应商。 |
| 技能与设置 | Hermes 保存技能、锁定状态、配置和模型。App 提供原生管理页，技能市场目录另走 SkillHubCN；本地系统权限由 iOS 判定。设置导航是客户端实现，配置值与可选项以服务端为准。 |
| 点子与动态 | OneDay 在实例内维护兴趣、推荐和点子状态，后台任务负责生成。用户及技能的手记经结构化接口或同库命令写入，采纳动作由后端记录。 |
| 目标、活动和通知 | 目标优先使用官方 Kanban；旧服仍有工作区兼容入口。活动由 Gateway 按 run 写入实例私有账本，列表和详情经原生接口共享给同一实例的设备；旧服务器历史只作为明确兼容路径展示。通知已读与移除是两类独立回执。 |
| 文件 | 聊天中以文件方式上传的附件与 Agent 交付共用实例文件目录和内容 ID。资源库从服务器列举文件并按需换下载票据。直接从相册发给模型的图片仍使用多模态输入。普通工作区文件、头像、SOUL 使用面板文件或专属管理接口。 |
| 记忆与身份 | 实际记忆由 Hermes MemoryStore 管理。客户端读写学习图谱节点。SOUL 走官方 profile 接口；OneDay 新增头像选择接口，图片仍存实例文件库。 |
| 用量与运维 | 模型消耗写入实例 SQLite。官方提供备份与导入；客户端本地聊天备份另行管理。测试范围与旧数据估算口径见管理验收记录。 |

模型依据 SOUL、技能说明和用户兴趣组织内容。卡片能否出现仍受模型输出影响；识别卡片、接受哪些字段、执行动作、权限校验、回执和计量由代码决定。iOS 接管桌面、第三方授权、系统权限和服务端用量各有自己的授权主体。

### 升级有旧点子的实例

服务端首次读取会从私有卷的 `workspace/ideas/INBOX.md` 或历史根目录的 `ideas/INBOX.md` 导入旧条目，保留原文件。结构化存储启用后，新客户端和技能写同一份 SQLite。旧客户端继续改旧文件中的已有条目，这些改名和归档不会覆盖结构化记录。涉及多台设备时应一起升级客户端。切换前使用 Hermes 的实例备份保留旧状态。

[两实例实测和复现命令](MANAGEMENT.md) · [远程通知与签名](PUSH.md) · [全部待办](TASKS.md)

### 平台面补丁处置（治本二期主链切换，2026-12-12）

判据分两层：①现行服不断——删补丁文件不改运行中容器/进程，
仓内亦无构建/compose 路径自动套用 `backend/patches/*.patch`，
故删文件本身不影响现行服；②重建/回滚不断——只有能力已由
原装 Hermes + 插件部署证明可替代、或该面已明确退役且回滚
不再需要时才删。混合补丁（平台面与未证明可替代面同文件）
在 hunk 级归属与替代证明齐备前保留，不为清零冒险。

已删（5）：`0002`（记忆创建已由插件 memory CRUD 替代：
2026-12-12 NAS 实例实装证明 context 实返+memory
create/list/import 幂等/delete 全通，App 已切
`/api/plugins/oneday/memory`，Sources 内
`/api/learning/memory` 零命中；余 hunk 为上游测试
适配、非产品面）、`0003`（ideas 插件化）、`0005`
（推送登记插件化 `plugin/oneday/core.py` push 面 +
App 已走 `/api/plugins/oneday/push/devices/…` +
sealed relay 本体）、`0010`/`0011`（官方 Webapp
替代自研 web shell/视觉面）。

保留（6）逐个判据（2026-12-12 续棒二复核，插件
已在 NAS v1.0.0 实例实装证明：doctor 零警告、
enable 后 context 实返 11 features、产品面 25 项
路由检查全通；以下各件替代证明仍未齐）：
- `0001` 混合大补丁：feed/inbox/analytics 已插件化、webui 退役、
  busy/stop canonical 原生，但 anthropic 转换/agent runtime/
  password_session/file_send 等 hunk 归属与替代证明未逐块齐备。
- `0004`：头像/文件库已插件化，但 App 仍调
  `/api/mcp/simular-box`（Box 自家实现），原生 Box 插件未实装证明。
- `0006`：回执已插件化，但插件 analytics 仍是零值估算桩、
  未读 sessions 聚合；精确月用量降级口径已定，替代实现未齐。
- `0007`：插件活动账是 hook 近似面，App 活动页仍走
  `/v1/activity/runs` 精确账形状，未迁移到插件面。
- `0008`：结构化记忆 list/update/delete 已由插件 CRUD
  替代，但 env reveal 进程环境回落仍被 App 静默取
  API_SERVER_KEY 依赖、MemoryStore 本体镜像语义与
  存量迁移未在原装证明；随 App 去 reveal 依赖后删。
- `0009`：env reveal 收窄（上游原生有 `/api/env/reveal`，
  本补丁是安全收窄，删之即放宽，随 0008 同批处置）。

目标补丁集清零路径：原装 v1.0.2 升级 + 上表逐件
替代证明齐备后逐个删；在此之前保留理由如上，
不为清零冒险。
