# Hermes 原生接口调用索引

由 [index-hermes-api.py](../Scripts/index-hermes-api.py) 从有天客户端源码生成。修改调用后运行 `python3 Scripts/index-hermes-api.py --write`，省略参数或传 `--check` 可校验。

- 索引覆盖 `Sources/OneDayApp` 内可静态识别的请求封装与网关调用。同一文件内相同路径和方法合并。`{变量}` 来自 Swift 插值，单独传入的查询参数省略。
- HTTP 方法取自调用参数、固定封装或 `URLRequest` 的设置与默认值。无法确定的方法标为“动态”。运行时生成的路径、动态 RPC 转发和服务端推送事件不在索引内。
- 脚本按现有 Swift 调用形式匹配。新增封装或路径构造方式时应同步更新脚本。索引仅反映代码引用，服务器实际支持范围请结合[接口说明](API-SURFACE.md)核对。
- 有天插件路由由 [HodiePluginRoutes](../Sources/OneDayCore/HodiePluginRoutes.swift) 和[独立校验脚本](../Scripts/verify-hodie-routes.py)维护。

## 网关 RPC

### [GatewaySyncClient.swift](../Sources/OneDayApp/GatewaySyncClient.swift)

| RPC 方法 | Swift 方法 |
| --- | --- |
| `approval.respond` | `approveOutcome` |
| `clarify.lock` | `clarifyOutcome` |
| `clarify.respond` | `clarifyOutcome` |
| `client.hello` | `connectOnce` |
| `file.attach` | `attachFile` |
| `image.attach_bytes` | `attachImageBytes` |
| `plugins.list` | `hodieGatewayPluginReady` |
| `prompt.cancel` | `cancelQueued` |
| `prompt.receipt` | `receiptOutcome` |
| `prompt.resolve_unknown` | `resolveUnknown` |
| `prompt.resume_queue` | `resumeQueue` |
| `prompt.submit` | `submit` |
| `session.create` | `createCanonicalSession` |
| `session.events.since` | `eventsSince` |
| `session.interrupt` | `interrupt` |
| `session.redirect` | `steer` |
| `session.resume` | `refreshSnapshotOutcome` |
| `session.steer` | `steer` |
| `tools.show` | `hodieChatTools` |

### [HermesClient+NativeExtensions.swift](../Sources/OneDayApp/HermesClient+NativeExtensions.swift)

| RPC 方法 | Swift 方法 |
| --- | --- |
| `display.observe` | `requestDisplayTicket` |

### [OverviewBridgeStore.swift](../Sources/OneDayApp/OverviewBridgeStore.swift)

| RPC 方法 | Swift 方法 |
| --- | --- |
| `inbox.list` | `loadNotifications` |
| `inbox.read` | `syncHermesInboxReads` |

## WebSocket

### [GatewaySyncClient.swift](../Sources/OneDayApp/GatewaySyncClient.swift)

| 路径 | Swift 方法 |
| --- | --- |
| `/api/ws` | `connectOnce` |

### [GoalsStore.swift](../Sources/OneDayApp/GoalsStore.swift)

| 路径 | Swift 方法 |
| --- | --- |
| `/api/plugins/kanban/events` | `startLiveUpdates` |

### [HermesClient+NativeExtensions.swift](../Sources/OneDayApp/HermesClient+NativeExtensions.swift)

| 路径 | Swift 方法 |
| --- | --- |
| `/api/display/ws` | `requestDisplayTicket` |
| `/api/ws` | `requestDisplayTicket` |

### [HostPTYTerminalView.swift](../Sources/OneDayApp/HostPTYTerminalView.swift)

| 路径 | Swift 方法 |
| --- | --- |
| `/api/pty` | `webSocketURL` |

### [KanbanStore.swift](../Sources/OneDayApp/KanbanStore.swift)

| 路径 | Swift 方法 |
| --- | --- |
| `/api/plugins/kanban/events` | `startLiveUpdates` |

## HTTP

### [ComputerConnectionsClient.swift](../Sources/OneDayApp/ComputerConnectionsClient.swift)

| 方法 | 路径 | Swift 方法 |
| --- | --- | --- |
| `PUT` | `/api/config` | `putTerminal` |
| `POST` | `/api/mcp/servers/{name}/test` | `verifyBox` |

### [HermesClient+AdminAndOps.swift](../Sources/OneDayApp/HermesClient+AdminAndOps.swift)

