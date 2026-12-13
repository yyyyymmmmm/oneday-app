import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI

/// A-11 结构拆分（2026-11-16）：自 GoalsView.swift 按职责拆出（列表行与共享行件），零行为变更（DESIGN §311）；goalActivityDotColor 因详情页跨文件共用去掉 private（可见性修饰），余逐字未改。

/// 未归类任务行（GD-2）：标题＋状态/来源小字＋右端
/// 「归组」菜单（选进行中目标即归组，动作经 onAssign
/// 回到列表页的 Store 调用）。独立成 View 与列表页
/// 解耦（同 GoalRowView 的拆分先例）
struct UngroupedTaskRowView: View {
    let row: BridgeUngroupedTask
    let detail: String
    let targets: [BridgeGoal]
    let onAssign: (String) -> Void

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            Image(systemName: "checklist")
                .font(.body)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(2)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                ForEach(targets, id: \.id) { goal in
                    Button(goal.title) {
                        onAssign(goal.id)
                    }
                }
            } label: {
                Text("归组")
                    .font(.body)
                    .foregroundStyle(DesignTokens.accent)
            }
        }
        .padding(.vertical, OneDayMetrics.spacingSM)
    }
}

/// 未归类任务管理页（§453，用户 2026-11-24 亲点）：
/// 原整区（说明段＋逐条归组行）占目标页主体，与 Muse
/// 目标页「纯目标列表」形态不符——整区移出主体、收进
/// 本页，目标页只留一行入口。功能一件不少：说明、行
/// 小字（状态＋来源）、归组菜单、失败注记全随区搬入。
/// 数据与动作仍走 GoalsStore 同一口（归组→回读刷新）。
/// 归类口径不变：只呈现＋用户点归，系统不自动归组
/// 【2026-11-14 19:05 用户拍板】；纯系统/定时任务不
/// 在此面（归台账）
struct UngroupedTasksView: View {
    @Environment(AppState.self) private var appState
    private var store: GoalsStore {
        appState.sharedGoalsStore()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("在对话里安排的、采纳点子时生成的任务，还没归到目标下。归组后，它的进展会记到那个目标里。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .padding(.bottom, OneDayMetrics.spacingS)
                VStack(spacing: 0) {
                    ForEach(store.ungroupedTasks, id: \.taskId) { row in
                        if row.taskId
                            != store.ungroupedTasks.first?.taskId {
                            GroupDivider()
                        }
                        UngroupedTaskRowView(
                            row: row,
                            detail: Self.rowDetail(row),
                            targets: store.goals.filter {
                                $0.status == .active
                            }
                        ) { goalID in
                            Task {
                                await store.assignUngroupedTask(
                                    appState: appState,
                                    taskID: row.taskId,
                                    toGoalID: goalID
                                )
                            }
                        }
                    }
                }
                if store.ungroupedTasks.isEmpty {
                    Text("暂时没有未归类的任务。")
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .padding(.vertical, OneDayMetrics.spacingSM)
                }
                if let note = store.ungroupedNote {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.danger)
                        .padding(.top, OneDayMetrics.spacingS)
                }
            }
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.vertical, OneDayMetrics.spacingM)
        }
        .background(DesignTokens.pageBackground.ignoresSafeArea())
        .navigationTitle("未归类任务")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 未归类行小字：状态（桥给的原生状态经既有状态
    /// 呈现解析）＋来源；状态缺失时只给来源，不编
    /// （自 GoalsView 原 helper 随区搬入，口径逐字不变）
    private static func rowDetail(
        _ row: BridgeUngroupedTask
    ) -> String {
        let origin = UngroupedTaskPresentation.originLabel(row.origin)
        guard let status = row.status else { return origin }
        let label = KanbanStatusPresentation.resolve(
            status: status, blockKind: nil, lastFailureError: nil
        ).label
        return "\(label) · \(origin)"
    }
}

