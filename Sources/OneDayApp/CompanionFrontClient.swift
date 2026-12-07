import CryptoKit
import Foundation
import OneDayCore

/// 伴生探测结果（纯原生 Hermes 模式下恒定返回 .missing，保留类型以兼容调用方）
enum CompanionProbe: Sendable {
    case detected(CompanionInfo)
    case missing
    case unreadable(Int)
    case unreachable
}

/// 云电脑绑定由 Hermes 的 MCP 注册表与实例凭据决定。工作区保存显示名称和 SSH 主机资料。
final class CompanionFrontClient: @unchecked Sendable {
    private let hermes: HermesClient

    private static let computersRelativePath = "oneday/computers.json"
    static let defaultSimularMCPURL = "https://mcp.box.simular.ai/mcp"
    private static let boxEnvKey = "MCP_BOX_API_KEY"
    private static let boxMCPName = "simular_box"

    init(hermes: HermesClient = HermesClient()) {
        self.hermes = hermes
    }

    // MARK: - 伴生探测（纯原生模式恒为 missing）

    func probeCompanion(config: ServerConfig) async -> CompanionProbe {
        .missing
    }

    func gatewayChannels(config: ServerConfig) async -> GatewayChannelsFace {
        .faceMissing
    }

    // MARK: - 工作区 JSON 读写（oneday/computers.json）

    private func workspaceRoot(config: ServerConfig) async throws -> String {
        do {
            return try await HermesWorkspaceRoot.resolve(using: hermes, config: config, requireVerifiedRoot: true)
        } catch let err as HermesError {
            throw mapError(err)
        } catch {
            throw OneDayBridgeError.failed(error.localizedDescription)
        }
    }

    private func fullPath(root: String, relative: String) -> String {
        let clean = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return root.isEmpty ? clean : "\(root)/\(clean)"
    }

    private func loadStoredConnections(config: ServerConfig) async throws -> [CompanionConnection] {
        let root = try await workspaceRoot(config: config)
        let path = fullPath(root: root, relative: Self.computersRelativePath)
        do {
            let data = try await hermes.fileData(config: config, path: path)
            var records = try JSONDecoder().decode([CompanionConnection].self, from: data)
            if !records.contains(where: { $0.provider == Self.boxMCPName }) {
                records.insert(defaultBoxConnection(), at: 0)
            }
            return records
        } catch HermesError.unexpectedStatus(_, 404) {
            return [defaultBoxConnection()]
        }
    }

    private func saveStoredConnections(
        config: ServerConfig, connections: [CompanionConnection]
    ) async throws {
        let root = try await workspaceRoot(config: config)
        let path = fullPath(root: root, relative: Self.computersRelativePath)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(connections)
        let dataURL = "data:application/json;base64,\(data.base64EncodedString())"
        do {
            try await hermes.uploadFile(
                config: config,
                path: path,
                dataURL: dataURL,
                overwrite: true
            )
        } catch let err as HermesError {
            throw mapError(err)
        } catch {
            throw OneDayBridgeError.failed(error.localizedDescription)
        }
    }

    private func defaultBoxConnection() -> CompanionConnection {
        return CompanionConnection(
            id: "box",
            kind: "cloud_computer",
            provider: "simular_box",
            name: "托管云电脑",
            configured: false,
            lastVerify: nil,
            effective: nil,
            note: "直连 Simular Box MCP，支持实时桌面预览与全屏接管。",
            meta: .init(mcpUrl: Self.defaultSimularMCPURL)
        )
    }

    private func mapError(_ error: HermesError) -> OneDayBridgeError {
        switch error {
        case .apiKeyRejected, .sessionExpired:
            return .unauthorized
        default:
            return .failed(error.userMessage)
        }
    }

    // MARK: - 连接记录（纯原生列表 + 自动发现原生 MCP / SSH 配置）

    func connections(config: ServerConfig) async throws -> [CompanionConnection] {
        var list = try await loadStoredConnections(config: config)
        let state = try await boxBinding(config: config)
        for idx in list.indices where list[idx].provider == Self.boxMCPName {
            list[idx].configured = state.ready
            list[idx].effective = state.presentation
            list[idx].lastVerify = nil
        }
        return list
    }

