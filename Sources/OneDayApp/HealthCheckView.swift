import OneDayDesign
import OneDayCore
import SwiftUI

/// 体检面（H1-a 体检段＋H1-b 存档段＋H1-d 身份对
/// 账组，台账 158）：设置 → 服务器管理 → 维护 →
/// 「体检与存档」。体检段——自检（doctor）＋安全
/// 审计（security-audit）两组依次跑、出人话结论、
/// 留摘要痕；第四组身份对账（H1-d）把认领三项落
/// 成只读核对（主线绑定/消息路由/会话目录），取
/// 不到数据的项如实降级「暂无法对账」；存档段——
/// 备份（同为 spawn＋poll、三态判读）＋检查点如
/// 实呈现＋升级前检查单联动行。诊断段（H1-c，探
/// 活实证服务端只有外发形态、已缓办）不在本面出
/// 现，不留假按钮；检查点清理（prune）行为未知，
/// 同样不放行。
/// 数据口径：结论全部来自 HealthCheckStore 本轮解析
/// 结果与 HealthSummaryStore 留痕，两处同源；状态页
/// 的「看现在」与本面的「跑一遍查问题」分工不混。
struct HealthCheckView: View {
    @Environment(AppState.self) private var appState
    @State private var store = HealthCheckStore()
    @State private var summaryStore = HealthSummaryStore.shared
    @State private var archiveStore = ArchiveStore()
    @State private var backupRecordStore = BackupRecordStore.shared
    @State private var downloadingBackup = false
    @State private var downloadedBackupURL: URL?
    @State private var pruningCheckpoints = false
    @State private var showPruneConfirm = false
    @State private var opsFeedback: String?
    @State private var runningOpsAction: String?
    @State private var opsDiagnosticOutput: String?
    @State private var opsShareURL: String?
    @State private var importArchivePath = ""
    @State private var showImportAlert = false
    @State private var shareItem: FileShareItem?

    private var heroTone: SettingsStatusTone {
        if store.isRunning { return .neutral }
        guard let summary = savedSummary else { return .warning }
        switch summary.overall {
        case .ok: return .healthy
        case .attention: return .warning
        case .problem: return .error
        case .incomplete: return .neutral
        }
    }

    private var heroStatusText: String {
        if store.isRunning { return "体检中…" }
        guard let summary = savedSummary else { return "未体检" }
        switch summary.overall {
        case .ok: return "一切正常"
        case .attention: return "需关注"
        case .problem: return "发现异常"
        case .incomplete: return "未完成"
        }
    }

