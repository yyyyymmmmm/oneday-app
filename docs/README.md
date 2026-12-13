# Hodie documentation

[English overview](../README.md) · [简体中文](../README.zh-CN.md) · [Contributing](../CONTRIBUTING.md)

## Use the app

| Task | Guide |
| --- | --- |
| Try the demo, sign in and send a message | [Getting started](getting-started.md) |
| Connect Hermes, build the iOS app or install optional features | [Deployment](deploy.md) · [Sample server](../backend/README.md) |
| Set up the optional Chinese skill kit | [部署包快速入门](../hermes-native-skills-cn/QUICKSTART-新用户5分钟上手.md) |
| Check settings and interaction behavior | [Current interface](../DESIGN.md) · [Design review](DESIGN-PRINCIPLES.md) |
| Review data handling and terms | [隐私政策](PRIVACY-POLICY.md) · [用户协议](USER-AGREEMENT.md) |
| Find brand artwork or permitted uses | [Brand assets](../BRAND.md) · [Swallow mark](reference/oneday-mark.svg) · [Tiantian (天天)](brand/tiantian.md) |

## Develop and verify

| Area | Source of reference |
| --- | --- |
| Native Dashboard and optional plugin | [API surface](API-SURFACE.md) · [Generated Hermes API index](HERMES-API-INDEX.md) · [Compatibility](version-compatibility-contract.md) |
| Connection and history | [WebSocket handshake](spec/01-ws-connection-handshake.md) · [Incremental sync](spec/02-incremental-sync.md) |
| Message delivery | [Turn identity, queue and cancellation](chat-turn-contract.md) · [Rendering and segmentation](spec/03-segmentation.md) |
| Plugin features | [Capabilities](spec/04-plugin-capabilities.md) · [Plugin source guide](../plugin/oneday/README.md) · [Device tools](device-tools-plugin-design.md) |
| Work and activity | [Tasks](../backend/TASKS.md) · [Hub activity retention](hub-activity-retention.md) |
| Localization | [Screen coverage and Traditional Chinese review](localization-review.md) · [Catalog merge fixtures](../Scripts/fixtures/xcstrings-merge/README.md) |

## Operate and release

- [Maintenance](MAINTENANCE.md), [acceptance checklist](lifecycle-acceptance-checklist.md) and [rollback](release-rollback-runbook.md).
- [Push notifications](../backend/PUSH.md), [relay](../relay/README.md) and [feedback service](../Scripts/feedback-worker/README.md).
- [Deployment Center](deploy.md#3-deployment-center) explains how the app downloads or imports a kit. The [distribution manifest](../Distribution/Hodie/hodie-kit.json) describes a built archive. The [kit source](../hermes-native-skills-cn/README.md) can change separately.
