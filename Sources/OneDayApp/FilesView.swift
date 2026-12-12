import OneDayCore
import OneDayDesign
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 文件域共享组件（0.14.0 P8 立、0.20.0 拆分）：原
/// FilesView 四段壳（影音/交付物/浏览/电脑）随应用
/// 格退役拆解——交付物＋影音升底栏文件格（Deliver-
/// ablesView.swift 独立成页）、浏览段迁设置「管理」
/// 组服务器文件、电脑段归 ComputerView；本文件只留
/// 各面共用的呈现与动作组件（条目扩展/搜索/图标盒/
/// 上传/浏览器/媒体格/预览/分享），访问级由 private
/// 升 internal 供两处宿主共用。

extension WorkspaceFileEntry {
    var odIconName: String {
        if isDirectory { return "folder" }
        switch mediaKind {
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "waveform"
        case nil:
            return isTextLike ? "doc.text" : "doc"
        }
    }

    var odSubtitle: String {
        if isDirectory {
            return "文件夹"
        }
        let size = size.map {
            ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
        }
        let date = AdminFormat.short(modifiedAt)
        return [size, date].compactMap { $0 }.joined(separator: " · ")
    }

    /// 系统文件行副题（0.36.31，规格 §七实拍口径）：
    /// 文件夹只给「文件夹」；文件给「类型 · 大小」——
    /// 大小走 ByteCountFormatter.file（小文件「字节」、
    /// 大文件 KB/MB，与实拍同制）；日期不进本行（与
    /// 交付物行的大小·日期口径分工：本面是管理面、
    /// 类型优先）
    var browserSubtitle: String {
        if isDirectory {
            return "文件夹"
        }
        let type = DeliverableFileType.label(forFileName: name)
        let sizeText = size.map {
            ByteCountFormatter.string(
                fromByteCount: $0, countStyle: .file
            )
        }
        return [type, sizeText]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - 共享小件（搜索/图标盒/上传）

/// 内嵌搜索件（保留面单源，2026-11-15 第 88 条
/// 对账）：系统 .searchable 是默认形态，能迁的面
/// 已迁（日志页/文件浏览器页）；本件只留给无导航
/// 栈宿主或形态绑定的面——交付物页下拉露出搜索
/// （§4.2 规格）与记忆段内搜索（段级作用域、嵌
/// 在复合页内）。保留面一律走本件、不许再自绘第
/// 二种内嵌搜索
struct FileSearchField: View {
    @Binding var query: String
    /// 占位文案（默认文件名搜索；段内搜索传自家词）
    var placeholder: String = "搜索文件名"
    /// 出现即聚焦（§452.9：资源库搜索钮点开键盘同
    /// 步升起）；常驻型调用点不传、保持旧行为
    var autoFocus: Bool = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Image(systemName: "magnifyingglass")
                .font(.footnote)
                .foregroundStyle(DesignTokens.tertiaryText)
                .accessibilityHidden(true)
            TextField(placeholder, text: $query)
                .focused($focused)
                .textFieldStyle(.plain)
                .font(.callout)
                // 搜索词是文件名/关键词：关自动首字母
                // 大写与纠错（承记忆段内搜索旧口径）
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(DesignTokens.tertiaryText)
                }
                .buttonStyle(.odPressable)
                .accessibilityLabel("清空搜索")
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
            }
        }
        .padding(.horizontal, OneDayMetrics.spacingM)
        .padding(.vertical, OneDayMetrics.spacingS)
        .background(DesignTokens.fieldFill, in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusThumb))
        .onAppear {
            if autoFocus { focused = true }
        }
    }
}

/// §489（HIG 批 A／P2-05）：§128 的资产渲染件
/// FileIconImageView 随 fileicon 黏土 PNG 套一并退
/// 役删除——该件自 §452.4 起零调用点（全树 grep 实
/// 证），现行呈现单源是程序绘制的 FileTypeIconView
///（FileIconBox／FileTypeFace 共用）。

/// 类型图标盒 v3（§128，C8 定版）：Core 的
/// DeliverableIconStyle 表给出资产 slug，本盒以白色
/// 圆角砖承载自制 3D 图标（路线 A）——砖面恒白（含
/// 深色模式，亮砖为有意设计），图标 PNG 本体即白底、
/// 不另涂身份底色（防双层砖）；裁切圆角防白方角露
/// 出。0.22.0 的身份色块＋白单字／SF 符号字形（W/P/X
/// 字母块）整套退役。
/// 边长（§125 尺寸参数）：列表 36（默认）／聊天文件
/// 卡 40／打开页文件头 56——一处改三面齐变。
struct FileIconBox: View {
    let name: String
    let isDirectory: Bool
    /// 目录披露态（展开→folder-open 枚；现行宿主无内
    /// 联展开态、恒 false，表与参数先行落位）
    var isExpanded: Bool = false
    var size: CGFloat = 36

    init(entry: WorkspaceFileEntry, size: CGFloat = 36) {
        self.name = entry.name
        self.isDirectory = entry.isDirectory
        self.size = size
    }

