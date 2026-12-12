import Foundation
import OneDayCore
import XCTest
@testable import OneDayApp

/// 文件上传覆盖确认钉测（2026-12-12 保数据）：
/// 旧形态同名预检失败（try? 吞错）直传
/// overwrite:true，确认可跳过。本组以脚本动作直
/// 驱 FileUploadPerformer 状态机，钉 overwrite
/// 实参：默认恒 false、检查失败零上传、服务端报
/// 冲突转确认、只有确认续传才 true。
@MainActor
final class FileUploadPerformerTests: XCTestCase {

    /// 脚本服务端：目录条目表＋上传记录＋可注入错
    private final class ScriptedServer {
        var entries: [WorkspaceFileEntry] = []
        var listingError: Error?
        var uploadError: Error?
        var makeDirectoryError: Error?
        private(set) var uploads: [(path: String, overwrite: Bool)] = []
        private(set) var listingCalls = 0

        func operations() -> FileUploadPerformer.Operations {
            FileUploadPerformer.Operations(
                listing: { _ in
                    self.listingCalls += 1
                    if let listingError = self.listingError {
                        throw listingError
                    }
                    return try Self.listing(entries: self.entries)
                },
                makeDirectory: { _ in
                    if let makeDirectoryError = self.makeDirectoryError {
                        throw makeDirectoryError
                    }
                },
                upload: { path, _, overwrite in
                    self.uploads.append((path, overwrite))
                    if let uploadError = self.uploadError {
                        throw uploadError
                    }
                    let name = (path as NSString).lastPathComponent
                    self.entries.removeAll { $0.name == name }
                    self.entries.append(WorkspaceFileEntry(
                        name: name, path: path, isDirectory: false,
                        size: 3, mtime: nil, mimeType: nil
                    ))
                }
            )
        }

        private static func listing(
            entries: [WorkspaceFileEntry]
        ) throws -> FilesListing {
            let rows = entries.map { entry in
                "{\"name\": \"\(entry.name)\", "
                    + "\"path\": \"\(entry.path)\", "
                    + "\"is_directory\": \(entry.isDirectory), "
                    + "\"size\": \(entry.size.map(String.init) ?? "null")}"
            }.joined(separator: ",")
            return try JSONDecoder().decode(
                FilesListing.self,
                from: Data(
                    "{\"path\": \"/opt/data\", \"entries\": [\(rows)]}"
                        .utf8
                )
            )
        }
    }

    private func entry(
        name: String, isDirectory: Bool = false, size: Int64? = 9
    ) -> WorkspaceFileEntry {
        WorkspaceFileEntry(
            name: name, path: "/opt/data/\(name)",
            isDirectory: isDirectory, size: size,
            mtime: nil, mimeType: nil
        )
    }

    private let payload = Data([1, 2, 3])

    /// 场景复现：预检 listing 失败——旧形态继续
    /// overwrite:true 上传；新形态停下明示、零上传
    func testPrepareStopsWhenNameCheckFails() async {
        let server = ScriptedServer()
        server.entries = [entry(name: "a.txt")]
        server.listingError = HermesError.transientNetwork
        let outcome = await FileUploadPerformer.prepare(
            operations: server.operations(), name: "a.txt",
            data: payload, targetDirectory: "/opt/data",
            ensureDirectory: false
        )
        guard case .finished(let message, let confirmed) = outcome
        else { return XCTFail("应停下明示，实际 \(outcome)") }
        XCTAssertFalse(confirmed)
        XCTAssertTrue(message.contains("没查清"), message)
        XCTAssertTrue(message.contains("没上传"), message)
        XCTAssertTrue(server.uploads.isEmpty)
    }

    /// 无同名直传：overwrite 恒 false
    func testPrepareUploadsWithoutOverwriteWhenNoClash() async {
        let server = ScriptedServer()
        server.entries = [entry(name: "other.txt")]
        let outcome = await FileUploadPerformer.prepare(
            operations: server.operations(), name: "a.txt",
            data: payload, targetDirectory: "/opt/data",
            ensureDirectory: false
        )
        guard case .finished(_, let confirmed) = outcome
        else { return XCTFail("应直传完成，实际 \(outcome)") }
        XCTAssertTrue(confirmed)
        XCTAssertEqual(server.uploads.map(\.overwrite), [false])
    }

