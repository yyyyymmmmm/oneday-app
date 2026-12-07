import QuickLook
import OneDayCore
import OneDayDesign
import SwiftData
import SwiftUI
import UIKit

/// 文件格（0.20.0 底栏第四格）：照用户给的 Muse 资
/// 源库页——顶部身份区（左抽屉钮／中央身份胶囊／右
/// 钮），其下大分段 [文件｜影音内容]。
///
/// **交付物口径（ChatGPT / Claude Files 同理）**：
/// 真源＝聊天里真正发过的文件——用户气泡附件路径、
/// 助手 `[[deliver:…]]` / MEDIA / 成行路径；不是工作
/// 区全盘镜像。智能体只写盘未在气泡发出的、以及
/// SOUL/MEMORY／goals／ideas／定时快报等自有入口，
/// 都不进本页。完整工作区继续走 ••• →「系统文件」。
/// 取数：SwiftData 扫 ChatEntry＋DeliveryStore 解析
/// 登记号；目录 BFS 已退役。
///
/// **0.36.31 文件页 v2（规格 files-page-design-
/// 20261110 §4＋两附记）**：右上搜索钮撤除、改 •••
/// 菜单收纳（组1 显示 列表/网格、组2 排序 上次打开/
/// 上次修改/标题——页级状态 @AppStorage 持久化、两
/// 段共用；组3 系统文件；组4 上传文件）；搜索改下拉
/// 露出（滚动偏移触发、无新增手势件；下拉刷新因此
/// 退役——同一拉动手势只供一主，失败态给显式重试钮
/// 补位）；文件段网格＝双列内容卡（缩略首面＋展示标
/// 题＋类型签，§4.3 落值）；影音段补列表态；网格态
/// 文件段按 7 天窗分「最近/全部」（§4.5 自有口径）；
/// 打开写本地上次打开记录（排序辅助、丢了不伤数
/// 据，非第二真源——规格 §六切割声明）；条目菜单与
/// 打开分流按类型走 Core FileActionPolicy（附记硬规
/// 矩：文本类进文档阅读页并给复制文字/导出 PDF，敏
/// 感文件在本面已被准入挡下、浏览器面另有锁定）。
struct DeliverablesView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var modelContext
    // 动效走令牌＋resolved 出口（0.25.0 起本面口径）
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 纯原生模式：文件下载直连官方 /api/files/download

    /// §452 定版③：类别筛选片（全部/文档/图片/影
    /// 音/其他）——文件/影音分段退役，单列表单源
    @State private var category: LibraryCategory = .all
    /// §452 定版①：来源筛选（""＝全部来源）
    @State private var sourceFilter = ""
    /// §452.9：最近搜索（本地存、最近在前、上限 8）
    @AppStorage("library.recentSearches")
    private var recentSearchesRaw = "" 
    /// §369（缓存 C4）：名单走 AppState 共享店＋落盘
    /// 快照（LibraryListStore）——冷启先显快照、后台
    /// 对账换新，删除本地摘行不重拉；本面只读消费
    private var listStore: LibraryListStore {
        appState.sharedLibraryListStore()
    }
    private var deliverables: [Deliverable]? {
        listStore.deliverables
    }
    /// F1：派生快照指纹缓存（LibrarySnapshotCache，
    /// 输入未变回存量快照、不整趟重算）
    @State private var snapshotCache = LibrarySnapshotCache()
    @State private var loadError: String?
    @State private var pendingDelete: Deliverable?
    @State private var shareItem: FileShareItem?
    @State private var query = ""
    @State private var searchVisible = false
    /// 非图条目打开目的地（§125 合并）：旧
    /// previewEntry/readerEntry 双状态分流（预览页/
    /// 阅读页）退役，统一先进文件打开页
    @State private var previewEntry: WorkspaceFileEntry?
    @State private var catalogRoute: CatalogRoute?
    @State private var catalogPreview: FileShareItem?
    @State private var catalogShare: FileShareItem?

    private struct CatalogRoute: Identifiable {
        let entry: WorkspaceFileEntry
        let part: FilePart
        let action: FileItemAction

        var id: String { part.fileID }
    }

    /// 身份簇点按进中枢（§498：ContentPageHeader 的
    /// onOpenHub 落点，与动态/点子同式——原小胶囊在
    /// 本页不可点，收编后同义补齐）
    @State private var showHub = false
    /// 图片查看器路由（0.36.4）：图片直达查看器（系
    /// 统 zoom 转场、源＝格/卡的 matched 标记），不
    /// 再先进预览页
    @State private var viewerRoute: ImageViewerRoute?
    @Namespace private var viewerNamespace
    /// 上次打开记录（§4.3/§4.5 排序辅助，本地表）
    @State private var openHistory = FileOpenHistoryStore()
    /// 显示方式与排序：页级状态、持久化（§4.2）
    @AppStorage("files.displayMode")
    private var displayModeRaw = LibraryDisplayMode.list.rawValue
    @AppStorage("files.sort")
    private var sortRaw = LibrarySort.lastModified.rawValue
    @State private var uploadPickerPresented = false
    /// 动态解析后的上传目录（随服务端真实数据根更新，默认回落 /opt/data/uploads）
    @State private var resolvedUploadsPath: String = Self.uploadsPath
    @State private var systemFilesRoute: SystemFilesRoute?
    /// 定位高亮（§131）：「在文件页中打开」消费后置
    /// 位目标路径，行/卡闪高亮、数秒后自清
    @State private var revealedPath: String?
    @State private var isSelecting = false
    @State private var selectedPaths = Set<String>()
    @State private var showBatchDeleteConfirm = false
    @State private var toast: AppToast?

    /// 系统文件目的地（§131 泛化）：常规入口 dir/
    /// highlight 皆空；定位回指落空（文件不在聚合集
    /// 内）时带父目录＋文件名直达浏览器定位
    private struct SystemFilesRoute: Identifiable, Hashable {
        let dir: String?
        let highlight: String?
        var id: String { "\(dir ?? "")|\(highlight ?? "")" }
    }

    /// 置顶集（§131）：全 App 单例，与打开页切换态
    /// 同一份（FilePinStore 口径）
    private var pinStore: FilePinStore { .shared }

    private var displayMode: LibraryDisplayMode {
        LibraryDisplayMode.resolved(rawValue: displayModeRaw)
    }

    private var sort: LibrarySort {
        LibrarySort.resolved(rawValue: sortRaw)
    }

    @State private var visiblePairs: [Int] = []
    @State private var pendingModes: [String: LibraryDisplayMode] = [:]
    @State private var morphTask: Task<Void, Never>?
    @ScaledMetric(relativeTo: .body) private var fileTypeScale: CGFloat = 1

    private func setDisplayMode(_ mode: LibraryDisplayMode, items: [WorkspaceFileEntry]) {
        guard mode != displayMode else { return }
        morphTask?.cancel()
        guard !reduceMotion else {
            pendingModes.removeAll()
            displayModeRaw = mode.rawValue
            return
        }

        // 只编排视口中的文件，屏外文件进入视口时直接使用当前模式。
        let paths = visiblePairs.sorted().flatMap { pair in
            [2 * pair, 2 * pair + 1].compactMap { items.indices.contains($0) ? items[$0].path : nil }
        }
        let previous = displayMode
        pendingModes = paths.reduce(into: [:]) { modes, path in modes[path] = pendingModes[path] ?? previous }
        withAnimation(GridListMorphMotion.control) { displayModeRaw = mode.rawValue }
        Haptics.selection()
        let order = mode == .list ? paths : Array(paths.reversed())
        morphTask = Task { @MainActor in
            for path in order {
                guard !Task.isCancelled else { return }
                withAnimation(GridListMorphMotion.flight) { _ = pendingModes.removeValue(forKey: path) }
                try? await Task.sleep(nanoseconds: GridListMorphMotion.stagger)
            }
        }
    }

    private func stopMorph() {
        morphTask?.cancel()
        morphTask = nil
        pendingModes.removeAll()
    }

    private func displayModeBinding(_ snapshot: LibraryListSnapshot) -> Binding<LibraryDisplayMode> {
        Binding(get: { displayMode }, set: { setDisplayMode($0, items: snapshot.sortedItems) })
    }

    private var sortBinding: Binding<LibrarySort> {
        Binding(
            get: { sort },
            set: { sortRaw = $0.rawValue }
        )
    }

    /// 查看器集合载荷：同段图片条目＋起始索引
    private struct ImageViewerRoute: Identifiable, Hashable {
        let entries: [WorkspaceFileEntry]
        let initialIndex: Int
        var id: String { entries[initialIndex].path }
    }

    var body: some View {
        // §363（S4）：派生快照一趟只算一次、下传内容面
        // 共用（旧计算属性每访问整表重排，见
        // LibraryListSnapshot 头注）；F1（2026-11-23）：
        // 入口改走指纹缓存——输入未变回存量快照，整
        // 趟重算只在名单／搜索／排序／打开史／置顶／
        // 分段真变时发生
        let snapshot = snapshotCache.snapshot(
            deliverables: deliverables,
            query: query,
            sort: sort,
            openedAt: openHistory.openedAtMap,
            pinned: pinStore.pinnedPaths,
            segment: 0,
            category: category,
            source: sourceFilter
        )
        return NavigationStack {
            VStack(spacing: 0) {
                if searchVisible {
                    searchFieldRow
                }
                filterChipsRow
                if searchVisible && query.isEmpty {
                    searchSuggestions
                } else {
                    libraryContent(snapshot)
                        .onDisappear { stopMorph() }
                        .onChange(of: reduceMotion) { _, reduced in
                            if reduced { stopMorph() }
                        }
                }
            }
            // 与动态／点子／目标同挂顶栏——原先塞进
            // VStack 会矮一截，且不进安全区顶缘
            .safeAreaBar(edge: .top, spacing: 0) {
                identityHeader(snapshot)
            }
            // 0.43.0（A11Y-V7）：「文件」Rotor——条目
            // 与行/卡标记同名对位（见 fileRotorNames-
            // pace 注）
            .accessibilityRotor(
                L10n.string("文件")
            ) {
                ForEach(
                    snapshot.sortedItems.map(\.name),
                    id: \.self
                ) { name in
                    AccessibilityRotorEntry(
                        DeliverableFileType.displayTitle(
                            forFileName: name
                        ),
                        name, in: fileRotorNamespace
                    )
                }
            }
            .background {
                DesignTokens.pageBackground
                    .ignoresSafeArea()
            }
            .toolbar(.hidden, for: .navigationBar)
            // §125：打开分流收口——非图条目一律落文
            // 件打开页（中间页），文本类的阅读在其页
            // 内主钮进阅读页；旧 previewEntry/
            // readerEntry 双目的地分流退役（状态合并
            // 至 previewEntry）
            .navigationDestination(item: $previewEntry) { entry in
                FileOpenContent(
                    target: FileOpenTarget(entry: entry),
                    origin: .serverFile
                )
            }
            .navigationDestination(item: $systemFilesRoute) { route in
                FilesBrowserView(
                    initialPath: route.dir,
                    highlightName: route.highlight
                )
                .navigationTitle("系统文件")
                .navigationBarTitleDisplayMode(.inline)
            }
            .fullScreenCover(item: $viewerRoute) { route in
                ImageViewerView(
                    items: route.entries.map {
                        ChatImageViewerItem(
                            source: .remotePath($0.path),
                            mtime: $0.mtime ?? 0
                        )
                    },
                    initialIndex: route.initialIndex,
                    onDeleteItem: { item in
                        if case .remotePath(let path) = item.source,
                           let entry = route.entries.first(
                               where: { $0.path == path }
                           ) {
                            Task { await deleteFromViewer(entry) }
                        }
                    }
                )
                .imageViewerZoomTransition(sourceID: route.id, in: viewerNamespace)
            }
            // §131：以文件库修订号为键——打开页改名成
            // 功递增修订号，本页重聚合不留旧名残影
            .task(id: appState.fileLibraryRevision) {
                await collectIfNeeded()
            }
            .onChange(of: appState.serverTruthGeneration) { _, _ in
                openHistory.reloadFromDisk()
            }
            .onChange(of: appState.router.fileRevealPath) { _, _ in
                consumeRevealIfReady()
            }
            .modifier(
                FileUploadPickerModifier(
                    appState: appState,
                    isPresented: $uploadPickerPresented,
                    targetDirectory: resolvedUploadsPath,
                    ensureDirectory: true
                ) { message, confirmed in
                    presentToast(message)
                    if confirmed {
                        appState.noteFileLibraryChanged()
                        Task { await collect() }
                    }
                }
            )
            .confirmAlert(
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                title: "删除「\(pendingDelete?.entry.name ?? "")」？",
                message: "删除后无法恢复。",
                actionTitle: "删除"
            ) {
                // 触感矩阵（规格 §2.3）：删除确认
                // 落锤＝impact heavy；删除成功后不
                // 再叠 success（同一因果链只震一次）
                Haptics.impact(.heavy)
                if let item = pendingDelete {
                    Task { await delete(item) }
                }
                pendingDelete = nil
            }
            .sheet(item: $catalogRoute) { route in
                catalogTransfer(route)
            }
            .sheet(item: $shareItem) { item in
                FileShareSheet(url: item.url)
            }
            .appToast($toast)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelecting, !selectedPaths.isEmpty {
                    batchDeleteBar
                }
            }
            .confirmAlert(
                isPresented: $showBatchDeleteConfirm,
                title: "删除所选 \(selectedPaths.count) 个文件？",
                message: "删除后无法恢复。",
                actionTitle: "删除"
            ) {
                Haptics.impact(.heavy)
                Task { await batchDeleteSelected() }
            }
        }
        .fullscreenPopBridge()
    }

    // MARK: - 页大标题（§473 件四②）

    private var selectionButton: some View {
        Button(isSelecting ? "取消" : "选择") {
            withAnimation(
                MotionTokens.resolved(
                    MotionTokens.swap, reduceMotion: reduceMotion
                )
            ) {
                if isSelecting {
                    isSelecting = false
                    selectedPaths.removeAll()
                } else {
                    isSelecting = true
                }
            }
        }
        .font(.body.weight(.medium))
        .foregroundStyle(DesignTokens.accent)
        .buttonStyle(.odPressable)
        .disabled(deliverables?.isEmpty ?? true)
    }

    private var batchDeleteBar: some View {
        HStack(spacing: OneDayMetrics.spacingM) {
            Text("已选 \(selectedPaths.count) 项")
                .font(.subheadline)
                .foregroundStyle(DesignTokens.secondaryText)
            Spacer()
            Button("删除", role: .destructive) {
                showBatchDeleteConfirm = true
            }
            .font(.body.weight(.semibold))
            .buttonStyle(.odPressable)
        }
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .padding(.vertical, OneDayMetrics.spacingSM)
        .background(DesignTokens.pageBackground)
    }

    // MARK: - 顶部身份区（§498 共同簇：左抽屉钮／中央身份区／右放大镜＋菜单）

    /// 页头簇（§498 收编）：ContentPageHeader 共同簇
    /// 本体（与聊天基准/动态/点子/目标同件同数），
    /// 取代自写 identityHeader＋IdentityAnchor 小横
    /// 胶囊＋headerCircleButton 私有副本。右位登记
    /// ＝放大镜（开搜索行）＋菜单钮（下四组功能）
    private func identityHeader(_ snapshot: LibraryListSnapshot) -> some View {
        ContentPageHeader(title: "资源库", showHub: $showHub) {
            HStack(spacing: OneDayMetrics.spacingS) {
                // §452.9：搜索钮——放大镜图标钮与菜单
                // 钮同排同级（点开顶栏下原地展开搜索
                // 行＋取消，见 searchFieldRow）
                PageHeaderCircleButton(
                    symbol: "magnifyingglass",
                    label: "搜索"
                ) {
                    toggleSearch()
                }
                // §4.1/§4.2：右上菜单钮——组1 显示、组2 排序（每组单
                // 选）、组3 系统文件、组4 上传文件
                // （OneDay 扩展，规格标注）。两组单选改
                // 系统 Picker 承载（样式二期 S2-04）：
                // 勾由系统按 selection 绘制、占固定左
                // 槽、文字同 x 对齐；旧手工对勾塞 Label
                // 图标位的形态（选中行文字右移、无勾行
                // 贴边，与模型双勾 P-04 同根）整段退役，
                // 正道据 ChatView 模型菜单注释与苹果反
                // 馈 FB16679936（Toggle/Picker）
                Menu {
                    selectionButton
                    Section("显示") {
                        Picker("显示", selection: displayModeBinding(snapshot)) {
                            ForEach(
                                LibraryDisplayMode.allCases, id: \.self
                            ) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                    }
                    Section("排序") {
                        Picker("排序", selection: sortBinding) {
                            ForEach(
                                LibrarySort.allCases, id: \.self
                            ) { option in
                                Text(option.label).tag(option)
                            }
                        }
                    }
                    Section {
                        Button {
                            systemFilesRoute = SystemFilesRoute(
                                dir: nil, highlight: nil
                            )
                        } label: {
                            Label("系统文件", systemImage: "folder")
                        }
                    }
                    Section {
                        Button {
                            uploadPickerPresented = true
                        } label: {
                            Label(
                                "上传文件",
                                systemImage: "arrow.up.doc"
                            )
                        }
                        Button {
                            Task { await collect() }
                        } label: {
                            Label(
                                "刷新列表",
                                systemImage: "arrow.clockwise"
                            )
                        }
                    }
                } label: {
                    PageHeaderCircleGlyph(symbol: "ellipsis")
                }
                .accessibilityLabel("资源库菜单")
            }
        }
    }

    /// 顶栏搜索按钮展开本地文件名过滤。
    private var searchFieldRow: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            FileSearchField(query: $query, autoFocus: true)
                .onSubmit { recordRecentSearch() }
            Button("取消") { cancelSearch() }
                .font(.body)
                .foregroundStyle(DesignTokens.accent)
                .buttonStyle(.odPressable)
        }
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .padding(.bottom, OneDayMetrics.spacingSM)
    }

    /// §452.9②：顶栏放大镜钮开关搜索行（原地展开、
    /// 键盘随字段聚焦升起，见 FileSearchField 的
    /// autoFocus）；收起即清查询回全集
    private func toggleSearch() {
        withAnimation(
            MotionTokens.resolved(
                MotionTokens.swap, reduceMotion: reduceMotion
            )
        ) { searchVisible.toggle() }
        if !searchVisible { query = "" }
    }

    /// §452.9⑤：取消——字段撤除键盘自落、查询清空、
    /// 列表回搜索前全集（滚动位置以列表身份稳定近
    /// 似保持）
    private func cancelSearch() {
        withAnimation(
            MotionTokens.resolved(
                MotionTokens.swap, reduceMotion: reduceMotion
            )
        ) { searchVisible = false }
        query = ""
    }

    private var recentSearches: [String] {
        recentSearchesRaw.isEmpty
            ? []
            : recentSearchesRaw.components(separatedBy: "\n")
    }

    private func recordRecentSearch() {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        var list = recentSearches.filter { $0 != term }
        list.insert(term, at: 0)
        recentSearchesRaw = list.prefix(8)
            .joined(separator: "\n")
    }

    /// 筛选片行（§452 定版③＋452.9③）：类别片与
    /// 搜索范围片同一套——搜索内外同源、不许两套
    /// 并存；行尾来源菜单片（定版①：每项标来源、
    /// 可按来源筛）
    private var filterChipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: OneDayMetrics.spacingS) {
                ForEach(LibraryCategory.allCases, id: \.self) { item in
                    Button {
                        category = item
                    } label: {
                        chipLabel(
                            title: item.label,
                            selected: category == item
                        )
                    }
                    .buttonStyle(.odPressable)
                }
                Menu {
                    Button(LibrarySourceFilter.all.label) {
                        sourceFilter = LibrarySourceFilter.all.rawValue
                    }
                    Button(LibrarySourceFilter.agent.label) {
                        sourceFilter = LibrarySourceFilter.agent.rawValue
                    }
                    Button(LibrarySourceFilter.user.label) {
                        sourceFilter = LibrarySourceFilter.user.rawValue
                    }
                } label: {
                    chipLabel(
                        title: sourceFilter.isEmpty
                            ? "全部来源" : sourceFilter,
                        selected: !sourceFilter.isEmpty
                    )
                }
            }
            .padding(.horizontal, OneDayMetrics.pageGutter)
        }
        .padding(.vertical, OneDayMetrics.spacingS)
        .odSensoryFeedback(.selection, trigger: category)
    }

    private func chipLabel(
        title: String, selected: Bool
    ) -> some View {
        Text(title)
            .font(.subheadline.weight(
                selected ? .semibold : .regular
            ))
            .foregroundStyle(DesignTokens.primaryText)
            .padding(.horizontal, OneDayMetrics.spacingSM)
            .padding(.vertical, 6)
            .background(
                selected ? DesignTokens.cardSurface : DesignTokens.pageBackground,
                in: Capsule()
            )
            .overlay {
                if !selected {
                    Capsule().strokeBorder(
                        DesignTokens.separator, lineWidth: 1
                    )
                }
            }
    }

    /// 搜索空输入态（§452.9④）：最近搜索（无历史
    /// 不显此区）＋热门类型入口（点即切类别片），
    /// 不放装饰内容
    private var searchSuggestions: some View {
        ScrollView {
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingL
            ) {
                if !recentSearches.isEmpty {
                    VStack(
                        alignment: .leading,
                        spacing: OneDayMetrics.spacingS
                    ) {
                        HStack {
                            Text("最近搜索")
                                .font(.sectionLabel)
                                .foregroundStyle(DesignTokens.secondaryText)
                            Spacer()
                            Button("清除") {
                                recentSearchesRaw = ""
                            }
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .buttonStyle(.odPressable)
                        }
                        ForEach(recentSearches, id: \.self) { term in
                            Button {
                                query = term
                            } label: {
                                HStack(
                                    spacing: OneDayMetrics.spacingS
                                ) {
                                    Image(
                                        systemName: "clock.arrow.circlepath"
                                    )
                                    .foregroundStyle(DesignTokens.tertiaryText)
                                    Text(term)
                                        .foregroundStyle(DesignTokens.primaryText)
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.odPressable)
                        }
                    }
                }
                VStack(
                    alignment: .leading,
                    spacing: OneDayMetrics.spacingS
                ) {
                    Text("热门类型")
                        .font(.sectionLabel)
                        .foregroundStyle(DesignTokens.secondaryText)
                    HStack(spacing: OneDayMetrics.spacingS) {
                        suggestionType(
                            "文档", symbol: "doc.text",
                            target: .documents
                        )
                        suggestionType(
                            "图片", symbol: "photo",
                            target: .images
                        )
                        suggestionType(
                            "影音", symbol: "play.rectangle",
                            target: .media
                        )
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.top, OneDayMetrics.spacingS)
        }
    }

    private func suggestionType(
        _ title: String, symbol: String,
        target: LibraryCategory
    ) -> some View {
        Button {
            category = target
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(.subheadline)
            .foregroundStyle(DesignTokens.primaryText)
            .padding(.horizontal, OneDayMetrics.spacingSM)
            .padding(.vertical, OneDayMetrics.spacingS)
            .background(DesignTokens.pageBackground, in: Capsule())
            .overlay {
                Capsule().strokeBorder(
                    DesignTokens.separator, lineWidth: 1
                )
            }
        }
        .buttonStyle(.odPressable)
    }

    // MARK: - 筛选片与搜索建议（§452 定版③/452.9）

    /// 分段控件沿革：0.36.2 照 Muse 资源库图自制
    /// （SegmentedControlSpec 落值：总高 48／药丸 36
    /// ／内缩 6）；2026-11-15 主线裁决「系统件优先
    /// 为默认、自制为例外」，本面纯文字两段无例外
    /// 理由、自制件退役——现行形态与形态差见
    /// segmentControl 注

    /// 「文件」Rotor 命名空间（0.43.0，A11Y-V7）：
    /// 长列表/网格里按文件名直达——条目随当前段
    /// 取自 body 快照（§363），行/卡标记挂在各行
    /// 构建处（deliverableRow/mediaRow/fileCard/
    /// 影音网格钮），id＝文件名与条目一一对位
    @Namespace private var fileRotorNamespace

    // MARK: - 派生集（过滤→页级排序→分组）

    /// App 上传落点（与 P8 同址：managed 根下专属目录）
    static var uploadsPath: String {
        FileBrowserLogic.joinPath(
            directory: "/opt/data",
            name: FileBrowserLogic.uploadsDirectoryName
        )
    }

    // §363（S4）：过滤/排序/按路径查一并收进
    // LibraryListSnapshot（body 一趟算一次下传）——
    // 旧 matchesQuery/documents/mediaItems/ordered/
    // sortedDocuments/sortedMedia/deliverable(for:)
    // 计算属性组就此退役（每访问整表重排＋每查线性
    // 扫描的病根，见快照头注与 DESIGN §363）

    // MARK: - 文件段

    @ViewBuilder
    /// 统一内容面（§452 定版③：单列表单数据源，
    /// 文件/影音同面——列表/网格两显示模式共用同
    /// 一已排序集）
    private func libraryContent(
        _ snapshot: LibraryListSnapshot
    ) -> some View {
        if deliverables == nil && loadError == nil {
            loadingState
        } else if let loadError, deliverables == nil {
            failureState(message: loadError)
        } else if snapshot.items.isEmpty {
            // §473 件四：空态分支必须占满内容区——
            // ODEmptyState 是刚性高度，若直接放进根
            // VStack，整栈会收缩为内容高被宿主垂直居
            // 中（页头被推离顶部，真机截图实证：页头
            // 落到屏高约 39%）；占满后根栈恒全高、页
            // 头钉顶，空态本体在内容区内居中（与
            // ContentUnavailableView 同形态）
            emptyState(
                title: query.isEmpty ? "暂无交付物" : "没有匹配的文件",
                symbol: query.isEmpty
                    ? "doc.text.magnifyingglass" : "magnifyingglass",
                message: query.isEmpty
                    ? (category == .all && sourceFilter.isEmpty
                        ? "聊天收发或上传的文件会出现在这里。"
                        : "换个筛选试试。")
                    : "换个关键词试试。"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            fileShelf(snapshot)
        }
    }

    private var loadingState: some View {
        ListSkeletonPlaceholder(rows: 5, showsAvatar: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, OneDayMetrics.pageGutter)
    }

    /// 失败态带显式重试（下拉刷新退役后的补位，见页头注）
    private func failureState(message: String) -> some View {
        ContentUnavailableView {
            Label("没读出来", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("重试") {
                Task { await collect() }
            }
        }
    }

    private func emptyState(
        title: String, symbol: String, message: String
    ) -> some View {
        // 空态编排（台账 177，§391）：走共用编排件
        // （分阶段入场＋减动效降级），两调用点同受益
        ODEmptyState(
            title, systemImage: symbol, description: message
        )
    }

    private func presentToast(_ text: String, isError: Bool = false) {
        toast = isError ? .error(text) : .info(text)
    }

    // 每个懒加载行承载两个固定身份的文件，两列与单列共用滚动容器。
    private func fileShelf(_ snapshot: LibraryListSnapshot) -> some View {
        let items = snapshot.sortedItems
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(0..<((items.count + 1) / 2), id: \.self) { pair in
                        filePair(pair * 2, snapshot: snapshot)
                            .id(pair)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.top, OneDayMetrics.spacingS)
                .padding(.bottom, OneDayMetrics.spacingXL)
            }
            .onChange(of: appState.tabRetapTick) { _, _ in
                guard appState.tabRetapTarget == .files else { return }
                Haptics.selection()
                if previewEntry != nil || systemFilesRoute != nil || viewerRoute != nil {
                    previewEntry = nil
                    systemFilesRoute = nil
                    viewerRoute = nil
                } else {
                    withAnimation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion)) {
                        proxy.scrollTo(0, anchor: .top)
                    }
                }
            }
            .refreshable {
                await collect()
            }
            .background(DesignTokens.pageBackground)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .simultaneousGesture(
                DragGesture(minimumDistance: GridListMorphMotion.swipeThreshold)
                    .onEnded { value in
                        let dx = abs(value.translation.width)
                        guard dx > GridListMorphMotion.swipeThreshold, dx > abs(value.translation.height) else { return }
                        setDisplayMode(displayMode == .list ? .grid : .list, items: items)
                    }
            )
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.01) { pairs in
                visiblePairs = pairs
            }
            .onChange(of: revealedPath) { _, path in
                guard let path, let index = items.firstIndex(where: { $0.path == path }) else { return }
                withAnimation(MotionTokens.resolved(MotionTokens.swap, reduceMotion: reduceMotion)) {
                    proxy.scrollTo(index / 2, anchor: .center)
                }
            }
        }
    }

    private func toggleSelection(for path: String) {
        withAnimation(reduceMotion ? nil : GridListMorphMotion.control) {
            if selectedPaths.contains(path) {
                selectedPaths.remove(path)
            } else {
                selectedPaths.insert(path)
            }
        }
    }

    private func filePair(_ start: Int, snapshot: LibraryListSnapshot) -> some View {
        let entries = snapshot.sortedItems[start..<min(start + 2, snapshot.sortedItems.count)]
        let rowHeight = max(64, (fileTypeScale < 1.4 ? 38 : 56) * fileTypeScale + 16)
        let gridHeight = 120 + max(76, 58 * fileTypeScale + 18)
        let firstIsList = (pendingModes[entries[start].path] ?? displayMode) == .list
        let pairHeight = firstIsList ? CGFloat(entries.count) * rowHeight : gridHeight + 16
        return GeometryReader { geometry in
            let width = geometry.size.width
            let columnWidth = max(0, (width - 14) / 2)
            ZStack(alignment: .topLeading) {
                ForEach(entries) { entry in
                    let index = start + (entry.id == entries[start].id ? 0 : 1)
                    let list = (pendingModes[entry.path] ?? displayMode) == .list
                    fileTile(entry, index: index, isList: list, snapshot: snapshot)
                        .frame(width: list ? width : columnWidth, height: list ? rowHeight : gridHeight)
                        .offset(x: index == start || list ? 0 : columnWidth + 14,
                                y: index != start && list ? rowHeight : 0)
                }
            }
        }
        .frame(height: pairHeight)
    }

    private func fileTile(
        _ entry: WorkspaceFileEntry, index: Int, isList: Bool, snapshot: LibraryListSnapshot
    ) -> some View {
        let selected = isSelecting && selectedPaths.contains(entry.path)
        let title = DeliverableFileType.displayTitle(forFileName: entry.name)
        let source = LibrarySourceFilter.displayLabel(for: snapshot.deliverable(for: entry))
        let tag = typeTag(for: entry)
        return ZStack(alignment: isList ? .trailing : .bottomTrailing) {
            Button {
                if isSelecting { toggleSelection(for: entry.path) }
                else { openEntry(entry, among: snapshot.sortedItems) }
            } label: {
                Text(title)
            }
            .buttonStyle(LibraryFileMorphStyle(
                entry: entry, index: index, isList: isList, selected: selected,
                highlighted: revealedPath == entry.path, typeScale: fileTypeScale,
                title: title, source: source, tag: tag, viewerNamespace: viewerNamespace
            ))
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(verbatim: "\(tag) · \(source)"))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("library.\(isList ? "list" : "grid").file.\(entry.path)")
            .accessibilityRotorEntry(id: entry.name, in: fileRotorNamespace)

            if isSelecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? DesignTokens.accent : DesignTokens.tertiaryText)
                    .frame(width: 44, height: 44)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                Menu {
                    actionItems(for: entry, among: snapshot.sortedItems, deliverable: snapshot.deliverable(for: entry))
                } label: {
                    Image(systemName: "ellipsis")
                        .rotationEffect(.degrees(isList ? 90 : 0))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("更多操作")
            }
        }
        .contextMenu {
            if !isSelecting {
                actionItems(for: entry, among: snapshot.sortedItems, deliverable: snapshot.deliverable(for: entry))
            }
        }
    }

    /// 类型签（§4.3）：媒体给人话词（图片/视频/音
    /// 频）、文本类给「文本」，其余沿 Deliverable-
    /// FileType 大写扩展名表（PDF/DOCX/PPTX/HTML…）
    private func typeTag(
        for entry: WorkspaceFileEntry
    ) -> String {
        switch entry.mediaKind {
        case .image: return "图片"
        case .video: return "视频"
        case .audio: return "音频"
        case nil: break
        }
        if DocumentTextKind.kind(forFileName: entry.name) != nil {
            return "文本"
        }
        return DeliverableFileType.label(forFileName: entry.name)
    }

    // MARK: - 条目动作（按类型适配，附记硬规矩）

    /// ⋮ 与长按共用同一动作集：FileActionPolicy.menu-
    /// Actions 按类型出项（文本类多复制文字/导出
    /// PDF、二进制只给分享/下载/删除），删除项红色
    @ViewBuilder
    private func actionItems(
        for entry: WorkspaceFileEntry,
        among siblings: [WorkspaceFileEntry],
        deliverable: Deliverable
    ) -> some View {
        ForEach(
            FileActionPolicy.menuActions(for: entry), id: \.self
        ) { action in
            if action == .delete {
                Button(role: .destructive) {
                    pendingDelete = deliverable
                } label: {
                    Label(
                        action.label,
                        systemImage: action.systemImage
                    )
                }
            } else {
                Button {
                    perform(action, on: entry, among: siblings)
                } label: {
                    Label(
                        action.label,
                        systemImage: action.systemImage
                    )
                }
            }
        }
    }

    private func perform(
        _ action: FileItemAction,
        on entry: WorkspaceFileEntry,
        among siblings: [WorkspaceFileEntry]
    ) {
        if let part = entry.filePart, action != .delete {
            openHistory.record(path: entry.path)
            catalogRoute = CatalogRoute(entry: entry, part: part, action: action)
            return
        }
        switch action {
        case .preview:
            openEntry(entry, among: siblings)
        case .copyText:
            Task { await copyText(entry) }
        case .exportPDF:
            Task { await exportPDF(entry) }
        case .share, .download:
            // 分享与下载到本地同走系统分享单（全 App
            // 既有口径：取回临时文件→分享单，含「存
            // 储到文件」出口）
            Task { await download(entry) }
        case .delete:
            // 删除在菜单构造处直接挂确认（actionItems），
            // 不经本分发
            break
        case .pin, .unpin, .rename, .openInFiles:
            // 条目菜单（menuActions）不出这四项（打开页
            // 专属，见 openPageActions），落到即策略表
            // 漂移——静默不执行
            break
        }
    }

    private func catalogTransfer(_ route: CatalogRoute) -> some View {
        let store = FileDownloadStore.shared
        return NavigationStack {
            FilePartCardView(part: route.part) { url in
                finishCatalogTransfer(route, url: url)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(route.entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { catalogRoute = nil }
                }
            }
        }
        .sheet(item: $catalogPreview) { item in
            NavigationStack {
                QuickLookPreview(url: item.url)
                    .navigationTitle(route.entry.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { catalogPreview = nil }
                        }
                    }
            }
        }
        .sheet(item: $catalogShare) { item in
            FileShareSheet(url: item.url)
        }
        .task {
            if let url = store.localURL(for: route.part) {
                finishCatalogTransfer(route, url: url)
            } else if case .idle = store.state(for: route.part.fileID) {
                store.start(route.part, appState: appState)
            }
        }
        .onChange(of: store.state(for: route.part.fileID)) { _, phase in
            if case .downloaded(let url) = phase {
                finishCatalogTransfer(route, url: url)
            }
        }
    }

    private func finishCatalogTransfer(_ route: CatalogRoute, url: URL) {
        guard catalogRoute?.id == route.id else { return }
        if route.action == .preview && QLPreviewController.canPreview(url as NSURL) {
            catalogPreview = FileShareItem(url: url)
        } else {
            switch route.action {
            case .copyText:
                catalogRoute = nil
                Task { await copyText(route.entry) }
            case .exportPDF:
                catalogRoute = nil
                Task { await exportPDF(route.entry) }
            default:
                catalogShare = FileShareItem(url: url)
            }
        }
    }

    /// 条目打开分流：先写上次打开记录；图片直达查
    /// 看器（集合＝同段全部图片、可翻页）；其余一律
    /// 落文件打开页（§125 中间页，类型内分流归它）
    private func openEntry(
        _ entry: WorkspaceFileEntry,
        among siblings: [WorkspaceFileEntry]
    ) {
        openHistory.record(path: entry.path)
        if let part = entry.filePart {
            catalogRoute = CatalogRoute(entry: entry, part: part, action: .preview)
            return
        }
        let isSVG = (entry.name as NSString).pathExtension.lowercased() == "svg"
        if entry.mediaKind == .image && !isSVG {
            let images = siblings.filter {
                $0.mediaKind == .image
                    && ($0.name as NSString).pathExtension.lowercased() != "svg"
            }
            viewerRoute = ImageViewerRoute(
                entries: images,
                initialIndex: images.firstIndex(of: entry) ?? 0
            )
        } else {
            // §125：非光栅图片（含 SVG / HTML / 文本 / Office）一律进统一打开页渲染
            previewEntry = entry
        }
    }

    /// 影音网格预取（§144）：以刚露面的格为锚，向后
    /// 6 格（2 行）的图片/视频先把 360 档/海报暖进缩
    /// 略缓存（FileThumbnailStore 自带去重与并发闸，
    /// 已缓存的格零成本跳过）；滚动中只做占位→360
    /// 的单向填充，不阻塞布局
    private func prefetchMedia(
        after entry: WorkspaceFileEntry,
        among sorted: [WorkspaceFileEntry]
    ) {
        guard let index = sorted.firstIndex(
            where: { $0.path == entry.path }) else { return }
        let upcoming = sorted
            .dropFirst(index + 1).prefix(6)
            .filter {
                $0.filePart == nil && ($0.mediaKind == .image || $0.mediaKind == .video)
            }
        guard !upcoming.isEmpty else { return }
        Task {
            for next in upcoming {
                _ = await FileThumbnailStore.shared.thumbnail(
                    for: next, targetPixelSize: 360,
                    loader: FileThumbnailStore.originalLoader(
                        appState: appState, path: next.path),
                    renditionLoader: FileThumbnailStore
                        .renditionLoader(
                            appState: appState, path: next.path)
                )
            }
        }
    }

    private func fetchData(
        _ entry: WorkspaceFileEntry
    ) async throws -> Data {
        if let part = entry.filePart, let local = FileDownloadStore.shared.localURL(for: part) {
            return try await Task.detached(priority: .utility) {
                try Data(contentsOf: local, options: .mappedIfSafe)
            }.value
        }
        return try await appState.performAdmin { client, config in
            try await client.fileData(config: config, path: entry.path)
        }
    }

    private func copyText(_ entry: WorkspaceFileEntry) async {
        do {
            let data = try await fetchData(entry)
            guard let text = FileTextExtractor.plainText(
                from: data, entry: entry
            ) else {
                presentToast("「\(entry.name)」没能读出文字。", isError: true)
                Haptics.error()
                return
            }
            UIPasteboard.general.string = text
            presentToast("已复制「\(entry.name)」的文字。")
            Haptics.success()
        } catch {
            presentToast(
                (error as? HermesError)?.userMessage
                    ?? "文件没读出来，可能是网络或服务暂时没响应",
                isError: true
            )
            Haptics.error()
        }
    }

    private func exportPDF(_ entry: WorkspaceFileEntry) async {
        do {
            let data = try await fetchData(entry)
            guard let text = FileTextExtractor.plainText(
                from: data, entry: entry
            ) else {
                presentToast(
                    "「\(entry.name)」没能读出文字，无法导出 PDF。",
                    isError: true
                )
                Haptics.error()
                return
            }
            let kind = DocumentTextKind.kind(
                forFileName: entry.name
            ) ?? .plain
            let title = DeliverableFileType.displayTitle(
                forFileName: entry.name
            )
            guard let pdf = DocumentPDFExporter.pdfData(
                title: title,
                blocks: DocumentReading.blocks(
                    for: text, kind: kind
                )
            ) else {
                presentToast("导出 PDF 失败，请稍后再试。", isError: true)
                Haptics.error()
                return
            }
            shareItem = try FileShareItem.write(
                data: pdf, name: "\(title).pdf"
            )
        } catch {
            presentToast(
                (error as? HermesError)?.userMessage
                    ?? "导出 PDF 失败，请稍后再试。",
                isError: true
            )
            Haptics.error()
        }
    }

    /// 查看器内删除（0.36.4）：与行删除同通道（§369
    /// 起同走名单店本地摘行＋真接口删、不重聚合）；
    /// 落锤触感已由查看器在点删时发过、本处成功不
    /// 叠、失败 error
    private func deleteFromViewer(_ entry: WorkspaceFileEntry) async {
        let outcome = await listStore.delete(
            paths: [entry.path]
        ) { path in
            try await deleteLibraryPath(path)
        }
        switch outcome {
        case .success:
            // §140：删除成功静默——条目已从列表消失
            break
        case .failed(let message):
            presentToast(message, isError: true)
            Haptics.error()
        }
    }

    // MARK: - 定位消费（§131「在文件页中打开」）

    /// 定位请求消费：聚合未完成先不消费（collect 末
    /// 尾再试）；消费即清零请求、收栈回根、清搜索
    /// ——命中聚合集切到对应段滚动高亮；不在聚合集
    /// 的文件（任意服务器路径）落系统文件浏览器父
    /// 目录＋文件名高亮，不假装它在文件页收录里
    private func consumeRevealIfReady() {
        guard let path = appState.router.fileRevealPath else { return }
        guard deliverables != nil else { return }
        appState.router.fileRevealPath = nil
        systemFilesRoute = nil
        previewEntry = nil
        viewerRoute = nil
        query = ""
        // §363：成员判定走快照过滤（不付排序账）
        let base = LibraryListSnapshot.filtered(
            deliverables: deliverables, query: query
        )
        if let hit = (deliverables ?? []).first(
            where: { $0.entry.path == path }
        ) {
            // §452 定版③：定位改切类别片＋清来源筛
            // 选（分段退役），命中集内滚动高亮不变
            category = LibraryCategory.bucket(for: hit.entry)
            sourceFilter = ""
            flashReveal(path: path)
        } else {
            systemFilesRoute = SystemFilesRoute(
                dir: (path as NSString).deletingLastPathComponent,
                highlight: (path as NSString).lastPathComponent
            )
        }
    }

    private func flashReveal(path: String) {
        revealedPath = path
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if revealedPath == path { revealedPath = nil }
        }
    }

    // MARK: - 聚合与动作（A-06 服务端读面）

    /// 聚合集只从伴生文件库读面单流消费（GET /file-
    /// library，伴生 1.0.66）：产出根走查、准入、去重、
    /// mtime 倒序全在服务端（oneday_seg_filelibrary
    /// 为单一事实源），本函数只做条目映射。0.50.60 前
    /// 的客户端 BFS 爬 /api/files（8 根硬编码、深度 3、
    /// 600 静默截断、客户端准入）已整套退役。
    /// 排序不在此处定案——视图层按页级排序状态走
    /// LibraryOrdering（本函数只负责聚合集本身）。
    /// 失败口径：首拉失败给错误态；已有数据时刷新失败
    /// 保留旧集不清屏（回响链同口径）
    /// §369（缓存 C4）：聚合走名单店对账——店内先以
    /// 落盘快照播种（冷启不等网络先上屏）、再恰一次
    /// 全量拉取差异合并换新；本函数只做接线（桥读面
    /// 聊天交付真源取数（collect 两口共用）：扫
    /// SwiftData 会话条目抽用户附件与助手交付，再
    /// 经 DeliveryStore／桥解析登记号；纯路径条目
    /// 对 /api/files 做父目录轻量确认，404 不收录。
    /// 纯客户端聊天交付真源聚合（对齐 ChatGPT / Claude Files 口径）：
    /// **只收录真正交互过的文件，绝不扫 Hermes 根目录或后台未发出的磁盘文件：**
    /// 1. 本地 SwiftData 聊天记录里：用户发出的附件/图片 + AI 主动在聊天框发出的 `[[deliver:...]]` / `MEDIA:` / 独立成行文件路径；
    /// 2. 服务端近期会话消息（`/api/sessions` + `/api/sessions/{id}/messages`）：补齐跨设备/重装后的聊天收发记录（若无聊天则为空）；
    /// 3. 用户在资源库手动点击「上传文件」传入 `<dataRoot>/uploads` 的文件；
    /// 4. 父目录容错核验：仅服务端明确 404/缺席才剔除，网络抖动保留不误删。完整服务器目录请走 `••• → 系统文件`。
    private func fetchLibraryPage() async throws -> [Deliverable] {
        try await Self.fetchLibraryPage(appState: appState, container: modelContext.container) { resolvedUploadsPath = $0 }
    }

    static func fetchLibraryPage(appState: AppState, container: ModelContainer,
                                 onUploadsPath: @escaping @MainActor @Sendable (String) -> Void = { _ in }) async throws -> [Deliverable] {
        guard !appState.isDemo else { return try await fetchLegacyLibraryPage(appState: appState, container: container, onUploadsPath: onUploadsPath) }
        async let legacy = fetchLegacyLibraryPage(appState: appState, container: container, onUploadsPath: onUploadsPath)
        let catalog: [Deliverable]
        do {
            catalog = try await appState.performGateway { client, config, key in
                var cursor: Int64? = nil
                var entries: [Deliverable] = []
                repeat {
                    let page = try await client.fileCatalog(config: config, apiKey: key, before: cursor)
                    entries += page.data.compactMap { item in
                        let part = item.part
                        guard part.isValid, part.isCatalogFile else { return nil }
                        return Deliverable(
                            entry: WorkspaceFileEntry(
                                name: part.fileName, path: "file:" + part.fileID, isDirectory: false,
                                size: part.fileSize, mtime: item.createdAt, mimeType: part.mimeType, filePart: part
                            ),
                            source: item.source == "user" ? "user" : "agent"
                        )
                    }
                    guard page.nextCursor != cursor else { break }
                    cursor = page.nextCursor
                } while cursor != nil
                return entries
            }
        } catch {
            if Self.isHTTPNotFound(error) { return try await legacy }
            if case HermesError.apiKeyRejected = error,
               await appState.refreshCapabilitiesRegistryIfNeeded()?.featureFlag("file_catalog") != true {
                return try await legacy
            }
            throw error
        }
        do {
            let olderItems = try await legacy
            return catalog + olderItems.filter { FileSendAssembly.catalogPart(for: $0.entry.path) == nil }
        } catch {
            guard !catalog.isEmpty else { throw error }
            return catalog
        }
    }

    private static func fetchLegacyLibraryPage(appState: AppState, container: ModelContainer,
                                               onUploadsPath: @MainActor @Sendable (String) -> Void) async throws -> [Deliverable] {
        guard let config = appState.config else {
            throw HermesError.sessionExpired
        }
        if appState.isDemo {
            return try await Self.demoDeliverables(
                client: appState.client, config: config
            )
        }

        // 1. 解析数据根（仅用于定位 uploads 目录与合法路径前缀，绝不收录根目录系统文件）
        let serverScope: ServerUploadsAndRoot?
        var rootError: Error?
        do {
            let result = try await appState.performAdmin { client, cfg in
                try await Self.resolveRootAndManualUploads(
                    client: client, config: cfg
                )
            }
            serverScope = result
            if !result.dataRoot.isEmpty {
                onUploadsPath(FileBrowserLogic.joinPath(
                    directory: result.dataRoot,
                    name: FileBrowserLogic.uploadsDirectoryName
                ))
            }
        } catch {
            serverScope = nil
            rootError = error
        }

        var allowedRoots = [FileRefDetector.downloadRoot]
        if let dataRoot = serverScope?.dataRoot, !dataRoot.isEmpty {
            allowedRoots.append(dataRoot)
        }
        if let workspaceRoot = serverScope?.workspaceRoot,
           !workspaceRoot.isEmpty {
            allowedRoots.append(workspaceRoot)
        }

        // 2. 本地 SwiftData 聊天记录抽样（卸载到后台 ModelContext 避免主线程全表卡顿）
        let localRefs = await Self.collectChatLibraryRefsOffMain(
            container: container,
            allowedRoots: allowedRoots
        )

        // 3. 服务端聊天历史抽样（仅抽聊天框里用户与 AI 真正发过的文件，补齐跨设备/重装场景）
        let serverChatRefs: ChatLibraryRefs
        if serverScope != nil {
            serverChatRefs = (try? await appState.performAdmin { client, cfg in
                await Self.collectServerChatLibraryRefs(
                    client: client,
                    config: cfg,
                    allowedRoots: allowedRoots
                )
            }) ?? ChatLibraryRefs(pathRefs: [], deliveryIDs: [])
        } else {
            serverChatRefs = ChatLibraryRefs(pathRefs: [], deliveryIDs: [])
        }

        // 若服务端彻底不可达且本地无任何聊天引用，抛错保留旧快照
        if serverScope == nil,
           localRefs.pathRefs.isEmpty,
           localRefs.deliveryIDs.isEmpty,
           let rootError {
            throw rootError
        }

        var combinedPathRefs = localRefs.pathRefs
        var seenPaths = Set(combinedPathRefs.map(\.path))
        for ref in serverChatRefs.pathRefs where seenPaths.insert(ref.path).inserted {
            combinedPathRefs.append(ref)
        }
        var combinedDeliveryIDs = localRefs.deliveryIDs
        var seenDeliveryIDs = Set(combinedDeliveryIDs)
        for id in serverChatRefs.deliveryIDs where seenDeliveryIDs.insert(id).inserted {
            combinedDeliveryIDs.append(id)
        }

        let bridge = DeliveryResourceClient(appState: appState)
        let store = DeliveryStore.shared
        store.ingest(serverChatRefs.deliveries)

        // 登记号 → 元数据（缓存命中直用；否则桥拉）
        var deliveryMeta: [String: BridgeDelivery] = [:]
        for id in combinedDeliveryIDs {
            if case .loaded(let meta) = store.metaResult(for: id) {
                deliveryMeta[id] = meta
                continue
            }
            await store.loadMeta(
                id: id, client: bridge, appState: appState
            )
            if case .loaded(let meta) = store.metaResult(for: id) {
                deliveryMeta[id] = meta
            }
        }

        struct Builder {
            var path: String
            var source: String
            var name: String?
            var size: Int64?
            var mtime: Double?
            var mimeType: String?
            var deliveryID: String?
            var confirmedOnServer: Bool = false
        }
        var byPath: [String: Builder] = [:]

        func upsert(_ next: Builder) {
            guard !next.path.isEmpty else { return }
            if var existing = byPath[next.path] {
                if existing.deliveryID == nil {
                    existing.deliveryID = next.deliveryID
                }
                if existing.name == nil { existing.name = next.name }
                if existing.size == nil { existing.size = next.size }
                if existing.mtime == nil { existing.mtime = next.mtime }
                if existing.mimeType == nil {
                    existing.mimeType = next.mimeType
                }
                if next.confirmedOnServer {
                    existing.confirmedOnServer = true
                }
                if existing.source != "user", next.source == "user" {
                    existing.source = "user"
                }
                byPath[next.path] = existing
            } else {
                byPath[next.path] = next
            }
        }

        // 3a. 并入用户在资源库主动上传的文件（仅限 <dataRoot>/uploads）
        if let manualUploads = serverScope?.manualUploads {
            for entry in manualUploads {
                upsert(Builder(
                    path: entry.path,
                    source: "user",
                    name: entry.name,
                    size: entry.size,
                    mtime: entry.mtime,
                    mimeType: entry.mimeType,
                    deliveryID: entry.deliveryID,
                    confirmedOnServer: true
                ))
            }
        }

        // 3b. 并入本地＋服务端聊天路径引用（用户发的附件 / AI 在聊天框发出的文件）
        for ref in combinedPathRefs {
            upsert(Builder(
                path: ref.path, source: ref.source
            ))
        }

        // 3c. 并入 DeliveryStore 登记文件
        for id in combinedDeliveryIDs {
            guard let meta = deliveryMeta[id],
                  meta.status != .gone,
                  !meta.path.isEmpty else { continue }
            let mtime = Self.mtime(fromRegisteredAt: meta.registeredAt)
            upsert(Builder(
                path: meta.path,
                source: "agent",
                name: meta.name.isEmpty ? nil : meta.name,
                size: meta.size,
                mtime: mtime,
                mimeType: meta.mime,
                deliveryID: meta.id,
                confirmedOnServer: true
            ))
        }

        // 4. 对聊天纯路径做父目录存在性核验并补齐 size / mtime / mimeType
        let unresolvedPaths = byPath.values
            .filter { !$0.confirmedOnServer && $0.deliveryID == nil }
            .map(\.path)
        let verification = await Self.confirmExistingPaths(
            unresolvedPaths, appState: appState
        )
        for path in verification.definitelyMissing {
            byPath.removeValue(forKey: path)
        }
        for (path, entry) in verification.confirmed {
            guard var builder = byPath[path] else { continue }
            builder.name = entry.name
            builder.size = entry.size
            builder.mtime = entry.mtime
            builder.mimeType = entry.mimeType
            builder.deliveryID = entry.deliveryID ?? builder.deliveryID
            builder.confirmedOnServer = true
            byPath[path] = builder
        }

        var items: [Deliverable] = byPath.values.compactMap { b in
            let name = b.name
                ?? (b.path as NSString).lastPathComponent
            guard !name.isEmpty, !name.hasPrefix(".") else {
                return nil
            }
            let deliverable = Deliverable(
                entry: WorkspaceFileEntry(
                    name: name,
                    path: b.path,
                    isDirectory: false,
                    size: b.size,
                    mtime: b.mtime,
                    mimeType: b.mimeType,
                    deliveryID: b.deliveryID
                ),
                source: b.source
            )
            guard !LibrarySourceFilter
                .isExcludedBackgroundOutput(deliverable)
            else { return nil }
            return deliverable
        }
        items.sort { ($0.entry.mtime ?? 0) > ($1.entry.mtime ?? 0) }
        return items
    }

    /// 从全部本地会话条目抽出聊天交付引用（用户附件
    /// 路径 + 助手 deliver / MEDIA / 成行路径）
    static func collectChatLibraryRefs(
        from context: ModelContext
    ) -> ChatLibraryRefs {
        collectChatLibraryRefs(
            from: context,
            allowedRoots: [FileRefDetector.downloadRoot]
        )
    }

    static func collectChatLibraryRefsOffMain(
        container: ModelContainer,
        allowedRoots: [String]
    ) async -> ChatLibraryRefs {
        await Task.detached(priority: .userInitiated) {
            let backgroundContext = ModelContext(container)
            return collectChatLibraryRefs(
                from: backgroundContext,
                allowedRoots: allowedRoots
            )
        }.value
    }

    nonisolated static func collectChatLibraryRefs(
        from context: ModelContext,
        allowedRoots: [String]
    ) -> ChatLibraryRefs {
        let threads = (try? context.fetch(FetchDescriptor<ChatThread>()))
            ?? []
        var pathRefs: [ChatLibraryPathRef] = []
        var deliveryIDs: [String] = []
        var seenPaths = Set<String>()
        var seenIDs = Set<String>()

        func addPath(_ path: String, source: String) {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  Self.isPathAllowed(trimmed, roots: allowedRoots),
                  seenPaths.insert(trimmed).inserted else { return }
            pathRefs.append(
                ChatLibraryPathRef(path: trimmed, source: source)
            )
        }

        for thread in threads where !thread.isPendingDeletion {
            for entry in thread.entries {
                if entry.role == "user" {
                    for path in entry.remoteFilePaths {
                        addPath(path, source: "user")
                    }
                    for path in entry.remoteImagePaths {
                        addPath(path, source: "user")
                    }
                    continue
                }
                guard entry.role == "assistant",
                      entry.toolCardData == nil,
                      !entry.isSystemAnchored else { continue }
                let scans = EntryScanMemo.scans(
                    entryID: entry.id,
                    content: entry.content,
                    remoteImagePaths: entry.remoteImagePaths
                )
                for id in scans.delivery.deliveryIDs
                where seenIDs.insert(id).inserted {
                    deliveryIDs.append(id)
                }
                for path in scans.media.imagePaths {
                    addPath(path, source: "agent")
                }
                for path in scans.standalonePaths {
                    addPath(path, source: "agent")
                }
                for ref in scans.inlineCandidates {
                    addPath(ref.path, source: "agent")
                }
                for path in entry.remoteImagePaths {
                    addPath(path, source: "agent")
                }
            }
        }
        return ChatLibraryRefs(
            pathRefs: pathRefs, deliveryIDs: deliveryIDs
        )
    }

    // MARK: - 聊天真源解析与手动上传目录读取（绝不扫 Hermes 系统运行目录）

    private struct ServerUploadsAndRoot: Sendable {
        let dataRoot: String
        let workspaceRoot: String
        let manualUploads: [WorkspaceFileEntry]
    }

    private struct PathConfirmationResult: Sendable {
        let confirmed: [String: WorkspaceFileEntry]
        let definitelyMissing: Set<String>
    }

    nonisolated private static func isPathAllowed(
        _ path: String, roots: [String]
    ) -> Bool {
        if FileRefDetector.isInDownloadRoot(path) { return true }
        guard !path.contains("/../"), !path.hasSuffix("/..") else {
            return false
        }
        for root in roots where !root.isEmpty {
            let normalized = root.hasSuffix("/") ? String(root.dropLast()) : root
            if path.hasPrefix(normalized + "/") { return true }
        }
        return false
    }

    nonisolated private static func isHTTPNotFound(_ error: Error) -> Bool {
        guard let hermes = error as? HermesError else { return false }
        switch hermes {
        case .unexpectedStatus(_, let status),
             .serverError(_, let status, _):
            return status == 404
        default:
            return false
        }
    }

    /// 解析 Hermes 数据根，仅读取用户主动上传目录 `<dataRoot>/uploads`（绝不收录根目录下
    /// `gateway_state.json`、`channel_directory.json`、`spawn-ledger.json`、`models_dev_cache` 等系统运行文件）。
    nonisolated private static func resolveRootAndManualUploads(
        client: HermesClientProtocol,
        config: ServerConfig
    ) async throws -> ServerUploadsAndRoot {
        let rootListing = try await client.files(config: config, path: nil)
        let rawDataRoot = HermesWorkspaceRoot.dataRoot(from: rootListing)
        let dataRoot = rawDataRoot.isEmpty ? FileRefDetector.downloadRoot : rawDataRoot

        let workspaceCandidate = FileBrowserLogic.joinPath(
            directory: dataRoot, name: "workspace"
        )
        let workspaceListing = try? await client.files(
            config: config, path: workspaceCandidate
        )
        let workspaceRoot = HermesWorkspaceRoot.resolve(
            dataRootListing: rootListing,
            workspaceListing: workspaceListing
        )

        let uploadsDir = FileBrowserLogic.joinPath(
            directory: dataRoot,
            name: FileBrowserLogic.uploadsDirectoryName
        )
        let uploadsListing = try? await client.files(
            config: config, path: uploadsDir
        )
        let manualUploads = (uploadsListing?.entries ?? []).filter { entry in
            !entry.isDirectory
                && !entry.name.isEmpty
                && !entry.name.hasPrefix(".")
        }

        return ServerUploadsAndRoot(
            dataRoot: dataRoot,
            workspaceRoot: workspaceRoot,
            manualUploads: manualUploads
        )
    }

    /// 从服务端近期非归档会话的消息记录中抽取「用户发的」与「AI 在聊天框主动发出的」文件引用。
    /// 若尚未产生任何聊天，返回空集（资源库保持干净空态）。
    nonisolated private static func collectServerChatLibraryRefs(
        client: HermesClientProtocol,
        config: ServerConfig,
        allowedRoots: [String]
    ) async -> ChatLibraryRefs {
        guard let page = try? await client.serverSessionsPage(
            config: config, limit: 25, offset: 0, archived: "exclude"
        ), !page.sessions.isEmpty else {
            return ChatLibraryRefs(pathRefs: [], deliveryIDs: [])
        }
        var seenSessions = Set<String>()
        let sessionIDs = page.sessions
            .filter { ($0.messageCount ?? 1) > 0 && !$0.id.isEmpty && seenSessions.insert($0.id).inserted }
            .prefix(20)
            .map(\.id)
        guard !sessionIDs.isEmpty else {
            return ChatLibraryRefs(pathRefs: [], deliveryIDs: [])
        }

        // Keep server order when choosing the first source for a shared file.
        // Limit concurrent history reads so opening the library leaves capacity for chat.
        let perSessionRefs = await withTaskGroup(of: (Int, ChatLibraryRefs).self) { group in
            var remaining = sessionIDs.enumerated().makeIterator()
            func enqueue(_ index: Int, _ id: String) {
                group.addTask {
                    let messages = try? await client.sessionMessages(config: config, id: id)
                    return (index, Self.extractLibraryRefs(from: messages ?? [], allowedRoots: allowedRoots))
                }
            }
            for _ in 0..<4 {
                if let (index, id) = remaining.next() { enqueue(index, id) }
            }
            var results = Array(repeating: ChatLibraryRefs(pathRefs: [], deliveryIDs: []), count: sessionIDs.count)
            while let (index, refs) = await group.next() {
                results[index] = refs
                if !Task.isCancelled, let (nextIndex, id) = remaining.next() { enqueue(nextIndex, id) }
            }
            return results
        }

        var pathRefs: [ChatLibraryPathRef] = []
        var deliveryIDs: [String] = []
        var seenPaths = Set<String>()
        var seenIDs = Set<String>()
        var deliveries: [BridgeDelivery] = []
        for part in perSessionRefs {
            deliveries.append(contentsOf: part.deliveries)
            for ref in part.pathRefs where seenPaths.insert(ref.path).inserted {
                pathRefs.append(ref)
            }
            for id in part.deliveryIDs where seenIDs.insert(id).inserted {
                deliveryIDs.append(id)
            }
        }
        return ChatLibraryRefs(pathRefs: pathRefs, deliveryIDs: deliveryIDs, deliveries: deliveries)
    }

    nonisolated static func extractLibraryRefs(
        from messages: [SessionMessage],
        allowedRoots: [String]
    ) -> ChatLibraryRefs {
        var pathRefs: [ChatLibraryPathRef] = []
        var deliveryIDs: [String] = []
        var seenPaths = Set<String>()
        var seenIDs = Set<String>()

        func addPath(_ raw: String, source: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  isPathAllowed(trimmed, roots: allowedRoots),
                  seenPaths.insert(trimmed).inserted else { return }
            pathRefs.append(ChatLibraryPathRef(path: trimmed, source: source))
        }

        let deliveries = messages.filter { $0.role.lowercased() == "assistant" }.flatMap(\.attachments)
        for meta in deliveries where seenIDs.insert(meta.id).inserted { deliveryIDs.append(meta.id) }
        for msg in messages {
            let role = msg.role.lowercased()
            let content = msg.content ?? ""
            guard !content.isEmpty else { continue }
            if role == "user" {
                let refs = FileRefDetector.detectStandaloneAnchored(
                    in: content, excluding: []
                )
                for ref in refs {
                    addPath(ref.path, source: "user")
                }
                let media = MediaMarker.split(in: content)
                for path in media.imagePaths {
                    addPath(path, source: "user")
                }
            } else if role == "assistant" {
                let delivery = DeliveryMarker.split(in: content)
                for id in delivery.deliveryIDs where seenIDs.insert(id).inserted {
                    deliveryIDs.append(id)
                }
                let media = MediaMarker.split(in: delivery.text)
                for path in media.imagePaths {
                    addPath(path, source: "agent")
                }
                let refs = FileRefDetector.detectStandaloneAnchored(
                    in: media.text, excluding: media.imagePaths
                )
                for ref in refs {
                    addPath(ref.path, source: "agent")
                }
            }
        }
        return ChatLibraryRefs(pathRefs: pathRefs, deliveryIDs: deliveryIDs, deliveries: deliveries)
    }

    /// 父目录并发容错核验：仅当父目录列表成功返回且文件缺席（或目录明确 404）时
    /// 才判定为缺失；瞬时网络错误/超时一律保留，避免偶发抖动误删资源库条目。
    private static func confirmExistingPaths(
        _ paths: [String],
        appState: AppState
    ) async -> PathConfirmationResult {
        guard !paths.isEmpty else {
            return PathConfirmationResult(confirmed: [:], definitelyMissing: [])
        }
        var byParent: [String: [String]] = [:]
        for path in paths {
            let parent = (path as NSString).deletingLastPathComponent
            byParent[parent, default: []].append(path)
        }
        let parentGroups = byParent
        return (try? await appState.performAdmin { client, cfg in
            await withTaskGroup(
                of: (confirmed: [String: WorkspaceFileEntry], missing: [String]).self
            ) { group in
                for (parent, wanted) in parentGroups {
                    group.addTask {
                        let wantedSet = Set(wanted)
                        do {
                            let listing = try await client.files(
                                config: cfg, path: parent
                            )
                            var found: [String: WorkspaceFileEntry] = [:]
                            for entry in listing.entries where !entry.isDirectory {
                                if wantedSet.contains(entry.path) {
                                    found[entry.path] = entry
                                }
                            }
                            let missing = wanted.filter { found[$0] == nil }
                            return (found, missing)
                        } catch {
                            if Self.isHTTPNotFound(error) {
                                return ([:], wanted)
                            }
                            return ([:], [])
                        }
                    }
                }
                var allConfirmed: [String: WorkspaceFileEntry] = [:]
                var allMissing = Set<String>()
                for await part in group {
                    for (k, v) in part.confirmed {
                        allConfirmed[k] = v
                    }
                    allMissing.formUnion(part.missing)
                }
                return PathConfirmationResult(
                    confirmed: allConfirmed,
                    definitelyMissing: allMissing
                )
            }
        }) ?? PathConfirmationResult(confirmed: [:], definitelyMissing: [])
    }

    private static func mtime(
        fromRegisteredAt raw: String?
    ) -> Double? {
        guard let raw, !raw.isEmpty else { return nil }
        return SharedFormatterPool.shared.parseISO8601(raw)?.timeIntervalSince1970
    }

    /// 对账（强制口）：上传落定/失败重试走本口——
    /// 不经新鲜度门、必真拉
    /// 名单键（§421 演示隔离）：演示 config 与真实
    /// 连接同为 hermes.didichou.site、同键会让种子
    /// 快照与真实快照串用（店口径：快照不得跨服务
    /// 器／账号串用），演示恒加后缀键。collect 与
    /// collectIfNeeded 共用（§416×§421 并存合并）
    private var libraryConfigKey: String? {
        guard let base = appState.config?.baseString
        else { return nil }
        return appState.isDemo ? base + "#demo" : base
    }

    private func collect() async {
        let outcome = await listStore.refresh(
            currentConfigKey: libraryConfigKey
        ) {
            try await fetchLibraryPage()
        }
        applyCollectOutcome(outcome)
    }

    /// 对账（读触发口，§416）：进面 .task 走本口
    /// ——店内先播种快照、门内新鲜整轮零请求；改
    /// 名失效与修订号同拍（失效口在 FileOpenView
    /// 改名落点），修订触发的重跑不被门吞
    private func collectIfNeeded() async {
        let outcome = await listStore.refreshIfNeeded(
            currentConfigKey: libraryConfigKey
        ) {
            try await fetchLibraryPage()
        }
        applyCollectOutcome(outcome)
    }

    /// 对账结局回填（两口共用）：loadError 口径与
    /// §369 逐字同——无数据失败/无配置才给错误态、
    /// 成功且非空清错误、已有数据刷新失败保留旧
    /// 集不清屏（店内已保、本处不置错）
    private func applyCollectOutcome(
        _ outcome: LibraryListStore.RefreshOutcome
    ) {
        switch outcome {
        case .loaded, .stillFresh:
            if !(deliverables?.isEmpty ?? true) {
                loadError = nil
            }
            // 聚合落定后补消费定位请求（请求先于数
            // 据到达时 onChange 已触发过、那时 deli-
            // verables 为空未消费，见 consumeReveal-
            // IfReady 的守卫）
            consumeRevealIfReady()
        case .noConfig, .failedNoData:
            if deliverables == nil {
                loadError = "产出目录没读出来，可能是网络或服务暂时没响应"
            }
        case .keptAfterFailure, .alreadyInFlight:
            break
        }
    }

    /// 演示态名单装配（§421）：从演示客户端 files 种
    /// 子面走查种子目录集装配名单——目录集与 Demo-
    /// HermesClient.files 的存量种子目录逐一对应
    /// （2026-11-11 冻结清单「文件种子面」，不扩种
    /// 子）；只收文件条目（目录行跳过，其内容经各自
    /// 目录入集）、按 path 去重，来源记种子目录（数
    /// 据层记录口径，与桥回执 source 同位）。分类走
    /// entry.mediaKind 既有口径（文件段／影音段），
    /// 本函数不另立判据。
    static func demoDeliverables(
        client: HermesClientProtocol, config: ServerConfig
    ) async throws -> [Deliverable] {
        let seedDirectories = [
            "/opt/data",
            "/opt/data/cache/images",
            "/opt/data/cache/videos",
            "/opt/data/cache/audio",
            "/opt/data/cache/documents",
            "/opt/data/cache/screenshots",
            "/opt/data/cron/output",
            "/opt/data/image_cache",
            "/opt/data/images",
            "/opt/data/reports",
            "/opt/data/cache/scratch",
            "/opt/data/audio_cache",
        ]
        var seenPaths = Set<String>()
        var items: [Deliverable] = []
        for directory in seedDirectories {
            let listing = try await client.files(
                config: config, path: directory
            )
            for entry in listing.entries
            where !entry.isDirectory {
                guard seenPaths.insert(entry.path).inserted
                else { continue }
                items.append(
                    Deliverable(entry: entry, source: directory)
                )
            }
        }
        return items
    }

    /// §369（缓存 C4）：删除走名单店本地摘行——先摘
    /// 行上屏、真接口确认，成功不整表重拉；失败店内
    /// 原位回滚，本处只管回执与触感
    private func delete(_ item: Deliverable) async {
        let outcome = await listStore.delete(
            paths: [item.entry.path]
        ) { path in
            try await deleteLibraryPath(path)
        }
        switch outcome {
        case .success:
            // §140：删除成功静默——条目已从列表消失
            break
        case .failed(let message):
            presentToast(message, isError: true)
            // 失败改判 error（0.36.2，表 D 语义归位）
            Haptics.error()
        }
    }

    private func deleteLibraryPath(_ path: String) async throws {
        if let fileID = path.split(separator: ":", maxSplits: 1).last, path.hasPrefix("file:") {
            try await appState.performGateway { client, config, key in
                try await client.hideCatalogFile(config: config, apiKey: key, fileID: String(fileID))
            }
        } else {
            try await appState.performAdmin { client, config in
                try await client.deleteFile(config: config, path: path, recursive: false)
            }
        }
    }

    private func batchDeleteSelected() async {
        let paths = Array(selectedPaths)
        guard !paths.isEmpty else { return }
        let outcome = await listStore.delete(paths: paths) { path in
            try await deleteLibraryPath(path)
        }
        switch outcome {
        case .success:
            selectedPaths.removeAll()
            isSelecting = false
        case .failed(let message):
            toast = .error(message)
            Haptics.error()
        }
    }

    /// 分享＝先把文件取回本机临时文件再调系统分享单
    /// （FileShareItem/FileShareSheet，P8 同通道）
    private func download(_ entry: WorkspaceFileEntry) async {
        do {
            let data = try await fetchData(entry)
            shareItem = try FileShareItem.write(
                data: data, name: entry.name
            )
        } catch {
            presentToast(
                (error as? HermesError)?.userMessage
                    ?? "下载失败，请稍后再试。",
                isError: true
            )
        }
    }
}

