import OneDayCore
import OneDayDesign
import QuickLook
import SwiftUI
import UIKit

/// 聊天富内容呈现（0.8.0，P1）：工具卡片、服务端图片、
/// 全屏图片查看器、文件 QuickLook 预览。形态按《设计
/// 标准》§5.5/§5.7：工具卡统一骨架（card 面、圆角 22、
/// 内边距 15、36×36 圆角 9 图标盒＋标题＋状态 chip）；
/// 文件牌 §125 起升卡（白卡＋类型图标盒＋大小副
/// 行）；图片圆角 12 缩略、点开全屏。
/// 卡片只呈现动作与结果，不写说明性文案（红线）。

// MARK: - 工具卡

/// 工具卡（0.36.10 按诊断 D3 重做）：卡面收敛为一
/// 行——图标盒＋人话标题＋一句话摘要＋状态字；参数
/// 原文与结果全文撤出卡面、点开卡进详情区（卡内展
/// 开）。状态是卡级的：只看本卡结果回没回（Core
/// ToolCardPresentation），整轮未落定不再把已完成
/// 的卡拖回「进行中」（诊断 D2 第一名）。旧形态（整
/// 卡平铺＋结果内联＋整轮 isLive）退役。
/// plain＝组内嵌模式：无自家卡面（组卡承接），行
/// 本体与详情展开同口径。
///
/// 活动线形态（2026-11-20 结构归位·对话页，纲要
/// 原则 10、D3-4）：独立落定卡（非 plain、状态非
/// 进行中）默认压成一行活动线——类别字形＋标题＋
/// 摘要＋状态同行小字呈现、无卡面，左界与气泡正
/// 文对齐（与思考头行同为「线」族）；点开才成段
/// （发丝线下展开既有详情区）。进行中卡保持卡面
/// （过程反馈须在场）；组内嵌 plain 卡由组头承担
/// 压线、不在此列。行高合成器同口径分支在
/// ChatNativeRowHeight.toolCardHeightUncached。
struct ToolCardView: View {
    let card: ToolCard
    var plain: Bool = false
    /// 所属轮次已终局（呈现面按在飞账判定）：终局后
    /// result=nil 标已结束无结果、不再转圈冒充进行中
    var turnFinal: Bool = false
    /// §329 行状态账本（聊天列表面传入）：展开态改
    /// 存账本——行高合成器须看得见（.absolute 回
    /// 喂）；无账本环境回落本地 @State、行为不变
    var expansionKey: String? = nil
    var ledger: ChatRowStateLedger? = nil
    @State private var localExpanded = false
    /// H3 B3：参数 JSON 默认折叠——详情区只显
    /// 摘要行，点按才展全文。
    @State private var showFullArguments = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool {
        if let ledger, let expansionKey {
            return ledger.expansionOverride(
                for: expansionKey
            ) ?? false
        }
        return localExpanded
    }

    private func setExpanded(_ value: Bool) {
        if let ledger, let expansionKey {
            ledger.setExpansion(value, for: expansionKey)
        } else {
            localExpanded = value
        }
    }

    private var state: ToolCardPresentation.State {
        ToolCardPresentation.state(of: card, turnFinal: turnFinal)
    }

    /// 活动线形态判据（与行高合成器同口径单点）：
    /// 独立卡＋已落定（成功/失败）才压线；进行中与
    /// 组内嵌恒走卡面/行本体
    private var usesLineForm: Bool {
        !plain && state != .running
    }

    var body: some View {
        if usesLineForm {
            lineBody
        } else {
            cardBody
        }
    }

