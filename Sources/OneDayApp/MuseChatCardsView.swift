import MapKit
import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import WebKit

// MARK: - 共享卡壳（Muse：白底、细描边、连续圆角，无夸张阴影）

private struct MuseCardChrome<Content: View>: View {
    var corner: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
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
                .frame(height: 36)
                .background(DesignTokens.accent, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 列表卡

struct ChatListCardView: View {
    let card: ChatListCard
    let onReply: (String) -> Void
    let onOpenURL: (URL) -> Void

    var body: some View {
        MuseCardChrome(corner: 12) {
            VStack(alignment: .leading, spacing: 0) {
                if !card.title.isEmpty {
                    Text(card.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 8)
                    Rectangle().fill(DesignTokens.separator).frame(height: 0.5)
                }
                ForEach(Array(card.rows.enumerated()), id: \.offset) { index, row in
                    rowView(row)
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
    private func rowView(_ row: ChatListRow) -> some View {
        switch row.kind {
        case .plain:
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.subheadline).foregroundStyle(DesignTokens.primaryText)
                if let subtitle = row.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(minHeight: 48, alignment: .leading)

        case .link:
            Button {
                Haptics.selection()
                if let raw = row.url, let url = URL(string: raw) { onOpenURL(url) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.subheadline).foregroundStyle(DesignTokens.accent)
                        if let subtitle = row.subtitle, !subtitle.isEmpty {
                            Text(subtitle).font(.caption).foregroundStyle(DesignTokens.secondaryText)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.tertiaryText)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
            }
            .buttonStyle(.plain)

        case .reply:
            Button {
                Haptics.selection()
                onReply(row.sendText ?? row.title)
            } label: {
                HStack {
                    Text(row.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(DesignTokens.primaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.up.circle.fill")
                        .foregroundStyle(DesignTokens.accent)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 图片选择卡（横向等高等宽，Muse：点选 Option N）

struct ChatImagePickCardView: View {
    let card: ChatImagePickCard
    let onPick: ([Int]) -> Void
    @State private var selected: Set<Int> = []
    @State private var locked = false

    var body: some View {
        MuseCardChrome(corner: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(card.imageURLs.enumerated()), id: \.offset) { index, urlString in
                        Button {
                            guard !locked else { return }
                            Haptics.selection()
                            if card.allowMultiple {
                                if selected.contains(index) {
                                    selected.remove(index)
                                } else {
                                    selected.insert(index)
                                }
                            } else {
                                selected = [index]
                                locked = true
                                onPick([index + 1])
                            }
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                AsyncImage(url: URL(string: urlString)) { phase in
                                    switch phase {
                                    case .success(let image):
                                        image.resizable().aspectRatio(contentMode: .fill)
                                    case .failure:
                                        Color(white: 0.92).overlay {
                                            Image(systemName: "photo")
                                                .foregroundStyle(DesignTokens.tertiaryText)
                                        }
                                    default:
                                        Color(white: 0.92)
                                            .overlay { ProgressView().controlSize(.small) }
                                    }
                                }
                                .frame(width: 120, height: 120)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .opacity(locked && !selected.contains(index) ? 0.45 : 1)

                                if selected.contains(index) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.title3)
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(DesignTokens.highlightWhite, DesignTokens.accent)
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
                        .accessibilityLabel(L10n.string("选择图片"))
                        .buttonStyle(.plain)
                        .disabled(locked && !card.allowMultiple)
                    }
                }
                .padding(12)
            }
        }
    }
}

// MARK: - 连接卡

struct ChatConnectCardView: View {
    let card: ChatConnectCard
    let onConnect: (URL) -> Void

    var body: some View {
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(DesignTokens.cardSurface)
                        Image(systemName: card.iconSystemName ?? "link")
                            .font(DesignTokens.calloutText.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                    }
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(card.service)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                        Text(card.permissionSummary.isEmpty
                             ? "将按服务商授权页申请访问权限"
                             : card.permissionSummary)
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                MusePrimaryButton(title: "去授权") {
                    if let url = URL(string: card.authURL) { onConnect(url) }
                }
            }
            .padding(12)
        }
    }
}

// MARK: - 日程卡（时间轴）

struct ChatScheduleCardView: View {
    let card: ChatScheduleCard

    private var sortedEvents: [ChatScheduleEvent] {
        card.events.sorted { $0.start < $1.start }
    }

    var body: some View {
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text(card.title ?? card.date)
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
                                Text(timeLabel(event))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(DesignTokens.accent)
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
                    MarkdownText(card.body)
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

private final class ChatMapSnapshotCache: @unchecked Sendable {
    static let shared = ChatMapSnapshotCache()
    let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 40
        return c
    }()
    private init() {}
}

struct ChatMapCardView: View {
    let card: ChatMapCard
    let onOpenURL: (URL) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var snapshotImage: UIImage?
    @State private var mapExpanded = false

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
            latitudeDelta: max((lats.max()! - lats.min()!) * 1.6, 0.03),
            longitudeDelta: max((lngs.max()! - lngs.min()!) * 1.6, 0.03)
        )
        return MKCoordinateRegion(center: center, span: span)
    }

    private var snapshotCacheKey: String {
        let coordsKey = card.places
            .map { String(format: "%.4f,%.4f", $0.lat, $0.lng) }
            .joined(separator: "|")
        let routeCount = card.route?.count ?? 0
        return "\(coordsKey)#r\(routeCount)#\(colorScheme == .dark ? "d" : "l")"
    }

    var body: some View {
        let displayed = snapshotImage
            ?? ChatMapSnapshotCache.shared.cache.object(forKey: snapshotCacheKey as NSString)
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(DesignTokens.accent.opacity(0.12))
                        Image(systemName: "map")
                            .font(DesignTokens.calloutText.weight(.semibold))
                            .foregroundStyle(DesignTokens.accent)
                    }
                    .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.places.first?.name ?? "地图")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                            .lineLimit(1)
                        Text((card.places.first?.address).flatMap { $0.isEmpty ? nil : $0 } ?? "轻点展开查看地图")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let place = card.places.first {
                        Button { openMaps(place) } label: {
                            Text("打开导航")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DesignTokens.onAccent)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .background(DesignTokens.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("打开导航"))
                    }
                    Button { mapExpanded.toggle() } label: {
                        Image(systemName: mapExpanded ? "chevron.up" : "chevron.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignTokens.secondaryText)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mapExpanded ? L10n.string("收起地图") : L10n.string("展开地图"))
                }
                .padding(12)
                if mapExpanded {
                    // P1 流畅度根治：聊天流地图卡改用异步 MKMapSnapshotter 静态缓存图，
                    // 避免滚动时挂载完整 Metal MapKit 渲染引擎。
                    Group {
                        if let displayed {
                            Image(uiImage: displayed)
                                .resizable()
                                .scaledToFill()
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
        .task(id: snapshotCacheKey) {
            await loadSnapshot()
        }
    }

    private func loadSnapshot() async {
        let key = snapshotCacheKey as NSString
        if let hit = ChatMapSnapshotCache.shared.cache.object(forKey: key) {
            snapshotImage = hit
            return
        }
        guard !card.places.isEmpty else { return }
        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = CGSize(width: 340, height: 160)
        options.scale = UIScreen.main.scale
        options.traitCollection = UITraitCollection(
            userInterfaceStyle: colorScheme == .dark ? .dark : .light
        )
        let snapshotter = MKMapSnapshotter(options: options)
        guard let snapshot = try? await snapshotter.start() else { return }
        guard !Task.isCancelled else { return }
        let primaryColor = UIColor(DesignTokens.accent)
        let renderer = UIGraphicsImageRenderer(size: options.size)
        let composed = renderer.image { _ in
            snapshot.image.draw(at: .zero)
            if let route = card.route, route.count >= 2 {
                let path = UIBezierPath()
                for (idx, pt) in route.enumerated() {
                    let point = snapshot.point(
                        for: CLLocationCoordinate2D(latitude: pt.lat, longitude: pt.lng)
                    )
                    if idx == 0 { path.move(to: point) } else { path.addLine(to: point) }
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
        ChatMapSnapshotCache.shared.cache.setObject(composed, forKey: key)
        snapshotImage = composed
    }

    private func openMaps(_ place: ChatMapPlace) {
        let q = place.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        if let url = URL(string: "http://maps.apple.com/?ll=\(place.lat),\(place.lng)&q=\(q)") {
            onOpenURL(url)
        }
    }
}

// MARK: - 商品卡

struct ChatProductCardView: View {
    let card: ChatProductCard
    let onOpenURL: (URL) -> Void

    var body: some View {
        VStack(spacing: 10) {
            ForEach(card.items) { item in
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
                                Text(item.price)
                                    .font(.body.weight(.bold))
                                    .foregroundStyle(DesignTokens.primaryText)
                                if let merchant = item.merchant, !merchant.isEmpty {
                                    Text(merchant)
                                        .font(.caption)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                            }
                            .padding(.top, 2)
                            if let raw = item.productURL, let url = URL(string: raw) {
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
            if let urlString, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: .fill)
                    default:
                        Color(white: 0.93)
                    }
                }
            } else {
                Color(white: 0.93)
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
    let onOpenURL: (URL) -> Void

    var body: some View {
        MuseCardChrome {
            VStack(alignment: .leading, spacing: 0) {
                Text("购物车")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 8)

                ForEach(card.lines) { line in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.product.name)
                                .font(.subheadline)
                                .foregroundStyle(DesignTokens.primaryText)
                                .lineLimit(1)
                            Text("×\(line.quantity)")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                        }
                        Spacer()
                        Text(line.product.price)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(DesignTokens.primaryText)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    Rectangle().fill(DesignTokens.separator).frame(height: 0.5)
                }

                HStack {
                    Text("合计")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                    Spacer()
                    Text(card.totalPrice)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(DesignTokens.primaryText)
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)

                MusePrimaryButton(title: "去结算") {
                    if let raw = card.checkoutURL, let url = URL(string: raw) {
                        onOpenURL(url)
                    }
                }
                .padding(12)
                .disabled(card.checkoutURL == nil)
                .opacity(card.checkoutURL == nil ? 0.45 : 1)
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
                        if let raw = card.imageURL, let url = URL(string: raw) {
                            AsyncImage(url: url) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().aspectRatio(contentMode: .fill)
                                default:
                                    Color(white: 0.9)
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
                        colors: [DesignTokens.scrimBlack.opacity(0.55), .clear],
                        startPoint: .bottom,
                        endPoint: .top
                    )
                    .frame(height: 70)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(card.name)
                            .font(.headline)
                            .foregroundStyle(DesignTokens.onAccent)
                        HStack(spacing: 8) {
                            if let rating = card.rating {
                                Label(
                                    String(format: "%.1f", rating),
                                    systemImage: "star.fill"
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DesignTokens.onAccent.opacity(0.95))
                            }
                            if let location = card.location, !location.isEmpty {
                                Text(location)
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.onAccent.opacity(0.9))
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
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(room.totalPrice)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(DesignTokens.primaryText)
                            Text("整段总价")
                                .font(.caption2)
                                .foregroundStyle(DesignTokens.secondaryText)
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
    let onReply: (String) -> Void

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
                    Button {
                        Haptics.selection()
                        let label = [
                            leg.airline, leg.flightNumber,
                            leg.departTime, "→", leg.arriveTime, leg.price,
                        ]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                        onReply(label)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text([leg.airline, leg.flightNumber]
                                    .compactMap { $0 }
                                    .filter { !$0.isEmpty }
                                    .joined(separator: " ")
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DesignTokens.secondaryText)
                                Spacer()
                                if let stops = leg.stops, !stops.isEmpty {
                                    Text(stops)
                                        .font(.caption2)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                }
                            }
                            HStack(alignment: .firstTextBaseline) {
                                Text(leg.departTime)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(DesignTokens.primaryText)
                                Image(systemName: "airplane")
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.tertiaryText)
                                Text(leg.arriveTime)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(DesignTokens.primaryText)
                                Spacer()
                                Text(leg.price)
                                    .font(.body.weight(.bold))
                                    .foregroundStyle(DesignTokens.accent)
                            }
                            if let route = leg.route, !route.isEmpty {
                                Text(route)
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.secondaryText)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - HTML 卡

struct ChatHTMLCardView: View {
    let card: ChatHTMLCard
    @State private var showingDocument = false
    @State private var showingSource = false

    var body: some View {
        MuseCardChrome(corner: 12) {
            Button {
                showingDocument = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.title3)
                        .foregroundStyle(DesignTokens.accent)
                        .frame(width: 40, height: 40)
                        .background(
                            DesignTokens.cardSurface.opacity(0.45),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("交互式卡片")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                        Text("点击加载交互内容")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Text("加载")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(DesignTokens.accent, in: Capsule())
                }
                .padding(12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .sheet(isPresented: $showingDocument) {
            NavigationStack {
                ChatHTMLWidgetWebView(html: Self.wrappedHTML(card.html))
                    .navigationTitle("交互式卡片")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("查看源码", systemImage: "chevron.left.forwardslash.chevron.right") {
                                showingSource = true
                            }
                            .contentShape(Rectangle())
                            .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(role: .close) { showingDocument = false }.accessibilityLabel("关闭")
                        }
                    }
            }
            .fullscreenPopBridge()
            .presentationDetents([.large])
            .sheet(isPresented: $showingSource) {
            NavigationStack {
                ScrollView {
                    Text(card.html)
                        .font(DesignTokens.codeFootnote)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(OneDayMetrics.pageGutter)
                }
                .navigationTitle("卡片源码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(role: .close) { showingSource = false }
                    }
                }
            }
            .fullscreenPopBridge()
            .presentationDetents([.large])
            }
        }
    }

    static func wrappedHTML(_ raw: String) -> String {
        var body = raw
        if body.utf8.count > ChatHTMLCard.maxBytes {
            body = String(body.prefix(ChatHTMLCard.maxBytes / 2))
        }
        return """
        <!DOCTYPE html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'none'; font-src data:;">
        <style>
          :root {
            --od-bg: \(PaletteCSS.hex(DesignTokens.pageBackground, dark: false)); --od-ink: \(PaletteCSS.hex(DesignTokens.primaryText, dark: false));
            --od-secondary: \(PaletteCSS.hex(DesignTokens.secondaryText, dark: false)); --od-accent: \(PaletteCSS.hex(DesignTokens.accent, dark: false));
          }
          @media (prefers-color-scheme: dark) {
            :root {
              --od-bg: \(PaletteCSS.hex(DesignTokens.pageBackground, dark: true)); --od-ink: \(PaletteCSS.hex(DesignTokens.primaryText, dark: true));
              --od-secondary: \(PaletteCSS.hex(DesignTokens.secondaryText, dark: true)); --od-accent: \(PaletteCSS.hex(DesignTokens.accent, dark: true));
            }
          }
          html, body {
            margin: 0; padding: 12px;
            background: var(--od-bg); color: var(--od-ink);
            font-family: -apple-system, system-ui, sans-serif;
          }
          a { color: var(--od-accent); }
        </style>
        </head><body>\(body)</body></html>
        """
    }
}

private struct ChatHTMLWidgetWebView: UIViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = true
        webView.navigationDelegate = context.coordinator
        context.coordinator.lastHTML = html
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.lastHTML != html else { return }
        context.coordinator.lastHTML = html
        webView.loadHTMLString(html, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            if navigationAction.navigationType == .other {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}

// MARK: - 统一挂载

struct MuseChatCardsStack: View {
    let payloads: [ChatCardPayload]
    let onReply: (String) -> Void
    let onOpenURL: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            ForEach(Array(payloads.enumerated()), id: \.offset) { _, payload in
                switch payload {
                case .list(let card):
                    ChatListCardView(card: card, onReply: onReply, onOpenURL: onOpenURL)
                case .imagePick(let card):
                    ChatImagePickCardView(card: card) { indexes in
                        onReply(indexes.map { "Option \($0)" }.joined(separator: "\n"))
                    }
                case .connect(let card):
                    ChatConnectCardView(card: card) { onOpenURL($0) }
                case .html(let card):
                    ChatHTMLCardView(card: card)
                case .htmlReference(let card):
                    ChatHTMLReferenceCardView(card: card)
                case .schedule(let card):
                    ChatScheduleCardView(card: card)
                case .letter(let card):
                    ChatLetterCardView(card: card)
                case .map(let card):
                    ChatMapCardView(card: card, onOpenURL: onOpenURL)
                case .product(let card):
                    ChatProductCardView(card: card, onOpenURL: onOpenURL)
                case .cart(let card):
                    ChatCartCardView(card: card, onOpenURL: onOpenURL)
                case .hotel(let card):
                    ChatHotelCardView(card: card)
                case .flight(let card):
                    ChatFlightCardView(card: card, onReply: onReply)
                }
            }
        }
    }
}


private struct ChatHTMLReferenceCardView: View {
    let card: ChatHTMLReferenceCard
    @Environment(AppState.self) private var appState
    @State private var html: String?
    @State private var loading = false
    @State private var failure: String?

    var body: some View {
        Group {
            if let html {
                ChatHTMLCardView(card: ChatHTMLCard(id: card.id, html: html))
            } else {
                MuseCardChrome(corner: 12) {
                    HStack(spacing: 10) {
                        if loading { ProgressView().controlSize(.small) }
                        Image(systemName: failure == nil ? "rectangle.on.rectangle" : "exclamationmark.arrow.circlepath")
                            .foregroundStyle(DesignTokens.secondaryText)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(failure == nil ? "交互卡片" : "卡片暂时无法打开")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DesignTokens.primaryText)
                            Text(failure ?? "正在从工作区读取已生成的内容")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .lineLimit(2)
                        }
                        Spacer()
                        if failure != nil {
                            Button("重试") { Task { await load() } }
                                .font(.subheadline.weight(.semibold))
                            .contentShape(Rectangle())
                            .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                        }
                    }
                    .padding(12)
                    .frame(minHeight: 72)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task(id: card.id) { await load() }
    }

    @MainActor
    private func load() async {
        guard !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let root = try await appState.performAdmin { client, config in
                try await HermesWorkspaceRoot.resolve(using: client, config: config, requireVerifiedRoot: true)
            }
            guard !root.isEmpty else {
                failure = "当前 Hermes 工作区尚未就绪。"
                return
            }
            let normalizedRoot = URL(fileURLWithPath: root).standardizedFileURL.path
            let normalizedPath = URL(fileURLWithPath: card.path).standardizedFileURL.path
            guard normalizedPath.hasPrefix(normalizedRoot + "/"),
                  URL(fileURLWithPath: normalizedPath).pathExtension.lowercased() == "html" else {
                failure = "卡片文件路径不在当前工作区内。"
                return
            }
            let data = try await appState.performAdmin { client, config in
                try await client.fileData(config: config, path: normalizedPath)
            }
            guard data.count <= ChatHTMLCard.maxBytes,
                  let source = String(data: data, encoding: .utf8),
                  !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                failure = "卡片文件为空或超过大小限制。"
                return
            }
            html = source
        } catch {
            failure = (error as? HermesError)?.userMessage ?? "无法从工作区读取卡片文件。"
        }
    }
}