    var body: some View {
        List {
            SettingsHeroCard(
                symbol: "stethoscope",
                tint: DesignTokens.systemMint,
                title: "体检",
                subtitle: "配置、安全和备份。",
                statusText: heroStatusText,
                statusTone: heroTone
            )
            runButtonSection
            conclusionSection
            doctorSection
            auditSection
            identitySection
            NavigationLink {
                List { archiveSection }
                    .settingsListLayout()
                    .navigationTitle("存档")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Label("存档", systemImage: "archivebox").foregroundStyle(DesignTokens.primaryText)
            }
            NavigationLink {
                List { checkpointsSection }
                    .settingsListLayout()
                    .navigationTitle("检查点")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Label("检查点", systemImage: "clock.arrow.circlepath").foregroundStyle(DesignTokens.primaryText)
            }
            NavigationLink {
                List { advancedOpsSection }
                    .settingsListLayout()
                    .navigationTitle("高级诊断")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Label("高级诊断", systemImage: "wrench.and.screwdriver").foregroundStyle(DesignTokens.primaryText)
            }
        }
        .settingsListLayout()
        .navigationTitle("体检")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // 2026-12-02 通则：诊断类文本面一律有
                // 完整导出口——体检报告（结论＋自检全
                // 项＋安全条目＋身份对账＋运维输出）写
                // 成文件走系统分享，不再只能逐项看屏
                Button {
                    shareItem = try? FileShareItem.write(
                        data: Data(healthReportText().utf8),
                        name: "health-check-report.txt"
                    )
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .disabled(savedSummary == nil && store.doctorRun == nil
                    && store.auditRun == nil && store.identityRun == nil
                    && opsDiagnosticOutput == nil)
                .accessibilityLabel("导出体检报告")
            }
        }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
        .task {
            await archiveStore.loadCheckpointsIfNeeded(
                appState: appState
            )
        }
    }

    // MARK: - 结论卡

    private var savedSummary: HealthCheckSummary? {
        summaryStore.summary(for: appState.config?.baseString)
    }

    @ViewBuilder
    private var conclusionSection: some View {
        if store.isRunning {
            Section {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    ProgressView()
                    Text("正在全面体检…")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(settingsRowInsets)
        } else if let summary = savedSummary {
            Section {
                VStack(
                    alignment: .leading,
                    spacing: OneDayMetrics.spacingS
                ) {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        StatusDot(color: verdictColor(summary.overall))
                        Text(summary.headline)
                            .font(.rowTitleL.weight(.medium))
                            .foregroundStyle(DesignTokens.primaryText)
                    }
                    Text(
                        "上次体检 · "
                            + DisplayDate.relativeDateTime(
                                summary.date
                            )
                    )
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
                    if let doctor = summary.doctor {
                        groupLine(name: "自检", summary: doctor)
                    }
                    if let audit = summary.audit {
                        groupLine(name: "安全", summary: audit)
                    }
                    if let identity = summary.identity {
                        groupLine(name: "身份", summary: identity)
                    }
                }
                .padding(.vertical, OneDayMetrics.spacingS)
            } header: {
                sectionHeader("最近结论")
            }
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(settingsRowInsets)
        }
    }

    /// 体检报告全文（导出口）：最近结论＋本轮三组
    /// 全量明细（自检含通过项与明细行——屏上折叠只
    /// 呈未通过项，导出不许跟着截断）＋运维输出。
    /// 全文过 CrashReportPrivacy 同道清洗（doctor
    /// 原文可能带服务器路径/地址）后才出门。
    private func healthReportText() -> String {
        var sections: [String] = [L10n.string("有天体检报告")]
        if let summary = savedSummary {
            var lines = [
                "最近结论：\(summary.headline)",
                "体检时间：\(Self.reportDateFormatter.string(from: summary.date))",
            ]
            if let doctor = summary.doctor {
                lines.append("自检：\(doctor.headline)")
            }
            if let audit = summary.audit {
                lines.append("安全：\(audit.headline)")
            }
            if let identity = summary.identity {
                lines.append("身份：\(identity.headline)")
            }
            sections.append(lines.joined(separator: "\n"))
        }
        if let run = store.doctorRun {
            var lines = [
                "自检明细：\(run.headline)"
                    + "（通过 \(run.passCount) · 注意 \(run.warnCount)"
                    + " · 异常 \(run.failCount)）",
            ]
            if let reason = run.incompleteReason {
                lines.append(reason)
            }
            for section in run.sections {
                lines.append("")
                lines.append("◆ \(section.displayTitle)")
                for item in section.items {
                    let mark: String
                    switch item.level {
                    case .pass: mark = "✓"
                    case .warn: mark = "⚠"
                    case .fail: mark = "✗"
                    }
                    lines.append("\(mark) \(item.text)")
                    for detail in item.details {
                        lines.append("  → \(detail)")
                    }
                }
            }
            if let errorLine = run.crashErrorLine {
                lines.append("")
                lines.append(errorLine)
            }
            sections.append(lines.joined(separator: "\n"))
        }
        if let run = store.auditRun {
            var lines = [
                "安全审计：共 \(run.totalFindings) 项"
                    + (run.componentCount.map { "，涉及 \($0) 个组件" } ?? ""),
            ]
            for finding in run.findings {
                lines.append(finding.rawLine)
            }
            sections.append(lines.joined(separator: "\n"))
        }
        if let run = store.identityRun {
            var lines = ["身份对账：\(run.headline)"]
            for item in run.items {
                lines.append("\(item.title)：\(item.headline)")
                if let note = item.authorityNote {
                    lines.append("  \(note)")
                }
            }
            if let profile = run.currentProfile {
                lines.append("当前档案：\(profile)（以服务端为准）")
            }
            sections.append(lines.joined(separator: "\n"))
        }
        if let ops = opsDiagnosticOutput, !ops.isEmpty {
            sections.append("高级运维输出\n\(ops)")
        }
        return CrashReportPrivacy.scrub(
            sections.joined(separator: "\n\n")
        )
    }

    private static let reportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private func groupLine(
        name: String, summary: HealthGroupSummary
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            StatusDot(color: verdictColor(summary.verdict))
            Text(name)
                .font(.rowSubtitle)
                .foregroundStyle(DesignTokens.secondaryText)
            Text(summary.headline)
                .font(.rowSubtitle)
                .foregroundStyle(DesignTokens.primaryText)
                .lineLimit(2)
            Spacer(minLength: OneDayMetrics.spacingS)
        }
    }

    // MARK: - 开始按钮

    private var runButtonSection: some View {
        Section {
            Button {
                Task { await store.runAll(appState: appState) }
            } label: {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    if store.isRunning {
                        ProgressView()
                            .frame(width: OneDayMetrics.iconSlot, height: OneDayMetrics.iconSlot)
                        Text("正在全面体检…")
                            .font(.rowTitleL.weight(.medium))
                            .foregroundStyle(DesignTokens.secondaryText)
                    } else {
                        SettingsRowIcon(
                            symbol: "play.circle",
                            color: store.canStart ? DesignTokens.accent : DesignTokens.tertiaryText
                        )
                        Text(savedSummary == nil ? "开始首次体检" : "重新全面体检")
                            .font(.rowTitleL.weight(.medium))
                            .foregroundStyle(store.canStart ? DesignTokens.accent : DesignTokens.tertiaryText)
                    }
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                .contentShape(Rectangle())
            }
            .disabled(!store.canStart)
            .listRowBackground(DesignTokens.rowBackground)
            .listRowInsets(settingsRowInsets)
        }
    }

    // MARK: - 自检组

    private var doctorSection: some View {
        Section {
            groupStatusRow(
                action: .doctor,
                idleText: "检查服务器自身的配置、环境与依赖"
            )
            if case .failed = store.doctorPhase {
                retryRow(.doctor)
            }
            if let run = store.doctorRun {
                doctorCountsRow(run)
                if let reason = run.incompleteReason {
                    Text(reason)
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                doctorDetailRow(run)
            }
        } header: {
            sectionHeader("自检")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(settingsRowInsets)
    }

    private func doctorCountsRow(_ run: DoctorRun) -> some View {
        Text(
            "通过 \(run.passCount) · 注意 \(run.warnCount)"
                + " · 异常 \(run.failCount)"
        )
        .font(.rowSubtitle)
        .foregroundStyle(DesignTokens.secondaryText)
    }

    /// 明细折叠：分组人话名＋三档计数，异常/注意项逐
    /// 条呈原文，崩溃异常行原文垫底（结论人话、明细
    /// 原文——探活 §四的折中口径）
    private func doctorDetailRow(_ run: DoctorRun) -> some View {
        DisclosureGroup("查看明细") {
            ForEach(
                Array(run.sections.enumerated()), id: \.offset
            ) { _, section in
                VStack(
                    alignment: .leading,
                    spacing: OneDayMetrics.spacingXS
                ) {
                    Text(
                        "\(section.displayTitle) · 通过 \(section.passCount)"
                            + " · 注意 \(section.warnCount)"
                            + " · 异常 \(section.failCount)"
                    )
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
                    ForEach(
                        Array(
                            section.items
                                .filter { $0.level != .pass }
                                .enumerated()
                        ),
                        id: \.offset
                    ) { _, item in
                        HStack(
                            alignment: .top,
                            spacing: OneDayMetrics.spacingS
                        ) {
                            Text(item.level == .warn ? "⚠" : "✗")
                                .foregroundStyle(
                                    item.level == .warn
                                        ? DesignTokens.warning : DesignTokens.danger
                                )
                            VStack(
                                alignment: .leading,
                                spacing: OneDayMetrics.spacingMicro
                            ) {
                                Text(item.text)
                                    .font(.rowSubtitle)
                                    .foregroundStyle(DesignTokens.primaryText)
                                ForEach(
                                    Array(item.details.enumerated()),
                                    id: \.offset
                                ) { _, detail in
                                    Text(detail)
                                        .font(.rowSubtitle)
                                        .foregroundStyle(
                                            DesignTokens.secondaryText
                                        )
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, OneDayMetrics.spacingXS)
            }
            if let errorLine = run.crashErrorLine {
                Text(errorLine)
                    .font(DesignTokens.codeCaption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .font(.rowTitleL)
        .foregroundStyle(DesignTokens.primaryText)
    }

    // MARK: - 安全组

    private var auditSection: some View {
        Section {
            groupStatusRow(
                action: .securityAudit,
                idleText: "检查已知漏洞与修复版本"
            )
            if case .failed = store.auditPhase {
                retryRow(.securityAudit)
            }
            if let run = store.auditRun, !run.findings.isEmpty {
                ForEach(
                    Array(run.findings.enumerated()), id: \.offset
                ) { _, finding in
                    findingRow(finding)
                }
            }
        } header: {
            sectionHeader("安全")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(settingsRowInsets)
    }

    private func findingRow(_ finding: AuditFinding) -> some View {
        VStack(
            alignment: .leading, spacing: OneDayMetrics.spacingMicro
        ) {
            HStack(spacing: OneDayMetrics.spacingS) {
                Text(finding.severity.word)
                    .font(.rowSubtitle)
                    .foregroundStyle(severityColor(finding.severity))
                Text(finding.packageName)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                if let version = finding.installedVersion {
                    Text(version)
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            if let fixed = finding.fixedIn {
                Text("可升级到 \(fixed) 修复")
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            if let ghsa = finding.ghsa {
                Text(ghsa)
                    .font(DesignTokens.codeCaption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .padding(.vertical, OneDayMetrics.spacingXS)
    }

    // MARK: - 身份对账组（H1-d）

    /// 体检第四组：认领三项只读核对（主线绑定/消息
    /// 路由/会话目录）逐项呈现——状态点＋人话结论＋
    /// （不一致时）哪边为准的提示。当前档案只报服务
    /// 端现行值、不参与判定（App 侧没有第二真源，不
    /// 造假对账），单列一行说明白。
    private var identitySection: some View {
        Section {
            identityStatusRow
            if case .failed = store.identityPhase {
                Button {
                    Task {
                        await store.retryIdentity(appState: appState)
                    }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(DesignTokens.primaryText)
                            .accessibilityHidden(true)
                        Text("重试这一项")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer(minLength: OneDayMetrics.spacingS)
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    .contentShape(Rectangle())
                }
                .disabled(!store.canStart)
            }
            if let run = store.identityRun {
                ForEach(
                    Array(run.items.enumerated()), id: \.offset
                ) { _, item in
                    identityItemRow(item)
                }
                if let profile = run.currentProfile {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        Text("当前档案")
                            .font(.rowSubtitle)
                            .foregroundStyle(DesignTokens.secondaryText)
                        Spacer(minLength: OneDayMetrics.spacingS)
                        Text(profile)
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                    }
                    Text("档案以服务端为准，这里只报现行值，不参与核对判定。")
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
        } header: {
            sectionHeader("身份对账")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(settingsRowInsets)
    }

    /// 身份组状态行（与两组同式四态）：跑中/结论/
    /// 失败/未跑（有留痕读留痕、无留痕显说明）
    @ViewBuilder
    private var identityStatusRow: some View {
        switch store.identityPhase {
        case .running(let since):
            HStack(spacing: OneDayMetrics.spacingSM) {
                ProgressView()
                HStack(spacing: 4) {
                    Text("正在核对…")
                    Text(since, style: .timer)
                        .monospacedDigit()
                }
                .font(.rowTitleL)
                .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        case .finished:
            if let run = store.identityRun {
                HStack(spacing: OneDayMetrics.spacingS) {
                    StatusDot(color: verdictColor(run.verdict))
                    Text(run.headline)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
        case .failed(let message):
            HStack(spacing: OneDayMetrics.spacingS) {
                StatusDot(color: DesignTokens.warning)
                Text(message)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        case .idle:
            if let group = savedSummary?.identity {
                HStack(spacing: OneDayMetrics.spacingS) {
                    StatusDot(color: verdictColor(group.verdict))
                    Text(group.headline)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            } else {
                Text("核对主线绑定、消息路由与会话目录对不对得上")
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
        }
    }

    private func identityItemRow(_ item: IdentityItem) -> some View {
        HStack(
            alignment: .top, spacing: OneDayMetrics.spacingS
        ) {
            StatusDot(color: verdictColor(item.verdict))
                .padding(.top, OneDayMetrics.spacingXS)
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingMicro
            ) {
                Text(item.title)
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
                Text(item.headline)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                if let note = item.authorityNote {
                    Text(note)
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
        }
        .padding(.vertical, OneDayMetrics.spacingXS)
    }

    // MARK: - 存档段（H1-b）

    private var latestBackupArchiveName: String? {
        archiveStore.backupRun?.archiveName
            ?? backupRecordStore.record(for: appState.config?.baseString)?.archiveName
    }

    private var archiveSection: some View {
        Section {
            readinessRow
            backupStatusRow
            backupButtonRow
            if let archive = latestBackupArchiveName, !archive.isEmpty {
                if let url = downloadedBackupURL {
                    ShareLink(item: url) {
                        HStack(spacing: OneDayMetrics.spacingS) {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(DesignTokens.accent)
                            Text("导出已下载的备份包")
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.accent)
                            Spacer()
                        }
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    }
                } else {
                    Button {
                        Task { await downloadBackupArchive(archive) }
                    } label: {
                        HStack(spacing: OneDayMetrics.spacingS) {
                            if downloadingBackup {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.down.doc")
                                    .foregroundStyle(DesignTokens.accent)
                            }
                            Text(downloadingBackup ? "正在下载备份包…" : "下载最近备份包 (.zip)")
                                .font(.rowTitleL)
                                .foregroundStyle(DesignTokens.accent)
                            Spacer()
                        }
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    }
                    .disabled(downloadingBackup)
                }
            }
            if let opsFeedback {
                Text(opsFeedback)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        } header: {
            sectionHeader("存档")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(settingsRowInsets)
    }

    /// 升级前检查单联动行（存档段顶部）：新鲜备份＋
    /// 体检留痕合成一句人话判断，只呈现、不执行升级
    private var readinessRow: some View {
        let readiness = ArchiveReadinessJudge.judge(
            backup: backupRecordStore.record(
                for: appState.config?.baseString
            ),
            health: savedSummary,
            now: Date()
        )
        return HStack(spacing: OneDayMetrics.spacingS) {
            StatusDot(
                color: readiness.ready
                    ? DesignTokens.success : DesignTokens.warning
            )
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingMicro
            ) {
                Text("升级前检查")
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
                Text(readiness.headline)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
            }
            Spacer(minLength: OneDayMetrics.spacingS)
        }
        .padding(.vertical, OneDayMetrics.spacingXS)
    }

    /// 备份状态行：跑中（进度＋已用时）／本轮判读／
    /// 引擎失败（人话原因，下方按钮即重试）／未跑
    /// （有留痕读留痕、无留痕显说明）
    @ViewBuilder
    private var backupStatusRow: some View {
        switch archiveStore.backupPhase {
        case .running(let since):
            HStack(spacing: OneDayMetrics.spacingSM) {
                ProgressView()
                HStack(spacing: 4) {
                    Text("正在备份…")
                    Text(since, style: .timer)
                        .monospacedDigit()
                }
                .font(.rowTitleL)
                .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        case .finished:
            if let run = archiveStore.backupRun {
                backupResultRows(
                    headline: run.headline,
                    state: run.state,
                    archiveName: run.archiveName,
                    caption: nil
                )
            }
        case .failed(let message):
            HStack(spacing: OneDayMetrics.spacingS) {
                StatusDot(color: DesignTokens.warning)
                Text(message)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        case .idle:
            if let record = backupRecordStore.record(
                for: appState.config?.baseString
            ) {
                backupResultRows(
                    headline: record.headline,
                    state: record.state,
                    archiveName: record.archiveName,
                    caption: "上次备份 · "
                        + DisplayDate.relativeDateTime(record.date)
                )
            } else {
                Text("还没备过份——备份会在服务器上生成一份完整存档")
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
        }
    }

    private func backupResultRows(
        headline: String, state: BackupRun.State,
        archiveName: String?, caption: String?
    ) -> some View {
        VStack(
            alignment: .leading, spacing: OneDayMetrics.spacingMicro
        ) {
            HStack(spacing: OneDayMetrics.spacingS) {
                StatusDot(color: backupStateColor(state))
                Text(headline)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            if let caption {
                Text(caption)
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            if let archiveName {
                Text(archiveName)
                    .font(DesignTokens.codeCaption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, OneDayMetrics.spacingXS)
    }

    private var backupButtonRow: some View {
        Button {
            Task {
                await archiveStore.runBackup(appState: appState)
                // 备份完成后顺手刷新检查点呈现（同一件
                // 「存档现状」，不让用户看旧数）
                await archiveStore.loadCheckpoints(
                    appState: appState
                )
            }
        } label: {
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: "archivebox")
                    .foregroundStyle(DesignTokens.primaryText)
                    .accessibilityHidden(true)
                Text("立即备份")
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
            .contentShape(Rectangle())
        }
        .disabled(!archiveStore.canStartBackup)
    }

    private func backupStateColor(
        _ state: BackupRun.State
    ) -> Color {
        switch state {
        case .clean: return DesignTokens.success
        case .attention: return DesignTokens.warning
        case .failed: return DesignTokens.danger
        }
    }

    // MARK: - 检查点段（H1-b）

    /// 检查点如实呈现：现役实例恒空就是「暂无检查
    /// 点」的诚实空状态；不做假数据、不当新鲜度数
    /// 据源；清理（prune）不放行——本段没有清理按钮。
    private var checkpointsSection: some View {
        Section {
            switch archiveStore.checkpointsPhase {
            case .failed(let message):
                HStack(spacing: OneDayMetrics.spacingS) {
                    StatusDot(color: DesignTokens.warning)
                    Text(message)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
                Button {
                    Task {
                        await archiveStore.loadCheckpoints(
                            appState: appState
                        )
                    }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(DesignTokens.primaryText)
                            .accessibilityHidden(true)
                        Text("重新读取")
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer(minLength: OneDayMetrics.spacingS)
                    }
                    .frame(
                        minHeight: OneDayMetrics.settingsRowHeight
                    )
                    .contentShape(Rectangle())
                }
            case .finished:
                if let checkpoints = archiveStore.checkpoints {
                    if checkpoints.isEmpty {
                        OneDayDesign.EmptyState(
                            icon: "clock.arrow.circlepath",
                            title: "暂无检查点",
                            message: "这台服务器上还没有检查点记录。"
                        )
                        .padding(.vertical, OneDayMetrics.spacingM)
                    } else {
                        ForEach(
                            Array(
                                checkpoints.sessions.enumerated()
                            ),
                            id: \.offset
                        ) { _, session in
                            checkpointRow(session)
                        }
                        Text(
                            "共 \(checkpoints.sessions.count) 个会话 · "
                                + ByteCountFormatter.string(
                                    fromByteCount: Int64(
                                        checkpoints.totalBytes
                                    ),
                                    countStyle: .file
                                )
                        )
                        .font(.rowSubtitle)
                        .foregroundStyle(DesignTokens.secondaryText)
                        Button(role: .destructive) {
                            showPruneConfirm = true
                        } label: {
                            HStack(spacing: OneDayMetrics.spacingS) {
                                if pruningCheckpoints {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "trash")
                                }
                                Text(pruningCheckpoints ? "正在清理检查点…" : "清理过期检查点")
                                    .font(.rowTitleL)
                                Spacer()
                            }
                            .frame(minHeight: OneDayMetrics.settingsRowHeight)
                        }
                        .disabled(pruningCheckpoints)
                        .confirmAlert(
                            isPresented: $showPruneConfirm,
                            title: "清理过期检查点？",
                            message: "将调用服务端清理过期文件检查点以释放磁盘空间。",
                            actionTitle: "清理",
                            isDestructive: true
                        ) {
                            Task { await pruneCheckpoints() }

                        }
                    }
                }
            case .idle, .running:
                HStack(spacing: OneDayMetrics.spacingSM) {
                    ProgressView()
                    Text("正在读取检查点…")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
        } header: {
            sectionHeader("检查点")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(settingsRowInsets)
    }

    private func checkpointRow(
        _ session: CheckpointsResponse.Session
    ) -> some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingMicro
            ) {
                Text(session.session)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Text("\(session.files) 个文件")
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            Text(
                ByteCountFormatter.string(
                    fromByteCount: Int64(session.bytes),
                    countStyle: .file
                )
            )
            .font(.rowSubtitle)
            .foregroundStyle(DesignTokens.secondaryText)
        }
        .padding(.vertical, OneDayMetrics.spacingXS)
    }

    // MARK: - 组状态行（两组共用）

    /// 组状态一行的四态呈现：跑中（进度＋已用时）／
    /// 本轮结论／失败（人话原因）／未跑（有留痕读留
    /// 痕、无留痕显说明）
    @ViewBuilder
    private func groupStatusRow(
        action: HealthAction, idleText: String
    ) -> some View {
        switch store.phase(for: action) {
        case .running(let since):
            HStack(spacing: OneDayMetrics.spacingSM) {
                ProgressView()
                HStack(spacing: 4) {
                    Text("正在检查…")
                    Text(since, style: .timer)
                        .monospacedDigit()
                }
                .font(.rowTitleL)
                .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        case .finished:
            if let headline = sessionHeadline(for: action),
               let verdict = sessionVerdict(for: action) {
                HStack(spacing: OneDayMetrics.spacingS) {
                    StatusDot(color: verdictColor(verdict))
                    Text(headline)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
        case .failed(let message):
            HStack(spacing: OneDayMetrics.spacingS) {
                StatusDot(color: DesignTokens.warning)
                Text(message)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        case .idle:
            if let group = savedGroup(for: action) {
                HStack(spacing: OneDayMetrics.spacingS) {
                    StatusDot(color: verdictColor(group.verdict))
                    Text(group.headline)
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer(minLength: OneDayMetrics.spacingS)
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            } else {
                Text(idleText)
                    .font(.rowSubtitle)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
        }
    }

    private func retryRow(_ action: HealthAction) -> some View {
        Button {
            Task { await store.retry(action, appState: appState) }
        } label: {
            HStack(spacing: OneDayMetrics.spacingS) {
                Image(systemName: "arrow.clockwise")
                    .foregroundStyle(DesignTokens.primaryText)
                    .accessibilityHidden(true)
                Text("重试这一项")
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: OneDayMetrics.spacingS)
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
            .contentShape(Rectangle())
        }
        .disabled(!store.canStart)
    }

    private func sessionHeadline(for action: HealthAction) -> String? {
        switch action {
        case .doctor: return store.doctorRun?.headline
        case .securityAudit: return store.auditRun?.headline
        }
    }

    private func sessionVerdict(for action: HealthAction) -> HealthVerdict? {
        switch action {
        case .doctor: return store.doctorRun?.verdict
        case .securityAudit: return store.auditRun?.verdict
        }
    }

    private func savedGroup(
        for action: HealthAction
    ) -> HealthGroupSummary? {
        switch action {
        case .doctor: return savedSummary?.doctor
        case .securityAudit: return savedSummary?.audit
        }
    }

    // MARK: - 口径件

    private func sectionHeader(_ title: String) -> some View {
        SettingsSectionHeader(title)
    }

    private func verdictColor(_ verdict: HealthVerdict) -> Color {
        switch verdict {
        case .ok: return DesignTokens.success
        case .attention: return DesignTokens.warning
        case .problem: return DesignTokens.danger
        case .incomplete: return DesignTokens.tertiaryText
        }
    }

    private func severityColor(
        _ severity: AuditFinding.Severity
    ) -> Color {
        switch severity {
        case .critical, .high: return DesignTokens.danger
        case .moderate: return DesignTokens.warning
        case .low: return DesignTokens.secondaryText
        }
    }

    private func downloadBackupArchive(_ archive: String) async {
        downloadingBackup = true
        opsFeedback = nil
        defer { downloadingBackup = false }
        do {
            let data = try await appState.performAdmin { client, config in
                try await client.downloadOpsBackup(config: config, archive: archive)
            }
            let fileName = (archive as NSString).lastPathComponent
            let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(
                fileName.isEmpty ? "hermes-backup.zip" : fileName
            )
            try data.write(to: tmpURL, options: .atomic)
            downloadedBackupURL = tmpURL
            Haptics.success()
            opsFeedback = "备份包已下载（\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))），可点击上方导出。"
        } catch {
            opsFeedback = "下载失败：\(error.localizedDescription)"
        }
    }

    private func pruneCheckpoints() async {
        pruningCheckpoints = true
        opsFeedback = nil
        defer { pruningCheckpoints = false }
        do {
            let receipt = try await appState.performAdmin { client, config in
                try await client.pruneOpsCheckpoints(config: config)
            }
            Haptics.success()
            opsFeedback = receipt.message
            await archiveStore.loadCheckpoints(appState: appState)
        } catch {
            opsFeedback = "清理失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 原生高级运维与排障（prompt-size / dump / debug-share / config-migrate / import）

    private var advancedOpsSection: some View {
        Section {
            opsActionRow(id: "prompt-size", symbol: "text.magnifyingglass", title: "分析系统提示词体积") {
                try await appState.performAdmin { client, config in
                    try await client.opsPromptSize(config: config)
                }
            }
            opsActionRow(id: "dump", symbol: "doc.zipper", title: "生成排障导出包 (Dump)") {
                try await appState.performAdmin { client, config in
                    try await client.opsDump(config: config)
                }
            }
            opsActionRow(id: "debug-share", symbol: "square.and.arrow.up", title: "生成脱敏排障分享链接") {
                try await appState.performAdmin { client, config in
                    try await client.opsDebugShare(config: config)
                }
            }
            opsActionRow(id: "config-migrate", symbol: "arrow.triangle.2.circlepath", title: "执行配置自动迁移") {
                try await appState.performAdmin { client, config in
                    try await client.opsConfigMigrate(config: config)
                }
            }
            Button {
                showImportAlert = true
            } label: {
                HStack(spacing: OneDayMetrics.spacingS) {
                    SettingsRowIcon(symbol: "tray.and.arrow.down")
                    Text("从服务端存档路径恢复")
                        .font(.rowTitleL)
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .disabled(runningOpsAction != nil)
            .blurScaleAlert(Text("从存档恢复"), isPresented: $showImportAlert) {
                TextField("服务端 .zip 存档路径", text: $importArchivePath)
                Button("取消", role: .cancel) {}
                Button("开始恢复") {
                    let target = importArchivePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !target.isEmpty else { return }
                    Task {
                        await runOpsTool(id: "import") {
                            try await appState.performAdmin { client, config in
                                try await client.opsImportArchive(config: config, archivePath: target)
                            }
                        }
                    }
                }
            } message: {
                Text("输入宿主机上的 Hermes 备份归档路径以执行恢复。")
            }

            if let opsShareURL, !opsShareURL.isEmpty {
                SettingsValueRow(
                    symbol: "link",
                    tint: DesignTokens.accent,
                    title: "排障分享链接",
                    value: opsShareURL,
                    monospaced: true,
                    copyable: true
                )
            }

            if let opsDiagnosticOutput, !opsDiagnosticOutput.isEmpty {
                Text(opsDiagnosticOutput)
                    .font(DesignTokens.codeCaption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .textSelection(.enabled)
                    .padding(.vertical, 4)
            }
        } header: {
            sectionHeader("高级运维与排障")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(settingsRowInsets)
    }

    private func opsActionRow(
        id: String,
        symbol: String,
        title: String,
        work: @escaping () async throws -> OpsDiagnosticResult
    ) -> some View {
        Button {
            Task { await runOpsTool(id: id, work: work) }
        } label: {
            HStack(spacing: OneDayMetrics.spacingS) {
                if runningOpsAction == id {
                    ProgressView().controlSize(.small)
                        .frame(width: 28, height: 28)
                } else {
                    SettingsRowIcon(symbol: symbol)
                }
                Text(title)
                    .font(.rowTitleL)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
            }
            .frame(minHeight: OneDayMetrics.settingsRowHeight)
        }
        .disabled(runningOpsAction != nil)
    }

    private func runOpsTool(
        id: String,
        work: () async throws -> OpsDiagnosticResult
    ) async {
        runningOpsAction = id
        opsFeedback = nil
        defer { runningOpsAction = nil }
        do {
            let res = try await work()
            if let url = res.shareURL, !url.isEmpty { opsShareURL = url }
            let detail = res.output ?? res.path ?? res.message ?? "操作已完成"
            opsDiagnosticOutput = String(detail.prefix(1200))
            opsFeedback = res.message ?? "已完成"
            Haptics.success()
        } catch {
            opsFeedback = "操作失败：\(error.localizedDescription)"
            Haptics.error()
        }
    }

    private var settingsRowInsets: EdgeInsets {
        OneDayMetrics.settingsRowInsets
    }
}
