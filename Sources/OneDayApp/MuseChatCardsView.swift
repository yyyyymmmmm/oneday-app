import MapKit
import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 仅使用已解码的声明式展示数据。选择项只交给编辑器，发送由用户确认。
struct HodieNativeCard: View {
    let payload: ChatCardPayload
    let fence: CardFence
    let onOpenURL: (URL) -> Void
    var onChoose: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            switch payload {
            case .list(let card):
                ChatListCardView(card: card, onChoose: onChoose, onOpenURL: onOpenURL)
            case .schedule(let card):
                ChatScheduleCardView(card: card)
            case .letter(let card):
                ChatLetterCardView(card: card)
            case .map(let card):
                if card.fallbackRows.isEmpty { heading }
                if !card.places.isEmpty { ChatMapCardView(card: card).id(card.id) }
                if !card.fallbackRows.isEmpty {
                    descriptionCard(card.fallbackRows, symbol: "map", title: L10n.string("地点"))
                }
            case .imagePick(let card):
                if card.fallbackRows.isEmpty { heading }
                if !card.imageURLs.isEmpty {
                    ChatImagePickCardView(card: card, onChoose: onChoose, onOpenURL: onOpenURL)
                        .id(card.imageURLs)
                }
                if !card.fallbackRows.isEmpty {
                    descriptionCard(card.fallbackRows, symbol: "photo.on.rectangle", title: L10n.string("图片"))
                }
            case .product(let card):
                heading
                ChatProductCardView(card: card, onOpenURL: onOpenURL)
            case .cart(let card):
                ChatCartCardView(card: card, title: fence.title, onOpenURL: onOpenURL)
            case .hotel(let card):
                ChatHotelCardView(card: card)
            case .flight(let card):
                ChatFlightCardView(card: card, onChoose: onChoose)
            }
            if let url = additionalURL {
                Button {
                    onOpenURL(url)
                } label: {
                    Label("打开链接", systemImage: "arrow.up.right")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(DesignTokens.accent)
                        .frame(minHeight: OneDayMetrics.minTapTarget)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text(url.host ?? ""))
            }
        }
    }

    @ViewBuilder
    private var heading: some View {
        if let title = fence.title, !title.isEmpty {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText)
                .accessibilityAddTraits(.isHeader)
        }
    }

    /// 无坐标或图片资源时仍保留地点、选项与顺序，不补造地图或缩略图。
    private func descriptionCard(_ rows: [ChatListRow], symbol: String, title: String) -> some View {
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 10) {
                Label(fence.title.flatMap { $0.isEmpty ? nil : $0 } ?? title, systemImage: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.title).font(.subheadline)
                            if let subtitle = row.subtitle, !subtitle.isEmpty {
                                Text(subtitle).font(.caption).foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }

    private var additionalURL: URL? {
        guard let data = (try? JSONSerialization.jsonObject(with: Data(fence.dataJSON.utf8))) as? [String: Any],
              let url = CardFence.nativeURL(data["url"] as? String) else { return nil }
        switch payload {
        case .list(let card) where card.rows.contains(where: { $0.kind == .link && CardFence.nativeURL($0.url) == url }):
            return nil
        case .product(let card) where card.items.contains(where: { CardFence.nativeURL($0.productURL) == url }):
            return nil
        case .cart(let card) where CardFence.nativeURL(card.checkoutURL) == url:
            return nil
        default:
            return url
        }
    }
}

private enum NativeCardURL {
    /// 缩略图只接受 HTTPS 域名。明确的 .local、localhost 和 IP 地址不自动加载。
    static func thumbnail(_ raw: String?) -> URL? {
        guard let url = CardFence.nativeURL(raw), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), host.contains("."), !host.contains(":"),
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              host.last?.isLetter == true else { return nil }
        return url
    }
}

// MARK: - 共享卡面

private struct MuseCardChrome<Content: View>: View {
    var corner: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .foregroundStyle(DesignTokens.primaryText)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .background(
                DesignTokens.pageBackground,
                in: RoundedRectangle(cornerRadius: corner, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(DesignTokens.separator, lineWidth: 0.5)
            }
    }
}

