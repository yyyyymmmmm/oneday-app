import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// 从 /api/learning/graph 读取学习图谱。通过 /api/learning/node 更新后重新读取。
/// 本地只持有显示快照，刷新失败时保留已有内容并给出提示。
@MainActor
@Observable
final class LearningGraphStore {
    enum LoadState: Equatable {
        case loading
        case failed(String)
        case ready
    }

    private(set) var loadState: LoadState = .loading
    private(set) var graph: LearningGraph = .empty
    /// 已有数据时刷新/写后回读失败的人话（段内小字
    /// 呈现，不翻态、不清数据）
    private(set) var notice: String?
    private var loadInFlight = false
    /// 新鲜度门（§416 收编，§367 口径）：读触发先
    /// 过门，TTL 内零请求
    private var freshness = FreshnessGate(
        ttl: FreshnessGate.standardListTTL
    )

    func load(appState: AppState) async {
        await load(appState: appState, now: Date())
    }

    /// 读触发入口（§416 新鲜度门）：TTL 内且配置没
    /// 变直接用已载图谱、零请求；首拉/过期/换服务
    /// 器才走 load 全量。下拉刷新不经此门、恒走
    /// load 强制；写后回读（改写/删除节点）走 load
    /// 本体、成功同落 stamp（§367.4）
    func loadIfNeeded(appState: AppState) async {
        await loadIfNeeded(appState: appState, now: Date())
    }

    func loadIfNeeded(appState: AppState, now: Date) async {
        guard !freshness.isFresh(
            configKey: appState.config?.baseString, now: now
        ) else { return }
        await load(appState: appState, now: now)
    }

    /// 时刻注入的加载本体（钉测拨时刻验过期）
    func load(appState: AppState, now: Date) async {
        guard !loadInFlight else { return }
        loadInFlight = true
        defer { loadInFlight = false }
        do {
            let loaded = try await appState.performAdmin { client, config in
                try await client.learningGraph(config: config)
            }
            graph = loaded
            loadState = .ready
            freshness.stamp(
                configKey: appState.config?.baseString, now: now
            )
            notice = nil
        } catch {
            let message = (error as? HermesError)?.userMessage
                ?? "它记住的事没读出来，可能是网络或服务暂时没响应"
            if loadState == .ready {
                notice = message
            } else {
                loadState = .failed(message)
            }
        }
    }

    /// 节点全文（编辑预填）：GET 提不到内容（形态
    /// 漂移/服务端无此节点）→ nil，详情页退回图谱卡
    /// 面兜底、不假装拿到全文
    func nodeContent(appState: AppState, id: String) async -> String? {
        let loaded = try? await appState.performAdmin { client, config in
            try await client.learningNode(config: config, id: id)
        }
        return loaded?.content
    }

    /// 改写节点全文：PUT 后回读图谱（真源覆写呈现，
    /// 回读失败只记提示、详情照常关）
    func updateNode(
        appState: AppState, id: String, content: String
    ) async throws {
        try await appState.performAdmin { client, config in
            try await client.updateLearningNode(
                config: config, id: id, content: content
            )
        }
        await load(appState: appState)
    }

    /// 删除/归档节点：DELETE 后回读图谱
    func deleteNode(appState: AppState, id: String) async throws {
        try await appState.performAdmin { client, config in
            try await client.deleteLearningNode(config: config, id: id)
        }
        await load(appState: appState)
    }
}

/// 「它记住的事」段（台账 164）：记忆页内、紧随
/// 「记忆条目」段（两者数据源不同、标题与说明都
/// 分开，不合并）。呈现纪律：只给人话——节点 id
/// （寻址坐标）不露面、来源翻成人话（关于你/它的
/// 备忘）、技能只报名字/分类/用过几次；图谱的边与
/// 统计是系统内部量、不递给用户。
struct LearningMemorySection: View {
    @Environment(AppState.self) private var appState
    let store: LearningGraphStore

    @State private var selectedNode: LearningNode?