/// 分类七行（0.40.0）：图标＋类名＋右端「＋」，空态整页
/// 与分类选择 sheet 共用同一组件（规格第三章：同一分类
/// 组件两处复用）。图标走 SF Symbols 同语义位（宪法
/// §4），不仿绘参照图的 3D/字形原图
struct GoalCategoryRowsView: View {
    var onPick: (GoalCategory) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(
                Array(GoalCategory.creationOrder.enumerated()),
                id: \.element
            ) { index, category in
                if index > 0 {
                    GroupDivider()
                }
                Button {
                    onPick(category)
                } label: {
                    HStack(spacing: OneDayMetrics.spacingSM) {
                        Image(systemName: category.symbolName)
                            .font(.body)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .frame(width: 24)
                        Text(category.title)
                            .font(.body)
                            .foregroundStyle(DesignTokens.primaryText)
                        Spacer()
                        Image(systemName: "plus")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.tertiaryText)
                    }
                    .contentShape(Rectangle())
                    .padding(.horizontal, OneDayMetrics.spacingSM)
                    .padding(.vertical, OneDayMetrics.spacingSM)
                }
                .buttonStyle(.odPressable)
            }
        }
        .odGroup()
    }
}

/// 分类选择 sheet（有目标时从底部创建区/工具栏进入）：
/// 选完把分类交给上层换成介绍卡（同一个 sheet 内换
/// 内容，不叠第二层 sheet；§238 前是换新建表单）
struct GoalCategorySheetView: View {
    @Environment(\.dismiss) private var dismiss
    var onPick: (GoalCategory) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(
                    alignment: .leading, spacing: OneDayMetrics.spacingL
                ) {
                    Text("选一个类别，接下来在对话里把目标聊定。")
                        .font(.body)
                        .foregroundStyle(DesignTokens.secondaryText)
                    GoalCategoryRowsView(onPick: onPick)
                }
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.top, OneDayMetrics.spacingM)
                .padding(.bottom, OneDayMetrics.spacingXL)
            }
            .background(DesignTokens.pageBackground)
            .navigationTitle("创建目标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .fullscreenPopBridge()
    }
}

/// 分类介绍卡（GA-1，§238；§459 形态改判，用户
/// 2026-11-24 05:54 亲点「还有目标一样」对齐
/// Muse）：点分类后的第二步——形态自全屏页改半
/// 屏 bottom sheet（固定高 detent、背景列表可见、
/// 系统圆角），内容照 Muse 原口径：题＋两段短文
/// 案（黑字）＋开始吧；分类图标与 introLead 撤出
/// 本卡（introLead 仍供开旁聊引用道 SourceQuote
/// 消费），长段灰字整段删除——其中「拆成哪些里
/// 程碑」是谎话（里程碑已随 G-6 全摘），永不许再
/// 出现。主钮「开始吧」＝开目标旁聊在对话里聊定
/// （GA-2 终局：目标由智能体在对话里经 goals_
/// create 落桥、source=chat）。
/// 开始吧配色归属：改饱和蓝底白字已由 108 主钮包
/// （feat/primary-button-unify @9390491，跟改清单
/// 明列本卡）覆盖——本包只改形态与文案，钮的取
/// 色两行归 108 包——0.50.111 合并时已按 108
/// 口径落 primarySaturated＋白字（见钮内注）。
/// 「直接填写」去向待主线裁（§459 交卷单列）：参
/// 照里没有这条路、按对齐口径倾向摘除，但属行为
/// 变更——本包原样保留、只报不裁（GA-1 旧定版
/// 「表单不删、只降次级」在裁决前继续有效）
struct GoalIntroView: View {
    let category: GoalCategory
    var onStart: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var featureRows: [(symbol: String, title: String, detail: String)] {
        [
            (
                "bubble.left.and.text.bubble.right",
                L10n.string("对话中一起厘清目标"),
                L10n.format("天天会通过几个简短问题，帮你把「%@」想法落成清晰、可衡量的目标。", category.title)
            ),
            (
                "checklist",
                L10n.string("自动沉淀行动与进展"),
                L10n.string("聊定后自动生成目标档案，后续对话里的相关任务和进展都会自动归档到这条目标下。")
            ),
            (
                "chart.line.uptrend.xyaxis",
                L10n.string("持续追踪与定期复盘"),
                L10n.string("随时可以在目标页查看当前节奏，并结合每日动态与点子持续推进。")
            ),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    // 顶部居中语义主色图标徽章 + 标题 + 一句话说明（全站统一语义色）
                    VStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(DesignTokens.accent)
                                .frame(width: 56, height: 56)
                                .shadow(color: DesignTokens.accent.opacity(0.22), radius: 10, y: 4)

                            Image(systemName: category.symbolName)
                                .font(DesignTokens.sectionTitle.weight(.semibold))
                                .foregroundStyle(DesignTokens.onAccent)
                        }
                        .padding(.top, 26)
                        .accessibilityHidden(true)

                        Text("创建\(category.title)目标")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(DesignTokens.primaryText)
                            .multilineTextAlignment(.center)

                        Text("通过一段轻松对话定下目标，后续由天天帮你持续追踪进度。")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                    }

