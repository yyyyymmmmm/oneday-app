import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

// MARK: - 顶栏状态、按钮簇、中枢入口与对话内查找（Batch 5 #53 从 ChatView.swift 拆离）

extension ChatView {
    /// 顶栏状态行（0.6.0 立；0.6.1 改短词；0.7.0 通道
    /// 口径修正）：词由 OneDayCore.OverviewStatusLine
    /// 对「桥快照＋Hermes 通道探活」双输入纯派生，只报
    /// 可证事实短词（联系不上／待审批 N／在线）
    var overviewStatusWord: String {
        overviewStore?.statusLine ?? "联系不上"
    }

    var overviewBadgeCount: Int {
        overviewStore?.badgeCount ?? 0
    }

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
                    Text(
                        findController.session.matches.isEmpty
                            ? "无结果"
                            : "\(findController.session.currentIndex + 1)/\(findController.session.matches.count)"
                    )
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
        .task(id: findController.query) {
            guard findController.isPresented else { return }
            guard findController.normalizedQuery != nil else {
                findController.clearMatches()
                return
            }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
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

    /// 顶带（§449；2026-11-27 用户亲令改版）：
    /// 汉堡/查找/铃铛与居中身份区同带。
    /// 2026-11-27 改版：右侧查找/铃铛两按钮收进同一胶囊容器
    /// 2026-12-06 顶栏归位：切换钮与铃铛一度各回右侧独立玻璃圆盘。
    /// 2026-12-07 先生原话恢复：一颗胶囊装两钮（主题切换＋铃铛，
    /// 铃铛最右），胶囊共用一个玻璃容器，两钮不再各戴圆盘。
    /// 左右按钮与头像顶缘由顶对齐容器直接对齐。
    var topBand: some View {
        MainTabHeader(onControlsHeightChange: reportTopBandHeight) {
            headerIdentityHero
        } trailing: {
            headerRightCapsule
        }
        .environment(appState)
    }

    /// 右上胶囊（2026-12-07 恢复）：主题切换＋铃铛同住一颗玻璃
    /// 胶囊；两钮只出图形与点按，玻璃容器由胶囊统一提供。
    var headerRightCapsule: some View {
        HStack(spacing: 0) {
            themeToggleButton
            bellButton
        }
        .glassEffect(.regular, in: Capsule())
    }

    /// 右钮：铃铛＋角标（角标＝未读通知＋待审批，总览桥聚合；2026-11-27 改版）
    /// 2026-12-07：玻璃容器改由右上胶囊统一提供，本钮不再自带圆盘。
    var bellButton: some View {
        Button {
            SheetCoordinator.shared.request(.notifications) { showNotifications = true }
        } label: {
            bellButtonLabel
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel(bellAccessibilityLabel)
    }

    /// 铃铛标（钮内图形＋角标，不含玻璃容器）。
    var bellButtonLabel: some View {
        ZStack(alignment: .topTrailing) {
            Image(systemName: "bell")
                .font(.system(
                    size: HeaderButtonSpec.glyphPointSize,
                    weight: .regular
                ))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(
                    width: HeaderButtonSpec.diameter,
                    height: HeaderButtonSpec.diameter
                )
            if overviewBadgeCount > 0 {
                Text("\(overviewBadgeCount)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(DesignTokens.onAccent)
                    .padding(.horizontal, OneDayMetrics.spacingXS)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(DesignTokens.dangerFill, in: Capsule())
                    .offset(x: 4, y: -4)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Circle())
        .frame(
            width: OneDayMetrics.minTapTarget,
            height: OneDayMetrics.minTapTarget
        )
        .contentShape(Rectangle())
    }

    /// 铃铛无障碍文案（胶囊内钮与独立圆钮共用）。
    var bellAccessibilityLabel: String {
        overviewBadgeCount > 0
            ? "通知，\(overviewBadgeCount) 条待处理"
            : "通知"
    }

    /// 墨滴切换钮：点按触发墨滴破屏翻页；图标映当前外观（深色月／浅色日，
    /// 与参考实现同口径）；中心经 inkDropRoot 坐标系量测，供墨滴原点。
    /// 2026-12-07：与铃铛同住右上胶囊，玻璃由胶囊提供；墨滴原点随钮实测中心走。
    var themeToggleButton: some View {
        Button {
            inkFlipController.requestFlip()
        } label: {
            Image(systemName: inkFlipController.isDarkNow ? "moon" : "sun.max")
                .font(.system(size: HeaderButtonSpec.glyphPointSize, weight: .regular))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(width: HeaderButtonSpec.diameter, height: HeaderButtonSpec.diameter)
                .contentShape(Circle())
                .onGeometryChange(for: CGPoint.self) { proxy in
                    let frame = proxy.frame(in: .named("inkDropRoot"))
                    return CGPoint(x: frame.midX, y: frame.midY)
                } action: { _, center in
                    inkFlipController.toggleOrigin = center
                }
        }
        .buttonStyle(.odPressable)
        .accessibilityLabel(
            inkFlipController.isDarkNow
                ? L10n.string("切换到浅色模式")
                : L10n.string("切换到深色模式")
        )
        .accessibilityIdentifier("theme.toggle")
    }

    /// 居中身份区（§434）：大头像 67pt 居中＋名/状态身份胶囊
    /// §名下状态行改造（2026-11-27）：传入活动短语与连接状态词
    /// 活动短语优先 SSE 工具/思考写入；空时回落本轮相位
    /// 人话（思考中 / 正在回复 / 同步中…），避免连环调
    /// 工具时胶囊空白只剩底部三点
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
        _ = sendingLabelWakeEpoch
        let submitting = currentThread.map { thread in
            thread.entries.contains { entry in
                (submitJobs[entry.id] != nil
                    || pumpInFlightEntryIDs.contains(entry.id))
                    && !entry.sendFailed
                    && entry.sendState != .delivered
                    && entry.sendState != .accepted
                    && entry.sendState != .failed
                    && SendingLabelPolicy.showsSendingLabel(
                        elapsed: Date().timeIntervalSince(
                            entry.createdAt),
                        hasGenerationSignal: false)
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
            liveActivityPhrase: activity,
            thinkingStartedAt: thinkingStart,
            hubZoomNamespace: hubZoomNamespace,
            onOpenHub: { presentHub() },
            onFindInConversation: { findController.open() },
            onForkSession: currentThread?.serverSessionID != nil
                ? { forkCurrentSession() }
                : nil
        )
        .hubCover(isPresented: $showHub, namespace: hubZoomNamespace) {
            hubCover
        }
    }

    // MARK: - D9 对话内查找（§503 全件接线）

    /// 执行查找（键盘「搜索」键）
    func performFind() {
        recomputeFind()
    }

    /// 重算命中：计算委托给 Core ChatFind，状态与高亮生命周期归 findController
    func recomputeFind(allowHunt: Bool = true) {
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
        findController.close()
    }

    func huntFindWindow(
        query: String, thread: ChatThread
    ) {
        guard let sessionID = thread.serverSessionID,
              !sessionID.isEmpty
        else { return }
        let huntKey = "\(thread.id.uuidString)|\(query)"
        guard findController.huntedKey != huntKey else { return }
        findController.huntedKey = huntKey
        let threadID = thread.id
        let token = UUID()
        findController.huntToken = token
        let folded = query.lowercased()
        Task { @MainActor in
            var entries: [SessionTimelineEntry] = []
            var cursor: Int64?
            for _ in 0..<10 {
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
                    if entries.isEmpty { return }
                    break
                }
                entries.append(contentsOf: page.entries)
                guard currentThreadID == threadID,
                      findController.huntToken == token,
                      let next = page.nextCursor, next != cursor
                else { break }
                cursor = next
            }
            guard currentThreadID == threadID,
                  findController.huntToken == token,
                  findController.normalizedQuery == query
            else { return }
            let direct = entries.first { entry in
                entry.text?.lowercased().contains(folded) == true
            }?.rowID
            let order = AroundWindowHunt.probeOrder(
                promptRowIDs: entries.map(\.rowID),
                directRowID: direct
            )
            for rowID in order {
                guard currentThreadID == threadID,
                      findController.huntToken == token,
                      findController.normalizedQuery == query
                else { return }
                guard let page = try? await appState.performAdmin(
                    { client, config in
                        try await client.sessionMessagesAround(
                            config: config, id: sessionID,
                            rowID: rowID,
                            limit: AroundWindowHunt.pageLimit
                        )
                    }
                ) else { continue }
                guard page.messages.contains(where: { message in
                    message.content.lowercased().contains(folded)
                }) else { continue }
                insertHuntedWindow(page.messages, into: thread)
                recomputeFind(allowHunt: false)
                return
            }
        }
    }
}
