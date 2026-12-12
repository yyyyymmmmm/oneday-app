import QuickLook
import SwiftUI
import OneDayCore
import OneDayDesign

/// 文件卡片（文件发送三段接线·客户端，2026-12-06）。
///
/// 形态照 Telegram/WhatsApp 文档卡：扩展名图标＋文件
/// 名＋人话大小＋进度＋状态；颜色用自家晨蓝，不抄别
/// 家色值（对位清单 §2.3②）。图标复用 FileTypeIconView
/// （Telegram-iOS ChatMessageInteractiveFileNode 同款
/// 程序图形）；大小复用 FileSizeText 紧凑文案。
///
/// PDF 审计结论落在此卡：PDF 不走图片内嵌／base64／
/// 缩略图，只按引用渲染（名＋大小＋下载），点开走系
/// 统 QuickLook——42×42 真缩略图只留在交付物列表，
/// 不进聊天卡。
struct FilePartCardView: View {
    let part: FilePart
    /// 已下载文件点按后的预览入口（父级接 ChatView 的
    /// QuickLook 呈示；不提供时退分享表）
    var onPreview: ((URL) -> Void)? = nil

    @Environment(AppState.self) private var appState

    @State private var shareItem: FileShareItem?
    /// Follow the current connection, including capability changes after the card appeared.
    private var degraded: Bool {
        appState.connectedDashboardCapabilities?.supportsFileSend == false
    }

    /// Card body only. The row owns bubble padding and resolves larger text at runtime.
    nonisolated static let estimatedHeight: CGFloat = 64

    private var store: FileDownloadStore { .shared }

    /// 按当前服务器配置解析后的部件（C-1）：服务端
    /// download_url 是相对地址，不拼成绝对地址，下
    /// 载必 -1002、文字链接也打不开。无配置（未连
    /// 接）或拼不出时退回原部件——票据形态判不过自
    /// 动走文字链接卡，不白屏、不报错。
    private var resolvedPart: FilePart {
        guard let config = appState.config,
              let resolved = part.resolvingDownloadURL(using: config)
        else { return part }
        return resolved
    }

    private var phase: FileDownloadStore.Phase {
        store.state(for: part.fileID)
    }

    private var label: FilePartCardLabel {
        FilePartCardLabel(part: part, phase: phase)
    }

    private var subtitle: String { label.subtitle }

    private var accessibilityLabelText: String {
        switch phase {
        case .idle:
            return "\(part.fileName)，\(subtitle)，\(L10n.string("下载"))"
        case .downloading(let received, let expected):
            if expected > 0 {
                return "\(part.fileName)，\(FileSizeText.compact(received)) / \(FileSizeText.compact(expected))"
            }
            return "\(part.fileName)，\(subtitle)"
        case .downloaded, .failed:
            return "\(part.fileName)，\(subtitle)"
        }
    }

    var body: some View {
        Group {
            if !part.isCatalogFile && (degraded || !resolvedPart.isFirstPartyTicketURL) {
                linkCard
            } else {
                downloadCard
            }
        }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
    }

    // MARK: - 下载卡（新服）

    private var downloadCard: some View {
        Button(action: tap) {
            label
        }
        .buttonStyle(.odPressable)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityHint(tapHint)
        .contextMenu {
            if case .downloaded = phase {
                Button(L10n.string("保存到文件")) {
                    openShareSheet()
                }
            }
            if case .failed = phase {
                Button(L10n.string("重试")) {
                    store.start(part, appState: appState)
                }
            }
        }
    }

    private var tapHint: String {
        switch phase {
        case .idle: return L10n.string("下载")
        case .downloading: return L10n.string("正在下载…")
        case .downloaded: return L10n.string("用其他应用打开")
        case .failed: return L10n.string("重试")
        }
    }

