import Foundation
import OneDayCore
import SwiftUI

// MARK: - AppState 智能体身份与头像同步领域（大厂模块化拆分）

extension AppState {
    private func fetchResolvedIdentityName() async
        -> (name: String, updatedAt: Date?)? {
        guard let profile = await fetchProfileSoulIdentity() else { return nil }
        if AgentName.hasResolvedName(in: profile.raw), profile.name != "我是谁" {
            return (profile.name, profile.updatedAt)
        }
        guard let legacy = await fetchWorkspaceFileIdentity() else { return nil }
        return (legacy.name, legacy.updatedAt)
    }

    private struct IdentityNameHit {
        let name: String
        let updatedAt: Date?
        let raw: String
        var fromIdentityFile: Bool = false
    }

    private func fetchProfileSoulIdentity() async -> IdentityNameHit? {
        guard let profiles = try? await performAdmin({ client, config in
            try await client.profiles(config: config)
        }),
              let profile = profiles.first(where: { $0.isDefault == true })
                ?? profiles.first,
              let document = try? await performAdmin({ client, config in
                  try await client.profileSoul(config: config, name: profile.name)
              })
        else { return nil }
        return IdentityNameHit(
            name: AgentName.resolve(soulContent: document.content),
            updatedAt: document.updatedAt,
            raw: document.content
        )
    }