    init(
        name: String, isDirectory: Bool = false,
        size: CGFloat = 36
    ) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
    }

    var body: some View {
        // §452.4：黏土 PNG 砖退役——程序绘制扁平图标
        // 居中承载（尺寸契约 36/40/56 不变，图标高 =
        // 边长 × 0.86，两侧留白与旧砖内图同量级）
        FileTypeIconView(
            fileName: name, isDirectory: isDirectory,
            height: size * 0.86
        )
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 上传执行体（0.36.31 抽单源）：选件/相册两路共用
/// 同一条链——上限拦截→（可选）确保目标目录→同名预
/// 检→POST→回读对账（同名条目 size 与本地字节一致
/// 才算落定）。
/// 2026-12-12 保数据定版：默认不覆盖。预检命中同名
/// 回 needsOverwrite 待宿主确认；预检失败停下明示、
/// 不当无同名继续传（旧形态预检失败直传
/// overwrite:true 可跳过确认覆盖）；直传恒
/// overwrite=false，服务端报同名冲突同样转确认，
/// 只有用户确认后的续传才 overwrite=true。
/// 旧 FileUploadControl（控件自带按钮与确认框）退
/// 役：上传入口按规格 §4.2/§七收进各页 ••• 菜单，
/// 控件形态不再适配宿主。
enum FileUploadPerformer {
    enum Outcome: Equatable {
        case finished(message: String, confirmed: Bool)
        case needsOverwrite(name: String, data: Data)
    }

    /// 服务端三动作（注入缝：生产走 performAdmin，
    /// 单测以脚本动作直驱状态机、钉 overwrite 实参）
    struct Operations {
        var listing: (String) async throws -> FilesListing
        var makeDirectory: (String) async throws -> Void
        var upload: (_ path: String, _ dataURL: String,
                     _ overwrite: Bool) async throws -> Void
    }

    private static func operations(
        appState: AppState
    ) -> Operations {
        Operations(
            listing: { path in
                try await appState.performAdmin { client, config in
                    try await client.files(
                        config: config, path: path
                    )
                }
            },
            makeDirectory: { path in
                try await appState.performAdmin { client, config in
                    try await client.makeDirectory(
                        config: config, path: path
                    )
                }
            },
            upload: { path, dataURL, overwrite in
                try await appState.performAdmin { client, config in
                    try await client.uploadFile(
                        config: config, path: path,
                        dataURL: dataURL, overwrite: overwrite
                    )
                }
            }
        )
    }

    /// 备料段：上限→保目录→同名预检；无同名以
    /// overwrite=false 直传，同名回 needsOverwrite
    /// 由宿主弹确认后续传，预检/保目录失败停下明示
    static func prepare(
        appState: AppState, name: String, data: Data,
        targetDirectory: String, ensureDirectory: Bool
    ) async -> Outcome {
        await prepare(
            operations: operations(appState: appState),
            name: name, data: data,
            targetDirectory: targetDirectory,
            ensureDirectory: ensureDirectory
        )
    }

    static func prepare(
        operations: Operations, name: String, data: Data,
        targetDirectory: String, ensureDirectory: Bool
    ) async -> Outcome {
        guard FileBrowserLogic.isUploadSizeAllowed(
            byteCount: data.count
        ) else {
            return .finished(
                message: "「\(name)」超过 25MB，暂不能从 App 上传。",
                confirmed: false
            )
        }
        if ensureDirectory {
            do {
                _ = try await operations.listing(targetDirectory)
            } catch {
                do {
                    try await operations.makeDirectory(
                        targetDirectory
                    )
                } catch {
                    await MainActor.run { Haptics.error() }
                    return .finished(
                        message: "目标文件夹没准备好，这次没上传「\(name)」。请稍后再试。",
                        confirmed: false
                    )
                }
            }
        }
        let listing: FilesListing
        do {
            listing = try await operations.listing(
                targetDirectory
            )
        } catch {
            // 检查失败停下明示：查不清有没有同名就
            // 不许传，更不许覆盖
            await MainActor.run { Haptics.error() }
            return .finished(
                message: "没查清目标文件夹里有没有同名文件，这次没上传「\(name)」。请稍后再试。",
                confirmed: false
            )
        }
        switch FileBrowserLogic.uploadNameDecision(
            existingEntries: listing.entries, name: name
        ) {
        case .needsOverwriteConfirmation:
            return .needsOverwrite(name: name, data: data)
        case .blockedBySameNameDirectory:
            await MainActor.run { Haptics.error() }
            return .finished(
                message: "已存在同名文件夹「\(name)」，换个名字再上传。",
                confirmed: false
            )
        case .proceedWithoutOverwrite:
            return await upload(
                operations: operations, name: name, data: data,
                targetDirectory: targetDirectory,
                overwriteConfirmed: false
            )
        }
    }

    /// 续传口：overwriteConfirmed 只许宿主在用户点
    /// 「覆盖上传」后传 true；其余一律 false，服务
    /// 端报同名冲突转 needsOverwrite 待确认
    static func upload(
        appState: AppState, name: String, data: Data,
        targetDirectory: String, overwriteConfirmed: Bool
    ) async -> Outcome {
        await upload(
            operations: operations(appState: appState),
            name: name, data: data,
            targetDirectory: targetDirectory,
            overwriteConfirmed: overwriteConfirmed
        )
    }

    static func upload(
        operations: Operations, name: String, data: Data,
        targetDirectory: String, overwriteConfirmed: Bool
    ) async -> Outcome {
        do {
            let target = FileBrowserLogic.joinPath(
                directory: targetDirectory, name: name
            )
            let dataURL = FileBrowserLogic.makeDataURL(
                data: data, fileName: name
            )
            try await operations.upload(
                target, dataURL, overwriteConfirmed
            )
            // 回读对账：同名条目在且字节数一致才算落定
            if let listing = try? await operations.listing(
                   targetDirectory
               ),
               let entry = listing.entries.first(
                   where: { $0.name == name && !$0.isDirectory }
               ),
               entry.size == Int64(data.count) {
                await MainActor.run { Haptics.success() }
                return .finished(
                    message: "已上传「\(name)」并在服务端确认。",
                    confirmed: true
                )
            }
            return .finished(
                message: "上传已发出，但没确认服务器上有了「\(name)」，请刷新核对。",
                confirmed: false
            )
        } catch {
            if !overwriteConfirmed,
               let hermesError = error as? HermesError,
               FileBrowserLogic.isUploadNameConflict(hermesError) {
                // 服务端报同名冲突：转用户确认，不自
                // 行覆盖重传
                return .needsOverwrite(name: name, data: data)
            }
            // 失败改判 error（0.36.2，表 D 语义归位）
            await MainActor.run { Haptics.error() }
            return .finished(
                message: (error as? HermesError)?.userMessage
                    ?? "上传失败，请稍后再试。",
                confirmed: false
            )
        }
    }
}

/// 上传选件修饰器（0.36.31）：选件＋同名覆盖确认
/// 框的宿主无关封装——文件页（菜单组4）与系统文件
/// 页（••• 菜单）共用，确认口径与旧控件一致。选件
/// 呈现 §317 起改走 DocumentPickerView 状态旗（见
/// body 内 fullScreenCover 注），.fileImporter 退役
struct FileUploadPickerModifier: ViewModifier {
    /// appState 由宿主显式传入（不在 Modifier 里取环
    /// 境值——取值路径稳、宿主两处都现成持有）
    let appState: AppState
    @Binding var isPresented: Bool
    let targetDirectory: String
    var ensureDirectory: Bool = false
    /// (结果文案, 是否已回读确认落盘）
    let onFinished: (String, Bool) -> Void

    @State private var pendingOverwrite: PendingUpload?

    private struct PendingUpload {
        let name: String
        let data: Data
    }

    func body(content: Content) -> some View {
        content
            // §317：选件呈现换 DocumentPickerView 状
            // 态旗（与聊天页同一条框架排队呈现路、单
            // 一呈现路径）——旧 .fileImporter 正是聊
            // 天页当年因「侧载设备上点打开无反应」删
            // 掉的同款机制（诊断 file-picker-batch-
            // diagnosis-20261111），本入口同症风险就
            // 此消灭。isPresented 即呈现旗：宿主置真
            // 开、选定/取消在回调内复位（与聊天页
            // showDocumentPicker 同制）；asCopy 交回
            // App 临时区副本，读取不再需要安全作用
            // 域配对。本入口维持单选（旧 fileImporter
            // 同口径），多选只在聊天页
            .fullScreenCover(isPresented: $isPresented) {
                DocumentPickerView(
                    allowsMultipleSelection: false,
                    onPick: { urls in
                        isPresented = false
                        Task { await handlePicked(urls) }
                    },
                    onCancel: { isPresented = false }
                )
            }
            .blurScaleAlert(Text("已存在同名文件「\(pendingOverwrite?.name ?? "")」，覆盖它？"), isPresented: Binding(
                get: { pendingOverwrite != nil },
                set: { if !$0 { pendingOverwrite = nil } }
            )) {
                Button("取消", role: .cancel) {
                    pendingOverwrite = nil
                    onFinished("已取消上传。", false)
                }
                Button("覆盖上传") {
                    if let pending = pendingOverwrite {
                        pendingOverwrite = nil
                        Task {
                            let outcome = await FileUploadPerformer
                                .upload(
                                    appState: appState,
                                    name: pending.name,
                                    data: pending.data,
                                    targetDirectory: targetDirectory,
                                    overwriteConfirmed: true
                                )
                            if case .finished(
                                let message, let confirmed
                            ) = outcome {
                                onFinished(message, confirmed)
                            }
                        }
                    }
                }
            } message: {
                Text("覆盖后原文件无法恢复。")
            }
    }

    private func handlePicked(_ urls: [URL]) async {
        guard let url = urls.first else {
            onFinished("没有选到文件。", false)
            return
        }
        let name = url.lastPathComponent
        // DocumentPickerView 以 asCopy 交回：URL 是
        // App 临时区副本、直读即可（旧 .fileImporter
        // 路的安全作用域起停配对随之退役，§317）
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            onFinished("所选文件没读出来。", false)
            return
        }
        let outcome = await FileUploadPerformer.prepare(
            appState: appState, name: name, data: data,
            targetDirectory: targetDirectory,
            ensureDirectory: ensureDirectory
        )
        switch outcome {
        case .finished(let message, let confirmed):
            onFinished(message, confirmed)
        case .needsOverwrite(let name, let data):
            pendingOverwrite = PendingUpload(name: name, data: data)
        }
    }
}

