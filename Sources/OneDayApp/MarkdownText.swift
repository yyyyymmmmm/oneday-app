import Nuke
import NukeUI
import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit
#if canImport(Highlightr)
import Highlightr
#endif

extension EnvironmentValues {
    @Entry var markdownLinkBackground: Color? = nil
}

private final class MarkdownParsedDocumentBox: NSObject {
    let cleanedText: String
    let images: [MarkdownInlineImage]
    let segments: [MarkdownMessageSegment]

    init(cleanedText: String, images: [MarkdownInlineImage], segments: [MarkdownMessageSegment]) {
        self.cleanedText = cleanedText
        self.images = images
        self.segments = segments
    }
}

/// Markdown 解析结果内存缓存（P0 流畅度根治）：
/// 避免滚动复用或父视图重绘时在主线程重复跑正则提取 + AST 解析 + 段落装配，
/// 并消除旧版 body 内 `extractedMedia` 被重复计算 2 次的问题。
private final class MarkdownParsedDocumentCache: @unchecked Sendable {
    static let shared = MarkdownParsedDocumentCache()

    private let cache: NSCache<NSString, MarkdownParsedDocumentBox> = {
        let c = NSCache<NSString, MarkdownParsedDocumentBox>()
        c.countLimit = 256
        return c
    }()

    private init() {}

    func resolve(
        content: String,
        extractImages: (String) -> (cleanedText: String, images: [MarkdownInlineImage])
    ) -> MarkdownParsedDocumentBox {
        let key = content as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }
        let media = extractImages(content)
        let blocks = MarkdownParser.parse(media.cleanedText)
        let segments = MarkdownMessageAssembler.segments(from: blocks)
        let box = MarkdownParsedDocumentBox(cleanedText: media.cleanedText, images: media.images, segments: segments)
        cache.setObject(box, forKey: key)
        return box
    }
}

/// Markdown 渲染（0.36.25 渲染补全）：块级解析在 Core
/// MarkdownParser（可测层），本视图只按结构呈现——段
/// 落／标题 1–6 级／代码块（语言标＋轻量高亮）／引用
/// 块／列表（嵌套＋任务清单）／表格（横滑）／分割线／
/// 内联图片（base64 data URL、https URL、服务端路径）。
struct MarkdownText: View {
    // SelectableInlineText creates attributed UIKit text and does not inherit
    // SwiftUI's foregroundStyle. Resolve text and supporting marks together.
    enum TextSurface {
        case message, page, pageHint, settings

        var text: Color {
            switch self {
            case .message: return DesignTokens.aiMessageText
            case .page: return DesignTokens.pageText
            case .pageHint: return DesignTokens.pageHint
            case .settings: return DesignTokens.settingsText
            }
        }

        var hint: Color {
            switch self {
            case .message: return DesignTokens.secondaryText
            case .page, .pageHint: return DesignTokens.pageHint
            case .settings: return DesignTokens.settingsHint
            }
        }

        var cell: Color { self == .message ? DesignTokens.primaryText : text }
    }

    let textSurface: TextSurface
    let content: String
    let showsInlineImages: Bool
    let onSelectionChange: ((Bool) -> Void)?
    let allowsDirectSelection: Bool
    let segmentProducts: [Int: NSAttributedString]?
    let searchHighlightQuery: String?
    let searchIsCurrentMatch: Bool
    let onOpenImageGallery: ((ImageViewerSession) -> Void)?
    @Environment(\.markdownLinkBackground) private var linkBackground
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    init(
        _ content: String,
        textSurface: TextSurface = .message,
        showsInlineImages: Bool = true,
        onSelectionChange: ((Bool) -> Void)? = nil,
        segmentProducts: [Int: NSAttributedString]? = nil,
        allowsDirectSelection: Bool = true,
        searchHighlightQuery: String? = nil,
        searchIsCurrentMatch: Bool = false,
        onOpenImageGallery: ((ImageViewerSession) -> Void)? = nil
    ) {
        self.textSurface = textSurface
        self.content = content
        self.showsInlineImages = showsInlineImages
        self.onSelectionChange = onSelectionChange
        self.segmentProducts = segmentProducts
        self.allowsDirectSelection = allowsDirectSelection
        self.searchHighlightQuery = searchHighlightQuery
        self.searchIsCurrentMatch = searchIsCurrentMatch
        self.onOpenImageGallery = onOpenImageGallery
    }

    private var linkText: Color {
        let surface = linkBackground ?? (textSurface == .settings ? DesignTokens.settingsSurface : DesignTokens.pageBackground)
        return DesignTokens.linkText(on: surface)
    }

