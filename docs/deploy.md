# Deploy Hodie

Start with a Hermes Dashboard that supports [session negotiation](spec/01-ws-connection-handshake.md). Sign in and test chat before adding the optional Hodie plugin, skills or schedules.

## 1. Deploy Hermes

Use [upstream Hermes](https://github.com/NousResearch/hermes-agent) or the [sample Compose setup](../backend/README.md). The sample starts a Dashboard and a gateway with a read-only mount of this checkout's plugin. Its ports listen on the host's loopback interface. Provide the HTTPS endpoint separately.

Route `/auth/` and `/api/` to the same Dashboard. Forward cookies, WebSocket upgrades and `Sec-WebSocket-Protocol` on `/api/ws`. Omit credentials, cookies and ticket values from logs.

| Check | Expected result |
| --- | --- |
| Dashboard | The same account works in a browser and in the app. |
| Ticket | The authenticated client obtains a new ticket via `POST /api/auth/ws-ticket` on each connection. |
| WebSocket | `gateway.ready` advertises both `session_authority` and `resumed_handshake`. |
| Session | `client.hello` returns a valid `capabilities_result`. |
| Conversation | A sent message and its reply remain in the same conversation after reopening it. |

See the [interface map](API-SURFACE.md) and [compatibility rules](version-compatibility-contract.md).

## 2. Build the iOS app

Use macOS with Xcode 26, [Tuist](https://tuist.dev) and an iOS 26 or later simulator or device. From the repository root, run

```sh
tuist install
tuist generate --no-open
open OneDay.xcworkspace
```

Select the `OneDayApp` scheme. For Personal Team signing leave `ONEDAY_APNS_ENTITLEMENTS` and `ONEDAY_APNS_ENVIRONMENT` unset. Verify foreground recovery. For remote notifications see [push setup](../backend/PUSH.md).

The [iOS workflow](../.github/workflows/ios-native.yml) specifies the CI toolchain. A manual run publishes the `oneday-unsigned-ipa` artifact. Sign it before device installation. For distribution keep the signed IPA, matching Git commit or tag and dSYM together. See [maintenance](MAINTENANCE.md) and [rollback](release-rollback-runbook.md).

Enter the Dashboard URL and credentials in the app. See [getting started](getting-started.md) for connection and demo options.

## 3. Deployment Center

Open **设置 → 部署中心** on the intended server and profile. The plugin ID is `oneday` and its API prefix is `/api/plugins/oneday`. The plugin adds features including the feed, ideas, file delivery and device tools.

### Which package is in use?

| Source | What it controls |
| --- | --- |
| [Kit sources](../hermes-native-skills-cn/) and [plugin sources](../plugin/oneday/) | Files used to build a release. Local edits affect the next build and any services mounting those files. |
| [Local release manifest](../Distribution/Hodie/hodie-kit.json) | Names the matching ZIP in the same directory and records its version, size, SHA-256, plugin revision, skill counts and schedule count. Other ZIP files in the directory are separate releases. |
| [iOS target](../Project.swift) | Packages resources from `App/Resources`. The current target ships no deployment ZIP. Building the app does not publish a kit. |
| [Online manifest](https://raw.githubusercontent.com/yyyyymmmmm/oneday-app/main/Distribution/Hodie/hodie-kit.json) | Determines the default download. If the official manifest is older than the app's minimum, the client requests the pinned release manifest. Both paths require network access. |
| Imported ZIP | The client parses the selected file locally. Check its source and digest independently before installing it. |

The [downloader](../Sources/OneDayApp/QuickDeployView.swift) verifies the online archive against its manifest, including byte count, SHA-256, versions, plugin identity and inventory. Check the version and digest shown in Deployment Center when investigating discrepancies. The app's [plugin version and upgrade rules](../Sources/OneDayApp/OneDayPluginSetup.swift) can differ from the newest release in a working copy.

### Install and verify

1. Review the current profile, installed plugin and proposed changes. Select the categories to install. A public domain is optional and schedules start unchecked. Check existing templates and settings before accepting replacements.
2. For a fresh official plugin installation, the app asks Dashboard to install and enable the pinned Git revision. The server needs access to the source repository. An existing installation can be upgraded in the app only when its version, origin, pinned metadata and installed files match the supported upgrade path. For the Compose setup, update the read-only mount on the host.
3. For a local package or a restricted skills directory, the app may stage the ZIP and show a command. Review its path and the running profile's `HERMES_HOME` before running it in a server shell. For a manual plugin-only install, extract the verified ZIP into an empty directory and preview the change with `bash install-to-hermes.sh --plugin-only --dry-run`. See the [installer guide](../hermes-native-skills-cn/README.md) for other modes.
4. If a service needs a restart, wait for active conversations to finish. Refresh the plugin list and check `GET /api/plugins/oneday/status` and `GET /api/plugins/oneday/context`. Verify the tools in the active chat, the selected skills and any requested schedules. An uploaded ZIP alone only confirms file transfer.

### Verify or publish a release

From the repository root run `python3 -B Scripts/verify-kit-zip.py` to compare the local manifest and ZIP with the source. For an intentional release, first commit the matching plugin source and align the version references checked by the [verifier](../Scripts/verify-kit-zip.py). Then use `python3 -B Scripts/verify-kit-zip.py --build` to regenerate the ZIP and manifest together. Verify again, review the files and publish both in the same change. Confirm the online manifest and digest before announcing availability.

## 4. Final checks

Follow the [backend checklist](../backend/TASKS.md) and [device checklist](lifecycle-acceptance-checklist.md). Check switching between conversations during streaming, approvals, file access and recovery of unconfirmed messages. If a check fails, keep pending sends and consult the [rollback runbook](release-rollback-runbook.md).

[Documentation](README.md) · [Privacy](PRIVACY-POLICY.md) · [User agreement](USER-AGREEMENT.md) · [Brand](../BRAND.md)
