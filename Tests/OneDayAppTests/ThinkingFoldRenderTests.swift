import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import XCTest

@testable import OneDayApp

/// HQ 思考呈现三态渲染（2026-12-12）：开始思考
/// 等待行／思考中工具等待行（带计时）／思考结束
/// 折叠 oneLine。无图标、无三点胶囊（先生既令）。
final class ThinkingFoldRenderTests: XCTestCase {
    @MainActor
    func testProcessingDotsReverseAndRepeat() {
        let frames = (0...8).map { ProcessingStatusLabel.dots(at: Double($0) * 0.375) }
        XCTAssertEqual(frames, [".", "..", "...", "..", ".", "..", "...", "..", "."])
    }


    @MainActor
    func testOnlyRunningVisibleToolsDriveActivity() throws {
        let store = ChatLiveTurnStore()
        let pending = ProcessInlineStep(id: "pending", kind: .thought, text: " ", detail: nil, at: nil)
        let footer = ChatLiveActivityFooter(
            store: store, agentName: "Hermes", phaseLabel: "处理中",
            showsActivity: true, expanded: true, steps: [pending], onToggle: {}
        )
        XCTAssertEqual(footer.activity, .idle)
        XCTAssertFalse(footer.canExpand)
        store.appendThinking("", now: 0)
        XCTAssertEqual(footer.activity, .thinking)
        XCTAssertFalse(footer.canExpand)

        func tool(_ name: String, result: String? = nil) -> ToolCard {
            ToolCard(id: name, toolName: name, category: .terminal, title: "运行命令",
                     summary: "", result: result, resultFailed: false)
        }
        store.appendTool(card: tool("terminal"), interactive: false, now: 1)
        let id = try XCTUnwrap(store.structureParts.last?.id)
        XCTAssertEqual(footer.activity, .tool(id: id, phrase:
            ToolCardClassifier.capsuleStatusPhrase(forToolName: "terminal")))
        let hiddenTools = ChatLiveActivityFooter(
            store: store, agentName: "Hermes", phaseLabel: "处理中", showsActivity: true,
            expanded: false, steps: [], onToggle: nil, showToolProgress: false
        )
        XCTAssertEqual(hiddenTools.activity, .idle)
        store.updateTool(card: tool("terminal", result: "ok"), interactive: false, now: 2)
        XCTAssertEqual(footer.activity, .idle)
        store.appendTool(card: tool("todo_list"), interactive: false, now: 3)
        XCTAssertEqual(footer.activity, .idle)
        store.appendTool(card: tool("confirm"), interactive: true, now: 4)
        XCTAssertEqual(footer.activity, .idle)
        store.settle(now: 5)
        XCTAssertEqual(footer.activity, .hidden)
    }

    @MainActor
    func testReplyKeepsReadableSummaryButStopsActivity() {
        let store = ChatLiveTurnStore()
        store.appendThinking("核对版本", now: 0)
        let thought = ProcessInlineStep(id: "p", kind: .thought, text: "核对版本", detail: nil, at: nil)
        func footer(_ active: Bool, steps: [ProcessInlineStep]) -> ChatLiveActivityFooter {
            ChatLiveActivityFooter(store: store, agentName: "Hermes", phaseLabel: "已思考",
                                   showsActivity: active, expanded: true, steps: steps, onToggle: {})
        }
        store.appendTextDelta("答复", now: 1)
        store.publish(now: 1, flush: true)
        XCTAssertTrue(store.hasOpenPublishedText)
        XCTAssertEqual(footer(true, steps: []).activity, .hidden)
        for active in [false, true] {
            let visible = footer(active, steps: [thought])
            XCTAssertEqual(visible.activity, .idle)
            XCTAssertTrue(visible.canExpand)
        }
        let progress = ProcessInlineStep(ChatProcessStep(
            id: "n", kind: .progress, text: "我先查一下", detail: nil, at: 1
        ))
        XCTAssertNil(progress.symbol)
    }

    @MainActor
    func testFoldRowThreeStatesRender() throws {
        let steps = [
            ProcessInlineStep(
                id: "t1", kind: .thought,
                text: "核对安装包版本，再检查更新说明是否齐全。",
                detail: nil, at: nil
            ),
            ProcessInlineStep(
                id: "t2", kind: .progress, text: "看图分析",
                detail: nil, at: nil, symbol: "eye"
            ),
        ]
        let store = ChatLiveTurnStore()
        store.appendThinking("", now: 0)
        let toolStore = ChatLiveTurnStore()
        toolStore.appendThinking("核对版本", now: 0)
        toolStore.appendTool(
            card: ToolCard(
                id: "t2", toolName: "terminal",
                category: .terminal, title: "运行命令",
                summary: "", result: nil, resultFailed: false
            ),
            interactive: false, now: 1
        )
        let settled = ReasoningPresentation.oneLine(
            seconds: 245, stepCount: 14, failedCount: 1)
        let states: [(String, AnyView)] = [
            ("thinking-start", AnyView(ChatLiveActivityFooter(
                store: store, agentName: "Hermes", phaseLabel: "思考中",
                showsActivity: true, expanded: false, steps: [],
                onToggle: nil, elapsedOverride: 3
            ))),
            ("thinking-tool", AnyView(ChatLiveActivityFooter(
                store: toolStore, agentName: "Hermes", phaseLabel: "思考中",
                showsActivity: true, expanded: false, steps: steps,
                onToggle: {}, elapsedOverride: 65
            ))),
            ("thinking-settled", AnyView(ProcessDisclosureHeader(
                title: settled.title, meta: settled.meta, expanded: false,
                onToggle: {}, failed: true
            ))),
            ("thinking-expanded", AnyView(ChatLiveActivityFooter(
                store: toolStore, agentName: "Hermes", phaseLabel: "已思考",
                showsActivity: false, expanded: true, steps: steps,
                onToggle: {}, elapsedOverride: 65
            ))),
            ("thinking-tool-large-dark", AnyView(ChatLiveActivityFooter(
                store: toolStore, agentName: "Hermes", phaseLabel: "思考中",
                showsActivity: true, expanded: false, steps: steps,
                onToggle: {}, elapsedOverride: 65
            ).dynamicTypeSize(.accessibility2))),
        ]
        for (name, view) in states {
            let narrow = name == "thinking-tool-large-dark"
            let width: CGFloat = narrow ? 320 : 390
            let content = view
                .padding(16)
                .frame(width: width, alignment: .leading)
                .background(DesignTokens.sheetBackground)
                .environment(\.colorScheme, narrow ? .dark : .light)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage, "\(name) 渲染为空")
            XCTAssertEqual(image.size.width, width, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(image.size.height, OneDayMetrics.minTapTarget + 32)
            if narrow {
                XCTAssertGreaterThan(image.size.height, OneDayMetrics.minTapTarget + 32)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
