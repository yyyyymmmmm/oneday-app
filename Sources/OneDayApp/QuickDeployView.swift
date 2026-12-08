import Foundation
import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 探测能力、实时日志与执行结果模型

enum QuickDeployCapability: Equatable, Sendable {
    case unknown
    case disconnected
    /// `locked_root` 同时覆盖 `skills/` 与 `workspace/`：可全自动直写（含 references/），零 AI 介入
    case fullDirectWrite(skillsRoot: String, workspaceRoot: String)
    /// `locked_root` 仅覆盖工作区：工作区模板与定时任务可直写，技能需通过终端/天天收尾
    case workspaceOnlyDirectWrite(workspaceRoot: String)

    var statusPillText: String {
        switch self {
        case .unknown: return "正在探测服务器…"
        case .disconnected: return "未连接服务器"
        case .fullDirectWrite: return "支持全自动直写"
        case .workspaceOnlyDirectWrite: return "工作区直写 · 技能需终端收尾"
        }
    }

    var statusTone: SettingsStatusTone {
        switch self {
        case .unknown, .disconnected: return .neutral
        case .fullDirectWrite: return .healthy
        case .workspaceOnlyDirectWrite: return .warning
        }
    }

    var workspaceRoot: String? {
        switch self {
        case .fullDirectWrite(_, let ws), .workspaceOnlyDirectWrite(let ws):
            return ws
        case .unknown, .disconnected:
            return nil
        }
    }
}

enum QuickDeployStepID: String, CaseIterable, Identifiable, Sendable {
    case prepare
    case skills
    case templates
    case cron
    case config

    var id: String { rawValue }

    var title: String {
        switch self {
        case .prepare: return "目录校验"
        case .skills: return "技能包"
        case .templates: return "提示词与模板"
        case .cron: return "定时任务"
        case .config: return "服务器配置"
        }
    }
}

enum QuickDeployStepState: Equatable, Sendable {
    case idle
    case running(detail: String)
    case succeeded(summary: String)
    case warning(summary: String)
    case failed(message: String)
    case skipped(reason: String)

    var symbolName: String {
        switch self {
        case .idle: return "circle.dashed"
        case .running: return "arrow.triangle.2.circlepath"
        case .succeeded: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.circle.fill"
        case .skipped: return "minus.circle"
        }
    }

    var tint: Color {
        switch self {
        case .idle, .skipped: return DesignTokens.tertiaryText
        case .running: return DesignTokens.accent
        case .succeeded: return DesignTokens.success
        case .warning: return DesignTokens.warning
        case .failed: return DesignTokens.danger
        }
    }
}

/// 逐条实时部署日志项（供自动滚动明细列表消费）
struct QuickDeployLogEntry: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case succeeded(String)
        case skipped(String)
        case failed(String)
    }

    let id = UUID()
    let category: String
    let name: String
    let status: Status

    var isFailure: Bool {
        if case .failed = status { return true }
        return false
    }
}

/// 诚实三态部署终局（绝不把失败/部分失败包装成成功）
enum QuickDeployRunOutcome: Equatable, Sendable {
    case idle
    case running
    case allSucceeded
    case partialFailure
    case allFailed
}

struct QuickDeployProbeSnapshot: Equatable, Sendable {
    /// 服务端当前已识别到的套件技能数（按全量套件匹配）
    let installedKitSkillCount: Int
    /// 服务端当前已识别到的核心技能数
    let installedCoreSkillCount: Int
    let totalCoreSkillCount: Int
    let totalAllSkillCount: Int

    /// 核心提示词与人格文件（SYSTEM_PROMPT / SOUL / AGENTS / IDENTITY）
    let installedPromptCount: Int
    let totalPromptCount: Int

    /// 其余工作区模板文件
    let installedWorkspaceTemplateCount: Int
    let totalWorkspaceTemplateCount: Int

    /// 定时任务预设
    let installedCronCount: Int
    let totalCronCount: Int

    let existingTemplatePaths: Set<String>
    let existingCronNames: Set<String>

    var missingTemplateCount: Int {
        max(0, (totalPromptCount + totalWorkspaceTemplateCount) - (installedPromptCount + installedWorkspaceTemplateCount))
    }

    var totalTemplateCount: Int {
        totalPromptCount + totalWorkspaceTemplateCount
    }

    var missingCronCount: Int {
        max(0, totalCronCount - installedCronCount)
    }

    func targetSkillCount(for mode: QuickDeployInstallMode) -> Int {
        mode == .core ? totalCoreSkillCount : totalAllSkillCount
    }

    func installedSkillCount(for mode: QuickDeployInstallMode) -> Int {
        mode == .core ? installedCoreSkillCount : installedKitSkillCount
    }

    func isFullyDeployed(for mode: QuickDeployInstallMode) -> Bool {
        installedSkillCount(for: mode) >= targetSkillCount(for: mode)
            && missingTemplateCount == 0
            && missingCronCount == 0
    }
}

// MARK: - 快速部署状态机（100% 走官方原生 API + 实时滚动日志 + 严格真实判定）

private extension AppState {
    func performDeploymentOperation<T>(target: ServerConfig?, _ operation: (HermesClientProtocol, ServerConfig) async throws -> T) async throws -> T {
        guard let target, config == target else { throw CancellationError() }
        return try await performAdmin(operation)
    }
}

@MainActor
@Observable
final class QuickDeployStore {
    static let promptRelativePaths: Set<String> = [
        "SYSTEM_PROMPT.md", "SOUL.md", "AGENTS.md", "IDENTITY.md",
    ]

    private(set) var package: QuickDeployKitPackage?
    private(set) var isCustomPackage = false
    private(set) var loadError: String?

    var installMode: QuickDeployInstallMode = .core
    var includeSkills = true
    var includeTemplates = true
    var includeCron = true
    /// 公网域名选填（写 dashboard.public_url）：用 Notion 等 OAuth 连接器才需要，
    /// 不填则不写，并在部署报告里明示未设的后果。
    var publicDomain: String = ""

    /// 部署指纹标记（.oneday-kit-managed.json）：部署开始时回读，
    /// 模板/配置步骤据它走三档覆盖，结束时回写。
    private(set) var managedMarker = QuickDeployManagedMarker()
    private var markerDirty = false
    /// 「用户改过、部署没敢动」的待确认项：部署结束后弹窗一次问完。
    private(set) var pendingChanges: [QuickDeployPendingChange] = []
    /// 待确认项的现值哈希（id → SHA-256），落「保留我的」指纹时用。
    private var pendingCurrentHashes: [String: String] = [:]
    /// 本轮解析出的托管配置项（待确认项被批准覆盖时按 keyPath 取新值）。
    private var lastConfigItems: [QuickDeployConfigItem] = []

    private var probedConfig: ServerConfig?
    private var deploymentConfig: ServerConfig?
    @TaskLocal private static var targetConfig: ServerConfig?

    private(set) var capability: QuickDeployCapability = .unknown
    private(set) var isProbing = false
    private(set) var probeSnapshot: QuickDeployProbeSnapshot?

    private(set) var isDeploying = false
    private(set) var hasCompletedRun = false
    private(set) var progressFraction: Double = 0
    private(set) var currentProgressLabel: String = ""
    private(set) var stepStates: [QuickDeployStepID: QuickDeployStepState] = [:]
    private(set) var logs: [QuickDeployLogEntry] = []
    private(set) var succeededCount = 0
    private(set) var skippedCount = 0
    private(set) var failedCount = 0
    private(set) var uploadedFallbackZipPath: String?
    private(set) var notice: String?

    var canDeploy: Bool {
        guard package != nil, !isDeploying else { return false }
        guard includeSkills || includeTemplates || includeCron else { return false }
        if case .disconnected = capability { return false }
        return true
    }

    var hasAnyStepError: Bool {
        stepStates.values.contains {
            switch $0 {
            case .failed, .warning: return true
            default: return false
            }
        }
    }

    var runOutcome: QuickDeployRunOutcome {
        if isDeploying { return .running }
        guard hasCompletedRun else { return .idle }
        return completedOutcome
    }

    private var completedOutcome: QuickDeployRunOutcome {
        if failedCount == 0 && !hasAnyStepError {
            return .allSucceeded
        }
        if succeededCount > 0 || skippedCount > 0 {
            return .partialFailure
        }
        return .allFailed
    }

    var needsTerminalFallback: Bool {
        uploadedFallbackZipPath != nil
    }

    var failedLogs: [QuickDeployLogEntry] {
        logs.filter(\.isFailure)
    }

    // MARK: - 加载内置包 / 自定义 ZIP

    func loadBundledPackageIfNeeded() {
        guard package == nil else { return }
        loadBundledPackage()
    }

