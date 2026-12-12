import Foundation
import OneDayCore
import SwiftUI

extension ActiveProfileResponse {
    /// Hermes 的 active 是下次启动时的 CLI 默认值，current 才是此服务实际使用的档案。
    /// custom 是服务端在无法解析当前目录时返回的占位值，不能拿它寻址 SOUL。
    var dashboardProfile: String? {
        guard let current, !current.isEmpty,
              current == current.trimmingCharacters(in: .whitespacesAndNewlines),
              ![".", "..", "custom"].contains(current),
              current.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\?#")) == nil
        else { return nil }
        return current
    }
}

extension AppState {
    func dashboardProfileName() async throws -> String {
        let response = try await performAdmin { client, config in
            try await client.activeProfile(config: config)
        }
        guard let name = response.dashboardProfile else {
            throw IdentityBridgeError.failed(L10n.string("无法确认当前档案，请刷新后重试。"))
        }
        return name
    }

    private struct IdentityNameHit {
        let profile: String
        let name: String
        let updatedAt: Date?
    }

    private func fetchResolvedIdentityName() async -> IdentityNameHit? {
        let generation = accountGeneration
        guard let profile = try? await dashboardProfileName(), generation == accountGeneration,
              let document = try? await performAdmin({ client, config in
                  try await client.profileSoul(config: config, name: profile)
              }), generation == accountGeneration,
              document.profileName == nil || document.profileName == profile else { return nil }
        let name = AgentName.resolve(soulContent: document.content)
        let resolved = AgentName.hasResolvedName(in: document.content) && name != "我是谁"
        return IdentityNameHit(
            profile: profile, name: resolved ? name : AgentName.fallback,
            updatedAt: document.updatedAt)
    }

    /// 待推名字必须带原账号与原档案。旧数据未记录目标时只采纳服务端回读，不猜写入位置。
    private var pendingNameTargetKey: String {
        "identity.pendingTarget.\(ServerStorageScope.shared.activeHash)"
    }

    private func pendingNameMatches(profile: String, name: String) -> Bool {
        UserDefaults.standard.string(forKey: pendingNameTargetKey)
            == MemoryDigest.sha256Hex(profile + "\u{0}" + name)
    }

    private func adoptFetchedIdentityName(_ fetched: IdentityNameHit) async {
        let generation = accountGeneration
        if agentProfileStore.namePushPending {
            if let pending = agentProfileStore.cachedName, pending != fetched.name,
               pendingNameMatches(profile: fetched.profile, name: pending) {
                guard (try? await writeAgentNameDirect(pending, profile: fetched.profile)) != nil,
                      generation == accountGeneration,
                      let again = await fetchResolvedIdentityName(), generation == accountGeneration,
                      again.profile == fetched.profile, again.name == pending,
                      agentProfileStore.cachedName == pending else { return }
                agentProfileStore.markNamePushed()
                UserDefaults.standard.removeObject(forKey: pendingNameTargetKey)
                agentProfileStore.applyName(again.name, serverUpdatedAt: again.updatedAt)
                return
            }
            agentProfileStore.markNamePushed()
            UserDefaults.standard.removeObject(forKey: pendingNameTargetKey)
        }
        agentProfileStore.applyName(fetched.name, serverUpdatedAt: fetched.updatedAt)
    }

    /// 解析身份名（幂等：只真正拉取一次；失败也记已解
    /// 析、回落显示，不逐次重试打服务端）
    func resolveIdentityNameIfNeeded() async {
        guard !identityNameResolved, config != nil else { return }
        identityNameResolved = true
        let generation = accountGeneration
        guard let fetched = await fetchResolvedIdentityName(), generation == accountGeneration else { return }
        await adoptFetchedIdentityName(fetched)
    }

    /// 身份名生命周期刷新（身份反映修复）：旧口径解
    /// 析一次闩死、进程内永不重拉——AI 在服务器改了
    /// 名，App 要等冷重启才跟上（2026-11-13 改名事
    /// 故的第二断点）。刷新失败保旧值不翻假名；演示
    /// 模式不连真服务端、跳过
/// §416 新鲜度普查豁免：单值尝试节流（尝试计时、保旧值），非名单新鲜度判定，与门口径分离（判定表见 DESIGN §416）
    /// - Parameter force: 对话落定／已知身份工具后必
    ///   须立刻跟上时绕过 30 秒节流（大厂：回合后刷新，
    ///   不是只靠回前台）
    func refreshIdentityName(force: Bool = false) async {
        guard config != nil, !isDemo else { return }
        if !force, let last = lastIdentityRefreshAt,
           Date().timeIntervalSince(last) < 30 { return }
        lastIdentityRefreshAt = Date()
        let generation = accountGeneration
        guard let fetched = await fetchResolvedIdentityName(), generation == accountGeneration else { return }
        identityNameResolved = true
        await adoptFetchedIdentityName(fetched)
        sessionScope.hubStoreIfLoaded()?.syncIdentityNameFromAppState()
    }

