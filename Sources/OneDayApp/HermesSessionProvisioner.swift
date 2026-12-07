import Foundation
import OneDayCore

/// 会话供给单门面（大厂口径）：业务只问「会话行在不在 / 如何分支」，
/// 不许再自己挑 performAdmin / performGateway / Bearer / cookie。
///
/// ## 双面事实（Hermes 源码＋公网 nginx 实测）
/// - **Gateway Bearer（:8642）**：`/v1/*`；源码里还有
///   `POST /api/sessions`、`…/fork`、`…/model`、`…/chat`——
///   公网若 nginx 只把 `/api/*` 打到 Dashboard，这些会是 401/404/405。
/// - **Dashboard cookie（:9119）**：`GET/PATCH/DELETE /api/sessions*`、
///   `POST /api/sessions/import`（唯一可靠的「落会话行」写口，空 messages 亦可）。
///
/// ## 统一策略
/// - 确保会话存在 → import 优先；import 被独占维护门拒绝
///   （503）且空种子时，回退网关直建（Bearer POST
///   /api/sessions，属主自家写口）
/// - 分支克隆（带种子）→ import（不能丢种子，无回退）
/// - 模型重锁 → 尽力 Bearer，失败不挡发送（逐请求 model 仍有效）
enum HermesSessionProvisioner {
    /// 确保服务端存在 `id` 会话行；`seed` 空则只落行（可带 model 锁）。
    static func ensureSessionRow(
        appState: AppState,
        id: String,
        title: String?,
        model: String?,
        seed: [SeedEntry],
        expectedRevision: Int
    ) async throws {
        let body = SideChatLink.importSessionBody(
            id: id,
            title: title,
            model: model,
            messages: seed,
            lockUpdatedAt: Date().timeIntervalSince1970
        )
        do {
            try await appState.performAdmin { client, config in
                try await client.importServerSession(
                    config: config,
                    requestID: SideChatLink.seedRequestID(
                        sessionID: id, messages: seed
                    ),
                    expectedRevision: expectedRevision,
                    sessionBody: body
                )
            }
            ChatDiagTrace.record(
                "会话供给 import 落行 id=\(id) seed=\(seed.count) model=\(model ?? "nil")"
            )
        } catch {
            // import 是 Dashboard 的独占维护操作：原装 Hermes 在
            // 网关运行中会回 503 owner_unavailable（源码
            // gateway/runtime_ownership.py，2026-12-02 实测确诊，
            // 且该门随网关状态时开时闭、不可靠）。空种子落行改走
            // 网关直建（属主自家写口、恒可用）；带种子的落行
            // （分支克隆）不能丢种子，照旧抛 import 的错。
            guard seed.isEmpty,
                  case HermesError.serverError(_, 503, "owner_unavailable") = error
            else { throw error }
            ChatDiagTrace.record(
                "会话供给 import 未达 id=\(id)：\((error as? HermesError)?.diagnosticDetail ?? error.localizedDescription)，回退网关直建"
            )
            do {
                try await appState.performGateway { client, config, apiKey in
                    try await client.createGatewaySessionRow(
                        config: config, apiKey: apiKey,
                        id: id, title: title, model: model
                    )
                }
            } catch {
                // 直建也失败时回读对账：行其实已在（重复链接）
                // 就按已落行处理，不把已链接线程误判失败。
                let existing = try? await appState.performAdmin { client, config in
                    try await client.serverSession(config: config, id: id)
                }
                guard existing != nil else { throw error }
                ChatDiagTrace.record(
                    "会话供给 回退后回读见行 id=\(id)，按已落行处理"
                )
                return
            }
            ChatDiagTrace.record(
                "会话供给 网关直建落行 id=\(id) model=\(model ?? "nil")"
            )
        }
    }

    /// 分支克隆：Dashboard 可靠路径——读源消息 → import 新 id。
    /// 不走网关 `POST …/fork`（公网常 404）。
    static func forkSession(
        appState: AppState,
        sourceID: String,
        title: String?
    ) async throws -> ServerSession {
        let newID = "oneday-fork-\(UUID().uuidString.lowercased())"
        let (messages, source): ([SessionMessage], ServerSession?) =
            try await appState.performAdmin { client, config in
                let msgs = try await client.sessionMessages(
                    config: config, id: sourceID
                )
                let src = try? await client.serverSession(
                    config: config, id: sourceID
                )
                return (msgs, src)
            }
        let seeds = SideChatLink.seedTranscript(
            from: messages.map {
                SeedEntry(
                    role: $0.role,
                    content: $0.content,
                    timestamp: $0.timestamp
                )
            }
        )
        let forkTitle = title
            ?? source?.serverTitle.map { "\($0)（分支）" }
        try await ensureSessionRow(
            appState: appState,
            id: newID,
            title: forkTitle,
            model: source?.model,
            seed: seeds,
            expectedRevision: 0
        )
        let created = try await appState.performAdmin { client, config in
            try await client.serverSession(config: config, id: newID)
        }
        ChatDiagTrace.record(
            "会话分支 import 落成 from=\(sourceID) to=\(newID) msgs=\(seeds.count)"
        )
        return created
    }

    /// 会话模型重锁：源码在网关面；公网常不可达。尽力 Bearer，失败不抛给发送链。
    @discardableResult
    static func tryRelockModel(
        appState: AppState,
        sessionID: String,
        model: String
    ) async -> Bool {
        do {
            try await appState.performGateway { client, config, apiKey in
                try await client.updateServerSessionModel(
                    config: config, apiKey: apiKey,
                    id: sessionID, model: model
                )
            }
            return true
        } catch {
            // cookie 打 Dashboard 也会挂——重锁失败不挡发送（逐请求 model 仍有效）
            ChatDiagTrace.record(
                "会话重锁未达网关 \(sessionID)：\((error as? HermesError)?.diagnosticDetail ?? error.localizedDescription)"
            )
            return false
        }
    }
}
