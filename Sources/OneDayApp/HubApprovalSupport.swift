import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

// MARK: - 锚点点达（§165，自原审核段抽出共用）

/// 审批记录点达原对话的本机解析支持：一次扫线程表
/// 得映射（锚定键→线程/条目、服务端会话→线程），
/// 解析走 Core ApprovalAnchorNavigation——与原审
/// 核段逐字同一套判据（记录量级小、点按时现扫即
/// 可，不另立缓存状态）。调用方负责在解析非 .none
/// 时才出钮、点按后把 approvalAnchorRequest 落
/// AppState 并关枢纽（ChatView 消费切线程定位）
enum ApprovalAnchorSupport {
    struct Index {
        let materialized: ApprovalAnchorNavigation.MaterializedIndex
        let threadIDBySession: [String: UUID]
    }

    static func index(threads: [ChatThread]) -> Index {
        var threadIDByKey: [String: UUID] = [:]
        var entryIDByKey: [String: UUID] = [:]
        var bySession: [String: UUID] = [:]
        for thread in threads {
            if let sessionID = thread.serverSessionID,
               !sessionID.isEmpty {
                bySession[sessionID] = thread.id
            }
            for entry in thread.entries {
                if let key = entry.approvalKey {
                    threadIDByKey[key] = thread.id
                    entryIDByKey[key] = entry.id
                }
            }
        }
        return Index(
            materialized: ApprovalAnchorNavigation.MaterializedIndex(
                threadIDByKey: threadIDByKey,
                entryIDByKey: entryIDByKey
            ),
            threadIDBySession: bySession
        )
    }

    static func target(
        index: Index, subsystem: WriteGateSubsystem,
        recordID: String, anchorSessionID: String?
    ) -> ApprovalAnchorNavigation.Target {
        ApprovalAnchorNavigation.target(
            subsystem: subsystem, recordID: recordID,
            anchorSessionID: anchorSessionID,
            threadIDByServerSessionID: index.threadIDBySession,
            materialized: index.materialized
        )
    }

    /// 点达落点：解析出线程（带锚定键时连条目）→
    /// 返回要落 AppState.router.approvalAnchorRequest 的值；
    /// .none 返回 nil（调用方不出手）
    static func anchorRequest(
        index: Index, subsystem: WriteGateSubsystem,
        recordID: String, anchorSessionID: String?
    ) -> (threadID: UUID, approvalKey: String?)? {
        switch target(
            index: index, subsystem: subsystem,
            recordID: recordID, anchorSessionID: anchorSessionID
        ) {
        case .entry(let threadID, let key):
            return (threadID, key)
        case .threadOnly(let threadID):
            return (threadID, nil)
        case .none:
            return nil
        }
    }
}

/// diff 详情（规格 #20）：点开按需拉 detail——桥的
/// review.diff（skills 看 unified diff；memory 的 diff
/// 即 payload JSON 文本）。notes 与 patch 定位失败提示
/// 必须显性呈现，不许静默按成功处理（桥方案 §5 风险 2）
struct HubDiffView: View {
    let store: AgentHubStore
    let record: WriteGateRecord

    @Environment(\.dismiss) private var dismiss
    @State private var detail: WriteGateDetail?
    @State private var errorText: String?

    var body: some View {
        Group {
            if let detail {
                ScrollView {
                    ApprovalReviewContent(detail: detail, record: record)
                }
            } else if let errorText {
                ContentUnavailableView {
                    Label("改动没读出来，可能是网络或服务暂时没响应", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(DesignTokens.pageText)
                } description: {
                    Text(errorText).foregroundStyle(DesignTokens.pageHint)
                }
            } else {
                ProgressView()
            }
        }
        // 0.36.0（§5／审计 C9 同族）：撤手写关闭
        // （走系统下拉手势）；标题是审批对象名＝内
        // 容身份本身，保留（台账 E2 豁免候选）
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DesignTokens.pageBackground)
        .tint(DesignTokens.accent)
        .navigationTitle(detail?.review.targetLabel ?? "查看改动")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            switch await store.loadDetail(record) {
            case .success(let loaded):
                detail = loaded
            case .failure(.recordGone):
                errorText = "这条待批已被处理或已失效。"
            case .failure:
                errorText = "改动没读出来，可能是网络或服务暂时没响应"
            }
        }
    }
}

/// 差异内容体（0.36.21 从 HubDiffView 抽出）：枢纽
/// sheet 与聊天就地卡的 inline 展开共用同一份内容与
/// 口径（规格 §2）——notes 警示、patch 原文失效提示、
/// diff 正文，再加「原始信息」折叠区：服务端原始摘
/// 要与来源原值只许在这里出现（默认折叠、供排障，
/// P-16），卡面与列表一律走人话模板
struct ApprovalReviewContent: View {
    let detail: WriteGateDetail
    let record: WriteGateRecord
    /// 内嵌进卡片时为 true：卡面已有内边距，内容体不
    /// 再叠页面级边距（默认 false＝sheet 独立呈现）
    var embedded: Bool = false

    private struct KeyValueRow: Identifiable {
        let id: String
        let label: String
        let value: String
    }

