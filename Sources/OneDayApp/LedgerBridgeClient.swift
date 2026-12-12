import Foundation
import OneDayCore

struct ActivityRunRecord: Codable, Equatable, Sendable {
    let runID: String
    let sessionID: String?
    let status: String
    let createdAt: Double
    let updatedAt: Double
    let category: String
    let toolName: String?
    let toolNames: [String]?
    let toolCount: Int
    let fileCount: Int
    let approvalCount: Int

    enum CodingKeys: String, CodingKey {
        case runID = "run_id", sessionID = "session_id", createdAt = "created_at", updatedAt = "updated_at"
        case status, category, toolName = "tool_name", toolNames = "tool_names", toolCount = "tool_count", fileCount = "file_count", approvalCount = "approval_count"
    }

    var item: LedgerItem {
        // The plugin groups whole sessions under plugin:<session>. Its
        // running/completed value comes from sessions.ended_at, not tool state.
        let isSessionSummary = sessionID.map { runID == "plugin:" + $0 } == true
        let state: LedgerStatus
        if isSessionSummary, status == "running" || status == "completed" {
            state = .other("已记录")
        } else {
            state = LedgerStatus(rawValue: status == "waiting_for_approval" ? "blocked_approval" : status)
        }
        let title: String
        switch category {
        case "file": title = L10n.string("文件交付")
        case "approval": title = L10n.string("工具审批")
        default:
            let names = toolNames ?? toolName.map { [$0] } ?? []
            var seen = Set<String>()
            let labels = names.map { ToolCardClassifier.capsuleStatusPhrase(forToolName: $0, preview: "") }
                .filter { seen.insert($0).inserted }
            title = labels.isEmpty ? L10n.string("工具调用") : labels.prefix(2).joined(separator: "、")
        }
        return LedgerItem(id: "gateway-run:" + runID, kind: .run, source: .api, title: title,
            titleSource: "activity", titleHuman: title, summary: LedgerText.statusWord(state),
            status: state, startedAt: createdAt, endedAt: state.isTerminal ? updatedAt : nil,
            lastEvidenceAt: updatedAt, origin: "gateway_run", link: sessionID.map { LedgerLink(kind: "session", targetId: $0) },
            counts: ["toolCalls": toolCount, "files": fileCount, "approvals": approvalCount],
            failReason: nil, evidenceLagging: false, lastSeq: 0, sessionId: sessionID, runId: runID, correctedBy: nil, history: [])
    }
}

struct ActivityRunPage: Codable, Sendable {
    let items: [ActivityRunRecord]
    let nextCursor: String?
    enum CodingKeys: String, CodingKey {
        case items, nextCursor = "next_cursor"
    }
}

struct ActivityRunEvent: Codable, Equatable, Sendable {
    let kind: String
    let at: Double
    let toolName: String?
    let count: Int?
    enum CodingKeys: String, CodingKey {
        case kind, at, count, toolName = "tool_name"
    }

    var title: String {
        switch kind {
        case "tool.started": return L10n.string("开始调用工具")
        case "tool.completed": return L10n.string("工具执行完成")
        case "tool.failed": return L10n.string("工具执行失败")
        case "file.delivered": return L10n.string("文件交付")
        case "approval.request": return L10n.string("请求审批")
        case "run.waiting_for_approval": return LedgerText.statusWord(.blockedApproval)
        case "run.stopping": return L10n.string("正在停止")
        default:
            let status = kind.hasPrefix("run.") ? String(kind.dropFirst(4)) : kind
            return LedgerText.statusWord(LedgerStatus(rawValue: status))
        }
    }
}

struct ActivityRunDetail: Codable, Sendable {
    let run: ActivityRunRecord
    let events: [ActivityRunEvent]
}

extension HermesClient {
    // The optional Dashboard plugin reports activity, not chat delivery receipts.
    func activityRuns(config: ServerConfig, cursor: String?) async throws -> ActivityRunPage {
        var query = [URLQueryItem(name: "limit", value: "100")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        return try await getJSON(config: config, path: "/api/plugins/oneday/activity/runs", endpoint: L10n.string("活动记录"), query: query)
    }

    func activityRunDetail(config: ServerConfig, runID: String) async throws -> ActivityRunDetail {
        guard !runID.isEmpty, runID != ".", runID != "..", !runID.contains("/") else {
            throw HermesError.decodingFailed(endpoint: L10n.string("活动记录"))
        }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        let encoded = runID.addingPercentEncoding(withAllowedCharacters: allowed) ?? runID
        return try await getJSON(
            config: config, path: "/api/plugins/oneday/activity/runs/\(encoded)",
            endpoint: L10n.string("活动记录"))
    }
}

extension HermesClientProtocol {
    func activityRuns(config: ServerConfig, cursor: String?) async throws -> ActivityRunPage {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("活动记录"), status: 501)
    }
    func activityRunDetail(config: ServerConfig, runID: String) async throws -> ActivityRunDetail {
        throw HermesError.unexpectedStatus(endpoint: L10n.string("活动记录"), status: 501)
    }
}

struct AgentStatusResponse: Decodable {
    let state: String
    let label: String
    let since: Double?
    let active: Int
    let taskTitle: String?
}
