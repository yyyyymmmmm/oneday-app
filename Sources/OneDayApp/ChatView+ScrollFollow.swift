import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

// MARK: - ChatView 滚动贴底、落定观察与线程位锚恢复（模块化拆分）

/// 覆盖本地查找、历史窗口和审批定位。相同会话的两次请求也有独立身份。
struct ChatFocusRequest: Equatable, Sendable {
    private let id = UUID()
    let threadID: UUID
    let account: UUID

    func isCurrent(_ latest: Self?, thread: UUID?, owner: UUID) -> Bool {
        self == latest && threadID == thread && account == owner
    }
}

extension ChatView {
    // MARK: 新承载跟随链（旧链的执行双胞胎）

    /// 新承载贴底所有者：与 scrollToBottom 同一协调
    /// 者（BottomStickCoordinator 合并/复贴单
    /// 点）、同一落定观察（BottomSettleMachine＋
    /// 事件化评估＋2 秒有界兜底），只换执行口（句
    /// 柄→容器）。判定与状态机零改——两承载共用
    /// 同一份 stickCoordinator/settleMachine 状态，
    /// 切换承载不重置跟随账
    func scrollToBottom(
        animated: Bool = true
    ) {
        cancelSearchFocus()
        switch stickCoordinator.requestStick(
            at: Date().timeIntervalSince1970
        ) {
        case .coalesced:
            return
        case .perform(let generation):
            performScrollToBottom(animated: animated)
            settleMachine.begin(animated: animated)
            settleGeneration = generation
            settleFallbackTask?.cancel()
            let pinnedThreadID = currentThreadID
            settleFallbackTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled,
                      currentThreadID == pinnedThreadID
                else { return }
                evaluateSettleFallback()
            }
        }
    }

    /// 新承载贴底本体（不带落定观察，与旧承载
    /// performScrollToBottom 对位）
    func performScrollToBottom(
        animated: Bool
    ) {
        surfaceScrollToBottom(animated: animated)
    }

    /// 落定评估的新承载事件口：读数出自句柄引用匣
    /// （已由 carrierCallbacks 同步进 bottomDis-
    /// tanceRecorder），状态机与旧链同一台
    func evaluateSettleOnEvent() {
        guard settleMachine.isWatching,
              let generation = settleGeneration
        else { return }
        let distance = bottomDistanceRecorder.latest
        let step = settleMachine.step(
            distance: distance,
            contentEndVisible: bottomDistanceRecorder
                .contentEndVisible,
            restickArmed: stickCoordinator.isRestickArmed(
                generation: generation
            )
        )
        handleSettleStep(
            step, generation: generation,
            distance: distance, viaFallback: false
        )
    }

    func evaluateSettleFallback() {
        guard settleMachine.isWatching,
              let generation = settleGeneration
        else { return }
        let distance = bottomDistanceRecorder.latest
        let step = settleMachine.stepTimeout(
            distance: distance,
            contentEndVisible: bottomDistanceRecorder
                .contentEndVisible,
            restickArmed: stickCoordinator.isRestickArmed(
                generation: generation
            )
        )
        handleSettleStep(
            step, generation: generation,
            distance: distance, viaFallback: true
        )
    }

    /// 落定一步的执行（新承载版）：与 handleSettle-
    /// Step 逐值同义（打点/收官/校准/复贴），只换
    /// 复贴执行口
    func handleSettleStep(
        _ step: BottomSettleMachine.Step,
        generation: Int,
        distance: CGFloat, viaFallback: Bool
    ) {
        if let started = sendFrameStartedAt,
           !sendFrameRestickLogged {
            sendFrameRestickLogged = true
            ChatDiagTrace.record(
                "发送打点 首评 距底 \(Int(distance))pt"
                    + " 复贴 \(step == .restick)"
                    + (viaFallback ? " 经兜底" : "")
                    + " 距发送 "
                    + "\(Int(Date().timeIntervalSince(started) * 1000))ms"
            )
        }
        switch step {
        case .settled, .exhausted:
            stickCoordinator.disarmRestick(
                generation: generation
            )
            closeSettleWatch()
        case .calibrated:
            applyBottomProximity(distance: distance)
            stickCoordinator.disarmRestick(
                generation: generation
            )
            closeSettleWatch()
        case .restick:
            closeSettleWatch()
            guard stickCoordinator.consumeRestick(
                generation: generation
            ) else { return }
            performScrollToBottom(animated: false)
        case .continue:
            break
        }
    }

    /// 旧版仅记录首条可见消息，保留读取能力。新位置由原生列表在
    /// 替换快照之前采集，在目标会话第一轮布局就绪之后恢复。
    func threadAnchor(_ id: UUID) -> ChatListAnchor {
        if let anchor = ChatListAnchorStore.anchor(for: id) { return anchor }
        if let legacy = appState.sideChats.scrollAnchor(for: id),
           !legacy.atBottom, let entryID = legacy.entryID {
            return ChatListAnchor(entryID: entryID, intraEntryOffset: 0, atBottom: false)
        }
        return .bottom
    }

    func beginFocusRequest(for threadID: UUID) -> ChatFocusRequest {
        cancelPendingScroll()
        let request = ChatFocusRequest(threadID: threadID, account: appState.accountGeneration)
        searchHuntToken = request
        return request
    }

    func acceptsFocusRequest(_ request: ChatFocusRequest) -> Bool {
        request.isCurrent(searchHuntToken, thread: currentThreadID, owner: appState.accountGeneration)
    }

    func cancelSearchFocus() {
        guard searchHuntToken != nil else { return }
        searchHuntToken = nil
        anchorHighlightEntryID = nil
    }

    /// 用户开始拖动后，先前发送、搜索和恢复位置的自动滚动全部失效。
    func cancelPendingScroll() {
        cancelSearchFocus()
        stickCoordinator.invalidate()
        settleMachine.cancel()
        closeSettleWatch()
    }

    func handleThreadSwitch(oldID: UUID?, newID: UUID?) {
        guard oldID != newID else { return }
        if let oldID, threadByLocalID(oldID) != nil {
            appState.sideChats.setScrollAnchor(
                SideChatScrollAnchor(
                    entryID: isNearBottom ? nil : topVisibleEntryID,
                    atBottom: isNearBottom
                ),
                for: oldID
            )
        }
        // 搜索入口可能先选中目标再同步排期，保留该目标本身的请求。
        if searchHuntToken?.threadID != newID { cancelSearchFocus() }
        stickCoordinator.invalidate()
        settleMachine.cancel()
        closeSettleWatch()
        sendFrameStartedAt = nil
        sendFrameRestickLogged = false
        bottomDistanceRecorder.contentEndVisible = false
        bottomDistanceRecorder.latest = 0
        topVisibleEntryID = nil
        isNearBottom = newID.map { threadAnchor($0).atBottom } ?? true
        awayUnread.resetAll()
    }

    /// 观察收官清账：代号与兜底任务一并落空（状态
    /// 机已在 step 内自回未观察态）
    func closeSettleWatch() {
        settleGeneration = nil
        settleFallbackTask?.cancel()
        settleFallbackTask = nil
    }
}