    /// soul 编辑保存后的身份名重解析（§155 HUB-1）：
    /// 内容已由保存方重新取回并比对确认，直接以确认
    /// 内容重算显示名并整份替换名字缓存，不再走一次
    /// 性解析的网络链。§253：这次编辑本身就是一次服
    /// 务端写入（服务器收到时刻＝当下），迁移待推就
    /// 此作废——末写胜按时间裁决，这次写最晚
    func reresolveIdentityName(soulContent: String) {
        identityNameResolved = true
        agentProfileStore.markNamePushed()
        UserDefaults.standard.removeObject(forKey: pendingNameTargetKey)
        agentProfileStore.applyName(
            AgentName.resolve(soulContent: soulContent),
            serverUpdatedAt: Date()
        )
    }

    /// 头像仓同步（P1 身份包、§253 改镜像口径）：触
    /// 发点与伴生探测同拍（OneDayApp 的连接成立/回前
    /// 台/冷启恢复），另加开枢纽/开抽屉（经 refresh-
    /// IdentitySurfaces）——2026-11-13 事故里 App 全
    /// 程在前台聊天、三触发点一个都没响，AI 换完头像
    /// 8 分钟没人重拉。把头像仓当前指针整份替换进缓
    /// 存；演示模式不连真仓；失败静默保现状，口径在
    /// AgentAvatarSync。force＝写穿链回读（刚写完必
    /// 须立刻以仓指针为准刷新缓存，绕过节流）
    /// 头像仓同步（有 identity-bridge 则跟 Hermes；
    /// 无桥静默保本地）。force＝写穿后／对话落定立刻刷。
    func syncAgentAvatarFromBridge(force: Bool = false) async {
        guard let config, !isDemo else { return }
        if !force, let last = lastAvatarSyncAt,
           Date().timeIntervalSince(last) < 30 { return }
        lastAvatarSyncAt = Date()
        await AgentAvatarSync.run(
            config: config, store: agentProfileStore
        )
    }

    /// 露脸面总刷新：名字（SOUL）＋头像仓。对话落定
    /// 传 force，让 AI 刚改的身份当场出现在胶囊／中枢。
    func refreshIdentitySurfaces(force: Bool = false) async {
        async let name: Void = refreshIdentityName(force: force)
        async let avatar: Void = syncAgentAvatarFromBridge(force: force)
        _ = await (name, avatar)
    }

    /// 露脸面显示名单一出口：名字缓存 → Hermes 回落
    /// （OneDayCore.AgentDisplayName，§253 收敛后只剩
    /// 这一级链）
    var agentDisplayName: String {
        AgentDisplayName.resolve(
            cachedName: agentProfileStore.cachedName
        )
    }

    /// 写入明确的档案，回读原稿后再次核验服务端当前作用域。
    private func writeAgentNameDirect(_ rawName: String, profile: String) async throws {
        guard config != nil else {
            throw IdentityBridgeError.noKey
        }
        let name: String
        do {
            name = try AgentName.validatedNewName(rawName)
        } catch let error as AgentNameWriteError {
            throw IdentityBridgeError.failed(
                Self.agentNameWriteMessage(error)
            )
        }
        let generation = accountGeneration
        do {
            try await performAdmin { client, config in
                let document = try await client.profileSoul(config: config, name: profile)
                guard generation == self.accountGeneration,
                      document.profileName == nil || document.profileName == profile else {
                    throw CancellationError()
                }
                guard let updated = AgentName.applyingNewName(
                    name, to: document.content
                ) else {
                    throw IdentityBridgeError.failed(
                        L10n.string("身份名保存失败，请稍后再试。")
                    )
                }
                let scope = try await client.activeProfile(config: config)
                guard scope.dashboardProfile == profile, generation == self.accountGeneration,
                      self.pendingNameMatches(profile: profile, name: name),
                      self.agentProfileStore.cachedName == name else { throw CancellationError() }
                try await client.updateProfileSoul(
                    config: config, name: profile,
                    content: updated
                )
            }
        } catch let error as IdentityBridgeError {
            throw error
        } catch HermesError.sessionExpired {
            throw IdentityBridgeError.unauthorized
        } catch {
            throw IdentityBridgeError.failed(
                L10n.string("身份名保存失败，请稍后再试。")
            )
        }
    }

    /// 身份写穿失败的诊断留痕短码：只记错误类别、不
    /// 嵌原文（§232 安全门同口径），供事后定案改名/
    /// 换头像为何没推上服务端
    private func identityPushFailureTag(_ error: Error) -> String {
        guard let bridgeError = error as? IdentityBridgeError
        else { return "other" }
        switch bridgeError {
        case .noKey: return "noKey"
        case .unauthorized: return "unauthorized"
        case .bridgeMissing: return "bridgeMissing"
        case .failed: return "failed"
        }
    }

