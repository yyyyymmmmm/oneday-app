# Hodie — an open-source Muse, running on your own Hermes

**English** · [简体中文](README.zh-CN.md)

![iOS 26](https://img.shields.io/badge/iOS-26-black)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange)
![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-blue)
![License: MIT](https://img.shields.io/badge/License-MIT-green)
![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen)

**Hodie is an open-source Muse: a personal AI companion that lives on your own [Hermes](https://github.com/NousResearch/hermes-agent) server.**

Hodie is a native iOS app that runs on **stock Hermes (pinned release tag, currently v1.0.2) plus the OneDay plugin** in this repo (`plugin/oneday`) — no Hermes patches, no custom image. The assistant inside is **Tiantian （天天）** — it remembers every “one day I will…” you have ever said, and helps you turn someday into today. **One Day is Today.**

The brand mark is a blue geometric ring — a circle left open, like an unfinished “one day…”, with a single dot beside the gap: the full stop. The product character is **一日伴 (Day Companion)**, a felt character with a sun disk on the chest, used for avatars and empty states, not the app icon. Brand story and brand rights: [`BRAND.md`](BRAND.md).

> **Status:** 1.0.19, build 354. OneDay plugin 0.2.0. MIT. Issues, PRs, and co-maintainers welcome.

## Screenshots

<p>
  <img src="docs/shots/login.jpg" width="250" alt="Password sign-in and offline demo">
  <img src="docs/shots/home.jpg" width="250" alt="Chat with Tiantian and conversation starters">
  <img src="docs/shots/settings.jpg" width="250" alt="Monthly token usage, estimated cost and connectors">
</p>

From left to right: connect to Hermes or try the demo, continue a conversation with Tiantian, and check monthly token usage or manage connections in Settings.

## What it does

- **Streaming chat that thinks out loud** — interleaved narration bubbles and tool rows while the agent works; a live “thinking” row with a rolling summary title, elapsed time, and tap-to-expand reasoning; settled turns collapse to a one-line `已思考（用时 X）· N 步` header with a server-written summary inside.
- **Main chat + side chats** — one main conversation, side chats grouped by time in the drawer; feed （动态）, ideas （点子）, goals, and a file library as first-class pages.
- **Hub** — tap the avatar for approvals and the activity ledger.
- **Password sign-in** — stock Hermes dashboard basic auth plus a one-time WS ticket; the app never silently takes the gateway key (see *Server contract*).
- **Quick Deploy kit** — bundled Chinese skills / templates / cron (`hermes-native-skills-cn/`, 16 core skills, 46 on demand) installable in-app.
- BYO models & providers, voice dictation, on-device connectors with per-dataset privacy switches, alternate app icons, iOS 26 Liquid Glass, EN / 简 / 繁 / FR.

## Architecture

```
┌──────────────────────────── Hodie (this repo; engineering codename OneDay) ────────────────────────────┐
│ Sources/OneDayApp     SwiftUI app: connect, chat, hub, feed/ideas, files,  │
│                       settings, appearance                                  │
│ Sources/OneDayCore    API models, SSE/run events, transport, kit parser    │
│ Sources/OneDayDesign  design tokens & shared components (values = tokens)  │
│ Sources/OneDayWidgets widgets                                               │
│ App/Resources         asset catalogs + hermes-kit-cn zip                    │
│ hermes-native-skills-cn/  deployment-kit mother files (skills, prompts)     │
└──────────────────────────────────┬─────────────────────────────────────────┘
                                   │ HTTPS: dashboard session + gateway API
┌──────────────────────────────────▼─────────────────────────────────────────┐
│ Hermes server (self-hosted) — gateway :8642, dashboard :9119               │
│ agent turns · sessions · tools · cron (stock Hermes, unpatched)            │
│ OneDay plugin (/api/plugins/oneday/…): feed · ideas · inbox · memory · …   │
└────────────────────────────────────────────────────────────────────────────┘
```

Chat rendering is segment-based: narration, tool calls, and the final answer seal into ordered segments as the turn streams, so history and live view share one ordering. Design decisions are recorded as numbered sections in [`docs/DESIGN-V4.md`](docs/DESIGN-V4.md) and cited from code comments.

## Server contract

OneDay runs on **official stock Hermes, pinned to a release tag (currently v1.0.2), plus one OneDay plugin** (`plugin/oneday`, identifier `yyyyymmmmm/oneday-app/plugin/oneday`). No Hermes source changes, no patches, no custom image; every OneDay product surface lives in the plugin namespace `/api/plugins/oneday/…`. Each user has a private instance and data volume. [Backend setup](backend/README.md)

The full surface is in [`docs/API-SURFACE.md`](docs/API-SURFACE.md); the load-bearing contracts:

- **Auth** — stock dashboard basic auth plus a one-time WS ticket. The app never silently takes the gateway key; the gateway Bearer is only a user-supplied key.
- **Chat** — upstream canonical WS (`/api/ws`, `submission_id` idempotency, native steer/stop/resolve-unknown verbs); the app keeps the outbox/ledger/unknown-state handling and only swaps the delivery port.
- **Capability preflight** — `GET /api/plugins/oneday/context` returns `pluginVersion`, `identifier`, the `minAppVersion` / `recommendedAppVersion` / `compatibleHermes` gate, `features`, and `unavailable` reason codes. A 404 means the plugin is not installed/enabled: the app offers in-app installation instead of failing silently.
- **Feed, ideas, inbox, memory, activity** — OneDay plugin surfaces (plugin_db SQLite, native cron + plugin tools for generation). The client is a renderer plus actions.

## Quick start

1. Deploy stock Hermes (pinned tag) using the [backend setup guide](backend/README.md), then install the OneDay plugin — one command on the host, or let the app install it for you after first connect:

```sh
hermes plugins install yyyyymmmmm/oneday-app/plugin/oneday --enable
curl -fsS https://YOUR_HOST/health
```
2. Build Hodie:

```sh
tuist install && tuist generate   # Xcode 26 + Tuist; scheme OneDayApp
```

3. Choose **Password login**, enter the server URL and dashboard credentials, then connect. Choose the demo on the login screen to explore without a server.
4. Optional: **Settings → search for 部署包** for the CN kit.

**Full path:** [Getting started](docs/getting-started.md) · [Deploy](docs/deploy.md)

## Building & releasing

- **Per package: merge + build, ship.** A package is merged, built (Debug/Release), packaged as an unsigned IPA, and verified against the IPA itself (version/build, alternate icons, permission strings, binary marker) before delivery. The full test suite runs on a regular cadence, not as a per-package gate.
- Version lives in `Project.swift` (`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION`, mirrored into Info.plist values) — bump in its own commit.
- Release checklist, real-device acceptance, and the known build traps (Tuist plist corruption, never restoring `Derived/` between generate and packaging, counting tests from xcresult bundles) are in [`docs/MAINTENANCE.md`](docs/MAINTENANCE.md). Rollback: [`docs/release-rollback-runbook.md`](docs/release-rollback-runbook.md).

## Branch discipline

- `main` is the only long-lived branch; it always builds.
- Work happens on short-lived `work/<topic>` branches in separate git worktrees — **one writer per branch**, parallel lines never share a worktree.
- Merge to `main` only on green build; delete the branch and its worktree after merging. No branch outlives its package.
- Hermes itself is never patched: server-side OneDay features land in the plugin (`plugin/oneday`); upgrades move the pinned stock tag and re-run the parity audit.

## Documentation

| Doc | For |
| :--- | :--- |
| [docs/](docs/README.md) | Index (user / eng / ops / archive) |
| [Getting started](docs/getting-started.md) | First connect & first chat |
| [Deploy](docs/deploy.md) | Hermes + App + Quick Deploy kit |
| [API surface](docs/API-SURFACE.md) | Client ↔ Hermes contracts |
| [Maintenance](docs/MAINTENANCE.md) | Release checklist, acceptance, build traps |
| [Release / rollback](docs/release-rollback-runbook.md) | Flags, IPA, server rollback |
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
