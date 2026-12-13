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

/// Hermes 的文件浏览起点可能是系统用户目录，只有当前服务档案给出了实际数据目录。
struct QuickDeployLocation: Equatable {
    let profile: String
    let home: String
    let capability: QuickDeployCapability

    enum Problem: LocalizedError {
        case ambiguous, outside, redirected, changed

        var errorDescription: String? {
            switch self {
            case .ambiguous: return L10n.string("未能确认当前 Hermes 档案目录，请检查服务连接与档案信息。")
            case .outside: return L10n.string("服务器授权的文件范围未包含当前档案或其工作区。")
            case .redirected: return L10n.string("目标目录指向其他位置，已停止写入。请检查工作区与技能目录。")
            case .changed: return L10n.string("当前档案或部署目录已改变，请重新检查后再部署。")
            }
        }
    }

    static func resolve(root: FilesListing, current: String?, profiles: [ProfileItem]) throws -> Self {
        let selected = profiles.filter { $0.name == current }
        guard selected.count == 1, let profile = selected.first, !profile.name.isEmpty,
              let raw = profile.path, raw.hasPrefix("/"),
              !raw.split(separator: "/").contains("..") else { throw Problem.ambiguous }
        let home = "/" + raw.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
        guard home != "/", (home as NSString).lastPathComponent != "memories" else {
            throw Problem.ambiguous
        }
        let workspace = home + "/workspace"
        let bound = root.lockedRoot ?? root.root ?? (root.canChangePath == false ? root.path : nil)
        if let bound, !bound.isEmpty {
            let locked = "/" + bound.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
            if locked == workspace {
                return Self(profile: profile.name, home: home,
                            capability: .workspaceOnlyDirectWrite(workspaceRoot: workspace))
            }
            guard locked == "/" || home == locked || home.hasPrefix(locked + "/") else {
                throw Problem.outside
            }
        }
        return Self(profile: profile.name, home: home,
                    capability: .fullDirectWrite(skillsRoot: home + "/skills", workspaceRoot: workspace))
    }

    /// 目录尚未创建时可按已核实的档案路径初始化。已有目录须由服务端确认真实路径。
    static func check(_ listing: FilesListing, expected: String) throws {
        guard listing.path == expected else { throw Problem.redirected }
    }

    static func shellCommand(home: String, zip: String, full: Bool, digest: String,
                             skills: Bool, plugin: Bool) -> String {
        guard skills || plugin, digest.count == 64, digest.allSatisfy(\.isHexDigit) else { return "" }
        func quote(_ path: String) -> String {
            "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let flags = skills
            ? "--skills-only" + (full ? " --full" : "") + (plugin ? " --with-plugin" : "")
            : "--plugin-only"
        // Validate and extract the same bytes in a private directory, even on NAS without unzip.
        let script = """
        import hashlib,io,pathlib,zipfile,sys
        data=pathlib.Path(sys.argv[1]).read_bytes()
        if hashlib.sha256(data).hexdigest()!=sys.argv[2]: sys.exit("部署包校验失败")
        zipfile.ZipFile(io.BytesIO(data)).extractall(sys.argv[3])
        """
        return """
        (kit_dir=$(mktemp -d) || exit 1; trap 'rm -rf -- "$kit_dir"' EXIT; python3 -c \(quote(script)) \(quote(zip)) \(digest) "$kit_dir" && HERMES_HOME=\(quote(home)) bash "$kit_dir/install-to-hermes.sh" \(flags))
        """
    }

    static func enabledCount(_ installed: [SkillItem], in group: [QuickDeploySkillBundle]) -> Int {
        let names = Set(installed.filter(\.isEnabled).map { $0.name.lowercased() })
        return group.filter {
            names.contains($0.displayName.lowercased()) || names.contains($0.folderName.lowercased())
        }.count
    }
}

enum QuickDeployStepID: String, CaseIterable, Identifiable, Sendable {
    case prepare
    case plugin
    case verify
    case skills
    case templates
    case cron
    case config

    var id: String { rawValue }

    var title: String {
        switch self {
        case .prepare: return "目录校验"
        case .plugin: return "有天插件"
        case .verify: return "回读检查"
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

    var detail: String {
        switch self {
        case .idle: return "等待开始"
        case .running(let value), .succeeded(let value), .warning(let value),
             .failed(let value), .skipped(let value): return value
        }
    }
    var finished: Bool {
        switch self { case .idle, .running: return false; default: return true }
    }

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

private final class KitTransfer: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func load(_ url: URL, maximum: Int,
                     progress: @escaping @MainActor @Sendable (Int) -> Void) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url, delegate: KitTransfer())
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
              http.expectedContentLength <= Int64(maximum) else { throw HodieKitManifest.Problem.download }
        var data = Data()
        for try await byte in stream {
            guard data.count < maximum else { throw HodieKitManifest.Problem.download }
            data.append(byte)
            if data.count.isMultiple(of: 32_768) {
                try Task.checkCancellation()
                await progress(data.count)
            }
        }
        return data
    }
}

struct HodiePluginStatus: Decodable, Sendable {
    let id, version: String
    let ok, dashboard_ready, tool_registry_verified: Bool
    let device_protocol: Int
    let tools, registered_tools: [String]

    @MainActor static func requiredChatTools(version: String) -> Set<String> {
        var required: Set<String> = ["oneday_post_card", "oneday_deliver_file"]
        if OneDayPluginSetupStore.compareVersion(version, to: "4.3.1") >= 0 {
            required.formUnion(["oneday_feed_manage", "oneday_idea_manage"])
        }
        return required
    }

    /// Hermes 1.0.2 keeps an already mounted Dashboard router alive. These two
    /// releases share the HTTP API. The newer chat tools must be checked on the
    /// running gateway, never inferred from a file on disk or this older router.
    @MainActor func serves(installed: String) -> Bool {
        guard ok, id == "oneday", dashboard_ready, device_protocol >= 2,
              !installed.isEmpty, !version.isEmpty,
              version == installed || (version == "4.3.0" && installed == "4.3.1"),
              Set(tools).isSuperset(of: Self.requiredChatTools(version: version)
                  .union(["oneday_computers", "oneday_device_list", "oneday_idea_save"])) else { return false }
        return true
    }

    var verified: Bool {
        ok && id == "oneday" && dashboard_ready && device_protocol >= 2 &&
        tool_registry_verified && !tools.isEmpty && Set(tools) == Set(registered_tools)
    }
}

enum HodiePluginAvailability: Equatable {
    case unknown, absent, disabled, installed(String, Bool), unavailable
    var label: String {
        switch self {
        case .unknown: return "等待检查"
        case .absent: return "未安装"
        case .disabled: return "已安装，未启用"
        case .installed(_, let verified): return verified ? "已启用" : "工具待验证"
        case .unavailable: return "无法确认"
        }
    }
}

private extension AppState {
    func performDeploymentOperation<T>(target: ServerConfig?, _ operation: (HermesClientProtocol, ServerConfig) async throws -> T) async throws -> T {
        try Task.checkCancellation()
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
    var includePlugin = false
    var selectedJobs = Set<String>()
    var includeCron: Bool { !selectedJobs.isEmpty }
    var isLoading = false
    private(set) var loadStatus = ""
    private(set) var downloadProgress: Double?
    private(set) var installedVersion: String?
    private var inspectedMarker: QuickDeployManagedMarker?

    // The same manifest comparison drives the preview and the work list. A marker
    // only excludes unchanged package entries. Before writing changed entries we
    // always re-read the actual file and verify ownership.
    private func configItems(_ kit: QuickDeployKitPackage) -> [QuickDeployConfigItem] {
        var items: [QuickDeployConfigItem] = []
        if let manifest = kit.deployConfig {
            let prompt = kit.templateFiles.first { $0.relativePath == manifest.systemPromptTemplatePath }
                .flatMap { String(data: $0.data, encoding: .utf8) }
            items = manifest.resolvedItems(systemPromptContent: prompt)
        }
        if let value = QuickDeployConfigAccess.normalizedPublicURL(publicDomain) {
            items.append(.init(keyPath: "dashboard.public_url", label: "公网地址", newValue: value))
        }
        return items
    }

    private func templateChanges(_ kit: QuickDeployKitPackage, marker: QuickDeployManagedMarker) -> [QuickDeployTemplateFile] {
        kit.templateFiles.filter { template in
            marker.files[template.relativePath]?.includes(QuickDeployTierPlanner.sha256Hex(data: template.data)) != true
                || probeSnapshot?.existingTemplatePaths.contains(template.relativePath) == false
        }
    }

    private func configChanges(_ kit: QuickDeployKitPackage, marker: QuickDeployManagedMarker) -> [QuickDeployConfigItem] {
        configItems(kit).filter {
            $0.keyPath == "dashboard.public_url" ||
                marker.config[$0.keyPath]?.includes(QuickDeployTierPlanner.sha256Hex(string: $0.newValue)) != true
        }
    }

    var updateSummary: String? {
        guard !isBusy, let marker = inspectedMarker, let kit = package, !marker.kitVersion.isEmpty,
              case .fullDirectWrite(let root, let workspace) = capability else { return nil }
        var parts: [String] = []
        if includePlugin {
            if case .installed(let version, _) = pluginStatus, let target = kit.pluginVersion,
               OneDayPluginSetupStore.compareVersion(version, to: target) >= 0 {
                // Already installed. No plugin installation request will be sent.
            } else { parts.append(L10n.string("有天插件")) }
        }
        if includeSkills {
            let library = Self.joinPath(workspace, "skills-library")
            let changed = kit.skills.filter {
                !$0.filesToUpdate(root: installMode == .full || $0.isCore ? root : library, marker: marker).isEmpty
            }
            if !changed.isEmpty { parts.append(L10n.format("%lld 个技能", Int64(changed.count))) }
        }
        if includeTemplates {
            let templates = templateChanges(kit, marker: marker).count
            let settings = configChanges(kit, marker: marker).count
            if templates > 0 { parts.append(L10n.format("%lld 份提示词或模板", Int64(templates))) }
            if settings > 0 { parts.append(L10n.format("%lld 项设置", Int64(settings))) }
        }
        if includeCron {
            let count = selectedJobs.subtracting(probeSnapshot?.existingCronNames ?? []).count
            if count > 0 { parts.append(L10n.format("%lld 个定时任务", Int64(count))) }
        }
        return parts.isEmpty ? "" : parts.formatted(.list(type: .and).locale(AppLocale.uiLocale))
    }
    private(set) var pluginStatus = HodiePluginAvailability.unknown
    private(set) var pluginEndpointsReady = false
    private(set) var dashboardVersion: String?
    private(set) var gatewayReady: Bool?
    private(set) var chatToolsReady: Bool?
    private static var cachedRelease: (digest: String, content: Data)?
    private var sourceVerified = false
    private(set) var availableUpgrade: HodieReleaseInstall.Upgrade?
    var selectedUpgrade: HodieReleaseInstall.Upgrade? { includePlugin ? availableUpgrade : nil }
    private(set) var terminalPlugin = false
    private(set) var terminalSkills = false
    private var terminalFull = false
    private(set) var plan: [QuickDeployStepID] = []
    private var stepProgress: [QuickDeployStepID: Double] = [:]
    var progressFraction: Double {
        guard !plan.isEmpty else { return 0 }
        let units = plan.map { step in
            stepStates[step]?.finished == true ? 1.0 : stepProgress[step, default: 0]
        }
        return units.reduce(0, +) / Double(plan.count)
    }
    var isBusy: Bool { isProbing || isDeploying || isLoading }
    var invalidDomain: Bool {
        guard includeTemplates, let normalized = QuickDeployConfigAccess.normalizedPublicURL(publicDomain) else { return false }
        guard let url = URL(string: normalized), url.scheme == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return true }
        return false
    }