    /// 预检命中同名文件：零上传、回待确认；用户确
    /// 认后续传才 overwrite=true
    func testPrepareNeedsConfirmationThenConfirmedUploadOverwrites()
        async
    {
        let server = ScriptedServer()
        server.entries = [entry(name: "a.txt")]
        let outcome = await FileUploadPerformer.prepare(
            operations: server.operations(), name: "a.txt",
            data: payload, targetDirectory: "/opt/data",
            ensureDirectory: false
        )
        XCTAssertEqual(
            outcome, .needsOverwrite(name: "a.txt", data: payload)
        )
        XCTAssertTrue(server.uploads.isEmpty)

        let confirmed = await FileUploadPerformer.upload(
            operations: server.operations(), name: "a.txt",
            data: payload, targetDirectory: "/opt/data",
            overwriteConfirmed: true
        )
        guard case .finished(_, let done) = confirmed
        else { return XCTFail("确认续传应完成，实际 \(confirmed)") }
        XCTAssertTrue(done)
        XCTAssertEqual(server.uploads.map(\.overwrite), [true])
    }

    /// 预检漏检（竞态：预检后同名才出现）服务端报
    /// 冲突：转待确认，绝不自行覆盖重传
    func testServerConflictTurnsIntoConfirmation() async {
        let server = ScriptedServer()
        server.uploadError = HermesError.unexpectedStatus(
            endpoint: "文件上传", status: 409
        )
        let outcome = await FileUploadPerformer.prepare(
            operations: server.operations(), name: "a.txt",
            data: payload, targetDirectory: "/opt/data",
            ensureDirectory: false
        )
        XCTAssertEqual(
            outcome, .needsOverwrite(name: "a.txt", data: payload)
        )
        XCTAssertEqual(server.uploads.map(\.overwrite), [false])
    }

    /// 服务端非冲突错误：如实报失败，不转确认、不
    /// 覆盖重传
    func testServerNonConflictErrorFailsWithoutOverwrite() async {
        let server = ScriptedServer()
        server.uploadError = HermesError.unexpectedStatus(
            endpoint: "文件上传", status: 500
        )
        let outcome = await FileUploadPerformer.prepare(
            operations: server.operations(), name: "a.txt",
            data: payload, targetDirectory: "/opt/data",
            ensureDirectory: false
        )
        guard case .finished(_, let confirmed) = outcome
        else { return XCTFail("应报失败，实际 \(outcome)") }
        XCTAssertFalse(confirmed)
        XCTAssertEqual(server.uploads.map(\.overwrite), [false])
    }

    /// 同名文件夹：停下明示、零上传
    func testSameNameDirectoryBlocks() async {
        let server = ScriptedServer()
        server.entries = [entry(name: "a.txt", isDirectory: true)]
        let outcome = await FileUploadPerformer.prepare(
            operations: server.operations(), name: "a.txt",
            data: payload, targetDirectory: "/opt/data",
            ensureDirectory: false
        )
        guard case .finished(let message, _) = outcome
        else { return XCTFail("应停下明示，实际 \(outcome)") }
        XCTAssertTrue(message.contains("同名文件夹"), message)
        XCTAssertTrue(server.uploads.isEmpty)
    }

    /// 保目录失败：停下明示、零上传（旧形态吞错后
    /// 照样 overwrite 上传）
    func testEnsureDirectoryFailureStops() async {
        let server = ScriptedServer()
        server.listingError = HermesError.unexpectedStatus(
            endpoint: "文件列表", status: 404
        )
        server.makeDirectoryError = HermesError.transientNetwork
        let outcome = await FileUploadPerformer.prepare(
            operations: server.operations(), name: "a.txt",
            data: payload, targetDirectory: "/opt/data/uploads",
            ensureDirectory: true
        )
        guard case .finished(let message, _) = outcome
        else { return XCTFail("应停下明示，实际 \(outcome)") }
        XCTAssertTrue(message.contains("没上传"), message)
        XCTAssertTrue(server.uploads.isEmpty)
    }
}
