import Foundation
import OneDayCore

/// 本地审批示例和工作区记忆共用的错误类型。
enum WriteGateError: Error, Sendable {
    case noKey
    case bridgeMissing
    case unauthorized
    case recordGone
    case conflict
    case failed(String)
}

/// 只供演示和测试注入。实际工具审批由对话网关推送，配对走平台接口。
protocol WriteGateClientProtocol: Sendable {
    func gateStatus(config: ServerConfig) async throws -> WriteGateStatus
    func pendingList(config: ServerConfig) async throws -> WriteGatePendingList
    func detail(
        config: ServerConfig, subsystem: WriteGateSubsystem, id: String
    ) async throws -> WriteGateDetail
    func approve(
        config: ServerConfig, subsystem: WriteGateSubsystem, id: String
    ) async throws -> WriteGateDecisionResponse
    func reject(
        config: ServerConfig, subsystem: WriteGateSubsystem, id: String
    ) async throws -> WriteGateDecisionResponse
    func decisions(
        config: ServerConfig, limit: Int
    ) async throws -> [WriteGateDecisionRecord]
    func decisionsForAnchor(
        config: ServerConfig, limit: Int
    ) async throws -> [WriteGateDecisionRecord]
    func rules(config: ServerConfig) async throws -> [WriteGateRule]
    func createRule(
        config: ServerConfig, subsystem: WriteGateSubsystem,
        origin: String
    ) async throws -> WriteGateRule
    func deleteRule(config: ServerConfig, id: String) async throws
    func activity(config: ServerConfig, limit: Int) async throws -> WriteGateActivityResponse
}

/// 演示记录和规则只保存在内存中。
final class DemoWriteGateClient: WriteGateClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var demoRules: [WriteGateRule] = []
    private var records: [WriteGateRecord]
    private var decidedRecords: [WriteGateDecisionRecord]

    init() {
        // A first connection has no pre-existing approvals or decision history.
        if DemoMode.current == .connectPage {
            records = []
            decidedRecords = []
            return
        }
        decidedRecords = [
            WriteGateDecisionRecord(
                id: "demo-decided-1", subsystem: .memory, action: "append",
                summary: "把上周的服务器巡检结论写入长期记忆",
                origin: "background_review", decision: "approved",
                decidedAt: Date().addingTimeInterval(-2 * 3600)
            ),
        ]
        records = [
            WriteGateRecord(
                id: "demo-mem-1", subsystem: .memory, action: "append",
                summary: "把一条新的服务器巡检结论写入长期记忆",
                origin: "background_review",
                createdAt: Date().addingTimeInterval(-32 * 60)
            ),
            WriteGateRecord(
                id: "demo-skill-1", subsystem: .skills, action: "edit",
                summary: "修订技能《节点巡检》的异常判定口径",
                origin: "chat",
                createdAt: Date().addingTimeInterval(-5 * 60)
            ),
        ]
    }

    func gateStatus(config: ServerConfig) async throws -> WriteGateStatus {
        lock.withLock {
            WriteGateStatus(
                supported: true,
                memoryGateEnabled: true, skillsGateEnabled: true,
                memoryCount: records.filter { $0.subsystem == .memory }.count,
                skillsCount: records.filter { $0.subsystem == .skills }.count
            )
        }
    }

    func pendingList(config: ServerConfig) async throws -> WriteGatePendingList {
        lock.withLock {
            WriteGatePendingList(records: records, supported: true)
        }
    }

    func detail(
        config: ServerConfig, subsystem: WriteGateSubsystem, id: String
    ) async throws -> WriteGateDetail {
        let record = lock.withLock { records.first { $0.id == id } }
        guard let record else { throw WriteGateError.recordGone }
        let review = WriteGateReview(
            subsystem: record.subsystem,
            targetLabel: record.subsystem == .skills ? "SKILL.md" : "memory",
            language: record.subsystem == .skills ? "markdown" : "json",
            current: record.subsystem == .skills ? "# 节点巡检\n旧口径：延迟超过 2 秒即异常。" : "",
            proposed: record.subsystem == .skills
                ? "# 节点巡检\n新口径：延迟超过 2 秒先复测一次，两次都超时才记异常。"
                : "{\"target\": \"memory\", \"action\": \"append\"}",
            diff: record.subsystem == .skills
                ? "@@ 节点巡检 @@\n-旧口径：延迟超过 2 秒即异常。\n+新口径：延迟超过 2 秒先复测一次，两次都超时才记异常。"
                : "{\"target\": \"memory\", \"action\": \"append\"}",
            requestedOldString: nil,
            notes: []
        )
        return WriteGateDetail(record: record, review: review)
    }

    func approve(
        config: ServerConfig, subsystem: WriteGateSubsystem, id: String
    ) async throws -> WriteGateDecisionResponse {
        try decide(id: id, decision: "approved")
    }

    func reject(
        config: ServerConfig, subsystem: WriteGateSubsystem, id: String
    ) async throws -> WriteGateDecisionResponse {
        try decide(id: id, decision: "rejected")
    }

    func decisions(
        config: ServerConfig, limit: Int
    ) async throws -> [WriteGateDecisionRecord] {
        lock.withLock { Array(decidedRecords.prefix(limit)) }
    }

    func decisionsForAnchor(
        config: ServerConfig, limit: Int
    ) async throws -> [WriteGateDecisionRecord] {
        try await decisions(config: config, limit: limit)
    }

    func rules(config: ServerConfig) async throws -> [WriteGateRule] {
        lock.withLock { demoRules }
    }

    func createRule(
        config: ServerConfig, subsystem: WriteGateSubsystem,
        origin: String
    ) async throws -> WriteGateRule {
        lock.withLock {
            if let existing = demoRules.first(where: {
                $0.subsystem == subsystem && $0.origin == origin
            }) {
                return existing
            }
            let rule = WriteGateRule(
                id: "demo-rule-\(demoRules.count + 1)",
                subsystem: subsystem, origin: origin,
                createdAt: Date()
            )
            demoRules.append(rule)
            return rule
        }
    }

    func deleteRule(config: ServerConfig, id: String) async throws {
        try lock.withLock {
            guard demoRules.contains(where: { $0.id == id }) else {
                throw WriteGateError.failed("这条规则已不存在，可能已被撤销。")
            }
            demoRules.removeAll { $0.id == id }
        }
    }

    func activity(config: ServerConfig, limit: Int) async throws -> WriteGateActivityResponse {
        WriteGateActivityResponse(groups: [], grouped: false)
    }

    private func decide(
        id: String, decision: String
    ) throws -> WriteGateDecisionResponse {
        try lock.withLock {
            guard let record = records.first(where: { $0.id == id }) else {
                throw WriteGateError.recordGone
            }
            records.removeAll { $0.id == id }
            decidedRecords.insert(
                WriteGateDecisionRecord(
                    id: record.id, subsystem: record.subsystem,
                    action: record.action, summary: record.summary,
                    origin: record.origin, decision: decision,
                    decidedAt: Date()
                ),
                at: 0
            )
            return WriteGateDecisionResponse(
                success: true, output: "", decision: decision
            )
        }
    }
}
