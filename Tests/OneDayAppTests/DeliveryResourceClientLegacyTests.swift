import Foundation
import XCTest
@testable import OneDayApp
import OneDayCore

final class DeliveryResourceClientLegacyTests: XCTestCase {
    private let config = ServerConfig(rawInput: "https://hermes.example.test")!
    private let validID = "dlv_0123456789abcdef0123"

    func testMissingKeyUsesPureCookieOnly() async throws {
        let probe = LegacyRequestProbe(outcomes: [
            .status(200, body: Data("file".utf8)),
        ])

        let data = try await readLegacy(key: "", id: validID, probe: probe)

        XCTAssertEqual(data, Data("file".utf8))
        XCTAssertEqual(probe.requests.count, 1)
        XCTAssertNil(
            probe.requests[0].value(forHTTPHeaderField: "Authorization"),
            "无钥时纯 cookie，不带 Bearer"
        )
    }

    func testDashboard404FallsBackThroughCookieToGateway() async throws {
        let probe = LegacyRequestProbe(outcomes: [
            .status(404), .status(404),
            .status(200, body: Data("file".utf8)),
        ])

        let data = try await readLegacy(key: "test-key", id: validID, probe: probe)

        XCTAssertEqual(data, Data("file".utf8))
        XCTAssertEqual(probe.requests.compactMap(\.url), [
            config.endpoint("/api/oneday-bridge/deliveries/" + validID),
            config.endpoint("/api/oneday-bridge/deliveries/" + validID),
            config.gatewayEndpoint("/v1/oneday/deliveries/" + validID),
        ])
        XCTAssertNotNil(probe.requests[0].value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(
            probe.requests[1].value(forHTTPHeaderField: "Authorization"),
            "第二路纯 cookie"
        )
        XCTAssertNotNil(probe.requests[2].value(forHTTPHeaderField: "Authorization"))
    }

    func testBearer401FallsBackToPureCookie() async throws {
        // S1 同病：dashboard 见旧 Bearer 判 401，新鲜
        // cookie 不许连带判死——同路去 Bearer 再试
        let probe = LegacyRequestProbe(outcomes: [
            .status(401), .status(200, body: Data("file".utf8)),
        ])

        let data = try await readLegacy(key: "stale-key", id: validID, probe: probe)

        XCTAssertEqual(data, Data("file".utf8))
        XCTAssertEqual(probe.requests.count, 2)
        XCTAssertNil(probe.requests[1].value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(probe.requests[0].url, probe.requests[1].url)
    }

    func testCookie401FallsBackToGatewayBearer() async throws {
        let probe = LegacyRequestProbe(outcomes: [
            .status(401), .status(401),
            .status(200, body: Data("file".utf8)),
        ])

        let data = try await readLegacy(key: "test-key", id: validID, probe: probe)

        XCTAssertEqual(data, Data("file".utf8))
        XCTAssertEqual(probe.requests.count, 3)
        XCTAssertEqual(
            probe.requests[2].url,
            config.gatewayEndpoint("/v1/oneday/deliveries/" + validID)
        )
    }

    func testForbiddenAndServerErrorsDoNotFallBack() async {
        for status in [403, 500] {
            let probe = LegacyRequestProbe(outcomes: [.status(status)])
            do {
                _ = try await readLegacy(key: "test-key", id: validID, probe: probe)
                XCTFail("Expected HTTP \(status) to fail")
            } catch {
                XCTAssertEqual(probe.requests.count, 1, "HTTP \(status) must not fall back")
            }
        }
    }

    func testHTMLShell200IsNotDeliveryData() async throws {
        // 纯原生部署 /v1/oneday/* 落 dashboard SPA：
        // 200+HTML 不是交付数据，须按 404 终局
        let html = Data("<!doctype html><html><title>Hermes</title>".utf8)
        let probe = LegacyRequestProbe(outcomes: [
            .status(404), .status(404), .status(200, body: html),
        ])
        do {
            _ = try await readLegacy(key: "test-key", id: validID, probe: probe)
            XCTFail("HTML shell must not be returned as delivery data")
        } catch let error as HermesError {
            guard case .unexpectedStatus(_, 404) = error else {
                return XCTFail("expected 404, got \(error)")
            }
        }
        XCTAssertEqual(probe.requests.count, 3)
    }

    func testNetworkErrorDoesNotFallBack() async {
        let probe = LegacyRequestProbe(outcomes: [.failure(LegacyNetworkFailure())])

        do {
            _ = try await readLegacy(key: "test-key", id: validID, probe: probe)
            XCTFail("Expected network error")
        } catch {
            XCTAssertEqual(probe.requests.count, 1)
        }
    }

    func testInvalidIDAndPathAreRejectedBeforeRequest() async {
        let invalidIDProbe = LegacyRequestProbe(outcomes: [])
        do {
            _ = try await readLegacy(key: "test-key", id: "dlv_invalid", probe: invalidIDProbe)
            XCTFail("Expected invalid ID to fail")
        } catch {
            XCTAssertTrue(invalidIDProbe.requests.isEmpty)
        }

        let invalidPathProbe = LegacyRequestProbe(outcomes: [])
        do {
            _ = try await DeliveryResourceClient.readLegacy(
                config: config, key: "test-key", id: validID, suffix: "/unexpected",
                send: { request in try await invalidPathProbe.send(request) }
            )
            XCTFail("Expected invalid resource path to fail")
        } catch {
            XCTAssertTrue(invalidPathProbe.requests.isEmpty)
        }
    }

    private func readLegacy(key: String, id: String, probe: LegacyRequestProbe) async throws -> Data {
        try await DeliveryResourceClient.readLegacy(
            config: config, key: key, id: id, suffix: "",
            send: { request in try await probe.send(request) }
        )
    }
}

private struct LegacyNetworkFailure: Error, Sendable {}

private final class LegacyRequestProbe: @unchecked Sendable {
    enum Outcome {
        case status(Int, body: Data = Data())
        case failure(any Error)
    }

    private let lock = NSLock()
    private var storedRequests: [URLRequest] = []
    private var outcomes: [Outcome]

    init(outcomes: [Outcome]) {
        self.outcomes = outcomes
    }

    var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return storedRequests
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let outcome = takeNextOutcome(for: request)
        switch outcome {
        case .status(let status, let body):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil
            )!
            return (body, response)
        case .failure(let error):
            throw error
        }
    }

