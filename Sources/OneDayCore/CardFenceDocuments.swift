import CryptoKit
import Foundation

/// A connection describes an external destination, never a completed grant.
/// A document contains either source text or an immutable catalog digest.
public enum CardFenceDocument: Equatable, Sendable {
    public struct Connection: Equatable, Sendable {
        public let service: String
        public let permissionSummary: String
        public let host: String
        public let url: URL
    }

    case connect(Connection)
    case html(String)
    case htmlReference(String)

    public static let maxReferenceBytes = 1_048_576

    static func acceptsTitle(_ value: Any?) -> Bool {
        value == nil || label(value, limit: 128) != nil
    }

    init?(kind: String, data: [String: Any]) {
        let keys = Set(data.keys).subtracting(["title"])
        guard Self.acceptsTitle(data["title"]) else { return nil }
        switch kind {
        case "connect":
            guard keys == ["service", "permission_summary", "auth_url"],
                  let service = Self.label(data["service"], limit: 80),
                  let summary = Self.label(data["permission_summary"], limit: 500),
                  let raw = data["auth_url"] as? String,
                  let url = Self.authorizationURL(raw), let host = url.host?.lowercased()
            else { return nil }
            self = .connect(.init(service: service, permissionSummary: summary, host: host, url: url))
        case "html":
            guard keys == ["html"], let html = data["html"] as? String,
                  Self.acceptsHTML(html, byteLimit: CardFence.maxBytes)
            else { return nil }
            self = .html(html)
        case "html_ref":
            guard keys == ["delivery_id"], let digest = data["delivery_id"] as? String,
                  Self.isCatalogID(digest)
            else { return nil }
            self = .htmlReference(digest)
        default:
            return nil
        }
    }

    private static func label(_ value: Any?, limit: Int) -> String? {
        guard let value = value as? String else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.unicodeScalars.count <= limit,
              text.rangeOfCharacter(from: .controlCharacters) == nil,
              text.rangeOfCharacter(from: .newlines) == nil,
              !text.contains("<"), !text.contains(">") else { return nil }
        return text
    }

    private static func authorizationURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 2_048, raw.lowercased().hasPrefix("https://"),
              raw.utf8.allSatisfy({ (33...126).contains($0) }), !raw.contains("\\"),
              let parts = URLComponents(string: raw, encodingInvalidCharacters: false),
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), host.utf8.count <= 253,
              let url = parts.url, url.host?.lowercased() == host else { return nil }
        // Compare the literal authority as well as the parsed host. This excludes
        // percent-encoded delimiters, invisible userinfo and alternate port spellings.
        let authority = raw.dropFirst(8).prefix { !"/?#".contains($0) }.lowercased()
        guard authority == host || authority == host + ":443" else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let suffix = labels.last,
              suffix.count >= 2, suffix.allSatisfy(\.isLetter),
              !["localhost", "local", "internal", "lan", "home", "invalid", "onion"].contains(String(suffix)),
              labels.allSatisfy({ label in
                  (1...63).contains(label.count) && label.first != "-" && label.last != "-"
                      && !label.hasPrefix("xn--")
                      && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              })
        else { return nil }
        for item in parts.queryItems ?? [] {
            let name = item.name.lowercased().replacingOccurrences(of: "-", with: "_")
            if ["pass", "secret", "token", "api_key", "apikey", "access_key", "credential"]
                .contains(where: { name.contains($0) }) { return nil }
            if ["redirect_uri", "redirect_url", "return_url", "next"].contains(name),
               let destination = item.value, !destination.lowercased().hasPrefix("https://") { return nil }
        }
        return url
    }

    private static func isCatalogID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    // An early rejection for active markup. The renderer independently enforces
    // a nonpersistent origin, disabled scripting, blocked resources and navigation.
    private static let activeMarkup = try? NSRegularExpression(
        pattern: #"<\s*/?\s*(?:script|form|input|textarea|button|select|option|iframe|frame|frameset|object|embed|applet|base|link|portal|audio|video|source|foreignObject)\b|<meta\b[^<>]*\bhttp-equiv\b|\b(?:on[a-z][a-z0-9:_-]*\s*=|contenteditable\b|autofocus\b|formaction\s*=)|(?:javascript|vbscript)\s*:|data\s*:\s*text/html|@import\b"#,
        options: .caseInsensitive
    )

    private static func acceptsHTML(_ html: String, byteLimit: Int) -> Bool {
        guard html.utf8.count <= byteLimit, !html.contains("\0"),
              !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let activeMarkup else { return false }
        return activeMarkup.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) == nil
    }

    /// The reference card never provides a file path or a network location.
    /// Only the signed-in dashboard may supply the catalog download ticket.
    public static func downloadURL(for part: FilePart, id: String, config: ServerConfig) -> URL? {
        let endpoint = HodiePluginRoutes.fileDownload.path
        guard isCatalogID(id), part.isCatalogFile, part.fileID == id, part.sha256 == id,
              let size = part.fileSize, (1...Int64(maxReferenceBytes)).contains(size),
              ["html", "htm"].contains(part.fileExtension),
              !part.fileName.contains("/"), !part.fileName.contains("\\"),
              let ticket = part.downloadURL, part.isFirstPartyTicketURL,
              ticket.scheme == nil, ticket.host == nil, ticket.fragment == nil,
              let components = URLComponents(url: ticket, resolvingAgainstBaseURL: false),
              components.percentEncodedPath == endpoint,
              let query = components.queryItems, query.count == 2,
              query.first(where: { $0.name == "ticket" })?.value == id,
              let path = query.first(where: { $0.name == "path" })?.value,
              !path.contains("\\"), !path.contains("\0"),
              path.split(separator: "/", omittingEmptySubsequences: false)
                  .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              (path as NSString).lastPathComponent == part.fileName,
              let url = part.resolvedDownloadURL(using: config),
              url.scheme == "https" || url.scheme == "http",
              url.user == nil, url.password == nil, url.host != nil
        else { return nil }
        return url
    }

    public static func verifiedHTML(_ bytes: Data, id: String, declaredSize: Int64) -> String? {
        guard isCatalogID(id), bytes.count == declaredSize, bytes.count <= maxReferenceBytes,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == id,
              let html = String(data: bytes, encoding: .utf8),
              acceptsHTML(html, byteLimit: maxReferenceBytes) else { return nil }
        return html
    }
}

extension CardFence {
    public var document: CardFenceDocument? {
        guard Self.documentKinds.contains(kind), CardFenceDocument.acceptsTitle(title),
              dataJSON.utf8.count <= Self.maxBytes,
              let data = try? JSONSerialization.jsonObject(with: Data(dataJSON.utf8)) as? [String: Any]
        else { return nil }
        return CardFenceDocument(kind: kind, data: data)
    }
}
