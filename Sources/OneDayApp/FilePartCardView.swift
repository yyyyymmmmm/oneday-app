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

    /// 直播行估算高（卡高 64＋气泡内边距，下载中另
    /// 加进度条 12；行高是 provisional、量实纠偏）
    nonisolated static let estimatedHeight: CGFloat = 76
    nonisolated static let estimatedHeightDownloading: CGFloat = 88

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

    private var subtitle: String {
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
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    FileTypeIconView(fileName: part.fileName, height: 40, usesGenericDocumentSymbol: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(part.fileName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    trailingIcon
                }
                .padding(.horizontal, OneDayMetrics.spacingSM)
                .frame(maxWidth: 280, minHeight: 64, alignment: .leading)
                if case .downloading(let received, let expected) = phase {
                    ProgressView(
                        value: expected > 0
                            ? Double(received) / Double(expected) : nil
                    )
                    .tint(DesignTokens.accent)
                    .padding(.horizontal, OneDayMetrics.spacingSM)
                    .padding(.bottom, OneDayMetrics.spacingXS)
                }
            }
            .chatFileCardSurface()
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

    @ViewBuilder
    private var trailingIcon: some View {
        switch phase {
        case .idle:
            Image(systemName: "arrow.down.circle")
                .font(DesignTokens.sectionTitle)
                .foregroundStyle(DesignTokens.accent)
        case .downloading:
            Image(systemName: "pause.circle")
                .font(DesignTokens.sectionTitle)
                .foregroundStyle(DesignTokens.accent)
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
        .frame(maxWidth: 280, minHeight: 64, alignment: .leading)
        .chatFileCardSurface()
    }
}

extension View {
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
