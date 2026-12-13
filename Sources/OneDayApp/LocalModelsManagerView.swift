import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// 本地模型管理器（Hermes v0.23.0 `web_routers/local_models.py`）：
/// 展示宿主机 GPU/显存/内存预算、本地推理服务启停、已下载模型激活/卸载/删除，以及官方目录一键下载。
struct LocalModelsManagerView: View {
    @Environment(AppState.self) private var appState

    @State private var status: LocalModelsStatusResponse?
    @State private var hardware: LocalModelsHardwareResponse?
    @State private var catalog: [LocalModelCatalogEntry] = []
    @State private var jobs: [LocalModelJob] = []
    @State private var searchQuery = ""
    @State private var searchResults: [LocalModelSearchHit] = []
    @State private var searching = false
    @State private var selectedRepo: LocalModelSearchHit?
    @State private var repoFiles: [LocalModelRepoFile] = []
    @State private var loadingRepoFiles = false
    @State private var showSideloadAlert = false
    @State private var sideloadPath = ""
    @State private var loading = false
    @State private var busyID: String?
    @State private var errorText: String?
    @State private var feedbackText: String?

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "cpu.fill",
                tint: DesignTokens.systemPurple,
                title: "本地模型",
                subtitle: "本机模型、GGUF 搜索与显存管理。",
                statusText: status.map { L10n.string($0.serverRunning == true ? "推理运行中" : "已停止") },
                statusTone: (status?.serverRunning == true) ? .healthy : .neutral
            )

            if let errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                }
                .listRowBackground(DesignTokens.rowBackground)
            }

            if let feedbackText {
                Section {
                    Label(feedbackText, systemImage: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.successText)
                }
                .listRowBackground(DesignTokens.rowBackground)
            }

            NavigationLink {
                List { hardwareAndServerSection }
                    .settingsListLayout()
                    .navigationTitle("推理服务")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Label("推理服务", systemImage: "cpu").foregroundStyle(DesignTokens.primaryText)
            }
            if !jobs.isEmpty {
                jobsSection
            }
            installedModelsSection
            NavigationLink {
                List {
                    searchSection
                    catalogSection
                }
                .settingsListLayout()
                .navigationTitle("模型目录")
            } label: {
                Label("查找模型", systemImage: "magnifyingglass").foregroundStyle(DesignTokens.primaryText)
            }
        }
        .settingsListLayout()
        .navigationTitle("本地模型")
        .modifier(SettingsDetailTitle())
        .refreshable { await loadAll() }
        .task { await loadAll() }
        .sheet(item: $selectedRepo) { hit in
            NavigationStack {
                List {
                    if loadingRepoFiles {
                        SettingsInlineLoadingRow(message: "正在读取量化文件列表…")
                    } else if repoFiles.isEmpty {
                        Text("未找到可下载的 GGUF 文件。")
                            .font(.rowSubtitle)
                            .foregroundStyle(DesignTokens.secondaryText)
                    } else {
                        ForEach(repoFiles) { file in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(file.filename)
                                        .font(.footnote.monospaced())
                                        .foregroundStyle(DesignTokens.primaryText)
                                    HStack(spacing: 8) {
                                        if let q = file.quantization, !q.isEmpty {
                                            Text(q).font(.caption2.monospaced()).foregroundStyle(DesignTokens.accent)
                                        }
                                        if let sz = file.sizeBytes {
                                            Text(formatBytes(sz)).font(.caption2.monospaced()).foregroundStyle(DesignTokens.secondaryText)
                                        }
                                    }
                                }
                                Spacer()
                                Button("下载") {
                                    Task {
                                        await downloadBrowsed(repo: hit.repo, filename: file.filename)
                                        selectedRepo = nil
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .navigationTitle(hit.repo)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { selectedRepo = nil }
                    }
                }
            }
            .presentationDetents([.large])
        }
        .blurScaleAlert(Text("侧载本地 GGUF 模型"), isPresented: $showSideloadAlert) {
            TextField("宿主机 .gguf 文件绝对路径", text: $sideloadPath)
            Button("取消", role: .cancel) {}
            Button("导入") {
                let path = sideloadPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else { return }
                Task { await sideloadModel(path: path) }
            }
        } message: {
            Text("登记宿主机磁盘中已有的 GGUF 模型文件。")
        }
    }

    private var hardwareAndServerSection: some View {
        Section {
            if let hw = hardware {
                LabeledContent("显存预算", value: hw.vramLabel)
                if let gpu = hw.gpuName, !gpu.isEmpty {
                    LabeledContent("GPU", value: gpu)
                }
                if hw.ramTotalBytes > 0 {
                    LabeledContent(
                        "系统内存",
                        value: "\(formatBytes(hw.ramAvailableBytes)) 可用 / \(formatBytes(hw.ramTotalBytes))"
                    )
                }
            }
            if let status {
                LabeledContent("推理后端", value: status.runtimeBackend ?? "未安装")
                if let active = status.activeModelID, !active.isEmpty {
                    LabeledContent("当前激活", value: active)
                }
                HStack(spacing: 10) {
                    Button(status.serverRunning ? "停止推理服务" : "启动推理服务") {
                        Task { await toggleServer(start: !status.serverRunning) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busyID != nil)

                    if status.activeModelID != nil {
                        Button("释放显存") {
                            Task { await ejectModel(status.activeModelID) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(busyID != nil)
                    }
                }
                .font(.caption.weight(.semibold))

                HStack(spacing: 10) {
                    Button("一键启航") {
                        Task { await runQuickstart() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(busyID != nil)

                    Button("安装推理引擎") {
                        Task { await installRuntime() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(busyID != nil)

                    Button("侧载 GGUF") {
                        showSideloadAlert = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(busyID != nil)
                }
                .font(.caption.weight(.semibold))
            }
        } header: {
            SettingsSectionHeader("宿主机硬件与推理引擎")
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    private var installedModelsSection: some View {
        Section {
            let models = status?.models ?? []
            if loading && models.isEmpty {
                HStack {
                    ProgressView()
                    Text("正在扫描本地模型…")
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            } else if models.isEmpty {
                Text("宿主机暂未下载本地 GGUF 模型，可从下方推荐目录一键拉取。")
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
            } else {
                ForEach(models) { item in
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(
                            symbol: item.isActive ? "bolt.circle.fill" : "cube.box.fill",
                            color: item.isActive ? DesignTokens.success : DesignTokens.accent
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.name)
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.primaryText)
                                if item.isActive {
                                    SettingsStatusPill(text: "运行中", tone: .healthy)
                                }
                            }
                            Text("\(formatBytes(item.sizeBytes))\(item.quant.map { " · \($0)" } ?? "")")
                                .font(.caption.monospaced())
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Spacer()
                        if !item.isActive {
                            Button(busyID == item.id ? "加载中…" : "启用") {
                                Task { await activateModel(item.id) }
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .disabled(busyID != nil)
                        }
                    }
                    .springSwipeActions(trailing: [
                        .destructive(doneTitle: "已删除") {
                            Task { await deleteModel(item.id) }
                        },
                    ])
                }
            }
        } header: {
            SettingsSectionHeader("已下载本地模型（左滑删除）")
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    private var catalogSection: some View {
        Section {
            if catalog.isEmpty {
                Text("暂无可下载目录项。")
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
            } else {
                ForEach(catalog) { entry in
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(
                            symbol: "arrow.down.circle.fill",
                            color: entry.fits ? DesignTokens.success : DesignTokens.warning
                        )
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(entry.name)
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.primaryText)
                                if !entry.fits {
                                    SettingsStatusPill(text: "显存偏紧", tone: .warning)
                                }
                            }
                            if !entry.summary.isEmpty {
                                Text(entry.summary)
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .lineLimit(2)
                            }
                            if let size = entry.sizeLabel, !size.isEmpty {
                                Text(size)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                        Spacer()
                        if entry.installed {
                            SettingsStatusPill(text: "已安装", tone: .healthy)
                        } else {
                            Button(busyID == entry.id ? "拉取中…" : "下载") {
                                Task { await downloadModel(entry.id) }
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.bordered)
                            .disabled(busyID != nil)
                        }
                    }
                }
            }
        } header: {
            SettingsSectionHeader("推荐模型目录")
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    private var jobsSection: some View {
        Section {
            ForEach(jobs) { job in
                HStack(spacing: OneDayMetrics.spacingSM) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.label ?? job.id)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(DesignTokens.primaryText)
                            .lineLimit(1)
                        HStack(spacing: 8) {
                            Text(job.status)
                                .font(.caption2)
                                .foregroundStyle(DesignTokens.secondaryText)
                            if let p = job.progress {
                                Text("\(Int(p * 100))%")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(DesignTokens.accent)
                            }
                        }
                        if let p = job.progress {
                            ProgressView(value: p)
                        }
                    }
                    Spacer()
                    if job.status.lowercased() == "paused" {
                        Button("继续") { Task { await resumeJob(job.id) } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    } else if job.status.lowercased() == "running" || job.status.lowercased() == "downloading" {
                        Button("暂停") { Task { await pauseJob(job.id) } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        } header: {
            SettingsSectionHeader("后台下载与安装任务")
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    private var searchSection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("搜索 HuggingFace GGUF 模型（如 Qwen3）", text: $searchQuery)
                    .font(.callout)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { Task { await performSearch() } }
                Button(searching ? "搜索中" : "搜索") {
                    Task { await performSearch() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(searching || searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ForEach(searchResults) { hit in
                Button {
                    Task { await openRepoFiles(hit) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(hit.repo)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(DesignTokens.primaryText)
                            if let dl = hit.downloads {
                                Text(L10n.format("下载量 %@", dl))
                                    .font(.caption2)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.tertiaryText)
                    }
                }
            }
        } header: {
            SettingsSectionHeader("在线检索 GGUF 模型")
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    private func loadAll() async {
        loading = true
        errorText = nil
        defer { loading = false }

        do {
            status = try await appState.performAdmin { client, config in
                try await client.localModelsStatus(config: config)
            }
            hardware = try? await appState.performAdmin { client, config in
                try await client.localModelsHardware(config: config)
            }
            catalog = (try? await appState.performAdmin { client, config in
                try await client.localModelsCatalog(config: config)
            }) ?? []
            jobs = (try? await appState.performAdmin { client, config in
                try await client.localModelJobs(config: config)
            }) ?? []
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func performSearch() async {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searching = true
        errorText = nil
        defer { searching = false }
        do {
            searchResults = try await appState.performAdmin { client, config in
                try await client.searchLocalModels(config: config, query: q)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func openRepoFiles(_ hit: LocalModelSearchHit) async {
        selectedRepo = hit
        repoFiles = []
        loadingRepoFiles = true
        defer { loadingRepoFiles = false }
        do {
            repoFiles = try await appState.performAdmin { client, config in
                try await client.localModelRepoFiles(config: config, repo: hit.repo)
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func downloadBrowsed(repo: String, filename: String) async {
        busyID = filename
        defer { busyID = nil }
        do {
            try await appState.performAdmin { client, config in
                try await client.downloadBrowsedLocalModel(config: config, repo: repo, filename: filename)
            }
            Haptics.success()
            feedbackText = L10n.format("已开始下载 %@", filename)
            await loadAll()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func pauseJob(_ id: String) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.pauseLocalModelDownload(config: config, jobID: id)
            }
            await loadAll()
        } catch { errorText = error.localizedDescription }
    }

    private func resumeJob(_ id: String) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.resumeLocalModelDownload(config: config, jobID: id)
            }
            await loadAll()
        } catch { errorText = error.localizedDescription }
    }

    private func runQuickstart() async {
        busyID = "quickstart"
        defer { busyID = nil }
        do {
            let res = try await appState.performAdmin { client, config in
                try await client.quickstartLocalModels(config: config)
            }
            feedbackText = res.message ?? "本地模型一键启航已触发"
            Haptics.success()
            await loadAll()
        } catch { errorText = error.localizedDescription }
    }

    private func installRuntime() async {
        busyID = "runtime"
        defer { busyID = nil }
        do {
            let res = try await appState.performAdmin { client, config in
                try await client.installLocalModelRuntime(config: config)
            }
            feedbackText = res.message ?? "已触发本地推理引擎安装"
            Haptics.success()
            await loadAll()
        } catch { errorText = error.localizedDescription }
    }

    private func sideloadModel(path: String) async {
        busyID = "sideload"
        defer { busyID = nil }
        do {
            try await appState.performAdmin { client, config in
                try await client.sideloadLocalModel(config: config, path: path)
            }
            feedbackText = L10n.format("已登记本地模型：%@", path)
            sideloadPath = ""
            Haptics.success()
            await loadAll()
        } catch { errorText = error.localizedDescription }
    }

    private func toggleServer(start: Bool) async {
        busyID = "server"
        defer { busyID = nil }
        do {
            try await appState.performAdmin { client, config in
                try await client.localModelsServerAction(config: config, action: start ? "start" : "stop")
            }
            Haptics.success()
            feedbackText = start ? "本地推理服务已启动" : "本地推理服务已停止"
            await loadAll()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func activateModel(_ id: String) async {
        busyID = id
        defer { busyID = nil }
        do {
            try await appState.performAdmin { client, config in
                try await client.activateLocalModel(config: config, modelID: id)
            }
            Haptics.success()
            feedbackText = L10n.format("已激活本地模型 %@", id)
            await loadAll()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func ejectModel(_ id: String?) async {
        busyID = "eject"
        defer { busyID = nil }
        do {
            try await appState.performAdmin { client, config in
                try await client.ejectLocalModel(config: config, modelID: id)
            }
            Haptics.success()
            feedbackText = L10n.string("已卸载模型并释放显存")
            await loadAll()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func deleteModel(_ id: String) async {
        busyID = id
        defer { busyID = nil }
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteLocalModel(config: config, modelID: id)
            }
            Haptics.success()
            feedbackText = L10n.format("已删除本地模型 %@", id)
            await loadAll()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func downloadModel(_ id: String) async {
        busyID = id
        defer { busyID = nil }
        do {
            try await appState.performAdmin { client, config in
                try await client.downloadLocalModel(config: config, modelID: id)
            }
            Haptics.success()
            feedbackText = L10n.format("已开始在宿主机后台下载 %@", id)
            await loadAll()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        L10n.fileSize(bytes)
    }
}
