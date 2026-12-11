import Foundation
import OneDayCore
#if canImport(UIKit)
import UIKit
#endif
@testable import OneDayApp

/// Canonical script box: records prompt.submit calls made
/// through GatewaySyncClient.rpcResponderOverride and
/// supplies transcript/activity fixtures to the HTTP stub.
/// Same submission_id returns the same admission_id.
final class RunsScript: @unchecked Sendable {
    private let lock = NSLock()
    private var submissionLog: [(key: String, text: String)] = []
    private var stopLog: [String] = []
    private var runIDByKey: [String: String] = [:]
    private var counter = 0
    var approvalHandler: (@Sendable (String, String?, String, Int?) async throws -> Void)?
    var submitError: HermesError?
    var progressEvents: [RunEventEnvelope] = []
    var statusKind: RunStatusKind = .running
    var activityPage: ActivityRunPage?
    var activityDetail: ActivityRunDetail?
    var activityError: HermesError?
    private var sessionListReads = 0
    var sessionReadCount: Int { lock.withLock { sessionListReads } }
    func noteSessionRead() { lock.withLock { sessionListReads += 1 } }
    var messages: [SessionMessage] = []

    func recordSubmission(key: String, text: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        submissionLog.append((key: key, text: text))
        if submitError != nil { return nil }
        if let existing = runIDByKey[key] { return existing }
        counter += 1
        let admissionID = "admission-scripted-\(counter)"
        runIDByKey[key] = admissionID
        return admissionID
    }

    func recordStop(admissionID: String) {
        lock.withLock { stopLog.append(admissionID) }
    }

    /// Canonical RPC responder for GatewaySyncClient tests.
    @MainActor
    func gatewayResponder(
    ) -> @MainActor @Sendable (String, [String: Any]) async
        -> GatewaySyncClient.RPCOutcome {
        { [self] method, params in
            switch method {
            case "session.resume":
                return .result([
                    "session_id": params["session_id"] as? String ?? "",
                    "execution_generation": 1,
                    "running": false,
                    "queue_held": false,
                ])
            case "prompt.submit":
                let key = params["submission_id"] as? String ?? ""
                let text = params["text"] as? String ?? ""
                guard let admissionID = recordSubmission(
                    key: key, text: text) else {
                    return .refused(CanonicalRPCRefusal(
                        code: "invalid_submission",
                        message: "scripted refusal"))
                }
                return .result([
                    "admission_id": admissionID,
                    "status": "queued",
                    "execution_generation": 1,
                    "sequence": counter,
                ])
            case "prompt.receipt":
                return .result([
                    "admission_id":
                        params["admission_id"] as? String ?? "",
                    "status": statusKind == .completed
                        ? "terminal" : "started",
                    "outcome": statusKind == .completed
                        ? "completed" : "running",
                    "execution_generation": 1,
                ])
            case "approval.respond":
                guard let handler = approvalHandler else {
                    return .unknown
                }
                do {
                    try await handler(
                        params["session_id"] as? String ?? "",
                        params["prompt_id"] as? String,
                        params["choice"] as? String ?? "",
                        (params["execution_generation"] as? NSNumber)?
                            .intValue)
                    return .result([:])
                } catch {
                    return .refused(CanonicalRPCRefusal(
                        code: "not_found",
                        message: "approval not pending"))
                }
            case "session.interrupt":
                recordStop(
                    admissionID: params["session_id"] as? String ?? "")
                return .result([:])
            default:
                return .result([:])
            }
        }
    }

    /// 全部提交记录（到达序，含同 key 重演）
    var submissions: [(key: String, text: String)] {
        lock.withLock { submissionLog }
    }

    /// 首次到达序的键序（同 key 重演不重复计）
    var firstSeenKeys: [String] {
        var seen: [String] = []
        for item in submissions where !seen.contains(item.key) {
            seen.append(item.key)
        }
        return seen
    }

    func runID(forKey key: String) -> String? {
        lock.withLock { runIDByKey[key] }
    }

    var stops: [String] { lock.withLock { stopLog } }
}

