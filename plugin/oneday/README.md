# 有天 · Hodie 的 Hermes 插件 v4.3.2

部署包和插件使用同一版本号。请在有天的「设置 → 部署中心」核对服务器和当前档案。推荐方案包含插件、常用技能、提示词与模板，定时任务默认不新增。插件 ID `oneday`、路由前缀 `/api/plugins/oneday/`、工具名和已有数据位置保持不变。

官方部署包包含插件文件及其对应的源码记录。首次在线安装时，Hermes 按发布清单指定的提交获取插件并执行原生安装检查。服务器需要能访问发布源。完成后，部署中心分别检查安装清单、插件服务和工具注册状态。工具待验证时，先在新会话核实需要的工具。

离线安装或手动更新时，请解压完整部署包，在包根目录先执行 `bash install-to-hermes.sh --plugin-only --dry-run` 核对目标，再执行 `bash install-to-hermes.sh --plugin-only`。安装器按 `HERMES_HOME` 备份旧文件、保留额外数据，调用 `hermes plugins enable oneday`。若已有服务仍显示旧版本，请重启相应服务再检查。

## 核验范围

- 通过 Hermes Dashboard 的登录鉴权访问。只读的 `GET /status` 返回版本、设备协议版本、已声明工具和本进程可核实的注册结果。独立的插件宿主可能无法查看网关工具表，`tool_registry_verified=false` 表示无法确认全部工具。当前对话的实际可用性还取决于档案、平台及用户工具设置。
- `GET /context` 给出功能清单、不可用原因与兼容信息。单项资源的 404 也可能表示记录已不存在。工具默认作用于 `cli`、`desktop`、`api_server` 和 `cron`，不会向其他平台自动写入提示词。
- 原生存储优先使用 `plugin_db("oneday")`。没有该接口时，使用当前档案的 `plugin-data/oneday/data.db`。指定 `ONEDAY_PLUGIN_DATA_DIR`、`ONEDAY_FILES_ROOT` 或 `ONEDAY_SESSIONS_DB` 时，每个档案应使用独立目录或文件。活动和用量来自只读统计，属于估算。

## 天天可用的能力

| 场景 | 工具及限制 |
| --- | --- |
| 电脑 | `oneday_computers` 读取当前档案的电脑别名、类型、配置、能力和选择。选中或已配置不代表在线，也不会切换 SSH 或浏览器。操作前核对实际连接的目标。 |
| 记忆 | `oneday_memory_list`、`oneday_memory_save`、`oneday_memory_delete` 仅管理有天插件条目。删除须指定条目 ID 并确认。原生记忆、工作区笔记各自保留。 |
| 点子 | `oneday_idea_save` 记录用户明确要求保留的长期点子，`oneday_idea_propose` 生成保留 14 天的建议，`oneday_ideas_list` 查询。使用 `oneday_idea_manage` 按 id 读取、编辑、归档、恢复、完成或删除。修改和永久删除前要与用户确认。 |
| 动态文章 | `oneday_feed_manage` 查看和管理当前档案已发布的动态。`oneday_feed_publish` 发布新文章。讨论和执行操作返回 `prompt.submit` 所需数据，另由客户端提交和核实受理结果。 |
| 动态订阅 | `oneday_feed_brief` 读取选题偏好，`oneday_feed_brief_update` 在用户确认后替换订阅。保留用户原文，异步整理订阅。保存不会发布文章或创建任务。 |
| 文件与卡片 | `oneday_files_list` 查询资料库，`oneday_deliver_file` 登记工作区或资料库中的普通交付文件。建议先放到 `workspace/deliverables/`。用返回的 sha256 和文件名调用 `oneday_post_card`，在回复中原样放置返回的 `oneday-card` 围栏。 |
| 会话标题 | 首个实质轮后跳过问候，用自定提示词生成不超过 12 字的中文概括写回会话标题；手动改名不覆盖，存量问候/未命名标题在插件加载时批量回填。原生即时占位标题保留，其模型升级关闭防双写。 |
| 推送 | `oneday_push_send` 只向一个明确的推送安装发送。登记、中继受理和手机收到是不同状态。个人签名构建不支持 APNs。 |
| 手机 | `oneday_device_list` 核对设备和授权，`oneday_device_location`、`oneday_device_calendar`、`oneday_device_reminders`、`oneday_device_appearance` 发起授权范围内的请求，`oneday_device_status` 按请求 ID 核对结果。 |

