import Foundation
import OneDayCore

/// 当前电脑由 Hermes 档案决定。App 本地的其他账号或服务器无权选中此档案的电脑。
enum HubActiveComputer {
    static let nativeHostID = "__hermes_native_host__"

    struct Selection: Codable, Equatable, Sendable {
        let version: Int
        let selected_id: String

        init(_ id: String) {
            version = 1
            selected_id = id
        }
    }

    static func isSSH(_ item: ComputerConnection) -> Bool {
        item.isCloudComputer && ["vps_ssh", "vps_agent"].contains(item.provider)
            && item.id.hasPrefix(item.provider + "-")
            && item.id.range(of: #"\Avps_(ssh|agent)-[A-Za-z0-9_-]{1,80}\z"#, options: .regularExpression) != nil
    }

    static func validTarget(host: String, port: Int, user: String) -> Bool {
        (1...65535).contains(port)
            && host.range(of: #"\A[A-Za-z0-9:][A-Za-z0-9._:-]{0,252}\z"#, options: .regularExpression) != nil
            && user.range(of: #"\A[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}\z"#, options: .regularExpression) != nil
    }

    static func validKeyPath(_ path: String, home: String, id: String) -> Bool {
        let prefix = home + "/vault/.ssh/hodie-v1/" + id + ".key."
        return path.hasPrefix(prefix) && path.dropFirst(prefix.count).count == 64
            && path.suffix(64).allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// 只写这五个字段。Hermes 的 PUT 使用深合并，省略 ssh_key 会沿用上一台的密钥。
    struct Terminal: Equatable, Sendable {
        let backend: String
        let host: String
        let user: String
        let port: Int
        let key: String

        init(_ raw: [String: JSONValue]) {
            backend = raw["backend"]?.stringValue ?? "local"
            host = raw["ssh_host"]?.stringValue ?? ""
            user = raw["ssh_user"]?.stringValue ?? ""
            port = raw["ssh_port"]?.intValue ?? Int(raw["ssh_port"]?.stringValue ?? "") ?? 22
            key = raw["ssh_key"]?.stringValue ?? ""
        }

        init?(_ computer: ComputerConnection, keyPath: String, home: String) {
            guard HubActiveComputer.isSSH(computer), computer.configured == true,
                  let meta = computer.meta, meta.authType == "ssh_key",
                  let host = meta.host, let user = meta.username, let port = meta.port,
                  HubActiveComputer.validTarget(host: host, port: port, user: user),
                  HubActiveComputer.validKeyPath(keyPath, home: home, id: computer.id) else { return nil }
            backend = "ssh"
            self.host = host
            self.user = user
            self.port = port
            key = keyPath
        }

        static let local = Self([:])

        var patch: [String: JSONValue] {
            ["backend": .string(backend), "ssh_host": .string(host), "ssh_port": .number(Double(port)),
             "ssh_user": .string(user), "ssh_key": .string(key)]
        }

        func belongs(to item: ComputerConnection, home: String) -> Bool {
            guard HubActiveComputer.isSSH(item), backend == "ssh" else { return false }
            if HubActiveComputer.validKeyPath(key, home: home, id: item.id) { return true }
            // 旧版本只认完全匹配的旧文件与主机。不能仅凭同一个 IP 断开其他账号。
            let old = "ssh/oneday_\(item.id)_ed25519"
            return [home + "/" + old, home + "/workspace/" + old].contains(key)
                && host == item.meta?.host && user == item.meta?.username && port == item.meta?.port
        }
    }

    static func isNativeHost(_ preferredID: String) -> Bool {
        preferredID.isEmpty || preferredID == nativeHostID
    }

    /// 从已登记列表里解析当前外部主机（若显式选中内置宿主机则返回 nil）
    static func resolve(
        preferredID: String,
        from computers: [ComputerConnection]
    ) -> ComputerConnection? {
        guard !isNativeHost(preferredID), !computers.isEmpty else { return nil }
        if let match = computers.first(where: { $0.id == preferredID }) {
            return match
        }
        return nil
    }

    static func supportsDesktopTakeover(_ computer: ComputerConnection) -> Bool {
        computer.provider == "simular_box"
    }
}