    var alreadyDeployed: Bool {
        guard let kit = package, let snapshot = probeSnapshot, let installedVersion,
              !installedVersion.isEmpty, installedVersion == kit.versionLabel else { return false }
        if let summary = updateSummary, !summary.isEmpty { return false }
        if includeSkills && snapshot.installedSkillCount(for: installMode) < snapshot.targetSkillCount(for: installMode) { return false }
        if includeTemplates && snapshot.missingTemplateCount != 0 { return false }
        if includeCron && !selectedJobs.isSubset(of: snapshot.existingCronNames) { return false }
        if includePlugin {
            guard case .installed(let version, _) = pluginStatus, pluginEndpointsReady, let target = kit.pluginVersion,
                  OneDayPluginSetupStore.compareVersion(version, to: target) >= 0 else { return false }
        }
        return true
    }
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

    var targetProfile: String? { probedLocation?.profile }
    private var probedLocation: QuickDeployLocation?
    private var deploymentLocation: QuickDeployLocation?
    private(set) var probeError: String?
    private var probedConfig: ServerConfig?
    private var deploymentConfig: ServerConfig?
    @TaskLocal private static var targetConfig: ServerConfig?

    private(set) var capability: QuickDeployCapability = .unknown
    private(set) var isProbing = false
    private(set) var probeSnapshot: QuickDeployProbeSnapshot?

    private(set) var isDeploying = false
    private(set) var hasCompletedRun = false
    private(set) var currentProgressLabel: String = ""
    private(set) var stepStates: [QuickDeployStepID: QuickDeployStepState] = [:]
    private(set) var logs: [QuickDeployLogEntry] = []
    private(set) var succeededCount = 0
    private(set) var skippedCount = 0
    private(set) var failedCount = 0
    private(set) var uploadedFallbackZipPath: String?
    private(set) var notice: String?

    var canDeploy: Bool {
        guard package != nil, !isBusy, !invalidDomain, probedLocation != nil else { return false }
        guard includePlugin || includeSkills || includeTemplates || includeCron else { return false }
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
        if failedCount == 0 && !hasAnyStepError && pendingChanges.isEmpty && !needsTerminalFallback {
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

    private func replacePackage(_ parsed: QuickDeployKitPackage, local: Bool) {
        package = parsed
        availableUpgrade = nil
        isCustomPackage = local
        sourceVerified = !local
        includePlugin = parsed.pluginVersion != nil
        selectedJobs.removeAll()
        includeSkills = !parsed.skills.isEmpty
        includeTemplates = !parsed.templateFiles.isEmpty
        probeSnapshot = nil
        probedLocation = nil
        resetReport()
    }

    private func resetReport() {
        notice = nil
        pendingChanges = []
        deploymentConfig = nil
        deploymentLocation = nil
        hasCompletedRun = false
        stepStates = [:]
        logs = []
        succeededCount = 0
        skippedCount = 0
        failedCount = 0
        terminalPlugin = false
        terminalSkills = false
        uploadedFallbackZipPath = nil
    }

    func download(source: String) async {
        guard !isBusy else { return }
        isLoading = true
        loadError = nil
        loadStatus = "正在读取发布清单…"
        defer { isLoading = false; downloadProgress = nil }
        do {
            var url = try HodieKitManifest.source(source.trimmingCharacters(in: .whitespacesAndNewlines))
            let json = try await KitTransfer.load(url, maximum: 65_536) { _ in }
            var manifest = try JSONDecoder().decode(HodieKitManifest.self, from: json)
            // A CDN can serve an older release than the minimum supported by this app.
            // Fetch the complete official release at its immutable commit in that case.
            if source == QuickDeployView.releaseSource,
               OneDayPluginSetupStore.compareVersion(manifest.version, to: OneDayPluginSpec.targetVersion) < 0 {
                url = try HodieKitManifest.source(QuickDeployView.minimumReleaseSource)
                let pinned = try await KitTransfer.load(url, maximum: 65_536) { _ in }
                manifest = try JSONDecoder().decode(HodieKitManifest.self, from: pinned)
                guard manifest.version == OneDayPluginSpec.targetVersion else { throw HodieKitManifest.Problem.mismatch }
            }
            let release = manifest
            let archive = try release.archiveURL(relativeTo: url)
            loadStatus = "正在下载有天 v\(manifest.version)…"
            downloadProgress = 0
            let data: Data
            if let cached = Self.cachedRelease, cached.digest == manifest.sha256 {
                data = cached.content
            } else {
                data = try await KitTransfer.load(archive, maximum: manifest.size) { [weak self] bytes in
                    self?.downloadProgress = Double(bytes) / Double(release.size)
                }
            }
            loadStatus = "正在校验文件和插件版本…"
            downloadProgress = nil
            let parsed = try await Task.detached(priority: .userInitiated) { try release.verifiedPackage(data) }.value
            try Task.checkCancellation()
            Self.cachedRelease = (manifest.sha256, data)
            replacePackage(parsed, local: false)
            sourceVerified = source == QuickDeployView.releaseSource || source == QuickDeployView.minimumReleaseSource
        } catch {
            loadError = error.localizedDescription
        }
    }

    func importCustomZip(from url: URL) async {
        guard !isBusy else { return }
        isLoading = true
        loadStatus = "正在检查本地文件…"
        loadError = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
            isLoading = false
        }
        do {
            let parsed = try await Task.detached(priority: .userInitiated) {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: QuickDeployKitPackage.sizeLimit + 1) ?? Data()
                return try QuickDeployKitPackage.parse(archiveData: data, sourceName: url.lastPathComponent)
            }.value
            replacePackage(parsed, local: true)
            Haptics.success()
        } catch {
            loadError = error.localizedDescription
            Haptics.error()
        }
    }

    // The server can retain loaded routes after an uninstall. Always check the installation
    // list first. A stale route by itself is not evidence of an installed plugin.
    private func releaseMetadata(home: String, appState: AppState) async throws -> Data {
        try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
            guard let native = client as? HermesClient else { throw HodieReleaseInstall.Problem.unknownSource }
            return try await native.fileData(config: config, path: home + "/plugins/.install-metadata.json",
                                             revalidate: true)
        }
    }

