import SwiftUI
import UIKit
import XCTest

@testable import OneDayApp

/// 思考折叠行三态渲染（2026-12-12 先生真机返工）：
/// 折叠无图标、展开行内、静止无状态行。旧形态
/// （太阳头像＋底部 sheet）整删后以渲染图留痕。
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
        let states: [(String, AnyView)] = [
            ("fold-collapsed", AnyView(ChatLiveActivityFooter(
                store: store, agentName: "Hermes", phaseLabel: "思考中",
                showsActivity: true, expanded: false, steps: steps,
                onToggle: {}
            ))),
            ("fold-expanded", AnyView(ChatLiveActivityFooter(
                store: store, agentName: "Hermes", phaseLabel: "思考中",
                showsActivity: true, expanded: true, steps: steps,
                onToggle: {}
            ))),
            ("fold-static", AnyView(
                Text("你好。").font(.body)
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
