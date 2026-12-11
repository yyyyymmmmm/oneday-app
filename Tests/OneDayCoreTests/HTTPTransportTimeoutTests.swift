import XCTest
@testable import OneDayCore

/// 卡死横扫线 C 高优先 A1/A2 钉：标准会话等连通性
/// 必须有 resource 总时限封顶；不等待会话不得等
/// 连通性；长任务会话总时限派生、流式不封总时限。
final class HTTPTransportTimeoutTests: XCTestCase {
    func testStandardSessionHasResourceCap() {
        let config = OneDayHTTPTransport.shared
            .standardSession.configuration
        XCTAssertTrue(config.waitsForConnectivity)
        XCTAssertEqual(config.timeoutIntervalForRequest, 30)
        XCTAssertEqual(config.timeoutIntervalForResource, 45)
    }

    func testImmediateSessionDoesNotWaitForConnectivity() {
        let config = OneDayHTTPTransport.shared
            .immediateSession.configuration
        XCTAssertFalse(config.waitsForConnectivity)
        XCTAssertEqual(config.timeoutIntervalForRequest, 30)
        XCTAssertEqual(config.timeoutIntervalForResource, 45)
    }

    func testMakeSessionDerivesResourceCap() {
        let upload = OneDayHTTPTransport.makeSession(
            timeout: 180, waitsForConnectivity: true
        )
        defer { upload.finishTasksAndInvalidate() }
        XCTAssertEqual(
            upload.configuration.timeoutIntervalForResource, 360
        )
        let explicit = OneDayHTTPTransport.makeSession(
            timeout: 10, resourceTimeout: 25
        )
        defer { explicit.finishTasksAndInvalidate() }
        XCTAssertEqual(
            explicit.configuration.timeoutIntervalForResource, 25
        )
        XCTAssertFalse(
            explicit.configuration.waitsForConnectivity
        )
    }

    func testStreamSessionHasNoResourceCap() {
        let config = OneDayHTTPTransport.shared
            .streamSession.configuration
        XCTAssertFalse(config.waitsForConnectivity)
        XCTAssertEqual(config.timeoutIntervalForRequest, 600)
        // 系统缺省 resource 为 7 天量级：流式只靠空闲
        // 超时收口，不封总时限
        XCTAssertGreaterThan(
            config.timeoutIntervalForResource, 600
        )
    }
}