    /// 活动线形态：头行一线（默认）＋展开成段（详
    /// 情区与卡面展开同体，见 detailBody）
    private var lineBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(
                    MotionTokens.resolved(
                        MotionTokens.swap, reduceMotion: reduceMotion
                    )
                ) {
                    setExpanded(!expanded)
                }
            } label: {
                lineContent
            }
            .buttonStyle(.odPressable)
            .accessibilityLabel(
                "\(card.title)，\(ToolCardPresentation.statusLine(of: card, turnFinal: turnFinal))"
            )
            .accessibilityHint(expanded ? "收起详情" : "展开详情")
            if expanded {
                Rectangle()
                    .fill(DesignTokens.separator)
                    .frame(height: 1)
                    .padding(.top, OneDayMetrics.spacingS)
                detailBody
                    .padding(.top, OneDayMetrics.spacingS)
            }
        }
        .padding(.leading, OneDayMetrics.bubblePaddingH)
    }

    /// 活动线头行：类别字形＋标题＋摘要＋状态，一
    /// 行小字、无卡面；命中域纵向补到 minTapTarget
    /// （与思考头行同式：视觉一行、命中 44）
    private var lineContent: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            Image(systemName: card.category.symbol)
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
                .accessibilityHidden(true)
            Text(card.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(DesignTokens.primaryText)
                .lineLimit(1)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            lineStatusMark
        }
        .frame(minHeight: OneDayMetrics.minTapTarget)
        .contentShape(Rectangle())
    }

    /// 活动线状态字：失败恒显徽标（失败不隐藏，与
    /// 组头口径同）；成功＝展开指示 chevron
    @ViewBuilder
    private var lineStatusMark: some View {
        switch state {
        case .failed:
            Text("失败")
                .font(.badgeOnly.weight(.medium))
                .foregroundStyle(DesignTokens.danger)
                .padding(.horizontal, 7)
                .padding(.vertical, OneDayMetrics.stackGap)
                .background(
                    DesignTokens.dangerSurface,
                    in: Capsule()
                )
        case .endedNoResult:
            Text("无结果")
                .font(.badgeOnly.weight(.medium))
                .foregroundStyle(DesignTokens.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, OneDayMetrics.stackGap)
                .background(
                    DesignTokens.cardSurface,
                    in: Capsule()
                )
        case .succeeded, .running:
            Image(
                systemName: expanded ? "chevron.up" : "chevron.down"
            )
            .font(.system(size: FrameworkIcon.miniGlyphSize, weight: .semibold))
            .foregroundStyle(DesignTokens.secondaryText)
            .accessibilityHidden(true)
        }
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(
                    MotionTokens.resolved(
                        MotionTokens.swap, reduceMotion: reduceMotion
                    )
                ) {
                    setExpanded(!expanded)
                }
            } label: {
                rowContent
            }
            .buttonStyle(.odPressable)
            .accessibilityLabel(
                "\(card.title)，\(ToolCardPresentation.statusLine(of: card, turnFinal: turnFinal))"
            )
            if expanded {
                Rectangle()
                    .fill(DesignTokens.separator)
                    .frame(height: 1)
                    .padding(.top, OneDayMetrics.spacingS)
                detailBody
                    .padding(.top, OneDayMetrics.spacingS)
            }
        }
        .padding(plain ? 0 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if !plain {
                RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard
                )
                .fill(DesignTokens.pageBackground)
            }
        }
        .overlay {
            if !plain {
                RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard
                )
                .stroke(DesignTokens.separator, lineWidth: 1)
            }
        }
    }

    /// 一行本体：图标盒 36＋标题/摘要两行字＋状态字
    private var rowContent: some View {
        HStack(alignment: .center, spacing: OneDayMetrics.spacingS) {
            RoundedRectangle(cornerRadius: OneDayMetrics.radiusTile)
                .fill(card.category.tint)
                .frame(width: 36, height: 36)
                .overlay {
                    Image(systemName: card.category.symbol)
                        .font(.system(size: FrameworkIcon.cardGlyphSize, weight: .regular))
                        .foregroundStyle(DesignTokens.primaryText)
                }
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                Text(card.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: OneDayMetrics.spacingS)
            statusMark
        }
        .contentShape(Rectangle())
    }

    /// 副行：参数摘要优先（浏览器卡用页面 URL，与旧
    /// 地址行口径同）；无摘要时成功无输出显「（无输
    /// 出）」、失败显原因首行（诊断 D3-7/D3-9）
    private var subtitle: String {
        if let pageLine = browserPageLine { return pageLine }
        if !card.summary.isEmpty { return card.summary }
        switch state {
        case .succeeded:
            return ToolResultUnwrap.isMeaningless(card.result ?? "")
                ? "（无输出）" : ""
        case .failed:
            return ToolCardPresentation.firstMeaningfulLine(
                of: card.result
            ) ?? ""
        case .running:
            return ""
        case .endedNoResult:
            return "已结束，无结果"
        }
    }

    /// 状态字（卡级）：进行中＝转圈＋「进行中」（只
    /// 在本卡结果未回时）；失败＝失败徽标；其余＝展
    /// 开指示 chevron（可点必有指示，宪法 §9）
    @ViewBuilder
    private var statusMark: some View {
        switch state {
        case .running:
            HStack(spacing: OneDayMetrics.iconTextGap) {
                ProgressView()
                    .controlSize(.mini)
                Text("进行中")
                    .font(.badgeOnly)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        case .failed:
            Text("失败")
                .font(.badgeOnly.weight(.medium))
                .foregroundStyle(DesignTokens.danger)
                .padding(.horizontal, 7)
                .padding(.vertical, OneDayMetrics.stackGap)
                .background(
                    DesignTokens.dangerSurface,
                    in: Capsule()
                )
        case .endedNoResult:
            Text("已结束，无结果")
                .font(.badgeOnly)
                .foregroundStyle(DesignTokens.secondaryText)
        case .succeeded:
            Image(
                systemName: expanded ? "chevron.up" : "chevron.down"
            )
            .font(.system(size: FrameworkIcon.miniGlyphSize, weight: .semibold))
            .foregroundStyle(DesignTokens.secondaryText)
            .accessibilityHidden(true)
        }
    }

    /// 详情区：参数原文＋结果全文＋工具原名（英文短
    /// 名只进这里，诊断 D3-3）。直播卡结果是 events
    /// 预览、落定后由 transcript 全文替换（呈现层不
    /// 标注两者区别，口径在 Core unwrap 归一）
    private var detailBody: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            if let arguments = card.arguments, !arguments.isEmpty {
                // H3 B3：参数全文默认不展——折叠态只显
                // 摘要行（terminal/execute_code 同此，
                // 只显摘要不显命令/代码原文）；点按才
                // 展完整 JSON。
                if showFullArguments {
                    detailField(
                        "参数", text: Self.prettyArguments(arguments),
                        monospaced: true
                    )
                } else if !card.summary.isEmpty {
                    detailField(
                        "参数", text: card.summary, monospaced: false
                    )
                }
                Button {
                    showFullArguments.toggle()
                } label: {
                    Text(
                        L10n.string(
                            showFullArguments
                                ? "收起参数" : "查看全部参数"
                        )
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DesignTokens.accent)
                }
                .buttonStyle(.plain)
                .accessibilityHint(
                    L10n.string(
                        showFullArguments
                            ? "点按收起完整参数"
                            : "点按展开完整参数"
                    )
                )
            } else if !card.summary.isEmpty {
                detailField("参数", text: card.summary, monospaced: false)
            }
            if let result = card.result {
                detailField(
                    "结果",
                    text: ToolResultUnwrap.isMeaningless(result)
                        ? "（无输出）" : result,
                    monospaced: card.category == .terminal
                )
            } else {
                detailField(
                    "结果",
                    text: state == .endedNoResult
                        ? "已结束，无结果" : "进行中",
                    monospaced: false
                )
            }
            HStack(spacing: OneDayMetrics.iconTextGap) {
                Text("工具名")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(DesignTokens.secondaryText)
                Text(
                    ToolCardClassifier.shortName(
                        forToolName: card.toolName
                    )
                )
                .font(DesignTokens.codeCaption)
                .foregroundStyle(DesignTokens.secondaryText)
                .textSelection(.enabled)
            }
        }
    }

    private func detailField(
        _ label: String, text: String, monospaced: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(DesignTokens.secondaryText)
            Text(text)
                .font(
                    monospaced
                        ? .system(.caption, design: .monospaced)
                        : .caption
                )
                .foregroundStyle(DesignTokens.primaryText)
                .textSelection(.enabled)
        }
    }

    /// 参数详情排版：JSON 能解则美化（键序稳定），
    /// 解不出原文呈现——不丢内容
    private static func prettyArguments(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(
                  with: data
              ),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: object,
                  options: [.prettyPrinted, .sortedKeys,
                            .withoutEscapingSlashes]
              ),
              let text = String(data: pretty, encoding: .utf8)
        else { return raw }
        return text
    }

    /// 浏览器导航结果首行形态（生产实查）：
    /// "Page: Example Domain (https://example.com/)" →
    /// 副行只出 URL（标题在结果正文里已有，不重复）
    private var browserPageLine: String? {
        guard card.category == .browser,
              let result = card.result,
              result.hasPrefix("Page: "),
              let open = result.firstIndex(of: "("),
              let close = result.firstIndex(of: ")"),
              open < close else { return nil }
        let url = String(result[result.index(after: open)..<close])
        return url.hasPrefix("http") ? url : nil
    }
}

