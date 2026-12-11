# iOS 远程通知（sealed 信封口径）

登记与发送端都在 OneDay 插件（`plugin/oneday/`），官方原装 Hermes 不打补丁。
登记路由：`PUT/GET/DELETE /api/plugins/oneday/push/devices/{installation_uuid}`
（插件 SQLite 存储，DELETE 撤销并清令牌）。回执 `sender_available` 按真实
配置返回：relay 与封缄钥匙都配齐才为 `true`，否则 `false` 且
`delivery_status` 给原因码（`relay_not_configured` / `seal_key_missing`），
不再有硬编码桩。

## Sealed 信封与 relay 契约

- 插件发送时把 `{title, body}` 用 AES-256-GCM 封缄（钥匙
  `ONEDAY_PUSH_SEAL_KEY`，base64 的 32 字节；AAD = installation id），
  信封格式 `{v:1, alg:"AES-256-GCM", nonce, ciphertext, tag}`（base64）。
- 插件只把信封交给自营 relay：`POST {ONEDAY_PUSH_RELAY_URL}/v1/push`，
  体 `{installation, envelope}`。relay 只见密文，看不到标题/正文。
- APNs 钥匙集中在 relay；relay 持 installation→device token 映射与封缄
  钥匙的解封端，解封后组 APNs payload 投递。Apple 与 relay 之间只有
  占位/密文口径以 relay 实现为准，插件侧不直连 APNs、不持 APNs 钥匙。
- 插件内工具 `oneday_push_send` 与路由 `POST /api/plugins/oneday/push/send`
  共用同一发送端。

客户端登记时机、付费签名构建的 Push Notifications 能力与
`ONEDAY_APNS_ENTITLEMENTS` / `ONEDAY_APNS_ENVIRONMENT` 设置不变（见 git
历史旧版说明）；向插件登记成功只说明服务器已保存设备记录。

relay 本体已建（`relay/relay.py`，stdlib，封缄登记/投递、APNs 发送经 `ONEDAY_APNS_SENDER_CMD` 外接、未配时 503 明说不假送达，单测绿）。
未验证明说：真机 APNs 送达（锁屏可达、relay 只见密文的线上实证）待真机
验收，本期只有插件侧封缄/解封与登记的单测证据，不冒充已送达。