// MARK: - 浏览段（目录浏览器）

/// 状态驱动路径的目录浏览器：面包屑点跳、排序三键、
/// 段内搜索；下钻不走导航栈（与外层栈的文件预览目的地
/// 互不干扰），返回靠面包屑回到任意层。
struct FilesBrowserView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 定位直达（§131）：文件页「在文件页中打开」回
    /// 指落空（文件不在聚合集）时带父目录＋目标文件
    /// 名进来——初始目录直达该目录、目标行高亮＋滚
    /// 动定位；常规入口两参皆空、行为逐字不变
    private let highlightName: String?
    @State private var highlightConsumed = false

    init(initialPath: String? = nil, highlightName: String? = nil) {
        _currentPath = State(initialValue: initialPath)
        self.highlightName = highlightName
    }

    /// nil = 尚未定位，首拉用服务端默认根，回来后落具体路径
    @State private var currentPath: String?
    @State private var listing: FilesListing?
    @State private var loadError: String?
    @State private var sortKey: FileBrowserLogic.SortKey = .name
    /// 排序方向（0.36.31，规格 §七排序行）：默认名称升序
    @State private var sortAscending = true
    @State private var query = ""
    @State private var notice: String?
    @State private var pendingDelete: WorkspaceFileEntry?
    @State private var shareItem: FileShareItem?
    @State private var mkdirPresented = false
    @State private var newFolderName = ""
    /// 上传两路（0.36.31，规格 §七：••• 只放上传两项）
    @State private var uploadPickerPresented = false
    @State private var photosPickerPresented = false
    @State private var photosPickerItem: PhotosPickerItem?
    @State private var pendingPhotoUpload: PendingPhotoUpload?

    private struct PendingPhotoUpload {
        let name: String
        let data: Data
    }

    /// 图片查看器 zoom 转场命名空间（0.36.4）
    @Namespace private var browserViewerNamespace
    @State private var browserImageViewer: ImageViewerSession?

    /// §415：派生快照指纹缓存（shownEntries 收口，
    /// 照资源库 LibrarySnapshotCache 模板）
    @State private var snapshotCache = FilesBrowserSnapshotCache()

    private var rootPath: String {
        listing?.lockedRoot ?? listing?.root ?? "/opt/data"
    }

    /// 当前派生快照（§415）：body 单点取、下传内
    /// 容面共用；导航目的地闭包在触发时点调本口现
    /// 取（与旧 shownEntries 在闭包内现算同时点同
    /// 果，命中指纹时回同一份快照）
    private func currentSnapshot() -> FilesBrowserSnapshot {
        snapshotCache.snapshot(
            entries: listing?.entries, query: query,
            sortKey: sortKey, ascending: sortAscending
        )
    }

    var body: some View {
        // §415：派生快照一趟算齐下传（旧 shownEntries
        // 计算属性每趟 body 现算 filter＋sort 已退役）
        let snapshot = currentSnapshot()
        return VStack(alignment: .leading, spacing: 0) {
            if let listing {
                breadcrumbBar(listing: listing)
                    .padding(.horizontal, OneDayMetrics.pageGutter)
                sortRow
                // 搜索（2026-11-15 第 88 条收口）：本面
                // 内嵌 FileSearchField 迁系统 .searchable
                // （挂法见 body 的 .searchable）；本地实
                // 时过滤口径不变。FileSearchField 本体
                // 留给下拉露出面（交付物页 §4.2）与记忆
                // 段内搜索消费，见该件头注
            }
            content(snapshot)
        }
        .background(DesignTokens.pageBackground)
        // 搜索挂导航栏抽屉常显（第 88 条）：位置自面
        // 包屑/排序行之下移至标题栏下方、目录未加载
        // 时也在（旧内嵌件随 listing 才出现），形态
        // 差在报告记
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索文件名"
        )
        // 页头右 •••（§七三件套）：只放上传两项——上
        // 传文件／从相机胶卷上传（上传进当前目录）；
        // 目录未定位前禁用（无当前目录可言）
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        uploadPickerPresented = true
                    } label: {
                        Label("上传文件", systemImage: "arrow.up.doc")
                    }
                    Button {
                        photosPickerPresented = true
                    } label: {
                        Label(
                            "从相机胶卷上传",
                            systemImage: "photo.on.rectangle.angled"
                        )
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .disabled(listing == nil)
                .accessibilityLabel("更多操作")
            }
        }
        .modifier(
            FileUploadPickerModifier(
                appState: appState,
                isPresented: $uploadPickerPresented,
                targetDirectory: listing?.path ?? "/opt/data"
            ) { message, _ in
                notice = message
                Task { await load() }
            }
        )
        .photosPicker(
            isPresented: $photosPickerPresented,
            selection: $photosPickerItem,
            matching: .images
        )
        .onChange(of: photosPickerItem) { _, item in
            guard let item else { return }
            photosPickerItem = nil
            Task { await handlePhotoPick(item) }
        }
        .blurScaleAlert(Text("已存在同名文件「\(pendingPhotoUpload?.name ?? "")」，覆盖它？"), isPresented: Binding(
            get: { pendingPhotoUpload != nil },
            set: { if !$0 { pendingPhotoUpload = nil } }
        )) {
            Button("取消", role: .cancel) {
                pendingPhotoUpload = nil
                notice = "已取消上传。"
            }
            Button("覆盖上传") {
                if let pending = pendingPhotoUpload,
                   let directory = listing?.path {
                    pendingPhotoUpload = nil
                    Task {
                        let outcome = await FileUploadPerformer
                            .upload(
                                appState: appState,
                                name: pending.name,
                                data: pending.data,
                                targetDirectory: directory,
                                overwriteConfirmed: true
                            )
                        if case .finished(let message, _) = outcome {
                            notice = message
                        }
                        await load()
                    }
                }
            }
        } message: {
            Text("覆盖后原文件无法恢复。")
        }
        .task(id: currentPath) { await load() }
        .navigationDestination(for: WorkspaceFileEntry.self) { entry in
            FileOpenContent(target: FileOpenTarget(entry: entry), origin: .serverFile)
        }
        .fullScreenCover(item: $browserImageViewer) { session in
            ImageViewerView(items: session.items, initialIndex: session.initialIndex) { item in
                if case .remotePath(let path) = item.source,
                   let entry = listing?.entries.first(where: { $0.path == path }) {
                    Task { await deleteFromViewer(entry) }
                }
            }
            .imageViewerZoomTransition(sourceID: session.id, in: browserViewerNamespace)
        }
        .blurScaleAlert(Text("新建文件夹"), isPresented: $mkdirPresented) {
            TextField("文件夹名", text: $newFolderName)
            Button("取消", role: .cancel) {}
            Button("新建") {
                Task { await createFolder() }
            }
        }
            .confirmAlert(
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            title: "删除「\(pendingDelete?.name ?? "")」？",
            message: "删除后无法恢复。文件夹只能删空的。",
            actionTitle: "删除"
        ) {
            // 触感矩阵（规格 §2.3）：删除确认
            // 落锤＝impact heavy；删除成功后不
            // 再叠 success（同一因果链只震一次）
            Haptics.impact(.heavy)
            if let entry = pendingDelete {
                Task { await delete(entry) }
            }
            pendingDelete = nil
        }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
    }

    /// 排序行（0.36.31，规格 §七）：左＝当前排序键菜
    /// 单（名称／修改时间／大小），右端＝方向钮（升
    /// ↑／降 ↓ 点按切换，文件夹恒在前、方向只翻组内
    /// 序，Core 钉测）；新建文件夹钮同行右侧——§4.6
    /// 既有能力保留，••• 纯度（只放上传两项）优先于
    /// 把它也塞进菜单，此安放为本版取舍、已在 §99
    /// 记账。样式二期 S2-05：单选改系统 Picker 承载
    /// （勾由系统绘制、固定左槽，与文件页 v2 菜单同
    /// 形态；旧手工对勾塞图标位退役，同 S2-04 口
    /// 径）；锚点补 chevron 展开指示（旧形态纯文字
    /// 裸锚、违宪法 §9 可点必有指示）
    private var sortRow: some View {
        HStack(spacing: OneDayMetrics.spacingM) {
            Menu {
                Picker("排序", selection: $sortKey) {
                    ForEach(
                        FileBrowserLogic.SortKey.allCases, id: \.self
                    ) { key in
                        Text(key.label).tag(key)
                    }
                }
            } label: {
                HStack(spacing: OneDayMetrics.stackGap) {
                    Text(sortKey.label)
                        .font(.callout)
                        .foregroundStyle(DesignTokens.primaryText)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            }
            .accessibilityLabel("排序方式，当前按\(sortKey.label)")
            Spacer()
            Button {
                newFolderName = ""
                mkdirPresented = true
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: FrameworkIcon.fileGlyphSize))
                    .foregroundStyle(DesignTokens.primaryText)
                    .frame(width: 32, height: 32)
                    // 第 83 条（命中域收口）：字形不变、命
                    // 中域外扩 44；负内边距抵消外扩、页头
                    // 行布局不动
                    .frame(
                        width: OneDayMetrics.minTapTarget,
                        height: OneDayMetrics.minTapTarget
                    )
                    .contentShape(Rectangle())
                    .padding(-(OneDayMetrics.minTapTarget - 32) / 2)
            }
            .buttonStyle(.odPressable)
            .accessibilityLabel("新建文件夹")
            Button {
                sortAscending.toggle()
            } label: {
                Image(
                    systemName: sortAscending
                        ? "arrow.up" : "arrow.down"
                )
                .font(.system(size: FrameworkIcon.actionGlyphSize, weight: .semibold))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(width: 32, height: 32)
                // 第 83 条（命中域收口）：字形不变、命中
                // 域外扩 44；负内边距抵消外扩、页头行布
                // 局不动
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
                .padding(-(OneDayMetrics.minTapTarget - 32) / 2)
            }
            .buttonStyle(.odPressable)
            .accessibilityLabel(
                sortAscending
                    ? "当前升序，点按切换为降序"
                    : "当前降序，点按切换为升序"
            )
        }
        .padding(.horizontal, OneDayMetrics.pageGutter)
        .padding(.vertical, OneDayMetrics.spacingXS)
    }

    /// 相册上传（§七第二项）：取照片字节→时间戳命名
    /// →与文件上传同一条备料链（上限/同名预检/对账）
    private func handlePhotoPick(_ item: PhotosPickerItem) async {
        guard let directory = listing?.path else { return }
        guard let data = try? await item.loadTransferable(
            type: Data.self
        ) else {
            notice = "所选照片没读出来。"
            return
        }
        let name = "照片-\(SharedFormatterPool.shared.formatPhotoTimestamp()).jpg"
        let outcome = await FileUploadPerformer.prepare(
            appState: appState, name: name, data: data,
            targetDirectory: directory, ensureDirectory: false
        )
        switch outcome {
        case .finished(let message, _):
            notice = message
            await load()
        case .needsOverwrite(let name, let data):
            pendingPhotoUpload = PendingPhotoUpload(
                name: name, data: data
            )
        }
    }

    @ViewBuilder
    private func content(
        _ snapshot: FilesBrowserSnapshot
    ) -> some View {
        if listing == nil && loadError == nil {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError, listing == nil {
            ContentUnavailableView(
                "没读出来",
                systemImage: "exclamationmark.triangle",
                description: Text(loadError)
            )
            .padding(.top, OneDayMetrics.spacingXXL)
            Spacer()
        } else {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if snapshot.entries.isEmpty {
                        if query.isEmpty {
                            ContentUnavailableView(
                                "这个文件夹是空的",
                                systemImage: "folder"
                            )
                            .padding(.top, OneDayMetrics.spacingXXL)
                        } else {
                            ContentUnavailableView(
                                "没有匹配的文件",
                                systemImage: "magnifyingglass",
                                description: Text("换个关键词试试。")
                            )
                            .padding(.top, OneDayMetrics.spacingXXL)
                        }
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(
                                Array(snapshot.entries.enumerated()),
                                id: \.element.id
                            ) { index, entry in
                                if index > 0 {
                                    GroupDivider(
                                        inset: OneDayMetrics.dividerInset
                                    )
                                }
                                row(entry)
                                    .id(entry.path)
                            }
                        }
                        .odGroup()
                        .padding(.horizontal, OneDayMetrics.pageGutter)
                    }
                    if let notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .padding(.horizontal, OneDayMetrics.pageGutter)
                            .padding(.top, OneDayMetrics.spacingM)
                    }
                }
                .padding(.top, OneDayMetrics.spacingS)
                .padding(.bottom, OneDayMetrics.spacingXL)
            }
            // §131：定位直达——目录数据到位且目标行在
            // 列时滚一次（只滚一次，之后用户自由浏览）
            .onChange(of: snapshot.paths) { _, paths in
                guard !highlightConsumed,
                      let highlightName,
                      let target = snapshot.entries.first(where: {
                          $0.name == highlightName && !$0.isDirectory
                      })
                else { return }
                highlightConsumed = true
                withAnimation(
                    MotionTokens.resolved(
                        MotionTokens.systemDefault, reduceMotion: reduceMotion
                    )
                ) {
                    proxy.scrollTo(target.path, anchor: .center)
                }
            }
            }
        }
    }

    /// 定位高亮底色（§131）：直达目标行给 selection-
    /// Fill 底，其余透明——只认文件名＋非目录
    private func highlightBackground(
        for entry: WorkspaceFileEntry
    ) -> Color {
        highlightName == entry.name && !entry.isDirectory
            ? DesignTokens.cardSurface : .clear
    }

    private func breadcrumbBar(listing: FilesListing) -> some View {
        let crumbs = FileBrowserLogic.breadcrumbs(
            root: rootPath, path: listing.path
        )
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: OneDayMetrics.spacingXS) {
                ForEach(Array(crumbs.enumerated()), id: \.element.id) {
                    index, crumb in
                    if index > 0 {
                        DisclosureChevron(font: .system(size: FrameworkIcon.badgeGlyphSize))
                    }
                    Button {
                        currentPath = crumb.path
                    } label: {
                        Text(crumb.name)
                            .font(.callout)
                            .foregroundStyle(
                                index == crumbs.count - 1
                                    ? DesignTokens.primaryText : DesignTokens.accent
                            )
                    }
                    .buttonStyle(.odPressable)
                    .disabled(index == crumbs.count - 1)
                    .contentShape(Rectangle())
                    .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ entry: WorkspaceFileEntry) -> some View {
        if !entry.isDirectory,
           SensitiveFilePolicy.isSensitive(fileName: entry.name) {
            // 敏感文件锁定行（0.36.31，规格 §4.6 安全
            // 边界）：行可见、行尾锁标记，无导航、无菜
            // 单，点按只给一句说明——凭据文件不经本面
            // 预览/下载/删除（现行可下 auth.json 的外带
            // 缺口在本版堵死；删除同理收回，连长按也不给）
            Button {
                notice = SensitiveFilePolicy.explanation
            } label: {
                FileBrowserRow(entry: entry)
            }
            .buttonStyle(.odPressable)
            .background(highlightBackground(for: entry))
        } else if entry.isDirectory {
            Button {
                currentPath = entry.path
            } label: {
                FileBrowserRow(entry: entry)
            }
            .buttonStyle(.odPressable)
            .background(highlightBackground(for: entry))
            .contextMenu {
                // 敏感命名的目录同样不给删除（§4.6 名单
                // 对目录只收删除一项，导航照常——目录里
                // 可能有正常文件，逐行再判）
                if !SensitiveFilePolicy.isSensitive(
                    fileName: entry.name
                ) {
                    Button(role: .destructive) {
                        pendingDelete = entry
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        } else {
            Group {
                if entry.mediaKind == .image {
                    Button {
                        let images = currentSnapshot().imageEntries
                        guard let initialIndex = images.firstIndex(of: entry) else { return }
                        browserImageViewer = ImageViewerSession(
                            items: images.map {
                                ChatImageViewerItem(source: .remotePath($0.path), mtime: $0.mtime ?? 0)
                            },
                            initialIndex: initialIndex
                        )
                    } label: {
                        FileBrowserRow(entry: entry)
                            .imageViewerZoomSource(
                                id: ChatImageViewerItem(source: .remotePath(entry.path)).id,
                                in: browserViewerNamespace
                            )
                    }
                } else {
                    NavigationLink(value: entry) {
                        FileBrowserRow(entry: entry)
                    }
                }
            }
            .buttonStyle(.odPressable)
            .background(highlightBackground(for: entry))
            .contextMenu {
                Button {
                    Task { await download(entry) }
                } label: {
                    Label("下载到本地", systemImage: "arrow.down.to.line")
                }
                Button(role: .destructive) {
                    pendingDelete = entry
                } label: {
                    Label("删除", systemImage: "trash")
                }
            }
        }
    }

    private func load() async {
        do {
            let result = try await appState.performAdmin {
                client, config in
                try await client.files(config: config, path: currentPath)
            }
            listing = result
            currentPath = result.path
            loadError = nil
        } catch {
            let message = (error as? HermesError)?.userMessage
                ?? "目录没读出来，可能是网络或服务暂时没响应"
            if listing == nil {
                loadError = message
            } else {
                notice = message
            }
        }
    }

    private func createFolder() async {
        guard let directory = listing?.path else { return }
        let name = newFolderName.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard FileBrowserLogic.isValidFolderName(newFolderName) else {
            notice = "文件夹名不合法：不能为空，也不能带「/」。"
            return
        }
        do {
            let target = FileBrowserLogic.joinPath(
                directory: directory, name: name
            )
            try await appState.performAdmin { client, config in
                try await client.makeDirectory(
                    config: config, path: target
                )
            }
            await load()
            if listing?.entries.contains(
                where: { $0.path == target && $0.isDirectory }
            ) == true {
                notice = "已新建文件夹「\(name)」。"
                Haptics.success()
            } else {
                notice = "新建请求已发出，但再确认时没见到「\(name)」，请刷新核对。"
            }
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "新建文件夹失败，请稍后再试。"
            // 失败改判 error（0.36.2，表 D 语义归位）
            Haptics.error()
        }
    }

    private func delete(_ entry: WorkspaceFileEntry) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteFile(
                    config: config, path: entry.path, recursive: false
                )
            }
            await load()
            if listing?.entries.contains(
                where: { $0.path == entry.path }
            ) == true {
                notice = "删除未生效，「\(entry.name)」仍在目录中。"
                // 保留 warning 本义：请求已发、结果
                // 未确认——需注意未失败（规格 §2.3）
                Haptics.warning()
            } else {
                notice = "已删除「\(entry.name)」。"
                // 成功无触感：确认时的 heavy 落锤已
                // 代表本链（同一因果链只震一次）
            }
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "删除失败，请稍后再试。"
            // 失败改判 error（0.36.2，表 D 语义归位）
            Haptics.error()
        }
    }

    private func download(_ entry: WorkspaceFileEntry) async {
        do {
            let data = try await appState.performAdmin {
                client, config in
                try await client.fileData(
                    config: config, path: entry.path
                )
            }
            shareItem = try FileShareItem.write(
                data: data, name: entry.name
            )
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "下载失败，请稍后再试。"
        }
    }

    /// 查看器内删除（0.36.4）：与行删除同通道（删＋
    /// 重拉＋回读核对）；落锤已由查看器发过、成功不
    /// 叠，未生效/失败按既有口径回告
    private func deleteFromViewer(_ entry: WorkspaceFileEntry) async {
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteFile(
                    config: config, path: entry.path,
                    recursive: false
                )
            }
            await load()
            if listing?.entries.contains(
                where: { $0.path == entry.path }
            ) == true {
                notice = "删除未生效，「\(entry.name)」仍在目录中。"
                Haptics.warning()
            } else {
                notice = "已删除「\(entry.name)」。"
            }
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "删除失败，请稍后再试。"
            Haptics.error()
        }
    }
}

