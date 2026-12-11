import OneDayCore
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import OneDayApp

/// §419（修复包二·生成中排队）钉测。
///
/// 可达面口径与 §414 钉同源（见 ChatFailKeepPinTests
/// 文件头实证）：托管单测环境供不出 SwiftUI 无障碍
/// 元素，send() 本体与右端钮点按在挂载环境不可达——
/// 本套钉其消费面与模型面，行为话逐钉如下：
/// 钉一（323 改写）：钉死类失败头不再堵泵、后条
/// 照常提交（保序只保未失败消息的顺序）——取代
/// §451 的严格保序；退避中的失败条仍等到点。
/// 钉二（§451 改写）：提交不被旧账本拦——提
/// 交与落定解耦，旧轮对账中时新条目照常提交
/// （服务端 FIFO 排班）；§419「账本未落定时
/// 原地不动」作废。
/// 钉三（Q4 落定形态）：排队条目原位编辑——正文
/// 覆写、id／创建时间／排队状态／幂等键全不动
/// （§414 路三同原语，排队态同样成立）。
/// 钉四（Q8 模型面）：排队条目落盘后以全新上下文
/// 回读，排队态＋未确认谓词如实还原（冷启恢复与
/// 对账未清前不投递的存储面前提）。
/// V6 判定留痕（2026-12-12，基线对照实证）：schema
/// V6 单一真值后 .pending＝提交前停泊（可冷启恢复、
/// 挂载 drain 泵消费）、.queued＝泵内瞬时排队（须
/// 有登记工单在场，send() 落位后 launchTurn 同拍
/// 登记＋踢泵）。旧种子「.queued＋markPendingSend
/// 双写」在 V6 下折叠为 .pending——状态本身恰是
/// 停泊真值，错的是期望仍断言 .queued。反证：种
/// 子改单写 .queued 后挂载恢复不消费、无工单孤儿
/// 条目被同步清掉（条数 4→2、首条永不落失败）；
/// .pending 种子下首条正常被泵提交。现行模型语义
/// 对、旧期望错：种子单写 markPendingSend，期望
/// 对齐 .pending＋isPendingSend，行为钉不变。
/// 钉五（Q9 常量面）：贴底判定容差常量 == 48pt。
/// 列真机门（DESIGN §419）：Q1 的 send() 落位本体
/// 与双钮点按、Q3 撤回、Q5 同拍双触发、Q6 停止保
/// 队列、Q9 行为面（47/96pt）、Q10 在屏行高——挂
/// 载环境不可达或须真轮驱动，理由见 §419。
@MainActor
final class ChatQueueSendPinTests: XCTestCase {

    private final class DeviceWindow: UIWindow {
        override var safeAreaInsets: UIEdgeInsets {
            UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        }
    }

    private var window: DeviceWindow!
    private let swiftDataMount = SwiftDataTestMount()
    private weak var ledgerStore: RunLedgerStore?
    private var ledgerThreadIDs: [UUID] = []
    private weak var connectedState: AppState?

    override func tearDown() {
        if let ledgerStore {
            for threadID in ledgerThreadIDs {
                ledgerStore.remove(threadID: threadID)
            }
        }
        ledgerThreadIDs = []
        ledgerStore = nil
        connectedState?.disconnect()
        connectedState = nil
        window?.rootViewController = nil
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// 真挂起等待（口径同 §414 钉：同步自旋会饿死
    /// 被测 App 的 MainActor 任务，等待必须让拍）
    private func spinRunLoop(seconds: TimeInterval) async {
        try? await Task.sleep(
            nanoseconds: UInt64(seconds * 1_000_000_000)
        )
    }

    private func pollUntil(
        seconds: TimeInterval, _ condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            await spinRunLoop(seconds: 0.25)
        }
        return condition()
    }