/// 工具组（0.36.10，诊断 D3-8）：同轮连续 ≥2 张卡
/// 收成一组——组头一行（Core groupHeader：总数＋
/// 命运分布，失败不隐藏），默认收起；点开组逐卡一
/// 行（ToolCardView plain 模式），逐卡再点开各自详
/// 情。单卡轮次不走本组件、保持单行卡
struct ToolCardGroupView: View {
    let cards: [ToolCard]
    /// 所属轮次已终局（同 ToolCardView.turnFinal）
    var turnFinal: Bool = false
    /// §329 行状态账本（同 ToolCardView）：组展开
    /// 存账本、组内逐卡键＝组键/卡 id（ChatRow-
    /// StateKeys.toolGroupCard 单点派生）
    var expansionKey: String? = nil
    var ledger: ChatRowStateLedger? = nil
    @State private var localExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool {
        if let ledger, let expansionKey {
            return ledger.expansionOverride(
                for: expansionKey
            ) ?? false
        }
        return localExpanded
    }

    private func setExpanded(_ value: Bool) {
        if let ledger, let expansionKey {
            ledger.setExpansion(value, for: expansionKey)
        } else {
            localExpanded = value
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(
                    MotionTokens.resolved(
                        MotionTokens.swap, reduceMotion: reduceMotion
                    )
                ) {
                    setExpanded(!expanded)
                }
            } label: {
                HStack(spacing: OneDayMetrics.spacingS) {
                    RoundedRectangle(cornerRadius: OneDayMetrics.radiusTile)
                        .fill(DesignTokens.fieldFill)
                        .frame(width: 36, height: 36)
                        .overlay {
                            Image(
                                systemName: "wrench.and.screwdriver"
                            )
                            .font(
                                .system(size: FrameworkIcon.cardGlyphSize, weight: .regular)
                            )
                            .foregroundStyle(DesignTokens.primaryText)
                        }
                    Text(ToolCardPresentation.groupHeader(
                            cards: cards, turnFinal: turnFinal
                        ))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: OneDayMetrics.spacingS)
                    if cards.contains(where: {
                        ToolCardPresentation.state(
                            of: $0, turnFinal: turnFinal
                        ) == .running
                    }) {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Image(
                        systemName: expanded
                            ? "chevron.up" : "chevron.down"
                    )
                    .font(.system(size: FrameworkIcon.miniGlyphSize, weight: .semibold))
                    .foregroundStyle(DesignTokens.secondaryText)
                    .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.odPressable)
            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(cards.enumerated()), id: \.element.id) {
                        index, card in
                        if index > 0 {
                            Rectangle()
                                .fill(DesignTokens.separator)
                                .frame(height: 1)
                                .padding(
                                    .vertical, OneDayMetrics.spacingS
                                )
                        }
                        ToolCardView(
                            card: card, plain: true,
                            turnFinal: turnFinal,
                            expansionKey: expansionKey.map {
                                ChatRowStateKeys.toolGroupCard(
                                    groupKey: $0,
                                    cardID: card.id
                                )
                            },
                            ledger: ledger
                        )
                    }
                }
                .padding(.top, OneDayMetrics.spacingS)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(
                cornerRadius: OneDayMetrics.radiusCard
            )
        )
        .overlay {
            RoundedRectangle(
                cornerRadius: OneDayMetrics.radiusCard
            )
            .stroke(DesignTokens.separator, lineWidth: 1)
        }
    }
}

extension ToolCardCategory {
    var symbol: String {
        switch self {
        case .browser: return "globe"
        case .desktop: return "desktopcomputer"
        case .search: return "magnifyingglass"
        case .file: return "doc"
        case .terminal: return "terminal"
        case .memory: return "brain"
        case .skill: return "puzzlepiece.extension"
        case .vision: return "eye"
        case .task: return "checklist"
        case .connection: return "cable.connector"
        case .device: return "iphone"
        case .other: return "wrench.and.screwdriver"
        }
    }

    var tint: Color {
        switch self {
        case .browser: return DesignTokens.cardSurface
        case .desktop: return DesignTokens.cardSurface
        case .search: return DesignTokens.cardSurface
        case .file: return DesignTokens.cardSurface
        case .terminal: return DesignTokens.cardSurface
        case .memory: return DesignTokens.cardSurface
        case .skill: return DesignTokens.cardSurface
        case .vision: return DesignTokens.cardSurface
        case .task: return DesignTokens.cardSurface
        case .connection: return DesignTokens.cardSurface
        case .device: return DesignTokens.cardSurface
        case .other: return DesignTokens.fieldFill
        }
    }
}

// MARK: - 服务端图片

/// （§144：进程内字节缓存 ServerImageCache 已退役——
/// 取图收编 RemoteImagePipeline 三级缓存：内存已解码
/// 图／磁盘变体字节／变体端点，键带档位、全仓同源。）

