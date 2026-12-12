# 02 · 增量同步与恢复

[握手](01-ws-connection-handshake.md)带上各会话的已处理序号和回放纪元。直播与补帧经过同一事件解析路径。应用事件后才推进序号，避免重连漏掉已经接收、尚未处理的数据。

| 服务器返回 | 客户端处理 |
|---|---|
| 连续事件 | 按会话与序号去重，忽略重复和过期帧 |
| 序号缺口或 `session.replay_gap` | 从已确认的 `last_sequence` 调用 `session.events.since` 补帧 |
| `truncated`、`snapshot_required` 或回放纪元变化 | 重新读取会话历史，用新快照修复缺口。落盘前保留未完成的修复记录 |
| 会话 `not_found` | 移除回放游标，保留本地聊天内容 |
| 暂时性权限或配置错误 | 保留游标，待后续重连核验 |

## 对话切换与断线

- `sessions.changed` 触发名单或内容更新。刷新名单时，暂时缺席的会话保留本地数据。
- `session.resume` 使用持久会话 ID，返回运行时 ID、执行代次及当前排队状态。新连接需重新建立会话关联。
- 内容、思考和工具事件须属于当前会话与 `admission_id`。不带该标识的 `session.info` 只能描述会话状态。切换账号或会话后，旧请求的迟到结果不能写进新对话。
- 已有受理标识的发送用 `prompt.receipt` 对账。回执和会话历史共同补足最终答复。断网、切后台或杀进程后保留待发消息与附件。
- 恢复时还要核对未结束的审批和澄清请求。已处理的问题不应因重放再次弹出。

实现见 [GatewaySyncCore](../../Sources/OneDayCore/GatewaySyncCore.swift)、[GatewaySyncClient](../../Sources/OneDayApp/GatewaySyncClient.swift) 与 [SessionHistoryBackfiller](../../Sources/OneDayApp/SessionHistoryBackfiller.swift)。[发送与停止](../chat-turn-contract.md)另述。
