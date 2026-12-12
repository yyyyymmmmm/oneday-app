import Foundation

/// The native presentation of a validated card. The chat transport and file
/// delivery stay in CardFence. No parsing of message text happens here.
public enum ChatCardPayload: Equatable, Sendable {
    case list(ChatListCard)
    case imagePick(ChatImagePickCard)
    case schedule(ChatScheduleCard)
    case letter(ChatLetterCard)
    case map(ChatMapCard)
    case product(ChatProductCard)
    case cart(ChatCartCard)
    case hotel(ChatHotelCard)
    case flight(ChatFlightCard)
}

// MARK: - Lists and image choices

public struct ChatListCard: Equatable, Sendable {
    public let id: String
    public let title: String
    public let rows: [ChatListRow]

    public init(id: String = UUID().uuidString, title: String, rows: [ChatListRow]) {
        self.id = id
        self.title = title
        self.rows = rows
    }
}

public struct ChatListRow: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case plain
        case link
        case reply
    }

    public var id: String { "\(kind.rawValue)|\(title)|\(subtitle ?? "")|\(url ?? "")|\(sendText ?? "")" }
    public let kind: Kind
    public let title: String
    public let subtitle: String?
    public let url: String?
    public let sendText: String?

    public init(
        kind: Kind = .plain,
        title: String,
        subtitle: String? = nil,
        url: String? = nil,
        sendText: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.url = url
        self.sendText = sendText
    }
}

public struct ChatImagePickCard: Equatable, Sendable {
    public let id: String
    /// Keep the supplied labels even if visual assets are missing.
    public var fallbackRows: [ChatListRow] = []
    /// At most four thumbnails fit a choice strip.
    public let imageURLs: [String]
    public let allowMultiple: Bool

    public init(
        id: String = UUID().uuidString,
        imageURLs: [String],
        allowMultiple: Bool = false
    ) {
        self.id = id
        self.imageURLs = Array(imageURLs.prefix(4))
        self.allowMultiple = allowMultiple
    }
}

// MARK: - Schedule, letter and map

public struct ChatScheduleCard: Equatable, Sendable {
    public let id: String
    public let date: String
    public let title: String?
    public let isSample: Bool
    public let events: [ChatScheduleEvent]

    public init(
        id: String = UUID().uuidString, date: String,
        title: String? = nil, isSample: Bool = false,
        events: [ChatScheduleEvent]
    ) {
        self.id = id
        self.date = date
        self.title = title
        self.isSample = isSample
        self.events = events
    }
}

public struct ChatScheduleEvent: Equatable, Sendable {
    public let start: String
    public let end: String?
    public let title: String
    public let location: String?
    public let icon: String?

    public init(
        start: String, end: String? = nil, title: String,
        location: String? = nil, icon: String? = nil
    ) {
        self.start = start
        self.end = end
        self.title = title
        self.location = location
        self.icon = icon
    }
}

public struct ChatLetterCard: Equatable, Sendable {
    public let id: String
    public let subject: String
    public let salutation: String?
    public let body: String
    public let signoff: String?
    public let date: String?
    public let briefingID: String?

    public init(
        id: String = UUID().uuidString, subject: String,
        salutation: String? = nil, body: String,
        signoff: String? = nil, date: String? = nil,
        briefingID: String? = nil
    ) {
        self.id = id
        self.subject = subject
        self.salutation = salutation.map(Self.unescapingLiteralNewlines)
        self.body = Self.unescapingLiteralNewlines(body)
        self.signoff = signoff.map(Self.unescapingLiteralNewlines)
        self.date = date
        self.briefingID = briefingID
    }

    // Some payloads escape newlines twice. Preserve literal escapes in already multiline letters.
    private static func unescapingLiteralNewlines(_ text: String) -> String {
        guard text.contains("\\n"), !text.contains("\n") else { return text }
        return text
            .replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "\t")
    }
}

public struct ChatMapCard: Equatable, Sendable {
    public let id: String
    /// Keep the supplied labels even if visual assets are missing.
    public var fallbackRows: [ChatListRow] = []
    public let places: [ChatMapPlace]
    public let route: [ChatMapCoordinate]?

    public init(
        id: String = UUID().uuidString,
        places: [ChatMapPlace],
        route: [ChatMapCoordinate]? = nil
    ) {
        self.id = id
        self.places = places
        self.route = route
    }
}

