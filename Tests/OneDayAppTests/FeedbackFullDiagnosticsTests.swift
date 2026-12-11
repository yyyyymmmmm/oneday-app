import OneDayCore
import XCTest
@testable import OneDayApp

/// 反馈诊断全文钉（2026-12-02，用户亲点「日志只能复制、
/// 提交/复制都不全」）：①超限截尾必须明示——单文件超
/// 512KB 截断后末尾留「已截断：原文共 N 字节」、N 为
/// 原文真实字节数，不许静默丢字；②留痕全量入附——
/// 组装层不许再 suffix(10) 式截断，留存多少进多少；
/// ③契约上限（≤5 文件／总 ≤2MB）与 diagnostic_files
/// 蛇形键不许回漂；④留痕附件过脱敏门（URL 整词抹除）
final class FeedbackFullDiagnosticsTests: XCTestCase {

    // MARK: - 超限截尾有明示

    func testOversizeFileTruncatedWithMarker() {
        let big = String(repeating: "a", count: 600_000)
        let result = FeedbackDiagnosticPackage.build(
            entries: [(filename: "crash-1.txt", text: big)]
        )
        XCTAssertEqual(result.files.count, 1)
        let file = result.files[0]
        XCTAssertLessThanOrEqual(
            file.decodedByteCount, FeedbackDiagnosticPackage.maxFileBytes
        )
        let text = file.decodedText ?? ""
        XCTAssertTrue(
            text.hasSuffix("已截断：原文共 600000 字节"),
            "截断必须在文件末尾明示且 N 为原文真实字节数"
        )
        XCTAssertTrue(text.hasPrefix("aaaa"))
    }

    func testUndersizeFilePassesThroughUntouched() {
        let small = "短短一行留痕"
        let result = FeedbackDiagnosticPackage.build(
            entries: [(filename: "chat-diag-traces.txt", text: small)]
        )
        XCTAssertEqual(result.files.first?.decodedText, small)
        XCTAssertTrue(result.omittedFilenames.isEmpty)
    }

    // MARK: - 留痕全量入附

    func testAllTraceLinesIncludedNoSuffixCut() {
        let lines = (1...20).map { "留痕第\($0)行" }
        let result = FeedbackDiagnosticPackage.build(
            entries: [(
                filename: "chat-diag-traces.txt",
                text: lines.joined(separator: "\n")
            )]
        )
        let text = result.files.first?.decodedText ?? ""
        XCTAssertTrue(text.contains("留痕第1行"), "最早一行不许被 suffix 截断砍掉")
        XCTAssertTrue(text.contains("留痕第20行"))
        XCTAssertEqual(text.components(separatedBy: "\n").count, 20)
    }

    // MARK: - 契约上限

    func testCountAndTotalCapsHonored() {
        // 2026-12-02 组包约束改钉：总量闸是解码前
        // 1.5MB（给 base64 膨胀与截图留余量），不是
        // 服务端 2MB 原始闸——6 份 400KB 只装得下 3 份
        let chunk = String(repeating: "b", count: 400_000)
        let entries = (1...6).map {
            (filename: "f\($0).txt", text: chunk)
        }
        let result = FeedbackDiagnosticPackage.build(entries: entries)
        XCTAssertLessThanOrEqual(
            result.files.count, FeedbackDiagnosticPackage.maxFileCount
        )
        let total = result.files.reduce(0) { $0 + $1.decodedByteCount }
        XCTAssertLessThanOrEqual(total, 1_572_864)
        XCTAssertEqual(result.files.count, 3)
        // 装不下的必须记名交回，不许无声消失；顺序即
        // 优先级（在前者先装）
        XCTAssertEqual(
            result.omittedFilenames, ["f4.txt", "f5.txt", "f6.txt"]
        )
    }

    @MainActor
    func testOmittedFilenamesNamedInReportIndex() {
        let report = FeedbackService.buildPlainTextReport(
            category: .bug,
            message: "测试正文",
            contact: nil,
            diagnostics: FeedbackService.collectDiagnostics(
                appState: AppState()
            ),
            includesDiagnosticFiles: true,
            omittedDiagnosticFilenames: ["chat-diag-traces.txt"]
        )
        XCTAssertTrue(report.contains("因体积上限未附"))
        XCTAssertTrue(report.contains("chat-diag-traces.txt"))
    }

    // MARK: - 载荷契约键

