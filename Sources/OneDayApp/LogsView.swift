import OneDayDesign
import OneDayCore
import SwiftUI

/// 系统日志页（大厂级 iOS 26 标准：原生 List(.insetGrouped) + Hero 摘要卡 + 分段级别筛选 + 语义状态日志卡片）
struct LogsView: View {
    @Environment(AppState.self) private var appState

    @State private var lines: [String] = []
    @State private var level: String = ""
    @State private var search: String = ""
    @State private var errorMessage: String?
    @State private var isLoading = false
    @State private var shareItem: FileShareItem?

    private let levels: [(value: String, label: String)] = [
        ("", "全部"), ("error", "错误"), ("warning", "警告"),
        ("info", "信息"), ("debug", "调试"),
    ]

    private var errorCount: Int {
        lines.filter { $0.contains("ERROR") }.count
    }

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "doc.text.fill",
                tint: DesignTokens.secondaryText,
                title: L10n.string("日志"),
                subtitle: L10n.string("服务端运行日志。"),
                statusText: lines.isEmpty ? nil : L10n.format("共 %lld 条", Int64(lines.count)),
                statusTone: errorCount > 0 ? .warning : .healthy
            )

            Section {
                Picker("级别", selection: $level) {
                    ForEach(levels, id: \.value) { item in
                        Text(L10n.string(item.label)).tag(item.value)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: level) { _, _ in
                    Haptics.selection()
                    Task { await load() }
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            if let errorMessage {
                SettingsReloadErrorSection(message: errorMessage) {
                    Task { await load() }
                }
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            } else if isLoading && lines.isEmpty {
                Section {
                    SettingsInlineLoadingRow(message: L10n.string("正在读取系统日志…"))
                }
                .listRowBackground(DesignTokens.rowBackground)
            } else if lines.isEmpty {
                Section {
                    SettingsEmptyStateCard(
                        symbol: "doc.text.magnifyingglass",
                        title: L10n.string("没有匹配的日志行"),
                        message: L10n.string("可切换上方日志级别或清除搜索关键词后下拉刷新。"),
                        actionTitle: (level.isEmpty && search.isEmpty) ? nil : L10n.string("重置筛选")
                    ) {
                        level = ""
                        search = ""
                        Task { await load() }
                    }
                }
                .listRowBackground(DesignTokens.rowBackground)
            } else {
                Section {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        let entry = LogDisplay.parse(line)
                        let isErr = line.contains("ERROR")
                        let isWarn = !isErr && line.contains("WARN")
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(isErr ? DesignTokens.danger : (isWarn ? DesignTokens.warning : DesignTokens.tertiaryText))
                                    .frame(width: 7, height: 7)
                                    .padding(.top, 6)
                                    .accessibilityHidden(true)
                                Text(entry.headline)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(isErr ? DesignTokens.danger : DesignTokens.primaryText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if let detail = entry.detail {
                                Text(detail)
                                    .font(.footnote)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .lineLimit(3)
                                    .padding(.leading, 15)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Text(entry.meta)
                                .font(.caption2.monospaced())
                                .foregroundStyle(DesignTokens.secondaryText)
                                .padding(.leading, 15)
                        }
                        .padding(.vertical, 6)
                    }
                } header: {
                    SettingsSectionHeader(L10n.format("最新日志（最近 %lld 条）", Int64(lines.count)))
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)
            }
        }
        .settingsListLayout()
        .navigationTitle("日志")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // 2026-12-02：日志面此前没有任何出口
                // （只能逐行看）——已加载行全文写成文
                // 件走系统分享；导出前过 CrashReport-
                // Privacy 同道清洗（路径/UUID/十六进
                // 制地址），不裸奔外发
                Button {
                    let text = CrashReportPrivacy.scrub(
                        lines.joined(separator: "\n")
                    )
                    shareItem = try? FileShareItem.write(
                        data: Data(text.utf8),
                        name: "server-logs.txt"
                    )
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(lines.isEmpty)
                .accessibilityLabel("导出日志全文")
            }
        }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
        .searchable(
            text: $search,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索日志"
        )
        .onSubmit(of: .search) {
            Task { await load() }
        }
        .onChange(of: search) { _, newValue in
            if newValue.isEmpty {
                Task { await load() }
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let response = try await appState.performAdmin { client, config in
                try await client.logs(
                    config: config,
                    level: level.isEmpty ? nil : level,
                    search: search.isEmpty ? nil : search,
                    lines: 200
                )
            }
            lines = Array(response.lines.reversed())
            errorMessage = nil
        } catch {
            errorMessage = (error as? HermesError)?.userMessage ?? L10n.string("日志没读出来，可能是网络或服务暂时没响应")
        }
    }
}