    func loadBundledPackage() {
        guard !isDeploying else { return }
        loadError = nil
        guard let url = Bundle.main.url(
            forResource: QuickDeployKitPackage.bundledResourceName,
            withExtension: "zip"
        ) else {
            loadError = QuickDeployKitError.bundledKitMissing.localizedDescription
            return
        }
        do {
            let data = try Data(contentsOf: url)
            package = try QuickDeployKitPackage.parse(
                archiveData: data,
                sourceName: "天天官方配置包"
            )
            isCustomPackage = false
            pendingChanges = []
            deploymentConfig = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    func importCustomZip(from url: URL) {
        guard !isDeploying else { return }
        loadError = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            let parsed = try QuickDeployKitPackage.parse(
                archiveData: data,
                sourceName: url.lastPathComponent
            )
            package = parsed
            pendingChanges = []
            deploymentConfig = nil
            isCustomPackage = true
            hasCompletedRun = false
            stepStates = [:]
            logs = []
            succeededCount = 0
            skippedCount = 0
            failedCount = 0
            uploadedFallbackZipPath = nil
            notice = "已导入配置包：\(url.lastPathComponent)（\(parsed.skills.count) 本技能）"
            Haptics.success()
        } catch {
            loadError = error.localizedDescription
            Haptics.error()
        }
    }

    // MARK: - 服务器权限与实时资产盘点

    func probe(appState: AppState) async {
        let config = Self.targetConfig ?? appState.config
        guard config == appState.config else { return }
        await Self.$targetConfig.withValue(config) { await probeTarget(appState: appState) }
    }

    private func probeTarget(appState: AppState) async {
        probedConfig = Self.targetConfig
        loadBundledPackageIfNeeded()
        guard appState.phase == .connected, !appState.isDemo else {
            capability = .disconnected
            probeSnapshot = nil
            return
        }
        isProbing = true
        defer { isProbing = false }

        do {
            let rootListing = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.files(config: config, path: nil)
            }
            let dataRoot = HermesWorkspaceRoot.dataRoot(from: rootListing)
            let workspaceCandidate = dataRoot.isEmpty ? "workspace" : "\(dataRoot)/workspace"
            let workspaceListing = try? await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.files(config: config, path: workspaceCandidate)
            }
            let resolvedWorkspace = HermesWorkspaceRoot.resolve(
                dataRootListing: rootListing,
                workspaceListing: workspaceListing
            )

            let skillsCandidate = dataRoot.isEmpty ? "skills" : "\(dataRoot)/skills"
            let skillsListing = try? await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.files(config: config, path: skillsCandidate)
            }

            if skillsListing != nil || (!dataRoot.isEmpty && dataRoot != resolvedWorkspace) {
                capability = .fullDirectWrite(
                    skillsRoot: skillsCandidate,
                    workspaceRoot: resolvedWorkspace
                )
            } else {
                capability = .workspaceOnlyDirectWrite(workspaceRoot: resolvedWorkspace)
            }

