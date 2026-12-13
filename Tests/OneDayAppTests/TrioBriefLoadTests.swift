import OneDayCore
import XCTest
@testable import OneDayApp

/// §473 件一钉测：FeedStore.loadBrief 单读口——编辑
/// 器「打开必回读＋pending 轻轮询」的店侧落点。旧病
/// 是编辑器打开时 briefDoc 非空即跳过回读、打开期间
/// 无任何刷新路径，服务端润色写回永远进不了编辑器；
/// 本口必须每次调用都真拉、且新值整替存量。
@MainActor
final class TrioBriefLoadTests: XCTestCase {

    private func makeAppState() -> AppState {
        AppState(client: DemoHermesClient(), demoMode: .connected)
    }

    private func doc(
        _ text: String, polishState: String
    ) -> BridgeBriefDoc {
        BridgeBriefDoc(
            brief: text, interest: text,
            text: text, polished: polishState == "done",
            polishStateRaw: polishState
        )
    }

    func testLoadBriefFetchesAndReplacesEveryCall() async {
        let script = BridgeScript()
        let store = FeedStore(
            client: ScriptedBridgeClient(script: script)
        )
        let appState = makeAppState()

        script.feedBriefResult = doc("原文", polishState: "pending")
        await store.loadBrief(appState: appState)
        XCTAssertEqual(script.feedBriefCount, 1)
        XCTAssertEqual(store.briefDoc?.polishState, .pending)
        XCTAssertEqual(
            store.briefDoc.map(FeedBriefBoard.effectiveText), "原文"
        )

        // 轮询再读：服务端已写回专业稿——整替、不留旧值
        script.feedBriefResult = doc(
            "整理后的正式简报", polishState: "done"
        )
        await store.loadBrief(appState: appState)
        XCTAssertEqual(script.feedBriefCount, 2)
        XCTAssertEqual(store.briefDoc?.polishState, .done)
        XCTAssertEqual(
            store.briefDoc.map(FeedBriefBoard.effectiveText),
            "整理后的正式简报"
        )
    }

    func testLoadBriefFailureKeepsExistingDoc() async {
        let script = BridgeScript()
        let store = FeedStore(
            client: ScriptedBridgeClient(script: script)
        )
        let appState = makeAppState()

        script.feedBriefResult = doc("原文", polishState: "pending")
        await store.loadBrief(appState: appState)
        XCTAssertNotNil(store.briefDoc)

        // 脚本改回抛错：存量 briefDoc 保留、不被清成空
        script.feedBriefResult = nil
        await store.loadBrief(appState: appState)
        XCTAssertEqual(script.feedBriefCount, 2)
        XCTAssertEqual(
            store.briefDoc.map(FeedBriefBoard.effectiveText), "原文"
        )
    }

    func testBriefPollingStopsAtDoneAndKeepsUnsavedDraft() async {
        let script = BridgeScript()
        let store = FeedStore(client: ScriptedBridgeClient(script: script))
        let state = makeAppState()
        store.noteBriefDraft("原文", serverText: "")
        script.feedBriefSaveResult = doc("原文", polishState: "pending")
        let saved = await store.saveBriefText(appState: state, "原文")
        XCTAssertTrue(saved)
        XCTAssertNil(store.briefDraftText)
        XCTAssertNotNil(store.briefPollID)
        store.noteBriefDraft("正在修改的下一版", serverText: "原文")
        script.feedBriefResult = BridgeBriefDoc(
            brief: "整理稿", interest: "原文", text: "整理稿", polished: true, polishStateRaw: "done"
        )
        await store.pollBriefIfPending(appState: state, intervals: [.zero, .zero])
        XCTAssertEqual(script.feedBriefCount, 1)
        XCTAssertEqual(script.savedBriefTexts, ["原文"])
        XCTAssertNil(store.briefPollID)
        XCTAssertEqual(store.briefDoc?.text, "整理稿")
        XCTAssertEqual(store.briefDoc?.rawText, "原文")
        XCTAssertEqual(store.briefDraftText, "正在修改的下一版")
    }

    func testBriefPollBudgetNeverWritesAndMismatchedReceiptPreservesDraft() async {
        let script = BridgeScript()
        let store = FeedStore(client: ScriptedBridgeClient(script: script))
        let state = makeAppState()
        script.feedBriefResult = doc("原文", polishState: "pending")
        await store.loadBrief(appState: state)
        await store.pollBriefIfPending(appState: state, intervals: [.zero, .zero])
        await store.pollBriefIfPending(appState: state, intervals: [.zero])
        XCTAssertEqual(script.feedBriefCount, 3)
        XCTAssertNil(store.briefPollID)
        XCTAssertEqual(store.briefDoc?.polishState, .pending)
        XCTAssertTrue(script.savedBriefTexts.isEmpty)
        store.noteBriefDraft("新版", serverText: "原文")
        script.feedBriefSaveResult = doc("不匹配", polishState: "idle")
        let saved = await store.saveBriefText(appState: state, "新版")
        XCTAssertFalse(saved)
        XCTAssertEqual(store.briefDraftText, "新版")
        XCTAssertEqual(store.briefDoc?.rawText, "原文")
        XCTAssertNotNil(store.briefError)

        script.feedBriefSaveResult = nil
        let retried = await store.saveBriefText(appState: state, "新版")
        XCTAssertFalse(retried)
        XCTAssertFalse(store.briefSaving)
        XCTAssertEqual(store.briefDraftText, "新版")
        XCTAssertEqual(script.savedBriefTexts, ["新版", "新版"])
    }
}
