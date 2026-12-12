# iOS 远程通知

**个人签名构建不启用 APNs 远程通知。** 聊天、前台重连和历史核对使用 Dashboard 会话。仅验证聊天时无需准备推送证书或部署中继。

## 带推送权限的构建

签名需要支持 Push Notifications。`ONEDAY_APNS_ENTITLEMENTS` 指定授权文件，`ONEDAY_APNS_ENVIRONMENT` 与签名中的 `aps-environment` 保持一致。客户端优先读取描述文件，发行包无描述文件时读取 `OneDayAPNSEnvironment`。

1. App 通过 Dashboard 登录，使用 `PUT /api/plugins/oneday/push/devices/{installation_uuid}` 登记设备。注销使用同一路径的 `DELETE`。登记记录只说明服务器已保存设备信息。
2. 插件检查 `ONEDAY_PUSH_RELAY_URL` 和 `ONEDAY_PUSH_SEAL_KEY`。缺少配置时返回 `relay_not_configured` 或 `seal_key_missing`。
3. 插件使用 AES-256-GCM 封装发往中继的数据。密钥配置值为 32 字节密钥的 Base64 编码，附加认证数据为安装标识。中继通过 `/v1/register` 接收登记，通过 `/v1/push` 接收推送，并在中继进程内解密。
4. [中继](../relay/README.md)把载荷交给 `ONEDAY_APNS_SENDER_CMD`。未配置发送程序时返回 503。发送程序返回成功和手机锁屏收到通知需要分别验证。

实现见 [PushRegistrationStore](../Sources/OneDayApp/PushRegistrationStore.swift)、[插件](../plugin/oneday/core.py) 与[中继](../relay/relay.py)。