| 方法 | 路径 | Swift 方法 |
| --- | --- | --- |
| `GET` | `/api/actions/{encoded}/status` | `opsActionStatus` |
| `GET` | `/api/audio/elevenlabs/voices` | `elevenLabsVoices` |
| `POST` | `/api/audio/speak` | `speak` |
| `POST` | `/api/audio/transcribe` | `transcribeAudio` |
| `GET` | `/api/audio/voice-config` | `voiceConfig` |
| `GET` | `/api/audio/voice-live/status` | `voiceLiveStatus` |
| `GET` | `/api/config` | `rawConfig` |
| `PUT` | `/api/config` | `updateConfig` |
| `GET` | `/api/credentials/pool` | `credentialPool` |
| `POST` | `/api/credentials/pool` | `addCredentialPoolEntry` |
| `DELETE` | `/api/credentials/pool/{encoded}/{index}` | `deleteCredentialPoolEntry` |
| `GET` | `/api/curator` | `curatorStatus` |
| `PUT` | `/api/curator/paused` | `setCuratorPaused` |
| `POST` | `/api/curator/run` | `runCurator` |
| `POST` | `/api/dashboard/agent-plugins/install` | `installAgentPlugin`、`installHodieRelease` |
| `POST` | `/api/dashboard/agent-plugins/update-all` | `updateAllAgentPlugins` |
| `DELETE` | `/api/dashboard/agent-plugins/{name}` | `deleteAgentPlugin` |
| `POST` | `/api/dashboard/agent-plugins/{name}/disable` | `setAgentPluginEnabled` |
| `POST` | `/api/dashboard/agent-plugins/{name}/enable` | `setAgentPluginEnabled` |
| `POST` | `/api/dashboard/agent-plugins/{name}/update` | `updateAgentPlugin` |
| `GET` | `/api/dashboard/plugins/auto-update` | `pluginsAutoUpdate` |
| `PUT` | `/api/dashboard/plugins/auto-update` | `setPluginsAutoUpdate` |
| `GET` | `/api/dashboard/plugins/catalog` | `pluginsCatalog` |
| `GET` | `/api/dashboard/plugins/hub` | `pluginsHub` |
| `PUT` | `/api/delegation/backend` | `setDelegationBackend` |
| `PUT` | `/api/delegation/backends/model_map` | `setDelegationModelMap` |
| `PUT` | `/api/delegation/backends/profile_routes` | `setDelegationProfileRoutes` |
| `GET` | `/api/delegation/routing` | `delegationRouting` |
| `GET` | `/api/egress/status` | `egressStatus` |
| `DELETE` | `/api/env` | `deleteEnvVar` |
| `GET` | `/api/env` | `envVars` |
| `PUT` | `/api/env` | `setEnvVar` |
| `POST` | `/api/env/reveal` | `revealEnvVar` |
| `POST` | `/api/gateway/restart` | `gatewayRestart` |
| `POST` | `/api/gateway/start` | `gatewayStart` |
| `POST` | `/api/gateway/stop` | `gatewayStop` |
| `POST` | `/api/git/branch/switch` | `gitSwitchBranch` |
| `GET` | `/api/git/branches` | `gitBranches` |
| `POST` | `/api/git/review/commit` | `gitCommit` |
| `GET` | `/api/git/review/diff` | `gitReviewDiff` |
| `GET` | `/api/git/review/list` | `gitReviewList` |
| `POST` | `/api/git/review/push` | `gitPush` |
| `POST` | `/api/git/review/revert` | `gitRevertFile` |
| `POST` | `/api/git/review/stage` | `gitStageFile` |
| `POST` | `/api/git/review/unstage` | `gitUnstageFile` |
| `GET` | `/api/git/status` | `gitStatus` |
| `POST` | `/api/git/worktree/add` | `gitAddWorktree` |
| `POST` | `/api/git/worktree/remove` | `gitRemoveWorktree` |
| `GET` | `/api/git/worktrees` | `gitWorktrees` |
| `POST` | `/api/local-models/activate` | `activateLocalModel` |
| `GET` | `/api/local-models/catalog` | `localModelsCatalog` |
| `POST` | `/api/local-models/download` | `downloadLocalModel` |
| `POST` | `/api/local-models/eject` | `ejectLocalModel` |
| `GET` | `/api/local-models/hardware` | `localModelsHardware` |
| `DELETE` | `/api/local-models/models/{encoded}` | `deleteLocalModel` |
| `POST` | `/api/local-models/server` | `localModelsServerAction` |
| `GET` | `/api/local-models/status` | `localModelsStatus` |
| `GET` | `/api/logs` | `logs` |
| `GET` | `/api/mcp/catalog` | `mcpCatalog` |
| `POST` | `/api/mcp/catalog/install` | `installMCPCatalogEntry` |
| `DELETE` | `/api/mcp/oauth/flows/{encoded}` | `cancelMCPOAuthFlow` |
| `GET` | `/api/mcp/oauth/flows/{encoded}` | `pollMCPOAuthFlow` |
| `GET` | `/api/mcp/servers` | `mcpServers` |
| `POST` | `/api/mcp/servers` | `addMCPServer` |
| `DELETE` | `/api/mcp/servers/{name}` | `deleteMCPServer` |
| `POST` | `/api/mcp/servers/{name}/auth` | `startMCPOAuthFlow` |
| `PUT` | `/api/mcp/servers/{name}/enabled` | `setMCPServerEnabled` |
| `POST` | `/api/mcp/servers/{name}/test` | `testMCPServer` |
| `GET` | `/api/messaging/platforms` | `messagingPlatforms` |
| `PUT` | `/api/messaging/platforms/{encoded}` | `updateMessagingPlatform` |
| `POST` | `/api/messaging/platforms/{encoded}/test` | `testMessagingPlatform` |
| `GET` | `/api/model/auxiliary` | `auxiliaryTasks` |
| `GET` | `/api/model/moa` | `moaConfig` |
| `PUT` | `/api/model/moa` | `setMoaConfig` |
| `GET` | `/api/model/options` | `mainModelAssignment`、`modelOptionsRaw` |
| `POST` | `/api/model/set` | `setMainModel`、`setModelAssignment` |
| `POST` | `/api/ops/backup` | `opsBackup` |
| `GET` | `/api/ops/backup/download` | `downloadOpsBackup` |
| `GET` | `/api/ops/checkpoints` | `opsCheckpoints` |
| `POST` | `/api/ops/checkpoints/prune` | `pruneOpsCheckpoints` |
| `POST` | `/api/ops/doctor` | `opsDoctor` |
| `DELETE` | `/api/ops/hooks` | `deleteOpsHook` |
| `GET` | `/api/ops/hooks` | `opsHooks` |
| `POST` | `/api/ops/hooks` | `createOpsHook` |
| `POST` | `/api/ops/security-audit` | `opsSecurityAudit` |
| `GET` | `/api/pairing` | `pairingList` |
| `POST` | `/api/pairing/approve` | `pairingApprove` |
| `POST` | `/api/pairing/clear-pending` | `pairingClearPending` |
| `POST` | `/api/pairing/revoke` | `pairingRevoke` |
| `GET` | `/api/providers/custom-endpoints` | `customEndpoints` |
| `POST` | `/api/providers/custom-endpoints` | `upsertCustomEndpoint` |
| `POST` | `/api/providers/custom-endpoints/validate` | `validateCustomEndpoint` |
| `DELETE` | `/api/providers/custom-endpoints/{encoded}` | `deleteCustomEndpoint` |
| `POST` | `/api/providers/custom-endpoints/{encoded}/activate` | `activateCustomEndpoint` |
| `GET` | `/api/sessions/stats` | `sessionStoreStats` |
| `GET` | `/api/tools/computer-use/status` | `computerUseStatus` |
| `PUT` | `/api/tools/terminal/backend` | `selectTerminalBackend` |
| `GET` | `/api/tools/terminal/backends` | `terminalBackends` |
| `GET` | `/api/tools/toolsets` | `toolsets` |
| `PUT` | `/api/tools/toolsets/{name}` | `setToolsetEnabled` |
| `GET` | `/api/tools/toolsets/{name}/config` | `toolsetConfig` |
| `PUT` | `/api/tools/toolsets/{name}/model` | `selectToolsetModel` |
| `GET` | `/api/tools/toolsets/{name}/models` | `toolsetModels` |
| `PUT` | `/api/tools/toolsets/{name}/provider` | `selectToolsetProvider` |
| `GET` | `/api/webhooks` | `webhooksPage` |
| `POST` | `/api/webhooks` | `createWebhook` |
| `POST` | `/api/webhooks/enable` | `enableWebhooks` |
| `DELETE` | `/api/webhooks/{name}` | `deleteWebhook` |
| `PUT` | `/api/webhooks/{name}/enabled` | `setWebhookEnabled` |
| `GET` | `/v1/room-members/capabilities` | `roomMemberCapabilities` |
| `POST` | `/v1/room-members/grants/refresh` | `refreshRoomGrant` |
| `POST` | `/v1/room-members/grants/revoke` | `revokeRoomGrant` |
| `POST` | `/v1/room-members/invitations` | `createRoomInvitation` |

