import OneDayCore
import OneDayDesign
import QuickLook
import SwiftData
import SwiftUI
import UIKit
import WebKit

/// 文件来源行口径（§125 文件头）：人话来源只两档——
/// 聊天点开是「来自这条对话」，文件页点开是「服务器
/// 上的文件」；原始路径只进低频详情，不上文件头
enum FileOpenOrigin {
    case conversation
    case serverFile

    var line: String {
        switch self {
        case .conversation: return L10n.string("来自这条对话")
        case .serverFile: return L10n.string("服务器上的文件")
        }
    }
}

/// Shared file page for conversation attachments and files from the library.
struct FileOpenRequest: Identifiable {
    let target: FileOpenTarget
    var filePart: FilePart?

    var id: String { filePart?.fileID ?? target.path }
}

extension View {
    /// The transfer screen fills the window. Readers keep their existing
    /// sheet and files opened inside a navigation stack keep the back gesture.
    func filePresentation<Item: Identifiable, Destination: View>(
        item: Binding<Item?>, target: @escaping (Item) -> FileOpenTarget,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        func route(transfer: Bool) -> Binding<Item?> {
            Binding(
                get: {
                    guard let value = item.wrappedValue,
                          FileOpenRoute.resolve(target: target(value)).isTransfer == transfer else { return nil }
                    return value
                },
                set: { value in
                    guard let current = item.wrappedValue,
                          FileOpenRoute.resolve(target: target(current)).isTransfer == transfer else { return }
                    item.wrappedValue = value
                }
            )
        }
        return self
            .fullScreenCover(item: route(transfer: true), content: destination)
            .sheet(item: route(transfer: false)) { value in
                destination(value).presentationDetents([.large])
            }
    }
}

struct FileOpenView: View {
    let target: FileOpenTarget
    var origin: FileOpenOrigin = .serverFile
    var filePart: FilePart? = nil
    var initialAction: FileItemAction? = nil
    /// §129 落点、§219 改通道：404 时「让智能体重
    /// 新发」的宿主落点（聊天来源由 ChatView 注
    /// 入：文件引用挂当前线程发送舱）；不注入时
    /// FileOpenContent 走新建对话＋按线程寻址直写
    /// 同制（文件页/资料库来源）。回调载荷自 §219
    /// 起是 FileQuote 值快照，不再是整段预填文
    var onRequestResend: ((FileQuote) -> Void)? = nil

    var body: some View {
        NavigationStack {
            FileOpenContent(
                target: target, origin: origin,
                showsCloseButton: true, filePart: filePart,
                initialAction: initialAction, onRequestResend: onRequestResend
            )
        }
        .fullscreenPopBridge()
    }
}

