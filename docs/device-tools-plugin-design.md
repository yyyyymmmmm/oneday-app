# 手机工具的授权与请求

OneDay 插件提供 `location`、`calendar`、`reminders` 和 `appearance` 四种手机工具。手机上的各项授权默认关闭，读取受保护数据还需要对应的 iOS 权限。手机发送消息时附带的已授权上下文与插件主动发起的工具请求是两条独立路径。

## 请求流程

1. 插件工具生成带 `request_id` 和 `expires_at` 的等待记录。默认有效期 300 秒，调用方指定的同步等待时间最多 120 秒。
2. 手机前台连接后，经 `GET /api/plugins/oneday/device/requests` 拉取尚未过期的请求。未授权的项目留在等待状态。
3. 手机用 `POST /api/plugins/oneday/device/requests/{id}/claim` 认领请求，在本机执行，再以同一路径下的 `result` 返回执行结果或错误。
4. 已完成请求再次提交时返回已有结果。过期请求返回 `device_unreachable`。切到后台或断网后，只有仍在有效期内的等待请求可以继续处理。

个人签名构建也能在前台处理请求，无需 APNs。仅看到等待或认领状态时，仍需核对执行结果。

实现见 [DeviceLeaseService](../Sources/OneDayApp/DeviceLeaseService.swift) 与[插件租约](../plugin/oneday/phase3.py)。
