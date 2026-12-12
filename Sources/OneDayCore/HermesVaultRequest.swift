import Foundation

/// Only an authenticated gateway server request can create this value.
/// The payload carries display metadata only. Never put the answer in this type.
public struct HermesVaultRequest: Identifiable, Equatable, Sendable {
    public let id: String
    public let sessionID: String
    public let method: String
    public let site: String?
    public let origin: String?
    public let hint: String?
    public let displayName: String?
    public let backend: String?

    public static let methods: Set<String> = ["vault.unlock_prompt", "vault.save_login", "vault.code"]

    public init?(frame: [String: Any]) {
        guard let method = frame["method"] as? String, Self.methods.contains(method),
              let id = frame["id"] as? String, id.hasPrefix("srq-"), (5...128).contains(id.utf8.count),
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 95 }),
              frame["result"] == nil, frame["error"] == nil,
              let params = frame["params"] as? [String: Any], params["owner"] == nil,
              let sid = params["session_id"] as? String, !sid.isEmpty, sid.utf8.count <= 512
        else { return nil }
        func label(_ key: String) -> String? {
            guard let value = params[key] as? String, !value.isEmpty, value.utf8.count <= 512,
                  value.trimmingCharacters(in: .whitespacesAndNewlines) == value,
                  value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0)
                      && !$0.properties.isBidiControl && !CharacterSet.newlines.contains($0) })
            else { return nil }
            return value
        }
        self.id = id
        self.method = method
        sessionID = sid
        site = label("site")
        origin = label("origin")
        backend = label("backend")
        displayName = label("display_name")
        hint = label("hint")
        switch method {
        case "vault.save_login":
            guard let origin, let site,
                  let parts = URLComponents(string: origin),
                  parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
                  parts.user == nil, parts.password == nil, parts.query == nil,
                  parts.fragment == nil, parts.path.isEmpty || parts.path == "/",
                  !origin.contains("\\"), !origin.contains("%"),
                  (host + (parts.port.map { ":\($0)" } ?? "")).lowercased() == site.lowercased()
            else { return nil }
        case "vault.unlock_prompt":
            guard backend != nil, displayName != nil else { return nil }
        case "vault.code":
            guard site != nil else { return nil }
        default:
            return nil
        }
    }
}
