# OneDay 应用内反馈接收服务

[Worker](worker.js) 接收 iOS 端反馈并转发到已配置的渠道。要在 App 查询工单状态、避免重复转发和接收团队回复，还需要配置 D1。

## 部署

1. 进入 `Scripts/feedback-worker`，使用 `npx wrangler login` 登录部署账号。核对 [wrangler.toml](wrangler.toml) 的服务名称与目标环境。
2. 如需工单和回复功能，为 Worker 绑定名为 `FEEDBACK_DB` 的 D1 数据库，在目标数据库上执行 [replies.sql](replies.sql)。仓库配置未预设该绑定。两张表分别保存工单元数据和团队回复，反馈原文依赖转发渠道接收。
3. 使用 `npx wrangler secret put 变量名` 配置所需渠道。团队回复另设服务端变量 `FEEDBACK_REPLY_ADMIN`，仅供管理端使用。
4. 运行 `npx wrangler deploy`。将 [Project.swift](../../Project.swift) 中的 `OneDayFeedbackEndpointURL` 设为 Worker 的 HTTPS 根地址，例如 `https://feedback.example.com`。客户端会追加状态和回复路径，根地址末尾无需添加 `/feedback`。`OneDayFeedbackEmail` 用于邮件联系。
5. 用测试数据提交一次，确认目标渠道实际收到内容。Worker 会等待各路转发完成，即使没有配置渠道或转发失败，也可能返回工单号。

| 渠道 | 配置 | 转发内容 |
| --- | --- | --- |
| 飞书 | `FEISHU_WEBHOOK_URL` | 文本和截图数量 |
| 钉钉 | `DINGTALK_WEBHOOK_URL` | 文本和截图数量 |
| GitHub Issues | `GITHUB_TOKEN`、`GITHUB_REPO` | 包含联系方式和诊断信息，启用前确认仓库可见范围 |
| Resend 邮件 | `RESEND_API_KEY`、`NOTIFY_EMAIL`，可选 `RESEND_FROM` | 邮件正文及最多三张截图 |

## 请求与验收

- `POST /` 或 `POST /feedback` 接收 JSON。`message` 去除首尾空白后至少两个字符。`Content-Length` 超过 2,500,000 字节时返回 413。
- 启用 D1 后，提交请求同时携带 `X-OneDay-Reply-Key` 和 `client_submission_id` 时，相同所有者重试同一标识会取回原工单号。用 `GET /feedback/status?client_id=…` 或 `GET /feedback/status?id=…` 查状态。
- 管理端通过 `POST /feedback/team-reply` 提交 `ticket`、唯一回复 `id` 和 `message`，用 `Authorization: Bearer <FEEDBACK_REPLY_ADMIN>` 鉴权。相同 ID 和内容可以重试，复用 ID 写入其他工单或不同内容返回 409。
- App 带原 `X-OneDay-Reply-Key` 请求 `GET /feedback/replies`，仅取回该密钥对应的回复。核对另一账号无法看到测试回复。

**可选请求头的限制**　Worker 开启 `FEEDBACK_APP_TOKEN` 时，[提交与读取回复](../../Sources/OneDayApp/FeedbackService.swift)使用 [OneDayFeedbackClientHeader](../../Sources/OneDayApp/FeedbackTypes.swift) 配置 `X-OneDay-Feedback-Token`。当前[状态查询](../../Sources/OneDayApp/FeedbackStatusService.swift)没有发送这个请求头，启用后会收到 401。客户端内的共享值不能承担管理端鉴权。

在支持 `node:sqlite` 的 Node.js 环境中，从仓库根目录执行 `node --test Scripts/feedback-worker/replies.test.mjs` 验证本地工单和回复逻辑。