private struct MusePrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(DesignTokens.onAccent)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 36)
                .background(DesignTokens.accent, in: Capsule())
                .frame(minHeight: OneDayMetrics.minTapTarget)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 列表卡

struct ChatListCardView: View {
    let card: ChatListCard
    let onChoose: ((String) -> Void)?
    let onOpenURL: (URL) -> Void

    var body: some View {
        MuseCardChrome(corner: 12) {
            VStack(alignment: .leading, spacing: 0) {
                if !card.title.isEmpty {
                    Text(card.title)
                        .accessibilityIdentifier("chat.hodieCard.list.title")
                        .accessibilityAddTraits(.isHeader)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 8)
                    Rectangle().fill(DesignTokens.separator).frame(height: 0.5)
                }
                ForEach(Array(card.rows.enumerated()), id: \.offset) { index, row in
                    rowView(row, index: index)
                    if index < card.rows.count - 1 {
                        Rectangle()
                            .fill(DesignTokens.separator)
                            .frame(height: 0.5)
                            .padding(.leading, 14)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: ChatListRow, index: Int) -> some View {
        switch row.kind {
        case .link where CardFence.nativeURL(row.url) != nil:
            Button {
                if let url = CardFence.nativeURL(row.url) {
                    Haptics.selection()
                    onOpenURL(url)
                }
            } label: {
                rowLabel(row, index: index, symbol: "arrow.up.right")
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(CardFence.nativeURL(row.url)?.host ?? ""))
            .accessibilityIdentifier("chat.hodieCard.list.link.\(index)")
        case .reply where onChoose != nil:
            Button {
                Haptics.selection()
                onChoose?(row.sendText ?? row.title)
            } label: {
                rowLabel(row, index: index, symbol: "square.and.pencil")
            }
            .buttonStyle(.plain)
            .accessibilityHint("填入输入框，确认后发送")
            .accessibilityIdentifier("chat.hodieCard.list.choose.\(index)")
        default:
            rowLabel(row, index: index)
        }
    }

    private func rowLabel(_ row: ChatListRow, index: Int, symbol: String? = nil) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.subheadline)
                    .accessibilityIdentifier("chat.hodieCard.list.row.\(index)")
                    .foregroundStyle(row.kind == .link && symbol != nil ? DesignTokens.accent : DesignTokens.primaryText)
                if let subtitle = row.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let symbol {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.accent)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
}

// MARK: - 图片选择卡

struct ChatImagePickCardView: View {
    let card: ChatImagePickCard
    let onChoose: ((String) -> Void)?
    let onOpenURL: (URL) -> Void
    @State private var selected: Set<Int> = []

    var body: some View {
        MuseCardChrome(corner: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(card.imageURLs.enumerated()), id: \.offset) { index, urlString in
                        if let thumbnailURL = NativeCardURL.thumbnail(urlString) {
                            imageChoice(index, url: thumbnailURL)
                        } else if let url = CardFence.nativeURL(urlString) {
                            Button { onOpenURL(url) } label: {
                                Label(option(index), systemImage: "arrow.up.right")
                                    .font(.subheadline)
                                    .foregroundStyle(DesignTokens.accent)
                                    .frame(width: 120, height: 120)
                                    .background(DesignTokens.cardSurface, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(Text(url.host ?? ""))
                        }
                    }
                    if card.allowMultiple, let onChoose,
                       card.imageURLs.contains(where: { NativeCardURL.thumbnail($0) != nil }) {
                        Button {
                            Haptics.selection()
                            onChoose(selected.sorted().map { option($0) }.joined(separator: "、"))
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .foregroundStyle(DesignTokens.accent)
                                .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget)
                        }
                        .disabled(selected.isEmpty)
                        .accessibilityLabel("将选中的图片编号填入输入框")
                    }
                }
                .padding(12)
            }
        }
    }