    private func takeNextOutcome(for request: URLRequest) -> Outcome {
        lock.lock()
        defer { lock.unlock() }
        storedRequests.append(request)
        guard !outcomes.isEmpty else { return .failure(LegacyNetworkFailure()) }
        return outcomes.removeFirst()
    }
}

/// 文件专题①：delivery_id 三形态路线判定＋查无
/// 降级文案不露裸号（SHA 此前判 recordGone 且
/// notFound 面把裸 SHA 摆进气泡）
@MainActor
final class DeliveryRouteTests: XCTestCase {
    private let sha = String(repeating: "a1", count: 32)

    func testRouteThreeShapes() {
        XCTAssertEqual(
            DeliveryResourceClient.route(for: sha), .catalogTicket)
        XCTAssertEqual(
            DeliveryResourceClient.route(
                for: "dlv_0123456789abcdef0123"),
            .legacyRegistry)
        XCTAssertEqual(
            DeliveryResourceClient.route(for: "/opt/data/报告.pdf"),
            .workspacePath)
    }

    func testRouteGoneShapes() {
        for id in ["", "relative/path.pdf", "dlv_invalid",
                   String(repeating: "A", count: 64),
                   String(repeating: "a", count: 63)] {
            XCTAssertEqual(
                DeliveryResourceClient.route(for: id), .gone, id)
        }
    }

    func testNotFoundTextNeverExposesMachineIDs() {
        XCTAssertEqual(
            AssistantDeliveryItem.notFoundText(for: sha),
            "附件已不在服务器上")
        XCTAssertEqual(
            AssistantDeliveryItem.notFoundText(
                for: "dlv_0123456789abcdef0123"),
            "附件已不在服务器上")
        // 路径本身有信息量，原样显示
        XCTAssertEqual(
            AssistantDeliveryItem.notFoundText(
                for: "/opt/data/报告.pdf"),
            "/opt/data/报告.pdf")
    }

    func testCatalog404MapsToRecordGone() {
        XCTAssertTrue(DeliveryResourceClient.isNotFound(
            .unexpectedStatus(endpoint: "资源库", status: 404)))
        XCTAssertTrue(DeliveryResourceClient.isNotFound(
            .serverError(endpoint: "资源库", status: 404, code: "x")))
        XCTAssertFalse(DeliveryResourceClient.isNotFound(
            .unexpectedStatus(endpoint: "资源库", status: 500)))
        XCTAssertFalse(DeliveryResourceClient.isNotFound(
            .unexpectedStatus(endpoint: "资源库", status: 401)))
    }
}
