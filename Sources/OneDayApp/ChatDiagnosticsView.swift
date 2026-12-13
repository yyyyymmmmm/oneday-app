import OneDayCore
import OneDayDesign
import SwiftUI

/// 聊天渲染诊断面（扁平叶子页，不再套娃嵌套崩溃报告）
struct ChatDiagnosticsView: View {
    @State private var refreshTick = 0
    @State private var showInternalSwitches = false
    @State private var shareItem: FileShareItem?

    @AppStorage(ChatListIncrementalFeature.defaultsKey)
    private var chatListIncrementalEnabled = true
    @AppStorage(ChatListSingleSectionFeature.defaultsKey)
    private var chatListSingleSectionEnabled = true
    @AppStorage(ChatListCoalesceWindowDropFeature.defaultsKey)
    private var chatListDropCoalesceWindow = true
    @AppStorage(ChatListSettleSingleBeatFeature.defaultsKey)
    private var chatListSettleSingleBeat = true
    @AppStorage(ChatListDrawerFreezeDropFeature.defaultsKey)
    private var chatListDropDrawerFreeze = true
    @AppStorage(ChatListScrollLedgerFeature.defaultsKey)
    private var chatListScrollLedger = true
    @AppStorage(ChatListSelectionKeyGuardFeature.defaultsKey)
    private var chatListSelectionKeyGuard = true
    @AppStorage(CrashCollectionFeature.defaultsKey)
    private var crashCollectionEnabled = true

    var body: some View {
        let _ = refreshTick
        List {
            SettingsHeroCard(
                symbol: "doc.text.magnifyingglass",
                tint: DesignTokens.systemIndigo,
                title: L10n.string("诊断"),
                subtitle: L10n.string("列表流畅度和本机诊断。")
            )

            labSection

            Section {
                DisclosureGroup("卡顿探针") {
                    Text(ChatLagProbe.summaryLine()).font(.metaMonospaced).textSelection(.enabled)
                }
                DisclosureGroup("量测台") {
                    Text(ChatNativeRowMeasureDesk.backlogLine()).font(.metaMonospaced).textSelection(.enabled)
                }
                DisclosureGroup("气泡解析") {
                    Text(bubbleLine()).font(.metaMonospaced).textSelection(.enabled)
                }
            }
            .listRowBackground(DesignTokens.rowBackground)

            Section {
                let traces = ChatDiagTrace.snapshots
                if traces.isEmpty {
                    Text("暂无留痕")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                } else {
                    ForEach(
                        Array(traces.reversed().enumerated()),
                        id: \.offset
                    ) { _, line in
                        Text(line)
                            .font(.metaMonospaced)
                            .textSelection(.enabled)
                    }
                }
            } header: {
                SettingsSectionHeader(L10n.string("诊断留痕"))
            }
            .listRowBackground(DesignTokens.rowBackground)

        }
        .settingsListLayout()
        .navigationTitle("诊断")
        .modifier(SettingsDetailTitle())
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                // 2026-12-02：诊断面不再只有划选复制——
                // 探针/量测台/留痕全量写成文件走系统
                // 分享（留痕按留存顺序全量、逐行过反
                // 馈同道脱敏门，与反馈附件同口径）
                Button {
                    shareItem = try? FileShareItem.write(
                        data: Data(exportText().utf8),
                        name: "chat-diagnostics.txt"
                    )
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("导出诊断全文")
                Button("刷新") { refreshTick += 1 }
            }
        }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
    }

    /// 导出全文：三段读数＋诊断留痕全量（留存上限
    /// 20 条，见 ChatDiagTrace.cap——本机留多少导
    /// 多少，不再在出口截断）
    private func exportText() -> String {
        var sections: [String] = [
            L10n.string("卡顿探针") + "\n" + ChatLagProbe.summaryLine(),
            L10n.string("量测台") + "\n" + ChatNativeRowMeasureDesk.backlogLine(),
            L10n.string("气泡解析") + "\n" + bubbleLine(),
        ]
        let traces = ChatDiagTrace.snapshots
        if traces.isEmpty {
            sections.append(L10n.string("诊断留痕") + "\n" + L10n.string("暂无留痕"))
        } else {
            let scrubbed = traces
                .map { FeedbackDiagnosticSnapshot.scrub($0) }
                .joined(separator: "\n")
            sections.append(L10n.format("诊断留痕（全量 %lld 条）", Int64(traces.count)) + "\n" + scrubbed)
        }
        return sections.joined(separator: "\n\n")
    }

    private var labSection: some View {
        Section {
            Toggle(isOn: $crashCollectionEnabled) {
                labToggleLabel(
                    title: "崩溃报告收集",
                    subtitle: "脱敏保存在本机，关闭即停止收集。"
                )
            }
            .onChange(of: crashCollectionEnabled) { _, newValue in
                CrashDiagnosticsCollector.shared.setEnabled(newValue)
            }

            DisclosureGroup("实验开关", isExpanded: $showInternalSwitches) {
                labToggle(
                    isOn: $chatListIncrementalEnabled,
                    title: "增量更新",
                    subtitle: "只更新有变化的消息。"
                )
                labToggle(
                    isOn: $chatListSingleSectionEnabled,
                    title: "单段列表",
                    subtitle: "消息放在同一段里。"
                )
                labToggle(
                    isOn: $chatListDropCoalesceWindow,
                    title: "立刻排版",
                    subtitle: "内容落地后马上排版。"
                )
                labToggle(
                    isOn: $chatListSettleSingleBeat,
                    title: "停下即补齐",
                    subtitle: "停止滚动后补上漏掉的更新。"
                )
                labToggle(
                    isOn: $chatListDropDrawerFreeze,
                    title: "抽屉期间也更新",
                    subtitle: "侧栏动画时直接应用变更。"
                )
                labToggle(
                    isOn: $chatListScrollLedger,
                    title: "滚动时先记账",
                    subtitle: "滚动中先记下，停下再更新。"
                )
                labToggle(
                    isOn: $chatListSelectionKeyGuard,
                    title: "选字时不重排",
                    subtitle: "选中文字时先不动这一行。"
                )
            }
            .font(.rowTitleL)
            .foregroundStyle(DesignTokens.primaryText)
        } header: {
            SettingsSectionHeader(L10n.string("采集与排障"))
        }
        .listRowBackground(DesignTokens.rowBackground)
    }

    private func labToggle(
        isOn: Binding<Bool>, title: String, subtitle: String
    ) -> some View {
        Toggle(isOn: isOn) {
            labToggleLabel(title: title, subtitle: subtitle)
        }
    }

    private func labToggleLabel(
        title: String, subtitle: String
    ) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
            Text(L10n.string(title))
                .font(.rowTitleL)
                .foregroundStyle(DesignTokens.primaryText)
            Text(L10n.string(subtitle))
                .font(.rowSubtitle)
                .foregroundStyle(DesignTokens.secondaryText)
        }
    }

    private func bubbleLine() -> String {
        // 单套令牌（主题已退役）：AI 无泡、用户单泡、强调系统蓝。
        return [
            L10n.string("令牌 DesignTokens（单套）"),
            L10n.string("AI 气泡：无（.clear），字 label"),
            L10n.string("用户气泡：secondarySystemBackground，字 label"),
            L10n.string("强调：系统蓝"),
        ].joined(separator: "\n")
    }
}
