# Getting started

Hodie is the iOS client. Your agent runs on a **Hermes** server you control. This page gets a first-time user from zero to a working chat.

## What you need

1. A reachable **Hermes** instance ([NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent)) with Dashboard password login, WebSocket support and a configured model.
2. An **iPhone with iOS 26+**, or Xcode 26 + Tuist if you build from source.
3. Your Dashboard **username/password**.

Server-side install and networking details: [deploy.md](deploy.md).

## Install the app

| Path | How |
| :--- | :--- |
| From source | `tuist install && tuist generate` → open the workspace → scheme `OneDayApp` → Run. See [deploy.md § Build the iOS app](deploy.md#2-build-the-ios-app). |
| TestFlight / IPA | Use a signed build from your release channel when available. |

## First launch

On the login screen, choose **先体验一下（无需服务器）** for a local demo, or connect your own agent:

1. Enter your Hermes Dashboard HTTPS address, username and password.
2. Tap **验证并连接**. The app obtains a one-time ticket for chat from your signed-in Dashboard session.
3. Open chat and send a message or select a suggested conversation starter.

For data handling, see the [privacy policy](PRIVACY-POLICY.md). Personal Team builds support chat without APNs remote notifications.

## First chat checklist

- Send a short message. Verify that the response appears once in the same conversation and remains after reopening it.
- During a long reply, send a short text correction to guide the current reply. To send a separate message after it finishes, long-press Send and choose Queue.
- A read-only conversation keeps its history. Switch to a writable conversation to send. If a message is awaiting confirmation, allow reconnection to finish before trying again.
- If the agent asks for a dangerous action, use the in-chat **approval** card.
- Open **资源库 / File library** to confirm the workspace is reachable.
- In **Settings**, check monthly token usage or manage connectors, device permissions and skills. To install the optional Chinese kit, search Settings for **部署包**. See the [deployment guide](deploy.md#3-quick-deploy-kit-optional-chinese-bootstrap).

## Messages and reminders

- Tap the assistant at the top of chat to open the hub. The count shows actionable tool approvals and tasks awaiting review. Approve tools under **审核** and review deliveries in **工作**.
- Open the tray in the hub to revisit **消息记录**. Reading messages does not resolve outstanding approvals or accept tasks.
- Use **设置 → 通知 → 回复完成通知** for reply reminders and **设置 → 外观 → 外观模式** for the system, light and dark appearances.
- **插件** manages individual Hermes extensions. **部署包** applies the selected skills, templates, settings and schedules. Installing the OneDay plugin alone does not require applying the deployment kit.

## Languages

The app UI ships **English, Simplified Chinese, Traditional Chinese, and French**. Repository docs: English README + [README.zh-CN.md](../README.zh-CN.md); this `docs/` tree is mixed EN / ZH by audience (see [docs README](README.md)).

## Next reading

- [Deploy](deploy.md) — Hermes, CI build, kit installation, rollback
- [API surface](API-SURFACE.md) — what the client calls
- [Contributing](../CONTRIBUTING.md) — local build for contributors
