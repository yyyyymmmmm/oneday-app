import Foundation

extension CardFence {
    /// One projection for the streaming, history and size-measurement paths.
    /// Only the current fence is a transport. Plain items are display text,
    /// never a reason to infer a price, a coordinate or an actionable URL.
    public nonisolated var nativePayload: ChatCardPayload? {
        guard kind != "file", Self.allowedKinds.contains(kind),
              dataJSON.utf8.count <= Self.maxBytes,
              let data = try? JSONDecoder().decode(CardFields.self, from: Data(dataJSON.utf8))
        else { return nil }
        let heading = title ?? data.text("title")
        switch kind {
        case "list":
            let rows = data.entries("rows").compactMap { $0.listRow }
            guard !rows.isEmpty else { return nil }
            return .list(ChatListCard(id: id, title: heading ?? "", rows: rows))
        case "map":
            return mapPayload(data)
        case "image_pick":
            return imagePayload(data)
        case "schedule":
            let events = data.entries("events").compactMap { $0.event }
            guard !events.isEmpty || data["events"]?.arrayValue?.isEmpty == true else { return nil }
            return .schedule(ChatScheduleCard(
                id: id, date: data.text("date") ?? "", title: heading,
                isSample: data["is_sample"]?.boolValue == true, events: events))
        case "letter":
            let lines = data.entries("items").compactMap { $0.labelledText }
            let body = data.text("body") ?? lines.joined(separator: "\n")
            guard !body.isEmpty else { return nil }
            return .letter(ChatLetterCard(
                id: id, subject: data.text("subject") ?? heading ?? "",
                salutation: data.text("salutation"), body: body,
                signoff: data.text("signoff"), date: data.text("date"),
                briefingID: data.text("briefing_id")))
        case "product":
            return productPayload(data)
        case "hotel":
            let rooms = data.entries("rooms").compactMap { $0.room }
            guard !rooms.isEmpty || data.text("name") != nil else { return nil }
            return .hotel(ChatHotelCard(
                id: id, hotelID: data.text("hotel_id"), name: data.text("name") ?? heading ?? "",
                imageURL: data.webLink("image_url"), rating: data.number("rating"),
                location: data.text("location"), staySummary: data.stay, rooms: rooms))
        case "flight":
            let flights = data.entries("flights").compactMap { $0.flight }
            guard !flights.isEmpty else { return nil }
            return .flight(ChatFlightCard(id: id, title: heading, flights: flights))
        default:
            return nil
        }
    }

    /// Used for both per-row actions and the optional link on the whole card.
    public nonisolated static func nativeURL(_ raw: String?) -> URL? {
        guard let raw, !raw.contains("\\"),
              raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              raw.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false, url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    private nonisolated func mapPayload(_ data: CardFields) -> ChatCardPayload? {
        var places: [ChatMapPlace] = []
        var rows: [ChatListRow] = []
        for item in data.entries("places") {
            let address = cardText(item.text("address"), item.detail)
            guard let name = item.label, let point = item.point else {
                if let row = item.plainRow(detail: address) { rows.append(row) }
                continue
            }
            places.append(ChatMapPlace(name: name, address: address, lat: point.lat,
                                       lng: point.lng, rating: item.number("rating")))
        }
        guard !places.isEmpty || !rows.isEmpty else { return nil }
        // Never draw a shortcut across a point that failed validation.
        let route = data["route"]?.arrayValue ?? []
        let points = route.compactMap { $0.objectValue?.point }
        let complete = points.count == route.count && points.count >= 2
        var card = ChatMapCard(id: id, places: places, route: complete ? points : nil)
        card.fallbackRows = rows
        return .map(card)
    }

    private nonisolated func imagePayload(_ data: CardFields) -> ChatCardPayload? {
        let items = data.entries("items")
        let sources = data["image_urls"]?.arrayValue ?? []
        let raw = sources.isEmpty
            ? items.map { $0.text("image_url", "url") }
            : sources.map(\.stringValue)
        let urls = raw.prefix(4).compactMap { Self.nativeURL($0)?.absoluteString }
        let rows = items.compactMap { $0.plainRow(detail: $0.detail) }
        // Do not renumber candidates after an invalid URL. "第二张" must
        // refer to the same image in the conversation and in the picker.
        let safe = urls.count == min(raw.count, 4) ? urls : []
        guard !safe.isEmpty || !rows.isEmpty else { return nil }
        var card = ChatImagePickCard(id: id, imageURLs: safe,
                                     allowMultiple: data["allow_multiple"]?.boolValue == true)
        card.fallbackRows = rows
        return .imagePick(card)
    }

    private nonisolated func productPayload(_ data: CardFields) -> ChatCardPayload? {
        let cart = data["lines"]?.arrayValue != nil || data.text("layout") == "cart"
        var entries = data.entries(cart ? "lines" : "items")
        if entries.isEmpty, data.text("name") != nil { entries = [data] }
        var products: [ChatProductItem] = []
        var lines: [ChatCartLine] = []
        var ids = Set<String>()
        for (index, entry) in entries.enumerated() {
            let fields = cart ? entry["product"]?.objectValue ?? entry : entry
            guard let name = fields.text("name", "title", "text") ?? fields.detail else { continue }
            // Stable identity for history, streaming re-renders and duplicate product IDs.
            var itemID = fields.text("id") ?? "\(id)-\(index)"
            while !ids.insert(itemID).inserted { itemID += "-\(index)" }
            let spec = cardText(fields.text("spec"), fields.detail == name ? nil : fields.detail)
            let item = ChatProductItem(
                id: itemID, name: name, imageURL: fields.webLink("image_url"),
                price: fields.text("price") ?? "", merchant: fields.text("merchant"),
                spec: spec, productURL: fields.webLink("url"))
            if cart {
                let quantity = entry.text("quantity").flatMap(Int.init) ?? 0
                lines.append(ChatCartLine(product: item, quantity: max(0, quantity)))
            } else {
                products.append(item)
            }
        }
        if cart, !lines.isEmpty {
            return .cart(ChatCartCard(id: id, lines: lines, totalPrice: data.text("total_price", "total") ?? "",
                                      checkoutURL: data.webLink("checkout_url")))
        }
        guard !products.isEmpty else { return nil }
        return .product(ChatProductCard(id: id, items: products))
    }
}

private typealias CardFields = [String: JSONValue]

private nonisolated func cardText(_ first: String?, _ second: String?, separator: String = " · ") -> String? {
    guard let first else { return second }
    guard let second, second != first else { return first }
    return first + separator + second
}

private extension Dictionary where Key == String, Value == JSONValue {
    func text(_ keys: String...) -> String? {
        for key in keys {
            if let value = self[key]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty { return value }
            if let number = self[key]?.numberValue, number.isFinite {
                return Int64(exactly: number).map(String.init) ?? String(number)
            }
        }
        return nil
    }

