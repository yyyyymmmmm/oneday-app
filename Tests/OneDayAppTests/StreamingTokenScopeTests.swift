import SwiftUI
import XCTest
@testable import OneDayApp

/// 打字动画开关和逐字播放路径都已移除。
final class StreamingTokenScopeTests: XCTestCase {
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
        let liveURL = root
            .appendingPathComponent(
                "Sources/OneDayApp/StreamingLiveText.swift")
        let live = Self.stripComments(
            try String(contentsOf: liveURL, encoding: .utf8))
        XCTAssertFalse(live.contains("typewriterEnabled:"))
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
