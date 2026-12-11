# 版本兼容与能力协商契约

状态：现行口径（2026-12-12 四期清仓按原装+插件形态重写）。
适用三方：OneDay iOS App、官方原装 Hermes（钉 release tag）、
OneDay 插件。

## 核心原则

1. **能力位协商优先，版本号只做底线兜底**：不要求 App、
   Hermes、插件同步发版。插件能力经
   `GET /api/plugins/oneday/context` 的 features 与
   unavailable 原因码声明，客户端请求前预检、缺席隐藏入口；
   上游能力经 canonical 握手（client.hello 回帧）判定。
2. **向后兼容窗口（N-1 / N-2）**：Hermes 与插件升级后至少
   兼容前 1~2 个已发布 App 版本；新增字段一律可选，禁止删除
   或变更既有字段语义。
3. **三态版本门禁**（客户端单源
   `Sources/OneDayCore/ReleaseGatesAndHealth.swift` 的
   `VersionCompatibilityGate`）：compatible 正常运行；
   upgradeRecommended 软提示不阻断；incompatible 硬拦截
   （仅破坏性协议变更或高危安全修复）。

## 信息发布单点

- **Hermes**：`/api/health` 版本与 ready 帧能力
  （session_authority 等，判 authority 只认 ready 帧）。
- **OneDay 插件**：`GET /api/plugins/oneday/context` 能力串
  （pluginVersion / identifier / features / unavailable）+
  minAppVersion / recommendedAppVersion / compatibleHermes
  兼容门与存活状态；404 = 未装/未启用（pluginRequired）。
- **OneDay App**：连接阶段读版本门禁，运行时按
  `CapabilityNegotiation` 逐项判定能力可用性。