/// 历史消息里的服务端图片缩略：经统一管线取 360 档
struct ServerRemoteImage: View {
    let path: String
    var onOpen: (() -> Void)? = nil
    @Environment(AppState.self) private var appState
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                // §130：已发图固定高度卡（Core
                // ChatImageSizing）——卡高恒定 190、
                // 卡宽按比例钳制 [96, 260]，图居中完
                // 整显示不裁切、图窄于卡时两侧露
                // bubbleFill 底；本处一改同时覆盖用
                // 户与助手两侧的远端图。旧 0.36.19
                // 双封盒（220×240、呈现尺寸随图比例
                // 变）口径作废
                let cardSize = ChatImageSizing.cardSize(
                    for: image.size
                )
                let fittedSize = ChatImageSizing.fittedSize(
                    for: image.size,
                    in: cardSize
                )
                let preview = ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .frame(
                            width: fittedSize.width,
                            height: fittedSize.height
                        )
                }
                .frame(
                    width: cardSize.width,
                    height: cardSize.height
                )
                .background(
                    DesignTokens.cardSurface,
                    in: RoundedRectangle(
                        cornerRadius: OneDayMetrics.radiusCard
                    )
                )
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: OneDayMetrics.radiusCard
                    )
                )
                .overlay {
                    ZoomSourceAnchor(
                        sourceID: ChatImageViewerItem(source: .remotePath(path)).id
                    )
                    .allowsHitTesting(false)
                }
                if let onOpen {
                    Button(action: onOpen) { preview.contentShape(Rectangle()) }
                        .buttonStyle(.odPressable)
                        .accessibilityLabel(A11yText.imageLabel(fileName: (path as NSString).lastPathComponent))
                        .accessibilityHint(L10n.string("查看大图"))
                } else {
                    preview
                }
            } else if failed {
                // §130：失败态同卡尺寸（占位卡口
                // 径 190 高），不再随文案宽高变
                // 基础止血包（P8）：失败卡可点重试——
                // 高优先级手势抢在调用方的「点开查看
                // 器」之前（失败图没东西可看，先重试）；
                // 旧口径 failed 置真即锁死、本视图内永
                // 不重试，只能滑出屏靠视图重建碰运气
                ZStack {
                    HStack(spacing: OneDayMetrics.rowInnerGap) {
                        Image(systemName: "photo")
                        Text(L10n.string("图片加载失败"))
                        Image(systemName: "arrow.clockwise")
                    }
                    .font(.caption)
                    // 0.23.0（审计 C4）：本字落在
                    // bubbleFill 填充面上——
                    // inkSecondary 在其上实算 4.29:1
                    // 压线下，换填充面专用加深档
                    // inkSecondaryOnFill（≈5.2:1）
                    .foregroundStyle(DesignTokens.secondaryText)
                }
                .frame(
                    width: ChatImageSizing.placeholderCardSize.width,
                    height: ChatImageSizing.placeholderCardSize.height
                )
                .background(
                    DesignTokens.cardSurface,
                    in: RoundedRectangle(
                        cornerRadius: OneDayMetrics.radiusCard
                    )
                )
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: OneDayMetrics.radiusCard
                    )
                )
                .contentShape(Rectangle())
                .highPriorityGesture(
                    TapGesture().onEnded {
                        Task { await retryLoad() }
                    }
                )
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(L10n.string("点按重新加载图片"))
            } else {
                // §130：加载占位同卡高（190），消除
                // 旧 220×150 占位 → 实际高度的跳变；
                // 比例未知，卡宽取占位口径
                RoundedRectangle(
                    cornerRadius: OneDayMetrics.radiusCard
                )
                .fill(DesignTokens.cardSurface)
                .frame(
                    width: ChatImageSizing.placeholderCardSize.width,
                    height: ChatImageSizing.placeholderCardSize.height
                )
                .overlay { ProgressView() }
            }
        }
        .task(id: path) { await load() }
    }

    private func load(force: Bool = false) async {
        // §144：管线内存命中即出图（同一路径只取一次的
        // 旧缓存语义由管线同键合并＋三级缓存接替）
        if let hit = RemoteImagePipeline.shared.memoryImage(
            path: path, mtime: 0, tier: .thumb) {
            image = hit
            return
        }
        guard image == nil, !failed else { return }
        let loaded = await RemoteImagePipeline.shared.image(
            path: path, mtime: 0, tier: .thumb,
            config: appState.config, force: force
        ) {
            try? await appState.performAdmin { client, config in
                try await client.fileData(
                    config: config, path: path)
            }
        }
        if let loaded {
            image = loaded
        } else {
            failed = true
        }
    }

    /// 失败重试（基础止血包 P8）：清失败标记重走
    /// load()——管线三级缓存原样复用（命中即出图、
    /// 未命中重新取回），不在此处另开取图路。
    /// 2026-12-02 卡顿卡死批：用户点按是显式重试，
    /// 走 force 绕过管线失败退避账（自动重建/出现
    /// 的重取才受退避约束）
    private func retryLoad() async {
        failed = false
        await load(force: true)
    }
}

// MARK: - 全屏图片查看器

/// 全屏查看载荷：本地字节（刚发送的消息）或服务端路径
/// （历史消息，查看器内取回）。0.36.4 起它是集合元
/// 素（ImageViewerView 的 items）——单图呈现退役，
/// 单图场景即一条集合。
struct ChatImageViewerItem: Identifiable, Hashable {
    enum Source: Hashable {
        case data(Data)
        case remotePath(String)
        case publicURL(URL, previewLongEdge: Int)
    }

    let source: Source
    /// 远端文件的修改时间（§144 缓存键用）：文件面条目
    /// 带真值、聊天图拿不到以 0 占位（一次性文件为主，
    /// 写一次读多次，可接受）
    var mtime: Double = 0

    var id: String {
        switch source {
        case .data(let data):
            return "local-\(data.count)-\(data.hashValue)"
        case .remotePath(let path):
            return "remote-\(path)"
        case .publicURL(let url, _):
            return "public-\(url.absoluteString)"
        }
    }
}

/// （ImageFullScreenView 已于 0.36.4 退役：单图黑
/// 底查看器被 ImageViewerView 取代——集合分页＋卡
/// 态/沉浸双态＋系统转场，见 ImageViewerView.swift。
/// 本段只留墓碑防后人误以为还有第二套查看器。）

/// UIScrollView 缩放承载：min 1×／max 4×，双击在点位
/// 放大到 2.5×、已放大则复原。0.36.4 增补两件（图
/// 片查看器双态用）：单击回调（须等双击落空才触
/// 发——识别器失败依赖在此配好，宿主不自理）与缩
/// 放复位令牌（令牌变化且正放大时拉回 1×，供卡
/// 态恒 1× 呈现）。
/// 缩放承载（2026-12-04 第二次真机返工）：几何归组件
/// 自己，不再由 SwiftUI 算好尺寸再喂进来。
///
/// 前两版为什么都不对：fitted 尺寸在 SwiftUI 侧算、
/// 由 `.frame(width:height:)` 落给承载，而 UIKit 的
/// bounds 要到下一轮 layout 才更新——两套时钟。第一
/// 版只按首轮 bounds 落图帧，图铺在更小的承载里被裁
/// 成中间一条；第二版在 layoutSubviews 里补帧，但
/// 「卡算多大」仍取决于 GeometryReader 当时读到的
/// 容器尺寸，卡与图各算一次，246pt 的卡配 402pt 的
/// 图照样出现。
///
/// 本版照 OpenBot 查看器的结构（chat/components/
/// image-viewer.tsx：frame 定 fit 矩形＋圆角，picture
/// 在框内 cover）：承载持一张卡（cardView，圆角白
/// 底），卡帧＝图按 fitWithin 装进 box 的矩形，图帧
/// 恒等于卡帧。box＝bounds 去内边（卡态左右 16、
/// 上下让出 chrome 与安全区；沉浸态 .zero）。只有一个
/// 几何主人、只有一个时点（layoutSubviews），不存在
/// 两套尺寸对不齐。
///
/// 放大态不接管（平移与缩放帧归 scrollView）；缩放复
/// 位后补一次 layout 把卡帧拉回。
final class ZoomableScrollView: UIScrollView {
    /// 圆角白底卡：图的容器，也是缩放视图本体（缩放
    /// 连卡一起放大，与 OpenBot 的 frameStyle 同构）
    let cardView = UIView()
    /// 图面：contentMode = scaleAspectFill，帧恒等于
    /// 卡帧（卡帧已按图宽高比拟合，cover 不裁内容）
    let imageView = UIImageView()

