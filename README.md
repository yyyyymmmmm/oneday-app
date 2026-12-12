# Hodie — an open-source Muse, running on your own Hermes

**English** · [简体中文](README.zh-CN.md)

![iOS 26](https://img.shields.io/badge/iOS-26-black)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-blue)
![License: MIT](https://img.shields.io/badge/License-MIT-green)
![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen)

**Hodie is an open-source Muse: a personal AI companion that lives on your own [Hermes](https://github.com/NousResearch/hermes-agent) server.**

Hodie is a native iOS app that runs on **stock Hermes (see the pinned tag in [Compose](backend/compose.yaml)) plus the Hodie plugin** in this repo (`plugin/oneday`) — no Hermes patches, no custom image. The assistant inside is **Tiantian （天天）** — it remembers every “one day I will…” you have ever said, and helps you turn someday into today. **One Day is Today.**

The brand mark is a blue geometric ring — a circle left open, like an unfinished “one day…”, with a single dot beside the gap: the full stop. The product character is **一日伴 (Day Companion)**, a felt character with a sun disk on the chest, used for avatars and empty states, not the app icon. Brand story and brand rights: [`BRAND.md`](BRAND.md).

> App version and build are defined in [Project.swift](Project.swift). See the [Hodie plugin](plugin/oneday/README.md) for compatibility.

## What it does

- **Streaming chat** shows text, tool work and a collapsible process row. Expanded steps follow new content until you scroll up to read.
- **Main and side chats** keep their own conversation history. Send eligible text during a reply to guide it. Long-press Send to queue the next turn instead.
- **Hub** shows approvals and work with evidence such as tool calls or delivered files. Ordinary greetings stay in chat.
- **Dashboard sign-in** uses the same HTTPS address and credentials as your Hermes Dashboard. Personal Team builds support chat without APNs remote notifications.
- **Deployment Center** retrieves the [Hodie archive and manifest](Distribution/Hodie/) from GitHub. Choose plugins, skills, templates and schedules in the app.
- BYO models & providers, voice dictation, on-device connectors with per-dataset privacy switches, alternate app icons, iOS 26 Liquid Glass, EN / 简 / 繁 / FR.

## Architecture

| Component | Responsibility |
|---|---|
| `Sources/OneDayApp` | Login, outbox, chat, Hub, settings and native message layout |
| `Sources/OneDayCore` | Session Authority events, receipts, busy-send policy and row projection |
| `Sources/OneDayDesign` and `Sources/OneDayWidgets` | Shared UI and widgets |
| `hermes-native-skills-cn` and `plugin/oneday` | Sources for the Hodie deployment kit |

## Server contract

Sign in to the [Hermes Dashboard](backend/README.md). The app obtains a one-time ticket and opens `/api/ws`. After `gateway.ready` confirms Session Authority and `client.hello` succeeds, the app can create or resume a session. Ordinary sends use `prompt.submit` and recover with `prompt.receipt`. Eligible corrections use `session.redirect`.

The Hodie plugin adds feed, ideas, inbox, activity, memory and other features under `/api/plugins/oneday/`. Its `context` route advertises availability. Core chat runs directly through the Dashboard.

[Interface map](docs/API-SURFACE.md) · [Chat turn contract](docs/chat-turn-contract.md) · [Rendering](docs/spec/03-segmentation.md)

## Quick start

1. Deploy stock Hermes using the [backend setup guide](backend/README.md).

2. Build Hodie:

```sh
tuist install && tuist generate   # Xcode 26 + Tuist; scheme OneDayApp
```

3. Enter the Dashboard HTTPS address and credentials. Choose the demo to explore without a server.
4. Optional: **Settings → 部署中心** for the CN kit.

**Full path:** [Getting started](docs/getting-started.md) · [Deploy](docs/deploy.md)

## Building & releasing

- Verify the installed build against the [device checklist](docs/lifecycle-acceptance-checklist.md). Record the signing configuration when testing notifications.
- Version lives in `Project.swift` (`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`, mirrored into Info.plist values) — bump in its own commit.
- Release checklist, real-device acceptance, and checks for generated Info.plist metadata and test results are in [`docs/MAINTENANCE.md`](docs/MAINTENANCE.md). Rollback: [`docs/release-rollback-runbook.md`](docs/release-rollback-runbook.md).

## Branch discipline

- `main` is the only long-lived branch; it always builds.
- Work happens on short-lived `work/<topic>` branches in separate git worktrees — **one writer per branch**, parallel lines never share a worktree.
- Merge to `main` only on green build; delete the branch and its worktree after merging. No branch outlives its package.
- Hermes itself is never patched: server-side Hodie features land in the plugin (`plugin/oneday`); upgrades move the pinned stock tag and re-run the parity audit.

## Documentation

| Doc | For |
| :--- | :--- |
| [docs/](docs/README.md) | Index (user / eng / ops / archive) |
| [Getting started](docs/getting-started.md) | First connect & first chat |
| [Deploy](docs/deploy.md) | Hermes + App + Quick Deploy kit |
| [API surface](docs/API-SURFACE.md) | Client ↔ Hermes contracts |
| [Maintenance](docs/MAINTENANCE.md) | Release checklist, acceptance, build traps |
| [Release / rollback](docs/release-rollback-runbook.md) | Recovery, IPA and server rollback |
| [Privacy](docs/PRIVACY-POLICY.md) · [Agreement](docs/USER-AGREEMENT.md) | Legal (ZH) |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Build for contributors |
| [hermes-native-skills-cn/](hermes-native-skills-cn/) | Kit source + [5-min ZH quickstart](hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md) |

## Requirements

- Hermes server reachable from the device
- iPhone **iOS 26+**
- Build: **Xcode 26** + [Tuist](https://tuist.dev)

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Prefer issues labeled `good first issue` / `help wanted`.

## License

- **Source:** [MIT](LICENSE)
- **Brand / 一日伴:** reserved — [BRAND.md](BRAND.md) (MIT does **not** relicense those assets)