    /// 读 AI 实际改写的身份文件（与对话里列出的路径对齐）
    private func fetchWorkspaceFileIdentity() async -> IdentityNameHit? {
        guard config != nil else { return nil }
        let paths = await identityFileCandidatePaths()
        let hits = await withTaskGroup(of: (Int, IdentityNameHit?).self) { group in
            for (index, path) in paths.enumerated() {
                group.addTask { @MainActor @Sendable in
                    guard let data = try? await self.performAdmin({ client, config in
                        try await client.fileData(config: config, path: path)
                    }),
                          let text = String(data: data, encoding: .utf8),
                          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    else { return (index, nil) }
                    let name = AgentName.resolve(soulContent: text)
                    let isIdentityFile = path.lowercased().contains("identity")
                    if AgentName.hasResolvedName(in: text), name != "我是谁" {
                        return (index, IdentityNameHit(
                            name: name, updatedAt: nil, raw: text,
                            fromIdentityFile: isIdentityFile
                        ))
                    }
                    return (index, nil)
                }
            }
            var collected: [(Int, IdentityNameHit)] = []
            for await (index, hit) in group {
                if let hit { collected.append((index, hit)) }
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        if let idHit = hits.first(where: \.fromIdentityFile) {
            return idHit
        }
        return hits.first(where: { $0.name != AgentName.fallback }) ?? hits.first
    }

    private func identityFileCandidatePaths() async -> [String] {
        var paths = [
            "/opt/data/memories/oneday/identity/IDENTITY.md",
            "/opt/data/SOUL.md",
            "/opt/data/IDENTITY.md",
            "memories/oneday/identity/IDENTITY.md",
            "SOUL.md",
            "IDENTITY.md",
        ]
        if let root = try? await performAdmin({ client, config in
            try await HermesWorkspaceRoot.resolve(using: client, config: config)
        }), !root.isEmpty {
            paths.insert(contentsOf: [
                "\(root)/memories/oneday/identity/IDENTITY.md",
                "\(root)/SOUL.md",
                "\(root)/IDENTITY.md",
                "\(root)/../SOUL.md",
                "\(root)/../memories/oneday/identity/IDENTITY.md",
            ], at: 0)
        }
        // 去重保序
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    /// 服务器名回读后的统一收尾（§253）：先处置迁移
    /// 待推——§253 迁移时本机旧改名胜出且与回读名不
    /// 同时，先直连写穿服务端（§383 包一），成功后重读一次以
    /// 服务端回读为准落缓存；写穿失败保留缓存里的待
    /// 推值呈现、本次回读不覆盖（下个触发点再试）。
    /// 无待推时整份替换名字缓存
    private func adoptFetchedIdentityName(
        _ fetched: (name: String, updatedAt: Date?)
    ) async {
        let generation = accountGeneration
        if agentProfileStore.namePushPending,
           let pending = agentProfileStore.cachedName {
            if pending == fetched.name {
                agentProfileStore.markNamePushed()
            } else if config != nil {
                // 工作区 IDENTITY／SOUL 已是多源胜出名且
                // 与迁移待推不同＝AI 已改名；丢掉待推，
                // 勿把旧「大宝」写穿回去盖掉新名
                let workspace = await fetchWorkspaceFileIdentity()
                guard generation == accountGeneration else { return }
                if let workspace,
                   workspace.name == fetched.name,
                   workspace.name != pending {
                    agentProfileStore.markNamePushed()
                    agentProfileStore.applyName(
                        fetched.name,
                        serverUpdatedAt: fetched.updatedAt
                    )
                    return
                }
                let pushed = (try? await writeAgentNameDirect(
                    pending
                )) != nil
                guard generation == accountGeneration else { return }
                if pushed {
                    agentProfileStore.markNamePushed()
                    let again = await fetchResolvedIdentityName()
                    guard generation == accountGeneration else { return }
                    if let again {
                        agentProfileStore.applyName(
                            again.name, serverUpdatedAt: again.updatedAt
                        )
                    } else {
                        agentProfileStore.applyName(
                            pending, serverUpdatedAt: nil
                        )
                    }
                    return
                }
                return
            }
        }
        agentProfileStore.applyName(
            fetched.name, serverUpdatedAt: fetched.updatedAt
        )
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

    /// 改名直连写（§383 包一）：校验（Core，与
    /// 桥规则同口径）→ 默认档案 soul 读改写（与
    /// 名读同源：profiles 取默认档）→ 留痕自报。
    /// 桥 _set_name 的备份/name-state 账随迁退
    /// 出 App 写路（桥侧对他路写入有 mtime 兜底，
    /// §383.2 记账）；写后回读验名由调用方的回
    /// 读尾链承接。错误口径与 §253 写穿一致：校
    /// 验失败给具体人话、401 映射未授权、余皆通
    /// 用失败文案不露原文
    private func writeAgentNameDirect(
        _ rawName: String
    ) async throws {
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
            let profiles = try await performAdmin { client, config in
                try await client.profiles(config: config)
            }
            guard generation == accountGeneration else { throw CancellationError() }
            guard let profile = profiles.first(where: {
                $0.isDefault == true
            }) ?? profiles.first else {
                throw IdentityBridgeError.failed(
                    L10n.string("身份名保存失败，请稍后再试。")
                )
            }
            try await performAdmin { client, config in
                let document = try await client.profileSoul(
                    config: config, name: profile.name
                )
                guard let updated = AgentName.applyingNewName(
                    name, to: document.content
                ) else {
                    throw IdentityBridgeError.failed(
                        L10n.string("身份名保存失败，请稍后再试。")
                    )
                }
                guard generation == self.accountGeneration else { throw CancellationError() }
                try await client.updateProfileSoul(
                    config: config, name: profile.name,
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

    // MARK: - 身份写穿（§253：App 改名/换头像直达服务端单真值）
    //
    // 写口共用口径：成功后以服务端回读/仓指针整份
    // 替换缓存——App 不留第二真值。本机同步校验失败
    // 原样抛回编辑器呈现（IdentityBridgeError 文案
    // 已过 §232 安全门）；后台写穿失败不回滚本机、
    // 置待推标记＋诊断留痕，本机值作待推真源待刷新
    // 链先推后读收口（2026-12-02，审计 8a）。演示
    // 模式无真服务端：只动缓存演示、不发网
    // 络（与演示数据同性子）。改名面 §383 包一修订：
    // 改名走 Dashboard 直连写（校验与标题行手术在
    // Core、与桥规则同口径；留痕经桥 POST /traces
    // 自报补账）；换头像仍走服务端既有窄口写穿。

    /// App 改名（§253 立口、§383 包一迁 Dashboard 直连写）
    /// 迟钝治理：校验是本机纯函数、不合口径仍当场抛
    /// 回编辑器；合口径则本机先落名即完成，直连写＋
    /// 回读整链移出用户等待路径（原先编辑器要等档案
    /// 读→SOUL 读→SOUL 写→双源回读约 8 趟顺序往返
    /// 才关页）。后台链内次序不变：写成且回读与刚写
    /// 名一致才整份替换缓存落定；写失败/回读缺失/回
    /// 读不一致一律置待推标记＋诊断留痕（2026-12-02
    /// 接通，审计 8a）——本机名不回滚且自此为待推真
    /// 源，后续身份刷新触发点走 adopt 先推后读收口，
    /// 不许再被服务端旧值整份盖回（旧口径失败纯静默
    /// 无标记，改名会悄悄变回去）。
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
        agentProfileStore.applyName(validated, serverUpdatedAt: nil)
        let generation = accountGeneration
        let store = agentProfileStore
        store.markNamePushPending()
        Task {
            guard generation == accountGeneration else { return }
            do {
                try await writeAgentNameDirect(validated)
            } catch {
                guard generation == accountGeneration else { return }
                agentProfileStore.markNamePushPending()
                ChatDiagTrace.record(
                    "identity-name-push-failed: "
                        + identityPushFailureTag(error)
                )
                return
            }
            guard generation == accountGeneration else { return }
            let fetched = await fetchResolvedIdentityName()
            guard generation == accountGeneration else { return }
            if let fetched,
               fetched.name == validated {
                // 整链落定：顺手清掉历史待推（本次写穿
                // 已把现行名推上并回读核实）
                agentProfileStore.markNamePushed()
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
