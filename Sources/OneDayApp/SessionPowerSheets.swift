import OneDayCore
import OneDayDesign
import SwiftUI

// MARK: - #29 持久 Python 代码内核执行卡（execute_code / python RPC）

struct CodeExecutionCardData: Equatable {
    let id: String
    let language: String
    let code: String
    let stdout: String
    let stderr: String
    let artifacts: [String]
    let isRunning: Bool
    let isFailed: Bool
}

enum CodeExecutionParser {
    private static let codeToolNames: Set<String> = [
        "execute_code", "python", "run_python", "python_repl", "code_interpreter", "jupyter_exec"
    ]

    static func parse(from card: ToolCard) -> CodeExecutionCardData? {
        let lower = card.toolName.lowercased()
        let isCodeTool = codeToolNames.contains(lower)
            || lower.contains("execute_code")
            || lower.contains("python")
        guard isCodeTool else { return nil }

        let arguments = card.arguments ?? ""
        let code = extractField(["code", "script", "source", "command"], from: arguments)
            ?? arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawResult = card.result ?? ""
        let stdout = extractField(["stdout", "output", "result"], from: rawResult) ?? rawResult
        let stderr = extractField(["stderr", "error", "traceback"], from: rawResult) ?? ""
        let artifacts = extractArtifactPaths(from: rawResult)

        return CodeExecutionCardData(
            id: card.id,
            language: lower.contains("js") || lower.contains("node") ? "JavaScript" : "Python 3",
            code: code,
            stdout: stdout.trimmingCharacters(in: .whitespacesAndNewlines),
            stderr: stderr.trimmingCharacters(in: .whitespacesAndNewlines),
            artifacts: artifacts,
            isRunning: card.result == nil,
            isFailed: card.resultFailed || !stderr.isEmpty
        )
    }

    private static func extractField(_ keys: [String], from raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        for key in keys {
            if let value = obj[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    private static func extractArtifactPaths(from text: String) -> [String] {
        let pattern = #"(/[A-Za-z0-9._/\-]+\.(?:png|jpg|jpeg|svg|pdf|csv|xlsx|json|html|md|txt|zip))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        var seen = Set<String>()
        var results: [String] = []
        for match in regex.matches(in: text, range: range) {
            if let r = Range(match.range(at: 1), in: text) {
                let path = String(text[r])
                if seen.insert(path).inserted {
                    results.append(path)
                }
            }
        }
        return results
    }
}

struct CodeExecutionCardView: View {
    let card: CodeExecutionCardData
    var onOpenArtifact: (String) -> Void = { _ in }

    @State private var showCode = false
    @State private var showOutput = true
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(DesignTokens.meta.weight(.semibold))
                    .foregroundStyle(DesignTokens.systemPurple)
                    .frame(width: 26, height: 26)
                    .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text("\(card.language) 内核执行")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                        Text("持久 RPC")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(DesignTokens.systemPurple)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DesignTokens.cardSurface, in: Capsule())
                    }
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(card.isFailed ? DesignTokens.danger : DesignTokens.secondaryText)
                }

                Spacer(minLength: 4)