### [HermesClient+FilesAndKanban.swift](../Sources/OneDayApp/HermesClient+FilesAndKanban.swift)

| 方法 | 路径 | Swift 方法 |
| --- | --- | --- |
| `DELETE` | `/api/files` | `deleteFile` |
| `GET` | `/api/files` | `files` |
| `GET` | `/api/files/download` | `fileData`、`fileDataWithProgress` |
| `POST` | `/api/files/mkdir` | `makeDirectory` |
| `POST` | `/api/files/upload` | `uploadAttachment`、`uploadFile` |
| `GET` | `/api/plugins/kanban/board` | `kanbanBoard` |
| `GET` | `/api/plugins/kanban/boards` | `kanbanBoards` |
| `POST` | `/api/plugins/kanban/boards` | `kanbanCreateBoard` |
| `POST` | `/api/plugins/kanban/dispatch` | `kanbanDispatch` |
| `POST` | `/api/plugins/kanban/runs/{runID}/terminate` | `kanbanTerminateRun` |
| `POST` | `/api/plugins/kanban/tasks` | `kanbanCreatePersonalTask`、`kanbanCreateTask` |
| `PATCH` | `/api/plugins/kanban/tasks/{created.id}` | `kanbanCreatePersonalTask` |
| `DELETE` | `/api/plugins/kanban/tasks/{id}` | `kanbanDeleteTask` |
| `GET` | `/api/plugins/kanban/tasks/{id}` | `kanbanTaskDetail` |
| `PATCH` | `/api/plugins/kanban/tasks/{id}` | `kanbanAssignTask`、`kanbanCompleteTask`、`kanbanPatchTaskStatus`、`kanbanUpdateTask` |
| `POST` | `/api/plugins/kanban/tasks/{id}/comments` | `kanbanComment` |
| `POST` | `/api/plugins/kanban/tasks/{id}/decompose` | `kanbanDecompose` |
| `POST` | `/api/plugins/kanban/tasks/{id}/reclaim` | `kanbanReclaimTask` |
| `GET` | `/api/plugins/kanban/workflow` | `kanbanWorkflow` |
| `GET` | `/api/system/stats` | `systemStats` |

