import XCTest
@testable import OneDayCore

/// 存量覆盖升级 fixture（2026-12-12 治本机制节）。
/// 病根：每包只验新会话/新装，存量形态（oneday- 前缀、
/// local-/gui/local 改写、import 只读行、空落定）全靠
/// 先生真机踩出来。本表把已实证的存量形态钉死：新形态
/// 出现先加行再改码；删行须附服务端实证。
final class StockUpgradeFixtureTests: XCTestCase {
    private let mainID =
        "oneday-main-11111111-2222-3333-4444-555555555555"

    private func session(id: String, source: String?) -> ServerSession {
        ServerSession(
            id: id, source: source, sessionKey: nil,
            displayName: nil, serverTitle: nil, titleSource: nil,
            isArchived: nil, isPinned: nil, model: nil, profile: nil,
            startedAt: nil, endedAt: nil, endReason: nil,
            messageCount: nil, toolCallCount: nil,
            inputTokens: nil, outputTokens: nil,
            runtimeRevision: nil, runtimeGeneration: nil,
            parentSessionID: nil, lastActivityDescription: nil,
            sessionCwd: nil)
    }

    private func layer(
        _ s: ServerSession, linked: Set<String> = []
    ) -> SessionLayer {
        SessionClassifier.classify(
            session: s, mainServerSessionID: mainID,
            linkedThreadSessionIDs: linked)
    }

    /// 存量会话形态表：id 前缀 × source → 归层。
    /// 每行对应一次真机事故，见行尾注。
    func testStockSessionShapesClassify() {
        // 存量主线（api_server 时代铸）恒主线，不预切换
        XCTAssertEqual(
            layer(session(id: mainID, source: "api_server")), .main)
        // 存量旁聊 import 行归我的对话（只读续投走拒绝兜底）
        XCTAssertEqual(
            layer(session(
                id: "oneday-side-11111111-2222-3333-4444-555555555555",
                source: "api_server")), .mine)
        // canonical 出生 gui、首轮后 source 改写 local：
        // 两形态关联后都归我的对话（352 同步线事故）
        let localID = "local-99a3c397c625e3f9529fa43e1e730d6310"
        for src in ["gui", "local"] {
            XCTAssertEqual(
                layer(session(id: localID, source: src),
                      linked: [localID]), .mine, "source=\(src)")
        }
        // 未关联 canonical local 归 Hermes 频道，不落系统层
        XCTAssertEqual(
            layer(session(id: localID, source: "local")),
            .channel(ChannelRegistry.hermesChannelID))
        // kanban 形态不借 local- 前缀放宽（79fc1fef）
        XCTAssertEqual(
            layer(session(id: "local-k", source: "kanban")), .system)
        // 平台会话 key 含 local 段不冒认 canonical
        XCTAssertFalse(SessionSources.isCanonicalLocalSession(
            id: "agent:main:local:dm:1", source: "local"))
    }

    /// 空落定守卫：只有思考的段不许当落定清直播
    /// （354 回复消失）；短回复必须有可见内容。
    func testStockSettleVisibilityGate() {
        let reasoningOnly = SettledRunTurn(
            found: true, toolCards: [], reasoning: "想",
            finalText: nil, failed: false, failureText: nil)
        XCTAssertFalse(reasoningOnly.hasVisibleContent)
        let shortReply = SettledRunTurn(
            found: true, toolCards: [], reasoning: nil,
            finalText: "你好。", failed: false, failureText: nil)
        XCTAssertTrue(shortReply.hasVisibleContent)
    }

    /// 直播行序 == 历史行序（单一 RowBuilder 契约）。
    /// App 接线前本测是契约钉；接线后呈现只许走此口。
    func testLiveRowsEqualHistoryRows() {
        var r = SegmentReducer()
        r.apply(.messageStart(turnID: "t1"), now: 0)
        r.apply(.messageDelta("你好"), now: 1)
        r.apply(.sessionInfo(running: false), now: 2)
        let live = CanonicalRowBuilder.rows(live: r)
        let history = CanonicalRowBuilder.rows(history: [
            SegmentHistoryRow(id: "h1", kind: .text, text: "你好", at: 1)
        ], turnID: "t1")
        XCTAssertEqual(live.count, history.count)
        XCTAssertFalse(live.isEmpty)
    }
}