            async let existingSkillsTask = try? appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.skills(config: config)
            }
            async let existingJobsTask = try? appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.cronJobs(config: config)
            }
            guard let existingSkills = await existingSkillsTask, let existingJobs = await existingJobsTask else {
                if Self.targetConfig == appState.config { probeSnapshot = nil }
                return
            }

            let kit = package
            let allSkillNames = Set((kit?.skills ?? []).map { $0.displayName.lowercased() })
            let allFolderNames = Set((kit?.skills ?? []).map { $0.folderName.lowercased() })
            let coreSkillNames = Set((kit?.coreSkills ?? []).map { $0.displayName.lowercased() })
            let coreFolderNames = Set((kit?.coreSkills ?? []).map { $0.folderName.lowercased() })

            let installedKitCount = existingSkills.filter { item in
                let lower = item.name.lowercased()
                return allSkillNames.contains(lower) || allFolderNames.contains(lower)
            }.count
            let installedCoreCount = existingSkills.filter { item in
                let lower = item.name.lowercased()
                return coreSkillNames.contains(lower) || coreFolderNames.contains(lower)
            }.count

            let templates = kit?.templateFiles ?? []
            var existingTemplates = Set<String>()
            for tpl in templates {
                let targetPath = Self.joinPath(resolvedWorkspace, tpl.relativePath)
                do {
                    if try await existingFile(at: targetPath, appState: appState) != nil {
                        existingTemplates.insert(tpl.relativePath)
                    }
                } catch {
                    if Self.targetConfig == appState.config { probeSnapshot = nil }
                    return
                }
            }

            let promptFiles = templates.filter { Self.promptRelativePaths.contains($0.relativePath) }
            let workspaceOnlyTemplates = templates.filter { !Self.promptRelativePaths.contains($0.relativePath) }
            let installedPrompts = promptFiles.filter { existingTemplates.contains($0.relativePath) }.count
            let installedWorkspaceTpl = workspaceOnlyTemplates.filter { existingTemplates.contains($0.relativePath) }.count

            let existingJobNames = Set(existingJobs.compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) })
            let presets = kit?.cronPresets ?? []
            let installedCron = presets.filter { Self.matchesExistingCron($0, existingJobs: existingJobs) }.count

            guard Self.targetConfig == appState.config else { return }
            probeSnapshot = QuickDeployProbeSnapshot(
                installedKitSkillCount: installedKitCount,
                installedCoreSkillCount: installedCoreCount,
                totalCoreSkillCount: kit?.coreSkills.count ?? 16,
                totalAllSkillCount: kit?.skills.count ?? 62,
                installedPromptCount: installedPrompts,
                totalPromptCount: promptFiles.count,
                installedWorkspaceTemplateCount: installedWorkspaceTpl,
                totalWorkspaceTemplateCount: workspaceOnlyTemplates.count,
                installedCronCount: installedCron,
                totalCronCount: presets.count,
                existingTemplatePaths: existingTemplates,
                existingCronNames: existingJobNames
            )
        } catch {
            guard Self.targetConfig == appState.config else { return }
            probeSnapshot = nil
            capability = .disconnected
        }
    }

    // MARK: - 一键部署流水线（逐项实时滚动日志 + 诚实三态校验）

    func deploy(appState: AppState) async {
        await Self.$targetConfig.withValue(appState.config) { await deployTarget(appState: appState) }
    }

    private func deployTarget(appState: AppState) async {
        guard let kit = package, !isDeploying else { return }
        if appState.isDemo {
            notice = "演示模式下无法写入真实服务器，请连接你的 Hermes 服务器后再部署。"
            return
        }

        deploymentConfig = Self.targetConfig
        if probedConfig != deploymentConfig { capability = .unknown }
        isDeploying = true
        hasCompletedRun = false
        logs = []
        succeededCount = 0
        skippedCount = 0
        failedCount = 0
        pendingChanges = []
        pendingCurrentHashes = [:]
        lastConfigItems = []
        uploadedFallbackZipPath = nil
        progressFraction = 0.04
        currentProgressLabel = "正在初始化部署环境…"
        for step in QuickDeployStepID.allCases {
            stepStates[step] = .idle
        }
        Haptics.impact(.medium)

        defer {
            isDeploying = false
            hasCompletedRun = true
        }

        if case .unknown = capability {
            await probe(appState: appState)
        }

        guard let workspaceRoot = capability.workspaceRoot else {
            stepStates[.prepare] = .failed(message: "未检测到已连接的 Hermes 服务器")
            recordLog(category: "环境", name: "连接状态校验", status: .failed("服务器未连接"))
            Haptics.error()
            return
        }

        // Step 1: 准备目录结构
        stepStates[.prepare] = .running(detail: "正在校验工作区目录…")
        let baseDirs = [
            "memory", "memory/people", "memory/scenes",
            "goals", "ideas", "briefings", "deliverables", "skills-library",
        ]
        for dir in baseDirs {
            let full = Self.joinPath(workspaceRoot, dir)
            do {
                try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.makeDirectory(config: config, path: full)
                }
            } catch {
                let message = (error as? HermesError)?.userMessage ?? error.localizedDescription
                stepStates[.prepare] = .failed(message: "\(dir)：\(message)")
                recordLog(category: "目录", name: dir, status: .failed(message))
                Haptics.error()
                return
            }
        }
        stepStates[.prepare] = .succeeded(summary: "工作区目录已就绪")
        recordLog(category: "目录", name: "工作区基础目录（8 个）", status: .succeeded("就绪"))
        progressFraction = 0.12

        // 回读部署指纹标记：模板与配置两步的三档覆盖都以它为准
        guard await loadManagedMarker(workspaceRoot: workspaceRoot, appState: appState) else { return }

        // Step 2: 部署中文技能包
        if includeSkills {
            await deploySkillsStep(kit: kit, workspaceRoot: workspaceRoot, appState: appState)
        } else {
            stepStates[.skills] = .skipped(reason: "未勾选")
        }
        progressFraction = 0.68

        // Step 3: 初始化系统提示词、人格与工作区模板
        if includeTemplates {
            await deployTemplatesStep(kit: kit, workspaceRoot: workspaceRoot, appState: appState)
        } else {
            stepStates[.templates] = .skipped(reason: "未勾选")
        }
        progressFraction = 0.86

        // Step 4: 创建中文定时任务（按名称与关键词去重）
        if includeCron {
            await deployCronStep(kit: kit, appState: appState)
        } else {
            stepStates[.cron] = .skipped(reason: "未勾选")
        }
        progressFraction = 0.92

        // Step 5: 写服务器配置（底座提示词/编程段/平台提示/公网地址，三档覆盖）
        if includeTemplates {
            await deployConfigStep(kit: kit, appState: appState)
        } else {
            stepStates[.config] = .skipped(reason: "未勾选")
        }

        // 回写部署指纹标记（本轮写入/收编/保留的哈希落盘，下轮据此分档）
        await saveManagedMarkerIfNeeded(workspaceRoot: workspaceRoot, kit: kit, appState: appState)

        progressFraction = 1.0
        currentProgressLabel = "正在回读服务器最新资产数…"

        await probe(appState: appState)
        currentProgressLabel = "校验完成"

        if !pendingChanges.isEmpty && failedCount == 0 {
            notice = "部署完成，另有 \(pendingChanges.count) 项你改过的内容待确认，请在弹窗里逐项决定。"
            Haptics.success()
            return
        }

        switch completedOutcome {
        case .allSucceeded:
            notice = "部署完成：成功 \(succeededCount) 项，跳过 \(skippedCount) 项，0 失败。"
            Haptics.success()
        case .partialFailure:
            notice = "部署部分完成：成功 \(succeededCount) 项，失败 \(failedCount) 项，请查看下方日志明细。"
            Haptics.error()
        case .allFailed:
            notice = "部署失败：共 \(failedCount) 项写入失败，请检查服务器权限与网络。"
            Haptics.error()
        default:
            break
        }
    }

    private func recordLog(
        category: String,
        name: String,
        status: QuickDeployLogEntry.Status
    ) {
        switch status {
        case .succeeded: succeededCount += 1
        case .skipped: skippedCount += 1
        case .failed: failedCount += 1
        }
        logs.append(QuickDeployLogEntry(category: category, name: name, status: status))
    }

    private func deploySkillsStep(
        kit: QuickDeployKitPackage,
        workspaceRoot: String,
        appState: AppState
    ) async {
        let activeSkills: [QuickDeploySkillBundle]
        let librarySkills: [QuickDeploySkillBundle]
        switch installMode {
        case .core:
            activeSkills = kit.coreSkills
            librarySkills = kit.librarySkills
        case .full:
            activeSkills = kit.skills
            librarySkills = []
        }

        switch capability {
        case .fullDirectWrite(let skillsRoot, _):
            _ = try? await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.makeDirectory(config: config, path: skillsRoot)
            }

            let totalSkills = activeSkills.count + librarySkills.count
            var processedSkills = 0
            var succeededSkills = 0
            var failedSkills = 0

            func uploadSkillGroup(
                _ group: [QuickDeploySkillBundle],
                destinationRoot: String,
                tag: String
            ) async {
                for skill in group {
                    let skillDir = Self.joinPath(destinationRoot, skill.folderName)
                    _ = try? await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                        try await client.makeDirectory(config: config, path: skillDir)
                    }
                    var firstError: String?
                    for file in skill.files {
                        if file.relativePath.contains("/") {
                            let parentRel = (file.relativePath as NSString).deletingLastPathComponent
                            let parentFull = Self.joinPath(skillDir, parentRel)
                            _ = try? await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                                try await client.makeDirectory(config: config, path: parentFull)
                            }
                        }
                        let fileFull = Self.joinPath(skillDir, file.relativePath)
                        let dataURL = Self.makeDataURL(data: file.data, path: file.relativePath)
                        do {
                            try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                                try await client.uploadFile(
                                    config: config,
                                    path: fileFull,
                                    dataURL: dataURL,
                                    overwrite: true
                                )
                            }
                        } catch {
                            if firstError == nil {
                                firstError = (error as? HermesError)?.userMessage ?? error.localizedDescription
                            }
                        }
                    }

                    processedSkills += 1
                    let ratio = totalSkills > 0 ? Double(processedSkills) / Double(totalSkills) : 1
                    progressFraction = 0.12 + ratio * 0.54
                    currentProgressLabel = "\(tag) \(skill.displayName)（\(processedSkills)/\(totalSkills)）"
                    stepStates[.skills] = .running(detail: currentProgressLabel)

                    if let err = firstError {
                        failedSkills += 1
                        recordLog(category: tag, name: skill.displayName, status: .failed(err))
                    } else {
                        succeededSkills += 1
                        recordLog(category: tag, name: skill.displayName, status: .succeeded("\(skill.files.count) 文件"))
                    }
                }
            }

            await uploadSkillGroup(activeSkills, destinationRoot: skillsRoot, tag: "常驻技能")
            if !librarySkills.isEmpty {
                let libRoot = Self.joinPath(workspaceRoot, "skills-library")
                await uploadSkillGroup(librarySkills, destinationRoot: libRoot, tag: "技能库")
            }

            guard let verifiedSkills = try? await appState.performDeploymentOperation(target: Self.targetConfig, { client, config in
                try await client.skills(config: config)
            }) else {
                stepStates[.skills] = .warning(summary: "写入成功 \(succeededSkills) 本，失败 \(failedSkills) 本；服务端识别情况尚未确认")
                return
            }
            let activeNames = Set(activeSkills.map { $0.displayName.lowercased() })
            let activeFolders = Set(activeSkills.map { $0.folderName.lowercased() })
            let verifiedCount = verifiedSkills.filter {
                activeNames.contains($0.name.lowercased()) || activeFolders.contains($0.name.lowercased())
            }.count

            if failedSkills == 0 && verifiedCount < activeSkills.count {
                stepStates[.skills] = .warning(summary: "已写入 \(succeededSkills) 本，服务端目前识别 \(verifiedCount)/\(activeSkills.count) 本常驻技能")
            } else if failedSkills == 0 {
                stepStates[.skills] = .succeeded(
                    summary: "成功 \(succeededSkills) 本（服务端实测识别 \(verifiedCount) 本）"
                )
            } else if succeededSkills == 0 {
                stepStates[.skills] = .failed(
                    message: "全部 \(failedSkills) 本技能写入失败"
                )
            } else {
                stepStates[.skills] = .warning(
                    summary: "成功 \(succeededSkills) 本，失败 \(failedSkills) 本（实测识别 \(verifiedCount) 本）"
                )
            }

        case .workspaceOnlyDirectWrite:
            let zipPath = Self.joinPath(workspaceRoot, "\(QuickDeployKitPackage.bundledResourceName).zip")
            stepStates[.skills] = .running(detail: "正在上传配置包至工作区以供终端解压…")
            let dataURL = "data:application/zip;base64," + kit.archiveData.base64EncodedString()
            do {
                try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.uploadFile(
                        config: config,
                        path: zipPath,
                        dataURL: dataURL,
                        overwrite: true
                    )
                }
                uploadedFallbackZipPath = zipPath
                stepStates[.skills] = .warning(
                    summary: "已上传至工作区，因目录隔离需通过下方终端或天天完成技能解压"
                )
                recordLog(category: "技能包", name: "压缩包已上传至工作区", status: .skipped("待终端解压"))
            } catch {
                let msg = (error as? HermesError)?.userMessage ?? error.localizedDescription
                stepStates[.skills] = .failed(message: "上传配置包失败：\(msg)")
                recordLog(category: "技能包", name: "上传配置包", status: .failed(msg))
            }

        case .unknown, .disconnected:
            stepStates[.skills] = .failed(message: "服务器未连接")
            recordLog(category: "技能包", name: "技能部署", status: .failed("服务器未连接"))
        }
    }

    // MARK: - 部署指纹标记（回读/回写）

    private func loadManagedMarker(workspaceRoot: String, appState: AppState) async -> Bool {
        let path = Self.joinPath(workspaceRoot, QuickDeployManagedMarker.fileName)
        do {
            if let data = try await existingFile(at: path, appState: appState) {
                guard let marker = QuickDeployManagedMarker.decoded(from: data) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                managedMarker = marker
            } else {
                managedMarker = QuickDeployManagedMarker()
            }
            markerDirty = false
            return true
        } catch {
            let message = (error as? HermesError)?.userMessage ?? error.localizedDescription
            stepStates[.prepare] = .failed(message: message)
            recordLog(category: "配置", name: "部署指纹标记", status: .failed(message))
            return false
        }
    }

    private func saveManagedMarkerIfNeeded(
        workspaceRoot: String,
        kit: QuickDeployKitPackage,
        appState: AppState
    ) async {
        guard markerDirty else { return }
        managedMarker.kitVersion = kit.versionLabel
        guard let data = try? managedMarker.encodedData() else { return }
        let path = Self.joinPath(workspaceRoot, QuickDeployManagedMarker.fileName)
        let dataURL = "data:application/json;base64," + data.base64EncodedString()
        do {
            try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.uploadFile(
                    config: config,
                    path: path,
                    dataURL: dataURL,
                    overwrite: true
                )
            }
            markerDirty = false
        } catch {
            recordLog(
                category: "配置",
                name: "部署指纹标记",
                status: .failed("写入失败，下次部署会重新确认变更项")
            )
        }
    }

    /// 单份模板文件的实际落盘：建父目录 → 提示词文件先备份旧版（.stock-日期）→
    /// 写入工作区 → SOUL/SYSTEM_PROMPT 再镜像一份到 Hermes 家目录（同名旧版同样先备份）。
    /// 三档写分支与待确认批准共用这一条路，避免两处口径漂移。
    private func writeTemplateFile(
        tpl: QuickDeployTemplateFile,
        workspaceRoot: String,
        existingData: Data?,
        appState: AppState
    ) async -> Bool {
        let isPrompt = Self.promptRelativePaths.contains(tpl.relativePath)
        let targetPath = Self.joinPath(workspaceRoot, tpl.relativePath)

        let hermesHomeRoot: String? = {
            if case .fullDirectWrite(let skillsRoot, _) = capability {
                let parent = (skillsRoot as NSString).deletingLastPathComponent
                return parent == "." ? "" : parent
            }
            return nil
        }()
        let stockFormatter = DateFormatter()
        stockFormatter.dateFormat = "yyyyMMdd"
        let stockSuffix = ".stock-\(stockFormatter.string(from: Date()))"

        do {
            if tpl.relativePath.contains("/") {
                let parent = (tpl.relativePath as NSString).deletingLastPathComponent
                _ = try? await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.makeDirectory(
                        config: config,
                        path: Self.joinPath(workspaceRoot, parent)
                    )
                }
            }
            if let existingData, isPrompt {
                let backupURL = Self.makeDataURL(data: existingData, path: tpl.relativePath)
                try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.uploadFile(
                        config: config,
                        path: targetPath + stockSuffix,
                        dataURL: backupURL,
                        overwrite: true
                    )
                }
            }
            let dataURL = Self.makeDataURL(data: tpl.data, path: tpl.relativePath)
            if let homeRoot = hermesHomeRoot,
               (tpl.relativePath == "SOUL.md" || tpl.relativePath == "SYSTEM_PROMPT.md") {
                let homeTarget = Self.joinPath(homeRoot, tpl.relativePath)
                if homeTarget != targetPath {
                    let homeOld = try await existingFile(at: homeTarget, appState: appState)
                    if let homeOld, homeOld != tpl.data {
                        let homeBackup = Self.makeDataURL(data: homeOld, path: tpl.relativePath)
                        try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                            try await client.uploadFile(
                                config: config,
                                path: homeTarget + stockSuffix,
                                dataURL: homeBackup,
                                overwrite: true
                            )
                        }
                    }
                    if homeOld != tpl.data {
                        try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                            try await client.uploadFile(
                                config: config,
                                path: homeTarget,
                                dataURL: dataURL,
                                overwrite: homeOld != nil
                            )
                        }
                    }
                }
            }
            try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.uploadFile(
                    config: config,
                    path: targetPath,
                    dataURL: dataURL,
                    overwrite: existingData != nil
                )
            }
            return true
        } catch {
            return false
        }
    }

    private func existingFile(at path: String, appState: AppState) async throws -> Data? {
        do {
            return try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.fileData(config: config, path: path)
            }
        } catch HermesError.unexpectedStatus(_, 404) {
            return nil
        }
    }

    private func deployTemplatesStep(
        kit: QuickDeployKitPackage,
        workspaceRoot: String,
        appState: AppState
    ) async {
        var created = 0
        var upgraded = 0
        var alreadyCurrent = 0
        var pending = 0
        var failed = 0
        let total = kit.templateFiles.count

        for (idx, tpl) in kit.templateFiles.enumerated() {
            let isPrompt = Self.promptRelativePaths.contains(tpl.relativePath)
            let categoryTag = isPrompt ? "提示词" : "模板"
            currentProgressLabel = "写入\(categoryTag) \(tpl.relativePath)（\(idx + 1)/\(total)）"
            stepStates[.templates] = .running(detail: currentProgressLabel)
            let targetPath = Self.joinPath(workspaceRoot, tpl.relativePath)

            let existingData: Data?
            do {
                existingData = try await existingFile(at: targetPath, appState: appState)
            } catch {
                failed += 1
                let message = (error as? HermesError)?.userMessage ?? error.localizedDescription
                recordLog(category: categoryTag, name: tpl.relativePath, status: .failed(message))
                continue
            }
            let newHash = QuickDeployTierPlanner.sha256Hex(data: tpl.data)
            let currentHash = existingData.map { QuickDeployTierPlanner.sha256Hex(data: $0) }
            let decision = QuickDeployTierPlanner.decide(
                currentHash: currentHash,
                entry: managedMarker.files[tpl.relativePath],
                newHash: newHash
            )

            switch decision {
            case .alreadyCurrent:
                // 收编指纹：现值已是新版但标记没记，补记以便下次能静默升级
                managedMarker.files[tpl.relativePath] = QuickDeployManagedMarker.Entry(
                    writtenHash: newHash
                )
                markerDirty = true
                alreadyCurrent += 1
                recordLog(category: categoryTag, name: tpl.relativePath, status: .skipped("已是最新"))

            case .needsUserDecision:
                pending += 1
                let change = QuickDeployPendingChange(
                    target: .templateFile(relativePath: tpl.relativePath),
                    label: tpl.relativePath,
                    currentPreview: QuickDeployPendingChange.preview(
                        of: existingData.flatMap { String(data: $0, encoding: .utf8) }
                            ?? "（非文本内容，无法预览）"
                    ),
                    newPreview: QuickDeployPendingChange.preview(
                        of: String(data: tpl.data, encoding: .utf8) ?? "（非文本内容，无法预览）"
                    ),
                    newHash: newHash
                )
                pendingChanges.append(change)
                if let currentHash {
                    pendingCurrentHashes[change.id] = currentHash
                }
                recordLog(category: categoryTag, name: tpl.relativePath, status: .skipped("你改过，待确认"))

            case .fillMissing, .silentUpgrade:
                let ok = await writeTemplateFile(
                    tpl: tpl,
                    workspaceRoot: workspaceRoot,
                    existingData: existingData,
                    appState: appState
                )
                if ok {
                    managedMarker.files[tpl.relativePath] = QuickDeployManagedMarker.Entry(
                        writtenHash: newHash
                    )
                    markerDirty = true
                    if decision == .fillMissing {
                        created += 1
                        recordLog(category: categoryTag, name: tpl.relativePath, status: .succeeded("新建"))
                    } else {
                        upgraded += 1
                        recordLog(
                            category: categoryTag,
                            name: tpl.relativePath,
                            status: .succeeded(isPrompt ? "已更新（旧版已备份）" : "已更新")
                        )
                    }
                } else {
                    failed += 1
                    recordLog(category: categoryTag, name: tpl.relativePath, status: .failed("写入失败"))
                }
            }
            progressFraction = 0.68 + Double(idx + 1) / Double(max(1, total)) * 0.16
        }

        let summary = "新建 \(created) · 升级 \(upgraded) · 已最新 \(alreadyCurrent)"
            + (pending > 0 ? " · 待确认 \(pending)" : "")
            + (failed > 0 ? " · 失败 \(failed)" : "")
        if failed > 0 && created + upgraded + alreadyCurrent + pending == 0 {
            stepStates[.templates] = .failed(message: "全部 \(failed) 份文件写入失败")
        } else if pending > 0 || failed > 0 {
            stepStates[.templates] = .warning(summary: summary)
        } else {
            stepStates[.templates] = .succeeded(summary: summary)
        }
    }

    private func deployCronStep(
        kit: QuickDeployKitPackage,
        appState: AppState
    ) async {
        stepStates[.cron] = .running(detail: "正在检查现有定时任务…")
        var existingJobs: [CronJob]
        do {
            existingJobs = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.cronJobs(config: config)
            }
        } catch {
            let message = (error as? HermesError)?.userMessage ?? error.localizedDescription
            stepStates[.cron] = .failed(message: message)
            recordLog(category: "定时", name: "检查现有定时任务", status: .failed(message))
            return
        }

        var created = 0
        var skipped = 0
        var failed = 0

        for (idx, preset) in kit.cronPresets.enumerated() {
            currentProgressLabel = "配置定时任务 \(preset.name)（\(idx + 1)/\(kit.cronPresets.count)）"
            stepStates[.cron] = .running(detail: currentProgressLabel)

            if Self.matchesExistingCron(preset, existingJobs: existingJobs) {
                skipped += 1
                recordLog(category: "定时", name: preset.name, status: .skipped("已存在"))
                continue
            }

            do {
                let (job, sourceConfig) = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    let job = try await client.createCronJob(
                        config: config,
                        name: preset.name,
                        prompt: preset.prompt,
                        schedule: preset.schedule,
                        deliver: "local"
                    )
                    return (job, config)
                }
                existingJobs.append(job)
                if !isCustomPackage { appState.sharedCronStore().noteOfficialDeployment(jobID: job.id, config: sourceConfig) }
                created += 1
                recordLog(category: "定时", name: preset.name, status: .succeeded("已创建"))
            } catch {
                failed += 1
                let msg = (error as? HermesError)?.userMessage ?? error.localizedDescription
                recordLog(category: "定时", name: preset.name, status: .failed(msg))
            }
        }

        if failed == 0 {
            stepStates[.cron] = .succeeded(summary: "新建 \(created) · 复用 \(skipped)")
        } else if created + skipped == 0 {
            stepStates[.cron] = .failed(message: "全部 \(failed) 条定时任务创建失败")
        } else {
            stepStates[.cron] = .warning(summary: "新建 \(created) · 复用 \(skipped) · 失败 \(failed)")
        }
    }

    // MARK: - 写服务器配置（底座提示词等，三档覆盖＋回读验证）

    private func deployConfigStep(
        kit: QuickDeployKitPackage,
        appState: AppState
    ) async {
        stepStates[.config] = .running(detail: "正在读取服务器配置…")

        var items: [QuickDeployConfigItem] = []
        if let manifest = kit.deployConfig {
            let systemPrompt = kit.templateFiles
                .first { $0.relativePath == manifest.systemPromptTemplatePath }
                .flatMap { String(data: $0.data, encoding: .utf8) }
            items = manifest.resolvedItems(systemPromptContent: systemPrompt)
        }
        let domain = QuickDeployConfigAccess.normalizedPublicURL(publicDomain)
        if let domain {
            items.append(QuickDeployConfigItem(
                keyPath: "dashboard.public_url",
                label: "公网地址",
                newValue: domain
            ))
        }
        lastConfigItems = items

        guard !items.isEmpty else {
            stepStates[.config] = .skipped(
                reason: kit.deployConfig == nil ? "包内无写配置清单" : "无可写配置项"
            )
            return
        }

        var raw: [String: JSONValue]
        do {
            raw = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.rawConfig(config: config)
            }
        } catch {
            let msg = (error as? HermesError)?.userMessage ?? error.localizedDescription
            stepStates[.config] = .failed(message: "读取服务器配置失败：\(msg)")
            for item in items {
                recordLog(category: "配置", name: item.label, status: .failed(msg))
            }
            return
        }

        var staged: [QuickDeployConfigItem] = []
        var written = 0
        var already = 0
        var pending = 0
        var failedItems = 0

        for item in items {
            currentProgressLabel = "写入配置 \(item.label)"
            stepStates[.config] = .running(detail: currentProgressLabel)
            let value = QuickDeployConfigAccess.value(in: raw, keyPath: item.keyPath)
            if let value, value != .null, value.stringValue == nil {
                failedItems += 1
                recordLog(category: "配置", name: item.label, status: .failed("服务器配置类型与部署包不一致，已保留原值"))
                continue
            }
            let current = value?.stringValue
            let newHash = QuickDeployTierPlanner.sha256Hex(string: item.newValue)
            let decision = QuickDeployTierPlanner.decide(
                currentHash: current.map { QuickDeployTierPlanner.sha256Hex(string: $0) },
                entry: managedMarker.config[item.keyPath],
                newHash: newHash
            )
            switch decision {
            case .fillMissing, .silentUpgrade:
                QuickDeployConfigAccess.setValue(.string(item.newValue), in: &raw, keyPath: item.keyPath)
                staged.append(item)
            case .alreadyCurrent:
                already += 1
                managedMarker.config[item.keyPath] = QuickDeployManagedMarker.Entry(
                    writtenHash: newHash
                )
                markerDirty = true
                recordLog(category: "配置", name: item.label, status: .skipped("已是最新"))
            case .needsUserDecision:
                pending += 1
                let change = QuickDeployPendingChange(
                    target: .configKey(keyPath: item.keyPath),
                    label: item.label,
                    currentPreview: QuickDeployPendingChange.preview(of: current ?? ""),
                    newPreview: QuickDeployPendingChange.preview(of: item.newValue),
                    newHash: newHash
                )
                pendingChanges.append(change)
                if let current {
                    pendingCurrentHashes[change.id] = QuickDeployTierPlanner.sha256Hex(string: current)
                }
                recordLog(category: "配置", name: item.label, status: .skipped("你改过，待确认"))
            }
        }

        if !staged.isEmpty {
            do {
                let toWrite = raw
                try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.updateConfig(config: config, newConfig: toWrite)
                }
                // 回读逐项验证：写回执不算数，读回来对上才算已写入
                let verified = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.rawConfig(config: config)
                }
                for item in staged {
                    let now = QuickDeployConfigAccess.value(
                        in: verified, keyPath: item.keyPath
                    )?.stringValue
                    if now == item.newValue {
                        written += 1
                        managedMarker.config[item.keyPath] = QuickDeployManagedMarker.Entry(
                            writtenHash: QuickDeployTierPlanner.sha256Hex(string: item.newValue)
                        )
                        markerDirty = true
                        recordLog(category: "配置", name: item.label, status: .succeeded("已写入"))
                    } else {
                        failedItems += 1
                        recordLog(category: "配置", name: item.label, status: .failed("回读不一致"))
                    }
                }
            } catch {
                let msg = (error as? HermesError)?.userMessage ?? error.localizedDescription
                failedItems += staged.count
                for item in staged {
                    recordLog(category: "配置", name: item.label, status: .failed(msg))
                }
            }
        }

        if domain == nil {
            recordLog(
                category: "配置",
                name: "公网地址",
                status: .skipped("未填：Notion 等 OAuth 连接器将无法完成授权")
            )
        }

        let summary = "写入 \(written) · 已最新 \(already)"
            + (pending > 0 ? " · 待确认 \(pending)" : "")
            + (failedItems > 0 ? " · 失败 \(failedItems)" : "")
        if failedItems > 0 && written + already + pending == 0 {
            stepStates[.config] = .failed(message: "配置写入全部失败")
        } else if pending > 0 || failedItems > 0 {
            stepStates[.config] = .warning(summary: summary)
        } else {
            stepStates[.config] = .succeeded(summary: summary)
        }
        progressFraction = 0.98
    }

    // MARK: - 待确认项裁决落地（弹窗问完后执行）

    /// choices：待确认项 id → 是否换成新版（缺省＝保留我的）。
    /// 换版的走与部署相同的写入路径并回读验证；保留的只落指纹（keptHash），
    /// 同一包版本下次不再问，包再升级仍会重新问。
    func applyPendingDecisions(
        _ choices: [String: Bool],
        appState: AppState
    ) async {
        guard let deploymentConfig, deploymentConfig == appState.config, !isDeploying else { return }
        isDeploying = true
        defer { isDeploying = false }
        await Self.$targetConfig.withValue(deploymentConfig) {
            await applyChoices(choices, appState: appState)
        }
    }

    private func applyChoices(_ choices: [String: Bool], appState: AppState) async {
        guard !pendingChanges.isEmpty, let kit = package else { return }
        guard let workspaceRoot = capability.workspaceRoot else { return }
        let changes = pendingChanges
        var remaining: [QuickDeployPendingChange] = []
        var replacedCount = 0
        var keptCount = 0

        // 配置项：合并成一次读-改-写，再回读验证
        let configChanges = changes.filter {
            if case .configKey = $0.target { return true }
            return false
        }
        if !configChanges.isEmpty {
            do {
                var raw = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.rawConfig(config: config)
                }
                var stagedItems: [QuickDeployConfigItem] = []
                for change in configChanges {
                    guard case .configKey(let keyPath) = change.target else { continue }
                    if choices[change.id] == true,
                       let item = lastConfigItems.first(where: { $0.keyPath == keyPath }) {
                        let current = QuickDeployConfigAccess.value(in: raw, keyPath: keyPath)?.stringValue
                        guard let current, QuickDeployTierPlanner.sha256Hex(string: current) == pendingCurrentHashes[change.id] else {
                            remaining.append(change)
                            recordLog(category: "配置", name: change.label, status: .failed("确认期间内容已变化，请重新部署以查看最新差异"))
                            continue
                        }
                        QuickDeployConfigAccess.setValue(
                            .string(item.newValue), in: &raw, keyPath: keyPath
                        )
                        stagedItems.append(item)
                    }
                }
                if !stagedItems.isEmpty {
                    let toWrite = raw
                    try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                        try await client.updateConfig(config: config, newConfig: toWrite)
                    }
                    let verified = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                        try await client.rawConfig(config: config)
                    }
                    for item in stagedItems {
                        let now = QuickDeployConfigAccess.value(
                            in: verified, keyPath: item.keyPath
                        )?.stringValue
                        if now == item.newValue {
                            replacedCount += 1
                            managedMarker.config[item.keyPath] = QuickDeployManagedMarker.Entry(
                                writtenHash: QuickDeployTierPlanner.sha256Hex(string: item.newValue)
                            )
                            markerDirty = true
                            recordLog(category: "配置", name: item.label, status: .succeeded("已按你的选择换成新版"))
                        } else {
                            if let change = configChanges.first(where: { $0.id == "config:\(item.keyPath)" }) {
                                remaining.append(change)
                            }
                            recordLog(category: "配置", name: item.label, status: .failed("回读不一致"))
                        }
                    }
                }
                for change in configChanges where choices[change.id] != true {
                    guard case .configKey(let keyPath) = change.target else { continue }
                    keptCount += 1
                    var entry = managedMarker.config[keyPath] ?? QuickDeployManagedMarker.Entry()
                    entry.keptHash = pendingCurrentHashes[change.id]
                    entry.keptAgainstHash = change.newHash
                    managedMarker.config[keyPath] = entry
                    markerDirty = true
                    recordLog(category: "配置", name: change.label, status: .skipped("保留你的版本"))
                }
            } catch {
                let msg = (error as? HermesError)?.userMessage ?? error.localizedDescription
                remaining = configChanges
                for change in configChanges {
                    recordLog(category: "配置", name: change.label, status: .failed(msg))
                }
            }
        }

        // 文件项：逐份按选择落盘或落指纹
        for change in changes {
            guard case .templateFile(let relativePath) = change.target else { continue }
            if choices[change.id] == true {
                guard let tpl = kit.templateFiles.first(where: { $0.relativePath == relativePath })
                else {
                    remaining.append(change)
                    continue
                }
                let targetPath = Self.joinPath(workspaceRoot, relativePath)
                let existingData: Data
                do {
                    guard let current = try await existingFile(at: targetPath, appState: appState),
                          QuickDeployTierPlanner.sha256Hex(data: current) == pendingCurrentHashes[change.id] else {
                        remaining.append(change)
                        recordLog(category: "模板", name: relativePath, status: .failed("确认期间文件已变化，请重新部署以查看最新差异"))
                        continue
                    }
                    existingData = current
                } catch {
                    remaining.append(change)
                    recordLog(category: "模板", name: relativePath, status: .failed((error as? HermesError)?.userMessage ?? error.localizedDescription))
                    continue
                }
                let ok = await writeTemplateFile(
                    tpl: tpl,
                    workspaceRoot: workspaceRoot,
                    existingData: existingData,
                    appState: appState
                )
                if ok {
                    replacedCount += 1
                    managedMarker.files[relativePath] = QuickDeployManagedMarker.Entry(
                        writtenHash: change.newHash
                    )
                    markerDirty = true
                    recordLog(category: "模板", name: relativePath, status: .succeeded("已按你的选择换成新版"))
                } else {
                    remaining.append(change)
                    recordLog(category: "模板", name: relativePath, status: .failed("写入失败"))
                }
            } else {
                keptCount += 1
                var entry = managedMarker.files[relativePath] ?? QuickDeployManagedMarker.Entry()
                entry.keptHash = pendingCurrentHashes[change.id]
                entry.keptAgainstHash = change.newHash
                managedMarker.files[relativePath] = entry
                markerDirty = true
                recordLog(category: "模板", name: relativePath, status: .skipped("保留你的版本"))
            }
        }

        pendingChanges = remaining
        await saveManagedMarkerIfNeeded(workspaceRoot: workspaceRoot, kit: kit, appState: appState)
        await probe(appState: appState)

        if remaining.isEmpty {
            notice = "待确认项已处理完：换成新版 \(replacedCount) 项，保留你的 \(keptCount) 项。"
            Haptics.success()
        } else {
            notice = "仍有 \(remaining.count) 项处理失败，请看日志后重试部署。"
            Haptics.error()
        }
    }

    // MARK: - 辅助工具

    var manualTerminalCommand: String {
        let zipPath = uploadedFallbackZipPath ?? "~/.hermes/workspace/\(QuickDeployKitPackage.bundledResourceName).zip"
        let modeArg = installMode == .full ? " --full" : ""
        return "mkdir -p /tmp/hermes-kit && unzip -o \"\(zipPath)\" -d /tmp/hermes-kit && bash /tmp/hermes-kit/install-to-hermes.sh --skills-only\(modeArg)"
    }

    private static func joinPath(_ root: String, _ relative: String) -> String {
        let cleanRel = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if root.isEmpty { return cleanRel }
        let cleanRoot = root.hasSuffix("/") ? String(root.dropLast()) : root
        return "\(cleanRoot)/\(cleanRel)"
    }

    private static func makeDataURL(data: Data, path: String) -> String {
        let lower = path.lowercased()
        let mime: String
        if lower.hasSuffix(".json") {
            mime = "application/json"
        } else if lower.hasSuffix(".yaml") || lower.hasSuffix(".yml") {
            mime = "text/yaml"
        } else if lower.hasSuffix(".sh") {
            mime = "text/x-shellscript"
        } else {
            mime = "text/markdown"
        }
        return "data:\(mime);base64," + data.base64EncodedString()
    }

    private static func matchesExistingCron(
        _ preset: QuickDeployCronPreset,
        existingJobs: [CronJob]
    ) -> Bool {
        let target = preset.name.lowercased()
        return existingJobs.contains { job in
            let existing = (job.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if existing == target { return true }
            if target.contains("早报") && (existing.contains("每日早报") || existing.contains("每日动态")) {
                return true
            }
            if target.contains("每日点子") && (existing.contains("每日点子") || existing.contains("idea-harvester")) {
                return true
            }
            return false
        }
    }
}

