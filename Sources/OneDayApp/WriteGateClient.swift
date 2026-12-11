import Foundation
import OneDayCore

/// write-gate 桥错误口径（桥方案 §3 错误契约）：段状态
/// 映射靠这组区分——404/501 在 /status、/pending 上是
/// 「桥不存在」信号（bridgeUnavailable），在 detail/
/// decision 上是「记录已被处理」（notFound）；409 是闸门
/// 模块不受支持或内容/状态已变化；401 不区分原因。
enum WriteGateError: Error, Sendable {
    /// 无桥钥匙（凭据通道未发放）：等同通道未接通
    case noKey
    /// 桥端点不存在（404/501 出现在 status/pending 上）
    case bridgeMissing
    /// 401：钥匙无效（桥不区分原因，客户端也不猜）
    case unauthorized
    /// detail/decision 的 404：记录已被别处处理或已失效
    case recordGone
    /// 409：自检失败或内容已变化，旧裁决不许硬打
    case conflict
    /// 其余网络/状态错误（人话简述，供行内提示）
    case failed(String)
}

/// write-gate 桥客户端协议：与 HermesClientProtocol 分开
/// ——桥是同机 sidecar、单独 Bearer 钥匙（WRITE_GATE_KEY，
/// 不复用聊天 API 钥匙、不走 Dashboard cookie 通道），
/// 接口形态见 OneDayCore/WriteApprovalModels.swift 文件头。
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
    /// GET /decisions?limit=（P10 已决历史；桥自上线起
    /// 就在的现成面，P7 已用它做落定判定）
    func decisions(
        config: ServerConfig, limit: Int
    ) async throws -> [WriteGateDecisionRecord]
    /// 锚点回溯专用（§165）：与 decisions 同端点、大
    /// limit 拉取——回溯窗 30 天的带锚记录可能在日常
    /// 50 条窗口之外，口径分开声明在协议层
    func decisionsForAnchor(
        config: ServerConfig, limit: Int
    ) async throws -> [WriteGateDecisionRecord]
    /// GET /rules（0.36.21「总是允许」规则面；规则只
    /// 存桥侧，App 不落本地）
    func rules(config: ServerConfig) async throws -> [WriteGateRule]
    /// POST /rules：按（子系统，来源原值）建规则，桥
    /// 侧幂等——同键已有规则时回既有规则
    func createRule(
        config: ServerConfig, subsystem: WriteGateSubsystem,
        origin: String
    ) async throws -> WriteGateRule
    /// DELETE /rules/{id}：撤销一条规则
    func deleteRule(config: ServerConfig, id: String) async throws
    /// GET /activity?limit=：分组动态面；旧桥无此面时 404
    /// 走桥缺失口径、消费方回落平铺
    func activity(config: ServerConfig, limit: Int) async throws -> WriteGateActivityResponse
}

/// URLSession 实现：Base＝<服务器>/api/write-gate（nginx
/// 单前缀转发到桥的 127.0.0.1:8643）。钥匙从 Keychain
/// 读（BridgeCredential 统一读，0.33.1：聊天同一份
/// Hermes 登录令牌，桥面直接验令牌）——
/// 读不到钥匙一律以 noKey 落「通道未接通」诚实态，
/// 不发任何请求、不冒充已接通。
/// 纯原生 Hermes 模式占位实现：旧私有伴生写闸桥 `/api/write-gate` 已废除，
/// 不再发起任何网络请求；实时工具审批走 canonical `approval.respond`，
/// 平台配对审批走官方 `/api/pairing`。
final class WriteGateClient: WriteGateClientProtocol, @unchecked Sendable {
    func gateStatus(config: ServerConfig) async throws -> WriteGateStatus {
        throw WriteGateError.bridgeMissing
    }

    func pendingList(config: ServerConfig) async throws -> WriteGatePendingList {
        WriteGatePendingList(records: [], supported: false)
    }

    func detail(
        config: ServerConfig, subsystem: WriteGateSubsystem, id: String
    ) async throws -> WriteGateDetail {
        throw WriteGateError.bridgeMissing
    }

    func approve(
        config: ServerConfig, subsystem: WriteGateSubsystem, id: String
    ) async throws -> WriteGateDecisionResponse {
        throw WriteGateError.bridgeMissing
    }

    func reject(
        config: ServerConfig, subsystem: WriteGateSubsystem, id: String
    ) async throws -> WriteGateDecisionResponse {
        throw WriteGateError.bridgeMissing
    }

    func decisions(
        config: ServerConfig, limit: Int
    ) async throws -> [WriteGateDecisionRecord] {
        []
    }

    func decisionsForAnchor(
        config: ServerConfig, limit: Int
    ) async throws -> [WriteGateDecisionRecord] {
        []
    }

    func rules(config: ServerConfig) async throws -> [WriteGateRule] {
        []
    }

    func createRule(
        config: ServerConfig, subsystem: WriteGateSubsystem,
        origin: String
    ) async throws -> WriteGateRule {
        throw WriteGateError.bridgeMissing
    }

    func deleteRule(config: ServerConfig, id: String) async throws {
        throw WriteGateError.bridgeMissing
    }

    func activity(config: ServerConfig, limit: Int) async throws -> WriteGateActivityResponse {
        WriteGateActivityResponse(groups: [], grouped: false)
    }
}

/// 演示模式的桥桩：闸门开启＋两条合成待批（内存里可批
/// 可驳，批完即消失）。只用合成文案，不放真实记忆/技能
/// 内容（数据设计 §5.7：pending 正文不进 Demo 真数据）。
/// 【C-13 存量冻结（2026-11-14）】本类是 C-13 冻结前已
/// 存在的桥 Demo 待遇，到此为止：WriteGateClientProtocol
/// 新增方法在本类只许抛 WriteGateError.failed 空态，不许
/// 扩合成种子；此后新增的桥 Client 一律不建 Demo 对应物
/// （overcomplexity-audit-20261114 C-13）。
final class DemoWriteGateClient: WriteGateClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var demoRules: [WriteGateRule] = []
    private var records: [WriteGateRecord]
    /// 演示已决历史（P10）：一条合成旧记录打底，演示中
    /// 的裁决实时追加到最前——与真实桥「裁决即落账」
    /// 同语义；内容全合成、不放真实记录
    private var decidedRecords: [WriteGateDecisionRecord]

    init() {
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

    /// 演示锚点回溯（§165）：与演示 decisions 同源同
    /// 语义，演示数据无 anchor 字段——回溯恒空锚，行
    /// 为与未升级桥一致
    func decisionsForAnchor(
        config: ServerConfig, limit: Int
    ) async throws -> [WriteGateDecisionRecord] {
        try await decisions(config: config, limit: limit)
    }

    // 演示规则面（0.36.21）：内存规则表，与真实桥同
    // 语义（同键幂等、撤销即消失）；内容全合成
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
