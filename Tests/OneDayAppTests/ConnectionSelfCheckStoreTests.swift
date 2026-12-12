import XCTest
import OneDayCore
@testable import OneDayApp

/// 连接自检编排钉测（DESIGN §357）：失败分型映射、
/// 离线桩全景（逐项如实、不假绿）、未配密钥口径、
/// 留痕按服务器隔离。脚本化客户端走 FailingHermes-
/// Client（全方法恒 unreachable，C-13 冻结桩）
@MainActor
final class ConnectionSelfCheckStoreTests: XCTestCase {

    private func makeSummaryStore() -> SelfCheckSummaryStore {
        let suite = UserDefaults(
            suiteName: "selfcheck-tests-\(UUID().uuidString)"
        )!
        return SelfCheckSummaryStore(defaults: suite)
    }

    private var testConfig: ServerConfig {
        ServerConfig(rawInput: "https://a.test")!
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

    // MARK: - 失败分型映射

    func testClassifyMapping() {
        XCTAssertEqual(
            ConnectionSelfCheckStore.classify(
                HermesError.apiKeyRejected
            ),
            .unauthorized
        )
        XCTAssertEqual(
            ConnectionSelfCheckStore.classify(
                HermesError.unexpectedStatus(
                    endpoint: "能力接口", status: 503
                )
            ),
            .httpStatus(503)
        )
        XCTAssertEqual(
            ConnectionSelfCheckStore.classify(
                HermesError.serverError(
                    endpoint: "待批接口", status: 503,
                    code: "approval_projection_unavailable"
                )
            ),
            .serverCode("approval_projection_unavailable")
        )
        XCTAssertEqual(
            ConnectionSelfCheckStore.classify(
                HermesError.decodingFailed(endpoint: "能力接口")
            ),
            .decoding
        )
        XCTAssertEqual(
            ConnectionSelfCheckStore.classify(
                HermesError.unreachable("离线")
            ),
            .unreachable
        )
        XCTAssertEqual(
            ConnectionSelfCheckStore.classify(
                NSError(domain: "test", code: 1)
            ),
            .unreachable
        )
    }

    // MARK: - 离线全景（FailingHermesClient）

    func testRunWithUnreachableServerReportsHonestly() async throws {
        let summaryStore = makeSummaryStore()
        let store = ConnectionSelfCheckStore(
            summaryStore: summaryStore
        )
        await store.run(
            client: FailingHermesClient(), config: testConfig,
            validateSession: { throw HermesError.unreachable("离线") }
        )

        let report = try XCTUnwrap(store.report)
        XCTAssertFalse(store.isRunning)
        // 两次实际检查均失败，不得把缺失的数据判成正常。
        XCTAssertEqual(row(report, "reachable").status, .warn)
        XCTAssertEqual(
            row(report, "reachable").reason, "连不上服务器"
        )
        XCTAssertEqual(row(report, "credential").status, .warn)
        XCTAssertGreaterThan(report.warnCount, 0)
        XCTAssertEqual(
            report.overallWord, "\(report.warnCount) 项异常"
        )
        // 留痕与报告同源、按服务器隔离
        let saved = summaryStore.summary(for: "https://a.test")
        XCTAssertEqual(saved?.word, report.overallWord)
        XCTAssertEqual(saved?.warnCount, report.warnCount)
        XCTAssertNil(summaryStore.summary(for: "https://b.test"))
    }

    func testRunBeforeLoginDoesNotProbeSession() async throws {
        let store = ConnectionSelfCheckStore(
            summaryStore: makeSummaryStore()
        )
        await store.run(
            client: FailingHermesClient(), config: testConfig
        )

        let report = try XCTUnwrap(store.report)
        let credential = row(report, "credential")
        XCTAssertEqual(credential.status, .unprobed)
        XCTAssertEqual(
            credential.reason, "登录后可检查会话"
        )
        XCTAssertEqual(row(report, "reachable").status, .warn)
    }

    func testDashboardLoginWorksWithMessagingGatewayStopped() throws {
        let status = try JSONDecoder().decode(
            ServerStatus.self, from: Data(#"{"version":"1.0.2","gateway_running":false}"#.utf8)
        )
        let report = SelfCheckReportBuilder.dashboard(
            status: .success(status), credential: .success(()), checkedAt: Date()
        )
        XCTAssertEqual(row(report, "reachable").status, .ok)
        XCTAssertEqual(row(report, "credential").status, .ok)
        XCTAssertEqual(report.warnCount, 0)
    }
}