    @discardableResult
    func createConnection(
        config: ServerConfig, provider: String, name: String, osType: String? = nil
    ) async throws -> (connection: CompanionConnection, pairing: ReverseNodePairing?) {
        var list = try await loadStoredConnections(config: config)
        if provider == Self.boxMCPName {
            return (list.first(where: { $0.provider == Self.boxMCPName }) ?? defaultBoxConnection(), nil)
        }
        let normalizedProvider = provider == "reverse_node" ? "vps_ssh" : provider
        let id = "\(normalizedProvider)-\(Int(Date().timeIntervalSince1970))"
        let note: String? = provider == "reverse_node"
            ? "内网主机请先在目标机安装 Tailscale 获取 100.x 内网地址，再通过标准 SSH 接入。"
            : nil
        let created = CompanionConnection(
            id: id,
            kind: "cloud_computer",
            provider: normalizedProvider,
            name: name,
            configured: false,
            lastVerify: nil,
            effective: nil,
            note: note,
            meta: .init(
                port: 22,
                username: osType == "windows" ? "Administrator" : "root",
                osType: osType ?? "linux",
                authType: "ssh_key",
                mcpUrl: normalizedProvider == "simular_box" ? Self.defaultSimularMCPURL : nil
            )
        )
        list.append(created)
        try await saveStoredConnections(config: config, connections: list)
        return (created, nil)
    }

    private static let boxPath = "/api/mcp/simular-box"

    private struct BoxBinding: Decodable {
        let registered: Bool
        let credential_present: Bool
        let credential_key: String
        let enabled_for_api_server: Bool
        var tool_count: Int?
        var managed_elsewhere: Bool?
        var presentation: String? {
            if managed_elsewhere == true { return "由连接器管理" }
            if ready { return "已配置" }
            if credential_present { return "已保存密钥，待生效" }
            return nil
        }
        var ready: Bool { registered && enabled_for_api_server && credential_present }
    }

    private func boxBinding(config: ServerConfig) async throws -> BoxBinding {
        do {
            return try await hermes.getJSON(config: config, path: Self.boxPath, endpoint: "云电脑连接")
        } catch HermesError.unexpectedStatus(_, 404) {
            // Older dashboards expose registry and redacted key names separately.
            let server = try await hermes.mcpServers(config: config).first { $0.name == Self.boxMCPName }
            let keys = try await hermes.envVars(config: config).filter {
                $0.isSet && [Self.boxEnvKey, "MCP_SIMULAR_BOX_API_KEY"].contains($0.key)
            }
            return BoxBinding(
                registered: server != nil, credential_present: !keys.isEmpty,
                credential_key: keys.count == 1 ? keys[0].key : "",
                enabled_for_api_server: server?.url == Self.defaultSimularMCPURL && server?.enabled == true
            )
        }
    }

    func hasSavedBoxCredential(config: ServerConfig) async throws -> Bool {
        try await boxBinding(config: config).credential_present
    }

    func fetchBoxKey(config: ServerConfig) async throws -> String {
        let state = try await boxBinding(config: config)
        guard state.ready else { throw BoxMCPError.noKey }
        guard [Self.boxEnvKey, "MCP_SIMULAR_BOX_API_KEY"].contains(state.credential_key) else {
            throw BoxMCPError.sessionFailed("请更新 Hermes 以辨别这台实例绑定的凭据。")
        }
        return try await hermes.revealEnvVar(config: config, key: state.credential_key)
    }

    func bindBox(config: ServerConfig, key: String?) async throws -> String {
        do {
            let state: BoxBinding = try await hermes.sendJSONDecoding(
                config: config, path: Self.boxPath, method: "PUT", endpoint: "绑定云电脑",
                body: key.map { ["api_key": .string($0)] } ?? [:]
            )
            guard state.ready, (state.tool_count ?? 0) > 0 else {
                throw OneDayBridgeError.failed("Hermes 尚未确认云电脑工具可用。")
            }
            await BoxMCPClientFactory.reset()
            return state.credential_key
        } catch HermesError.unexpectedStatus(_, 404) {
            // A verified existing connection can satisfy a chat request on older Hermes.
            if key == nil {
                try await verifyBox(config: config)
                let state = try await boxBinding(config: config)
                return state.credential_key.isEmpty ? Self.boxEnvKey : state.credential_key
            }
            throw OneDayBridgeError.failed("请先更新此实例的 OneDay 后端，再保存或更换云电脑密钥。")
        } catch HermesError.unexpectedStatus(_, 409) {
            throw OneDayBridgeError.failed("云电脑连接配置已更改，或工具被停用。请在连接器中核对后重试。")
        } catch HermesError.unexpectedStatus(_, 502) {
            throw OneDayBridgeError.failed("Hermes 未能验证 Simular 的工具目录，请检查密钥和服务器网络。")
        }
    }