    private func imageChoice(_ index: Int, url: URL) -> some View {
        Button {
            guard let onChoose else { return }
            Haptics.selection()
            if card.allowMultiple {
                if selected.contains(index) {
                    selected.remove(index)
                } else {
                    selected.insert(index)
                }
            } else {
                selected = [index]
                onChoose(option(index))
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    case .failure:
                        DesignTokens.cardSurface.overlay {
                            Image(systemName: "photo")
                                .foregroundStyle(DesignTokens.tertiaryText)
                        }
                    default:
                        DesignTokens.cardSurface
                            .overlay { ProgressView().controlSize(.small) }
                    }
                }
                .frame(width: 120, height: 120)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                if selected.contains(index) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(DesignTokens.onAccent, DesignTokens.accent)
                        .padding(6)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        selected.contains(index) ? DesignTokens.accent : DesignTokens.separator,
                        lineWidth: selected.contains(index) ? 2.5 : 0.5
                    )
            }
        }
        .accessibilityLabel(option(index))
        .accessibilityAddTraits(selected.contains(index) ? .isSelected : [])
        .buttonStyle(.plain)
        .disabled(onChoose == nil)
    }

    private func option(_ index: Int) -> String {
        L10n.string("图片") + " \(index + 1)"
    }
}

// MARK: - 日程卡（时间轴）

struct ChatScheduleCardView: View {
    let card: ChatScheduleCard

    var body: some View {
        let sortedEvents = card.events.allSatisfy { !$0.start.isEmpty }
            ? card.events.sorted { $0.start < $1.start }
            : card.events
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(card.title.flatMap { $0.isEmpty ? nil : $0 } ?? (card.date.isEmpty ? L10n.string("日程") : card.date))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                    Spacer()
                    if card.isSample {
                        Text("示例")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(DesignTokens.cardSurface, in: Capsule())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)

                if sortedEvents.isEmpty {
                    Text("这一天暂无安排")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 14)
                } else {
                    ForEach(Array(sortedEvents.enumerated()), id: \.offset) { index, event in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(spacing: 0) {
                                Circle()
                                    .fill(DesignTokens.accent)
                                    .frame(width: 8, height: 8)
                                    .padding(.top, 6)
                                if index < sortedEvents.count - 1 {
                                    Rectangle()
                                        .fill(DesignTokens.separator)
                                        .frame(width: 1)
                                        .frame(maxHeight: .infinity)
                                }
                            }
                            .frame(width: 8)

                            VStack(alignment: .leading, spacing: 2) {
                                if !event.start.isEmpty {
                                    Text(timeLabel(event))
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(DesignTokens.accent)
                                }
                                Text(event.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(DesignTokens.primaryText)
                                if let location = event.location, !location.isEmpty {
                                    Text(location)
                                        .font(.caption)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                            }
                            .padding(.bottom, 14)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                    }
                }
            }
        }
    }

    private func timeLabel(_ event: ChatScheduleEvent) -> String {
        if let end = event.end, !end.isEmpty {
            return "\(event.start) – \(end)"
        }
        return event.start
    }
}

// MARK: - 书信卡（信封式）

struct ChatLetterCardView: View {
    let card: ChatLetterCard
    @State private var showingFullText = false

    var body: some View {
        MuseCardChrome(corner: 4) {
            VStack(alignment: .leading, spacing: 10) {
                if !card.subject.isEmpty {
                    Text(card.subject).font(.headline.weight(.semibold)).lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                }
                if let salutation = card.salutation, !salutation.isEmpty {
                    Text(salutation).foregroundStyle(DesignTokens.secondaryText).lineLimit(1)
                }
                Text(verbatim: card.body)
                    .font(.body).lineSpacing(4).lineLimit(4)
                Button("展开全文") { showingFullText = true }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(DesignTokens.accent)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("chat.letter.open")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [DesignTokens.pageBackground, DesignTokens.cardSurface.opacity(0.25)],
                                       startPoint: .top, endPoint: .bottom))
        }
        .sheet(isPresented: $showingFullText) {
            ChatLetterReader(card: card)
                .presentationDetents([.large])
        }
    }
}

struct ChatLetterReader: View {
    let card: ChatLetterCard
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let salutation = card.salutation, !salutation.isEmpty { Text(salutation) }
                    Text(verbatim: card.body).font(.body).lineSpacing(4).textSelection(.enabled)
                    if let signoff = card.signoff, !signoff.isEmpty {
                        Text(signoff).foregroundStyle(DesignTokens.secondaryText)
                    }
                    if let date = card.date, !date.isEmpty {
                        Text(date).font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .foregroundStyle(DesignTokens.primaryText)
            .background(DesignTokens.pageBackground)
            .accessibilityIdentifier("chat.letter.reader")
            .navigationTitle(card.subject.isEmpty ? L10n.string("简报") : card.subject)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }.accessibilityLabel("关闭")
                }
            }
        }
    }
}

