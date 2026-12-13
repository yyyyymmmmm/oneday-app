import OneDayCore
import OneDayDesign
import SwiftUI

/// 崩溃报告面（DESIGN §384／总表 131 G-14 + hermes-deploy 2.6.0 服务端上报与回读）
/// 支持查看本机 MetricKit 崩溃记录、一键上传至 `POST /v1/diagnostics/crash-reports`，
/// 并通过 `GET /v1/diagnostics/crash-reports` 回读服务端已落盘记录。
struct CrashReportsView: View {
    @Environment(AppState.self) private var appState

    private enum Tab: String, CaseIterable {
        case local = "本机记录"
        case server = "服务端已上报"
    }

    @State private var selectedTab: Tab = .local
    @State private var refreshTick = 0
    @State private var showClearConfirm = false
    @State private var serverItems: [ServerCrashReportItem] = []
    @State private var isLoadingServer = false
    @State private var isUploading = false
    @State private var toast: AppToast?
    @State private var shareItem: FileShareItem?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    var body: some View {
        let _ = refreshTick
        let records = CrashReportStore.shared.all()
        List {
            SettingsHeroCard(
                symbol: "exclamationmark.triangle.fill",
                tint: records.isEmpty ? DesignTokens.success : DesignTokens.warning,
                title: L10n.string("崩溃报告"),
                subtitle: L10n.string("本机崩溃记录。"),
                statusText: records.isEmpty ? L10n.string("运行稳定") : L10n.format("本机 %lld 条", Int64(records.count)),
                statusTone: records.isEmpty ? .healthy : .warning
            )

            Section {
                Picker("来源", selection: $selectedTab) {
                    ForEach(Tab.allCases, id: \.self) { tab in
                        Text(L10n.format(
                            "%@ · %@", L10n.string(tab.rawValue),
                            (tab == .local ? records.count : serverItems.count).formatted(.number.locale(AppLocale.uiLocale))
                        )).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            if selectedTab == .local {
                if records.isEmpty {
                    Section {
                        SettingsEmptyStateCard(
                            symbol: "checkmark.shield",
                            title: L10n.string("暂无本机崩溃报告"),
                            message: L10n.string("当前应用运行稳定，尚未捕获到异常崩溃记录。")
                        )
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                } else {
                    ForEach(records) { record in
                        Section {
                            Text(record.displayText(
                                dateFormatter: Self.dateFormatter
                            ))
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                        }
                        .listRowBackground(DesignTokens.rowBackground)
                        .listRowInsets(OneDayMetrics.settingsRowInsets)
                    }
                }
            } else {
                if isLoadingServer && serverItems.isEmpty {
                    Section {
                        ListSkeletonPlaceholder(rows: 3, showsAvatar: false)
                    }
                    .listRowBackground(Color.clear)
                } else if serverItems.isEmpty {
                    Section {
                        SettingsEmptyStateCard(
                            symbol: "icloud",
                            title: L10n.string("服务端暂无已上报记录"),
                            message: L10n.string("若本机有捕获到崩溃报告，可点击右上角云上传按钮同步至服务器。")
                        )
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                } else {
                    ForEach(serverItems) { item in
                        Section {
                            Text(item.displayText)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                        }
                        .listRowBackground(DesignTokens.rowBackground)
                        .listRowInsets(OneDayMetrics.settingsRowInsets)
                    }
                }
            }
        }
        .settingsListLayout()
        .pageSelectionMotion(selectedTab)
        .navigationTitle("崩溃报告")
        .modifier(SettingsDetailTitle())
        .appToast($toast)
        .task {
            let uploaded = await CrashDiagnosticsCollector.shared.uploadPendingIfNeeded(appState: appState)
            if uploaded > 0 {
                toast = .info(L10n.format("已自动上报 %@ 条脱敏崩溃记录至服务器。", uploaded.formatted(.number.locale(AppLocale.uiLocale))))
            }
            await loadServerReports()
        }
        .onChange(of: selectedTab) { _, tab in
            if tab == .server {
                Task { await loadServerReports() }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Task { await uploadNow() }
                } label: {
                    if isUploading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "icloud.and.arrow.up")
                    }
                }
                .disabled(records.isEmpty || isUploading || appState.config == nil || appState.isDemo)
                .accessibilityLabel("上报到服务器")

                // 2026-12-02：导出改走文件分享（原先是
                // 纯文本 ShareLink，长报告在部分分享目
                // 标里会被截断）——全文写成 .txt 文件走
                // 系统分享单，与其他诊断面同式
                Button {
                    shareItem = try? FileShareItem.write(
                        data: Data(
                            CrashReportStore.shared.exportText().utf8
                        ),
                        name: "crash-reports.txt"
                    )
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(records.isEmpty)
                .accessibilityLabel("导出崩溃报告全文")

                Button {
                    refreshTick += 1
                    Task { await loadServerReports() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }

                Button(role: .destructive) {
                    showClearConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(records.isEmpty)
            }
        }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
        .confirmAlert(
            isPresented: $showClearConfirm,
            title: L10n.string("清空全部本机崩溃报告？"),
            message: L10n.string("只清这台手机上的报告副本，不影响服务端已上报的记录。"),
            actionTitle: L10n.string("清空")
        ) {
            CrashReportStore.shared.clear()
            refreshTick += 1
        }
    }

    private func uploadNow() async {
        guard appState.config != nil, !appState.isDemo else { return }
        let records = CrashReportStore.shared.all()
        guard !records.isEmpty else { return }
        isUploading = true
        defer { isUploading = false }
        do {
            let receipt = try await appState.performGateway { client, config, apiKey in
                try await client.uploadCrashReports(
                    config: config, apiKey: apiKey, reports: records
                )
            }
            toast = .info(L10n.format("已上报 %@ 条记录至服务器。", receipt.accepted.formatted(.number.locale(AppLocale.uiLocale))))
            await loadServerReports()
        } catch {
            toast = .error(
                (error as? HermesError)?.userMessage
                    ?? L10n.string("上报失败，请稍后重试。")
            )
        }
    }

    private func loadServerReports() async {
        guard appState.config != nil, !appState.isDemo else { return }
        isLoadingServer = true
        defer { isLoadingServer = false }
        if let list = try? await appState.performGateway({ client, config, apiKey in
            try await client.listServerCrashReports(
                config: config, apiKey: apiKey, limit: 50
            )
        }) {
            serverItems = list
        }
    }
}
