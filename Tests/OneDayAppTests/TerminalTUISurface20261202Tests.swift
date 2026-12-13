import Foundation
import XCTest

/// 实时终端页 TUI 改版钉测（2026-12-02，用户亲裁选项一）：/api/pty 背后是
/// `hermes --tui` 不是裸 shell，裸 shell 端点在 App 连接的面板面上被面
/// 政策关死——本组钉住改版口径：①旧 shell 家具（直发 shell 命令的快捷
/// 键、整套进程注册表面）整套退役、不留死代码；②页面按 TUI 语义立形
/// （标题「Hermes 终端会话」、输入行不再自称命令）；③TUI 操作键行只留
/// Esc／Ctrl+C／Tab／方向键／Enter，全部走既有 PTY 输入通道直发控制
/// 字节；④三处入口与设置目录文案同步对齐新语义。连接层（带票拨号／
/// 失败分型）由 PTYTicketAuth20261202Tests 钉守，本组不重复。
final class TerminalTUISurface20261202Tests: XCTestCase {

    private func source(_ relative: String) throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let srcURL = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relative)
        return try String(contentsOf: srcURL, encoding: .utf8)
    }

    private var terminalView: String {
        get throws { try source("Sources/OneDayApp/HostPTYTerminalView.swift") }
    }

    // MARK: - shell 家具退役

    /// 进程注册表面整套退役：条目结构、标记解析、采样/强杀命令拼装全不许回潮
    func testProcessRegistryFurnitureRetired() throws {
        let view = try terminalView
        XCTAssertFalse(view.contains("HostProcessEntry"))
        XCTAssertFalse(view.contains("processRegistryPanel"))
        XCTAssertFalse(view.contains("__ONEDAY_PS_BEGIN__"))
        XCTAssertFalse(view.contains("ps -eo"))
        XCTAssertFalse(view.contains("nohup"))
        XCTAssertFalse(view.contains("showLaunchBgSheet"))
        XCTAssertFalse(view.contains("后台进程"))
    }

    /// 直发 shell 命令的快捷键退役：键行里不许再出现命令型键
    func testShellCommandKeysRetired() throws {
        let view = try terminalView
        XCTAssertFalse(view.contains("ls -la"))
        XCTAssertFalse(view.contains("sendRaw(\"pwd"))
        XCTAssertFalse(view.contains("kill -"))
    }

    // MARK: - TUI 语义立形

    /// 标题与输入行按终端会话口径，不再自称 shell/命令
    func testPageSemanticsAreTUISession() throws {
        let view = try terminalView
        XCTAssertTrue(view.contains(".navigationTitle(\"Hermes 终端会话\")"))
        XCTAssertTrue(view.contains("输入并回车，发送到终端会话…"))
        XCTAssertFalse(view.contains("宿主机实时终端"))
        XCTAssertFalse(view.contains("输入命令并发送"))
        // 模式切换（终端/进程双段）随进程面一并退役
        XCTAssertFalse(view.contains("modeBar"))
    }

    /// TUI 操作键齐备且都走既有 PTY 输入通道（sendRaw 直发控制字节）
    func testTUIOperationKeysRidePTYChannel() throws {
        let view = try terminalView
        XCTAssertTrue(view.contains("sendRaw(\"\\u{1B}\")"))      // Esc
        XCTAssertTrue(view.contains("sendRaw(\"\\u{03}\")"))      // Ctrl+C
        XCTAssertTrue(view.contains("sendRaw(\"\\t\")"))          // Tab
        XCTAssertTrue(view.contains("sendRaw(\"\\u{1B}[A\")"))    // ↑
        XCTAssertTrue(view.contains("sendRaw(\"\\u{1B}[B\")"))    // ↓
        XCTAssertTrue(view.contains("sendRaw(\"\\u{1B}[D\")"))    // ←
        XCTAssertTrue(view.contains("sendRaw(\"\\u{1B}[C\")"))    // →
        XCTAssertTrue(view.contains("sendRaw(\"\\r\")"))          // Enter
    }

    /// 服务端先发的 resume JSON 跳过逻辑保持（连接行为不许被改版误伤）
    func testResumeFrameSkipPreserved() throws {
        let view = try terminalView
        XCTAssertTrue(view.contains("raw.hasPrefix(\"{\\\"type\\\":\\\"resume\\\"\""))
    }

    // MARK: - 入口与目录文案对齐

    /// 电脑页入口行与部署页入口行同步改称 Hermes 终端会话
    func testEntryLabelsAligned() throws {
        let computers = try source("Sources/OneDayApp/CloudComputerViews.swift")
        XCTAssertTrue(computers.contains("hostShortcut(\"Hermes 终端会话\", symbol: \"terminal\")"))
        XCTAssertFalse(computers.contains("宿主机实时终端 (PTY)"))

        let deploy = try source("Sources/OneDayApp/QuickDeployView.swift")
        XCTAssertTrue(deploy.contains("复制安装命令"))
        XCTAssertFalse(deploy.contains("handOffSkillInstallToHermes"))
    }

    /// 设置目录 hostPTY 条目换 TUI 口径：标题/摘要更新、Shell 关键词退役
    func testSettingsCatalogAligned() throws {
        let catalog = try source("Sources/OneDayCore/SettingsCatalog.swift")
        XCTAssertTrue(catalog.contains("title: \"Hermes 终端会话\""))
        XCTAssertTrue(catalog.contains("\"TUI\""))
        XCTAssertFalse(catalog.contains("\"Shell\""))
        XCTAssertFalse(catalog.contains("宿主机终端"))
    }
}
