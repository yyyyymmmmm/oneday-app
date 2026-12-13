import OneDayCore
import XCTest

final class ServerConfigTests: XCTestCase {
    func testBareDomainGetsHTTPS() {
        let config = ServerConfig(rawInput: "your-hermes.example.com")
        XCTAssertEqual(config?.baseString, "https://your-hermes.example.com")
    }

    func testPastedAddressesUseHTTPSWithoutChangingHostPortOrWorkspace() {
        for (input, output) in [
            (" 192.168.1.8:9119 ", "https://192.168.1.8:9119"),
            ("//hermes.example.com:8443/Work/", "https://hermes.example.com:8443/Work"),
            ("hermes.local:9119/work/?next=https://example.com", "https://hermes.local:9119/work"),
            ("[fd00::1]:9119", "https://[fd00::1]:9119"),
            ("http://hermes.local:9119/", "http://hermes.local:9119")
        ] {
            XCTAssertEqual(ServerConfig(rawInput: input)?.baseString, output, input)
        }
    }

    func testTrailingSlashRemoved() {
        let config = ServerConfig(rawInput: "https://your-hermes.example.com/")
        XCTAssertEqual(config?.baseString, "https://your-hermes.example.com")
    }

    func testWhitespaceTrimmedAndHTTPPreserved() {
        let config = ServerConfig(rawInput: "  http://192.168.1.10:9119  ")
        XCTAssertEqual(config?.baseString, "http://192.168.1.10:9119")
    }

    func testQueryAndFragmentDropped() {
        let config = ServerConfig(rawInput: "https://your-hermes.example.com/?a=1#top")
        XCTAssertEqual(config?.baseString, "https://your-hermes.example.com")
    }

    func testEndpointBuilding() {
        let config = ServerConfig(rawInput: "your-hermes.example.com")
        XCTAssertEqual(config?.endpoint("/api/status").absoluteString, "https://your-hermes.example.com/api/status")
        XCTAssertEqual(config?.endpoint("/api/model/options").absoluteString, "https://your-hermes.example.com/api/model/options")
        XCTAssertEqual(config?.host, "your-hermes.example.com")
    }

    func testRelativeFileTicketsUseDashboardPortAndPreserveEncodedQuery() throws {
        let query = "?path=report%2Fa%20b.pdf&ticket=a%2Fb%2Bc%3D%3D&source=a+b"
        let paths = ["/api/plugins/oneday/files/download", "/api/files/download", "/api/files/stream"]
        for (input, dashboard) in [(9119, 9119), (8642, 9119), (19119, 19119), (18642, 19119), (10443, 10443)] {
            let config = try XCTUnwrap(ServerConfig(rawInput: "https://chat.example.com:\(input)/work/"))
            for path in paths {
                let url = try XCTUnwrap(URL(string: path + query))
                let part = FilePart(fileID: "example", fileName: "file.pdf", fileSize: 12, downloadURL: url)
                XCTAssertTrue(part.isFirstPartyTicketURL)
                XCTAssertEqual(part.resolvedDownloadURL(using: config)?.absoluteString,
                               "https://chat.example.com:\(dashboard)/work" + path + query)
            }
        }
    }

    func testAbsoluteFileTicketKeepsOriginalOriginAndPath() throws {
        let config = try XCTUnwrap(ServerConfig(rawInput: "https://chat.example.com:9119/work"))
        let url = try XCTUnwrap(URL(string: "https://files.example.com/api/files/stream?ticket=a%2Bb%3D"))
        XCTAssertEqual(config.absoluteFileURL(from: url), url)
    }

    func testAccountIsolationPreservesCaseAndUsesKeyOnlyWhenUnnamed() throws {
        var a = try XCTUnwrap(ServerConfig(rawInput: "https://EXAMPLE.com:443/Work/"))
        var b = try XCTUnwrap(ServerConfig(rawInput: "https://example.com/Work"))
        a.username = "Alice"
        b.username = "Alice"
        XCTAssertEqual(a.localAccountID(gatewayKey: "old"), b.localAccountID(gatewayKey: "new"))
        b.username = "alice"
        XCTAssertNotEqual(a.localAccountID(gatewayKey: "key"), b.localAccountID(gatewayKey: "key"))
        let unnamed = try XCTUnwrap(ServerConfig(rawInput: "https://example.com/Work"))
        XCTAssertNotEqual(unnamed.localAccountID(gatewayKey: "first"), unnamed.localAccountID(gatewayKey: "second"))
        XCTAssertNotEqual(a.canonicalAddress, ServerConfig(rawInput: "https://example.com/work")?.canonicalAddress)
    }

    func testInvalidInputs() {
        XCTAssertNil(ServerConfig(rawInput: ""))
        XCTAssertNil(ServerConfig(rawInput: "   "))
        XCTAssertNil(ServerConfig(rawInput: "ftp://example.com"))
        XCTAssertNil(ServerConfig(rawInput: "https://"))
        XCTAssertNil(ServerConfig(rawInput: "example.com:65536"))
        XCTAssertNil(ServerConfig(rawInput: "example.com:0"))
        XCTAssertNil(ServerConfig(rawInput: "https://user:pass@example.com"))
        XCTAssertNil(ServerConfig(rawInput: "example.com@elsewhere.test"))
    }
}