    /// 改名校验人话（与桥 _validate_new_name 的
    /// 拒绝文案同义，编辑器经 identityWriteErrorText 呈现）
    private static func agentNameWriteMessage(
        _ error: AgentNameWriteError
    ) -> String {
        switch error {
        case .empty:
            return L10n.string("名字不能为空。")
        case .tooLong:
            return L10n.string("名字超过 20 字了。")
        case .punctuation:
            return L10n.string("名字不能含句读标点。")
        case .structural:
            return L10n.string("这个名字是文档结构词，换一个。")
        case .illegalCharacter:
            return L10n.string("名字含非法字符。")
        }
    }

    /// 先核实档案归属，再将名字和目标绑定。断线后只能在原档案续写。
    func renameAgent(to newName: String) async throws {
        if isDemo {
            agentProfileStore.applyName(newName, serverUpdatedAt: nil)
            return
        }
        let validated: String
        do {
            validated = try AgentName.validatedNewName(newName)
        } catch let error as AgentNameWriteError {
            throw IdentityBridgeError.failed(
                Self.agentNameWriteMessage(error)
            )
        }
        let generation = accountGeneration
        let profile = try await dashboardProfileName()
        guard generation == accountGeneration else { throw CancellationError() }
        UserDefaults.standard.set(
            MemoryDigest.sha256Hex(profile + "\u{0}" + validated), forKey: pendingNameTargetKey
        )
        agentProfileStore.applyName(validated, serverUpdatedAt: nil)
        let store = agentProfileStore
        store.markNamePushPending()
        Task {
            guard generation == accountGeneration, pendingNameMatches(profile: profile, name: validated) else { return }
            do {
                try await writeAgentNameDirect(validated, profile: profile)
            } catch {
                guard generation == accountGeneration, pendingNameMatches(profile: profile, name: validated) else { return }
                agentProfileStore.markNamePushPending()
                ChatDiagTrace.record(
                    "identity-name-push-failed: "
                        + identityPushFailureTag(error)
                )
                return
            }
            guard generation == accountGeneration, pendingNameMatches(profile: profile, name: validated) else { return }
            let fetched = await fetchResolvedIdentityName()
            guard generation == accountGeneration, pendingNameMatches(profile: profile, name: validated) else { return }
            if let fetched, fetched.profile == profile,
               fetched.name == validated {
                // 整链落定：顺手清掉历史待推（本次写穿
                // 已把现行名推上并回读核实）
                agentProfileStore.markNamePushed()
                UserDefaults.standard.removeObject(forKey: pendingNameTargetKey)
                agentProfileStore.applyName(
                    fetched.name,
                    serverUpdatedAt: fetched.updatedAt
                )
            } else {
                agentProfileStore.markNamePushPending()
                ChatDiagTrace.record(
                    "identity-name-readback-unverified"
                )
            }
        }
    }

    /// 先提交本机选择，再由单个同步任务按选择顺序写入工作区。
    func selectAvatarPreset(id: String) async throws {
        try commitAvatar(selection: .preset(id: AgentAvatarPreset.resolve(id: id).id), data: nil)
    }

    func setCustomAvatar(imageData: Data) async throws {
        try commitAvatar(selection: .image(itemID: "local-custom"), data: imageData)
    }

    private func commitAvatar(selection: IdentityAvatarSelection, data: Data?) throws {
        let cache = IdentityAvatarCache(selection: selection, itemID: nil, serverUpdatedAt: nil, cachedAt: Date())
        guard agentProfileStore.applyAvatarFromSync(cache: cache, imageData: data) else {
            throw IdentityBridgeError.failed(L10n.string("头像没有保存成功，请重试。"))
        }
        guard !isDemo else { return }
        agentProfileStore.markAvatarPushPending()
        Task { await syncAgentAvatarFromBridge(force: true) }
    }

    /// 露脸面头像单一出口：档案解析图（预置/符号盘/
    /// 自定义图已在存储层收敛成一张）
    var agentAvatarImage: Image {
        agentProfileStore.avatarImage
    }

    /// 当前角色预设 id（一日伴衣橱 / 灵动形象）；相册自定义为 nil
    var agentCharacterPresetID: String? {
        switch agentProfileStore.currentAvatarSelection {
        case .preset(let id):
            let preset = AgentAvatarPreset.resolve(id: id)
            return preset.usesLiveAvatar ? preset.id : nil
        case .custom:
            return nil
        case nil:
            // 未选过也走一日伴 Live，勿落成死静态图
            return AgentAvatarPreset.defaultID
        }
    }

}