    var body: some View {
        Group {
            switch store.loadState {
            case .loading:
                Section {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        ProgressView()
                        Text("正在读取它记住的事…")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                } header: {
                    SettingsSectionHeader("它记住的事")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

            case .failed(let message):
                Section {
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                        InlineError(message)
                        Button("重试") {
                            Task { await store.load(appState: appState) }
                        }
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.accent)
                    }
                    .padding(.vertical, OneDayMetrics.spacingS)
                } header: {
                    SettingsSectionHeader("它记住的事")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

            case .ready:
                readyContent
            }
        }
        .sheet(item: $selectedNode) { node in
            LearningNodeDetailView(store: store, node: node)
        }
    }

    @ViewBuilder
    private var readyContent: some View {
        let memoryNodes = store.graph.memoryNodes
        let skillNodes = store.graph.skillNodes
        if memoryNodes.isEmpty && skillNodes.isEmpty {
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(DesignTokens.sectionTitle.weight(.light))
                        .foregroundStyle(DesignTokens.tertiaryText)
                    Text("还没有积累经验")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Text("聊得多了，它记住的要点和学会的技能会自动整理在这里。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, OneDayMetrics.spacingL)
            } header: {
                SettingsSectionHeader("它记住的事")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(OneDayMetrics.settingsRowInsets)
        } else {
            if !memoryNodes.isEmpty {
                Section {
                    ForEach(memoryNodes) { node in
                        memoryRow(node)
                    }
                } header: {
                    SettingsSectionHeader("记住的事")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
            if !skillNodes.isEmpty {
                Section {
                    ForEach(skillNodes) { node in
                        skillRow(node)
                    }
                } header: {
                    SettingsSectionHeader("学会的技能")
                } footer: {
                    if let notice = store.notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }
    }

    private func memoryRow(_ node: LearningNode) -> some View {
        let card = store.graph.card(for: node)
        return Button {
            selectedNode = node
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(memoryRowTitle(node, card: card))
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                if let body = card?.body, !body.isEmpty {
                    MarkdownText(body)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(2)
                }
                Text(memoryMetaLine(node, card: card))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func skillRow(_ node: LearningNode) -> some View {
        Button {
            selectedNode = node
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(node.label)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Text(skillMetaLine(node))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func memoryRowTitle(
        _ node: LearningNode, card: LearningMemoryCard?
    ) -> String {
        if let title = card?.title, !title.isEmpty { return title }
        return node.label
    }

    private func memoryMetaLine(
        _ node: LearningNode, card: LearningMemoryCard?
    ) -> String {
        var parts: [String] = []
        let source = node.memorySource ?? card?.source
        parts.append(source == "profile" ? "关于你" : "它的备忘")
        if let date = node.timestampDate {
            parts.append(DisplayDate.dateTime(date))
        }
        return parts.joined(separator: " · ")
    }

    private func localizedCategory(_ raw: String) -> String {
        switch raw.lowercased() {
        case "skills", "general": return "通用技能"
        case "productivity": return "效率协作"
        case "autonomous-ai-agents", "agents": return "智能体能力"
        case "development", "coding", "engineering": return "开发工程"
        case "research", "analysis": return "信息调研"
        case "creative", "writing": return "内容创作"
        case "media", "design": return "设计媒体"
        case "devops", "ops": return "运维部署"
        default: return raw
        }
    }

    private func skillMetaLine(_ node: LearningNode) -> String {
        var parts: [String] = []
        if let category = node.category, !category.isEmpty {
            parts.append(localizedCategory(category))
        }
        if node.useCount > 0 {
            parts.append("用过 \(node.useCount) 次")
        }
        if let date = node.timestampDate {
            parts.append(DisplayDate.dateTime(date))
        }
        return parts.isEmpty ? "学会的技能" : parts.joined(separator: " · ")
    }
}

/// 节点详情（台账 164）：全文读取（GET 预填）→ 可
/// 编辑 → 保存（PUT）；删除/归档走确认（服务端语
/// 义按 kind 分流文案：记忆删了不可恢复、技能归档
/// 可恢复）。全文读不到时如实露错、不拿截断的卡面
/// 冒充全文让人误改（记忆节点例外：卡面即块全文
/// 的截断形态，仍须明示是预览截断——故同样不开放
/// 编辑，只给删除）。
struct LearningNodeDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let store: LearningGraphStore
    let node: LearningNode

    @State private var draft = ""
    @State private var original = ""
    @State private var isLoadingContent = true
    @State private var contentUnavailable = false
    @State private var isSaving = false
    @State private var isDeleting = false
    @State private var showDeleteConfirm = false
    @State private var errorMessage: String?

    @State private var editingSource = false
    private var isMemory: Bool { node.kind == "memory" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
                    metaBlock
                    if isLoadingContent {
                        HStack(spacing: OneDayMetrics.spacingS) {
                            ProgressView()
                            Text("正在读取全文…")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                    } else if contentUnavailable {
                        InlineError("全文没读出来（可能是网络或服务暂时没响应），先不开放编辑，以免把不完整的内容存回去。")
                        Button("重新读取") { Task { await loadContent() } }
                            .buttonStyle(.odSecondary)
                    } else {
                        Picker("显示方式", selection: $editingSource) {
                            Text("阅读").tag(false)
                            Text("编辑").tag(true)
                        }.pickerStyle(.segmented)
                        if editingSource {
                            TextEditor(text: $draft).font(.body).frame(minHeight: 260)
                        } else { MarkdownText(draft) }
                    }
                    if let errorMessage {
                        InlineError(errorMessage)
                    }
                    deleteBlock
                }
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.top, OneDayMetrics.spacingM)
                .padding(.bottom, OneDayMetrics.spacingXL)
            }
            .background(DesignTokens.pageBackground)
            .pageSelectionMotion(editingSource)
            .navigationTitle(isMemory ? "这条记忆" : "这个技能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(
                            isLoadingContent || contentUnavailable
                                || isSaving || draft == original
                                || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                }
            }
        }
        .fullscreenPopBridge()
        .task { await loadContent() }
        .confirmAlert(
            isPresented: $showDeleteConfirm,
            title: isMemory ? "删掉这条记忆？" : "归档这个技能？",
            message: isMemory
                ? "删了就没了，它之后不会再记得这件事。"
                : "归档后它不再使用这个技能，但还能恢复。",
            actionTitle: isMemory ? "删除" : "归档",
            isDestructive: isMemory
        ) {
            Task { await deleteNode() }
        }
    }

    private var metaBlock: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            Text(node.label)
                .font(.title3.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText)
            Text(metaLine)
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
        }
    }

    private var metaLine: String {
        var parts: [String] = []
        if isMemory {
            parts.append(
                node.memorySource == "profile" ? "关于你" : "它的备忘"
            )
        } else {
            if let category = node.category, !category.isEmpty {
                parts.append(category)
            }
            if node.useCount > 0 {
                parts.append("用过 \(node.useCount) 次")
            }
            if node.createdBy == "agent" {
                parts.append("它自己学会的")
            }
        }
        if let date = node.timestampDate {
            parts.append(DisplayDate.dateTime(date))
        }
        return parts.joined(separator: " · ")
    }

    private var deleteBlock: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            Divider()
            Button(role: .destructive) {
                showDeleteConfirm = true
            } label: {
                Text(isMemory ? "删掉这条记忆" : "归档这个技能")
                    .font(.body)
            }
            .buttonStyle(.odPressable)
            .disabled(isDeleting || isSaving)
            Text(
                isMemory
                    ? "删除立即生效、不能恢复。"
                    : "归档立即生效，之后还能恢复。"
            )
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText)
        }
    }

    private func loadContent() async {
        isLoadingContent = true
        contentUnavailable = false
        errorMessage = nil
        if let content = await store.nodeContent(
            appState: appState, id: node.id
        ) {
            draft = content
            original = content
        } else {
            contentUnavailable = true
        }
        isLoadingContent = false
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await store.updateNode(
                appState: appState, id: node.id, content: draft
            )
            dismiss()
        } catch {
            errorMessage = (error as? HermesError)?.userMessage
                ?? "没存上，请稍后再试。"
        }
    }

    private func deleteNode() async {
        isDeleting = true
        errorMessage = nil
        defer { isDeleting = false }
        do {
            try await store.deleteNode(appState: appState, id: node.id)
            dismiss()
        } catch {
            errorMessage = (error as? HermesError)?.userMessage
                ?? (isMemory ? "没删掉，请稍后再试。" : "没归档成，请稍后再试。")
        }
    }
}