    var body: some View {
        let parsed = MarkdownParsedDocumentCache.shared.resolve(
            content: content,
            extractImages: Self.extractInlineImages(from:)
        )
        let images = parsed.images
        let segments = parsed.segments
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingSM) {
            if showsInlineImages && !images.isEmpty {
                ForEach(images) { img in
                    MarkdownInlineImageView(
                        image: img,
                        onOpen: onOpenImageGallery.map { present in
                            {
                                var seen: Set<String> = []
                                let items = images.map(\.viewerItem).filter {
                                    seen.insert($0.id).inserted
                                }
                                let selectedID = img.viewerItem.id
                                guard let index = items.firstIndex(where: {
                                    $0.id == selectedID
                                }) else { return }
                                present(ImageViewerSession(items: items, initialIndex: index))
                            }
                        }
                    )
                }
            }
            ForEach(Array(segments.enumerated()), id: \.offset) { offset, segment in
                switch segment {
                case .prose(let paragraphs):
                    proseView(
                        paragraphs,
                        product: images.isEmpty ? segmentProducts?[offset] : nil
                    )
                case .quote(let lines):
                    blockquoteView(
                        lines,
                        product: images.isEmpty ? segmentProducts?[offset] : nil
                    )
                case .code(let code, let language):
                    codeView(code, language: language)
                case .table(let header, let alignments, let rows):
                    tableView(
                        header: header,
                        alignments: alignments,
                        rows: rows
                    )
                case .taskList(let items):
                    listView(items)
                case .divider:
                    GroupDivider()
                }
            }
        }
    }

    private static let inlineImageRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)"#,
        options: []
    )

    static func articleContent(_ text: String) -> (text: String, images: [MarkdownInlineImage]) {
        let parsed = MarkdownParsedDocumentCache.shared.resolve(content: text, extractImages: extractInlineImages(from:))
        return (parsed.cleanedText, parsed.images)
    }

    private static func extractInlineImages(
        from raw: String
    ) -> (cleanedText: String, images: [MarkdownInlineImage]) {
        guard raw.contains("!["), let regex = inlineImageRegex else {
            return (raw, [])
        }
        let ns = raw as NSString
        let matches = regex.matches(
            in: raw,
            range: NSRange(location: 0, length: ns.length)
        )
        guard !matches.isEmpty else { return (raw, []) }
        var images: [MarkdownInlineImage] = []
        var cleaned = raw
        for (idx, match) in matches.enumerated().reversed() {
            let alt = ns.substring(with: match.range(at: 1))
            let src = ns.substring(with: match.range(at: 2))
            if let item = MarkdownInlineImage.make(id: "\(idx)-\(src.hashValue)", alt: alt, source: src) {
                images.insert(item, at: 0)
                if let range = Range(match.range, in: cleaned) {
                    cleaned.removeSubrange(range)
                }
            }
        }
        return (cleaned.trimmingCharacters(in: .whitespacesAndNewlines), images)
    }

    // MARK: - 段落与标题

    /// 合并散文段（§168）：整段散文（段落＋标题＋普
    /// 通列表）同住一个 SelectableInlineText＝一个
    /// UITextView 的同一文本存储——双击选词／手柄
    /// 拖扩／跨段扩选在段内连续成立（苹果选择体系
    /// 的前提，诊断报告 chat-text-selection-
    /// diagnosis-20261111）。段间几何与旧逐块呈现同
    /// 值：块间段后距 spacingSM、列表项间 spacingXS、
    /// 末段归零（段间由外层 VStack 的 spacingSM 接）
    private func proseView(
        _ paragraphs: [MarkdownProseParagraph],
        product: NSAttributedString? = nil
    ) -> some View {
        return SelectableInlineText(
            paragraphs: Self.proseParagraphs(paragraphs),
            textStyle: .body,
            foreground: textSurface.text,
            linkColor: linkText,
            dimmedForeground: textSurface.hint,
            onSelectionChange: onSelectionChange,
            allowsDirectSelection: allowsDirectSelection,
            prebuiltAttributed: product,
            searchHighlightQuery: searchHighlightQuery,
            searchIsCurrentMatch: searchIsCurrentMatch
        )
    }

    /// §251：散文段落映射单源——呈现（proseView）
    /// 与排版产物层（LayoutProductService）共用本
    /// 函数拼装段落，两处永不分家（产物与呈现同源
    /// 是影子对拍成立的前提）；口径改版时同步升
    /// Core LayoutStyleKey.paragraphVersion
    nonisolated static func proseParagraphs(
        _ paragraphs: [MarkdownProseParagraph]
    ) -> [InlineTextParagraph] {
        paragraphs.enumerated().map { index, paragraph in
            var result = InlineTextParagraph(runs: paragraph.runs)
            result.spaceAfter = index == paragraphs.count - 1
                ? 0
                : (paragraph.tightAfter
                    ? OneDayMetrics.spacingXS
                    : OneDayMetrics.paragraphSpacing)
            switch paragraph.kind {
            case .body:
                break
            case .heading(let level):
                result.textStyleOverride =
                    Self.headingTextStyle(level)
                result.dimmed = level >= 6
            case .listItem(let level, let marker):
                result.listMarker = InlineListMarker(
                    text: Self.markerText(
                        marker: marker, level: level
                    ),
                    levelIndent: CGFloat(level)
                        * OneDayMetrics.spacingM,
                    columnWidth: 22,
                    textGap: OneDayMetrics.spacingS
                )
            }
            return result
        }
    }

    /// 列表标记文字（与旧 markerView 同字同档）：
    /// 无序按 level 换字形、有序用序号。task 不会到
    /// 达这里（Core 装配已把含任务项的列表整块分
    /// 流），兜底字形只为不丢标记
    nonisolated private static func markerText(
        marker: MarkdownListItem.Marker, level: Int
    ) -> String {
        switch marker {
        case .bullet:
            return level == 0 ? "•" : (level == 1 ? "◦" : "▪")
        case .ordered(let number):
            return "\(number)."
        case .task(let checked):
            return checked ? "☑" : "☐"
        }
    }

    // 标题分级口径（0.36.25 补 4–6 级）：字阶梯
    // 22／20／17／15／13／13——H1 .title2、H2
    // .title3、H3 .body（17，比正文 16 大一档）、
    // H4 .subheadline、H5/H6 .footnote（H6 再降墨
    // 色分档），任何一级都不与正文同大。§168 起标
    // 题不再独立成视图，字阶经段级覆盖进合并散文
    // 段（proseView），本表仍是唯一映射源

    /// 标题字阶的 UIKit 档（§149）：与 headingFont
    /// 的 SwiftUI 梯逐级同档（title2／title3／
    /// body／subheadline／footnote）
    nonisolated private static func headingTextStyle(
        _ level: Int
    ) -> UIFont.TextStyle {
        switch level {
        case 1: return .title2
        case 2: return .title3
        case 3: return .body
        case 4: return .subheadline
        default: return .footnote
        }
    }

    // MARK: - 代码块

    /// 代码块：头行左语言标（小字次墨，无标不占位）＋
    /// 右复制钮；正文轻量高亮（Core CodeHighlight 五
    /// 类词法），横向可滚（长行不折行撑版），文字可选；
    /// 若为 HTML / SVG 代码块，提供内联沙盒实时预览与全屏查看
    @ViewBuilder
    private func codeView(_ code: String, language: String?) -> some View {
        if let webKind = Self.renderableWebKind(code: code, language: language) {
            InlineWebCodeBlockCard(
                code: code,
                language: language ?? webKind.rawValue,
                kind: webKind,
                searchHighlightQuery: searchHighlightQuery,
                searchIsCurrentMatch: searchIsCurrentMatch
            )
        } else {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                HStack(alignment: .center) {
                    if let language {
                        Text(language)
                            .font(.meta)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    Spacer(minLength: 0)
                    CopyButton(text: code)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    AsyncHighlightedCodeView(
                        code: code,
                        language: language,
                        searchHighlightQuery: searchHighlightQuery,
                        searchIsCurrentMatch: searchIsCurrentMatch
                    )
                    .textSelection(.enabled)
                }
                // 右滑引用排除区（0.36.26 §95）：本区横
                // 滑归代码横滚，起始点落在此不触发本行
                // 右滑引用（SwipeReplyModifier 同款）
                .swipeReplyExcluded()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OneDayMetrics.spacingSM)
            // §334（台账 191）：块面改 codeFill 次档——
            // 正文进泡后本块是「泡中块」：fieldFill 暗档
            // 与泡面同值 #2C2C2E、块界会整块消失；
            // codeFill 本是在册代码面令牌（浅 #E2E4E7／
            // 暗 secondarySystemFill 压泡面合成 ≈(68,68,
            // 72)），且高亮三色对比账正以它为基面实算
            .background(
                DesignTokens.codeFill,
                in: RoundedRectangle(
                    cornerRadius: OneDayMetrics.codeCorner
                )
            )
        }
    }

    enum RenderableWebKind: String {
        case html
        case svg
    }

    private static func renderableWebKind(code: String, language: String?) -> RenderableWebKind? {
        let lang = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.count >= 24 else { return nil }
        if lang == "svg" || (trimmed.hasPrefix("<svg") && trimmed.contains("</svg>")) {
            return .svg
        }
        if lang == "html" || lang == "htm"
            || trimmed.hasPrefix("<!doctype html")
            || (trimmed.hasPrefix("<html") && trimmed.contains("</html>")) {
            return .html
        }
        return nil
    }

    /// §251：引用段落映射单源（同 proseParagraphs
    /// 口径：呈现与产物层共用）；引用文本的可用宽
    /// ＝气泡文本宽 −（竖条 3＋间距 spacingS），宽
    /// 度折算在消费方（产物层 builder）
    nonisolated static func quoteParagraphs(
        _ lines: [MarkdownQuoteLine]
    ) -> [InlineTextParagraph] {
        lines.enumerated().map { index, line in
            InlineTextParagraph(
                runs: InlineRunBuilder.runs(for: line.text),
                headIndent: CGFloat(max(0, line.depth - 1))
                    * OneDayMetrics.spacingM,
                spaceAfter: index == lines.count - 1
                    ? 0 : OneDayMetrics.spacingXS
            )
        }
    }

    // MARK: - 引用块

    /// 引用块（对标 Muse：左竖条＋弱化文字）：竖条走
    /// 装饰弱墨（非文字用途合规），正文用填充面次墨；
    /// depth ≥2 逐级再缩进一档
    private func blockquoteView(
        _ lines: [MarkdownQuoteLine],
        product: NSAttributedString? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: OneDayMetrics.spacingS) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(textSurface == .message ? DesignTokens.tertiaryText : textSurface.hint.opacity(0.6))
                .frame(width: 3)
            // §149：整块合一走单个可选文本（逐行一
            // 段：depth 缩进走段级 headIndent、行间
            // 距走段后距 spacingXS——与旧逐行
            // VStack 的几何同值），整块内任意选段
            SelectableInlineText(
                paragraphs: Self.quoteParagraphs(lines),
                textStyle: .body,
                foreground: textSurface.hint,
                linkColor: linkText,
                dimmedForeground: textSurface.hint,
                onSelectionChange: onSelectionChange,
                allowsDirectSelection: allowsDirectSelection,
                prebuiltAttributed: product,
                searchHighlightQuery: searchHighlightQuery,
                searchIsCurrentMatch: searchIsCurrentMatch
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 列表

    /// 任务清单（§168 分流后本视图只剩此用途）：勾
    /// 选框是 SF Symbol 图形标记、进不了文本存储，
    /// 含任务项的列表整块留旧呈现——标记列固定宽右
    /// 对齐（序号不跳列），嵌套按 level 逐级缩进；
    /// 任务项呈勾选框形态（只读，呈现非控件），项
    /// 正文仍逐项可选（§149）。普通列表已进合并散
    /// 文段（proseView），不在此渲染
    private func listView(_ items: [MarkdownListItem]) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            ForEach(
                Array(items.enumerated()), id: \.offset
            ) { _, item in
                HStack(
                    alignment: .firstTextBaseline,
                    spacing: OneDayMetrics.spacingS
                ) {
                    markerView(item)
                        .frame(width: 22, alignment: .trailing)
                    // §149：项正文改可选文本；基线以
                    // alignmentGuide 钉到基字体
                    // ascender（inset 归零后的首行
                    // 基线），与标记列保持首行对齐
                    let category = dynamicTypeSize.contentSizeCategory
                    let isBold = legibilityWeight == .bold
                    SelectableInlineText(
                        paragraphs: [.markdown(item.text)],
                        textStyle: .body,
                        foreground: textSurface.cell,
                        linkColor: linkText,
                        dimmedForeground: textSurface.hint,
                        onSelectionChange: onSelectionChange,
                        allowsDirectSelection: allowsDirectSelection,
                        searchHighlightQuery: searchHighlightQuery,
                        searchIsCurrentMatch: searchIsCurrentMatch
                    )
                    .alignmentGuide(.firstTextBaseline) { _ in
                        InlineTextFonts.firstBaseline(
                            textStyle: .body,
                            category: category,
                            boldText: isBold
                        )
                    }
                }
                .padding(
                    .leading,
                    CGFloat(item.level) * OneDayMetrics.spacingM
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func markerView(_ item: MarkdownListItem) -> some View {
        switch item.marker {
        case .task(let checked):
            Image(
                systemName: checked
                    ? "checkmark.square.fill" : "square"
            )
            .font(.footnote)
            .foregroundStyle(
                checked ? DesignTokens.success : textSurface.hint
            )
        case .ordered(let number):
            Text("\(number).")
                .font(.callout)
                .foregroundStyle(textSurface.hint)
        case .bullet:
            Text(item.level == 0 ? "•" : (item.level == 1 ? "◦" : "▪"))
                .font(.callout)
                .foregroundStyle(textSurface.hint)
        }
    }

    // MARK: - 表格

    /// 表格分流（§271，第 72 条；口径单源在 Core
    /// MarkdownTablePresentation）：≤4 列走 Grid
    /// （列宽封顶＋单元格折行、整体仍横向可滚）；
    /// >4 列降级列表（逐行「表头标签＋值」，气泡
    /// 宽内读全、不横拖）。表头 bold＋发丝线与行
    /// 分隔（全 App 同一种分隔几何：整行贯通发丝
    /// 线）；列对齐来自分隔行的 : 标记
    @ViewBuilder
    private func tableView(
        header: [String],
        alignments: [MarkdownTableAlignment],
        rows: [[String]]
    ) -> some View {
        Group {
            if MarkdownTablePresentation.mode(
                columnCount: header.count
            ) == .list {
                tableListView(header: header, rows: rows)
            } else {
                tableGridView(
                    header: header,
                    alignments: alignments,
                    rows: rows
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 右滑引用排除区（0.36.26 §95）：本区横滑归
        // 表格横滚／列表纵滚，起始点落在此不触发本
        // 行右滑引用
        .swipeReplyExcluded()
    }

    /// Grid 形态：列宽封顶（Core maxColumnWidth）后
    /// 单元格在列内折行——旧形态按内容理想宽定列、
    /// 长文本单元格整行不折、3 列长文表也要横拖才
    /// 看得全（格式显示诊断 §四）；封顶后宽表先折
    /// 行、横滑只剩多列总宽仍超气泡宽时的余量
    /// §396 落码：SwiftUI Grid 无列宽设定 API、格上
    /// frame(maxWidth:) 不构成列宽约束（§329 校准
    /// 拟合实证：列按自然宽、整行不折）——列宽改由
    /// MarkdownTableGridLayout 按与量测同源的拼装
    /// 算定（逐列自然宽封顶）后以显式宽喂格，呈现
    /// 与行高合成器共用同一列宽单源
    private func tableGridView(
        header: [String],
        alignments: [MarkdownTableAlignment],
        rows: [[String]]
    ) -> some View {
        let columnWidths = MarkdownTableGridLayout
            .columnWidths(
                header: header, rows: rows,
                category: dynamicTypeSize
                    .contentSizeCategory,
                boldText: legibilityWeight == .bold
            )
        return ScrollView(.horizontal, showsIndicators: false) {
            Grid(
                alignment: .leading,
                horizontalSpacing: OneDayMetrics.spacingM,
                verticalSpacing: OneDayMetrics.spacingXS
            ) {
                GridRow {
                    ForEach(
                        Array(header.enumerated()), id: \.offset
                    ) { column, cell in
                        inline(
                            cell,
                            strongFont: .callout.weight(.bold)
                        )
                        .font(.callout)
                        .foregroundStyle(textSurface.cell)
                        // §149 次档（DESIGN §149.3 第
                        // 3 条）：单元格留 SwiftUI
                        // Text＋可选——整格菜单（iOS
                        // 27 起格内选段），不冒充同档
                        .textSelection(.enabled)
                        .frame(
                            width: columnWidths[column],
                            alignment: Self.frameAlignment(
                                alignments[column]
                            )
                        )
                        .fixedSize(
                            horizontal: false, vertical: true
                        )
                        .multilineTextAlignment(
                            Self.textAlignment(alignments[column])
                        )
                    }
                }
                GridRow {
                    GroupDivider()
                        .gridCellColumns(header.count)
                }
                ForEach(
                    Array(rows.enumerated()), id: \.offset
                ) { _, row in
                    GridRow {
                        ForEach(
                            Array(row.enumerated()), id: \.offset
                        ) { column, cell in
                            inline(
                                cell,
                                strongFont: .callout.weight(.bold)
                            )
                            .font(.callout)
                            .foregroundStyle(textSurface.cell)
                            .textSelection(.enabled)
                            .frame(
                                width: columnWidths[column],
                                alignment: Self.frameAlignment(
                                    alignments[column]
                                )
                            )
                            .fixedSize(
                                horizontal: false,
                                vertical: true
                            )
                            .multilineTextAlignment(
                                Self.textAlignment(
                                    alignments[column]
                                )
                            )
                        }
                    }
                }
            }
        }
    }

    /// 列表降级形态（>4 列）：逐数据行成组、组内逐
    /// 列一行「标签（表头，次墨小字）＋值」，组间发
    /// 丝线分隔——与 Grid 形态同一分隔几何；值走同
    /// 一行内渲染（粗体等标记同口径）、可选择
    private func tableListView(
        header: [String], rows: [[String]]
    ) -> some View {
        let entries = MarkdownTablePresentation.listEntries(
            header: header, rows: rows
        )
        return VStack(
            alignment: .leading,
            spacing: OneDayMetrics.spacingSM
        ) {
            ForEach(
                Array(entries.enumerated()), id: \.offset
            ) { rowIndex, row in
                if rowIndex > 0 {
                    GroupDivider()
                }
                VStack(
                    alignment: .leading,
                    spacing: OneDayMetrics.spacingXS
                ) {
                    ForEach(
                        Array(row.enumerated()), id: \.offset
                    ) { _, entry in
                        HStack(
                            alignment: .firstTextBaseline,
                            spacing: OneDayMetrics.spacingS
                        ) {
                            Text(entry.label)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(
                                    textSurface.hint
                                )
                            inline(
                                entry.value,
                                strongFont: .callout.weight(.bold)
                            )
                            .font(.callout)
                            .foregroundStyle(textSurface.cell)
                            .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private static func frameAlignment(
        _ alignment: MarkdownTableAlignment
    ) -> Alignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private static func textAlignment(
        _ alignment: MarkdownTableAlignment
    ) -> TextAlignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
    // MARK: - 行内

    /// 行内渲染（表格格专用）：格文本经 Core
    /// InlineRunBuilder 单源解析产语义 run、本视图
    /// 只做呈现映射——行内语义的读法（哪些段算
    /// strong／code／link／删线）自 §392 起全仓只
    /// 在 Core 一处，App 层不再自带系统行内解析
    private func inline(_ text: String, strongFont: Font) -> Text {
        Text(Self.cellAttributed(text, strongFont: strongFont, linkColor: linkText))
    }

    /// run→SwiftUI 属性串呈现映射（§392）：intent
    /// 按 run 旗标回填（SwiftUI 据 intent 渲粗斜体
    /// 与代码档、与系统解析产物同路）；字重口径与
    /// 旧 inlineAttributed 逐项同——strong 只对应
    /// 内容本身的 **、重映射到 strongFont（同字号
    /// .weight(.bold)），斜体段在 strong 字体上叠
    /// .italic；行内代码段（.code）字重与删线都不
    /// 碰；删线取 run 旗标（Core 分段已并入）；链
    /// 接透传。解析失败降级在 builder 内（整段普
    /// 通 run、永不丢字）
    nonisolated static func cellAttributed(
        _ text: String, strongFont: Font, linkColor: Color? = nil
    ) -> AttributedString {
        var result = AttributedString()
        for run in InlineRunBuilder.runs(for: text) {
            var piece = AttributedString(run.text)
            var intent = InlinePresentationIntent()
            if run.strong {
                intent.insert(.stronglyEmphasized)
            }
            if run.emphasis {
                intent.insert(.emphasized)
            }
            if run.code {
                intent.insert(.code)
            }
            if !intent.isEmpty {
                piece.inlinePresentationIntent = intent
            }
            if run.strong, !run.code {
                var font = strongFont
                if run.emphasis {
                    font = font.italic()
                }
                piece.font = font
            }
            if run.strikethrough, !run.code {
                piece.strikethroughStyle = .single
            }
            if let link = run.link {
                piece.link = link
                piece.foregroundColor = linkColor
                piece.underlineStyle = .single
            }
            result.append(piece)
        }
        return result
    }

    /// 整篇文档拼装（§392，FeedView 紧凑卡专用）：块经
    /// 整篇文档拼装（§392，FeedView 紧凑卡专用）：块经
    /// Core MarkdownParser 切分、行内走 cellAttributed
    /// 同口径映射、块间以 \n 连接（旧系统全量解析靠块
    /// 呈现分行，字符流同果）；段内换行一律压成空格
    /// （硬换行在 Core 块文本层已与软换行同形、无从
    /// 分辨，紧凑卡同口径连排）；引用多行
    /// 同块空格连；代码块原文直通且尾补一换行（旧字
    /// 符流尾带）；表格逐格成行、任务项保留 [ ] 字
    /// 面——均按旧解析字符流实测对位（对拍证据在验证
    /// 树的 BSmallDifferentialTests，非常驻测试）
    nonisolated static func articleAttributed(
        _ text: String, strongFont: Font
    ) -> AttributedString {
        var result = AttributedString()
        var isFirstUnit = true
        func appendUnit(_ unit: AttributedString) {
            if !isFirstUnit {
                result.append(AttributedString("\n"))
            }
            isFirstUnit = false
            result.append(unit)
        }
        for block in MarkdownParser.parse(text) {
            switch block {
            case .paragraph(let text):
                appendUnit(
                    flattenSoftBreaks(
                        cellAttributed(text, strongFont: strongFont)
                    )
                )
            case .heading(let text, _):
                appendUnit(
                    flattenSoftBreaks(
                        cellAttributed(text, strongFont: strongFont)
                    )
                )
            case .code(let code, _):
                // 旧解析的代码字符流尾带一换行，Core 已剥
                appendUnit(
                    AttributedString(
                        code.isEmpty || code.hasSuffix("\n")
                            ? code : code + "\n"
                    )
                )
            case .blockquote(let lines):
                // 旧解析里引用多行同属一块、行间以空格连
                var unit = AttributedString()
                for (index, line) in lines.enumerated() {
                    if index > 0 {
                        unit.append(AttributedString(" "))
                    }
                    unit.append(
                        flattenSoftBreaks(
                            cellAttributed(
                                line.text, strongFont: strongFont
                            )
                        )
                    )
                }
                appendUnit(unit)
            case .list(let items):
                for item in items {
                    var unit = AttributedString()
                    if case .task(let checked) = item.marker {
                        unit.append(
                            AttributedString(checked ? "[x] " : "[ ] ")
                        )
                    }
                    unit.append(
                        flattenSoftBreaks(
                            cellAttributed(
                                item.text, strongFont: strongFont
                            )
                        )
                    )
                    appendUnit(unit)
                }
            case .table(let header, _, let rows):
                for cell in header + rows.flatMap({ $0 }) {
                    appendUnit(
                        cellAttributed(cell, strongFont: strongFont)
                    )
                }
            case .divider:
                appendUnit(AttributedString("⸻"))
            }
        }
        return result
    }

    /// 段内软换行压平：cellAttributed 的 runs 里软换行
    /// 是 \n 一字，旧系统解析字符流里是空格一字；块间
    /// 换行由 articleAttributed 另行连接、不经本函数
    private static func flattenSoftBreaks(
        _ attributed: AttributedString
    ) -> AttributedString {
        var result = AttributedString()
        for run in attributed.runs {
            for character in attributed[run.range].characters {
                var piece = AttributedString(
                    String(character == "\n" ? " " : character)
                )
                if let intent = run.inlinePresentationIntent {
                    piece.inlinePresentationIntent = intent
                }
                if let font = run.font {
                    piece.font = font
                }
                if let link = run.link {
                    piece.link = link
                    piece.foregroundColor = run.foregroundColor
                    piece.underlineStyle = run.underlineStyle
                }
                if let style = run.strikethroughStyle {
                    piece.strikethroughStyle = style
                }
                result.append(piece)
            }
        }
        return result
    }
}

struct MarkdownInlineImage: Identifiable {
    static let previewLongEdge = 1200
    enum Source {
        case base64(Data)
        case remoteURL(URL)
        case serverPath(String)
    }

    let id: String
    let alt: String
    let source: Source

    var viewerItem: ChatImageViewerItem {
        switch source {
        case .base64(let data):
            ChatImageViewerItem(source: .data(data))
        case .remoteURL(let url):
            ChatImageViewerItem(source: .publicURL(url, previewLongEdge: Self.previewLongEdge))
        case .serverPath(let path):
            ChatImageViewerItem(source: .remotePath(path))
        }
    }

    static func make(id: String, alt: String, source: String) -> MarkdownInlineImage? {
        if source.hasPrefix("data:image/"),
           let comma = source.firstIndex(of: ",") {
            let b64 = String(source[source.index(after: comma)...])
            if let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
                return MarkdownInlineImage(id: id, alt: alt, source: .base64(data))
            }
            return nil
        }
        if source.hasPrefix("https://") || source.hasPrefix("http://"),
           let url = URL(string: source) {
            return MarkdownInlineImage(id: id, alt: alt, source: .remoteURL(url))
        }
        if source.hasPrefix("/"), FileRefDetector.isInDownloadRoot(source) {
            return MarkdownInlineImage(id: id, alt: alt, source: .serverPath(source))
        }
        return nil
    }
}

struct MarkdownInlineImageView: View {
    let image: MarkdownInlineImage
    var onOpen: (() -> Void)?

    @State private var decodedBase64: UIImage?

    var body: some View {
        switch image.source {
        case .base64(let data):
            let cacheKey = "md-inline:\(image.id):\(data.count)"
            let resolved = decodedBase64
                ?? AsyncImageDecoder.shared.cachedImage(forKey: cacheKey, maxPixelSize: 960)
            Group {
                if let uiImage = resolved {
                    let cardSize = ChatImageSizing.cardSize(for: uiImage.size)
                    previewButton {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: cardSize.width, height: cardSize.height)
                            .background(
                                DesignTokens.cardSurface,
                                in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard))
                    }
                } else {
                    RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard)
                        .fill(DesignTokens.cardSurface)
                        .frame(
                            width: ChatImageSizing.placeholderCardSize.width,
                            height: ChatImageSizing.placeholderCardSize.height
                        )
                        .overlay { ProgressView() }
                }
            }
            .task(id: cacheKey) {
                guard decodedBase64 == nil else { return }
                if let cached = AsyncImageDecoder.shared.cachedImage(forKey: cacheKey, maxPixelSize: 960) {
                    decodedBase64 = cached
                    return
                }
                decodedBase64 = await AsyncImageDecoder.shared.decode(
                    data: data, cacheKey: cacheKey, maxPixelSize: 960
                )
            }
        case .remoteURL(let url):
            let request = onOpen == nil ? ImageRequest(url: url)
                : RemoteImageRequestFactory.publicRequest(
                    url: url, longEdgeCap: MarkdownInlineImage.previewLongEdge
                )
            LazyImage(request: request) { state in
                if let loaded = state.image {
                    previewButton {
                        loaded
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 260, maxHeight: 220)
                            .clipShape(RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard))
                    }
                } else if state.error != nil {
                    HStack(spacing: OneDayMetrics.spacingXS) {
                        Image(systemName: "photo")
                        Text(image.alt.isEmpty ? "图片加载失败" : image.alt)
                    }
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .padding(OneDayMetrics.spacingSM)
                    .background(
                        DesignTokens.cardSurface,
                        in: RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard)
                    )
                } else {
                    RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard)
                        .fill(DesignTokens.cardSurface)
                        .frame(
                            width: ChatImageSizing.placeholderCardSize.width,
                            height: ChatImageSizing.placeholderCardSize.height
                        )
                        .overlay { ProgressView() }
                }
            }
            .pipeline(onOpen == nil ? .shared : OneDayImagePipelines.remote)
        case .serverPath(let path):
            ServerRemoteImage(path: path, onOpen: onOpen)
        }
    }

    @ViewBuilder
    private func previewButton<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if let onOpen {
            Button(action: onOpen) {
                content().contentShape(Rectangle())
            }
            .buttonStyle(.odPressable)
            .overlay {
                ZoomSourceAnchor(sourceID: image.viewerItem.id)
                    .allowsHitTesting(false)
            }
            .accessibilityLabel(image.alt.isEmpty ? L10n.string("图片") : image.alt)
            .accessibilityHint(L10n.string("查看大图"))
            .contentShape(Rectangle())
            .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
        } else {
            content()
        }
    }
}

#if canImport(Highlightr)
/// Highlightr 离主线程异步引擎 + NSCache 结果缓存：
/// 彻底消除滚动/流式期间在主线程同步执行 JSContext + HTML 解析导致的 15–60ms 掉帧。
/// 命中缓存 O(1) 同步直出；未命中首帧立即回退纯 Swift CodeHighlight（<0.2ms），
/// 后台串行队列算完后回填缓存并平滑替换。
private final class HighlightrCache: @unchecked Sendable {
    static let shared = HighlightrCache()

    private let resultCache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 256
        return cache
    }()
    private let queue = DispatchQueue(
        label: "com.oneday.markdown.highlightr",
        qos: .userInitiated
    )
    private var engine: Highlightr?
    private var lastDark: Bool?

    private static func cacheKey(
        code: String,
        language: String?,
        isDark: Bool
    ) -> NSString {
        let lang = language ?? "auto"
        let hash = LayoutProductKey.fnv1a(code)
        return "\(lang)|\(isDark ? 1 : 0)|\(code.count)|\(hash)" as NSString
    }

    func cachedHighlight(
        code: String,
        language: String?,
        isDark: Bool
    ) -> NSAttributedString? {
        let key = Self.cacheKey(code: code, language: language, isDark: isDark)
        return resultCache.object(forKey: key)
    }

    func highlightAsync(
        code: String,
        language: String?,
        isDark: Bool
    ) async -> NSAttributedString? {
        let key = Self.cacheKey(code: code, language: language, isDark: isDark)
        if let hit = resultCache.object(forKey: key) {
            return hit
        }
        // NSAttributedString 非 Sendable：用 @unchecked 盒跨队列，
        // 只在本高亮缓存路径使用
        struct AttrBox: @unchecked Sendable {
            let value: NSAttributedString?
        }
        let box: AttrBox = await withCheckedContinuation { continuation in
            queue.async { [self] in
                if let hit = resultCache.object(forKey: key) {
                    let copy = (hit.copy() as? NSAttributedString) ?? hit
                    continuation.resume(returning: AttrBox(value: copy))
                    return
                }
                if engine == nil {
                    engine = Highlightr()
                }
                guard let engine else {
                    continuation.resume(returning: AttrBox(value: nil))
                    return
                }
                if lastDark != isDark {
                    _ = engine.setTheme(to: isDark ? "atom-one-dark" : "atom-one-light")
                    lastDark = isDark
                }
                let result = engine.highlight(code, as: language, fastRender: true)
                if let result {
                    resultCache.setObject(result, forKey: key)
                }
                continuation.resume(returning: AttrBox(value: result))
            }
        }
        return box.value
    }
}
#endif

/// 异步代码高亮视图：首帧优先读 NSCache，未命中即时呈现纯 Swift 词法高亮（零主线程 JS 阻塞），
/// 后台 Highlightr 完成后自动更新。
private struct AsyncHighlightedCodeView: View {
    let code: String
    let language: String?
    let searchHighlightQuery: String?
    let searchIsCurrentMatch: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var asyncResult: AttributedString?

    private var isDark: Bool { colorScheme == .dark }
    private var normalizedLanguage: String? {
        CodeHighlight.normalizeLanguage(language)
    }
    private var taskKey: String {
        "\(normalizedLanguage ?? "auto")|\(isDark ? 1 : 0)|\(code.count)|\(LayoutProductKey.fnv1a(code))"
    }

    var body: some View {
        Text(renderedText)
            #if canImport(Highlightr)
            .task(id: taskKey) {
                if let cached = HighlightrCache.shared.cachedHighlight(
                    code: code,
                    language: normalizedLanguage,
                    isDark: isDark
                ) {
                    var attr = AttributedString(cached)
                    attr.font = .system(.footnote, design: .monospaced)
                    asyncResult = attr
                    return
                }
                if let built = await HighlightrCache.shared.highlightAsync(
                    code: code,
                    language: normalizedLanguage,
                    isDark: isDark
                ) {
                    guard !Task.isCancelled else { return }
                    var attr = AttributedString(built)
                    attr.font = .system(.footnote, design: .monospaced)
                    asyncResult = attr
                }
            }
            #endif
    }

    private var renderedText: AttributedString {
        let base: AttributedString
        if let asyncResult {
            base = asyncResult
        } else {
            #if canImport(Highlightr)
            if let cached = HighlightrCache.shared.cachedHighlight(
                code: code,
                language: normalizedLanguage,
                isDark: isDark
            ) {
                var attr = AttributedString(cached)
                attr.font = .system(.footnote, design: .monospaced)
                base = attr
            } else {
                base = Self.fastLexicalHighlight(code: code, language: language)
            }
            #else
            base = Self.fastLexicalHighlight(code: code, language: language)
            #endif
        }
        return Self.applyingFindHighlight(
            base,
            code: code,
            query: searchHighlightQuery,
            isCurrentMatch: searchIsCurrentMatch
        )
    }

    private static func fastLexicalHighlight(
        code: String,
        language: String?
    ) -> AttributedString {
        var result = AttributedString()
        for token in CodeHighlight.tokens(code: code, language: language) {
            var piece = AttributedString(token.text)
            piece.font = .system(.footnote, design: .monospaced)
            piece.foregroundColor = color(for: token.kind)
            result.append(piece)
        }
        return result
    }

    private static func color(for kind: CodeTokenKind) -> Color {
        switch kind {
        case .plain: return DesignTokens.primaryText
        case .keyword: return DesignTokens.codeKeyword
        case .string: return DesignTokens.codeString
        case .comment: return DesignTokens.secondaryText
        case .number: return DesignTokens.codeNumber
        }
    }

    private static func applyingFindHighlight(
        _ attributed: AttributedString,
        code: String,
        query: String?,
        isCurrentMatch: Bool
    ) -> AttributedString {
        guard let query,
              ChatFind.normalizedQuery(query) != nil
        else { return attributed }
        let ranges = ChatFind.occurrenceRanges(in: code, query: query)
        guard !ranges.isEmpty else { return attributed }
        var result = attributed
        for nsRange in ranges {
            guard let stringRange = Range(nsRange, in: code) else { continue }
            let lower = result.index(
                result.startIndex,
                offsetByCharacters: code.distance(from: code.startIndex, to: stringRange.lowerBound)
            )
            let upper = result.index(
                result.startIndex,
                offsetByCharacters: code.distance(from: code.startIndex, to: stringRange.upperBound)
            )
            result[lower..<upper].backgroundColor =
                isCurrentMatch ? DesignTokens.findMatchCurrent : DesignTokens.findMatchOther
        }
        return result
    }
}

// MARK: - 聊天页 HTML / SVG 沙盒内联预览卡（默认源码懒加载，点击「预览」按需挂载 WKWebView，零滚动卡顿）

private struct InlineWebCodeBlockCard: View {
    let code: String
    let language: String
    let kind: MarkdownText.RenderableWebKind
    let searchHighlightQuery: String?
    let searchIsCurrentMatch: Bool

    /// 默认关闭内联 WKWebView 预览：避免长列表滚动经过 HTML/SVG 代码块时同步初始化 WebContent 进程导致掉帧
    @State private var showPreview = false
    @State private var showFullscreen = false

    private var preparedHTML: String {
        switch kind {
        case .svg:
            return """
            <!doctype html>
            <html>
            <head>
            <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=5.0, user-scalable=yes">
            <style>
              html, body {
                margin: 0; padding: 12px; width: 100%; height: 100%;
                box-sizing: border-box;
                display: flex; align-items: center; justify-content: center;
                background: \(PaletteCSS.hex(DesignTokens.pageBackground, dark: false));
                overflow: hidden;
              }
              @media (prefers-color-scheme: dark) {
                html, body { background: \(PaletteCSS.hex(DesignTokens.pageBackground, dark: true)); }
              }
              svg { max-width: 100%; max-height: 100%; height: auto; display: block; }
            </style>
            </head>
            <body>\(code)</body>
            </html>
            """
        case .html:
            return code
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(
                    kind == .svg ? "SVG" : "HTML",
                    systemImage: kind == .svg ? "sparkles.rectangle.stack" : "globe"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)

                Spacer(minLength: 4)

                Button {
                    Haptics.selection()
                    withAnimation(.snappy(duration: 0.18)) {
                        showPreview.toggle()
                    }
                } label: {
                    Text(showPreview ? "源码" : "预览")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(DesignTokens.pageBackground, in: Capsule())
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)

                Button {
                    Haptics.selection()
                    showFullscreen = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DesignTokens.secondaryText)
                        .frame(width: 26, height: 26)
                        .background(DesignTokens.pageBackground, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全屏预览")
                .contentShape(Rectangle())
                .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)

                CopyButton(text: code)
            }

            if showPreview {
                ArtifactWKWebView(html: preparedHTML)
                    .frame(maxWidth: .infinity)
                    .frame(height: kind == .svg ? 220 : 280)
                    .background(DesignTokens.highlightWhite)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(DesignTokens.separator, lineWidth: 0.5)
                    }
                    .swipeReplyExcluded()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    AsyncHighlightedCodeView(
                        code: code,
                        language: language,
                        searchHighlightQuery: searchHighlightQuery,
                        searchIsCurrentMatch: searchIsCurrentMatch
                    )
                    .textSelection(.enabled)
                }
                .swipeReplyExcluded()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(OneDayMetrics.spacingSM)
        .background(
            DesignTokens.codeFill,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.codeCorner)
        )
        .fullScreenCover(isPresented: $showFullscreen) {
            NavigationStack {
                SandboxedWebArtifactPreview(
                    html: preparedHTML,
                    rawSource: code,
                    language: language
                )
                .navigationTitle(kind == .svg ? "SVG 预览" : "HTML 预览")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showFullscreen = false }
                    }
                }
            }
        }
    }
}