    func testPayloadEncodesDiagnosticFilesSnakeKey() throws {
        let payload = FeedbackSubmissionPayload(
            category: .bug,
            message: "测试",
            contact: nil,
            diagnostics: nil,
            screenshots: [],
            diagnosticFiles: [
                FeedbackDiagnosticFile(
                    filename: "crash-1.txt", base64Data: "aGk="
                )
            ],
            submittedAt: "2026-12-02T00:00:00Z"
        )
        let data = try JSONEncoder().encode(payload)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"diagnostic_files\""))
        XCTAssertTrue(json.contains("\"base64Data\""))
        XCTAssertTrue(json.contains("\"crash-1.txt\""))
        // 旧键口径不许被顺手改名（服务端既有解析）
        XCTAssertTrue(json.contains("\"clientPlatform\""))
        XCTAssertTrue(json.contains("\"screenshots\""))
    }

    // MARK: - 脱敏门（留痕附件）

    @MainActor
    func testCollectedTraceFileIsScrubbed() {
        ChatDiagTrace.record(
            "logfull-scrub-probe https://probe.example.com/secret"
        )
        let files = FeedbackService.collectDiagnosticFiles()
        let traceFile = files.first {
            $0.filename == "chat-diag-traces.txt"
        }
        XCTAssertNotNil(traceFile)
        let text = traceFile?.decodedText ?? ""
        XCTAssertTrue(text.contains("logfull-scrub-probe"))
        XCTAssertFalse(
            text.contains("probe.example.com"),
            "含 :// 的词必须整词脱敏，不许随附件外发"
        )
        XCTAssertTrue(text.contains("[已脱敏]"))
    }

    // MARK: - 正文指路只在真带附件时出现

    @MainActor
    func testReportMentionsAttachmentsOnlyWhenAttached() {
        let withFiles = FeedbackService.buildPlainTextReport(
            category: .bug,
            message: "测试正文",
            contact: nil,
            diagnostics: FeedbackService.collectDiagnostics(
                appState: AppState()
            ),
            includesDiagnosticFiles: true
        )
        XCTAssertTrue(withFiles.contains("完整日志见附件"))
        let withoutFiles = FeedbackService.buildPlainTextReport(
            category: .bug,
            message: "测试正文",
            contact: nil,
            diagnostics: nil
        )
        XCTAssertFalse(withoutFiles.contains("完整日志见附件"))
    }

    // MARK: - 结构钉（出口接线防回退）

    private func source(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: root.appendingPathComponent(relative),
            encoding: .utf8
        )
    }

    func testExportOutletsWired() throws {
        let feedbackView = try source(
            "Sources/OneDayApp/FeedbackView.swift"
        )
        XCTAssertTrue(feedbackView.contains("FileShareSheet"))
        XCTAssertTrue(feedbackView.contains("feedback-diagnostics.txt"))

        let chatDiag = try source(
            "Sources/OneDayApp/ChatDiagnosticsView.swift"
        )
        XCTAssertTrue(chatDiag.contains("chat-diagnostics.txt"))
        XCTAssertTrue(chatDiag.contains("FileShareItem.write"))

        let logs = try source("Sources/OneDayApp/LogsView.swift")
        XCTAssertTrue(logs.contains("server-logs.txt"))

        let crashes = try source(
            "Sources/OneDayApp/CrashReportsView.swift"
        )
        XCTAssertTrue(crashes.contains("crash-reports.txt"))
        XCTAssertFalse(
            crashes.contains("ShareLink(item: CrashReportStore"),
            "崩溃导出不许退回纯文本 ShareLink"
        )

        let service = try source(
            "Sources/OneDayApp/FeedbackService.swift"
        )
        XCTAssertTrue(service.contains("collectDiagnosticPackage()"))
        XCTAssertFalse(
            service.contains("suffix(10)"),
            "诊断出口不许再只取最近 10 条"
        )
    }

    /// 扩面通则结构钉（2026-12-02 用户亲定）：凡产出
    /// 诊断类文本的面一律有文件分享出口——体检、自
    /// 检、部署日志、底栏诊断、服务端
    /// 日志逐面钉住文件名与分享件，防任一面回退到
    /// 只能看屏/只能复制
    func testAllDiagnosticSurfacesHaveFileExport() throws {
        let health = try source(
            "Sources/OneDayApp/HealthCheckView.swift"
        )
        XCTAssertTrue(health.contains("health-check-report.txt"))
        XCTAssertTrue(health.contains("FileShareSheet"))

        let selfCheck = try source(
            "Sources/OneDayApp/ConnectionSelfCheckView.swift"
        )
        XCTAssertTrue(selfCheck.contains("connection-self-check.txt"))

        let deploy = try source(
            "Sources/OneDayApp/QuickDeployView.swift"
        )
        XCTAssertTrue(deploy.contains("deploy-log.txt"))


        let tabBar = try source("Sources/OneDayApp/TabBarDiag.swift")
        XCTAssertTrue(tabBar.contains("tabbar-diagnostics.txt"))
        XCTAssertFalse(
            tabBar.contains("ShareLink(item: TabBarDiagStore"),
            "底栏诊断不许退回纯文本 ShareLink"
        )
    }

    // MARK: - 自检报告组装（全文＋脱敏）

    func testSelfCheckReportTextFullAndScrubbed() {
        let report = SelfCheckReport(
            groups: [
                SelfCheckGroup(id: "g1", title: "连通", rows: [
                    SelfCheckRow(
                        id: "r1", title: "网关", status: .ok,
                        value: "https://gw.example.com", reason: nil
                    ),
                    SelfCheckRow(
                        id: "r2", title: "会话", status: .warn,
                        value: nil, reason: "回执超时"
                    ),
                ]),
            ],
            checkedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let text = SelfCheckReportText.make(report)
        XCTAssertTrue(text.contains("网关"))
        XCTAssertTrue(text.contains("会话"))
        XCTAssertTrue(text.contains("回执超时"))
        XCTAssertFalse(
            text.contains("gw.example.com"),
            "自检导出逐行过脱敏门，URL 不许裸奔"
        )
    }
}
