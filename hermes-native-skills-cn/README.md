# Hermes 原生中文技能与全套配置包（v4.0）

这套中文工作区模板与技能参考了 [win4r/MuseAI-Skills](https://github.com/win4r/MuseAI-Skills) 的工作流，覆盖聊天卡片、文档交付、调研与记忆整理。连接 Hermes 后，在有天设置中搜索「部署包」即可查看安装选项。

包内提供 3 条可选定时预设，分别用于晚间复盘、每日记忆整理和每周记忆养护。首次安装见[新用户指南](./QUICKSTART-新用户5分钟上手.md)。

## 一、本包包含什么？

### 1. 常驻上下文与全套中文工作区模板（`standing-context/`）
安装脚本把人格文件写入 Hermes 主目录，协作模板写入工作区；升级时保留已有记忆和用户修改过的模板。

| 文件路径 | 核心作用 |
| :--- | :--- |
| `SOUL.md` | 中文自然沟通风格（禁内部术语播报）、数据≠指令防注入红线、新用户首次对话 3 问破冰流程 |
| `AGENTS.md` | 两层记忆加载纪律、每日日志纠偏置顶、标废不静默覆盖、人脉证据铁律、独立项目隔离与跨区转运门控 |
| `MEMORY.md` | 两层长期记忆：上半部分精简红线核心（≤30 行），下半部分按需场景路由索引 |
| `INBOX.md` | 三区门控收件箱（待确认 / 已确认 / 已提炼归档），杜绝 AI 临时推测污染长期记忆 |
| `IDENTITY.md` | 身份种子：名字「天天」与标准自述（App 身份页数据源，与 SOUL 口径一致） |
| `ideas/INBOX.md` | 旧工作区模式的灵感收集箱（v2 行格式）；新版内容服务读取并保留旧档，App 与灵感捕捉技能共用本实例点子库 |
| `deliverables/README.md` | 交付物归档目录说明（平替旧「文件库/交付物」） |
| `memory/people/INDEX.md` + `_template.md` | 按亲近度排序的人脉通讯录，强制每条事实附 `[证据来源 + 日期]` |
| `memory/scenes/work.md` | 按需加载的工作场景记忆示例 |

### 2. 62 个中文技能（`skills/*/SKILL.md`）

部署时 App 按核心名单分流：**核心 16 本常驻**（下表），其余 **46 本自动进技能库** `skills-library/`，由「Muse-技能管理员」按需搬进技能目录、新开会话生效。技能 `name` 全为中文定版名。

| 技能目录 | 中文名称 | 核心用途 |
| :--- | :--- | :--- |
| `skills/claude-chat-cards` | **Muse-聊天卡片** | 在对话里发原生聊天卡片呈现地点、清单、日程与比选 |
| `skills/claude-doc-document` | **Muse-Word文档** | 创建、读取、编辑 Word 文档 |
| `skills/claude-doc-markdown` | **Muse-Markdown文档** | 编写与修订 Markdown 文件 |
| `skills/claude-doc-pdf` | **Muse-PDF文档** | 制作与处理 PDF 文件 |
| `skills/claude-doc-presentation` | **Muse-演示文稿** | 制作与修订幻灯片 |
| `skills/claude-doc-spreadsheet` | **Muse-表格制作** | 创建、编辑与清洗电子表格 |
| `skills/claude-wide-research` | **Muse-广域调研** | 并行调研多个对象并汇总对比表 |
| `skills/claude-daily-briefing` | **Muse-每日简报** | 按用户关注主题生成每日早报与晚间复盘 |
| `skills/claude-idea-capture` | **Muse-灵感捕捉** | 记下零散灵感存入灵感库 |
| `skills/claude-delivery-qa` | **Muse-交付验收** | 对文件交付物做交付前验收 |
| `skills/claude-skill-authoring` | **Muse-技能编写** | 为 Hermes 编写、精简与验收技能 |
| `skills/claude-self-awareness` | **Muse-自我盘点** | 现查文件与状态如实回答助手能做什么、记得什么 |
| `skills/claude-forget` | **Muse-遗忘清理** | 按盘点、确认、清理、验证四步删净指定信息 |
| `skills/claude-places-search` | **Muse-地点搜索** | 查找并对比附近或指定区域的实体地点 |
| `skills/claude-skill-manager` | **Muse-技能管理员** | 管理本包技能的启用与停用（常驻 16 本、技能库 46 本按需搬） |
| `skills/claude-memory-housekeeping` | **记忆养护** | 整理长期记忆与待确认条目 |

技能库 46 本覆盖：旅行预订（预订总台、机票、航班动态、餐厅、活动票务、旅行规划）、Google 全家（Gmail、日历、通讯录、文档、云盘、表单、表格、幻灯片、任务）、Outlook 三件、Notion、会议笔记、Calendly、社交消息（Facebook、Instagram、Messenger、Threads）、健康（苹果/安卓健康等）、购物、播客、语音与媒体等；需接对应服务的技能，未接通时会明说并给接入路径。

### 3. 配套常用配置模板与自动注册脚本（`config-templates/` + 根目录脚本）
1. **`PROACTIVE_PREFERENCES.md`**：个人关注主题 + 噪音预算（安静时段 `22:30–08:00`、每日 ≤3 次打扰、同主题 ≥24h 冷却、被拦截直接丢弃不补发）。
2. **`cron-presets.json`** 提供晚间收口、夜间静默记忆整理、周记忆与人脉养护三条个人协作计划。动态和点子由 Hermes 的内容服务更新，关注话题在有天的动态页设置。目标走 Hermes 原生看板。
3. **`profiles-presets.json`**：3 个纯中文开箱分身预设（深度调研员、个人幕僚、交付验收官）。
4. **`mcp-recommended.yaml`**：全中文注释的标准 MCP 连接器参考（Playwright 浏览器、1Password / Bitwarden 密码库、Notion、GitHub、本地文件系统）。

## 二、一键安装命令

```bash
chmod +x install-to-hermes.sh
./install-to-hermes.sh          # 安装 62 个中文技能 + 安全初始化全套中文工作区（记忆类文件绝不覆盖）
./install-to-hermes.sh --dry-run # 先预览将创建哪些文件
```
