import XCTest
@testable import OneDayCore

final class CardFencePresentationTests: XCTestCase {
    private func payload(_ kind: String, _ data: [String: Any], title: String? = nil) throws -> ChatCardPayload {
        let wire = try XCTUnwrap(CardFence.makeText(id: "c", kind: kind, title: title, data: data))
        let fence = try XCTUnwrap(CardFence.extract(from: wire).cards.first)
        let payload = try XCTUnwrap(fence.nativePayload)
        XCTAssertEqual(fence.nativePayload, payload, "Re-rendering must preserve IDs")
        XCTAssertGreaterThan(payload.estimatedHeight, 0)
        return payload
    }

    func testAllReleasedItemShapesKeepEveryTitleAndDetail() throws {
        let fields: [String: Any] = [
            "items": ["甲", ["title": "乙", "detail": "二"], ["name": "丙", "subtitle": "三"], ["text": "丁"]]
        ]
        let rows = [ChatListRow(title: "甲"), ChatListRow(title: "乙", subtitle: "二"),
                    ChatListRow(title: "丙", subtitle: "三"), ChatListRow(title: "丁")]
        let titles = rows.map(\.title)
        let details = rows.map(\.subtitle)
        for kind in CardFence.allowedKinds.subtracting(CardFence.documentKinds).subtracting(["file"]) {
            switch (kind, try payload(kind, fields, title: "示例")) {
            case ("list", .list(let card)):
                XCTAssertEqual(card.rows, rows)
            case ("map", .map(let card)):
                XCTAssertEqual(card.fallbackRows, rows)
                XCTAssertTrue(card.places.isEmpty)
                XCTAssertNil(card.route)
            case ("image_pick", .imagePick(let card)):
                XCTAssertEqual(card.fallbackRows, rows)
                XCTAssertTrue(card.imageURLs.isEmpty)
            case ("schedule", .schedule(let card)):
                XCTAssertEqual(card.events.map(\.title), titles)
                XCTAssertEqual(card.events.map(\.location), details)
                XCTAssertTrue(card.events.allSatisfy { $0.start.isEmpty })
                XCTAssertTrue(card.date.isEmpty)
            case ("letter", .letter(let card)):
                XCTAssertEqual(card.subject, "示例")
                XCTAssertEqual(card.body, "甲\n乙 · 二\n丙 · 三\n丁")
            case ("product", .product(let card)):
                XCTAssertEqual(card.items.map(\.name), titles)
                XCTAssertEqual(card.items.map(\.spec), details)
                XCTAssertTrue(card.items.allSatisfy { $0.price.isEmpty })
            case ("hotel", .hotel(let card)):
                XCTAssertEqual(card.rooms.map(\.name), titles)
                XCTAssertEqual(card.rooms.map(\.bed), details)
                XCTAssertNil(card.staySummary)
                XCTAssertTrue(card.rooms.allSatisfy { $0.totalPrice.isEmpty })
            case ("flight", .flight(let card)):
                XCTAssertEqual(card.flights.compactMap(\.flightNumber), titles)
                XCTAssertEqual(card.flights.map(\.route), details)
                XCTAssertTrue(card.flights.allSatisfy { $0.departTime.isEmpty && $0.arriveTime.isEmpty && $0.price.isEmpty })
            default:
                XCTFail("Wrong presentation for \(kind)")
            }
        }
    }

    func testListActionsAndNoEightRowTruncation() throws {
        var rows = (0..<9).map { ["title": "条目\($0)"] }
        rows.append(["kind": "link", "title": "官网", "url": "https://example.org/"])
        rows.append(["kind": "reply", "title": "路线", "subtitle": "步行", "send_text": "步行去"])
        rows.append(["kind": "link", "title": "不可信", "url": "file:///private/file"])
        guard case let .list(card) = try payload("list", ["title": "内层", "rows": rows], title: "外层")
        else { return XCTFail() }
        XCTAssertEqual(card.title, "外层")
        XCTAssertEqual(card.rows.count, 12)
        XCTAssertEqual(card.rows[9], ChatListRow(kind: .link, title: "官网", url: "https://example.org/"))
        XCTAssertEqual(card.rows[10], ChatListRow(kind: .reply, title: "路线", subtitle: "步行", sendText: "步行去"))
        XCTAssertEqual(card.rows[11], ChatListRow(title: "不可信"))
    }

