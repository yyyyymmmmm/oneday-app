# Deploy

End-to-end path: **Hermes server → Hodie iOS client → optional Chinese Quick Deploy kit**.

Hodie does not host your agent. You (or your ops) deploy Hermes; the app talks to that host only.

## 1. Deploy Hermes

Official upstream: [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent). Follow their install / Docker guide for your environment.

### What Hodie expects

| Surface | Typical role | Auth |
| :--- | :--- | :--- |
| Dashboard (`/` , `/api/*`, `/auth/password-login`) | Status, config, channels, admin | Session cookie after password login |
| API (`/v1/*`, `/health`) | Chat completions, models, capabilities | Password-session access token on compatible servers, or a gateway API key |

Same-origin reverse proxy (nginx etc.) with API under `/v1/` and Dashboard under `/` matches the client’s probe path. See [API-SURFACE.md](API-SURFACE.md).

### Smoke check before opening the app

```sh
curl -fsS https://YOUR_HOST/health
# expect JSON with status ok / hermes platform fields
```

Confirm you can log into the Dashboard in a browser with the same credentials you will type in OneDay.

### Compatibility

App / Hermes / plugin gates and capability flags: [version-compatibility-contract.md](version-compatibility-contract.md). Prefer capability negotiation over hard version pins.

### Install the OneDay plugin (required for feed / ideas / inbox / memory)

Hodie runs on **stock Hermes (pinned release tag, currently v1.0.2) plus the OneDay plugin** — no Hermes patches, no custom image. Chat works without the plugin; the product surfaces above need it. Three ways to install, same identifier `yyyyymmmmm/oneday-app/plugin/oneday`:

1. **One command** on the Hermes host, then restart dashboard/gateway:

   ```sh
   hermes plugins install yyyyymmmmm/oneday-app/plugin/oneday --enable
   hermes plugins doctor oneday   # expect zero warnings
   ```

2. **In-app**: connect Hodie first; when the plugin is missing the app offers to install it for you via the official `plugins.manage` RPC (same identifier, official security scan, restart notice shown before you confirm).
3. **Manual / compose**: place `plugin/oneday/` at `$HERMES_HOME/plugins/oneday` and run `hermes plugins enable oneday`, then restart. With [`backend/compose.yaml`](../backend/compose.yaml) this is automatic: the plugin is mounted read-only and the `plugin-init` service enables it on every `up` — new deployments need zero manual steps.

Verify: `GET /api/plugins/oneday/context` (authenticated) returns `pluginVersion`, `features`, and `unavailable`; a 404 means the plugin is not installed or not enabled. Details: [`plugin/oneday/README.md`](../plugin/oneday/README.md).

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

Unit tests include the target `OneDayCoreTests`.

### Release builds

For an unsigned IPA, run the [iOS build workflow](../.github/workflows/ios-native.yml) manually and download the `oneday-unsigned-ipa` artifact. Installing an unsigned build on a device requires signing.

For a signed distribution archive:

1. Archive with your distribution signing team.
2. Keep the **IPA + git tag/commit + dSYM** triad for every store / TestFlight build.
3. Rollback procedure: [release-rollback-runbook.md](release-rollback-runbook.md).

CI reference in-repo: `.github/workflows/` and `codemagic.yaml` (native build check).

### First connect after install

1. Choose **密码登录** and enter the server URL and dashboard credentials.
2. Tap **验证并连接**. To explore the demo, choose **先体验一下（无需服务器）**.

Details: [getting-started.md](getting-started.md).

## 3. Quick Deploy kit (optional, Chinese bootstrap)

- Bundled resource: `App/Resources/hermes-kit-cn-v4.0.zip`
- In-app: **Settings → search for 部署包**
- Source tree for authors: [`hermes-native-skills-cn/`](../hermes-native-skills-cn/)

The kit installs Chinese skills, standing-context templates, cron presets, **and the OneDay plugin** (`plugin/oneday/` in the zip; `install-to-hermes.sh` copies it to `$HERMES_HOME/plugins/oneday` and enables it) onto **your** Hermes workspace. It does not replace Hermes itself.

### Path A — in-app (recommended)

1. Connect successfully to Hermes.
2. Open **快速部署配置包**.
3. Let the probe run (write permission on `skills/` and workspace).
4. Install:
   - **Direct write** when the session can write skills / templates via native APIs.
   - **Honest fallback** when `skills/` is locked — the UI hands you a Soft Circle / terminal command instead of silently failing.

### Path B — server terminal

From a checkout of the kit (or unzipped zip on the host):

```sh
chmod +x install-to-hermes.sh
./install-to-hermes.sh          # skills + workspace templates; preserves user-edited templates
./install-to-hermes.sh --dry-run
```

Human walkthrough (Chinese): [QUICKSTART-新用户5分钟上手.md](../hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md).

### Path C — chat the zip to Hermes

Upload the zip in chat and ask Hermes to unpack skills / standing-context / cron presets (same intent as the Quickstart one-liner). Prefer Path A when the probe can write.

## 4. Post-deploy verification

| Check | Pass looks like |
| :--- | :--- |
| `/health` | 200 + ok |
| App connect | Lands in chat without auth loop |
| Streaming | Tokens appear; tool cards render |
| Approvals | Dangerous tools show approve / deny |
| Files | Workspace listing loads |
| Kit (if used) | Skills visible; optional cron jobs listed under 定时 |
| Capabilities | New features appear only when `/v1/capabilities` says so |
| OneDay plugin | `GET /api/plugins/oneday/context` returns features (404 = not installed/enabled) |

## 5. Incident rollback (short)

1. **Feature flag** — turn off the bad capability on the server; clients refresh `/v1/capabilities`.
2. **App** — reinstall previous archived IPA (bump build number); keep SwiftData additive-only.
3. **Server patch** — restore previous Hermes deploy tarball / image; run your host `verify.sh`.

Full runbook: [release-rollback-runbook.md](release-rollback-runbook.md).

## Related

- [docs index](README.md)
- [Privacy](PRIVACY-POLICY.md) · [User agreement](USER-AGREEMENT.md)
- [Brand / 一日伴](../BRAND.md)