// 同一套封面、标题、来源与类型签始终在场；透明槽仅提供两种布局的目标边界。
private struct LibraryFileMorphStyle: ButtonStyle {
    let entry: WorkspaceFileEntry
    let index: Int
    let isList: Bool
    let selected: Bool
    let highlighted: Bool
    let typeScale: CGFloat
    let title: String
    let source: String
    let tag: String
    let viewerNamespace: Namespace.ID
    @Namespace private var slots
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: isList ? 0 : OneDayMetrics.radiusPreview)
        return Color.clear
            .background(shape.fill(highlighted || selected ? DesignTokens.cardSurface : DesignTokens.pageBackground))
            .overlay {
                shape.strokeBorder(
                    selected || highlighted ? DesignTokens.accent : DesignTokens.separator,
                    lineWidth: selected || highlighted ? 2 : (isList ? 0 : 0.5)
                )
            }
            .overlay(alignment: .bottom) {
                if isList {
                    GroupDivider(inset: 62)
                }
            }
            .overlay { gridSlots }
            .overlay { listSlots }
            .overlay {
                GridListMorphFloatingItem(
                    item: entry, index: index, isList: isList,
                    isPressed: configuration.isPressed, isSelected: selected,
                    ns: slots, typeScale: typeScale, titleLines: isList && typeScale < 1.4 ? 1 : 2
                ) { item, compact in
                    Group {
                        if item.filePart != nil {
                            FileTypeIconView(fileName: item.name, height: compact ? 32 : 42)
                        } else {
                            FileThumbnailView(entry: item, targetPixelSize: 440, compact: compact)
                        }
                    }
                    .matchedTransitionSource(id: item.path, in: viewerNamespace)
                } titleView: { _, _ in
                    Text(verbatim: title)
                } detail: { _, _ in
                    Text(verbatim: source)
                } tag: { _, _ in
                    Text(verbatim: tag)
                }
            }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : GridListMorphMotion.press, value: configuration.isPressed)
    }

    private func slot(_ part: GridListMorphSlot<String>.Part, list: Bool) -> some View {
        Color.clear.matchedGeometryEffect(id: GridListMorphSlot(part: part, item: entry.path, list: list), in: slots)
    }

    private var gridSlots: some View {
        VStack(spacing: 0) {
            slot(.cover, list: false).frame(height: 120)
            VStack(alignment: .leading, spacing: 2) {
                slot(.title, list: false)
                HStack(spacing: 4) {
                    slot(.detail, list: false)
                    slot(.tag, list: false).frame(width: min(46 * typeScale, 60))
                    Color.clear.frame(width: 32)
                }
                .frame(height: 17 * typeScale)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .accessibilityHidden(true)
    }

    private var listSlots: some View {
        HStack(spacing: 12) {
            slot(.cover, list: true).frame(width: 50, height: 50)
            VStack(alignment: .leading, spacing: 3) {
                slot(.title, list: true)
                    .frame(height: (typeScale < 1.4 ? 20 : 38) * typeScale)
                slot(.detail, list: true).frame(height: 15 * typeScale)
            }
            slot(.tag, list: true).frame(width: min(46 * typeScale, 60), height: 16 * typeScale)
            Color.clear.frame(width: 32)
        }
        .accessibilityHidden(true)
    }
}

/// 交付物：工作区文件条目＋来源（`"user"` / `"agent"`；
/// 来源片呈现走 LibrarySourceFilter）
struct Deliverable: Identifiable, Equatable {
    let entry: WorkspaceFileEntry
    let source: String

    var id: String { entry.path }

    var subtitle: String {
        let size = entry.size.map {
            ByteCountFormatter.string(
                fromByteCount: $0, countStyle: .file
            )
        }
        let date = AdminFormat.short(entry.modifiedAt)
        return [source, size, date]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// 聊天交付引用扫描产出（资源库真源）
struct ChatLibraryRefs: Equatable {
    var pathRefs: [ChatLibraryPathRef]
    var deliveryIDs: [String]
    var deliveries: [BridgeDelivery] = []
}

struct ChatLibraryPathRef: Equatable {
    var path: String
    /// `"user"` / `"agent"`
    var source: String
}