                    // 三条大厂标准流程说明（同连接器授权页节奏）
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(featureRows.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .top, spacing: 14) {
                                Image(systemName: item.symbol)
                                    .font(DesignTokens.listRowTitle.weight(.medium))
                                    .foregroundStyle(DesignTokens.accent)
                                    .frame(width: 24, height: 24)
                                    .padding(.top, 1)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DesignTokens.primaryText)
                                    Text(item.detail)
                                        .font(.footnote)
                                        .foregroundStyle(DesignTokens.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }

            // 底部固定双按钮：全站统一主色胶囊「开始吧」+「暂不创建」
            VStack(spacing: 10) {
                Button {
                    Haptics.selection()
                    onStart()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bubble.left.fill")
                            .font(DesignTokens.listRowDetail.weight(.semibold))
                        Text("开始吧")
                            .font(.headline)
                    }
                    .foregroundStyle(DesignTokens.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(DesignTokens.accent, in: Capsule())
                }
                .buttonStyle(.odPressable)

                Button {
                    Haptics.selection()
                    dismiss()
                } label: {
                    Text("暂不创建")
                        .font(.body.weight(.medium))
                        .foregroundStyle(DesignTokens.primaryText)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .background(DesignTokens.pageBackground.ignoresSafeArea())
        .presentationDetents([.fraction(0.68), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(32)
    }
}

/// 分组头（§485 全抄口径，照 Muse 目标页段头量
/// 测）：纯色点 Ø10（进行中＝success 绿、已完成＝
/// inkMuted 灰）＋组名 groupHeader 角色（Title3
/// 20 semibold、bodyInk 深色字）。旧形态（17pt
/// 浅绿底盘＋6.5pt 点＋.body semibold 绿字）整件
/// 退役——参照段头无底盘、字为深色（审计 D3）。
/// 已完成组头字阶/字色随进行中组统一（其折叠＋
/// 计数形态不变，审计 §四.3）
struct GoalGroupHeader: View {
    let title: String
    let completed: Bool

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Circle()
                .fill(completed ? DesignTokens.tertiaryText : DesignTokens.success)
                .frame(width: 8, height: 8)
            // 与行题 contentListTitle (20pt Semibold) 拉开层级：分组头用次色 15pt Semibold
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
        }
    }
}

/// 目标方形勾选框（22pt，照 Muse 行实测）：即状态开关
/// ——点框标完成/重开，走 PATCH 回读口径（调用方负责）
struct GoalCheckBox: View {
    let done: Bool
    var onToggle: () -> Void

    var busy = false
    var title = ""

    var body: some View {
        Button(action: onToggle) {
            Group {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(done ? DesignTokens.accent : DesignTokens.secondaryText)
                }
            }
            .padding(.top, 2)
            .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
        .disabled(busy)
        .accessibilityLabel(
            done
                ? Text("重新打开目标：\(title)")
                : Text("标记目标完成：\(title)")
        )
        .accessibilityValue(done ? Text("已完成") : Text("未完成"))
        .odSensoryFeedback(.success, trigger: done) { oldValue, newValue in
            !oldValue && newValue
        }
    }
}

/// 目标扁平行：勾选框（状态开关）＋标题/进展摘要（点进
/// 详情）＋⋮ 菜单（编辑/状态/删除收进菜单，照设计档）
/// 活动状态点色（GD-1 呈现）：正在办＝主色、卡住
/// 了＝危险色、等着/闲置＝弱灰（与组头状态点同语
/// 义：色只表状态、不作装饰）
func goalActivityDotColor(
    _ state: GoalActivityState
) -> Color {
    switch state {
    case .running: return DesignTokens.accent
    case .blocked: return DesignTokens.danger
    case .waiting, .idle: return DesignTokens.tertiaryText
    }
}

struct GoalRowView: View {
    @Environment(AppState.self) private var appState
    let store: GoalsStore
    let goal: BridgeGoal
    let summary: String
    let acting: Bool
    var onToggleStatus: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void
    var onSetCategory: (GoalCategory?) -> Void = { _ in }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            GoalCheckBox(done: goal.status == .completed, onToggle: onToggleStatus, busy: acting, title: goal.title)
                .disabled(acting)

