<img src="docs/reference/oneday-mark.svg" width="88" alt="Hodie origami swallow">

# Hodie

**English** · [简体中文](README.zh-CN.md) · [Documentation](docs/README.md) · [Contributing](CONTRIBUTING.md)

Hodie is a native iPhone client for your own [Hermes](https://github.com/NousResearch/hermes-agent) server. Start a task in chat, follow its progress, approve actions and collect the results in your library. You can also take over a cloud desktop when a task needs your input.

**iOS 26 or later** · English, Simplified Chinese, Traditional Chinese and French · [Set up the server](docs/deploy.md) · [Build from source](docs/deploy.md#2-build-the-ios-app)

<table>
  <tr>
    <th>Chat</th>
    <th>Feed</th>
    <th>Library</th>
  </tr>
  <tr>
    <td><a href="docs/screenshots/chat.png"><img src="docs/screenshots/chat.png" width="224" alt="Chat home with Tiantian, a recent conversation and suggested prompts"></a></td>
    <td><a href="docs/screenshots/feed.png"><img src="docs/screenshots/feed.png" width="224" alt="Feed with topic subscriptions and recent stories"></a></td>
    <td><a href="docs/screenshots/library.png"><img src="docs/screenshots/library.png" width="224" alt="Library grid with filters for file type and source"></a></td>
  </tr>
</table>

<sub>Captured on iPhone with the app set to Simplified Chinese. Select an image to view it full size.</sub>

<details>
<summary>More screenshots</summary>

<table>
  <tr>
    <th>Ideas</th>
    <th>Goals</th>
    <th>Hub</th>
  </tr>
  <tr>
    <td><a href="docs/screenshots/ideas.png"><img src="docs/screenshots/ideas.png" width="224" alt="Ideas grouped by topic with an option to view the reason for each suggestion"></a></td>
    <td><a href="docs/screenshots/goals.png"><img src="docs/screenshots/goals.png" width="224" alt="Goals screen with an add-to-do action and a list of categories"></a></td>
    <td><a href="docs/screenshots/hub.png"><img src="docs/screenshots/hub.png" width="224" alt="Tiantian’s Hub with connection status and scheduled tasks"></a></td>
  </tr>
</table>

<table>
  <tr>
    <th>Connection checks</th>
    <th>Settings</th>
    <th>About</th>
  </tr>
  <tr>
    <td><a href="docs/screenshots/connecting.png"><img src="docs/screenshots/connecting.png" width="224" alt="Connection progress for address format, reachability, credentials and service information"></a></td>
    <td><a href="docs/screenshots/settings.png"><img src="docs/screenshots/settings.png" width="224" alt="Settings with token usage, app preferences and connection options"></a></td>
    <td><a href="docs/screenshots/about.png"><img src="docs/screenshots/about.png" width="224" alt="About screen with the Hodie version, release notes and project links"></a></td>
  </tr>
</table>

</details>

## Connect your Hermes server

1. Make sure your iPhone can reach [Hermes Dashboard](backend/README.md) and that password sign-in and WebSockets are enabled. The [Compose example](backend/compose.yaml) pins the official image version.
2. Enter a domain such as `hermes.example.com` or an IP address. You can include a port or paste a full URL. Hodie uses HTTPS by default. Enter your credentials and tap **Verify and connect**.
3. On first sign-in, tap **Start chatting**. If a default model is unavailable, choose **Set up a model** or **Set up later**. Deferring skips the greeting. Subsequent sign-ins to the same server take you straight to the workspace.

Chat uses the built-in Dashboard API. For Feed, Ideas and device requests, open **Settings → Deployment Center** and confirm the server and profile. Download the [release manifest](Distribution/Hodie/hodie-kit.json) and package from GitHub or import a trusted local package. See the [backend guide](backend/README.md) for read-only mounts.

[Getting started](docs/getting-started.md) · [Manual installation in Chinese](hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md)

## What you can do

- **Chat** in the main conversation or a side chat. Expand the process row to follow tool calls. During a reply, eligible text can guide the current turn. Long-press Send and choose **Add to queue** to send a separate turn.
- **Open the Hub** to review approvals and activity, or switch the conversation model. The picker shows the server default, your current choice and up to three recent choices for this account.
- **Follow replies** while viewing another page. In **Settings → Notifications → Reply completed notifications**, change **Background only** to **Always**. Tap an in-app alert to return to that conversation.
- **Choose an avatar** in the Hub. Tap the avatar and select **Change avatar** to use [Tiantian](docs/brand/tiantian.md) or a photo of your own. Tiantian’s feathers follow your theme, and Reduce Motion keeps the character still. Your assistant uses its name from the server when available and defaults to Tiantian.
- **Manage device permissions** when you need them. For calendar, reminder and location requests, Chat can offer a shortcut to the relevant controls. Review system permissions and assistant access separately in **Settings → Device permissions**.
- **Use the Library** to browse files. Open a document directly from chat or the library. When a preview is unavailable, as with ZIP archives, choose **Save to Files** or **Share**.
- **Connect a cloud computer** in Settings. Enter a Simular Box API key for the hosted desktop or add an SSH host. From a chat you can take over the hosted desktop and hand it back to Tiantian.
- **Choose an app icon** in **Settings → Appearance → App icon**. Swipe the preview or tap a thumbnail in the three rows. All 15 colors share the same origami swallow. **Message blue** is the default. Tap **Use this icon** to apply the preview. Changing the chat theme keeps the current Home Screen icon.

<p>
  <img src="App/Resources/Assets.xcassets/IconThumb-Default.imageset/thumb-504.png" width="56" alt="Message Blue">
  <img src="App/Resources/Assets.xcassets/IconThumb-PineInk.imageset/thumb-504.png" width="56" alt="Pine Ink">
  <img src="App/Resources/Assets.xcassets/IconThumb-Wheat.imageset/thumb-504.png" width="56" alt="Wheat">
  <img src="App/Resources/Assets.xcassets/IconThumb-Mauve.imageset/thumb-504.png" width="56" alt="Mauve">
  <img src="App/Resources/Assets.xcassets/IconThumb-MidnightIndigo.imageset/thumb-504.png" width="56" alt="Midnight Indigo">
  <img src="App/Resources/Assets.xcassets/IconThumb-Ebony.imageset/thumb-504.png" width="56" alt="Ebony">
</p>

## Server compatibility

Core chat uses the Dashboard directly. Hodie obtains a one-time ticket for `/api/ws`, checks Session Authority in `gateway.ready` and completes `client.hello` before creating or resuming a session. Ordinary sends use `prompt.submit`. Eligible corrections use `session.redirect`. After a disconnect, the app checks `prompt.receipt` to recover delivery status. See the [handshake](docs/spec/01-ws-connection-handshake.md), [chat turn contract](docs/chat-turn-contract.md) and [message rendering](docs/spec/03-segmentation.md).

The [Hodie plugin](plugin/oneday/README.md) reports available features through `/api/plugins/oneday/context`. Check [compatibility](docs/version-compatibility-contract.md) and the [API map](docs/API-SURFACE.md) when upgrading. Personal Team builds support chat without APNs. Remote push delivery requires a push-enabled build and the [push service](backend/PUSH.md).

## Build from source

Use Xcode 26 and [Tuist](https://github.com/tuist/tuist) on macOS. Run these commands at the repository root.

```sh
tuist install
tuist generate --no-open
open OneDay.xcworkspace
```

Select the **OneDayApp** scheme and an iOS 26 iPhone simulator, then run. For a physical device, configure signing for the app and its Live Activity extension. [Project.swift](Project.swift) defines targets, the Swift version and build numbers.

[Project layout and tests](CONTRIBUTING.md) · [Interface design](DESIGN.md) · [Maintenance](docs/MAINTENANCE.md) · [Device acceptance](docs/lifecycle-acceptance-checklist.md) · [Rollback](docs/release-rollback-runbook.md)

## License and policies

- The source code is available under the [MIT License](LICENSE).
- See [Brand assets](BRAND.md) for the terms covering the origami swallow, Tiantian and the former character 一日伴 (Day Companion). The source code license does not grant rights to brand artwork.
- For icons sourced from LobeHub, see the [third-party license](App/Resources/LobeHub-Icons-LICENSE.txt).
- [Privacy policy](docs/PRIVACY-POLICY.md) · [User agreement](docs/USER-AGREEMENT.md)