    private var structuredRows: [KeyValueRow] {
        var rows: [KeyValueRow] = []
        let verb = WriteGateLabels.actionVerb(record.effectiveOp)
        rows.append(KeyValueRow(
            id: "action",
            label: "操作",
            value: "\(verb)\(record.subsystem.badgeLabel)"
        ))
        let target = readableTargetLabel
        if !target.isEmpty {
            rows.append(KeyValueRow(
                id: "target",
                label: "对象",
                value: target
            ))
        }
        rows.append(KeyValueRow(
            id: "origin",
            label: "来源",
            value: record.originLabel
        ))
        if let parsed = parsedPayloadRows, !parsed.isEmpty {
            rows.append(contentsOf: parsed)
        } else {
            let preview = readableContentSummary
            if !preview.isEmpty {
                rows.append(KeyValueRow(
                    id: "content",
                    label: "内容",
                    value: preview
                ))
            }
        }
        return rows
    }

    private var readableTargetLabel: String {
        if let name = record.targetName, !name.isEmpty {
            return name
        }
        if let memTarget = record.memTarget, !memTarget.isEmpty {
            return memTarget == "user" ? "个人资料" : "长期记忆"
        }
        let label = detail.review.targetLabel
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if label.lowercased() == "memory" { return "长期记忆" }
        return label
    }

    private var readableContentSummary: String {
        if let preview = record.contentPreview, !preview.isEmpty {
            return preview
        }
        let raw = detail.review.displayDiff
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { line in
                !line.hasPrefix("@@")
                    && !line.hasPrefix("---")
                    && !line.hasPrefix("+++")
            }
        return lines.prefix(12).joined(separator: "\n")
    }

    /// 若 proposed/diff 是 JSON 对象，将其转为可读中文键值对，
    /// 避免在详情主区直接裸露原始 JSON 或英文 key
    private var parsedPayloadRows: [KeyValueRow]? {
        let candidate = detail.review.proposed.isEmpty
            ? detail.review.displayDiff
            : detail.review.proposed
        guard let data = candidate.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              !dict.isEmpty
        else { return nil }

        let keyMap: [String: String] = [
            "target": "写入位置",
            "mem_target": "写入位置",
            "action": "动作",
            "op": "动作",
            "name": "名称",
            "skill_name": "技能名",
            "path": "路径",
            "file_path": "文件路径",
            "content": "写入内容",
            "new_string": "改为",
            "old_string": "原内容",
            "description": "说明",
            "entry": "记忆内容",
        ]
        let preferredOrder = [
            "target", "mem_target", "name", "skill_name",
            "path", "file_path", "old_string", "new_string",
            "content", "entry", "description",
        ]
        var orderedKeys: [String] = []
        for key in preferredOrder where dict[key] != nil {
            orderedKeys.append(key)
        }
        for key in dict.keys.sorted()
        where !orderedKeys.contains(key) && keyMap[key] != nil {
            orderedKeys.append(key)
        }
        var rows: [KeyValueRow] = []
        for key in orderedKeys {
            guard let label = keyMap[key],
                  let rawValue = dict[key]
            else { continue }
            let valueText = formatJSONScalar(rawValue)
            guard !valueText.isEmpty else { continue }
            rows.append(KeyValueRow(
                id: "kv_\(key)",
                label: label,
                value: valueText
            ))
        }
        return rows.isEmpty ? nil : rows
    }

    private func formatJSONScalar(_ value: Any) -> String {
        if let str = value as? String {
            if str == "user" { return "个人资料" }
            if str == "memory" { return "长期记忆" }
            return str.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let num = value as? NSNumber {
            return num.stringValue
        }
        if let arr = value as? [String] {
            return arr.joined(separator: "、")
        }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            ForEach(detail.review.noteLabels, id: \.self) { label in
                Label(label, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.warningText)
            }
            if detail.review.requestedOldString != nil {
                Label(
                    "这条修订要改的原文已经不存在，可能基于旧内容，批准前请仔细核对。",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.footnote)
                .foregroundStyle(DesignTokens.warningText)
            }
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                ForEach(structuredRows) { row in
                    HStack(
                        alignment: .top,
                        spacing: OneDayMetrics.spacingS
                    ) {
                        Text(row.label)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.settingsHint)
                            .frame(width: 64, alignment: .leading)
                        Text(row.value)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.settingsText)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(OneDayMetrics.spacingSM)
            .background(
                DesignTokens.settingsSurface,
                in: RoundedRectangle(
                    cornerRadius: OneDayMetrics.fieldCorner,
                    style: .continuous
                )
            )
            DisclosureGroup("原始信息（排障用）") {
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                    Text("服务端摘要：\(record.summary)")
                    Text("来源原值：\(record.origin)")
                    Text("记录编号：\(record.id)")
                    if !detail.review.displayDiff.isEmpty {
                        Text(detail.review.displayDiff)
                            .font(DesignTokens.codeCaption)
                            .padding(.top, OneDayMetrics.spacingXS)
                    }
                }
                .font(.caption)
                .foregroundStyle(DesignTokens.pageHint)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, OneDayMetrics.spacingXS)
            }
            .font(.footnote)
            .foregroundStyle(DesignTokens.pageHint)
        }
        .padding(embedded ? 0 : OneDayMetrics.pageGutter)
    }
}
