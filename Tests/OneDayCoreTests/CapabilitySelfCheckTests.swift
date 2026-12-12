import OneDayCore
import XCTest

final class CapabilitySelfCheckTests: XCTestCase {
    private let statusJSON = """
    {
      "version": "0.23.0", "release_date": "2026.9.24",
      "config_version": 52, "latest_config_version": 52,
      "can_update_hermes": false,
      "gateway_running": true, "gateway_state": "running",
      "gateway_platforms": {
        "api_server": {"state": "connected"}
      },
      "overall": "ok",
      "components": {
        "gateway": {"status": "ok", "state": "running"},
        "dashboard": {
          "status": "ok", "recent_unhandled_errors": 0,
          "last_error_at": null, "selftest": "passing"
        },
        "storage": {"status": "ok"},
        "platforms": {"status": "ok", "configured": 1, "connected": 1}
      },
      "disk": {
        "pressure": "ok", "total_mb": 102400,
        "free_mb": 40000, "used_percent": 60.9
      },
      "memory": {
        "pressure": "ok", "gateway_rss_mb": 512.5,
        "system_total_mb": 8192, "system_available_mb": 4096
      }
    }
    """

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    private func row(
        _ report: SelfCheckReport, _ id: String
    ) -> SelfCheckRow {
        guard let found = report.rows.first(where: { $0.id == id })
        else {
            XCTFail("缺行 \(id)")
            return SelfCheckRow(id: id, title: id, status: .unprobed)
        }
        return found
    }

    func testStatusDecodesSelfCheckExpansion() throws {
        let status = try decode(ServerStatus.self, statusJSON)
        XCTAssertEqual(status.version, "0.23.0")
        XCTAssertEqual(status.configVersion, 52)
        XCTAssertEqual(status.latestConfigVersion, 52)
        XCTAssertEqual(status.canUpdateHermes, false)
        XCTAssertEqual(status.overall, "ok")
        XCTAssertEqual(status.components?.gateway?.state, "running")
        XCTAssertEqual(
            status.components?.dashboard?.recentUnhandledErrors, 0
        )
        XCTAssertEqual(status.components?.platforms?.connected, 1)
        XCTAssertEqual(status.components?.platforms?.configured, 1)
        XCTAssertEqual(status.disk?.usedPercent, 60.9)
        XCTAssertEqual(status.memory?.pressure, "ok")
    }

    func testConnectedDashboardDoesNotRequireMessagingGateway() throws {
        let status = try decode(ServerStatus.self, """
        {"version":"1.0.2","gateway_running":false,"gateway_state":"stopped",
         "components":{"dashboard":{"status":"ok"},"storage":{"status":"ok"},
         "gateway":{"status":"degraded"},"platforms":{"status":"degraded"}}}
        """)
        let report = SelfCheckReportBuilder.dashboard(
            status: .success(status), credential: .success(()), checkedAt: Date()
        )
        XCTAssertEqual(report.groups.map(\.id), ["connection", "service"])
        XCTAssertEqual(row(report, "credential").status, .ok)
        XCTAssertEqual(report.warnCount, 0)
        XCTAssertEqual(report.probedCount, 4)
    }

    func testUnauthorizedDoesNotMarkServerUnreachable() throws {
        let status = try decode(ServerStatus.self, statusJSON)
        let report = SelfCheckReportBuilder.dashboard(
            status: .success(status), credential: .failure(.unauthorized), checkedAt: Date()
        )
        XCTAssertEqual(row(report, "reachable").status, .ok)
        XCTAssertEqual(row(report, "credential").status, .warn)
        XCTAssertEqual(report.warnCount, 1)
    }

    func testStorageFailureIsSeparateFromLogin() throws {
        let status = try decode(ServerStatus.self, """
        {"version":"1.0.2","components":{"dashboard":{"status":"ok"},
         "storage":{"status":"degraded","reason":"corrupt"}}}
        """)
        let report = SelfCheckReportBuilder.dashboard(
            status: .success(status), credential: .success(()), checkedAt: Date()
        )
        XCTAssertEqual(row(report, "componentStorage").reason, "存储损坏")
        XCTAssertEqual(row(report, "credential").status, .ok)
        XCTAssertEqual(report.warnCount, 1)
    }

    func testPreloginFailureOnlyReportsReachability() {
        let report = SelfCheckReportBuilder.dashboard(
            status: .failure(.unreachable), credential: .notAttempted, checkedAt: Date()
        )
        XCTAssertEqual(row(report, "credential").status, .unprobed)
        XCTAssertEqual(row(report, "reachable").reason, SelfCheckFailure.unreachable.reasonText)
        XCTAssertEqual(report.warnCount, 1)
    }

    func testNothingProbedIsNotGreen() {
        let report = SelfCheckReportBuilder.dashboard(
            status: .notAttempted, credential: .notAttempted, checkedAt: Date()
        )
        XCTAssertEqual(report.probedCount, 0)
        XCTAssertEqual(report.overallWord, "未检出")
    }
}
