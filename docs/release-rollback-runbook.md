# OneDay 回退手册

## 1. 先确定影响范围

- 聊天异常时检查 Dashboard 登录、一次性票据、`/api/ws` 升级和 [Session Authority 握手](spec/01-ws-connection-handshake.md)。
- 单条消息暂时没有回复时，使用原 `admission_id` 核对 `prompt.receipt`，保留发件箱和会话历史。不要清空队列文件或复制发送未确认的消息。
- 插件功能异常时核对 `GET /api/plugins/oneday/context` 的能力和版本。个人签名构建没有 APNs，须在前台验证重连。

## 2. 回装客户端

1. **发版前必须归档**：每次发版保留以下三件套，缺一不可：
   - 已签名 IPA（记录 `CFBundleShortVersionString` 与 `CFBundleVersion`）；
   - 对应 Git tag / commit SHA；
   - 对应 dSYM 符号表（供崩溃堆栈还原）。
2. **本地数据向后兼容红线**：SwiftData 模型（`ChatThread` / `ChatEntry`）只做增量可选字段变更，禁止破坏性删列或改类型，确保回装上一版可直接冷启不闪退。
3. **执行回装步骤**：
   - **TestFlight / 侧载回装**：基于上一版归档 tag 重新出包，将 `CFBundleVersion` 递增 1 后覆盖安装（保留用户本地数据，不需卸载）。
   - **App Store 线上止血**：在 App Store Connect 立即暂停分阶段发布（Pause Phased Release），随后提交基于上一版稳定 tag 递增 build 号的热修包走加急审核。

## 3. 服务端回退（原装 + 插件）
- 升官方镜像 tag 前先备份实例数据卷（DB schema 升上去回不去，
  备份是唯一回滚），并记下当前 tag 与插件版本。
- 回退前保留当前数据。切回已验证的镜像与插件版本，用兼容的备份恢复实例，验证登录、会话握手和插件能力。核对主聊、旁聊与未完成的回执，避免重复提交。
