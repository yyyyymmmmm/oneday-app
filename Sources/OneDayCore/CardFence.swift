import Foundation

/// Declarative static card fence (phase 3 item 1, D4).
/// A card travels inside the reply text as a fenced block so it
/// persists with history and renders identically live and on
/// read-back; the plugin validates before emission and the
/// client re-validates here before rendering. Documents require
/// an explicit user action. Options still go through clarify.
public struct CardFence: Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var title: String?
    /// Canonical JSON of the card's data object.
    public var dataJSON: String

    /// Registered-delivery id for file cards, if present.
    public var deliveryID: String? {
        guard kind == "file",
              let root = try? JSONSerialization.jsonObject(
                  with: Data(dataJSON.utf8)) as? [String: Any]
        else { return nil }
        return root["delivery_id"] as? String
    }

    public static let documentKinds: Set<String> = ["connect", "html", "html_ref"]
    public static let allowedKinds: Set<String> = Set([
        "file", "list", "map", "schedule", "letter", "image_pick",
        "product", "hotel", "flight",
    ]).union(documentKinds)
    public static let maxBytes = 64 * 1024

    public static func validate(
        id: String, kind: String, data: [String: Any]
    ) -> Bool {
        guard !id.isEmpty, id.count <= 128,
              allowedKinds.contains(kind),
              JSONSerialization.isValidJSONObject(data),
              let encoded = try? JSONSerialization.data(
                  withJSONObject: data, options: [.withoutEscapingSlashes]),
              encoded.count <= maxBytes
        else { return false }
        if documentKinds.contains(kind) {
            return CardFenceDocument(kind: kind, data: data) != nil
        }
        return !containsUnsafeURL(data)
    }

    private static func containsUnsafeURL(_ value: Any) -> Bool {
        switch value {
        case let text as String:
            let lower = text.lowercased()
            return lower.hasPrefix("javascript:")
                || lower.hasPrefix("data:text/html")
        case let dict as [String: Any]:
            return dict.values.contains(where: containsUnsafeURL)
        case let list as [Any]:
            return list.contains(where: containsUnsafeURL)
        default:
            return false
        }
    }

    /// Extract every valid fence from reply text, de-duplicated
    /// by card id (first wins), plus the text with valid fences
    /// removed. Invalid fences stay as plain text (degrade, never
    /// render), matching the old-history downgrade rule.
    public static func extract(
        from text: String
    ) -> (cards: [CardFence], strippedText: String) {
        var cards: [CardFence] = []
        var seen: Set<String> = []
        var out: [String] = []
        let lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            guard lines[i].trimmingCharacters(in: .whitespaces)
                    == "```oneday-card" else {
                out.append(lines[i]); i += 1; continue
            }
            var j = i + 1
            var body: [String] = []
            while j < lines.count,
                  lines[j].trimmingCharacters(in: .whitespaces)
                      != "```" {
                body.append(lines[j]); j += 1
            }
            guard j < lines.count,
                  let card = parse(body.joined(separator: "\n"))
            else {
                out.append(lines[i]); i += 1; continue
            }
            if !seen.contains(card.id) {
                seen.insert(card.id); cards.append(card)
            }
            i = j + 1
        }
        return (cards, out.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Produce fence text (client-side synthesis for structured
    /// attachments, e.g. history import): same wire shape the
    /// plugin emits, so live/history render one path.
    public static func makeText(
        id: String, kind: String, title: String?,
        data: [String: Any]
    ) -> String? {
        guard validate(id: id, kind: kind, data: data),
              !documentKinds.contains(kind) || CardFenceDocument.acceptsTitle(title) else {
            return nil
        }
        var root: [String: Any] = [
            "id": id, "kind": kind, "data": data,
        ]
        if let title { root["title"] = title }
        guard let encoded = try? JSONSerialization.data(
            withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes]),
              encoded.count <= maxBytes
        else { return nil }
        return "```oneday-card\n"
            + String(decoding: encoded, as: UTF8.self)
            + "\n```"
    }

    /// File-delivery fence for a registered delivery: the
    /// structured replacement for the retired [[deliver:]]
    /// marker. Rendering resolves delivery_id via the catalog.
    public static func fileDeliveryText(
        deliveryID: String, name: String, path: String
    ) -> String? {
        makeText(
            id: "file-\(deliveryID)", kind: "file", title: name,
            data: [
                "delivery_id": deliveryID,
                "name": name, "path": path,
            ])
    }

    public static func parse(_ json: String) -> CardFence? {
        guard json.utf8.count <= maxBytes,
              let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data)
                  as? [String: Any],
              let id = root["id"] as? String,
              let kind = root["kind"] as? String,
              let payload = root["data"] as? [String: Any],
              !documentKinds.contains(kind) || CardFenceDocument.acceptsTitle(root["title"]),
              validate(id: id, kind: kind, data: payload),
              let encoded = try? JSONSerialization.data(
                  withJSONObject: payload,
                  options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        // The tool also accepts a title in data. Prefer the envelope when both exist.
        let title = [root["title"], payload["title"]]
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return CardFence(
            id: id, kind: kind, title: title,
            dataJSON: String(decoding: encoded, as: UTF8.self))
    }
}