    func testMapCoordinatesAndRouteMustBeRealAndComplete() throws {
        let places: [[String: Any]] = [
            ["name": "甲", "address": "东门", "lat": 31.1, "lng": 121.2, "rating": 4.5],
            ["name": "乙", "address": "西门", "lat": 99, "lng": 120]
        ]
        let route = [["lat": 31.1, "lng": 121.2], ["lat": 31.2, "lng": 121.3]]
        guard case let .map(card) = try payload("map", ["places": places, "route": route]) else { return XCTFail() }
        XCTAssertEqual(card.places, [ChatMapPlace(name: "甲", address: "东门", lat: 31.1, lng: 121.2, rating: 4.5)])
        XCTAssertEqual(card.fallbackRows, [ChatListRow(title: "乙", subtitle: "西门")])
        XCTAssertEqual(card.route?.count, 2)
        let broken = [route[0], ["lat": 31.0, "lng": 200.0], route[1]]
        guard case let .map(partial) = try payload("map", ["places": places, "route": broken]) else { return XCTFail() }
        XCTAssertNil(partial.route)
    }

    func testImageChoicesAndUnsafeURLDoNotChangeChoiceNumber() throws {
        let urls = ["https://example.org/1.jpg", "https://example.org/2.jpg"]
        guard case let .imagePick(card) = try payload("image_pick", [
            "image_urls": urls, "allow_multiple": true, "items": ["白色", "橙色"]
        ]) else { return XCTFail() }
        XCTAssertEqual(card.imageURLs, urls)
        XCTAssertTrue(card.allowMultiple)
        XCTAssertEqual(card.fallbackRows.map(\.title), ["白色", "橙色"])
        guard case let .imagePick(unsafe) = try payload("image_pick", [
            "image_urls": ["file:///private/icon", urls[1]], "items": ["白色", "橙色"]
        ]) else { return XCTFail() }
        XCTAssertTrue(unsafe.imageURLs.isEmpty)
        XCTAssertEqual(unsafe.fallbackRows.count, 2)
    }

    func testScheduleAndLetterPreserveStructuredFields() throws {
        guard case let .schedule(schedule) = try payload("schedule", [
            "date": "2026-12-01", "title": "日程", "is_sample": true,
            "events": [["start": "09:00", "end": "10:00", "title": "开会", "location": "线上", "icon": "video"]]
        ]) else { return XCTFail() }
        XCTAssertEqual(schedule.date, "2026-12-01")
        XCTAssertTrue(schedule.isSample)
        XCTAssertEqual(schedule.events, [ChatScheduleEvent(start: "09:00", end: "10:00", title: "开会",
                                                          location: "线上", icon: "video")])
        guard case let .schedule(empty) = try payload("schedule", ["date": "2026-12-01", "events": []])
        else { return XCTFail() }
        XCTAssertTrue(empty.events.isEmpty)
        guard case let .letter(letter) = try payload("letter", [
            "subject": "简报", "salutation": "你好", "body": "第一行\\n第二行", "signoff": "天天",
            "date": "12-01", "briefing_id": "morning"
        ]) else { return XCTFail() }
        XCTAssertEqual(letter, ChatLetterCard(id: "c", subject: "简报", salutation: "你好", body: "第一行\n第二行",
                                              signoff: "天天", date: "12-01", briefingID: "morning"))
    }

    func testLiveToolAlternateFieldsKeepDepartureArrivalAndCartTotal() throws {
        guard case .flight(let flight) = try payload("flight", ["flights": [
            ["flight_number": "XX123", "departure_time": "08:30", "arrival_time": "11:15"]
        ]]), case .cart(let cart) = try payload("product", [
            "lines": [["name": "水杯", "product": "水杯", "price": "39", "quantity": 2]],
            "total": "78"
        ]) else { return XCTFail() }
        XCTAssertEqual(flight.flights.first?.departTime, "08:30")
        XCTAssertEqual(flight.flights.first?.arriveTime, "11:15")
        XCTAssertEqual(cart.totalPrice, "78")
    }