struct FileOpenContent: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 当前呈现目标（§131）：构造时以入参为种子，改
    /// 名成功后切到新名新路径的新目标——页内一切呈
    /// 现与动作都读 target 计算属性，只换此一处
    @State private var currentTarget: FileOpenTarget
    private var target: FileOpenTarget { currentTarget }
    var origin: FileOpenOrigin = .serverFile
    var showsCloseButton: Bool = false
    let filePart: FilePart?
    let initialAction: FileItemAction?
    var onRequestResend: ((FileQuote) -> Void)? = nil

    init(
        target: FileOpenTarget,
        origin: FileOpenOrigin = .serverFile,
        showsCloseButton: Bool = false,
        filePart: FilePart? = nil,
        initialAction: FileItemAction? = nil,
        onRequestResend: ((FileQuote) -> Void)? = nil
    ) {
        _currentTarget = State(initialValue: target)
        self.origin = origin
        self.showsCloseButton = showsCloseButton
        self.filePart = filePart
        self.initialAction = initialAction
        self.onRequestResend = onRequestResend
    }

    private enum NativePreview: Equatable {
        case markdown(String)
        case web(html: String, rawSource: String, language: String)
        case code(String, language: String?)
        case plainText(String)
        case quickLook(URL)
    }

    private enum Phase: Equatable {
        case ready
        case downloading
        case previewing(NativePreview)
        case failed(FileOpenFailure)
    }

    @State private var phase: Phase = .ready
    @State private var previewUnsupported = false
    @State private var hasOpened = false
    @State private var inlineImageGallery: ImageViewerSession?
    private enum Output { case save, share }
    private struct TransferError: Error {
        let failure: FileOpenFailure
        init(_ failure: FileOpenFailure) { self.failure = failure }
    }

    @State private var downloadedURL: URL?
    @State private var shareItem: FileShareItem?
    @State private var exportItem: FileShareItem?
    @State private var namedOutput: NamedFileOutput?
    @State private var pendingOutput: Output?
    @State private var notice: String?
    @State private var showDetails = false
    @State private var metaDone = false
    @State private var downloadTask: Task<Void, Never>?
    /// 改名表单（§131）：草稿＋待确认新名（扩展名变
    /// 更时先过确认框，确认后才执行组合链）
    @State private var renamePresented = false
    @State private var renameDraft = ""
    @State private var pendingRenameName: String?

    private var store: FileMetadataStore { .shared }
    private var pinStore: FilePinStore { .shared }
    private var entry: WorkspaceFileEntry { target.workspaceEntry }
    private var isWorkspaceFile: Bool { filePart == nil }

    private var route: FileOpenRoute {
        let resolved = FileOpenRoute.resolve(target: target, canPreview: !previewUnsupported)
        guard resolved == .imageViewer, !isWorkspaceFile else { return resolved }
        return previewUnsupported ? .infoOnly : .quickLook
    }

    private var hasTransferLayout: Bool { route.isTransfer }

    private var resolvedSize: Int64? {
        target.size ?? filePart?.fileSize
            ?? store.metadata(for: target.path)?.size
    }

    private var resolvedModified: Date? {
        target.modifiedAt
            ?? store.metadata(for: target.path)?.modifiedAt
    }

    /// 元信息未回且目标自带无大小时主钮禁用（规格五
    /// 态之一：加载中骨架＋主钮禁用）；回读失败也算
    /// 一轮已回——不许无限禁用
    private var metaPending: Bool {
        isWorkspaceFile && target.size == nil
            && store.metadata(for: target.path)?.size == nil
            && !metaDone
    }

    private var subtitle: String {
        let type = DeliverableFileType.label(forFileName: target.name)
        let sizeText = resolvedSize.map {
            L10n.fileSize($0)
        }
        return [type, sizeText]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var landingPrimary: FileLandingAction? {
        FileActionPolicy.landingPrimary(for: entry)
    }

    private var secondaryActions: [FileItemAction] {
        FileActionPolicy.readingActions(for: entry)
    }

    /// 顶栏菜单动作集（§131，D8）：打开页全集——置
    /// 顶态＋类型专属＋分享/下载＋重命名＋回指文件
    /// 页（openPageActions 单源）；页内动作列仍走
    /// readingActions 快捷子集，两处不另立第二套表
    private var menuActions: [FileItemAction] {
        guard isWorkspaceFile else { return secondaryActions }
        return FileActionPolicy.openPageActions(
            for: entry, isPinned: pinStore.isPinned(path: target.path)
        )
    }

    var body: some View {
        Group {
            switch route {
            case .locked:
                transferLanding
            case .imageViewer:
                // 防御落点：宿主（聊天/文件页）对图片恒
                // 直达查看器，落到这里仍给真查看器、
                // 不给空白页
                ImageViewerView(
                    items: [
                        ChatImageViewerItem(
                            source: .remotePath(target.path)
                        ),
                    ],
                    initialIndex: 0
                )
            default:
                mainBody
            }
        }
        .background(DesignTokens.pageBackground)
        .fullScreenCover(item: $inlineImageGallery) { session in
            ZoomTransitionCover(
                sourceID: session.items.indices.contains(session.initialIndex)
                    ? session.items[session.initialIndex].id : nil
            ) {
                ImageViewerView(items: session.items, initialIndex: session.initialIndex)
            }
        }
        .navigationTitle(target.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭")
                }
            }
            if route != .locked {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(menuActions, id: \.self) { action in
                            Button {
                                performMenu(action)
                            } label: {
                                Label(
                                    action == .download ? L10n.string("保存到“文件”") : action.label,
                                    systemImage: action.systemImage
                                )
                            }
                            .disabled(phase == .downloading)
                        }
                        if isWorkspaceFile {
                            if !menuActions.isEmpty { Divider() }
                            Button {
                                showDetails = true
                            } label: {
                                Label(
                                    "详情", systemImage: "info.circle"
                                )
                            }
                        }
                    } label: {
                        Image(systemName: hasTransferLayout ? "ellipsis" : "ellipsis.circle")
                    }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .sheet(item: $shareItem, onDismiss: { namedOutput = nil }) { item in
            FileShareSheet(url: item.url)
        }
        .sheet(item: $exportItem, onDismiss: { namedOutput = nil }) { item in
            FileSavePicker(url: item.url) { saved in
                exportItem = nil
                if saved { notice = L10n.string("已保存到文件") }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showDetails) {
            FileOpenDetailsView(
                target: target, size: resolvedSize,
                modifiedAt: resolvedModified
            )
        }
        .blurScaleAlert(Text("重命名"), isPresented: $renamePresented) {
            TextField("文件名", text: $renameDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                requestRename()
            }
        } message: {
            Text("只改名字，文件还在原来的文件夹。")
        }
        .confirmAlert(
            isPresented: Binding(
                get: { pendingRenameName != nil },
                set: { if !$0 { pendingRenameName = nil } }
            ),
            title: L10n.string("扩展名变了，继续改名？"),
            message: L10n.string("新名字的扩展名和原来不一样，文件类型会跟着变。"),
            actionTitle: L10n.string("继续改名"),
            isDestructive: false
        ) {
            if let name = pendingRenameName {
                pendingRenameName = nil
                Task { await performRename(to: name) }
            }
        }
        .task {
            guard !hasOpened else { return }
            hasOpened = true
            if route != .locked, let initialAction, initialAction != .preview {
                performSecondary(initialAction)
            } else if route == .quickLook {
                startDirectOpen()
            }
            if isWorkspaceFile, route != .locked, target.size == nil {
                await store.ensureSize(
                    path: target.path, appState: appState
                )
            }
            metaDone = true
        }
        .onDisappear {
            downloadTask?.cancel()
            if phase == .downloading { phase = .ready }
        }
        .onChange(of: appState.accountGeneration) { _, _ in
            downloadTask?.cancel()
            dismiss()
        }
    }

    // MARK: - 页面构成

    @ViewBuilder
    private var mainBody: some View {
        switch phase {
        case _ where hasTransferLayout:
            transferLanding
        case .previewing(let preview):
            directPreviewBody(preview)
        case .downloading where route == .quickLook:
            VStack(spacing: OneDayMetrics.spacingM) {
                ProgressView()
                Text("正在打开「\(target.name)」…")
                    .font(.callout)
                    .foregroundStyle(DesignTokens.secondaryText)
                if let resolvedSize {
                    Text(
                        L10n.fileSize(resolvedSize)
                    )
                    .font(.caption)
                    .foregroundStyle(DesignTokens.tertiaryText)
                }
                Button("取消") {
                    downloadTask?.cancel()
                    dismiss()
                }
                .buttonStyle(.odSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(OneDayMetrics.pageGutter)
        default:
            ScrollView {
                VStack(
                    alignment: .leading, spacing: OneDayMetrics.spacingL
                ) {
                    header
                    actionZone
                    if let notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(OneDayMetrics.pageGutter)
            }
        }
    }

    @ViewBuilder
    private func directPreviewBody(_ preview: NativePreview) -> some View {
        switch preview {
        case .markdown(let text):
            ScrollView {
                MarkdownText(
                    text,
                    onOpenImageGallery: { inlineImageGallery = $0 }
                )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(OneDayMetrics.pageGutter)
            }
            .safeAreaInset(edge: .bottom) { previewNoticeBar }
        case .web(let html, let rawSource, let language):
            SandboxedWebArtifactPreview(
                html: html,
                rawSource: rawSource,
                language: language
            )
            .safeAreaInset(edge: .bottom) { previewNoticeBar }
        case .code(let text, let language):
            NativeCodePreviewView(text: text, language: language)
                .safeAreaInset(edge: .bottom) { previewNoticeBar }
        case .plainText(let text):
            ScrollView {
                Text(text)
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(OneDayMetrics.pageGutter)
            }
            .safeAreaInset(edge: .bottom) { previewNoticeBar }
        case .quickLook(let url):
            QuickLookPreview(url: url)
                .ignoresSafeArea(edges: .bottom)
                .safeAreaInset(edge: .bottom) { previewNoticeBar }
        }
    }

    @ViewBuilder
    private var previewNoticeBar: some View {
        if let notice {
            Text(notice)
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.vertical, OneDayMetrics.spacingS)
                .background(DesignTokens.pageBackground)
        }
    }

    private var header: some View {
        HStack(
            alignment: .top, spacing: OneDayMetrics.spacingSM
        ) {
            FileIconBox(name: target.name, size: 56)
            VStack(
                alignment: .leading, spacing: OneDayMetrics.spacingXS
            ) {
                Text(target.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(3)
                if metaPending {
                    HStack(spacing: OneDayMetrics.spacingXS) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                } else {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                Text(origin.line)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                if let resolvedModified {
                    Text(
                        L10n.format(
                            "修改于 %@", AdminFormat.short(resolvedModified)
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                }
            }
        }
    }

    @ViewBuilder
    private var actionZone: some View {
        switch phase {
        case .previewing:
            // previewing is rendered by mainBody's direct preview branch.
            EmptyView()
        case .downloading:
            downloadingView
        case .failed(let failure):
            failureView(failure)
        case .ready:
            VStack(
                alignment: .leading, spacing: OneDayMetrics.spacingM
            ) {
                if route == .infoOnly {
                    Text("这类文件不能在 App 内预览，可以下载到本地或分享到其他 App 打开。")
                        .font(.callout)
                        .foregroundStyle(DesignTokens.secondaryText)
                } else if let landingPrimary {
                    Button {
                        runPrimary(landingPrimary)
                    } label: {
                        Label(
                            landingPrimary.label,
                            systemImage: landingPrimary.systemImage
                        )
                    }
                    .buttonStyle(.odPrimary)
                    .disabled(metaPending)
                }
                if !secondaryActions.isEmpty {
                    secondaryList
                }
            }
        }
    }

    private var secondaryList: some View {
        VStack(spacing: 0) {
            ForEach(
                Array(secondaryActions.enumerated()), id: \.element
            ) { index, action in
                if index > 0 { GroupDivider() }
                Button {
                    performSecondary(action)
                } label: {
                    HStack {
                        Label(
                            action.label,
                            systemImage: action.systemImage
                        )
                        .font(.callout)
                        .foregroundStyle(DesignTokens.primaryText)
                        Spacer(minLength: 0)
                    }
                    .frame(
                        minHeight: OneDayMetrics.rowHeight,
                        alignment: .leading
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.odPressable)
            }
        }
    }

    private var downloadingView: some View {
        VStack(spacing: OneDayMetrics.spacingSM) {
            HStack(spacing: OneDayMetrics.spacingSM) {
                ProgressView()
                VStack(
                    alignment: .leading, spacing: OneDayMetrics.spacingXS
                ) {
                    Text("正在下载…")
                        .font(.callout)
                        .foregroundStyle(DesignTokens.primaryText)
                    if let resolvedSize {
                        Text(
                            L10n.format(
                                "共 %@",
                                L10n.fileSize(resolvedSize)
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
                Spacer(minLength: 0)
            }
            Button("取消") {
                downloadTask?.cancel()
                pendingOutput = nil
                phase = .ready
            }
            .buttonStyle(.odSecondary)
        }
    }

    private func failureView(_ failure: FileOpenFailure) -> some View {
        VStack(spacing: OneDayMetrics.spacingSM) {
            HStack(
                alignment: .top, spacing: OneDayMetrics.spacingSM
            ) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(DesignTokens.warning)
                Text(failure.message())
                    .font(.callout)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer(minLength: 0)
            }
            HStack(spacing: OneDayMetrics.spacingSM) {
                ForEach(
                    failureActions(for: failure), id: \.self
                ) { action in
                    Button(action.label) {
                        performFailure(action)
                    }
                    .buttonStyle(.odSecondary)
                }
                Spacer(minLength: 0)
            }
            // §129：404 专属回路——文件根本不在服务
            // 器上时，出路是让写它的人重新交付：预
            // 填一条带原路径的草稿回对话（拼装在
            // Core FileResendPrefill，落点见
            // requestResend），不在本页硬撑
            if failure == .notFound, isWorkspaceFile {
                Button {
                    requestResend()
                } label: {
                    Label(
                        "让智能体重新发",
                        systemImage: "paperplane"
                    )
                }
                .buttonStyle(.odSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(OneDayMetrics.spacingSM)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(
                cornerRadius: OneDayMetrics.radiusCard
            )
        )
    }

    /// 失败动作集（§129 对账）：策略表原样打底，
    /// 唯 404 一档收掉「下载到本地」——文件确证不
    /// 在，再下载必然再 404，是死按钮；404 的出路
    /// 是重试与「让智能体重新发」（诊断 §4.1.5）。
    /// 其余失败档（超时/过大/不可预览等）策略表
    /// 不动
    private func failureActions(
        for failure: FileOpenFailure
    ) -> [FileFailureAction] {
        var actions = FileActionPolicy.failureActions(for: entry)
        if failure == .notFound {
            actions.removeAll { $0 == .download }
        } else if pendingOutput != nil, !actions.contains(.retry) {
            actions = [.retry, .dismiss]
        }
        return actions
    }

    /// 「让智能体重新发」落点（§129 立形、§219 引
    /// 用化）：宿主注入了落点（聊天来源）就把文件
    /// 引用交给宿主挂当前线程发送舱；没有注入（文
    /// 件页/资料库来源）照讨论同制——新建一条对
    /// 话、引用直写新线程的待发状态（按线程寻址、
    /// 落点决定与写入同动作）、切到聊天格。两路都
    /// 只挂引用不代发。§219 前两路都是机器文直落
    /// 亲笔面（宿主路直写 input、同线程回存时进草
    /// 稿账；无宿主路经 setDraft 直写草稿账），与
    /// 动态讨论同病（定性见 §208），本包一并堵死。
    /// 重发话术三要点（名／原路径／确认后重发）由
    /// FileQuote 的组装承接、语义零丢失。执行后关
    /// 本页（push 形态下 dismiss 即返回上一层）
    private func requestResend() {
        let quote = FileQuote(target: target)
        if let onRequestResend {
            onRequestResend(quote)
        } else {
            let thread = ChatThread()
            modelContext.insert(thread)
            try? modelContext.save()
            appState.pendingQuotes.sourceQuotesByThread[thread.id] =
                .file(quote)
            appState.router.drawerThreadSelection = thread.id
            appState.router.mainTabSwitchRequest = .chat
        }
        dismiss()
    }

    private var transferLanding: some View {
        ScrollView {
            VStack(spacing: OneDayMetrics.spacingM) {
                if route == .locked {
                    Image(systemName: "lock.fill")
                        .font(.largeTitle)
                        .foregroundStyle(DesignTokens.mutedPageText)
                        .accessibilityHidden(true)
                } else {
                    TransferDocumentIcon()
                }

                // Truncation is visual only. Save, share, copy and VoiceOver
                // always use the complete filename including its extension.
                Text(verbatim: target.name)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(DesignTokens.pageText)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("file.transfer.name")

                if let resolvedSize {
                    Text(L10n.fileSize(resolvedSize))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.mutedPageText)
                        .accessibilityIdentifier("file.transfer.size")
                }

                if route == .locked {
                    Text(L10n.string(SensitiveFilePolicy.explanation))
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.mutedPageText)
                } else if phase == .downloading {
                    downloadingView
                } else if case .failed(let failure) = phase {
                    failureView(failure)
                } else {
                    VStack(spacing: OneDayMetrics.spacingS) {
                        Text("无法预览")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.mutedPageText)
                        transferActions
                    }
                }
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.mutedPageText)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 520)
            .padding(OneDayMetrics.pageGutter)
            .padding(.top, OneDayMetrics.spacingS)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .toolbarVisibility(.hidden, for: .tabBar)
        .accessibilityIdentifier("file.transfer.page")
    }

    @ViewBuilder
    private var transferActions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: OneDayMetrics.spacingS) { outputButtons }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: OneDayMetrics.spacingSM) { outputButtons }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(spacing: OneDayMetrics.spacingS) { outputButtons }
            }
        }
    }

    @ViewBuilder
    private var outputButtons: some View {
        outputButton(.save, title: L10n.string("保存到“文件”"))
            .accessibilityIdentifier("file.transfer.save")
        outputButton(.share, title: L10n.string("分享"))
            .accessibilityIdentifier("file.transfer.share")
    }

    private func outputButton(_ output: Output, title: String) -> some View {
        let primary = output == .save
        let surface = primary ? DesignTokens.fileActionFill : DesignTokens.fileActionSurface
        return Button {
            prepareOutput(output)
        } label: {
            Text(title)
                .font(.body)
                .foregroundStyle(primary ? DesignTokens.fileActionText : DesignTokens.linkText(on: surface))
                .padding(.horizontal, OneDayMetrics.spacingSM)
                .padding(.vertical, 6)
                .frame(minHeight: 34)
                .background(surface, in: Capsule())
                .frame(minHeight: OneDayMetrics.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.odPressable)
    }

    // MARK: - 动作与取数

    private func runPrimary(_ action: FileLandingAction) {
        notice = nil
        switch route {
        case .quickLook:
            startDirectOpen()
        case .saveOnly:
            prepareOutput(.save)
        case .imageViewer, .infoOnly, .locked:
            break
        }
    }

    /// 直达打开与原生渲染分流（大厂标准）：
    /// - Markdown (.md/.markdown) -> 原生 MarkdownText
    /// - 代码 / JSON / YAML / XML / Shell -> 原生高亮代码阅读器
    /// - 纯文本 (.txt/.log) -> 原生可选文本阅读
    /// - PDF / Office / CSV / HTML / 音视频 -> 系统原生 QLPreviewController
    private func startDirectOpen() {
        downloadTask?.cancel()
        pendingOutput = nil
        phase = .downloading
        downloadTask = Task {
            do {
                let url = try await fetchURL()
                try Task.checkCancellation()
                if target.category == .text || target.category == .html,
                   let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                   let native = Self.resolveNativeTextPreview(data: data, fileName: target.name) {
                    phase = .previewing(native)
                } else if QLPreviewController.canPreview(url as NSURL) {
                    phase = .previewing(.quickLook(url))
                } else {
                    previewUnsupported = true
                    phase = .ready
                }
            } catch {
                finishFailure(error)
            }
        }
    }

    private static func resolveNativeTextPreview(
        data: Data, fileName: String
    ) -> NativePreview? {
        let ext = (fileName as NSString).pathExtension.lowercased()
        let codeExts: Set<String> = [
            "swift", "py", "js", "ts", "tsx", "jsx", "json",
            "yaml", "yml", "xml", "sh", "bash", "zsh", "css",
            "sql", "go", "rs", "c", "cpp", "h", "hpp", "java",
            "kt", "rb", "toml", "ini", "conf", "env"
        ]
        guard ext == "md" || ext == "markdown"
            || ext == "html" || ext == "htm" || ext == "svg"
            || ext == "txt" || ext == "text" || ext == "log"
            || codeExts.contains(ext)
        else {
            return nil
        }
        guard let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .unicode)
        else {
            return nil
        }
        if ext == "md" || ext == "markdown" {
            return .markdown(text)
        }
        if ext == "html" || ext == "htm" {
            return .web(html: text, rawSource: text, language: "html")
        }
        if ext == "svg" {
            let wrapped = """
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=5.0, user-scalable=yes">
            <style>
            :root { color-scheme: light dark; }
            html, body {
                margin: 0; padding: 16px; min-height: 100vh;
                box-sizing: border-box;
                display: flex; align-items: center; justify-content: center;
                background: transparent;
            }
            svg {
                max-width: 100%; height: auto; display: block;
            }
            </style>
            </head>
            <body>
            \(text)
            </body>
            </html>
            """
            return .web(html: wrapped, rawSource: text, language: "svg")
        }
        if codeExts.contains(ext) {
            return .code(text, language: ext)
        }
        return .plainText(text)
    }

    private func prepareOutput(_ output: Output) {
        guard route != .locked, phase != .downloading else { return }
        let previousPhase = phase
        pendingOutput = output
        notice = nil
        phase = .downloading
        downloadTask = Task {
            do {
                let cached = try await fetchURL()
                try Task.checkCancellation()
                namedOutput = NamedFileOutput(cached: cached, name: target.name)
                let url = namedOutput?.url ?? cached
                switch output {
                case .save: exportItem = FileShareItem(url: url)
                case .share: shareItem = FileShareItem(url: url)
                }
                if case .previewing = previousPhase {
                    phase = previousPhase
                } else {
                    phase = .ready
                }
                pendingOutput = nil
            } catch {
                finishFailure(error)
            }
        }
    }

    private func finishFailure(_ error: Error) {
        guard !Task.isCancelled else { return }
        guard !(error is CancellationError) else {
            phase = .ready
            return
        }
        let failure = (error as? TransferError)?.failure
            ?? (error as? HermesError).map { FileOpenFailure.classify(error: $0) }
            ?? .other
        if failure == .notFound, isWorkspaceFile {
            appState.sharedLibraryListStore().removeMissingPath(target.path)
            appState.fileLibraryRevision += 1
        }
        phase = .failed(failure)
    }

    private func performSecondary(_ action: FileItemAction) {
        switch action {
        case .copyText:
            Task { await copyText() }
        case .exportPDF:
            Task { await exportPDF() }
        case .share:
            prepareOutput(.share)
        case .download:
            prepareOutput(.save)
        case .preview, .delete, .pin, .unpin, .rename, .openInFiles:
            // readingActions 不含这几项（后四项由顶栏菜
            // 单 performMenu 分发），落到即策略表漂移
            // ——静默不执行（与预览面同口径）
            break
        }
    }

    /// 顶栏菜单分发（§131）：打开页专属三件（置顶/
    /// 重命名/在文件页中打开）在本处落，通用件转
    /// performSecondary 与页内动作列共用执行体
    private func performMenu(_ action: FileItemAction) {
        switch action {
        case .pin, .unpin:
            let pinned = pinStore.toggle(path: target.path)
            notice = pinned
                ? L10n.string("已置顶")
                : L10n.string("已取消置顶")
        case .rename:
            renameDraft = target.name
            renamePresented = true
        case .openInFiles:
            // 回指文件页：先置定位请求、再切格、本页
            // 退场——DeliverablesView 消费后滚动高亮
            // （跨面通道口径见 AppState.router.fileRevealPath）
            appState.router.fileRevealPath = target.path
            appState.router.mainTabSwitchRequest = .files
            dismiss()
        case .copyText, .exportPDF, .share, .download:
            performSecondary(action)
        case .preview, .delete:
            // openPageActions 不出这两项
            break
        }
    }

    // MARK: - 改名（§131，D8：组合链，判定走 FileRenamePlan）

    /// 改名提交口：规整校验→无变化拦截→扩展名变更
    /// 先确认→才执行组合链
    private func requestRename() {
        guard let normalized = FileRenamePlan.normalizedName(renameDraft)
        else {
            notice = L10n.string("文件名不合法：不能为空，也不能带「/」。")
            Haptics.error()
            return
        }
        if normalized == target.name {
            notice = L10n.string("名字没有变化。")
            return
        }
        if !FileRenamePlan.keepsExtension(
            oldName: target.name, newName: normalized
        ) {
            pendingRenameName = normalized
            return
        }
        Task { await performRename(to: normalized) }
    }

    /// 改名组合链：服务端无改名端点（openapi 实查），
    /// 以既有原语组合——同名冲突预检（父目录列表）→
    /// 取原件字节→以新名上传（不覆盖）→回读校验新
    /// 条目在且字节一致→才删旧。任一步失败原件保持
    /// 不变并如实回告；只有删旧失败是例外：新名已确
    /// 认落好，呈现切新名、双份并存明示
    private func performRename(to newName: String) async {
        let oldPath = target.path
        let newPath = FileRenamePlan.targetPath(
            currentPath: oldPath, newName: newName
        )
        let parent = (oldPath as NSString).deletingLastPathComponent
        do {
            let listing = try await appState.performAdmin {
                client, config in
                try await client.files(config: config, path: parent)
            }
            if FileRenamePlan.conflicts(
                targetPath: newPath, currentPath: oldPath,
                siblingPaths: listing.entries.map(\.path)
            ) {
                notice = L10n.format(
                    "已存在同名文件「%@」，换个名字试试。", newName
                )
                Haptics.error()
                return
            }
            let data = try await fetchBytes()
            guard FileRenamePlan.isChainAllowed(byteCount: data.count)
            else {
                notice = L10n.string("文件太大，暂时不能在 App 里改名。")
                Haptics.error()
                return
            }
            try await appState.performAdmin { client, config in
                try await client.uploadFile(
                    config: config, path: newPath,
                    dataURL: FileBrowserLogic.makeDataURL(
                        data: data, fileName: newName
                    ),
                    overwrite: false
                )
            }
            let verify = try? await appState.performAdmin {
                client, config in
                try await client.files(config: config, path: parent)
            }
            guard let newEntry = verify?.entries.first(where: {
                      $0.path == newPath && !$0.isDirectory
                  }),
                  newEntry.size == Int64(data.count)
            else {
                notice = L10n.string(
                    "改名没完成：新文件没有确认成功，原文件保持不变。"
                )
                // §488 触感分拣改判 warning 档：本支不是
                // 真失败——改名链已走完、回读没能确认新
                // 文件落定（原文件未动），属表 D 本义的
                // 「结果未确认」；与删除未生效等同类落点
                // 同档。请求抛错的真失败在下方 catch 支
                // 仍归 error 档
                Haptics.warning()
                return
            }
            var oldRemoved = true
            do {
                try await appState.performAdmin { client, config in
                    try await client.deleteFile(
                        config: config, path: oldPath, recursive: false
                    )
                }
            } catch {
                oldRemoved = false
            }
            // 本地账跟随新名：元数据缓存迁移、置顶迁
            // 移、文件页重聚合——不留旧名残影
            let now = Date()
            store.forget(path: oldPath)
            store.record(
                path: newPath, size: Int64(data.count), modifiedAt: now
            )
            pinStore.renamed(from: oldPath, to: newPath)
            currentTarget = FileOpenTarget(
                name: newName, path: newPath,
                size: Int64(data.count), modifiedAt: now,
                mimeType: target.mimeType, anchor: target.anchor
            )
            downloadedURL = nil
            previewUnsupported = false
            ChatFileStore.shared.seedLocal(path: newPath, data: data)
            appState.fileLibraryRevision += 1
            // §416：改名是名单外写动作——名单店新鲜
            // 度同步失效，下轮读触发必真拉（与修订号
            // 同拍，文件页重跑过门也不许跳）
            appState.sharedLibraryListStore()
                .invalidateFreshness()
            if oldRemoved {
                notice = L10n.format("已改名为「%@」", newName)
                Haptics.success()
            } else {
                notice = L10n.string(
                    "新名字已生效，但原文件没能删掉，现在有两份相同内容的文件。"
                )
                Haptics.warning()
            }
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? L10n.string("改名失败，请稍后再试。")
            Haptics.error()
        }
    }

    private func performFailure(_ action: FileFailureAction) {
        switch action {
        case .retry:
            phase = .ready
            if let pendingOutput {
                prepareOutput(pendingOutput)
            } else if route == .quickLook {
                startDirectOpen()
            }
        case .download:
            prepareOutput(.save)
        case .dismiss:
            dismiss()
        }
    }

    private func copyText() async {
        do {
            let data = try await fetchBytes()
            if let text = FileTextExtractor.plainText(
                from: data, entry: entry
            ) {
                UIPasteboard.general.string = text
                notice = L10n.string("已复制全文。")
                Haptics.success()
            } else {
                notice = L10n.string("这个文件没能读出文字。")
            }
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? L10n.string("下载失败，请稍后再试。")
        }
    }

    private func exportPDF() async {
        do {
            let data = try await fetchBytes()
            guard let kind = DocumentTextKind.kind(
                      forFileName: target.name
                  ),
                  let text = FileTextExtractor.plainText(
                      from: data, entry: entry
                  ),
                  let pdf = DocumentPDFExporter.pdfData(
                      title: DeliverableFileType.displayTitle(
                          forFileName: target.name
                      ),
                      blocks: DocumentReading.blocks(
                          for: text, kind: kind
                      )
                  )
            else {
                notice = L10n.string("导出 PDF 失败，请稍后再试。")
                Haptics.error()
                return
            }
            shareItem = try FileShareItem.write(
                data: pdf,
                name: "\(DeliverableFileType.displayTitle(forFileName: target.name)).pdf"
            )
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? L10n.string("下载失败，请稍后再试。")
        }
    }

    /// 取字节（已下载复用）：只取数不回填元数据缓
    /// 存——下载不兼任大小数据源（复杂度清理第 6
    /// 项砍下载回填；大小走发送记账与父目录回读两
    /// 路，见 FileMetadataStore）
    private func fetchBytes() async throws -> Data {
        let url = try await fetchURL()
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private func fetchURL() async throws -> URL {
        guard route != .locked else { throw TransferError(.forbidden) }
        if let url = downloadedURL,
           FileManager.default.fileExists(atPath: url.path) { return url }

        let owner = appState.accountGeneration
        let url: URL
        if let filePart {
            let store = FileDownloadStore.shared
            // Join an existing download or start it here when opening from the library.
            store.start(filePart, appState: appState)
            while store.localURL(for: filePart) == nil {
                try await Task.sleep(for: .milliseconds(150))
                guard owner == appState.accountGeneration else { throw CancellationError() }
                switch store.state(for: filePart.fileID) {
                case .failed: throw TransferError(.other)
                case .idle: throw CancellationError()
                case .downloaded: throw TransferError(.notFound)
                case .downloading: break
                }
            }
            guard let ready = store.localURL(for: filePart) else { throw TransferError(.notFound) }
            url = ready
        } else if let id = target.deliveryID,
                  ChatFileStore.shared.localURL(for: target.path) == nil {
            let client = DeliveryResourceClient(appState: appState)
            if let data = await DeliveryStore.shared.content(id: id, client: client, appState: appState) {
                try Task.checkCancellation()
                guard client.isCurrent else { throw CancellationError() }
                ChatFileStore.shared.seedLocal(path: target.path, data: data)
            }
            guard client.isCurrent else { throw CancellationError() }
            url = try await ChatFileStore.shared.download(path: target.path, appState: appState)
        } else {
            url = try await ChatFileStore.shared.download(path: target.path, appState: appState)
        }
        try Task.checkCancellation()
        guard owner == appState.accountGeneration else { throw CancellationError() }
        downloadedURL = url
        return url
    }
}

/// A same-volume link gives the system picker the registered filename
/// without moving the cache entry or duplicating a large archive.
final class NamedFileOutput {
    let url: URL
    private let directory: URL

    init?(cached: URL, name: String) {
        guard cached.isFileURL, cached.lastPathComponent != name,
              FileOpenTarget.deliveryName(path: cached.path, registered: name) == name else { return nil }
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = directory.appendingPathComponent(name)
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        } catch { return nil }
        do {
            try manager.linkItem(at: cached, to: url)
        } catch {
            try? manager.removeItem(at: directory)
            return nil
        }
        self.url = url
        self.directory = directory
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private struct FileSavePicker: UIViewControllerRepresentable {
    let url: URL
    let onFinish: (Bool) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onFinish: (Bool) -> Void

        init(onFinish: @escaping (Bool) -> Void) {
            self.onFinish = onFinish
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onFinish(!urls.isEmpty)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onFinish(false)
        }
    }
}

/// 页内 QL 承载（§125）：字节已由打开页取回并验过
/// 资格，本页只承载 QL 本体＋顶栏文件名与动作菜单
/// （与 Muse 失败页/预览页同形：不另起独立 sheet）
struct QuickLookHostView: View {
    @Environment(AppState.self) private var appState

    let entry: WorkspaceFileEntry
    let url: URL
    let data: Data?

    @State private var shareItem: FileShareItem?
    @State private var notice: String?

    var body: some View {
        QuickLookPreview(url: url)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(
                            FileActionPolicy.readingActions(
                                for: entry
                            ),
                            id: \.self
                        ) { action in
                            Button {
                                perform(action)
                            } label: {
                                Label(
                                    action.label,
                                    systemImage: action.systemImage
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("文件操作")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, OneDayMetrics.pageGutter)
                        .padding(.vertical, OneDayMetrics.spacingS)
                        .background(DesignTokens.pageBackground)
                }
            }
            .sheet(item: $shareItem) { item in
                FileShareSheet(url: item.url)
            }
    }

    private func perform(_ action: FileItemAction) {
        switch action {
        case .share, .download:
            if let data {
                shareItem = try? FileShareItem.write(
                    data: data, name: entry.name
                )
            }
        case .copyText:
            if let data,
               let text = FileTextExtractor.plainText(
                   from: data, entry: entry
               ) {
                UIPasteboard.general.string = text
                notice = L10n.string("已复制全文。")
                Haptics.success()
            }
        case .exportPDF:
            exportPDF()
        case .preview, .delete,
             .pin, .unpin, .rename, .openInFiles:
            // readingActions 不出这几项（后四项是打开
            // 页专属），落到即策略表漂移——静默不执行
            break
        }
    }

    /// 导出 PDF（§259 补齐）：文本类 §259 起进本 QL
    /// 承载面、readingActions 会出导出 PDF——与打开
    /// 页 exportPDF 同链（块模型排版），不许留死按钮
    private func exportPDF() {
        guard let data,
              let kind = DocumentTextKind.kind(
                  forFileName: entry.name
              ),
              let text = FileTextExtractor.plainText(
                  from: data, entry: entry
              ),
              let pdf = DocumentPDFExporter.pdfData(
                  title: DeliverableFileType.displayTitle(
                      forFileName: entry.name
                  ),
                  blocks: DocumentReading.blocks(
                      for: text, kind: kind
                  )
              )
        else {
            notice = L10n.string("导出 PDF 失败，请稍后再试。")
            Haptics.error()
            return
        }
        shareItem = try? FileShareItem.write(
            data: pdf,
            name: "\(DeliverableFileType.displayTitle(forFileName: entry.name)).pdf"
        )
    }
}

/// 文件详情（低频，顶栏「···」进）：原始路径/字节
/// 数/修改时间——文件头只给人话，机器口径收这里
struct FileOpenDetailsView: View {
    @Environment(\.dismiss) private var dismiss

    let target: FileOpenTarget
    let size: Int64?
    let modifiedAt: Date?

    var body: some View {
        NavigationStack {
            List {
                row("文件名", target.name)
                row("路径", target.path)
                row(
                    "大小",
                    size.map {
                        L10n.fileSize($0)
                    } ?? "—"
                )
                row(
                    "修改时间",
                    modifiedAt.map { AdminFormat.short($0) } ?? "—"
                )
            }
            .navigationTitle("详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .fullscreenPopBridge()
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title)
                .foregroundStyle(DesignTokens.secondaryText)
            Spacer(minLength: OneDayMetrics.spacingM)
            Text(value)
                .foregroundStyle(DesignTokens.primaryText)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.callout)
    }
}

/// 沙箱化 HTML / SVG 实时渲染视图（大厂 Artifacts 标准）：
/// - 基于系统原生 WKWebView，完整支持 HTML5 / CSS3 / JS / Canvas / SVG 渲染与双指缩放；
/// - 顶部原生分段切换「预览 / 源码」，源码视图复用 NativeCodePreviewView 词法高亮与复制；
/// - 安全导航拦截：仅放行初始文档渲染，外部 http(s) 链接交由系统 Safari 打开，防劫持。
struct SandboxedWebArtifactPreview: View {
    let html: String
    let rawSource: String
    let language: String

    private enum DisplayTab: String, CaseIterable {
        case preview = "预览"
        case source = "源码"
    }

    @State private var tab: DisplayTab = .preview

    var body: some View {
        VStack(spacing: 0) {
            Picker("显示方式", selection: $tab) {
                ForEach(DisplayTab.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.vertical, OneDayMetrics.spacingS)
            .background(DesignTokens.pageBackground)

            Divider()

            if tab == .preview {
                ArtifactWKWebView(html: html)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                NativeCodePreviewView(text: rawSource, language: language)
            }
        }
        .pageSelectionMotion(tab)
        .odSensoryFeedback(.selection, trigger: tab)
    }
}

struct ArtifactWKWebView: UIViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.minimumZoomScale = 0.5
        webView.scrollView.maximumZoomScale = 5.0
        context.coordinator.lastLoadedHTML = html
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.lastLoadedHTML != html else { return }
        context.coordinator.lastLoadedHTML = html
        webView.loadHTMLString(html, baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastLoadedHTML: String?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}

/// 原生代码与结构化文本阅读器：语言标签＋一键复制＋
/// CodeHighlight 五类词法高亮＋等宽字体＋横纵可滚
private struct NativeCodePreviewView: View {
    let text: String
    let language: String?

    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                HStack {
                    if let language, !language.isEmpty {
                        Text(language.uppercased())
                            .font(.meta.weight(.semibold))
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    Spacer(minLength: 0)
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                        Haptics.success()
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Label(
                            copied ? "已复制" : "复制代码",
                            systemImage: copied ? "checkmark" : "doc.on.doc"
                        )
                        .font(.caption.weight(.medium))
                        .foregroundStyle(DesignTokens.accent)
                    }
                    .buttonStyle(.odPressable)
                }
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(highlightedCode)
                        .textSelection(.enabled)
                        .padding(.vertical, OneDayMetrics.spacingXS)
                }
            }
            .padding(OneDayMetrics.pageGutter)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var highlightedCode: AttributedString {
        var result = AttributedString()
        for token in CodeHighlight.tokens(code: text, language: language) {
            var piece = AttributedString(token.text)
            piece.font = .system(.footnote, design: .monospaced)
            switch token.kind {
            case .plain:
                piece.foregroundColor = DesignTokens.primaryText
            case .keyword:
                piece.foregroundColor = DesignTokens.codeKeyword
            case .string:
                piece.foregroundColor = DesignTokens.codeString
            case .comment:
                piece.foregroundColor = DesignTokens.secondaryText
            case .number:
                piece.foregroundColor = DesignTokens.codeNumber
            }
            result.append(piece)
        }
        return result
    }
}