            NavigationLink {
                if store.organizationRows.first(where: { $0.id == goal.id })?.isTask == true {
                    KanbanTaskDetailView(store: appState.sharedKanbanStore(), taskID: goal.id)
                } else {
                    GoalDetailView(store: store, goalID: goal.id)
                }
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(goal.title)
                        .font(.title3.weight(.semibold))
                        .strikethrough(goal.status == .completed)
                        .foregroundStyle(goal.status == .completed ? DesignTokens.secondaryText : DesignTokens.primaryText)
                        .multilineTextAlignment(.leading)
                    if let category = goal.category
                        ?? store.organizationRows.first(where: { $0.id == goal.id })?.category {
                        Text(category.title + (goal.category == nil ? L10n.string(" · 建议") : ""))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.secondaryText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(DesignTokens.tertiaryBackground, in: Capsule())
                    }
                    if let activity = goal.activity, activity.linkedCount > 0 {
                        HStack(spacing: 6) {
                            Circle().fill(goalActivityDotColor(activity.state)).frame(width: 6, height: 6)
                            Text(activity.label.isEmpty ? activity.state.title : activity.label)
                        }
                        .font(.footnote).foregroundStyle(DesignTokens.secondaryText)
                        if goal.status == .active, let task = activity.focusTask, !task.title.isEmpty, task.title != goal.title, task.title != summary {
                            Label(task.title, systemImage: "arrow.right").font(.subheadline)
                                .foregroundStyle(DesignTokens.primaryText).lineLimit(2)
                        }
                    }
                    if !summary.isEmpty { ArticleBody(summary, summaryLines: 3) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.odPressable)
            Menu {
                Menu("设置分类") {
                    Button("未分类") { onSetCategory(nil) }
                    ForEach(GoalCategory.creationOrder, id: \.self) { category in
                        Button(category.title) { onSetCategory(category) }
                    }
                }
                Button {
                    onEdit()
                } label: {
                    Label("编辑目标", systemImage: "pencil")
                }
                Button {
                    onToggleStatus()
                } label: {
                    Label(
                        goal.status == .completed ? "重新打开" : "标为完成",
                        systemImage: goal.status == .completed
                            ? "arrow.uturn.backward" : "checkmark.circle"
                    )
                }
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("删除目标", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.tertiaryText)
                    .frame(
                        width: OneDayMetrics.minTapTarget,
                        height: OneDayMetrics.minTapTarget
                    )
                    .contentShape(Rectangle())
            }
            // 0.43.0（A11Y-V6）：⋮ 菜单钮补标签（文件
            // 行同钮已有「更多操作」先例，此处对齐）
            .accessibilityLabel("更多操作")
            .disabled(acting)
        }
    }

}

/// Shared hierarchy and category filtering for personal tasks and AI tasks.
struct GoalOrganizerView: View {
    @Environment(AppState.self) private var app
    let store: GoalsStore
    var parent: String?
    @State private var newFolder = ""
    @State private var namingFolder = false
    @State private var moving: GoalPlacement?

    private var layout: GoalOrganizer { store.organizer }
    private var board: String { store.organizationBoard }
    private var rows: [GoalPlacement] {
        store.organizationRows.filter { $0.parent == parent }
    }
    private func title(_ row: GoalPlacement) -> String {
        row.folderName ?? store.goal(id: row.id)?.title ?? row.id
    }

