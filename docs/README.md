# Hodie documentation

English is the default for the repository front door ([`README.md`](../README.md)). Product and ops docs below are written for the people who ship and run Hodie; several legal / brand pages are Chinese-first because that is the locale they ship in.

**Start here**

| Audience | Document |
| :--- | :--- |
| New user | [Getting started](getting-started.md) |
| Deploy Hermes + App + kit | [Deploy](deploy.md) |
| Contributor | [Contributing](../CONTRIBUTING.md) |
| 简体中文 | [README.zh-CN.md](../README.zh-CN.md) |

## User & product

| Doc | What it covers |
| :--- | :--- |
| [getting-started.md](getting-started.md) | Prerequisites, first connect, first chat, optional CN kit |
| [deploy.md](deploy.md) | Hermes server, build the iOS app, Quick Deploy kit, installation options |
| [PRIVACY-POLICY.md](PRIVACY-POLICY.md) | Privacy policy (Chinese) |
| [USER-AGREEMENT.md](USER-AGREEMENT.md) | User agreement (Chinese) |
| [brand/yiriban.md](brand/yiriban.md) | 一日伴 character IP spec |
| [../BRAND.md](../BRAND.md) | Brand license boundary vs MIT source |

## Engineering reference

| Doc | What it covers |
| :--- | :--- |
| [API-SURFACE.md](API-SURFACE.md) | Hermes API surface this client targets |
| [Chat turn contract](chat-turn-contract.md) | Message identity, redirects, queue, cancellation and receipts |
| [Handshake](spec/01-ws-connection-handshake.md) · [Sync](spec/02-incremental-sync.md) · [Rendering](spec/03-segmentation.md) · [Plugin](spec/04-plugin-capabilities.md) | Wire protocol and UI behavior |
| [Device tools](device-tools-plugin-design.md) · [Push](../backend/PUSH.md) | Permission checks, device requests and signing limits |
| [version-compatibility-contract.md](version-compatibility-contract.md) | App / Hermes / plugin version gates |
| [hub-activity-retention.md](hub-activity-retention.md) | Hub activity retention rules |

## Operations

| Doc | What it covers |
| :--- | :--- |
| [release-rollback-runbook.md](release-rollback-runbook.md) | Recovery, IPA rollback and server image-tag rollback |
| [lifecycle-acceptance-checklist.md](lifecycle-acceptance-checklist.md) | Release acceptance checklist |
| [MAINTENANCE.md](MAINTENANCE.md) | Release cadence, real-device acceptance, build traps, branch discipline |

## Hodie deployment kit

| Doc | What it covers |
| :--- | :--- |
| [../hermes-native-skills-cn/README.md](../hermes-native-skills-cn/README.md) | Chinese native skills / workspace pack |
| [../hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md](../hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md) | 5-minute kit bootstrap (Chinese) |

Open **设置 → 部署中心** to download and verify the [Hodie deployment kit](../Distribution/Hodie/). See the [deployment guide](deploy.md).

## Design principles (current)

[Current design and implementation](../DESIGN.md) links to the shared tokens and components. [Design principles](DESIGN-PRINCIPLES.md) guide UI reviews.

## Design records (archive)

[Design history](DESIGN-V4.md) retains the numbered sections cited by source comments. [Sidebar research](reference/sidebar-research.md) records the original grouping and navigation decisions.
