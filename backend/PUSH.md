# iOS 远程通知

Hermes Dashboard 的 `/api/push/devices/{installation_uuid}` 复用已登录用户的面板会话。PUT 登记或轮换 APNs 令牌，GET 查询本机状态，DELETE 撤销本机登记。服务端把记录保存在该实例数据卷的 SQLite 库中，按用户区分。接口回执只包含登记和发送状态。撤销会清理令牌并保留旧安装 ID 的作废标记，以防延迟的 PUT 恢复登记。

客户端在连接成立、回到前台时读取 iOS 通知授权，收到系统令牌后才发起登记。用户在系统设置关闭通知后，下次连接会取消登记。退出登录会用原会话尝试撤销设备并清理本地登记。离线退出时远端撤销需另行确认。用户可以在「设置 → 通知 → 推送准备」查看当前状态。

付费签名构建需要让对应的 App ID 和 provisioning profile 都具备 Push Notifications 能力。重新生成 Tuist 工程后，归档时设置这两个 Xcode build settings：

- `ONEDAY_APNS_ENTITLEMENTS=App/OneDayPush.entitlements`
- `ONEDAY_APNS_ENVIRONMENT=development`（开发包）或 `production`（TestFlight / App Store）

这两个设置只作用于主 App。可用 `codesign -d --entitlements :- <OneDayApp.app>` 核对最终签名中的 `aps-environment`。默认免费侧载及未签名构建省略推送权益。Apple 负责签名授权，向 Dashboard 登记成功只说明服务器已保存设备记录。

本版回执的 `sender_available` 为 `false`，`delivery_status` 为 `unverified`。Gateway 的共享 API key 及房间授权各有运行作用域，发送前须把业务事件绑定到可向其投递的设备主体，再接入 APNs provider。动态定时任务依产品策略静默运行。真机送达仍需签名构建、有效 provider 凭据、Apple 的响应及设备端观察。[Apple 远程通知服务](https://developer.apple.com/documentation/usernotifications/setting-up-a-remote-notification-server)
