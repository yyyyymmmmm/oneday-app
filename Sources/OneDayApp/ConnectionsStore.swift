import Foundation
import OneDayCore

/// 当前账号、Hermes 档案与视图绑定。切换或刷新期间不把旧结果应用到新账号。
@MainActor
@Observable
final class ConnectionsStore {
    private(set) var connections: [ComputerConnection] = []
    private(set) var isLoading = false
    private(set) var loadError: String?
    /// 凭据流（添加/更换共用一个在飞状态）
    private(set) var credentialPhase: CredentialFlowPhase = .idle
    var notice: String?

    private(set) var selectedID = HubActiveComputer.nativeHostID
    private(set) var warning: String?
    private(set) var isWriting = false
    private var owner: String?
    private var client: ComputerConnectionsClient?
    private var requestID = UUID()
    private static var writers: Set<String> = []
    static let changed = Notification.Name("HodieComputerSelectionDidChange")

    static func account(_ appState: AppState) -> String? {
        guard appState.phase == .connected, !appState.isDemo else { return nil }
        guard appState.config != nil else { return nil }
        return appState.accountGeneration.uuidString
    }

    var cloudComputers: [ComputerConnection] {
        connections.filter(\.isCloudComputer)
    }

    func load(appState: AppState) async {
        let account = Self.account(appState)
        if owner != account {
            connections = []
            latestPairings = [:]
            credentialPhase = .idle
            selectedID = HubActiveComputer.nativeHostID
            notice = nil
            warning = nil
            client = nil
            owner = account
        }
        let token = UUID()
        requestID = token
        guard let account, let config = appState.config else {
            isLoading = false
            loadError = "请先连接 Hermes。"
            return
        }
        isLoading = true
        defer { if token == requestID { isLoading = false } }
        do {
            let value = try await ComputerConnectionsClient().snapshot(config: config)
            guard token == requestID, account == Self.account(appState) else { return }
            client = ComputerConnectionsClient(expected: value.scope)
            connections = value.items.map { sanitized($0) }
            selectedID = value.selectedID
            warning = value.warning
            loadError = nil
        } catch {
            guard token == requestID, account == Self.account(appState) else { return }
            loadError = "无法确认当前档案的电脑列表，请检查连接后刷新。"
            client = nil
            connections = []
            selectedID = HubActiveComputer.nativeHostID
        }
    }

    private func beginWrite(_ state: AppState) -> (ServerConfig, ComputerConnectionsClient, String)? {
        guard let config = state.config, let owner, owner == Self.account(state), let client,
              !isLoading, !isWriting, Self.writers.insert(owner).inserted else {
            notice = "请等待电脑列表刷新后再试。"
            return nil
        }
        isWriting = true
        notice = nil
        return (config, client, owner)
    }

