import ImageIO
import OneDayCore
import OneDayDesign
import SwiftUI

/// 大厂标准后台图片降采样 + 预解码 + 内存缓存管线：
/// 1. `CGImageSourceCreateThumbnailAtIndex` 按目标像素降采样，避免大图主线程爆内存；
/// 2. 后台线程调用 `preparingForDisplay()` 完成像素解压缩，消除滚动首帧掉帧；
/// 3. `NSCache` 缓存解码后位图，同步命中即渲染、零闪烁。
final class AsyncImageDecoder: @unchecked Sendable {
    static let shared = AsyncImageDecoder()

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 120
        c.totalCostLimit = 80 * 1024 * 1024
        return c
    }()

    private init() {}

    func cachedImage(forKey key: String, maxPixelSize: Int) -> UIImage? {
        cache.object(forKey: "\(key)#\(maxPixelSize)" as NSString)
    }

    func decode(data: Data, cacheKey: String, maxPixelSize: Int) async -> UIImage? {
        let fullKey = "\(cacheKey)#\(maxPixelSize)" as NSString
        if let hit = cache.object(forKey: fullKey) {
            return hit
        }
        let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
            Self.downsampleAndPrepare(data: data, maxPixelSize: maxPixelSize)
        }.value
        if let decoded {
            let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
            cache.setObject(decoded, forKey: fullKey, cost: max(cost, 1))
        }
        return decoded
    }

    private static func downsampleAndPrepare(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)?.preparingForDisplay()
        }
        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, downsampleOptions as CFDictionary
        ) else {
            return UIImage(data: data)?.preparingForDisplay()
        }
        let image = UIImage(cgImage: cgImage)
        return image.preparingForDisplay() ?? image
    }
}

/// 通用后台异步降采样填充图视图：
/// 同步命中缓存时首帧直出，未命中时后台降采样预解码，杜绝 body 内主线程 `UIImage(data:)`。
struct AsyncDecodedImageFillView: View {
    let data: Data
    let cacheKey: String
    let maxPixelSize: Int

    @State private var decoded: UIImage?

    var body: some View {
        let resolved = decoded
            ?? AsyncImageDecoder.shared.cachedImage(forKey: cacheKey, maxPixelSize: maxPixelSize)
        Group {
            if let resolved {
                Image(uiImage: resolved)
                    .resizable()
                    .scaledToFill()
            } else {
                DesignTokens.cardSurface
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: cacheKey) {
            guard decoded == nil else { return }
            if let hit = AsyncImageDecoder.shared.cachedImage(forKey: cacheKey, maxPixelSize: maxPixelSize) {
                decoded = hit
                return
            }
            decoded = await AsyncImageDecoder.shared.decode(
                data: data, cacheKey: cacheKey, maxPixelSize: maxPixelSize
            )
        }
    }
}

/// Catalog parts use authenticated tickets. Messages with a verified
/// workspace path reuse the same image and file views as ordinary attachments.
struct AssistantDeliveryItem: View {
    @Environment(AppState.self) private var appState

    let id: String
    let onOpenImage: (BridgeDelivery) -> Void
    let onOpenFile: (BridgeDelivery) -> Void
    /// Catalog (SHA-id) cards download through
    /// FileDownloadStore; once on disk, preview hands
    /// the local URL to the host's QuickLook (same
    ///落点 as structured file parts). Nil退分享表.
    var onPreviewFile: ((URL, String) -> Void)? = nil

    /// 显示可读的文件路径。文件标识不可用时显示原因，行高测量共用同一文案。
    nonisolated static func notFoundText(for id: String) -> String {
        if BridgeDelivery.isValidID(id) {
            return L10n.string("此历史附件暂不可用")
        }
        if BridgeDelivery.isCatalogSHAID(id) {
            return L10n.string("附件已不在服务器上")
        }
        return id
    }

    private var client: DeliveryResourceClient { DeliveryResourceClient(appState: appState) }