    /// 卡态内边（沉浸态 .zero）：左右 16、上下 chrome
    /// 让位。安全区在 layout 时由 window 叠上
    var contentInsets: UIEdgeInsets = .zero
    /// 卡圆角（沉浸态 0）
    var cardCornerRadius: CGFloat = 0
    /// 图的自然尺寸（updateUIView 每次写入）
    var imageSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentInsetAdjustmentBehavior = .never
        cardView.clipsToBounds = true
        addSubview(cardView)
        imageView.contentMode = .scaleAspectFill
        cardView.addSubview(imageView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // 安全区只在挂到 window 后才有值；挂载/换屏
        // 各补一次布局（否则首帧按 0 安全区落位，
        // 图会顶进刘海）
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard zoomScale <= 1.01 else { return }
        let safe = window?.safeAreaInsets ?? safeAreaInsets
        let box = bounds.inset(by: UIEdgeInsets(
            top: contentInsets.top + safe.top,
            left: contentInsets.left + safe.left,
            bottom: contentInsets.bottom + safe.bottom,
            right: contentInsets.right + safe.right
        ))
        let fitted = ImageViewerLayout.fittedSize(
            imageWidth: imageSize.width,
            imageHeight: imageSize.height,
            maxWidth: max(box.width, 1),
            maxHeight: max(box.height, 1)
        )
        let card = CGRect(
            x: box.midX - fitted.width / 2,
            y: box.midY - fitted.height / 2,
            width: fitted.width,
            height: fitted.height
        )
        if cardView.frame != card { cardView.frame = card }
        if cardView.layer.cornerRadius != cardCornerRadius {
            cardView.layer.cornerRadius = cardCornerRadius
        }
        if imageView.frame != cardView.bounds {
            imageView.frame = cardView.bounds
        }
        if contentSize != bounds.size { contentSize = bounds.size }
    }
}

struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    @Binding var isZoomed: Bool
    var resetToken: Int = 0
    var onSingleTap: (() -> Void)? = nil
    /// §144：换图时交叉淡变（查看器 1080 档网络新到时
    /// 用；时长对齐 MotionTokens.swap 的 0.2；2048 静
    /// 默换图与原图补齐不走此位、直接替换）
    var crossfadeOnSwap: Bool = false
    /// 卡态内边（沉浸态 .zero）；卡帧由承载按它算
    var contentInsets: UIEdgeInsets = .zero
    /// 卡圆角（沉浸态 0）
    var cardCornerRadius: CGFloat = 0
    /// 卡底色（沉浸态 .clear——黑底上不许盖白）
    var cardBackground: Color = .clear

    func makeUIView(context: Context) -> ZoomableScrollView {
        let scrollView = ZoomableScrollView()
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.delegate = context.coordinator
        scrollView.backgroundColor = .clear
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.imageView.image = image
        // 首帧就按图尺寸落卡：makeUIView 与
        // updateUIView 之间可能先跑一轮 layout，
        // 不预置会先闪一张方图
        scrollView.imageSize = image.size
        context.coordinator.imageView = scrollView.imageView
        context.coordinator.zoomView = scrollView.cardView
        context.coordinator.lastResetToken = resetToken
        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleSingleTap(_:))
        )
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)
        return scrollView
    }

    func updateUIView(_ scrollView: ZoomableScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        var geometryChanged = false
        if scrollView.contentInsets != contentInsets {
            scrollView.contentInsets = contentInsets
            geometryChanged = true
        }
        if scrollView.cardCornerRadius != cardCornerRadius {
            scrollView.cardCornerRadius = cardCornerRadius
            geometryChanged = true
        }
        let background = UIColor(cardBackground)
        if scrollView.cardView.backgroundColor != background {
            scrollView.cardView.backgroundColor = background
            geometryChanged = true
        }
        if resetToken != context.coordinator.lastResetToken {
            context.coordinator.lastResetToken = resetToken
            geometryChanged = true
        }
        // 卡↔沉浸换几何时先把缩放拉回 1×——否则
        // scrollView 会把旧缩放帧套到新卡上
        if geometryChanged, scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1, animated: false)
            isZoomed = false
        }
        guard let imageView = context.coordinator.imageView
        else { return }
        // §144：图面换档必须在此落位——旧实现从不回写
        // imageView.image，首显靠宿主分支切换时新建承
        // 载、已在树上的查看器换图永不生效（递进链的
        // 前置缺口，本包补上）
        if imageView.image !== image {
            if crossfadeOnSwap {
                UIView.transition(
                    with: imageView, duration: 0.2,
                    options: [.transitionCrossDissolve]
                ) {
                    imageView.image = image
                }
            } else {
                imageView.image = image
            }
        }
        scrollView.imageSize = image.size
        scrollView.setNeedsLayout()
        // 卡↔沉浸换几何沿用 swap 令牌（宿主那层
        // .animation(value: mode) 只动得了 SwiftUI 的
        // 底色，UIKit 的卡帧得自己动，否则底色在
        // 淡、卡在硬跳）
        if geometryChanged, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: MotionTokens.swapDuration,
                delay: 0, options: [
                    .curveEaseInOut, .beginFromCurrentState,
                    .allowUserInteraction,
                ]
            ) {
                scrollView.layoutIfNeeded()
            }
        } else {
            scrollView.layoutIfNeeded()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isZoomed: $isZoomed)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var imageView: UIImageView?
        var zoomView: UIView?
        var onSingleTap: (() -> Void)?
        var lastResetToken = 0
        private let isZoomed: Binding<Bool>

        init(isZoomed: Binding<Bool>) {
            self.isZoomed = isZoomed
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            zoomView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            isZoomed.wrappedValue = scrollView.zoomScale > 1.05
        }

        @objc func handleSingleTap(
            _ gesture: UITapGestureRecognizer
        ) {
            onSingleTap?()
        }

        @objc func handleDoubleTap(
            _ gesture: UITapGestureRecognizer
        ) {
            guard let scrollView = gesture.view as? UIScrollView,
                  let zoomView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1, animated: true)
                return
            }
            // 缩放矩形取 zoomView（卡）的坐标系与尺寸：
            // 卡帧不等于 bounds（卡态左右 16、上下让
            // chrome），按 bounds 算会把放大中心推偏
            let point = gesture.location(in: zoomView)
            let scale: CGFloat = 2.5
            let size = CGSize(
                width: zoomView.bounds.width / scale,
                height: zoomView.bounds.height / scale
            )
            let rect = CGRect(
                x: point.x - size.width / 2,
                y: point.y - size.height / 2,
                width: size.width, height: size.height
            )
            scrollView.zoom(to: rect, animated: true)
        }
    }
}

// MARK: - 文件牌与 QuickLook 预览