public struct ChatMapCoordinate: Equatable, Sendable {
    public let lat: Double
    public let lng: Double

    public init(lat: Double, lng: Double) {
        self.lat = lat
        self.lng = lng
    }

    public var isValid: Bool {
        (-90.0...90.0).contains(lat) && (-180.0...180.0).contains(lng)
    }
}

public struct ChatMapPlace: Equatable, Sendable {
    public let name: String
    public let address: String?
    public let lat: Double
    public let lng: Double
    public let rating: Double?

    public init(name: String, address: String? = nil, lat: Double, lng: Double, rating: Double? = nil) {
        self.name = name
        self.address = address
        self.lat = lat
        self.lng = lng
        self.rating = rating
    }

    public var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && ChatMapCoordinate(lat: lat, lng: lng).isValid
    }
}

// MARK: - Products and cart

public struct ChatProductItem: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let imageURL: String?
    public let price: String
    public let merchant: String?
    public let spec: String?
    public let productURL: String?

    public init(
        id: String, name: String, imageURL: String? = nil,
        price: String, merchant: String? = nil, spec: String? = nil,
        productURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.imageURL = imageURL
        self.price = price
        self.merchant = merchant
        self.spec = spec
        self.productURL = productURL
    }
}

public struct ChatProductCard: Equatable, Sendable {
    public let id: String
    public let items: [ChatProductItem]

    public init(id: String = UUID().uuidString, items: [ChatProductItem]) {
        self.id = id
        self.items = items
    }
}

public struct ChatCartLine: Equatable, Sendable, Identifiable {
    public var id: String { product.id + "|\(quantity)" }
    public let product: ChatProductItem
    /// Zero means the quantity was not supplied. Don't invent a count in the view.
    public let quantity: Int

    public init(product: ChatProductItem, quantity: Int) {
        self.product = product
        self.quantity = max(0, quantity)
    }
}

public struct ChatCartCard: Equatable, Sendable {
    public let id: String
    public let lines: [ChatCartLine]
    public let totalPrice: String
    public let checkoutURL: String?

    public init(
        id: String = UUID().uuidString,
        lines: [ChatCartLine],
        totalPrice: String,
        checkoutURL: String? = nil
    ) {
        self.id = id
        self.lines = lines
        self.totalPrice = totalPrice
        self.checkoutURL = checkoutURL
    }
}

// MARK: - Hotels and flights

public struct ChatHotelRoom: Equatable, Sendable {
    public let name: String
    public let bed: String?
    public let cancellation: String?
    public let totalPrice: String

    public init(name: String, bed: String? = nil, cancellation: String? = nil, totalPrice: String) {
        self.name = name
        self.bed = bed
        self.cancellation = cancellation
        self.totalPrice = totalPrice
    }
}

public struct ChatHotelCard: Equatable, Sendable {
    public let id: String
    public let hotelID: String?
    public let name: String
    public let imageURL: String?
    public let rating: Double?
    public let location: String?
    public let staySummary: String?
    public let rooms: [ChatHotelRoom]

    public init(
        id: String, hotelID: String? = nil, name: String, imageURL: String? = nil,
        rating: Double? = nil, location: String? = nil, staySummary: String? = nil,
        rooms: [ChatHotelRoom]
    ) {
        self.id = id
        self.hotelID = hotelID
        self.name = name
        self.imageURL = imageURL
        self.rating = rating
        self.location = location
        self.staySummary = staySummary
        self.rooms = rooms
    }
}

public struct ChatFlightLeg: Equatable, Sendable {
    public let airline: String?
    public let flightNumber: String?
    public let departTime: String
    public let arriveTime: String
    public let route: String?
    public let stops: String?
    public let price: String
    public let seatsLeft: String?

    public init(
        airline: String? = nil, flightNumber: String? = nil,
        departTime: String, arriveTime: String, route: String? = nil,
        stops: String? = nil, price: String, seatsLeft: String? = nil
    ) {
        self.airline = airline
        self.flightNumber = flightNumber
        self.departTime = departTime
        self.arriveTime = arriveTime
        self.route = route
        self.stops = stops
        self.price = price
        self.seatsLeft = seatsLeft
    }
}

public struct ChatFlightCard: Equatable, Sendable {
    public let id: String
    public let title: String?
    public let flights: [ChatFlightLeg]