/// Scripted HTTP stub paired with RunsScript. Canonical
/// send/control verbs do not pass through HermesClient;
/// tests install RunsScript.gatewayResponder on AppState.
struct ScriptedRunsClient: HermesClientProtocol {
    func createGatewaySessionRow(config: ServerConfig, apiKey: String, id: String, title: String?, model: String?) async throws {
        throw HermesError.unreachable("离线桩")
    }

    var recorder: CatalogCallRecorder
    var runs: RunsScript
    /// rawConfig 应答延迟（秒）：并发单飞测靠它让多
    /// 个触发真重叠在飞
    var rawConfigDelay: Double = 0
    /// 目录两口（rawConfig/modelOptionsRaw）全灭开
    /// 关：验「两口全灭不落 stamp、下次触发照旧重试」
    var failCatalog = false
    func health(config: ServerConfig) async throws -> HealthResponse {
        try JSONDecoder().decode(
            HealthResponse.self, from: Data(#"{"status":"ok"}"#.utf8)
        )
    }

    func login(config: ServerConfig, username: String, password: String) async throws {
        // 计数桩：登录恒成功、无副作用
    }

    func status(config: ServerConfig) async throws -> ServerStatus {
        throw HermesError.unreachable("离线桩")
    }

    func updateCheck(config: ServerConfig) async throws -> UpdateCheckResponse {
        throw HermesError.unreachable("离线桩")
    }

    func updateReceipt(config: ServerConfig) async throws -> UpdateReceiptResponse {
        throw HermesError.unreachable("离线桩")
    }

    func configSummary(config: ServerConfig) async throws -> ServerConfigSummary {
        throw HermesError.unreachable("离线桩")
    }

    func models(config: ServerConfig, apiKey: String) async throws -> [String] {
        recorder.record("models")
        return ["gw-alias"]
    }

    func capabilities(config: ServerConfig, apiKey: String) async throws -> CapabilitiesResponse {
        throw HermesError.unreachable("离线桩")
    }

    func settingsRegistry(config: ServerConfig) async throws -> SettingsRegistryResponse {
        throw HermesError.unreachable("离线桩")
    }

    func healthDetailed(config: ServerConfig, apiKey: String) async throws -> HealthDetailedResponse {
        throw HermesError.unreachable("离线桩")
    }


    func clearCookies(config: ServerConfig) {}

    func memoryStatus(config: ServerConfig) async throws -> MemoryStatus {
        throw HermesError.unreachable("离线桩")
    }

    func setMemoryProvider(config: ServerConfig, name: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func memoryProviderConfig(
        config: ServerConfig, name: String
    ) async throws -> MemoryProviderConfig {
        throw HermesError.unreachable("离线桩")
    }

    func updateMemoryProviderConfig(
        config: ServerConfig, name: String, values: [String: JSONValue]
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func resetMemory(config: ServerConfig, target: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func learningGraph(config: ServerConfig) async throws -> LearningGraph {
        throw HermesError.unreachable("离线桩")
    }

    func learningNode(
        config: ServerConfig, id: String
    ) async throws -> LearningNodeContent {
        throw HermesError.unreachable("离线桩")
    }

    func updateLearningNode(
        config: ServerConfig, id: String, content: String
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func deleteLearningNode(config: ServerConfig, id: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func skills(config: ServerConfig) async throws -> [SkillItem] {
        throw HermesError.unreachable("离线桩")
    }

    func skillContent(config: ServerConfig, name: String) async throws -> SkillContent {
        throw HermesError.unreachable("离线桩")
    }

    func updateSkillContent(config: ServerConfig, name: String, content: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func toggleSkill(config: ServerConfig, name: String, enabled: Bool) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func lockSkill(config: ServerConfig, name: String, locked: Bool) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func skillHubSources(config: ServerConfig) async throws -> [HubSource] {
        throw HermesError.unreachable("离线桩")
    }

    func skillHubSearch(
        config: ServerConfig, query: String, source: String?
    ) async throws -> [HubSkill] {
        throw HermesError.unreachable("离线桩")
    }

    func skillHubPreview(
        config: ServerConfig, identifier: String
    ) async throws -> HubPreview {
        throw HermesError.unreachable("离线桩")
    }

    func skillHubInstall(config: ServerConfig, identifier: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func skillHubUninstall(config: ServerConfig, name: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func cronJobs(config: ServerConfig) async throws -> [CronJob] {
        throw HermesError.unreachable("离线桩")
    }

    func createCronJob(
        config: ServerConfig, name: String?, prompt: String, schedule: String, deliver: String?
    ) async throws -> CronJob {
        throw HermesError.unreachable("离线桩")
    }

    func updateCronJob(
        config: ServerConfig, id: String, updates: [String: JSONValue]
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func deleteCronJob(config: ServerConfig, id: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func pauseCronJob(config: ServerConfig, id: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func resumeCronJob(config: ServerConfig, id: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func triggerCronJob(config: ServerConfig, id: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func cronRuns(config: ServerConfig, id: String, limit: Int) async throws -> [ServerSession] {
        throw HermesError.unreachable("离线桩")
    }
    func cronBlueprints(config: ServerConfig) async throws -> [CronBlueprint] {
        throw HermesError.unreachable("离线桩")
    }

    func instantiateBlueprint(
        config: ServerConfig, blueprint: String, values: [String: JSONValue]
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func cronDeliveryTargets(config: ServerConfig) async throws -> [CronDeliveryTarget] {
        throw HermesError.unreachable("离线桩")
    }

    func activityRuns(config: ServerConfig, apiKey: String, cursor: String?) async throws -> ActivityRunPage {
        if let error = runs.activityError { throw error }
        return runs.activityPage ?? ActivityRunPage(items: [], nextCursor: nil)
    }

    func activityRunDetail(config: ServerConfig, apiKey: String, runID: String) async throws -> ActivityRunDetail {
        if let error = runs.activityError { throw error }
        guard let detail = runs.activityDetail, detail.run.runID == runID else {
            throw HermesError.unexpectedStatus(endpoint: "activity", status: 404)
        }
        return detail
    }

    func serverSessions(config: ServerConfig, limit: Int, includeChildren: Bool) async throws -> SessionsPage {
        runs.noteSessionRead()
        throw HermesError.unreachable("legacy session history must not be read")
    }

    func serverSession(config: ServerConfig, id: String) async throws -> ServerSession {
        throw HermesError.unreachable("离线桩")
    }

    func createServerSession(config: ServerConfig, apiKey: String, id: String?, title: String?) async throws -> ServerSession {
        throw HermesError.unreachable("离线桩")
    }

    func createLinkedServerSession(config: ServerConfig, apiKey: String, id: String, model: String) async throws -> ServerSession {
        throw HermesError.unreachable("离线桩")
    }

    func importServerSession(
        config: ServerConfig, requestID: String,
        expectedRevision: Int, sessionBody: [String: JSONValue]
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func updateServerSessionModel(config: ServerConfig, id: String, model: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func updateServerSessionModel(
        config: ServerConfig, apiKey: String?, id: String, model: String
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func sessionMessages(config: ServerConfig, id: String) async throws -> [SessionMessage] {
        runs.messages
    }

    func sessionMessagesPage(
        config: ServerConfig, id: String, limit: Int, offset: Int,
        afterRowID: Int?
    ) async throws -> [SessionMessage] {
        runs.messages
    }

    func searchSessions(
        config: ServerConfig, query: String, limit: Int
    ) async throws -> [SessionSearchHit] {
        throw HermesError.unreachable("离线桩")
    }

    func sessionTimeline(
        config: ServerConfig, id: String,
        afterRowID: Int64?, limit: Int
    ) async throws -> SessionTimelinePage {
        throw HermesError.unreachable("离线桩")
    }

    func sessionMessagesAround(
        config: ServerConfig, id: String,
        rowID: Int64, limit: Int
    ) async throws -> SessionAroundPage {
        throw HermesError.unreachable("离线桩")
    }

    func sessionMutationSnapshot(config: ServerConfig, id: String) async throws -> SessionMutationSnapshot {
        throw HermesError.unreachable("离线桩")
    }

    func deleteServerSession(config: ServerConfig, id: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func rewindSession(
        config: ServerConfig, id: String,
        targetMessageID: Int, predecessorRowID: Int?
    ) async throws -> RewindReceipt {
        throw HermesError.unreachable("离线桩")
    }

    func emptySessionCount(config: ServerConfig) async throws -> Int {
        throw HermesError.unreachable("离线桩")
    }

    func serverSessionsPage(
        config: ServerConfig, limit: Int, offset: Int, archived: String?
    ) async throws -> SessionsPage {
        throw HermesError.unreachable("离线桩")
    }

    func updateServerSession(
        config: ServerConfig, id: String,
        title: String?, pinned: Bool?, archived: Bool?
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func pruneSessions(
        config: ServerConfig, olderThanDays: Double, dryRun: Bool
    ) async throws -> Int? {
        throw HermesError.unreachable("离线桩")
    }

    func profiles(config: ServerConfig) async throws -> [ProfileItem] {
        throw HermesError.unreachable("离线桩")
    }

    func activeProfileName(config: ServerConfig) async throws -> String? {
        throw HermesError.unreachable("离线桩")
    }

    func activeProfile(
        config: ServerConfig
    ) async throws -> ActiveProfileResponse {
        throw HermesError.unreachable("离线桩")
    }

    func setActiveProfile(config: ServerConfig, name: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func profileSoul(
        config: ServerConfig, name: String
    ) async throws -> ProfileSoulDocument {
        throw HermesError.unreachable("离线桩")
    }

    func updateProfileSoul(
        config: ServerConfig, name: String, content: String
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func createProfile(
        config: ServerConfig, name: String, cloneFrom: String?
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func deleteProfile(config: ServerConfig, name: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func exportProfile(
        config: ServerConfig, name: String
    ) async throws -> ProfileExportResult {
        throw HermesError.unreachable("离线桩")
    }

    func importProfile(
        config: ServerConfig, archive: String, name: String?
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func computerUseStatus(
        config: ServerConfig
    ) async throws -> ComputerUseStatus {
        throw HermesError.unreachable("离线桩")
    }

    func mcpServers(config: ServerConfig) async throws -> [MCPServerItem] {
        throw HermesError.unreachable("离线桩")
    }
    func mcpCatalog(config: ServerConfig) async throws -> MCPCatalogResponse {
        throw HermesError.unreachable("离线桩")
    }

    func installMCPCatalogEntry(
        config: ServerConfig, name: String, env: [String: String], enable: Bool
    ) async throws -> MCPInstallReceipt {
        throw HermesError.unreachable("离线桩")
    }

    func setMCPServerEnabled(
        config: ServerConfig, name: String, enabled: Bool
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func testMCPServer(
        config: ServerConfig, name: String
    ) async throws -> MCPTestResult {
        throw HermesError.unreachable("离线桩")
    }

    func rawConfig(config: ServerConfig) async throws -> [String: JSONValue] {
        recorder.record("rawConfig")
        if failCatalog {
            throw HermesError.unreachable("计数桩目录全灭")
        }
        if rawConfigDelay > 0 {
            try? await Task.sleep(
                nanoseconds: UInt64(rawConfigDelay * 1_000_000_000)
            )
        }
        return ["model": .string("m-a")]
    }

    func updateConfig(config: ServerConfig, newConfig: [String: JSONValue]) async throws {
        recorder.record("updateConfig")
    }

    func envVars(config: ServerConfig) async throws -> [EnvVarEntry] {
        throw HermesError.unreachable("离线桩")
    }

    func setEnvVar(config: ServerConfig, key: String, value: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func deleteEnvVar(config: ServerConfig, key: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func revealEnvVar(config: ServerConfig, key: String) async throws -> String {
        throw HermesError.unreachable("离线桩")
    }

    func usageAnalytics(config: ServerConfig, days: Int) async throws -> UsageAnalytics {
        throw HermesError.unreachable("离线桩")
    }

    func modelAnalytics(config: ServerConfig, days: Int) async throws -> ModelAnalytics {
        recorder.record("modelAnalytics")
        if failCatalog {
            throw HermesError.unreachable("计数桩目录全灭")
        }
        return try JSONDecoder().decode(
            ModelAnalytics.self,
            from: Data(#"{"models":[{"model":"m-b"}]}"#.utf8)
        )
    }

    func modelOptions(config: ServerConfig) async throws -> [String] {
        throw HermesError.unreachable("离线桩")
    }

    func modelOptionsRaw(config: ServerConfig) async throws -> JSONValue {
        recorder.record("modelOptionsRaw")
        if failCatalog {
            throw HermesError.unreachable("计数桩目录全灭")
        }
        return .object([
            "models": .array([.string("m-a"), .string("m-b")])
        ])
    }

    func setMainModel(
        config: ServerConfig, provider: String, model: String
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func mainModelAssignment(
        config: ServerConfig, providerNames: [String]
    ) async throws -> MainModelAssignment {
        throw HermesError.unreachable("离线桩")
    }

    func logs(
        config: ServerConfig, level: String?, search: String?, lines: Int
    ) async throws -> LogsResponse {
        throw HermesError.unreachable("离线桩")
    }

    func egressStatus(config: ServerConfig) async throws -> EgressStatus {
        throw HermesError.unreachable("离线桩")
    }

    func messagingPlatforms(config: ServerConfig) async throws -> MessagingPlatformsResponse {
        throw HermesError.unreachable("离线桩")
    }

    func updateMessagingPlatform(config: ServerConfig, platform: String, enabled: Bool, env: [String: String], clearEnv: [String]) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func gatewayRestart(config: ServerConfig) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func gatewayStart(config: ServerConfig) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func gatewayStop(config: ServerConfig) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func opsDoctor(config: ServerConfig) async throws -> OpsSpawnResponse {
        throw HermesError.unreachable("离线桩")
    }

    func opsSecurityAudit(config: ServerConfig) async throws -> OpsSpawnResponse {
        throw HermesError.unreachable("离线桩")
    }

    func opsActionStatus(config: ServerConfig, name: String, lines: Int) async throws -> OpsActionStatus {
        throw HermesError.unreachable("离线桩")
    }

    func opsBackup(config: ServerConfig) async throws -> OpsSpawnResponse {
        throw HermesError.unreachable("离线桩")
    }

    func opsCheckpoints(config: ServerConfig) async throws -> CheckpointsResponse {
        throw HermesError.unreachable("离线桩")
    }

    func voiceConfig(config: ServerConfig) async throws -> VoiceConfigResponse {
        throw HermesError.unreachable("离线桩")
    }

    func speak(config: ServerConfig, text: String) async throws -> SpeakResponse {
        throw HermesError.unreachable("离线桩")
    }

    func issueEnrollmentCode(config: ServerConfig, apiKey: String) async throws -> EnrollmentIssue {
        throw HermesError.unreachable("离线桩")
    }

    func claimEnrollment(config: ServerConfig, code: String) async throws -> EnrollmentClaim {
        throw HermesError.unreachable("离线桩")
    }

    func registerPushToken(config: ServerConfig, body: PushTokenRegistrationBody) async throws -> PushTokenRegisteredResponse {
        throw HermesError.unreachable("离线桩")
    }

    func listGrants(config: ServerConfig, apiKey: String) async throws -> GrantsListResponse {
        throw HermesError.unreachable("离线桩")
    }

    func listApprovals(config: ServerConfig, apiKey: String) async throws -> ApprovalsListResponse {
        throw HermesError.unreachable("离线桩")
    }

    func routeProbe(config: ServerConfig, apiKey: String?, path: String) async -> RouteProbeResult? {
        nil
    }

    func revokeGrant(config: ServerConfig, apiKey: String, patternKey: String) async throws -> GrantRevocationReceipt {
        throw HermesError.unreachable("离线桩")
    }

    func pairingList(config: ServerConfig) async throws -> PairingListResponse {
        throw HermesError.unreachable("离线桩")
    }

    func pairingApprove(config: ServerConfig, platform: String, requestID: String) async throws -> PairingApproveReceipt {
        throw HermesError.unreachable("离线桩")
    }

    func pairingRevoke(config: ServerConfig, platform: String, userID: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func pairingClearPending(config: ServerConfig) async throws -> PairingClearPendingReceipt {
        throw HermesError.unreachable("离线桩")
    }
    func toolsets(config: ServerConfig, apiKey: String) async throws -> ToolsetsListResponse {
        throw HermesError.unreachable("离线桩")
    }

    func setToolsetEnabled(config: ServerConfig, apiKey: String, name: String, enabled: Bool) async throws -> ToolsetToggleReceipt {
        throw HermesError.unreachable("离线桩")
    }

    func toolsetConfig(config: ServerConfig, name: String) async throws -> ToolsetConfigPanel {
        throw HermesError.unreachable("离线桩")
    }

    func selectToolsetProvider(config: ServerConfig, name: String, provider: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func toolsetModels(config: ServerConfig, name: String) async throws -> ToolsetModelCatalog {
        throw HermesError.unreachable("离线桩")
    }

    func selectToolsetModel(config: ServerConfig, name: String, model: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func terminalBackends(config: ServerConfig) async throws -> TerminalBackends {
        throw HermesError.unreachable("离线桩")
    }

    func selectTerminalBackend(config: ServerConfig, backend: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func setReaction(config: ServerConfig, apiKey: String, sessionID: String, rowID: Int, emoji: String) async throws -> ReactionUpdate {
        throw HermesError.unreachable("离线桩")
    }

    func clearReaction(config: ServerConfig, apiKey: String, sessionID: String, rowID: Int) async throws -> ReactionUpdate {
        throw HermesError.unreachable("离线桩")
    }

    func elevenLabsVoices(config: ServerConfig) async throws -> ElevenLabsVoicesResponse {
        throw HermesError.unreachable("离线桩")
    }

    func files(config: ServerConfig, path: String?) async throws -> FilesListing {
        throw HermesError.unreachable("离线桩")
    }

    func deleteFile(config: ServerConfig, path: String, recursive: Bool) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func fileData(config: ServerConfig, path: String) async throws -> Data {
        throw HermesError.unreachable("离线桩")
    }

    func uploadFile(
        config: ServerConfig, path: String, dataURL: String, overwrite: Bool
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func uploadAttachment(
        config: ServerConfig, path: String, dataURL: String
    ) async throws -> ManagedFileUploadReceipt {
        throw HermesError.unreachable("离线桩")
    }

    func uploadAttachment(
        config: ServerConfig, path: String, dataURL: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> ManagedFileUploadReceipt {
        throw HermesError.unreachable("离线桩")
    }

    func makeDirectory(config: ServerConfig, path: String) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func systemStats(config: ServerConfig) async throws -> SystemStats {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanWorkflow(config: ServerConfig) async throws -> KanbanWorkflow {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanBoards(config: ServerConfig) async throws -> [String] {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanCreateBoard(config: ServerConfig) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanBoard(
        config: ServerConfig, board: String
    ) async throws -> KanbanBoardSnapshot {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanTaskDetail(
        config: ServerConfig, board: String, id: String
    ) async throws -> KanbanTaskDetail {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanCreateTask(
        config: ServerConfig, board: String, title: String, body: String,
        idempotencyKey: String
    ) async throws -> KanbanTask {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanDispatch(
        config: ServerConfig, board: String
    ) async throws -> KanbanDispatchReceipt {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanCompleteTask(config: ServerConfig, board: String, id: String,
                            result: String, summary: String) async throws {
        throw HermesError.unreachable("offline stub")
    }

    func kanbanPatchTaskStatus(
        config: ServerConfig, board: String, id: String, status: String
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanDeleteTask(
        config: ServerConfig, board: String, id: String
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanComment(
        config: ServerConfig, board: String, id: String, body: String
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanReclaimTask(
        config: ServerConfig, board: String, id: String
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }

    func kanbanTerminateRun(
        config: ServerConfig, board: String, runID: Int
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }
}

// MARK: - 高级能力面离线桩（目录计数客户端）（H8/H9/H11/H13，DESIGN §390）：
// 与本体同口径恒抛 unreachable；脚本化行为只活在
// ScriptedAdvancedClient，不许长进冻结桩本体。
extension ScriptedRunsClient {
    func delegationRouting(config: ServerConfig) async throws -> DelegationRouting {
        throw HermesError.unreachable("离线桩")
    }
    func setDelegationBackend(config: ServerConfig, backend: String) async throws {
        throw HermesError.unreachable("离线桩")
    }
    func setDelegationModelMap(config: ServerConfig, routes: [DelegationModelRoute], defaultRoute: String?) async throws {
        throw HermesError.unreachable("离线桩")
    }
    func setDelegationProfileRoutes(config: ServerConfig, routes: [DelegationProfileRoute], defaultRoute: String?) async throws {
        throw HermesError.unreachable("离线桩")
    }
    func moaConfig(config: ServerConfig) async throws -> MoaConfig {
        throw HermesError.unreachable("离线桩")
    }
    func setMoaConfig(config: ServerConfig, moa: MoaConfig) async throws -> MoaConfig {
        throw HermesError.unreachable("离线桩")
    }
    func auxiliaryTasks(config: ServerConfig) async throws -> AuxiliaryTasksResponse {
        throw HermesError.unreachable("离线桩")
    }
    func setModelAssignment(config: ServerConfig, scope: String, task: String?, provider: String, model: String, confirmExpensive: Bool) async throws -> ModelSetReceipt {
        throw HermesError.unreachable("离线桩")
    }
    func webhooksPage(config: ServerConfig) async throws -> WebhooksPage {
        throw HermesError.unreachable("离线桩")
    }
    func createWebhook(config: ServerConfig, input: WebhookCreateInput) async throws -> WebhookCreateReceipt {
        throw HermesError.unreachable("离线桩")
    }
    func deleteWebhook(config: ServerConfig, name: String) async throws {
        throw HermesError.unreachable("离线桩")
    }
    func setWebhookEnabled(config: ServerConfig, name: String, enabled: Bool) async throws {
        throw HermesError.unreachable("离线桩")
    }
    func enableWebhooks(config: ServerConfig) async throws -> WebhooksEnableReceipt {
        throw HermesError.unreachable("离线桩")
    }
    func curatorStatus(config: ServerConfig) async throws -> CuratorStatus {
        throw HermesError.unreachable("离线桩")
    }
    func setCuratorPaused(config: ServerConfig, paused: Bool) async throws {
        throw HermesError.unreachable("离线桩")
    }
    func runCurator(config: ServerConfig, profile: String?) async throws -> OpsSpawnResponse {
        throw HermesError.unreachable("离线桩")
    }
    func sessionStoreStats(config: ServerConfig) async throws -> SessionStoreStats {
        throw HermesError.unreachable("离线桩")
    }
    func opsHooks(config: ServerConfig) async throws -> OpsHooksPage {
        throw HermesError.unreachable("离线桩")
    }
    func kanbanDecompose(config: ServerConfig, board: String, id: String) async throws -> KanbanDecomposeReceipt {
        throw HermesError.unreachable("离线桩")
    }
}

// MARK: - 协议对齐补桩（2026-11-30 修过期单测批）
// resolveApproval（官方 Hermes 内联审批口）是协议后
// 加的要求、五桩同缺此一条致整目标编译不过。按各桩
// 既有口径恒抛 unreachable 只同步签名、不长行为
// （FailingHermesClient 的 C-13 冻结口径同守）。
extension ScriptedRunsClient {
    func resolveApproval(
        config: ServerConfig, apiKey: String,
        requestID: String, choice: String, reason: String?
    ) async throws {
        throw HermesError.unreachable("离线桩")
    }
}
