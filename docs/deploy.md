# Deploy

End-to-end path: **Hermes server → Hodie iOS client → optional Chinese Quick Deploy kit**.

Hodie does not host your agent. You (or your ops) deploy Hermes; the app talks to that host only.

## 1. Deploy Hermes

Official upstream: [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent). Follow their install / Docker guide for your environment.

### Dashboard and WebSocket access

Use the HTTPS address of your Hermes Dashboard. Route `/auth/` and `/api/` to the same Dashboard instance. Forward cookies, the WebSocket upgrade and the `Sec-WebSocket-Protocol` header on `/api/ws`. Keep ticket values and credentials out of logs. The [sample Compose setup](../backend/compose.yaml) binds the Dashboard and gateway services to loopback on the host.

| Step | How to verify |
|---|---|
| Dashboard | Sign in with the same account in a browser. |
| Ticket | The app calls `POST /api/auth/ws-ticket` in the authenticated session. |
| WebSocket | The server sends `gateway.ready` with `session_authority` and `resumed_handshake` enabled. |
| Ready | The client receives `capabilities_result` in the response to `client.hello`. |
| Conversation | Send a short message and reopen the same chat to verify the reply. |

The Dashboard handles chat, history and authentication. Optional standalone integrations such as toolsets may use separate services. Keep their credentials separate from Dashboard login. See the [interface map](API-SURFACE.md).

### Compatibility

App / Hermes / plugin gates and capability flags: [version-compatibility-contract.md](version-compatibility-contract.md). Prefer capability negotiation over hard version pins.

### Install the Hodie plugin

Connect the app to stock Hermes first. Open **设置 → 部署中心**. The optional Hodie plugin adds the feed, ideas, file delivery, app memory and device operations. Basic chat works independently. Keep the plugin ID `oneday` and the server API prefix `/api/plugins/oneday` unchanged.

## 2. Build the iOS app

### Requirements

- macOS with **Xcode 26**
- [Tuist](https://tuist.dev)
- iOS **26+** simulator or device

### Generate and run

```sh
cd oneday
tuist install
tuist generate
# open OneDay.xcworkspace (or the generated xcodeproj)
# scheme: OneDayApp
```

The workspace includes `OneDayCoreTests`, `OneDayAppTests` and `OneDayUITests`.

### Personal Team builds

Select your Personal Team for development signing in Xcode. Leave `ONEDAY_APNS_ENTITLEMENTS` and `ONEDAY_APNS_ENVIRONMENT` unset. Chat and foreground recovery use the Dashboard connection. This build does not provide APNs remote delivery. See [push setup](../backend/PUSH.md) for builds with the push entitlement.

### Release builds

For an unsigned IPA, run the [iOS build workflow](../.github/workflows/ios-native.yml) manually and download the `oneday-unsigned-ipa` artifact. Installing an unsigned build on a device requires signing.

For a signed distribution archive:

1. Archive with your distribution signing team.
2. Keep the **IPA + git tag/commit + dSYM** triad for every store / TestFlight build.
3. Rollback procedure: [release-rollback-runbook.md](release-rollback-runbook.md).

CI reference in-repo: `.github/workflows/` and `codemagic.yaml` (native build check).

### First connect after install

1. Enter the Dashboard URL and credentials.
2. Tap **验证并连接**. To explore the demo, choose **先体验一下（无需服务器）**.

Details: [getting-started.md](getting-started.md).

## 3. Deployment Center

Use the [Hodie kit](../Distribution/Hodie/) or import the ZIP from a trusted source. The app retrieves the [release manifest](https://raw.githubusercontent.com/yyyyymmmmm/oneday-app/main/Distribution/Hodie/hodie-kit.json) and the named ZIP in the same directory over HTTPS. It checks the byte count, SHA-256, versions and inventory before use. A checksum verifies integrity. Trust in the source depends on repository access controls and HTTPS.

1. Check the current Hermes profile, plugin version and installed items. Choose the plugin, skills and templates individually. The public domain is optional. All schedules start unchecked.
2. Review changes to existing settings and templates. The app preserves existing workspace memory and inbox files. It does not initialize the Hermes native memory store.
3. For plugin installation or restricted skills directories, copy the command shown in the app into the system shell on the server. Check the selected home and package first. Restart Hermes after installing the plugin, then check the status again. A file upload alone leaves the step pending.
4. For a manual installation, extract the verified ZIP into an empty directory, set `HERMES_HOME` to the running profile and use `bash install-to-hermes.sh --plugin-only`, `--skills-only` or `--skills-only --with-plugin`. Review the [installer guide](../hermes-native-skills-cn/README.md) before choosing the full setup.

Build the ZIP and JSON together using `python3 Scripts/verify-kit-zip.py --build`. Run the same command without `--build` to compare the archive with the source. Commit both files in a single change. Do not ship server keys or local environment files.

## 4. Post-deploy verification

| Check | Pass looks like |
| :--- | :--- |
| Dashboard | Login, ticket and WebSocket handshake succeed |
| App connect | Lands in chat without auth loop |
| Streaming | Text and tool progress stay in their own chat, including after switching conversations |
| Approvals | Dangerous tools show approve / deny |
| Files | Workspace listing loads |
| Kit (if used) | Skills visible; optional cron jobs listed under 定时 |
| Busy send | Corrections precede the remaining answer. Queued sends start a separate turn. |
| OneDay plugin | `GET /api/plugins/oneday/context` returns features (404 = not installed/enabled) |

## 5. Incident rollback (short)

1. **Chat** — check Dashboard authentication, the WebSocket handshake and the affected session's receipts. Preserve pending sends.
2. **App** — test the previous signed build with a copy of the current data before rolling back.
3. **Server** — restore the previous image, matching plugin version and compatible data backup.

See the [rollback runbook](release-rollback-runbook.md).

## Related

- [docs index](README.md)
- [Privacy](PRIVACY-POLICY.md) · [User agreement](USER-AGREEMENT.md)
- [Brand / 一日伴](../BRAND.md)
