# 手机工具的授权与请求

手机工具由有天插件发起，当前账号的 App 在前台轮询并执行。聊天发送时附带的已授权上下文另走[上下文注入](../Sources/OneDayApp/ClientDeviceContextInjector.swift)。两种路径各自核对权限。手机工具不依赖 APNs 设备登记。

## 权限与动作

授权按服务器和账号隔离，初始关闭。位置、日历和提醒事项还需要有效的 iOS 权限。写入需要同时开启对应的读取和写入开关。关闭读取会清除相应写入授权。

| 工具 | 读取动作 | 写入动作与额外授权 |
|---|---|---|
| `oneday_device_location` | `current`、`search_places`、`geocode` | 无 |
| `oneday_device_calendar` | `list` | `create`、`update` 需要 `calendar_write` |
| `oneday_device_reminders` | `list` | `create`、`complete` 需要 `reminders_write` |
| `oneday_device_appearance` | `get` | `set` 需要 `appearance_write`，仅支持 `system`、`light` 和 `dark` |

写入前须获得用户明确确认。工具参数包含 `confirm=true` 与非空的 `idempotency_key`，后者最多 128 个字符。同一设备上重复提交相同键和相同操作会复用已有请求。复用键却改变工具或参数会返回 `idempotency_key_conflict`。确认参数不能代替设备授权。

## 一次请求的生命周期

1. 前台 App 连接后调用 `GET /api/plugins/oneday/device/requests`，携带 `installation`、`grants` 和 `status=waiting`，更新本机的授权快照。用 `oneday_device_list` 检查设备及最近上报的权限。有多台设备时，先确认目标并明确指定 `installation`。
2. 插件校验目标和权限，生成带 `request_id`、`expires_at` 的等待记录。请求默认有效 **300 秒**。工具的同步等待参数 `wait_seconds` 允许 0 至 30 秒，默认 0。同步等待结束后可用 `oneday_device_status` 查同一个请求。
3. App 仅处理目标为本机且仍在有效期内的请求。向 `POST /api/plugins/oneday/device/requests/{id}/claim` 提交设备标识和一次认领标识 `claim_id`。认领成功后核对工具、参数、账号、前台状态和授权，再执行具体动作。
4. 同一认领方将结果发到 `POST /api/plugins/oneday/device/requests/{id}/result`。App 最多尝试投递三次回执，期间不重复执行动作。只有 `status=done` 且 `result.ok=true` 证明成功。

## 撤权、超时和重试

- 创建时缺少授权会被拒绝。手机下次上报撤权后，尚未认领的相关请求以 `grant_required` 结束。执行或回传前发现授权已失效，也会阻止返回受保护数据。
- 切到后台、切换账号或请求到期会中止本次处理。等待或已认领的请求过期后，状态查询返回 `expired` 和 `device_unreachable`。写入可能已在本机完成，先核对结果，避免另建请求重复操作。
- 本机调用日志仅保存工具、时间、结果状态和错误码。插件在当前档案数据库中保存请求参数与回执，轮询时清理过期超过一天的请求。

实现见[授权存储](../Sources/OneDayApp/DeviceStore.swift)、[手机执行器](../Sources/OneDayApp/DeviceLeaseService.swift)、[工具注册](../plugin/oneday/__init__.py)和[插件请求处理](../plugin/oneday/phase3.py)。