    private func verifyBox(config: ServerConfig) async throws {
        do {
            let state: BoxBinding = try await hermes.sendJSONDecoding(
                config: config, path: Self.boxPath + "/verify", method: "POST",
                endpoint: "验证云电脑工具", body: [:]
            )
            guard state.ready, (state.tool_count ?? 0) > 0 else {
                throw OneDayBridgeError.failed("Hermes 尚未发现云电脑工具。")
            }
        } catch HermesError.unexpectedStatus(_, 404) {
            let state = try await boxBinding(config: config)
            guard state.ready else { throw OneDayBridgeError.failed("请先在 Hermes 中绑定云电脑。") }
            let receipt = try await hermes.testMCPServer(config: config, name: Self.boxMCPName)
            guard receipt.succeeded, (receipt.toolCount ?? 0) > 0 else {
                throw OneDayBridgeError.failed("Hermes 未能读取云电脑工具目录。")
            }
        }
    }

    func submitCredential(
        config: ServerConfig, id: String, body: [String: JSONValue]
    ) async throws -> (ok: Bool, detail: String, connection: CompanionConnection?, pairing: ReverseNodePairing?) {
        var list = try await loadStoredConnections(config: config)
        guard let idx = list.firstIndex(where: { $0.id == id }) else {
            throw OneDayBridgeError.recordGone
        }
        var conn = list[idx]
        let nowISO = SharedFormatterPool.shared.formatISO8601()

        if conn.provider == "simular_box" {
            let apiKey = body["apiKey"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !apiKey.isEmpty else {
                return (false, "请填写有效的 Simular Box API 密钥。", conn, nil)
            }
            _ = try await bindBox(config: config, key: apiKey)
            let detail = "Hermes 已验证云电脑工具，新会话可以使用。"
            conn.configured = true
            conn.effective = "已连接"
            conn.lastVerify = .init(at: nowISO, ok: true, detail: detail)
            return (true, detail, conn, nil)
        } else {
            // VPS / NAT / Tailscale SSH 主机
            let host = body["host"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let port = body["port"]?.intValue ?? 22
            let username = body["username"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "root"
            let osType = body["osType"]?.stringValue ?? conn.meta?.osType ?? "linux"
            let authType = body["authType"]?.stringValue ?? "ssh_key"
            let privateKey = body["privateKey"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            let password = body["password"]?.stringValue

            guard !host.isEmpty, !username.isEmpty else {
                return (false, "请填写完整的主机地址与用户名。", conn, nil)
            }

            let root = try await workspaceRoot(config: config)
            let keyRelPath = "ssh/oneday_\(id)_ed25519"
            let keyFullPath = fullPath(root: root, relative: keyRelPath)

            if authType == "ssh_key", let privateKey, !privateKey.isEmpty {
                let normalized = privateKey.hasSuffix("\n") ? privateKey : privateKey + "\n"
                let dataURL = "data:text/plain;base64,\(Data(normalized.utf8).base64EncodedString())"
                try await hermes.uploadFile(
                    config: config,
                    path: keyFullPath,
                    dataURL: dataURL,
                    overwrite: true
                )
            } else if authType == "password", let password, !password.isEmpty {
                let envKey = Self.sshPasswordEnvKey(for: id)
                try? await hermes.setEnvVar(config: config, key: envKey, value: password)
            }

            // 同步写入 Hermes 原生 terminal.backend = "ssh" 配置
            try await applySSHTerminalConfig(
                config: config,
                host: host,
                port: port,
                username: username,
                keyPath: authType == "ssh_key" ? keyFullPath : nil
            )

            var meta = conn.meta ?? .init()
            meta.host = host
            meta.port = port
            meta.username = username
            meta.osType = osType
            meta.authType = authType
            conn.meta = meta
            conn.configured = true
            conn.effective = "已连接"
            let detail = "已同步至 Hermes 原生 SSH 终端后端（\(username)@\(host):\(port)）。"
            conn.lastVerify = .init(at: nowISO, ok: true, detail: detail)
            list[idx] = conn
            try await saveStoredConnections(config: config, connections: list)
            return (true, detail, conn, nil)
        }
    }

    /// 切换指定 SSH 主机为 Hermes 原生终端后端
    func activateSSHHost(config: ServerConfig, connection: CompanionConnection) async throws {
        guard let meta = connection.meta, let host = meta.host, !host.isEmpty else { return }
        let root = try await workspaceRoot(config: config)
        let keyFullPath = fullPath(root: root, relative: "ssh/oneday_\(connection.id)_ed25519")
        try await applySSHTerminalConfig(
            config: config,
            host: host,
            port: meta.port ?? 22,
            username: meta.username ?? "root",
            keyPath: meta.authType == "ssh_key" ? keyFullPath : nil
        )
    }

    private func applySSHTerminalConfig(
        config: ServerConfig, host: String, port: Int, username: String, keyPath: String?
    ) async throws {
        do {
            var raw = try await hermes.rawConfig(config: config)
            var term = raw["terminal"]?.objectValue ?? [:]
            term["backend"] = .string("ssh")
            term["ssh_host"] = .string(host)
            term["ssh_port"] = .number(Double(port))
            term["ssh_user"] = .string(username)
            if let keyPath, !keyPath.isEmpty {
                term["ssh_key"] = .string(keyPath)
            }
            raw["terminal"] = .object(term)
            try await hermes.updateConfig(config: config, newConfig: raw)
        } catch let err as HermesError {
            throw mapError(err)
        }
    }

    // MARK: - 本机 CryptoKit 生成 Ed25519 OpenSSH 密钥对（私钥上传 Hermes 工作区）

    func generateSSHKeypair(
        config: ServerConfig, id: String
    ) async throws -> SSHKeygenReceipt {
        let pair = Self.generateOpenSSHEd25519Keypair(comment: "oneday-\(id)@hermes")
        let root = try await workspaceRoot(config: config)
        let keyRelPath = "ssh/oneday_\(id)_ed25519"
        let keyFullPath = fullPath(root: root, relative: keyRelPath)
        let dataURL = "data:text/plain;base64,\(Data(pair.privateKeyPEM.utf8).base64EncodedString())"
        do {
            try await hermes.uploadFile(
                config: config,
                path: keyFullPath,
                dataURL: dataURL,
                overwrite: true
            )
        } catch let err as HermesError {
            throw mapError(err)
        }

        var list = try await loadStoredConnections(config: config)
        var updatedConn: CompanionConnection?
        if let idx = list.firstIndex(where: { $0.id == id }) {
            var meta = list[idx].meta ?? .init()
            meta.publicKey = pair.publicKeyLine
            meta.authType = "ssh_key"
            list[idx].meta = meta
            updatedConn = list[idx]
            try? await saveStoredConnections(config: config, connections: list)
        }

        let installCmd = "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '\(pair.publicKeyLine)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
        return SSHKeygenReceipt(
            publicKey: pair.publicKeyLine,
            installCommand: installCmd,
            connection: updatedConn
        )
    }

    // MARK: - 验活 / 断开 / 删除

    func verify(
        config: ServerConfig, id: String
    ) async throws -> (ok: Bool, detail: String, connection: CompanionConnection?) {
        var list = try await loadStoredConnections(config: config)
        guard let idx = list.firstIndex(where: { $0.id == id }) else {
            throw OneDayBridgeError.recordGone
        }
        var conn = list[idx]
        let nowISO = SharedFormatterPool.shared.formatISO8601()

        if conn.provider == "simular_box" {
            try await verifyBox(config: config)
            let detail = "Hermes 已验证云电脑工具目录。"
            conn.configured = true
            conn.effective = "已连接"
            conn.lastVerify = .init(at: nowISO, ok: true, detail: detail)
            return (true, detail, conn)
        } else {
            // 校验 Hermes 原生 /api/config 中 SSH 配置是否生效
            do {
                let raw = try await hermes.rawConfig(config: config)
                let term = raw["terminal"]?.objectValue
                let backend = term?["backend"]?.stringValue ?? "local"
                let sshHost = term?["ssh_host"]?.stringValue ?? ""
                let targetHost = conn.meta?.host ?? ""
                let ok = !targetHost.isEmpty
                let detail = (backend == "ssh" && sshHost == targetHost)
                    ? "Hermes 原生 SSH 终端已指向 \(sshHost)。"
                    : "主机参数已就绪（点击「设为中枢电脑」可将 Hermes 终端切换至此主机）。"
                conn.lastVerify = .init(at: nowISO, ok: ok, detail: detail)
                list[idx] = conn
                try? await saveStoredConnections(config: config, connections: list)
                return (ok, detail, conn)
            } catch let err as HermesError {
                throw mapError(err)
            }
        }
    }

    func disconnect(
        config: ServerConfig, id: String
    ) async throws -> CompanionConnection? {
        var list = try await loadStoredConnections(config: config)
        guard let idx = list.firstIndex(where: { $0.id == id }) else {
            throw OneDayBridgeError.recordGone
        }
        var conn = list[idx]
        let nowISO = SharedFormatterPool.shared.formatISO8601()

        if conn.provider == "simular_box" {
            do {
                try await hermes.sendJSON(config: config, path: Self.boxPath, method: "DELETE", endpoint: "断开云电脑")
            } catch HermesError.unexpectedStatus(_, 404) {
                throw OneDayBridgeError.failed("请更新 OneDay 后端，或在连接器中管理旧版绑定。")
            }
            await BoxMCPClientFactory.reset()
        } else {
            try? await hermes.deleteEnvVar(config: config, key: Self.sshPasswordEnvKey(for: id))
            // 若当前 Hermes terminal 正指向这台主机，切回 local
            if let host = conn.meta?.host,
               var raw = try? await hermes.rawConfig(config: config),
               var term = raw["terminal"]?.objectValue,
               term["backend"]?.stringValue == "ssh",
               term["ssh_host"]?.stringValue == host {
                term["backend"] = .string("local")
                raw["terminal"] = .object(term)
                try? await hermes.updateConfig(config: config, newConfig: raw)
            }
        }

        conn.configured = false
        conn.effective = nil
        conn.lastVerify = .init(at: nowISO, ok: false, detail: "已断开")
        list[idx] = conn
        try await saveStoredConnections(config: config, connections: list)
        return conn
    }

    func deleteConnection(config: ServerConfig, id: String) async throws {
        _ = try await disconnect(config: config, id: id)
        var list = try await loadStoredConnections(config: config)
        list.removeAll { $0.id == id }
        try await saveStoredConnections(config: config, connections: list)
    }

    private static func sshPasswordEnvKey(for id: String) -> String {
        let safe = id.uppercased().map { ($0.isLetter || $0.isNumber) ? $0 : "_" }
        return "ONEDAY_SSH_PASS_\(String(safe))"
    }

    // MARK: - OpenSSH Ed25519 密钥对编码器（纯本地 CryptoKit）

    private static func generateOpenSSHEd25519Keypair(
        comment: String
    ) -> (publicKeyLine: String, privateKeyPEM: String) {
        let privateKey = Curve25519.Signing.PrivateKey()
        let pubRaw = Data(privateKey.publicKey.rawRepresentation) // 32 bytes
        let seedRaw = Data(privateKey.rawRepresentation)          // 32 bytes
        let keyType = Data("ssh-ed25519".utf8)

        func sshString(_ d: Data) -> Data {
            var out = Data()
            var len = UInt32(d.count).bigEndian
            out.append(Data(bytes: &len, count: 4))
            out.append(d)
            return out
        }

        // OpenSSH public key blob
        var pubBlob = Data()
        pubBlob.append(sshString(keyType))
        pubBlob.append(sshString(pubRaw))
        let publicKeyLine = "ssh-ed25519 \(pubBlob.base64EncodedString()) \(comment)"

        // OpenSSH private key (openssh-key-v1, cipher=none, kdf=none)
        let checkInt = UInt32.random(in: 1...UInt32.max)
        var privBlock = Data()
        var checkBE = checkInt.bigEndian
        privBlock.append(Data(bytes: &checkBE, count: 4))
        privBlock.append(Data(bytes: &checkBE, count: 4))
        privBlock.append(sshString(keyType))
        privBlock.append(sshString(pubRaw))
        var combined = Data()
        combined.append(seedRaw)
        combined.append(pubRaw)
        privBlock.append(sshString(combined))
        privBlock.append(sshString(Data(comment.utf8)))
        var pad: UInt8 = 1
        while privBlock.count % 8 != 0 {
            privBlock.append(pad)
            pad &+= 1
        }

        var full = Data("openssh-key-v1\0".utf8)
        full.append(sshString(Data("none".utf8))) // ciphername
        full.append(sshString(Data("none".utf8))) // kdfname
        full.append(sshString(Data()))            // kdfoptions
        var numKeys = UInt32(1).bigEndian
        full.append(Data(bytes: &numKeys, count: 4))
        full.append(sshString(pubBlob))
        full.append(sshString(privBlock))

        let b64 = full.base64EncodedString()
        var pemLines = ["-----BEGIN OPENSSH PRIVATE KEY-----"]
        var idx = b64.startIndex
        while idx < b64.endIndex {
            let next = b64.index(idx, offsetBy: 70, limitedBy: b64.endIndex) ?? b64.endIndex
            pemLines.append(String(b64[idx..<next]))
            idx = next
        }
        pemLines.append("-----END OPENSSH PRIVATE KEY-----")
        let pem = pemLines.joined(separator: "\n") + "\n"
        return (publicKeyLine, pem)
    }
}