    var body: some View {
        Group {
            switch DeliveryStore.shared.metaResult(for: id) {
            case .loaded(let meta):
                loadedBody(meta)
            case .notFound:
                Text(Self.notFoundText(for: id))
                    .font(.callout)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .failed(let message):
                Button {
                    Task {
                        await DeliveryStore.shared.retryMeta(
                            id: id, client: client, appState: appState
                        )
                    }
                } label: {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: FrameworkIcon.actionGlyphSize))
                            .foregroundStyle(DesignTokens.warning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.string("附件加载失败"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(DesignTokens.primaryText)
                                .lineLimit(1)
                            Text("\(message) · 点按重试")
                                .font(.caption)
                                .foregroundStyle(DesignTokens.secondaryText)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .semibold))
                            .foregroundStyle(DesignTokens.accent)
                    }
                    .padding(.horizontal, OneDayMetrics.spacingSM)
                    .frame(maxWidth: 280, minHeight: 64, maxHeight: 64, alignment: .leading)
                    .background(
                        DesignTokens.cardSurface,
                        in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard)
                    )
                }
                .buttonStyle(.odPressable)
            case nil:
                HStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView()
                    Text(L10n.string("正在加载附件…"))
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, OneDayMetrics.spacingSM)
                .frame(maxWidth: 240, minHeight: 64, maxHeight: 64, alignment: .leading)
                .background(
                    DesignTokens.cardSurface,
                    in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard)
                )
            }
        }
        .task(id: Self.metaTaskID(
            for: id,
            failureCount: DeliveryStore.shared.metaFailureCount(for: id)
        )) {
            await DeliveryStore.shared.loadMeta(
                id: id, client: client, appState: appState
            )
        }
    }

    /// .task 触发键（可测纯函数）：失败计数变化触发重跑，实现自动重试
    static func metaTaskID(for id: String, failureCount: Int) -> String {
        if failureCount > 0 {
            return "\(id)-\(failureCount)"
        } else {
            return id
        }
    }

    @ViewBuilder
    private func loadedBody(_ meta: BridgeDelivery) -> some View {
        if meta.status == .gone {
            Text(L10n.format("%@（文件已删除）", meta.name))
                .font(.callout)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let part = meta.resolvedCatalogPart {
            // Catalog delivery (SHA id): the ticket part
            // is the card — download/preview/share all
            // reuse FileDownloadStore via FilePartCardView,
            // images included (no snapshot档 to inline).
            FilePartCardView(
                part: part,
                onPreview: onPreviewFile.map { handler in
                    { url in handler(url, part.fileName) }
                }
            )
        } else if let path = DeliveryResourceClient.workspacePath(for: meta) {
            if meta.kind == "image" {
                ServerRemoteImage(path: path) { onOpenImage(meta) }
                    .id(path)
            } else {
                DeliveryFileCard(meta: meta, path: path, client: client) { onOpenFile(meta) }
            }
        } else {
            Text(Self.notFoundText(for: meta.id))
                .font(.callout)
                .foregroundStyle(DesignTokens.secondaryText)
        }
    }
}

/// Workspace covers use the existing local thumbnail cache and the authenticated file reader.
struct DeliveryFileCard: View {
    @Environment(AppState.self) private var appState

    let meta: BridgeDelivery
    let path: String
    let client: DeliveryResourceClient
    let onOpen: () -> Void

    @State private var coverImage: UIImage?
    @State private var webPreviewHTML: String?
    /// 无法生成封面时显示文件类型图标。
    @State private var coverSettled = false
    @State private var shareItem: FileShareItem?
    @State private var deletePending = false
    @State private var notice: String?

    private var fileExt: String {
        (meta.name as NSString).pathExtension.lowercased()
    }

    private var isWebArtifact: Bool {
        fileExt == "html" || fileExt == "htm" || fileExt == "svg"
    }

