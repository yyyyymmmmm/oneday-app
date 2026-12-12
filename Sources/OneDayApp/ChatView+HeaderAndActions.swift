import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

// MARK: - 顶栏、中枢入口与对话内查找

extension ChatView {
    /// D9：对话内查找栏（对标 iOS Messages）
    /// 字段行＝ExpandingSearchPill（2026-12-06 落码，
    /// Stringers morphing-search-filter-pill：无筛选，只留搜索钮＋×）。
    var findBar: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            // 搜索框展开（Stringers morphing-search-filter-pill 落码）：
            // 点搜索钮，输入框从图标处长出来；× 只收起（query 保留），
            // 整栏关闭仍走末尾「关闭搜索」钮（closeFind 清空 query）。
            // 命中计数与清除词钮是查找专属件，留在 pill 外、行为不动。
            HStack(spacing: OneDayMetrics.spacingS) {
                ExpandingSearchPill(
                    query: $findController.query,
                    placeholder: "在对话中搜索",
                    initiallyExpanded: true,
                    expandAccessibilityLabel: "搜索",
                    collapseAccessibilityLabel: "收起",
                    onSubmit: { performFind() }
                )

                if !findController.trimmedQuery.isEmpty {
                    Text(findResultLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .monospacedDigit()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(DesignTokens.fieldFill, in: Capsule())
                }

                if !findController.query.isEmpty {
                    Button {
                        findController.query = ""
                        findController.clearMatches()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(DesignTokens.calloutText)
                            .foregroundStyle(DesignTokens.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清除搜索词")
                    .contentShape(Rectangle())
                    .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: OneDayMetrics.minTapTarget)
            .glassEffect(.regular, in: Capsule())

            HStack(spacing: 4) {
                Button {
                    navigateToPreviousMatch()
                } label: {
                    Image(systemName: "chevron.up")
                        .font(DesignTokens.listRowDetail.weight(.semibold))
                        .foregroundStyle(
                            findController.session.matches.isEmpty ? DesignTokens.tertiaryText : DesignTokens.primaryText
                        )
                        .frame(width: 34, height: 34)
                        .glassEffect(.regular, in: Circle())
                }
                .disabled(findController.session.matches.isEmpty)
                .buttonStyle(.odPressable)
                .accessibilityLabel("上一条命中")
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)

                Button {
                    navigateToNextMatch()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(DesignTokens.listRowDetail.weight(.semibold))
                        .foregroundStyle(
                            findController.session.matches.isEmpty ? DesignTokens.tertiaryText : DesignTokens.primaryText
                        )
                        .frame(width: 34, height: 34)
                        .glassEffect(.regular, in: Circle())
                }
                .disabled(findController.session.matches.isEmpty)
                .buttonStyle(.odPressable)
                .accessibilityLabel("下一条命中")
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)

                Button {
                    closeFind()
                } label: {
                    Image(systemName: "xmark")
                        .font(DesignTokens.listRowDetail.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                        .frame(width: 34, height: 34)
                        .glassEffect(.regular, in: Circle())
                }
                .buttonStyle(.odPressable)
                .accessibilityLabel("关闭搜索")
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
            }
        }
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .padding(.vertical, OneDayMetrics.spacingXS)
        .transition(.move(edge: .top).combined(with: .opacity))
        .onChange(of: currentThreadID) { _, _ in closeFind() }
        .onChange(of: appState.accountGeneration) { _, _ in closeFind() }
        .task(id: findController.query) {
            guard findController.isPresented else { return }
            guard findController.normalizedQuery != nil else {
                findController.clearMatches()
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, findController.isDebouncing else { return }
            recomputeFind()
        }
    }

    /// 与头像在同一托管视图内呈现，交互式缩放由系统导航转场驱动。
    var hubCover: some View {
        AgentHubView(
            onApprovalChanged: {
                Task { await overviewStore?.refresh(appState: appState) }
            },
            modelEntry: HubModelEntry(
                current: { currentChoice },
                onSelect: { choice in
                    selectCurrentChoice(choice)
                },
                onTap: {
                    showHub = true
                },
                followsDefault: {
                    let ids = currentModelAccountIDs
                    let key = AppState.sessionModelKey(serverSessionID: ids.serverSessionID, threadID: ids.threadID)
                    return appState.sessionModelChoices[key] == nil
                },
                followDefault: {
                    let ids = currentModelAccountIDs
                    let key = AppState.sessionModelKey(serverSessionID: ids.serverSessionID, threadID: ids.threadID)
                    appState.sessionModelChoices.removeValue(forKey: key)
                    appState.persistSessionModelChoices()
                }
            )
        )
    }

    /// 开中枢（§502）
    func presentHub() {
        showHub = true
    }

    /// 顶簇本体（TopBarGuideHost），列表顶留位据此记账
    var topBarCluster: some View {
        VStack(spacing: OneDayMetrics.rowInnerGap) {
            topBand
            if findController.isPresented {
                findBar
            }
        }
    }

    var topBand: some View {
        MainTabHeader(onControlsHeightChange: reportTopBandHeight) {
            headerIdentityHero
        } trailing: {
            EmptyView()
        }
        .environment(appState)
        // 顶栏由独立的 UIHostingController 托管，显式传入中枢使用的总览数据。
        .environment(overviewStore)
    }

    /// 顶栏只显示本对话的提交状态，处理过程由消息列表承载。
    var headerIdentityHero: some View {
        // 仅本轮在飞时展示名下状态；落定后短语/相位
        // 残留一律不进胶囊（治「回复完了还挂正在回复」）
        let inFlight = isDrivingRun
            || isStreaming
            || activeRunThreadID != nil
        let ownsActivity = activeRunThreadID == nil || activeRunThreadID == currentThread?.id
        // 发送中只认真在飞条目（2026-12-12 双份治本
        // 同批）：旧工单/旧泵标记挂在已送达/已失败
        // 条目上不许冒充发送中——受理后即清、无残留。
        // 另加 HQ 两件套宽限（发送慢专题）：上屏满
        // 2 秒仍未受理才亮「发送中」，正常发送回执
        // 先到全程看不见（2.05s 唤醒重算）
        // 顶栏与纸飞机同口径（2026-12-12 362 复
        // 查收窄）：只认真在投递且超本次投递宽限
        // 的「发送中」；排队/上传/等待连接由活动
        // 行与纸飞机回执承载，顶栏不冒充发送中，
        // 生成信号在场亦不报（共用判定内含）
        let submitting = currentThread.map { thread in
            thread.entries.contains { entry in
                (submitJobs[entry.id] != nil
                    || pumpInFlightEntryIDs.contains(entry.id))
                    && !entry.sendFailed
                    && sendPresentationLabel(for: entry)
                        == "发送中"
            }
        } ?? false
        // 2026-12-12 先生真机返工：活动状态只在思考
        // 折叠行报一处，顶栏名牌下不再重复同文案
        // （图证两处同报「分析画面」）；顶栏只留名。
        // 发送中无折叠行承载，仍在此报。
        let activity = submitting && !(inFlight && ownsActivity)
            ? "发送中" : nil
        let thinkingStart: Date? = nil
        return HubIdentityCapsule(
            displayName: appState.agentDisplayName,
            avatar: appState.agentAvatarImage,
            characterPresetID: appState.agentCharacterPresetID,
            avatarRevision: appState.agentProfileStore.revision,
            pendingActionCount: appState.hubPendingActionCount,
            liveActivityPhrase: activity,
            thinkingStartedAt: thinkingStart,
            hubZoomNamespace: hubZoomNamespace,
            onOpenHub: { presentHub() },
            onFindInConversation: {
                cancelPendingScroll()
                findController.open()
            },
            onForkSession: currentThread?.serverSessionID != nil
                ? { forkCurrentSession() }
                : nil
        )
        .hubCover(isPresented: $showHub, namespace: hubZoomNamespace) {
            hubCover
        }
    }

    // MARK: - D9 对话内查找（§503 全件接线）

    private var findResultLabel: String {
        if findController.isDebouncing || (findController.huntToken != nil
            && findController.huntToken == searchHuntToken) {
            return L10n.string("搜索中")
        }
        let session = findController.session
        if !session.matches.isEmpty { return "\(session.currentIndex + 1)/\(session.matches.count)" }
        return L10n.string(findController.historyFailed ? "搜索失败" : "无结果")
    }

    /// 执行查找（键盘「搜索」键）
    func performFind() {
        recomputeFind()
    }

    /// 重算命中：计算委托给 Core ChatFind，状态与高亮生命周期归 findController
    func recomputeFind(allowHunt: Bool = true) {
        guard findController.isPresented else { return }
        findController.isDebouncing = false
        if allowHunt, let token = findController.huntToken, acceptsFocusRequest(token) { return }
        guard let thread = currentThread,
              let query = findController.normalizedQuery
        else {
            findController.clearMatches()
            return
        }
        let stubs = thread.sortedEntries.map { entry in
            ChatFind.EntryStub(
                id: entry.id, content: entry.content,
                isSearchable: entry.toolCard == nil
                    && entry.traceKey == nil
                    && entry.echoKey == nil
                    && entry.approvalKey == nil
            )
        }
        let found = ChatFind.matches(entries: stubs, query: query)
        guard !found.isEmpty else {
            findController.clearMatches()
            if allowHunt {
                huntFindWindow(query: query, thread: thread)
            }
            return
        }
        cancelPendingScroll()
        findController.huntToken = nil
        findController.historyFailed = false
        let anchorPosition = topVisibleEntryID.flatMap { anchorID in
            stubs.firstIndex { $0.id == anchorID }
        }
        let startIndex = ChatFind.nearestMatchIndex(
            matchPositions: found.map(\.position),
            anchorPosition: anchorPosition
        )
        var session = findController.session
        let target = session.recompute(
            matches: found.map(\.id), startIndex: startIndex
        )
        findController.session = session
        if let target {
            findController.applyTarget(target) { surfaceFocusEntry($0) }
        }
    }

    func findHighlightQuery(for entryID: UUID) -> String? {
        findController.highlightQuery(for: entryID)
    }

    func navigateToNextMatch() {
        findController.moveNext { surfaceFocusEntry($0) }
    }

    func navigateToPreviousMatch() {
        findController.movePrevious { surfaceFocusEntry($0) }
    }

    func closeFind() {
        if let token = findController.huntToken, searchHuntToken == token {
            cancelSearchFocus()
        }
        findController.close()
    }

    func huntFindWindow(
        query: String, thread: ChatThread
    ) {
        guard let sessionID = thread.serverSessionID,
              !sessionID.isEmpty
        else { return }
        let token = beginFocusRequest(for: thread.id)
        findController.huntToken = token
        let folded = query.lowercased()
        Task { @MainActor in
            @MainActor func isCurrent() -> Bool {
                acceptsFocusRequest(token) && findController.huntToken == token
                    && findController.isPresented && findController.normalizedQuery == query
                    && thread.modelContext != nil && thread.serverSessionID == sessionID
            }
            var failed = false
            defer {
                if isCurrent() { findController.historyFailed = failed }
                if findController.huntToken == token { findController.huntToken = nil }
                if searchHuntToken == token { cancelSearchFocus() }
            }
            var entries: [SessionTimelineEntry] = []
            var cursor: Int64?
            for _ in 0..<10 {
                guard isCurrent() else { return }
                let afterCursor = cursor
                guard let page = try? await appState.performAdmin(
                    { client, config in
                        try await client.sessionTimeline(
                            config: config, id: sessionID,
                            afterRowID: afterCursor,
                            limit: AroundWindowHunt.timelineLimit
                        )
                    }
                ) else {
                    failed = true
                    if entries.isEmpty { return }
                    break
                }
                guard isCurrent() else { return }
                entries.append(contentsOf: page.entries)
                guard let next = page.nextCursor, next != cursor else { break }
                cursor = next
            }
            guard isCurrent() else { return }
            let direct = entries.first { entry in
                entry.text?.lowercased().contains(folded) == true
            }?.rowID
            let order = AroundWindowHunt.probeOrder(
                promptRowIDs: entries.map(\.rowID),
                directRowID: direct
            )
            for rowID in order {
                guard isCurrent() else { return }
                guard let page = try? await appState.performAdmin(
                    { client, config in
                        try await client.sessionMessagesAround(
                            config: config, id: sessionID,
                            rowID: rowID,
                            limit: AroundWindowHunt.pageLimit
                        )
                    }
                ) else {
                    failed = true
                    continue
                }
                guard isCurrent() else { return }
                guard page.messages.contains(where: { message in
                    message.content.lowercased().contains(folded)
                }) else { continue }
                insertHuntedWindow(page.messages, into: thread)
                // 等 SwiftData 变更进入列表，收起查找或切会话后不再移动视口。
                await Task.yield()
                guard isCurrent() else { return }
                recomputeFind(allowHunt: false)
                return
            }
        }
    }
}
