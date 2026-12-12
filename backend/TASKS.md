# OneDay 后端验收清单

记录本次验证使用的 Hermes 镜像、插件版本、App 构建号、签名类型和验证日期。不要记录账号密码、登录 Cookie 或一次性票据。

- [ ] [Compose](compose.yaml) 服务启动成功。各实例数据、账号与代理路径相互隔离。
- [ ] Dashboard 登录及取票成功。`/api/ws` 升级后，`gateway.ready` 声明会话能力，`client.hello` 回执有效。
- [ ] 主聊、旁聊分别可创建或恢复，普通发送重试沿用原 `submission_id`，会话历史只出现一次。
- [ ] `prompt.receipt` 对应原会话和受理标识。断线后补帧、补历史，旧轮次的迟到消息不写入新轮次。
- [ ] 生成中引导与排队分别验证。停止仅作用于目标轮，撤回排队项需确认取消，暂停队列可恢复。
- [ ] 插件 `context` 与已启用功能一致，验证动态、点子、活动、文件、记忆和设备工具。
- [ ] 具备推送权限的签名另验 APNs 登记及真机锁屏送达。个人签名包跳过该项，验证前台恢复。

[客户端验收](../docs/lifecycle-acceptance-checklist.md) · [回退](../docs/release-rollback-runbook.md)
