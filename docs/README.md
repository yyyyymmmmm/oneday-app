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
| [deploy.md](deploy.md) | Hermes server, build the iOS app, Quick Deploy kit, dual-path install |
| [PRIVACY-POLICY.md](PRIVACY-POLICY.md) | Privacy policy (Chinese) |
| [USER-AGREEMENT.md](USER-AGREEMENT.md) | User agreement (Chinese) |
| [brand/yiriban.md](brand/yiriban.md) | 一日伴 character IP spec |
| [../BRAND.md](../BRAND.md) | Brand license boundary vs MIT source |

## Engineering reference

| Doc | What it covers |
| :--- | :--- |
| [API-SURFACE.md](API-SURFACE.md) | Hermes API surface this client targets |
| [spec/](spec/01-ws-connection-handshake.md) | Contract specs: WS handshake / incremental sync / segmentation / plugin capabilities |
| [version-compatibility-contract.md](version-compatibility-contract.md) | App / Hermes / plugin version gates |
| [hub-activity-retention.md](hub-activity-retention.md) | Hub activity retention rules |

## Operations

| Doc | What it covers |
| :--- | :--- |
| [release-rollback-runbook.md](release-rollback-runbook.md) | Feature flags, IPA rollback, server image-tag rollback |
| [lifecycle-acceptance-checklist.md](lifecycle-acceptance-checklist.md) | Release acceptance checklist |
| [MAINTENANCE.md](MAINTENANCE.md) | Release cadence, real-device acceptance, build traps, branch discipline |

## Kit (bundled with the app)

| Doc | What it covers |
| :--- | :--- |
| [../hermes-native-skills-cn/README.md](../hermes-native-skills-cn/README.md) | Chinese native skills / workspace pack |
| [../hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md](../hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md) | 5-minute kit bootstrap (Chinese) |

App ships a packaged zip as `App/Resources/hermes-kit-cn-v4.0.zip` (mother files in `hermes-native-skills-cn/`, 16 core skills and 46 optional skills). In-app path: **Settings → search for 部署包**.

## Design principles (current)

UI methodology canon: [DESIGN-PRINCIPLES.md](DESIGN-PRINCIPLES.md)
(content first, near-colorless, hierarchy from space, unified icon
language, motion as breathing; 2026-12-12). Conflicts with older
design records resolve in its favor.

## Design records (archive)

Numbered design decisions live in `DESIGN-V4.md` and are cited from code
comments by section — treat it as a frozen archive ledger, not scratch;
its retired naming (companion/patches/markers) is historical record only,
current form is stock Hermes + OneDay plugin (backend/README.md). `reference/` holds the brand
mark (`oneday-mark.svg`) and sidebar research. One-off measurement reports
and superseded milestone notes were removed in the 2026-12-05 cleanup;
git history retains them.