    private func readPluginStatus(_ appState: AppState) async -> HodiePluginAvailability {
        pluginEndpointsReady = false
        dashboardVersion = nil
        gatewayReady = nil
        chatToolsReady = nil
        do {
            let report: (HodiePluginAvailability, String?) = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                guard let native = client as? HermesClient else { return (.unavailable, nil) }
                let plugins = try await client.pluginsHub(config: config)
                let matches = plugins.filter { $0.name.lowercased() == "oneday" }
                guard let item = matches.first else { return (.absent, nil) }
                guard matches.count == 1 else { return (.unavailable, nil) }
                guard item.enabled else { return (.disabled, nil) }
                do {
                    let status: HodiePluginStatus = try await native.freshHodieJSON(
                        config: config, path: HodiePluginRoutes.status.path, endpoint: "有天插件状态")
                    guard let version = item.version, status.serves(installed: version) else {
                        return (.installed(item.version ?? "", false), nil)
                    }
                    return (.installed(version, status.verified && status.version == version), status.version)
                } catch let error as HermesError where OneDayPluginSetupStore.isRouteMissing(error) {
                    return (.installed(item.version ?? "", false), nil)
                }
            }
            guard Self.targetConfig == appState.config else { return .unavailable }
            guard case .installed(let version, _) = report.0, let mounted = report.1 else { return report.0 }
            dashboardVersion = mounted
            let currentID = appState.sessionLedger.mainServerSessionID
            let gateway = await appState.gatewaySync.hodieGatewayPluginReady(version: version)
            let tools = await appState.gatewaySync.hodieChatTools(storedSessionID: currentID)
            guard Self.targetConfig == appState.config, !Task.isCancelled else { return .unavailable }
            gatewayReady = gateway
            if appState.sessionLedger.mainServerSessionID == currentID {
                chatToolsReady = tools?.isSuperset(of: HodiePluginStatus.requiredChatTools(version: version))
            }
            // During a rolling upgrade the old HTTP router cannot attest the gateway.
            pluginEndpointsReady = mounted == version || gateway == true
            let verified = pluginEndpointsReady && gateway != false && (chatToolsReady ?? (gateway == true))
            return .installed(version, verified)
        } catch { return .unavailable }
    }

    // Limit parallel requests to avoid flooding smaller NAS servers.
    private func existingTemplatePaths(_ templates: [QuickDeployTemplateFile], root: String,
                                       appState: AppState) async throws -> Set<String> {
        // Inventory needs names only. Never fetch the user's memory, inbox or
        // unchanged prompts to calculate the update preview.
        let folders = Dictionary(grouping: templates.map(\.relativePath)) {
            ($0 as NSString).deletingLastPathComponent
        }
        let directories = folders.keys.sorted()
        return try await withThrowingTaskGroup(of: Set<String>.self) { group in
            var result = Set<String>()
            var next = 0
            func enqueue(_ folder: String) {
                let path = folder.isEmpty ? root : Self.joinPath(root, folder)
                let requested = folders[folder] ?? []
                group.addTask {
                    try Task.checkCancellation()
                    do {
                        let listing = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                            try await client.files(config: config, path: path)
                        }
                        try QuickDeployLocation.check(listing, expected: path)
                        let names = Set(listing.entries.filter {
                            !$0.isDirectory && $0.path == Self.joinPath(path, $0.name)
                        }.map(\.name))
                        return Set(requested.filter { names.contains(($0 as NSString).lastPathComponent) })
                    } catch HermesError.unexpectedStatus(_, 404) {
                        return []
                    }
                }
            }
            while next < min(5, directories.count) { enqueue(directories[next]); next += 1 }
            while let matches = try await group.next() {
                result.formUnion(matches)
                if next < directories.count { enqueue(directories[next]); next += 1 }
            }
            return result
        }
    }

    // MARK: - 服务器权限与实时资产盘点

    func probe(appState: AppState) async {
        let config = Self.targetConfig ?? appState.config
        guard config == appState.config else { return }
        await Self.$targetConfig.withValue(config) { await probeTarget(appState: appState) }
    }

    func refresh(appState: AppState) async {
        guard !isBusy else { return }
        await probe(appState: appState)
        guard let kit = package, let snapshot = probeSnapshot, deploymentLocation == probedLocation,
              deploymentConfig == appState.config else { return }
        if terminalPlugin || (includePlugin && hasCompletedRun),
           case .installed(let version, _) = pluginStatus, pluginEndpointsReady,
           let required = kit.pluginVersion, OneDayPluginSetupStore.compareVersion(version, to: required) >= 0 {
            terminalPlugin = false
            stepStates[.plugin] = .succeeded(summary: "已验证")
        }
        let mode: QuickDeployInstallMode = terminalFull ? .full : .core
        if terminalSkills && snapshot.targetSkillCount(for: mode) > 0 &&
            snapshot.installedSkillCount(for: mode) >= snapshot.targetSkillCount(for: mode) {
            terminalSkills = false
            stepStates[.skills] = .succeeded(summary: "已验证常驻技能数量")
        }
        if !terminalPlugin && !terminalSkills { uploadedFallbackZipPath = nil }
    }

    private func verifiedLocation(for appState: AppState) async throws -> QuickDeployLocation {
        let target = Self.targetConfig
        return try await appState.performDeploymentOperation(target: target) { client, config in
            async let listing = client.files(config: config, path: nil)
            async let current = client.activeProfile(config: config)
            async let profiles = client.profiles(config: config)
            let location = try await QuickDeployLocation.resolve(
                root: listing, current: current.current, profiles: profiles
            )
            var targets = [location.home + "/workspace", location.home + "/workspace/skills-library"]
            if case .fullDirectWrite(let skills, _) = location.capability {
                targets.append(skills)
            }
            for path in targets {
                do {
                    let value = try await client.files(config: config, path: path)
                    try QuickDeployLocation.check(value, expected: path)
                } catch HermesError.unexpectedStatus(_, 404) {
                    continue
                }
            }
            return location
        }
    }

    private func probeTarget(appState: AppState) async {
        probedLocation = nil
        probeError = nil
        probedConfig = Self.targetConfig
        probeSnapshot = nil
        installedVersion = nil
        inspectedMarker = nil
        pluginStatus = .unknown
        availableUpgrade = nil
        if deploymentConfig != nil, deploymentConfig != Self.targetConfig, !isDeploying { resetReport() }
        guard appState.phase == .connected, !appState.isDemo else {
            capability = .disconnected
            probeSnapshot = nil
            return
        }
        isProbing = true
        defer { isProbing = false }

        do {
            let location = try await verifiedLocation(for: appState)
            guard Self.targetConfig == appState.config,
                  let resolvedWorkspace = location.capability.workspaceRoot else { return }
            let plugin = await readPluginStatus(appState)
            if case .installed(let version, _) = plugin, pluginEndpointsReady,
               version == HodieReleaseInstall.Upgrade.previousVersion, sourceVerified, let kit = package,
               case .fullDirectWrite = location.capability,
               let metadata = try? await releaseMetadata(home: location.home, appState: appState) {
                availableUpgrade = HodieReleaseInstall.Upgrade(home: location.home, installed: version,
                    metadata: metadata, kit: kit, official: !isCustomPackage)
            }
            let markerPath = Self.joinPath(resolvedWorkspace, QuickDeployManagedMarker.fileName)
            let marker = try await existingFile(at: markerPath, appState: appState)
            guard Self.targetConfig == appState.config, !Task.isCancelled else { return }
            inspectedMarker = marker.flatMap { QuickDeployManagedMarker.decoded(from: $0) }
            guard marker == nil || inspectedMarker != nil else {
                probeError = "部署记录无法读取，未修改服务器。请检查工作区后重试。"
                return
            }
            installedVersion = inspectedMarker?.kitVersion
            pluginStatus = plugin
            probedLocation = location
            capability = location.capability

            guard package != nil else { return }
            async let existingSkillsTask = try? appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.skills(config: config)
            }
            async let existingJobsTask = try? appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                try await client.cronJobs(config: config)
            }
            guard let existingSkills = await existingSkillsTask, let existingJobs = await existingJobsTask else {
                if Self.targetConfig == appState.config { probeError = "部分已安装内容无法核实，请检查服务器权限后重试。" }
                return
            }

            let kit = package
            let installedKitCount = QuickDeployLocation.enabledCount(existingSkills, in: kit?.skills ?? [])
            let installedCoreCount = QuickDeployLocation.enabledCount(existingSkills, in: kit?.coreSkills ?? [])

            let templates = kit?.templateFiles ?? []
            let existingTemplates: Set<String>
            do {
                existingTemplates = try await existingTemplatePaths(templates, root: resolvedWorkspace, appState: appState)
            } catch {
                if Self.targetConfig == appState.config { probeError = "无法确认工作区现有文件，请检查访问权限。" }
                return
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
                totalCoreSkillCount: kit?.coreSkills.count ?? 0,
                totalAllSkillCount: kit?.skills.count ?? 0,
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
            probedLocation = nil
            probeError = (error as? HermesError)?.userMessage ?? error.localizedDescription
            capability = .disconnected
        }
    }

    // MARK: - 一键部署流水线（逐项实时滚动日志 + 诚实三态校验）

    func deploy(appState: AppState, confirmedUpgrade: HodieReleaseInstall.Upgrade? = nil,
                workspaceOnlyUpdate: Bool = false) async {
        await Self.$targetConfig.withValue(appState.config) {
            await deployTarget(appState: appState, confirmedUpgrade: confirmedUpgrade,
                               workspaceOnlyUpdate: workspaceOnlyUpdate)
        }
    }

    private func deployTarget(appState: AppState, confirmedUpgrade: HodieReleaseInstall.Upgrade?,
                              workspaceOnlyUpdate: Bool) async {
        guard let kit = package, canDeploy, confirmedUpgrade == selectedUpgrade else { return }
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
        terminalSkills = false
        terminalPlugin = false
        terminalFull = installMode == .full
        plan = [.prepare]
        if includePlugin && !workspaceOnlyUpdate { plan.append(.plugin) }
        if includeSkills { plan.append(.skills) }
        if includeTemplates { plan.append(.templates) }
        if includeCron { plan.append(.cron) }
        if includeTemplates { plan.append(.config) }
        plan.append(.verify)
        stepProgress = [:]
        currentProgressLabel = "正在初始化部署环境…"
        for step in QuickDeployStepID.allCases {
            stepStates[step] = .idle
        }
        stepStates[.prepare] = .running(detail: currentProgressLabel)
        Haptics.impact(.medium)

        defer {
            isDeploying = false
            for step in plan where stepStates[step]?.finished == false {
                stepStates[step] = .skipped(reason: "前置检查未通过")
            }
            hasCompletedRun = true
        }

        if case .unknown = capability {
            await probe(appState: appState)
        }

        do {
            let verified = try await verifiedLocation(for: appState)
            guard verified == probedLocation, deploymentConfig == appState.config else {
                throw QuickDeployLocation.Problem.changed
            }
            deploymentLocation = verified
            capability = verified.capability
        } catch {
            let message = (error as? HermesError)?.userMessage ?? error.localizedDescription
            stepStates[.prepare] = .failed(message: message)
            recordLog(category: "环境", name: "检查部署目录", status: .failed(message))
            notice = message
            Haptics.error()
            return
        }
        guard let workspaceRoot = deploymentLocation?.capability.workspaceRoot else { return }

        // 回读部署指纹标记：模板与配置两步的三档覆盖都以它为准
        markerDirty = false
        managedMarker = QuickDeployManagedMarker()
        if includeTemplates || includeSkills || includePlugin {
            guard await loadManagedMarker(workspaceRoot: workspaceRoot, appState: appState) else { return }
        }

        let incremental = !managedMarker.kitVersion.isEmpty
        if (includeTemplates || includeSkills || includePlugin),
           (inspectedMarker ?? QuickDeployManagedMarker()) != managedMarker {
            let message = "部署记录已变化，请重新检查后再更新。"
            stepStates[.prepare] = .failed(message: message)
            recordLog(category: "配置", name: "部署记录", status: .failed(message))
            notice = message
            return
        }
        // Step 1: 准备目录结构
        stepStates[.prepare] = .running(detail: "正在校验工作区目录…")
        var baseDirs: [String] = []
        if includeTemplates && !incremental {
            baseDirs = ["memory", "memory/people", "memory/scenes", "goals", "ideas", "briefings", "deliverables"]
        }
        if !incremental, includeSkills, installMode == .core, case .fullDirectWrite = capability {
            baseDirs.append("skills-library")
        }
        if !incremental, baseDirs.isEmpty, includeSkills {
            baseDirs.append("")
        }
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
        if !incremental { recordLog(category: "目录", name: "工作区基础目录", status: .succeeded("就绪")) }

        if workspaceOnlyUpdate {
            // A one-tap workspace update must never fall through to installing,
            // enabling or replacing a plugin if another client changes its state.
            let status = await readPluginStatus(appState)
            guard incremental, !includeCron, confirmedUpgrade == nil,
                  case .installed(let version, true) = status, version == kit.pluginVersion,
                  pluginEndpointsReady else {
                let message = "插件状态已变化，请重新检查后再更新。"
                stepStates[.prepare] = .failed(message: message)
                recordLog(category: "插件", name: "核对版本", status: .failed(message))
                notice = message
                return
            }
            pluginStatus = status
            recordLog(category: "插件", name: "有天", status: .skipped("已是最新"))
        } else if includePlugin {
            await stagePlugin(kit, root: workspaceRoot, appState: appState, upgrade: confirmedUpgrade)
            if confirmedUpgrade != nil, case .failed(let message) = stepStates[.plugin] {
                notice = message
                return
            }
        }
        // Step 2: 部署中文技能包
        if includeSkills {
            await deploySkillsStep(kit: kit, workspaceRoot: workspaceRoot, appState: appState)
        } else {
            stepStates[.skills] = .skipped(reason: "未勾选")
        }

        // Step 3: 初始化系统提示词、人格与工作区模板
        if includeTemplates {
            await deployTemplatesStep(kit: kit, workspaceRoot: workspaceRoot, appState: appState)
        } else {
            stepStates[.templates] = .skipped(reason: "未勾选")
        }

        // Step 4: 创建中文定时任务（按名称与关键词去重）
        if includeCron {
            await deployCronStep(kit: kit, appState: appState)
        } else {
            stepStates[.cron] = .skipped(reason: "未勾选")
        }

        // Step 5: 写服务器配置（底座提示词/编程段/平台提示/公网地址，三档覆盖）
        if includeTemplates {
            await deployConfigStep(kit: kit, appState: appState)
        } else {
            stepStates[.config] = .skipped(reason: "未勾选")
        }

        // 回写部署指纹标记（本轮写入/收编/保留的哈希落盘，下轮据此分档）
        await saveManagedMarkerIfNeeded(workspaceRoot: workspaceRoot, kit: kit, appState: appState)

        currentProgressLabel = "正在回读服务器状态…"
        stepStates[.verify] = .running(detail: currentProgressLabel)

        await probe(appState: appState)
        guard deploymentConfig == appState.config, deploymentLocation == probedLocation,
              probeSnapshot != nil, probeError == nil else {
            let reason = probeError ?? "未能确认部署后的服务器状态，请重新检查。"
            stepStates[.verify] = .failed(message: reason)
            recordLog(category: "检查", name: "回读", status: .failed(reason))
            notice = reason
            return
        }
        if includePlugin && !terminalPlugin && !pluginEndpointsReady {
            let reason = "插件尚未就绪，请查看插件步骤。"
            if case .failed = stepStates[.plugin] {} else {
                recordLog(category: "插件", name: "安装验证", status: .failed(reason))
            }
            stepStates[.verify] = .failed(message: reason)
            notice = reason
            return
        }
        stepStates[.verify] = .succeeded(summary: "已回读当前档案")
        currentProgressLabel = "校验完成"

        if needsTerminalFallback && failedCount == 0 {
            notice = "文件已上传，仍需在服务器终端安装并重新检查。"
            return
        }
        if !pendingChanges.isEmpty && failedCount == 0 {
            notice = "有 \(pendingChanges.count) 项修改需要确认。"
            Haptics.success()
            return
        }

        switch completedOutcome {
        case .allSucceeded:
            notice = "部署完成：成功 \(succeededCount) 项，跳过 \(skippedCount) 项，0 失败。"
            Haptics.success()
        case .partialFailure where failedCount == 0:
            notice = "部分项目已保留或需要后续操作，请查看部署记录。"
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

    private func stageArchive(_ kit: QuickDeployKitPackage, root: String, appState: AppState) async throws {
        guard kit.containsInstaller else { throw QuickDeployKitError.invalidKitStructure }
        if uploadedFallbackZipPath != nil { return }
        let path = Self.joinPath(root, "hodie-\(kit.sha256).zip")
        if let stored = try await existingFile(at: path, appState: appState) {
            guard stored == kit.archiveData else { throw HodieKitManifest.Problem.mismatch }
            uploadedFallbackZipPath = path
            return
        }
        let dataURL = "data:application/zip;base64," + kit.archiveData.base64EncodedString()
        try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
            try await client.uploadFile(config: config, path: path, dataURL: dataURL, overwrite: false)
        }
        uploadedFallbackZipPath = path
    }

    private func upgradePlugin(_ upgrade: HodieReleaseInstall.Upgrade, appState: AppState) async throws {
        typealias Problem = HodieReleaseInstall.Problem
        guard let location = deploymentLocation, upgrade.home == location.home, sourceVerified,
              !isCustomPackage, upgrade == selectedUpgrade, pluginEndpointsReady,
              case .installed(HodieReleaseInstall.Upgrade.previousVersion, _) = pluginStatus,
              let kit = package, kit.pluginRevision == upgrade.revision else { throw Problem.unknownSource }
        currentProgressLabel = "正在核对插件来源与安装检查结果…"
        stepStates[.plugin] = .running(detail: currentProgressLabel)
        let before = try await releaseMetadata(home: location.home, appState: appState)
        guard HodieReleaseInstall.Upgrade.matches(before, revision: HodieReleaseInstall.Upgrade.previousRevision)
        else { throw Problem.unknownSource }

        // Hermes checks the incoming tree before reporting a name collision. A force
        // install alone would implicitly accept a caution verdict. Never escalate a
        // scan warning, a permission failure, an ambiguous response or a timeout.
        do {
            _ = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                guard let native = client as? HermesClient else { throw Problem.unknownSource }
                return try await native.installHodieRelease(config: config, revision: upgrade.revision)
            }
            return
        } catch Problem.alreadyInstalled {
            currentProgressLabel = "正在检查原插件有无自定义文件…"
            stepStates[.plugin] = .running(detail: currentProgressLabel)
        }
        try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
            guard let native = client as? HermesClient else { throw Problem.unknownSource }
            try await upgrade.verifyFiles(client: native, config: config)
        }
        guard try await verifiedLocation(for: appState) == location,
              case .installed(HodieReleaseInstall.Upgrade.previousVersion, _) = await readPluginStatus(appState),
              pluginEndpointsReady, upgrade == selectedUpgrade else { throw Problem.unknownSource }
        let metadata = try await releaseMetadata(home: location.home, appState: appState)
        guard HodieReleaseInstall.Upgrade.matches(metadata, revision: HodieReleaseInstall.Upgrade.previousRevision)
        else { throw Problem.unknownSource }
        currentProgressLabel = "正在更新有天插件并重新加载…"
        stepStates[.plugin] = .running(detail: currentProgressLabel)
        _ = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
            guard let native = client as? HermesClient else { throw Problem.unknownSource }
            return try await native.installHodieRelease(config: config, revision: upgrade.revision, upgrade: upgrade)
        }
    }

    private func stagePlugin(_ kit: QuickDeployKitPackage, root: String, appState: AppState,
                             upgrade: HodieReleaseInstall.Upgrade?) async {
        currentProgressLabel = "正在核对有天插件…"
        stepStates[.plugin] = .running(detail: currentProgressLabel)
        do {
            guard let target = kit.pluginVersion else { throw QuickDeployKitError.invalidKitStructure }
            let status = await readPluginStatus(appState)
            pluginStatus = status
            if case .installed(let version, _) = status,
               OneDayPluginSetupStore.compareVersion(version, to: target) >= 0 {
                guard pluginEndpointsReady else { throw HodieReleaseInstall.Problem.needsRestart }
                stepStates[.plugin] = .succeeded(summary: "已启用")
                recordLog(category: "插件", name: "有天", status: .skipped("已安装并启用"))
                return
            }
            if let upgrade {
                do {
                    try await upgradePlugin(upgrade, appState: appState)
                } catch let issue as HodieReleaseInstall.Problem {
                    switch issue {
                    case .needsRestart, .unconfirmed, .interrupted, .versionMismatch: break
                    default: throw issue
                    }
                }
            } else if case .installed = status {
                throw HodieReleaseInstall.Problem.unknownSource
            } else if status == .disabled {
                currentProgressLabel = "正在启用有天插件…"
                stepStates[.plugin] = .running(detail: currentProgressLabel)
                try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.setAgentPluginEnabled(config: config, name: "oneday", enabled: true)
                }
            } else if status != .absent {
                throw QuickDeployPluginIssue.unavailable
            } else if sourceVerified, let revision = kit.pluginRevision {
                currentProgressLabel = "正在安装有天插件…"
                stepStates[.plugin] = .running(detail: currentProgressLabel)
                do {
                    _ = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                        guard let native = client as? HermesClient else { throw QuickDeployPluginIssue.unavailable }
                        return try await native.installHodieRelease(config: config, revision: revision)
                    }
                } catch let issue as HodieReleaseInstall.Problem {
                    switch issue {
                    case .needsRestart, .unconfirmed, .interrupted, .alreadyInstalled: break
                    default: throw issue
                    }
                }
            } else {
                // The native installer cannot accept an arbitrary local ZIP.
                guard isCustomPackage else { throw HodieReleaseInstall.Problem.invalidRevision }
                try await stageArchive(kit, root: root, appState: appState)
                terminalPlugin = true
                stepStates[.plugin] = .warning(summary: "本地包待确认安装")
                recordLog(category: "插件", name: "有天", status: .skipped("待确认本地包"))
                return
            }
            currentProgressLabel = "正在验证插件服务…"
            stepStates[.plugin] = .running(detail: currentProgressLabel)
            for attempt in 0..<4 {
                if attempt > 0 { try await Task.sleep(for: .seconds(attempt)) }
                pluginStatus = await readPluginStatus(appState)
                if case .installed(let version, _) = pluginStatus, pluginEndpointsReady,
                   OneDayPluginSetupStore.compareVersion(version, to: target) >= 0 {
                    if let upgrade {
                        let metadata = try await releaseMetadata(home: upgrade.home, appState: appState)
                        guard version == upgrade.version,
                              HodieReleaseInstall.Upgrade.matches(metadata, revision: upgrade.revision)
                        else { throw HodieReleaseInstall.Problem.unconfirmed }
                    }
                    await OneDayPluginSetupSession.shared.probeIfNeeded(config: appState.config, force: true)
                    stepStates[.plugin] = .succeeded(summary: upgrade == nil ? "已安装并启用" : "已更新并启用")
                    recordLog(category: "插件", name: "有天", status: .succeeded("已验证"))
                    return
                }
            }
            if case .installed(let version, _) = pluginStatus {
                if upgrade != nil && version == HodieReleaseInstall.Upgrade.previousVersion {
                    throw HodieReleaseInstall.Problem.unconfirmed
                }
                throw HodieReleaseInstall.Problem.needsRestart
            }
            throw HodieReleaseInstall.Problem.unconfirmed
        } catch {
            let message = (error as? HermesError)?.userMessage ?? error.localizedDescription
            stepStates[.plugin] = .failed(message: message)
            recordLog(category: "插件", name: "有天", status: .failed(message))
        }
    }

    private enum QuickDeployPluginIssue: LocalizedError {
        case unavailable
        var errorDescription: String? { "无法确认已有插件，未执行覆盖。请检查插件管理权限。" }
    }

    private struct SkillResult: Sendable {
        let name: String
        let changed: Bool
        let failure: String?
    }

    private func syncSkill(_ skill: QuickDeploySkillBundle, root: String, appState: AppState) async -> SkillResult {
        let files = skill.filesToUpdate(root: root, marker: managedMarker)
        let skillDir = Self.joinPath(root, skill.folderName)
        var firstError: String?
        var changed = false
        do {
            let found: FilesListing?
            do {
                found = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.files(config: config, path: skillDir)
                }
            } catch HermesError.unexpectedStatus(_, 404) {
                found = nil
            }
            if let found {
                try QuickDeployLocation.check(found, expected: skillDir)
            } else {
                try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    try await client.makeDirectory(config: config, path: skillDir)
                }
            }
            // 同名目录不能证明来自部署包。先检查全部现有文件，避免覆盖用户版本。
            var writes: [(QuickDeploySkillBundle.FileItem, Bool)] = []
            for file in files {
                let path = Self.joinPath(skillDir, file.relativePath)
                let current = found == nil ? nil : try await existingFile(at: path, appState: appState)
                if let current {
                    if current == file.data {
                        managedMarker.files[path] = .init(writtenHash: QuickDeployTierPlanner.sha256Hex(data: file.data))
                        markerDirty = true
                        continue
                    }
                    guard managedMarker.files[path]?.writtenHash == QuickDeployTierPlanner.sha256Hex(data: current) else {
                        firstError = "保留已有内容，未覆盖 \(file.relativePath)"
                        break
                    }
                }
                writes.append((file, current != nil))
            }
            if firstError == nil {
                var prepared: Set<String> = []
                for (file, overwrite) in writes {
                    let fileFull = Self.joinPath(skillDir, file.relativePath)
                    let parent = (fileFull as NSString).deletingLastPathComponent
                    if parent != skillDir, prepared.insert(parent).inserted {
                        try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                            try await client.makeDirectory(config: config, path: parent)
                        }
                    }
                    let dataURL = Self.makeDataURL(data: file.data, path: file.relativePath)
                    try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                        try await client.uploadFile(config: config, path: fileFull, dataURL: dataURL,
                                                    overwrite: overwrite)
                    }
                    changed = true
                    managedMarker.files[fileFull] = .init(writtenHash: QuickDeployTierPlanner.sha256Hex(data: file.data))
                    markerDirty = true
                }
            }
        } catch {
            firstError = (error as? HermesError)?.userMessage ?? error.localizedDescription
        }
        return SkillResult(name: skill.displayName, changed: changed, failure: firstError)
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
            let libRoot = Self.joinPath(workspaceRoot, "skills-library")
            let activeChanges = activeSkills.filter { !$0.filesToUpdate(root: skillsRoot, marker: managedMarker).isEmpty }
            let libraryChanges = librarySkills.filter { !$0.filesToUpdate(root: libRoot, marker: managedMarker).isEmpty }
            let totalSkills = activeChanges.count + libraryChanges.count
            skippedCount += activeSkills.count + librarySkills.count - totalSkills
            guard totalSkills > 0 else {
                stepStates[.skills] = .skipped(reason: "技能没有变化")
                return
            }
            do {
                if managedMarker.kitVersion.isEmpty || !managedMarker.files.keys.contains(where: { $0.hasPrefix(skillsRoot + "/") }) {
                    try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                        try await client.makeDirectory(config: config, path: skillsRoot)
                    }
                }
            } catch {
                let detail = (error as? HermesError)?.userMessage ?? error.localizedDescription
                stepStates[.skills] = .failed(message: detail)
                recordLog(category: "技能包", name: "创建常驻目录", status: .failed(detail))
                return
            }

            var processedSkills = 0
            var succeededSkills = 0
            var failedSkills = 0
            var retainedActive = 0
            var activeDirectories: Set<String> = []
            if !libraryChanges.isEmpty {
                do {
                    let current = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                        try await client.files(config: config, path: skillsRoot)
                    }
                    try QuickDeployLocation.check(current, expected: skillsRoot)
                    activeDirectories = Set(current.entries.filter(\.isDirectory).map(\.name))
                } catch {
                    let detail = (error as? HermesError)?.userMessage ?? error.localizedDescription
                    stepStates[.skills] = .failed(message: detail)
                    recordLog(category: "技能包", name: "核对常驻目录", status: .failed(detail))
                    return
                }
            }

            func uploadSkillGroup(
                _ group: [QuickDeploySkillBundle],
                destinationRoot: String,
                tag: String
            ) async {
                let selected = group.filter { skill in
                    guard destinationRoot == libRoot, activeDirectories.contains(skill.folderName) else { return true }
                    retainedActive += 1
                    processedSkills += 1
                    recordLog(category: tag, name: skill.displayName, status: .skipped("保留已启用的技能"))
                    return false
                }
                currentProgressLabel = "正在核对\(tag)…"
                stepStates[.skills] = .running(detail: currentProgressLabel)
                await withTaskGroup(of: SkillResult.self) { requests in
                    var next = 0
                    func enqueue(_ skill: QuickDeploySkillBundle) {
                        requests.addTask { [self] in
                            await syncSkill(skill, root: destinationRoot, appState: appState)
                        }
                    }
                    while next < min(5, selected.count) { enqueue(selected[next]); next += 1 }
                    for await result in requests {
                        processedSkills += 1
                        stepProgress[.skills] = Double(processedSkills) / Double(max(1, totalSkills))
                        currentProgressLabel = "\(tag) · \(result.name)（\(processedSkills)/\(totalSkills)）"
                        stepStates[.skills] = .running(detail: currentProgressLabel)
                        if let err = result.failure {
                            failedSkills += 1
                            recordLog(category: tag, name: result.name, status: .failed(err))
                        } else {
                            succeededSkills += 1
                            recordLog(category: tag, name: result.name, status: result.changed
                                ? .succeeded("已同步") : .skipped("已是最新"))
                        }
                        if next < selected.count { enqueue(selected[next]); next += 1 }
                    }
                }
            }

            await uploadSkillGroup(activeChanges, destinationRoot: skillsRoot, tag: "常驻技能")
            if !libraryChanges.isEmpty {
                await uploadSkillGroup(libraryChanges, destinationRoot: libRoot, tag: "技能库")
            }

            guard let verifiedSkills = try? await appState.performDeploymentOperation(target: Self.targetConfig, { client, config in
                try await client.skills(config: config)
            }) else {
                stepStates[.skills] = .warning(summary: "核对通过 \(succeededSkills) 本，失败 \(failedSkills) 本；服务端识别情况尚未确认")
                return
            }
            let verifiedCount = QuickDeployLocation.enabledCount(verifiedSkills, in: activeSkills)

            if failedSkills == 0 && retainedActive > 0 {
                stepStates[.skills] = .warning(summary: "保留了原有的 \(retainedActive) 项常驻技能，未自动停用")
            } else if failedSkills == 0 && verifiedCount < activeSkills.count {
                stepStates[.skills] = .warning(summary: "已核对 \(succeededSkills) 本，服务端已启用 \(verifiedCount)/\(activeSkills.count) 本常驻技能")
            } else if failedSkills == 0 {
                stepStates[.skills] = .succeeded(
                    summary: "成功 \(succeededSkills) 本（服务端已启用 \(verifiedCount) 本）"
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
            currentProgressLabel = "正在上传技能到工作区…"
            stepStates[.skills] = .running(detail: currentProgressLabel)
            do {
                try await stageArchive(kit, root: workspaceRoot, appState: appState)
                terminalSkills = true
                stepStates[.skills] = .warning(summary: "已上传，受目录权限限制，待终端安装")
                recordLog(category: "技能包", name: "压缩包已上传至工作区", status: .skipped("待终端安装"))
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
        let canRecordVersion = (includeTemplates || includeSkills || includePlugin) && !hasAnyStepError && failedCount == 0 && !needsTerminalFallback &&
            pendingChanges.isEmpty && (!includePlugin || pluginEndpointsReady)
        if canRecordVersion && managedMarker.kitVersion != kit.versionLabel {
            managedMarker.kitVersion = kit.versionLabel
            markerDirty = true
        }
        guard markerDirty else { return }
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
        stockFormatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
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
                    let previousHash = managedMarker.files[tpl.relativePath]?.writtenHash
                    let customHome = homeOld.map {
                        $0 != tpl.data && QuickDeployTierPlanner.sha256Hex(data: $0) != previousHash
                    } ?? false
                    if customHome {
                        recordLog(category: "提示词", name: tpl.relativePath, status: .skipped("已保留家目录中的自定义版本"))
                    } else if let homeOld, homeOld != tpl.data {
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
                    if !customHome && homeOld != tpl.data {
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
                if let native = client as? HermesClient {
                    return try await native.fileData(config: config, path: path, revalidate: true)
                }
                return try await client.fileData(config: config, path: path)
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
        let changes = templateChanges(kit, marker: managedMarker)
        let total = changes.count
        skippedCount += kit.templateFiles.count - total
        guard total > 0 else {
            stepStates[.templates] = .skipped(reason: "提示词与模板没有变化")
            return
        }
        for (idx, tpl) in changes.enumerated() {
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
            if existingData != nil && ["MEMORY.md", "INBOX.md"].contains(tpl.relativePath) {
                alreadyCurrent += 1
                recordLog(category: categoryTag, name: tpl.relativePath, status: .skipped("保留已有工作区记录"))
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
                if currentHash == newHash && managedMarker.files[tpl.relativePath]?.writtenHash != newHash {
                    managedMarker.files[tpl.relativePath] = .init(writtenHash: newHash)
                    markerDirty = true
                }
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
            stepProgress[.templates] = Double(idx + 1) / Double(max(1, total))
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

        let jobs = kit.cronPresets.filter { selectedJobs.contains($0.id) }
        for (idx, preset) in jobs.enumerated() {
            stepProgress[.cron] = Double(idx) / Double(jobs.count)
            currentProgressLabel = "配置定时任务 \(preset.name)（\(idx + 1)/\(jobs.count)）"
            stepStates[.cron] = .running(detail: currentProgressLabel)

            if Self.matchesExistingCron(preset, existingJobs: existingJobs) {
                skipped += 1
                recordLog(category: "定时", name: preset.name, status: .skipped("已存在"))
                continue
            }

            do {
                let (job, sourceConfig) = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
                    guard let native = client as? HermesClient else { throw QuickDeployLocation.Problem.changed }
                    let job = try await native.createDeploymentJob(config: config, preset: preset)
                    return (job, config)
                }
                existingJobs.append(job)
                appState.sharedCronStore().noteOfficialDeployment(jobID: job.id, config: sourceConfig)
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

        let domain = QuickDeployConfigAccess.normalizedPublicURL(publicDomain)
        let items = configChanges(kit, marker: managedMarker)
        skippedCount += configItems(kit).count - items.count
        lastConfigItems = items

        guard !items.isEmpty else {
            stepStates[.config] = .skipped(
                reason: kit.deployConfig == nil ? "包内无写配置清单" : "设置没有变化"
            )
            return
        }

        let raw: [String: JSONValue]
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
            let components = item.keyPath.split(separator: ".")
            let incompatibleParent = (1..<max(1, components.count)).contains { depth in
                let key = components.prefix(depth).joined(separator: ".")
                guard let value = QuickDeployConfigAccess.value(in: raw, keyPath: key) else { return false }
                if case .object = value { return false }
                return true
            }
            guard !incompatibleParent else {
                failedItems += 1
                recordLog(category: "配置", name: item.label, status: .failed("现有配置结构不同，已保留原值"))
                continue
            }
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
                staged.append(item)
            case .alreadyCurrent:
                already += 1
                if current == item.newValue && managedMarker.config[item.keyPath]?.writtenHash != newHash {
                    managedMarker.config[item.keyPath] = .init(writtenHash: newHash)
                    markerDirty = true
                }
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
                let toWrite = QuickDeployConfigAccess.patch(staged)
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

        if domain == nil && managedMarker.kitVersion.isEmpty {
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
        guard let deploymentLocation, let workspaceRoot = deploymentLocation.capability.workspaceRoot else { return }
        do {
            guard try await self.verifiedLocation(for: appState) == deploymentLocation else {
                throw QuickDeployLocation.Problem.changed
            }
        } catch {
            notice = (error as? HermesError)?.userMessage ?? error.localizedDescription
            return
        }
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
                let raw = try await appState.performDeploymentOperation(target: Self.targetConfig) { client, config in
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
                        stagedItems.append(item)
                    }
                }
                if !stagedItems.isEmpty {
                    let toWrite = QuickDeployConfigAccess.patch(stagedItems)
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
        guard let zipPath = uploadedFallbackZipPath, let location = deploymentLocation else { return "" }
        guard let package else { return "" }
        return QuickDeployLocation.shellCommand(home: location.home, zip: zipPath, full: terminalFull,
            digest: package.sha256, skills: terminalSkills, plugin: terminalPlugin)
    }

    nonisolated private static func joinPath(_ root: String, _ relative: String) -> String {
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
            if (target.contains("早报") || target == "oneday-feed-daily") && (existing.contains("每日早报") || existing.contains("每日动态")) {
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
    @Environment(\.settingsRowSurface) private var rowSurface

    static let minimumReleaseSource = "https://raw.githubusercontent.com/yyyyymmmmm/oneday-app/a2391f8c2aa8fb86f97a15c3953a390b8a1c5997/Distribution/Hodie/hodie-kit.json"
    static let releaseSource = "https://raw.githubusercontent.com/yyyyymmmmm/oneday-app/main/Distribution/Hodie/hodie-kit.json"

    @State private var store = QuickDeployStore()
    @State private var showingFileImporter = false
    @State private var showingLogSheet = false
    @State private var deployLogShareItem: FileShareItem?
    @State private var showingPendingSheet = false
    @State private var pendingChoices: [String: Bool] = [:]
    @State private var toast: AppToast?
    @State private var confirmDeploy = false
    @State private var pendingUpgrade: HodieReleaseInstall.Upgrade?
    @State private var showScope = false
    @State private var showJobs = false
    @State private var showMore = false
    @State private var showPackageDetails = false
    @State private var showDomain = false
    @State private var showSteps = false

    var body: some View {
        List {
            overview
            if store.isDeploying || store.hasCompletedRun { reportSection }
            if !store.isDeploying {
                if needsCommand { terminalFallbackSection }
                if store.package != nil { optionsSection }
                moreSection
                if verifiedRun { completionSection }
            }
        }
        .settingsListLayout(minimumRowHeight: 48)
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
        .navigationTitle("部署中心")
        .modifier(SettingsDetailTitle())
        .navigationBarBackButtonHidden(store.isDeploying)
        .interactiveDismissDisabled(store.isDeploying)
        .confirmationDialog(L10n.string(pendingUpgrade == nil ? "确认部署到当前档案？" : "确认更新有天插件？"),
                            isPresented: $confirmDeploy, titleVisibility: .visible) {
            if let upgrade = pendingUpgrade {
                Button("确认更新并部署") { startDeployment(upgrade: upgrade) }
                    .accessibilityIdentifier("hodie.deployment.plugin.confirmUpgrade")
            } else {
                Button("开始部署") { startDeployment(upgrade: nil) }
            }
            Button("取消", role: .cancel) { pendingUpgrade = nil }
        } message: {
            Text(confirmationMessage)
        }
        .sheet(isPresented: $showingLogSheet) { deployLogsSheet }
        .sheet(isPresented: $showingPendingSheet) { pendingDecisionsSheet }
        .appToast($toast)
        .task(id: appState.accountGeneration) {
            confirmDeploy = false
            pendingUpgrade = nil
            if store.package == nil && !store.isLoading {
                await store.download(source: Self.releaseSource)
            }
            if !Task.isCancelled { await store.refresh(appState: appState) }
        }
        .refreshable { await store.refresh(appState: appState) }
        .fileImporter(isPresented: $showingFileImporter, allowedContentTypes: [.zip], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    Task {
                        await store.importCustomZip(from: url)
                        await store.refresh(appState: appState)
                    }
                }
            case .failure(let error):
                toast = .error(error.localizedDescription)
            }
        }
    }

    private var target: String {
        [appState.config?.host, store.targetProfile].compactMap { $0 }.joined(separator: " · ")
    }

    private var selectedItems: String {
        var names: [String] = []
        if store.includePlugin { names.append(L10n.string("有天插件")) }
        if store.includeSkills { names.append(L10n.string(store.installMode == .core ? "常用技能" : "全部技能")) }
        if store.includeTemplates { names.append(L10n.string("提示词与模板")) }
        if store.includeCron { names.append(L10n.format("%lld 个定时任务", Int64(store.selectedJobs.count))) }
        return names.formatted(.list(type: .and).locale(AppLocale.uiLocale))
    }

    private var directWorkspaceUpdate: Bool {
        guard recommended, !store.includeCron, !store.isCustomPackage, store.selectedUpgrade == nil,
              store.publicDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              case .installed(let version, true) = store.pluginStatus,
              version == store.package?.pluginVersion, store.pluginEndpointsReady,
              let changes = store.updateSummary, !changes.isEmpty else { return false }
        return true
    }

    private func startDeployment(upgrade: HodieReleaseInstall.Upgrade?, workspaceOnly: Bool = false) {
        guard store.canDeploy, !needsProbe, upgrade == store.selectedUpgrade else { return }
        showScope = false
        showMore = false
        showJobs = false
        showSteps = false
        Task { await store.deploy(appState: appState, confirmedUpgrade: upgrade, workspaceOnlyUpdate: workspaceOnly) }
    }

    private var confirmationMessage: String {
        var lines = [target, selectedItems]
        if let summary = store.updateSummary, !summary.isEmpty { lines.append(L10n.format("只更新%@。", summary)) }
        if !store.includeCron { lines.append(L10n.string("不会新增定时任务。")) }
        if let upgrade = pendingUpgrade {
            lines.append(L10n.format("将从 v%@ 更新至 v%@，替换插件代码。Hermes 可能重新加载，聊天可能短暂中断。", HodieReleaseInstall.Upgrade.previousVersion, upgrade.version))
            lines.append(L10n.string("插件目录内的自定义文件有被覆盖的风险。检测到文件修改或扫描警告时将停止更新。"))
        }
        if store.includeTemplates { lines.append(L10n.string("保留你改过的模板和设置，替换前会单独询问。")) }
        if store.includePlugin { lines.append(L10n.string("有天插件可访问当前档案，并使用已授权的设备功能。")) }
        if store.isCustomPackage { lines.append(L10n.string("本地文件未经官方校验，请确认来源可信。")) }
        return lines.joined(separator: "\n")
    }

    private var needsProbe: Bool {
        appState.phase != .connected || appState.isDemo || store.targetProfile == nil ||
            store.probeError != nil || store.probeSnapshot == nil
    }

    private var hasCurrentPlugin: Bool {
        guard case .installed(let version, _) = store.pluginStatus, !version.isEmpty,
              let required = store.package?.pluginVersion else { return false }
        return OneDayPluginSetupStore.compareVersion(version, to: required) >= 0
    }

    private var needsCommand: Bool {
        store.needsTerminalFallback && (store.terminalSkills || (store.terminalPlugin && !hasCurrentPlugin))
    }

    private var verifiedRun: Bool {
        guard store.runOutcome == .allSucceeded, !needsProbe, !store.needsTerminalFallback,
              store.pendingChanges.isEmpty, store.failedCount == 0 else { return false }
        if store.includePlugin {
            guard hasCurrentPlugin, store.pluginEndpointsReady, case .installed(_, true) = store.pluginStatus else { return false }
        }
        return store.alreadyDeployed
    }

    private var status: (title: String, tone: SettingsStatusTone) {
        if store.isDeploying { return ("部署中", .neutral) }
        if store.isLoading { return ("正在准备", .neutral) }
        if store.isProbing { return ("检查中", .neutral) }
        if appState.phase != .connected || appState.isDemo { return ("未连接", .neutral) }
        if store.loadError != nil || store.probeError != nil { return ("待重试", .warning) }
        if store.failedCount > 0 { return ("有项目失败", .error) }
        if needsCommand || !store.pendingChanges.isEmpty { return ("待处理", .warning) }
        if store.includePlugin, case .installed(_, false) = store.pluginStatus, hasCurrentPlugin {
            return ("待确认", .warning)
        }
        if store.targetProfile != nil && store.alreadyDeployed { return ("已安装", .healthy) }
        if let installed = store.installedVersion, !installed.isEmpty {
            return installed == store.package?.versionLabel ? ("待完善", .warning) : ("有更新", .warning)
        }
        return store.targetProfile == nil ? ("待检查", .neutral) : ("待部署", .neutral)
    }

    private var pluginSummary: String {
        if store.isProbing && store.targetProfile == nil { return L10n.string("正在检查…") }
        switch store.pluginStatus {
        case .absent: return L10n.string("未安装")
        case .unknown: return L10n.string("待检查")
        case .disabled: return L10n.string("已安装，未启用")
        case .unavailable: return L10n.string("暂时无法确认")
        case .installed(_, let verified):
            if !store.pluginEndpointsReady {
                return L10n.string(store.gatewayReady == false ? "已安装 · 网关未加载" : "已启用 · 服务待确认")
            }
            if !hasCurrentPlugin { return L10n.string("有更新") }
            if store.gatewayReady == false { return L10n.string("已安装 · 网关未加载") }
            if store.chatToolsReady == false { return L10n.string("已启用 · 当前聊天工具未加载") }
            return L10n.string(verified ? "已启用" : "已启用 · 工具待验证")
        }
    }

    private var overview: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox.fill")
                    .font(.title2)
                    .foregroundStyle(DesignTokens.accent)
                    .frame(width: 44, height: 44)
                    .background(DesignTokens.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 13))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text("有天").font(.title3.weight(.semibold))
                        if let version = store.installedVersion, !version.isEmpty {
                            Text(version).font(.subheadline).foregroundStyle(DesignTokens.secondaryText)
                                .accessibilityLabel("已安装 \(version)")
                                .accessibilityIdentifier("hodie.deployment.installed")
                        } else if let version = store.package?.versionLabel, !version.isEmpty {
                            Text(version).font(.subheadline).foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    if let profile = store.targetProfile, !profile.isEmpty {
                        Text(target).font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                            .accessibilityLabel("当前档案")
                            .accessibilityValue(target)
                            .accessibilityIdentifier("hodie.deployment.profile")
                    } else {
                        Text(appState.config?.host ?? L10n.string("请先连接服务器")).font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                Spacer(minLength: 0)
                SettingsStatusPill(text: L10n.string(status.title), tone: status.tone)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.string(status.title))
                    .accessibilityIdentifier("hodie.deployment.status")
            }
            .padding(.vertical, 7)

            if store.isLoading {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.loadStatus).font(.subheadline)
                    ProgressView(value: store.downloadProgress).tint(DesignTokens.accent)
                }
                .padding(.vertical, 5)
            } else if !store.isDeploying {
                LabeledContent("有天插件", value: pluginSummary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("有天插件")
                    .accessibilityValue(pluginSummary)
                    .accessibilityIdentifier("hodie.deployment.plugin.status")
                if let upgrade = store.availableUpgrade {
                    Text(L10n.format("可从 v%@ 更新至 v%@", HodieReleaseInstall.Upgrade.previousVersion, upgrade.version))
                        .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                        .accessibilityIdentifier("hodie.deployment.plugin.upgrade")
                } else if case .installed(let version, _) = store.pluginStatus, store.pluginEndpointsReady {
                    if hasCurrentPlugin {
                        LabeledContent("有天插件版本", value: version)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("有天插件版本")
                            .accessibilityValue(version)
                            .accessibilityIdentifier("hodie.deployment.plugin.version")
                    } else if store.includePlugin {
                        Text("无法核对原插件的来源或版本，已暂停更新。可在自定义范围内取消勾选插件。")
                            .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                if let summary = store.updateSummary, !summary.isEmpty, !store.hasCompletedRun {
                    Text(L10n.format("只更新%@，保留你改过的内容。", summary))
                        .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                        .accessibilityIdentifier("hodie.deployment.changes")
                }
                if case .installed(let version, _) = store.pluginStatus,
                   let mounted = store.dashboardVersion, mounted != version {
                    Text(L10n.format("管理服务仍在运行 v%@，重启 Dashboard 后会加载 v%@。无需重新安装插件。", mounted, version))
                        .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                        .accessibilityIdentifier("hodie.deployment.dashboard.pendingRestart")
                }
                if store.chatToolsReady == false && store.gatewayReady == true {
                    Text("当前主聊没有加载全部有天工具。可以新建对话使用，已有消息会保留。")
                        .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                }
            }

            if !store.isBusy {
                if store.invalidDomain && (!showMore || !showDomain) {
                    problem("请在更多选项中检查公网域名，或将它留空。")
                } else if store.loadError != nil {
                    problem("未能读取部署包。请重试，或从更多选项导入可信的本地文件。")
                } else if appState.phase != .connected || appState.isDemo {
                    problem("请先连接 Hermes 服务器，再检查部署状态。")
                } else if store.probeError != nil || store.targetProfile == nil {
                    problem("未能确认服务器上的安装情况。请检查连接和当前档案的权限。")
                } else if let installed = store.installedVersion, let latest = store.package?.versionLabel,
                          installed != latest, !latest.isEmpty {
                    Text(L10n.format("已安装 %@，本次可部署 %@。", installed, latest))
                        .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                }
            }
        }
        .listRowBackground(rowSurface)
    }

    private func problem(_ message: String) -> some View {
        Label {
            Text(L10n.string(message)).font(.footnote).foregroundStyle(DesignTokens.primaryText)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle").foregroundStyle(DesignTokens.warning)
        }
        .padding(.vertical, 4)
    }

    private var recommended: Bool {
        store.includePlugin && store.includeSkills && store.includeTemplates && store.installMode == .core
    }

    private var optionsSection: some View {
        Section {
            expansion("自定义范围", symbol: "slider.horizontal.3",
                      value: recommended ? "推荐方案" : "已自定义", id: "scope", open: $showScope)
            if showScope {
                if store.package?.pluginVersion != nil {
                    Toggle("有天插件", isOn: $store.includePlugin)
                    .accessibilityIdentifier("hodie.deployment.plugin")
                }
                if store.package?.skills.isEmpty == false {
                    Toggle("技能包", isOn: $store.includeSkills)
                        .accessibilityIdentifier("hodie.deployment.skills")
                    if store.includeSkills {
                        Picker("启用技能", selection: $store.installMode) {
                            Text("常用技能（推荐）").tag(QuickDeployInstallMode.core)
                            Text("全部技能").tag(QuickDeployInstallMode.full)
                        }
                        .accessibilityIdentifier("hodie.deployment.mode")
                    }
                }
                if store.package?.templateFiles.isEmpty == false {
                    Toggle("提示词与模板", isOn: $store.includeTemplates)
                        .accessibilityIdentifier("hodie.deployment.templates")
                }
                if !recommended && !store.isCustomPackage {
                    Button("恢复推荐范围") {
                        store.installMode = .core
                        store.includePlugin = store.package?.pluginVersion != nil
                        store.includeSkills = store.package?.skills.isEmpty == false
                        store.includeTemplates = store.package?.templateFiles.isEmpty == false
                    }
                }
            }
            if let jobs = store.package?.cronPresets, !jobs.isEmpty {
                expansion("定时任务", symbol: "calendar.badge.clock",
                          value: store.selectedJobs.isEmpty ? L10n.string("不新增") : L10n.format("已选 %lld 项", Int64(store.selectedJobs.count)),
                          id: "jobs", open: $showJobs)
                if showJobs {
                    ForEach(jobs) { job in
                        Toggle(isOn: Binding(get: { store.selectedJobs.contains(job.id) }, set: { enabled in
                            if enabled { store.selectedJobs.insert(job.id) } else { store.selectedJobs.remove(job.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(job.name == "oneday-feed-daily" ? L10n.string("工作日早报") : job.name)
                                Text(scheduleLabel(job)).font(.caption).foregroundStyle(DesignTokens.secondaryText)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    Text("已有同名任务会保留。取消选择不会删除服务器上的任务。")
                        .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                }
            }
        } footer: {
            if selectedItems.isEmpty {
                Text("请至少选择一项。")
            } else {
                Text(L10n.format("本次部署包括%@。", selectedItems))
            }
        }
        .tint(DesignTokens.accent)
        .disabled(store.isBusy)
        .listRowBackground(rowSurface)
    }

    private func scheduleLabel(_ job: QuickDeployCronPreset) -> String {
        let times = ["30 8 * * 1-5": "工作日 08:30", "30 21 * * *": "每日 21:30",
                     "30 23 * * *": "每日 23:30", "30 20 * * 0": "周日 20:30"]
        let time = times[job.schedule].map { L10n.string($0) } ?? job.schedule
        return time + " · " + (job.timezone ?? L10n.string("服务器时区"))
    }

    private func expansion(_ title: String, symbol: String, value: String = "", id: String,
                           open: Binding<Bool>) -> some View {
        Button {
            open.wrappedValue.toggle()
        } label: {
            HStack(spacing: 10) {
                SettingsRowIcon(symbol: symbol)
                Text(L10n.string(title)).foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: 4)
                if !value.isEmpty {
                    Text(L10n.string(value)).font(.subheadline).foregroundStyle(DesignTokens.secondaryText)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DesignTokens.tertiaryText)
                    .rotationEffect(.degrees(open.wrappedValue ? 90 : 0))
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.string(title))
        .accessibilityValue(L10n.string(value))
        .accessibilityHint(L10n.string(open.wrappedValue ? "轻点收起" : "轻点展开"))
        .accessibilityIdentifier("hodie.deployment." + id)
    }

    private var moreSection: some View {
        Section {
            expansion("更多选项", symbol: "ellipsis.circle", id: "more", open: $showMore)
            if showMore {
                if let kit = store.package {
                    Text(store.isCustomPackage ? L10n.format("本地文件 · %@", kit.versionLabel) : "GitHub · " + kit.versionLabel)
                        .font(.subheadline.weight(.medium))
                        .accessibilityIdentifier("hodie.deployment.release")
                    expansion("文件与校验", symbol: "checkmark.shield", id: "checksum", open: $showPackageDetails)
                    if showPackageDetails {
                        Text(kit.sourceName).font(.footnote).textSelection(.enabled)
                        Text(L10n.string(store.isCustomPackage ? "本地文件未经官方校验。" : "已核对清单、大小与 SHA-256。")
                             + " " + L10n.format("%@ 字节", kit.archiveData.count.formatted(.number.locale(AppLocale.uiLocale))))
                            .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                        Text(kit.sha256).font(.caption.monospaced()).textSelection(.enabled)
                            .accessibilityIdentifier("hodie.deployment.digest")
                    }
                }
                if let snapshot = store.probeSnapshot {
                    DisclosureGroup("服务器上的已有内容") {
                        inventoryRow("技能", snapshot.installedSkillCount(for: store.installMode),
                                     snapshot.targetSkillCount(for: store.installMode))
                        inventoryRow("提示词", snapshot.installedPromptCount, snapshot.totalPromptCount)
                        inventoryRow("模板", snapshot.installedWorkspaceTemplateCount, snapshot.totalWorkspaceTemplateCount)
                        inventoryRow("定时任务", snapshot.installedCronCount, snapshot.totalCronCount)
                    }
                }
                if store.includeTemplates && store.package != nil {
                    DisclosureGroup("公网域名（选填）", isExpanded: $showDomain) {
                        TextField("例如 hermes.example.com", text: $store.publicDomain)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .settingsFieldLabel("公网域名")
                        Text("仅当外部服务需要回到你的服务器完成授权时填写。留空会保留原设置。")
                            .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                        if store.invalidDomain { problem("请填写有效的 HTTPS 域名，或留空。") }
                    }
                }
                if let error = store.loadError ?? store.probeError {
                    Text(FeedbackDiagnosticSnapshot.scrub(error)).font(.footnote).textSelection(.enabled)
                }
                Button(L10n.string(store.isCustomPackage ? "切回官方版本" : "检查新版")) {
                    Task { await fetchRelease() }
                }
                .disabled(!canReplacePackage)
                Button("导入本地包") { showingFileImporter = true }
                    .disabled(!canReplacePackage)
            }
        }
        .tint(DesignTokens.accent)
        .listRowBackground(rowSurface)
    }

    private func inventoryRow(_ name: String, _ installed: Int, _ total: Int) -> some View {
        LabeledContent { Text("\(installed) / \(total)").monospacedDigit() } label: { Text(L10n.string(name)) }
    }

    private var canReplacePackage: Bool {
        !store.isBusy && store.pendingChanges.isEmpty && !store.needsTerminalFallback
    }

    private func fetchRelease() async {
        guard canReplacePackage else { return }
        await store.download(source: Self.releaseSource)
        await store.refresh(appState: appState)
    }

    private var currentStep: QuickDeployStepID? {
        store.plan.first { step in
            if case .running = store.stepStates[step] ?? .idle { return true }
            return false
        }
    }

    private func stepTitle(_ step: QuickDeployStepID) -> String {
        switch step {
        case .prepare: return L10n.string("确认服务器和档案")
        case .plugin: return L10n.string("安装有天插件")
        case .skills: return L10n.string("准备技能")
        case .templates: return L10n.string("整理提示词与模板")
        case .cron: return L10n.string("添加定时任务")
        case .config: return L10n.string("应用设置")
        case .verify: return L10n.string("核对安装结果")
        }
    }

    private var pendingCount: Int {
        var count = store.pendingChanges.count
        if store.terminalSkills { count += 1 }
        if store.terminalPlugin { count += 1 }
        else if store.includePlugin, case .installed(_, false) = store.pluginStatus { count += 1 }
        return count
    }

    private var summary: String {
        var counts = [L10n.format("成功 %lld 项", Int64(store.succeededCount)), L10n.format("失败 %lld 项", Int64(store.failedCount))]
        if pendingCount > 0 { counts.append(L10n.format("待处理 %lld 项", Int64(pendingCount))) }
        if store.skippedCount > 0 { counts.append(L10n.format("跳过 %lld 项", Int64(store.skippedCount))) }
        return counts.joined(separator: " · ")
    }

    private var resultTitle: String {
        if store.failedCount > 0 || store.runOutcome == .allFailed {
            return L10n.string(store.succeededCount > 0 ? "部分项目未成功" : "部署未成功")
        }
        if needsCommand { return L10n.string("还需在服务器上安装") }
        if !store.pendingChanges.isEmpty { return L10n.string("已保留你修改过的内容") }
        if store.includePlugin, case .installed(_, false) = store.pluginStatus {
            return L10n.string(store.pluginEndpointsReady ? "插件已启用，工具待验证" : "插件已启用，服务待确认")
        }
        return L10n.string(verifiedRun ? "已核对安装结果" : "仍有项目待核对")
    }

    private var reportSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                if store.isDeploying {
                    HStack {
                        Text(currentStep.map(stepTitle) ?? L10n.string("正在处理…")).font(.headline)
                        Spacer()
                        Text(store.progressFraction, format: .percent.precision(.fractionLength(0)))
                            .font(.subheadline.monospacedDigit())
                    }
                    ProgressView(value: store.progressFraction).tint(DesignTokens.accent)
                        .accessibilityIdentifier("hodie.deployment.progress")
                } else {
                    Text(resultTitle).font(.headline)
                        .foregroundStyle(store.failedCount > 0 ? DesignTokens.danger : DesignTokens.primaryText)
                }
                Text(summary).font(.footnote.monospacedDigit()).foregroundStyle(DesignTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(store.isDeploying ? (currentStep.map(stepTitle) ?? L10n.string("部署中")) : resultTitle)
            .accessibilityValue(summary)
            .accessibilityIdentifier(store.isDeploying ? "hodie.deployment.running" : "hodie.deployment.result")

            if !store.isDeploying {
                if let failure = store.failedLogs.first, case .failed(let reason) = failure.status {
                    problem(ServerErrorText.userSafe(reason) ?? "请在部署记录中检查失败原因，处理后再试。")
                } else if !store.pendingChanges.isEmpty {
                    Text("你可以对照新版逐项决定。保留原有内容不会替换它们。")
                        .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                } else if !verifiedRun && !needsCommand && store.chatToolsReady != false {
                    Text("请重新检查安装状态。如果刚启用插件，可能需要重启 Hermes 后再检查。")
                        .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                }
                if !store.plan.isEmpty {
                    expansion("查看步骤", symbol: "list.bullet", id: "steps", open: $showSteps)
                }
            }
            if store.isDeploying || showSteps {
                ForEach(store.plan) { step in
                    stepRow(step, state: store.stepStates[step] ?? .idle)
                }
            }
            if !store.logs.isEmpty {
                Button {
                    showingLogSheet = true
                } label: {
                    Label("部署记录", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .listRowBackground(rowSurface)
    }

    private func stepRow(_ step: QuickDeployStepID, state: QuickDeployStepState) -> some View {
        HStack(alignment: .top, spacing: 12) {
            if case .running = state {
                ProgressView().controlSize(.small).frame(width: 22)
            } else {
                Image(systemName: state.symbolName).foregroundStyle(state.tint).frame(width: 22)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(stepTitle(step)).font(.subheadline.weight(.medium))
                if state != .idle {
                    Text(FeedbackDiagnosticSnapshot.scrub(state.detail))
                        .font(.caption).foregroundStyle(DesignTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private var shouldRecheck: Bool {
        needsProbe || needsCommand || (store.alreadyDeployed && store.updateSummary == "") ||
            (store.hasCompletedRun && !verifiedRun && store.failedCount == 0 && store.pendingChanges.isEmpty)
    }

    private var buttonTitle: String {
        if store.isDeploying { return L10n.string("正在部署…") }
        if store.isLoading { return L10n.string("正在准备…") }
        if store.isProbing { return L10n.string("正在检查…") }
        if store.loadError != nil || store.package == nil { return L10n.string("重新获取部署包") }
        if store.invalidDomain { return L10n.string("检查公网域名") }
        if needsProbe { return L10n.string("重新检查服务器") }
        if !store.pendingChanges.isEmpty { return L10n.string("查看待确认的内容") }
        if shouldRecheck { return L10n.string("重新检查安装状态") }
        if store.failedCount > 0 { return L10n.string("重试部署") }
        if directWorkspaceUpdate { return L10n.string("更新变更项") }
        return L10n.string(store.installedVersion == nil ? "部署到当前档案" : "检查并更新")
    }

    private var actionEnabled: Bool {
        guard !store.isBusy else { return false }
        if store.loadError != nil || store.package == nil { return canReplacePackage }
        guard appState.phase == .connected && !appState.isDemo else { return false }
        return store.invalidDomain || shouldRecheck || !store.pendingChanges.isEmpty || store.canDeploy
    }

    private func primaryAction() {
        guard actionEnabled else { return }
        if store.loadError != nil || store.package == nil {
            Task { await fetchRelease() }
        } else if store.invalidDomain {
            showMore = true
            showDomain = true
        } else if needsProbe {
            Task { await store.refresh(appState: appState) }
        } else if !store.pendingChanges.isEmpty {
            pendingChoices = Dictionary(uniqueKeysWithValues: store.pendingChanges.map { ($0.id, false) })
            showingPendingSheet = true
        } else if shouldRecheck {
            Task {
                await store.refresh(appState: appState)
                await OneDayPluginSetupSession.shared.probeIfNeeded(config: appState.config, force: true)
            }
        } else if directWorkspaceUpdate {
            startDeployment(upgrade: nil, workspaceOnly: true)
        } else {
            pendingUpgrade = store.selectedUpgrade
            confirmDeploy = true
        }
    }

    private var actionBar: some View {
        Button(action: primaryAction) {
            HStack(spacing: 8) {
                if store.isBusy { ProgressView().controlSize(.small).tint(DesignTokens.onAccent) }
                Text(buttonTitle).font(.body.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(DesignTokens.accent)
        .disabled(!actionEnabled)
        .accessibilityIdentifier("hodie.deployment.primary")
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .padding(.vertical, 10)
        .background(DesignTokens.pageBackground)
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
                        Text(L10n.format("共 %lld 条", Int64(store.logs.count)))
                        Spacer()
                        Text(L10n.format("成功 %lld", Int64(store.succeededCount)))
                            .foregroundStyle(DesignTokens.successText)
                        Text(L10n.format("跳过 %lld", Int64(store.skippedCount)))
                        if store.failedCount > 0 {
                            Text(L10n.format("失败 %lld", Int64(store.failedCount)))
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
                    Text(FeedbackDiagnosticSnapshot.scrub(logStatusTail(entry.status)))
                        .font(.caption2)
                        .foregroundStyle(entry.isFailure ? DesignTokens.danger : DesignTokens.secondaryText)
                        .lineLimit(1)
                }
                if case .failed(let reason) = entry.status, !reason.isEmpty {
                    Text(FeedbackDiagnosticSnapshot.scrub(reason))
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
        case .failed: return L10n.string("失败")
        }
    }

    // MARK: - 技能目录受隔离时的极简收尾

    private var terminalFallbackSection: some View {
        Section {
            Text("安装文件已上传。请在当前服务器的系统终端执行下方命令，完成后回到这里重新检查。")
                .font(.subheadline)
                .foregroundStyle(DesignTokens.primaryText)
            DisclosureGroup("查看安装命令") {
                Text(store.manualTerminalCommand).font(.caption.monospaced()).textSelection(.enabled)
            }
            Button("复制安装命令") {
                UIPasteboard.general.string = store.manualTerminalCommand
                toast = .info(L10n.string("已复制安装命令"))
            }
            .disabled(store.isBusy || store.manualTerminalCommand.isEmpty)
        } header: {
            SettingsSectionHeader("下一步")
        }
        .listRowBackground(rowSurface)
    }

    // MARK: - 全部成功后的极简下一步

    private var completionSection: some View {
        Section {
            Button {
                openFreshOnboardingChat()
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    SettingsRowIcon(symbol: "sparkles")
                    Text("设置个人偏好")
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
        .listRowBackground(rowSurface)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    // MARK: - 跳转动作

    private func openFreshOnboardingChat() {
        Haptics.impact(.light)
        let thread = ChatThread()
        modelContext.insert(thread)
        try? modelContext.save()
        appState.sideChats.setDraft(
            "天天，请先确认我已有的偏好，再问我三个简单问题，帮我完善个人设置。",
            for: thread.id
        )
        appState.router.drawerThreadSelection = thread.id
        appState.router.mainTabSwitchRequest = .chat
        dismiss()
    }
}