/// 文件卡（§125 升卡——设计标准 §5.5 FileChip 原式
/// 修订声明见 DESIGN §125：天蓝胶囊＋通用 doc 图标
/// 退役）：白卡（surface 底、圆角 16、内边距 12×10、
/// 随气泡宽，用户/助手两侧同形）＝40pt 类型图标盒
/// （FileIconBox 单源表）＋文件名（.body semibold、
/// 至多 2 行）＋副行「类型 · 大小」。大小只来自
/// FileMetadataStore 的实测回填（发送记账/父目录
/// 列表回读），拿不到只显类型、不编造。
///
/// §131 翻案（用户 2026-11-11 15:13 拍板「对齐」，
/// §125「不设卡级按钮」口径作废）：卡右加「···」
/// 钮——卡级动作入口（对差表 D3），动作集与文件页
/// 行/长按同源同序（FileActionPolicy.menuActions
/// 单源，不另立第二套）；卡主体点击仍走 onOpen、
/// 长按仍沿用消息菜单，两路并存。大小回读改走
/// ensureSize（D1：可见即回读一趟，不再等打开页
/// 才补；单试口径见 FileMetadataStore）。
/// 文件卡几何：最大宽 280pt，48×56pt 视觉位，
/// 12pt 内距与列间距。行高公式与卡片共同读取这组值。
enum FileCardMetrics {
    static let cardWidth: CGFloat = 280
    static let visualWidth: CGFloat = 48
    static let visualHeight: CGFloat = 56
    static let trailingAccessoryWidth: CGFloat = 16
    static let horizontalPadding: CGFloat = 12
    static let verticalPadding: CGFloat = 10
    static let columnSpacing: CGFloat = 12
}

/// 聊天文件卡：独立文件预览卡，缩略图与类型图标在左，
/// 文件名及类型/大小在中，打开箭头在右；长按提供文件动作。
/// ①类（Muse 渲染集合：PDF/DOCX/图片/视频/HTML）
/// 视觉位出真缩略（系统管线生成、失败留图标，不冒
/// 充）；②类出扁平类型图标。下载状态学 TG 状态机
/// （ChatFileStore）：右侧显示下载、进度、打开或重试；整卡
/// 点按分流（下载中取消、未下载开下并续开、已下载
/// 打开、失败重试）
@MainActor
@Observable
final class OutgoingFileUpload {
    struct File {
        let name: String
        let size: Int
    }

    let files: [File]
    private(set) var completedCount = 0
    private(set) var activeIndex: Int?
    private(set) var percent: Int?

    init(files: [File]) {
        self.files = files
    }

    func begin(_ index: Int) {
        activeIndex = index
        percent = nil
    }

    func report(_ fraction: Double, for index: Int) {
        guard activeIndex == index, fraction.isFinite else { return }
        let next = Int((min(max(fraction, 0), 1) * 100).rounded(.down))
        if percent.map({ next > $0 }) ?? true { percent = next }
    }

    func finish(_ index: Int) {
        activeIndex = nil
        completedCount = index + 1
    }

    func stop() {
        activeIndex = nil
    }
}

struct FileChip: View {
    @Environment(AppState.self) private var appState

    @MainActor
    struct PendingUpload {
        let upload: OutgoingFileUpload
        let index: Int
        let sendState: ChatSendState?

        var file: OutgoingFileUpload.File { upload.files[index] }
        var isActive: Bool { sendState == .uploading && upload.activeIndex == index }
        var percent: Int? { isActive ? upload.percent : nil }