## 订阅与选题

手机和订阅工具共用一份订阅。读取时原文在 `raw_text`，生效稿在 `text`。`polish_state` 区分空闲、整理中、成功和失败，依次为 `idle`、`pending`、`done`、`error`。只有成功时 `polished` 才为真。整理通过 Hermes 当前档案的辅助模型执行，不在聊天中追加消息。整理中或失败时继续使用原文。重试可重新提交原文，清空将停止使用之前的稿件。已有定时任务不自动改写。

## 管理已发布的动态

当用户问「有哪些动态」或「查看最新一篇」时，调用 `oneday_feed_manage`，设置 `action=list`，读取按发布时间从新到旧排列的 `units`。参数 `limit` 默认 20，允许 1 至 200。下列操作都要使用列表中一篇文章的整数 `id`。

- `get` 读取正文和来源，保留已读状态。`seen` 标为已读。
- `love` 用布尔值 `loved` 表达目标状态。传 `true` 喜欢，传 `false` 取消喜欢。
- `update` 仅更改提供的字段，支持 `title`、`summary`、`body_md`、`sources` 和 `images`。至少提供一项，只有配图可用空数组清除。来源传对象数组，每项包含 HTTP 或 HTTPS 的 `url`。若正文没有引用这个网址，还需提供 `title`。
- `delete` 软删除一篇文章。不存在或已删除的 ID 返回 `feed_item_not_found`。

发布或编辑时可附最多 3 张有使用许可的来源配图。`images` 每项的 `url` 是公开 HTTPS 图片直链，`source_url` 必须与 `sources` 中一项完全一致。省略保留原图，改来源时需同步核对引用关系。插件校验格式和对应关系，不代替查阅来源、核实版权或检查链接是否仍有效。

编辑和删除前先用 `get` 核实文章，向用户说明将修改的内容或要删除的文章。仅在用户明确同意后传 `confirm=true`。这两项操作不新增文章，也不改变订阅偏好。

## 设备协议与数据边界

手机轮询 `GET /device/requests?status=waiting&installation=…&grants=…`，按安装标识登记授权。多个安装须明确目标。写操作需要独立的写授权、用户确认及稳定的 `idempotency_key`。日期带时区，日历查询最多 14 天。默认等候期为 5 分钟。轮询时收回授权会取消未认领的相关请求。

通过 `POST /device/requests/{request_id}/claim` 提交 `installation` 和随机 `claim_id`，只有首次成功认领才可执行。通过对应的 `/result` 提交同一组标识和 `result`。首份回执生效，仅 `status=done` 且 `result.ok=true` 可判定成功。超时的写请求须先核对实际状态，避免重复执行。手机授权标识和推送标识独立。

云电脑目录按当前档案查找 `workspace/oneday/computers.json` 与 `computer-selection.json`，仅目录缺失时回读同档案旧清单。SSH 身份与连接参数只经鉴权 Dashboard 的 `/computers/ssh-key`、`/computers/ssh-target` 处理，须匹配 `profile_home`。密钥存于受保护的 `vault/.ssh/` 下。模型工具无法读取密钥或身份记录。

## 本地检查

在源码根目录执行 `python3 -B -m unittest discover -s plugin/oneday/tests -v`。SSH 测试需要 POSIX 环境和 cryptography。安装器测试使用临时目录和模拟的 CLI，不改动真实 Hermes 档案。
