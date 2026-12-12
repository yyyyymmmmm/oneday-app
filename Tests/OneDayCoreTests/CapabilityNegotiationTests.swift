import OneDayCore
import XCTest

final class CapabilityNegotiationTests: XCTestCase {
    private func capabilities(_ json: String) throws -> CapabilitiesResponse {
        try JSONDecoder().decode(CapabilitiesResponse.self, from: Data(json.utf8))
    }

    func testDashboardFlagsAreIndependent() throws {
        let flags = try capabilities(#"{"features":{"settings_registry":true,"options_card":false,"activity_runs":{"status":"unknown"}}}"#)
        XCTAssertEqual(CapabilityNegotiation.settingsRegistryAvailability(flags), .available)
        XCTAssertEqual(CapabilityNegotiation.optionsCardAvailability(flags), .unavailable)
        XCTAssertNil(flags.featureFlag("activity_runs"))
        XCTAssertNil(flags.featureFlag("file_catalog"))
        XCTAssertTrue(flags.supportsFileSend)
    }

    func testMissingCapabilityInformationDoesNotReportAvailability() {
        XCTAssertEqual(CapabilityNegotiation.settingsRegistryAvailability(nil), .unknown)
        XCTAssertEqual(CapabilityNegotiation.optionsCardAvailability(nil), .unknown)
        XCTAssertEqual(CapabilityNegotiation.selfReactionsAvailability(nil), .unknown)
    }

    func testExplicitFileRestrictionsAreRespected() throws {
        let flags = try capabilities(#"{"features":{"file_send":true,"file_max_bytes":1000},"file_send":false,"file_max_bytes":123}"#)
        XCTAssertFalse(flags.supportsFileSend)
        XCTAssertEqual(flags.fileMaxBytes, 123)
        let nested = try capabilities(#"{"features":{"file_send":false,"file_max_bytes":1000}}"#)
        XCTAssertFalse(nested.supportsFileSend)
        XCTAssertEqual(nested.fileMaxBytes, 1000)
    }
}
