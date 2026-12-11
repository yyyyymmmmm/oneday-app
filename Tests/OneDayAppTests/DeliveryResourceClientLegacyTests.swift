import Foundation
import XCTest
@testable import OneDayApp
import OneDayCore

final class DeliveryResourceClientLegacyTests: XCTestCase {
    private let config = ServerConfig(rawInput: "https://hermes.example.test")!
    private let validID = "dlv_0123456789abcdef0123"

    func testMissingKeyMakesNoRequest() async {
        let probe = LegacyRequestProbe(outcomes: [])

        do {
            _ = try await readLegacy(key: "", id: validID, probe: probe)
            XCTFail("Expected no-key error")
        } catch let error as OneDayBridgeError {
            XCTAssertEqual(error, .noKey)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertTrue(probe.requests.isEmpty)
    }

    func testOnlyDashboard404FallsBackToGateway() async throws {
        let probe = LegacyRequestProbe(outcomes: [
            .status(404), .status(200, body: Data("file".utf8)),
        ])

        let data = try await readLegacy(key: "test-key", id: validID, probe: probe)

        XCTAssertEqual(data, Data("file".utf8))
        XCTAssertEqual(probe.requests.compactMap(\.url), [
            config.endpoint("/api/oneday-bridge/deliveries/" + validID),
            config.gatewayEndpoint("/v1/oneday/deliveries/" + validID),
        ])
    }

    func testAuthenticationAndServerErrorsDoNotFallBack() async {
        for status in [401, 403, 500] {
            let probe = LegacyRequestProbe(outcomes: [.status(status)])
            do {
                _ = try await readLegacy(key: "test-key", id: validID, probe: probe)
                XCTFail("Expected HTTP \(status) to fail")
            } catch {
                XCTAssertEqual(probe.requests.count, 1, "HTTP \(status) must not try the gateway")
            }
        }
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