// MARK: - 地图卡

@MainActor private final class ChatMapSnapshotCache {
    static let shared = ChatMapSnapshotCache()
    let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 40
        return c
    }()
    private init() {}
}

/// A card supplies a destination, never an arbitrary URL or an origin.
/// AMap determines the starting point after the user opens route planning.
@MainActor
enum ChatMapNavigation {
    static func routeURL(for place: ChatMapPlace) -> URL? {
        guard place.isValid else { return nil }
        var route = URLComponents()
        route.scheme = "iosamap"
        route.host = "path"
        route.queryItems = [
            URLQueryItem(name: "sourceApplication", value: "Hodie"),
            URLQueryItem(name: "dlat", value: String(place.lat)),
            URLQueryItem(name: "dlon", value: String(place.lng)),
            URLQueryItem(name: "dname", value: place.name.trimmingCharacters(in: .whitespacesAndNewlines)),
            // Same WGS-84 coordinates as the MapKit preview. AMap applies its offset.
            URLQueryItem(name: "dev", value: "1"),
            URLQueryItem(name: "t", value: "0")
        ]
        route.percentEncodedQuery = route.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return route.url
    }

    static func open(_ place: ChatMapPlace, tryAMap: (URL) async -> Bool,
                     appleMaps: (ChatMapPlace) -> Void) async {
        guard place.isValid else { return }
        if let url = routeURL(for: place), await tryAMap(url) { return }
        appleMaps(place)
    }
}

struct ChatMapCardView: View {
    let card: ChatMapCard
    @Environment(\.displayScale) private var displayScale

    @Environment(\.colorScheme) private var colorScheme
    @State private var snapshotImage: UIImage?
    @State private var loadedKey: String?
    @State private var failedKey: String?
    @State private var mapExpanded = false
    @State private var openingRoute = false