/// 浏览/电脑段共用文件行：图标盒＋名＋副题＋行尾标
/// 记。副题 0.36.31 改 §七口径（browserSubtitle：
/// 文件夹／类型 · 大小）；敏感文件行尾换锁标记、
/// 无 chevron（不可进、点按只给说明，宿主处理）
struct FileBrowserRow: View {
    let entry: WorkspaceFileEntry

    private var isLocked: Bool {
        !entry.isDirectory
            && SensitiveFilePolicy.isSensitive(fileName: entry.name)
    }

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            FileIconBox(entry: entry)
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(entry.name)
                    .font(.callout)
                    .foregroundStyle(DesignTokens.primaryText)
                    // 0.43.0（A11Y-D3）：AX 档放宽行数
                    .a11yLineLimit(1, ax: 2)
                Text(entry.browserSubtitle)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .a11yLineLimit(1, ax: 2)
                    .tabularDigits()
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            if isLocked {
                Image(systemName: "lock.fill")
                    .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .regular))
                    .foregroundStyle(DesignTokens.tertiaryText)
                    .accessibilityLabel("受保护文件")
            } else {
                DisclosureChevron(font: .system(size: FrameworkIcon.smallGlyphSize, weight: .regular))
            }
        }
        .padding(.horizontal, OneDayMetrics.spacingM)
        .frame(minHeight: 46)
        .contentShape(Rectangle())
    }
}

