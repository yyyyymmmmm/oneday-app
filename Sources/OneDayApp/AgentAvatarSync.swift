import Foundation
import OneDayCore

/// 每个服务器同一时间只跑一个头像读写循环。用户在等待网络期间
/// 又做了选择，丢弃旧结果，再处理当前待推值。
@MainActor
enum AgentAvatarSync {
    private static var workers: [String: UUID] = [:]

    static func resetForServerSwitch() { workers.removeAll() }

    static func run(config: ServerConfig, store: AgentProfileStore) async {
        let key = ServerStorageScope.shared.activeHash
        guard workers[key] == nil else { return }
        let worker = UUID()
        workers[key] = worker
        defer { if workers[key] == worker { workers[key] = nil } }
        let client = IdentityBridgeClient()
        repeat {
            let baseline = store.avatarCache
            let pushing = store.avatarPushPending
            func current() -> Bool { workers[key] == worker && baseline == store.avatarCache }
            do {
                let state: IdentityAvatarState
                if pushing, let baseline {
                    switch baseline.selection {
                    case .preset(let id):
                        state = try await client.addAvatarPreset(config: config, presetID: id)
                    case .image:
                        guard let data = store.cachedAvatarImageData() else { return }
                        state = try await client.addAvatarImage(config: config, imageData: data)
                    }
                } else {
                    state = try await client.avatarState(config: config)
                }
                if current() {
                    await apply(state, client: client, config: config, store: store,
                                justUploaded: pushing, current: current)
                }
            } catch {
                if current() {
                    if pushing { ChatDiagTrace.record("identity-avatar-push-failed") }
                    return
                }
            }
        } while workers[key] == worker && store.avatarPushPending
    }

    private static func apply(_ state: IdentityAvatarState, client: IdentityBridgeClient,
                              config: ServerConfig, store: AgentProfileStore,
                              justUploaded: Bool, current isCurrent: () -> Bool) async {
        guard isCurrent() else { return }
        // 同一工作区文件的旧响应不能让已经确认的指针倒退。
        if let confirmed = store.avatarCache?.serverUpdatedAt, !justUploaded {
            guard let incoming = state.currentUpdatedAtDate, incoming >= confirmed else { return }
        }
        guard let current = state.currentItem else {
            store.applyAvatarFromSync(cache: nil, imageData: nil)
            return
        }
        let updatedAt = state.currentUpdatedAtDate
        switch current.kind {
        case "preset":
            guard let presetID = current.presetId else { return }
            store.applyAvatarFromSync(
                cache: IdentityAvatarCache(
                    selection: .preset(
                        id: AgentAvatarPreset.resolve(id: presetID).id
                    ),
                    itemID: current.id,
                    serverUpdatedAt: updatedAt,
                    cachedAt: Date()
                ),
                imageData: nil
            )
            if justUploaded { store.markAvatarPushed() }
        case "image":
            let cache = IdentityAvatarCache(
                selection: .image(itemID: current.id),
                itemID: current.id,
                serverUpdatedAt: updatedAt,
                cachedAt: Date()
            )
            // 免重下载须同真：同条目＋图在盘＋仓指针时
            // 刻未变。旧口径只认条目 id——服务端同条目
            // 换图（覆盖 avatars/<id>.jpg 并推进指针时
            // 刻）时 App 永远拿本机旧图、聊天页不更新
            //（2026-12-02 用户实报方向 B 断点）。指针
            // 时刻是写仓契约字段（App 写仓恒带 current-
            // UpdatedAt）；两边同为 nil 视为未变、沿旧
            // 口径免下载
            let pointerUnchanged = updatedAt
                == store.avatarCache?.serverUpdatedAt
            if justUploaded || (store.avatarCache?.itemID == current.id && pointerUnchanged && store.hasCachedAvatarImage) {
                store.applyAvatarFromSync(cache: cache, imageData: nil)
                if justUploaded { store.markAvatarPushed() }
                return
            }
            guard let data = try? await client.avatarImage(
                config: config, id: current.id, assetDirectory: state.assetDirectory
            ), isCurrent() else { return }
            store.applyAvatarFromSync(cache: cache, imageData: data)
        default:
            return
        }
    }
}
