import Foundation
import OneDayCore
import Security
#if canImport(KeychainAccess)
import KeychainAccess
#endif

/// 凭据键名：连接页写入、AppState 读取，键名集中在此一处。
enum CredentialKey {
    static let baseURL = "server.baseURL"
    /// 登录账号：密码登录成功时写入，重连/重登时回显；
    /// 密钥登录不涉账号、不写本键；断开连接随三件套一并清除
    static let username = "auth.username"
    static let password = "auth.password"
    static let apiKey = "api.key"
    /// #1 短时票据对（JSON 编码的 ShortLivedTokenPair）：
    /// 含 24h access_token 与 30d 滑动 refresh_token，随
    /// 断开连接一并清除（纳入 all）
    static let shortLivedTokenPair = "auth.shortLivedTokenPair"
    /// Hermes 本体密码会话 AT/RT（JSON）；新服模式
    /// 下替代 api.key，断开连接一并清除。
    static let passwordSession = "auth.passwordSession"
    /// 旧桥共用钥的发放键（0.5.0–0.32.1 历史）：设置页
    /// 「桥钥匙」曾写入本键。0.33.1 起无人再写，
    /// BridgeCredential 仍把它作兜底读（api.key 与 AT
    /// 皆无时）；存量值不删（回滚 0.32.1 时仍可用），
    /// 不并入 all（断开连接不清它，生命周期独立）
    static let writeGateKey = "writegate.key"

    static let all = [baseURL, username, password, apiKey, shortLivedTokenPair, passwordSession]
}

/// 身份键名（根治版包 1，DESIGN §330）：主线钦定身
/// 份键（主线线程/服务端会话 id＋链接确认位）自
/// UserDefaults 迁 Keychain 与凭据同级，键名集中在
/// 此一处（SessionLedger 经 IdentityValueStore 读写）。
/// 不并入 CredentialKey.all：断开连接不清身份——重
/// 连同一台服务器还要认得出主线；旧 UserDefaults 键
/// （sideChats.main*）留作一版双轨镜像保回滚（与归
/// 档列同口径，停写归下一大版本）。
enum IdentityKey {
    static let mainThreadID = "identity.mainThreadID"
    static let mainServerSessionID = "identity.mainServerSessionID"
    static let mainServerConfirmed = "identity.mainServerConfirmed"
    static let mainServerSeeded = "identity.mainServerSeeded"
}

/// 桥客户端统一取钥（0.33.1→鉴权收敛一期）：用户
/// 只持一把 Hermes 登录密钥——桥请求优先以聊天同一
/// 份 api.key 作 Bearer（鉴权收敛：服务端桥面同时接
/// 受 Hermes 会话令牌与独立桥钥），nginx 入口校验通
/// 过后在服务器内部换成各桥自己的服务钥（分权是服
/// 务器内部的事、用户无感）。0.32.1 的 BridgeKey-
/// Store 五分项读取与旧共用钥回退自此整件退役。
enum BridgeCredential {
    static func read() -> String? {
        // 优先：Hermes 会话令牌（api.key，登录后即持有）
        if let hermesKey = WriteGateKeyStatus.sanitizedForStorage(
            KeychainStore.read(account: CredentialKey.apiKey)
        ), !hermesKey.isEmpty {
            return hermesKey
        }
        // 新本体密码会话：无 api.key 时 AT 直授权桥面
        if let session = KeychainStore.readPasswordSession(),
           !session.accessToken.isEmpty {
            return session.accessToken
        }
        // 兜底：独立桥钥（writegate.key，过渡期存量/服务间内部使用）
        return WriteGateKeyStatus.sanitizedForStorage(
            KeychainStore.read(account: CredentialKey.writeGateKey)
        )
    }
}

/// 退役桥钥残项清理（0.33.1）：启动时把 0.32.1 写进
/// Keychain 的五条 bridge.key.* 删净。删除面由
/// OneDayCore.RetiredBridgeKeyAccounts 钉死——只删本
/// App 自己写过的这组键，登录凭据与 writegate.key
/// 存量一概不动。幂等：键已不在时 SecItemDelete 无害。
enum RetiredBridgeKeyCleanup {
    static func purge() {
        for account in RetiredBridgeKeyAccounts.accounts {
            KeychainStore.delete(account: account)
        }
    }
}

/// Keychain 封装（#20 真切流至 KeychainAccess 4.2.2，保持原 Service/Account 键名无感继承老登录态）。
/// 服务器地址、面板账号密码、API 密钥只许存这里，不进
/// UserDefaults / SwiftData / 文件（沿礼记凭据纪律）。
enum KeychainStore {
    private static let service = "site.didichou.oneday"

    #if canImport(KeychainAccess)
    private static var keychain: Keychain {
        Keychain(service: service)
    }
    #endif

    static func save(_ value: String, account: String) {
        #if canImport(KeychainAccess)
        do {
            try keychain.set(value, key: account)
        } catch {
            print("[KeychainStore] save failed for account (error: \(error))")
        }
        #else
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            if addStatus != errSecSuccess {
                print("[KeychainStore] save failed: SecItemAdd returned \(addStatus)")
            }
        } else if status != errSecSuccess {
            print("[KeychainStore] save failed: SecItemUpdate returned \(status)")
        }
        #endif
    }

    static func read(account: String) -> String? {
        #if canImport(KeychainAccess)
        do {
            return try keychain.getString(account)
        } catch {
            print("[KeychainStore] read failed for account (error: \(error))")
            return nil
        }
        #else
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status != errSecItemNotFound {
                print("[KeychainStore] read failed: SecItemCopyMatching returned \(status)")
            }
            return nil
        }
        return String(data: data, encoding: .utf8)
        #endif
    }

    static func delete(account: String) {
        #if canImport(KeychainAccess)
        do {
            try keychain.remove(account)
        } catch {
            print("[KeychainStore] delete failed for account (error: \(error))")
        }
        #else
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            print("[KeychainStore] delete failed: SecItemDelete returned \(status)")
        }
        #endif
    }

    static func clearAll() {
        for account in CredentialKey.all {
            delete(account: account)
        }
    }

    static func saveShortLivedTokenPair(_ pair: ShortLivedTokenPair) {
        guard let data = try? JSONEncoder().encode(pair),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        save(text, account: CredentialKey.shortLivedTokenPair)
    }

    static func readShortLivedTokenPair() -> ShortLivedTokenPair? {
        guard let text = read(account: CredentialKey.shortLivedTokenPair),
              let data = text.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(ShortLivedTokenPair.self, from: data)
    }

    static func deleteShortLivedTokenPair() {
        delete(account: CredentialKey.shortLivedTokenPair)
    }

    static func savePasswordSession(_ tokens: PasswordSessionTokens) {
        guard let data = try? JSONEncoder().encode(tokens),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        save(text, account: CredentialKey.passwordSession)
    }

    static func readPasswordSession() -> PasswordSessionTokens? {
        guard let text = read(account: CredentialKey.passwordSession),
              let data = text.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(
            PasswordSessionTokens.self, from: data
        )
    }

    static func deletePasswordSession() {
        delete(account: CredentialKey.passwordSession)
    }
}