### [HermesClient+NativeExtensions.swift](../Sources/OneDayApp/HermesClient+NativeExtensions.swift)

| 方法 | 路径 | Swift 方法 |
| --- | --- | --- |
| `POST` | `/api/auth/ws-ticket` | `issueWebSocketTicket` |
| `GET` | `/api/chat/workspaces` | `chatWorkspaces` |
| `GET` | `/api/fs/default-cwd` | `fsDefaultCwd` |
| `GET` | `/api/fs/git-root` | `fsGitRoot` |
| `GET` | `/api/fs/list` | `fsList` |
| `GET` | `/api/fs/read-text` | `fsReadText` |
| `POST` | `/api/fs/write-text` | `fsWriteText` |
| `POST` | `/api/gateway/drain` | `gatewayDrain` |
| `POST` | `/api/gateway/migrate` | `gatewayMigrate` |
| `GET` | `/api/gateway/migrate/plan` | `gatewayMigratePlan` |
| `GET` | `/api/git/base-branches` | `gitBaseBranches` |
| `GET` | `/api/git/file-diff` | `gitFileDiff` |
| `GET` | `/api/git/gh-auth` | `gitGHAuthStatus` |
| `POST` | `/api/local-models/download-browsed` | `downloadBrowsedLocalModel` |
| `POST` | `/api/local-models/download/pause` | `pauseLocalModelDownload` |
| `POST` | `/api/local-models/download/resume` | `resumeLocalModelDownload` |
| `GET` | `/api/local-models/jobs` | `localModelJobs` |
| `POST` | `/api/local-models/quickstart` | `quickstartLocalModels` |
| `POST` | `/api/local-models/runtime/install` | `installLocalModelRuntime` |
| `GET` | `/api/local-models/search` | `searchLocalModels` |
| `GET` | `/api/local-models/search/files` | `localModelRepoFiles` |
| `POST` | `/api/local-models/sideload` | `sideloadLocalModel` |
| `GET` | `/api/messaging/relay` | `messagingRelay` |
| `GET` | `/api/messaging/relay/link/{code}` | `pollMessagingRelayLink` |
| `DELETE` | `/api/messaging/relay/{platform}/accounts/{platformUserID}` | `unlinkMessagingRelayAccount` |
| `POST` | `/api/messaging/relay/{platform}/link` | `requestMessagingRelayLink` |
| `POST` | `/api/messaging/{platform}/onboarding/start` | `startMessagingOnboarding` |
| `DELETE` | `/api/messaging/{platform}/onboarding/{pairingID}` | `cancelMessagingOnboarding` |
| `GET` | `/api/messaging/{platform}/onboarding/{pairingID}` | `pollMessagingOnboarding` |
| `POST` | `/api/messaging/{platform}/onboarding/{pairingID}/apply` | `applyMessagingOnboarding` |
| `POST` | `/api/ops/config-migrate` | `opsConfigMigrate` |
| `POST` | `/api/ops/debug-share` | `opsDebugShare` |
| `POST` | `/api/ops/dump` | `opsDump` |
| `POST` | `/api/ops/import` | `opsImportArchive` |
| `POST` | `/api/ops/import-upload` | `opsImportUpload` |
| `POST` | `/api/ops/prompt-size` | `opsPromptSize` |
| `GET` | `/api/portal` | `nousPortalStatus` |
| `GET` | `/api/providers/oauth` | `oauthProviders` |
| `DELETE` | `/api/providers/oauth/sessions/{sessionID}` | `cancelOAuthSession` |
| `DELETE` | `/api/providers/oauth/{providerID}` | `disconnectOAuthProvider` |
| `GET` | `/api/providers/oauth/{providerID}/poll/{sessionID}` | `pollOAuthSession` |
| `POST` | `/api/providers/oauth/{providerID}/start` | `startOAuthLogin` |
| `POST` | `/api/providers/oauth/{providerID}/submit` | `submitOAuthCode` |
| `POST` | `/api/providers/validate` | `validateProviderKey` |
| `POST` | `/api/tools/computer-use/permissions/grant` | `grantComputerUsePermissions` |
| `PUT` | `/api/tools/toolsets/{name}/env` | `saveToolsetEnv` |
| `POST` | `/api/tools/toolsets/{name}/post-setup` | `runToolsetPostSetup` |
| `POST` | `/api/webapp/socket-ticket?socket=speak-stream` | `issueSpeakStreamTicket` |