    private func tap() {
        switch phase {
        case .idle, .failed:
            store.start(part, appState: appState)
        case .downloading:
            // 点按暂停（续传数据落盘，下次点按续传）
            store.pause(part.fileID)
        case .downloaded:
            guard let url = store.localURL(for: resolvedPart) else { return }
            if QLPreviewController.canPreview(url as NSURL) {
                if let onPreview {
                    onPreview(url)
                } else {
                    openShareSheet()
                }
            } else {
                // 不可预览（IPA／压缩包等）：直达系统
                // 分享表→存到 Files／发给别人；IPA 的系
                // 统装机入口在分享后由系统承接（库内无
                // itms-services 直装路，见交卷说明）
                openShareSheet()
            }
        }
    }

    private func openShareSheet() {
        guard let url = store.localURL(for: resolvedPart) else { return }
        shareItem = FileShareItem(url: url)
    }

    // MARK: - 文字链接卡（旧服降级／非票据地址）

    /// capabilities 无 file_send（旧服），或地址不是
    /// 本服票据形态：退化为文字链接卡片，可点下载，
    /// 不白屏、不报错、不进后台下载器
    private var linkCard: some View {
        Group {
            if let url = resolvedPart.downloadURL {
                Link(destination: url) {
                    linkBody
                }
            } else {
                linkBody
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(part.fileName)，\(subtitle)")
    }

    private var linkBody: some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            FileTypeIconView(fileName: part.fileName, height: 40, usesGenericDocumentSymbol: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(part.fileName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                Text(
                    part.humanSize
                        ?? DeliverableFileType.label(forFileName: part.fileName)
                )
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.forward.app")
                .font(DesignTokens.cardTitle)
                .foregroundStyle(DesignTokens.accent)
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .filePartCardFrame()
        .chatFileCardSurface()
    }
}

/// Progress replaces the accessory. Neither its intrinsic size nor the byte count
/// participates in choosing a new card width when the conversation remeasures it.
struct FilePartCardLabel: View {
    let part: FilePart
    let phase: FileDownloadStore.Phase

    var subtitle: String {
        switch phase {
        case .idle:
            return part.humanSize
                ?? DeliverableFileType.label(forFileName: part.fileName)
        case .downloading(let received, let expected):
            if expected > 0 {
                return "\(FileSizeText.compact(received)) / \(FileSizeText.compact(expected))"
            }
            return "\(FileSizeText.compact(received)) / …"
        case .downloaded:
            if let size = part.humanSize {
                return "\(size) · \(L10n.string("已下载"))"
            }
            return L10n.string("已下载")
        case .failed:
            return L10n.string("下载失败，点按重试")
        }
    }

    var body: some View {
        HStack(spacing: OneDayMetrics.spacingSM) {
            FileTypeIconView(fileName: part.fileName, height: 40, usesGenericDocumentSymbol: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(part.fileName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailingIcon
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .filePartCardFrame()
        .chatFileCardSurface()
    }

    @ViewBuilder
    private var trailingIcon: some View {
        switch phase {
        case .idle:
            Image(systemName: "arrow.down.circle")
                .font(DesignTokens.sectionTitle)
                .foregroundStyle(DesignTokens.accent)
        case .downloading(let received, let expected):
            if expected > 0 {
                ZStack {
                    Circle().stroke(DesignTokens.separator, lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: min(1, max(0, CGFloat(received) / CGFloat(expected))))
                        .stroke(DesignTokens.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "pause.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DesignTokens.accent)
                }
                .frame(width: 20, height: 20)
            } else {
                ProgressView().controlSize(.small).tint(DesignTokens.accent)
            }
        case .downloaded:
            Image(systemName: "chevron.forward")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
        case .failed:
            Image(systemName: "arrow.clockwise")
                .font(DesignTokens.sectionTitle)
                .foregroundStyle(DesignTokens.accent)
        }
    }
}

extension View {
    func filePartCardFrame() -> some View {
        frame(minWidth: 0, idealWidth: FileCardMetrics.cardWidth, maxWidth: FileCardMetrics.cardWidth,
              minHeight: FilePartCardView.estimatedHeight, alignment: .leading)
    }

    func chatFileCardSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard)
        return background(DesignTokens.attachmentSurface, in: shape)
            .overlay {
                shape.strokeBorder(DesignTokens.separator, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}
