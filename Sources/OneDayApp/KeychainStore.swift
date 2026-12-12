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
    /// Hermes 本体密码会话 AT/RT（JSON）；新服模式
    /// 下替代 api.key，断开连接一并清除。
    static let passwordSession = "auth.passwordSession"
    static let all = [baseURL, username, password, apiKey, passwordSession]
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

/// Keychain 封装（#20 真切流至 KeychainAccess 4.2.2，保持原 Service/Account 键名无感继承老登录态）。
/// 服务器地址、面板账号密码、API 密钥只许存这里，不进
/// UserDefaults / SwiftData / 文件（沿礼记凭据纪律）。
enum KeychainStore {
    private static let service = "site.didichou.oneday"

    #if canImport(KeychainAccess)
    private static var keychain: Keychain {
        // HQ 口径：显式 AfterFirstUnlockThisDeviceOnly
        // ——锁屏后首次解锁起可读（回前台/推送唤起
        // 不误判未登录），不随备份迁移到新设备。
        Keychain(service: service)
            .accessibility(.afterFirstUnlockThisDeviceOnly)
    }
    #endif

    /// 读结果三分（抄 HQ unavailable 档）：无记录
    /// 与读不到（锁屏未首次解锁等）不许混为一谈
    /// ——后者踢回连接页就是「切后台重登录」观感。
    enum ReadResult: Equatable {
        case found(String)
        case notFound
        case unavailable
    }

    static func readResult(account: String) -> ReadResult {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(
            query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                  let text = String(data: data, encoding: .utf8)
            else { return .unavailable }
            return .found(text)
        case errSecItemNotFound:
            return .notFound
        default:
            return .unavailable
        }
    }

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
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String:
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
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