    var body: some View {
        List {
            if let error = layout.error {
                Section { Text(error).foregroundStyle(DesignTokens.danger) }
            }
            if !layout.ready && layout.error == nil {
                ProgressView("正在读取清单…")
            } else {
                ForEach(rows) { row in
                    HStack {
                        if row.folderName != nil {
                            NavigationLink {
                                GoalOrganizerView(store: store, parent: row.id)
                            } label: {
                                Label(title(row), systemImage: "folder")
                            }
                        } else {
                            NavigationLink {
                                if row.isTask {
                                    KanbanTaskDetailView(store: app.sharedKanbanStore(), taskID: row.id)
                                } else {
                                    GoalDetailView(store: store, goalID: row.id)
                                }
                            } label: {
                                Label(title(row), systemImage: store.goal(id: row.id)?.status == .completed ? "checkmark.circle" : "circle")
                            }
                        }
                        Menu {
                            Button("移动到…", systemImage: "folder") { moving = row }
                            if row.folderName == nil {
                                Menu("设置分类") {
                                    Button("未分类") { updateCategory(row, nil) }
                                    ForEach(GoalCategory.creationOrder, id: \.self) { category in
                                        Button(category.title) { updateCategory(row, category) }
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(L10n.format("整理%@", title(row)))
                    }
                }
                .onMove(perform: reorder)
                if rows.isEmpty && layout.ready { Text("这里还没有事项").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(parent.flatMap { layout.records[$0]?.folderName ?? store.goal(id: $0)?.title } ?? L10n.string("我的清单"))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                EditButton()
                Button("新建文件夹", systemImage: "folder.badge.plus") {
                    newFolder = ""
                    namingFolder = true
                }
            }
        }
        .disabled(layout.busy)
        .task(id: board) { await layout.load(app: app, board: board) }
        .refreshable { await layout.load(app: app, board: board) }
        .blurScaleAlert(Text("新建文件夹"), isPresented: $namingFolder) {
            TextField("文件夹名称", text: $newFolder)
            Button("取消", role: .cancel) {}
            Button("创建") {
                let name = newFolder.trimmingCharacters(in: .whitespacesAndNewlines)
                let row = GoalPlacement(id: "folder-" + UUID().uuidString, parent: parent,
                                        position: (rows.last?.position ?? 0) + 1024, folderName: name, category: nil)
                Task { await layout.save(row, app: app, board: board) }
            }
            .disabled(newFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .sheet(item: $moving) { row in
            NavigationStack {
                List {
                    Button("清单顶层") { move(row, into: nil) }
                    ForEach(store.organizationRows.filter { layout.canMove(row.id, into: $0.id) && (row.folderName == nil || $0.folderName != nil) }) { candidate in
                        Button { move(row, into: candidate.id) } label: {
                            Label(title(candidate), systemImage: candidate.folderName == nil ? "checklist" : "folder")
                        }
                    }
                    if let error = layout.error { Text(error).foregroundStyle(DesignTokens.danger) }
                }
                .disabled(layout.busy)
                .navigationTitle("移动到")
                .toolbar { Button("取消") { moving = nil } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func updateCategory(_ row: GoalPlacement, _ category: GoalCategory?) {
        var updated = row
        updated.category = category
        updated.categoryIsExplicit = true
        Task { _ = await layout.save(updated, app: app, board: board) }
    }

    private func move(_ row: GoalPlacement, into destination: String?) {
        var updated = row
        updated.parent = destination
        updated.position = (store.organizationRows.last { $0.parent == destination }?.position ?? 0) + 1024
        Task {
            if await layout.save(updated, app: app, board: board) { moving = nil }
        }
    }

    private func reorder(_ offsets: IndexSet, to destination: Int) {
        guard offsets.count == 1, let source = offsets.first else { return }
        var ordered = rows
        var changed = ordered.remove(at: source)
        let index = destination > source ? destination - 1 : destination
        let left = index > 0 ? ordered[index - 1].position : (ordered.first?.position ?? 0) - 2048
        let right = index < ordered.count ? ordered[index].position : left + 2048
        changed.position = (left + right) / 2
        if left < changed.position && changed.position < right {
            Task { await layout.save(changed, app: app, board: board) }
        } else {
            layout.error = L10n.string("相邻事项的位置已重合，请先将其中一项移至末尾。")
        }
    }
}