// MARK: - 影音格

struct MediaCell: View {
    @Environment(AppState.self) private var appState
    let entry: WorkspaceFileEntry
    @State private var image: UIImage?

    var body: some View {
        // 定尺落在形状层（0.36.24，P-13 续）：旧形态把
        // .aspectRatio(1,.fit) 挂在 ZStack 本体上——.fit
        // 在未指定维度（网格只提议列宽、高度未指定）
        // 取子视图理想尺寸定案，ZStack 的理想尺寸被图
        // 片原尺寸/占位图标带着走：未加载、视频、音频
        // 与小图格的高度各行其是、参差不齐（用户
        // 03:10 对照 Muse 定尺网格点题）。改法：无内
        // 在尺寸的 Rectangle 承担 1:1 定尺（宽随列宽、
        // 高等宽），内容只作 overlay 填充裁切、永不参
        // 与定尺寸——哪一格都同宽同高
        Rectangle()
            .fill(DesignTokens.fieldFill)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ZStack {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        // 占位只留类型图标（0.36.4）：旧
                        // 占位把原始文件名压在格下——生
                        // 成图名多为哈希串、属面向用户的
                        // 原始名漏出，本版撤除
                        Image(systemName: entry.odIconName)
                            .font(.system(size: FrameworkIcon.tabGlyphSize))
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    if entry.mediaKind == .video {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: FrameworkIcon.overlayGlyphSize))
                            // 媒体面上的纯白符号恒白字面
                            // （0.6.1：onPrimary 已改深字
                            // 口径、不再借作白字）
                            .foregroundStyle(
                                DesignTokens.highlightWhite, DesignTokens.primaryText.opacity(0.55)
                            )
                            .accessibilityHidden(true)
                    }
                }
            }
            .clipped()
        .contentShape(Rectangle())
        .task(id: entry.path) {
            guard entry.mediaKind == .image else { return }
            // 缩略图 0.36.31 改走 FileThumbnailStore：
            // ImageIO 降采样解码（360px）＋双缓存＋并
            // 发闸——旧形态 UIImage(data:) 全尺寸解码
            // 大图整段入内存，规格 §4.3 明令禁止
            image = await FileThumbnailStore.shared.thumbnail(
                for: entry, targetPixelSize: 360,
                loader: FileThumbnailStore.originalLoader(
                    appState: appState, path: entry.path),
                renditionLoader: FileThumbnailStore.renditionLoader(
                    appState: appState, path: entry.path)
            )
        }
    }
}

// MARK: - 预览（§125 收编）

/// 旧 FilePreviewView 已退役：文件打开统一走
/// FileOpenView/FileOpenContent 中间页（文件头＋主
/// 钮＋五态），QL 承载/失败页/敏感锁定三段均已收
/// 编进打开页（QuickLookHostView 等）——此处不留
/// 第二套 QL 宿主页，防后人误接。

// MARK: - 分享小件

struct FileShareItem: Identifiable {
    let url: URL
    var id: String { url.path }

    static func write(data: Data, name: String) throws -> FileShareItem {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name)
        try data.write(to: url)
        return FileShareItem(url: url)
    }
}

struct FileShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(
        context: Context
    ) -> UIActivityViewController {
        UIActivityViewController(
            activityItems: [url], applicationActivities: nil
        )
    }

    func updateUIViewController(
        _ controller: UIActivityViewController, context: Context
    ) {}
}