// MARK: - 设置二级页：部署包（iOS 26 大厂极简三段式：数字看板 + 精简配置 + 主按钮与折叠日志）

struct QuickDeployView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @State private var store = QuickDeployStore()
    @State private var showingFileImporter = false
    @State private var showingLogSheet = false
    @State private var deployLogShareItem: FileShareItem?
    @State private var showingPendingAlert = false
    @State private var showingPendingSheet = false
    @State private var pendingChoices: [String: Bool] = [:]
    @State private var toast: AppToast?
    @State private var showScope = false

    var body: some View {
        List {
            Section {
                LabeledContent("配置包", value: inventoryHeaderTitle)
                LabeledContent("部署状态", value: store.isProbing ? "正在检查…" : statusPillText)
            }
            Section {
                Button {
                    showScope = true
                } label: {
                    LabeledContent("安装范围", value: store.installMode.title)
                        .foregroundStyle(DesignTokens.primaryText)
                }
                .disabled(store.isDeploying)
                NavigationLink("查看安装清单") {
                    List { inventorySection }.settingsListLayout().navigationTitle("安装清单")
                }
            }
            actionSection

            if store.needsTerminalFallback {
                terminalFallbackSection
            }

            if store.runOutcome == .allSucceeded {
                completionSection
            }
        }
        .settingsListLayout()
        .navigationTitle("部署包")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Haptics.selection()
                        showingFileImporter = true
                    } label: {
                        Label(
                            store.isCustomPackage ? "更换本地包" : "导入本地包",
                            systemImage: "folder.badge.plus"
                        )
                    }
                    .disabled(store.isDeploying)

                    if store.isCustomPackage {
                        Button {
                            Haptics.selection()
                            store.loadBundledPackage()
                            Task { await store.probe(appState: appState) }
                        } label: {
                            Label("恢复官方包", systemImage: "arrow.uturn.backward")
                        }
                        .disabled(store.isDeploying)
                    }

                    Divider()

                    Button {
                        UIPasteboard.general.string = store.manualTerminalCommand
                        Haptics.success()
                        toast = .info("已复制终端命令")
                    } label: {
                        Label("复制终端命令", systemImage: "doc.on.doc")
                    }

                    if !store.logs.isEmpty {
                        Button {
                            Haptics.selection()
                            showingLogSheet = true
                        } label: {
                            Label("查看日志（\(store.logs.count)）", systemImage: "list.bullet.rectangle")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(DesignTokens.calloutText)
                        .foregroundStyle(DesignTokens.primaryText)
                }
                .accessibilityLabel("更多操作")
            }
        }
        .sheet(isPresented: $showScope) {
            NavigationStack {
                Form { configSection }
                    .settingsFormLayout()
                    .navigationTitle("安装范围")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showScope = false } } }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingLogSheet) {
            deployLogsSheet
        }
        // 待确认项：先走系统 .alert 一次问完（全换/全留/逐项决定）；
        // 逐项决定才进 sheet——逐项开关＋新旧差异是长内容，系统 alert 装不下，
        // 按 ConfirmAction 定版的长内容同意例外保留 sheet，并在此注明理由。
        .blurScaleAlert(Text("有 \(store.pendingChanges.count) 项你改过的内容"), isPresented: $showingPendingAlert) {
            Button("全部换成新版") {
                let all = Dictionary(
                    uniqueKeysWithValues: store.pendingChanges.map { ($0.id, true) }
                )
                Task { await store.applyPendingDecisions(all, appState: appState) }
            }
            Button("全部保留我的") {
                let all = Dictionary(
                    uniqueKeysWithValues: store.pendingChanges.map { ($0.id, false) }
                )
                Task { await store.applyPendingDecisions(all, appState: appState) }
            }
            Button("逐项决定") {
                pendingChoices = Dictionary(
                    uniqueKeysWithValues: store.pendingChanges.map { ($0.id, false) }
                )
                showingPendingSheet = true
            }
            Button("稍后再说", role: .cancel) {}
        } message: {
            Text(store.pendingChanges.map(\.label).joined(separator: "、")
                + "：这些内容与配置包新版不同，部署没有擅自覆盖。换成新版前会先备份你的旧版，可随时恢复；保留我的则本次不做任何改动。")
        }
        .sheet(isPresented: $showingPendingSheet) {
            pendingDecisionsSheet
        }
        .onChange(of: store.pendingChanges) { _, changes in
            if !changes.isEmpty, !store.isDeploying {
                showingPendingAlert = true
            }
        }
        .appToast($toast)
        .onChange(of: store.notice) { _, notice in
            guard let notice else { return }
            if store.runOutcome == .allFailed || store.runOutcome == .partialFailure {
                toast = .error(notice)
            } else {
                toast = .info(notice)
            }
        }
        .task {
            await store.probe(appState: appState)
        }
        .refreshable {
            await store.probe(appState: appState)
        }
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.zip],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    store.importCustomZip(from: url)
                    Task { await store.probe(appState: appState) }
                }
            case .failure(let error):
                toast = .error("读取失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 1. 资产数字看板（紧凑四格，无冗余脚注）

    private var inventorySection: some View {
        let pkg = store.package
        let snap = store.probeSnapshot
        let targetSkills = store.installMode == .core
            ? (pkg?.coreSkills.count)
            : (pkg?.skills.count)
        let installedSkills = snap?.installedSkillCount(for: store.installMode)

        let totalPrompts = snap?.totalPromptCount
            ?? (pkg?.templateFiles.filter { QuickDeployStore.promptRelativePaths.contains($0.relativePath) }.count)
        let installedPrompts = snap?.installedPromptCount

        let totalTemplates = snap?.totalWorkspaceTemplateCount
            ?? (pkg?.templateFiles.filter { !QuickDeployStore.promptRelativePaths.contains($0.relativePath) }.count)
        let installedTemplates = snap?.installedWorkspaceTemplateCount

        let totalCron = snap?.totalCronCount ?? pkg?.cronPresets.count
        let installedCron = snap?.installedCronCount

        return Section {
            inventoryRow("技能", installedSkills, targetSkills)
            inventoryRow("提示词", installedPrompts, totalPrompts)
            inventoryRow("模板", installedTemplates, totalTemplates)
            inventoryRow("定时任务", installedCron, totalCron)
        } header: {
            HStack(spacing: 8) {
                SettingsSectionHeader(inventoryHeaderTitle)
                Spacer()
                if store.isProbing {
                    ProgressView().controlSize(.mini)
                } else {
                    SettingsStatusPill(text: statusPillText, tone: statusPillTone)
                }
            }
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private var inventoryHeaderTitle: String {
        if let ver = store.package?.versionLabel, !ver.isEmpty {
            return store.isCustomPackage ? "本地包 · \(ver)" : "内置配置包 · \(ver)"
        }
        return store.isCustomPackage ? "本地包" : "内置配置包"
    }

    private var statusPillText: String {
        switch store.runOutcome {
        case .running: return "部署中"
        case .allSucceeded: return "已同步"
        case .partialFailure: return "失败 \(store.failedCount)"
        case .allFailed: return "部署失败"
        case .idle:
            if case .disconnected = store.capability { return "未连接" }
            if let snap = store.probeSnapshot, snap.isFullyDeployed(for: store.installMode) {
                return "已就绪"
            }
            return "待同步"
        }
    }

    private var statusPillTone: SettingsStatusTone {
        switch store.runOutcome {
        case .running: return .neutral
        case .allSucceeded: return .healthy
        case .partialFailure: return .warning
        case .allFailed: return .error
        case .idle:
            if case .disconnected = store.capability { return .neutral }
            if let snap = store.probeSnapshot, snap.isFullyDeployed(for: store.installMode) {
                return .healthy
            }
            return .neutral
        }
    }

    private func inventoryRow(_ title: LocalizedStringKey, _ installed: Int?, _ target: Int?) -> some View {
        LabeledContent(title, value: (installed.map(String.init) ?? "—") + " / " + (target.map(String.init) ?? "—"))
            .monospacedDigit()
    }

    // MARK: - 2. 档位与范围（极简单行，无双行罗列）

    private var configSection: some View {
        let coreCount = store.package?.coreSkills.count
        let totalSkills = store.package?.skills.count
        let totalTemplates = store.probeSnapshot?.totalTemplateCount
            ?? store.package?.templateFiles.count
        let totalCron = store.probeSnapshot?.totalCronCount
            ?? store.package?.cronPresets.count

        return Section {
            if let error = store.loadError {
                InlineError(error)
            }

            Picker("部署模式", selection: $store.installMode) {
                ForEach(QuickDeployInstallMode.allCases) { mode in Text(mode.title).tag(mode) }
            }.disabled(store.isDeploying)

            compactToggleRow(
                symbol: "puzzlepiece.extension",
                title: "技能包",
                badge: "\((store.installMode == .core ? coreCount : totalSkills).map(String.init) ?? "—") 项",
                isOn: $store.includeSkills
            )
            compactToggleRow(
                symbol: "doc.text",
                title: "提示词与模板",
                badge: "\(totalTemplates.map(String.init) ?? "—") 份",
                isOn: $store.includeTemplates
            )
            compactToggleRow(
                symbol: "clock.arrow.2.circlepath",
                title: "定时任务",
                badge: "\(totalCron.map(String.init) ?? "—") 条",
                isOn: $store.includeCron
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "globe")
                    Text("公网域名")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: 4)
                    TextField("选填，如 hermes.example.com", text: $store.publicDomain)
                        .font(.footnote)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .disabled(store.isDeploying)
                }
                Text("用 Notion 等 OAuth 连接器才需要；不填将无法完成这类连接器的授权。")
                    .font(.caption2)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        } header: {
            SettingsSectionHeader("安装范围")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    private func compactToggleRow(
        symbol: String,
        title: String,
        badge: String,
        isOn: Binding<Bool>
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: OneDayMetrics.spacingSM) {
                SettingsRowIcon(symbol: symbol)
                Text(title)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: 4)
                Text(badge)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(DesignTokens.secondaryText)
                    .contentTransition(.numericText())
            }
        }
        .tint(DesignTokens.accent)
        .disabled(store.isDeploying)
        .frame(minHeight: OneDayMetrics.settingsRowHeight)
    }

    // MARK: - 3. 主动作 + 内联进度 + 折叠日志入口

    private var actionSection: some View {
        Section {
            if store.isDeploying {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(store.currentProgressLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.primaryText)
                            .lineLimit(1)
                        Spacer()
                        Text("\(Int(store.progressFraction * 100))%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                    }
                    ProgressView(value: store.progressFraction)
                        .tint(DesignTokens.accent)
                        .animation(.snappy(duration: 0.2), value: store.progressFraction)
                }
                .padding(.vertical, 6)
            } else if store.hasCompletedRun {
                outcomeSummaryBanner
                    .padding(.vertical, 4)
            }

            Button {
                Task { await store.deploy(appState: appState) }
            } label: {
                HStack(spacing: 8) {
                    if store.isDeploying {
                        ProgressView()
                            .controlSize(.small)
                            .tint(DesignTokens.onAccent)
                    } else {
                        Image(systemName: store.runOutcome == .allFailed || store.runOutcome == .partialFailure ? "arrow.clockwise" : "arrow.down.circle.fill")
                            .font(DesignTokens.calloutText.weight(.semibold))
                    }
                    Text(primaryButtonTitle)
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(DesignTokens.accent)
            .disabled(!store.canDeploy)
            .padding(.vertical, 8)

            if !store.pendingChanges.isEmpty {
                Button {
                    Haptics.selection()
                    showingPendingAlert = true
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "questionmark.circle")
                        Text("待确认变更")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                        Text("\(store.pendingChanges.count) 项")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(DesignTokens.warning)
                        DisclosureChevron(font: .caption2.weight(.semibold))
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if !store.logs.isEmpty {
                Button {
                    Haptics.selection()
                    showingLogSheet = true
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: "list.bullet.rectangle")
                        Text("查看日志")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                        HStack(spacing: 8) {
                            Text("成功 \(store.succeededCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(DesignTokens.successText)
                            if store.failedCount > 0 {
                                Text("失败 \(store.failedCount)")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(DesignTokens.danger)
                            }
                        }
                        DisclosureChevron(font: .caption2.weight(.semibold))
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    @ViewBuilder
    private var outcomeSummaryBanner: some View {
        switch store.runOutcome {
        case .allSucceeded:
            SettingsInlineBanner(
                symbol: "checkmark.seal.fill",
                message: "已同步：写入 \(store.succeededCount) 项，跳过 \(store.skippedCount) 项",
                tone: .healthy
            )
        case .partialFailure:
            SettingsInlineBanner(
                symbol: "exclamationmark.triangle.fill",
                message: "部分完成：成功 \(store.succeededCount) 项，失败 \(store.failedCount) 项",
                tone: .warning
            )
        case .allFailed:
            SettingsInlineBanner(
                symbol: "xmark.octagon.fill",
                message: "部署失败（\(store.failedCount) 项），请点下方查看日志",
                tone: .error
            )
        default:
            EmptyView()
        }
    }

    private var primaryButtonTitle: String {
        if store.isDeploying { return "部署中…" }
        switch store.runOutcome {
        case .allFailed, .partialFailure:
            return "重试失败项"
        case .allSucceeded:
            return "同步更新"
        default:
            if let snap = store.probeSnapshot, snap.isFullyDeployed(for: store.installMode) {
                return "同步更新"
            }
            return "一键部署"
        }
    }

    // MARK: - 待确认项逐项决定 Sheet（长内容例外，理由见 body 处注释）

    private var pendingDecisionsSheet: some View {
        NavigationStack {
            List {
                ForEach(store.pendingChanges) { change in
                    Section {
                        Picker("处理方式", selection: pendingChoiceBinding(for: change)) {
                            Text("保留我的").tag(false)
                            Text("换成新版").tag(true)
                        }
                        .pickerStyle(.segmented)

                        DisclosureGroup("查看差异") {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("你的版本")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(DesignTokens.secondaryText)
                                Text(change.currentPreview)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(DesignTokens.primaryText)
                                    .textSelection(.enabled)
                                Text("配置包新版")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(DesignTokens.secondaryText)
                                Text(change.newPreview)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(DesignTokens.primaryText)
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 4)
                        }
                    } header: {
                        Text(change.label)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("逐项决定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showingPendingSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") {
                        showingPendingSheet = false
                        let choices = pendingChoices
                        Task { await store.applyPendingDecisions(choices, appState: appState) }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func pendingChoiceBinding(for change: QuickDeployPendingChange) -> Binding<Bool> {
        Binding(
            get: { pendingChoices[change.id] ?? false },
            set: { pendingChoices[change.id] = $0 }
        )
    }

    // MARK: - 折叠日志 Sheet

    private var deployLogsSheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.logs) { entry in
                        logRow(entry)
                    }
                } header: {
                    HStack(spacing: 12) {
                        Text("共 \(store.logs.count) 条")
                        Spacer()
                        Text("成功 \(store.succeededCount)")
                            .foregroundStyle(DesignTokens.successText)
                        Text("跳过 \(store.skippedCount)")
                        if store.failedCount > 0 {
                            Text("失败 \(store.failedCount)")
                                .foregroundStyle(DesignTokens.danger)
                        }
                    }
                    .font(.caption.monospacedDigit())
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("部署日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    // 2026-12-02 通则：部署日志也是诊
                    // 断类文本——全条导出（分类/名称/结
                    // 果/明细，失败原因原文）走文件分享
                    Button {
                        deployLogShareItem = try? FileShareItem.write(
                            data: Data(deployLogText().utf8),
                            name: "deploy-log.txt"
                        )
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(store.logs.isEmpty)
                    .accessibilityLabel("导出部署日志")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingLogSheet = false }
                }
            }
            .sheet(item: $deployLogShareItem) { item in
                FileShareSheet(url: item.url)
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 部署日志全文（导出口）：计数头＋逐条全字段，
    /// 逐行过反馈同道脱敏门（失败原因可能夹带路径/
    /// 地址形串）
    private func deployLogText() -> String {
        var lines = [
            "Hodie 部署日志",
            "共 \(store.logs.count) 条 · 成功 \(store.succeededCount)"
                + " · 跳过 \(store.skippedCount) · 失败 \(store.failedCount)",
            "",
        ]
        for entry in store.logs {
            let tail: String
            switch entry.status {
            case .succeeded(let detail): tail = "成功 · \(detail)"
            case .skipped(let reason): tail = "跳过 · \(reason)"
            case .failed(let reason): tail = "失败 · \(reason)"
            }
            lines.append("[\(entry.category)] \(entry.name) — \(tail)")
        }
        return lines
            .map { FeedbackDiagnosticSnapshot.scrub($0) }
            .joined(separator: "\n")
    }

    private func logRow(_ entry: QuickDeployLogEntry) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                switch entry.status {
                case .succeeded:
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(DesignTokens.success)
                case .skipped:
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(DesignTokens.tertiaryText)
                case .failed:
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(DesignTokens.danger)
                }
            }
            .font(DesignTokens.meta)
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.category)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 4))
                    Text(entry.name)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(entry.isFailure ? DesignTokens.danger : DesignTokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(logStatusTail(entry.status))
                        .font(.caption2)
                        .foregroundStyle(entry.isFailure ? DesignTokens.danger : DesignTokens.secondaryText)
                        .lineLimit(1)
                }
                if case .failed(let reason) = entry.status, !reason.isEmpty {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(DesignTokens.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func logStatusTail(_ status: QuickDeployLogEntry.Status) -> String {
        switch status {
        case .succeeded(let detail): return detail
        case .skipped(let reason): return reason
        case .failed: return "失败"
        }
    }

    // MARK: - 技能目录受隔离时的极简收尾

    private var terminalFallbackSection: some View {
        Section {
            Button {
                handOffSkillInstallToHermes()
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "bubble.left.and.sparkles")
                    Text("在对话中解压技能")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                    DisclosureChevron(font: .caption2.weight(.semibold))
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            NavigationLink(value: SettingsRoute.agent(.hostPTY)) {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "terminal")
                    Text("打开 Hermes 终端会话")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
        } header: {
            SettingsSectionHeader("技能收尾")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    // MARK: - 全部成功后的极简下一步

    private var completionSection: some View {
        Section {
            Button {
                openFreshOnboardingChat()
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "sparkles")
                    Text("初始化个人偏好")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                    DisclosureChevron(font: .caption2.weight(.semibold))
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            NavigationLink(value: SettingsRoute.agent(.skills)) {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "puzzlepiece.extension")
                    Text("查看已装技能")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
        } header: {
            SettingsSectionHeader("下一步")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    // MARK: - 跳转动作

    private func openFreshOnboardingChat() {
        Haptics.impact(.light)
        let thread = ChatThread()
        modelContext.insert(thread)
        try? modelContext.save()
        appState.sideChats.setDraft(
            "刚部署好天天配置包，帮我初始化一下个人偏好和记忆吧，按流程问我 3 个简单问题就行，并顺便告诉我当前常驻技能数。",
            for: thread.id
        )
        appState.router.drawerThreadSelection = thread.id
        appState.router.mainTabSwitchRequest = .chat
        dismiss()
    }

    private func handOffSkillInstallToHermes() {
        Haptics.impact(.light)
        let thread = ChatThread()
        modelContext.insert(thread)
        try? modelContext.save()
        appState.sideChats.setDraft(
            "我已把最新中文配置包上传到工作区，请在终端执行以下命令仅安装技能并汇报常驻技能数量：\n```bash\n\(store.manualTerminalCommand)\n```",
            for: thread.id
        )
        appState.router.drawerThreadSelection = thread.id
        appState.router.mainTabSwitchRequest = .chat
        dismiss()
    }
}
