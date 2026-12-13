# iOS 远程通知

**个人签名构建不启用 APNs 远程通知。** 聊天和前台恢复使用 Dashboard 会话，无需推送证书或中继。

## 哪些事件会到达有天

- **定时任务**按任务自己的投递目标执行。Dashboard 创建时未指定目标通常使用 \`local\`，只在服务器保存结果。当前有天插件没有注册 Hermes 消息平台。有天也未接入官方 \`inbox.list\` 和 \`inbox.read\`，把目标设为 \`inbox\` 只会进入 Hermes 收件箱。
- **站内通知**由有天同步插件记录。调用 \`oneday_push_send\` 时，\`recorded: true\` 只表示已经写入记录。未配置中继或未登记设备时，可能同时返回 \`sent: false\`。同步到的普通推送记录和文件记录默认只在站内展示。
- **聊天回复完成**由客户端按通知偏好处理。默认仅在后台提醒，要求系统已授权且 App 仍在运行并收到完成事件。App 挂起或退出后，不能依靠聊天连接唤醒设备。
- **远程提醒**需要下面的签名、设备登记及中继配置，还需要发送方明确发起推送。单独配置 APNs 不会自动转发所有任务结果。

## 配置支持推送的构建

- 签名需要支持 Push Notifications。在[工程设置](../Project.swift)中通过 `ONEDAY_APNS_ENTITLEMENTS` 指定授权文件，使 `ONEDAY_APNS_ENVIRONMENT` 与签名中的 `aps-environment` 一致。[客户端](../Sources/OneDayApp/PushRegistrationStore.swift)优先读取描述文件，缺少描述文件时读取 `OneDayAPNSEnvironment`。
- 为使用[插件](../plugin/oneday/core.py)的服务设置可访问的 `ONEDAY_PUSH_RELAY_URL`。插件和[中继](../relay/README.md)共用 `ONEDAY_PUSH_SEAL_KEY`，值为 32 字节密钥的 Base64 编码。设备登记和消息载荷使用 AES-256-GCM 封装，附加认证数据为安装标识。
- [Compose 示例](compose.yaml)未注入上述中继配置。中继默认仅监听自身的回环地址。容器部署时，确认容器内的服务能访问设定的地址。仓库已提供 [APNs 发送程序](../relay/apns_sender.py)，需要配置苹果 Team ID、Key ID、私钥和 Python 依赖，具体步骤见[中继说明](../relay/README.md)。

## 分段验收

1. App 登录后通过 `PUT /api/plugins/oneday/push/devices/{installation_uuid}` 登记设备。`registered: true` 表示插件保存了设备记录。
2. 查看 `relay_registered` 和 `delivery_status`。中继 `/v1/register` 成功时状态为 `sealed_relay`。若出现 `relay_not_configured`、`seal_key_missing`、`seal_key_invalid` 或 `relay_registration_failed`，按提示核对地址、密钥和连通性。
3. 有多个有效安装时指定目标。插件发送前会再次登记设备，随后调用 `/v1/push`。中继返回 `delivered` 仅表示发送程序成功退出。另行验证真机锁屏送达及点击跳转。
4. 通过同一路径的 `DELETE` 注销，确认插件将该安装标为撤销并清空令牌。当前中继没有同步删除接口，中继数据库中的设备记录需独立管理。