    /// 合成条目：名/路径/大小全是登记实测，其余按
    /// 名称口径推导——与 FileChip 的合成条目同法
    private var entry: WorkspaceFileEntry {
        WorkspaceFileEntry(
            name: meta.name, path: path, isDirectory: false,
            size: meta.size, mtime: nil, mimeType: meta.mime
        )
    }

    private var actions: [FileItemAction] {
        FileActionPolicy.menuActions(for: entry)
    }

    var body: some View {
        // §452.1/452.3 两形态：HTML/SVG 或登记封面在册→成品块；其余→文件卡
        if meta.cover.cover || isWebArtifact {
            blockBody
        } else {
            FileChip(path: path, onOpen: onOpen)
        }
    }

    // MARK: 成品块（§452.3，Muse 聊天块式）

    private var blockBody: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            ZStack(alignment: .bottomTrailing) {
                Button(action: onOpen) {
                    VStack(alignment: .leading, spacing: 0) {
                        previewArea
                        metaRow
                    }
                    .background(
                        DesignTokens.cardSurface,
                        in: RoundedRectangle(
                            cornerRadius: OneDayMetrics.radiusPreview
                        )
                    )
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: OneDayMetrics.radiusPreview
                        )
                    )
                    .contentShape(
                        RoundedRectangle(
                            cornerRadius: OneDayMetrics.radiusPreview
                        )
                    )
                }
                .buttonStyle(.odPressable)
                if !actions.isEmpty {
                    Menu {
                        ForEach(actions, id: \.self) { action in
                            Button(role: action == .delete ? .destructive : nil) {
                                perform(action)
                            } label: {
                                Label(action.label, systemImage: action.systemImage)
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: FrameworkIcon.cardGlyphSize, weight: .semibold))
                            .foregroundStyle(DesignTokens.secondaryText)
                            .frame(width: OneDayMetrics.minTapTarget, height: OneDayMetrics.minTapTarget)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("更多操作")
                    .padding(.trailing, OneDayMetrics.spacingMicro)
                    .padding(.bottom, 11)
                }
            }
            if let notice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .task(id: meta.id) { await loadCover() }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
        .confirmAlert(
            isPresented: $deletePending,
            title: "删除「\(meta.name)」？",
            message: "删除后无法恢复。",
            actionTitle: "删除"
        ) {
            Haptics.impact(.heavy)
            Task { await deleteFile() }
        }
    }

    /// 预览区：内距 8、定高 228（§452.3；§407 定高
    /// 契约续——形态只认登记旗、图到只换图不换高）；
    /// 真图填充裁切，未到/无图占位面落居中类型图标
    private var previewArea: some View {
        Group {
            if isWebArtifact {
                // P1 流畅度根治：聊天列表内绝不急切挂载 WKWebView，
                // 用轻量原生静态预览卡占位，点卡片走完整交互预览。
                ZStack {
                    LinearGradient(
                        colors: [DesignTokens.pageBackground, DesignTokens.cardSurface.opacity(0.28)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    VStack(spacing: OneDayMetrics.spacingS) {
                        FileTypeIconView(fileName: meta.name, height: 56)
                        Text(fileExt == "svg" ? "矢量图形 · 点击打开预览" : "交互网页 · 点击打开预览")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DesignTokens.secondaryText)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(DesignTokens.pageBackground.opacity(0.9), in: Capsule())
                    }
                }
            } else if let coverImage {
                Image(uiImage: coverImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(DesignTokens.pageBackground)
                    .overlay {
                        if coverSettled {
                            FileTypeIconView(
                                fileName: meta.name, height: 64
                            )
                        } else {
                            ProgressView()
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 228)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.top, OneDayMetrics.spacingS)
        .padding(.horizontal, OneDayMetrics.spacingS)
    }

    /// 元行：24 图标＋名（一行）＋类型标＋尾部菜单
    /// 占位（菜单钮以覆盖层同位落此行，§363 同式）
    private var metaRow: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            FileTypeIconView(fileName: meta.name, height: 24)
            VStack(
                alignment: .leading,
                spacing: OneDayMetrics.spacingMicro
            ) {
                Text(meta.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Text(DeliverableFileType.label(forFileName: meta.name))
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 40)
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, 10)
    }

    private func loadCover() async {
        // HTML / SVG 交付物：列表卡片走轻量原生预览卡，点击后在独立预览页按需挂载 WKWebView
        if isWebArtifact {
            coverSettled = true
            return
        }

        guard meta.cover.cover, coverImage == nil, !coverSettled, client.isCurrent else { return }
        defer { coverSettled = true }
        let image = await FileThumbnailStore.shared.thumbnail(for: entry, targetPixelSize: 720) {
            await DeliveryStore.shared.content(id: meta.id, client: client, appState: appState)
        }
        if client.isCurrent { coverImage = image }
    }

    private func perform(_ action: FileItemAction) {
        notice = nil
        switch action {
        case .preview:
            onOpen()
        case .copyText:
            Task { await copyText() }
        case .exportPDF:
            Task { await exportPDF() }
        case .share, .download:
            Task { await downloadAndShare() }
        case .delete:
            deletePending = true
        case .pin, .unpin, .rename, .openInFiles:
            break
        }
    }

    private func fetchBytes() async throws -> Data {
        guard client.isCurrent else { throw CancellationError() }
        let data = try await appState.performAdmin {
            client, config in
            try await client.fileData(
                config: config, path: path
            )
        }
        guard client.isCurrent else { throw CancellationError() }
        return data
    }

    private func copyText() async {
        do {
            let data = try await fetchBytes()
            if let text = FileTextExtractor.plainText(
                from: data, entry: entry
            ) {
                UIPasteboard.general.string = text
                notice = "已复制全文。"
                Haptics.success()
            } else {
                notice = "这个文件没能读出文字。"
            }
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "下载失败，请稍后再试。"
            Haptics.error()
        }
    }

    private func exportPDF() async {
        do {
            let data = try await fetchBytes()
            guard let kind = DocumentTextKind.kind(
                      forFileName: meta.name
                  ),
                  let text = FileTextExtractor.plainText(
                      from: data, entry: entry
                  ),
                  let pdf = DocumentPDFExporter.pdfData(
                      title: DeliverableFileType.displayTitle(
                          forFileName: meta.name
                      ),
                      blocks: DocumentReading.blocks(
                          for: text, kind: kind
                      )
                  )
            else {
                notice = "导出 PDF 失败，请稍后再试。"
                Haptics.error()
                return
            }
            shareItem = try FileShareItem.write(
                data: pdf,
                name: "\(DeliverableFileType.displayTitle(forFileName: meta.name)).pdf"
            )
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "下载失败，请稍后再试。"
            Haptics.error()
        }
    }

    private func downloadAndShare() async {
        do {
            let data = try await fetchBytes()
            shareItem = try FileShareItem.write(
                data: data, name: meta.name
            )
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "下载失败，请稍后再试。"
            Haptics.error()
        }
    }

    private func deleteFile() async {
        guard client.isCurrent else { return }
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteFile(
                    config: config, path: path,
                    recursive: false
                )
            }
            // 回读核对（本仓纪律：删除以列表无此项为准）
            let parent = (path as NSString)
                .deletingLastPathComponent
            guard client.isCurrent else { return }
            let listing = try await appState.performAdmin {
                client, config in
                try await client.files(config: config, path: parent)
            }
            guard client.isCurrent else { return }
            if listing.entries.contains(
                where: { $0.path == path }
            ) == true {
                notice = "删除未生效，「\(meta.name)」仍在服务器上。"
                Haptics.warning()
            } else {
                FileMetadataStore.shared.forget(path: path)
                FilePinStore.shared.removed(path: path)
                notice = "已删除「\(meta.name)」。"
            }
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "删除失败，请稍后再试。"
            Haptics.error()
        }
    }
}
