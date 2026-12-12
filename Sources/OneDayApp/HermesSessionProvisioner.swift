import Foundation
import OneDayCore

/// 使用 Dashboard 导入带有指定 ID 或历史消息的会话。新会话由 Session Authority 建立。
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
            // 仅空种子可以通过回读已存在的行确认成功。带种子的导入必须完整落地。
            guard seed.isEmpty,
                  case HermesError.serverError(_, 503, "owner_unavailable") = error
            else { throw error }
            let existing = try? await appState.performAdmin { client, config in
                try await client.serverSession(config: config, id: id)
            }
            guard existing != nil else { throw error }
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
}