    func testProductsAndCartUseOneTransportType() throws {
        let item = ["id": "same", "name": "水杯", "price": "¥88", "merchant": "甲店", "spec": "350 mL",
                    "url": "https://example.org/product", "image_url": "https://example.org/cup.jpg"]
        guard case let .product(flat) = try payload("product", item),
              case let .product(many) = try payload("product", ["items": [item, item]])
        else { return XCTFail() }
        XCTAssertEqual(flat.items.first, many.items.first)
        XCTAssertEqual(Set(many.items.map(\.id)).count, 2)
        XCTAssertEqual(many.items.first?.merchant, "甲店")
        XCTAssertEqual(many.items.first?.productURL, item["url"])
        guard case let .cart(cart) = try payload("product", [
            "lines": [["product": item, "quantity": 2]], "total_price": "¥176", "checkout_url": "https://example.org/pay"
        ]) else { return XCTFail() }
        XCTAssertEqual(cart.totalPrice, "¥176")
        XCTAssertEqual(cart.checkoutURL, "https://example.org/pay")
        XCTAssertEqual(cart.lines.first?.quantity, 2)
        XCTAssertEqual(cart.lines.first?.product, flat.items.first)
        guard case let .cart(incomplete) = try payload("product", [
            "layout": "cart", "items": ["一", ["title": "二", "detail": "备注"]], "checkout_url": "custom://pay"
        ]) else { return XCTFail() }
        XCTAssertEqual(incomplete.lines.map(\.quantity), [0, 0])
        XCTAssertEqual(incomplete.lines.last?.product.spec, "备注")
        XCTAssertTrue(incomplete.totalPrice.isEmpty)
        XCTAssertNil(incomplete.checkoutURL)
        XCTAssertNil(CardFence.makeText(id: "c", kind: "cart", title: nil, data: [:]))
    }

    func testHotelAndFlightKeepBookingDetails() throws {
        guard case let .hotel(hotel) = try payload("hotel", [
            "hotel_id": "h1", "name": "酒店", "location": "市中心", "rating": 4.6,
            "stay": ["check_in": "12-01", "check_out": "12-03"],
            "rooms": [["name": "双人间", "bed": "双床", "cancellation": "不可取消", "total_price": "¥1280"]]
        ]) else { return XCTFail() }
        XCTAssertEqual(hotel.staySummary, "12-01 → 12-03")
        XCTAssertEqual(hotel.rooms, [ChatHotelRoom(name: "双人间", bed: "双床", cancellation: "不可取消", totalPrice: "¥1280")])
        guard case let .flight(flight) = try payload("flight", [
            "flights": [["airline": "东航", "flight_number": "MU5137", "depart_time": "08:00", "arrive_time": "10:25",
                         "route": "SHA → PEK", "stops": "直飞", "price": "¥680", "seats_left": "2"]]
        ]) else { return XCTFail() }
        XCTAssertEqual(flight.flights, [ChatFlightLeg(airline: "东航", flightNumber: "MU5137", departTime: "08:00",
                                                     arriveTime: "10:25", route: "SHA → PEK", stops: "直飞", price: "¥680", seatsLeft: "2")])
    }

    func testRejectUnsafeLinksAndKeepFileDeliverySeparate() throws {
        for raw in ["data:text/plain,text", "ftp://example.org/x", "https://user:pwd@example.org", "https:///file",
                    "custom://x", "file:///x", "https:\\example.org", "https://example.org/\n"] {
            XCTAssertNil(CardFence.nativeURL(raw), raw)
        }
        let file = try XCTUnwrap(CardFence.parse(#"{"id":"f","kind":"file","data":{"delivery_id":"x"}}"#))
        XCTAssertEqual(file.deliveryID, "x")
        XCTAssertNil(file.nativePayload)
    }
}