        var status: String {
            if index < upload.completedCount { return L10n.string("已上传") }
            if sendState == .failed { return L10n.string("等待重试") }
            if let percent {
                return percent == 100 ? L10n.string("正在确认…") : (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)))
            }
            return isActive ? L10n.string("准备上传…") : L10n.string("等待上传")
        }
    }

    let path: String
    let pendingUpload: PendingUpload?
    let onOpen: () -> Void

    private let name: String
    init(path: String, registeredName: String? = nil, pendingUpload: PendingUpload? = nil, onOpen: @escaping () -> Void) {
        self.path = path
        self.name = FileOpenTarget.deliveryName(path: path, registered: registeredName)
        self.pendingUpload = pendingUpload
        self.onOpen = onOpen
    }

    @State private var shareItem: FileShareItem?
    @State private var deletePending = false
    @State private var notice: String?
    @State private var thumbnail: UIImage?

    private var store: ChatFileStore { .shared }

    /// 策略表用的合成条目：只有路径与（已回填的）大
    /// 小是实测，其余按名称口径推导——与 FileOpen-
    /// Target.workspaceEntry 同法，不冒充服务器回读
    private var entry: WorkspaceFileEntry {
        WorkspaceFileEntry(
            name: name, path: path, isDirectory: false,
            size: FileMetadataStore.shared.metadata(for: path)?.size,
            mtime: nil, mimeType: nil
        )
    }

    private var actions: [FileItemAction] {
        FileActionPolicy.menuActions(for: entry)
    }

    private var fileState: ChatFileStore.State {
        store.state(for: path)
    }

    /// 大厂聊天流收口：只对肉眼可辨认的 图片/视频/PDF
    /// 出真缩略图；撤掉 Word/HTML 静默后台下载，其余
    /// 类型统一走清晰扁平矢量图标
    private var isRenderableKind: Bool {
        switch entry.mediaKind {
        case .image, .video: return true
        case .audio: return false
        case nil: break
        }
        return FileActionPolicy.category(
            forFileName: name, mediaKind: entry.mediaKind
        ) == .pdf
    }

    private var subtitle: String {
        if let pendingUpload {
            return "\(FileSizeText.compact(Int64(pendingUpload.file.size))) · \(pendingUpload.status)"
        }
        switch fileState {
        case .downloading(let received, let expected):
            if expected > 0 {
                return "\(FileSizeText.compact(received))"
                    + " / \(FileSizeText.compact(expected))"
            }
            return "下载中…"
        case .failed:
            return "下载失败 · 点按重试"
        case .ready:
            let size = FileMetadataStore.shared.metadata(for: path)?.size
                .map(FileSizeText.compact)
            return [DeliverableFileType.label(forFileName: name), size]
                .compactMap { $0 }.joined(separator: " · ")
        case .idle:
            let size = FileMetadataStore.shared.metadata(for: path)?.size
                .map(FileSizeText.compact)
            return [DeliverableFileType.label(forFileName: name), size, "点按打开"]
                .compactMap { $0 }.joined(separator: " · ")
        }
    }

    var body: some View {
        if let pendingUpload {
            cardBody
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(name))
                .accessibilityValue(Text(subtitle))
                .accessibilityIdentifier("chat.outgoingFile.\(pendingUpload.index)")
        } else {
            remoteCard
        }
    }

    private var remoteCard: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
            // 2026-12-06 展开卡退役：点文件卡直接走点按分流（tap()：下载中点按取消／就绪打开／
            // 未下载先下后开），不再弹自定义展开卡（卡里详情只是把文件名＋副行又贴了一遍＋一个
            // “打开”钮，还多等 600ms）。cardBody 本身无内层 Button，onTapGesture 与卡片同款手势。
            cardBody
                .onTapGesture { tap() }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text(verbatim: "\(name)，\(subtitle)"))
                .accessibilityHint(Text(accessibilityActionHint))
            .contextMenu {
                actionItems
            }
            if let notice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .task(id: path) {
            await FileMetadataStore.shared.ensureSize(
                path: path, appState: appState
            )
            await loadThumbnail()
        }
        .sheet(item: $shareItem) { item in
            FileShareSheet(url: item.url)
        }
        .confirmAlert(
            isPresented: $deletePending,
            title: "删除「\(name)」？",
            message: "删除后无法恢复。",
            actionTitle: "删除"
        ) {
            Haptics.impact(.heavy)
            Task { await deleteFile() }
        }
    }

    private var accessibilityActionHint: LocalizedStringKey {
        switch fileState {
        case .ready: "打开"
        case .idle: "下载"
        case .failed: "重试"
        case .downloading: "取消下载"
        }
    }

    private var cardBody: some View {
        HStack(alignment: .center, spacing: FileCardMetrics.columnSpacing) {
            visualSlot
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingXS) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if pendingUpload == nil { trailingAccessory }
            }
            .frame(width: FileCardMetrics.trailingAccessoryWidth)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, FileCardMetrics.horizontalPadding)
        .padding(.vertical, FileCardMetrics.verticalPadding)
        .frame(minWidth: 0, idealWidth: FileCardMetrics.cardWidth, maxWidth: FileCardMetrics.cardWidth)
        .overlay(alignment: .bottom) {
            if let pendingUpload, pendingUpload.isActive {
                ProgressView(value: pendingUpload.percent.map { Double($0) / 100 })
                    .progressViewStyle(.linear)
                    .tint(DesignTokens.accent)
                    .padding(.horizontal, FileCardMetrics.horizontalPadding)
                    .padding(.bottom, OneDayMetrics.spacingXS)
                    .accessibilityHidden(true)
            }
        }
        .chatFileCardSurface()
    }

    private var visualSlot: some View {
        ZStack {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                FileTypeIconView(fileName: name, height: 40, usesGenericDocumentSymbol: true)
            }
            if thumbnail != nil && entry.mediaKind == .video {
                ZStack {
                    Circle()
                        .fill(.ultraThinMaterial)
                        .frame(width: 18, height: 18)
                    Image(systemName: "play.fill")
                        .font(DesignTokens.captionSmall.weight(.bold))
                        .foregroundStyle(DesignTokens.onAccent)
                        .offset(x: 0.5)
                }
            }
        }
        .frame(width: FileCardMetrics.visualWidth, height: FileCardMetrics.visualHeight)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay {
            if thumbnail != nil {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(DesignTokens.separator, lineWidth: 0.5)
            }
        }
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        switch fileState {
        case .ready:
            Image(systemName: "chevron.forward")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
        case .idle:
            Image(systemName: "arrow.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText)
        case .failed:
            Image(systemName: "arrow.clockwise")
                .font(.caption.weight(.semibold))
                .foregroundStyle(DesignTokens.danger)
        case .downloading(let received, let expected):
            ZStack {
                Circle()
                    .stroke(DesignTokens.separator, lineWidth: 1.5)
                if expected > 0 {
                    Circle()
                        .trim(
                            from: 0,
                            to: min(
                                1,
                                Double(received) / Double(expected)
                            )
                        )
                        .stroke(
                            DesignTokens.accent,
                            style: StrokeStyle(
                                lineWidth: 2, lineCap: .round
                            )
                        )
                        .rotationEffect(.degrees(-90))
                }
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(DesignTokens.primaryText)
                    .frame(width: 6, height: 6)
            }
            .frame(width: 16, height: 16)
        }
    }

    // MARK: 点按分流与缩略

    private func tap() {
        notice = nil
        switch fileState {
        case .downloading:
            store.cancel(path: path)
        case .ready:
            onOpen()
        case .idle, .failed:
            Task {
                do {
                    _ = try await store.download(
                        path: path, appState: appState
                    )
                    onOpen()
                } catch is CancellationError {
                    // 用户点按取消：静默（TG 同口径）
                } catch {
                    // 状态已落 .failed、副行即重试文案
                }
            }
        }
    }

    /// 封面只认真图：①类经 FileThumbnailStore 系统
    /// 管线生成（图走变体、视频走 poster、文档走
    /// QLThumbnail）；字节经 ChatFileStore 落缓存
    /// （顺带把 ready 态做实）。自动取图上限 8MB
    /// （已知大小超限只等点按下载，TG 自动下载同理）
    private func loadThumbnail() async {
        guard isRenderableKind, thumbnail == nil else { return }
        if let size = FileMetadataStore.shared
            .metadata(for: path)?.size,
           size > 8 * 1024 * 1024,
           entry.mediaKind == nil {
            return
        }
        // 本地缓存先在主线取定（loader 闭包非隔离、
        // 不直摸 @MainActor 店的同步面）
        let cachedURL = store.localURL(for: path)
        let image = await FileThumbnailStore.shared.thumbnail(
            for: entry, targetPixelSize: 200,
            loader: {
                if let cachedURL {
                    return try? Data(contentsOf: cachedURL)
                }
                guard let url = try? await ChatFileStore.shared
                    .download(path: path, appState: appState)
                else { return nil }
                return try? Data(contentsOf: url)
            },
            renditionLoader: FileThumbnailStore.renditionLoader(
                appState: appState, path: path
            )
        )
        if let image {
            thumbnail = image
        }
    }

    // MARK: 长按动作（与旧 ⋮ 同源同处理）

    @ViewBuilder
    private var actionItems: some View {
        ForEach(actions, id: \.self) { action in
            if action == .delete {
                Button(role: .destructive) {
                    deletePending = true
                } label: {
                    Label(action.label, systemImage: action.systemImage)
                }
            } else {
                Button {
                    perform(action)
                } label: {
                    Label(action.label, systemImage: action.systemImage)
                }
            }
        }
    }

    private func perform(_ action: FileItemAction) {
        notice = nil
        switch action {
        case .preview:
            tap()
        case .copyText:
            Task { await copyText() }
        case .exportPDF:
            Task { await exportPDF() }
        case .share, .download:
            Task { await downloadAndShare() }
        case .delete:
            deletePending = true
        case .pin, .unpin, .rename, .openInFiles:
            // menuActions 不出这四项（打开页专属），落
            // 到即策略表漂移——静默不执行（旧口径同）
            break
        }
    }

    /// 取字节（与打开页 fetchBytes 同通道）：只取数
    /// 不回填——下载不兼任元数据源
    private func fetchBytes() async throws -> Data {
        try await appState.performAdmin {
            client, config in
            try await client.fileData(config: config, path: path)
        }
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
            guard let kind = DocumentTextKind.kind(forFileName: name),
                  let text = FileTextExtractor.plainText(
                      from: data, entry: entry
                  ),
                  let pdf = DocumentPDFExporter.pdfData(
                      title: DeliverableFileType.displayTitle(
                          forFileName: name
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
                name: "\(DeliverableFileType.displayTitle(forFileName: name)).pdf"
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
            shareItem = try FileShareItem.write(data: data, name: name)
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "下载失败，请稍后再试。"
            Haptics.error()
        }
    }

    private func deleteFile() async {
        do {
            try await appState.performAdmin { client, config in
                try await client.deleteFile(
                    config: config, path: path, recursive: false
                )
            }
            // 回读核对（本仓纪律：删除以列表无此项为准）
            let parent = (path as NSString).deletingLastPathComponent
            let listing = try? await appState.performAdmin {
                client, config in
                try await client.files(config: config, path: parent)
            }
            if listing?.entries.contains(where: { $0.path == path }) == true {
                notice = "删除未生效，「\(name)」仍在服务器上。"
                Haptics.warning()
            } else {
                FileMetadataStore.shared.forget(path: path)
                FilePinStore.shared.removed(path: path)
                notice = "已删除「\(name)」。"
            }
        } catch {
            notice = (error as? HermesError)?.userMessage
                ?? "删除失败，请稍后再试。"
            Haptics.error()
        }
    }
}
struct AssistantFileChip: View {
    @Environment(AppState.self) private var appState