    public init(id: String, title: String? = nil, flights: [ChatFlightLeg]) {
        self.id = id
        self.title = title
        self.flights = flights
    }
}

// MARK: - Initial row height

extension ChatCardPayload {
    /// First layout at default text size, before the row has been measured.
    /// Safe to use from a background list preflight. No font, image or view lookup.
    public nonisolated var estimatedHeight: CGFloat {
        switch self {
        case .list(let card):
            var height: CGFloat = card.title.isEmpty ? 0 : 39
            for row in card.rows {
                var textHeight = 18 * Self.previewLines(row.title, columns: 36, limit: 3)
                if let subtitle = row.subtitle, !subtitle.isEmpty, row.kind != .reply {
                    textHeight += 2 + 15 * Self.previewLines(subtitle, columns: 42, limit: 3)
                }
                height += max(48, textHeight)
            }
            return height + Self.dividers(card.rows.count)
        case .imagePick(let card):
            // One horizontal strip of 120 pt thumbnails with 12 pt insets.
            let strip: CGFloat = card.imageURLs.isEmpty ? 0 : 144
            let captions: CGFloat = card.fallbackRows.isEmpty ? 0 : 40 + 40 * CGFloat(card.fallbackRows.count)
            return strip + captions
        case .schedule(let card):
            var height: CGFloat = card.isSample ? 40 : 38
            if card.events.isEmpty { return height + 32 }
            for event in card.events {
                height += 31 + 18 * Self.previewLines(event.title, columns: 36, limit: 3)
                if let location = event.location, !location.isEmpty { height += 17 }
            }
            return height
        case .letter(let card):
            let lines = Self.previewLines(card.body, columns: 34, limit: 4)
            // Body, line spacing, insets, full-text button and the gap above it.
            var height: CGFloat = 78 + lines * 21 + (lines - 1) * 4
            if !card.subject.isEmpty {
                height += 10 + 21 * Self.previewLines(card.subject, columns: 32, limit: 2)
            }
            if let salutation = card.salutation, !salutation.isEmpty { height += 31 }
            return height
        case .map(let card):
            if card.places.isEmpty, !card.fallbackRows.isEmpty {
                return 40 + 40 * CGFloat(card.fallbackRows.count)
            }
            // A long address moves navigation below the title; the map stays folded.
            let place = card.places.first
            let longest = max(place?.name.count ?? 0, place?.address?.count ?? 8)
            return longest > 6 ? 120 : 68
        case .product(let card):
            var height = CGFloat(max(0, card.items.count - 1)) * 10
            for item in card.items {
                var textHeight = 27 + 18 * Self.previewLines(item.name, columns: 24, limit: 2)
                if let spec = item.spec, !spec.isEmpty { textHeight += 19 }
                if let link = item.productURL, !link.isEmpty { textHeight += 48 }
                height += 24 + max(84, textHeight)
            }
            return height
        case .cart(let card):
            var height: CGFloat = 38
            for line in card.lines { height += line.quantity > 0 ? 55.5 : 38.5 }
            if !card.totalPrice.isEmpty { height += 34 }
            if card.checkoutURL?.isEmpty == false { height += 60 }
            return height
        case .hotel(let card):
            let stay: CGFloat = card.staySummary?.isEmpty == false ? 25 : 0
            return 120 + stay + CGFloat(card.rooms.count) * 59 + Self.dividers(card.rooms.count)
        case .flight(let card):
            var height: CGFloat = card.title?.isEmpty == false ? 36 : 0
            for flight in card.flights {
                height += 71
                if let route = flight.route, !route.isEmpty { height += 23 }
            }
            return height + Self.dividers(card.flights.count)
        }
    }

    private nonisolated static func dividers(_ rows: Int) -> CGFloat {
        CGFloat(max(0, rows - 1)) * 0.5
    }

    /// Bounded estimate for mixed Chinese and Latin text. Stop at the preview limit,
    /// even for a long letter opened separately by the reader.
    private nonisolated static func previewLines(_ text: String, columns: Int, limit: Int) -> CGFloat {
        var lines = 1
        var used = 0
        for character in text {
            let width = character.isASCII ? 1 : 2
            if character.isNewline || used + width > columns {
                lines += 1
                if lines >= limit { break }
                used = 0
            }
            if !character.isNewline { used += width }
        }
        return CGFloat(lines)
    }
}
