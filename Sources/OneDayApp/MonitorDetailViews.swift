import OneDayCore
import OneDayDesign
import SwiftUI

/// 监测详情（0.12.0 P6）：监测本体信息（盯什么/频率/
/// 状态/最近检查与失败原因）＋变化记录列表（时刻＋
/// 摘要＋未读点）；点一条变化进差异页。记录只读服务
/// 端数据，有什么呈现什么，不拼假 diff。
struct MonitorDetailView: View {
    let store: MonitorsStore
    let monitorID: String
    var onClose: (() -> Void)?

    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false
    /// 通知落点深链（§123 H2）：编程式推入的变化 id
    /// （与变化行 NavigationLink 并存）
    @State private var deepLinkChangeID: String?

    var body: some View {
        Group {
            if let monitor = store.monitor(id: monitorID) {
                content(monitor)
            } else {
                ContentUnavailableView {
                    Label("监测已不在", systemImage: "eye.slash").foregroundStyle(DesignTokens.pageText)
                } description: {
                    Text("这条监测已经不在列表里了。").foregroundStyle(DesignTokens.pageHint)
                }
            }
        }
        .tint(DesignTokens.accent)
        .background(DesignTokens.pageBackground)
        .navigationTitle(store.monitor(id: monitorID)?.name ?? L10n.string("监测"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.loadChanges(appState: appState, monitorID: monitorID)
            // §123（H2）：深链对号消费——monitorID 对上
            // 且变化确在账上才继续推变化详情，消费即清
            // AppState（防下次手动进本页时旧链复活）；
            // 对不上/变化已滚没了就停在本页，如实降级
            if let deepLink = appState.router.monitorDeepLink,
               deepLink.monitorID == monitorID {
                appState.router.monitorDeepLink = nil
                if let changeID = deepLink.changeID,
                   store.changes[monitorID]?.contains(
                       where: { $0.id == changeID }
                   ) == true {
                    deepLinkChangeID = changeID
                }
            }
        }
        .navigationDestination(item: $deepLinkChangeID) { changeID in
            MonitorChangeDetailView(
                store: store, monitorID: monitorID,
                changeID: changeID
            )
        }
        .refreshable {
            await store.load(appState: appState)
            await store.loadChanges(appState: appState, monitorID: monitorID)
        }
        .confirmAlert(
            isPresented: $confirmingDelete,
            title: "删除这条监测？",
            message: "删除后，它的变化记录也会一并删掉。",
            actionTitle: "删除"
        ) {
            Task {
                if await store.delete(
                    appState: appState, monitorID: monitorID
                ) {
                    if let onClose { onClose() } else { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ monitor: BridgeMonitor) -> some View {
        List {
            Section {
                infoRow("盯什么", monitor.target)
                if !monitor.scheduleText.isEmpty {
                    infoRow("频率", monitor.scheduleText)
                }
                infoRow(
                    "状态",
                    L10n.string(MonitorPresentation.statusText(of: monitor))
                )
                if let checkedAt = monitor.lastCheckedAt {
                    infoRow(
                        "最近检查",
                        DisplayDate.dateTime(
                            Date(timeIntervalSince1970: checkedAt)
                        )
                    )
                }
                // §344（失败给人话）：原因文案走
                // MonitorPresentation.failureReasonText
                // ——服务端原文先过 §233 安全门才上屏，
                // 不过门落通用句（旧版 lastError 红字
                // 直出、英文技术串原样露面）
                if let reason = MonitorPresentation.failureReasonText(
                    of: monitor
                ) {
                    VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                        Text("失败原因")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.settingsHint)
                        Text(reason)
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.danger)
                    }
                }
            }
            .listRowBackground(settingsRowSurface)
            controlsSection(monitor)
            Section {
                changesContent(monitor)
            } header: {
                Text("变化记录").foregroundStyle(DesignTokens.pageHint)
            }
            .listRowBackground(settingsRowSurface)
            Section {
                Button("删除监测", role: .destructive) {
                    confirmingDelete = true
                }
                .disabled(store.actingIDs.contains(monitorID))
            }
            .listRowBackground(settingsRowSurface)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    /// 控制区（0.12.1）：立即检查＋暂停/恢复，与行内
    /// 长按菜单同一套动作同一回读口径；动作中禁用，
    /// 未确认/失败的人话（已暂停 409 等）留本区内
    @ViewBuilder
    private func controlsSection(_ monitor: BridgeMonitor) -> some View {
        let acting = store.actingIDs.contains(monitorID)
        Section {
            Button {
                Task {
                    await store.checkNow(
                        appState: appState, monitorID: monitorID
                    )
                }
            } label: {
                HStack {
                    Label("立即检查", systemImage: "arrow.clockwise")
                    if acting {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(acting)
            if monitor.enabled {
                Button {
                    Task {
                        await store.setEnabled(
                            appState: appState, monitorID: monitorID,
                            enabled: false
                        )
                    }
                } label: {
                    Label("暂停监测", systemImage: "pause.circle")
                }
                .disabled(acting)
            } else {
                Button {
                    Task {
                        await store.setEnabled(
                            appState: appState, monitorID: monitorID,
                            enabled: true
                        )
                    }
                } label: {
                    Label("恢复监测", systemImage: "play.circle")
                }
                .disabled(acting)
            }
            if let note = store.notes[monitorID], !note.isEmpty {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.danger)
            }
        }
        .listRowBackground(settingsRowSurface)
    }

    @ViewBuilder
    private func changesContent(_ monitor: BridgeMonitor) -> some View {
        if store.changesLoading.contains(monitorID),
           store.changes[monitorID] == nil {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
        } else if let error = store.changesErrors[monitorID] {
            Text(error)
                .font(.footnote)
                .foregroundStyle(DesignTokens.danger)
        } else if let changes = store.changes[monitorID] {
            if changes.isEmpty {
                ContentUnavailableView {
                    Label("还没有检出过变化。", systemImage: "eye")
                        .foregroundStyle(DesignTokens.settingsHint)
                }
            } else {
                ForEach(changes) { change in
                    NavigationLink {
                        MonitorChangeDetailView(
                            store: store, monitorID: monitorID,
                            changeID: change.id
                        )
                    } label: {
                        changeRow(change)
                    }
                    .springSwipeActions(trailing: [
                        SpringSwipeAction(
                            "标已读", systemImage: "envelope.open.fill",
                            doneTitle: "已读", isEnabled: !change.read
                        ) {
                            Task {
                                await store.markRead(
                                    appState: appState,
                                    monitorID: monitorID,
                                    changeID: change.id
                                )
                            }
                        },
                    ])
                }
            }
        }
    }

    /// 变化行（§344，三段式）：左 IconTile（eye＝监
    /// 测身份字形，与定时/台账监测行同形）＋未读点
    /// 作砖右上角标／中摘要＋日期／右时刻——旧版无
    /// 图标位、未读点独占左列、完整日期时间全压中
    /// 列一行。日期/时刻走 AdminFormat 既有格式件
    /// （与定时行同口径），不再用完整日期时间串
    private func changeRow(_ change: BridgeMonitorChange) -> some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            ZStack(alignment: .topTrailing) {
                IconTile(symbol: "eye")
                if !change.read {
                    Circle()
                        .fill(DesignTokens.accent)
                        .frame(width: 10, height: 10)
                        .overlay {
                            Circle().stroke(
                                DesignTokens.settingsSurface, lineWidth: 1.5
                            )
                        }
                        .offset(x: 3, y: -3)
                        .accessibilityLabel("未读")
                }
            }
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(change.summary)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.settingsText)
                    .lineLimit(2)
                Text(
                    AdminFormat.day(
                        Date(timeIntervalSince1970: change.detectedAt)
                    )
                )
                .font(.footnote)
                .foregroundStyle(DesignTokens.settingsHint)
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            Text(
                AdminFormat.timeOnly(
                    Date(timeIntervalSince1970: change.detectedAt)
                )
            )
            .font(.metaMonospaced)
            .monospacedDigit()
            .foregroundStyle(DesignTokens.settingsHint)
            .lineLimit(1)
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
            Text(L10n.string(label))
                .font(.footnote)
                .foregroundStyle(DesignTokens.settingsHint)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.settingsText)
                .textSelection(.enabled)
        }
    }
}

/// 变化差异页（0.12.0 P6）：摘要＋变化前/后原文块——
/// 有什么给什么；桥没存原文时明说没有保存原文，
/// 绝不拿摘要拼成假 diff。打开即标记已读（回读
/// 列表对账未读数在 MonitorsStore）。
struct MonitorChangeDetailView: View {
    let store: MonitorsStore
    let monitorID: String
    let changeID: String

    @Environment(AppState.self) private var appState
    @Environment(\.settingsRowSurface) private var settingsRowSurface
    /// 原文展开态（§123 N3）：变化前/后各自独立开合，
    /// 默认收起只显预览
    @State private var beforeExpanded = false
    @State private var afterExpanded = false

    private var change: BridgeMonitorChange? {
        store.changes[monitorID]?.first { $0.id == changeID }
    }

    var body: some View {
        Group {
            if let change {
                let rows = MonitorChangeDetail.rows(for: change)
                List {
                    Section {
                        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                            Text(rows.summary)
                                .font(.body)
                                .foregroundStyle(DesignTokens.settingsText)
                            Text(
                                Date(timeIntervalSince1970: change.detectedAt)
                                    .formatted(
                                        date: .abbreviated,
                                        time: .shortened
                                    )
                            )
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.settingsHint)
                        }
                    }
                    .listRowBackground(settingsRowSurface)
                    if let before = rows.before {
                        Section {
                            originalBlock(
                                full: before,
                                preview: rows.beforePreview ?? before,
                                truncated: rows.beforeTruncated,
                                expanded: $beforeExpanded
                            )
                        } header: {
                            Text("变化前").foregroundStyle(DesignTokens.pageHint)
                        }
                        .listRowBackground(settingsRowSurface)
                    }
                    if let after = rows.after {
                        Section {
                            originalBlock(
                                full: after,
                                preview: rows.afterPreview ?? after,
                                truncated: rows.afterTruncated,
                                expanded: $afterExpanded
                            )
                        } header: {
                            Text("变化后").foregroundStyle(DesignTokens.pageHint)
                        }
                        .listRowBackground(settingsRowSurface)
                    }
                    if !rows.hasOriginalText {
                        Section {
                            Text("这次变化没有保存变化前后的原文，只有上面的摘要。")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.settingsHint)
                        }
                        .listRowBackground(settingsRowSurface)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            } else {
                ContentUnavailableView {
                    Label("记录已不在", systemImage: "doc.text.magnifyingglass").foregroundStyle(DesignTokens.pageText)
                } description: {
                    Text("这条变化记录已经不在列表里了。").foregroundStyle(DesignTokens.pageHint)
                }
            }
        }
        .tint(DesignTokens.accent)
        .background(DesignTokens.pageBackground)
        .navigationTitle("变化详情")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.markRead(
                appState: appState, monitorID: monitorID,
                changeID: changeID
            )
        }
    }

    /// 原文块（§123 N3）：默认只铺预览（Core 限长截
    /// 断），被截断时给「展开全文」开合钮，展开后全
    /// 文原样呈现；没截断的短原文直接全显、无多余
    /// 钮。桥没有要点数据——不编造要点，结构化只到
    /// 摘要（页头）＋预览＋原文折叠这一层
    @ViewBuilder
    private func originalBlock(
        full: String, preview: String, truncated: Bool,
        expanded: Binding<Bool>
    ) -> some View {
        if truncated {
            Text(expanded.wrappedValue ? full : preview)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.settingsText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                expanded.wrappedValue.toggle()
            } label: {
                Text(
                    expanded.wrappedValue
                        ? "收起全文" : "展开全文"
                )
                .font(.footnote)
            }
            .buttonStyle(.odPressable)
        } else {
            Text(full)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.settingsText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
