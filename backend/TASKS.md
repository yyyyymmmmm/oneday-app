# OneDay 后端验收清单

记录 Hermes 镜像、插件来源和版本、App 构建号、签名类型及验证日期。日志中隐去账号密码、Cookie、票据与设备令牌。

- [ ] 使用[仓库 Compose](README.md)时，`plugin-init` 成功退出，Dashboard 和 Gateway 持续运行。不同实例的账号、数据卷与代理路由互相隔离。
- [ ] Dashboard 登录和取票成功。按[握手说明](../docs/spec/01-ws-connection-handshake.md)核对 `gateway.ready` 中的 `session_authority` 与 `resumed_handshake`，确认 `client.hello` 返回有效的 `capabilities_result`。
- [ ] 主聊和旁聊均可创建、恢复和续发。普通消息未确认时先核对原会话，确认可以重试后沿用 `submission_id`，历史中只出现一次。
- [ ] 使用原 `admission_id` 核对 `prompt.receipt`。断线后补帧、补历史，旧轮次的迟到消息不会写入新轮次。
- [ ] 生成中分别验证[引导和排队](../docs/chat-turn-contract.md)。停止只作用于目标轮。撤回排队项需确认取消，暂停后队列可恢复。
- [ ] 启用插件时核对 `context`、`status` 和实际会话工具。验证已启用的动态、点子、活动、文件、记忆和设备工具。
- [ ] 个人签名构建验证前台恢复。具备推送权限的构建分别验证[设备登记、中继接收和锁屏送达](PUSH.md)。

[客户端验收](../docs/lifecycle-acceptance-checklist.md) · [回退](../docs/release-rollback-runbook.md)
