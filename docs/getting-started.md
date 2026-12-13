# Getting started with Hodie

Hodie runs on iOS 26 or later. You can explore the interface with sample data before connecting a Hermes server.

## Install and open

Use a signed build from your release channel, or [build from source](deploy.md#2-build-the-ios-app) with Xcode and Tuist. On the connection screen, tap **Try it first (no server needed)** for the demo. The demo cannot verify a real server, API key or remote desktop.

## Connect to Hermes

<img src="screenshots/connect-en.png" alt="Hodie sign-in form with server address, account and password fields" width="240">

1. Check that your Hermes Dashboard accepts password sign-in. If you run it behind a reverse proxy, check the [Dashboard and WebSocket setup](deploy.md#1-deploy-hermes).
2. Enter a Dashboard domain or IP (optionally with a port), username and password. You can paste a full URL. HTTPS is the default. Only include `http://` for an HTTP-only server on a trusted network. **Connection guide** on the sign-in screen has setup instructions and a feedback option.
3. Tap **Verify and connect**. Hodie uses the Dashboard session to request a one-time chat ticket.
4. On first connection, the welcome screen waits for your choice. If you see **Set up a model**, choose a provider and model, then return to the welcome screen. **Set up later** opens the workspace without requesting a greeting. You’ll need a working model to chat.
5. Tap **Start chatting** to open **First meeting**. Hodie asks the assistant to greet you and ask what to call you. This request contains no calendar, reminder or location details. The assistant may take a moment to reply.
6. When the reply arrives, try **Plan my day**, **What can you do?** or **Let’s chat**. Tap a suggestion to put it in the composer, edit it and tap Send. You can also type your own message.

Hodie uses your assistant’s server name when available. The fallback name is **Tiantian**. Signing in again to a server you’ve already used normally takes you straight to your workspace.

Basic chat uses the native Dashboard. For tools that depend on the optional plugin, see [feature requirements](spec/04-plugin-capabilities.md). Open **Settings → Deployment Center** to check the plugin or [install a kit](deploy.md#3-deployment-center). Installing the plugin and applying skills, templates or schedules are separate actions.

## Choose what to share

You can sign in without granting access to your calendar, reminders, location or notifications. When you ask about a schedule, task or place, a **Manage access** shortcut may appear above the composer. You can dismiss it and continue typing. Opening the shortcut lets you review iOS access and decide whether the assistant can read that data.

To change these choices later, open **Settings → Device permissions**. Calendar and reminder edits need a separate grant in the relevant detail screen. For alerts, open **Settings → Notifications**. Tap **Allow Notifications** if asked, or **Open in Settings** if you previously denied access.

## Common tasks

| Task | What to do |
| --- | --- |
| Guide a reply in progress | Send a short correction while the reply is streaming. For a separate message, long-press Send and choose the queue action. If the connection is recovering, wait for confirmation before sending again. |
| Review work | Open the hub at the top of Chat. Review tool requests under **Review** and deliveries under **Work**. The bell opens **Message records**. Reading a message leaves the underlying request pending. |
| Save a file | Open an attachment or a file in **Library**. For a file such as a ZIP, use the save or share action on the file page. |
| Add a remote computer | Open **Settings → Cloud computer** and tap **+**. The hosted desktop takes a Simular Box API key. SSH and private hosts need a name, address, username, port and key. Saving SSH settings does not test a login. |
| Choose an avatar | Open the Hub, tap your assistant’s avatar, then **Change avatar**. Select [Tiantian](brand/tiantian.md) to preview activity animations or **Choose from Photos** to use your own picture. |
| Change the Home Screen icon | Go to **Settings → Appearance → App icon**. Swipe or tap any of the 15 thumbnails. Tap **Use this icon** to apply it. Chat theme changes leave your chosen icon in place. |
| Choose when to receive reply alerts | Open **Settings → Notifications → Reply completed notifications**. The default is background only. Remote push depends on signing and [server configuration](../backend/PUSH.md). |
| Change the app language | Open **Settings → Language**. The app supports English, Simplified Chinese, Traditional Chinese and French, plus following the system. |

## If the connection drops

Check the connection status at the top of Chat. When the phone is offline, restore network access. If the Dashboard session expired, open **Settings → Server** to sign in again. For the exact handshake and reconnect behavior, see [connection setup](spec/01-ws-connection-handshake.md).

[Documentation index](README.md) · [Privacy policy](PRIVACY-POLICY.md) · [中文说明](../README.zh-CN.md)
