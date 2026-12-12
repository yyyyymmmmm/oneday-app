import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// Native rendering for declarative card fences (phase 3
/// item 1): the same view serves live (closed streaming
/// part) and history (settled entry) because both feed it
/// CardFence.extract output. No JS, no WebView; unknown
/// data shapes degrade to readable key/value lines, never
/// raw JSON. A file card carrying delivery_id resolves
/// through the registered-delivery catalog item.
struct CardFenceStack: View {
    let cards: [CardFence]
    var onOpenImage: ((BridgeDelivery) -> Void)? = nil
    var onOpenFile: ((BridgeDelivery) -> Void)? = nil
    var onOpenURL: ((URL) -> Void)? = nil
    var onPreviewFile: ((URL, String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            ForEach(cards) { card in
                CardFenceView(
                    card: card,
                    onOpenImage: onOpenImage,
                    onOpenFile: onOpenFile,
                    onOpenURL: onOpenURL,
                    onPreviewFile: onPreviewFile
                )
            }
        }
    }
}

/// Both detached row measurement and the UI consume the same immutable content.
/// Keeping this out of View also keeps compactMap closures off the main actor.
nonisolated enum CardFenceLayout {
    /// Row-height estimate shared by history composer and
    /// live rows; delivery files use the catalog item
    /// height at the call site when known.
    static func estimatedHeight(for card: CardFence) -> CGFloat {
        let lines = bodyLines(for: card).count
        return 56 + CGFloat(min(lines, 8)) * 20
    }

    static func bodyLines(for card: CardFence) -> [String] {
        let data = (try? JSONSerialization.jsonObject(
            with: Data(card.dataJSON.utf8))) as? [String: Any] ?? [:]
        if let items = data["items"] as? [Any] {
            return items.compactMap { item in
                if let text = item as? String { return text }
                if let dict = item as? [String: Any] {
                    let title = dict["title"] as? String
                        ?? dict["name"] as? String
                        ?? dict["text"] as? String
                    let detail = dict["detail"] as? String
                        ?? dict["subtitle"] as? String
                    return [title, detail]
                        .compactMap { $0 }.joined(separator: " · ")
                        .nilIfEmpty
                }
                return nil
            }
        }
        let skip: Set<String> = ["delivery_id", "url"]
        return data.keys.sorted().compactMap { key in
            guard !skip.contains(key) else { return nil }
            let value = data[key]
            if key == "title", let title = value as? String,
               title.trimmingCharacters(in: .whitespacesAndNewlines) == card.title { return nil }
            if let text = value as? String, !text.isEmpty {
                return "\(key)：\(text)"
            }
            if let number = value as? NSNumber {
                return "\(key)：\(number.stringValue)"
            }
            return nil
        }
    }
}

struct CardFenceView: View {
    let card: CardFence
    var onOpenImage: ((BridgeDelivery) -> Void)? = nil
    var onOpenFile: ((BridgeDelivery) -> Void)? = nil
    var onOpenURL: ((URL) -> Void)? = nil
    var onPreviewFile: ((URL, String) -> Void)? = nil

    private var data: [String: Any] {
        (try? JSONSerialization.jsonObject(
            with: Data(card.dataJSON.utf8))) as? [String: Any] ?? [:]
    }

    private var deliveryID: String? {
        data["delivery_id"] as? String
    }

    private var iconName: String {
        switch card.kind {
        case "file": return "doc"
        case "list": return "list.bullet"
        case "map": return "map"
        case "schedule": return "calendar"
        case "letter": return "envelope"
        case "image_pick": return "photo.on.rectangle"
        case "product": return "bag"
        case "hotel": return "bed.double"
        case "flight": return "airplane"
        default: return "rectangle.on.rectangle"
        }
    }

    var body: some View {
        if card.kind == "file", let deliveryID,
           let onOpenImage, let onOpenFile {
            AssistantDeliveryItem(
                id: deliveryID,
                onOpenImage: onOpenImage,
                onOpenFile: onOpenFile,
                onPreviewFile: onPreviewFile
            )
        } else {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                HStack(spacing: OneDayMetrics.spacingS) {
                    Image(systemName: iconName)
                        .foregroundStyle(DesignTokens.accent)
                    Text(card.title ?? card.kind)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                ForEach(
                    Array(CardFenceLayout.bodyLines(for: card).prefix(8).enumerated()),
                    id: \.offset
                ) { _, line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let urlText = data["url"] as? String,
                   let url = URL(string: urlText),
                   url.scheme == "https" || url.scheme == "http" {
                    Button(L10n.string("打开链接")) {
                        onOpenURL?(url)
                    }
                    .font(.footnote.weight(.medium))
                }
            }
            .padding(OneDayMetrics.spacingSM)
            .frame(maxWidth: 360, alignment: .leading)
            .background(
                DesignTokens.cardSurface,
                in: RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard)
            )
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat.hodieCard.\(card.kind)")
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