    private var region: MKCoordinateRegion {
        let coords = card.places.map {
            CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng)
        }
        guard let first = coords.first else {
            return MKCoordinateRegion()
        }
        if coords.count == 1 {
            return MKCoordinateRegion(
                center: first,
                span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
            )
        }
        let lats = coords.map(\.latitude)
        let lngs = coords.map(\.longitude)
        let center = CLLocationCoordinate2D(
            latitude: (lats.min()! + lats.max()!) / 2,
            longitude: (lngs.min()! + lngs.max()!) / 2
        )
        let span = MKCoordinateSpan(
            latitudeDelta: min(170, max((lats.max()! - lats.min()!) * 1.6, 0.03)),
            longitudeDelta: min(359, max((lngs.max()! - lngs.min()!) * 1.6, 0.03))
        )
        return MKCoordinateRegion(center: center, span: span)
    }

    private var snapshotCacheKey: String {
        let places = card.places.map { "\($0.lat),\($0.lng)" }.joined(separator: "|")
        let route = (card.route ?? []).map { "\($0.lat),\($0.lng)" }.joined(separator: "|")
        let tint = UIColor(DesignTokens.accent).resolvedColor(with: UITraitCollection(
            userInterfaceStyle: colorScheme == .dark ? .dark : .light
        ))
        return "\(places)#\(route)#\(tint)#\(displayScale)#\(colorScheme == .dark ? "d" : "l")"
    }

    private var placeLabel: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "map")
                .font(DesignTokens.calloutText.weight(.semibold))
                .foregroundStyle(DesignTokens.accent)
                .frame(width: 36, height: 36)
                .background(DesignTokens.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.places.first?.name ?? L10n.string("地图"))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                Text((card.places.first?.address).flatMap { $0.isEmpty ? nil : $0 } ?? L10n.string("轻点展开查看地图"))
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var navigationButton: some View {
        if let place = card.places.first {
            Button {
                guard !openingRoute else { return }
                openingRoute = true
                Task { @MainActor in
                    defer { openingRoute = false }
                    await ChatMapNavigation.open(place, tryAMap: { url in
                        guard UIApplication.shared.canOpenURL(url) else { return false }
                        return await UIApplication.shared.open(url, options: [:])
                    }, appleMaps: openAppleMaps)
                }
            } label: {
                Text("打开导航")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(DesignTokens.accent, in: Capsule())
                    .frame(minHeight: OneDayMetrics.minTapTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(openingRoute || !place.isValid)
            .accessibilityIdentifier("chat.hodieCard.map.navigate")
        }
    }

    private var disclosureButton: some View {
        Button { mapExpanded.toggle() } label: {
            Image(systemName: mapExpanded ? "chevron.up" : "chevron.down")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mapExpanded ? L10n.string("收起地图") : L10n.string("展开地图"))
        .accessibilityIdentifier("chat.hodieCard.map.toggle")
    }

    var body: some View {
        let key = snapshotCacheKey
        let displayed = loadedKey == key ? snapshotImage : ChatMapSnapshotCache.shared.cache.object(forKey: key as NSString)
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        placeLabel.fixedSize(horizontal: true, vertical: true)
                        Spacer(minLength: 0)
                        navigationButton.fixedSize(horizontal: true, vertical: true)
                        disclosureButton
                    }
                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            placeLabel
                            Spacer(minLength: 0)
                            disclosureButton
                        }
                        navigationButton
                    }
                }
                .padding(12)
                if mapExpanded {
                    // 仅在用户展开时获取地图快照，列表不挂载完整地图引擎。
                    Group {
                        if let displayed {
                            Image(uiImage: displayed)
                                .resizable()
                                .scaledToFill()
                                .accessibilityLabel(card.places.map(\.name).joined(separator: "、"))
                        } else if failedKey == key {
                            Text("暂时无法加载地图")
                                .font(.footnote)
                                .foregroundStyle(DesignTokens.secondaryText)
                        } else {
                            ZStack {
                                DesignTokens.pageBackground
                                VStack(spacing: 6) {
                                    Image(systemName: "map")
                                        .font(.title3)
                                        .foregroundStyle(DesignTokens.tertiaryText)
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 160)
                    .clipped()
                }
            }
        }
        .task(id: mapExpanded ? key : nil) {
            guard mapExpanded else { return }
            await loadSnapshot()
        }
    }

    private func loadSnapshot() async {
        let key = snapshotCacheKey
        failedKey = nil
        if let hit = ChatMapSnapshotCache.shared.cache.object(forKey: key as NSString) {
            loadedKey = key
            snapshotImage = hit
            return
        }
        guard !card.places.isEmpty else { return }
        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = CGSize(width: 340, height: 160)
        options.scale = displayScale
        options.traitCollection = UITraitCollection(
            userInterfaceStyle: colorScheme == .dark ? .dark : .light
        )
        let snapshotter = MKMapSnapshotter(options: options)
        guard let snapshot = try? await snapshotter.start() else {
            if !Task.isCancelled { failedKey = key }
            return
        }
        guard !Task.isCancelled else { return }
        let primaryColor = UIColor(DesignTokens.accent)
        let renderer = UIGraphicsImageRenderer(size: options.size)
        let composed = renderer.image { _ in
            snapshot.image.draw(at: .zero)
            if let route = card.route, route.count >= 2, route.allSatisfy({ abs($0.lat) <= 90 && abs($0.lng) <= 180 }) {
                let path = UIBezierPath()
                for pt in route {
                    let point = snapshot.point(
                        for: CLLocationCoordinate2D(latitude: pt.lat, longitude: pt.lng)
                    )
                    guard point.x.isFinite, point.y.isFinite else { continue }
                    if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
                }
                primaryColor.setStroke()
                path.lineWidth = 3
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.stroke()
            }
            for (index, place) in card.places.enumerated() {
                let point = snapshot.point(
                    for: CLLocationCoordinate2D(latitude: place.lat, longitude: place.lng)
                )
                guard point.x.isFinite, point.y.isFinite else { continue }
                let rect = CGRect(x: point.x - 13, y: point.y - 13, width: 26, height: 26)
                primaryColor.setFill()
                UIBezierPath(ovalIn: rect).fill()
                let label = "\(index + 1)" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 11, weight: .bold),
                    .foregroundColor: DesignTokens.UI.onAccent,
                ]
                let textSize = label.size(withAttributes: attrs)
                let textRect = CGRect(
                    x: point.x - textSize.width / 2,
                    y: point.y - textSize.height / 2,
                    width: textSize.width,
                    height: textSize.height
                )
                label.draw(in: textRect, withAttributes: attrs)
            }
        }
        ChatMapSnapshotCache.shared.cache.setObject(composed, forKey: key as NSString)
        loadedKey = key
        snapshotImage = composed
    }

    private func openAppleMaps(_ place: ChatMapPlace) {
        let item = MKMapItem(location: CLLocation(latitude: place.lat, longitude: place.lng), address: nil)
        item.name = place.name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDefault])
    }
}