    // MARK: - 装配与播种（与 §414 钉同装配）

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([ChatThread.self, ChatEntry.self])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(
                schema: schema, isStoredInMemoryOnly: true
            )]
        )
    }

    @discardableResult
    private func seedThread(
        in container: ModelContainer,
        entries: [(role: String, content: String)]
    ) throws -> ChatThread {
        let context = ModelContext(container)
        let thread = ChatThread(title: "排队钉测线程")
        context.insert(thread)
        let base = Date(timeIntervalSince1970: 1_763_000_000)
        for (index, item) in entries.enumerated() {
            let entry = ChatEntry(
                role: item.role, content: item.content,
                thread: thread
            )
            entry.createdAt = base.addingTimeInterval(
                Double(index) * 10
            )
            context.insert(entry)
        }
        try context.save()
        return thread
    }

    private func mountRoot(
        container: ModelContainer, appState: AppState
    ) async {
        swiftDataMount.retain(container)
        let host = UIHostingController(
            rootView: RootView()
                .environment(appState)
                .environment(\.locale, AppLocale.uiLocale)
                .modelContainer(container)
        )
        window = DeviceWindow(
            frame: CGRect(x: 0, y: 0, width: 402, height: 874)
        )
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        await spinRunLoop(seconds: 4.0)
        window.layoutIfNeeded()
        await spinRunLoop(seconds: 0.8)
        window.layoutIfNeeded()
    }

    private func makeConnectedAppState(
        mainThreadID: UUID
    ) async throws -> AppState {
        // The seeded history belongs to this fixture server.
        UserDefaults.standard.set("https://queuepin.test", forKey: "oneday.lastConnectedBaseURL")
        let appState = AppState(
            client: CountingCatalogClient(
                recorder: CatalogCallRecorder()
            ),
            demoMode: .off
        )
        try await appState.connectDirect(
            config: try XCTUnwrap(
                ServerConfig(rawInput: "https://queuepin.test")
            ),
            apiKey: "queue-pin-test-key"
        )
        appState.sessionLedger.designateMainThread(mainThreadID)
        appState.sideChats.setLastThreadID(mainThreadID)
        ledgerStore = appState.runLedger
        connectedState = appState

        // 探针（0.51.0 修复轮，判读 release-0510-red12-triage）：
        // connectDirect 已把 apiKey 经 KeychainStore.save 落盘，
        // appState.apiKey 即 KeychainStore.read 读回——读回 nil
        // 即 A 簇断点在钥匙串往返（提交泵的 apiKey 闸永远过
        // 不了），与提交泵／发送产品代码无关。
        XCTAssertNotNil(
            appState.apiKey,
            "探针红：connectDirect 后 apiKey 钥匙串读回为 nil——A 簇断点在钥匙串往返，先修测试台/夹具，不许动产品代码"
        )
        return appState
    }

    private func readEntries(
        in container: ModelContainer, threadID: UUID
    ) throws -> [ChatEntry] {
        let context = ModelContext(container)
        let threads = try context.fetch(
            FetchDescriptor<ChatThread>()
        )
        guard let thread = threads.first(
            where: { $0.id == threadID }
        ) else { return [] }
        return thread.sortedEntries
    }

    /// 播种：一问一答已落定＋两条停泊待发（V6 单写
    /// markPendingSend；幂等键预置为首投铸造后的
    /// 恒定值形态）
    private func seedQueueScene(
        in container: ModelContainer
    ) throws -> (
        thread: ChatThread, firstID: UUID, secondID: UUID
    ) {
        let thread = try seedThread(in: container, entries: [
            ("user", "排队钉已落定问句"),
            ("assistant", "排队钉已落定答复"),
            ("user", "排队钉甲"),
            ("user", "排队钉乙"),
        ])
        let context = ModelContext(container)
        let seeded = try context.fetch(
            FetchDescriptor<ChatEntry>()
        )
        let first = try XCTUnwrap(
            seeded.first { $0.content == "排队钉甲" }
        )
        let second = try XCTUnwrap(
            seeded.first { $0.content == "排队钉乙" }
        )
        first.clientMessageID = "queue-pin-msg-a"
        second.clientMessageID = "queue-pin-msg-b"
        for entry in [first, second] {
            entry.markPendingSend(in: context)
        }
        try context.save()
        return (thread, first.id, second.id)
    }

    // MARK: - 钉一（323 改写）：钉死类失败头不再堵泵，后条照常提交

    /// 323 改写（用户 2026-12-06 亲裁按大厂标准）取代
    /// §451 钉一的严格保序：甲未受理失败落 .failed
    /// （钉死类 prepareFailed）后泵跳过甲、提交乙——
    /// 乙被尝试提交（离线桩下同样落失败态），甲原位
    /// 保留重发/取消，两条幂等键与序位恒定。离线桩
    /// 下甲乙的失败落点都在链接段（prepareFailed，
    /// 见 SubmissionLane 注释）。
    func testManualOnlyHeadSkippedLaterEntrySubmitted()
        async throws
    {
        let container = try makeContainer()
        let scene = try seedQueueScene(in: container)
        let appState = try await makeConnectedAppState(
            mainThreadID: scene.thread.id
        )
        await mountRoot(container: container, appState: appState)

        let landed = await pollUntil(seconds: 15) {
            (try? readEntries(
                in: container, threadID: scene.thread.id
            ))?.first { $0.id == scene.firstID }?.sendFailed
                == true
        }
        XCTAssertTrue(
            landed, "首条未受理失败后未原位落失败态"
        )
        await spinRunLoop(seconds: 2.5)
        let entries = try readEntries(
            in: container, threadID: scene.thread.id
        )
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(entries[2].id, scene.firstID)
        XCTAssertEqual(entries[3].id, scene.secondID)
        XCTAssertEqual(
            entries[2].clientMessageID, "queue-pin-msg-a",
            "派发改动了第一条的幂等键"
        )
        XCTAssertEqual(
            entries[3].clientMessageID, "queue-pin-msg-b",
            "派发改动了第二条的幂等键"
        )
        // 323：钉死头跳过——乙已被尝试提交（离线桩下同样
        // 落失败态），不再是待发＋排队态；未受理故账本不留
        XCTAssertTrue(
            entries[3].sendFailed,
            "钉死头跳过后，后条未被尝试提交"
        )
        XCTAssertNil(
            appState.runLedger.entry(
                forUserEntryID: scene.secondID
            ),
            "后条提交后未受理、账本应不留"
        )
        // 甲未受理：账本不留
        XCTAssertNil(
            appState.runLedger.entry(
                forUserEntryID: scene.firstID
            ),
            "未受理失败条账本未清"
        )
    }

    // MARK: - 钉二（§451 改写）：提交不被旧账本拦

    /// §451 提交与落定解耦：上一轮账本未落定（结
    /// 果未知对账中）不再是提交的闸——甲照常被提
    /// 交（服务端 FIFO 受理多轮、按序排班），离线
    /// 桩下未受理失败落 .failed；乙按 323 跳过钉死
    /// 头同样被尝试（无账本）。§419 钉
    /// 二「账本未落定时排队条目原地不动」自此作
    /// 废：那是单轮互斥的前提，已被用户亲裁的发
    /// 送机制换代取代（DESIGN §451）。
    func testSubmissionNotGatedByStaleLedger() async throws {
        let container = try makeContainer()
        let scene = try seedQueueScene(in: container)
        let appState = try await makeConnectedAppState(
            mainThreadID: scene.thread.id
        )
        let settledID = try XCTUnwrap(
            try readEntries(in: container, threadID: scene.thread.id)
                .first?.id
        )
        appState.runLedger.upsert(RunLedgerEntry(
            threadID: scene.thread.id.uuidString,
            sessionID: "oneday-queue-stale-session",
            runID: nil,
            idempotencyKey: "queue-stale-key",
            userEntryID: settledID.uuidString,
            submittedAt: Date()
        ))
        ledgerThreadIDs = [scene.thread.id]
        await mountRoot(container: container, appState: appState)

        let landed = await pollUntil(seconds: 15) {
            (try? readEntries(
                in: container, threadID: scene.thread.id
            ))?.first { $0.id == scene.firstID }?.sendFailed
                == true
        }
        XCTAssertTrue(
            landed,
            "旧账本在位时新条目未被提交（提交被账本门拦）"
        )
        await spinRunLoop(seconds: 2.5)
        let entries = try readEntries(
            in: container, threadID: scene.thread.id
        )
        XCTAssertEqual(entries.count, 4)
        // 323: pinned head skipped, second entry is also
        // attempted (and fails pinned under the stub).
        XCTAssertEqual(entries[3].sendState, .failed)
        XCTAssertNil(
            appState.runLedger.entry(
                forUserEntryID: scene.secondID
            ),
            "后条越过失败条被提交（竟有账本）"
        )
    }

    // MARK: - 钉三：排队条目原位编辑保状态

    func testQueuedEntryEditInPlaceKeepsStateAndID() throws {
        let container = try makeContainer()
        let scene = try seedQueueScene(in: container)
        let context = ModelContext(container)
        let fetched = try context.fetch(
            FetchDescriptor<ChatEntry>()
        )
        let entry = try XCTUnwrap(
            fetched.first { $0.id == scene.firstID }
        )
        let createdAt = entry.createdAt
        entry.applyUnsentEdit(
            content: "排队钉甲改后正文",
            imageDatas: [], quote: nil, sourceQuote: nil,
            in: context
        )
        try context.save()
        let after = try XCTUnwrap(
            try context.fetch(FetchDescriptor<ChatEntry>())
                .first { $0.id == scene.firstID }
        )
        XCTAssertEqual(after.content, "排队钉甲改后正文")
        XCTAssertEqual(after.createdAt, createdAt)
        XCTAssertEqual(after.sendState, .pending)
        XCTAssertTrue(after.isPendingSend)
        XCTAssertEqual(after.clientMessageID, "queue-pin-msg-a")
    }

    // MARK: - 钉四：排队态落盘回读还原

    func testQueuedStateRestoredFromStorage() throws {
        let container = try makeContainer()
        let scene = try seedQueueScene(in: container)
        // 全新上下文回读（模拟冷启恢复读数）
        let entries = try readEntries(
            in: container, threadID: scene.thread.id
        )
        let restored = try XCTUnwrap(
            entries.first { $0.id == scene.firstID }
        )
        XCTAssertEqual(restored.sendState, .pending)
        XCTAssertTrue(
            restored.isPendingSend,
            "V6：停泊待发态回读 isPendingSend 为真"
        )
        XCTAssertTrue(
            restored.isUnconfirmedSend,
            "停泊条目未被呈现面认作未确认发送（浅色＋时钟）"
        )
        XCTAssertTrue(ChatSendState.pending.remainsInQueue)
        XCTAssertTrue(ChatSendState.pending.mayAutoResume)
    }

    // MARK: - 钉五：贴底容差常量

    func testAtBottomToleranceIs48() {
        XCTAssertEqual(
            ChatRootViewController.atBottomTolerance, 48,
            accuracy: 0.001
        )
    }
}