### [HermesClient+PasswordSession.swift](../Sources/OneDayApp/HermesClient+PasswordSession.swift)

| 方法 | 路径 | Swift 方法 |
| --- | --- | --- |
| `POST` | `/auth/logout` | `logoutPasswordSession` |
| `POST` | `/auth/native/refresh` | `refreshPasswordSession` |
| `POST` | `/auth/password-login` | `loginPasswordSession` |

### [HermesClient+SessionsAndMemory.swift](../Sources/OneDayApp/HermesClient+SessionsAndMemory.swift)

| 方法 | 路径 | Swift 方法 |
| --- | --- | --- |
| `GET` | `/api/cron/blueprints` | `cronBlueprints` |
| `POST` | `/api/cron/blueprints/instantiate` | `instantiateBlueprint` |
| `GET` | `/api/cron/delivery-targets` | `cronDeliveryTargets` |
| `GET` | `/api/cron/jobs` | `cronJobs` |
| `POST` | `/api/cron/jobs` | `createCronJob`、`createDeploymentJob` |
| `DELETE` | `/api/cron/jobs/{id}` | `deleteCronJob` |
| `PUT` | `/api/cron/jobs/{id}` | `updateCronJob` |
| `POST` | `/api/cron/jobs/{id}/cancel` | `cancelCronJob` |
| `POST` | `/api/cron/jobs/{id}/pause` | `pauseCronJob` |
| `POST` | `/api/cron/jobs/{id}/resume` | `resumeCronJob` |
| `GET` | `/api/cron/jobs/{id}/runs` | `cronRuns` |
| `POST` | `/api/cron/jobs/{id}/trigger` | `triggerCronJob` |
| `GET` | `/api/learning/graph` | `learningGraph` |
| `DELETE` | `/api/learning/node` | `deleteLearningNode` |
| `GET` | `/api/learning/node` | `learningNode` |
| `PUT` | `/api/learning/node` | `updateLearningNode` |
| `GET` | `/api/memory` | `memoryStatus` |
| `PUT` | `/api/memory/provider` | `setMemoryProvider` |
| `GET` | `/api/memory/providers/{name}/config` | `memoryProviderConfig` |
| `PUT` | `/api/memory/providers/{name}/config` | `updateMemoryProviderConfig` |
| `POST` | `/api/memory/reset` | `resetMemory` |
| `GET` | `/api/profiles` | `profiles` |
| `POST` | `/api/profiles` | `createProfile` |
| `GET` | `/api/profiles/active` | `activeProfile`、`activeProfileName` |
| `POST` | `/api/profiles/active` | `setActiveProfile` |
| `POST` | `/api/profiles/import` | `importProfile` |
| `DELETE` | `/api/profiles/{name}` | `deleteProfile` |
| `PATCH` | `/api/profiles/{name}` | `renameProfile` |
| `POST` | `/api/profiles/{name}/describe-auto` | `autoDescribeProfile` |
| `PUT` | `/api/profiles/{name}/description` | `updateProfileDescription` |
| `POST` | `/api/profiles/{name}/export` | `exportProfile` |
| `PUT` | `/api/profiles/{name}/model` | `updateProfileModel` |
| `GET` | `/api/profiles/{name}/soul` | `profileSoul` |
| `PUT` | `/api/profiles/{name}/soul` | `updateProfileSoul` |
| `GET` | `/api/sessions` | `serverSessions`、`serverSessionsPage` |
| `GET` | `/api/sessions/empty/count` | `emptySessionCount` |
| `POST` | `/api/sessions/import` | `importServerSession` |
| `POST` | `/api/sessions/prune` | `pruneSessions` |
| `GET` | `/api/sessions/search` | `searchSessions` |
| `DELETE` | `/api/sessions/{id}` | `deleteServerSession` |
| `GET` | `/api/sessions/{id}` | `serverSession` |
| `PATCH` | `/api/sessions/{id}` | `updateServerSession` |
| `GET` | `/api/sessions/{id}/messages` | `sessionMessages`、`sessionMessagesPage` |
| `GET` | `/api/sessions/{id}/messages/around` | `sessionMessagesAround` |
| `GET` | `/api/sessions/{id}/mutation-snapshot` | `sessionMutationSnapshot` |
| `POST` | `/api/sessions/{id}/rewind` | `rewindSession` |
| `GET` | `/api/sessions/{id}/timeline` | `sessionTimeline` |
| `GET` | `/api/skills` | `skills` |
| `POST` | `/api/skills` | `createSkill` |
| `GET` | `/api/skills/content` | `skillContent` |
| `PUT` | `/api/skills/content` | `updateSkillContent` |
| `POST` | `/api/skills/hub/install` | `skillHubInstall` |
| `GET` | `/api/skills/hub/preview` | `skillHubPreview` |
| `GET` | `/api/skills/hub/search` | `skillHubSearch` |
| `GET` | `/api/skills/hub/sources` | `skillHubSources` |
| `POST` | `/api/skills/hub/uninstall` | `skillHubUninstall` |
| `PUT` | `/api/skills/lock` | `lockSkill` |
| `PUT` | `/api/skills/toggle` | `toggleSkill` |

### [HermesClient.swift](../Sources/OneDayApp/HermesClient.swift)

| 方法 | 路径 | Swift 方法 |
| --- | --- | --- |
| `GET` | `/api/auth/me` | `validateDashboardSession` |
| `GET` | `/api/auth/providers` | `resolvePasswordAuthProvider` |
| `GET` | `/api/config` | `configSummary` |
| `GET` | `/api/config/schema` | `settingsRegistry` |
| `GET` | `/api/hermes/update/check` | `updateCheck` |
| `GET` | `/api/hermes/update/receipt` | `updateReceipt` |
| `GET` | `/api/status` | `status` |