    let path: String
    let onOpen: () -> Void

    var body: some View {
        Group {
            if FileMetadataStore.shared.existence(for: path)
                != .missing {
                FileChip(path: path, onOpen: onOpen)
            } else {
                Text(path)
                    .font(.callout)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: path) {
            await FileMetadataStore.shared.verifyExistence(
                path: path, appState: appState
            )
        }
    }
}

/// 整条裸路径消息的文件形态（聊天可靠性包，
/// 2026-11-13）：消息本身就是交付物、不是正文提
/// 及，故不走 §129 的「查无降纯文本」——确证存
/// 在/未确证走既有 FileChip（点开经下载通道取字
/// 节、失败在打开页如实呈现）；确证不在出失效附
/// 件卡（文件名＋「文件已不存在」），永不把整条
/// 路径原样当正文。存在性校验与 §129 同源（父目
/// 录列表），口径见 FileMetadataStore
struct BarePathFileCard: View {
    @Environment(AppState.self) private var appState

    let path: String
    let onOpen: () -> Void

    private var name: String {
        (path as NSString).lastPathComponent
    }

    var body: some View {
        Group {
            if FileMetadataStore.shared.existence(for: path)
                == .missing {
                HStack(spacing: OneDayMetrics.spacingSM) {
                    FileIconBox(name: name, size: 40)
                    VStack(
                        alignment: .leading,
                        spacing: OneDayMetrics.spacingXS
                    ) {
                        Text(name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(DesignTokens.primaryText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(L10n.string("文件已不存在"))
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, OneDayMetrics.spacingSM)
                .padding(.vertical, 10)
                .background(
                    DesignTokens.pageBackground,
                    in: RoundedRectangle(
                        cornerRadius: OneDayMetrics.radiusPreview
                    )
                )
                .contentShape(
                    RoundedRectangle(
                        cornerRadius: OneDayMetrics.radiusPreview
                    )
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    "\(name)，\(L10n.string("文件已不存在"))"
                )
            } else {
                FileChip(path: path, onOpen: onOpen)
            }
        }
        .task(id: path) {
            await FileMetadataStore.shared.verifyExistence(
                path: path, appState: appState
            )
        }
    }
}

/// 助手侧 MEDIA: 图片的存在性门（§136）：标记行
/// 已在 Core 拆分时从正文摘除，这里只管出不出图
/// ——判定与文件牌同源（§129 三分）：确证存在才
/// 按既有远端图形态出图（ServerRemoteImage §130
/// 定高卡，点开/无障碍与 remoteImagePaths 行同
/// 口径，由 onOpen 回 ChatView 的查看器入口）；
/// 确证不在、还没查完、或校验没查成（unverified
/// 只记账不下结论），一律不出图——整行就此不显
/// 示，绝不退回露 `MEDIA:` 原文（用户报障的正
/// 是原文漏出）；unverified 非终局，下次渲染重
/// 查、查实后原地出图。
struct AssistantMediaImage: View {
    @Environment(AppState.self) private var appState

    let path: String
    let onOpen: () -> Void

    var body: some View {
        Button {
            onOpen()
        } label: {
            ServerRemoteImage(path: path)
        }
        .buttonStyle(.odPressable)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            A11yText.imageLabel(
                fileName: (path as NSString)
                    .lastPathComponent
            )
        )
        .accessibilityHint(L10n.string("查看大图"))
        .task(id: path) {
            await FileMetadataStore.shared.verifyExistence(
                path: path, appState: appState
            )
        }
    }
}

/// QuickLook 预览载荷：字节落临时目录后以 URL 呈现
struct ChatFilePreviewItem: Identifiable {
    let url: URL
    var id: String { url.path }

    static func write(
        data: Data, name: String
    ) throws -> ChatFilePreviewItem {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(name)
        try data.write(to: url)
        return ChatFilePreviewItem(url: url)
    }

    /// QL 预览资格（§121 题二 b）：不可预览类型
    /// （.ipa 等）硬呈 QLPreviewController 只剩空
    /// 白死页——呈现前先验资格，不过者由调用方改
    /// 落下载/分享档（通行做法，见 §121.5）
    var canPreview: Bool {
        // iOS 26 SDK 改名：canPreviewItem → canPreview(_:)
        QLPreviewController.canPreview(url as NSURL)
    }
}

/// 系统 QuickLook 单文件预览
struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(
        context: Context
    ) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(
        _ controller: QLPreviewController, context: Context
    ) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL

        init(url: URL) { self.url = url }

        func numberOfPreviewItems(
            in controller: QLPreviewController
        ) -> Int { 1 }

        func previewController(
            _ controller: QLPreviewController, previewItemAt index: Int
        ) -> QLPreviewItem {
            url as NSURL
        }
    }
}
