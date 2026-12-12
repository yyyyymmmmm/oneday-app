import XCTest
import OneDayCore
@testable import OneDayApp

/// §449.9 源码钉（2026-11-24 用户令「工具活动进胶
/// 囊、不进流」）：聊天流内不再实例化工具卡视图；
/// 活动短语由运行驱动单点写 AppState、胶囊第二行
/// 与中枢状态行同读。行为终判归真机门，本钉只把
/// 守接线形态，防后人把卡塞回流内或把短语改成两
/// 面两源
final class HubActivity449Tests: XCTestCase {

    private func source(_ relative: String) throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let srcURL = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(relative)
        return try String(contentsOf: srcURL, encoding: .utf8)
    }

    @MainActor
    func testChatStreamNoLongerInstantiatesToolCards() throws {
        // #37 模块化拆分后 ChatView 分布在多个文件，合并读取
        let mainChat = try source("Sources/OneDayApp/ChatView.swift")
        let overlaysChat = try source("Sources/OneDayApp/ChatView+OverlaysAndModifiers.swift")
        let chat = mainChat + "\n" + overlaysChat
        XCTAssertFalse(
            chat.contains("ToolCardGroupView("),
            "§449.9：工具组卡不得再进聊天流"
        )
        XCTAssertFalse(
            chat.contains("ToolCardView("),
            "§449.9：工具单卡不得再进聊天流"
        )
        // Exercise the production plan. A clarify request must remain actionable
        // even when ordinary tool steps precede and follow it.
        func tool(_ id: String, interactive: Bool = false) -> ChatEntry {
            let card = ToolCard(id: id, toolName: interactive ? "clarify" : "terminal",
                                category: .terminal, title: "执行", summary: "",
                                result: interactive ? #"{"question":"继续吗？"}"# : "ok",
                                resultFailed: false)
            return ChatEntry(role: "assistant", content: "", toolCard: card)
        }
        let first = tool("1"), second = tool("2"), question = tool("3", interactive: true), last = tool("4")
        let plan = ChatView().entryRenderItems(for: [first, second, question, last])
        guard plan.count == 3, case .traceGroup(let group) = plan[0],
              case .entry(let action) = plan[1], case .traceGroup(let trailing) = plan[2] else {
            return XCTFail("普通工具应归入活动，交互请求应独立展示")
        }
        XCTAssertEqual(group.map(\.id), [first.id, second.id])
        XCTAssertEqual(action.id, question.id)
        XCTAssertEqual(trailing.map(\.id), [last.id])
    }

    func testActivityPhraseSingleSourceWiring() throws {
        let chat = try source("Sources/OneDayApp/ChatView.swift")
        // 清扫改钉（2026-11-30 归因亲验）：短语派生改经
        // ChatView.liveToolActivityPhrase 包装单点调 Core
        // 映射表 capsuleStatusPhrase（原 activityPhrase 改
        // 名），落点在 ChatView+SendAndOutbox；胶囊接线随
        // §434 迁 HeaderAndActions（见 CapsuleStatus474 改
        // 钉）；中枢状态行改读 capsuleActivityPhrase 单读口
        let sendChat = try source(
            "Sources/OneDayApp/ChatView+SendAndOutbox.swift")
        let headerActions = try source(
            "Sources/OneDayApp/ChatView+HeaderAndActions.swift")
        let hub = try source("Sources/OneDayApp/AgentHubView.swift")
        let state = try source("Sources/OneDayApp/AppState.swift")
        XCTAssertTrue(
            state.contains("var liveActivityPhrase: String?"),
            "§449.9：活动短语单源应在 AppState"
        )
        XCTAssertTrue(
            sendChat.contains(
                "ToolCardClassifier.capsuleStatusPhrase("
            ),
            "§449.9：短语应由 Core 映射表单点派生"
        )
        // §474 改钉（2026-11-24 用户亲令）：胶囊第
        // 二行只许工作状态——回落连接状态词的旧钉
        // 随 §474 作废，改钉「只传活动短语单源」
        XCTAssertTrue(
            headerActions.contains(
                "liveActivityPhrase: activity,"
            ),
            "§474：胶囊第二行只传活动短语单源"
        )
        XCTAssertFalse(
            chat.contains("?? overviewStatusWord"),
            "§474：胶囊第二行不得回落连接状态词"
        )
        XCTAssertTrue(
            hub.contains("appState.capsuleActivityPhrase"),
            "§449.9：中枢状态行应同读活动短语单源"
        )
    }
}