// MARK: - 商品卡

struct ChatProductCardView: View {
    let card: ChatProductCard
    let onOpenURL: (URL) -> Void

    var body: some View {
        VStack(spacing: 10) {
            ForEach(Array(card.items.enumerated()), id: \.offset) { index, item in
                MuseCardChrome(corner: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        productThumb(item.imageURL)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DesignTokens.primaryText)
                                .lineLimit(2)
                            if let spec = item.spec, !spec.isEmpty {
                                Text(spec)
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                                    .lineLimit(1)
                            }
                            HStack(alignment: .firstTextBaseline) {
                                if !item.price.isEmpty {
                                    Text(item.price)
                                        .accessibilityIdentifier("chat.hodieCard.product.price.\(index)")
                                        .font(.body.weight(.bold))
                                        .foregroundStyle(DesignTokens.primaryText)
                                }
                                if let merchant = item.merchant, !merchant.isEmpty {
                                    Text(merchant)
                                        .font(.caption)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                            }
                            .padding(.top, 2)
                            if let url = CardFence.nativeURL(item.productURL) {
                                Button("查看") {
                                    Haptics.selection()
                                    onOpenURL(url)
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DesignTokens.accent)
                                .padding(.top, 2)
                                .contentShape(Rectangle())
                                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(12)
                }
            }
        }
    }

    private func productThumb(_ urlString: String?) -> some View {
        Group {
            if let url = NativeCardURL.thumbnail(urlString) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        DesignTokens.cardSurface
                    }
                }
            } else {
                DesignTokens.cardSurface
                    .overlay {
                        Image(systemName: "bag")
                            .foregroundStyle(DesignTokens.tertiaryText)
                    }
            }
        }
        .frame(width: 84, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - 购物车卡

struct ChatCartCardView: View {
    let card: ChatCartCard
    let title: String?
    let onOpenURL: (URL) -> Void

    var body: some View {
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 0) {
                Text(title.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.string("购物车"))
                    .accessibilityAddTraits(.isHeader)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 8)

                ForEach(Array(card.lines.enumerated()), id: \.offset) { _, line in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.product.name)
                                .font(.subheadline)
                                .foregroundStyle(DesignTokens.primaryText)
                                .lineLimit(1)
                            if let detail = line.product.spec, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                            if let merchant = line.product.merchant, !merchant.isEmpty {
                                Text(merchant)
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                            if line.quantity > 0 {
                                Text("×\(line.quantity)")
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                        Spacer()
                        if !line.product.price.isEmpty {
                            Text(line.product.price)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(DesignTokens.primaryText)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    Rectangle().fill(DesignTokens.separator).frame(height: 0.5)
                }

                if !card.totalPrice.isEmpty {
                    HStack {
                        Text("合计")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.secondaryText)
                        Spacer()
                        Text(card.totalPrice)
                            .accessibilityIdentifier("chat.hodieCard.cart.total")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(DesignTokens.primaryText)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                    .padding(.bottom, card.checkoutURL == nil ? 10 : 0)
                }
                if let url = CardFence.nativeURL(card.checkoutURL) {
                    MusePrimaryButton(title: L10n.string("查看购物车")) {
                        onOpenURL(url)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .accessibilityHint(Text(url.host ?? ""))
                }
            }
        }
    }
}

// MARK: - 酒店卡

struct ChatHotelCardView: View {
    let card: ChatHotelCard

    var body: some View {
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    Group {
                        if let url = NativeCardURL.thumbnail(card.imageURL) {
                            AsyncImage(url: url) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().aspectRatio(contentMode: .fill)
                                default:
                                    DesignTokens.cardSurface
                                }
                            }
                        } else {
                            LinearGradient(
                                colors: [DesignTokens.cardSurface, DesignTokens.pageBackground],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        }
                    }
                    .frame(height: 120)
                    .clipped()

                    LinearGradient(
                        colors: [.black.opacity(0.76), .black.opacity(0.58), .black.opacity(0.12)],
                        startPoint: .bottom,
                        endPoint: .top
                    )
                    .frame(height: 120)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.name)
                            .font(.headline)
                            .foregroundStyle(Color.white)
                        HStack(spacing: 8) {
                            if let rating = card.rating {
                                Label(
                                    String(format: "%.1f", rating),
                                    systemImage: "star.fill"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.white)
                            }
                            if let location = card.location, !location.isEmpty {
                                Text(location)
                                    .font(.caption)
                                    .foregroundStyle(Color.white)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(12)
                }

                if let stay = card.staySummary, !stay.isEmpty {
                    Text(stay)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                }

                ForEach(Array(card.rooms.enumerated()), id: \.offset) { index, room in
                    if index > 0 || card.staySummary != nil {
                        Rectangle().fill(DesignTokens.separator).frame(height: 0.5)
                            .padding(.leading, 14)
                    }
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(room.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(DesignTokens.primaryText)
                            HStack(spacing: 6) {
                                if let bed = room.bed, !bed.isEmpty {
                                    Text(bed)
                                }
                                if let cancel = room.cancellation, !cancel.isEmpty {
                                    Text("·")
                                    Text(cancel)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Spacer(minLength: 8)
                        if !room.totalPrice.isEmpty {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(room.totalPrice)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(DesignTokens.primaryText)
                                Text("整段总价")
                                    .font(.caption2)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                }
            }
        }
    }
}

// MARK: - 航班卡

struct ChatFlightCardView: View {
    let card: ChatFlightCard
    let onChoose: ((String) -> Void)?

    var body: some View {
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 0) {
                if let title = card.title, !title.isEmpty {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 6)
                }
                ForEach(Array(card.flights.enumerated()), id: \.offset) { index, leg in
                    if index > 0 {
                        Rectangle().fill(DesignTokens.separator).frame(height: 0.5)
                    }
                    if let onChoose {
                        Button {
                            Haptics.selection()
                            let times = [leg.departTime, leg.arriveTime].filter { !$0.isEmpty }.joined(separator: " → ")
                            let summary = [leg.airline, leg.flightNumber, times, leg.route, leg.price]
                                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                            onChoose(summary)
                        } label: {
                            flightRow(leg)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("填入输入框，确认后发送")
                    } else {
                        flightRow(leg)
                    }
                }
            }
        }
    }

    private func flightRow(_ leg: ChatFlightLeg) -> some View {
        let carrier = [leg.airline, leg.flightNumber].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return VStack(alignment: .leading, spacing: 8) {
            if !carrier.isEmpty || leg.stops?.isEmpty == false {
                HStack {
                    Text(carrier)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.secondaryText)
                    Spacer()
                    if let stops = leg.stops, !stops.isEmpty {
                        Text(stops).font(.caption2).foregroundStyle(DesignTokens.secondaryText)
                    }
                }
            }
            if !leg.departTime.isEmpty || !leg.arriveTime.isEmpty || !leg.price.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    if !leg.departTime.isEmpty {
                        Text(leg.departTime)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                    }
                    if !leg.departTime.isEmpty && !leg.arriveTime.isEmpty {
                        Image(systemName: "airplane")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.tertiaryText)
                            .accessibilityHidden(true)
                    }
                    if !leg.arriveTime.isEmpty {
                        Text(leg.arriveTime)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                    }
                    Spacer()
                    if !leg.price.isEmpty {
                        Text(leg.price)
                            .font(.body.weight(.bold))
                            .foregroundStyle(DesignTokens.accent)
                    }
                }
            }
            if let route = leg.route, !route.isEmpty {
                Text(route).font(.caption).foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}
