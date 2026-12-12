import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
import XCTest

@testable import OneDayApp

/// HQ 思考呈现三态渲染（2026-12-12）：开始思考
/// 等待行／思考中工具等待行（带计时）／落定
/// oneLine 展开（thought 全文＋步）。无图标、无三点胶囊（先生既令）。
final class ThinkingFoldRenderTests: XCTestCase {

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
            ("thinking-settled", AnyView(
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        Text(settled.title)
                        if let meta = settled.meta {
                            Text(verbatim: "· \(meta)")
                                .foregroundStyle(DesignTokens.dangerText)
                        }
                        ProcessDisclosureChevron(expanded: true)
                    }
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
                    ProcessInlineContentView(
                        steps: steps,
                        emptyText: "思考中"
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            )),
        ]
        for (name, view) in states {
            let content = view
                .padding(16)
                .frame(width: 390, alignment: .leading)
                .background(Color.white)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.uiImage, "\(name) 渲染为空")
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