extension MessageQuote {
    /// 先解析再截断，避免预览在粗体、链接或代码标记中间切开。
    /// §392 收口（2026-12-05）：解析只走 Core——块经
    /// MarkdownParser、行内经 InlineRunBuilder，App 层
    /// 不再自带系统全量解析；本函数只做呈现走查，与旧
    /// 系统解析走查同口径逐字截断：块界并单空格、空白
    /// 折叠、intent 按 run 旗标回填（旧走查同样只搬
    /// intent、链接不带）。表格随全仓 Core 读法逐格成
    /// 段（旧系统解析无表格读法、管道符字面直出，此处
    /// 按现行呈现读法收敛）；代码块原文直通、不作行内
    /// 解析（旧解析代码段同样无行内 intent）。
    nonisolated func preview(maxLength: Int = 60) -> AttributedString {
        guard role == "assistant" else {
            return AttributedString(summary(maxLength: maxLength))
        }
        var units: [[InlineRun]] = []
        for block in MarkdownParser.parse(content) {
            switch block {
            case .paragraph(let text):
                units.append(InlineRunBuilder.runs(for: text))
            case .heading(let text, _):
                units.append(InlineRunBuilder.runs(for: text))
            case .code(let code, _):
                units.append(InlineRunBuilder.plainRuns(code))
            case .blockquote(let lines):
                for line in lines {
                    units.append(InlineRunBuilder.runs(for: line.text))
                }
            case .list(let items):
                for item in items {
                    if case .task(let checked) = item.marker {
                        // 旧系统解析把任务勾选框作字面
                        // 文本保留进字符流，预览同口径补回
                        units.append(
                            [InlineRun(text: checked ? "[x] " : "[ ] ")]
                                + InlineRunBuilder.runs(for: item.text)
                        )
                    } else {
                        units.append(InlineRunBuilder.runs(for: item.text))
                    }
                }
            case .table(let header, _, let rows):
                for cell in header + rows.flatMap({ $0 }) {
                    units.append(InlineRunBuilder.runs(for: cell))
                }
            case .divider:
                // 旧系统解析以 ⸻ 一字代表分割线进字符流
                units.append(InlineRunBuilder.plainRuns("⸻"))
            }
        }
        var preview = AttributedString()
        var count = 0
        var needsSpace = false
        for (index, runs) in units.enumerated() {
            if index > 0, count > 0 { needsSpace = true }
            for run in runs {
                var intent = InlinePresentationIntent()
                if run.strong { intent.insert(.stronglyEmphasized) }
                if run.emphasis { intent.insert(.emphasized) }
                if run.code { intent.insert(.code) }
                if run.strikethrough { intent.insert(.strikethrough) }
                for character in run.text {
                    if character.isWhitespace { needsSpace = count > 0; continue }
                    if count + (needsSpace ? 1 : 0) >= maxLength { preview.append(AttributedString("…")); return preview }
                    if needsSpace { preview.append(AttributedString(" ")); count += 1; needsSpace = false }
                    var piece = AttributedString(String(character))
                    if !intent.isEmpty { piece.inlinePresentationIntent = intent }
                    preview.append(piece)
                    count += 1
                }
            }
        }
        return preview
    }
}
