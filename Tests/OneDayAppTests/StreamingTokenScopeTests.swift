import SwiftUI
import XCTest
@testable import OneDayApp

/// 第 82/104 条钉测的收窄留档（2026-11-30 修过期单测批）：
/// 本文件原有三组断言——① TokenFlow 落位层动画作用域源码
/// 守护、② TokenFlowArranger 缓存语义、③ 打字动画开关落
/// 位。①② 的被测本体（TokenFlow／StreamingTokenView／
/// TokenFlowArranger）已随流式块级重建（§494）整套退役
/// （Core StreamingBlockProduct 文件头明记「TokenFlow 元
/// 件本体早已退役」），断言无的放矢、且类型引用致
/// OneDayAppTests 编译不过，两组整组删除；第 104 条的入
/// 场调度 presence 钉（StreamingText.swift 内须有
/// StreamingEntrance.plan／defaultsKey 消费）已随入场消费
/// 点迁移与 §503 改判失效，一并删除。
///
/// 仅保留 ③ 的 §503 改判钉：打字动画开关退役口径在现行
/// 代码里仍成立——外观页无「回复呈现」节、ChatView 无
/// ChatStreamingFeature、入场计划恒传 true（消费点已自
/// ChatView 迁至 StreamingLiveText.swift，本钉随迁改点
/// 达）、键名字面量只许出现在 Core 定义处。
final class StreamingTokenScopeTests: XCTestCase {

    /// §503 改判：第 104 条的打字动画开关随「回复
    /// 呈现」整节退役——外观页不再有该节与两开关
    /// 写口；入场计划恒传 true（定死常开，消费点现
    /// 在 StreamingLiveText.swift），流式回滚开关
    /// （ChatStreamingFeature）在 ChatView 与 Core
    /// 均不存在
    func testTypewriterSwitchRetired503() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appearanceURL = root
            .appendingPathComponent(
                "Sources/OneDayApp/AppearanceView.swift")
        let appearance = Self.stripComments(
            try String(contentsOf: appearanceURL, encoding: .utf8))
        XCTAssertFalse(appearance.contains("replyPresentationSection"))
        XCTAssertFalse(appearance.contains("StreamingTypewriter" + "Feature"))
        XCTAssertFalse(appearance.contains("ChatStreamingFeature"))
        XCTAssertFalse(appearance.contains("打字动画"))
        let chatURL = root
            .appendingPathComponent(
                "Sources/OneDayApp/ChatView.swift")
        let chat = Self.stripComments(
            try String(contentsOf: chatURL, encoding: .utf8))
        XCTAssertFalse(chat.contains("ChatStreamingFeature"))
        // 入场计划恒传 true 的点达：消费点已迁
        // StreamingLiveText.swift（ChatLiveStreamStore
        // 装配处），不再住 ChatView
        let liveURL = root
            .appendingPathComponent(
                "Sources/OneDayApp/StreamingLiveText.swift")
        let live = Self.stripComments(
            try String(contentsOf: liveURL, encoding: .utf8))
        XCTAssertTrue(live.contains("StreamingEntrance.plan("))
        XCTAssertTrue(live.contains("typewriterEnabled: true"))
    }

    // MARK: - 源码守护工具（与 ChatCarrierEdgeEffectTests 同式）

    private static func stripComments(_ source: String) -> String {
        var result = ""
        var index = source.startIndex
        var inLineComment = false
        var inBlockComment = false
        var inString = false
        var escaped = false

        func peekNext() -> Character? {
            let next = source.index(after: index)
            guard next < source.endIndex else { return nil }
            return source[next]
        }

        while index < source.endIndex {
            let character = source[index]
            let next = peekNext()
            if inLineComment {
                if character == "\n" {
                    inLineComment = false
                    result.append(character)
                }
                index = source.index(after: index)
                continue
            }
            if inBlockComment {
                if character == "*", next == "/" {
                    inBlockComment = false
                    index = source.index(index, offsetBy: 2)
                    continue
                }
                index = source.index(after: index)
                continue
            }
            if inString {
                result.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                index = source.index(after: index)
                continue
            }
            if character == "/", next == "/" {
                inLineComment = true
                index = source.index(index, offsetBy: 2)
                continue
            }
            if character == "/", next == "*" {
                inBlockComment = true
                index = source.index(index, offsetBy: 2)
                continue
            }
            if character == "\"" {
                inString = true
            }
            result.append(character)
            index = source.index(after: index)
        }
        return result
    }
}