                if card.isRunning {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: card.isFailed ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .font(DesignTokens.listRowDetail)
                        .foregroundStyle(card.isFailed ? DesignTokens.danger : DesignTokens.success)
                }
            }

            if !card.code.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { showCode.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showCode ? "chevron.down" : "chevron.right")
                                .font(.caption2.weight(.semibold))
                            Text(showCode ? "收起代码" : "查看执行代码（\(card.code.components(separatedBy: .newlines).count) 行）")
                                .font(.caption.weight(.medium))
                            Spacer()
                            Button {
                                UIPasteboard.general.string = card.code
                                Haptics.selection()
                                copied = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    copied = false
                                }
                            } label: {
                                Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .font(.caption2.weight(.medium))
                            }
                            .buttonStyle(.plain)
                        }
                        .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .buttonStyle(.plain)

                    if showCode {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(card.code)
                                .font(DesignTokens.codeCaption)
                                .foregroundStyle(DesignTokens.primaryText)
                                .textSelection(.enabled)
                                .padding(10)
                        }
                        .background(DesignTokens.fieldFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            if !card.stdout.isEmpty || !card.stderr.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { showOutput.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showOutput ? "chevron.down" : "chevron.right")
                                .font(.caption2.weight(.semibold))
                            Text(card.stderr.isEmpty ? "标准输出 (stdout)" : "执行输出与错误")
                                .font(.caption.weight(.medium))
                            Spacer()
                        }
                        .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .buttonStyle(.plain)

                    if showOutput {
                        VStack(alignment: .leading, spacing: 4) {
                            if !card.stdout.isEmpty {
                                Text(String(card.stdout.prefix(1200)))
                                    .font(DesignTokens.codeCaption)
                                    .foregroundStyle(DesignTokens.primaryText)
                                    .textSelection(.enabled)
                            }
                            if !card.stderr.isEmpty {
                                Text(String(card.stderr.prefix(800)))
                                    .font(DesignTokens.codeCaption)
                                    .foregroundStyle(DesignTokens.danger)
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(DesignTokens.fieldFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            if !card.artifacts.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(card.artifacts, id: \.self) { path in
                            Button {
                                Haptics.selection()
                                onOpenArtifact(path)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "doc.richtext")
                                        .font(.caption)
                                    Text((path as NSString).lastPathComponent)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(DesignTokens.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(DesignTokens.cardSurface, in: Capsule())
                            }
                            .buttonStyle(.odPressable)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard, style: .continuous)
                .strokeBorder(DesignTokens.separator, lineWidth: 1)
        )
    }

    private var statusSubtitle: String {
        if card.isRunning { return "正在持久内核中运行代码…" }
        if card.isFailed { return "执行遇到异常，可展开查看 stderr" }
        if !card.artifacts.isEmpty { return "已完成 · 生成 \(card.artifacts.count) 个产物文件" }
        return "执行完成"
    }
}

// MARK: - #19 文件检查点与 /rollback 回滚工作表

struct FileCheckpointSnapshot: Identifiable {
    let id: String
    let toolName: String
    let filePath: String
    let timestamp: Date
    let diffLines: [String]
}

struct CheckpointHistorySheet: View {
    let entries: [ChatEntry]
    let onRollback: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var snapshots: [FileCheckpointSnapshot] {
        var result: [FileCheckpointSnapshot] = []
        let fileTools = ["write_file", "patch", "edit_file", "replace_file_content", "multi_replace_file_content", "delete_file"]
        for entry in entries.reversed() {
            guard let card = entry.toolCard else { continue }
            let lower = card.toolName.lowercased()
            guard fileTools.contains(where: { lower.contains($0) }) else { continue }
            let arguments = card.arguments ?? ""
            let path = extractPath(from: arguments) ?? card.toolName
            let diffLines = buildDiffLines(from: arguments, result: card.result ?? "")
            result.append(
                FileCheckpointSnapshot(
                    id: card.id,
                    toolName: card.toolName,
                    filePath: path,
                    timestamp: entry.createdAt,
                    diffLines: diffLines
                )
            )
        }
        return result
    }

    var body: some View {
        NavigationStack {
            List {
                SettingsHeroCard(
                    symbol: "clock.arrow.trianglehead.counterclockwise.rotate.90",
                    tint: DesignTokens.warning,
                    title: "文件检查点与回滚",
                    subtitle: "看改过的文件，可一键恢复。",
                    statusText: snapshots.isEmpty ? "随时可回滚" : "\(snapshots.count) 个检查点",
                    statusTone: snapshots.isEmpty ? .neutral : .healthy
                )

                Section {
                    Button {
                        Haptics.selection()
                        dismiss()
                        onRollback("/rollback")
                    } label: {
                        HStack(spacing: OneDayMetrics.spacingSM) {
                            SettingsRowIcon(symbol: "arrow.uturn.backward.circle.fill", color: DesignTokens.warning)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("回滚至最近一次文件检查点")
                                    .font(.rowTitleL)
                                    .foregroundStyle(DesignTokens.primaryText)
                                Text("发送 /rollback 指令撤销最近一轮文件改动")
                                    .font(.footnote)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                            Spacer()
                        }
                        .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    }
                    .buttonStyle(.odPressable)
                } header: {
                    SettingsSectionHeader("快捷回滚")
                }
                .listRowBackground(DesignTokens.rowBackground)
                .listRowInsets(OneDayMetrics.settingsRowInsets)

                if !snapshots.isEmpty {
                    Section {
                        ForEach(snapshots) { snap in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Image(systemName: "doc.badge.gearshape")
                                        .foregroundStyle(DesignTokens.warning)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text((snap.filePath as NSString).lastPathComponent)
                                            .font(.rowTitleL)
                                            .foregroundStyle(DesignTokens.primaryText)
                                        Text("\(snap.toolName) · \(snap.timestamp.formatted(date: .omitted, time: .shortened))")
                                            .font(.caption)
                                            .foregroundStyle(DesignTokens.secondaryText)
                                    }
                                    Spacer()
                                    Button("回滚") {
                                        Haptics.selection()
                                        dismiss()
                                        onRollback("/rollback \(snap.id)")
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DesignTokens.warning)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(DesignTokens.cardSurface, in: Capsule())
                                    .buttonStyle(.odPressable)
                                }

                                if !snap.diffLines.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        ForEach(Array(snap.diffLines.prefix(12).enumerated()), id: \.offset) { _, line in
                                            Text(line)
                                                .font(DesignTokens.codeCaption2)
                                                .foregroundStyle(diffColor(for: line))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(diffBackground(for: line))
                                        }
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    } header: {
                        SettingsSectionHeader("本会话文件变更时间轴")
                    }
                    .listRowBackground(DesignTokens.rowBackground)
                    .listRowInsets(OneDayMetrics.settingsRowInsets)
                } else {
                    Section {
                        ContentUnavailableView(
                            "暂无本地变更记录",
                            systemImage: "doc.text.magnifyingglass",
                            description: Text("你仍可通过上方快捷按钮向服务端发送 /rollback 查看并回滚云端文件检查点。")
                        )
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DesignTokens.pageBackground)
            .navigationTitle("检查点历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func diffColor(for line: String) -> Color {
        if line.hasPrefix("+") { return DesignTokens.successText }
        if line.hasPrefix("-") { return DesignTokens.danger }
        return DesignTokens.secondaryText
    }

    private func diffBackground(for line: String) -> Color {
        if line.hasPrefix("+") { return DesignTokens.success.opacity(0.10) }
        if line.hasPrefix("-") { return DesignTokens.danger.opacity(0.10) }
        return Color.clear
    }

    private func extractPath(from rawArgs: String) -> String? {
        guard let data = rawArgs.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        for key in ["path", "file_path", "TargetFile", "filename"] {
            if let v = obj[key] as? String, !v.isEmpty { return v }
        }
        return nil
    }

    private func buildDiffLines(from rawArgs: String, result: String) -> [String] {
        var lines: [String] = []
        if let data = rawArgs.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let oldText = obj["old_string"] as? String ?? obj["TargetContent"] as? String {
                for l in oldText.components(separatedBy: .newlines).prefix(5) {
                    lines.append("- \(l)")
                }
            }
            if let newText = obj["new_string"] as? String ?? obj["ReplacementContent"] as? String ?? obj["content"] as? String {
                for l in newText.components(separatedBy: .newlines).prefix(5) {
                    lines.append("+ \(l)")
                }
            }
        }
        if lines.isEmpty, !result.isEmpty {
            lines = result.components(separatedBy: .newlines).prefix(6).map { "  \($0)" }
        }
        return lines
    }
}

// MARK: - #20 多格式脱敏导出与跨端 /handoff 工作表

enum SessionExportFormat: String, CaseIterable, Identifiable {
    case markdown = "Markdown"
    case html = "HTML"
    case json = "JSON"
    var id: String { rawValue }
}

enum SessionRedactor {
    static func redact(_ text: String) -> (output: String, count: Int) {
        let patterns: [(String, String)] = [
            (#"sk-[A-Za-z0-9_\-]{16,}"#, "[REDACTED_API_KEY]"),
            (#"gh[pousr]_[A-Za-z0-9]{20,}"#, "[REDACTED_GITHUB_TOKEN]"),
            (#"xox[baprs]-[A-Za-z0-9\-]{16,}"#, "[REDACTED_SLACK_TOKEN]"),
            (#"Bearer\s+[A-Za-z0-9\-._~+/]+=*"#, "Bearer [REDACTED_TOKEN]"),
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, "[REDACTED_EMAIL]"),
        ]
        var result = text
        var totalHits = 0
        for (pattern, replacement) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            let matches = regex.numberOfMatches(in: result, range: range)
            if matches > 0 {
                totalHits += matches
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: replacement)
            }
        }
        return (result, totalHits)
    }
}

struct SessionExportHandoffSheet: View {
    let threadTitle: String
    let entries: [ChatEntry]
    let onHandoff: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    enum Tab: String, CaseIterable, Identifiable {
        case export = "脱敏导出"
        case handoff = "跨端转交"
        var id: String { rawValue }
    }

    @State private var activeTab: Tab = .export
    @State private var format: SessionExportFormat = .markdown
    @State private var redactSecrets = true
    @State private var copiedFeedback = false
    @State private var handoffChannel = "telegram"
    @State private var handoffNote = ""

    private let handoffChannels: [(id: String, name: String, symbol: String)] = [
        ("telegram", "Telegram 机器人", "paperplane.fill"),
        ("slack", "Slack 频道", "number.square.fill"),
        ("discord", "Discord 频道", "bubble.left.and.bubble.right.fill"),
        ("web", "Web 控制台", "globe"),
        ("cli", "本地 CLI 终端", "terminal.fill"),
    ]

    private var exportResult: (payload: String, redactedCount: Int) {
        let conversational = entries.filter { $0.toolCard == nil && !$0.content.isEmpty }
        var raw = ""
        switch format {
        case .markdown:
            raw = "# \(threadTitle)\n\n" + conversational.map { entry in
                let speaker = entry.role == "user" ? "用户" : "Hermes"
                return "### \(speaker)（\(entry.createdAt.formatted(date: .abbreviated, time: .shortened))）\n\n\(entry.content)"
            }.joined(separator: "\n\n")
        case .html:
            let rows = conversational.map { entry in
                let speaker = entry.role == "user" ? "用户" : "Hermes"
                let escaped = entry.content
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                    .replacingOccurrences(of: "\n", with: "<br/>")
                return "<article><h3>\(speaker)</h3><p>\(escaped)</p></article>"
            }.joined(separator: "\n")
            raw = "<!doctype html><html><head><meta charset=\"utf-8\"><title>\(threadTitle)</title></head><body><h1>\(threadTitle)</h1>\n\(rows)\n</body></html>"
        case .json:
            let items: [[String: String]] = conversational.map { entry in
                [
                    "role": entry.role,
                    "created_at": SharedFormatterPool.shared.formatISO8601(entry.createdAt),
                    "content": entry.content,
                ]
            }
            if let data = try? JSONSerialization.data(withJSONObject: ["title": threadTitle, "messages": items], options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: data, encoding: .utf8) {
                raw = str
            }
        }
        if redactSecrets {
            let res = SessionRedactor.redact(raw)
            return (res.output, res.count)
        }
        return (raw, 0)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("功能", selection: $activeTab) {
                        ForEach(Tab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

                if activeTab == .export {
                    exportSections
                } else {
                    handoffSections
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DesignTokens.pageBackground)
            .pageSelectionMotion(activeTab)
            .navigationTitle("导出与跨端转交")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var exportSections: some View {
        let res = exportResult
        Section {
            Picker("导出格式", selection: $format) {
                ForEach(SessionExportFormat.allCases) { fmt in
                    Text(fmt.rawValue).tag(fmt)
                }
            }
            Toggle(isOn: $redactSecrets) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动脱敏密钥与邮箱")
                        .font(.rowTitleL)
                    Text(res.redactedCount > 0 ? "已拦截并替换 \(res.redactedCount) 处敏感凭据" : "自动识别 API Key、Bearer Token 与邮箱")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
        } header: {
            SettingsSectionHeader("导出设置")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)

        Section {
            Text(String(res.payload.prefix(600)))
                .font(DesignTokens.codeCaption)
                .foregroundStyle(DesignTokens.secondaryText)
                .lineLimit(10)
                .padding(.vertical, 4)
        } header: {
            SettingsSectionHeader("预览（共 \(res.payload.count) 字符）")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)

        Section {
            ShareLink(item: res.payload, subject: Text(threadTitle)) {
                HStack {
                    Spacer()
                    Label("系统分享 / 存储文件", systemImage: "square.and.arrow.up")
                        .font(.rowTitleL.weight(.semibold))
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            Button {
                UIPasteboard.general.string = res.payload
                Haptics.success()
                copiedFeedback = true
            } label: {
                HStack {
                    Spacer()
                    Label(copiedFeedback ? "已复制到剪贴板" : "复制完整内容", systemImage: copiedFeedback ? "checkmark.circle.fill" : "doc.on.doc")
                        .font(.rowTitleL)
                        .foregroundStyle(copiedFeedback ? DesignTokens.successText : DesignTokens.accent)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }

    @ViewBuilder
    private var handoffSections: some View {
        Section {
            ForEach(handoffChannels, id: \.id) { ch in
                Button {
                    Haptics.selection()
                    handoffChannel = ch.id
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        SettingsRowIcon(symbol: ch.symbol, color: handoffChannel == ch.id ? DesignTokens.accent : nil)
                        Text(ch.name)
                            .font(.rowTitleL)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                        if handoffChannel == ch.id {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(DesignTokens.accent)
                        }
                    }
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            SettingsSectionHeader("选择目标渠道（/handoff）")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)

        Section {
            TextField("可选：附带交接重点（如：继续排查测试失败）", text: $handoffNote, axis: .vertical)
                .lineLimit(2...4)
            Button {
                let trimmed = handoffNote.trimmingCharacters(in: .whitespacesAndNewlines)
                let cmd = trimmed.isEmpty ? "/handoff \(handoffChannel)" : "/handoff \(handoffChannel) \(trimmed)"
                Haptics.success()
                dismiss()
                onHandoff(cmd)
            } label: {
                HStack {
                    Spacer()
                    Text("立即转交到目标渠道")
                        .font(.rowTitleL.weight(.semibold))
                        .foregroundStyle(DesignTokens.onAccent)
                    Spacer()
                }
                .frame(minHeight: OneDayMetrics.settingsRowHeight)
            }
            .listRowBackground(DesignTokens.cardSurface)
        } header: {
            SettingsSectionHeader("交接说明")
        }
        .listRowBackground(DesignTokens.rowBackground)
        .listRowInsets(OneDayMetrics.settingsRowInsets)
    }
}