    func number(_ key: String) -> Double? {
        guard let value = self[key]?.numberValue ?? text(key).flatMap(Double.init),
              value.isFinite else { return nil }
        return value
    }

    func webLink(_ key: String) -> String? {
        CardFence.nativeURL(self[key]?.stringValue)?.absoluteString
    }

    func entries(_ key: String) -> [CardFields] {
        let values = self[key]?.arrayValue ?? []
        let source = values.isEmpty ? self["items"]?.arrayValue ?? [] : values
        return source.compactMap { value in
            if let fields = value.objectValue { return fields }
            if let text = value.stringValue { return ["title": .string(text)] }
            return nil
        }
    }

    var label: String? { text("title", "name", "text") }
    var detail: String? { text("detail", "subtitle") }
    var labelledText: String? { cardText(label, detail) }

    func plainRow(detail: String?) -> ChatListRow? {
        guard let title = label ?? detail else { return nil }
        return ChatListRow(title: title, subtitle: title == detail ? nil : detail)
    }

    var listRow: ChatListRow? {
        guard let row = plainRow(detail: detail) else { return nil }
        switch text("kind") {
        case "link":
            guard let url = webLink("url") else { return row }
            return ChatListRow(kind: .link, title: row.title, subtitle: row.subtitle, url: url)
        case "reply":
            return ChatListRow(kind: .reply, title: row.title, subtitle: row.subtitle,
                               sendText: text("send_text") ?? row.title)
        default:
            return row
        }
    }

    var point: ChatMapCoordinate? {
        guard let lat = number("lat") ?? number("latitude"),
              let lng = number("lng") ?? number("longitude") else { return nil }
        let coordinate = ChatMapCoordinate(lat: lat, lng: lng)
        return coordinate.isValid ? coordinate : nil
    }

    var event: ChatScheduleEvent? {
        guard let title = label ?? detail else { return nil }
        let location = cardText(text("location"), title == detail ? nil : detail)
        return ChatScheduleEvent(start: text("start") ?? "", end: text("end"),
                                 title: title, location: location, icon: text("icon"))
    }

    var stay: String? {
        guard let fields = self["stay"]?.objectValue else { return text("stay") }
        return cardText(fields.text("check_in", "checkin"), fields.text("check_out", "checkout"),
                      separator: " → ")
    }

    var room: ChatHotelRoom? {
        guard let name = text("name", "title", "text") ?? detail else { return nil }
        return ChatHotelRoom(name: name, bed: cardText(text("bed"), name == detail ? nil : detail),
                             cancellation: text("cancellation"), totalPrice: text("total_price") ?? "")
    }

    var flight: ChatFlightLeg? {
        let number = text("flight_number") ?? label
        let route = cardText(text("route"), detail)
        let start = text("depart_time", "departure_time")
        let end = text("arrive_time", "arrival_time")
        guard number != nil || route != nil || start != nil || end != nil || text("airline") != nil
        else { return nil }
        return ChatFlightLeg(
            airline: text("airline"), flightNumber: number,
            departTime: start ?? "", arriveTime: end ?? "", route: route,
            stops: text("stops"), price: text("price") ?? "", seatsLeft: text("seats_left"))
    }
}