    private func finishWrite(_ account: String) {
        Self.writers.remove(account)
        isWriting = false
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    func selectHost(id: String, appState: AppState) async {
        guard let (config, client, account) = beginWrite(appState) else { return }
        defer { finishWrite(account) }
        do {
            let item = connections.first { $0.id == id }
            try await client.select(config: config, id: id, expectedItem: item)
            guard account == Self.account(appState) else { return }
            selectedID = id
            warning = nil
            notice = item.map(HubActiveComputer.isSSH) == true
                ? "已切换终端配置。请在新会话中确认 SSH 登录。"
                : "已切换中枢电脑。"
        } catch {
            guard account == Self.account(appState) else { return }
            notice = (error as? OneDayBridgeError)?.userFacingText ?? "未能确认切换结果，正在刷新。"
            await load(appState: appState)
        }
    }

    /// 最近一次生成的内网穿透配对命令（按连接 ID 暂存内存，方便复制）
    private(set) var latestPairings: [String: ReverseNodePairing] = [:]

    /// 添加电脑/远程主机两步：先建记录，再填凭据或复制配对命令
    func createComputer(
        provider: String, name: String, osType: String? = nil, appState: AppState
    ) async -> ComputerConnection? {
        guard let (config, client, account) = beginWrite(appState) else { return nil }
        defer { finishWrite(account) }
        do {
            let result = try await client.createConnection(
                config: config, provider: provider, name: name, osType: osType
            )
            guard account == Self.account(appState) else { return nil }
            if let pairing = result.pairing {
                // 服务端模板常带「\<你的服务器域名\>」——就地换成当前已连根地址
                latestPairings[result.connection.id] = pairing.resolved(
                    serverBase: config.baseString
                )
            }
            await load(appState: appState)
            return connections.first { $0.id == result.connection.id }
                ?? sanitized(result.connection)
        } catch {
            notice = L10n.string("这台电脑没能加上，请稍后再试。")
            return nil
        }
    }

    /// 本地落盘失败（如钥匙回读验证不过）：已 verified
    /// 后的本地失败由店面直接落 failed——状态机的
    /// receipt 只认 submitting 态，覆盖不到这类本地
    /// 终局失败（合并接缝修复：box-key 回读验证面）
    func markCredentialSaveFailed(detail: String) {
        credentialPhase = .failed(detail: detail)
    }

    func resetCredentialPhase() {
        credentialPhase = .idle
        notice = nil
    }

    /// 提交凭据（状态机驱动）
    func submitCredential(
        id: String, body: [String: JSONValue], appState: AppState
    ) async {
        guard let (config, client, account) = beginWrite(appState) else { return }
        defer { finishWrite(account) }
        credentialPhase = CredentialFlowPhase.next(
            from: credentialPhase, submitted: true
        )
        do {
            let result = try await client.submitCredential(
                config: config, id: id, body: body
            )
            guard account == Self.account(appState) else { return }
            if let pairing = result.pairing {
                latestPairings[id] = pairing.resolved(
                    serverBase: config.baseString
                )
            }
            credentialPhase = CredentialFlowPhase.next(
                from: credentialPhase,
                receipt: (
                    ok: result.ok,
                    detail: safeDetail(
                        result.detail,
                        fallback: result.ok
                            ? L10n.string("凭据已提交。")
                            : L10n.string("提交没能完成，请稍后再试。")
                    )
                )
            )
            if result.ok { notice = safeDetail(result.detail, fallback: "已保存。") }
            if let updated = result.connection {
                replace(updated)
            } else {
                await load(appState: appState)
            }
        } catch let error as OneDayBridgeError {
            credentialPhase = CredentialFlowPhase.next(
                from: credentialPhase,
                receipt: (ok: false, detail: error.userFacingText)
            )
        } catch {
            credentialPhase = CredentialFlowPhase.next(
                from: credentialPhase,
                receipt: (ok: false, detail: L10n.string("提交没能完成，请稍后再试。"))
            )
        }
    }

    /// 本机生成，仅交由当前 Hermes 档案保管。
    func generateSSHKeypair(
        id: String, appState: AppState
    ) async -> SSHKeygenReceipt? {
        guard let (config, client, account) = beginWrite(appState) else { return nil }
        defer { finishWrite(account) }
        do {
            let receipt = try await client.generateSSHKeypair(config: config, id: id)
            guard account == Self.account(appState) else { return nil }
            if let updated = receipt.connection {
                replace(updated)
            }
            return receipt
        } catch let error as OneDayBridgeError {
            notice = error.userFacingText
            return nil
        } catch {
            notice = L10n.string("生成 SSH 密钥失败，请稍后再试。")
            return nil
        }
    }

    func verify(id: String, appState: AppState) async {
        guard let config = appState.config, let owner, owner == Self.account(appState), let client else { return }
        do {
            let result = try await client.verify(config: config, id: id)
            guard owner == Self.account(appState) else { return }
            if let updated = result.connection { replace(updated) }
            notice = safeDetail(result.detail, fallback: "请检查主机配置。")
        } catch {
            guard owner == Self.account(appState) else { return }
            notice = (error as? OneDayBridgeError)?.userFacingText ?? "无法完成检查，请稍后再试。"
        }
    }

    func disconnect(id: String, appState: AppState) async {
        guard let (config, client, account) = beginWrite(appState) else { return }
        defer { finishWrite(account) }
        do {
            let updated = try await client.disconnect(config: config, id: id)
            guard account == Self.account(appState) else { return }
            if let updated { replace(updated) }
            if selectedID == id { selectedID = HubActiveComputer.nativeHostID }
            notice = L10n.string("已断开。")
        } catch let error as OneDayBridgeError {
            notice = error.userFacingText
        } catch {
            notice = L10n.string("断开没能完成，请稍后再试。")
        }
    }

    func deleteComputer(id: String, appState: AppState) async -> Bool {
        guard let (config, client, account) = beginWrite(appState) else { return false }
        defer { finishWrite(account) }
        do {
            try await client.deleteConnection(config: config, id: id)
            guard account == Self.account(appState) else { return false }
            if selectedID == id { selectedID = HubActiveComputer.nativeHostID }
            connections.removeAll { $0.id == id }
            latestPairings.removeValue(forKey: id)
            notice = L10n.string("已删除。")
            return true
        } catch let error as OneDayBridgeError {
            notice = error.userFacingText
            return false
        } catch {
            notice = L10n.string("删除没能完成，请稍后再试。")
            return false
        }
    }

    private func replace(_ connection: ComputerConnection) {
        let connection = sanitized(connection)
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
    }

    /// 服务端 detail 安全出口（§233 件八）：过
    /// ServerErrorText 门返回修剪后的原文；不过门原
    /// 文只进诊断留痕、呈现落 fallback 通用人话
    private func safeDetail(
        _ raw: String, fallback: String
    ) -> String {
        if let safe = ServerErrorText.userSafe(raw) {
            return safe
        }
        ChatDiagTrace.record("连接回执包含不可展示的详情")
        return fallback
    }

    /// 连接记录入店收口：lastVerify.detail 是服务端
    /// 落字、详情页原文呈现——入店前过安全门，过门
    /// 用修剪值，不过门以通用句替换（原文进诊断留痕）
    private func sanitized(
        _ connection: ComputerConnection
    ) -> ComputerConnection {
        var connection = connection
        guard var verify = connection.lastVerify else {
            return connection
        }
        if let safe = ServerErrorText.userSafe(verify.detail) {
            verify.detail = safe
        } else {
            ChatDiagTrace.record(
                "云电脑验活记录包含不可展示的内容"
            )
            verify.detail = verify.ok
                ? L10n.string("连接正常。")
                : L10n.string("没连上，请稍后再试。")
        }
        connection.lastVerify = verify
        return connection
    }
}

/// OneDayBridgeError 的人话出口（连接面自用；其余桥面
/// 各有既有口径，不在此扩散）
extension OneDayBridgeError {
    var userFacingText: String {
        switch self {
        case .noKey: return L10n.string("还没有登录凭据。")
        case .unauthorized: return L10n.string("登录凭据被拒绝，请重新登录后再试。")
        case .bridgeMissing: return L10n.string("这个功能面还没开通。")
        case .recordGone: return L10n.string("这条记录已经不在了。")
        case .failed(let message): return message
        }
    }
}
